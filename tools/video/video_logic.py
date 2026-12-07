"""A 基板の映像の部のうち、ACRTC の 2 つのバス（VRAM の制御と、CPU・Fabric とのブリッジ。docs/spec/video.md、
DR-158）の PAL の式と時間を確かめる。

PAL の式は `pal/video.pal`（PALASM。読み方は tools/fabric/palasm.py）。ここでは、

- VTM（VRAM の時刻）：21.47727 MHz の立上りごとに式を回し、ACRTC の模型（2CLK の立下りでメモリサイクルの
  前半・後半を進め、サイクルごとに表示・描画の読出し・描画の書込み・リフレッシュを乱数で選ぶ）とつなぐ。
  電源投入のどの値からも ACRTC のサイクルにそろい、その後は RAS・CAS・WE・緩衝器・番地の切替が §03 の位相
  どおりか。ACRTC の出力は、変わりうる立上りでは乱数の値にする（取り込む立上りでだけ効くか）。
- ABR・ADC（ブリッジ）：16 MHz の縁ごとに式を回し、68000 のバスサイクル（ACRTC の語の読み書き、バイトの
  読み書き、ほかの番地、内部の動作）と Fabric の port 1 のアクセス（P1A の DACKN、ACRTC の DMA の答え、2 段の
  同期化）を乱数で混ぜる。参照の算法（`BridgeRef`。エミュレータの acrtc.rs と同じ規則）と縁ごとに同じか。
  そのうえで、出来事の並びから §04 の約束を確かめる：CS と DACK が重ならない、R/W・RS の切替から CS・DACK
  まで 2 縁以上ある、読出しのラッチを P1A が答えを見た縁で閉じ、IL が取り込む q0 の縁まで FD に出す、書込みの
  緩衝器を DACK の戻りの 1 縁後まで出す、CPU の待ちは DMA の 1 語まで、Fabric の待ちは CPU の 1 サイクルまで
  （バイトの書込みはバスエラーまで）。AS・SEL・R/W は偶数の縁でだけ効くか（奇数の縁では乱数）。電源投入の
  どの値からも落ち着くか。
- ADC（組合せ）：入力の全部の組合せで、意図した論理と同じか。
- 時間の予算（§09 の表の v_・b_。`--budget` で出す）。

出力段（§05〜§08。DR-161）は output_logic.py。

`py tools/video/video_logic.py` で全部を回す（--seed、--cases）。`--verilog` は HDL の模型（tests/video_hdl）が使う
Verilog の PAL（video_pal.v。video.pal の 11 個の全部）を書き、`--check` はそれが今の式と同じかを見る（DR-167）。
"""
import argparse
import math
import random
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE.parent / 'fabric'))
import palasm  # noqa: E402

PAL_FILE = HERE / 'pal' / 'video.pal'
VERILOG_OUT = ROOT / 'tests' / 'video_hdl' / 'video_pal.v'
REGEN_V = 'py tools/video/video_logic.py --verilog'

P = 62.5                       # 16 MHz の縁の間隔（ns）
TAU = 1000.0 / 21.47727        # VTM の立上りの間隔
P2 = 4 * TAU                   # 2CLK の周期

# 待ちの上限（縁。§04 の計算）。CPU：S4 の縁から CQ まで。FS が S4 の 1 縁前に立つと、DMA の 1 語（FO から
# 答えまで 6〜11 縁）と FS・FSD の戻りを待つ。Fabric：DKF を見られる縁から FS まで。CQ が立った直後なら、
# ACRTC の答えと 68000 の終わり（CQ から 14 縁、AS の戻りが遅れれば 16 縁）を待つ。バイトの書込みは
# バスエラーまで CQ を持つので、この上限に入れない
W_CPU = 16
W_FAB = 17
DMA_MIN, DMA_MAX = 6, 11       # FO の縁から P1A が答えを見る縁まで
CQ_END = 14                    # 語のアクセスの CQ の縁から 68000 の次の S0 まで（最大）
BERR_CLOCKS = 67               # バスエラーで終わるサイクルの長さ（CPU のクロック。hostbus.md §05）


def load():
    return {p.name: p for p in palasm.load(PAL_FILE)}


class Regs:
    """登録の PAL：レジスタのピンの値を持ち、縁ごとに次の値にする。"""

    def __init__(self, pal, init=True):
        self.pal = pal
        self.q = {e.out: init for e in pal.eqs if e.registered}

    def next(self, inputs):
        env = dict(inputs)
        env.update(self.q)
        _, _, nxt = self.pal.eval(env)
        return nxt


def pick(rng, v):
    """決まらない値（None）は乱数にする。"""
    return rng.random() < 0.5 if v is None else v


def seen(x, t, tsu):
    """時刻 x に変わる線を、時刻 t の縁で取り込んだとき：新しい値（True）、古い値（False）、決まらない（None）。
    保持は 0 とする（縁ちょうどの変化は古い値）。"""
    if x is None or x >= t:
        return False
    if x <= t - tsu:
        return True
    return None


# ---------------------------------------------------------------- VTM（§03）

KINDS = ('display', 'draw_read', 'draw_write', 'refresh')


def acrtc_cycle_pins(kind, rng):
    """メモリサイクルの MRD・DRAW・HSYNC。リフレッシュと属性のサイクル（HSYNC が L）の MRD・DRAW は決めない。"""
    if kind == 'display':
        return {'MRD': True, 'DRAW': True, 'HSYNC': True}
    if kind == 'draw_read':
        return {'MRD': True, 'DRAW': False, 'HSYNC': True}
    if kind == 'draw_write':
        return {'MRD': False, 'DRAW': False, 'HSYNC': True}
    return {'MRD': rng.random() < 0.5, 'DRAW': rng.random() < 0.5, 'HSYNC': False}


