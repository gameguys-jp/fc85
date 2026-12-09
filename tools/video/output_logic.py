"""A 基板の映像の部の出力の段（表示のラッチ、パレット、カーソル・点滅、同期、映像の割込み。docs/spec/video.md
§05〜§09、DR-161）の PAL の式と時間を確かめる。

PAL の式は `pal/video.pal`（VLD、FAD、VIQ、VSY、VPC、VDC、VPR、VRD）。ほかの部品（74S74、74LS377、74LS194、
74LS169、74S00、74LS175、74LS374、74LS163、74LS157、74LS189 相当の Am27LS03、74LS688）は、ここで真理値の
模型にする。

- 画素の道（`check_pixels`）：ドットの時刻 DCK の縁ごとに、VLD・74LS175・74LS194×4・74LS169・FAD・表のパレット・
  74LS374 を回し、ACRTC の模型（メモリサイクルごとに、表示の読出し、AS のないダミー、描画の読み書き、リフレッシュ、
  属性を乱数で選ぶ。DISP・CUD も乱数）とつなぐ。出た RGB が、参照の算法（`PixelRef`。エミュレータの video.rs と
  同じ規則）の 2 ドット後と同じか。
- 同期と縦の帰線（`check_sync`）：VIQ・74LS163×2・VSY を、乱数の画面の割付け（HSYNC の幅、VSYNC のラスタ、
  DISP1 の範囲）で回し、LINE、VB、VBE、CSYNC、BFP、PCP が規則どおりか。
- パレットの書込みと写し（`check_palette`）：16 MHz の縁ごとに VPC・74LS163・74LS157・裏と表のパレットを回し、
  68000 のバスサイクル（パレットの語とバイトの書込み、読出し、ほかのアクセス、内部の動作）と HSYNC を乱数で
  混ぜる。参照の算法（`PaletteRef`。エミュレータの video.rs・console.rs と同じ規則）と縁ごとに同じか。写しが
  16 語を順に移す、書込みが写しとも写しの印（ARM）とも重ならない、待ちの上限、DTACK の前に語が裏（DIRECT なら
  表も）に入る。
- VDC・VRD・FAD（組合せ）：入力の全部の組合せで、意図した論理と同じか。VPR：乱数の書込みと出来事で、
  エミュレータの write_irq と同じ規則か。書込みの終わりで EN・DIRECT の和積がひげを出さないか。
- 時間の予算（`--budget`）。

`py tools/video/output_logic.py` で全部を回す（--seed）。
"""
import argparse
import random
import sys

import video_logic as vl

TAU = vl.TAU                   # 21.47727 MHz の周期
P = vl.P                       # 16 MHz の縁の間隔


def pal_comb(pal, env):
    """組合せの PAL の出力：{名前: (値, 出しているか)}。"""
    comb, oe, _ = pal.eval(env)
    return {k: (comb[k], oe[k]) for k in comb}


# ---------------------------------------------------------------- 画素の道（§05）

class Cycle:
    """ACRTC のメモリサイクル 1 つ（ドット 2 つ）。ピンは正の論理（disp1 は DISP1 が出ている）。"""

    def __init__(self, kind, rng, attr=None):
        self.kind = kind
        self.as_ = kind in ('fetch', 'draw_read', 'draw_write', 'refresh') or (kind == 'attr' and rng.random() < 0.5)
        self.draw = kind in ('fetch', 'dummy') or (kind in ('refresh', 'attr') and rng.random() < 0.5)
        self.mrd = kind != 'draw_write' and (kind not in ('refresh', 'attr') or rng.random() < 0.5)
        self.hsync = kind not in ('refresh', 'attr')
        self.dout = rng.randrange(1 << 16)               # DRAM の Dout（どのサイクルも何かが出る）
        # MAD（属性のラッチが取る）：前半の縁は番地、後半の縁は属性のサイクルなら属性
        self.mad = (rng.randrange(1 << 20), attr if attr is not None else rng.randrange(1 << 20))
        self.attr = attr
        self.disp1 = self.disp2 = self.cud1 = self.cud2 = False


def attr_word(hz, hsd, blink1):
    return (int(blink1) << 18) | (hz << 12) | (hsd << 8)


def make_lines(rng, lines, single):
    """ラインの並び：リフレッシュ 3〜5、属性 1、表示の範囲のサイクル。DISP は最初の読出しの 3 サイクル後から。
    single なら表示の読出しが毎サイクルでもありうる（ラッチの上書き）。"""
    cyc = []
    for _ in range(lines):
        hz = rng.choice((0, 0, 0, 1, 2, 3, 7, 15))
        hsd = rng.randrange(4)
        blink1 = rng.random() < 0.3
        for _ in range(rng.randrange(3, 6)):
            cyc.append(Cycle('refresh', rng))
        cyc.append(Cycle('attr', rng, attr_word(hz, hsd, blink1)))
        n = rng.randrange(30, 70)
        body = []
        for i in range(n):
            if single or i % 2 == 0:
                kind = rng.choices(('fetch', 'dummy', 'draw_read', 'draw_write'), (60, 25, 8, 7))[0]
            else:
                kind = rng.choices(('draw_read', 'draw_write', 'dummy', 'fetch'), (40, 40, 15, 5))[0]
            body.append(Cycle(kind, rng))
        first = next((i for i, c in enumerate(body) if c.kind == 'fetch'), n)
        d1 = d2 = c1 = c2 = False
        for i, c in enumerate(body):
            if i >= first + 3:
                d1 = d1 if rng.random() < 0.85 else not d1
                d2 = d2 if rng.random() < 0.9 else not d2
                c1 = c1 if rng.random() < 0.8 else not c1
                c2 = c2 if rng.random() < 0.9 else not c2
            c.disp1, c.disp2, c.cud1, c.cud2 = d1, d2, c1, c2
        cyc.extend(body)
        # 前の帰線：DISP の終わりから HSYNC まで 1 サイクル以上（属性のラッチは HSYNC の間、リフレッシュの番地も
        # 取るので、表示の最後の画素が 74LS374 を出るまで HSYNC を待つ。§05）
        for _ in range(rng.randrange(1, 4)):
            cyc.append(Cycle(rng.choice(('draw_read', 'draw_write', 'dummy')), rng))
    return cyc


