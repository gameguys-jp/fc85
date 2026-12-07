"""A 基板の Staging RAM・文字 ROM の部（docs/spec/staging.md、DR-155）の PAL の式と時間を確かめる。

PAL の式は `pal/staging.pal`（PALASM。読み方は tools/fabric/palasm.py）。ここでは、式を 16 MHz の縁ごとに回す
模型を作り、

- STC（Staging RAM の制御）：Fabric の操作（port 0 の読出し、語・偶数・奇数の書込み、ほかのポート）と CPU の
  読み書きの並びで、番地の切替・ラッチ・RAM の /OE・緩衝器・WE の窓が仕様（§03）どおりか。SD の線を 2 つの
  出し手が同時に、あるいは間を置かずに続けて出さないか、WE の間に RAM が出していないか
- CRA（文字 ROM の調停）：Fabric の port 9 の読出しの並び（2 スロット、STOP で 1 スロットに切れるもの）と
  CPU のバスサイクル（文字 ROM の読み書き、ほかの領域、遅れた AS の戻り）を乱数で混ぜ、参照の算法
  （`CraRef`）と縁ごとに同じか。ROM の番地が落ち着いてから CPU のラッチを閉じるか、Fabric の読出しの間
  ROM の番地を保つか、ROM から FD への緩衝器を読出しのスロットでだけ出すか、CPU の待ちが上限に収まるか
- どちらも、Fabric の入力（RQ0N・RQ9N・OPW・OPWORD・PA0）は q2 の縁でだけ、CPU の AS と文字 ROM の選択は
  偶数の縁でだけ効くか（ほかの縁では揺れていてよい）。電源投入のどの値からも 1 枠で落ち着くか
- エミュレータの算法（`emulator_waits`。console.rs の文字 ROM の待ち、DR-156）が回路の待ちと同じか
- 時間の予算（§09 の表。`--budget` で出す）

を確かめる。`py tools/staging/staging_logic.py` で全部を回す（--seed、--cases）。
`--verilog` は HDL の模型（tests/hostbus_hdl）が使う Verilog の PAL（staging_pal.v）を書き、`--check` は
それが今の式と同じかを確かめる。
"""
import argparse
import random
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / 'fabric'))
import palasm  # noqa: E402

PAL_FILE = HERE / 'pal' / 'staging.pal'
ROOT = HERE.parents[1]
VERILOG_OUT = ROOT / 'tests' / 'hostbus_hdl' / 'staging_pal.v'
REGEN_V = 'py tools/staging/staging_logic.py --verilog'

# 16 MHz の縁の間隔（ns）
P = 62.5
# CPU の待ちの上限（§04）：R9 R9 W の続く最も混んだ並びで、要求が閉じる機会の直後に来たとき。STOP で切れた
# 読出し（1 スロットの R9 と次の空き）は閉じる機会を作らないので、それが待ちの間に 1 つ挟まったとき。CPU は
# 待っている間 STOP を書けないので、切れた読出しは待ちの前の 1 つまで
W_DENSE = 7
W_MAX = 11


def load():
    return {p.name: p for p in palasm.load(PAL_FILE)}


class Regs:
    """登録の PAL：レジスタのピンの値を持ち、縁ごとに次の値にする。電源投入の値は init。"""

    def __init__(self, pal, init=True):
        self.pal = pal
        self.q = {e.out: init for e in pal.eqs if e.registered}

    def next(self, inputs):
        env = dict(inputs)
        env.update(self.q)
        _, _, nxt = self.pal.eval(env)
        return nxt


def phase(n):
    """縁 n（スロット k の頭が縁 4k、偶数のスロットが S）の、スロット、位相 q、S か、縁の直前の CLK8・F1・F0。
    CLK8 は偶数の縁の直前が Low。F1・F0 は BCT の枠の位相（hostbus.md §03。S の q0 の直前が 3）。"""
    k, q = divmod(n, 4)
    s = k % 2 == 0
    f = (3, 0, 0, 1)[q] if s else (1, 2, 2, 3)[q]
    return k, q, s, {'CLK8': bool(n & 1), 'F1': bool(f & 2), 'F0': bool(f & 1)}


def bits(rng, names):
    return {n: rng.random() < 0.5 for n in names}


# ---------------------------------------------------------------- STC

FAB_OPS = ['none', 'other', 'R', 'WW', 'WE', 'WO']   # S のスロットの Fabric：なし、ほかのポート、port 0 の読出し、
CPU_OPS = ['none', 'R', 'W']                          # 語・偶数・奇数の書込み。X のスロットの CPU
FAB_IN = ('RQ0N', 'OPW', 'OPWORD', 'PA0')