def vtm_expected(cur, prev, j):
    """サイクルの頭の立上り（φ0 にする立上り）から j 番目（0〜7）の立上りの後のピン。cur・prev は今と前のサイクルの
    （種類、MRD・DRAW・HSYNC）。φ0 の CAS と緩衝器は前のサイクルのもの。"""
    def cas(c, k):
        pins = c[1]
        if not pins['HSYNC']:
            return False
        return (5 <= k <= 8) if pins['MRD'] else (6 <= k <= 8)

    def buf(c, k):
        pins = c[1]
        return pins['MRD'] and not pins['DRAW'] and pins['HSYNC'] and 6 <= k <= 8

    count = j % 4
    p2 = j >= 4
    cas_low = cas(prev, 8) if j == 0 else cas(cur, j)
    buf_low = buf(prev, 8) if j == 0 else buf(cur, j)
    we_low = not cur[1]['MRD'] and 3 <= j <= 7
    return {'P0': count % 2 == 1, 'P1': count >= 2, 'P2': p2, 'RASN': not (3 <= j <= 7), 'CASN': not cas_low,
            'WEN': not we_low, 'BUFN': not buf_low, 'COEN': not p2}


def run_vtm(pal, rng, init, half0, ticks):
    """VTM と ACRTC の模型を `ticks` 立上り回す。返す値：立上りごとの（ピン、サイクルの頭の立上り、今のサイクル、
    前のサイクル、ACRTC の半分）。"""
    regs = Regs(pal)
    regs.q = dict(init)
    half = half0
    kind = rng.choice(KINDS)
    cur = (kind, acrtc_cycle_pins(kind, rng))
    prev = cur
    mcyc, mcyc_old, chg_m = half == 1, half == 1, -10
    pins_old, chg_o = dict(cur[1]), -10
    start = None
    log = []
    for k in range(ticks):
        def val(new, old, chg, settle):
            if k <= chg:
                return old
            if k >= chg + settle:
                return new
            return new if rng.random() < 0.5 else old
        # MCYC は 2CLK の立下りから tCO＋tMCYCD（12＋40）で変わる：次の立上り（46.6 ns 後）では決まらない。
        # MRD・DRAW・HSYNC は 12＋70（tMRDD・tDRWD・tHSD）：2 つ後の立上りでもセットアップ（15）が足りない
        env = {'MCYC': val(mcyc, mcyc_old, chg_m, 2)}
        for n in ('MRD', 'DRAW', 'HSYNC'):
            env[n] = val(cur[1][n], pins_old[n], chg_o, 3)
        p1 = regs.q['P1']
        regs.q = regs.next(env)
        if p1 and not regs.q['P1']:
            # 2CLK の立下り：ACRTC が半分を進める
            half ^= 1
            mcyc_old, mcyc, chg_m = mcyc, half == 1, k
            if half == 0:
                prev, pins_old = cur, dict(cur[1])
                kind = rng.choice(KINDS)
                cur = (kind, acrtc_cycle_pins(kind, rng))
                chg_o = k
                start = k
        log.append((dict(regs.q), start, cur, prev, half))
    return log


def check_vtm(pals, rng, cycles=3000):
    """乱数の長い列と、電源投入の 256×2 通り。返す値：（調べた立上りの数、そろうまでの最大の立上り、誤り）。"""
    pal = pals['VTM']
    names = [e.out for e in pal.eqs]
    errors = []
    worst_lock = 0
    checked = 0

    def examine(log, label, lock_limit):
        nonlocal worst_lock, checked
        # そろった：P2 が ACRTC の半分と同じ。最後に食い違った立上りの次から
        miss = [k for k, (q, _, _, _, half) in enumerate(log) if q['P2'] != (half == 1)]
        lock = miss[-1] + 1 if miss else 0
        worst_lock = max(worst_lock, lock)
        if lock > lock_limit:
            errors.append(f'{label}: P2 が ACRTC にそろったのは立上り {lock}')
            return
        heads = [k for k, (_, s, _, _, _) in enumerate(log) if s == k and k >= lock]
        if len(heads) < 2:
            errors.append(f'{label}: サイクルが足りない')
            return
        for k in range(heads[1], len(log)):
            q, s, cur, prev, _ = log[k]
            want = vtm_expected(cur, prev, k - s)
            if any(q[n] != want[n] for n in names):
                diff = {n: (q[n], want[n]) for n in names if q[n] != want[n]}
                errors.append(f'{label}: 立上り {k}（φ{k - s}、{cur[0]}）{diff}')
                return
            checked += 1

    examine(run_vtm(pal, rng, {n: rng.random() < 0.5 for n in names}, rng.randrange(2), 8 * cycles), 'random', 16)
    for bits in range(256):
        init = {n: bool(bits >> i & 1) for i, n in enumerate(names)}
        for half0 in (0, 1):
            examine(run_vtm(pal, rng, init, half0, 64), f'電源投入 {bits:02x}/{half0}', 16)
    return checked, worst_lock, errors


# ---------------------------------------------------------------- ADC（§04）

ADC_INPUTS = ('WINN', 'Z1', 'Z2', 'RW', 'UDSN', 'LDSN', 'ASN', 'CQN', 'ACDTN', 'WQN')


def check_adc(pals):
    """入力の 1024 通りで、SEL・CB・DTACK・BRG が意図した論理と同じか。"""
    adc = pals['ADC']
    errors = []
    for bits in range(1 << len(ADC_INPUTS)):
        env = {n: bool(bits >> i & 1) for i, n in enumerate(ADC_INPUTS)}
        comb, oe, _ = adc.eval(env)
        win, z, read = not env['WINN'], env['Z1'] and env['Z2'], env['RW']
        uds, lds, as_ = not env['UDSN'], not env['LDSN'], not env['ASN']
        cq, acdt, wq = not env['CQN'], not env['ACDTN'], not env['WQN']
        want = {
            'SEL': win and z and (not read or (uds and lds)),
            'CB': cq and (as_ or wq),
            'DTK': cq and as_ and acdt and uds and lds,
            'BRG': cq and as_ and uds and lds,
        }
        have = {
            'SEL': not comb['SELN'],
            'CB': not comb['CBN'],
            'DTK': oe['IODTKN'] and not comb['IODTKN'],
            'BRG': oe['BRGN'] and not comb['BRGN'],
        }
        # 3 ステートの出力は、出すときは L だけ（開放コレクタの代わり）
        if (oe['IODTKN'] and comb['IODTKN']) or (oe['BRGN'] and comb['BRGN']):
            errors.append(f'{env}: DTACK・BRG を H で出す')
        if have != want:
            errors.append(f'{env}: {have} != {want}')
        if len(errors) > 10:
            break
    return errors


# ---------------------------------------------------------------- ブリッジ（§04）

def q_of(n):
    return n % 4


