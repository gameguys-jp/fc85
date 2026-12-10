"""A 基板の入出力の部（入力の窓、INPUT_IRQ、AXIS の掃引、ACIA の解読、B 基板へのホストバスの緩衝器と拡張の窓。
docs/spec/input.md、DR-164）の PAL の式と時間を確かめる。

PAL の式は `pal/input.pal`（DEC、IRQ、IRD、SEQ、BUF）。ほかの部品（74LS377×2、74S374×2、74LS688×2、74LS74、
74S03、74S257、74S74、74LS393、74LS670×4、ADC0809）は、ここで振る舞いの模型にする。

- DEC・IRD・BUF（組合せ）：入力の全部の組合せで、意図した論理と同じか。IRD は D0・D1・D3 を出す 74S257（U23）と
  合わせて見る（DR-214）。
- 割込み（`check_irq`）：CPU の立上り（CLK8）ごとに、IRQ・パッドの 2 段・74LS688×2・74LS74・74S74 を回し、68000 の
  バスサイクル（入力の窓の語・バイトの読み書き、ACIA、映像の窓の書込み、ほかのアクセス、内部の動作）、パッドの
  変化（縁の直前の変化は 1 段目が古い値か新しい値かを乱数で取る）、EXTRIG、RESET を乱数で混ぜる。参照の算法
  （エミュレータの規則：見える PORT が替わった縁で保留を立て、書込みの最初の縁で W1C と許可を書き、立てるほうが
  勝つ。IRQ は保留と許可の AND の 1 縁後）と縁ごとに同じか。74S74 の写し WQF が IRQ の WQ と同じか。
  書込みの DTACK（WQF と AS の 74S03）が、正しい語の
  書込みでだけ S4 の 1 クロック後の立下りに出て、ほかのサイクルの見る立下りには出ないか。
- AXIS の掃引（`check_seq`）：SEQ・74LS393・ADC0809（EOC の遅れと変換の時間は乱数）・74LS670×4 を回し、
  CPU の AXIS の読出しを混ぜる。74LS670 の語 q に IN(q) の変換の結果が入るか（AXISn は語 n＋2 mod 8）、
  START の幅、ALE の番地のセットアップ、/GW の幅と番地の保持、AS が L の縁で書かないこと、掃引の周期。
- 時間の予算（`--budget`）。

`py tools/input/input_logic.py` で全部を回す（--seed）。`--verilog` は HDL の模型（tests/hostbus_hdl）が使う
Verilog の PAL（input_pal.v）を書き、`--check` はそれが今の式と同じかを見る（DR-166）。
"""
import argparse
import math
import random
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / 'fabric'))
import palasm  # noqa: E402

PAL_FILE = HERE / 'pal' / 'input.pal'
ROOT = HERE.parents[1]
VERILOG_OUT = ROOT / 'tests' / 'hostbus_hdl' / 'input_pal.v'
REGEN_V = 'py tools/input/input_logic.py --verilog'
P8 = 125.0                    # CLK8 の周期（ns）
H = P8 / 2

STATUS_A, STATUS_B, STATUS_E = 0x01, 0x02, 0x08
W1C = STATUS_A | STATUS_B | STATUS_E
VALID = tuple(range(0x00, 0x14, 2)) + (0x18, 0x1A)      # DTACK を返す語のレジスタ
AXIS = tuple(range(0x04, 0x14, 2))


def load(text=None):
    pals = palasm.load(PAL_FILE) if text is None else palasm.parse(text, PAL_FILE.name)
    return {p.name: p for p in pals}


def pal_comb(pal, env):
    """組合せの PAL の出力：{名前: (値, 出しているか)}。"""
    comb, oe, _ = pal.eval(env)
    return {k: (comb[k], oe[k]) for k in comb}


def exhaustive(pal, names, intent, label, ev=pal_comb):
    errors = []
    for v in range(1 << len(names)):
        e = {k: bool(v >> i & 1) for i, k in enumerate(names)}
        got = ev(pal, e)
        for k, (val, oe) in intent(e).items():
            g = got[k]
            if g[1] != oe or (oe and g[0] != val):
                errors.append(f'{label} {k}：入力 {v:04X}、{g}、意図 {(val, oe)}')
    return errors


# ---------------------------------------------------------------- 組合せ（§04、§05、§08）

DEC_INPUTS = ('INPN', 'VWINN', 'Z2', 'A6', 'A5', 'A4', 'A3', 'A2', 'A1', 'ASN', 'RW', 'UDSN', 'LDSN')


