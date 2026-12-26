#!/usr/bin/env python3
"""内蔵の画面（起動、つなぐ、はじめる、しらべる、とまったとき）の絵と、Boot ROM が描くためのデータ。

    py tools/design/look.py             firmware/boot/look_data.s を作る（生成物。手で直さない）
    py tools/design/look.py --check     生成物が古くないかを見る
    py tools/design/look.py --png <dir> 画面の絵を PNG で出す

1 つの画面を、256×192・16 色の配列（下地）と、文字 ROM の字の列に分けて持つ。Boot ROM には、下地を同じ色の
矩形の列にして渡し、字は BIOS_PUTS_KUTEN で描く。だから、ここで描いた絵と、Boot ROM が描いた画面は
1 画素も違わないはずで、`check_screens.py` がエミュレータの画面と突き合わせる。

依存：numpy、shapely、Pillow（ファームウェアを組むだけなら要らない）。決めたことは docs/design/look.md。
"""

import argparse
import math
import pathlib
import sys

import numpy as np

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(ROOT / 'firmware' / 'charrom'))

import build as charrom  # noqa: E402
from lettering import wordmark  # noqa: E402

OUT = ROOT / 'firmware' / 'boot' / 'look_data.s'

PAL = ['112', 'EED', '334', '99A', 'CCB', '15B', '8BE', 'F53', 'FB8', 'FC2', '667', '2A7', '026', 'C13', 'DDC', 'FFF']
BLACK, PAPER, INK, GREY, PALE, BLUE, SKY, RED, PEACH, YELLOW, MID, GREEN, NAVY, CRIMSON, SHADE, WHITE = range(16)
# 「はじめる」の画面のパレット。番号の bit 0 が走査線、bit 1 が丸、bit 2 が赤い棒、bit 3 が黄の棒で、棒を XOR で
# 描けば、丸の中と外で色が替わる。12〜15 は下の帯の色。
PLAY_PAL = ['112', '026', 'EED', '8BE', 'F53', 'F53', '15B', '15B', 'FC2', 'FC2', '3AE', '3AE', '334', 'EED', '99A', 'FC2']

MOJI = '3t<02q<R".".".".'   # 「株式会社〓〓〓〓」の JIS の 2 バイトの列を、切替えの符号なしで読んだもの
NAME = '%a%G%#%*%H%m%s'     # 「メディオトロン」を同じ決まりで読んだもの（DR-289）


def rgb(pal):
    return np.array([[int(c, 16) * 17 for c in p] for p in pal], np.uint8)


def load_font():
    font = {}
    for ku, ten, code, ch, glyph in charrom.read_tsv(charrom.DEFAULT_TSV):
        font[ch] = (code if code is not None and code < 0x80 else ku << 8 | ten, glyph)
    font[' '] = (0x20, bytes(8))
    return font


FONT = load_font()


class Screen:
    """下地 a と、字の列 items（x、y、字、前景、背景）。"""

    def __init__(self, bg):
        self.a = np.full((192, 256), bg, np.uint8)
        self.items = []

    def rect(self, x, y, w, h, c):
        x0, y0 = max(0, int(x)), max(0, int(y))
        self.a[y0:max(0, int(y + h)), x0:max(0, int(x + w))] = c

    def text(self, x, y, s, c):
        assert x % 4 == 0 and x + 8 * len(s) <= 256 and y <= 184, (x, y, s)
        self.items.append((x, y, s, c))

    def background(self, x, y, s):
        cell = self.a[y:y + 8, x:x + 8 * len(s)]
        assert (cell == cell[0, 0]).all(), f'字の下地が 1 色でない: {s} {x},{y}'
        return int(cell[0, 0])

    def disc(self, cx, cy, rx, ry, grow=0):
        yy, xx = np.mgrid[0:192, 0:256]
        return ((xx + .5 - cx) / (rx + grow)) ** 2 + ((yy + .5 - cy) / (ry + grow)) ** 2 <= 1

    def mark(self, cx, cy, t, left, right, rows=range(5), cols=range(3)):
        """丸のマーク。t は横線の太さ、縦線の太さはテレビの画素の横長（8:7）を見込んで細くする。"""
        tv = bar_width(t)
        m = self.disc(cx, cy, 5 * tv, 5 * t)
        lc = left if isinstance(left, list) else [left] * 5
        rc = right if isinstance(right, list) else [right] * 3
        yy, xx = np.mgrid[0:192, 0:256]
        for k in rows:
            y0 = cy + (k - 2) * 2 * t - t // 2
            self.a[m & (xx < cx) & (yy >= y0) & (yy < y0 + t)] = lc[k]
        for k in cols:
            x0 = cx + k * 2 * tv
            self.a[m & (xx >= x0) & (xx < x0 + tv)] = rc[k]

    def shape(self, p, x, y, kx, ky, c):
        """輪郭の文字を画素にする（画素の面積の半分より多く覆うところを塗る）。"""
        import shapely
        yy, xx = np.mgrid[0:192 * 4, 0:256 * 4]
        px, py = ((xx + .5) / 4 - x) / kx, ((yy + .5) / 4 - y) / ky
        inside = shapely.contains_xy(p, px.ravel(), py.ravel()).reshape(192, 4, 256, 4).mean((1, 3))
        self.a[inside >= 0.5] = c

    def render(self):
        a = self.a.copy()
        for x, y, s, c in self.items:
            for i, ch in enumerate(s):
                for r, b in enumerate(FONT[ch][1]):
                    for k in range(8):
                        if b >> (7 - k) & 1:
                            a[y + r, x + i * 8 + k] = c
        return a


