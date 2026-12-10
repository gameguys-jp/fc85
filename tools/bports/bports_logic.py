"""B 基板のポートのつなぎ（docs/spec/bports.md、DR-169、DR-170）の PAL の式と時間を確かめる。

PAL の式は `pal/bports.pal`（BDC、BWQ、TA、TB、RMX、APS、ANB、ACT、HLF、DSQ、ACK）。ほかの部品（74S260、
74S138×2、74S03、74S00、74S74、74LS163A×8、74S157×4、74LS688×2、74LS374×6、74LS283×4、74LS240×2、74LS244、
HM6264P-10×8、74S175、74S169×4、74LS169×3、74LS273、74LS175、74LS253×4、74LS298×4、67401）は、ここで振る舞いの
模型にする。

- BDC・RMX（組合せ）：入力の全部の組合せで、意図した論理と同じか。BWQ の WC2–WC0 も番地の全部で。
- 窓の答え（`check_bus`）：68000 のバスサイクル（2 つの窓の正しい語・外れた番地・バイトの読み書き、ほかの
  番地、内部の動作）を S0 の位相を混ぜて乱数で並べ、16 MHz の縁ごとに BWQ を回す。AS・UDS・LDS・解読の
  遅れが縁の tSU にかかる縁では、入力を乱数で取る。正しい語のアクセスだけが DTACK を受け、待ちが S0 が q2 なら
  1、q0 なら 2 か。語の書込み（Temporal の 0x06 を除く）だけが、DTACK を出す q0 の縁で 1 周期のストローブを
  出し、そのときの WC が番地の符号か。
- Temporal RAM（`check_temporal`）：TA・TB・74LS163A×8・74LS688・74S74（SEL、VB1）・SRAM・74LS374 を縁ごとに
  回し、Fabric の port 6・7 のアクセス、CPU の W・R・CTRL の書込みと W・R・CTRL・DIST の読出し、VBlank の
  立上り（非同期）、PORT_RESET、68000 の RESET を乱数で混ぜる。スロットの規則（エミュレータの模型。下の
  `TemporalRef`）とスロットごとに同じか。ポインタが q1 の縁でだけ変わり、SRAM のアクセスの間は番地と SEL が
  正しいか。
- HLF（組合せ）：入力の全部の組合せで、意図した論理と同じか。
- ADPCM（`check_adpcm`）：APS・ANB・ACT・HLF・74S175・74S169×2・67401×2 を縁ごとに回し、非同期の V̄C̄K̄、
  Fabric の port 5 の書込み、CPU の CTRL・STATUS の読み書き、68000 の RESET、PORT_RESET、EMPTY のテストピンを
  乱数で混ぜる。スロットの規則（エミュレータの模型。下の `AdpcmRef`）とスロットごとに同じか。V̄C̄K̄ の立上りを
  取り込むスロットが、エミュレータの時刻の規則（`emu_vck_head`）と同じか。
- 本体 DAC（`check_dac`）：DSQ・74S175・74S169×2・74LS298×4・67401×4 を縁ごとに回し、拍（BTG。8 MHz か外部の
  クロック）、Fabric の port 2 の書込み、CPU の DAC_CTRL・DAC_STATUS・DAC_DATA の読み書き、RESET、PORT_RESET、
  テストピンを混ぜて、`DacRef` と比べる。拍を取り込むスロットが、エミュレータの時刻の規則（`emu_beat_head`）と
  同じか。
- 音声クロック（`check_audio`）：ACK・74LS169×3・N のレジスタを ACLK の縁ごとに回し、AUDIO_N の書込みと
  電源投入を混ぜて、エミュレータの `AudioClock`（`AudioRef`）と拍と TRIGGER 3 のレベルが同じか。
- 時間の予算（`--budget`）。

`py tools/bports/bports_logic.py` で全部を回す（--seed）。
"""
import argparse
import bisect
import math
import random
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / 'fabric'))
import palasm  # noqa: E402

PAL_FILE = HERE / 'pal' / 'bports.pal'
ROOT = HERE.parents[1]
VERILOG_OUT = ROOT / 'tests' / 'bports_hdl' / 'bports_pal.v'
REGEN_V = 'py tools/bports/bports_logic.py --verilog'
P = 62.5                       # 16 MHz の周期（ns）

A_OFFS = (0x00, 0x02)                   # ADPCM の窓（DOC 子基板によらない）
A_DAC_OFFS = (0x10, 0x12, 0x14)         # 本体 DAC（DOC 子基板がないときだけ）
T_OFFS = (0x00, 0x02, 0x04, 0x06)       # Temporal の窓
# 74S138 のストローブの符号（WC2–WC0）
CODES = {(3, 0x00): 0, (3, 0x02): 1, (4, 0x00): 2, (4, 0x02): 3,
         (3, 0x10): 4, (3, 0x12): 5, (3, 0x14): 6, (4, 0x04): 7}


def load(text=None):
    pals = palasm.load(PAL_FILE) if text is None else palasm.parse(text, PAL_FILE.name)
    return {p.name: p for p in pals}


def pal_comb(pal, env):
    """組合せの PAL の出力：{名前: (値, 出しているか)}。"""
    comb, oe, _ = pal.eval(env)
    return {k: (comb[k], oe[k]) for k in comb}


def exhaustive(pal, names, intent, label, skip=None):
    errors = []
    for v in range(1 << len(names)):
        e = {k: bool(v >> i & 1) for i, k in enumerate(names)}
        if skip and skip(e):
            continue
        got = pal_comb(pal, e)
        for k, (val, oe) in intent(e).items():
            g = got[k]
            if g[1] != oe or (oe and g[0] != val):
                errors.append(f'{label} {k}：入力 {v:04X}、{g}、意図 {(val, oe)}')
    return errors


def window_valid(win, off, doc):
    if win == 3:
        return off in A_OFFS or (not doc and off in A_DAC_OFFS)
    return off in T_OFFS


# ---------------------------------------------------------------- 組合せ（§03）

BDC_INPUTS = ('Y3N', 'Y4N', 'Z1', 'Z2', 'A4', 'A2', 'A1', 'RW', 'DOC', 'ASN')


def bdc_intent(e):
    off = e['A4'] << 4 | e['A2'] << 2 | e['A1'] << 1
    z = e['Z1'] and e['Z2'] and not e['ASN']
    a = not e['Y3N'] and z and window_valid(3, off, e['DOC'])
    t = not e['Y4N'] and z and window_valid(4, off, e['DOC'])
    rd = e['RW']
    ahi = a and rd and off in (0x00, 0x02, 0x10, 0x12)
    return {
        'VSELN': (not (a or t), True),
        'RTWN': (not (t and rd and off == 0x00), True),
        'RTRN': (not (t and rd and off == 0x02), True),
        'RTCN': (not (t and rd and off == 0x04), True),
        'RTDN': (not (t and rd and off == 0x06), True),
        'RAN': (not ahi, True),
        'RDDN': (not (a and rd and off == 0x14), True),
        'RHN': (not (ahi or (t and rd and off == 0x04)), True),
    }


def check_bdc(pals):
    # 74LS138 の出力 3 と 4 は同時に L にならない
    return exhaustive(pals['BDC'], BDC_INPUTS, bdc_intent, 'BDC', skip=lambda e: not e['Y3N'] and not e['Y4N'])


RMX_INPUTS = ('RHN', 'RTCN', 'A4', 'A1', 'UNDA', 'HALF', 'VCKS', 'UNDDN', 'OVRN', 'UNDN')


def rmx_intent(e):
    en = not e['RHN']
    if not e['RTCN']:
        v = (not e['OVRN']) | (not e['UNDN']) << 1
    else:
        off = e['A4'] << 4 | e['A1'] << 1
        v = {0x02: e['UNDA'] | e['HALF'] << 1 | e['VCKS'] << 2, 0x12: int(not e['UNDDN'])}.get(off, 0)
    return {f'BD{8 + i}': (bool(v >> i & 1), en) for i in range(8)}


def check_rmx(pals):
    return exhaustive(pals['RMX'], RMX_INPUTS, rmx_intent, 'RMX')


def check_wc(pals, rng):
    """BWQ の WC2–WC0：窓（Y3N）と A4・A2・A1 の全部で、ストローブの符号になるか（ほかの入力とレジスタは乱数）。"""
    pal = pals['BWQ']
    errors = []
    for v in range(16):
        y3n, a4, a2, a1 = (bool(v >> i & 1) for i in range(4))
        win = 4 if y3n else 3
        off = a4 << 4 | a2 << 2 | a1 << 1
        want = CODES.get((win, off))
        if want is None:
            continue
        for _ in range(8):
            env = {n: rng.random() < 0.5 for n in pal.inputs() + pal.feedback()}
            env.update({'Y3N': y3n, 'A4': a4, 'A2': a2, 'A1': a1})
            _, _, nxt = pal.eval(env)
            got = nxt['WC2'] << 2 | nxt['WC1'] << 1 | nxt['WC0']
            if got != want:
                errors.append(f'WC：窓 {win}、0x{off:02X} → {got}（{want}）')
                break
    return errors


# ---------------------------------------------------------------- 窓の答え（§03）

def _seen(n, on, off, setup=25.0, hold=5.0):
    """縁 n で、時刻 on〜off に出ている信号を見る値：True（出ている）、False、None（tSU・保持にかかる）。"""
    t = n * P
    if on + setup <= t <= off - hold:
        return True
    if t <= on - hold or t >= off + setup:
        return False
    return None


