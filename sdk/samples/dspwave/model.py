"""SAMPLE 11 の DSP のプログラム（wave.dsp）と、ビットまで同じ Python のモデル。

wave.dsp の命令の並びを、TMS32010 の整数の計算（台帳 docs/parts/TMS32010.md §4。累算器 32 bit、SOVM で
加減算を飽和、積は 16×16、SACH は (ACC << s) の上位 16 bit）のとおりに写した。表（掃引の値 p → 係数）も
ここで作り、build.py が wave.dsp の表（tables.inc）に書く。

標本 1 つごとに、位相 IDX（0〜255。波形 RAM の 1 頁の番地）の値を 1 つ作る：
  FILTER  のこぎり波 S を 2 極の共振の低域通過（Chamberlin の状態変数の形）に通し、低域の出力を 1.5 倍する
  PWM     IDX が幅 PW より小さければ ＋A、そうでなければ −A
  FOLD    三角波に利得 G を掛け、±1 を超えた分を折り返す（周期 4 の三角の関数）
出力は 8 bit の符号なし u（1〜255。0 は DOC のオシレータを止める印なので 1 にする）と、DAC の語 u·257。
"""

import math

TABLE_LEN = 256
MODE_FILTER, MODE_PWM, MODE_FOLD = 0, 1, 2
MODE_COUNT = 3
MODE_NAMES = ("FILTER", "PWM", "FOLD")

# 表と定数 [P]（エージェントが決めた。要見直し）
H_MIN, H_MAX = 1.0, 40.0        # FILTER の遮断（倍音の番号）。p＝0 で基音、255 で 40 倍音
Q_DAMP = 0.35                   # FILTER の減衰 q（共振の Q は約 1/q）
PW_MIN, PW_MAX = 4, 251         # PWM の幅（256 標本のうち High の数）
GAIN_MIN, GAIN_MAX = 1.0, 7.4   # FOLD の利得
PULSE = 24576                   # PWM の振幅（Q15 の 0.75）

M32 = 0xFFFFFFFF
MAX32, MIN32 = 0x7FFFFFFF, -0x80000000


def s16(v):
    v &= 0xFFFF
    return v - 0x10000 if v & 0x8000 else v


def s32(v):
    v &= M32
    return v - 0x100000000 if v & 0x80000000 else v


# ---------------------------------------------------------------------------
# 表

def cutoff(p):
    """p → FILTER の遮断（倍音の番号）。指数で掃引する。"""
    return H_MIN * (H_MAX / H_MIN) ** (p / 255)


def table_f(p):
    """Chamberlin の係数 F＝2 sin(π fc/fs)（Q15）。fs は 1 周期の標本の数 256。"""
    return round(2 * math.sin(math.pi * cutoff(p) / TABLE_LEN) * 32768)


def table_pw(p):
    return PW_MIN + round(p * (PW_MAX - PW_MIN) / 255)


def table_gain(p):
    """FOLD の利得（Q12）。"""
    return round(GAIN_MIN * (GAIN_MAX / GAIN_MIN) ** (p / 255) * 4096)


TAB_F = [table_f(p) for p in range(256)]
TAB_PW = [table_pw(p) for p in range(256)]
TAB_GAIN = [table_gain(p) for p in range(256)]
QD = round(Q_DAMP * 32768)


# ---------------------------------------------------------------------------
# TMS32010 の累算器（SOVM）

class Acc:
    """累算器と積の小さな模型。saturated は飽和した回数（設計では 0 のはず）。"""

    def __init__(self):
        self.v = 0
        self.p = 0
        self.t = 0
        self.saturated = 0

    def _set(self, r):
        if r > MAX32:
            self.saturated += 1
            r = MAX32
        elif r < MIN32:
            self.saturated += 1
            r = MIN32
        self.v = r

    def lac(self, d, sh=0):
        self.v = s32(s16(d) << sh)

    def add(self, d, sh=0):
        self._set(self.v + s32(s16(d) << sh))

    def sub(self, d, sh=0):
        self._set(self.v - s32(s16(d) << sh))

    def apac(self):
        self._set(self.v + self.p)

    def spac(self):
        self._set(self.v - self.p)

    def lt(self, d):
        self.t = s16(d)

    def mpy(self, d):
        d = s16(d)
        self.p = -0x40000000 if self.t == -0x8000 and d == -0x8000 else self.t * d

    def sach(self, sh=0):
        return s16(((self.v & M32) << sh & M32) >> 16)

    def sacl(self):
        return s16(self.v)

    def abs(self):
        if self.v < 0:
            self.v = -self.v
            if self.v > MAX32:
                self.v = MAX32

    def and_(self, d):
        self.v = (self.v & M32) & (d & 0xFFFF)


