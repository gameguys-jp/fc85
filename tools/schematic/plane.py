"""電源の面（内層の塗り）の電圧の落ちと電流の密度を、面を升に切った抵抗の網で解く（pcb.md §07、§03 の 7）。

    py tools/schematic/plane.py b                       # B の +5 V の面（In2）
    py tools/schematic/plane.py b --net GND             # GND の面（In1）
    py tools/schematic/plane.py b --png <図>            # 落ちと密度の図
    py tools/schematic/plane.py b --feed J5             # 入口のコネクタを選ぶ（既定は盤の 3.96 mm のコネクタ全部。B は J5・J13）

盤は hardware/pcb/<基板>/*.kicad_pcb の塗った面（filled_polygon）を読むだけ。KiCad で塗り直して保存した盤を使う。
IC の電流は power.toml の典型（--max で最大）を、その IC の電源のピンに等しく分けて流す。子基板のコネクタには、
子基板の分（power.py と同じ）をピンに分けて流す。入口のコネクタのピンを 0 V に固定し、ほかのピンの電圧の落ちを出す。
ピンは面とサーマルのスポークでつながるので、ピンのまわりの輪（すき間の外側 1 mm）の升に電流を分ける。
面の上の線（同じ線の配線）は数えない（面から切り離された島のピンは、線でつながるとして飛ばし、数を示す）。
入口のピンは、接触の抵抗（既定 5 mΩ）を通して電源ユニットの 0 V につなぐので、ピンどうしの電流は均される。
銅の厚さは 35 µm（1 oz）、抵抗率は 20 °C の 1.72e-8 Ω·m。numpy と scipy が要る（matplotlib は --png のときだけ）。
"""
import argparse
import math
import pathlib
import re
import sys

import numpy as np
import scipy.ndimage as ndi
import scipy.sparse as sp
import scipy.sparse.linalg as spla

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import power  # noqa: E402

RHO = 1.72e-8          # Ω·m（20 °C）
LAYER = {'+5V': 'In2.Cu', 'GND': 'In1.Cu'}


def parse(path, net):
    t = path.read_text(encoding='utf-8')
    layer = LAYER[net]
    # 外形
    xs, ys = [], []
    for m in re.finditer(r'\(gr_(?:line|arc)\s*\(start ([-\d.]+) ([-\d.]+)\)(?:\s*\(mid [^)]*\))?\s*\(end ([-\d.]+) ([-\d.]+)\)'
                         r'(?:(?!\(gr_).)*?\(layer "Edge.Cuts"\)', t, re.S):
        xs += [float(m.group(1)), float(m.group(3))]
        ys += [float(m.group(2)), float(m.group(4))]
    box = (min(xs), min(ys), max(xs), max(ys))
    # 面の塗り（その線の zone の filled_polygon）
    polys = []
    for z in re.finditer(r'\n\t\(zone\s*\n(.*?)\n\t\)', t, re.S):
        body = z.group(1)
        if f'(net "{net}")' not in body.split('(polygon')[0]:
            continue
        gap = float(re.search(r'\(thermal_gap ([\d.]+)\)', body).group(1))
        bridge = float(re.search(r'\(thermal_bridge_width ([\d.]+)\)', body).group(1))
        for f in re.finditer(r'\(filled_polygon\s*\(layer "([^"]+)"\)\s*\(pts(.*?)\)\s*\)', body, re.S):
            if f.group(1) == layer:
                pts = np.array([[float(a), float(b)] for a, b in re.findall(r'\(xy ([-\d.]+) ([-\d.]+)\)', f.group(2))])
                polys.append(pts)
    # ピン：その線のパッドの位置と大きさ
    pads = []
    for m in re.finditer(r'\n\t\(footprint "([^"]*)"\s*\n(.*?)\n\t\)', t, re.S):
        body = m.group(2)
        ref = re.search(r'\(property "Reference" "([^"]+)"', body).group(1)
        val = re.search(r'\(property "Value" "([^"]+)"', body).group(1)
        at = re.search(r'^\t\t\(at ([-\d.]+) ([-\d.]+)(?: ([-\d.]+))?\)', body, re.M)
        fx, fy, fr = float(at.group(1)), float(at.group(2)), math.radians(float(at.group(3) or 0))
        for p in re.finditer(r'\(pad "([^"]*)" thru_hole \w+\s*\(at ([-\d.]+) ([-\d.]+)[^)]*\)\s*\(size ([\d.]+) ([\d.]+)\)'
                             r'(?:(?!\(pad ).)*?\(net (?:\d+ )?"([^"]*)"\)', body, re.S):
            if p.group(6) != net:
                continue
            dx, dy = float(p.group(2)), float(p.group(3))
            x = fx + dx * math.cos(fr) + dy * math.sin(fr)
            y = fy - dx * math.sin(fr) + dy * math.cos(fr)
            pads.append((ref, val, p.group(1), x, y, max(float(p.group(4)), float(p.group(5))) / 2))
    return box, polys, pads, gap, bridge


