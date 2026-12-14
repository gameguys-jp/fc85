"""盤の線を線路として、縁の反射を時間で追う（OI-126。lines.py の続き）。

    py -P tools/schematic/ringing.py                    # クロックの入力のあるネットのうち、負荷つきの片道が縁を超えるもの
    py -P tools/schematic/ringing.py --cable --all      # A と B の間のケーブルを渡るネット全部
    py -P tools/schematic/ringing.py --net 'a:C16T'     # 名前（盤:ネット）が正規表現に合うネットだけ
    py -P tools/schematic/ringing.py --rs 0,22,33       # 駆動の出口に直列の抵抗を入れたとき（Ω）

盤の線（segment）を T 字とパッドで切ってつなぎ、5 mm 以下の LC の区間に分けた網にする。コネクタは対の盤へ渡り、
A と B の間の平らなケーブルは CABLE_MM の線路を足す。線の容量は lines.py・review.py と同じ 1 pF/cm、速さは外層・
内層・ケーブルの値で、インダクタンスは速さと容量から決める（外層 約 61 Ω、内層 約 71 Ω、ケーブル 約 106 Ω）[P]。
損失は鳴りの周波数での表皮効果の抵抗の目安だけ入れる（OHM_MM）。受け手は入力の容量（io.toml）と、GND への留めの
ダイオード（−0.5 V から 5 Ω）。盤の交流の終端（抵抗の先が GND へのコンデンサ 1 個だけのもの）は、抵抗のパッドの節に
R＋C で入れる。駆動は型番ごとの出口の抵抗と縁の時間 [P]。High の側はエミッタフォロワなので電流を
吸わない（線が出口より高いと切れる）。縁は 0.3 ⇄ 3.5 V を直線で変える。開放コレクタは、立下りは 5 V から Low の側
だけで引き、立上りは駆動を切って引上げの抵抗で上げる。

受け手ごとに見るもの：
- 戻り（クロックの入力だけ）：縁が閾値のばらつきの幅（1.2〜1.6 V）のどこかを 2 度またぐと、2 度数える恐れ（深さ
  0.15 V 以上は ×、0.05 V を超えると △。直列の終端の段のついた縁もここで拾う）。幅は 1 度だが、立上りで 2.0 V を
  超えた後に 2.0 V 未満へ、立下りで 0.8 V を下回った後に 0.8 V 超へ戻るのは、雑音の余裕が減る（△）。
- 落ち着く時間：駆動の縁が 1.5 V を過ぎてから、受け手が最後に 0.8〜2.0 V を出るまで。時間の予算（loadtime.py）は
  容量の遅れの増し（review.extra_delay）しか数えないので、その差も出す。
"""
import argparse
import collections
import math
import pathlib
import re
import sys

import numpy as np

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import lines  # noqa: E402
import review  # noqa: E402

PF_MM = review.PF_PER_MM          # 盤の線の容量（pF/mm）
CABLE_PF_MM = 0.05                # 平らなケーブル（信号と GND が交互。約 100 Ω）[P]
# 線の損失（Ω/mm）：鳴りの周波数（100〜200 MHz）の表皮効果での抵抗の目安。誘電の損失は入れない（甘くしない側）[P]
OHM_MM = {PF_MM: 0.008, CABLE_PF_MM: 0.004}
DX = 5.0                          # 区間の長さの上限（mm）
DT = 0.005                        # 時間の刻み（ns）
V_LO, V_HI, V_CC = 0.3, 3.5, 5.0
T_END = 80.0                      # 1 つの縁を追う時間（ns）
# 出口の抵抗（High, Low）Ω [P]：TTL の資料の短絡電流と出力の段の形からの目安
ROUT = [(r'^74S(24[0-4]|37[34]|5[34]0)', (25, 8)), (r'^74S', (35, 12)), (r'^74F|^74AS', (30, 10)),
        (r'^74ALS', (45, 18)), (r'^74LS24[0-4]|^74LS37[34]', (40, 14)), (r'^74LS', (90, 25)),
        (r'PAL', (40, 12)), (r'^HD6|^ES5503|^TMS32010|^MSM', (150, 40))]
