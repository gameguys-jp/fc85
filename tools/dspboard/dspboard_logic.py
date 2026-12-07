"""DSP 子基板（docs/spec/dspboard.md、DR-171）の PAL の式と時間を確かめる。

PAL の式は `pal/dspboard.pal`（DBC、DBQ、DRD、DIA、DIB、DSY、DRS）。ほかの部品（74S138×2、74LS175、74LS374×6、
74LS244×5、74S03、74LS245×2、74S260、74S04、74S08、74LS74×3、74LS157×3、HM6168H-55×4、67401×8、74S244×2）は、
確かめに要るところだけ、ここで振る舞いの模型にする。DR-205：TMS32010 の A11–A0 と CLKOUT を 74S244×2 で受けて
74S260・OUT の 74S138 の選択・74S04 に配り、DIA と OUT の 74S138 の WE は RAM の /WE の 74S08 の出力（RAMWEN）
から取る（DSP の WE のピンには 74S08 だけ）。DIA は TIBPAL16L8-15C。

- DBC・DRD・DIA（組合せ）：入力の全部の組合せで、意図した論理と同じか。DBQ の SC2–SC0 も番地の全部で。
- DSP のポート（`check_ports`）：DIB と OUT の 74S138 を、DSP のサイクル（IN・OUT・TBLW・RS）の入力の全部で回し、
  エミュレータのポートの規則（dsp.rs の port_value・port_write）と同じストローブになるか。
- DSY（`check_dsy`）：入力とレジスタの全部の組合せで、次の値が意図した論理と同じか。
- 窓の答え（`check_bus`）：68000 のバスサイクル（bridge の 4 語と外れた番地、プログラムの窓の PRGBUS の
  あり・なし、バイト、ほかの番地）を S0 の位相を混ぜて乱数で並べ、16 MHz の縁ごとに DBQ を回す。正しい語の
  アクセスだけが DTACK を受け、待ちが S0 が q2 なら 1、q0 なら 2 か。書込み（0x00〜0x04、プログラムの窓）と
  0x06 の読出しだけが 1 周期のストローブを出し、その前後の縁の SC が符号か。
- RS と PRGBUS（`check_reset`）：DRS を CLKOUT の縁ごとに回し、エミュレータの規則（`EmuReset`）と縁ごとに
  同じか。電源投入の 64 通りの状態からも RESET に従い、PRGBUS の間はいつも RS が Low で、RS の Low は
  5 サイクル以上か。
- 拍のラッチ（`check_sync`）：DSY を CLKOUT の立上りごとに回し、非同期の TRIGGER 3、IN 2 の読出し、RS を乱数で
  混ぜる。IN 2 で読む値と BIO（BIOSEL＝3）が、エミュレータの規則（`EmuTick`）と同じか。TRIGGER 3 の High が
  CLKOUT の周期より短いと回路が拍を落とすことは、数えて出す（エミュレータとの差。dspboard.md §07）。
- 時計をまたぐ道（`check_cross`）：DSP のクロックの周期と位相を乱数にして、CTRL.RESET の書込みから RS・PRGBUS・
  PG まで、0 に戻してから PRGBUS・RS・PG までの遅れが上限の内か。
- 時間の予算（`--budget`）。[V] の行は、資料に値がないか、TMS32010 の特性値（試験していない値）の最悪に
  かかるもので、表に出すが誤りにはしない。

`py tools/dspboard/dspboard_logic.py` で全部を回す（--seed）。`--verilog` で HDL の模型（tests/dspboard_hdl）の PAL の
Verilog（dspboard_pal.v）を書き、`--check` でそれが今の式と同じかを見る（DR-176）。
"""
import argparse
import bisect
import random
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE.parent / 'fabric'))
import palasm  # noqa: E402

PAL_FILE = HERE / 'pal' / 'dspboard.pal'
VERILOG_OUT = ROOT / 'tests' / 'dspboard_hdl' / 'dspboard_pal.v'
REGEN_V = 'py tools/dspboard/dspboard_logic.py --verilog'
P = 62.5                       # 16 MHz の周期（ns）
TC = 200.0                     # CLKOUT の周期（20 MHz の CLKIN。ベンド点で替わる）
WIN = 10.0                     # PAL のレジスタの取りの窓（tSU と保持に余裕を足したもの）。この中の変化は乱数で取る
BRIDGE = (0x00, 0x02, 0x04, 0x06)
PRGBUS_EDGE = 8                # RS を Low にした縁から PRGBUS を出す縁まで（その縁を 1 つ目と数える）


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
        """レジスタが時刻 t に取る値（変化が窓の中なら乱数）。"""
        return self.at(t) if self.clean(t) else rng.random() < 0.5


# ---------------------------------------------------------------- 組合せ（§03・§04）

DBC_INPUTS = ('Y2N', 'PRGSN', 'Z1', 'Z2', 'A4', 'A2', 'A1', 'RW', 'PG', 'ASN')


def dbc_intent(e):
    off = e['A2'] << 2 | e['A1'] << 1
    bridge = not e['ASN'] and not e['Y2N'] and e['Z1'] and e['Z2'] and not e['A4']
    prog = not e['ASN'] and not e['PRGSN'] and e['PG']
    rd = e['RW']
    return {
        'VSELN': (not (bridge or prog), True),
        'RLN': (not (bridge and rd and off in (0x00, 0x02, 0x04)), True),
        'RRN': (not (bridge and rd and off == 0x06), True),
        'PSEN': (not prog, True),
    }


def check_dbc(pals):
    # 74LS138 の出力 2（0x22）と ADEC0 の PRGSN（0x28）は同時に L にならない
    return exhaustive(pals['DBC'], DBC_INPUTS, dbc_intent, 'DBC', skip=lambda e: not e['Y2N'] and not e['PRGSN'])


DRD_INPUTS = ('RLN', 'A2', 'A1', 'RESET', 'BS0', 'BS1', 'IE', 'PG', 'OR3', 'IR4', 'CMD', 'RSP', 'UND', 'OVR')


def ctrl_word(e):
    """CTRL の読出し（console.rs の dsp_bridge）：bit 0 RESET、2–1 BIOSEL、3 IRQ_EN。"""
    return e['RESET'] | e['BS0'] << 1 | e['BS1'] << 2 | e['IE'] << 3


def status_word(e):
    """STATUS の読出し（console.rs の dsp_bridge）：bit 0 PRGBUS、1 入力の語あり、2 出力に空き、3 COMMAND、
    4 RESPONSE、5 UNDERRUN、6 OVERRUN。"""
    return (e['PG'] | e['OR3'] << 1 | e['IR4'] << 2 | e['CMD'] << 3 | e['RSP'] << 4 | e['UND'] << 5
            | e['OVR'] << 6)


def drd_intent(e):
    off = e['A2'] << 2 | e['A1'] << 1
    v = {0x00: ctrl_word(e), 0x02: status_word(e)}.get(off, 0)
    en = not e['RLN']
    return {f'BD{i}': (bool(v >> i & 1), en) for i in range(8)}


def check_drd(pals):
    return exhaustive(pals['DRD'], DRD_INPUTS, drd_intent, 'DRD')


