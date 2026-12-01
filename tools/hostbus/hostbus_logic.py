"""A 基板の CPU・メモリ部のつなぎ（docs/spec/hostbus.md、DR-151）の PAL の式を確かめる。

PAL の式は `pal/hostbus.pal`（PALASM。読み方は tools/fabric/palasm.py）。ここでは、式を
16 MHz の縁ごとに回す模型（74S74・74LS393・74LS30 の振る舞いを足したもの）を作り、

- 番地の解読：A23–A12・AS・FC の全部で、選択がアドレスマップ（仕様書 §05）と合うか
- バスサイクル：Boot ROM・カートリッジ（1 ウェイト）、Staging RAM（枠の位相と読み書きで
  0〜3 ウェイト）、時間切れ（DR-052、DR-079）が仕様の待ちになるか。文字 ROM の DTACK は Staging・文字 ROM の部の
  調停器が出す（DR-155。tools/staging）
- Main RAM とリフレッシュ：乱数の HSYNC と CPU のアクセスで、待ちが参照の算法（`RamArbiter`。
  エミュレータと同じ規則）と同じか、DRAM の RAS の決まり（長さ、プリチャージ、5 行）を守るか

を確かめる。`py tools/hostbus/hostbus_logic.py` で全部を回す（--seed、--cases）。
`--verilog` は HDL の模型（tests/hostbus_hdl）が使う Verilog の PAL（hostbus_pal.v）を書き、`--check` は
それが今の式と同じかを確かめる。
"""
import argparse
import random
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / 'fabric'))
import palasm  # noqa: E402

PAL_FILE = HERE / 'pal' / 'hostbus.pal'
ROOT = HERE.parents[1]
VERILOG_OUT = ROOT / 'tests' / 'hostbus_hdl' / 'hostbus_pal.v'
REGEN_V = 'py tools/hostbus/hostbus_logic.py --verilog'

# 時間切れ（DR-052）：BERR を認識する立下り（S0 から半クロックの数）。
BERR_HALF = 131
# 見張り（DR-081、DR-154）：要求の縁から次の要求の縁までの周期。74LS163×3 が 16 MHz の縁を数え、
# 1152（bit 7 と bit 10）を DRC が次の縁で見る。
WATCHDOG_EDGES = 1154
# リフレッシュの一続きの長さ（16 MHz の周期）と、CPU の RAS が始められる最初の偶数の縁までの長さ。
BURST = 24
BURST_BLOCK = 26
# CPU の RAS の長さ（16 MHz の周期）。
RASC_LEN = 6


def load():
    return {p.name: p for p in palasm.load(PAL_FILE)}


def comb(pal, env):
    """組合せの PAL のピンの値（名前 → bool。True が High）。"""
    c, _, _ = pal.eval(env)
    return c


class Regs:
    """登録の PAL：レジスタのピンの値を持ち、縁ごとに次の値にする。"""

    def __init__(self, pal, init=True):
        self.pal = pal
        self.q = {e.out: init for e in pal.eqs if e.registered}

    def comb(self, inputs):
        env = dict(inputs)
        env.update(self.q)
        c, _, _ = self.pal.eval(env)
        return c

    def next(self, inputs):
        env = dict(inputs)
        env.update(self.q)
        _, _, nxt = self.pal.eval(env)
        return nxt


# ---------------------------------------------------------------- 番地の解読

WINDOWS = ['ACRTC', 'DOC', 'DSPB', 'ADPCM', 'TEMP', 'FAB', 'INP', 'VID']


def expected_region(hi, a15_12):
    """A23–A16（hi）と A15–A12 から、仕様書 §05 の領域。窓の中（A11 以下）は各ブロックが解読する。"""
    if hi == 0x00:
        return 'ROM'
    if hi == 0x01:
        return 'CROM'
    if hi in (0x10, 0x11):
        return 'RAM'
    if hi == 0x12:
        return 'STG'
    if 0x40 <= hi <= 0x4F:
        return 'CART'
    if 0x20 <= hi <= 0x27 and a15_12 == 0:
        return WINDOWS[hi - 0x20]
    if hi == 0x28 and a15_12 >> 1 == 0:
        return 'PRG'
    return None