# 縁の時間（立上り, 立下り）ns：0.3 ⇄ 3.5 V の直線の全部（10〜90% はその 0.8 倍）[P]。資料の 15 pF の目安より速めに置く
EDGE = [(r'^74F|^74AS', (2.0, 1.8)), (r'^74S', (2.5, 2.0)), (r'^TIBPAL', (2.5, 2.0)), (r'PAL', (3.0, 2.5)),
        (r'^74ALS', (3.5, 2.5)), (r'^74LS', (5.0, 3.0)), (r'^HD6|^ES5503|^TMS32010|^MSM', (8.0, 6.0))]


def _lookup(table, value, default):
    for pat, r in table:
        if re.search(pat, value):
            return r
    return default


def rout(value):
    return _lookup(ROUT, value, (60, 20))


def edge_ns(value):
    return _lookup(EDGE, value, (4.0, 3.0))


SI = {'p': 1e-12, 'n': 1e-9, 'u': 1e-6, 'µ': 1e-6, 'm': 1e-3, 'k': 1e3, 'M': 1e6}


def si(v):
    """'100' → 100、'2.0k' → 2000、'220p' → 2.2e-10。"""
    m = re.fullmatch(r'([0-9.]+)\s*([pnuµmkM]?)', v.strip())
    return float(m.group(1)) * SI.get(m.group(2), 1.0) if m else None


def rc_terms(s, padnode):
    """盤の交流の終端（ネットの抵抗の先が、GND へのコンデンサ 1 個だけのもの）：{節: (Ω, pF)}。"""
    out = {}
    for (b, ref, pn), k in padnode.items():
        fn = s.far_end(b, ref, pn)
        if fn is None or fn not in s.data[b]['nets']:
            continue
        other = [(r2, n2) for r2, n2 in s.data[b]['nets'][fn] if r2 != ref]
        if len(other) != 1 or not s.part(b, other[0][0])['symbol'].startswith('Device:C'):
            continue
        cref, cn = other[0]
        if s.netof.get((b, cref, '2' if cn == '1' else '1')) != 'GND':
            continue
        r, c = si(s.part(b, ref)['value']), si(s.part(b, cref)['value'])
        if r and c:
            out[k] = (r, c * 1e12)
    return out