def dec_intent(e):
    off = sum(int(e[f'A{i}']) << i for i in range(1, 5))         # 窓の中の 0x00–0x1E
    rw, uds, lds = e['RW'], not e['UDSN'], not e['LDSN']
    sel = not e['INPN'] and e['Z2'] and not e['A6'] and not e['A5']
    win = sel and not e['ASN']
    vwin = not e['VWINN'] and e['Z2'] and not e['A6'] and e['A5'] and not e['ASN']
    valid = off in VALID
    acia = off in (0x14, 0x16)
    wr = (win and not rw and uds and lds and valid) or (vwin and off < 0x08 and not rw and uds and lds)
    return {
        'ZRN': (not (win and rw and valid), True),
        'IODTKN': (not valid, win and rw and uds and lds),
        'IOVPAN': (not (not rw or uds), win and acia),
        'WSN': (not wr, True),
        'PRDN': (not (win and rw and off in (0x00, 0x02)), True),
        'AX0N': (not (win and rw and off in (0x04, 0x06, 0x10, 0x12)), True),
        'AX1N': (not (win and rw and 0x08 <= off <= 0x0E), True),
        'ACS': (sel and acia, True),
    }


def check_dec(pals):
    return exhaustive(pals['DEC'], DEC_INPUTS, dec_intent, 'DEC')


IRD_INPUTS = ('ZRN', 'A4', 'A3', 'A1', 'FA', 'FB', 'FE', 'EA', 'EB', 'EE', 'IRQ5N', 'CARTPN')


def ird_intent(e):
    en = not e['ZRN'] and e['A4'] and e['A3']
    if not e['A1']:
        v = (e['FA'] | e['FB'] << 1 | (not e['IRQ5N']) << 2 | e['FE'] << 3 | (not e['CARTPN']) << 4)
    else:
        v = e['EA'] | e['EB'] << 1 | e['EE'] << 3
    return {f'D{b}': (bool(v >> b & 1), en) for b in range(8)}


def ird_read(pal, e):
    """IRD と 74S257（U23）を合わせた D7–D0。U23 は /G ＝ SENN、S ＝ A1、A ＝ FA・FB・FE、B ＝ EA・EB・EE（DR-214）。
    SENN は出しっぱなしの出力でなければならないので、出していなければ許可を None にして食い違わせる。"""
    got = pal_comb(pal, e)
    val, oe = got['SENN']
    en = (not val) if oe else None
    out = {k: v for k, v in got.items() if k.startswith('D')}
    for b, (f, en_bit) in ((0, ('FA', 'EA')), (1, ('FB', 'EB')), (3, ('FE', 'EE'))):
        out[f'D{b}'] = (e[en_bit] if e['A1'] else e[f], en)
    return out


def check_ird(pals):
    return exhaustive(pals['IRD'], IRD_INPUTS, ird_intent, 'IRD', ird_read)


BUF_INPUTS = ('IOAN', 'A18', 'A17', 'A16', 'A12', 'PRGSN', 'A23', 'A22', 'A21', 'A20', 'ASN', 'RW')


def buf_intent(e):
    w = e['A18'] << 2 | e['A17'] << 1 | e['A16']
    bwin = not e['IOAN'] and not e['A12'] and 1 <= w <= 5
    exp = not e['ASN'] and not e['A23'] and not e['A22'] and e['A21'] and e['A20']
    return {'BDEN': (not (bwin or not e['PRGSN'] or exp), True), 'EXPN': (not exp, True),
            'BDIR': (not e['RW'], True)}


def check_buf(pals):
    return exhaustive(pals['BUF'], BUF_INPUTS, buf_intent, 'BUF')


# ---------------------------------------------------------------- バスサイクル（CPU の立上りごと）