def check_decode(pals):
    a0, a1 = pals['ADEC0'], pals['ADEC1']
    errors = []
    n = 0
    for a in range(1 << 12):               # A23–A12
        hi, a15_12 = a >> 4, a & 0xF
        for asn in (False, True):
            for fc in range(4):            # FC1、FC0
                env = {f'A{23 - i}': bool(a >> (11 - i) & 1) for i in range(11)}
                env.update(ASN=asn, FC1=bool(fc & 2), FC0=bool(fc & 1))
                o = comb(a0, env)
                # 74LS138：G1＝VCC、/G2A＝IOAN、/G2B＝A12、C B A＝A18 A17 A16
                win = None
                if not o['IOAN'] and not a15_12 & 1:
                    win = WINDOWS[hi & 7]
                sel = [k for k in ('ROMN', 'CROMN', 'RAMN', 'STGN', 'CARTN') if not o[k]]
                got = {'ROMN': 'ROM', 'CROMN': 'CROM', 'RAMN': 'RAM', 'STGN': 'STG',
                       'CARTN': 'CART'}.get(sel[0]) if sel else None
                if len(sel) > 1:
                    errors.append(f'{a:03X}: 選択が重なる {sel}')
                if win:
                    got = got or win
                if not o['PRGSN']:
                    got = got or 'PRG'
                exp = expected_region(hi, a15_12)
                if asn:
                    # AS が戻っていれば、AS で切る選択は出ない
                    if win or not o['PRGSN'] or not o['IACKN']:
                        errors.append(f'{a:03X}: AS が High なのに窓が出る')
                    if exp in WINDOWS or exp == 'PRG':
                        exp = None
                if got != exp:
                    errors.append(f'{a:03X} AS={int(not asn)}: {got} != {exp}')
                iack = not asn and fc == 3
                if o['IACKN'] == iack:
                    errors.append(f'{a:03X}: IACKN')
                # 割込みの応答の番地（A23–A4＝1）では、ほかの選択は出ない
                if iack and a == 0xFFF and (sel or win or not o['PRGSN']):
                    errors.append('IACK の番地で選択が出る')
                for cartpn in (False, True):
                    for rw in (False, True):
                        e1 = {k: o[k] for k in ('ROMN', 'CROMN', 'CARTN', 'STGN')}
                        e1.update(CARTPN=cartpn, ASN=asn, RW=rw)
                        p = comb(a1, e1)
                        w1 = got == 'ROM' or got == 'CART' and not cartpn
                        if p['W1N'] == w1:
                            errors.append(f'{a:03X}: W1N')
                        for pin, region in (('ROEN', 'ROM'), ('CRDN', 'CART'), ('SOEN', 'STG'), ('CROEN', 'CROM')):
                            if p[pin] == (got == region and not asn and rw):
                                errors.append(f'{a:03X}: {pin}')
                        n += 1
    return n, errors


# ---------------------------------------------------------------- 回路の模型

