"""DOC 子基板（docs/spec/docboard.md、DR-172）の PAL の式と、波形 RAM の番地・データの道と時間を確かめる。

PAL の式は `pal/docboard.pal`（DRC。クロックは DOC の RAS̄ の反転）。ほかの部品（74HCT04、74ALS00、74S32、74S244、
74LS373、74LS153×4、遅延線、74LS244×2、HM4864A-15×8、B 基板のブリッジの 74LS244・74LS245・74LS374 と U48–U50・U58）は、
確かめに要るところだけ、ここで振る舞いの模型にする。

- DRC（`check_drc`）：入力とレジスタの全部の組合せで、次の値と組合せの出力が意図した論理と同じか。
- 波形 RAM のサイクル（`check_cycles`）：E の周期ごとに、E Low の DOC の読出しと、E High の窓（なし、P2A の
  読出し・書込み、68000 の読出し・書込み）を乱数で並べ、B 基板の S1N・BCN・RDHN の変わる時刻（同期化した E の
  立下り）と U48–U50 の変わる時刻も乱数にして、門と PAL を名目の遅れで時刻の関数として回す。確かめること：
  DRAM が RAS̄↓ と CAS̄↓ で取る行と列（tRAH・tCAH の間変わらない）、CAS̄ を止めるサイクル、早い書込みの WE̅ と
  データ、DOC が読む値、U58 とブリッジのラッチのクロックの数と取る値、DOC の CS̄・R/W̄・レジスタの番号・書込みの
  データ、P2A の窓のない E High は U49 の行の RAS̄ だけのサイクル（エミュレータの doc.rs の規則）、A と AD の
  バスを出す部品が 1 つだけか（E の縁の前後 60 ns の受け渡しは時間の予算で見る）。
- 時間の予算（`--budget`）：データブックの最大値で。[V] の行は、DOC の資料が値を書かないか、読み方が確かでない
  もので、表に出すが誤りにはしない。

`py tools/docboard/docboard_logic.py` で全部を回す（--seed、--cycles）。`--verilog` で HDL の模型（tests/docboard_hdl）の
PAL の Verilog（docboard_pal.v）を書き、`--check` でそれが今の式と同じかを見る（DR-177）。
"""
import argparse
import random
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE.parent / 'fabric'))
import palasm  # noqa: E402

PAL_FILE = HERE / 'pal' / 'docboard.pal'
VERILOG_OUT = ROOT / 'tests' / 'docboard_hdl' / 'docboard_pal.v'
REGEN_V = 'py tools/docboard/docboard_logic.py --verilog'

# 時刻は ns。DOC の CLK は 8 MHz（125 ns）、E の周期は 1000 ns。周期 k は E Low が [1000k, 1000k+500)、
# E High が [1000k+500, 1000k+1000)。半周期 h の頭（E の縁）を s とする。
HALF = 500.0
# DOC の時刻（DR-083 の模型と同じ置き方。E High の窓も同じ形とみる [P][V]）
RAS_DN = 125.0        # s から RAS̄↓（取り込みの CLK 3 つ前）
CAS_DN = 250.0        # s から CAS̄↓（2 つ前）
RAS_UP = 20.0         # 次の半周期の頭から RAS̄↑・CAS̄↑（DOC のデータの保持 20 ns から [V]）
DOC_ON = 30.0         # E↓ から DOC が A・AD のバスを出し始める（切替時間 30 ns を最小とみる [V]）
DOC_A_HOLD = 5.0      # E↑ から DOC が A のバスを離す（0〜10 の中ほど）
DOC_A8_HOLD = 30.0    # RAS̄↓ から DOC が AD のバスの A8–A15 を離す（30 を最小とみる [V]）
DOC_RD_ON = 250.0     # E↑ から DOC がレジスタの値を AD に出す（E High の後半とみる [V]）
DOC_RD_HOLD = 30.0    # E↓ から DOC がレジスタの値を離す（Tdh 30）
# 部品の遅れ（論理の模型の名目の値。最悪は時間の予算で見る）
D = dict(hct=10.0, als00=6.0, s32=4.0, buf=6.0, pal=15.0, tco=10.0, ls153=15.0, ls373=12.0,
         en244=15.0, dis244=12.0, en245=20.0, dis245=12.0, hdr=3.0, tcac=75.0, toff=10.0)
# buf は ES5503 の出力を受ける 74S244（DR-204）：RAS̄（遅延線と MUX へ）、E（74LS153 の選択、DRC、ヘッダ）、
# CAS̄（/2G ＝ BLK。止める間は引上げで High）
TAP_MUX = 60.0        # 遅延線の口：行から列への切替（74S32 で RAS̄ と OR する）
TAP_U58 = 300.0       # 遅延線の口：U58 のクロック
EDGE_GAP = 60.0       # E の縁の前後で、バスの受け渡しを論理の模型では見ない幅