class Edges:
    """68000 のバスを CPU の立上り（CLK8）ごとに並べたもの。

    as_rise[t]：立上り t で AS が L（SEQ が見る）。as_fall[t]：t の後の立下りで AS が L。wsn[t]：DEC の WSN
    （ピンの値、True が H）。a4・a3・a1・data：WSN が L の縁の番地とデータ（ほかの縁は乱数）。first[t]：入力の窓の
    正しい語の書込みの最初の縁なら (offset, data)。sample[t]：t の後の立下りで 68000 が DTACK を見るなら、WQ の
    DTACK の期待値。rstn[t]：RESET。axis[t]：AXIS の読出しのサイクルの S2 の縁なら語の番号（74LS670 の q）。
    """

    MIX = (('iw', 10), ('ir', 6), ('ib', 2), ('ia', 2), ('vw', 4), ('other', 10), ('idle', 4), ('reset', 0.3))

    def __init__(self, rng, n, mix=None):
        self.n = n
        self.as_rise = [False] * n
        self.as_fall = [False] * n
        self.wsn = [True] * n
        self.a4 = [rng.random() < 0.5 for _ in range(n)]
        self.a3 = [rng.random() < 0.5 for _ in range(n)]
        self.a1 = [rng.random() < 0.5 for _ in range(n)]
        self.data = [rng.randrange(1 << 16) for _ in range(n)]
        self.first = [None] * n
        self.sample = [None] * n
        self.rstn = [True] * n
        self.axis = [None] * n
        self.cycles = []
        kinds, weights = zip(*(mix or self.MIX))
        t = 0
        linger = False                  # 前のサイクルが正しい語の書込み（WSN が次の S0 の縁に残りうる）
        for i in range(4):              # 電源投入のリセット
            self.rstn[i] = False
        t = 4
        while t < n:
            kind = rng.choices(kinds, weights)[0]
            if linger and rng.random() < 0.5:
                self.wsn[t] = False     # 前の書込みの WSN（AS↑＋DEC）がまだ L。番地とデータは乱数のまま
            prev_bus = linger or (self.cycles and self.cycles[-1][0] not in ('idle', 'reset')
                                  and self.cycles[-1][2] == t)
            linger = False
            if kind == 'reset':
                k = rng.randint(3, 10)
                for i in range(t, min(n, t + k)):
                    self.rstn[i] = False
                self.cycles.append(('reset', t, t + k))
                t += k
                continue
            if kind == 'idle':
                k = rng.randint(1, 5)
                self.cycles.append(('idle', t, t + k))
                t += k
                continue
            off, word, rw = 0, True, True
            if kind == 'iw':
                off = rng.choice(VALID + (0x18, 0x1A, 0x18, 0x1A, 0x1C, 0x1E))
                rw = False
            elif kind == 'ir':
                off = rng.choice(VALID + (0x1C,))
            elif kind == 'ib':          # 入力の窓のバイトの書込み（バスエラー）
                off = rng.choice(VALID)
                rw, word = False, False
            elif kind == 'ia':          # ACIA（VPA）
                off = rng.choice((0x14, 0x16))
                rw = rng.random() < 0.5
            elif kind == 'vw':          # 映像の窓の PAL_CTRL・VIDEO_IRQ・LINE・LINE_CMP の書込み
                off = rng.choice((0x20, 0x22, 0x24, 0x26))
                rw = False
            good_w = (kind == 'iw' and off in VALID) or kind == 'vw'
            if good_w:
                n_e = 5                 # 1 ウェイト
            elif kind == 'ir' and off in VALID:
                n_e = 4
            elif kind == 'other':
                n_e = rng.randint(4, 8)
            else:
                n_e = rng.randint(6, 20)   # VPA かバスエラー（短くした）
            e0 = t
            if e0 + n_e > n:
                break
            self.as_rise[e0] = bool(prev_bus) and rng.random() < 0.5    # 前の AS の戻り（tCLSH）が S0 の縁より後
            for i in range(1, n_e):
                self.as_fall[e0 + i] = True
            for i in range(2, n_e):
                self.as_rise[e0 + i] = True
            for i in range(2, n_e - 1):
                self.sample[e0 + i] = good_w and i == 3
            if good_w:
                d = rng.randrange(1 << 16)
                for i in (3, 4):
                    self.wsn[e0 + i] = False
                    self.a4[e0 + i] = bool(off >> 4 & 1)
                    self.a3[e0 + i] = bool(off >> 3 & 1)
                    self.a1[e0 + i] = bool(off >> 1 & 1)
                    self.data[e0 + i] = d
                if kind == 'iw':
                    self.first[e0 + 3] = (off, d)
                linger = True
            if kind == 'ir' and off in AXIS:
                self.axis[e0 + 1] = (off >> 1) & 7
            self.cycles.append((kind, e0, e0 + n_e))
            t = e0 + n_e
        self.n = min(self.n, t)


# ---------------------------------------------------------------- 割込み（§05）

class Port:
    """パッドの 1 段目・2 段目の 74LS377 と 74LS688（1 つのポート。ピンの L がボタンの押下）。"""

    def __init__(self, rng):
        self.raw = rng.randrange(256)
        self.s1 = self.s2 = self.raw
        self.racing = 0

    def change(self, rng):
        bit = 1 << rng.randrange(8)
        if (self.racing | 0) & bit:
            return
        self.raw ^= bit
        if rng.random() < 0.5:
            self.racing |= bit          # 縁の直前に替わった

    def eqn(self):
        """74LS688 の P=Q̄（等しいと L）。"""
        return self.s1 != self.s2

    def clock(self, rng):
        keep = self.racing & rng.randrange(256)     # 1 段目が古い値を取るビット
        changed = self.s1 != self.s2
        self.s2 = self.s1
        self.s1 = self.raw ^ keep
        self.racing = 0
        return changed