DIA_INPUTS = ('ZA', 'ZB', 'PRGN', 'WE', 'PSEN', 'RESN', 'RW', 'WSN', 'BD5', 'BD6', 'WPRN')


def dia_intent(e):
    """RCS2N：HM6168H は /OE がないので、書くときは /WE が L の間だけ選ぶ。DSP の側は TBLW の WE が L の間の、
    ポートの番地（0〜7）でない番地。68000 の側はプログラムの窓の読出しと、書込みのストローブの間。"""
    prg = not e['PRGN']
    tblw = not prg and not e['WE'] and not (e['ZA'] and e['ZB'])
    host = prg and ((not e['PSEN'] and e['RW']) or not e['WPRN'])
    return {
        'RCS2N': (not (tblw or host), True),
        'UCLN': (not ((not e['WSN'] and e['BD5']) or not e['RESN']), True),
        'OCLN': (not ((not e['WSN'] and e['BD6']) or not e['RESN']), True),
        'BGN': (not (prg and not e['PSEN']), True),
        'XWN': (not (prg and not e['WPRN']), True),
    }


def check_dia(pals):
    return exhaustive(pals['DIA'], DIA_INPUTS, dia_intent, 'DIA')


def check_sc(pals, rng):
    """DBQ の SC2–SC0：PSEN・A2・A1 の全部で、74S138 の符号になるか（ほかの入力とレジスタは乱数）。
    プログラムの窓は 4（WPRN）、bridge は 0x00 CTRL 0、0x02 STATUS 1、0x04 MAILBOX 2、0x06 RESPONSE 3。"""
    pal = pals['DBQ']
    errors = []
    for v in range(8):
        psen, a2, a1 = (bool(v >> i & 1) for i in range(3))
        want = (a2 << 1 | a1) if psen else 4
        for _ in range(8):
            env = {n: rng.random() < 0.5 for n in pal.inputs() + pal.feedback()}
            env.update({'PSEN': psen, 'A2': a2, 'A1': a1})
            _, _, nxt = pal.eval(env)
            got = nxt['SC2'] << 2 | nxt['SC1'] << 1 | nxt['SC0']
            if got != want:
                errors.append(f'SC：PSEN {psen:d}、A2 {a2:d}、A1 {a1:d} → {got}（{want}）')
                break
    return errors


# ---------------------------------------------------------------- DSP のポート（§04）

PORT_INPUTS = ('DEN', 'WE', 'ZA', 'ZB', 'A2', 'A1', 'A0', 'RSN', 'RESN')


def s138(g1, g2a, g2b, sel):
    """74S138：Y0–Y7（L で選ぶ）。"""
    on = g1 and not g2a and not g2b
    return [not (on and sel == i) for i in range(8)]


def ports_model(pals, e):
    comb, _, _ = pals['DIB'].eval(e)
    sel = e['A2'] << 2 | e['A1'] << 1 | e['A0']
    y = s138(True, e['WE'], comb['WSELN'], sel)
    return {'R0N': comb['R0N'], 'SO3': comb['SO3'], 'R2N': comb['R2N'], 'R3N': comb['R3N'],
            'CMCN': comb['CMCN'], 'W1N': y[1], 'W2N': y[2]}


def ports_intent(e):
    """エミュレータの規則（dsp.rs）：IN p（DEN が L）は p＝0 で入力 FIFO から 1 語（SO。空なら UNDERRUN）、2 で状態、
    3 でメールボックス（COMMAND を消す）、ほかは駆動しない。OUT と TBLW（WE が L）は、番地が 0〜7（A11–A3 が 0）なら
    p＝1 で出力 FIFO に 1 語（W1N↑ で取って SI。満杯なら OVERRUN）、2 で応答（RESPONSE）。RS の間は何もしない。"""
    p = e['A2'] << 2 | e['A1'] << 1 | e['A0']
    inp = not e['DEN'] and e['RSN']
    out = not e['WE'] and e['ZA'] and e['ZB'] and e['RSN']
    return {'R0N': not (inp and p == 0), 'SO3': inp and p == 0, 'R2N': not (inp and p == 2),
            'R3N': not (inp and p == 3), 'CMCN': not ((inp and p == 3) or not e['RESN']),
            'W1N': not (out and p == 1), 'W2N': not (out and p == 2)}


def check_ports(pals):
    errors = []
    for v in range(1 << len(PORT_INPUTS)):
        e = {k: bool(v >> i & 1) for i, k in enumerate(PORT_INPUTS)}
        if not e['DEN'] and not e['WE']:          # DEN と WE は同時に L にならない
            continue
        got = ports_model(pals, e)
        for k, want in ports_intent(e).items():
            if got[k] != want:
                errors.append(f'ポート {k}：入力 {v:03X}、{got[k]}（{want}）')
    return errors


# ---------------------------------------------------------------- DSY（§04）

DSY_INPUTS = ('OR3', 'IR4', 'CMD', 'TRG3', 'RSN', 'BS1', 'BS0', 'DEN', 'A2', 'A1', 'A0', 'PS1')
DSY_REGS = ('TICK', 'TKS', 'TKP', 'R2D', 'INTN')


def dsy_intent(e):
    p = e['A2'] << 2 | e['A1'] << 1 | e['A0']
    rd = not e['DEN'] and e['RSN']
    tick = e['RSN'] and ((e['TKS'] and not e['TKP']) or (e['TICK'] and not e['R2D']))
    cond = (e['OR3'], e['IR4'] and not e['PS1'], not e['INTN'], tick)[e['BS1'] << 1 | e['BS0']]
    return {'SI4': e['PS1'], 'INTN': not (e['CMD'] and not (rd and p == 3)), 'TKS': e['TRG3'],
            'TKP': e['TKS'], 'TICK': tick, 'R2D': rd and p == 2, 'BIO': not cond}


def check_dsy(pals):
    pal = pals['DSY']
    names = DSY_INPUTS + DSY_REGS
    errors = []
    for v in range(1 << len(names)):
        e = {k: bool(v >> i & 1) for i, k in enumerate(names)}
        _, _, nxt = pal.eval(e)
        for k, want in dsy_intent(e).items():
            if nxt[k] != want:
                errors.append(f'DSY {k}：入力 {v:05X}、{nxt[k]}（{want}）')
                if len(errors) > 20:
                    return errors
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


# DSP 子基板の DBC の出力の遅れ（B 基板の AS から）：bridge は ADEC0・74LS138・ヘッダ・DBC、
# プログラムの窓は ADEC0（PRGSN）・ヘッダ・DBC（時間の予算 w_vsel・w_psen）
VSEL_BRIDGE = 25.0 + 38.0 + 1.5 + 25.0
VSEL_PROG = 25.0 + 1.5 + 25.0


def code_of(kind, off, rw):
    """74S138 のストローブの符号（SC2–SC0）。None はストローブなし。"""
    if kind in ('prd', 'pwr'):
        return None if rw else 4
    if rw:
        return 3 if off == 0x06 else None
    return {0x00: 0, 0x02: 1, 0x04: 2}.get(off)