# ---------------------------------------------------------------------------
# DSP

class Dsp:
    """wave.dsp の状態と、1 標本の処理。"""

    def __init__(self):
        self.a = Acc()
        self.idx = 0
        self.l = self.b = self.h = 0
        self.mode = MODE_FILTER
        self.count = 0
        self.set_param(0)
        self.peak_state = 0             # FILTER の状態（L・B・H）の絶対値の最大
        self.state_saturated = 0        # FILTER の状態の計算で飽和した回数（0 のはず）

    def set_param(self, p):
        self.param = p
        self.f = TAB_F[p]
        self.pw = TAB_PW[p]
        self.gain = TAB_GAIN[p]

    def set_mode(self, m):
        self.mode = m

    def _filter(self):
        a = self.a
        a.lac(self.idx, 6)
        a.sub(128, 6)
        s = a.sacl()                            # (IDX−128)·64：±0.25
        a.lt(self.b)
        a.mpy(self.f)
        a.lac(self.l, 15)
        a.apac()
        self.l = a.sach(1)                      # L += F·B
        a.mpy(QD)
        a.lac(s, 15)
        a.spac()
        a.sub(self.l, 15)
        self.h = a.sach(1)                      # H = S − L − q·B
        a.lt(self.h)
        a.mpy(self.f)
        a.lac(self.b, 15)
        a.apac()
        self.b = a.sach(1)                      # B += F·H
        self.peak_state = max(self.peak_state, abs(self.l), abs(self.b), abs(self.h))
        self.state_saturated = a.saturated      # ここまで（状態の計算）の飽和は設計で起きない
        a.v = 0
        a.add(self.l, 15)
        a.add(self.l, 15)
        a.add(self.l, 15)
        return a.sach()                         # Y = 1.5L（はみ出せば飽和で切る）

    def _pwm(self):
        return PULSE if self.idx < self.pw else -PULSE

    def _fold(self):
        a = self.a
        a.lac(self.idx, 1)
        a.sub(255)
        a.abs()
        a.sub(128)
        tri = a.sacl()                          # −127〜127
        a.lac(tri, 5)
        t = a.sacl()                            # Q12
        a.lt(t)
        a.mpy(self.gain)
        a.v = a.p
        x = a.sach(4)                           # (tri·G) >> 12（Q12）
        a.lac(x)
        a.add(4096)
        a.and_(0x3FFF)                          # ＋1 して 4 で割った余り（上位は 0 になる）
        a.sub(8192)
        a.abs()
        d = a.sacl()                            # |ph − 2|
        a.lac(4096)
        a.sub(d)
        f = a.sacl()                            # 1 − |ph − 2|（Q12。−1〜1）
        a.lac(f, 3)
        a.sub(f)
        return a.sacl()                         # 7f（Q15 の 7/8）

    def sample(self):
        """1 標本を作り、(u, 語) を返す。"""
        if self.mode == MODE_FILTER:
            y = self._filter()
        elif self.mode == MODE_PWM:
            y = self._pwm()
        else:
            y = self._fold()
        u = (s16(y) >> 8) + 128
        if u == 0:
            u = 1
        self.idx = (self.idx + 1) & 0xFF
        self.count += 1
        return u, u * 257


def table(mode, param, cycles=40, dsp=None):
    """作り方 mode・値 param で cycles 周期回した後の、1 周期（IDX 0〜255）の u の列。"""
    d = dsp or Dsp()
    d.set_mode(mode)
    d.set_param(param)
    out = None
    for _ in range(cycles):
        out = [d.sample()[0] for _ in range(TABLE_LEN)]
    return out
