#!/usr/bin/env python3
"""内蔵の画面を、組んだ Boot ROM をエミュレータで動かして、絵（look.py）と 1 画素ずつ突き合わせる。

    py firmware/boot/build.py
    py firmware/charrom/build.py
    py tools/design/check_screens.py [--exe fc85-api の道] [--png <出力先>]

起動の 45 段、つなぐの 15 通り、はじめる（オーディオ・MIDI・パッド）、しらべる、とまったときを見る。
--png を付けると、エミュレータの画面を PNG に残す。依存は look.py と同じ。
"""

import argparse
import io
import pathlib
import sys
from concurrent.futures import ThreadPoolExecutor

import numpy as np
from PIL import Image

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(ROOT / 'sdk' / 'tools'))
sys.path.insert(0, str(ROOT / 'sdk' / 'm68kasm'))

import look  # noqa: E402
from fc85emu import Emulator  # noqa: E402
from m68kasm import Assembler  # noqa: E402

BUTTON = dict(UP=1, DOWN=2, LEFT=4, RIGHT=8, A=0x10, B=0x20, C=0x40, START=0x80)


class Machine:
    def __init__(self, exe, png, doc=True):
        self.emu = Emulator(root=str(ROOT), exe=exe)
        self.png, self.bad, self.seen = png, [], 0
        self.emu.call('load', boot=str(ROOT / 'firmware/boot/build/boot.bin'),
                      char=str(ROOT / 'firmware/charrom/build/char.bin'), doc=doc)
        asm = Assembler(include_dirs=[str(ROOT / 'firmware/boot'), str(ROOT / 'sdk/include')],
                        base=0, size=0x10000, fill=0xFF)
        asm.assemble_file(str(ROOT / 'firmware/boot/bios.s'))
        self.sym = asm.symbol_value
        self.warn = 0

    def run(self, n=1, pad=0):
        r = self.emu.call('run', frames=n, pad=pad)
        self.warn += r['bus_errors'] + r['doc_rule_warnings'] + r['acrtc_rule_warnings']
        return r

    def press(self, name, settle=4):
        self.run(2, BUTTON[name])
        self.run(settle)

    def words(self, name, n):
        return self.emu.call('peek', space='cpu', addr=self.sym(name), len=2 * n, words=True)['words']

    def bars(self, pad=0):
        """次に棒を送るところまで進めて、その高さを返す。"""
        r = self.emu.call('run', frames=3, pad=pad, **{'break': [self.sym('play_send')]})
        assert r['stop'] == 'breakpoint', r['stop']
        return self.words('m_height', 16)

    def fail(self, name, why):
        self.bad.append(name)
        print(f'  違う  {name}：{why}')

    def shot(self):
        return np.array(Image.open(io.BytesIO(self.emu.screenshot())).convert('RGB'))

    def compare(self, name, screen, pal, save=False):
        want, got = look.rgb(pal)[screen.render()], self.shot()
        self.seen += 1
        d = int((want != got).any(axis=2).sum())
        if d:
            self.fail(name, f'{d} 画素')
        if self.png and (save or d):
            Image.fromarray(got).save(self.png / f'{name}.png')
            if d:
                Image.fromarray(want).save(self.png / f'{name}-want.png')
        return d == 0


def boot(m):
    """段ごとに、描き終わって次の段に進む前の画面を見る。"""
    steps = [look.boot(i) for i in range(look.BOOT_STEPS + 1)]
    pal = look.rgb(look.PAL)
    pictures = [pal[s.a] for s in steps[:-1]] + [pal[steps[-1].render()]]
    at, order = 0, []
    for _ in range(3 * look.BOOT_STEPS + 20):
        m.run()
        got = m.shot()
        for k in range(at, len(pictures)):
            if (pictures[k] == got).all():
                at = k
                if not order or order[-1] != k:
                    order.append(k)
                    if m.png:
                        Image.fromarray(got).save(m.png / f'boot-{k:02d}.png')
                break
    m.seen += 1
    # 描いた画面が続けて同じ段（絵が変わらない段）は 1 つに数える
    distinct = [k for k in range(len(pictures)) if k == 0 or (pictures[k] != pictures[k - 1]).any()]
    missing = [k for k in distinct if k not in order and k != 0]
    if missing:
        m.fail('boot', f'見つからない段 {missing}')


def home(row, col, doc):
    """つなぐ。子基板がなければ、オーディオはつながらない。"""
    s = look.home(row, col)
    if not doc and row == 2:
        s.items = [t for t in s.items if not (t[0] == 192 and t[1] >= 96)]
        for i, line in enumerate(look.NOT_YET):
            s.text(192, 96 + 12 * i, look.pad(line, 5), look.MID)
    return s