def build(L, i):
    """ネット i の網：(節の数, 枝 [(a, b, L nH, mm, R Ω)], 節の容量 pF, パッドの節 {(盤, 記号, ピン): 節})。"""
    s = L.s
    members = set(s.members(i))
    boards = {b for b, _, _ in members}
    uf = {}

    def find(x):
        while uf.setdefault(x, x) != x:
            uf[x] = uf[uf[x]]
            x = uf[x]
        return x

    def union(a, b):
        uf[find(a)] = find(b)

    edges = []                                        # (点 a, 点 b, mm, ns/m, pF/mm)
    for b in boards:
        if b not in L.boards:
            continue
        pads, segs = L.boards[b]
        nets = {pads[(ref, n)][2] for bb, ref, n in members if bb == b and (ref, n) in pads}
        for net in nets:
            sg = segs.get(net, [])
            ends = [(x, y) for x1, y1, x2, y2, _ in sg for x, y in ((x1, y1), (x2, y2))]
            pp = [(ref, n, px, py) for (ref, n), (px, py, nn) in pads.items() if nn == net]
            mids = []                                 # 線の途中に乗ったパッド（線がパッドの上を通る）
            for x1, y1, x2, y2, layer in sg:
                v = lines.V_OUT if layer in ('F.Cu', 'B.Cu') else lines.V_IN
                dx, dy = x2 - x1, y2 - y1
                l2 = dx * dx + dy * dy
                if l2 == 0:
                    union((b, lines._key(x1, y1)), (b, lines._key(x2, y2)))
                    continue
                us = {0.0: (x1, y1), 1.0: (x2, y2)}
                for px, py in ends:
                    u = ((px - x1) * dx + (py - y1) * dy) / l2
                    if 0.001 < u < 0.999 and abs((px - x1) * dy - (py - y1) * dx) / math.sqrt(l2) < 0.01:
                        us[u] = (px, py)
                for ref, n, px, py in pp:
                    u = ((px - x1) * dx + (py - y1) * dy) / l2
                    if 0.001 < u < 0.999 and abs((px - x1) * dy - (py - y1) * dx) / math.sqrt(l2) < lines.PAD_MM:
                        us[u] = (x1 + u * dx, y1 + u * dy)
                        mids.append((ref, n, us[u]))
                ks = sorted(us)
                for u0, u1 in zip(ks, ks[1:]):
                    a, c = us[u0], us[u1]
                    edges.append(((b, lines._key(*a)), (b, lines._key(*c)), (u1 - u0) * math.sqrt(l2), v, PF_MM))
            for ref, n, q in mids:
                union((b, 'pad', ref, n), (b, lines._key(*q)))
            for ref, n, px, py in pp:
                for ex, ey in ends:
                    if math.hypot(ex - px, ey - py) < lines.PAD_MM:
                        union((b, 'pad', ref, n), (b, lines._key(ex, ey)))
                uf.setdefault((b, 'pad', ref, n), (b, 'pad', ref, n))
    # コネクタを渡る：ケーブルは線路、ヘッダとソケットはじかに
    for b, ref, n in members:
        if (b, ref) in L.mate:
            b3, j3 = L.mate[(b, ref)]
            if (b3, j3, n) in members:
                if (b, ref) in lines.CABLES or (b3, j3) in lines.CABLES:
                    if b < b3 or (b == b3 and ref < j3):
                        edges.append(((b, 'pad', ref, n), (b3, 'pad', j3, n), lines.CABLE_MM, lines.V_CABLE, CABLE_PF_MM))
                else:
                    union((b, 'pad', ref, n), (b3, 'pad', j3, n))
    idx = {}

    def node(x):
        r = find(x)
        if r not in idx:
            idx[r] = len(idx)
        return idx[r]

    # 0.5 mm より短い線は節をまとめる（区間が短いと時間の刻みが細かくなりすぎる）。容量は残す
    short = [(a, c, mm, cpm) for a, c, mm, v, cpm in edges if mm < 0.5]
    for a, c, mm, cpm in short:
        union(a, c)
    cap = collections.defaultdict(float)
    for a, c, mm, cpm in short:
        cap[node(a)] += cpm * mm
    br = []
    for a, c, mm, v, cpm in edges:
        if mm < 0.5:
            continue
        na, nc = node(a), node(c)
        k = max(1, math.ceil(mm / DX))
        d = mm / k
        cs = cpm * d                                   # pF
        vel = 1.0 / (v * 1e-9)                         # m/s（v は ns/m）
        lh = 1.0 / (vel ** 2 * (cpm * 1e-12 / 1e-3)) * (d * 1e-3) * 1e9   # nH：L' = 1 / (v² C')
        prev = na
        for j in range(k):
            if j == k - 1:
                nxt = nc
            else:
                nxt = len(idx)
                idx[('mid', len(br))] = nxt
            cap[prev] += cs / 2
            cap[nxt] += cs / 2
            br.append((prev, nxt, lh, d, OHM_MM.get(cpm, 0.008) * d))
            prev = nxt
    padnode = {(b, ref, n): node((b, 'pad', ref, n)) for b, ref, n in members}
    return len(idx), br, cap, padnode