def phase_pins(n):
    """縁 n の直前の CLK8・F0（q0：/CLK8*F0、q1：CLK8*/F0、q2：/CLK8*/F0、q3：CLK8*F0）。偶数の縁が CPU の立上り。"""
    return {'CLK8': bool(n & 1), 'F0': q_of(n) in (0, 3)}


IDLE_ABR = {'CQN': True, 'FSN': True, 'FSDN': True, 'FON': True, 'RL': True, 'RHN': True, 'FWN': True,
            'WQN': True}


class BridgeRef:
    """参照の算法（エミュレータの acrtc.rs と同じ規則。§04）。縁 n の後の値を、前の値と縁 n の入力から決める。
    - CQ：偶数の縁で、CPU が要求していて（AS と SEL）、すでに CQ か、FS も FSD も出ていなければ立てる。奇数の
      縁では保つ。WQ は CQ と同じ縁で、書込み（R/W が L）なら立てる。
    - FS：DKF が L で、前の CQ も今の CQ もなければ立てる。DKF が L の間と、FO の戻りの 1 縁後まで保つ。
    - FSD は FS の 1 縁遅れ。FO は DKF が L で、前の縁で FS と FSD が出ていれば。
    - 読出しのラッチ（RL が L で閉じる）は、FO の間に DTS を見た縁で閉じ、出力（RH）が戻った次の縁で開く。RH は
      FO を立てる縁から、FS も FSD も戻った後の最初の q0 の縁まで。書込みの緩衝器（FW）は FO を立てる縁から、
      FO の戻りの 1 縁後まで。"""

    def __init__(self):
        self.cq = self.wq = self.fs = self.fsd = self.fo = self.rh = self.fw = False
        self.rl = True

    def edge(self, n, req, write, dkf, opw, dts):
        if n % 2 == 0:
            cq = req and (self.cq or not (self.fs or self.fsd))
            wq = cq and write
        else:
            cq, wq = self.cq, self.wq
        fs = (dkf and (self.fs or not (self.cq or cq))) or (self.fs and self.fo)
        fo = dkf and self.fs and self.fsd
        rl = not (self.fo and not opw and dts) and (self.rl or not self.rh)
        rh = (fo and not opw) or (self.rh and not (q_of(n) == 0 and not self.fs and not self.fsd))
        fw = opw and self.fs and ((dkf and self.fsd) or self.fo)
        self.cq, self.wq, self.fs, self.fsd, self.fo = cq, wq, fs, self.fs, fo
        self.rl, self.rh, self.fw = rl, rh, fw

    def pins(self):
        return {'CQN': not self.cq, 'FSN': not self.fs, 'FSDN': not self.fsd, 'FON': not self.fo, 'RL': self.rl,
                'RHN': not self.rh, 'FWN': not self.fw, 'WQN': not self.wq}


CPU_KINDS = (('aw', 25), ('ar', 25), ('other', 20), ('idle', 15), ('bw', 4), ('br', 4), ('ax', 4))


class Cycle:
    """68000 のバスサイクル 1 つ。S0 の縁 e0（偶数）、終わり（次の S0）end。種類：ACRTC の語の書込み（aw）・
    読出し（ar）、バイトの書込み（bw）・読出し（br）、ACRTC の窓のほかの番地（ax）、ほかの窓（other）、
    AS を出さない内部の動作（idle）。ACRTC の語のアクセスは、ACRTC の DTACK を 68000 が認めた立下りの 3 縁後に
    終わる。バイトと ax はバスエラー。AS の戻り（S7 の立下り＋0〜70 ns）は、S0' の縁で見えるか、遅れて S2' か
    （late）。"""

    def __init__(self, rng, e0, prev):
        self.e0 = e0
        self.prev = prev
        if prev is not None:
            prev.prev = None
        self.kind = rng.choices([k for k, _ in CPU_KINDS], [w for _, w in CPU_KINDS])[0]
        self.late = rng.random() < 0.5
        self.acrtc = self.kind in ('aw', 'ar', 'bw', 'br', 'ax')
        self.write = self.kind in ('aw', 'bw') or (self.kind in ('other', 'ax') and rng.random() < 0.5)
        self.word = self.kind in ('aw', 'ar')
        self.zero = self.kind != 'ax'                      # A11–A2 がどれも 0（Z1・Z2）
        self.claim = self.kind in ('aw', 'ar', 'bw')
        if self.kind in ('bw', 'br'):
            self.lane_u = rng.random() < 0.5
            self.lane_l = not self.lane_u
        else:
            self.lane_u = self.lane_l = True
        self.cq = self.release = self.dtk = self.iod = None
        if self.kind in ('other', 'idle'):
            self.end = e0 + 2 * (4 + rng.randrange(3))
        elif not self.word:
            self.end = e0 + 2 * BERR_CLOCKS
        else:
            self.end = None

    def pins(self, n):
        """縁 n の（AS が L、UDS が L、LDS が L、R/W が H、ACRTC の窓、A11–A2 が 0）。決まらない値は None。"""
        e0, p = self.e0, self.prev
        if n % 2:
            return (None,) * 6
        if n == e0:
            if p is not None and p.late and p.kind != 'idle':
                # 前のサイクルの AS がまだ L に見える。UDS・LDS は AS と別に戻る。R/W は AS の 40 ns 後まで、
                # 番地は 30 ns 後まで保つ
                return (True, None if p.lane_u else False, None if p.lane_l else False, not p.write, p.acrtc,
                        p.zero)
            return (False, False, False, None, None, None)
        if n == e0 + 2 or self.kind == 'idle':
            return (False, False, False, None, None, None)
        ds = not (self.write and n == e0 + 4)              # 書込みの UDS・LDS は S4 の後に下がる
        return (True, ds and self.lane_u, ds and self.lane_l, not self.write, self.acrtc, self.zero)


class Access:
    """Fabric の port 1 のアクセス 1 つ。e：OP に入る q0 の縁（P1A が DACKN を出す）。fs・f：FS・FO を立てた縁。
    d：P1A が同期化した DTACK を見た縁。e_il：IL が取り込む q0 の縁。"""

    def __init__(self, e, opw):
        self.e, self.opw = e, opw
        self.fs = self.f = self.d = self.e_il = None
        self.dtf_on = self.dtf_off = None