def check(exe, png, doc):
    """子基板のあり・なしのどちらかで、全部の画面を見る。違いの一覧を返す。"""
    m = Machine(exe, png if doc else None, doc)
    with m.emu:
        boot(m)
        m.run(130)
        row, col = 2, 0                                 # 初めはオーディオと画
        for _ in range(5):
            for _ in range(3):
                m.compare(f'home-{row}{col}', home(row, col, doc), look.PAL, (row, col) in ((2, 0), (0, 1)))
                m.press('RIGHT')
                col = (col + 1) % 3
            m.press('DOWN')
            row = (row + 1) % 5
        # はじめる。VBlank の頭で送る棒の高さが、そっくり次のフレームの画面になる（走査とぶつからない）
        for row in (2, 3, 4):
            while m.words('m_row', 1)[0] != row:
                m.press('DOWN')
            m.press('START', 8)
            if not doc and row == 2:                    # つながらないので、画面は替わらない
                m.compare('home-no-doc', home(2, 0, doc), look.PAL)
                continue
            shown, top = m.bars(), 0
            m.run()
            for k in range(24):
                if row == 2:
                    amp = (0.9, 0.35, 0.7, 0.15)[k // 3 % 4]
                    m.emu.call('audio_in', tone=dict(hz=220 + 40 * k, amp=amp, ms=34))
                elif row == 3 and k % 3 == 0:
                    m.emu.call('midi', **{'in': [0x90, 40 + k * 5 % 60, 50 + k * 3, 0x43 + k, 90]})
                pad = BUTTON['ABC'[k // 8 % 3]] if row == 4 and k % 8 == 0 else 0
                h = m.bars(pad)
                m.run(1, pad)
                m.compare(f'play-{row}-{k:02d}', look.play(row, shown), look.PLAY_PAL, k in (11, 17, 23))
                shown, top = h, max(top, *h)
            if top < 30:
                m.fail(f'play-{row}', f'棒が動かない（最大 {top}）')
            m.press('START', 8)
            m.compare(f'home-back-{row}', home(row, 0, doc), look.PAL)
        # しらべる
        m.press('C', 3)
        frames = 0
        while m.words('m_result', 7)[6] == 0 and frames < 600:
            m.run(5)
            frames += 5
        m.run(5)
        got = m.words('m_result', 7)
        m.compare('check', look.check(got), look.PAL, True)
        if got != ([1] * 7 if doc else [1] * 5 + [3, 1]):
            m.fail('check', f'しらべるの結果 {got}')
        m.press('A', 15)
        m.press('B', 60)                                # メモリを調べている間は、終わってから戻る
        m.compare('home-after-check', home(4, 0, doc), look.PAL)
        if m.warn:
            m.fail('warnings', f'バスエラーか規約の警告 {m.warn}')
        # とまったとき：VBlank のフックに奇数の番地を入れて、アドレスエラーを起こす
        m.emu.call('poke', space='cpu', addr=m.sym('bios_vbl_hook'), hex='00100801')
        m.run(6)
        v, sr = m.words('bios_exc_vector', 1)[0], m.words('bios_exc_sr', 1)[0]
        pc, addr = ((w[0] << 16) | w[1] for w in (m.words('bios_exc_pc', 2), m.words('bios_exc_addr', 2)))
        m.compare('fault', look.fault(v, pc, sr, addr), look.PAL, True)
        if v != 3 or addr != 0x100801:
            m.fail('fault', f'ベクタ {v}、番地 {addr:X}')
    print(f'DOC {"あり" if doc else "なし"}：{m.seen} 枚を突き合わせ、違い {len(m.bad)}（しらべるは {frames} フレーム）')
    return m.bad


def main():
    ap = argparse.ArgumentParser(description='内蔵の画面を絵と突き合わせる')
    ap.add_argument('--exe', default=None, help='fc85-api の道（なければ emulator/target から探す）')
    ap.add_argument('--png', default=None, help='エミュレータの画面を残すフォルダ')
    a = ap.parse_args()
    png = pathlib.Path(a.png) if a.png else None
    if png:
        png.mkdir(parents=True, exist_ok=True)
    with ThreadPoolExecutor(2) as pool:
        bad = list(pool.map(lambda doc: check(a.exe, png, doc), (True, False)))
    return 1 if any(bad) else 0


if __name__ == '__main__':
    sys.exit(main())