class Board:
    """CPU・メモリ部を 16 MHz の縁（e）ごとに回す。偶数の縁が CPU の立上り。

    - BCT は偶数の縁（CLK8 の立上り）、DRC・RFS は毎縁。どの PAL も縁の前の値を見る。
    - 74S74（HS1）：縁ごとに HSYNC を取り込む。HSYNC の始まり（実数の時刻 hs、16 MHz の周期を 1）を
      縁 e が取り込むのは e > hs のとき（同じ時刻は取り込まない [P]）。
    - 74LS393（時間切れ）：AS が High の間はクリア、CPU の立上りで AS が Low なら数える。74LS30 が 63 を
      解読し（C63N）、BCT は前の立上りの後の値を見る。
    - 74LS163×3（見張り。DR-154）：16 MHz の縁ごとに数え、縁の前の WCLN が Low ならその縁で 0 にする
      （同期のクリア）。DRC は縁の前の値（前の縁の後の値）を見る。
    """

    def __init__(self, pals, rng=None):
        self.bct = Regs(pals['BCT'])
        self.drc = Regs(pals['DRC'])
        self.rfs = Regs(pals['RFS'])
        self.rng = rng
        self.e = -2
        self.hs1 = False
        self.count = 0           # 時間切れのカウンタ
        self.c63_seen = False    # BCT が見る C63（前の立上りの後の値）
        self.wd = 0              # 見張りのカウンタ（縁の後の値）
        self.row = 0            # 行のカウンタ（74LS393）
        self.hsync = []          # HSYNC の始まりの時刻（周期の単位、昇順）
        self.trace = []          # （縁、RAS の値、RASC、RRAS）
        self.req_log = []        # リフレッシュの要求を立てた縁（HSYNC の検出か見張りの満了）
        self.bursts = 0
        # RESN を Low にした CPU の立上り 1 つで枠の位相を 3 にし、e＝0 を枠の頭にする
        self.resn = False
        self.step(asn=True, region=None, rw=True)
        self.step(asn=True, region=None, rw=True)
        self.resn = True

    def hsync_level(self, e):
        """縁 e で 74S74 が見る HSYNC（始まりから 4.8 µs ＝ 76.8 周期だけ High）。"""
        lvl = False
        for hs in self.hsync:
            if hs < e <= hs + 76.8:
                lvl = True
        return lvl

    def step(self, asn, region, rw):
        """縁 self.e を 1 つ進める。asn・region・rw は縁の直前の CPU の出力（偶数の縁で意味がある）。"""
        e = self.e
        even = e % 2 == 0
        clk8 = not even          # 縁の直前の CLK8（偶数の縁の前は Low）
        ramn = region != 'RAM'
        wd7 = bool(self.wd >> 7 & 1)
        wd10 = bool(self.wd >> 10 & 1)
        drc_in = dict(HS1=self.hs1, WD7=wd7, WD10=wd10, ASN=asn, RAMN=ramn, CLK8=clk8,
                      RFBN=self.rfs.q['RFBN'], RESN=self.resn)
        rfs_in = dict(RFQN=self.drc.q['RFQN'], RASCN=self.drc.q['RASCN'], CLK8=clk8, RESN=self.resn)
        d_next = self.drc.next(drc_in)
        r_next = self.rfs.next(rfs_in)
        wcln = self.drc.q['WCLN']
        if self.resn and (self.hs1 and not self.drc.q['HS2'] or wd7 and wd10 and wcln):
            self.req_log.append(e)
        if self.rfs.q['RFBN'] and not r_next['RFBN']:
            self.bursts += 1
        if even:
            w1n = region not in ('ROM', 'CART')
            bct_in = dict(ASN=asn, RW=rw, W1N=w1n, STGN=region != 'STG',
                          C63N=not self.c63_seen, BRGN=region not in ('ACRTC', 'DOC'), RESN=self.resn)
            self.bct.q = self.bct.next(bct_in)
            # 時間切れのカウンタ：AS が Low の立上りで 1 進む（BCT はこの縁の前の値を見た）
            self.count = self.count + 1 if not asn else 0
            self.c63_seen = self.count == 63
        # 行のカウンタは RCKN の立下りで進む
        if self.rfs.q['RCKN'] and not r_next['RCKN']:
            self.row = (self.row + 1) & 0xFF
        self.drc.q = d_next
        self.rfs.q = r_next
        self.hs1 = self.hsync_level(e)
        # 見張り：この縁で数える。縁の前の WCLN が Low なら 0 にする（74LS163 の同期のクリア）
        self.wd = (self.wd + 1) & 0xFFF if wcln else 0
        rasc = not self.drc.q['RASCN']
        rras = not self.rfs.q['RRASN']
        self.trace.append((e, rasc or rras, rasc, rras))
        self.e += 1

    def dtack(self):
        """縁の後の DTACK と BERR（BCT と DRC の登録の値。集めは組合せ）。"""
        dt = not self.bct.q['DTKN'] or not self.drc.q['RASCN']
        return dt, not self.bct.q['BERRN']