def run_irq(pals, rng, n=20000, mix=None):
    """返す値：（W1C と許可の書込みの数、保留を立てた数、誤り）。"""
    pal = pals['IRQ']
    bus = Edges(rng, n, mix)
    pa, pb = Port(rng), Port(rng)
    x_raw, x1, x2 = False, False, False
    x_late, x_hold = False, 0
    pulses = detected = 0
    regs = {k: False for k in ('FA', 'FB', 'FE', 'EA', 'EB', 'EE', 'WQ', 'IRQ')}
    status = enable = 0
    writes = sets = 0
    errors = []
    for t in range(bus.n):
        env = {'WSN': bus.wsn[t], 'A4': bus.a4[t], 'A3': bus.a3[t], 'A1': bus.a1[t],
               'D0': bool(bus.data[t] & 1), 'D1': bool(bus.data[t] & 2), 'D3': bool(bus.data[t] & 8),
               'EQAN': pa.eqn(), 'EQBN': pb.eqn(), 'X1': x1, 'X2': x2, 'RSTN': bus.rstn[t], **regs}
        _, _, nxt = pal.eval(env)
        # 参照：縁の前の値から
        irq_ref = bool(status & enable)
        setb = (STATUS_A if pa.eqn() else 0) | (STATUS_B if pb.eqn() else 0) | (STATUS_E if x1 and not x2 else 0)
        if x1 and not x2:
            detected += 1
        if not bus.rstn[t]:
            status = enable = 0
        else:
            f = bus.first[t]
            if f is not None and f[0] == 0x18:
                status &= ~(f[1] & W1C)
                writes += 1
            elif f is not None and f[0] == 0x1A:
                enable = f[1] & W1C
                writes += 1
            status |= setb
            sets += bool(setb)
        regs = nxt
        got_s = (regs['FA'] and STATUS_A) | (regs['FB'] and STATUS_B) | (regs['FE'] and STATUS_E)
        got_e = (regs['EA'] and STATUS_A) | (regs['EB'] and STATUS_B) | (regs['EE'] and STATUS_E)
        if got_s != status or got_e != enable or regs['IRQ'] != irq_ref:
            errors.append(f'縁 {t}：STATUS {got_s:X}（参照 {status:X}）、ENABLE {got_e:X}（{enable:X}）、'
                          f'IRQ {regs["IRQ"]}（{irq_ref}）')
            if len(errors) > 20:
                break
        # 74S74（U24）の写し：同じ縁で WSN を取り、/Q が WQF（DR-214）。IRQ の WQ と同じでなければならない
        wqf = not bus.wsn[t]
        if wqf != regs['WQ']:
            errors.append(f'縁 {t}：WQF {wqf}、WQ {regs["WQ"]}')
        # WQF の DTACK（74S03：WQF と AS）を 68000 が見る立下り
        if bus.sample[t] is not None:
            dt = wqf and bus.as_fall[t]
            if dt != bus.sample[t]:
                errors.append(f'縁 {t}：WQF の DTACK {dt}（期待 {bus.sample[t]}）')
        # 同じ縁でパッドの 2 段と 74LS74 が取り込む
        pa.clock(rng)
        pb.clock(rng)
        x2 = x1
        x1 = (not x_raw) if (x_late and rng.random() < 0.5) else x_raw
        x_late = False
        # 縁と縁の間の非同期の出来事
        for p in (pa, pb):
            if rng.random() < 0.03:
                p.change(rng)
        x_hold += 1
        if x_hold >= 2 and rng.random() < 0.15:
            x_raw = not x_raw
            x_hold = 0
            x_late = rng.random() < 0.5
            pulses += x_raw
    if abs(pulses - detected) > 1:
        errors.append(f'EXTRIG：立上り {pulses}、検出 {detected}')
    return writes, sets, errors


def check_irq(pals, rng, runs=6, n=20000):
    errors = []
    writes = sets = 0
    for _ in range(runs):
        w, s, e = run_irq(pals, rng, n)
        writes += w
        sets += s
        errors += e
    return writes, sets, errors


# ---------------------------------------------------------------- AXIS の掃引（§06）

ADC_CLOCK = 16 * P8            # 74LS393 の QD：CLK8÷16 ＝ 500 kHz
T_EOC = 8 * ADC_CLOCK + 2000.0  # START↑ から EOC↓ まで（0〜8 クロック＋2 µs）
T_CONV = (57.6 * ADC_CLOCK, 74.2 * ADC_CLOCK)   # 変換（640 kHz で 90〜116 µs をクロックの数にした）