class Bus:
    """68000 のバスサイクルを 16 MHz の縁で並べたもの。縁 n の入力は、縁の直前の値（None は乱数で取る）。

    時刻は B 基板の BWQ の入力で：AS は S2 の縁＋t_div＋tCHSL（5〜60）＋74LS244 と配線（21）、書込みの UDS・LDS
    は S4 の縁から同じ。Y3N は AS から ADEC0・74LS138・74LS244（63）、VSELN はさらに BDC（88）。AS・DS の戻りは
    S7 の立下り＋5〜91。番地と R/W は S0 の 3 つ（書込みの R/W は 4 つ）後の縁から決まる。VSELN は BDC が AS で
    切るので、AS の戻りから BDC の遅れ（25）までに戻り、外れた番地ではひげを出さない（終わりの番地の変化は AS の
    戻りの後。bports.md §03）。
    """

    MIX = (('rd3', 6), ('wr3', 6), ('rd4', 6), ('wr4', 6), ('bad', 3), ('byte', 3), ('other', 5), ('idle', 3))

    def __init__(self, rng, n, doc, mix=None):
        self.n = n
        self.doc = doc
        sig = ('AS', 'UDS', 'LDS', 'VSEL', 'Y3')
        self.on = {s: [False] * n for s in sig}          # 出ている（確か）
        self.unsure = {s: [False] * n for s in sig}      # 縁が tSU・保持にかかる
        self.addr = [None] * n                           # (A4, A2, A1, RW)。None は乱数
        self.cycles = []
        kinds, weights = zip(*(mix or self.MIX))
        t = 8
        while t < n - 48:
            kind = rng.choices(kinds, weights)[0]
            if kind == 'idle':
                t += 2 * rng.randint(1, 4)
                continue
            e0 = t
            win, off, rw, word, ywin = None, 0, True, True, None
            if kind in ('rd3', 'wr3'):
                win = 3
                off = rng.choice(A_OFFS + (() if doc else A_DAC_OFFS))
                rw = kind == 'rd3'
            elif kind in ('rd4', 'wr4'):
                win = 4
                off = rng.choice(T_OFFS)
                rw = kind == 'rd4'
            elif kind == 'bad':           # 窓の中の外れた番地（DOC 子基板があれば 0x10〜も）
                win = rng.choice((3, 4))
                pool = [o for o in range(0, 0x20, 2) if not window_valid(win, o, doc)]
                off = rng.choice(pool)
                rw = rng.random() < 0.5
            elif kind == 'byte':
                win = rng.choice((3, 4))
                off = rng.choice(A_OFFS if win == 3 else T_OFFS)
                rw = rng.random() < 0.5
                word = False
            else:                         # ほかの番地（窓の解読は動かない）
                off = rng.randrange(0, 0x20, 2)
                rw = rng.random() < 0.5
            ywin = win
            valid = win is not None and word and window_valid(win, off, doc)
            if valid:
                w = 1 if e0 % 4 == 2 else 2
                e_rec = e0 + 5 + 2 * w
            elif kind == 'other':
                w = None
                e_rec = e0 + 5 + 2 * rng.randint(0, 3)     # ほかの部品が答える
            else:
                w = None
                e_rec = e0 + 5 + 2 * rng.randint(3, 6)     # バスエラー（短くした）
            t_af = e0 * P + 2 * P + rng.uniform(5, 81)
            t_df = t_af if rw else e0 * P + 4 * P + rng.uniform(5, 81)
            t_ar = (e_rec + 2) * P + rng.uniform(5, 91)
            byte_u = rng.random() < 0.5
            for i in range(max(0, e0 - 2), min(n, e_rec + 8)):
                self._mark('AS', i, t_af, t_ar)
                if word or byte_u:
                    self._mark('UDS', i, t_df, t_ar)
                if word or not byte_u:
                    self._mark('LDS', i, t_df, t_ar)
                if ywin is not None:
                    if window_valid(ywin, off, doc):
                        self._mark('VSEL', i, t_af + 88, t_ar)
                        self._unsure('VSEL', i, t_af, t_af + 88)
                        self._unsure('VSEL', i, t_ar, t_ar + 25)
                    if ywin == 3:
                        self._mark('Y3', i, t_af + 63, t_ar + 63)
            a4, a2, a1 = bool(off >> 4 & 1), bool(off >> 2 & 1), bool(off >> 1 & 1)
            for i in range(e0 + 3, min(n, e_rec + 4)):
                rwv = rw if (rw or i >= e0 + 4) else None
                self.addr[i] = (a4, a2, a1, rwv)
            code = CODES.get((win, off)) if valid and not rw and not (win == 4 and off == 0x06) else None
            self.cycles.append({'kind': kind, 'e0': e0, 'win': win, 'off': off, 'rw': rw, 'word': word,
                                'valid': valid, 'w': w, 'e_rec': e_rec, 'code': code})
            t = e_rec + 3
        self.n = min(self.n, t)

    def _mark(self, s, i, on, off):
        v = _seen(i, on, off)
        if v is None:
            self.unsure[s][i] = True
        elif v:
            self.on[s][i] = True

    def _unsure(self, s, i, a, b):
        if a - 5 < i * P < b + 25:
            self.unsure[s][i] = True

    def value(self, s, i, rng):
        if self.on[s][i]:
            return True
        if self.unsure[s][i]:
            return rng.random() < 0.5
        return False


def run_bus(pals, rng, n=6000, doc=False, mix=None):
    """返す値：（サイクルの数、正しい語のアクセスの数、誤り）。"""
    pal = pals['BWQ']
    bus = Bus(rng, n, doc, mix)
    regs = {'ASQ': False, 'WQ': False, 'WPN': True, 'WC2': False, 'WC1': False, 'WC0': False}
    wq = [False] * bus.n
    wpn = [True] * bus.n
    wc = [0] * bus.n
    for i in range(bus.n):
        ph = (i % 4 - 1) % 4
        a = bus.addr[i] or (rng.random() < 0.5, rng.random() < 0.5, rng.random() < 0.5, rng.random() < 0.5)
        rwv = a[3] if a[3] is not None else rng.random() < 0.5
        env = {'PH1': bool(ph & 2), 'PH0': bool(ph & 1),
               'ASN': not bus.value('AS', i, rng), 'UDSN': not bus.value('UDS', i, rng),
               'LDSN': not bus.value('LDS', i, rng), 'VSELN': not bus.value('VSEL', i, rng),
               'Y3N': not bus.value('Y3', i, rng), 'RW': rwv, 'A4': a[0], 'A2': a[1], 'A1': a[2], **regs}
        _, _, regs = pal.eval(env)
        wq[i] = regs['WQ']
        wpn[i] = regs['WPN']
        wc[i] = regs['WC2'] << 2 | regs['WC1'] << 1 | regs['WC0']
    errors = []
    strobes = {i for i in range(bus.n) if not wpn[i]}
    good = 0
    for c in bus.cycles:
        e0, e_rec = c['e0'], c['e_rec']
        seen = [i for i in range(e0 + 5, e_rec + 1, 2) if wq[i - 1]]
        if c['valid']:
            good += 1
            if not seen or seen[0] != e_rec:
                errors.append(f'{c["kind"]} 0x{c["off"]:02X}（S0 {e0}、q{e0 % 4}）：DTACK を見た立下り {seen[:3]}、'
                              f'期待 {e_rec}（{c["w"]} ウェイト）')
        elif seen:
            errors.append(f'{c["kind"]} 窓 {c["win"]} 0x{c["off"]:02X}（S0 {e0}）：DTACK を出した（{seen[:3]}）')
        if c['code'] is not None:
            want = e_rec - 1
            if want not in strobes:
                errors.append(f'書込み 窓 {c["win"]} 0x{c["off"]:02X}（S0 {e0}）：ストローブがない')
            else:
                strobes.discard(want)
                # WC は WPN と同じ縁で替わると 74S138 がひげを出すので、1 つ前の縁で決まっていること
                if wc[want] != c['code'] or wc[want - 1] != c['code']:
                    errors.append(f'書込み 窓 {c["win"]} 0x{c["off"]:02X}：符号 {wc[want - 1]}・{wc[want]}'
                                  f'（{c["code"]}）')
                if want + 1 < bus.n and not wpn[want + 1]:
                    errors.append(f'書込み 窓 {c["win"]} 0x{c["off"]:02X}：ストローブが 2 周期')
                    strobes.discard(want + 1)
        if len(errors) > 20:
            break
    for i in sorted(strobes)[:5]:
        errors.append(f'縁 {i}：要らないストローブ（符号 {wc[i]}）')
    return len(bus.cycles), good, errors


def check_bus(pals, rng, runs=6, n=6000):
    cycles = good = 0
    errors = []
    for k in range(runs):
        c, g, e = run_bus(pals, rng, n, doc=k % 3 == 2)
        cycles += c
        good += g
        errors += e
    return cycles, good, errors


# ---------------------------------------------------------------- Temporal RAM（§04）

class TemporalRef:
    """スロットの規則（エミュレータの模型、DR-169）。スロット m の中の順：

    q0(m)：アクセス m−2 の判定（q1(m−1) の後の W＝R で OVERRUN・UNDERRUN を立てる）。
    q1(m)：ポインタの消去（CPU の CLEAR の 1 スロット後、VBlank の立上り、PORT_RESET）＞ CPU の W・R の書込み ＞
           アクセス m−1 の進め。CPU の CTRL の書込み（CLEAR は印を消す、W1C、SYNC・RSYNC・HOLD）。アクセス m−1 の
           判定は、消去か CLEAR があれば取り消す。
    q2(m)：アクセス m のデータ（書込みは HOLD でなければ mem[W]、読出しは mem[R]）。
    CPU の読出し（q3(m) で取る）は、W・R・DIST・一致（bit 4）が q1(m−1) の後の値、印は q0(m) の後（スロット m の
    頭。どちらもアクセス m−2 までを含む）、SYNC・RSYNC・HOLD はその時の値。
    """

    def __init__(self, mem):
        self.mem = list(mem)
        self.w = self.r = 0
        self.ovr = self.und = False
        self.sync = self.rsync = self.hold = False
        self.pend = None            # アクセス m−1 の向き（'w'、'r'）
        self.check = (False, False)  # アクセス m−2 の判定をするか（W の側、R の側）
        self.pclr_at = None

    def slot(self, m, fabric, op, vb_edge, port_clr, rst):
        """スロット m を進める。返す値：(読出しの頭の値, アクセス m で読んだ値)。"""
        if self.w == self.r:
            self.ovr |= self.check[0]
            self.und |= self.check[1]
        head = (self.w, self.r, self.ovr, self.und)
        clr_w = clr_r = False
        if self.pclr_at == m:
            clr_w = clr_r = True
            self.pclr_at = None
        if vb_edge:
            clr_w |= self.sync
            clr_r |= self.sync or self.rsync
        clr_w |= port_clr[0]
        clr_r |= port_clr[1]
        kind = op[0] if op else None
        cpu_clear = kind == 'TC' and op[1] & 1
        inc_w, inc_r = self.pend == 'w', self.pend == 'r'
        if clr_w:
            self.w = 0
        elif kind == 'TW':
            self.w = op[1]
        elif inc_w:
            self.w = (self.w + 1) & 0xFFFF
        if clr_r:
            self.r = 0
        elif kind == 'TR':
            self.r = op[1]
        elif inc_r:
            self.r = (self.r + 1) & 0xFFFF
        cancel = clr_w or clr_r or cpu_clear
        cw = inc_w and not cancel
        cr = inc_r and not cancel
        if kind == 'TC':
            v = op[1]
            if v & 1:
                self.ovr = self.und = False
                self.pclr_at = m + 1
            if v & 0x100:
                self.ovr = False
            if v & 0x200:
                self.und = False
            self.sync, self.rsync, self.hold = bool(v & 2), bool(v & 4), bool(v & 8)
        if rst:
            self.sync = self.rsync = self.hold = False
        got = None
        if fabric and fabric[0] == 'w':
            if not self.hold:
                self.mem[self.w] = fabric[1]
        elif fabric and fabric[0] == 'r':
            got = self.mem[self.r]
        self.pend = fabric[0] if fabric and fabric[0] in ('w', 'r') else None
        self.check = (cw, cr)
        return head, got