def simulate(n, br, cap, drv, recv, rs, edge='rise', ramp=2.5, oc=False, pull=None, t_end=T_END, term=None):
    """駆動 drv=(節, (High Ω, Low Ω))、受け手 recv={節: pF}、引上げ pull={節: Ω}、交流の終端 term={節: (Ω, pF)}
    （抵抗とコンデンサを直列に GND へ。コンデンサは縁の前の線の平均の電圧 約 1.9 V から始める）。
    (受け手の節の並び, 電圧の時系列, 刻み ns, 駆動が 1.5 V を過ぎる時刻 ns) を返す。"""
    C = np.full(n, 0.2)                                # pF：浮いた節が発散しないように
    for k, c in cap.items():
        C[k] += c
    for k, c in recv.items():
        C[k] += c
    a = np.array([x[0] for x in br])
    b = np.array([x[1] for x in br])
    Lh = np.array([x[2] for x in br])
    Rb = np.array([x[4] for x in br])
    # 安定の条件：区間の LC の時定数より細かく刻む
    lc = np.sqrt(Lh * np.minimum(C[a], C[b])) * math.sqrt(1e-21) * 1e9   # ns（√(nH × pF)）
    dt = min(DT, 0.4 * float(lc.min())) if len(lc) else DT
    dn, (rh, rl) = drv
    pull = pull or {}
    pk = np.array(sorted(pull), dtype=int)
    pg = np.array([1.0 / pull[k] for k in sorted(pull)])
    term = term or {}
    tk = np.array(sorted(term), dtype=int)
    tg = np.array([1.0 / term[k][0] for k in sorted(term)])
    tc = np.array([term[k][1] for k in sorted(term)])
    vt = np.full(len(tk), (V_LO + V_HI) / 2)          # 50% のクロックの平均
    # 駆動・留め・終端の RC より細かく刻む（陽に解くので、刻みが RC の 2 倍を超えると発散する）
    cl = C[np.array(sorted(set(recv) | {dn}), dtype=int)]
    dt = min(dt, 0.5 * (rl + rs) * C[dn] * 1e-3, 0.5 * 5.0 * float(cl.min()) * 1e-3)
    damp = 1.0 / (1.0 + Rb * dt / Lh)                  # L dI/dt = Va − Vb − R I（R の項は陰に解く）
    I = np.zeros(len(br))
    if oc:
        v0, v1 = (V_LO, V_LO) if edge == 'rise' else (V_CC, V_LO)
    else:
        v0, v1 = (V_LO, V_HI) if edge == 'rise' else (V_HI, V_LO)
    t15 = ramp * abs(1.5 - v0) / abs(v1 - v0) if v1 != v0 else 0.0
    V = np.full(n, v0)
    steps = int(t_end / dt)
    rn = sorted(recv)
    out = np.zeros((steps, len(rn)))
    clamp = np.array(sorted(set(recv) | {dn}), dtype=int)
    for t in range(steps):
        tn = t * dt
        vs = v0 + (v1 - v0) * min(1.0, tn / ramp)
        # 枝の電流：L dI/dt = Va − Vb − R I
        I = (I + (V[a] - V[b]) / Lh * dt) * damp       # V/nH × ns = A
        q = np.zeros(n)
        np.add.at(q, a, -I)
        np.add.at(q, b, I)
        if oc:
            # 開放コレクタ：立下りは Low の側だけ（吸うだけ）。立上りは駆動を切る
            if edge == 'fall':
                idr = (vs - V[dn]) / (rl + rs)
                q[dn] += min(0.0, idr)
        else:
            # 直列の rs と出口の抵抗。High はエミッタフォロワ（線が高いと切れる）
            high = vs > (V_LO + V_HI) / 2
            idr = (vs - V[dn]) / ((rh if high else rl) + rs)
            if high and idr < 0:
                idr = 0.0
            q[dn] += idr
        if len(pk):
            q[pk] += (V_CC - V[pk]) * pg
        if len(tk):
            it = (V[tk] - vt) * tg
            q[tk] -= it
            vt += it / (tc * 1e-12) * dt * 1e-9
        # 留めのダイオード（受け手と駆動）
        vc = V[clamp]
        q[clamp] += np.where(vc < -0.5, (-0.5 - vc) / 5.0, 0.0)
        V += q / (C * 1e-12) * dt * 1e-9
        out[t] = V[rn]
    if oc and edge == 'rise':
        t15 = 0.0
    return rn, out, dt, t15


TH_LO, TH_HI = 1.2, 1.6           # 入力の閾値のばらつきの幅（品・温度）[P]


def judge(trace, dt, edge, t15):
    """(戻り, 落ち着く時間 ns, 行き過ぎ, 二度またぎ V)。
    戻り：立上りは 2.0 V を超えた後の最低、立下りは 0.8 V を下回った後の最高。
    二度またぎ：閾値の幅（TH_LO〜TH_HI）の中のどこかの電圧を 2 度以上またぐ深さ（0 なら縁は幅の中で単調）。
    落ち着く時間：駆動が 1.5 V を過ぎてから受け手が最後に 0.8〜2.0 V を出るまで（終わりまでに出なければ None）。"""
    if edge == 'rise':
        hit = np.nonzero(trace >= 2.0)[0]
        back = float(trace[hit[0]:].min()) if len(hit) else None
        over = float(trace.max())
        bad = np.nonzero(trace < 2.0)[0]
        done = trace[-1] >= 2.0
        m = np.maximum.accumulate(trace)
        twice = float((np.minimum(m, TH_HI) - np.maximum(trace, TH_LO)).max())
    else:
        hit = np.nonzero(trace <= 0.8)[0]
        back = float(trace[hit[0]:].max()) if len(hit) else None
        over = float(trace.min())
        bad = np.nonzero(trace > 0.8)[0]
        done = trace[-1] <= 0.8
        m = np.minimum.accumulate(trace)
        twice = float((np.minimum(trace, TH_HI) - np.maximum(m, TH_LO)).max())
    settle = ((bad[-1] + 1) * dt - t15 if len(bad) else 0.0) if done else None
    return back, settle, over, max(0.0, twice)