def stc_expect(q, s, fab, cpu):
    """縁の後の STC のピンの値（仕様。§03）。fab はその縁の S のスロットの操作、cpu は X のスロットの CPU。"""
    write = fab in ('WW', 'WE', 'WO')
    return {
        'SEL': not s,
        'LE2': q == 2,
        'ROEN': not (s and q >= 2 and fab == 'R' or not s and q >= 1 and cpu != 'W'),
        'CWBN': not (not s and q >= 1 and cpu == 'W'),
        'CWEN': not (not s and q in (1, 2) and cpu == 'W'),
        'FWBN': not (s and q >= 2 and write),
        'FWUN': not (s and q == 2 and fab in ('WW', 'WE')),
        'FWLN': not (s and q == 2 and fab in ('WW', 'WO')),
    }


def stc_inputs(n, frames, rng):
    """縁 n の直前の STC の入力。frames[枠]＝（S の Fabric の操作、X の CPU）。Fabric の入力は q2 の縁のほかは乱数
    （q0＋47〜82 ns で変わるので、q1 の縁では揺れている）。XWN は BCT が X の q0 の縁で下げ、次の S の q0 の縁で
    戻す（t_div＋tCO の後）。"""
    k, q, s, env = phase(n)
    fab, cpu = frames[k // 2]
    prev_cpu = frames[k // 2 - 1][1] if k >= 2 else 'none'
    env['XWN'] = not (not s and q >= 1 and cpu == 'W' or s and q == 0 and prev_cpu == 'W')
    env.update(bits(rng, FAB_IN))
    if q == 2:
        op = fab if s else 'other'
        if op in ('R', 'WW', 'WE', 'WO'):
            env['RQ0N'] = False
            env['OPW'] = op != 'R'
            if op != 'R':
                env['OPWORD'] = op == 'WW'
            if op in ('WE', 'WO'):
                env['PA0'] = op == 'WO'
        else:
            env['RQ0N'] = True
    return env


def run_stc(pal, frames, rng, init=True):
    """STC を回し、縁ごとの（縁、位相、S か、Fabric の操作、CPU、縁の後のピン）を返す。"""
    r = Regs(pal, init)
    out = []
    for n in range(8 * len(frames)):
        k, q, s, _ = phase(n)
        r.q = r.next(stc_inputs(n, frames, rng))
        fab, cpu = frames[k // 2]
        out.append((n, q, s, fab, cpu, dict(r.q)))
    return out


def sd_drivers(o):
    """縁の後に SD の線を出しているもの（RAM の /OE、CPU の書込みの 74LS245、Fabric の書込みの 74S244）。"""
    d = set()
    if not o['ROEN']:
        d.add('RAM')
    if not o['CWBN']:
        d.add('CWB')
    if not o['FWBN']:
        d.add('FWB')
    return d


def check_stc(pals, rng, frames_n=3000):
    pal = pals['STC']
    errors = []
    frames = [(rng.choice(FAB_OPS), rng.choice(CPU_OPS)) for _ in range(frames_n)]
    trace = run_stc(pal, frames, rng)
    prev = None
    for n, q, s, fab, cpu, o in trace:
        if n >= 8:
            exp = stc_expect(q, s, fab, cpu)
            for name, v in exp.items():
                if o[name] != v:
                    errors.append(f'縁 {n}（q{q} {"S" if s else "X"} {fab}/{cpu}）：{name}={int(o[name])}')
        d = sd_drivers(o)
        if len(d) > 1:
            errors.append(f'縁 {n}：SD を {sorted(d)} が同時に出す')
        if prev is not None and prev[1] and d and prev[1] != d:
            errors.append(f'縁 {n}：SD の出し手が間を置かずに {sorted(prev[1])} から {sorted(d)} に替わる')
        # WE の間（74S74 で次の縁の半周期まで延びる）は、書込みの緩衝器が出し、RAM は出さない
        we_cpu = not o['CWEN']
        we_fab = not o['FWUN'] or not o['FWLN']
        if we_cpu and (o['CWBN'] or not o['ROEN']):
            errors.append(f'縁 {n}：CPU の WE の間に緩衝器がないか RAM が出す')
        if we_fab and (o['FWBN'] or not o['ROEN']):
            errors.append(f'縁 {n}：Fabric の WE の間に緩衝器がないか RAM が出す')
        if prev is not None and prev[2] and (o['FWBN'] or not o['ROEN']):
            errors.append(f'縁 {n}：延ばした Fabric の WE の間に緩衝器がないか RAM が出す')
        prev = (n, d, we_fab)
    # 電源投入：どの値からも、操作のない 1 枠の後は仕様どおり
    quiet = [('none', 'none')] * 3
    for init in range(256):
        r = Regs(pal)
        for i, name in enumerate(sorted(r.q)):
            r.q[name] = bool(init >> i & 1)
        for n in range(24):
            k, q, s, _ = phase(n)
            r.q = r.next(stc_inputs(n, quiet, rng))
            if n >= 8 and r.q != stc_expect(q, s, 'none', 'none'):
                errors.append(f'電源投入 {init:02X}：縁 {n} で落ち着かない')
                break
    errors += independence(pal, [t[5] for t in trace], STC_DONT_CARE)
    return len(trace), errors


def STC_DONT_CARE(env):
    """STC の入力のうち、この縁の値によらないはずのもの。"""
    if not env['CLK8'] and not env['F0']:      # q2
        return ()
    return FAB_IN


def CRA_DONT_CARE(env):
    """CRA の入力のうち、この縁の値によらないはずのもの。AS と選択は偶数の縁、Fabric の入力は q2 の縁だけ。"""
    dc = ()
    if env['CLK8']:
        dc += ('ASN', 'CROMN')
    if env['CLK8'] or env['F0']:
        dc += ('RQ9N', 'RQ0N', 'OPW')
    return dc


def independence(pal, states, dont_care):
    """届いた状態の全部と入力の全部で、dont_care が返す入力を変えても次の値が変わらないか。"""
    inputs = [n for n in pal.inputs() if n not in {e.out for e in pal.eqs}]
    errors = []
    seen = set()
    for st in states:
        key = tuple(sorted(st.items()))
        if key in seen:
            continue
        seen.add(key)
        for v in range(1 << len(inputs)):
            env = {n: bool(v >> i & 1) for i, n in enumerate(inputs)}
            dc = dont_care(env)
            if not dc:
                continue
            base = None
            for w in range(1 << len(dc)):
                e = dict(env)
                e.update({n: bool(w >> i & 1) for i, n in enumerate(dc)})
                e.update(st)
                nxt = pal.eval(e)[2]
                if base is None:
                    base = nxt
                elif nxt != base:
                    errors.append(f'{pal.name}：{dc} の値で次が変わる（{env}）')
                    return errors
    return errors


# ---------------------------------------------------------------- CRA

class CraRef:
    """文字 ROM の調停の参照の算法（staging.md §04）。縁ごとに `step` を呼ぶ。値は PAL のピンに合わせ、
    電源投入はどのピンも High（MS＝1、SEC＝1）とする。"""

    def __init__(self):
        self.ms, self.sec, self.k = True, True, 0
        self.aq = self.cle = self.dtkn = self.rboen = self.fdoen = True

    def step(self, n, rq9, rq0r, req_even):
        """縁 n。rq9・rq0r（port 9 の要求、port 0 の読出し）は q2 の縁でだけ見る。req_even は偶数の縁の直前の
        AS∧文字 ROM。返す値：この縁で CPU のラッチを閉じたか。"""
        q = n % 4
        even = n % 2 == 0
        req = req_even if even else self.aq
        close = False
        if self.ms:
            if q == 2:
                if rq9:
                    self.sec = True                  # 2 スロット目
                else:
                    self.ms, self.k = False, 0       # 1 スロットで止まった読出し
            elif q == 1 and self.sec:
                self.ms, self.k = False, 0           # 2 スロット目の後の q1 で CPU に戻す
        elif q == 2 and rq9:
            self.ms, self.sec, self.k = True, False, 0
        elif req:
            close = self.k == 3
            self.k = min(self.k + 1, 3)
        else:
            self.k = min(self.k + 1, 1)
        if even:
            self.cle = not (close or not self.cle and req_even)
            self.dtkn = self.cle
            self.aq = req_even
        else:
            self.cle = not (close or not self.cle)
        if q == 2:
            self.rboen, self.fdoen = not rq9, not rq0r
        elif q == 0:
            self.rboen = self.fdoen = True
        return close

    def pins(self):
        return {'MS': self.ms, 'K1N': not self.k >> 1 & 1, 'K0': self.sec if self.ms else bool(self.k & 1),
                'AQ': self.aq, 'CLE': self.cle, 'DTKN': self.dtkn, 'RBOEN': self.rboen, 'FDOEN': self.fdoen}


def fabric_pattern(rng, nslots, dense=False):
    """Fabric の並び：port 9 の読出しは 2 スロット（STOP で 1 スロットに切れることがある。切れた次のスロットは
    空く）で、次のアクセスを決めるのは 2 スロット目の頭なので、続く要素の書込みか空きのスロットが 1 つ以上
    挟まる（fabric.md §07）。port 0 は S のスロットだけ。dense なら空きは 1 つで、切れた読出しはない。
    返す値：（スロットごとの port 9 の要求、port 0 の操作 'R'・'W'・None）。"""
    r9 = [False] * nslots
    rq0 = [None] * nslots
    k = rng.randint(4, 7)
    while k < nslots:
        ln = 1 if not dense and rng.random() < 0.15 else 2
        for j in range(ln):
            if k + j < nslots:
                r9[k + j] = True
        k += ln
        k += 1 if dense or rng.random() < 0.4 else rng.randint(1, 14)
    for k in range(nslots):
        if not r9[k] and k % 2 == 0 and rng.random() < 0.3:
            rq0[k] = rng.choice(['R', 'W'])
    return r9, rq0


class CraBoard:
    """CRA と参照の算法を縁ごとに並べて回す。"""

    def __init__(self, pal, r9, rq0, rng):
        self.cra = Regs(pal)
        self.ref = CraRef()
        self.r9, self.rq0, self.rng = r9, rq0, rng
        self.n = 0
        self.errors = []
        self.ms = []          # 縁の後の MS
        self.closes = []      # ラッチを閉じた縁
        self.states = []

    def step(self, asn, crom):
        """縁 self.n を進める。asn・crom は縁の直前の CPU の AS と文字 ROM の選択（偶数の縁で意味がある。
        奇数の縁では揺れていてよいので乱数）。"""
        n = self.n
        k, q, s, env = phase(n)
        del env['F1']
        rq9, op = self.r9[k], self.rq0[k]
        env.update(bits(self.rng, ('RQ9N', 'RQ0N', 'OPW', 'ASN', 'CROMN')))
        if q == 2:
            env['RQ9N'] = not rq9
            env['RQ0N'] = op is None
            if op:
                env['OPW'] = op == 'W'
        if n % 2 == 0:
            env['ASN'], env['CROMN'] = asn, not crom
        self.states.append(dict(self.cra.q))
        was_open = self.cra.q['CLE']
        self.cra.q = self.cra.next(env)
        self.ref.step(n, q == 2 and rq9, q == 2 and op == 'R', n % 2 == 0 and not asn and crom)
        if self.cra.q != self.ref.pins() and len(self.errors) < 5:
            self.errors.append(f'縁 {n}：PAL {self.cra.q} 参照 {self.ref.pins()}')
        self.ms.append(self.cra.q['MS'])
        if was_open and not self.cra.q['CLE']:
            self.closes.append(n)
        self.n += 1


class Cpu:
    """68000 のバスサイクルを縁の単位で出す（hostbus_logic.Cpu と同じ形）。S0 は偶数の縁、AS は S0＋2 の縁の後に
    下がり、S7 の立下り（DTACK を見た縁 f の 2 つ後）の後に戻る。戻りが次の S0 の縁に遅れたら、前の番地のまま
    Low に見える（乱数）。文字 ROM のほかは、ほかのブロックが与えた待ちで DTACK を返す。"""

    def __init__(self, b, rng):
        self.b = b
        self.rng = rng
        self.late = None

    def first(self, crom):
        if self.late is not None:
            self.b.step(False, self.late)
            self.late = None
        else:
            self.b.step(True, crom)

    def idle(self, clocks):
        self.first(False)
        for _ in range(2 * clocks - 1):
            self.b.step(True, False)

    def cycle(self, crom, waits=0):
        b = self.b
        assert b.n % 2 == 0
        e0 = b.n
        self.first(crom)
        b.step(True, crom)
        b.step(True, crom)                       # e0＋2：AS はまだ High
        b.step(False, crom)                      # e0＋3
        while True:
            e = b.n
            b.step(False, crom)
            dt = not b.cra.q['DTKN'] if crom else (e - e0 - 4) // 2 >= waits
            b.step(False, crom)                  # 奇数の縁 e＋1 で DTACK を見る
            if dt:
                f = e + 1
                break
            if e - e0 > 400:
                raise RuntimeError('サイクルが終わらない')
        b.step(False, crom)
        b.step(False, crom)                      # f＋2
        if self.rng.random() < 0.5:
            self.late = crom
        return e0, (f - (e0 + 5)) // 2, f


def emulator_waits(r9, e0):
    """エミュレータの文字 ROM の待ち（console.rs、DR-156）。S0 の縁 e0 の前で、port 9 の要求のない最後のスロット
    j を探す。その終わりの状態は、MS＝0、K＝1（要求がなければ 1 で止まる）。そこから縁ごとに算法を回し、
    要求（AS∧選択）は e0＋4 の縁から（奇数の縁は前の偶数の縁の値）。閉じた縁の次の偶数の縁で DTACK。"""
    j = e0 // 4 - 1
    while j >= 0 and r9(j):
        j -= 1
    ms, sec, k = False, False, 1
    n = 4 * (j + 1)
    while True:
        q = n % 4
        if ms:
            if q == 2:
                if r9(n // 4):
                    sec = True
                else:
                    ms, k = False, 0
            elif q == 1 and sec:
                ms, k = False, 0
        elif q == 2 and r9(n // 4):
            ms, sec, k = True, False, 0
        elif n >= e0 + 4:
            if k == 3:
                dt = n + n % 2
                return (dt - e0 - 4) // 2
            k += 1
        else:
            k = min(k + 1, 1)
        n += 1


def rom_timing(e0, c, releases):
    """CPU のアクセスの ROM のデータが、ラッチを閉じる縁 c の LS373 の tSU に間に合うか。返す値：余裕（ns）。"""
    t = TIMES
    addr = e0 * P + P + t['T_DIV'] + t['CLAV'] + t['LA_BUF'] + t['S157_DATA']
    rs = [r for r in releases if r < c]
    sel = rs[-1] * P + t['PAL_TCO'] + t['S157_SEL'] if rs else 0.0
    data = max(addr, sel) + t['ROM_TACC']
    return c * P + t['PAL_TCO_MIN'] - t['LS373_TSU'] - data


def run_cra(pal, rng, nslots, dense=False):
    r9, rq0 = fabric_pattern(rng, nslots, dense)
    b = CraBoard(pal, r9, rq0, rng)
    cpu = Cpu(b, rng)
    cycles = []
    cpu.idle(8)
    while b.n < 4 * nslots - 200:
        x = rng.random()
        if x < 0.45:
            e0, w, f = cpu.cycle(True)
            cycles.append((e0, w, f))
        elif x < 0.75:
            cpu.cycle(False, rng.randint(0, 3))
        else:
            cpu.idle(rng.randint(1, 5))
    return b, cycles


def check_cra(pals, rng, cases):
    pal = pals['CRA']
    errors = []
    n_cyc = max_w = 0
    min_margin = None
    states = []
    for case in range(cases):
        dense = case % 3 == 0
        b, cycles = run_cra(pal, rng, 600, dense)
        errors += [f'case {case} {e}' for e in b.errors]
        states += b.states
        releases = [n for n in range(1, b.n) if b.ms[n - 1] and not b.ms[n]]
        r9 = b.r9
        for e0, w, f in cycles:
            n_cyc += 1
            max_w = max(max_w, w)
            if dense and w > W_DENSE:
                errors.append(f'case {case} e0 {e0}：混んだ並びで待ち {w}')
            cs = [c for c in b.closes if e0 + 4 <= c < f]
            if len(cs) != 1:
                errors.append(f'case {case} e0 {e0}：閉じた縁 {cs}')
                continue
            c = cs[0]
            m = rom_timing(e0, c, releases)
            min_margin = m if min_margin is None else min(min_margin, m)
            if m < 0:
                errors.append(f'case {case} e0 {e0}：閉じた縁 {c} で ROM のデータが {-m} ns 遅い')
            ew = emulator_waits(lambda k: r9[k] if 0 <= k < len(r9) else False, e0)
            if ew != w:
                errors.append(f'case {case} e0 {e0}：回路の待ち {w}、エミュレータの算法 {ew}')
        # Fabric の読出し：2 スロットの読出しの間（q2(k) の後から q1(k＋2) の前まで）MS が 1。ROM から FD への
        # 緩衝器は、要求のあるスロットの q2・q3 の縁の後だけ。MS が上がるのは要求のある q2 の縁だけ
        for k in range(len(r9) - 3):
            if r9[k] and (k == 0 or not r9[k - 1]) and r9[k + 1]:
                if not all(b.ms[4 * k + 2:4 * k + 9]):
                    errors.append(f'case {case}：スロット {k} の読出しの間に MS が落ちる')
        for n in range(8, b.n):
            k, q = divmod(n, 4)
            if b.ms[n] and not b.ms[n - 1] and not (q == 2 and r9[k]):
                errors.append(f'case {case}：縁 {n} で要求なしに MS が上がる')
        if len(errors) > 20:
            break
    errors += independence(pal, states, CRA_DONT_CARE)
    # 電源投入：AS が High で Fabric の要求がなければ、どの値からも 1 枠で落ち着く
    idle = {'MS': False, 'K1N': True, 'K0': True, 'AQ': False, 'CLE': True, 'DTKN': True, 'RBOEN': True,
            'FDOEN': True}
    for init in range(256):
        for start in range(4):
            r = Regs(pal)
            for i, name in enumerate(sorted(r.q)):
                r.q[name] = bool(init >> i & 1)
            for n in range(start, start + 8):
                _, q, _, env = phase(n)
                del env['F1']
                env.update(RQ9N=True, RQ0N=True, OPW=False, ASN=True, CROMN=True)
                r.q = r.next(env)
            if r.q != idle:
                errors.append(f'電源投入 {init:02X}（q{start} から）：{r.q}')
    return n_cyc, max_w, min_margin, errors


def worst_wait():
    """最も混んだ並び（R9 R9 W の繰返し）で、要求の位相を全部試したときの最大の待ちと、STOP で切れた読出し
    （R9 と空き）を 1 つ挟んだときの最大の待ち。"""
    dense = drop = 0
    for at in [None] + list(range(8)):
        slots = []
        for i in range(16):
            slots += [True, False] if i == at else [True, True, False]
        r9 = lambda k, s=slots: 0 <= k < len(s) and s[k]  # noqa: E731
        for e0 in range(8, 4 * len(slots) - 160, 2):
            w = emulator_waits(r9, e0)
            if at is None:
                dense = max(dense, w)
            else:
                drop = max(drop, w)
    return dense, drop


# ---------------------------------------------------------------- 時間の予算（§09）

TIMES = {
    # 68000（HD68000-8。hostbus.md §09）、CLK8 の 74S74（t_div）
    'T_DIV': 9.0, 'CLAV': 70.0, 'CHSL': 60.0, 'DICL': 15.0, 'ASI': 20.0,
    # 番地の 74S244（LA。DR-203）の最大の遅れ [D TITTL85V2 p.3-821]
    'LA_BUF': 9.0,
    # PAL の A 品（fabric.md §03）。tCO の最小は与えられていないので 0
    'PAL_TCO': 15.0, 'PAL_TCO_MIN': 0.0, 'PAL_TPD': 25.0, 'PAL_TSU': 25.0,
    # 16 MHz の発振器のデューティ 45〜55 % [V]
    'DUTY_MIN': 0.45, 'DUTY_MAX': 0.55,
    # TI 1985 Vol 2
    'S04_PLH': 4.5, 'S74_CQ': 9.0, 'S74_TSU': 3.0, 'S11_PLH': 7.0, 'S11_PHL': 7.5, 'S32': 7.0,
    'S157_DATA': 7.5, 'S157_SEL': 15.0, 'S158_DATA': 6.0, 'S158_SEL': 12.0, 'S04': 5.0,
    'S244_DATA': 9.0, 'S244_EN': 15.0, 'S373_DQ': 12.0, 'S373_LEQ': 18.0, 'S373_EN': 18.0, 'S373_TH': 10.0,
    'LS245_DATA': 12.0, 'LS245_EN': 40.0, 'LS373_TSU': 5.0, 'LS373_TH': 20.0,
    # HM6264P-10 [D MEM8403 PDF p.170]
    'RAM_TAA': 100.0, 'RAM_TACS': 100.0, 'RAM_TOE': 50.0, 'RAM_TOH': 10.0, 'RAM_TWP': 60.0, 'RAM_TDW': 40.0,
    'RAM_TWR': 5.0, 'RAM_TAW': 80.0, 'RAM_TOHZ': 35.0,
    # MBM27256-20 [D FUJ84 PDF p.234]
    'ROM_TACC': 200.0,
    # B 基板（fabric.md）：STB の要求、PA、書込みのデータ（A 基板の FD）、IL（74LS377）、U45（74LS245）
    'RQ_VALID': 82.0, 'PA_VALID': 70.0, 'FD_WDATA': 122.0, 'IL_TSU': 20.0, 'U45': 12.0,
}


def budget():
    """（記号、経路、使える時間、遅れ）。時刻はスロット（CPU は X）の頭から、文字 ROM は S0 の縁から（ns）。"""
    t = TIMES
    h_min = lambda q: q * P + t['DUTY_MIN'] * P  # noqa: E731  C16N の立上り（74S04 の最小は 0）
    h_max = lambda q: q * P + t['DUTY_MAX'] * P + t['S04_PLH']  # noqa: E731
    fab_addr = t['PA_VALID'] + t['S158_DATA'] + t['S04']
    rows = [
        # Staging RAM、CPU の読出し（at mod 4 ＝ 0）：SEL・バンク・/OE → RAM → 74S373（LE2）→ 68000
        ('cpu_read', 'CPU の読出し：SEL → 74S158 → 74S04 → RAM（tACS）、LE2 → 74S373 → 68000（tDICL）',
         3 * P - t['DICL'],
         max(max(t['PAL_TCO'] + t['S158_SEL'] + t['S04'] + t['RAM_TACS'], P + t['PAL_TCO'] + t['RAM_TOE'])
             + t['S373_DQ'], 2 * P + t['PAL_TCO'] + t['S373_LEQ'])),
        ('cpu_addr', 'CPU の読出しの番地（at mod 4 ＝ 1 では S1＋t_div＋tCLAV が X の頭の後）→ 74S244（LA）→ 74S158・'
         '74S04 → RAM（tACS）→ 74S373 → 68000（tDICL）',
         3 * P - t['DICL'],
         -P + t['T_DIV'] + t['CLAV'] + t['LA_BUF'] + t['S158_DATA'] + t['S04'] + t['RAM_TACS'] + t['S373_DQ']),
        ('cpu_read_hold', 'CPU の読出しのラッチの保持：LE2 の戻り＋tH ≦ RAM の変わり（次の S の q0）',
         4 * P, 3 * P + t['PAL_TCO'] + t['S373_TH']),
        ('cpu_write_dw', 'CPU の書込み：CWBN → 74LS245 → SD（tDW）≦ WE の戻り（q3）',
         3 * P - t['RAM_TDW'], P + t['PAL_TCO'] + t['LS245_EN']),
        ('cpu_write_wp', 'CPU の書込みの WE の幅：q1＋CWEN・UDS → 74S32 → 74S11 から q3 まで（tWP）',
         3 * P - t['RAM_TWP'], max(P + t['PAL_TCO'], t['T_DIV'] + t['CHSL']) + t['S32'] + t['S11_PHL']),
        ('cpu_write_wr', 'CPU の書込みの番地の保持：WE の戻り＋tWR ≦ SEL（次の S の q0）',
         4 * P, 3 * P + t['PAL_TCO'] + t['S32'] + t['S11_PLH'] + t['RAM_TWR']),
        # Staging RAM、Fabric
        ('fab_write_dw', 'Fabric の書込み：FD（122）・FWBN → 74S244 → SD（tDW）≦ WE の戻り（h3）',
         h_min(3) - t['RAM_TDW'], max(t['FD_WDATA'] + t['S244_DATA'], 2 * P + t['PAL_TCO'] + t['S244_EN'])),
        ('fab_write_wp', 'Fabric の書込みの WE の幅：FWUN → 74S11 から h3 の 74S74 まで（tWP）',
         h_min(3) - t['RAM_TWP'], 2 * P + t['PAL_TCO'] + t['S11_PHL']),
        ('fab_write_wr', 'Fabric の書込みの番地の保持：h3 → 74S74 → 74S11 の WE の戻り＋tWR ≦ SEL（X の q0）',
         4 * P, h_max(3) + t['S74_CQ'] + t['S11_PLH'] + t['RAM_TWR']),
        ('fab_write_aw', 'Fabric の書込みの番地（PA → 74S158 → 74S04）から WE の戻りまで（tAW・tCW）',
         h_min(3) - t['RAM_TAW'], fab_addr),
        ('fab_write_dh', 'Fabric の書込みのデータの保持：WE の戻り ≦ FWBN の戻り（X の q0）',
         4 * P, h_max(3) + t['S74_CQ'] + t['S11_PLH']),
        ('fab_read_latch', 'Fabric の読出し：PA・/OE → RAM → FD のラッチ（FDLE の閉じ、h3＋74S74）',
         h_min(3), max(fab_addr + t['RAM_TACS'], 2 * P + t['PAL_TCO'] + t['RAM_TOE'])),
        ('fab_read_hold', 'FD のラッチの保持：FDLE の閉じ＋tH ≦ RAM の /OE の戻り（X の q0）',
         4 * P, h_max(3) + t['S74_CQ'] + t['S373_TH']),
        ('fab_read_out', 'Fabric の読出し：74S373 → FD → U45 → IL（次の SCLK、tSU）',
         4 * P + t['PAL_TCO_MIN'] - t['IL_TSU'],
         max(2 * P + t['PAL_TCO'] + t['S373_EN'], h_max(2) + t['S74_CQ'] + t['S373_LEQ'],
             max(fab_addr + t['RAM_TACS'], 2 * P + t['PAL_TCO'] + t['RAM_TOE']) + t['S373_DQ']) + t['U45']),
        ('sd_gap', 'SD の出し手の替わり：Fabric の読出しの /OE の戻り（X の q0、tOHZ）→ CPU の書込みの 74LS245',
         P + t['PAL_TCO_MIN'], t['PAL_TCO'] + t['RAM_TOHZ']),
        ('half_setup', 'FWUN・FWLN・LE2（q＋tCO）→ 74S74（C16N の立上り、tSU）',
         t['DUTY_MIN'] * P - t['S74_TSU'], t['PAL_TCO']),
        # 入力の取込み
        ('rq_setup', 'Fabric の RQ0N・RQ9N（q0＋82）→ STC・CRA（q2、tSU）', 2 * P - t['PAL_TSU'], t['RQ_VALID']),
        ('bct_setup', 'BCT の F1・F0・XWN（偶数の縁＋t_div＋tCO）→ STC・CRA（次の縁、tSU）',
         P - t['PAL_TSU'], t['T_DIV'] + t['PAL_TCO']),
        ('as_setup', 'AS（S2 の縁＋t_div＋tCHSL）→ CRA（S4 の縁、tSU）', 2 * P - t['PAL_TSU'],
         t['T_DIV'] + t['CHSL']),
        # 文字 ROM
        ('crom_fabric', 'Fabric の読出し：MS → 74S157 → ROM、2 スロット目の RBOEN → 74LS245 → U45 → IL',
         8 * P + t['PAL_TCO_MIN'] - t['IL_TSU'],
         max(2 * P + t['PAL_TCO'] + t['S157_SEL'] + t['ROM_TACC'] + t['LS245_DATA'],
             6 * P + t['PAL_TCO'] + t['LS245_EN']) + t['U45']),
        ('crom_cpu', 'CPU（取り合いなし）：番地 → 74S244（LA）→ 74S157 → ROM → 74LS373（e0＋6 で閉じる、tSU）',
         6 * P + t['PAL_TCO_MIN'],
         P + t['T_DIV'] + t['CLAV'] + t['LA_BUF'] + t['S157_DATA'] + t['ROM_TACC'] + t['LS373_TSU']),
        ('crom_release', 'CPU（Fabric の後）：MS の戻り（q1）→ 74S157 → ROM → 74LS373（4 縁の後で閉じる、tSU）',
         4 * P + t['PAL_TCO_MIN'], t['PAL_TCO'] + t['S157_SEL'] + t['ROM_TACC'] + t['LS373_TSU']),
        ('crom_hold', '74LS373 の保持：CLE の閉じ＋tH ≦ MS の次の変わり（1 縁の後）',
         P, t['PAL_TCO'] + t['LS373_TH']),
        ('dtack', 'CRA・BCT の DTKN → 74S11（このブロック）→ 74S11（U18）→ 68000（立下り、tASI）',
         P, t['PAL_TCO'] + 2 * t['S11_PHL'] + t['ASI']),
    ]
    return rows


def check_budget():
    errors = []
    for key, _, avail, delay in budget():
        if avail - delay < 0:
            errors.append(f'{key}：使える {avail:.1f}、遅れ {delay:.1f}')
    return errors


def verilog_source(pals):
    """PAL ごとの module（stg_<名前>）。"""
    out = [
        '// A 基板の Staging RAM・文字 ROM の部の PAL の式（生成したファイル。手で直さない）。',
        '//',
        '// 元は tools/staging/pal/staging.pal（PALASM の式。docs/spec/staging.md）。作り直すには、リポジトリの根で',
        f'// `{REGEN_V}` を実行する。今の式と同じかは `py -m unittest discover -s tools/staging` で確かめる。',
        '//',
        '// 1 つの PAL を 1 つの module にし、口はピン（名前は式のまま、ピンの値）。出力は反転する（`/X := 積和` のピン X',
        '// は積和の否定）。ピン 1 のクロック（C16）は、16 MHz の縁（clk）と許可（ce。どちらの PAL も 1）に直した。',
        '// 登録出力の電源投入時の値は INIT_<名前>（既定 1）。つなぎ方は tests/hostbus_hdl/staging.v。',
        '',
        '`timescale 1ns / 1ps',
        '`default_nettype none',
        '',
    ]
    for p in pals.values():
        out.append(palasm.verilog_module(p, prefix='stg_'))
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
    ap.add_argument('--cases', type=int, default=30)
    ap.add_argument('--budget', action='store_true', help='時間の予算の表を出す')
    ap.add_argument('--verilog', action='store_true', help='tests/hostbus_hdl/staging_pal.v を書く')
    ap.add_argument('--check', action='store_true', help='staging_pal.v が今の式と同じか')
    args = ap.parse_args(argv)
    if args.verilog:
        VERILOG_OUT.parent.mkdir(parents=True, exist_ok=True)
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
            print(f'{key:16s} avail {avail:7.1f}  delay {delay:7.1f}  margin {avail - delay:6.1f}')
        return 0
    pals = load()
    rng = random.Random(args.seed)
    bad = 0

    def show(errs):
        for e in errs[:10]:
            print('  ', e.encode('ascii', 'backslashreplace').decode())

    n, errs = check_stc(pals, rng)
    print(f'stc: {n} edges, {len(errs)} errors')
    show(errs)
    bad += len(errs)
    n, mw, mm, errs = check_cra(pals, rng, args.cases)
    ww = worst_wait()
    print(f'cra: {n} char ROM cycles, max wait {mw}, worst {ww} (bound {W_DENSE}, {W_MAX}), '
          f'min ROM margin {mm:.1f} ns, {len(errs)} errors')
    show(errs)
    bad += len(errs)
    if ww != (W_DENSE, W_MAX):
        print('   worst wait differs from the bound')
        bad += 1
    errs = check_budget()
    print(f'budget: {len(budget())} paths, {len(errs)} errors')
    show(errs)
    bad += len(errs)
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