def run_bridge(pals, rng, edges, p_dma, use_ref=True):
    """返す値：（縁ごとの記録、サイクル、アクセス、誤り）。"""
    abr, adc = pals['ABR'], pals['ADC']
    clk0 = rng.uniform(0, P2)

    def first_rise(t):
        return clk0 + math.ceil((t - clk0) / P2) * P2

    regs = Regs(abr)
    regs.q = dict(IDLE_ABR)
    ref = BridgeRef()
    cyc = Cycle(rng, 0, None)
    cycles = [cyc]
    owner = None                 # CQ を持つサイクル
    accs = []
    acc = None                   # P1A が DACKN を出しているアクセス
    fo_acc = None                # 最後に FO を出したアクセス
    next_ok = 4
    s1 = [False, False]          # 同期化の 1 段目が縁ごとに取り込んだ値（DTS は 2 縁前の値）
    hist = []
    errors = []
    for n in range(edges):
        t = n * P
        q = q_of(n)
        even = n % 2 == 0
        dts = s1[n]
        # ---- Fabric：q0 の縁で port 1 のアクセスが OP に入る（P1A の DACKN はその 15 ns 後）
        if q == 0 and acc is None and n >= next_ok and rng.random() < p_dma:
            acc = Access(n, rng.random() < 0.5)
            accs.append(acc)
        dkf = acc is not None and n > acc.e
        # OPW は OP（74LS377。SCLK の 27 ns 後）：そのアクセスの値は e＋2 の縁から、次の OP の前（e_il）まで
        last = accs[-1] if accs else None
        if last is not None and last.e + 2 <= n and (last.e_il is None or n <= last.e_il):
            opw = last.opw
        else:
            opw = rng.random() < 0.5
        # ---- CPU
        if cyc.end is not None and n >= cyc.end:
            cyc = Cycle(rng, cyc.end, cyc)
            cycles.append(cyc)
        as_, uds, lds, rw, win, zero = (pick(rng, v) for v in cyc.pins(n))
        cq_old, wq_old = not regs.q['CQN'], not regs.q['WQN']
        dtk_src = owner if owner is not None else cyc
        acdt = dtk_src.dtk is not None and dtk_src.dtk < t
        aenv = {'WINN': not win, 'Z1': zero, 'Z2': zero, 'RW': rw, 'UDSN': not uds, 'LDSN': not lds,
                'ASN': not as_, 'CQN': not cq_old, 'ACDTN': not acdt, 'WQN': not wq_old}
        comb, _, _ = adc.eval(aenv)
        env = dict(phase_pins(n))
        env.update({'ASN': not as_, 'SELN': comb['SELN'], 'DKFN': not dkf, 'OPW': opw, 'DTS': dts, 'RW': rw})
        req = even and as_ and not comb['SELN']
        if not even:
            # 奇数の縁の AS・SEL・R/W は効かない（乱数にする）
            for k in ('ASN', 'SELN', 'RW'):
                env[k] = rng.random() < 0.5
        new = regs.next(env)
        if use_ref:
            ref.edge(n, req, not rw, dkf, opw, dts)
            want = ref.pins()
            if new != want:
                diff = {k: (new[k], want[k]) for k in new if new[k] != want[k]}
                errors.append(f'縁 {n}（q{q}、CPU {cyc.kind} e0 {cyc.e0}）：PAL と参照が違う {diff}')
                break
        old = regs.q
        regs.q = new
        rec = {'cq': not new['CQN'], 'wq': not new['WQN'], 'fs': not new['FSN'], 'fsd': not new['FSDN'],
               'fo': not new['FON'], 'rl': new['RL'], 'rh': not new['RHN'], 'fw': not new['FWN']}
        hist.append(rec)
        # ---- CPU の CS と ACRTC の答え
        if rec['cq'] and not cq_old:
            if not cyc.claim or cyc.cq is not None or owner is not None:
                errors.append(f'縁 {n}：要求のない CQ（{cyc.kind}、e0 {cyc.e0}）')
                break
            owner = cyc
            cyc.cq = n
            # CS：CQN を C16N の立上り（デューティ 45〜55 %、74S04）で 74S74 に取り、74ALS32 で ASN と OR する（DR-203）
            cs = t + rng.uniform(0.45, 0.55) * P + rng.uniform(0, 4.5) + rng.uniform(0, 9) + rng.uniform(0, TIMES['ALS32'])
            t1 = first_rise(cs + 40)
            cyc.dtk = t1 + P2 + rng.uniform(0, 70)
            cyc.iod = cyc.dtk + rng.uniform(0, 25)
        if cq_old and not rec['cq']:
            owner.release = n
            owner = None
        # ---- DMA
        if (rec['fs'] and old['FSN']) or (rec['fo'] and old['FON']):
            if acc is None:
                errors.append(f'縁 {n}：DACK のない FS・FO')
                break
            if rec['fs'] and old['FSN']:
                acc.fs = n
            if rec['fo'] and old['FON']:
                acc.f = n
                fo_acc = acc
                dack = t + rng.uniform(0, 15)
                t1 = first_rise(dack + 40)
                acc.dtf_on = t1 + P2 + rng.uniform(0, 70) + rng.uniform(0, 7)
        if not rec['fo'] and not old['FON']:
            fo_acc.dtf_off = t + rng.uniform(0, 15) + rng.uniform(0, 7)
        # ---- P1A：同期化した DTACK を見たら DACKN を戻す。答え（P1R）は q0 の縁、IL はその 4 縁後
        if acc is not None and n > acc.e and dts:
            acc.d = n
            r = n if q == 0 else n + (4 - q)
            acc.e_il = r + 4
            next_ok = acc.e_il + 4 * rng.choice((0, 0, 1, 2))
            acc = None
        # ---- CPU：DTACK の認識（奇数の縁、tASI 20）。終わりはその 3 縁後
        if cyc.word and cyc.end is None and cyc.iod is not None and not even and n >= cyc.e0 + 5:
            if pick(rng, seen(cyc.iod, t, 20)):
                cyc.end = n + 3
        # ---- 同期化の 1 段目（74LS175、tSU 20）が DTF（ACRTC の DTACK と FO の OR）を取り込む
        v = False
        if fo_acc is not None:
            on = seen(fo_acc.dtf_on, t, 20)
            off = seen(fo_acc.dtf_off, t, 20)
            if on is False or off is True:
                v = False
            elif on is None or off is None:
                v = rng.random() < 0.5
            else:
                v = True
        s1.append(v)
    return hist, cycles, accs, errors