TWICE_X, TWICE_T = 0.15, 0.05    # 2 度またぐ深さ（V）：これ以上は ×、これを超えると △


def mark(back, edge, twice=0.0):
    """×：閾値の幅を TWICE_X 以上の深さで 2 度またぐ（2 度数える恐れ）。△：浅く 2 度またぐか、余裕（2.0 V・0.8 V）の
    外へ戻る。"""
    if back is None:
        return '届かない'
    if twice >= TWICE_X:
        return '×'
    if twice > TWICE_T:
        return '△'
    if edge == 'rise':
        return '△' if back < 2.0 else '○'
    return '△' if back > 0.8 else '○'


def run_net(L, i, rss, keep=False):
    """ネット i を直列の抵抗ごとに計算する。[(rs, {edge: [(judge, 名前, クロックか)]}, 波形)] と、駆動などの情報。"""
    s = L.s
    r = L.row(i)
    d = r[2]
    n, br, cap, padnode = build(L, i)
    if not br:
        return None
    ana = review.analyse(s, i)
    recv, names, clk, pull = {}, {}, set(), {}
    for b, ref, pn, q, pp in ana['pins']:
        if q.etype == 'input' and (b, ref, pn) in padnode:
            k = padnode[(b, ref, pn)]
            recv[k] = recv.get(k, 0) + pp.get('cin', 5)
            names[k] = f'{b}:{ref}.{pn}'
            if lines.CLKPIN.fullmatch(q.name or ''):
                clk.add(k)
    if not recv:
        return None
    for b, ref, rv in ana['pull_up']:
        for (bb, rr, pn), k in padnode.items():
            if (bb, rr) == (b, ref):
                pull[k] = pull.get(k, 0) and 1 / (1 / pull[k] + 1 / rv) or rv
    drvpin = next((x for x in ana['pins'] if x[:3] == d), None)
    oc = drvpin is not None and (drvpin[3].etype in ('open_collector', 'open_emitter') or drvpin[4].get('oc'))
    value = s.part(d[0], d[1])['value']
    er, ef = edge_ns(value)
    ctot = sum(cap.values()) + sum(recv.values())
    up = sum(1 / v for v in pull.values())
    t_end = T_END if not (oc and up) else max(T_END, 3.0 * ctot / up * 1e-3)
    pp = drvpin[4] if drvpin else {}
    extra = review.extra_delay(pp, ctot - pp.get('cin', 0)) if pp else None
    term = rc_terms(s, padnode)
    res = []
    for rs in rss:
        per, waves = {}, {}
        for e, ramp in (('rise', er), ('fall', ef)):
            rn, out, dt, t15 = simulate(n, br, cap, (padnode[d], rout(value)), recv, rs, edge=e, ramp=ramp,
                                        oc=oc, pull=pull, t_end=t_end, term=term)
            per[e] = [(judge(out[:, j], dt, e, t15), names[k], k in clk) for j, k in enumerate(rn)]
            if keep:
                waves[e] = (dt, out, [names[k] for k in rn])
        res.append((rs, per, waves))
    return res, dict(driver=d, value=value, oc=oc, extra=extra, ctot=ctot, loaded=r[8], nclk=len(clk), edge=(er, ef))


def _badness(x, e):
    back, _, _, twice = x[0]
    if back is None:
        return (2, 0)
    return (1 if twice > TWICE_T else 0, twice if twice > TWICE_T else (-back if e == 'rise' else back))


def fmt_back(per, e):
    xs = [x for x in per[e] if x[2]]
    if not xs:
        return '     —      '
    w = max(xs, key=lambda x: _badness(x, e))[0]
    m = mark(w[0], e, w[3])
    if w[3] > TWICE_T:
        return f'{m} 二度{w[3]:4.2f} V'
    return f'{m} {"—" if w[0] is None else f"{w[0]:4.2f}"} V   '