def run_seq(pals, rng, n=40000, mix=None):
    """返す値：（書いた数、掃引の最大の間隔（縁）、誤り）。"""
    pal = pals['SEQ']
    bus = Edges(rng, n, mix or (('ir', 8), ('other', 10), ('idle', 3), ('iw', 2)))
    regs = {k: False for k in ('S2', 'S1', 'S0', 'ES', 'STRT', 'INC')}
    regs.update({'WE0N': True, 'WE1N': True})
    analog = [rng.randrange(256) for _ in range(8)]
    q = 0
    q_changed = -10                 # INC↓ の縁
    conv = None                     # (番地, 値, EOC↓ の時刻, 終わりの時刻)
    latch = None                    # (番地, 値, 有効になる時刻)
    eoc = True
    ale_edge = start_edge = None
    we_edge = None
    mem = {}
    last = {}
    gaps = []
    writes = 0
    errors = []
    for t in range(bus.n):
        now = t * P8
        # ADC0809：EOC の線（縁の直前 tSU の中で替わるなら、ES はどちらも取りうる）
        eoc_now, eoc_racing = eoc, False
        if conv is not None:
            addr, val, t_low, t_end = conv
            lvl = not (t_low <= now - 25.0 < t_end)
            lvl_after = not (t_low <= now < t_end)
            eoc_now = lvl_after
            eoc_racing = lvl != lvl_after
            if now >= t_end:
                latch = (addr, val, t_end - ADC_CLOCK)
                conv = None
        es_in = (not eoc_now) if (eoc_racing and rng.random() < 0.5) else eoc_now
        q_seen = q if t - q_changed >= 1 else q_prev
        env = {'EOC': es_in, 'ASN': not bus.as_rise[t], 'Q2': bool(q_seen >> 2 & 1), 'RSTN': bus.rstn[t], **regs}
        _, _, nxt = pal.eval(env)
        # 出力の変化（この縁）
        if nxt['STRT'] and not regs['STRT']:
            ale_edge = start_edge = t
            if t - q_changed < 2:
                errors.append(f'縁 {t}：ALE↑ が番地の変化（縁 {q_changed}）から 2 縁未満')
            conv_addr = q
        if regs['STRT'] and not nxt['STRT']:
            if start_edge is None or t - start_edge < 3:
                errors.append(f'縁 {t}：START の幅が 3 縁未満')
            t_low = start_edge * P8 + rng.uniform(0, T_EOC)
            t_end = now + rng.uniform(*T_CONV)
            t_low = min(t_low, t_end - ADC_CLOCK)
            conv = (conv_addr, analog[conv_addr], t_low, t_end)
            eoc = True
        for pair, pin in ((0, 'WE0N'), (1, 'WE1N')):
            if regs[pin] and not nxt[pin]:
                we_edge = t
                if bus.as_rise[t]:
                    errors.append(f'縁 {t}：AS が L の縁で 74LS670 に書いた')
                if latch is None or latch[2] > now:
                    errors.append(f'縁 {t}：ADC の結果がまだない')
                    continue
                if pair != q >> 2 or latch[0] != q:
                    errors.append(f'縁 {t}：組 {pair}・q {q} に番地 {latch[0]} の結果を書いた')
                word = q
                mem[word] = latch[1]
                writes += 1
                if word in last:
                    gaps.append(t - last[word])
                last[word] = t
            if not regs[pin] and nxt[pin] and t - (we_edge or 0) != 1:
                errors.append(f'縁 {t}：/GW の幅が 1 縁でない')
        if regs['INC'] and not nxt['INC']:
            if we_edge is None or t - we_edge < 2:
                errors.append(f'縁 {t}：/GW↑ の後 1 縁より前に番地が替わる')
            q_prev = q
            q = (q + 1) & 7
            q_changed = t
        elif t - q_changed >= 1:
            q_prev = q
        regs = nxt
        if bus.axis[t] is not None:
            w = bus.axis[t]
            # 読出しの S2 の縁（t）の後、S4・S6 の縁（t＋1、t＋2）で書いてはならない（74LS670 の読出しの間）
            for k in (t + 1, t + 2):
                if k < bus.n and not bus.as_rise[k]:
                    errors.append(f'縁 {t}：AXIS の読出しの S4・S6 の縁で AS が H')
        # アナログの値はときどき替わる
        if rng.random() < 0.001:
            analog[rng.randrange(8)] = rng.randrange(256)
        if len(errors) > 20:
            break
    # 掃引の周期の上限：1 チャネルは START 3、EOC↓ まで、変換、EOC の同期 2、AS 待ち、書込みと番地の 4
    per = 3 + math.ceil((T_EOC + T_CONV[1]) / P8) + 2 + 20 + 4
    bound = 8 * per
    worst = max(gaps, default=0)
    if worst > bound:
        errors.append(f'掃引の間隔 {worst} 縁（上限 {bound}）')
    if len(last) < 8:
        errors.append(f'書いた語が {len(last)} 個')
    return writes, worst, errors


def check_seq(pals, rng, runs=2, n=40000):
    errors = []
    writes = worst = 0
    for _ in range(runs):
        w, g, e = run_seq(pals, rng, n)
        writes += w
        worst = max(worst, g)
        errors += e
    return writes, worst, errors