def check_events(hist, cycles, accs):
    """出来事の並びから §04 の約束を確かめる。返す値：（CPU の最大の待ち、Fabric の最大の待ち（どちらも縁）、
    バイトの書込みを待ったアクセスの数、誤り）。"""
    errors = []
    n_end = len(hist)
    worst_cpu = worst_fab = byte_waits = 0

    def on(k, key):
        return 0 <= k < n_end and hist[k][key]

    def span(key, a, b, value, what):
        for k in range(max(a, 0), min(b + 1, n_end)):
            if hist[k][key] != value:
                errors.append(f'{what}：縁 {k} の {key} が {hist[k][key]}')
                return False
        return True

    for k in range(n_end):
        h = hist[k]
        if h['cq'] and (h['fs'] or h['fo'] or h['fw']):
            errors.append(f'縁 {k}：CQ と FS・FO・FW が重なる')
            break
        if h['wq'] and not h['cq']:
            errors.append(f'縁 {k}：CQ のない WQ')
            break
    for x in accs:
        if x.d is None or x.e_il is None or x.e_il + 2 >= n_end:
            continue
        what = f'アクセス e {x.e}（{"書込み" if x.opw else "読出し"}）'
        if x.fs is None or x.f != x.fs + 2:
            errors.append(f'{what}：FO（{x.f}）が FS（{x.fs}）の 2 縁後でない')
            continue
        wait = x.fs - (x.e + 1)
        if wait > W_FAB:
            if any(c.kind == 'bw' and c.cq is not None and c.cq < x.fs and (c.release or n_end) > x.e
                   for c in cycles):
                byte_waits += 1
            else:
                errors.append(f'{what}：FS まで {wait} 縁待った')
        else:
            worst_fab = max(worst_fab, wait)
        if not DMA_MIN <= x.d - x.f <= DMA_MAX:
            errors.append(f'{what}：FO から答えまで {x.d - x.f} 縁')
        ok = (span('fs', x.fs, x.d + 1, True, what) and span('fs', x.d + 2, x.d + 2, False, what)
              and span('fo', x.f, x.d, True, what) and span('fo', x.d + 1, x.d + 1, False, what)
              and span('fo', x.f - 1, x.f - 1, False, what)
              and span('cq', x.fs - 1, x.d + 3, False, what))
        if not ok:
            continue
        r = x.d if q_of(x.d) == 0 else x.d + (4 - q_of(x.d))
        if x.e_il != r + 4 or q_of(x.e_il) != 0 or x.e_il < x.d + 4:
            errors.append(f'{what}：IL の縁 {x.e_il}')
            continue
        if x.opw:
            (span('fw', x.f, x.d + 1, True, what) and span('fw', x.d + 2, x.d + 2, False, what)
             and span('fw', x.f - 1, x.f - 1, False, what) and span('rh', x.f - 1, x.e_il, False, what)
             and span('rl', x.f, x.e_il + 1, True, what))
        else:
            (span('rh', x.f, x.e_il - 1, True, what) and span('rh', x.e_il, x.e_il, False, what)
             and span('rh', x.f - 1, x.f - 1, False, what) and span('rl', x.f, x.d - 1, True, what)
             and span('rl', x.d, x.e_il, False, what) and span('rl', x.e_il + 1, x.e_il + 1, True, what)
             and span('fw', x.f - 1, x.e_il, False, what))
        if len(errors) > 10:
            return worst_cpu, worst_fab, byte_waits, errors
    for c in cycles:
        if c.end is None or c.end + 3 >= n_end:
            continue
        what = f'CPU {c.kind} e0 {c.e0}'
        if c.claim and c.cq is None:
            errors.append(f'{what}：CQ を立てない')
            continue
        if c.cq is None:
            continue
        if c.cq % 2 or c.cq < c.e0 + 4:
            errors.append(f'{what}：CQ の縁 {c.cq}')
            continue
        worst_cpu = max(worst_cpu, c.cq - (c.e0 + 4))
        for k in range(c.e0 + 4, c.cq, 2):
            if not (on(k - 1, 'fs') or on(k - 1, 'fsd')):
                errors.append(f'{what}：縁 {k} で CQ を立てられたのに待った')
                break
        rel = c.release
        if rel is None or rel not in ((c.end, c.end + 2) if c.late else (c.end,)):
            errors.append(f'{what}：CQ の戻り {rel}（終わり {c.end}、late {c.late}）')
            continue
        (span('cq', c.cq, rel - 1, True, what) and span('wq', c.cq, rel - 1, c.write, what)
         and span('cq', rel, rel, False, what) and span('cq', c.cq - 1, c.cq - 1, False, what))
        if c.word and c.end - c.cq > CQ_END:
            errors.append(f'{what}：CQ から終わりまで {c.end - c.cq} 縁')
        if len(errors) > 10:
            break
    return worst_cpu, worst_fab, byte_waits, errors


def check_bridge(pals, rng, cases=24, edges=6000, use_ref=True):
    """返す値：（CPU の ACRTC のサイクルの数、Fabric のアクセスの数、CPU の最大の待ち、Fabric の最大の待ち、
    バイトの書込みを待ったアクセスの数、誤り）。"""
    n_cpu = n_fab = 0
    worst_cpu = worst_fab = byte_waits = 0
    errors = []
    for case in range(cases):
        p_dma = (0.15, 0.5, 1.0)[case % 3]
        hist, cycles, accs, errs = run_bridge(pals, rng, edges, p_dma, use_ref)
        if not errs:
            wc, wf, bw, errs = check_events(hist, cycles, accs)
            worst_cpu, worst_fab = max(worst_cpu, wc), max(worst_fab, wf)
            byte_waits += bw
        if errs:
            errors += [f'case {case}：{e}' for e in errs]
            break
        n_cpu += sum(1 for c in cycles if c.cq is not None)
        n_fab += sum(1 for x in accs if x.d is not None)
    if worst_cpu > W_CPU or worst_fab > W_FAB:
        errors.append(f'待ちが上限を超える：CPU {worst_cpu}（{W_CPU}）、Fabric {worst_fab}（{W_FAB}）')
    return n_cpu, n_fab, worst_cpu, worst_fab, byte_waits, errors