class Bus:
    """68000 のバスサイクルを 16 MHz の縁で並べたもの（bports_logic の Bus と同じ時刻の模型）。縁 n の入力は、
    縁の直前の値（None は乱数で取る）。VSEL・PS（DBC の VSELN・PSEN）は窓ごとの遅れで出し、AS の戻りから DBC の
    遅れ（25）までに戻る。プログラムの窓は、PRGBUS がある（prd・pwr、PG＝1）か、ない（pno。VSEL も PS も出ない）。"""

    MIX = (('rd', 6), ('wr', 6), ('prd', 4), ('pwr', 4), ('pno', 2), ('bad', 3), ('byte', 3), ('other', 5),
           ('idle', 3))

    def __init__(self, rng, n, mix=None):
        self.n = n
        sig = ('AS', 'UDS', 'LDS', 'VSEL', 'PS')
        self.on = {s: [False] * n for s in sig}
        self.unsure = {s: [False] * n for s in sig}
        self.addr = [None] * n                           # (A2, A1, RW)。None は乱数
        self.cycles = []
        kinds, weights = zip(*(mix or self.MIX))
        t = 8
        while t < n - 48:
            kind = rng.choices(kinds, weights)[0]
            if kind == 'idle':
                t += 2 * rng.randint(1, 4)
                continue
            e0 = t
            rw = rng.random() < 0.5
            word, vd, ps = True, None, False
            if kind in ('rd', 'wr'):
                off = rng.choice(BRIDGE)
                rw = kind == 'rd'
                vd = VSEL_BRIDGE
            elif kind in ('prd', 'pwr'):
                off = rng.randrange(0, 8, 2)
                rw = kind == 'prd'
                vd, ps = VSEL_PROG, True
            elif kind == 'pno':
                off = rng.randrange(0, 8, 2)
            elif kind == 'bad':                   # bridge の外れた番地（A4 か A3 が 1）
                off = rng.randrange(0x08, 0x20, 2)
            elif kind == 'byte':
                word = False
                if rng.random() < 0.5:
                    off, vd = rng.choice(BRIDGE), VSEL_BRIDGE
                else:
                    off, vd, ps = rng.randrange(0, 8, 2), VSEL_PROG, True
            else:                                 # ほかの番地（DBC は動かない）
                off = rng.randrange(0, 0x20, 2)
            valid = vd is not None and word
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
                for s, d in (('VSEL', vd), ('PS', VSEL_PROG if ps else None)):
                    if d is not None:
                        self._mark(s, i, t_af + d, t_ar)
                        self._unsure(s, i, t_af, t_af + d)
                        self._unsure(s, i, t_ar, t_ar + 25)
            a2, a1 = bool(off >> 2 & 1), bool(off >> 1 & 1)
            for i in range(e0 + 3, min(n, e_rec + 4)):
                rwv = rw if (rw or i >= e0 + 4) else None
                self.addr[i] = (a2, a1, rwv)
            code = code_of(kind, off, rw) if valid else None
            self.cycles.append({'kind': kind, 'e0': e0, 'off': off, 'rw': rw, 'valid': valid, 'w': w,
                                'e_rec': e_rec, 'code': code})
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


def run_bus(pals, rng, n=6000, mix=None):
    """返す値：（サイクルの数、正しい語のアクセスの数、誤り）。"""
    pal = pals['DBQ']
    bus = Bus(rng, n, mix)
    regs = {'ASQ': False, 'WQ': False, 'SPN': True, 'SC2': False, 'SC1': False, 'SC0': False,
            'PG1': True, 'PG': True}
    wq = [False] * bus.n
    spn = [True] * bus.n
    sc = [0] * bus.n
    for i in range(bus.n):
        ph = (i % 4 - 1) % 4
        a = bus.addr[i] or (rng.random() < 0.5, rng.random() < 0.5, rng.random() < 0.5)
        rwv = a[2] if a[2] is not None else rng.random() < 0.5
        env = {'PH1': bool(ph & 2), 'PH0': bool(ph & 1),
               'ASN': not bus.value('AS', i, rng), 'UDSN': not bus.value('UDS', i, rng),
               'LDSN': not bus.value('LDS', i, rng), 'VSELN': not bus.value('VSEL', i, rng),
               'PSEN': not bus.value('PS', i, rng), 'RW': rwv, 'A2': a[0], 'A1': a[1], 'PRGN': False, **regs}
        _, _, regs = pal.eval(env)
        wq[i] = regs['WQ']
        spn[i] = regs['SPN']
        sc[i] = regs['SC2'] << 2 | regs['SC1'] << 1 | regs['SC0']
    errors = []
    strobes = {i for i in range(bus.n) if not spn[i]}
    good = 0
    for c in bus.cycles:
        e0, e_rec = c['e0'], c['e_rec']
        seen = [i for i in range(e0 + 5, e_rec + 1, 2) if wq[i - 1]]
        name = f'{c["kind"]} 0x{c["off"]:02X}（S0 {e0}、q{e0 % 4}）'
        if c['valid']:
            good += 1
            if not seen or seen[0] != e_rec:
                errors.append(f'{name}：DTACK を見た立下り {seen[:3]}、期待 {e_rec}（{c["w"]} ウェイト）')
        elif seen:
            errors.append(f'{name}：DTACK を出した（{seen[:3]}）')
        if c['code'] is not None:
            want = e_rec - 1
            if want not in strobes:
                errors.append(f'{name}：ストローブがない')
            else:
                strobes.discard(want)
                # SC は SPN と同じ縁で替わると 74S138 がひげを出すので、前後の縁で決まっていること
                got = sc[want - 1:want + 2]
                if any(g != c['code'] for g in got):
                    errors.append(f'{name}：符号 {got}（{c["code"]}）')
                if want + 1 < bus.n and not spn[want + 1]:
                    errors.append(f'{name}：ストローブが 2 周期')
                    strobes.discard(want + 1)
        if len(errors) > 20:
            break
    for i in sorted(strobes)[:5]:
        errors.append(f'縁 {i}：要らないストローブ（符号 {sc[i]}）')
    return len(bus.cycles), good, errors


def check_bus(pals, rng, runs=6, n=6000):
    cycles = good = 0
    errors = []
    for _ in range(runs):
        c, g, e = run_bus(pals, rng, n)
        cycles += c
        good += g
        errors += e
    return cycles, good, errors


# ---------------------------------------------------------------- RS と PRGBUS（§04）

class EmuReset:
    """エミュレータの dsp.rs の pins（DR-171）：CLKOUT ごとに、前の CLKOUT で取った CTRL.RESET（rs1）で RS・PRGBUS・
    数（0〜7。回路の C2–C0）を進め、それから rs1 を取り直す。"""

    def __init__(self):
        self.rs1 = True
        self.rs_low = False
        self.c = 0
        self.prgbus = False

    def edge(self, reset):
        rs1 = self.rs1
        self.rs1 = reset
        low, prg, c = self.rs_low, self.prgbus, self.c
        self.prgbus = rs1 and low and c >= PRGBUS_EDGE - 2
        if low:
            self.c = min(c + 1, 7)
        elif rs1:
            self.c = 0
        self.rs_low = rs1 or (low and (prg or c < 4))


def drs_edge(pal, regs, reset):
    env = {'RESET': reset, **regs}
    _, _, nxt = pal.eval(env)
    return nxt