class PixelRef:
    """参照の算法（エミュレータの video.rs と同じ規則。メモリサイクルの 1 つが 2 ドット、ドット t はエミュレータの
    tick t）：
    - 表示の読出し（ドット f が頭）の語は、f＋1 から表示のラッチに見え、f＋4−HSD のドットでシフトレジスタに
      入れる。入れるのはその時のラッチの値（後の読出しで上書きされていればその語）。
    - 1 画素は HZ＋1 ドット。4 画素の後は 0。
    - 表示（DISP1 か DISP2）の間だけ色を出す。カーソル（CUD1 か CUD2）は番号を反転、BLINK1 は bit 3 を 0。
    - 属性は属性のサイクルの 2 つ目のドットから。"""

    def __init__(self, front):
        self.front = front
        self.attr = 0
        self.pend = None
        self.latch = 0
        self.loads = []
        self.shift = self.left = self.sub = 0

    def dot(self, t, c):
        if c.attr is not None and t % 2 == 1:
            self.attr = c.attr
        hz = (self.attr >> 12) & 15
        hsd = (self.attr >> 8) & 3
        blink1 = bool(self.attr >> 18 & 1)
        if self.pend is not None:
            self.latch, self.pend = self.pend, None
        if self.loads and self.loads[0] == t:
            self.loads.pop(0)
            self.shift, self.left, self.sub = self.latch, 4, hz + 1
        idx = 0
        if self.left:
            idx = self.shift & 15
            self.sub -= 1
            if self.sub == 0:
                self.shift >>= 4
                self.left -= 1
                self.sub = hz + 1
        color = 0
        if c.disp1 or c.disp2:
            i = idx ^ (15 if c.cud1 or c.cud2 else 0)
            if blink1:
                i &= 7
            color = self.front[i]
        if t % 2 == 0 and c.kind == 'fetch':
            self.pend = c.dout
            self.loads.append(t + 4 - hsd)
        return color


def run_pixels(pals, rng, lines=12, single=False):
    """返す値：（ドットの数、比べたドット、表示したドット、誤り）。"""
    vld = vl.Regs(pals['VLD'])
    vld.q = {k: rng.random() < 0.5 for k in vld.q}
    fad = pals['FAD']
    cyc = make_lines(rng, lines, single)
    front = [rng.randrange(1 << 12) for _ in range(16)]
    ref = PixelRef(front)
    av = False
    lat = rng.randrange(1 << 16)                     # 表示のラッチ（74LS377×2）
    attr = rng.randrange(1 << 20)                    # 属性のラッチ（74LS377）
    w = rng.randrange(1 << 16)                       # 74LS194×4（画素 j は bit 4j〜4j+3。QA が画素 0）
    cnt = rng.randrange(16)                          # 74LS169
    c2n, b2n = rng.random() < 0.5, rng.random() < 0.5   # 74LS175
    out = 0                                          # 74LS374×2
    rgb, want = [], []
    for n in range(2 * len(cyc)):
        m, half = divmod(n, 2)
        c = cyc[m]
        if half == 0:
            # COEN↑（φ0）：VQ なら前のサイクルの Dout を取る。AV は消して、このサイクルの AS で立てる
            if not vld.q['VQN'] and m > 0:
                lat = cyc[m - 1].dout
            av = c.as_
        hz = (attr >> 12) & 15
        hsd = (attr >> 8) & 3
        blink1 = bool(attr >> 18 & 1)
        env = {'AV': av, 'DRAW': c.draw, 'MRD': c.mrd, 'HSYNC': c.hsync, 'P2': half == 1,
               'HSD1': bool(hsd & 2), 'HSD0': bool(hsd & 1), 'CUD1N': not c.cud1, 'CUD2N': not c.cud2,
               'DISP1N': not c.disp1, 'DISP2N': not c.disp2, 'B2': not b2n}
        nxt = vld.next(env)
        s0n = vld.q['S0N']
        rcon = cnt != 0                              # 74LS169 の /RCO（下数えで 0 なら L）
        s1 = not (s0n and rcon)                      # 74S00
        if s1 and not s0n:
            w_n = lat
        elif s1:
            w_n = w >> 4
        else:
            w_n = w
        cnt_n = hz if s1 else (cnt - 1) & 15
        q = w & 15
        f = pal_comb(fad, {'Q0': bool(q & 1), 'Q1': bool(q & 2), 'Q2': bool(q & 4), 'Q3': bool(q & 8),
                           'C2': not c2n, 'BLINK1': blink1, 'FSN': True,
                           **{f'BA{i}': rng.random() < 0.5 for i in range(4)}})
        fa = sum(int(f[f'FA{i}'][0]) << i for i in range(4))
        out_n = front[fa]
        attr_n = attr if c.hsync else c.mad[half]
        c2n, b2n = vld.q['C1N'], vld.q['B1N']
        vld.q = nxt
        w, cnt, attr, out = w_n, cnt_n, attr_n, out_n
        rgb.append(out if not vld.q['B3N'] else 0)
        want.append(ref.dot(n, c))
    errors = []
    shown = 0
    start = 2 * 12                                   # 電源投入の値が抜けるまで（最初のラインの HSYNC の中）
    for t in range(start, len(want) - 2):
        if want[t]:
            shown += 1
        if rgb[t + 2] != want[t]:
            errors.append(f'ドット {t}：RGB {rgb[t + 2]:03X}、参照 {want[t]:03X}')
    return len(want), len(want) - 2 - start, shown, errors


def check_pixels(pals, rng, runs=16):
    total = cmp = shown = 0
    errors = []
    for k in range(runs):
        n, c, s, e = run_pixels(pals, rng, single=k % 2 == 1)
        total += n
        cmp += c
        shown += s
        errors += [f'run {k}：{x}' for x in e[:5]]
    return total, cmp, shown, errors


# ---------------------------------------------------------------- 同期と縦の帰線（§06、§07）