def check_bridge_power_on(pals):
    """電源投入の 256 通りの値から、AS が H で DKF も H の間に、12 縁の内に止まった形になるか。"""
    abr = pals['ABR']
    names = [e.out for e in abr.eqs]
    errors = []
    for bits in range(256):
        for opw in (False, True):
            regs = Regs(abr)
            regs.q = {n: bool(bits >> i & 1) for i, n in enumerate(names)}
            for n in range(12):
                env = dict(phase_pins(n))
                env.update({'ASN': True, 'SELN': True, 'DKFN': True, 'OPW': opw, 'DTS': False, 'RW': True})
                regs.q = regs.next(env)
            if regs.q != IDLE_ABR:
                errors.append(f'電源投入 {bits:02x}（OPW {opw}）：{regs.q}')
    return errors


# ---------------------------------------------------------------- 時間の予算（§09）

TIMES = {
    # VTM：TIBPAL16R8-15C [D TITTL85V4 p.3-37]（PAL.md）
    'V_TCO': 12.0, 'V_TSU': 15.0,
    # ACRTC（HD63484-8）のメモリ側 [D U85 p.315 No.49–65; p.323–325 図T-7〜T-9]
    'MAD': 70.0, 'MAH2': 10.0, 'MAAZ': 50.0, 'MRDS': 40.0, 'MRDH': 10.0, 'MCYCD': 40.0, 'MRDD': 70.0,
    'DRWD': 70.0, 'HSD': 70.0, 'MWDD': 70.0, 'MWDH': 10.0, 'CTLH': 10.0,
    # ACRTC のホスト側（host-acrtc-interface.md §2）
    'RWS': 50.0, 'RSS': 50.0, 'RWH': 0.0, 'WDH': 10.0, 'DTKLH': 60.0, 'RDZ': 60.0,
    'DRWS': 50.0, 'DRWH': 0.0, 'DRDAC': 80.0, 'DRDH': 10.0, 'DDTLH': 60.0, 'DWDS': 40.0, 'DWDH': 10.0,
    # HM4864A-12 [D MEM8505 p.192]
    'RAC': 120.0, 'CAC': 60.0, 'RP': 90.0, 'RAS': 120.0, 'CAS': 60.0, 'RCD': 25.0, 'RSH': 60.0, 'CSH': 120.0,
    'CPN': 30.0, 'RC': 220.0, 'ASR': 0.0, 'RAH': 15.0, 'ASC': 0.0, 'CAH': 20.0, 'AR': 80.0, 'WCS': 0.0,
    'WCH': 40.0, 'DS': 0.0, 'DH': 40.0, 'DHR': 100.0,
    # 68000（HD68000-8。host-acrtc-interface.md §3）、CLK8 の 74S74（T_DIV）
    'T_DIV': 9.0, 'CLAV': 70.0, 'CHRL': 70.0, 'CLSH': 70.0, 'SHDO': 30.0, 'DICL': 15.0,
    # PAL の A 品（fabric.md §03）。tCO の最小は与えられていないので 0
    'PAL_TCO': 15.0, 'PAL_TPD': 25.0, 'PAL_TSU': 25.0,
    # 16 MHz の発振器のデューティ 45〜55 % [V]
    'DUTY_MIN': 0.45,
    # TI 1981・1985
    'S74_TSU': 3.0, 'S32': 7.0, 'S157_DATA': 7.5, 'S157_SEL': 15.0, 'S244_DATA': 9.0, 'S244_EN': 15.0,
    'S373_DQ': 12.0, 'S373_EN': 18.0, 'S373_TSU': 0.0, 'S373_TH': 10.0,
    'LS373_TSU': 5.0, 'LS373_TH': 20.0, 'LS373_LEQ': 30.0, 'LS244_DATA': 18.0, 'LS244_EN': 30.0,
    'LS244_DIS': 25.0, 'LS245_DATA': 12.0, 'LS245_EN': 40.0, 'LS175_CQ': 25.0, 'LS175_TSU': 20.0,
    # B 基板（fabric.md）：SCLK（TIM の tCO）、OP（74LS377）、書込みのデータ（A 基板の FD）、IL、U45
    'SCLK': 15.0, 'LS377_CQ': 27.0, 'FD_WDATA': 122.0, 'IL_TSU': 20.0, 'U45': 12.0,
    # DR-203：CS の OR（U85）は 74ALS32。TI の 1984年の案内は典型 5.5 ns だけで、最大は 14 ns とした [V]。
    # 番地の 74S244（LA）の最大 [D TITTL85V2 p.3-821]
    'ALS32': 14.0, 'LA_BUF': 9.0,
}