def check_seq_reset(pals):
    """RSTN で、どの段からも SET2（000）に戻り、/GW を出さず、INC と STRT を下げるか。"""
    errors = []
    pal = pals['SEQ']
    for v in range(1 << 8):
        regs = {k: bool(v >> i & 1) for i, k in enumerate(('S2', 'S1', 'S0', 'ES', 'STRT', 'INC', 'WE0N', 'WE1N'))}
        for eoc in (False, True):
            for asn in (False, True):
                _, _, nxt = pal.eval({'EOC': eoc, 'ASN': asn, 'Q2': True, 'RSTN': False, **regs})
                if nxt['S2'] or nxt['S1'] or nxt['S0'] or nxt['STRT'] or nxt['INC'] or not nxt['WE0N'] \
                        or not nxt['WE1N']:
                    errors.append(f'SEQ のリセット：{regs} → {nxt}')
    return errors


# ---------------------------------------------------------------- 時間の予算（§09）

TIMES = {
    # 68000（HD68000-8。host-acrtc-interface.md §3、HD68000.md §2.5）
    'CHSL': 60.0, 'CLSH': 70.0, 'CLAV': 70.0, 'ASI': 20.0, 'DICL': 15.0, 'SHDAH': 245.0, 'VMLEH': 200.0,
    # PAL の A 品（PAL.md）。3 ステートの出力の許可は tPD と同じとした
    'PAL_TPD': 25.0, 'PAL_TCO': 15.0, 'PAL_TSU': 25.0,
    # hostbus.md §09：ADEC0（PAL20L8A）、74LS138 の /G2A → Y、74S11
    'ADEC': 25.0, 'LS138_G': 38.0, 'S11': 7.5,
    # TI 1981（TITTL81）：74S03、74LS377、74S258、74LS74A、74LS244、74LS670、74LS393
    'S03': 7.5, 'LS377_CQ': 27.0, 'LS377_TSU': 20.0, 'S258_DATA': 6.0, 'S258_EN': 21.0,
    'LS74_CQ': 40.0, 'LS74_TSU': 20.0, 'LS244_EN': 30.0,
    'LS670_RS': 45.0, 'LS670_EN': 40.0, 'LS670_WQ': 50.0, 'LS670_TW': 25.0,
    'LS393_QD': 60.0,
    # TI 1985 第 2 巻：74LS688 の P → P=Q（tPHL 30）[D TITTL85V2 p.3-1301]
    'LS688': 30.0,
    # TI 1985 第 2 巻（DR-214）：74S257 のデータ → Y 7.5・選択 15・許可 21 [D TITTL85V2 p.3-861]、
    # 74S374 の CLK → Q 17・tSU 5 [D p.3-1026, p.3-1027]、74S74 の CLK → Q 9・tSU 3 [D p.3-303]
    'S257_DATA': 7.5, 'S257_SEL': 15.0, 'S257_EN': 21.0, 'S374_CQ': 17.0, 'S374_TSU': 5.0,
    'S74_CQ': 9.0, 'S74_TSU': 3.0,
    # ADC0809（National の 1982 年の Linear Databook p.8-60〜8-62）：START の幅、ALE の前の番地のセットアップ
    'ADC_TWS': 200.0, 'ADC_TS': 50.0,
    # MC6850（1 MHz 品。MC6850.md）：番地とチップセレクトのセットアップ（E↑ の前）
    'ACIA_TAS': 80.0,
    # 引上げの立上り：1 kΩ と約 50 pF の 0.7τ、ADC の制御の 4.7 kΩ（TTL の H から 3.5 V まで）[P]
    'PULLUP_1K': 35.0, 'PULLUP_ADC': 40.0,
    # 入力基板へのコネクタと配線の遅れ（CLK8 と信号）[P]
    'SKEW': 3.0,
    # 入力基板の AS と A6–A1 は、A 基板の 74LS244（B へと同じ緩衝した線）を通る（DR-203）[D TITTL81]
    'ABUF': 18.0,
}