def raster(box, polys, h):
    x0, y0, x1, y1 = box
    nx, ny = int(math.ceil((x1 - x0) / h)), int(math.ceil((y1 - y0) / h))
    mask = np.zeros((ny, nx), bool)
    xc = x0 + (np.arange(nx) + 0.5) * h
    for pts in polys:
        a, b = pts, np.roll(pts, -1, axis=0)
        lo, hi = max(0, int((pts[:, 1].min() - y0) / h) - 1), min(ny, int((pts[:, 1].max() - y0) / h) + 2)
        for j in range(lo, hi):
            y = y0 + (j + 0.5) * h
            c = ((a[:, 1] <= y) & (b[:, 1] > y)) | ((b[:, 1] <= y) & (a[:, 1] > y))
            if not c.any():
                continue
            xa = a[c, 0] + (y - a[c, 1]) * (b[c, 0] - a[c, 0]) / (b[c, 1] - a[c, 1])
            xa.sort()
            row = np.zeros(nx, bool)
            for k in range(0, len(xa) - 1, 2):
                row |= (xc >= xa[k]) & (xc < xa[k + 1])
            mask[j] ^= row
    return mask


def ring(mask, box, h, x, y, r_in, width=1.0):
    """ピンのまわりの輪の、銅のある升の添字。"""
    x0, y0 = box[0], box[1]
    r_out = r_in + width
    i0, i1 = int((y - r_out - y0) / h), int((y + r_out - y0) / h) + 1
    j0, j1 = int((x - r_out - x0) / h), int((x + r_out - x0) / h) + 1
    out = []
    for i in range(max(0, i0), min(mask.shape[0], i1 + 1)):
        for j in range(max(0, j0), min(mask.shape[1], j1 + 1)):
            if mask[i, j]:
                d = math.hypot(x0 + (j + 0.5) * h - x, y0 + (i + 0.5) * h - y)
                if r_in <= d <= r_out:
                    out.append((i, j))
    return out


def currents(board, use_max):
    """(番号 → 電流 A) と、子基板のコネクタ → 電流 A。"""
    table = power.load_table()
    parts = table['part']
    own, kinds, conns = power.survey(table)
    roots, parent = power.tree(conns)
    k = 1 if use_max else 0
    total = {b: own[b]['+5V'][k] for b in own}
    depth = {}
    for b in own:
        x, d = b, 0
        while x in parent:
            x, d = parent[x][0], d + 1
        depth[b] = d
    for b in sorted(own, key=lambda b: -depth[b]):
        if b in parent:
            total[parent[b][0]] += total[b]
    per = {}
    for ref, val, fp, pads in power.footprints(power.board_files()[board]):
        if val in parts and '+5V' in parts[val]:
            per[ref] = parts[val]['+5V'][k] / 1000
    for c, (p, js) in parent.items():
        if p == board:
            for j in js:
                per[j] = total[c] / 1000 / len(js)    # 下でピンの数で分け直す
    return per, parent, board


def virtual(spec, net):
    """--add の 'J13:x:y:n[:pitch[:dx,dy]]' → 仮のピン（KK 3.96 mm のパッド 3.16×4.2）。"""
    f = spec.split(':')
    ref, x, y, n = f[0], float(f[1]), float(f[2]), int(f[3])
    pitch = float(f[4]) if len(f) > 4 else 3.96
    dx, dy = (float(v) for v in f[5].split(',')) if len(f) > 5 else (1.0, 0.0)
    return [(ref, 'KK396', str(k + 1), x + dx * pitch * k, y + dy * pitch * k, 2.1) for k in range(n)]