def budget():
    """（記号、経路、使える時間、遅れ）。VRAM はメモリサイクルの頭の立上り（φ0）から、ブリッジは書いた縁から（ns）。"""
    t = TIMES
    T = TAU
    tco = t['V_TCO']
    cs_up = t['T_DIV'] + t['CLSH'] + t['ALS32']        # S7 の立下りから CS↑（AS↑＋74ALS32）
    rows = [
        # ---- VRAM（VTM、74S373×2、74S244×2、HM4864A-12×16）
        ('v_addr_su', 'ACRTC の番地（2CLK↓＋tMAD）→ 74S373（RAS↓ ＝ φ3 で閉じる、tSU）',
         3 * T - t['S373_TSU'], tco + t['MAD']),
        ('v_addr_hold', '74S373 の保持：RAS↓＋tH ≦ ACRTC の番地の保持（中ほどの 2CLK↓＋tMAH2）',
         4 * T + t['MAH2'], 3 * T + tco + t['S373_TH']),
        ('v_row', '行の番地（ACRTC の番地、前の読出しの 74S244 の戻り、ROEN）→ 74S373 → DRAM（RAS↓、tASR）',
         3 * T - t['ASR'], max(tco + t['MAD'], T + tco + t['S244_EN'], tco + t['S373_EN']) + t['S373_DQ']),
        ('v_row_hold', '行の番地の保持（tRAH）：RAS↓ → ROEN の戻り（φ4）', 4 * T, 3 * T + tco + t['RAH']),
        ('v_col', '列の番地：COEN（φ4）→ 74S373 → DRAM（読出しの CAS↓ ＝ φ5、tASC）',
         5 * T - t['ASC'], 4 * T + tco + t['S373_EN']),
        ('v_col_hold', '列の番地の保持（tCAH・tAR）：書込みの CAS↓（φ6）・RAS↓ → COEN の戻り（φ0）',
         8 * T, max(6 * T + tco + t['CAH'], 3 * T + tco + t['AR'])),
        ('v_read', '描画の読出し：DRAM（tRAC・tCAC）→ 74S244（BUFN ＝ φ6）→ MAD → ACRTC（2CLK↓、tMRDS）',
         8 * T - t['MRDS'],
         max(max(3 * T + tco + t['RAC'], 5 * T + tco + t['CAC']) + t['S244_DATA'], 6 * T + tco + t['S244_EN'])),
        ('v_read_hold', '描画の読出しの保持：2CLK↓＋tMRDH ≦ BUFN・CAS の戻り（φ1）', 9 * T, 8 * T + tco + t['MRDH']),
        ('v_buf_on', 'ACRTC の MAD のオフ（中ほどの 2CLK↓＋tMAAZ）→ BUFN（φ6）', 6 * T, 4 * T + tco + t['MAAZ']),
        ('v_write', '描画の書込み：ACRTC のデータ（中ほどの 2CLK↓＋tMWDD）→ DRAM（CAS↓ ＝ φ6、tDS）',
         6 * T - t['DS'], 4 * T + tco + t['MWDD']),
        ('v_write_hold', '書込みのデータの保持（tDH・tDHR）：CAS↓・RAS↓ → ACRTC（2CLK↓＋tMWDH）',
         8 * T + t['MWDH'], max(6 * T + tco + t['DH'], 3 * T + tco + t['DHR'])),
        ('v_wcs', 'WE↓（φ3）→ 書込みの CAS↓（φ6、tWCS）', 6 * T - t['WCS'], 3 * T + tco),
        ('v_wch', '書込みの CAS↓（φ6）→ WE↑（φ0、tWCH）', 8 * T, 6 * T + tco + t['WCH']),
        ('v_ctl', 'MRD・DRAW・HSYNC（2CLK↓＋70）→ VTM（φ3 にする立上り、tSU）',
         3 * T - t['V_TSU'], tco + max(t['MRDD'], t['DRWD'], t['HSD'])),
        ('v_ctl_hold', 'MRD・DRAW・HSYNC の保持：最後に見る立上り（φ7）≦ 次の 2CLK↓＋tMRDH', 8 * T + t['CTLH'], 7 * T),
        ('v_mcyc', 'MCYC（2CLK↓＋tMCYCD）→ VTM（φ3・φ7 にする立上り、tSU）', 3 * T - t['V_TSU'], tco + t['MCYCD']),
        ('v_rp', 'RAS の High（φ0〜2、tRP）', 3 * T - tco, t['RP']),
        ('v_ras', 'RAS の Low（φ3〜7、tRAS）', 5 * T - tco, t['RAS']),
        ('v_cas', 'CAS の Low（書込み φ6〜0、tCAS）', 3 * T - tco, t['CAS']),
        ('v_rcd', 'RAS↓ → 読出しの CAS↓（tRCD の最小）', 2 * T - tco, t['RCD']),
        ('v_rsh', '書込みの CAS↓ → RAS↑（tRSH）', 2 * T - tco, t['RSH']),
        ('v_csh', 'RAS↓ → CAS↑（tCSH）', 6 * T - tco, t['CSH']),
        ('v_cpn', 'CAS の High（φ1〜4、tCPN）', 4 * T - tco, t['CPN']),
        ('v_rc', 'メモリサイクル（tRC）', 8 * T, t['RC']),
        # ---- ブリッジ：CPU（S0 の縁から）
        ('b_cs_rw', 'CPU の R/W（S2＋t_div＋tCHRL）→ 74S157 → ACRTC。CS↓（S4 の縁の半周期後、tRWS）',
         4 * P + t['DUTY_MIN'] * P - t['RWS'], 2 * P + t['T_DIV'] + t['CHRL'] + t['S157_DATA']),
        ('b_cs_rs', 'CPU の A1（S1＋t_div＋tCLAV）→ 74S244（LA）→ 74S157 → RS。CS↓（tRSS）',
         4 * P + t['DUTY_MIN'] * P - t['RSS'], P + t['T_DIV'] + t['CLAV'] + t['LA_BUF'] + t['S157_DATA']),
        ('b_cs_sel', '切替（FS の戻り＋tCO）→ 74S157 の選択 → R/W・RS。2 縁後の CQ の CS↓（tRWS）',
         2 * P + t['DUTY_MIN'] * P - t['RWS'], t['PAL_TCO'] + t['S157_SEL']),
        ('b_cs_half', 'CQN（縁＋tCO）→ 74S74（C16N の立上り、tSU）', t['DUTY_MIN'] * P - t['S74_TSU'], t['PAL_TCO']),
        ('b_cs_hold', 'CS↑（AS↑＋74ALS32）→ 切替が Fabric に替わる縁（S7 の立下りの 2 縁後、tRWH・tRSH）',
         2 * P - t['RWH'], cs_up),
        ('b_cs_wdata', '書込みのデータの保持：CS↑（AS↑＋74ALS32）＋tWDH ≦ DS↑＋tSHDO（AS と DS は同時とする）',
         t['SHDO'], t['ALS32'] + t['WDH']),
        ('b_cpu_read', 'ACRTC の読出しのデータ（DTACK より先、tDTKDL）→ 74LS245 → 68000（認めた立下りの 2 縁後、tDICL）',
         2 * P - t['DICL'], t['LS245_DATA']),
        # ---- ブリッジ：Fabric（書いた縁から）
        ('b_dkf', 'P1A の DACKN（q0＋tCO）→ ABR（q1、tSU）', P - t['PAL_TSU'], t['PAL_TCO']),
        ('b_dack_rw', '切替（FS＋tCO）→ 74S157 の選択 → R/W・RS。2 縁後の DACK↓（FO の縁、tDRWS）',
         2 * P - t['DRWS'], t['PAL_TCO'] + t['S157_SEL']),
        ('b_dack_opw', 'OPW（q0 の SCLK＋74LS377）→ 74S157 → R/W。DACK↓（3 縁後以降、tDRWS）',
         3 * P - t['DRWS'], t['SCLK'] + t['LS377_CQ'] + t['S157_DATA']),
        ('b_dack_hold', 'DACK↑（d＋1 の縁＋tCO）→ 切替の戻り（d＋2 の縁、tDRWH）', P - t['DRWH'], t['PAL_TCO']),
        ('b_dts_sync', '同期化の 1 段目 → 2 段目（74LS175。余りが準安定の解ける時間）', P - t['LS175_TSU'], t['LS175_CQ']),
        ('b_dts', '同期化の 2 段目（74LS175）→ ABR・P1A（tSU）', P - t['PAL_TSU'], t['LS175_CQ']),
        ('b_rd_latch', 'DMA の読出しのデータ（T2＋tDRDAC）→ 74LS373（DTACK（T3 以降）の 2 縁後以降に閉じる、tSU）',
         P2 / 2 + 2 * P - t['LS373_TSU'], t['DRDAC']),
        ('b_rd_hold', '74LS373 の保持：RL の閉じ（d＋tCO）＋tH ≦ ACRTC の保持（DACK↑ ＝ d＋1、tDRDH）',
         P + t['DRDH'], t['PAL_TCO'] + t['LS373_TH']),
        ('b_rd_out', '74LS373（d で閉じる）→ FD → U45 → IL（d＋4 以後の q0 の SCLK、tSU）',
         4 * P - t['IL_TSU'], t['PAL_TCO'] + t['LS373_LEQ'] + t['U45']),
        ('b_wr_data', 'Fabric の書込み：FD（OP の q0＋122）・FWN（3 縁後）→ 74LS244 → ACRTC（DACK↑ は q0 の 10 縁後以降、tDWDS）',
         10 * P - t['DWDS'], max(t['FD_WDATA'] + t['LS244_DATA'], 3 * P + t['PAL_TCO'] + t['LS244_EN'])),
        ('b_wr_hold', '書込みのデータの保持：DACK↑（d＋1＋tCO）＋tDWDH ≦ FWN の戻り（d＋2）', P, t['PAL_TCO'] + t['DWDH']),
        # ---- ブリッジ：入れ替わり
        ('b_dtk_dma', 'DMA の DTACK↑（DACK↑＋tDDTLH）→ CPU の CQ（d＋4。ADC が CQ で門をする）',
         3 * P, t['PAL_TCO'] + t['DDTLH']),
        ('b_dtk_cpu', 'CPU の DTACK↑（CS↑＋tDTKLH）→ FO（S7 の立下りの 4 縁後。DTF を FO で門をする）',
         4 * P, cs_up + t['DTKLH']),
        ('b_gap_cpu_r', 'ACD の出し手：CPU の読出しの ACRTC（CS↑＋tRDZ）→ FWN（S7 の立下りの 4 縁後）',
         4 * P, cs_up + t['RDZ']),
        ('b_gap_cpu_w', 'ACD の出し手：CPU の書込みの 74LS245（CQ の戻り＋ADC）→ FWN（3 縁後）',
         3 * P, t['PAL_TCO'] + t['PAL_TPD'] + t['LS245_EN']),
        ('b_gap_dma', 'ACD の出し手：DMA の読出しの ACRTC（DACK↑＋tRDZ）・書込みの 74LS244（d＋2）→ CPU の 74LS245（d＋4）',
         3 * P, max(t['PAL_TCO'] + t['RDZ'], P + t['PAL_TCO'] + t['LS244_DIS'])),
    ]
    return rows