class Temporal:
    """回路の縁ごとの模型。スロットの筋書きは乱数で作る。"""

    RESET_SLOTS = 3

    def __init__(self, rng, slots, mix=None):
        self.rng = rng
        self.slots = slots
        self.fabric = [None] * slots                    # ('w', data)、('r',)、('o',)（ほかのポート）
        self.ops = {}                                   # スロット m：('TW', v)、('TR', v)、('TC', v)
        self.reads = {}                                 # スロット m：'W'、'R'、'C'、'D'
        self.port_reset = {}                            # スロット c：(p6, p7, 始め, 終わり)
        self.rst = []                                   # 68000 の RESET：(始め, 終わり)（ns）
        self.blind = set()                              # 状態を比べないスロット（PORT_RESET の早い消去）
        weights = mix or {'w': 3, 'r': 3, 'o': 2, None: 2}
        kinds = list(weights)
        quiet = set()                                   # Fabric の port 6・7 のアクセスをしない
        quiet_cpu = set()                               # CPU の Temporal のアクセスをしない
        k = self.RESET_SLOTS
        while k < slots - 8:
            x = rng.random()
            if x < 0.004:
                # PORT_RESET の書込み（取込みのスロット c。fabric.md「CPU のバスサイクル」）。PRST は書込みの信号
                # （HDEC1 の WPRSTN。GLN が UDS・LDS を含む）の間 L：始めは S4 の縁（S0 が q0 なら q0(c−1)、q2 なら
                # q2(c−1)）＋t_div＋tCHSL＋解読（5〜135）、終わりは q1(c+1) の縁の後から q0(c+2) の 1.5 ns 前まで。
                # 最後の消去は q1(c+2)（規則）。それより前の消去（早くて q1(c)）は [P][V] の差なので、c−1〜c+1 で
                # port 6・7 を使わず、c〜c+1 は比べない。
                c = k + 3
                p6, p7 = rng.choice(((True, False), (False, True), (True, True)))
                e4 = 4 * (c - 1) if rng.random() < 0.5 else 4 * (c - 1) + 2
                a = e4 * P + rng.uniform(5, 135)
                b = rng.uniform((4 * (c + 1) + 1) * P + 5, (4 * (c + 2)) * P - 1.5)
                self.port_reset[c] = (p6, p7, a, b)
                quiet.update(range(c - 1, c + 2))
                quiet_cpu.update(range(c - 2, c + 3))
                self.blind.update(range(c, c + 2))
                k = c + 3
                continue
            if x < 0.006:                               # RESET 命令（RSTN。SYNC・RSYNC・HOLD を消す）
                a = (4 * k) * P + 30 + rng.uniform(0, 30)
                b = a + rng.uniform(300, 1500)
                self.rst.append((a, b))
                end = int(b // (4 * P)) + 2
                quiet_cpu.update(range(k - 1, end + 1))
                k = end
                continue
            k += 1
        for k in range(self.RESET_SLOTS, slots):
            if k in quiet:
                if rng.random() < 0.5:
                    self.fabric[k] = ('o',)
                continue
            f = rng.choices(kinds, [weights[x] for x in kinds])[0]
            if f == 'w':
                self.fabric[k] = ('w', rng.randrange(256))
            elif f:
                self.fabric[k] = (f,)
        # CPU のアクセス（2 スロット以上あける）
        m = self.RESET_SLOTS + 2
        while m < slots - 2:
            if m in quiet_cpu:
                m += 1
                continue
            x = rng.random()
            if x < 0.25:
                kind = rng.choice(('TW', 'TR', 'TC', 'TC'))
                if kind == 'TC':
                    v = rng.randrange(1 << 16) & rng.choice((0x30F, 0x30E, 0x300, 0x00E, 0x001, 0x10E, 0x20E))
                else:
                    v = None                            # 書くときのポインタの近くにする（下）
                self.ops[m] = [kind, v]
                m += rng.randint(2, 4)
            elif x < 0.5:
                self.reads[m] = rng.choice('WRCD')
                m += rng.randint(2, 4)
            else:
                m += 1
        # VBLANK（非同期。立上りと立下りを 20〜90 スロットごとに）
        self.vbl = []
        t, lvl = 0.0, False
        while t < slots * 4 * P:
            t += rng.uniform(20, 90) * 4 * P
            lvl = not lvl
            self.vbl.append((t, lvl))
        self.mem0 = [rng.randrange(256) for _ in range(1 << 16)]

    def vblank(self, t):
        lvl = False
        for when, v in self.vbl:
            if when > t:
                break
            lvl = v
        return lvl

    def run(self, pals):
        rng = self.rng
        ta, tb = pals['TA'], pals['TB']
        ref = TemporalRef(self.mem0)
        mem = list(self.mem0)
        # 電源投入時のカウンタと PAL のレジスタと 74LS374 はでたらめ（TIM は RESN の間も回る）
        w, r = rng.randrange(1 << 16), rng.randrange(1 << 16)
        rta = {k: rng.random() < 0.5 for k in ('IW', 'IR', 'CWN', 'CRN', 'OVRN', 'UNDN', 'EQS', 'PCLRN')}
        rtb = {k: rng.random() < 0.5 for k in ('VB2N', 'CPWN', 'CPRN', 'CLRWN', 'CLRRN', 'SYNC', 'RSYNC', 'HOLD')}
        sel_r = False
        vb1 = False
        vb_samp = []
        snap = (rng.randrange(1 << 16), rng.randrange(1 << 16))
        changed_q1 = False
        errors = []
        counts = {'w': 0, 'r': 0, 'ovr': 0, 'und': 0, 'reads': 0, 'ops': 0, 'vclr': 0,
                  'prst': len(self.port_reset), 'rst': len(self.rst)}
        reset_edges = 4 * self.RESET_SLOTS
        got_data = {}
        clr_slots = (set(), set())                      # q1 の縁でポインタを消したスロット（W、R）
        for k in range(self.slots):
            fab = self.fabric[k]
            op = self.ops.get(k)
            if op and op[1] is None:                    # ポインタの近くを書く（一致を起こしやすく）
                op[1] = ((r if op[0] == 'TW' else w) + rng.randint(-2, 2)) & 0xFFFF
            opp0 = {'w': False, 'r': True}.get(fab[0] if fab else None, rng.random() < 0.5)
            rst_seen = False
            for q in range(4):
                n = 4 * k + q
                t = n * P
                in_reset = n < reset_edges
                wphn = q != 0
                # Fabric の STB1（T6WN：q2＋30〜q0＋30、T7RN：q0＋57〜q0＋57。B 品。DR-175）。T6WN の q3・q1 の
                # 縁は A-2 品（q2＋50〜q0＋50）のときの乱数のまま（B 品の決まった値 L・H を含む）
                prev = self.fabric[k - 1] if k else None
                t6wn = True
                if q == 0 and prev and prev[0] == 'w':
                    t6wn = False
                elif (q == 3 and fab and fab[0] == 'w') or (q == 1 and prev and prev[0] == 'w'):
                    t6wn = rng.random() < 0.5
                t7rn = True
                if (q in (2, 3) and fab and fab[0] == 'r') or (q == 0 and prev and prev[0] == 'r'):
                    t7rn = False
                elif (q == 1 and ((fab and fab[0] == 'r') or (prev and prev[0] == 'r'))):
                    t7rn = False if (fab and fab[0] == 'r' and prev and prev[0] == 'r') else rng.random() < 0.5
                # 74LS688：q1 の変化は q2 の縁では決まっていない
                eq = w == r
                if q == 2 and changed_q1:
                    eq = rng.random() < 0.5
                strobe = op if (op and q == 1) else None
                bd = strobe[1] if strobe else rng.randrange(1 << 16)
                if strobe and strobe[0] in ('TW', 'TR'):
                    bd = strobe[1]
                resn = not in_reset
                rstn = resn
                for a, b in self.rst:
                    v = _seen(n, a, b)
                    if v or (v is None and rng.random() < 0.5):
                        rstn = False
                rst_seen |= not rstn and resn
                rst6n = rst7n = resn                    # PRST は RESN の間も L（host.pal）

                for c, (p6, p7, a, b) in self.port_reset.items():
                    v = _seen(n, a, b)
                    low = v if v is not None else rng.random() < 0.5
                    if low and p6:
                        rst6n = False
                    if low and p7:
                        rst7n = False
                if q == 0:
                    vb_in = vb_samp[k - 1] if k and not in_reset else vb1
                else:
                    vb_in = vb1
                env_a = {'WPHN': wphn, 'T6WN': t6wn, 'T7RN': t7rn, 'EQN': not eq,
                         'TCN': not (strobe and strobe[0] == 'TC'), 'BD0': bool(bd & 1), 'BD8': bool(bd & 0x100),
                         'BD9': bool(bd & 0x200), 'RESN': resn, 'CLRWN': rtb['CLRWN'], 'CLRRN': rtb['CLRRN'], **rta}
                env_b = {'WPHN': wphn, 'TCN': env_a['TCN'], 'BD1': bool(bd & 2), 'BD2': bool(bd & 4),
                         'BD3': bool(bd & 8), 'RSTN': rstn, 'RST6N': rst6n, 'RST7N': rst7n, 'VB1': vb_in,
                         'PCLRN': rta['PCLRN'], **rtb}
                _, _, nta = ta.eval(env_a)
                _, _, ntb = tb.eval(env_b)
                # 74LS163A×4 ずつ（縁の前の値で）
                ow, orr = w, r
                if not rtb['CLRWN']:
                    w = 0
                elif strobe and strobe[0] == 'TW':
                    w = bd
                elif rta['IW']:
                    w = (w + 1) & 0xFFFF
                if not rtb['CLRRN']:
                    r = 0
                elif strobe and strobe[0] == 'TR':
                    r = bd
                elif rta['IR']:
                    r = (r + 1) & 0xFFFF
                if (w, r) != (ow, orr) and q != 1 and not in_reset:
                    errors.append(f'縁 {n}（q{q}）：ポインタが q1 のほかの縁で変わった')
                if q == 1:
                    changed_q1 = (w, r) != (ow, orr)
                    if not rtb['CLRWN']:
                        clr_slots[0].add(k)
                    if not rtb['CLRRN']:
                        clr_slots[1].add(k)
                rta, rtb = nta, ntb
                # 縁の後：SCLK↑（q0＋15）で 74S74 の VB1 と 74LS374、PH0↑（q1・q3＋15）で SEL
                if q == 0 and not in_reset:
                    tv = t + 15
                    lvl = self.vblank(tv)
                    if any(abs(when - tv) < 10 for when, _ in self.vbl):
                        lvl = rng.random() < 0.5
                    vb1 = lvl
                    snap = (w, r)
                elif q == 0:
                    snap = (w, r)
                if q in (1, 3) and not in_reset:
                    sel_r = opp0
                # q2：SRAM（番地と SEL と HOLD は q1＋51 から次の q1 まで変わらない）
                if q == 2 and fab and fab[0] in ('w', 'r'):
                    want_r = fab[0] == 'r'
                    if sel_r != want_r:
                        errors.append(f'スロット {k}：SEL が {"R" if sel_r else "W"}')
                    if fab[0] == 'w':
                        if not rtb['HOLD']:
                            mem[w] = fab[1]
                    else:
                        got_data[k] = mem[r]
            vb_samp.append(vb1)
            if k < self.RESET_SLOTS:
                continue
            # スロットの規則
            vb_edge = k >= 2 and len(vb_samp) >= 3 and vb_samp[k - 1] and not vb_samp[k - 2] \
                and k - 2 >= self.RESET_SLOTS
            pr = self.port_reset.get(k - 2)
            port_clr = (pr[0], pr[1]) if pr else (False, False)
            vclr = vb_edge and (ref.sync or ref.rsync)
            po, pu = ref.ovr, ref.und
            # 68000 の RESET は、どれかの縁で RSTN を L と見たスロットで効く
            head, ref_got = ref.slot(k, fab, op and tuple(op), vb_edge, port_clr, rst_seen)
            counts['vclr'] += bool(vclr)
            counts['ovr'] += ref.ovr and not po
            counts['und'] += ref.und and not pu
            if fab and fab[0] == 'r' and got_data.get(k) != ref_got:
                errors.append(f'スロット {k}：port 7 で読んだ値 {got_data.get(k)}（規則 {ref_got}）')
            cur = (w, r, not rta['OVRN'], not rta['UNDN'], rtb['SYNC'], rtb['RSYNC'], rtb['HOLD'])
            want = (ref.w, ref.r, ref.ovr, ref.und, ref.sync, ref.rsync, ref.hold)
            if cur != want and k not in self.blind:
                errors.append(f'スロット {k}：回路 {cur}、規則 {want}（アクセス {fab}、CPU {op}）')
            reg = self.reads.get(k)
            if reg:
                counts['reads'] += 1
                hw, hr, hovr, hund = head
                if reg == 'W':
                    g, e = snap[0], hw
                elif reg == 'R':
                    g, e = snap[1], hr
                elif reg == 'D':
                    g, e = (snap[0] - snap[1]) & 0xFFFF, (hw - hr) & 0xFFFF
                else:
                    g = (rtb['SYNC'] << 1 | rtb['RSYNC'] << 2 | rtb['HOLD'] << 3 | rta['EQS'] << 4
                         | (not rta['OVRN']) << 8 | (not rta['UNDN']) << 9)
                    e = (ref.sync << 1 | ref.rsync << 2 | ref.hold << 3 | (hw == hr) << 4
                         | hovr << 8 | hund << 9)
                if g != e:
                    errors.append(f'スロット {k}：CPU の読出し {reg} {g:04X}（規則 {e:04X}）')
            counts['w'] += bool(fab and fab[0] == 'w')
            counts['r'] += bool(fab and fab[0] == 'r')
            counts['ops'] += bool(op)
            if len(errors) > 20:
                break
        if mem != ref.mem:
            bad = [i for i in range(1 << 16) if mem[i] != ref.mem[i]]
            errors.append(f'SRAM の中身が {len(bad)} 番地で違う（{bad[:4]}）')
        # PORT_RESET の最後の消去は q1(c+2)（PRST が q0(c+2) の前に戻っても、CPW・CPR が覚えている）
        for c, (p6, p7, _, _) in self.port_reset.items():
            if c + 2 >= k:
                continue
            for i, on in enumerate((p6, p7)):
                if on and c + 2 not in clr_slots[i]:
                    errors.append(f'PORT_RESET（c＝{c}）：q1(c+2) で {"WR"[i]} を消していない')
        return counts, errors


def check_temporal(pals, rng, runs=4, slots=6000, mix=None):
    total = {}
    errors = []
    for _ in range(runs):
        c, e = Temporal(rng, slots, mix).run(pals)
        for k, v in c.items():
            total[k] = total.get(k, 0) + v
        errors += e
    return total, errors


# ---------------------------------------------------------------- ADPCM・本体 DAC・音声クロック（§05）

SLOT = 4 * P
TAU3 = 3 * P + 15.0     # 74S175 が V̄C̄K̄ を取る時刻のうち、APS が見るもの（q3＋15。PH0↑）
SIGMA = P + 15.0        # 74S175 が BTG を取る時刻のうち、DSQ が見るもの（q1＋15。PH0↑）
ORH = 60.0              # 67401 の SO↓ → OR↑（tORH の最大。商用の C67401。MMI85 p.7-19、付録 A.1）
WIN = 10.0              # 74S175 の取りの窓（tSU 5・保持 3 に余裕を足したもの）。この中の変化は乱数で取る


def emu_vck_head(t):
    """エミュレータの規則（adpcm.rs）：時刻 t の V̄C̄K̄ の立上りを取り込むスロットの頭。t が (τ3(j−1), τ3(j)]
    なら j＋1（τ3(j) はスロット j の q3＋15）。"""
    return math.ceil((t - TAU3) / SLOT) + 1


def emu_beat_head(t):
    """エミュレータの規則（ports.rs）：時刻 t の拍（音声クロックの縁）を取り込むスロットの頭。t が
    (σ(h−1), σ(h)] なら h（σ(h) はスロット h の q1＋15）。"""
    return math.ceil((t - SIGMA) / SLOT)


class Wave:
    """非同期の信号。変化の時刻の列（昇順）と、始めのレベル。"""

    def __init__(self, level, edges):
        self.level0 = level
        self.edges = edges

    def at(self, t):
        return self.level0 != bool(bisect.bisect_right(self.edges, t) & 1)

    def clean(self, t):
        i = bisect.bisect_left(self.edges, t - WIN)
        return not (i < len(self.edges) and self.edges[i] <= t + WIN)

    def sample(self, t, rng):
        """74S175 が時刻 t に取る値（変化が窓の中なら乱数）。"""
        return self.at(t) if self.clean(t) else rng.random() < 0.5


class Fifo401:
    """67401 を幅に並べた FIFO（付録 A.1）。出力 Q は先頭の語（空なら最後に出した語）。SO の立上りで先頭の語を
    渡し（OR が下がる）、立下りで次の語を出す（tORH の後に OR が上がる）。空のときに上げた SO は何もしない（資料の
    図 7 の注）。SO を上げている間に語が着けばその語を出す（図 9）が、語が出力に着くのは SI↓ から通り抜け（tPT。
    µs の桁）の後で、SO5・SO2 のパルス（62.5 ns）の間には着かない [P]。書いた語は SI↓（q0＋30）の後に出力に
    見える（通り抜けの時間は扱わない。エミュレータと同じ [V]。DR-175）。
    MR の後の Q は 0 [V]。"""

    def __init__(self, mask):
        self.mask = mask
        self.items = []
        self.last = 0
        self.so = False
        self.take = False
        self.fall = -1e9

    def q(self):
        return self.items[0] if self.items else self.last

    def or_line(self, t):
        return bool(self.items) and not self.so and t >= self.fall + ORH

    def push(self, v):
        if len(self.items) < 64:
            self.items.append(v & self.mask)

    def so_up(self):
        self.so = True
        self.take = bool(self.items)

    def so_down(self, t):
        self.so = False
        self.fall = t
        if self.take and self.items:
            self.last = self.items.pop(0)
        self.take = False

    def reset(self):
        self.items = []
        self.last = 0


class FifoRef:
    """エミュレータの fifo.rs：中身と、外の 7 bit のカウンタ（Shift In と Shift Out のパルスを数える）。`pin` は
    EMPTY のテストピン（'low' で OR の線が 1、'high' で 0）。"""

    def __init__(self, mask, pin=None):
        self.mask = mask
        self.items = []
        self.last = 0
        self.count = 0
        self.pin = pin

    def or_(self):
        return {None: bool(self.items), 'low': True, 'high': False}[self.pin]

    def shift_in(self, v):
        self.count = (self.count + 1) & 0x7F
        if len(self.items) < 64:
            self.items.append(v & self.mask)

    def shift_out(self):
        self.count = (self.count - 1) & 0x7F
        if self.items:
            self.last = self.items.pop(0)
        return self.last

    def peek(self):
        return self.items[0] if self.items else self.last

    def reset(self):
        self.items = []
        self.last = 0
        self.count = 0


class AdpcmRef:
    """スロットの規則（エミュレータの adpcm.rs。DR-170）。スロット s の頭で取込み（V̄C̄K̄ の立上り）、アクセス s で
    Fabric の書込み、そのあとに q1(s+1) の縁の CPU の書込み・68000 の RESET・PORT_RESET。CPU の読出し（q3(m) で
    取る）はスロット m−1 の終わりの値。"""

    CTRL0 = 0x03                 # RESET、S1

    def __init__(self, pin):
        self.fifo = FifoRef(0xFF, pin)
        self.ctrl = self.CTRL0
        self.under = False
        self.second = False
        self.nib = None          # MSM5205 の D（電源投入時は決まらない）
        self.other = None

    def act(self):
        if self.ctrl & 1:
            self.second = False
            return
        if not self.second:
            if self.fifo.or_():
                b = self.fifo.shift_out()
            else:
                self.under = True
                b = self.fifo.peek() if self.ctrl & 0x10 else 0x08
            hi, lo = b >> 4, b & 15
            self.nib, self.other = (lo, hi) if self.ctrl & 8 else (hi, lo)
        else:
            self.nib = self.other
        self.second = not self.second

    def write_ctrl(self, v):
        self.ctrl = v & 0x3F
        if self.ctrl & 1:
            self.second = False

    def write_status(self, v):
        if v & 0x100:
            self.under = False

    def rstn(self):
        self.ctrl = self.CTRL0
        self.second = False

    def port_reset(self):
        self.fifo.reset()
        self.second = False

    def status(self, vck):
        c = self.fifo.count
        return c | self.under << 8 | (c <= 32) << 9 | vck << 10


def _windows(rng, n_edges, spans):
    """非同期の窓（始め, 終わり）の列を、縁ごとの L（True）にする（tSU・保持にかかる縁は乱数）。"""
    low = [False] * n_edges
    for a, b in spans:
        for n in range(max(0, int(a // P) - 2), min(n_edges, int(b // P) + 3)):
            v = _seen(n, a, b)
            if v or (v is None and rng.random() < 0.5):
                low[n] = True
    return low


def _port_reset_span(rng, c):
    """PORT_RESET の PRST の L の窓（Temporal と同じ。取込みのスロット c）。"""
    e4 = 4 * (c - 1) if rng.random() < 0.5 else 4 * (c - 1) + 2
    a = e4 * P + rng.uniform(5, 135)
    b = rng.uniform((4 * (c + 1) + 1) * P + 5, (4 * (c + 2)) * P - 1.5)
    return a, b


def _first_low(low):
    """L の窓ごとの、最初に L と見た縁（RESET 命令が効くスロット m ＝（縁＋1）÷4）。"""
    firsts = []
    prev = False
    for n, v in enumerate(low):
        if v and not prev:
            firsts.append(n)
        prev = v
    return firsts


class _Scenario:
    """ADPCM と DAC の共通の筋書き：Fabric の書込みの割合、CPU の操作、RESET 命令、PORT_RESET（RESET・DIRECT の
    間だけ）。"""

    RESET_SLOTS = 3

    def __init__(self, rng, slots, ops_w, ops_r, hold_on, hold_off, fresh):
        self.rng = rng
        self.slots = slots
        self.p_write = rng.uniform(0.05, 0.45)
        self.ops = {}
        self.rst_spans = []
        self.prst = {}
        self.quiet_fab = set()
        self.blind = set()
        m = self.RESET_SLOTS + 2
        self.ops[m] = fresh()
        m += 3
        while m < slots - 14:
            x = rng.random()
            if x < 0.01:
                # PORT_RESET は止めている間（ADPCM は RESET、DAC は DIRECT）。c−1〜c+1 は Fabric が書かず、c−2〜c は
                # 比べない（回路は早く消える。bports.md §05）
                self.ops[m] = hold_on()
                c = m + 3
                self.prst[c] = _port_reset_span(rng, c)
                self.quiet_fab.update(range(c - 1, c + 2))
                self.blind.update(range(c - 2, c + 1))
                self.ops[c + 4] = hold_off()
                m = c + 7
                continue
            if x < 0.014:
                a = (4 * m) * P + 30 + rng.uniform(0, 30)
                b = a + rng.uniform(300, 1500)
                self.rst_spans.append((a, b))
                m = int(b // SLOT) + 3
                self.ops[m] = fresh()
                m += 3
                continue
            if x < 0.3:
                self.ops[m] = ops_w(rng)
                m += rng.randint(2, 4)
            elif x < 0.55:
                self.ops[m] = (rng.choice(ops_r),)
                m += rng.randint(2, 4)
            else:
                m += 1
        n = 4 * slots
        self.resn = [k >= 4 * self.RESET_SLOTS for k in range(n)]
        rl = _windows(rng, n, self.rst_spans)
        self.rstn = [self.resn[k] and not rl[k] for k in range(n)]
        self.rst_e = _first_low(rl)          # RSTN を最初に L と見た縁（RESET 命令ごと）
        pl = _windows(rng, n, list(self.prst.values()))
        self.prstn = [self.resn[k] and not pl[k] for k in range(n)]
        self.prst_m = {c + 2 for c in self.prst}

    def si_seen(self, wr, k, q):
        """Fabric の STB1 の SI（q3＋30 〜 次の q0＋30 で H。DR-175）を縁で見る値。q3 の縁ではまだ L、q0 の縁で H、
        q1 の縁ではもう L（tSU 25 に対して 32.5 ns 前に変わる）。"""
        if (q == 3 and wr[k] is not None) or (q == 1 and wr[k - 1] is not None):
            self.rng.random()    # 乱数の列を DR-174 まで（q3・q1 の縁を乱数で取った）と同じにする
        return q == 0 and wr[k - 1] is not None


class AdpcmSim:
    """ADPCM の回路を縁ごとに回し、`AdpcmRef` とスロットごとに比べる。"""

    def __init__(self, rng, slots, pin=None):
        self.rng = rng
        self.pin = pin

        def ctrl(reset):
            return (rng.randrange(1 << 16) & ~1 | reset) & 0xFFFF

        def ops_w(r):
            if r.random() < 0.6:
                return ('C', ctrl(int(r.random() < 0.08)))
            return ('S', r.randrange(1 << 16))
        self.sc = _Scenario(rng, slots, ops_w, ('rC', 'rS', 'rS'), lambda: ('C', ctrl(1)), lambda: ('C', ctrl(0)),
                            lambda: ('C', ctrl(0)))
        # RESET 命令：縁 e で ARES が立つ。q0〜q2(x) なら q3(x) の FD を止める（頭 x の前 ＝ m＝x）。q3(x) なら頭 x の
        # 取込みは起きる（m＝x＋1）。q2(x) のときは、比べる q1(x) の縁ではまだ消えていないので、s＝x−1 は比べない
        self.rst_m = {(e + 1) // 4 for e in self.sc.rst_e}
        self.rst_blind = {(e + 1) // 4 - 1 for e in self.sc.rst_e if e % 4 == 2}
        # V̄C̄K̄（384 kHz の分周で、16 MHz と非同期）。H・L の長さを 2.5〜12 スロットに縮める
        t, edges = rng.uniform(0, SLOT), []
        while t < slots * SLOT:
            t += rng.uniform(2.5, 12) * SLOT
            edges.append(t)
        self.vck = Wave(rng.random() < 0.5, edges)

    def run(self, pals):
        rng, sc = self.rng, self.sc
        aps, anb, act, hlf = pals['APS'], pals['ANB'], pals['ACT'], pals['HLF']
        slots = sc.slots
        ref = AdpcmRef(self.pin)
        fifo = Fifo401(0xFF)
        # 電源投入時はでたらめ
        r_aps = {k: rng.random() < 0.5 for k in ('VS3', 'FD', 'SEC', 'SO5', 'UNDA', 'CEN5N', 'UD5', 'ORQ')}
        r_anb = {k: rng.random() < 0.5 for k in ('N3', 'N2', 'N1', 'N0', 'O3', 'O2', 'O1', 'O0')}
        r_act = {k: rng.random() < 0.5 for k in ('ARES', 'AS1', 'AS2', 'LOWF', 'NOREP', 'HIRQ')}
        vs1, vs2 = rng.random() < 0.5, rng.random() < 0.5
        cnt = rng.randrange(256)
        wr = [None] * (slots + 1)
        acts = {}                       # スロットの頭 → 取り込む（74S175 の τ3 の取りの立上り）
        prev_s = None
        snaps = {}
        errors = []
        counts = {'acts': 0, 'under': 0, 'writes': 0, 'reads': 0, 'ops': 0, 'prst': len(sc.prst),
                  'rst': len(self.rst_m), 'wrap': 0, 'emu': 0}

        def nib(r, names):
            return sum(r[k] << (3 - i) for i, k in enumerate(names))

        def hlf_out(t):
            o = fifo.or_line(t)
            ir = len(fifo.items) < 64
            e = {f'Q{i}': bool(cnt >> i & 1) for i in range(7)}
            e.update({'IR5A': ir, 'IR5B': ir, 'OR5A': o, 'OR5B': o, 'HIRQ': r_act['HIRQ']})
            c = pal_comb(hlf, e)
            line = {None: c['OR5'][0], 'low': True, 'high': False}[self.pin]
            return c, line

        for k in range(slots):
            for q in range(4):
                n = 4 * k + q
                t = n * P
                ph = (q - 1) % 4
                op = sc.ops.get(k) if q == 1 else None
                kind = op[0] if op else None
                bd = op[1] if kind in ('C', 'S') else rng.randrange(1 << 16)
                if q == 3 and kind is None and sc.ops.get(k, ('',))[0] in ('rC', 'rS'):
                    # 68000 が q3(k) で取る読出し（縁の前の値）
                    rk = sc.ops[k][0]
                    c, _ = hlf_out(t)
                    if rk == 'rC':
                        g = sum(r_act[x] << i for i, x in enumerate(('ARES', 'AS1', 'AS2', 'LOWF', 'NOREP', 'HIRQ')))
                        e = snaps[k - 1][0]
                    else:
                        g = (cnt & 0x7F) | r_aps['UNDA'] << 8 | c['HALF'][0] << 9 | vs2 << 10
                        tv = (k - 1) * SLOT + TAU3
                        vck = self.vck.at(tv) if self.vck.clean(tv) else vs2
                        e = snaps[k - 1][1] | vck << 10
                    counts['reads'] += 1
                    if g != e:
                        errors.append(f'スロット {k}：CPU の読出し {rk} {g:04X}（規則 {e:04X}）')
                if q == 2 and k >= sc.RESET_SLOTS and k not in sc.quiet_fab and \
                        (len(ref.fifo.items) < 64) and rng.random() < sc.p_write:
                    wr[k] = rng.randrange(256)
                if q == 2:
                    # SO の後の q2 では OR がまだ戻っていない（tORH）が、次の取込みは 2 スロット以上あと
                    _, or5 = hlf_out(t)
                else:
                    or5 = rng.random() < 0.5                # q2 のほかの縁では使わない
                env_act = {'ACTN': kind != 'C', 'RSTN': sc.rstn[n], 'ORQ': r_aps['ORQ'], **r_act}
                env_act.update({f'BD{i}': bool(bd >> i & 1) for i in range(6)})
                c_act, _, n_act = act.eval(env_act)
                env_aps = {'PH1': bool(ph & 2), 'PH0': bool(ph & 1), 'VS2': vs2, 'ARES': r_act['ARES'],
                           'RST5N': sc.prstn[n], 'OR5': or5, 'SI5': sc.si_seen(wr, k, q), 'ASTN': kind != 'S',
                           'BD8': bool(bd & 0x100), 'RESN': sc.resn[n], **r_aps}
                _, _, n_aps = aps.eval(env_aps)
                d = fifo.q()
                env_anb = {f'D{i}': bool(d >> i & 1) for i in range(8)}
                env_anb.update({'FD': r_aps['FD'], 'SEC': r_aps['SEC'], 'LOWF': r_act['LOWF'],
                                'REPL': c_act['REPL'], **r_anb})
                _, _, n_anb = anb.eval(env_anb)
                # 74S169×2（縁の前の値で）
                if not sc.prstn[n]:
                    cnt = 0
                elif not r_aps['CEN5N']:
                    cnt = (cnt + (1 if r_aps['UD5'] else -1)) & 0xFF
                so_old = r_aps['SO5']
                r_aps = {x: n_aps[x] for x in r_aps}
                r_act = {x: n_act[x] for x in r_act}
                r_anb = {x: n_anb[x] for x in r_anb}
                # 縁の後
                if not sc.prstn[n]:
                    fifo.reset()
                if r_aps['SO5'] and not so_old:
                    fifo.so_up()
                elif so_old and not r_aps['SO5']:
                    fifo.so_down(t + 10)
                if q == 0 and k and wr[k - 1] is not None and sc.prstn[n]:
                    fifo.push(wr[k - 1])
                if q in (1, 3):
                    vs2, vs1 = vs1, self.vck.sample(t + 15, rng)
                    if q == 3:
                        if vs1 and prev_s is False:
                            acts[k + 1] = True
                        prev_s = vs1
                if q != 1 or k == 0:
                    continue
                # ---- スロットの規則：スロット s＝k−1 を進め、q1(k) の縁の後の回路と比べる
                s = k - 1
                if acts.get(s):
                    po, pu = ref.fifo.count, ref.under
                    ref.act()
                    counts['acts'] += not ref.ctrl & 1
                    counts['under'] += ref.under and not pu
                    counts['wrap'] += ref.fifo.count > 64 and po <= 64
                if wr[s] is not None:
                    ref.fifo.shift_in(wr[s])
                    counts['writes'] += 1
                if s == sc.RESET_SLOTS - 2:
                    # RESN（と PRST）が戻るのは q0(RESET_SLOTS)。その前の取込みと書込みは消える
                    ref.port_reset()
                    ref.under = False
                m = s + 1
                if m in self.rst_m:
                    ref.rstn()
                o = sc.ops.get(m)
                if o and o[0] == 'C':
                    ref.write_ctrl(o[1])
                    counts['ops'] += 1
                elif o and o[0] == 'S':
                    ref.write_status(o[1])
                    counts['ops'] += 1
                if m in sc.prst_m:
                    ref.port_reset()
                snaps[s] = (ref.ctrl, ref.status(0))
                if s < sc.RESET_SLOTS or s in sc.blind or s in self.rst_blind:
                    continue
                c, _ = hlf_out(t + 20)
                # ARES を立てた縁の次の縁で SEC が消える（q1 で書いて q2 で消える。次の取込みは q0 なので見えない）
                cur = (fifo.items, fifo.q(), cnt & 0x7F, r_aps['UNDA'], r_aps['SEC'] and not r_act['ARES'],
                       sum(r_act[x] << i for i, x in enumerate(('ARES', 'AS1', 'AS2', 'LOWF', 'NOREP', 'HIRQ'))),
                       c['IRQ3N'][1] and not c['IRQ3N'][0])
                want = (ref.fifo.items, ref.fifo.peek(), ref.fifo.count, ref.under, ref.second, ref.ctrl,
                        bool(ref.ctrl & 0x20) and ref.fifo.count <= 32)
                if cur != want:
                    errors.append(f'スロット {s}：回路 {cur[1:]}・{cur[0][:4]}、規則 {want[1:]}・{want[0][:4]}')
                if ref.nib is not None and nib(r_anb, ('N3', 'N2', 'N1', 'N0')) != ref.nib:
                    errors.append(f'スロット {s}：MSM5205 の D {nib(r_anb, ("N3", "N2", "N1", "N0"))}（規則 {ref.nib}）')
                if ref.other is not None and nib(r_anb, ('O3', 'O2', 'O1', 'O0')) != ref.other:
                    errors.append(f'スロット {s}：もう片方のニブル（規則 {ref.other}）')
                if len(errors) > 20:
                    return counts, errors
        # エミュレータの時刻の規則：取りの窓にかからない立上りは、emu_vck_head のスロットで取り込む
        for t in self.vck.edges:
            if not self.vck.at(t + 1) or t > (slots - 4) * SLOT or t < 4 * SLOT:
                continue
            j = math.ceil((t - TAU3) / SLOT)
            if self.vck.clean(j * SLOT + TAU3) and self.vck.clean((j - 1) * SLOT + TAU3):
                counts['emu'] += 1
                if not acts.get(emu_vck_head(t)):
                    errors.append(f'V̄C̄K̄ の立上り {t:.1f}：エミュレータの規則のスロット {emu_vck_head(t)} で取り込まない')
        return counts, errors


def check_adpcm(pals, rng, runs=4, slots=5000):
    total = {}
    errors = []
    for i in range(runs):
        pin = (None, None, 'low', 'high')[i % 4]
        c, e = AdpcmSim(rng, slots, pin).run(pals)
        for k, v in c.items():
            total[k] = total.get(k, 0) + v
        errors += e
    return total, errors


class DacRef:
    """スロットの規則（エミュレータの audio.rs の MainDac。DR-170）。スロット s の頭で取込み、アクセス s で Fabric の
    書込み、そのあとに q1(s+1) の縁の CPU の書込み・RESET 命令・PORT_RESET。"""

    def __init__(self, pin):
        self.fifo = FifoRef(0xFFFF, pin)
        self.latch = None        # 74LS298 の電源投入時の値は決まらない
        self.direct = False
        self.under = False

    def act(self):
        if self.direct:
            return
        if self.fifo.or_():
            self.latch = self.fifo.shift_out()
        else:
            self.under = True


class DacSim:
    """本体 DAC の回路を縁ごとに回し、`DacRef` とスロットごとに比べる。拍は 8 MHz（N は 1〜33）か外部のクロック。"""

    def __init__(self, rng, slots, pin=None, external=False):
        self.rng = rng
        self.pin = pin

        def ops_w(r):
            x = r.random()
            if x < 0.35:
                return ('DC', r.randrange(1 << 16) & ~1 | int(r.random() < 0.15))
            if x < 0.6:
                return ('DS', r.randrange(1 << 16))
            return ('DD', r.randrange(1 << 16))
        self.sc = _Scenario(rng, slots, ops_w, ('rDC', 'rDS', 'rDD'), lambda: ('DC', 1), lambda: ('DC', 0),
                            lambda: ('DC', 0))
        # RESET 命令：縁 e で DIRECT が落ちる。頭 h の取込み（縁 4h＋4）は e ≦ 4h＋3 なら新しい値を見る（m＝e÷4）。
        # q2・q3 のときは、比べる q1(m) の縁ではまだ落ちていないので、s＝m−1 は比べない
        self.rst_m = {e // 4 for e in self.sc.rst_e}
        self.rst_blind = {e // 4 - 1 for e in self.sc.rst_e if e % 4 in (2, 3)}
        # 拍：ACLK の立上り（8 MHz は q0・q2＋t_div、外部は非同期）の N 個ごと。BTG はそこから tCO 後に返る
        self.external = external
        n = rng.choice((1, 2, 3, 3, 4, 5, 7, 10, 17, 33))
        if external:
            period = rng.uniform(60, 400)
            t0 = rng.uniform(0, period)
            n = rng.choice((1, 2, 3, 5, 9))
        else:
            period = 2 * P
            t0 = rng.uniform(9, 15)
        self.n = n
        beats, toggles = [], []
        k = rng.randrange(n)
        while True:
            at = t0 + k * period
            if at > slots * SLOT:
                break
            beats.append(at - (0 if external else t0))
            toggles.append(at + rng.uniform(3, 15))
            k += n
        self.beats = beats
        self.btg = Wave(rng.random() < 0.5, toggles)

    def run(self, pals):
        rng, sc = self.rng, self.sc
        dsq = pals['DSQ']
        slots = sc.slots
        ref = DacRef(self.pin)
        fifo = Fifo401(0xFFFF)
        regs = {k: rng.random() < 0.5 for k in ('BS3', 'ORQD', 'LDDN', 'SO2', 'UNDDN', 'DIRECT', 'CEN2N', 'UD2')}
        bs1, bs2 = rng.random() < 0.5, rng.random() < 0.5
        cnt = rng.randrange(256)
        latch = rng.randrange(1 << 16)
        wr = [None] * (slots + 1)
        acts = set()
        prev_s = None
        snaps = {}
        errors = []
        counts = {'acts': 0, 'under': 0, 'writes': 0, 'reads': 0, 'ops': 0, 'prst': len(sc.prst),
                  'rst': len(self.rst_m), 'wrap': 0, 'emu': 0}
        for k in range(slots):
            for q in range(4):
                n = 4 * k + q
                t = n * P
                op = sc.ops.get(k) if q == 1 else None
                kind = op[0] if op else None
                bd = op[1] if kind in ('DC', 'DS', 'DD') else rng.randrange(1 << 16)
                if q == 3 and kind is None and sc.ops.get(k, ('',))[0] in ('rDC', 'rDS', 'rDD'):
                    rk = sc.ops[k][0]
                    g = {'rDC': int(regs['DIRECT']), 'rDS': (cnt & 0x7F) | (not regs['UNDDN']) << 8,
                         'rDD': latch}[rk]
                    e = snaps[k - 1][('rDC', 'rDS', 'rDD').index(rk)]
                    counts['reads'] += 1
                    if e is not None and g != e:
                        errors.append(f'スロット {k}：CPU の読出し {rk} {g:04X}（規則 {e:04X}）')
                if q == 2 and k >= sc.RESET_SLOTS and k not in sc.quiet_fab and \
                        (len(ref.fifo.items) < 64) and rng.random() < sc.p_write:
                    wr[k] = rng.randrange(1 << 16)
                if q == 0:
                    or2 = rng.random() < 0.5                # q0 の縁では取らない
                else:
                    or2 = {None: fifo.or_line(t), 'low': True, 'high': False}[self.pin]
                env = {'WPHN': q != 0, 'BS2': bs2, 'OR2': or2, 'SID': sc.si_seen(wr, k, q),
                       'DCN': kind != 'DC', 'DSN': kind != 'DS', 'DDN': kind != 'DD',
                       'BD0': bool(bd & 1), 'BD8': bool(bd & 0x100), 'RSTN': sc.rstn[n], 'RESN': sc.resn[n], **regs}
                _, _, nxt = dsq.eval(env)
                if not sc.prstn[n]:
                    cnt = 0
                elif not regs['CEN2N']:
                    cnt = (cnt + (1 if regs['UD2'] else -1)) & 0xFF
                old = regs
                regs = {x: nxt[x] for x in regs}
                if not sc.prstn[n]:
                    fifo.reset()
                if old['LDDN'] and not regs['LDDN']:
                    latch = bd if regs['DIRECT'] else fifo.q()
                if regs['SO2'] and not old['SO2']:
                    fifo.so_up()
                elif old['SO2'] and not regs['SO2']:
                    fifo.so_down(t + 10)
                if q == 0 and k and wr[k - 1] is not None and sc.prstn[n]:
                    fifo.push(wr[k - 1])
                if q in (1, 3):
                    bs2, bs1 = bs1, self.btg.sample(t + 15, rng)
                    if q == 1:
                        if prev_s is not None and bs1 != prev_s:
                            acts.add(k)
                        prev_s = bs1
                if q != 1 or k == 0:
                    continue
                s = k - 1
                if s in acts:
                    counts['acts'] += not ref.direct
                    counts['under'] += not ref.direct and not ref.fifo.or_()
                    ref.act()
                if wr[s] is not None:
                    ref.fifo.shift_in(wr[s])
                    counts['writes'] += 1
                    counts['wrap'] += ref.fifo.count > 64
                if s == sc.RESET_SLOTS - 2:
                    # RESN（と PRST）が戻るのは q0(RESET_SLOTS)。その前の取込みと書込みは消える
                    ref.fifo.reset()
                    ref.under = False
                m = s + 1
                if m in self.rst_m:
                    ref.direct = False
                o = sc.ops.get(m)
                if o and o[0] == 'DC':
                    ref.direct = bool(o[1] & 1)
                elif o and o[0] == 'DS' and o[1] & 0x100:
                    ref.under = False
                elif o and o[0] == 'DD' and ref.direct:
                    ref.latch = o[1]
                counts['ops'] += bool(o and o[0] in ('DC', 'DS', 'DD'))
                if m in sc.prst_m:
                    ref.fifo.reset()
                snaps[s] = (int(ref.direct), ref.fifo.count | ref.under << 8, ref.latch)
                if s < sc.RESET_SLOTS or s in sc.blind or s in self.rst_blind:
                    continue
                cur = (fifo.items, fifo.q(), cnt & 0x7F, not regs['UNDDN'], regs['DIRECT'])
                want = (ref.fifo.items, ref.fifo.peek(), ref.fifo.count, ref.under, ref.direct)
                if cur != want:
                    errors.append(f'スロット {s}：回路 {cur[1:]}・{cur[0][:3]}、規則 {want[1:]}・{want[0][:3]}')
                if ref.latch is not None and latch != ref.latch:
                    errors.append(f'スロット {s}：DAC の語 {latch:04X}（規則 {ref.latch:04X}）')
                if len(errors) > 20:
                    return counts, errors
        # エミュレータの時刻の規則：8 MHz では、拍の数が奇数のスロットの頭で取り込む
        if not self.external:
            per = {}
            for b in self.beats:
                h = emu_beat_head(b)
                per[h] = per.get(h, 0) + 1
            for h in range(4, slots - 2):
                want = per.get(h, 0) % 2 == 1
                counts['emu'] += want
                if want != (h in acts):
                    errors.append(f'拍（N＝{self.n}）：スロット {h} の頭の取込みがエミュレータの規則と違う'
                                  f'（拍 {per.get(h, 0)}）')
                    break
        return counts, errors


def check_dac(pals, rng, runs=6, slots=4000):
    total = {}
    errors = []
    for i in range(runs):
        pin = (None, None, 'low', None, 'high', None)[i % 6]
        c, e = DacSim(rng, slots, pin, external=i % 3 == 2).run(pals)
        for k, v in c.items():
            total[k] = total.get(k, 0) + v
        errors += e
    return total, errors


class AudioRef:
    """エミュレータの audio.rs の AudioClock：立上りごとに数え、N（0 は 4096）に達した立上りが拍。書いた N は次の
    拍から。TRIGGER 3 は拍から 2 クロック H。"""

    def __init__(self):
        self.count = 0
        self.n = 0
        self.n_next = 0
        self.high = 0

    def rise(self):
        self.high = max(0, self.high - 1)
        self.count += 1
        if self.count >= (self.n or 4096):
            self.count = 0
            self.n = self.n_next
            self.high = 2
            return True
        return False


def check_audio(pals, rng, runs=3, edges=30000):
    """ACK・74LS169×3・N のレジスタ（74LS273＋74LS175）を ACLK の縁ごとに回す。AUDIO_N の書込みは ACLK の縁の
    5〜40 ns 後（次の縁の tSU に間に合う。縁の近くの書込みは [V]）。"""
    ack = pals['ACK']
    errors = []
    counts = {'beats': 0, 'writes': 0}
    for run in range(runs):
        doc = run % 3 == 2
        reset_edges = rng.randint(3, 8)
        regs = {k: rng.random() < 0.5 for k in ('H1', 'TRG3', 'BTG')}
        q = rng.randrange(1 << 12)
        nreg = rng.randrange(1 << 12)
        ref = AudioRef()
        btg_ref = False
        for e in range(edges):
            resn = e >= reset_edges
            if not resn:
                nreg = 0
            env = {f'Q{i}': bool(q >> i & 1) for i in range(12)}
            env.update({'RESN': resn, 'DOC': doc, **regs})
            comb, _, nxt = ack.eval(env)
            q = nreg if not comb['LOADN'] else (q - 1) & 0xFFF
            old = regs
            regs = {k: nxt[k] for k in regs}
            if not resn:
                continue
            beat = ref.rise()
            counts['beats'] += beat
            if beat and not doc:
                btg_ref = not btg_ref
            if e > reset_edges + 2:
                if regs['TRG3'] != (ref.high > 0):
                    errors.append(f'run {run} 縁 {e}：TRG3 {regs["TRG3"]}（規則 {ref.high > 0}、N {ref.n}）')
                if regs['BTG'] != btg_ref:
                    errors.append(f'run {run} 縁 {e}：BTG（拍 {beat}）')
            if old['BTG'] != regs['BTG'] and doc:
                errors.append(f'run {run} 縁 {e}：DOC 子基板があるのに BTG が返った')
            if len(errors) > 20:
                return counts, errors
            # AUDIO_N の書込み（縁の後）
            if rng.random() < 0.004:
                v = rng.choice((0, 1, 2, 3, 4, 5, 9, 17, 40, 100, 0xFFF)) if rng.random() < 0.95 else 0
                nreg = v
                ref.n_next = v
                counts['writes'] += 1
    return counts, errors


HLF_INPUTS = ('Q0', 'Q1', 'Q2', 'Q3', 'Q4', 'Q5', 'Q6', 'IR5A', 'IR5B', 'OR5A', 'OR5B', 'HIRQ')


def hlf_intent(e):
    c = sum(e[f'Q{i}'] << i for i in range(7))
    half = c <= 32
    on = e['HIRQ'] and half
    return {'HALF': (half, True), 'IR5': (e['IR5A'] and e['IR5B'], True), 'OR5': (e['OR5A'] and e['OR5B'], True),
            'IRQ3N': (False, on)}


def check_hlf(pals):
    return exhaustive(pals['HLF'], HLF_INPUTS, hlf_intent, 'HLF')


# ---------------------------------------------------------------- 時間の予算（§06）

TIMES = {
    # 68000（HD68000-8。hostbus.md §09）、CLK8 の遅れ t_div
    'T_DIV': 9.0, 'CHSL': 60.0, 'CLDO': 70.0, 'ASI': 20.0, 'DICL': 15.0, 'SHDAH': 245.0,
    # PAL の A 品（fabric.md §03）、Fabric の STB1（TIBPAL16L8-15C。DR-175）と TIM（tCO）
    'PAL_TPD': 25.0, 'PAL_TCO': 15.0, 'PAL_TSU': 25.0, 'STB': 15.0, 'OPP': 42.0,
    # A 基板の解読（hostbus.md §09）と B 基板への 74LS244・74LS245（input.md §08）、コネクタ [P]
    'ADEC': 25.0, 'LS138_G': 38.0, 'LS244': 18.0, 'LS244_EN': 30.0, 'LS245': 12.0, 'SKEW': 3.0,
    # B への CLK8 を緩衝する A の 74S244（U97、CLK8B。TI 1985 の 50 pF の最大。OI-134）
    'S244': 9.0,
    # TI 1985 Vol 2：74S03、74S11、74S74、74S138、74S157、74S260 p.3-869
    'S03': 7.5, 'S11': 7.5, 'S74_CQ': 9.0, 'S138_SEL': 12.0, 'S138_EN': 11.0,
    'S157_DATA': 7.5, 'S157_SEL': 15.0, 'S260': 6.0,
    # 74LS163A（CLK→Q、tSU）、74LS688（P→P=Q、G→P=Q）、74LS374（CLK→Q、tSU、/OE→Q）、
    # 74LS283（A→C4、C0→C4、C0→Σ。p.3-920）、74LS240（データ。p.3-819）
    'LS163_CQ': 27.0, 'LS163_TSU': 20.0, 'LS688_P': 30.0, 'LS688_G': 20.0,
    # 74S163（R の上位 4 bit。CLK→Q の最大、15 pF。p.3-615。tSU は 12〜14 で 74LS163A より短い。DR-213）
    'S163_CQ': 15.0,
    'LS374_CQ': 28.0, 'LS374_TSU': 20.0, 'LS374_PZ': 28.0,
    'LS283_AC4': 17.0, 'LS283_C0C4': 22.0, 'LS283_C0S': 24.0, 'LS240': 18.0,
    # HM6264P-10 [D MEM8403 PDF p.170]（staging_logic.py と同じ）
    'RAM_TAA': 100.0, 'RAM_TACS': 100.0, 'RAM_TOE': 50.0, 'RAM_TWP': 60.0, 'RAM_TWR': 5.0, 'RAM_TAW': 80.0,
    # Fabric の IL（74LS377）と U56（74LS245）
    'IL_TSU': 20.0, 'U56': 12.0,
    # 引上げの立上り（1 kΩ）[P]
    'PULLUP_1K': 35.0,
    # B と Temporal 子基板の間のヘッダと配線、片道 [P]（渡る回数だけ足す。受ける側のクロックが同じく遅れる分は差し引かない）
    'HDR': 1.5,
    # TI 1985 Vol 2：74S175（CLK→Q、tSU）、74S169（CLK→Q、ENT→RCO、U/D→RCO、tSU の ENP・ENT と U/D）、
    # 74LS169B（CLK→Q、CLK→RCO、ENT→RCO、tSU の ENP・ENT と LOAD）、74LS253（データ→Y、/G→Y、S→Y）、
    # 74LS298（CLK→Q、tSU のデータと WS）、74LS21（tPLH）
    'S175_CQ': 17.0, 'S175_TSU': 5.0,
    'S169_CQ': 15.0, 'S169_ENT_RCO': 25.0, 'S169_UD_RCO': 22.0, 'S169_TSU_EN': 14.0, 'S169_TSU_UD': 20.0,
    'LS169_CQ': 25.0, 'LS169_RCO': 40.0, 'LS169_ENT_RCO': 25.0, 'LS169_TSU_EN': 30.0, 'LS169_TSU_LD': 35.0,
    'LS253': 25.0, 'LS253_EN': 28.0, 'LS253_SEL': 45.0,
    'LS298_CQ': 32.0, 'LS298_TSU': 15.0, 'LS298_WS': 25.0, 'LS21': 15.0,
    # 67401（商用の C67401。MMI85 p.7-19、付録 A.1）：SO↓ → OR↑（tORH）、SO↓ → 次の語（tODS）
    # SI↓ → IR↑（tIRH）、SI↑ の前のデータ（tIDS）。W のアクセスの FD は OP から 110（fabric.md §03）
    'ORH': ORH, 'ODS': 55.0, 'IRH': 45.0, 'IDS': 0.0, 'FD_W': 110.0,
}


def budget():
    """（記号、経路、使える時間、遅れ）。時刻は書いた縁から（ns）。"""
    t = TIMES
    sk = t['SKEW']
    h = t['HDR']
    y_at_b = t['T_DIV'] + t['CHSL'] + t['ADEC'] + t['LS138_G'] + t['LS244'] + sk    # S2 の縁 → Y3N・Y4N（B）
    # 書込みの番地と /CS（SEL は 74S157 の S、W は 74S138 → 74S157。DR-213）が決まるまで（q1 から、ヘッダを含む）
    w_cs = h + max(t['PAL_TCO'] + t['S74_CQ'] + t['S157_SEL'], t['LS163_CQ'] + t['S138_SEL'] + t['S157_DATA'])
    rows = [
        # ---- 窓の答え（§03）
        ('w_asq', 'AS（S2＋t_div＋tCHSL）→ 74LS244 → BWQ の ASQ（S2 から 2 つ目の縁、tSU）',
         2 * P, t['T_DIV'] + t['CHSL'] + t['LS244'] + sk + t['PAL_TSU']),
        ('w_vsel', 'VSEL：AS → ADEC0 → 74LS138 → 74LS244 → BDC → BWQ（S2 から 4 つ目の縁、tSU）',
         4 * P, y_at_b + t['PAL_TPD'] + t['PAL_TSU']),
        ('w_wc', 'WC：AS → … → Y3N → BWQ（WPN の 1 つ前の縁 ＝ S2 から 3 つ目、tSU）',
         3 * P, y_at_b + t['PAL_TSU']),
        ('w_ds', '書込みの UDS・LDS（S4＋t_div＋tCHSL）→ 74LS244 → BWQ（S4 から 2 つ目の縁、tSU）',
         2 * P, t['T_DIV'] + t['CHSL'] + t['LS244'] + sk + t['PAL_TSU']),
        ('w_dtack', 'DTACK：WQ（q0＋tCO）→ 74S03 → IODTKN → 74S11 → 68000（q1 の立下り。t_div は 0 とする、tASI）',
         P - t['ASI'], t['PAL_TCO'] + t['S03'] + sk + t['S11']),
        ('w_release', 'DTACK の戻り：AS↑ → 74S03（AS の反転）→ 74S03 → 引上げ（tSHDAH）',
         t['SHDAH'], 2 * t['S03'] + t['PULLUP_1K'] + sk),
        ('w_ash', 'AS の反転：AS↓（S2＋t_div＋tCHSL）→ 74LS244 → 74S03 → 引上げ（R1）。WQ の立上り（早くて S2 から 4 つ目の縁、'
         'tCO の最小 0）より前（DR-173）',
         4 * P, t['T_DIV'] + t['CHSL'] + t['LS244'] + sk + t['S03'] + t['PULLUP_1K']),
        ('w_next', 'WQ は次の q0 の縁で落ちる（＋tCO）→ 74S03。次のサイクルの AS（S2 の縁、tCHSL の最小 0）より前',
         2 * P, t['PAL_TCO'] + t['S03']),
        ('w_strobe', 'ストローブ：WPN（q0＋tCO）→ 74S138（/G2A → Y）→ ヘッダ → 74LS163A の /LOAD・TA・TB（q1、tSU）',
         P, t['PAL_TCO'] + t['S138_EN'] + h + max(t['PAL_TSU'], t['LS163_TSU'])),
        ('w_data', '書込みのデータ：D（S3 の立下り＋t_div＋tCLDO）→ 74LS245 → ヘッダ → 74LS163A・TA・TB'
         '（ストローブの q1、tSU）', 4 * P, t['T_DIV'] + t['CLDO'] + t['LS245'] + sk + h + t['PAL_TSU']),
        ('r_snap', 'CPU の読出し：SCLK → ヘッダ → 74LS374（q0＋tCO → Q）→ ヘッダ → 74LS245 → 68000（q3 の立下り、tDICL）',
         3 * P - t['DICL'], t['PAL_TCO'] + 2 * h + t['LS374_CQ'] + t['LS245'] + sk),
        ('r_oe', 'CPU の読出し：Y4N → BDC（RTWN など）→ ヘッダ → 74LS374 の /OE・74LS244 の /G → ヘッダ → 74LS245'
         ' → 68000（S2 から 7 縁、tDICL）', 7 * P - t['DICL'],
         y_at_b + t['PAL_TPD'] + 2 * h + max(t['LS374_PZ'], t['LS244_EN']) + t['LS245'] + sk),
        ('r_flags', 'CTRL の印：C16 → ヘッダ → OVR・UND・EQS（q0＋tCO）→ ヘッダ → RMX、74LS244 → ヘッダ → 74LS245 → 68000'
         '（q3 の立下り、tDICL）', 3 * P - t['DICL'],
         2 * h + t['PAL_TCO'] + max(t['PAL_TPD'], t['LS244']) + t['LS245'] + sk),
        # ---- Temporal RAM（§04）
        ('t_iw', 'IW・IR（q0＋tCO）→ 74LS163A の ENP（q1、tSU）', P, t['PAL_TCO'] + t['LS163_TSU']),
        ('t_clr', 'CLRWN・CLRRN（q0＋tCO）→ 74LS163A の /CLR（q1、tSU）、TA（q1、tSU）',
         P, t['PAL_TCO'] + max(t['LS163_TSU'], t['PAL_TSU'])),
        ('t_eq', 'ポインタ（q1＋tCO）→ 74LS688 → 74LS688 の /G → TA（次の q0 の縁、tSU）',
         3 * P, t['LS163_CQ'] + t['LS688_P'] + t['LS688_G'] + t['PAL_TSU']),
        ('t_dist', 'R（q1＋tCO）→ 74LS240 → 74LS283×4（A→C4、C0→C4×2、C0→Σ）→ 74LS374（SCLK↑、tCO の最小 0、tSU）',
         3 * P, t['LS163_CQ'] + t['LS240'] + t['LS283_AC4'] + 2 * t['LS283_C0C4'] + t['LS283_C0S']
         + t['LS374_TSU']),
        ('t_rd_sel', 'port 7：SEL（PH0↑ ＝ q1＋tCO）→ ヘッダ → 74S74 の /Q → 74S157 の S → /CS → HM6264P-10（tACS）'
         '→ ヘッダ → U56 → IL（q0、tSU）',
         3 * P, t['PAL_TCO'] + 2 * h + t['S74_CQ'] + t['S157_SEL'] + t['RAM_TACS'] + t['U56'] + t['IL_TSU']),
        ('t_rd_addr', 'port 7：SEL（PH0↑ ＝ q1＋tCO）→ ヘッダ → 74S74 → 74S157 の S → 番地 → HM6264P-10（tAA）'
         '→ ヘッダ → U56 → IL（q0、tSU）',
         3 * P, t['PAL_TCO'] + 2 * h + t['S74_CQ'] + t['S157_SEL'] + t['RAM_TAA'] + t['U56'] + t['IL_TSU']),
        ('t_rd_inc', 'port 7：C16 → ヘッダ → R の上位の進め（74S163。q1＋tCO）→ 74S138 → 74S157 → HM6264P-10（tACS）'
         '→ ヘッダ → U56 → IL（q0、tSU）',
         3 * P, 2 * h + t['S163_CQ'] + t['S138_SEL'] + t['S157_DATA'] + t['RAM_TACS'] + t['U56'] + t['IL_TSU']),
        ('t_rd_inc_a', 'port 7：C16 → ヘッダ → R の下位の進め（74LS163A。q1＋tCO）→ 74S157 → 番地 → HM6264P-10（tAA）'
         '→ ヘッダ → U56 → IL（q0、tSU）',
         3 * P, 2 * h + t['LS163_CQ'] + t['S157_DATA'] + t['RAM_TAA'] + t['U56'] + t['IL_TSU']),
        ('t_rd_oe', 'port 7：T7RN（q0＋OPP＋STB）→ ヘッダ → HM6264P-10（tOE）→ ヘッダ → U56 → IL（次の q0、tSU）',
         4 * P, t['OPP'] + t['STB'] + 2 * h + t['RAM_TOE'] + t['U56'] + t['IL_TSU']),
        ('t_wr_cs', 'port 6：SEL（q1＋tCO＋ヘッダ＋74S74）→ 74S157 の S、W（q1＋ヘッダ＋tCO）→ 74S138 → 74S157 → CS が'
         ' /WE↓（q2、最小）より前', P, w_cs),
        ('t_wr_aw', 'port 6：番地と /CS の決まり（上の行）から /WE↑（次の q0、最小 0）まで tAW',
         3 * P, w_cs + t['RAM_TAW']),
        ('t_wr_wp', 'port 6：/WE の幅（q2＋TIM＋STB の最大 〜 次の q0＋0）≧ tWP',
         2 * P, t['PAL_TCO'] + t['STB'] + t['RAM_TWP']),
        ('t_wr_rec', 'port 6：/WE↑（次の q0＋TIM＋STB の最大＋ヘッダ）から番地の変化（q1、最小 0）まで tWR',
         P, t['PAL_TCO'] + t['STB'] + h + t['RAM_TWR']),
        ('t_hold', 'HOLD（q1＋tCO）→ 74S138（W の側）の /G2A → 74S157 → CS が /WE↓（q2）より前',
         P, t['PAL_TCO'] + t['S138_EN'] + t['S157_DATA']),
        # ---- ADPCM・本体 DAC・音声クロック（§05）
        ('s_vs2', 'V̄C̄K̄・BTG の同期化：PH0↑（q1・q3＋tCO）→ 74S175 の VS2 → APS（2 つ後の縁、tSU）',
         2 * P, t['PAL_TCO'] + t['S175_CQ'] + t['PAL_TSU']),
        ('s_bs2', 'PH0↑（q3＋tCO）→ 74S175 の BS2 → DSQ（次の q0、tSU）',
         P, t['PAL_TCO'] + t['S175_CQ'] + t['PAL_TSU']),
        ('s_btg', 'BTG：CLK8（q0・q2＋t_div）→ A の 74S244（CLK8B）→ ケーブル → ACK（tCO）→ 74S175 の BS1'
         '（PH0↑ ≧ q1、tSU）',
         P, t['T_DIV'] + t['S244'] + t['SKEW'] + t['PAL_TCO'] + t['S175_TSU']),
        ('s_si', 'Fabric の Shift In（STB1：q3＋tCO＋STB）→ APS の SI5・DSQ の SID（次の q0、tSU）',
         P, t['PAL_TCO'] + t['STB'] + t['PAL_TSU']),
        ('p_ids', 'Fabric の書込み：FD（OP ＝ q0＋42 から ANX まで 110）が SI5・SID↑（q3＋tCO＋STB の最小 0）より前'
         '（tIDS 0）', 3 * P, t['OPP'] + t['FD_W'] + t['IDS']),
        ('p_ir5', 'Fabric の Shift In の終わり：SI5↓（q0＋tCO＋STB）→ 67401 の IR↑（tIRH）→ HLF の IR5 → Fabric の RDY'
         '（次の MCLK ＝ q2＋tCO、tSU）', 2 * P, t['STB'] + t['IRH'] + t['PAL_TPD'] + t['PAL_TSU']),
        ('p_ir2', 'SID↓（q0＋tCO＋STB）→ 67401 の IR↑（tIRH）→ U55（74LS21）→ Fabric の RDY2（次の MCLK、tSU）。'
         'DOC 子基板があると本体 DAC の FIFO は書かれず IR が 1 なので、DOC との OR（74LS32）は DR-182 で省いた',
         2 * P, t['STB'] + t['IRH'] + t['LS21'] + t['PAL_TSU']),
        ('a_repl', 'ORQ（q2＋tCO）→ ACT の REPL → ANB（次の q0、tSU）',
         2 * P, t['PAL_TCO'] + t['PAL_TPD'] + t['PAL_TSU']),
        ('a_or', 'SO5↓（q1＋tCO）→ 67401 の OR（tORH）→ HLF → APS の ORQ（次の取込みの前の q2 ＝ 早くて次のスロットの q2、'
         'tSU）', SLOT + P, t['PAL_TCO'] + t['ORH'] + t['PAL_TPD'] + t['PAL_TSU']),
        ('d_or', 'SO2↓（q1＋tCO）→ 67401 の OR（tORH）→ U55（74LS21）→ DSQ の ORQD（q3、tSU）。毎スロットの取込みに要る',
         2 * P, t['PAL_TCO'] + t['ORH'] + t['LS21'] + t['PAL_TSU']),
        ('c_en', 'CEN5N・CEN2N（q0＋tCO）→ 74S169 の ENT → RCO → 上の 74S169 の ENT（q1、tSU）',
         P, t['PAL_TCO'] + t['S169_ENT_RCO'] + t['S169_TSU_EN']),
        ('c_ud', 'UD5・UD2（q0＋tCO）→ 74S169 の U/D → RCO → 上の 74S169 の ENT（q1、tSU）',
         P, t['PAL_TCO'] + max(t['S169_UD_RCO'] + t['S169_TSU_EN'], t['S169_TSU_UD'])),
        ('r_cnt', 'CPU の読出し：74S169・ACT・DSQ（q1＋tCO）→ 74LS253 → 74LS245 → 68000（q3 の立下り、tDICL）',
         2 * P - t['DICL'], max(t['S169_CQ'], t['PAL_TCO']) + t['LS253'] + t['LS245'] + sk),
        ('r_half', 'CPU の読出し：74S169（q1＋tCO）→ HLF の HALF → RMX → 74LS245 → 68000（q3 の立下り、tDICL）',
         2 * P - t['DICL'], t['S169_CQ'] + 2 * t['PAL_TPD'] + t['LS245'] + sk),
        ('r_vck', 'CPU の読出し：PH0↑（q1＋tCO）→ 74S175 の VS2 → RMX → 74LS245 → 68000（q3 の立下り、tDICL）',
         2 * P - t['DICL'], t['PAL_TCO'] + t['S175_CQ'] + t['PAL_TPD'] + t['LS245'] + sk),
        ('r_a_oe', 'CPU の読出し：Y3N → BDC（RAN・RDDN）→ 74LS253・74LS244 の許可 → 74LS245 → 68000（S2 から 7 縁、tDICL）',
         7 * P - t['DICL'], y_at_b + t['PAL_TPD'] + max(t['LS253_EN'], t['LS244_EN']) + t['LS245'] + sk),
        ('r_a_sel', 'CPU の読出し：番地 A4・A1（AS より前）→ 74LS244 → 74LS253 の S → 74LS245 → 68000（S2 から 7 縁、tDICL）',
         7 * P - t['DICL'], t['T_DIV'] + t['CHSL'] + t['LS244'] + sk + t['LS253_SEL'] + t['LS245'] + sk),
        ('r_dac', 'CPU の DAC_DATA の読出し：取込み（LDDN↓ ＝ q0＋tCO）→ 74LS298 → 74LS244 → 74LS245 → 68000'
         '（q3 の立下り、tDICL）', 3 * P - t['DICL'], t['PAL_TCO'] + t['LS298_CQ'] + t['LS244'] + t['LS245'] + sk),
        ('d_word', 'SO2↓（q1＋tCO）→ 67401 の次の語（tODS）→ 74LS298（次の LDDN↓ ＝ q0＋0、tSU）',
         3 * P, t['PAL_TCO'] + t['ODS'] + t['LS298_TSU']),
        ('d_ws', 'DIRECT（q1＋tCO）→ 74LS298 の WS（次の LDDN↓ ＝ q0＋0、tSU）',
         3 * P, t['PAL_TCO'] + t['LS298_WS']),
        ('d_cpu', 'CPU の DAC_DATA の書込み：D（S3 の立下り＋t_div＋tCLDO）→ 74LS245 → 74LS298（LDDN↓ ＝ q1＋0、tSU）',
         4 * P, t['T_DIV'] + t['CLDO'] + t['LS245'] + sk + t['LS298_TSU']),
        ('k_load', 'ACK（8 MHz）：74LS169（ACLK＋tCO）→ LOADN → 74LS169 の /LOAD（次の ACLK、tSU）',
         2 * P, t['LS169_CQ'] + t['PAL_TPD'] + t['LS169_TSU_LD']),
        ('k_term', 'ACK（8 MHz）：74LS169 → TERMN → 帰還 → H1・TRG3・BTG（次の ACLK、tSU）',
         2 * P, t['LS169_CQ'] + t['PAL_TPD'] + t['PAL_TSU']),
        ('k_rco', 'ACK（8 MHz）：下の 74LS169 の RCO（ACLK＋CLK→RCO）→ 中の ENP・ENT、上の ENP（次の ACLK、tSU）',
         2 * P, t['LS169_RCO'] + t['LS169_TSU_EN']),
        ('k_rco2', 'ACK（8 MHz）：下の RCO（ACLK＋CLK→RCO）→ 中の ENT → RCO → 上の 74LS169 の ENT（次の ACLK、tSU）',
         2 * P, t['LS169_RCO'] + t['LS169_ENT_RCO'] + t['LS169_TSU_EN']),
    ]
    return rows


def check_budget():
    return [f'{k}：使える {a:.1f}、遅れ {d:.1f}' for k, _, a, d in budget() if a - d < 0]


def verilog_source(pals):
    """PAL ごとの module（bp_<名前>）。HDL の模型（tests/bports_hdl）が使う。"""
    out = [
        '// B 基板のポートのつなぎの PAL の式（生成したファイル。手で直さない）。',
        '//',
        '// 元は tools/bports/pal/bports.pal（PALASM の式。docs/spec/bports.md）。作り直すには、リポジトリの根で',
        f'// `{REGEN_V}` を実行する。今の式と同じかは `py -m unittest discover -s tools/bports` で確かめる。',
        '//',
        '// 1 つの PAL を 1 つの module にし、口はピン（名前は式のまま、ピンの値）。出力は反転する（`/X := 積和` のピン X',
        '// は積和の否定）。ピン 1 のクロックは、その縁（clk）と許可（ce）に直した（ACK は ACLK、ほかは 16 MHz。ce は 1）。',
        '// 登録出力の電源投入時の値は INIT_<名前>（既定 1）。つなぎ方は tests/bports_hdl/temporal.v。',
        '',
        '`timescale 1ns / 1ps',
        '`default_nettype none',
        '',
    ]
    for p in pals.values():
        out.append(palasm.verilog_module(p, prefix='bp_'))
        out.append('')
    out.append('`default_nettype wire')
    return '\n'.join(out) + '\n'


def stale():
    """生成した Verilog が今の式と違えば、その説明を返す。"""
    want = verilog_source(load())
    have = VERILOG_OUT.read_bytes().decode('utf-8') if VERILOG_OUT.exists() else ''
    if want != have:
        return [f'{VERILOG_OUT.relative_to(ROOT).as_posix()} が古い（{REGEN_V}）']
    return []


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--budget', action='store_true', help='時間の予算の表を出す')
    ap.add_argument('--verilog', action='store_true', help='tests/bports_hdl/bports_pal.v を書く')
    ap.add_argument('--check', action='store_true', help='bports_pal.v が今の式と同じか')
    args = ap.parse_args(argv)
    if args.verilog:
        VERILOG_OUT.parent.mkdir(parents=True, exist_ok=True)
        VERILOG_OUT.write_bytes(verilog_source(load()).encode('utf-8'))
        print(f'wrote {VERILOG_OUT.relative_to(ROOT).as_posix()}')
        return 0
    if args.check:
        errs = stale()
        for e in errs:
            print(e)
        return 1 if errs else 0
    if args.budget:
        for key, _, avail, delay in budget():
            print(f'{key:10s} avail {avail:7.1f}  delay {delay:7.1f}  margin {avail - delay:6.1f}')
        return 0
    pals = load()
    rng = random.Random(args.seed)
    bad = 0

    def show(errs):
        for e in errs[:10]:
            print('  ', e)

    for name, f in (('bdc', check_bdc), ('rmx', check_rmx)):
        errs = f(pals)
        print(f'{name}: {len(errs)} errors')
        show(errs)
        bad += len(errs)
    errs = check_wc(pals, rng)
    print(f'wc: {len(errs)} errors')
    show(errs)
    bad += len(errs)
    c, g, errs = check_bus(pals, rng)
    print(f'bus: {c} cycles, {g} acknowledged, {len(errs)} errors')
    show(errs)
    bad += len(errs)
    counts, errs = check_temporal(pals, rng)
    print(f'temporal: {counts}, {len(errs)} errors')
    show(errs)
    bad += len(errs)
    errs = check_hlf(pals)
    print(f'hlf: {len(errs)} errors')
    show(errs)
    bad += len(errs)
    for name, f in (('adpcm', check_adpcm), ('dac', check_dac), ('audio', check_audio)):
        counts, errs = f(pals, rng)
        print(f'{name}: {counts}, {len(errs)} errors')
        show(errs)
        bad += len(errs)
    errs = check_budget()
    print(f'budget: {len(budget())} paths, {len(errs)} errors')
    show(errs)
    bad += len(errs)
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