def solve(board, net, feeds, h, use_max, rc=0.005, solid=False, add=()):
    path = power.board_files()[board]
    box, polys, pads, gap, bridge = parse(path, net)
    for spec in add:
        pads += virtual(spec, net)
    mask = raster(box, polys, h)
    per, parent, _ = currents(board, use_max)
    # 子基板のコネクタは、コネクタごとに子基板の分を電源のピンの数で比べて分ける
    child = {}
    for c, (p, js) in parent.items():
        if p == board:
            n = {j: sum(1 for q in pads if q[0] == j) for j in js}
            tot = sum(per[j] for j in js)
            for j in js:
                child[j] = tot * n[j] / max(1, sum(n.values()))
    lab, _ = ndi.label(mask)
    src, sink = [], []
    by_ref = {}
    for q in pads:
        by_ref.setdefault(q[0], []).append(q)
    for ref, qs in by_ref.items():
        if ref in feeds:
            for q in qs:
                src.append((q, ring(mask, box, h, q[3], q[4], q[5] + gap - h / 2)))
            continue
        i = child.get(ref, per.get(ref, 0.0))
        if i <= 0:
            continue
        for q in qs:
            sink.append((q, i / len(qs), ring(mask, box, h, q[3], q[4], q[5] + gap - h / 2)))
    comps = {lab[c] for _, cells in src for c in cells}
    if not comps:
        raise SystemExit(f'{board}：入口 {feeds} のピンが {net} の面につながっていない')
    keep = np.isin(lab, list(comps))
    idx = -np.ones(mask.shape, int)
    cells = np.argwhere(keep)
    idx[keep] = np.arange(len(cells))
    n = len(cells)
    npin = len(src)
    N = n + npin                       # 升と、入口のピンの節
    b = np.zeros(N)
    skipped = []
    for q, i, cs in sink:
        cs = [c for c in cs if keep[c]]
        if not cs:
            skipped.append((q[0], q[2], i))
            continue
        for c in cs:
            b[idx[c]] -= i / len(cs)
    rs = RHO / 35e-6
    g = 1.0 / rs                       # 升は正方形なので、隣との抵抗は面の抵抗率そのもの
    rows, cols, vals = [], [], []
    diag = np.zeros(N)

    def link(a, c, w):
        nonlocal diag
        diag += np.bincount(a, weights=w, minlength=N) + np.bincount(c, weights=w, minlength=N)
        rows.extend([a, c])
        cols.extend([c, a])
        vals.extend([-w, -w])

    for di, dj in ((0, 1), (1, 0)):
        a = idx[:mask.shape[0] - di, :mask.shape[1] - dj]
        c = idx[di:, dj:]
        ok = (a >= 0) & (c >= 0)
        link(a[ok], c[ok], np.full(ok.sum(), g))
    # 入口のピン：輪の升とスポーク（4 本、長さ＝すき間、幅 bridge）か、ベタ（solid）でつなぎ、接触の抵抗 rc で 0 V へ
    gs = (100.0 if solid else 4 * bridge / gap) * g
    for k, (q, cs) in enumerate(src):
        cs = [c for c in cs if keep[c]]
        a = np.array([idx[c] for c in cs])
        link(a, np.full(len(a), n + k), np.full(len(a), gs / len(a)))
        diag[n + k] += 1.0 / rc
    rows, cols, vals = np.concatenate(rows), np.concatenate(cols), np.concatenate(vals)
    A = sp.csr_matrix((vals, (rows, cols)), shape=(N, N)) + sp.diags(diag)
    x = spla.spsolve(A.tocsc(), b)
    v = x[:n]
    pin_i = -x[n:] / rc                # 入口のピンが受ける電流（A）
    V = np.full(mask.shape, np.nan)
    V[keep] = v
    # 面の電流の密度（A/mm）：隣の升との電位の差 ÷ 面の抵抗率 ÷ 升の幅
    rs = RHO / 35e-6
    gy, gx = np.gradient(np.nan_to_num(V), h)
    K = np.hypot(gx, gy) / rs
    K[~keep] = 0
    # 升の縁（銅のない升の隣）では gradient が偽になるので、両隣が銅の升だけを見る
    inner = keep & ndi.binary_erosion(keep, iterations=1)
    K[~inner] = 0
    return dict(box=box, h=h, mask=mask, keep=keep, V=V, K=K, src=src, sink=sink, skipped=skipped,
                total=-b.sum(), bridge=bridge, gap=gap, pads=pads, pin_i=pin_i, pin_v=x[n:], solid=solid, rc=rc)