def bar_width(t):
    return t if t <= 2 else math.floor(t * 8 / 9)


# ------------------------------------------------------------------ 起動

BOOT_STEPS = 45
BOOT_CX, BOOT_CY, BOOT_T = 128, 74, 9


def wave(i, n, ph=0.0):
    """右の縦線の高さ（0〜1）。"""
    u = i / n
    return 0.30 + 0.70 * abs(math.sin(u * 7.3 + 0.9 + ph) * math.cos(u * 2.9 + 0.3 + ph * 0.7)) * (1 - 0.35 * u)


_word = {}


def garble(m, y):
    """名前の絵 m（上の端が y）を、番地の線を 2 組取り違えて読んだ形にする（DR-289）。横は 8 画素の升を 2 つ隣と
    入れ替え、縦は 16 段の番号の bit 1 と bit 3 を入れ替える。"""
    x0, x1 = 40, 216
    out = m.copy()
    x = np.arange(x0, x1)
    sx = (x - x0 ^ 16) + x0
    out[:, x0:x1] = np.where(sx < x1, m[:, np.minimum(sx, x1 - 1)], False)
    r = np.arange(16)
    out[y:y + 16] = out[y + (r & 5 | (r >> 1 & 1) << 3 | (r >> 3 & 1) << 1)]
    return out


def draw_wordmark(s, cx, y, k, c, right=256):
    """名前を描く。right より左だけ（1 段に描く矩形を減らすため）。"""
    if k not in _word:
        letters, _, _, w, _ = wordmark(1.9)
        t = Screen(0)
        kx = k * 7 / 8
        t.shape(letters, round(cx - w * kx / 2), y, kx, k, 1)
        t.mark(cx, y + round(5 * k), 2, 1, 1)
        _word[k] = garble(t.a.astype(bool), y)
    s.a[_word[k] & (np.arange(256) < right)] = c