class Frame:
    """画面の割付け：1 ラスタ L ドット、R ラスタ。HSYNC は頭から hs ドット、VSYNC は頭から vs ラスタ。DISP1 は
    表示のラスタで [a, b)（メモリサイクルの頭で変わる）。tall なら R を 262 にして LINE の bit 8 を通す。"""

    def __init__(self, rng, tall=False):
        if tall:
            self.L, self.R, self.hs = 16, 262, 4
        else:
            self.L = 2 * rng.randrange(20, 40)
            self.R = rng.randrange(12, 24)
            self.hs = 2 * rng.randrange(2, 6)
        self.vs = rng.randrange(1, 4)
        self.disp = {}
        for r in range(self.R):
            if self.vs + 1 <= r < self.R - 2 and rng.random() < 0.8:
                a = 2 * rng.randrange(self.hs // 2 + 1, self.L // 2 - 2)
                self.disp[r] = (a, 2 * rng.randrange(a // 2 + 1, self.L // 2))

    def pins(self, n):
        r, d = divmod(n % (self.L * self.R), self.L)
        a, b = self.disp.get(r, (0, 0))
        return r, d, d >= self.hs, r >= self.vs, a <= d < b


def run_sync(pals, rng, frames=3, tall=False):
    fr = Frame(rng, tall)
    viq = vl.Regs(pals['VIQ'])
    viq.q = {k: rng.random() < 0.5 for k in viq.q}
    vsy = vl.Regs(pals['VSY'])
    vsy.q = {k: rng.random() < 0.5 for k in vsy.q}
    line = rng.randrange(256)                        # 74LS163×2
    k = 0                                            # 参照：HSYNC の終わりからの数
    seen = [False] * fr.R                            # 参照：ラスタに DISP1 があったか
    vb_ref = None
    errors = []
    n_cmp = 0
    total = fr.L * fr.R * frames
    for n in range(total):
        r, d, hsync, vsync, disp1 = fr.pins(n)
        hsp = viq.q['HSP']
        lrco = line == 255 and hsp
        env = {'HSYNC': hsync, 'VSYNC': vsync, 'DISP1N': not disp1, 'LRCO': lrco}
        if not viq.q['CLRN']:
            line_n = 0
        elif hsp:
            line_n = (line + 1) & 255
        else:
            line_n = line
        viq.q = viq.next(env)
        vsy.q = vsy.next(env)
        line = line_n
        # 参照
        if d == 0:
            prev = (r - 1) % fr.R
            vbe_ref = vb_ref is not None and not vb_ref and not seen[prev]
            vb_ref = not seen[prev]
            seen[r] = False
        else:
            vbe_ref = False
        seen[r] = seen[r] or disp1
        k = min(15, k + 1) if hsync else 0
        if n < fr.L * fr.R + fr.L:
            continue                                 # 最初のフレームは電源投入の値が抜けるまで
        n_cmp += 1
        want_line = (r if d >= 1 else r - 1) % fr.R
        got_line = line | (int(viq.q['L8']) << 8)
        checks = (
            ('LINE', got_line, want_line),
            ('VB', viq.q['VB'], vb_ref),
            ('VBE', not viq.q['VBEN'], vbe_ref),
            ('CSYNC', vsy.q['CSYNC'], hsync == vsync),
            ('BFP', not vsy.q['BFPN'], hsync and vsync and 2 <= k < 15),
            ('PCP', not vsy.q['PCPN'], hsync and vsync and 6 <= k < 15),
        )
        for name, got, want in checks:
            if got != want:
                errors.append(f'ラスタ {r} ドット {d}：{name} {got}、規則 {want}')
    return n_cmp, errors


def check_sync(pals, rng, runs=12):
    n = 0
    errors = []
    for i in range(runs):
        c, e = run_sync(pals, rng, tall=i == 0)
        n += c
        errors += [f'run {i}：{x}' for x in e[:5]]
    return n, errors


# ---------------------------------------------------------------- パレットの書込みと写し（§08）

BERR_EDGES = 2 * vl.BERR_CLOCKS
LINE_EDGES = (280, 330)          # 試験のラインの長さ（16 MHz の縁。実機は約 1,018）
HSYNC_EDGES = 78                 # HSYNC の L の長さ（26 ドット）
# 待ちの上限（クロック）：DIRECT の書込みの S4（q2）の直前に ARM が立つと、2 縁後の q0 で写しが始まり、
# その 66 縁後に受け、5 縁後に DK、2 縁後に DTACK
W_PALETTE = 37


class Cpu:
    """68000 のバスサイクルの並び。S0 の縁 e0（偶数）。種類：パレットの語の書込み（pw）・バイトの書込み（pb）・
    読出し（pr。答えずにバスエラー）、ほかの窓のアクセス（other）、AS を出さない内部の動作（idle）。"""

    KINDS = (('pw', 40), ('pb', 2), ('pr', 2), ('other', 30), ('idle', 26))

    def __init__(self, rng, kinds=None, late=None):
        self.rng = rng
        self.kinds = kinds or self.KINDS
        self.late_p = late
        self.e0 = 0
        self.prev = None                             # 前のサイクルの AS が遅れて戻るなら（AS、PSEL、書込み）
        self.direct = False
        self.new(0)

    def new(self, e0):
        rng = self.rng
        self.e0 = e0
        self.kind = rng.choices([k for k, _ in self.kinds], [w for _, w in self.kinds])[0]
        self.late = rng.random() < 0.5 if self.late_p is None else self.late_p
        self.addr = rng.randrange(16)
        self.data = rng.randrange(1 << 16)
        self.write = self.kind in ('pw', 'pb') or (self.kind == 'other' and rng.random() < 0.5)
        self.dtack = None                            # DTACK を認めた奇数の縁
        if self.kind in ('other', 'idle'):
            self.end = e0 + 2 * (4 + rng.randrange(3))
        elif self.kind in ('pb', 'pr'):
            self.end = e0 + BERR_EDGES
        else:
            self.end = None
        if self.kind == 'idle' and rng.random() < 0.05:
            self.direct = not self.direct            # PAL_CTRL の書込みの代わり（サイクルの間だけ変わる）

    @property
    def palette(self):
        return self.kind in ('pw', 'pb', 'pr')

    def pins(self, n):
        """偶数の縁 n の（AS が L、PSEL、R/W が L）。"""
        e0 = self.e0
        if n == e0:
            return self.prev if self.prev is not None else (False, False, False)
        if n == e0 + 2 or self.kind == 'idle':
            return False, False, False
        return True, self.palette, self.write

    def finish(self, n):
        """縁 n で終わるなら次のサイクルへ。"""
        if self.end is not None and n >= self.end:
            late = self.late and self.kind != 'idle'
            self.prev = (True, self.palette, self.write) if late else None
            self.new(self.end)


class PaletteRef:
    """参照の算法（エミュレータの video.rs・console.rs と同じ規則。16 MHz の縁 n の後の値）：
    - HSYNC の立下りを見た縁（HS1 が L になった次の縁）の後の最初の q0 の縁で、CPU の書込みが進んでいなければ
      写しを始める（s）。16 スロットで、スロット k の q2〜q3 に表の k へ裏の k を写す。s＋64 で終わる。
    - CPU の書込み（偶数の縁で AS・PSEL・R/W が L）は、写しの印（ARM）が立ってから写しの終わり（s＋64）までを
      除いて受ける（g）。g〜g＋1 が裏の WE。ふつうは g＋1 で DK。DIRECT なら g＋1〜g＋4 が FS、g＋3 が表の WE、
      g＋5 で DK。DK は AS の戻りを偶数の縁で見て戻し、戻すまで次を受けない。"""

    def __init__(self):
        self.arm = False
        self.copy = None             # 写しを始めた縁
        self.g = None                # 受けた書込みの縁
        self.direct = False
        self.dk = False
        self.wf_prev = False

    def edge(self, n, as_, psel, write, hs_fall, direct):
        even = n % 2 == 0
        q = n % 4
        copying = self.copy is not None
        busy = self.g is not None
        cp_before = copying
        wf_before = self.wf_prev
        if copying and n == self.copy + 64:
            self.copy = None
        start = q == 0 and self.arm and not copying and not busy
        grant = even and as_ and psel and write and not copying and not busy and not self.arm
        self.arm = hs_fall or (self.arm and not start)
        if start:
            self.copy = n
        if busy and self.dk and even and not as_:
            self.g = None
            self.dk = False
        if grant:
            self.g, self.direct = n, direct
        g = self.g
        if g is not None and n == g + (5 if self.direct else 1):
            self.dk = True
        wb = g is not None and g <= n <= g + 1
        fs = self.copy is not None or (g is not None and self.direct and g + 1 <= n <= g + 4)
        wf = (cp_before and q == 2) or (g is not None and self.direct and n == g + 3)
        self.wf_prev = wf
        return {'CP': self.copy is not None, 'WB': wb, 'FS': fs, 'WF': wf, 'DK': self.dk, 'TK': wf_before,
                'ARM': self.arm}


def vpc_state(q):
    return {'CP': q['CP'], 'WB': not q['WBN'], 'FS': not q['FSN'], 'WF': not q['WFN'], 'DK': not q['DKN'],
            'TK': q['TK'], 'ARM': not q['ARMN']}


def run_palette(pals, rng, edges=20000, use_ref=True, kinds=None, late=None):
    """返す値：（CPU の語の書込み、写し、最大の待ち（クロック）、誤り）。kinds・late でバスサイクルの種類の重みと
    AS の戻りの遅れを決められる（パレットの書込みを続けて写しを待たせる試験）。"""
    vpc = vl.Regs(pals['VPC'])
    vpc.q = {'HS2': True, 'ARMN': True, 'CP': False, 'WBN': True, 'FSN': True, 'WFN': True, 'DKN': True,
             'TK': False}
    ref = PaletteRef()
    cpu = Cpu(rng, kinds, late)
    cnt = 0                                          # 74LS163（写しの番地）
    back = [0] * 16
    front = [0] * 16
    hs1 = True
    t_fall = rng.uniform(100, 300) * P
    t_rise = t_fall + HSYNC_EDGES * P
    copies = []                                      # [始めた縁, 写した番地の並び]
    falls = []                                       # HS2·/HS1 を見た縁
    writes = 0
    max_wait = 0
    errors = []
    for n in range(edges):
        t = n * P
        if t >= t_rise:
            t_fall += rng.randrange(*LINE_EDGES) * P + rng.uniform(0, P)
            t_rise = t_fall + HSYNC_EDGES * P
        even = n % 2 == 0
        if even:
            as_, psel, write = cpu.pins(n)
        else:
            as_, psel, write = (rng.random() < 0.5 for _ in range(3))
        cur = vpc_state(vpc.q)
        crco = cnt == 15 and cur['TK']
        hs_fall = vpc.q['HS2'] and not hs1
        env = {'ASN': not as_, 'PSELN': not psel, 'RW': not write, **vl.phase_pins(n), 'HS1': hs1,
               'CRCO': crco, 'DIRECT': cpu.direct}
        nxt = vpc.next(env)
        # 番地（74LS157）とパレット：今の縁の前の値で、WE の間（この縁まで）の書込みを終える
        ba = cnt if cur['CP'] else cpu.addr
        if cur['WB'] and not cur['CP']:
            back[ba] = cpu.data & 0x0FFF
        if cur['WF']:
            if not cur['FS']:
                errors.append(f'縁 {n}：FS のない表の WE')
            front[ba] = back[ba]
            if cur['CP'] and copies:
                copies[-1][1].append(ba)
        # 74LS163：/CLR＝CP、ENP＝CP、ENT＝TK
        cnt = 0 if not cur['CP'] else (cnt + 1) & 15 if cur['TK'] else cnt
        vpc.q = nxt
        new = vpc_state(vpc.q)
        if hs_fall:
            falls.append(n)
        if new['CP'] and not cur['CP']:
            copies.append([n, []])
        if new['WB'] and (cur['CP'] or new['CP']):
            errors.append(f'縁 {n}：写しと書込みが重なる')
        if new['WB'] and not cur['WB'] and cur['ARM']:
            errors.append(f'縁 {n}：写しの印（ARM）の間に書込みを受けた')
        if use_ref:
            want = ref.edge(n, as_ if even else False, psel if even else False, write if even else False,
                            hs_fall, cpu.direct)
            if new != want:
                diff = {k: (new[k], want[k]) for k in new if new[k] != want[k]}
                errors.append(f'縁 {n}（q{n % 4}、CPU {cpu.kind} e0 {cpu.e0}）：PAL と参照が違う {diff}')
                break
        # 68000：DTACK は奇数の縁で、その前の偶数の縁の後の DK（VDC が語と AS で門をする。DK は奇数の縁でしか
        # 立たないので、立った縁の 2 縁後に見る）
        if cpu.kind == 'pw' and cpu.dtack is None and not even and n >= cpu.e0 + 7 and cur['DK']:
            cpu.dtack = n
            cpu.end = n + 3
            writes += 1
            max_wait = max(max_wait, (n - (cpu.e0 + 5)) // 2)
            if back[cpu.addr] != cpu.data & 0x0FFF:
                errors.append(f'縁 {n}：裏に書込みが入っていない')
            if cpu.direct and front[cpu.addr] != back[cpu.addr]:
                errors.append(f'縁 {n}：DIRECT の書込みが表に入っていない')
        if cpu.kind == 'pw' and cpu.dtack is None and n > cpu.e0 + BERR_EDGES:
            errors.append(f'縁 {n}：パレットの書込みに DTACK が来ない')
            cpu.end = n
        hs1 = not (t_fall <= t < t_rise)
        cpu.finish(n + 1)
    # 写し：16 語を 0 から順に、HSYNC の立下りを見た後の最初の q0（書込みが進んでいなければ）
    for s, done in copies[:-1]:
        if done != list(range(16)):
            errors.append(f'縁 {s} の写し：番地 {done}')
        h = max((f for f in falls if f < s), default=None)
        if h is None or s - h > 4 + BERR_EDGES + 8:
            errors.append(f'縁 {s} の写し：HSYNC の立下りを見た縁 {h}')
    if len(copies) < len(falls) - 1:
        errors.append(f'写し {len(copies)} 回、HSYNC の立下り {len(falls)} 回')
    return writes, len(copies), max_wait, errors


def check_palette(pals, rng, runs=8, edges=20000, use_ref=True):
    writes = copies = wait = 0
    errors = []
    for i in range(runs):
        w, c, m, e = run_palette(pals, rng, edges, use_ref)
        writes += w
        copies += c
        wait = max(wait, m)
        errors += [f'run {i}：{x}' for x in e[:5]]
    return writes, copies, wait, errors


# ---------------------------------------------------------------- 組合せと VPR（§07、§08）

VDC_INPUTS = ('VWINN', 'Z2', 'A6', 'A5', 'A4', 'A3', 'A2', 'A1', 'ASN', 'RW', 'UDSN', 'LDSN', 'DKN')


def vdc_intent(e):
    win = not e['VWINN'] and e['Z2'] and not e['A6']
    word = not e['UDSN'] and not e['LDSN']
    as_ = not e['ASN']
    off = sum(int(e[f'A{i}']) << i for i in range(1, 6))
    rw, dk = e['RW'], not e['DKN']
    acc = win and as_ and word
    # 書込みの DTACK（PAL_CTRL・VIDEO_IRQ・LINE・LINE_CMP）は入力の部の WQ と 74S03（tools/input）。VDC は
    # 読出しの IODTKN とパレットの書込みの PDTKN を、互いに重ならない許可で同じ線に出す
    return {
        'PSELN': (not (win and off < 0x20), True),
        'IODTKN': (not (off in (0x22, 0x24)), acc and rw),
        'PDTKN': (not dk, acc and not rw and off < 0x20),
        'LRDN': (not (acc and rw and off == 0x24), True),
        'IRDN': (not (acc and rw and off == 0x22), True),
        'RDN': (not (acc and rw and off in (0x22, 0x24)), True),
        'CMPCKN': (not (acc and not rw and off == 0x26), True),
        'RWSN': (not (acc and not rw and off in (0x20, 0x22)), True),
    }


def check_vdc(pals):
    errors = []
    pal = pals['VDC']
    for v in range(1 << len(VDC_INPUTS)):
        e = {k: bool(v >> i & 1) for i, k in enumerate(VDC_INPUTS)}
        got = pal_comb(pal, e)
        for k, (val, oe) in vdc_intent(e).items():
            g = got[k]
            if g[1] != oe or (oe and g[0] != val):
                errors.append(f'VDC {k}：入力 {v:04X}、{g}、意図 {(val, oe)}')
    return errors


def check_vrd(pals):
    errors = []
    pal = pals['VRD']
    names = ('RDN', 'IRDN', 'L8', 'VB', 'HB', 'HBLPN', 'VBLPN')
    for v in range(1 << len(names)):
        e = {k: bool(v >> i & 1) for i, k in enumerate(names)}
        got = pal_comb(pal, e)
        on = not e['RDN']
        if e['IRDN']:
            want = int(e['L8']) << 8
        else:
            want = (int(e['VB']) << 15) | (int(e['HB']) << 14) | (int(not e['HBLPN']) << 9) | \
                (int(not e['VBLPN']) << 8)
        for b in range(8, 16):
            g = got[f'D{b}']
            if g[1] != on or (on and g[0] != bool(want >> b & 1)):
                errors.append(f'VRD D{b}：入力 {v:02X}、{g}')
    return errors


def check_fad(pals):
    errors = []
    pal = pals['FAD']
    names = ('Q0', 'Q1', 'Q2', 'Q3', 'C2', 'BLINK1', 'BA0', 'BA1', 'BA2', 'BA3', 'FSN')
    for v in range(1 << len(names)):
        e = {k: bool(v >> i & 1) for i, k in enumerate(names)}
        got = pal_comb(pal, e)
        fa = sum(int(got[f'FA{i}'][0]) << i for i in range(4))
        q = v & 15
        ba = v >> 6 & 15
        if not e['FSN']:
            want = ba
        else:
            want = q ^ (15 if e['C2'] else 0)
            if e['BLINK1']:
                want &= 7
        if fa != want:
            errors.append(f'FAD：入力 {v:03X}、FA {fa}、意図 {want}')
    return errors


def check_vpr_hazard(pals):
    """書込みの終わり（RWSN が L から H）で、EN・DIRECT の次の値の和積が、データが変わらない間はひげを出さないか
    （取込みの項が落ちる前に保持の項が立つよう、両側で立つ項があるか）。"""
    pal = pals['VPR']
    outs = pal.outputs()
    errors = []
    for name, a1, dbit in (('EN0', True, 'D0'), ('EN1', True, 'D1'), ('EN2', True, 'D2'), ('DIRECT', False, 'D0')):
        eq = outs[name]
        # 書込みでデータ 0 を取り込んだ後（ピンは 0、和積は 1）。RWSN だけが替わる
        on = []
        for rwsn in (False, True):
            env = {k: False for k in pal.inputs() + pal.feedback()}
            env.update({'RSTN': True, 'A1': a1, dbit: False, name: False, 'RWSN': rwsn})
            on.append({i for i, term in enumerate(eq.terms) if all(env[n] == pos for n, pos in term)})
        if not on[0] or not on[1] or not (on[0] & on[1]):
            errors.append(f'VPR {name}：RWSN の替わりで和積がひげを出しうる（{on}）')
    return errors


def run_vpr(pals, rng, edges=8000):
    """VPR を、乱数の書込み（RWSN が L の 3〜6 縁）と出来事（VBE の 3 縁、HB の立上り、LINE の一致）で回す。
    出来事は重ねない。出来事の後ごとに、エミュレータの write_irq と同じ規則の参照と比べる。"""
    vpr = pals['VPR']
    regs = vl.Regs(vpr)
    regs.q = {k: rng.random() < 0.5 for k in regs.q}
    en, direct, pend = 0, False, 0                   # pend：bit 8 VBL、bit 9 HBL
    hb = hbq = True
    act = None
    rst = 3                                          # 電源投入の RESET
    errors = []
    writes = 0
    for n in range(edges):
        if act is None and rst == 0 and rng.random() < 0.15:
            r = rng.random()
            if r < 0.55:
                act = ['w', rng.random() < 0.7, rng.randrange(1 << 16), rng.randrange(3, 7)]
            elif r < 0.75:
                act = ['v', 3]
            else:
                act = ['h', 1]
                hb = not hb
        a1, d = rng.random() < 0.5, rng.randrange(1 << 16)
        writing = act is not None and act[0] == 'w'
        if writing:
            a1, d = act[1], act[2]
        vbe = act is not None and act[0] == 'v'
        eq = rng.random() < 0.5
        env = {'RWSN': not writing, 'A1': a1, **{f'D{b}': bool(d >> b & 1) for b in (0, 1, 2, 8, 9)},
               'VBEN': not vbe, 'HB': hb, 'HBQ': hbq, 'EQN': not eq, 'RSTN': rst == 0}
        q = regs.q
        cur_en = int(q['EN0']) | int(q['EN1']) << 1 | int(q['EN2']) << 2
        # 参照
        if rst:
            en, direct, pend = 0, False, 0
        else:
            if vbe and cur_en & 1:
                pend |= 0x100
            if hb and not hbq and cur_en & 2 and (not cur_en & 4 or eq):
                pend |= 0x200
        regs.q = regs.next(env)
        hbq = hb
        if rst:
            rst -= 1
        if act is not None:
            act[-1] -= 1
            if act[-1] == 0:
                if act[0] == 'w':
                    writes += 1
                    if a1:
                        en = d & 7
                        pend &= ~(d & 0x300)
                        if not en & 1:
                            pend &= ~0x100
                        if not en & 2:
                            pend &= ~0x200
                    else:
                        direct = bool(d & 1)
                act = None
        if act is None and not rst:
            q = regs.q
            got = (int(q['EN0']) | int(q['EN1']) << 1 | int(q['EN2']) << 2, q['DIRECT'],
                   (int(not q['VBLPN']) << 8) | (int(not q['HBLPN']) << 9))
            if got != (en, direct, pend):
                errors.append(f'縁 {n}：VPR {got}、規則 {(en, direct, pend)}')
                en, direct, pend = got
            irq = pal_comb(vpr, {**env, **regs.q})
            for pin, bit in (('IRQ1N', 0x100), ('IRQ2N', 0x200)):
                val, oe = irq[pin]
                if oe != bool(pend & bit) or (oe and val):
                    errors.append(f'縁 {n}：{pin} {irq[pin]}、保留 {pend:03X}')
    return writes, errors


def check_vpr(pals, rng, runs=6):
    n = 0
    errors = []
    for i in range(runs):
        c, e = run_vpr(pals, rng)
        n += c
        errors += [f'run {i}：{x}' for x in e[:5]]
    return n, errors


# ---------------------------------------------------------------- 時間の予算（§09）

TIMES = dict(vl.TIMES)
TIMES.update({
    # ACRTC：AS↓（U85 p.325 図T-9。値は台帳になく、ほかのメモリの出力と同じ 70 とした [V]）、DISP・CUD・VSYNC
    # （HSYNC と同じ 70 とした [V]）
    'ASD': 70.0, 'DISPD': 70.0,
    # 74S74 [D TITTL81]（PRE→Q、CLK→Q）、74S00
    'S74_PRE': 6.0, 'S74_CQ': 9.0, 'S00': 5.0,
    # 74LS377 [D TITTL81 p.7-483]、74LS194A [p.7-321]、74LS169A [p.7-231、7-232]、74LS163A [p.7-198、7-199]、
    # 74LS374 [p.7-474]、74LS157 [p.7-185]
    'LS377_TSU': 20.0, 'LS377_EN': 25.0, 'LS377_TH': 5.0,
    'LS194_CQ': 26.0, 'LS194_TSU': 20.0, 'LS194_MODE': 30.0,
    'LS169_CQ': 23.0, 'LS169_RCO': 35.0, 'LS169_LOAD': 25.0,
    'LS163_CQ': 27.0, 'LS163_RCO': 35.0, 'LS163_ENT_RCO': 14.0, 'LS163_TSU': 20.0,
    'LS374_CQ': 28.0, 'LS374_TSU': 20.0, 'LS374_PZ': 28.0,
    'LS157_DATA': 18.0, 'LS157_SEL': 27.0,
    # Am27LS03（74LS189 の替わり）[D AMDMEM84 p.3-27]：番地→出力 55、WE↑→出力 30、データのセットアップ 45、
    # WE の幅 45、番地のセットアップ・保持 0、データの保持 0
    'RAM_AA': 55.0, 'RAM_WR': 30.0, 'RAM_DS': 45.0, 'RAM_WP': 45.0,
    # 68000：S3 の立下り → 書込みのデータ（tCLDO 70 とした。台帳に未記載 [V]）、DTACK の非同期の入力の
    # セットアップ（tASI 20）、AS・DS（tCHSL 60）。S2 → R/W は vl.TIMES の CHRL
    'CLDO': 70.0, 'ASI': 20.0, 'CHSL': 60.0,
})


def budget():
    """（記号、経路、使える時間、遅れ）。映像の側はメモリサイクルの頭の立上り（φ0）か DCK の縁から、CPU の側は
    書いた縁から（ns）。tCO の最小は 0 とする。"""
    t = TIMES
    T = TAU
    tco = t['V_TCO']
    rows = [
        # ---- 表示の読出し（DCK、74S74、74LS377×2、74LS194×4、74LS169、74S00、VLD）
        ('o_dck', 'P1（VTM、tCO）→ 74S74（21.47727 MHz の立上り、tSU）。DCK は φ3・φ7 で立ち上がる',
         T - t['S74_TSU'], tco),
        ('o_as', 'AS↓（2CLK↓＋tASD）→ 74S244（ASVB。DR-203）→ 74S74 の PRE → AV → VLD（φ3 の DCK、tSU）',
         3 * T - t['PAL_TSU'], tco + t['ASD'] + t['S244_DATA'] + t['S74_PRE']),
        ('o_pins', 'DRAW・MRD・HSYNC・DISP・CUD（2CLK↓＋70）→ VLD・VIQ・VSY・74LS175（φ3 の DCK、tSU）',
         3 * T - max(t['PAL_TSU'], t['LS175_TSU']), tco + max(t['HSD'], t['DISPD'], t['MRDD'], t['DRWD'])),
        ('o_latch', '表示の読出し：DRAM（tRAC・tCAC）→ 74LS377（次の φ0 の COEN↑、tSU）',
         8 * T - t['LS377_TSU'], max(3 * T + tco + t['RAC'], 5 * T + tco + t['CAC'])),
        ('o_latch_hold', '74LS377 の保持：COEN↑＋tH ≦ Dout の保持（CAS↑ ＝ 次の φ1）',
         9 * T, 8 * T + tco + t['LS377_TH']),
        ('o_latch_en', 'VQ（φ3 の DCK＋74S74＋tCO）→ 74LS377 の /G（次の φ0 の COEN↑、tSU）',
         8 * T - t['LS377_EN'], 3 * T + t['S74_CQ'] + t['PAL_TCO']),
        ('o_load', '74LS377（COEN↑＋tCO）→ 74LS194 の A〜D（HSD＝3 の読込み ＝ 次の φ3 の DCK、tSU）',
         3 * T - t['LS194_TSU'], tco + t['LS377_CQ']),
        ('o_load_hold', '74LS194 の保持：HSD＝0 の読込み（φ7 の DCK）≦ 次の読出しの COEN↑（φ0）',
         T, t['S74_CQ']),
        ('o_mode', 'S0N（DCK＋tCO）・74LS169 の /RCO → 74S00 → 74LS194 の S0・S1、74LS169 の /LOAD（次の DCK、tSU）',
         4 * T - max(t['LS194_MODE'], t['LS169_LOAD']), max(t['PAL_TCO'], t['LS169_RCO']) + 2 * t['S00']),
        # ---- パレットの読出し（DCK）
        ('o_pixel', '画素：74LS194（DCK＋tCO）・74LS175 の C2 → FAD → 表のパレット（tAA）→ 74LS374（次の DCK、tSU）',
         4 * T - t['LS374_TSU'], max(t['LS194_CQ'], t['LS175_CQ']) + t['PAL_TPD'] + t['RAM_AA']),
        ('o_attr', '属性（中ほどの 2CLK↓＋tMAD）→ 74LS377（φ7 の DCK、tSU）', 3 * T - t['LS377_TSU'], tco + t['MAD']),
        ('o_attr_en', 'HSYNC↑（2CLK↓＋tHSD）→ 属性の 74LS377 の /G（次の φ3 の DCK、tSU）',
         3 * T - t['LS377_EN'], tco + t['HSD']),
        ('o_blank', 'B3N（DCK＋tCO）→ 74LS374 の /OE（tPZL）。同じ縁の画素とともに 1 ドットの中で替わる',
         4 * T, t['PAL_TCO'] + t['LS374_PZ']),
        # ---- 同期（DCK）
        ('o_line', 'HSP（DCK＋tCO）・下の 74LS163（CLK→RCO）→ 上の 74LS163 の ENT→RCO → VIQ の LRCO（次の DCK、tSU）',
         4 * T - t['PAL_TSU'], max(t['PAL_TCO'] + t['LS163_ENT_RCO'], t['LS163_RCO']) + t['LS163_ENT_RCO']),
        ('o_line_en', 'HSP・CLRN（DCK＋tCO）→ 74LS163 の ENP・ENT・/CLR（次の DCK、tSU）',
         4 * T - t['LS163_TSU'], t['PAL_TCO']),
        # ---- パレットの書込み（C16）
        ('p_as', 'AS（S2＋t_div＋tCHSL）→ VPC（S4 の縁、tSU）', 2 * P - t['PAL_TSU'], t['T_DIV'] + t['CHSL']),
        ('p_psel', '番地（S1＋t_div＋tCLAV）→ 74S244（LA）→ VDC の PSEL → VPC（S4 の縁、tSU）', 3 * P - t['PAL_TSU'],
         t['T_DIV'] + t['CLAV'] + t['LA_BUF'] + t['PAL_TPD']),
        ('p_rw', 'R/W（S2＋t_div＋tCHRL）→ VPC（S4 の縁、tSU）', 2 * P - t['PAL_TSU'], t['T_DIV'] + t['CHRL']),
        ('p_hs1', 'HS1（74S74、C16＋tCO。D は 74S244 で緩衝した HSYNC）→ VPC（次の縁、tSU）。残りが準安定の解ける時間',
         P - t['PAL_TSU'], t['S74_CQ']),
        ('p_wb_width', '裏の WE の幅（g＋tCO から g＋2＋tCO）', 2 * P - t['PAL_TCO'], t['RAM_WP']),
        ('p_wf_width', '表の WE の幅（1 縁）', P - t['PAL_TCO'], t['RAM_WP']),
        ('p_wb_data', 'CPU の書込みのデータ（S3 の立下り＋t_div＋tCLDO）→ 裏（WE↑ ＝ S4 の 2 縁後、tDS）',
         3 * P - t['RAM_DS'], t['T_DIV'] + t['CLDO']),
        ('p_copy_data', '写し：74LS163（q0＋tCO）→ 74LS157 → 裏（tAA）→ 表（WE↑ ＝ q3、tDS）',
         3 * P - t['RAM_DS'], t['LS163_CQ'] + t['LS157_DATA'] + t['RAM_AA']),
        ('p_copy_sel', '写しの始まり：CP（s＋tCO）→ 74LS157 の選択 → 裏（tAA）→ 表（WE↑ ＝ s＋3、tDS）',
         3 * P - t['RAM_DS'], t['PAL_TCO'] + t['LS157_SEL'] + t['RAM_AA']),
        ('p_copy_addr', '写し：74LS163（q0＋tCO）→ 74LS157 → FAD → 表の番地（WE↓ ＝ q2、tAS 0）',
         2 * P, t['LS163_CQ'] + t['LS157_DATA'] + t['PAL_TPD']),
        ('p_direct_data', 'DIRECT：裏の WE↑（g＋2＋tCO）→ 裏の出力（tWR）→ 表（WE↑ ＝ g＋4、tDS）',
         2 * P - t['RAM_DS'], t['PAL_TCO'] + t['RAM_WR']),
        ('p_direct_addr', 'DIRECT：FS（g＋1＋tCO）→ FAD → 表の番地（WE↓ ＝ g＋3、tAS 0）', 2 * P,
         t['PAL_TCO'] + t['PAL_TPD']),
        ('p_addr_hold', '表の番地の保持：WE↑（縁＋tCO）≦ FS・番地の戻り（1 縁後）', P, t['PAL_TCO']),
        ('p_crco', '74LS163 の RCO（数え：C16＋CLK→RCO、TK：C16＋tCO＋ENT→RCO）→ VPC の CRCO（次の縁、tSU）',
         P - t['PAL_TSU'], max(t['LS163_RCO'], t['PAL_TCO'] + t['LS163_ENT_RCO'])),
        ('p_tk', 'CP・TK（C16＋tCO）→ 74LS163 の /CLR・ENP・ENT（次の縁、tSU）', P - t['LS163_TSU'], t['PAL_TCO']),
        ('p_dtack', 'DK（奇数の縁＋tCO）→ VDC（PDTKN）→ DTACK → 68000（2 縁後の立下り、tASI）', 2 * P - t['ASI'],
         t['PAL_TCO'] + t['PAL_TPD']),
        # 68000 の縁から 68000 の縁までなので t_div は打ち消す（tools/input の r_dtack と同じ）
        ('p_rd_dtack', 'VIDEO_IRQ・LINE の読出し：AS（S2＋tCHSL）→ ADEC0 → 74LS138（VWINN）→ VDC（IODTKN）'
         '→ 74S11 → 68000（S4 の立下り、tASI）。書込みの DTACK は入力の部の WQ（tools/input の w_dtack）',
         3 * P - t['ASI'], t['CHSL'] + 25.0 + 38.0 + t['PAL_TPD'] + 7.5),
        ('p_cmp', 'LINE_CMP・VPR の書込みの終わり：CMPCKN・RWSN の戻り（DS↑＋VDC）が、データの替わり（DS↑＋tSHDO）より先',
         t['SHDO'], t['PAL_TPD']),
    ]
    return rows


def check_budget():
    return [f'{k}：使える {a:.1f}、遅れ {d:.1f}' for k, _, a, d in budget() if a - d < 0]


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--budget', action='store_true', help='時間の予算の表を出す')
    args = ap.parse_args(argv)
    if args.budget:
        for key, _, avail, delay in budget():
            print(f'{key:14s} avail {avail:7.1f}  delay {delay:7.1f}  margin {avail - delay:6.1f}')
        return 0
    pals = vl.load()
    rng = random.Random(args.seed)
    bad = 0

    def show(errs):
        for e in errs[:10]:
            print('  ', e.encode('ascii', 'backslashreplace').decode())

    n, c, s, errs = check_pixels(pals, rng)
    print(f'pixels: {n} dots, {c} compared, {s} shown, {len(errs)} errors')
    show(errs)
    bad += len(errs)
    n, errs = check_sync(pals, rng)
    print(f'sync: {n} dots compared, {len(errs)} errors')
    show(errs)
    bad += len(errs)
    w, cp, wait, errs = check_palette(pals, rng)
    print(f'palette: {w} word writes, {cp} copies, max wait {wait} clocks (bound {W_PALETTE}), {len(errs)} errors')
    show(errs)
    bad += len(errs) + (wait > W_PALETTE)
    for name, f in (('vdc', check_vdc), ('vrd', check_vrd), ('fad', check_fad), ('vpr hazard', check_vpr_hazard)):
        errs = f(pals)
        print(f'{name}: {len(errs)} errors')
        show(errs)
        bad += len(errs)
    n, errs = check_vpr(pals, rng)
    print(f'vpr: {n} writes, {len(errs)} errors')
    show(errs)
    bad += len(errs)
    errs = check_budget()
    print(f'budget: {len(budget())} paths, {len(errs)} errors')
    show(errs)
    bad += len(errs)
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