def report(r, board, net, feeds, use_max):
    box, h, V, K = r['box'], r['h'], r['V'], r['K']
    worst = []
    for q, i, cs in r['sink']:
        vals = [V[c] for c in cs if r['keep'][c]]
        if vals:
            worst.append((min(vals), q[0], q[2], q[3], q[4]))
    worst.sort()
    kind = '最大' if use_max else '典型'
    print(f'{board} の {net} の面（{LAYER[net]}）、入口 {"・".join(feeds)}、電流は{kind}で計 {r["total"]:.2f} A、升 {h} mm')
    print(f'  面の銅の割合 {r["keep"].sum() / r["mask"].size * 100:.0f}%（入口とつながる分）')
    for v, ref, pin, x, y in worst[:5]:
        print(f'  落ちの大きいピン {ref}-{pin}（{x:.1f}, {y:.1f}）{-v * 1000:.1f} mV')
    # 入口から 5 mm より遠いところの密度の最大
    near = np.zeros(r['mask'].shape, bool)
    for q, cs in r['src']:
        j, i = int((q[3] - box[0]) / h), int((q[4] - box[1]) / h)
        rr = int(5 / h)
        near[max(0, i - rr):i + rr + 1, max(0, j - rr):j + rr + 1] = True
    Kf = np.where(near, 0, K)
    i, j = np.unravel_index(np.argmax(Kf), Kf.shape)
    print(f'  面の電流の密度の最大（入口から 5 mm の外）{Kf[i, j]:.2f} A/mm（{box[0] + (j + .5) * h:.1f}, {box[1] + (i + .5) * h:.1f}）、'
          f'99 パーセンタイル {np.percentile(K[K > 0], 99):.3f} A/mm')
    # 角に寄る値は升を細かくすると大きくなるので、2 mm 角でならした値も出す（幅 2 mm の線に当たる）
    w = max(1, int(round(2.0 / h)))
    cu = (K > 0).astype(float)
    num = ndi.uniform_filter(Kf, w, mode='constant')
    den = ndi.uniform_filter(cu * ~near, w, mode='constant')
    Ka = np.where(den > 0.5, num / np.maximum(den, 1e-9), 0)
    i, j = np.unravel_index(np.argmax(Ka), Ka.shape)
    print(f'  2 mm 角でならした密度の最大 {Ka[i, j]:.2f} A/mm（{box[0] + (j + .5) * h:.1f}, {box[1] + (i + .5) * h:.1f}）')
    # 入口のピンごとの電流（接触の抵抗 rc で均される）と、スポーク 1 本あたりの電流と損失
    conn = 'ベタ' if r['solid'] else f'スポーク 4 本（幅 {r["bridge"]} mm、長さ {r["gap"]} mm）'
    print(f'  入口のピン（接触の抵抗 {r["rc"] * 1000:.0f} mΩ、面へは{conn}）：')
    r_sp = RHO / 35e-6 * r['gap'] / r['bridge']
    for (q, cs), s in sorted(zip(r['src'], r['pin_i']), key=lambda z: (z[0][0][0], z[0][0][2])):
        tail = '' if r['solid'] else f'、スポーク 1 本 {s / 4:.2f} A・{(s / 4) ** 2 * r_sp * 1000:.1f} mW'
        print(f'    {q[0]}-{q[2]} {s:.2f} A、接触 {s * s * r["rc"]:.2f} W{tail}')
    if r['skipped']:
        print(f'  面とつながらないピン {len(r["skipped"])}（線でつながるとして飛ばした）：'
              + '、'.join(f'{a}-{b}' for a, b, _ in r['skipped'][:8]))


def png(r, path, title):
    import matplotlib
    matplotlib.use('Agg')
    import matplotlib.pyplot as plt
    box, V, K = r['box'], r['V'], r['K']
    ext = (box[0], box[2], box[3], box[1])
    fig, ax = plt.subplots(1, 2, figsize=(16, 6))
    im = ax[0].imshow(-V * 1000, extent=ext, cmap='viridis')
    fig.colorbar(im, ax=ax[0], label='drop (mV)')
    ax[0].set_title(title + ' drop')
    im = ax[1].imshow(np.where(r['keep'], K, np.nan), extent=ext, cmap='magma', vmax=np.percentile(K[K > 0], 99.5))
    fig.colorbar(im, ax=ax[1], label='A/mm')
    ax[1].set_title(title + ' current density')
    for a in ax:
        for q, cs in r['src']:
            a.plot(q[3], q[4], 'c+')
    fig.tight_layout()
    fig.savefig(path, dpi=110)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('board')
    ap.add_argument('--net', default='+5V', choices=sorted(LAYER))
    ap.add_argument('--feed', action='append', help='入口のコネクタ（既定は盤の 3.96 mm のコネクタ全部。power.inlets）')
    ap.add_argument('--grid', type=float, default=0.5, help='升の幅（mm）')
    ap.add_argument('--max', action='store_true', help='電流を最大で数える（既定は典型）')
    ap.add_argument('--png', help='図を書き出す')
    ap.add_argument('--rc', type=float, default=0.005, help='入口のピンの接触の抵抗（Ω。既定 5 mΩ [P]）')
    ap.add_argument('--solid', action='store_true', help='入口のピンを面にベタでつなぐ（サーマルのスポークなし）')
    ap.add_argument('--add', action='append', default=[], metavar='J:x:y:n[:pitch[:dx,dy]]',
                    help='盤にない仮の入口（KK 3.96 mm）を足して試す。--feed にもその名前を書く')
    a = ap.parse_args(argv)
    feeds = a.feed or power.inlets(power.survey(power.load_table())[2][a.board])
    r = solve(a.board, a.net, feeds, a.grid, a.max, a.rc, a.solid, a.add)
    report(r, a.board, a.net, feeds, a.max)
    if a.png:
        png(r, a.png, f'{a.board} {a.net}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