def worst_settle(per):
    vals = [x[0][1] for e in per.values() for x in e]
    return None if any(v is None for v in vals) else max(vals)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--net', metavar='正規表現')
    ap.add_argument('--rs', default='0', help='駆動の出口の直列の抵抗（Ω。カンマで並べると比べる）')
    ap.add_argument('--min', type=float, default=lines.EDGE_NS, help='負荷つきの片道がこれを超えるものだけ（ns）')
    ap.add_argument('--all', action='store_true', help='クロックの入力のないネットも')
    ap.add_argument('--cable', action='store_true', help='A と B の間のケーブルを渡るネットだけ（片道の長さは問わない）')
    ap.add_argument('--detail', action='store_true', help='受け手ごとに出す')
    ap.add_argument('--png', help='戻りの悪い受け手の波形を図にする（--net で 1 本に絞って使う）')
    a = ap.parse_args(argv)
    figs = []
    L = lines.Lines()
    s = L.s
    pat = re.compile(a.net) if a.net else None
    rss = [float(x) for x in a.rs.split(',')]
    print(f'区間 {DX} mm 以下、ケーブル {lines.CABLE_MM} mm。戻りはクロックの入力のうち最も悪いもの、落ち着く時間は'
          f'受け手のうち最も遅いもの（立上りと立下り）。予算は時間の予算が数える容量の遅れの増し [P]')
    print('  直列Ω  縁 ns     立上りの戻り  立下りの戻り  落ち着く  予算   行き過ぎ（上 / 下）   ネット（駆動）')
    for i, grp in enumerate(s.nets):
        if s.is_power(i) or any(n == 'GND' for _, n in grp):
            continue
        if pat and not any(pat.fullmatch(f'{b}:{n}') for b, n in grp):
            continue
        if a.cable and not any((b, ref) in lines.CABLES or L.mate.get((b, ref)) in lines.CABLES
                               for b, ref, _ in s.members(i)):
            continue
        r = L.row(i)
        if r is None or (not a.all and r[5] == 0) or (not pat and not a.cable and r[8] <= a.min):
            continue
        got = run_net(L, i, rss, keep=bool(a.png))
        if got is None:
            continue
        res, info = got
        d, value = info['driver'], info['value']
        lab = s.label(i)[:40]
        for rs, per, waves in res:
            st = worst_settle(per)
            ov = max(x[0][2] for x in per['rise'])
            un = min(x[0][2] for x in per['fall'])
            ex = info['extra']
            print(f'  {rs:4.0f}   {info["edge"][0]:3.1f}/{info["edge"][1]:3.1f}{"oc" if info["oc"] else "  "}'
                  f'  {fmt_back(per, "rise")}   {fmt_back(per, "fall")}   '
                  f'{"終わらず" if st is None else f"{st:5.1f}"}  {"  —" if ex is None else f"{ex:4.1f}"}'
                  f'   {ov:4.1f} / {un:5.1f} V   {lab}（{d[0]}:{d[1]} {value}）')
            if a.detail:
                for (jr, nm, ck), (jf, _, _) in zip(sorted(per['rise'], key=lambda x: x[1]),
                                                    sorted(per['fall'], key=lambda x: x[1])):
                    f2 = lambda v: '—' if v is None else f'{v:.2f}'  # noqa: E731
                    print(f'           {nm:18s}{"＊" if ck else "  "} 立上り {mark(jr[0], "rise", jr[3])} 戻り {f2(jr[0])} V・'
                          f'二度 {f2(jr[3])} V・落ち着く {f2(jr[1])} ns  立下り {mark(jf[0], "fall", jf[3])} 戻り {f2(jf[0])} V・'
                          f'二度 {f2(jf[3])} V・落ち着く {f2(jf[1])} ns')
            if a.png:
                figs.append((rs, per, waves))
    if a.png and figs:
        import matplotlib
        matplotlib.use('Agg')
        import matplotlib.pyplot as plt
        fig, ax = plt.subplots(len(figs), 2, figsize=(12, 3 * len(figs)), squeeze=False)
        for row, (rs, per, waves) in enumerate(figs):
            for col, e in enumerate(('rise', 'fall')):
                dt, out, nm = waves[e]
                x = ax[row][col]
                t = np.arange(out.shape[0]) * dt
                for j in sorted(range(len(nm)), key=lambda j: _badness(per[e][j], e), reverse=True)[:4]:
                    x.plot(t, out[:, j], lw=1, label=nm[j])
                for y in (0.8, 1.4, 2.0):
                    x.axhline(y, color='gray', lw=0.5, ls='--')
                x.set_title(f'Rs {rs:.0f} ohm  {e}', fontsize=9)
                x.set_xlim(0, t[-1] / 2)
                x.legend(fontsize=7)
        fig.tight_layout()
        fig.savefig(a.png, dpi=90)
    return 0


if __name__ == '__main__':
    sys.exit(main())