def boot(step):
    """step 0〜BOOT_STEPS。横線が入り、丸で向きを変え、縦線になって出ていき、名前が出る。"""
    u = step / BOOT_STEPS
    s = Screen(BLACK)
    cx, cy, t, tv = BOOT_CX, BOOT_CY, BOOT_T, bar_width(BOOT_T)
    a = min(1, u / 0.35)
    for k in range(5):
        s.rect(0, cy + (k - 2) * 2 * t - t // 2, (cx - 6) * min(1, max(0, a * 1.5 - k * 0.12)), t, BLUE)
    b = min(1, max(0, (u - 0.45) / 0.35))
    for i in range(3, 8):
        up = min(1, max(0, b * 1.8 - (i - 3) * 0.14))
        h = int(5 * t * wave(i - 3, 5, 0 if u >= 1 else (1 - b) * 5) * up)
        s.rect(cx + i * 2 * tv, cy - h, tv, 2 * h, RED)
    if u >= 0.30:
        s.a[s.disc(cx, cy, 5 * tv, 5 * t, 5) & (np.arange(256) < cx)] = BLACK
        s.mark(cx, cy, t, PAPER, PAPER, rows=range(min(5, int((u - 0.30) / 0.03) + 1)), cols=[])
    if u >= 0.45:
        s.mark(cx, cy, t, PAPER, PAPER, rows=[], cols=range(min(3, int((u - 0.45) / 0.04) + 1)))
    if u >= 0.82:
        draw_wordmark(s, 128, 137, 1.62, PAPER, 256 if u >= 0.84 else 128)
    if step >= BOOT_STEPS:
        s.text(72, 160, NAME, GREY)
        s.text(8, 180, '1985', GREY)
        s.text(120, 180, MOJI, GREY)
    return s


# ------------------------------------------------------------------ つなぐ

INS = [('カートリッジ', YELLOW), ('ビデオ', BLUE), ('オーディオ', RED), ('MIDI', RED), ('パッド', GREEN)]
OUTS = [('画', 'ガメン', BLUE), ('音', 'スピーカー', RED), ('字', 'モジ', YELLOW)]
HOME_CX, HOME_CY, HOME_T = 132, 92, 9
NOT_YET = ('まだ', 'つながり', 'ません')
WHAT = {(2, 0): ('おとで', '画を', 'うごかす'), (3, 0): ('MIDIで', '画を', 'うごかす'), (4, 0): ('ボタンで', '画を', 'うごかす')}


def header(s, right):
    s.rect(0, 0, 256, 24, INK)
    s.mark(18, 12, 2, PAPER, PAPER)
    s.text(36, 8, NAME, PAPER)
    s.text(248 - 8 * len(right), 8, right, PALE)


def footer(s, items):
    s.rect(0, 174, 256, 18, SHADE)
    x = 8
    for key, what in items:
        w = 8 * len(key)
        s.rect(x - 4, 177, w + 8, 12, INK)
        s.text(x, 179, key, PAPER)
        s.text(x + w + 8, 179, what, INK)
        x += w + 8 + 8 * len(what) + 16


def home(row=None, col=None, panel=True):
    s = Screen(PAPER)
    header(s, 'つなぐ')
    cx, cy, t, tv = HOME_CX, HOME_CY, HOME_T, bar_width(HOME_T)
    lc, rc = [PALE] * 5, [PALE] * 3
    if row is not None:
        lc[row] = INS[row][1]
    if col is not None:
        rc[col] = OUTS[col][2]
    for k, (name, c) in enumerate(INS):
        y0 = cy + (k - 2) * 2 * t - t // 2
        lab = 8 + 8 * len(name) + 8
        if k == row:
            s.rect(0, y0 - 2, lab - 2, t + 4, INK)
            s.rect(lab - 2, y0, cx - lab + 2, t, c)
            s.text(8, y0, name, PAPER)
        else:
            s.text(8, y0, name, MID)
            s.rect(lab, y0 + t // 2, 100, 1, GREY)
    keep = s.a.copy()
    s.a[s.disc(cx, cy, 5 * tv, 5 * t, 5)] = PAPER
    s.rect(cx, 26, 124, 146, PAPER)
    if row is not None:                                   # 選んだ線は丸まで届く
        y0 = cy + (row - 2) * 2 * t - t // 2
        s.a[y0:y0 + t, :cx] = keep[y0:y0 + t, :cx]
    s.mark(cx, cy, t, lc, rc)
    for k, (ch, _, c) in enumerate(OUTS):
        x0 = cx + k * 2 * tv
        if k == col:
            s.rect(x0, cy, tv, 154 - cy, c)
            s.rect(x0 - 2, 154, tv + 4, 12, INK)
            s.text(x0, 156, ch, PAPER)
        else:
            s.rect(x0 + 3, cy + 5 * t + 3, 1, 151 - cy - 5 * t - 3, GREY)
            s.text(x0, 156, ch, MID)
    s.rect(192, 84, 56, 2, INK)
    s.text(208, 60, '→', INK)
    footer(s, (('+', 'えらぶ'), ('START', 'はじめる'), ('C', 'しらべる')))
    if row is not None and col is not None and panel:
        s.text(192, 48, pad(INS[row][0], 6), INK)
        s.text(192, 72, pad(OUTS[col][1], 6), INK)
        for i, line in enumerate(WHAT.get((row, col), NOT_YET)):
            s.text(192, 96 + 12 * i, pad(line, 5), MID)
    return s


def pad(s, n):
    return s + ' ' * (n - len(s))


# ------------------------------------------------------------------ はじめる

PLAY_CY, PLAY_BARS, PLAY_MAX = 84, 16, 76


def play_base(row):
    """下地（棒は入れない）。色の番号は PLAY_PAL。"""
    s = Screen(0)
    yy = np.arange(192)[:, None]
    s.a[np.broadcast_to((yy % 8 >= 6) & (yy < 172), s.a.shape)] |= 1
    s.a[s.disc(128, PLAY_CY, 40, 45) & (yy < 172)] |= 2
    s.rect(0, 172, 256, 20, 12)
    s.text(8, 178, pad(INS[row][0] + '→画', 8), 13)
    s.text(96, 178, 'ABC', 15)
    s.text(128, 178, 'おと', 14)
    s.text(168, 178, 'START', 15)
    s.text(216, 178, 'もどる', 14)
    return s


def play(row, heights):
    s = play_base(row)
    for i, h in enumerate(heights):
        s.a[PLAY_CY - h:PLAY_CY + h, i * 16 + 4:i * 16 + 12] ^= 8 if i % 5 == 0 else 4
    return s


# ------------------------------------------------------------------ しらべる

TESTS = [('HD68000', 'ホンタイ'), ('HD63484', '画'), ('MAIN RAM', 'キオク'), ('STAGING', 'ハコブ'), ('文字ROM', '字'),
         ('ES5503', '音'), ('HD6850', 'MIDI')]
RESULTS = [('...', YELLOW, INK), ('OK ', GREEN, WHITE), ('NG ', CRIMSON, WHITE), ('ナシ ', PALE, INK)]


def check_row(i):
    return 36 + 17 * i


def draw_result(s, i, r):
    y = check_row(i)
    s.rect(128, y - 1, 30, 10, RESULTS[r][1])
    s.text(132, y, RESULTS[r][0], RESULTS[r][2])


def check(results=None):
    s = Screen(PAPER)
    header(s, 'しらべる')
    for i, (name, what) in enumerate(TESTS):
        y = check_row(i)
        s.rect(8, y + 11, 150, 1, PALE)
        s.text(8, y, name, INK)
        s.text(84, y, what, MID)
        if results is not None and results[i] is not None:
            draw_result(s, i, results[i])
    for i, c in enumerate((WHITE, YELLOW, SKY, GREEN, PEACH, RED, BLUE, INK)):
        s.rect(172 + i * 10, 34, 10, 38, c)
    for i in range(20):
        s.rect(172 + i * 4, 73, 2, 14, INK)
    for i in range(7):
        s.rect(172, 90 + i * 4, 80, 2, INK)
    s.text(172, 126, 'セイゾウ', MID)
    s.text(172, 138, MOJI[:8], INK)
    s.text(172, 148, MOJI[8:], INK)
    footer(s, (('A', 'もういちど'), ('B', 'もどる')))
    return s


# ------------------------------------------------------------------ とまったとき

FAULT_AT = dict(vector=(88, 136), pc=(40, 148), sr=(152, 148), addr=(48, 160))   # 数の左上


def fault(vector=None, pc=0, sr=0, addr=0):
    s = Screen(CRIMSON)
    cx, cy, t = 128, 62, 9
    for k, w in enumerate((52, 70, 40, 62, 46)):          # 線が丸まで届かない
        s.rect(0, cy + (k - 2) * 2 * t - t // 2, w, t, PAPER)
    s.mark(cx, cy, t, BLACK, BLACK)
    s.text(8, 120, 'とまりました', WHITE)
    s.text(8, 136, 'EXCEPTION', PAPER)
    s.text(8, 148, 'PC', PAPER)
    s.text(128, 148, 'SR', PAPER)
    s.text(8, 160, 'ADDR', PAPER)
    s.text(8, 176, 'リセットを おして ください', PEACH)
    if vector is not None:
        for key, v, n in (('vector', vector, 2), ('pc', pc, 8), ('sr', sr, 4), ('addr', addr, 8)):
            s.text(*FAULT_AT[key], f'{v:0{n}X}', PAPER)
    return s


# ------------------------------------------------------------------ Boot ROM のデータ

def runs(m):
    """真の画素を、重ならない矩形 (x0, y0, x1, y1) に分ける（両端を含む）。横の連なりを下へ延ばす。"""
    out, live = [], {}
    for y in range(m.shape[0] + 1):
        now = set()
        if y < m.shape[0] and m[y].any():
            d = np.diff(np.concatenate(([0], m[y].astype(np.int8), [0])))
            now = set(zip(np.flatnonzero(d == 1).tolist(), (np.flatnonzero(d == -1) - 1).tolist()))
        for k in [k for k in live if k not in now]:
            out.append((k[0], live.pop(k), k[1], y - 1))
        for k in now:
            live.setdefault(k, y)
    return sorted(out, key=lambda r: (r[1], r[0]))


def rects(before, after):
    """before を after にする矩形の列 [(色, [(x0, y0, x1, y1), …]), …]。左右の半分ごとに、少ない分け方を選ぶ。"""
    out = []
    diff = before != after
    for c in range(16):
        m = diff & (after == c)
        if not m.any():
            continue
        got = []
        for part in (np.arange(256) < 128, np.arange(256) >= 128):
            h = runs(m & part)
            v = [(a, b, c2, d) for b, a, d, c2 in runs((m & part).T)]
            got.append(min(h, v, key=len))
        whole = runs(m)
        best = min(got[0] + got[1], whole, key=len)
        for i in range(0, len(best), 255):
            out.append((c, best[i:i + 255]))
    return out


def asm_rects(rs):
    lines = []
    for c, group in rs:
        lines.append(f'        DC.B    {c},{len(group)}')
        for i in range(0, len(group), 5):
            lines.append('        DC.B    ' + ','.join(str(v) for r in group[i:i + 5] for v in r))
    return lines + ['        DC.B    $FF']


def asm_text(x, y, s, fg, bg):
    codes = ','.join(f'${FONT[ch][0]:04X}' for ch in s)
    return f'        DC.W    {x},{y},{fg},{bg},{codes},0         ; {s}'


def asm_texts(s, items=None):
    return [asm_text(x, y, t, c, s.background(x, y, t)) for x, y, t, c in (s.items if items is None else items)] + ['        DC.W    -1']


def generate():
    o = ['; 内蔵の画面の絵のデータ。tools/design/look.py の生成物で、手で直さない。',
         ';',
         '; 矩形の列：色、個数、(x0,y0,x1,y1)×個数（画面座標、両端を含む）の繰り返し。色が $FF で終わり。',
         '; 字の列：x、y、前景、背景、符号（bios_puts_kuten と同じ）の列、0 の繰り返し。x が負で終わり。', '']

    def put(label, lines):
        o.append(f'{label}:')
        o.extend(lines)

    def pal(label, p):
        put(label, ['        DC.W    ' + ','.join('$' + v for v in p[:8]), '        DC.W    ' + ','.join('$' + v for v in p[8:])])
    pal('look_palette', PAL)
    pal('look_play_palette', PLAY_PAL)
    o.append(f'LOOK_BOOT_STEPS EQU     {BOOT_STEPS}')
    prev = np.full((192, 256), BLACK, np.uint8)
    put('look_boot', [])
    n = 0
    for i in range(1, BOOT_STEPS + 1):
        s = boot(i)
        rs = rects(prev, s.a)
        n = max(n, sum(len(g) for _, g in rs))
        o.append(f'; 段 {i}')
        o.extend(asm_rects(rs))
        prev = s.a
    o.append('        EVEN')
    put('look_boot_text', asm_texts(boot(BOOT_STEPS)))

    base = home()
    put('look_home', asm_rects(rects(np.full((192, 256), PAPER, np.uint8), base.a)) + ['        EVEN'])
    put('look_home_text', asm_texts(base))

    def states(name, count, make):
        for on in (1, 0):
            tag = f'look_{name}_{"on" if on else "off"}'
            o.append(f'{tag}:')
            o.extend(f'        DC.L    {tag}{k},{tag}{k}t' for k in range(count))
        for k in range(count):
            s = make(k)
            for on, a, b in ((1, base, s), (0, s, base)):
                tag = f'look_{name}_{"on" if on else "off"}{k}'
                items = [t for t in b.items if t not in a.items]
                # 字の升は字の列が塗り直すので、矩形は字の下地だけを直す
                put(tag, asm_rects(rects(a.a, b.a)) + ['        EVEN'])
                put(tag + 't', asm_texts(b, items))
    states('in', 5, lambda k: home(k, None))
    states('out', 3, lambda k: home(None, k))

    put('look_name_in', [asm_text(192, 48, pad(i[0], 6), INK, PAPER) for i in INS])
    put('look_name_out', [asm_text(192, 72, pad(i[1], 6), INK, PAPER) for i in OUTS])
    o.append('LOOK_NAME_SIZE  EQU     22                      ; 名前 1 つの byte 数（4 語＋6 字＋0）')
    texts = [NOT_YET, *WHAT.values()]
    put('look_what', [asm_text(192, 96 + 12 * i, pad(line, 5), MID, PAPER) for t in texts for i, line in enumerate(t)])
    o.append('LOOK_WHAT_SIZE  EQU     60                      ; 説明 1 つの byte 数（3 行×（4 語＋5 字＋0））')
    put('look_what_index', [f'        DC.B    {",".join(str(1 + list(WHAT).index((r, c)) if (r, c) in WHAT else 0) for c in range(3))}'
                            for r in range(5)] + ['        EVEN'])

    p = play_base(0)
    put('look_play', asm_rects(rects(np.zeros((192, 256), np.uint8), p.a)) + ['        EVEN'])
    put('look_play_text', asm_texts(p, p.items[1:]))
    put('look_play_name', [asm_text(8, 178, pad(i[0] + '→画', 8), 13, 12) for i in INS])
    o.append('LOOK_PLAY_SIZE  EQU     26')

    c = check()
    put('look_check', asm_rects(rects(np.full((192, 256), PAPER, np.uint8), c.a)) + ['        EVEN'])
    put('look_check_text', asm_texts(c))
    o.append(f'LOOK_TESTS      EQU     {len(TESTS)}')
    o.append(f'LOOK_CHECK_Y    EQU     {check_row(0)}')
    o.append(f'LOOK_CHECK_DY   EQU     {check_row(1) - check_row(0)}')
    put('look_result', [f'        DC.W    {bg},{fg},{",".join(f"${FONT[ch][0]:04X}" for ch in t)},0' +
                        f'              ; {t}' for t, bg, fg in RESULTS])

    f = fault()
    put('look_fault', asm_rects(rects(np.full((192, 256), CRIMSON, np.uint8), f.a)) + ['        EVEN'])
    put('look_fault_text', asm_texts(f))
    for k, (x, y) in FAULT_AT.items():
        o.append(f'LOOK_{k.upper()}_X'.ljust(16) + f'EQU     {x}')
        o.append(f'LOOK_{k.upper()}_Y'.ljust(16) + f'EQU     {y}')
    return '\n'.join(o) + '\n', n


def pictures():
    h = [max(3, int(PLAY_MAX * wave(i, 16, 0.6))) for i in range(16)]
    return dict(boot=(boot(BOOT_STEPS), PAL), home=(home(2, 0), PAL), play=(play(2, h), PLAY_PAL),
                check=(check([1, 1, 1, 1, 1, 1, 0]), PAL), fault=(fault(2, 0xA4F2, 0x2700, 0x400000), PAL))


def main():
    ap = argparse.ArgumentParser(description='内蔵の画面の絵と、Boot ROM のデータ')
    ap.add_argument('--check', action='store_true')
    ap.add_argument('--png', metavar='DIR')
    a = ap.parse_args()
    if a.png:
        from PIL import Image
        d = pathlib.Path(a.png)
        d.mkdir(parents=True, exist_ok=True)
        for name, (s, pal) in pictures().items():
            Image.fromarray(rgb(pal)[np.kron(s.render(), np.ones((3, 3), np.uint8))]).save(d / f'{name}.png')
        return 0
    text, most = generate()
    if a.check:
        same = OUT.exists() and OUT.read_text(encoding='utf-8') == text
        print('同じ' if same else f'{OUT.relative_to(ROOT)} が古い。py tools/design/look.py で作り直す')
        return 0 if same else 1
    OUT.write_text(text, encoding='utf-8', newline='\n')
    print(f'{OUT.relative_to(ROOT)}: {len(text)} 字、起動の 1 段の矩形は最大 {most} 個')
    return 0


if __name__ == '__main__':
    sys.exit(main())