def check_reset(pals, rng, runs=40, edges=600):
    pal = pals['DRS']
    errors = []
    # 1. エミュレータの規則と縁ごとに同じか（電源投入の状態はエミュレータと同じ）
    for r in range(runs):
        emu = EmuReset()
        regs = {'RS1': True, 'RSN': True, 'PRGN': True, 'C2': False, 'C1': False, 'C0': False}
        level = True
        left = rng.randint(1, 20)
        for k in range(edges):
            if left == 0:
                level = not level
                left = rng.choice((rng.randint(1, 3), rng.randint(1, 12), rng.randint(10, 40)))
            left -= 1
            regs = drs_edge(pal, regs, level)
            emu.edge(level)
            if regs['RSN'] == emu.rs_low or regs['PRGN'] == emu.prgbus:
                errors.append(f'run {r} 縁 {k}：RS {"L" if not regs["RSN"] else "H"}・PRGBUS {not regs["PRGN"]:d}、'
                              f'エミュレータ RS {"L" if emu.rs_low else "H"}・PRGBUS {emu.prgbus:d}')
                break
    # 2. 電源投入の 64 通りの状態から
    names = ('RS1', 'RSN', 'PRGN', 'C2', 'C1', 'C0')
    for v in range(64):
        for reset in (True, False):
            regs = {k: bool(v >> i & 1) for i, k in enumerate(names)}
            hist = []
            for k in range(14):
                regs = drs_edge(pal, regs, reset)
                hist.append((regs['RSN'], regs['PRGN']))
            want = (False, False) if reset else (True, True)
            settle = 9 if reset else 7
            if any(h != want for h in hist[settle:]):
                errors.append(f'電源投入 {v:02X}、RESET {reset:d}：{hist}')
            if any(not p and rs for rs, p in hist):
                errors.append(f'電源投入 {v:02X}、RESET {reset:d}：RS が H で PRGBUS')
    # 3. RS の Low は 5 サイクル以上（tw(R)）。RESET を 1 にする長さを 1〜12 縁で
    for width in range(1, 13):
        for gap in range(0, 4):
            regs = {'RS1': False, 'RSN': True, 'PRGN': True, 'C2': False, 'C1': False, 'C0': False}
            lows = []
            for k in range(40):
                reset = gap <= k < gap + width
                regs = drs_edge(pal, regs, reset)
                lows.append(not regs['RSN'])
            run = 0
            for x in lows + [False]:
                if x:
                    run += 1
                    continue
                if 0 < run < 5:
                    errors.append(f'RESET {width} 縁：RS の Low が {run} サイクル')
                run = 0
    return errors


# ---------------------------------------------------------------- 拍のラッチ（§04）

class EmuTick:
    """エミュレータの dsp.rs の拍のラッチ（DR-171）：CLKOUT の時刻 t の頭で、t − tc/2 までの拍を取り込み、RS の間は
    0。IN 2 は今の値を読んでから 0 にする。BIOSEL＝3 の BIO はこの頭の値。"""

    def __init__(self):
        self.tick = False
        self.seen = 0

    def head(self, beats, rs_low):
        if beats > self.seen:
            self.seen = beats
            self.tick = True
        if rs_low:
            self.tick = False

    def read(self):
        v = self.tick
        self.tick = False
        return v


def _cycle_kinds(rng, rsn):
    kinds = []
    k = 0
    while k < len(rsn):
        if not rsn[k]:
            kinds.append(None)
            k += 1
            continue
        c = rng.choices(('in0', 'in2', 'in3', 'out', 'x'), (1, 3, 1, 1, 8))[0]
        kinds.append(c)
        if c != 'x':
            kinds.append('x')            # IN・OUT の 2 サイクル目（次の命令の先読み）
            k += 2
        else:
            k += 1
    return kinds[:len(rsn)]


def run_sync(pals, rng, cycles=3000, tc=TC):
    """返す値：（拍の数、IN 2 の数、誤り）。"""
    pal = pals['DSY']
    ph = rng.uniform(0, tc)
    mid = [ph + k * tc + tc / 2 for k in range(cycles)]
    rsn = []
    level = True
    while len(rsn) < cycles:
        rsn += [level] * (rng.randint(30, 400) if level else rng.randint(1, 12))
        level = not level
    rsn = rsn[:cycles]
    kinds = _cycle_kinds(rng, rsn)
    # TRIGGER 3：立上りが拍。High と Low は CLKOUT の周期より長く、取りの縁の窓からずらす
    edges = []
    t = mid[0] + rng.uniform(WIN + 1, 3 * tc)          # 回路のレジスタの始めの値に合わせ、最初の取りの後から
    end = ph + cycles * tc
    while t < end:
        r = (t - mid[0]) % tc
        if r < WIN:
            t += WIN - r + 1
        elif r > tc - WIN:
            t += tc - r + WIN + 1
        edges.append(t)
        t += rng.uniform(tc + 3 * WIN, 5 * tc)
    trg = Wave(False, edges)
    beats = edges[0::2]
    emu = EmuTick()
    regs = {'BIO': True, 'R2D': False, 'TICK': False, 'TKP': False, 'TKS': False, 'INTN': True, 'SI4': False}
    errors = []
    reads = 0
    for k in range(cycles):
        n_seen = bisect.bisect_right(beats, mid[k] - tc)       # T_k − tc/2 ＝ 1 つ前の CLKOUT の立上り
        emu.head(n_seen, not rsn[k])
        kind = kinds[k]
        port = {'in0': 0, 'in2': 2, 'in3': 3}.get(kind)
        a = port if port is not None else rng.randrange(8)
        env = {'OR3': rng.random() < 0.5, 'IR4': rng.random() < 0.5, 'CMD': rng.random() < 0.5,
               'TRG3': trg.sample(mid[k], rng), 'RSN': rsn[k], 'BS1': True, 'BS0': True,
               'DEN': port is None, 'A2': bool(a & 4), 'A1': bool(a & 2), 'A0': bool(a & 1),
               'PS1': rng.random() < 0.5, **regs}
        _, _, regs = pal.eval(env)
        if regs['TICK'] != emu.tick:
            errors.append(f'CLKOUT {k}：拍のラッチ {regs["TICK"]:d}、エミュレータ {emu.tick:d}')
        if regs['BIO'] == regs['TICK']:
            errors.append(f'CLKOUT {k}：BIO {regs["BIO"]:d}、拍のラッチ {regs["TICK"]:d}')
        if kind == 'in2':
            reads += 1
            emu.read()
        if len(errors) > 20:
            break
    return len(beats), reads, errors


def tick_misses(pals, rng, cycles=3000, tc=TC):
    """TRIGGER 3 の High が CLKOUT の周期より短いとき、回路が取らない拍の数（エミュレータは全部取る）。
    IN 2 を読まず、RS もなしで、拍のたびに TICK が 1 になるかを数える。"""
    pal = pals['DSY']
    ph = rng.uniform(0, tc)
    edges = []
    t = rng.uniform(0, tc)
    while t < ph + cycles * tc:
        edges.append(t)
        edges.append(t + rng.uniform(20, tc - 3 * WIN))
        t = edges[-1] + rng.uniform(4 * tc, 8 * tc)
    trg = Wave(False, edges)
    beats = edges[0::2]
    regs = {'BIO': True, 'R2D': False, 'TICK': False, 'TKP': False, 'TKS': False, 'INTN': True, 'SI4': False}
    got = 0
    for k in range(cycles):
        m = ph + k * tc + tc / 2
        env = {'OR3': True, 'IR4': True, 'CMD': False, 'TRG3': trg.sample(m, rng), 'RSN': True, 'BS1': True,
               'BS0': True, 'DEN': True, 'A2': False, 'A1': False, 'A0': False, 'PS1': False, **regs}
        _, _, regs = pal.eval(env)
        if regs['TICK']:
            got += 1
            regs['TICK'] = False          # 読んだことにして消す（数えるため）
    return len([b for b in beats if b < ph + cycles * tc]), got