KINDS = ('idle', 'p2a_r', 'p2a_w', 'br_r', 'br_w')
# 回路の外の部品を壊す試し（test_docboard.py）
MUTATIONS = ('no_cas_block', 'u58_early', 'swap_rows', 'mux_no_delay', 'brck_on_ras')


def load(text=None):
    pals = palasm.load(PAL_FILE) if text is None else palasm.parse(text, PAL_FILE.name)
    return {p.name: p for p in pals}


# ---------------------------------------------------------------- DRC（§03）

DRC_IN = ('E', 'S1N', 'BCN', 'RDHN', 'RW')
DRC_REG = ('BLK', 'WEN', 'PRD', 'BWCN', 'BRD')
DRC_INIT = dict(BLK=False, WEN=True, PRD=False, BWCN=True, BRD=False)


def drc_intent(e):
    """RAS̄↓ で登録する値と、組合せの出力（今のレジスタから）。"""
    p2a, br = not e['S1N'], not e['BCN']
    nxt = dict(BLK=e['E'] and not p2a,
               WEN=not (e['E'] and p2a and e['RDHN']),
               PRD=e['E'] and p2a and not e['RDHN'],
               BWCN=not (e['E'] and br and not e['RW']),
               BRD=e['E'] and br and e['RW'])
    comb = dict(PDON=not (e['E'] and not e['WEN']), BWEN=not (e['E'] and not e['BWCN']))
    return nxt, comb


def check_drc(pals):
    p = pals['DRC']
    names = DRC_IN + DRC_REG
    errors = []
    for v in range(1 << len(names)):
        e = {k: bool(v >> i & 1) for i, k in enumerate(names)}
        comb, _, nxt = p.eval(e)
        want_n, want_c = drc_intent(e)
        for k, w in want_n.items():
            if nxt[k] != w:
                errors.append(f'DRC {k}（次）：入力 {v:03X}、{nxt[k]}、意図 {w}')
        for k, w in want_c.items():
            if comb[k] != w:
                errors.append(f'DRC {k}：入力 {v:03X}、{comb[k]}、意図 {w}')
    return errors


# ---------------------------------------------------------------- 波形 RAM のサイクル（§03・§05）

class Step:
    """時刻の列で変わる値（昇順の (時刻, 値)）。"""

    def __init__(self, v0):
        self.t = [-1e18]
        self.v = [v0]

    def set(self, t, v):
        assert t >= self.t[-1], (t, self.t[-1])
        self.t.append(t)
        self.v.append(v)

    def at(self, t):
        lo, hi = 0, len(self.t)
        while hi - lo > 1:
            mid = (lo + hi) // 2
            if self.t[mid] <= t:
                lo = mid
            else:
                hi = mid
        return self.v[lo]


def _on(f, t, en, dis):
    """出力の許可 f（Low で出す）から、t に緩衝器が出しているか（許可の後 en、禁止の後 dis）。"""
    return not f(t - en) and not f(t - dis)