def check_budget():
    errors = []
    for key, _, avail, delay in budget():
        if avail - delay < 0:
            errors.append(f'{key}：使える {avail:.1f}、遅れ {delay:.1f}')
    return errors


def verilog_source(pals):
    """PAL ごとの module（vid_<名前>）。"""
    out = [
        '// A 基板の映像の部の PAL の式（生成したファイル。手で直さない）。',
        '//',
        '// 元は tools/video/pal/video.pal（PALASM の式。docs/spec/video.md）。作り直すには、リポジトリの根で',
        f'// `{REGEN_V}` を実行する。今の式と同じかは `py -m unittest discover -s tools/video` で確かめる。',
        '//',
        '// 1 つの PAL を 1 つの module にし、口はピン（名前は式のまま、ピンの値）。出力は反転する（`/X := 積和` のピン X',
        '// は積和の否定）。ピン 1 のクロックは、その縁（clk）と許可（ce）に直した（VTM は 21.47727 MHz、VLD・VIQ・VSY は',
        '// DCK、ABR・VPC・VPR は 16 MHz。ce は 1）。登録出力の電源投入時の値は INIT_<名前>（既定 1）。つなぎ方は',
        '// tests/video_hdl/video.v。',
        '',
        '`timescale 1ns / 1ps',
        '`default_nettype none',
        '',
    ]
    for p in pals.values():
        out.append(palasm.verilog_module(p, prefix='vid_'))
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
    ap.add_argument('--cases', type=int, default=24)
    ap.add_argument('--budget', action='store_true', help='時間の予算の表を出す')
    ap.add_argument('--verilog', action='store_true', help='tests/video_hdl/video_pal.v を書く')
    ap.add_argument('--check', action='store_true', help='video_pal.v が今の式と同じか')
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
            print(f'{key:12s} avail {avail:7.1f}  delay {delay:7.1f}  margin {avail - delay:6.1f}')
        return 0
    pals = load()
    rng = random.Random(args.seed)
    bad = 0

    def show(errs):
        for e in errs[:10]:
            print('  ', e.encode('ascii', 'backslashreplace').decode())

    n, lock, errs = check_vtm(pals, rng)
    print(f'vtm: {n} ticks, lock within {lock} ticks, {len(errs)} errors')
    show(errs)
    bad += len(errs)
    errs = check_adc(pals)
    print(f'adc: {1 << len(ADC_INPUTS)} input sets, {len(errs)} errors')
    show(errs)
    bad += len(errs)
    n_cpu, n_fab, wc, wf, bw, errs = check_bridge(pals, rng, args.cases)
    print(f'bridge: {n_cpu} CPU cycles, {n_fab} DMA words, max wait CPU {wc} / Fabric {wf} edges '
          f'(bound {W_CPU} / {W_FAB}), {bw} waits behind byte writes, {len(errs)} errors')
    show(errs)
    bad += len(errs)
    errs = check_bridge_power_on(pals)
    print(f'bridge power-on: 512 states, {len(errs)} errors')
    show(errs)
    bad += len(errs)
    errs = check_budget()
    print(f'budget: {len(budget())} paths, {len(errs)} errors')
    show(errs)
    bad += len(errs)
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