def check_sync(pals, rng, runs=4, cycles=3000):
    beats = reads = 0
    errors = []
    for _ in range(runs):
        b, r, e = run_sync(pals, rng, cycles)
        beats += b
        reads += r
        errors += e
    return {'beats': beats, 'reads': reads}, errors


# ---------------------------------------------------------------- 時計をまたぐ道（§04）

def check_cross(pals, rng, runs=300):
    """CTRL.RESET を 1 にしてから 0 に戻す。DSP のクロックの周期（160〜400 ns）と位相、書込みの時刻は乱数。
    返す値：（最悪の遅れ、誤り）。遅れの上限は dspboard.md §04 の表。"""
    drs, dbq = pals['DRS'], pals['DBQ']
    d_out = 9.0 + 5.0 + 15.0    # CLKOUT↓ → 74S244 → 74S04 → DRS（tCO）。DR-205
    errors = []
    worst = {}

    def note(k, v):
        worst[k] = max(worst.get(k, -1e9), v)

    for r in range(runs):
        tc = rng.uniform(160.0, 400.0)
        ph = rng.uniform(0, tc)
        w1 = rng.uniform(2000, 3000)
        # 68000 の書込みは 4 クロック（500 ns）以上の間をおく
        hold = rng.choice((rng.uniform(500, 1200), rng.uniform(3000, 6000)))
        w2 = w1 + hold
        reset = Wave(False, [w1, w2])
        regs = {'RS1': False, 'RSN': True, 'PRGN': True, 'C2': False, 'C1': False, 'C0': False}
        ev = []                     # (時刻, RSN, PRGN)
        k = 0
        while True:
            t = ph + k * tc
            if t > w2 + 30 * tc:
                break
            # RS1 は 74LS175 の Q（WCN↑＋CLK→Q）を取る。窓の中なら乱数
            regs = drs_edge(drs, regs, reset.sample(t - 15.0, rng))
            ev.append((t + d_out, regs['RSN'], regs['PRGN']))
            k += 1
        # PG：C16 の縁で PRGN を 2 段（DBQ の PG1・PG）
        pg_ev = []
        g = {'PG1': False, 'PG': False}
        times = [e[0] for e in ev]
        j = 0
        while j * P < ev[-1][0]:
            t = j * P
            i = bisect.bisect_right(times, t) - 1
            prgn = ev[i][2] if i >= 0 else True
            if i + 1 < len(ev) and abs(times[i + 1] - t) < WIN and ev[i + 1][2] != prgn:
                prgn = rng.random() < 0.5
            env = {n: rng.random() < 0.5 for n in dbq.inputs() + dbq.feedback()}
            env.update({'PRGN': prgn, 'PG1': g['PG1'], 'PG': g['PG']})
            _, _, nxt = dbq.eval(env)
            g = {'PG1': nxt['PG1'], 'PG': nxt['PG']}
            pg_ev.append((t + 15.0, g['PG']))
            j += 1

        def first(lst, idx, val, after):
            for e in lst:
                if e[0] > after and e[idx] == val:
                    return e[0]
            return None

        rs_dn = first(ev, 1, False, w1)
        prg_on = first(ev, 2, False, w1)
        prg_off = first(ev, 2, True, prg_on) if prg_on else None
        rs_up = first(ev, 1, True, rs_dn) if rs_dn else None
        tag = f'run {r}（tc {tc:.0f}、RESET {hold:.0f} ns）'
        if rs_dn is None or rs_up is None:
            errors.append(f'{tag}：RS が動かない')
            continue
        note('reset→RS↓', rs_dn - w1)
        if rs_dn - w1 > 2 * tc + 54.0:      # DR-205 で CLKOUT の 74S244 の 9 ns を足した（前は 45）
            errors.append(f'{tag}：RESET から RS↓ まで {rs_dn - w1:.0f} ns')
        if rs_up - rs_dn < 5 * tc - 1:
            errors.append(f'{tag}：RS の Low が {rs_up - rs_dn:.0f} ns（5 サイクルに足りない）')
        if prg_on is not None:
            if abs(prg_on - rs_dn - (PRGBUS_EDGE - 1) * tc) > 1:
                errors.append(f'{tag}：RS↓ から PRGBUS まで {prg_on - rs_dn:.0f} ns')
            pg_on = first(pg_ev, 1, True, prg_on)
            pg_off = first(pg_ev, 1, False, prg_off)
            note('PRGBUS→PG↑', pg_on - prg_on)
            note('reset 0→PRGBUS↓', prg_off - w2)
            note('PRGBUS↓→PG↓', pg_off - prg_off)
            if pg_on - prg_on > 2 * P + P + 25.0 + 15.0:
                errors.append(f'{tag}：PRGBUS から PG まで {pg_on - prg_on:.0f} ns')
            if prg_off - w2 > 2 * tc + 54.0:
                errors.append(f'{tag}：RESET の 0 から PRGBUS↓ まで {prg_off - w2:.0f} ns')
            if abs(rs_up - prg_off - tc) > 1:
                errors.append(f'{tag}：PRGBUS↓ から RS↑ まで {rs_up - prg_off:.0f} ns')
            if pg_off - prg_off > 2 * P + P + 25.0 + 15.0 or pg_off > rs_up + tc:
                errors.append(f'{tag}：PG↓ が遅い（PRGBUS↓ の {pg_off - prg_off:.0f} ns 後）')
        elif hold > 9 * 400.0:
            errors.append(f'{tag}：PRGBUS が出ない')
        for t, rsn, prgn in ev:
            if not prgn and rsn:
                errors.append(f'{tag}：{t:.0f} ns に RS が H で PRGBUS')
                break
    return worst, errors


# ---------------------------------------------------------------- 時間の予算（§06）