class Board:
    """DOC 子基板と、B 基板の側の信号の模型。`cycles` 周期分の筋書きを乱数で作り、時刻の関数で値を出す。"""

    def __init__(self, pals, rng, cycles, mutate=()):
        self.drc = pals['DRC']
        self.mut = set(mutate)
        self.n = cycles
        self.wave = [rng.randrange(256) for _ in range(1 << 16)]
        self.wave0 = list(self.wave)
        self.regs = [rng.randrange(256) for _ in range(256)]
        self.kind = [rng.choice(KINDS) for _ in range(cycles)]
        self.doc_addr = [rng.randrange(1 << 16) for _ in range(cycles)]
        self.p2a = [(rng.randrange(1 << 16), rng.randrange(256)) for _ in range(cycles)]
        self.br = [(rng.randrange(256), rng.randrange(256)) for _ in range(cycles)]
        # B 基板の側：窓の段は同期化した E の立下り（E↓ の 70〜140 ns 後）で変わる。U48–U49 は P2A が
        # アクセスを預かったとき（前の P2A の窓が終わった後のどこか。窓の E Low の 135 ns まで）、U50 は
        # 窓の E↑ の 47.5 ns 前までに CLK→Q 27（fabric.md §08）。R/W は 68000 のサイクルの間変わらない
        self.s1n, self.bcn, self.rdhn, self.rw = Step(True), Step(True), Step(True), Step(True)
        self.u48, self.u49, self.u50 = Step(0), Step(0), Step(0)
        free = -1e9
        for k, kd in enumerate(self.kind):
            e0 = 1000.0 * k
            ts = e0 + rng.uniform(70, 140)
            p2a = kd.startswith('p2a')
            self.s1n.set(ts, not p2a)
            self.bcn.set(ts, not kd.startswith('br'))
            if p2a:
                self.rdhn.set(ts, kd == 'p2a_w')
                a, d = self.p2a[k]
                tl = rng.uniform(max(free, e0 - 2500), e0 + 135)
                self.u48.set(tl, a & 0xFF)
                self.u49.set(tl, a >> 8)
                self.u50.set(max(tl, e0 + rng.uniform(140, 479)), d)
                free = e0 + 1000 + 140
            self.rw.set(e0 + 150, {'br_r': True, 'br_w': False}.get(kd, rng.random() < 0.5))
        # DRC のレジスタ：RAS̄↓ の後の 74HCT04 の縁ごとに、その時刻の入力で登録する
        self.reg = []
        regs = dict(DRC_INIT)
        for h in range(2 * cycles):
            r = HALF * h + RAS_DN + D['hct']
            env = dict(E=self.eb(r), S1N=self.s1n.at(r), BCN=self.bcn.at(r), RDHN=self.rdhn.at(r),
                       RW=self.rw.at(r))
            env.update(regs)
            _, _, nxt = self.drc.eval(env)
            regs = dict(nxt)
            self.reg.append(regs)
        # DRAM：半周期ごとに、RAS̄↓ と CAS̄↓ で行・列を取り、読み書きする
        self.dout = {}         # 半周期 → (出し始め, 離す, 値)
        self.rec = []
        for h in range(2 * cycles):
            self._dram(h)

    # -- DOC の出力
    @staticmethod
    def e(t):
        return (t // HALF) % 2 == 1

    @staticmethod
    def _strobe(t, fall):
        s = (t // HALF) * HALF
        if t - s < RAS_UP:
            return False           # 前の半周期の RAS̄・CAS̄ がまだ Low
        return t - s < fall

    def rasn(self, t):
        return self._strobe(t, RAS_DN)

    def casn(self, t):
        return self._strobe(t, CAS_DN)

    # -- DOC 子基板の門
    def regs_at(self, t):
        h = int((t - RAS_DN - D['hct'] - D['tco']) // HALF)
        return self.reg[h] if h >= 0 else DRC_INIT

    def rasb(self, t):
        """74S244 の後の RAS̄（遅延線と MUX へ）。"""
        return self.rasn(t - D['buf'])

    def eb(self, t):
        """74S244 の後の E（74LS153 の選択、DRC、ヘッダ）。"""
        return self.e(t - D['buf'])

    def dl(self, t, tap):
        return self.rasb(t - tap)

    def mux(self, t):
        """74S32：RAS̄ ∨ 遅延線の 60 ns の口。High で行（RAS̄↑ ですぐ行に戻り、RAS̄↓ の 60 ns 後に列へ）。"""
        t0 = t - D['s32']
        if 'mux_no_delay' in self.mut:
            return self.rasb(t0)
        return self.rasb(t0) or self.dl(t0, TAP_MUX)

    def mux_fast(self, t):
        """MUX を門の遅れ 0 で（行の保持 tRAH は最小の遅れで決まる。時間の予算の r_trah と同じ見方。DR-204）。"""
        if 'mux_no_delay' in self.mut:
            return self.rasn(t)
        return self.rasn(t) or self.rasn(t - TAP_MUX)

    def casdn(self, t):
        """74S244（/2G ＝ BLK）：波形 RAM の CAS̄。BLK の間は出力を切り、引上げで High。"""
        t0 = t - D['buf']
        blk = self.regs_at(t0)['BLK'] and 'no_cas_block' not in self.mut
        return self.casn(t0) or blk

    def wen(self, t):
        return self.regs_at(t)['WEN']

    def csn(self, t):
        """74ALS00：DOC の CS̄ と B のブリッジの 74LS244 の /G ＝ ¬(E ∧ BC)。BC は 74HCT04 で BCN から。"""
        t0 = t - D['als00']
        return not (self.e(t0) and not self.bcn.at(t0 - D['hct']))

    def paon(self, t):
        """74ALS00：U48 の 74LS244 の /G ＝ ¬(E ∧ P2A)。"""
        t0 = t - D['als00']
        return not (self.e(t0) and not self.s1n.at(t0 - D['hct']))

    def drc_comb(self, t):
        """DRC の組合せの出力（PDON、BWEN）。PAL の式を、t の入力と登録した値で評価する。"""
        t0 = t - D['pal']
        env = dict(E=self.eb(t0), S1N=self.s1n.at(t0), BCN=self.bcn.at(t0), RDHN=self.rdhn.at(t0),
                   RW=self.rw.at(t0))
        env.update(self.regs_at(t0))
        return self.drc.eval(env)[0]

    def pdon(self, t):
        return self.drc_comb(t)['PDON']

    def bwen(self, t):
        return self.drc_comb(t)['BWEN']

    def p2ck(self, t):
        """74ALS00：U58 のクロック ＝ ¬(PRD ∧ 遅延線の 300 ns の口)。B 基板でヘッダの後。"""
        t0 = t - D['hdr'] - D['als00']
        tap = 150.0 if 'u58_early' in self.mut else TAP_U58
        return not (self.regs_at(t0)['PRD'] and self.dl(t0, tap))

    def brck(self, t):
        """74ALS00：ブリッジの読出しのラッチのクロック ＝ ¬(E ∧ BRD)。B 基板でヘッダの後。"""
        t0 = t - D['hdr'] - D['als00']
        if 'brck_on_ras' in self.mut:
            return not (self.rasn(t0) and self.regs_at(t0)['BRD'])
        return not (self.e(t0) and self.regs_at(t0)['BRD'])

    def latch(self, t):
        """74LS373：LE は DOC の RAS̄（High で通す）。Low の間は立下りの値を保つ。"""
        if self.rasn(t):
            return self.ad(t - D['ls373'])
        s = (t // HALF) * HALF
        return self.ad(s + RAS_DN if t - s >= RAS_DN else s - HALF + RAS_DN)

    # -- バス
    def abus(self, t):
        """A のバスを出している部品と値。"""
        drv = []
        k = int(t // 1000)
        e0 = 1000.0 * k
        if 0 <= k < self.n and e0 + DOC_ON <= t < e0 + HALF + DOC_A_HOLD:
            drv.append(('DOC', self.doc_addr[k] & 0xFF))
        kw = min(max(int((t - HALF) // 1000), 0), self.n - 1)
        if _on(self.csn, t - D['hdr'], D['en244'], D['dis244']):
            drv.append(('BR244', self.br[kw][0]))
        if _on(self.paon, t, D['en244'], D['dis244']):
            drv.append(('U48', self.u48.at(t)))
        return drv

    def ad_drivers(self, t):
        """AD のバスを出している部品と値。"""
        drv = []
        k = int(t // 1000)
        e0 = 1000.0 * k
        if 0 <= k < self.n and e0 + DOC_ON <= t < e0 + RAS_DN + DOC_A8_HOLD:
            drv.append(('DOC_A', self.doc_addr[k] >> 8))
        kw = min(max(int((t - HALF) // 1000), 0), self.n - 1)
        s = 1000.0 * kw + HALF
        if self.kind[kw] == 'br_r' and s + DOC_RD_ON <= t < s + HALF + DOC_RD_HOLD:
            drv.append(('DOC_R', self.regs[self.br[kw][0]]))
        if _on(self.pdon, t, D['en244'], D['dis244']):
            drv.append(('U50', self.u50.at(t)))
        if _on(self.bwen, t - D['hdr'], D['en245'], D['dis245']):
            drv.append(('BR245', self.br[kw][1]))
        h = int(t // HALF)
        for hh in (h - 1, h):
            if hh in self.dout:
                a, b, v = self.dout[hh]
                if a <= t < b:
                    drv.append(('DRAM', v))
        return drv

    def ad(self, t):
        drv = self.ad_drivers(t)
        return drv[0][1] if len(drv) == 1 else None

    def pins(self, t):
        """74LS153×4 の出力：選択は B ＝ E、A ＝ mux。E Low は 行 ＝ 74LS373・列 ＝ A のバス、E High は
        行 ＝ U49・列 ＝ A のバス。"""
        t0 = t - D['ls153']
        e = self.eb(t0)
        if self.mux(t0):
            if 'swap_rows' in self.mut:
                e = not e
            return self.u49.at(t0) if e else self.latch(t0)
        a = self.abus(t0)
        return a[0][1] if len(a) == 1 else None

    def _dram(self, h):
        s = HALF * h
        r = s + RAS_DN
        row = self.pins(r)
        if self.pins(r + 20) != row or not self.mux_fast(r + 20):       # tRAH
            row = None
        c = s + CAS_DN + D['buf']
        rec = dict(row=row, cas=not self.casdn(c + 1), col=None, write=False, val=None)
        if rec['cas']:
            col = self.pins(c)
            rec['col'] = col if self.pins(c + 25) == col else None   # tCAH
            rec['write'] = not self.wen(c)
            if row is not None and rec['col'] is not None:
                a = row << 8 | rec['col']
                if rec['write']:
                    rec['val'] = self.ad(c)
                    if rec['val'] is not None:
                        self.wave[a] = rec['val']
                else:
                    self.dout[h] = (c + D['tcac'], s + HALF + RAS_UP + D['buf'] + D['toff'], self.wave[a])
        self.rec.append(rec)


def _edges(f, t0, t1):
    """f が Low から High になる時刻（2 ns 刻み）。"""
    out, prev = [], f(t0)
    t = t0 + 2
    while t < t1:
        v = f(t)
        if v and not prev:
            out.append(t)
        prev = v
        t += 2
    return out


def check_cycles(pals, rng, cycles=600, mutate=()):
    """筋書きを回して、規則と食い違う点を返す。"""
    b = Board(pals, rng, cycles, mutate)
    ref = list(b.wave0)
    errors = []
    for h in range(2 * cycles - 1):
        k, high = h // 2, h % 2 == 1
        s = HALF * h
        kd = b.kind[k] if high else None
        rec = b.rec[h]
        r = s + RAS_DN
        p2a = high and kd.startswith('p2a')

        def err(msg):
            errors.append(f'半周期 {h}（{kd or "E Low"}）：{msg}')

        # 行：E Low は DOC の番地の上位、E High は U49（P2A の窓ではその番地の上位）
        if high:
            want_row = b.u49.at(r)
            stable = b.u49.at(r - 100) == want_row and b.u49.at(r + 30) == want_row
            if p2a and want_row != b.p2a[k][0] >> 8:
                err('U49 が P2A の番地でない（筋書きの誤り）')
        else:
            want_row = b.doc_addr[k] >> 8
            stable = True
        if stable and rec['row'] != want_row:
            err(f'行 {rec["row"]}、規則 {want_row}')
        # CAS̄：E Low と P2A の窓だけ落ちる
        want_cas = not high or p2a
        if rec['cas'] != want_cas:
            err(f'CAS̄ が{"落ちた" if rec["cas"] else "落ちない"}')
            continue
        if not want_cas and any(not b.casdn(s + x) for x in range(int(RAS_DN), int(HALF + RAS_UP), 5)):
            err('止めたサイクルで CAS̄ がどこかで落ちた')
        want_v = None
        if want_cas:
            want_col = (b.p2a[k][0] if p2a else b.doc_addr[k]) & 0xFF
            if rec['col'] != want_col:
                err(f'列 {rec["col"]}、規則 {want_col}')
            if rec['write'] != (kd == 'p2a_w'):
                err(f'WE̅ が{"Low" if rec["write"] else "High"}')
            a = want_row << 8 | want_col
            if kd == 'p2a_w':
                if rec['val'] != b.p2a[k][1]:
                    err(f'書いた値 {rec["val"]}、規則 {b.p2a[k][1]}')
                ref[a] = b.p2a[k][1]
            else:
                want_v = ref[a]
        # DOC が読む値（E↑ の 100 ns 前から 20 ns 後まで）
        if not high:
            for x in range(400, 520, 5):
                drv = b.ad_drivers(s + x)
                if [d[0] for d in drv] != ['DRAM'] or drv[0][1] != want_v:
                    err(f'DOC が読む {x} ns の AD は {drv}、規則 {want_v}')
                    break
        # バスを出す部品（E の縁の前後を除く）
        for x in range(int(EDGE_GAP), int(HALF - EDGE_GAP) + 1, 5):
            bad = [(n, [d[0] for d in drv]) for n, drv in (('A', b.abus(s + x)), ('AD', b.ad_drivers(s + x)))
                   if len(drv) > 1]
            if bad:
                err(f'{x} ns に {bad[0][0]} のバスを {bad[0][1]} が出す')
                break
        # U58 とブリッジのラッチのクロック（立上りの数と、その時点の AD）
        for name, f, want_up, src, want in (
                ('U58', b.p2ck, kd == 'p2a_r', 'DRAM', want_v),
                ('ブリッジのラッチ', b.brck, kd == 'br_r', 'DOC_R', b.regs[b.br[k][0]])):
            ups = _edges(f, s + 100, s + HALF + 100)
            if len(ups) != (1 if want_up else 0):
                err(f'{name} のクロックの立上り {len(ups)} 回')
            elif ups:
                for t in (ups[0] - 20, ups[0]):        # 74LS374 の tSU 20、tH 0
                    drv = b.ad_drivers(t)
                    if [d[0] for d in drv] != [src] or drv[0][1] != want:
                        err(f'{name} が取る {t - s:.0f} ns の AD は {drv}、規則 {src} {want}')
                        break
        # DOC の CS̄・R/W̄・レジスタの番号・書込みのデータ
        if high:
            cs = not b.csn(s + HALF - 1)
            if cs != kd.startswith('br'):
                err(f'CS̄ が{"Low" if cs else "High"}')
            elif cs:
                for t in (s + HALF - 350, s + HALF - 1):
                    a = b.abus(t)
                    if [d[0] for d in a] != ['BR244'] or a[0][1] != b.br[k][0]:
                        err(f'{t - s:.0f} ns のレジスタの番号 {a}')
                        break
                if b.rw.at(s + HALF) != (kd == 'br_r'):
                    err('R/W̄')
                if kd == 'br_w':
                    for t in (s + HALF - 150, s + HALF + 25):
                        d = b.ad_drivers(t)
                        if [x[0] for x in d] != ['BR245'] or d[0][1] != b.br[k][1]:
                            err(f'{t - s:.0f} ns の書込みのデータ {d}')
                            break
    return errors, b


# ---------------------------------------------------------------- 時間の予算（§06）

# 資料の値（ns）。[V] は値か読み方が確かでないもの。
T = dict(
    e_addr=50,           # ES5503 E の縁から有効な番地（最大）ES5503.md §3.5
    a8_hold=30,          # RAS̄↓ からの A8–A15 の保持（表は最大の欄。最小とみる [V]）
    doc_setup=100, doc_hold=20,          # DOC のデータの取込み
    tas=350, tds=150, tdh_r=30,          # ホストの窓（基準の縁は [V]）
    trac=150, tcac=75,   # HM4864A-15
    trah=20, tcah=25, toff=40, tdh=25,   # HM4864A-15 の -15 の値は確かめていない [V]
    ls373_dq=18, ls373_th=20,            # PAL.md
    ls153_d=26, ls153_s=38,              # 74LS153 データ・選択 → Y [V]
    hct04=19,            # 74HCT04（4.5 V）[V]
    als00=11, s32=7,     # 74ALS00（DR-204。TI の 1984年の本で確かめていない [V]）、74S32
    s244=9, s244_phz=9,  # 74S244 のデータ → Y、/G → 出力を切る（High から）。PAL.md（DR-204）
    pal_tpd=25, pal_tco=15,              # PAL16R6A
    ls244_en=30, ls244_dis=25, ls244_d=18,   # 74LS244 [V]
    ls245_en=40, ls245_dis=25,           # PAL.md
    ls374_tsu=20, ls374_th=0,            # tH は [V]
    u50_q=27,            # 74LS377 の CLK→Q
    hdr=5,               # ヘッダの遅れ [P]
    dl_tol=0.05,         # 遅延線の口の誤差 ±5 % [V]
    cas_up=25,           # E の縁から DOC の RAS̄↑・CAS̄↑（20〜25 [V]）
    doc_rd=250,          # E↑ から DOC のレジスタの読出しの値が有効（資料にない [V]）
)


def budget(t=None):
    """(名前, 説明, 使える時間, 要る時間, [V] か)。余裕は使える − 要る。"""
    t = T if t is None else t
    lo, hi = 1 - t['dl_tol'], 1 + t['dl_tol']
    rows = []

    def row(name, desc, avail, need, v=False):
        rows.append((name, desc, avail, need, v))

    # E Low：DOC の読出し
    row('r_row', 'E Low の行：E↓ → A8–A15 → 74LS373 → 74LS153 → DRAM（RAS̄↓ は E↓＋125、tASR 0）',
        RAS_DN, t['e_addr'] + t['ls373_dq'] + t['ls153_d'])
    row('r_row_p2a', 'P2A の読出しの次の E Low の行：DRAM が AD を離す（E↓＋CAS̄↑＋74S244＋tOFF）→ 74LS373 → 74LS153（RAS̄↓ まで）',
        RAS_DN, t['cas_up'] + t['s244'] + t['toff'] + t['ls373_dq'] + t['ls153_d'], True)
    row('r_rowsel', '行の口の切替（E）：E の縁 → 74S244 → 74LS153 の選択 → DRAM（RAS̄↓ まで）', RAS_DN,
        t['s244'] + t['ls153_s'])
    row('r_rowret', '行への戻り：前の RAS̄↑（縁＋25）→ 74S244 → 74S32 → 74LS153 の選択 → DRAM（RAS̄↓ まで）',
        RAS_DN, t['cas_up'] + t['s244'] + t['s32'] + t['ls153_s'], True)
    row('r_a8', 'A8–A15 の保持：DOC の保持（30 を最小とみる）が 74LS373 の tH 20 以上', t['a8_hold'], t['ls373_th'],
        True)
    row('r_trah', '行の保持（tRAH）：遅延線の 60 ns の口（−5 %）、74S244・74S32・74LS153 の最小は 0', TAP_MUX * lo,
        t['trah'], True)
    row('r_col', '列への切替（tASC 0）：RAS̄↓ → 74S244 → 遅延線（＋5 %）→ 74S32 → 74LS153 の選択、CAS̄↓ は RAS̄↓＋125'
        '（74S244 の最小 0）', CAS_DN - RAS_DN, t['s244'] + TAP_MUX * hi + t['s32'] + t['ls153_s'])
    row('r_coldata', 'E Low の列：E↓ → A0–A7 → 74LS153 → DRAM（CAS̄↓ は E↓＋250）', CAS_DN, t['e_addr'] + t['ls153_d'])
    row('r_tcac', 'DOC の読出し（tCAC）：CAS̄↓（E↓＋250）＋74S244＋tCAC、取込みは E↑ の 100 ns 前',
        HALF - t['doc_setup'] - CAS_DN, t['s244'] + t['tcac'])
    row('r_trac', 'DOC の読出し（tRAC）：RAS̄↓（E↓＋125）＋tRAC', HALF - t['doc_setup'] - RAS_DN, t['trac'])
    row('r_hold', 'DOC のデータの保持 20：CAS̄↑（E↑＋20〜25）、74S244 と tOFF の最小は 0', t['cas_up'] - 5,
        t['doc_hold'], True)
    row('r_we', 'E Low の WE̅ の戻り（tRCS 0）：RAS̄↓ → 74HCT04 → DRC の tCO、CAS̄↓ まで',
        CAS_DN - RAS_DN, t['hct04'] + t['pal_tco'])
    # E High：P2A の窓
    row('w_col', 'P2A の列：E↑ → 74ALS00（PAON）→ U48 の 74LS244 → 74LS153 → DRAM、CAS̄↓ は E↑＋250',
        CAS_DN, t['als00'] + t['ls244_en'] + t['ls153_d'])
    row('w_we', '早い書込みの WE̅（tWCS 0）：RAS̄↓ → 74HCT04 → DRC の tCO（CAS̄↓ まで）',
        CAS_DN - RAS_DN, t['hct04'] + t['pal_tco'])
    row('w_din', '書込みのデータ（tDS 0）：RAS̄↓ → 74HCT04 → DRC → PDON → U50 の 74LS244（CAS̄↓ まで）',
        CAS_DN - RAS_DN, t['hct04'] + t['pal_tco'] + t['pal_tpd'] + t['ls244_en'])
    row('w_u50', 'U50 の値：E↑ の 47.5 ns 前の LCLK → 74LS377 → ヘッダ → 74LS244 → DRAM（CAS̄↓ は E↑＋250）',
        47.5 + CAS_DN, t['u50_q'] + t['hdr'] + t['ls244_d'])
    row('w_dh', '書込みのデータの保持（tDH）：U50 は E↓ まで出す。CAS̄↓（E↑＋250）から', HALF - CAS_DN, t['tdh'])
    row('w_blk', 'CAS̄ を止める BLK：RAS̄↓ → 74HCT04 → DRC の tCO → 74S244 の /2G で切る（CAS̄↓ の前）', CAS_DN - RAS_DN,
        t['hct04'] + t['pal_tco'] + t['s244_phz'])
    row('w_blk_end', 'BLK の戻り：次の RAS̄↓（縁＋125。74HCT04・tCO の最小は 0）が、止めた CAS̄ の↑（縁＋25）の後',
        RAS_DN, t['cas_up'], True)
    row('w_u58', 'U58 のセットアップ：遅延線の 300 ns の口（−5 %）、データは CAS̄↓＋74S244＋tCAC＋ヘッダ＋tSU'
        '（RAS̄ の 74S244 と 74ALS00 の最小 0）',
        TAP_U58 * lo, (CAS_DN - RAS_DN) + t['s244'] + t['tcac'] + t['hdr'] + t['ls374_tsu'])
    row('w_u58_hold', 'U58 の保持：CAS̄↑（E↓＋20）まで、クロックは 74S244 → 遅延線の 300 ns の口（＋5 %）→ 74ALS00 → ヘッダ → tH',
        HALF + 20 - RAS_DN, t['s244'] + TAP_U58 * hi + t['als00'] + t['hdr'] + t['ls374_th'], True)
    # E High：68000 の窓
    row('b_tas', 'レジスタの番号（Tas 350。E↓ を基準とみる）：E↑ → 74ALS00（CSN）→ ヘッダ → B の 74LS244',
        HALF - t['tas'], t['als00'] + t['hdr'] + t['ls244_en'], True)
    row('b_tds', '書込みのデータ（Tds 150。E↓ を基準とみる）：RAS̄↓（E↑＋125）→ 74HCT04 → DRC → BWEN → ヘッダ → 74LS245',
        HALF - RAS_DN - t['tds'], t['hct04'] + t['pal_tco'] + t['pal_tpd'] + t['hdr'] + t['ls245_en'], True)
    row('b_tdh', '書込みのデータの保持（Tdh 30）：E↓ → DRC の BWEN（最小 0 とみる）→ ヘッダ → 74LS245 の禁止',
        0, t['tdh_r'], True)
    row('b_rd_setup', '読出しの値のセットアップ：DOC の値（E↑＋250 とみる）、74LS374 の tSU、クロックは E↓＋74ALS00＋ヘッダ',
        HALF - t['doc_rd'], t['ls374_tsu'], True)
    row('b_rd_hold', '読出しの値の保持：DOC の Tdh 30、クロックは E↓ → 74ALS00 → ヘッダ → 74LS374 の tH',
        t['tdh_r'], t['als00'] + t['hdr'] + t['ls374_th'])
    # E の縁の受け渡し（DOC が A・AD のバスを出し始める時刻と離す時刻は資料にない）
    row('x_ad_off', 'E↓ の AD：U50（PDON＋禁止）・74LS245（BWEN＋ヘッダ＋禁止）が離すのと、DOC の番地（E↓＋30 とみる）',
        DOC_ON, t['pal_tpd'] + max(t['ls244_dis'], t['hdr'] + t['ls245_dis']), True)
    row('x_dram_off', 'E↓ の AD：P2A の読出しの DRAM が離す（CAS̄↑＋74S244＋tOFF）のと、DOC の番地（E↓＋30 とみる）',
        DOC_ON, t['cas_up'] + t['s244'] + t['toff'], True)
    row('x_ad_on', 'E↑ の AD：E Low の DRAM が離す（CAS̄↑＋74S244＋tOFF）のと、U50・74LS245 の出し始め（RAS̄↓ の後）',
        RAS_DN, t['cas_up'] + t['s244'] + t['toff'])
    row('x_a_on', 'E↑ の A：DOC の A0–A7 の保持（最大 10）と、74LS244 の出し始め（74ALS00＋許可の最小は 0 とみる）',
        0, 10, True)
    row('x_a_off', 'E↓ の A：74LS244 が離す（74ALS00＋禁止＋ヘッダ）のと、DOC の番地（E↓＋30 とみる）',
        DOC_ON, t['als00'] + t['ls244_dis'] + t['hdr'], True)
    return rows


def check_budget(t=None):
    return [f'{n}：{a - b:.1f} ns' for n, _, a, b, v in budget(t) if a - b < 0 and not v]


def print_budget():
    print(f'{"":12s} {"使える":>7s} {"要る":>7s} {"余裕":>7s}')
    for n, desc, a, b, v in budget():
        print(f'{n:12s} {a:7.1f} {b:7.1f} {a - b:7.1f}{" [V]" if v else "    "}  {desc}')


def verilog_source(pals):
    """PAL ごとの module（doc_<名前>）。HDL の模型（tests/docboard_hdl）が使う。"""
    out = [
        '// DOC 子基板の PAL の式（生成したファイル。手で直さない）。',
        '//',
        '// 元は tools/docboard/pal/docboard.pal（PALASM の式。docs/spec/docboard.md）。作り直すには、リポジトリの根で',
        f'// `{REGEN_V}` を実行する。今の式と同じかは `py -m unittest discover -s tools/docboard` で確かめる。',
        '//',
        '// 1 つの PAL を 1 つの module にし、口はピン（名前は式のまま、ピンの値）。出力は反転する（`/X := 積和` のピン X',
        '// は積和の否定）。ピン 1 のクロック（DRC は RAS：DOC の RAS̄ の反転）は、その縁（clk）と許可（ce）に直した（ce は',
        '// 1）。登録出力の電源投入時の値は INIT_<名前>（既定 1）。つなぎ方は tests/docboard_hdl/docboard.v。',
        '',
        '`timescale 1ns / 1ps',
        '`default_nettype none',
        '',
    ]
    for p in pals.values():
        out.append(palasm.verilog_module(p, prefix='doc_'))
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
    ap.add_argument('--cycles', type=int, default=600)
    ap.add_argument('--budget', action='store_true')
    ap.add_argument('--verilog', action='store_true', help='tests/docboard_hdl/docboard_pal.v を書く')
    ap.add_argument('--check', action='store_true', help='docboard_pal.v が今の式と同じか')
    a = ap.parse_args(argv)
    if a.verilog:
        VERILOG_OUT.parent.mkdir(parents=True, exist_ok=True)
        VERILOG_OUT.write_bytes(verilog_source(load()).encode('utf-8'))
        print(f'wrote {VERILOG_OUT.relative_to(ROOT).as_posix()}')
        return 0
    if a.check:
        errs = stale()
        for e in errs:
            print(e)
        return 1 if errs else 0
    if a.budget:
        print_budget()
        return 0
    pals = load()
    errors = check_drc(pals)
    print(f'DRC：{1 << (len(DRC_IN) + len(DRC_REG))} 通り、{len(errors)} errors')
    e2, b = check_cycles(pals, random.Random(a.seed), a.cycles)
    kinds = {k: b.kind.count(k) for k in KINDS}
    print(f'サイクル：{a.cycles} 周期 {kinds}、{len(e2)} errors')
    errors += e2
    e3 = check_budget()
    print(f'時間の予算：{len(budget())} 行（[V] {sum(r[4] for r in budget())}）、{len(e3)} errors')
    errors += e3
    for e in errors[:20]:
        print(' ', e)
    return 1 if errors else 0


if __name__ == '__main__':
    sys.exit(main())