def budget():
    """（記号、経路、使える時間、遅れ）。CPU の側は S2 の立上りか CPU の立上り（CLK8）から（ns）。"""
    t = TIMES
    inp = t['CHSL'] + t['ADEC'] + t['LS138_G']          # S2↑ → INPN
    sk = t['SKEW']
    rows = [
        # ---- 入力の窓の読出し（0 ウェイト）と ACIA の VPA
        ('r_dtack', '読出しの DTACK：AS（S2＋tCHSL）→ ADEC0 → 74LS138 → DEC（IODTKN）→ 74S11 → 68000（S4 の立下り、tASI）',
         3 * H, inp + sk + t['PAL_TPD'] + t['S11'] + t['ASI']),
        ('r_vpa', 'ACIA の VPA：同じ道 → DEC（IOVPAN）→ 74S11 → 68000（S4 の立下り、tASI）。書込みも同じ',
         3 * H, inp + sk + t['PAL_TPD'] + t['S11'] + t['ASI']),
        ('r_port', 'PORT：2 段目の 74S374（CLK8↑＋tCO）→ 74S258 → 68000（立下り、tDICL）。毎縁で替わりうる',
         H - t['DICL'], sk + t['S374_CQ'] + t['S258_DATA'] + sk),
        ('r_port_en', 'PORT：PRDN（S2 から）→ 74S258 の /G → 68000（S6 の後の立下り、tDICL）',
         5 * H - t['DICL'], inp + sk + t['PAL_TPD'] + t['S258_EN'] + sk),
        ('r_axis', 'AXIS：AX0N・AX1N（S2 から）→ 74LS670 の /GR → 68000（tDICL）',
         5 * H - t['DICL'], inp + sk + t['PAL_TPD'] + t['LS670_EN'] + sk),
        ('r_axis_rs', 'AXIS：A2・A1（S0 の立下り＋tCLAV ＝ S2−62.5＋70）→ 74LS244 → 74LS670 の RA・RB → 68000（tDICL）',
         5 * H - t['DICL'], t['CLAV'] - H + t['ABUF'] + t['LS670_RS'] + 2 * sk),
        ('r_axis_we', 'AXIS：SEQ が AS の H を見た縁（S2 の縁が最後）の /GW↓（tCO）→ 74LS670 の出力 → 68000（S6 の後の立下り、tDICL）',
         5 * H - t['DICL'], sk + t['PAL_TCO'] + t['LS670_WQ'] + sk),
        ('r_status', 'STATUS・ENABLE：IRQ の保留（CLK8↑＋tCO）→ 74S257（U23）→ 68000（立下り、tDICL）',
         H - t['DICL'], sk + t['PAL_TCO'] + t['S257_DATA'] + sk),
        ('r_status_en', 'STATUS・ENABLE の許可：ZRN（S2 から）→ IRD（SENN）→ 74S257 の /G → 68000（S6 の後の立下り、tDICL）',
         5 * H - t['DICL'], inp + sk + 2 * t['PAL_TPD'] + t['S257_EN'] + sk),
        ('r_status_sel', 'STATUS・ENABLE の選択：A1（S0 の立下り＋tCLAV ＝ S2−62.5＋70）→ 74LS244 → 74S257 の S → 68000（tDICL）',
         5 * H - t['DICL'], t['CLAV'] - H + t['ABUF'] + t['S257_SEL'] + 2 * sk),
        ('r_zero', '上位 8 bit の 0：ZRN（S2 から）→ 74LS244 の /G → 68000（tDICL）',
         5 * H - t['DICL'], inp + sk + t['PAL_TPD'] + t['LS244_EN'] + sk),
        # ---- 書込み（1 ウェイト）
        ('w_wsn', '書込みの WSN：UDS・LDS（S4＋tCHSL）→ DEC → IRQ・74S74（次の CPU の立上り、IRQ の tSU）',
         P8 - t['PAL_TSU'], t['CHSL'] + sk + t['PAL_TPD']),
        ('w_dtack', '書込みの DTACK：WQF（74S74、CLK8↑＋tCO）→ 74S03 → IODTKN → 74S11 → 68000（その立下り、tASI）',
         H - t['ASI'], sk + t['S74_CQ'] + t['S03'] + sk + t['S11']),
        ('w_release', 'DTACK の戻り：AS↑ → 74LS244 → 74S03（AS）→ 74S03（IODTKN）→ 引上げ（tSHDAH）',
         t['SHDAH'], t['ABUF'] + 2 * t['S03'] + t['PULLUP_1K'] + sk),
        ('w_next', '次のサイクル：前の書込みの WQF が S2 の縁（＋tCO）まで残り、新しい AS と 74S03 で重なると DTACK に'
         'ひげが出うる。ひげの終わり（WQF↓ → 74S03 → 引上げ → 74S11）が S4 の立下り（tASI）より先',
         3 * H - t['ASI'], sk + t['S74_CQ'] + t['S03'] + t['PULLUP_1K'] + sk + t['S11']),
        ('w_wsn_off', 'WSN の戻り：AS↑（S7 の立下り＋tCLSH）→ 74LS244 → DEC → 次の S2 の縁（tSU）。WQ と W がその縁で落ちる',
         3 * H - t['PAL_TSU'], t['CLSH'] + t['ABUF'] + sk + t['PAL_TPD']),
        ('w_data', 'W1C・許可のデータ：D（S3 の立下り＋tCLDO 70）→ IRQ（S4 の 1 クロック後の立上り、tSU）',
         3 * H - t['PAL_TSU'], 70.0 + sk),
        # ---- 同期化と割込み
        ('pad_eq', 'パッド：1 段目の 74LS377（tCO）→ 74LS688 → IRQ（次の縁、tSU）。残りが準安定の解ける時間',
         P8 - t['PAL_TSU'], t['LS377_CQ'] + t['LS688']),
        ('pad_s2', 'パッド：1 段目の 74LS377 → 2 段目の 74S374（tSU）', P8 - t['S374_TSU'], t['LS377_CQ']),
        ('x_sync', 'EXTRIG：74LS74 の X1（tCO）→ IRQ・X2（次の縁、tSU）', P8 - t['PAL_TSU'], t['LS74_CQ']),
        ('irq_out', 'IRQ（tCO）→ 74S03 → レベル 1 の線 → 74LS148（CPU は命令の境で見る。遅れは 1 縁に収まる）',
         P8, t['PAL_TCO'] + t['S03'] + sk),
        # ---- AXIS の掃引
        ('seq_es', 'EOC → ES（準安定の解ける時間の残り）→ S2–S0（次の縁、tSU）', P8 - t['PAL_TSU'], t['PAL_TCO']),
        ('seq_as', 'AS（CLK8↑＋tCHSL）→ 74LS244 → SEQ（次の縁、tSU）', P8 - t['PAL_TSU'], t['CHSL'] + t['ABUF'] + sk),
        ('seq_ale', 'INC↓（tCO）→ 74LS393（→ QC）→ 引上げ → ADC の ADD → ALE↑（2 縁後、ts）',
         2 * P8 - t['ADC_TS'], t['PAL_TCO'] + t['LS393_QD'] + t['PULLUP_ADC']),
        ('seq_start', 'START・ALE の幅（3 縁。立上りは tCO の最大と引上げ、立下りは tCO の最小 0）≧ tWS・tWALE',
         3 * P8 - t['PAL_TCO'] - t['PULLUP_ADC'], t['ADC_TWS']),
        ('seq_we', '74LS670 の /GW の幅（1 縁）≧ tw', P8 - t['PAL_TCO'], t['LS670_TW']),
        # ---- ACIA（VPA のサイクル）
        ('acia_cs', 'ACIA の CS2̄ ＝ VMA̅：VMA↓ → E↑（tVMLEH）≧ tCS。CS0（ACS）と RS は AS の後すぐ',
         t['VMLEH'], t['ACIA_TAS']),
    ]
    return rows