class Cpu:
    """68000 のバスサイクルを縁の単位で出す。S0 は偶数の縁。AS は S2 の立上り（S0＋2）の後に下がり、
    S7 の立下りの後に戻る。戻りが次の偶数の縁に間に合うかは決まらないので、乱数で選ぶ。"""

    def __init__(self, board, rng):
        self.b = board
        self.rng = rng
        self.late = None        # 前のサイクルの AS の戻りが次の S0 の縁に遅れたなら（領域、R/W）

    def first(self, region, rw):
        """前のサイクルの後の最初の偶数の縁（次の S0）。遅れた AS は、前の番地のまま Low に見える。"""
        if self.late is not None:
            self.b.step(asn=False, region=self.late[0], rw=self.late[1])
            self.late = None
        else:
            self.b.step(asn=True, region=region, rw=rw)

    def idle(self, clocks):
        self.first(None, True)
        for _ in range(2 * clocks - 1):
            self.b.step(asn=True, region=None, rw=True)

    def cycle(self, region, rw):
        """1 回のバスサイクル。返す値：（S0 の CPU クロック、待ち、BERR か）。"""
        b = self.b
        assert b.e % 2 == 0
        e0 = b.e
        # S0〜S1（e0、e0＋1）：AS は High。e0＋2 の縁の後に下がる
        self.first(region, rw)
        b.step(asn=True, region=region, rw=rw)
        b.step(asn=True, region=region, rw=rw)   # e0＋2：AS はまだ High
        b.step(asn=False, region=region, rw=rw)  # e0＋3：奇数の縁（AS の値は使わない）
        while True:
            e = b.e                               # 偶数の縁
            b.step(asn=False, region=region, rw=rw)
            dt, berr = b.dtack()
            b.step(asn=False, region=region, rw=rw)  # 奇数の縁 e＋1：ここで DTACK・BERR を見る
            if berr or dt:
                f = e + 1
                break
            if e - e0 > 400:
                raise RuntimeError('サイクルが終わらない')
        # S5〜S7：f＋1（偶数）、f＋2（S7 の立下り）。AS は f＋2 の後に戻る
        b.step(asn=False, region=region, rw=rw)
        b.step(asn=False, region=region, rw=rw)   # f＋2
        # 次の S0 は f＋3（偶数）。AS の戻りがその縁に間に合わないこともある
        if self.rng.random() < 0.5:
            self.late = (region, rw)
        waits = (f - (e0 + 5)) // 2
        return e0 // 2, waits, berr


# ---------------------------------------------------------------- 待ちの確かめ