TIMES = {
    # 68000（HD68000-8。hostbus.md §09）、CLK8 の遅れ t_div
    'T_DIV': 9.0, 'CHSL': 60.0, 'CLDO': 70.0, 'ASI': 20.0, 'DICL': 15.0, 'SHDAH': 245.0,
    # PAL の A 品（fabric.md §03）。DIA は TIBPAL16L8-15C（tPD 15。fabric.md §09。DR-205）
    'PAL_TPD': 25.0, 'PAL_TCO': 15.0, 'PAL_TSU': 25.0, 'PAL15_TPD': 15.0,
    # A 基板の解読（hostbus.md §09）と B 基板への 74LS244・74LS245（input.md §08）、DSP 子基板の 74LS244・74LS245
    'ADEC': 25.0, 'LS138_G': 38.0, 'LS244': 18.0, 'LS244_EN': 30.0, 'LS244_DIS': 25.0, 'LS245': 12.0,
    'LS245_EN': 40.0, 'SKEW': 3.0,
    # B と DSP 子基板の間のヘッダと配線、片道 [P]
    'HDR': 1.5,
    # TI 1985 Vol 2：74S03、74S04、74S08、74S11、74S138、74S260
    'S03': 7.5, 'S04': 5.0, 'S08': 7.5, 'S11': 7.5, 'S138_SEL': 12.0, 'S138_EN': 11.0, 'S260': 6.0,
    # 74S244（データ→Y、p.3-821。DR-205 の番地と CLKOUT の緩衝）
    'S244': 9.0,
    # 74LS157（データ→Y）、74LS374（CLK→Q、tSU、保持、/OE→Q、/OE→Z）、74LS74A（CLK→Q、tSU、保持、/CLR→Q）、74LS21
    'LS157': 14.0, 'LS374_CQ': 28.0, 'LS374_TSU': 20.0, 'LS374_TH': 0.0, 'LS374_PZ': 28.0, 'LS374_DIS': 25.0,
    'LS74_CQ': 25.0, 'LS74_TSU': 20.0, 'LS74_TH': 5.0, 'LS74_CLR': 40.0, 'LS21': 15.0,
    # 引上げの立上り（1 kΩ）[P]
    'PULLUP_1K': 35.0,
    # HM6168H-55（MEM8505 p.112）：tAA・tACS 55。書込みの tWP・tCW・tDW と tLZ は資料から拾っていない [V]
    'RAM_TAA': 55.0, 'RAM_TACS': 55.0, 'RAM_TWP': 40.0, 'RAM_TCW': 40.0, 'RAM_TDW': 25.0, 'RAM_TDH': 0.0,
    'RAM_TLZ': 5.0,
    # TMS32010（台帳 §3.2・§3.3・§3.6。20 MHz、tc＝200）：td1 50、MEN↓・DEN↓ tc/4−5〜tc/4+15、MEN↑・DEN↑・WE↑
    # −10〜15、WE↓ tc/2−5〜tc/2+15、td8 tc/4+65、tv tc/4−10、tsu(D) 50、INT・BIO の tsu 50。
    # CLKOUT↑ の位置は tc/2±10 とする [V]
    'TD1': 50.0, 'STB_DN_MIN': 45.0, 'STB_DN_MAX': 65.0, 'STB_UP_MIN': -10.0, 'STB_UP_MAX': 15.0,
    'WE_DN_MIN': 95.0, 'WE_DN_MAX': 115.0, 'TD8': 115.0, 'TV': 40.0, 'DSP_TSU': 50.0, 'MID': 10.0,
    # td10：OUT・TBLW の後にデータバスを離すまで tc/4+30（特性値）
    'TD10': 80.0,
    # 67401（商用の C67401。MMI85 p.7-19、付録 A.1）：SO↓ → OR↑（tORH）、SO↑ → OR↓（tORL）、SI↑ → IR↓（tIRL）、
    # SI↓ → IR↑（tIRH）
    'ORH': 60.0, 'ORL': 55.0, 'IRL': 45.0, 'IRH': 45.0,
    # Fabric の STB1（TIBPAL16L8-15C。DR-175）。SI3・SO4 は q3 の間 H。RDY（PAL20R4A）は MCLK（q2＋tCO）で取る
    'STB': 15.0,
}