def check_budget():
    return [f'{k}：使える {a:.1f}、遅れ {d:.1f}' for k, _, a, d in budget() if a - d < 0]


def verilog_source(pals):
    """PAL ごとの module（inp_<名前>）。"""
    out = [
        '// A 基板の入出力の部の PAL の式（生成したファイル。手で直さない）。',
        '//',
        '// 元は tools/input/pal/input.pal（PALASM の式。docs/spec/input.md）。作り直すには、リポジトリの根で',
        f'// `{REGEN_V}` を実行する。今の式と同じかは `py -m unittest discover -s tools/input` で確かめる。',
        '//',
        '// 1 つの PAL を 1 つの module にし、口はピン（名前は式のまま、ピンの値）。出力は反転する（`/X := 積和` のピン X',
        '// は積和の否定）。ピン 1 のクロック（CLK8）は、16 MHz の縁（clk）と、その縁で CLK8 が立ち上がる許可（ce）に',
        '// 直した。登録出力の電源投入時の値は INIT_<名前>（既定 1）。つなぎ方は tests/hostbus_hdl/input.v。',
        '',
        '`timescale 1ns / 1ps',
        '`default_nettype none',
        '',
    ]
    for p in pals.values():
        out.append(palasm.verilog_module(p, prefix='inp_'))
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
    ap.add_argument('--verilog', action='store_true', help='tests/hostbus_hdl/input_pal.v を書く')
    ap.add_argument('--check', action='store_true', help='input_pal.v が今の式と同じか')
    args = ap.parse_args(argv)
    if args.verilog:
        VERILOG_OUT.write_bytes(verilog_source(load()).encode('utf-8'))
        print(f'wrote {VERILOG_OUT.relative_to(ROOT).as_posix()}')
        return 0
    if args.check:
        msgs = stale()
        for m in msgs:
            print(m.encode('ascii', 'replace').decode())
        return 1 if msgs else 0
    if args.budget:
        for key, _, avail, delay in budget():
            print(f'{key:12s} avail {avail:7.1f}  delay {delay:7.1f}  margin {avail - delay:6.1f}')
        return 0
    pals = load()
    rng = random.Random(args.seed)
    bad = 0

    def show(errs):
        for e in errs[:10]:
            print('  ', e.encode('ascii', 'backslashreplace').decode())

    for name, f in (('dec', check_dec), ('ird', check_ird), ('buf', check_buf), ('seq reset', check_seq_reset)):
        errs = f(pals)
        print(f'{name}: {len(errs)} errors')
        show(errs)
        bad += len(errs)
    w, s, errs = check_irq(pals, rng)
    print(f'irq: {w} status/enable writes, {s} edges with events, {len(errs)} errors')
    show(errs)
    bad += len(errs)
    w, g, errs = check_seq(pals, rng)
    print(f'seq: {w} conversions written, worst gap {g} edges, {len(errs)} errors')
    show(errs)
    bad += len(errs)
    errs = check_budget()
    print(f'budget: {len(budget())} paths, {len(errs)} errors')
    show(errs)
    bad += len(errs)
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