def check_cycles(pals, rng):
    errors = []
    n = 0
    exp_stg = {True: [0, 0, 2, 1], False: [0, 3, 2, 1]}
    for region, rw in [('ROM', True), ('ROM', False), ('CART', True),
                       ('STG', True), ('STG', False), (None, True), ('ACRTC', True), ('DOC', False)]:
        for phase in range(4):
            b = Board(pals)
            cpu = Cpu(b, rng)
            cpu.idle(phase + 8)
            at, w, berr = cpu.cycle(region, rw)
            if region in ('ROM', 'CART'):
                exp = (1, False)
            elif region == 'STG':
                exp = (exp_stg[rw][at % 4], False)
            elif region in ('ACRTC', 'DOC'):
                exp = ((BERR_HALF - 5) // 2, False)
            else:
                exp = ((BERR_HALF - 5) // 2, True)
            if (w, berr) != exp:
                errors.append(f'{region} rw={rw} at%4={at % 4}: 待ち {w} BERR {berr}（期待 {exp}）')
            n += 1
    return n, errors


class RamArbiter:
    """Main RAM の待ちの参照の算法（エミュレータの規則。hostbus.md §07）。縁の番号で考える。

    - リフレッシュの要求の縁 h：HSYNC の始まり hs の後の最初の縁 e1 の次（e1＋1）。見張り（DR-081）は
      最後の要求の縁から 1154 周期ごと（DR-154）。
    - 要求は h＋1 から見え、偶数の縁で、CPU の RAS が 2 周期休んでいれば一続きを始める（CPU より先）。
      CPU の RAS は始めた縁から 6 周期で、その間と後の 2 周期は始められない。
    - 一続きは 24 周期。CPU の RAS は始めた縁から 26 周期後の偶数の縁から始められる。
    """

    def __init__(self, requests):
        self.req = sorted(requests)
        self.i = 0
        self.burst = None
        self.rasc = None

    def access(self, d):
        """S4 の縁 d（偶数）で RAS を始めたい CPU のアクセス。返す値：RAS を始める縁。"""
        start = d
        while True:
            while self.i < len(self.req) and self.req[self.i] + 1 <= start:
                h = self.req[self.i]
                self.i += 1
                if self.burst is not None and h < self.burst:
                    continue    # 前の要求がまだ待っている（RFQ は 1 つ）
                e = h + 1
                if self.burst is not None:
                    e = max(e, self.burst + BURST_BLOCK)
                e += e % 2
                if self.rasc is not None and self.rasc + 2 <= e < self.rasc + RASC_LEN + 2:
                    e = self.rasc + RASC_LEN + 2
                self.burst = e
            # 見えている要求の一続きが終わって休むまで（まだ始まっていなければ、始まって終わるまで）待つ
            if self.burst is not None and start < self.burst + BURST_BLOCK:
                start = self.burst + BURST_BLOCK
                continue
            break
        self.rasc = start
        return start


def check_ram(pals, rng, cases):
    errors = []
    n_acc = n_blocked = 0
    for case in range(cases):
        b = Board(pals)
        cpu = Cpu(b, rng)
        span = 4000
        # HSYNC：ほぼ 63.69 µs ごと（1019 周期）だが、間隔と位相を乱数で変え、ときどき止める。見張りの満了の
        # すぐ後に HSYNC が来る間隔（1150〜1170）も混ぜる。ときどき最初の HSYNC を遅らせ、電源投入の後の
        # 見張り（縁 1153）を通す
        hs = []
        t = rng.uniform(20, 300) if rng.random() < 0.7 else rng.uniform(1100, 3000)
        while t < span:
            hs.append(t)
            gap = rng.choice([1019.0, 1019.0, rng.uniform(30, 120), rng.uniform(1300, 2600),
                              rng.uniform(1150, 1170)])
            t += gap + rng.random()
        b.hsync = hs
        log = []
        cpu.idle(4)
        while b.e < span:
            kind = rng.random()
            if kind < 0.55:
                at, w, berr = cpu.cycle('RAM', rng.random() < 0.6)
                log.append((at, w))
            elif kind < 0.75:
                cpu.cycle('ROM', True)
            else:
                cpu.idle(rng.randint(1, 6))
        # 途中の一続きは終えてから行のカウンタを数える
        while not b.rfs.q['RFBN']:
            b.step(asn=True, region=None, rw=True)
        # 回路の要求の縁（HSYNC の検出と見張りの満了）で、取り合いを参照の算法と比べる
        reqs = b.req_log
        ref = RamArbiter(reqs)
        for at, w in log:
            d = 2 * (at + 2)
            s = ref.access(d)
            exp = (s - d) // 2
            n_acc += 1
            if w:
                n_blocked += 1
            if w != exp:
                errors.append(f'case {case} at {at}: 待ち {w}（参照 {exp}）')
                break
        errors += check_ras(b, case)
        if b.row != 5 * b.bursts & 0xFF:
            errors.append(f'case {case}: 行のカウンタ {b.row}、一続き {b.bursts}')
        exp_reqs = expected_requests(b, span)
        if [r for r in reqs if r < span - 40] != [r for r in exp_reqs if r < span - 40]:
            errors.append(f'case {case}: 要求の縁 {reqs[:6]} != {exp_reqs[:6]}')
    return n_acc, n_blocked, errors


def expected_requests(b, span):
    """参照の要求の縁：HSYNC の検出（HS1 が上がった縁 e1 の次、e1＋1）と、最後の要求から
    1154 周期の見張り（DR-081、DR-154）。電源投入の後は、縁 −1 に要求があったとして数える（最初は縁 1153）。"""
    det = [e + 1 for e in range(1, span) if b.hsync_level(e) and not b.hsync_level(e - 1)]
    out = []
    i = 0
    last = -1
    e = 0
    while e < span:
        nxt_det = det[i] if i < len(det) else None
        nxt_wd = last + WATCHDOG_EDGES
        cands = [x for x in (nxt_det, nxt_wd) if x is not None]
        if not cands:
            break
        e = min(cands)
        if nxt_det is not None and e == nxt_det:
            i += 1
        out.append(e)
        last = e
    return out


def check_ras(b, case):
    """RAS の決まり：CPU の RAS は 6 周期、リフレッシュの RAS は 3 周期で一続きに 5 回、RAS の休みは
    2 周期以上、CPU とリフレッシュは重ならない。"""
    errors = []
    lows = []
    cur = None
    for e, ras, rasc, rras in b.trace:
        if rasc and rras:
            errors.append(f'case {case}: 縁 {e} で CPU とリフレッシュの RAS が重なる')
        kind = 'C' if rasc else 'R' if rras else None
        if kind and cur is None:
            cur = [kind, e, e]
        elif kind and cur is not None:
            if kind != cur[0]:
                errors.append(f'case {case}: 縁 {e} で RAS の持ち主が休みなしに変わる')
            cur[2] = e
        elif cur is not None:
            lows.append(tuple(cur))
            cur = None
    for k, s, t in lows:
        ln = t - s + 1
        if k == 'C' and ln != RASC_LEN or k == 'R' and ln != 3:
            errors.append(f'case {case}: {k} の RAS が {ln} 周期（縁 {s}）')
    for (k0, s0, t0), (k1, s1, t1) in zip(lows, lows[1:]):
        if s1 - t0 - 1 < 2:
            errors.append(f'case {case}: RAS の休みが {s1 - t0 - 1} 周期（縁 {t0}）')
    return errors[:5]


def verilog_source(pals):
    """PAL ごとの module（hb_<名前>）。"""
    out = [
        '// A 基板の CPU・メモリ部の PAL の式（生成したファイル。手で直さない）。',
        '//',
        '// 元は tools/hostbus/pal/hostbus.pal（PALASM の式。docs/spec/hostbus.md）。作り直すには、リポジトリの根で',
        f'// `{REGEN_V}` を実行する。今の式と同じかは `py -m unittest discover -s tools/hostbus` で確かめる。',
        '//',
        '// 1 つの PAL を 1 つの module にし、口はピン（名前は式のまま、ピンの値）。出力は反転する（`/X = 積和` のピン X',
        '// は積和の否定）。登録出力の PAL のピン 1 のクロックは、16 MHz の縁（clk）と、その縁でピン 1 が立ち上がる',
        '// 許可（ce）に直した。登録出力の電源投入時の値は INIT_<名前>（既定 1）。つなぎ方は tests/hostbus_hdl/hostbus.v。',
        '',
        '`timescale 1ns / 1ps',
        '`default_nettype none',
        '',
    ]
    for p in pals.values():
        out.append(palasm.verilog_module(p, prefix='hb_'))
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
    ap.add_argument('--cases', type=int, default=40)
    ap.add_argument('--verilog', action='store_true', help='tests/hostbus_hdl/hostbus_pal.v を書く')
    ap.add_argument('--check', action='store_true', help='hostbus_pal.v が今の式と同じか')
    args = ap.parse_args(argv)
    pals = load()
    if args.verilog:
        VERILOG_OUT.parent.mkdir(parents=True, exist_ok=True)
        VERILOG_OUT.write_bytes(verilog_source(pals).encode('utf-8'))
        print(f'wrote {VERILOG_OUT.relative_to(ROOT).as_posix()}')
        return 0
    if args.check:
        msgs = stale()
        for m in msgs:
            print(m.encode('ascii', 'replace').decode())
        return 1 if msgs else 0
    rng = random.Random(args.seed)
    bad = 0
    n, errs = check_decode(pals)
    print(f'decode: {n} cases, {len(errs)} errors')
    for e in errs[:10]:
        print('  ', e)
    bad += len(errs)
    n, errs = check_cycles(pals, rng)
    print(f'cycles: {n} cases, {len(errs)} errors')
    for e in errs[:10]:
        print('  ', e)
    bad += len(errs)
    n, nb, errs = check_ram(pals, rng, args.cases)
    print(f'ram: {n} accesses ({nb} waited), {len(errs)} errors')
    for e in errs[:10]:
        print('  ', e)
    bad += len(errs)
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