def budget():
    """（記号、経路、使える時間、遅れ、[V]）。時刻は書いた縁から（ns）。"""
    t = TIMES
    sk, h = t['SKEW'], t['HDR']
    y_at_b = t['T_DIV'] + t['CHSL'] + t['ADEC'] + t['LS138_G'] + t['LS244'] + sk     # S2 の縁 → Y2N（B）
    p_at_b = t['T_DIV'] + t['CHSL'] + t['ADEC'] + t['LS244'] + sk                    # S2 の縁 → PRGSN（B）
    a_at_b = t['T_DIV'] + t['CHSL'] + t['LS244'] + sk                                # S2 の縁 → AS・番地（B）
    mid_max = TC / 2 + t['MID']
    rows = [
        # ---- 68000 の側（§03）
        ('w_asq', 'AS → 74LS244 → ヘッダ → DBQ の ASQ（S2 から 2 つ目の縁、tSU）',
         2 * P, a_at_b + h + t['PAL_TSU'], False),
        ('w_vsel', 'VSEL：AS → ADEC0 → 74LS138 → 74LS244 → ヘッダ → DBC → DBQ（S2 から 4 つ目の縁、tSU）',
         4 * P, y_at_b + h + t['PAL_TPD'] + t['PAL_TSU'], False),
        ('w_psen', 'PSEN：AS → ADEC0（PRGSN）→ 74LS244 → ヘッダ → DBC → DBQ の SC（SPN の 1 つ前の縁 ＝ S2 から'
         ' 3 つ目、tSU）', 3 * P, p_at_b + h + t['PAL_TPD'] + t['PAL_TSU'], False),
        ('w_ds', '書込みの UDS・LDS（S4）→ 74LS244 → ヘッダ → DBQ（S4 から 2 つ目の縁、tSU）',
         2 * P, a_at_b + h + t['PAL_TSU'], False),
        ('w_dtack', 'DTACK：WQ（q0＋tCO）→ 74S03 → IODTKN → ヘッダ → 74S11 → 68000（q1 の立下り、tASI）',
         P - t['ASI'], t['PAL_TCO'] + t['S03'] + h + sk + t['S11'], False),
        ('w_release', 'DTACK の戻り：AS↑ → ヘッダ → 74S04 → 74S03 → 引上げ（tSHDAH）',
         t['SHDAH'], h + t['S04'] + t['S03'] + t['PULLUP_1K'] + sk, False),
        ('w_data', '書込みのデータ：D（S3 の立下り＋t_div＋tCLDO）→ 74LS245 → ヘッダ → 74LS175・74LS374・74LS74'
         '（ストローブの立上り ≧ q1、tSU）', 4 * P, t['T_DIV'] + t['CLDO'] + t['LS245'] + sk + h + t['LS374_TSU'],
         False),
        ('r_oe', 'CPU の読出し：Y2N → DBC（RLN・RRN）→ DRD・74LS374 の /OE・74LS244 の /G → ヘッダ → 74LS245 → 68000'
         '（S2 から 7 縁、tDICL）', 7 * P - t['DICL'],
         y_at_b + h + t['PAL_TPD'] + max(t['PAL_TPD'], t['LS374_PZ'], t['LS244_EN']) + h + t['LS245'] + sk, False),
        ('r_prog_cs', 'プログラム RAM の読出し：PRGSN → DBC（PSEN）→ DIA（RCS2N）→ 74S08 → HM6168H（tACS）→ 74LS245'
         ' → ヘッダ → 74LS245 → 68000（S2 から 7 縁、tDICL）', 7 * P - t['DICL'],
         p_at_b + h + t['PAL_TPD'] + t['PAL15_TPD'] + t['S08'] + t['RAM_TACS'] + t['LS245'] + h + t['LS245'] + sk,
         False),
        ('r_prog_g', 'プログラム RAM の読出し：PRGSN → DBC → DIA（BGN）→ 74LS245 の /G → ヘッダ → 74LS245 → 68000',
         7 * P - t['DICL'], p_at_b + h + t['PAL_TPD'] + t['PAL15_TPD'] + t['LS245_EN'] + h + t['LS245'] + sk, False),
        ('r_prog_a', 'プログラム RAM の読出し：番地（AS より前）→ 74LS244 → ヘッダ → 74LS157 → HM6168H（tAA）→ 74LS245'
         ' → ヘッダ → 74LS245 → 68000', 7 * P - t['DICL'],
         a_at_b + h + t['LS157'] + t['RAM_TAA'] + t['LS245'] + h + t['LS245'] + sk, False),
        ('p_as', 'プログラム RAM の書込み：番地（AS より前）→ 74LS244 → ヘッダ → 74LS157 が、/CS・/WE↓（ストローブ ＝ S2'
         ' から 4 縁＋最小 0。どちらも WPRN から DIA と 74S08 を通る）より前', 4 * P, a_at_b + h + t['LS157'], False),
        ('p_dw', 'プログラム RAM の書込み：D（S3 の立下り＋t_div＋tCLDO）→ 74LS245 → ヘッダ → 74LS245 → /WE↑'
         '（q1 ＋ 0、tDW）', 4 * P, t['T_DIV'] + t['CLDO'] + t['LS245'] + sk + h + t['LS245'] + t['RAM_TDW'], False),
        ('p_wp', 'プログラム RAM の書込み：/WE の幅（SPN の 1 周期 − 74S138・DIA・74S08 の立上りと立下りの差 10 とみる）'
         ' ≧ tWP', P - 10.0, t['RAM_TWP'], True),
        # ---- DSP の側（§04）。時刻は命令サイクルの頭の CLKOUT↓ から
        ('f_addr', 'フェッチ：番地（td1）→ 74LS157 → HM6168H（tAA）→ DSP（tsu(D)）', TC,
         t['TD1'] + t['LS157'] + t['RAM_TAA'] + t['DSP_TSU'], False),
        ('f_cs', 'フェッチ：MEN↓ → 74S08 → HM6168H（tACS）→ DSP（tsu(D)）', TC,
         t['STB_DN_MAX'] + t['S08'] + t['RAM_TACS'] + t['DSP_TSU'], False),
        ('i_en', 'IN：DEN↓ → DIB → 74LS244・74LS374 の許可 → DSP（tsu(D)）', TC,
         t['STB_DN_MAX'] + t['PAL_TPD'] + max(t['LS244_EN'], t['LS374_PZ']) + t['DSP_TSU'], False),
        ('i_tick', 'IN 2：拍のラッチ（CLKOUT↑＋tCO）→ 74LS244 → DSP（tsu(D)）', TC,
         mid_max + t['PAL_TCO'] + t['LS244'] + t['DSP_TSU'], False),
        ('i_release', 'IN の後のバスの明け渡し：DEN↑ → DIB → 74LS244・74LS374 の切り（最大）が、次のフェッチの MEN↓'
         '（最小 tc/4−5。特性値）→ HM6168H の tLZ より前', TC + t['STB_DN_MIN'] + t['RAM_TLZ'],
         TC + t['STB_UP_MAX'] + t['PAL_TPD'] + max(t['LS244_DIS'], t['LS374_DIS']), True),
        ('o_release', 'OUT・TBLW の後のバスの明け渡し：DSP がデータバスを離す（td10、特性値）のが、次のフェッチの'
         ' MEN↓（最小）→ 74S08 → HM6168H の tLZ より前（台帳 §3.2 の「バス衝突の目安」）',
         TC + t['STB_DN_MIN'] + t['RAM_TLZ'], TC + t['TD10'], True),
        ('o_sel', 'OUT・TBLW：番地（td1）→ 74S244 → 74S260 → DIB の WSELN が WE↓（最小）より前', t['WE_DN_MIN'],
         t['TD1'] + t['S244'] + t['S260'] + t['PAL_TPD'], False),
        ('o_dec', 'OUT：番地（td1）→ 74S244 → 74S138 の C・B・A が、/G2A（WE↓ の最小＋74S08 の最小 0）より前',
         t['WE_DN_MIN'], t['TD1'] + t['S244'] + t['S138_SEL'], False),
        ('o_su', 'OUT 1・2：データ（td8）→ 74LS374（W1N・W2N↑ ＝ WE↑ の最小＋0、tSU）', TC + t['STB_UP_MIN'],
         t['TD8'] + t['LS374_TSU'], False),
        ('o_hold', 'OUT 1・2：WE↑（最大）→ 74S08（RAMWEN）→ 74S138 → 74LS374 の CLK が、データの保持（CLKOUT↓＋tv）'
         'より前', TC + t['TV'], TC + t['STB_UP_MAX'] + t['S08'] + t['S138_EN'] + t['LS374_TH'], False),
        ('o_ps1', 'OUT 1：W1N↑（WE↑ の最大＋74S08＋74S138）→ 74LS74 の PS1 → DSY（次の CLKOUT↑ の最小、tSU）',
         TC + TC / 2 - t['MID'],
         TC + t['STB_UP_MAX'] + t['S08'] + t['S138_EN'] + t['LS74_CQ'] + t['PAL_TSU'], False),
        ('o_si_su', 'OUT 1：74LS374 の Q（W1N↑＋CLK→Q）が SI4↑（次の CLKOUT↑ の最小）より前',
         TC + TC / 2 - t['MID'], TC + t['STB_UP_MAX'] + t['S08'] + t['S138_EN'] + t['LS374_CQ'], False),
        ('o_si_h', 'OUT 1：SI4↓（2 つ後の CLKOUT↑＋tCO）が次の OUT 1 の W1N↑（2 サイクル後の WE↑ の最小）より前',
         3 * TC + t['STB_UP_MIN'], 2 * TC + mid_max + t['PAL_TCO'], False),
        ('o_clr', 'OUT 1：SI4↑ → 74S04 → 74S08 → PS1 の /CLR → Q が、次の CLKOUT↑（tSU）より前',
         TC - 2 * t['MID'], t['PAL_TCO'] + t['S04'] + t['S08'] + t['LS74_CLR'] + t['PAL_TSU'], False),
        ('t_dec', 'TBLW：番地（td1）→ 74S244 → 74S260 → DIA の入力が WE↓（最小）より前（DIA は WE と番地の AND なので、'
         'ひげを出さない）', t['WE_DN_MIN'], t['TD1'] + t['S244'] + t['S260'], False),
        ('t_cw', 'TBLW の書込みの幅：/CS↓（WE↓ の最大＋74S08（RAMWEN）＋DIA（-15）＋74S08）から /WE↑（WE↑ の最小＋0）'
         'まで ≧ tCW', TC + t['STB_UP_MIN'] - (t['WE_DN_MAX'] + t['S08'] + t['PAL15_TPD'] + t['S08']),
         t['RAM_TCW'], True),
        ('t_dw', 'TBLW：データ（td8）→ HM6168H（/WE↑ ＝ WE↑ の最小＋0、tDW）', TC + t['STB_UP_MIN'],
         t['TD8'] + t['RAM_TDW'], False),
        ('t_dh', 'TBLW：/WE↑（WE↑ の最大＋74S08）→ HM6168H の保持が、データの保持（CLKOUT↓＋tv）より前',
         TC + t['TV'], TC + t['STB_UP_MAX'] + t['S08'] + t['RAM_TDH'], False),
        ('t_wr', 'TBLW：番地の変わり（WE↑ の後。注4）は 74LS157 を通り、/WE↑ は 74S08 を通る。74LS157 の遅れ（資料に'
         '最小がないので典型 9）が 74S08 の最大より大きいこと（tWR 0）', 9.0, t['S08'], True),
        ('s_bio', 'BIO・INT：CLKOUT↑（最大）＋tCO → DSP（次の CLKOUT↓、tsu）', TC,
         mid_max + t['PAL_TCO'] + t['DSP_TSU'], False),
        ('s_rs', 'RS：CLKOUT↓ → 74S244 → 74S04 → DRS（tCO）→ DSP（次の CLKOUT↑、tsu(R)）', TC / 2 - t['MID'],
         t['S244'] + t['S04'] + t['PAL_TCO'] + t['DSP_TSU'], False),
        ('s_or', 'IN 0 の後の古い「語あり」：SO3↑（DEN↓ の最大＋DIB）→ 67401 の OR↓ → 74LS21 が、次の CLKOUT↑'
         '（最小、tSU）より前', TC + TC / 2 - t['MID'],
         t['STB_DN_MAX'] + t['PAL_TPD'] + t['ORL'] + t['LS21'] + t['PAL_TSU'], False),
        ('s_und', '続けての IN 0：SO3↓（DEN↑ の最大＋DIB）→ 67401 の OR↑（tORH）→ 74LS21 → 74S03 → 引上げ →'
         ' UNDERRUN の FF（次の SO3↑ ＝ 2 サイクル後の DEN↓ の最小、tSU）', 2 * TC + t['STB_DN_MIN'],
         TC + t['STB_UP_MAX'] + t['PAL_TPD'] + t['ORH'] + t['LS21'] + t['S03'] + t['PULLUP_1K'] + t['LS74_TSU'],
         False),
        ('s_ovr', '続けての OUT 1：SI4↓ → 67401 の IR↑ → 74LS21 → 74S03 → 引上げ → OVERRUN の FF（次の SI4↑、tSU）',
         2 * TC - 2 * t['MID'], t['PAL_TCO'] + t['IRH'] + t['LS21'] + t['S03'] + t['PULLUP_1K'] + t['LS74_TSU'],
         False),
        ('s_ir', 'OUT 1 の後の古い「空きあり」：SI4↑ → 67401 の IR↓ → 74LS21 が、その次の CLKOUT↑（最小、tSU）より前'
         '（それまでは PS1 で隠す）', TC - 2 * t['MID'], t['PAL_TCO'] + t['IRL'] + t['LS21'] + t['PAL_TSU'], False),
        # ---- Fabric の側（DR-175）：Fabric 自身のアクセスの結果が、次のスロットの中ほどの RDY に見える
        ('p_ir3', 'Fabric の Shift In の終わり：SI3↓（q0＋tCO＋STB）→ ヘッダ → 67401 の IR↑（tIRH）→ U53（74LS21）→'
         ' ヘッダ → Fabric の RDY（次の MCLK ＝ q2＋tCO、tSU）', 2 * P,
         t['STB'] + 2 * t['HDR'] + t['IRH'] + t['LS21'] + t['PAL_TSU'], False),
        ('p_or4', 'Fabric の Shift Out の終わり：SO4↓（q0＋tCO＋STB）→ ヘッダ → 67401 の OR↑（tORH）→ U54（74LS21）→'
         ' ヘッダ → Fabric の RDY（次の MCLK、tSU）', 2 * P,
         t['STB'] + 2 * t['HDR'] + t['ORH'] + t['LS21'] + t['PAL_TSU'], False),
    ]
    return rows


def check_budget():
    return [f'{k}：使える {a:.1f}、遅れ {d:.1f}' for k, _, a, d, v in budget() if a - d < 0 and not v]


def verilog_source(pals):
    """PAL ごとの module（dsp_<名前>）。HDL の模型（tests/dspboard_hdl）が使う。"""
    out = [
        '// DSP 子基板のつなぎの PAL の式（生成したファイル。手で直さない）。',
        '//',
        '// 元は tools/dspboard/pal/dspboard.pal（PALASM の式。docs/spec/dspboard.md）。作り直すには、リポジトリの根で',
        f'// `{REGEN_V}` を実行する。今の式と同じかは `py -m unittest discover -s tools/dspboard` で確かめる。',
        '//',
        '// 1 つの PAL を 1 つの module にし、口はピン（名前は式のまま、ピンの値）。出力は反転する（`/X := 積和` のピン X',
        '// は積和の否定）。ピン 1 のクロックは、その縁（clk）と許可（ce）に直した（DBQ は 16 MHz、DSY は CLKOUT、DRS は',
        '// CLKOUTN。ce は 1）。登録出力の電源投入時の値は INIT_<名前>（既定 1）。つなぎ方は tests/dspboard_hdl/dspboard.v。',
        '',
        '`timescale 1ns / 1ps',
        '`default_nettype none',
        '',
    ]
    for p in pals.values():
        out.append(palasm.verilog_module(p, prefix='dsp_'))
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
    ap.add_argument('--verilog', action='store_true', help='tests/dspboard_hdl/dspboard_pal.v を書く')
    ap.add_argument('--check', action='store_true', help='dspboard_pal.v が今の式と同じか')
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
        for key, _, avail, delay, v in budget():
            print(f'{key:10s} avail {avail:7.1f}  delay {delay:7.1f}  margin {avail - delay:6.1f}'
                  f'{"  [V]" if v else ""}')
        return 0
    pals = load()
    rng = random.Random(args.seed)
    bad = 0

    def show(errs):
        for e in errs[:10]:
            print('  ', e)

    for name, f in (('dbc', check_dbc), ('drd', check_drd), ('dia', check_dia), ('ports', check_ports),
                    ('dsy', check_dsy)):
        errs = f(pals)
        print(f'{name}: {len(errs)} errors')
        show(errs)
        bad += len(errs)
    errs = check_sc(pals, rng)
    print(f'sc: {len(errs)} errors')
    show(errs)
    bad += len(errs)
    c, g, errs = check_bus(pals, rng)
    print(f'bus: {c} cycles, {g} acknowledged, {len(errs)} errors')
    show(errs)
    bad += len(errs)
    errs = check_reset(pals, rng)
    print(f'reset: {len(errs)} errors')
    show(errs)
    bad += len(errs)
    counts, errs = check_sync(pals, rng)
    print(f'sync: {counts}, {len(errs)} errors')
    show(errs)
    bad += len(errs)
    n, got = tick_misses(pals, rng)
    print(f'short TRIGGER 3: circuit latched {got} of {n} beats (difference, not an error)')
    worst, errs = check_cross(pals, rng)
    print('cross: ' + ', '.join(f'{k} {v:.0f}' for k, v in worst.items()) + f', {len(errs)} errors')
    show(errs)
    bad += len(errs)
    errs = check_budget()
    print(f'budget: {len(errs)} errors')
    show(errs)
    bad += len(errs)
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
