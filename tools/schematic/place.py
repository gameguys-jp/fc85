"""基板の部品を、配置の定義（boards/<基板>_place.py）のとおりに、Konnect の道具で PCB に置く（pcb.md §05 の 7）。

    py tools/schematic/place.py doc            # 定義を確かめるだけ（コートヤードの重なり、外形からのはみ出し、面積）
    py tools/schematic/place.py doc --apply    # KiCad で開いている PCB に置く（取付け穴がなければ足す）

KiCad を API を有効にして起動し、その基板を PCB エディタで開いておく（置くのは KiCad の中で、保存は別）。
配置の定義は、盤の左上を原点とする局所の座標（mm）で、部品ごとに pad 1 の位置と回転（反時計回りの度）を書く。
コートヤードは、Konnect が返すフットプリントのファイルを読んで求める（読むだけ）。Konnect の場所は環境変数 KONNECT。
"""
import argparse
import inspect
import json
import math
import os
import pathlib
import re
import sys
import tomllib

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
from konnect import Konnect, KonnectError  # noqa: E402
from placegrid import box, layout_of, turn  # noqa: E402

MARGIN = 0.5      # 外形からコートヤードまで


def sexp(text):
    toks = re.findall(r'\(|\)|"(?:[^"\\]|\\.)*"|[^\s()]+', text)
    st = [[]]
    for t in toks:
        if t == '(':
            st.append([])
        elif t == ')':
            x = st.pop()
            st[-1].append(x)
        else:
            st[-1].append(t.strip('"'))
    return st[0][0]


def courtyard(path):
    """フットプリントの F.CrtYd の外接の箱（足の原点から）。コートヤードがない足はパッドの外形で代える。"""
    tree = sexp(pathlib.Path(path).read_text(encoding='utf-8'))
    pts = []
    for it in tree:
        if not isinstance(it, list) or not it or it[0] not in ('fp_line', 'fp_rect', 'fp_circle', 'fp_poly', 'fp_arc'):
            continue
        d = {x[0]: x[1:] for x in it if isinstance(x, list) and x}
        if d.get('layer', [None])[0] != 'F.CrtYd':
            continue
        if it[0] == 'fp_circle':
            cx, cy = map(float, d['center'][:2])
            r = math.hypot(float(d['end'][0]) - cx, float(d['end'][1]) - cy)
            pts += [(cx - r, cy - r), (cx + r, cy + r)]
        elif it[0] == 'fp_poly':
            pts += [(float(p[1]), float(p[2])) for p in d['pts'] if p[0] == 'xy']
        else:
            pts += [(float(d[k][0]), float(d[k][1])) for k in ('start', 'end', 'mid') if k in d]
    if not pts:
        for it in tree:
            if isinstance(it, list) and it and it[0] == 'pad':
                d = {x[0]: x[1:] for x in it if isinstance(x, list) and x}
                px, py = map(float, d['at'][:2])
                sx, sy = map(float, d['size'][:2])
                pts += [(px - sx / 2, py - sy / 2), (px + sx / 2, py + sy / 2)]
    xs = [p[0] for p in pts]
    ys = [p[1] for p in pts]
    return min(xs), min(ys), max(xs), max(ys)


def pads(path):
    """フットプリントのパッドの番号 → 位置（足の原点から）。"""
    out = {}
    for it in sexp(pathlib.Path(path).read_text(encoding='utf-8')):
        if isinstance(it, list) and it and it[0] == 'pad' and it[1]:
            d = {x[0]: x[1:] for x in it if isinstance(x, list) and x}
            out.setdefault(it[1], (float(d['at'][0]), float(d['at'][1])))
    return out


PLANES = {'+5V', 'GND', 'AGND', '+12V', '-12V', '-5V', '+5VA'}
TRACK_PITCH = 0.4     # 線幅と間隔 0.2 mm（pcb.md §05 の 7）


def wire(P, fpid, pd, nets, layers):
    """配線の量の目安：ネットごとのパッドの最短の木（マンハッタン距離）の長さの和。
    4 層の盤は電源と GND を内側の層に任せて数えない。容量は信号の層 2 枚 × 盤の面積 ÷ 線の間隔。"""
    total, count = 0.0, 0
    per = {}
    for name, pins in nets.items():
        if layers >= 4 and name in PLANES:
            continue
        pts = []
        for ref, num in pins:
            off = pd(fpid[ref]).get(str(num)) if ref in P and ref in fpid else None
            if off is not None:
                x, y, r = P[ref]
                dx, dy = turn(off[0], off[1], r)
                pts.append((x + dx, y + dy))
        if len(pts) < 2:
            continue
        best = {i: abs(pts[i][0] - pts[0][0]) + abs(pts[i][1] - pts[0][1]) for i in range(1, len(pts))}
        s = 0.0
        while best:
            i = min(best, key=best.get)
            s += best.pop(i)
            for j in best:
                best[j] = min(best[j], abs(pts[j][0] - pts[i][0]) + abs(pts[j][1] - pts[i][1]))
        per[name] = s
        total += s
        count += 1
    return total, count, per


def crossing(P, fpid, pd, nets, W, H, layers, pad_r=0.8, step=20.0):
    """縦・横の線で盤を切り、線をまたぐ最短の木の辺（需要）と、線の上のパッドの弦を除いて通せる本数（容量、信号の層 2 枚）を比べる。
    帯（step mm）ごとに比のいちばん高い所を返す。子基板の配線が収まった盤は 25% 以下、Temporal は 38%（LOG-53）。"""
    pins = []          # (x, y)
    for ref, (x, y, r) in P.items():
        if ref in fpid:
            for off in pd(fpid[ref]).values():
                dx, dy = turn(off[0], off[1], r)
                pins.append((x + dx, y + dy))
    edges = []
    for name, ps in nets.items():
        if layers >= 4 and name in PLANES:
            continue
        pts = []
        for ref, num in ps:
            off = pd(fpid[ref]).get(str(num)) if ref in P and ref in fpid else None
            if off is not None:
                x, y, r = P[ref]
                dx, dy = turn(off[0], off[1], r)
                pts.append((x + dx, y + dy))
        if len(pts) < 2:
            continue
        inn, out = [pts[0]], pts[1:]
        while out:
            d, a, z = min(((abs(a[0] - z[0]) + abs(a[1] - z[1]), a, z) for a in inn for z in out), key=lambda v: v[0])
            edges.append((a, z))
            inn.append(z)
            out.remove(z)

    def cap(i, c, other):
        cuts = []
        for p in pins:
            d = abs(p[i] - c)
            if d < pad_r:
                h = (pad_r * pad_r - d * d) ** 0.5
                cuts.append((p[1 - i] - h, p[1 - i] + h))
        cuts.sort()
        n, pos = 0, 0.0
        for a, z in cuts + [(other, other)]:
            if a > pos:
                n += max(0, int((a - pos - 0.2) / TRACK_PITCH))
            pos = max(pos, z)
        return 2 * n

    res = {}
    for i, span, other in ((0, W, H), (1, H, W)):
        rows, lo = [], 0.0
        while lo < span:
            worst, c = None, lo + 0.25
            while c < min(lo + step, span):
                dem = sum(1 for a, z in edges if (a[i] - c) * (z[i] - c) < 0)
                r = dem / max(cap(i, c, other), 1)
                if worst is None or r > worst[0]:
                    worst = (r, c, dem)
                c += 0.5
            rows.append((lo,) + worst)
            lo += step
        res['xy'[i]] = rows
    return res


def congestion(P, fpid, pd, nets, W, H, layers, pad_r=0.8, cell=5.0, png=None):
    """混み具合の地図（RUDY）：最短の木の辺ごとに、線の長さを外接の箱に一様に配り、cell mm の升ごとに
    横・縦の需要（線の長さ）と、升を横・縦に抜けられる本数 × 升の幅（パッドの弦を除く、信号の層 2 枚）を比べる。
    線で切る比（crossing）は盤の幅で均すので、コネクタの列のような局所の壁が見えない。こちらは見える。"""
    import numpy as np
    nx, ny = int(math.ceil(W / cell)), int(math.ceil(H / cell))
    dem_h, dem_v = np.zeros((ny, nx)), np.zeros((ny, nx))
    pins = []
    skip = set(filter(None, os.environ.get('FC85_NOBLOCK', '').split(',')))     # 試し：道をふさがないとみなす部品
    for ref, (x, y, r) in P.items():
        if ref in fpid and ref not in skip:
            for off in pd(fpid[ref]).values():
                dx, dy = turn(off[0], off[1], r)
                pins.append((x + dx, y + dy))
    for name, ps in nets.items():
        if layers >= 4 and name in PLANES:
            continue
        pts = []
        for ref, num in ps:
            off = pd(fpid[ref]).get(str(num)) if ref in P and ref in fpid else None
            if off is not None:
                x, y, r = P[ref]
                dx, dy = turn(off[0], off[1], r)
                pts.append((x + dx, y + dy))
        inn, out = pts[:1], pts[1:]
        while out:
            d, a, z = min(((abs(a[0] - z[0]) + abs(a[1] - z[1]), a, z) for a in inn for z in out), key=lambda v: v[0])
            inn.append(z)
            out.remove(z)
            x0, x1 = sorted((a[0], z[0]))
            y0, y1 = sorted((a[1], z[1]))
            w, h = max(x1 - x0, 1.0), max(y1 - y0, 1.0)
            # 箱に重なる升ごとに、重なりの面積 × 密度（横の線は 1/h、縦の線は 1/w）
            cx0, cx1 = int(x0 // cell), min(nx - 1, int(min(x0 + w, W - 1e-6) // cell))
            cy0, cy1 = int(y0 // cell), min(ny - 1, int(min(y0 + h, H - 1e-6) // cell))
            xs = np.clip(np.minimum((np.arange(cx0, cx1 + 1) + 1) * cell, x0 + w) - np.maximum(np.arange(cx0, cx1 + 1) * cell, x0), 0, None)
            ys = np.clip(np.minimum((np.arange(cy0, cy1 + 1) + 1) * cell, y0 + h) - np.maximum(np.arange(cy0, cy1 + 1) * cell, y0), 0, None)
            area = np.outer(ys, xs)
            dem_h[cy0:cy1 + 1, cx0:cx1 + 1] += area / h
            dem_v[cy0:cy1 + 1, cx0:cx1 + 1] += area / w
    # 升を横に抜ける本数：升の中の縦の線のうち、いちばん少ないもの（升の高さの中で、パッドの弦を除いた隙間）
    buckets = {}
    for p in pins:
        buckets.setdefault((int(p[0] // cell), int(p[1] // cell)), []).append(p)

    def near(ix, iy):
        return [p for dx in (-1, 0, 1) for dy in (-1, 0, 1) for p in buckets.get((ix + dx, iy + dy), [])]

    def tracks(lo, hi, cuts):
        cuts.sort()
        n, pos = 0, lo
        for a, z in cuts + [(hi, hi)]:
            if a > pos:
                n += max(0, int((min(a, hi) - pos - 0.2) / TRACK_PITCH))
            pos = max(pos, z)
        return 2 * n

    ratio_h, ratio_v = np.zeros((ny, nx)), np.zeros((ny, nx))
    for iy in range(ny):
        for ix in range(nx):
            ps = near(ix, iy)
            xa, ya = ix * cell, iy * cell
            ch = min(tracks(ya, ya + cell, [(p[1] - (pad_r ** 2 - (p[0] - c) ** 2) ** 0.5, p[1] + (pad_r ** 2 - (p[0] - c) ** 2) ** 0.5)
                                             for p in ps if abs(p[0] - c) < pad_r]) for c in np.arange(xa + 0.25, xa + cell, 0.5))
            cv = min(tracks(xa, xa + cell, [(p[0] - (pad_r ** 2 - (p[1] - c) ** 2) ** 0.5, p[0] + (pad_r ** 2 - (p[1] - c) ** 2) ** 0.5)
                                             for p in ps if abs(p[1] - c) < pad_r]) for c in np.arange(ya + 0.25, ya + cell, 0.5))
            ratio_h[iy, ix] = dem_h[iy, ix] / max(ch * cell, 1e-6)
            ratio_v[iy, ix] = dem_v[iy, ix] / max(cv * cell, 1e-6)
    if png:
        import matplotlib
        matplotlib.use('Agg')
        import matplotlib.pyplot as plt
        fig, axs = plt.subplots(1, 2, figsize=(16, 16 * H / W / 2 + 0.6), dpi=90)
        for ax, m, t in ((axs[0], ratio_h, 'horizontal'), (axs[1], ratio_v, 'vertical')):
            im = ax.imshow(np.minimum(m, 1.5), extent=(0, W, H, 0), vmin=0, vmax=1.0, cmap='inferno')
            ax.set_title(f'{t} demand / capacity (max {m.max():.2f})', fontsize=9)
            ax.tick_params(labelsize=6)
        fig.colorbar(im, ax=axs, shrink=0.7)
        fig.savefig(png)
    return ratio_h, ratio_v


def load_layout(name):
    return layout_of(name)


def draw(path, W, H, boxes, holes, regions):
    """コートヤードの箱の図（matplotlib）。regions は {名前: (x0, y0, x1, y1)}（子基板の場所など）。"""
    import matplotlib
    matplotlib.use('Agg')
    import matplotlib.pyplot as plt
    from matplotlib.patches import Rectangle
    plt.rcParams['font.family'] = ['Yu Gothic', 'MS Gothic', 'Noto Sans CJK JP', 'DejaVu Sans']
    s = 10 / max(W, H)
    fig, ax = plt.subplots(figsize=(W * s * 1.6, H * s * 1.6), dpi=110)
    ax.add_patch(Rectangle((0, 0), W, H, fill=False, lw=1.2))
    for name, (x0, y0, x1, y1) in regions.items():
        ax.add_patch(Rectangle((x0, y0), x1 - x0, y1 - y0, fill=False, ls='--', lw=0.8, ec='tab:blue'))
        ax.text(x0 + 1, y0 + 3, name, fontsize=6, color='tab:blue', va='top')
    for r, b in boxes.items():
        kind = r.rstrip('0123456789')
        col = {'U': '#f4c27a', 'C': '#9fd39f', 'R': '#c9b3e6', 'J': '#8ab4f8', 'H': '#bbbbbb'}.get(kind[:1], '#dddddd')
        ax.add_patch(Rectangle((b[0], b[1]), b[2] - b[0], b[3] - b[1], fc=col, ec='k', lw=0.2))
        if kind in ('U', 'J', 'X', 'DL') or kind == 'H':
            ax.text((b[0] + b[2]) / 2, (b[1] + b[3]) / 2, r, fontsize=3.2, ha='center', va='center')
    ax.set_xlim(-2, W + 2)
    ax.set_ylim(H + 2, -2)
    ax.set_aspect('equal')
    ax.axis('off')
    fig.savefig(path, bbox_inches='tight')
    print('図', path)


def write_dsn(base, out, P, back, OX, OY):
    """DSN（route.py が盤の写しから書いたもの。配線なし）の上面の部品の位置と角度を P に置き換えて書く。
    DSN は um で y が上向き、角度は KiCad と同じ。下面に返した部品（BACK）と、P にない部品はそのまま。
    DSN の部品の位置は足の原点なので、配置の定義の位置（足の原点）をそのまま写す。"""
    text = pathlib.Path(base).read_text(encoding='utf-8')
    if '(wiring' in text and re.search(r'\(wiring\s*\(wire', text):
        raise SystemExit('BASE に配線がある（--fresh で書いた DSN を使う）')
    n = 0

    def sub(m):
        nonlocal n
        ref = m.group(1)
        if ref not in P or ref in back or m.group(4) != 'front':
            return m.group(0)
        x, y, r = P[ref]
        n += 1
        return f'(place {ref} {round((OX + x) * 1000, 3):g} {round(-(OY + y) * 1000, 3):g} front {r:g}'
    text = re.sub(r'\(place (\S+) (-?[\d.]+) (-?[\d.]+) (front|back) (-?[\d.]+)', sub, text)
    pathlib.Path(out).write_text(text, encoding='utf-8')
    print('DSN', out, '置き換えた部品', n)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('board')
    ap.add_argument('--apply', action='store_true')
    ap.add_argument('--png', help='コートヤードの箱の図を書き出す（確かめる用）')
    ap.add_argument('--long', type=int, default=0, help='最短の木の長いネットを n 本示す')
    ap.add_argument('--cut', action='store_true', help='縦・横の線をまたぐ配線の、需要と容量の比を示す（数十秒かかる）')
    ap.add_argument('--pad', type=float, default=1.6, help='--cut・--heat で数える丸いパッドの径（mm）')
    ap.add_argument('--heat', metavar='PNG', help='5 mm の升ごとの混み具合（RUDY）を数え、図を書き出す')
    ap.add_argument('--layout', metavar='PY', help='配置の定義を boards/<基板>_place.py の代わりにこのファイルから読む（案を試す）')
    ap.add_argument('--dsn', nargs=2, metavar=('BASE', 'OUT'),
                    help='盤を変えずに、route.py の DSN（BASE）の上面の部品をこの配置に置き換えて OUT に書く（Freerouting で案を試す）')
    a = ap.parse_args(argv)
    data = tomllib.loads((HERE / 'boards' / f'{a.board}.toml').read_text(encoding='utf-8'))
    pcb = str((ROOT / data['schematic']).with_suffix('.kicad_pcb'))
    if a.layout:
        import importlib.util
        spec = importlib.util.spec_from_file_location(f'{a.board}_place_trial', a.layout)
        L = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(L)
    else:
        L = load_layout(a.board)
    W, H, OX, OY = L.W, L.H, L.OX, L.OY
    holes = getattr(L, 'HOLES', {})
    with Konnect() as k:
        k.load('pcb_components', 'pcb_board', 'library')
        try:
            comps = {c['reference']: c for c in k.call('get_component_list', board=pcb)['components']}
        except KonnectError as e:     # KiCad が別の盤を開いている
            print('盤を読めない：', str(e)[:160])
            comps = {}
        fpid = {r: c.get('footprint') or c.get('footprint_id') or c.get('lib_id') for r, c in comps.items()
                if r not in holes}
        if not fpid:
            # 盤にまだ部品がない（回路図から取り込む前）：netlist.py の結線表のフットプリントで確かめる
            net = json.loads((ROOT / 'emulator' / 'target' / 'schematic' / f'{a.board}.json').read_text(encoding='utf-8'))
            fpid = {r: p['footprint'] for r, p in net['parts'].items()}
            print('盤に部品がないので、結線表のフットプリントで確かめる')
            if a.apply:
                print('置くには、先に回路図から PCB へ取り込む（update_pcb_from_schematic）')
                return 1
        cache = {}

        def fp_path(f):
            if f not in cache:
                lib, name = f.split(':', 1)
                own = ROOT / 'hardware' / 'lib' / f'{lib}.pretty' / f'{name}.kicad_mod'
                # 本機のライブラリ（プロジェクトの表にだけある）は直に読む
                cache[f] = own if own.exists() else k.call('get_footprint_info', footprint_path=f)['path']
            return cache[f]

        cyc, pdc = {}, {}

        def cy(f):
            if f not in cyc:
                cyc[f] = courtyard(fp_path(f))
            return cyc[f]

        def pd(f):
            if f not in pdc:
                pdc[f] = pads(fp_path(f))
            return pdc[f]

        # 定義が court を受けるなら、部品のコートヤード（足の原点から、回転 0）を渡す（placegrid.Packer が使う）。
        # pads（パッドの位置）と fp（フットプリントの名前）は、入れ替えの焼きなまし（placegrid.improve）が使う
        params = inspect.signature(L.layout).parameters
        kw = {}
        if 'court' in params:
            kw['court'] = lambda ref: cy(fpid[ref])
        if 'pads' in params:
            kw['pads'] = lambda ref: pd(fpid[ref])
        if 'fp' in params:
            kw['fp'] = lambda ref: fpid[ref]
        P = L.layout(**kw)

        missing = sorted(set(fpid) - set(P) - set(holes))
        extra = sorted(set(P) - set(fpid))
        bad = 0
        if missing or extra:
            print('定義にない部品', missing, '基板にない部品', extra)
            bad += len(missing) + len(extra)
        boxes = {r: box(cy(fpid[r]), x, y, rr) for r, (x, y, rr) in P.items() if r in fpid}
        hole_fp = 'MountingHole:MountingHole_3.2mm_M3'
        for r, (x, y) in holes.items():
            boxes[r] = box(cy(hole_fp), x, y, 0)
        for r, b in boxes.items():
            if b[0] < MARGIN or b[1] < MARGIN or b[2] > W - MARGIN or b[3] > H - MARGIN:
                print('外形', r, [round(v, 2) for v in b])
                bad += 1
        refs = sorted(boxes)
        for i, r1 in enumerate(refs):
            p = boxes[r1]
            for r2 in refs[i + 1:]:
                q = boxes[r2]
                if p[0] < q[2] and q[0] < p[2] and p[1] < q[3] and q[1] < p[3]:
                    print('重なり', r1, r2)
                    bad += 1
        area = sum((b[2] - b[0]) * (b[3] - b[1]) for r, b in boxes.items() if r not in holes)
        print(f'部品 {len(P)}、取付け穴 {len(holes)}、問題 {bad}。コートヤードの面積 {area / 100:.1f} cm²'
              f'（盤 {W * H / 100:.0f} cm² の {area / (W * H) * 100:.0f}%）')
        layers = getattr(L, 'LAYERS', 4)
        net = json.loads((ROOT / 'emulator' / 'target' / 'schematic' / f'{a.board}.json').read_text(encoding='utf-8'))
        length, n, per = wire(P, fpid, pd, net['nets'], layers)
        cap = 2 * W * H / TRACK_PITCH
        print(f'配線の量の目安 {length / 1000:.1f} m（ネット {n}。最短の木）、容量 {cap / 1000:.1f} m'
              f'（信号の層 2、{TRACK_PITCH} mm の間隔）、比 {length / cap * 100:.0f}%')
        if a.long:
            top = sorted(per.items(), key=lambda x: -x[1])[:a.long]
            print('長いネット', ', '.join(f'{k} {v:.0f}' for k, v in top))
        if a.heat:
            rh, rv = congestion(P, fpid, pd, net['nets'], W, H, layers, pad_r=a.pad / 2, png=a.heat)
            for name, m in (('横', rh), ('縦', rv)):
                v = sorted(m.ravel(), reverse=True)
                iy, ix = divmod(int(m.argmax()), m.shape[1])
                print(f'{name}に走る配線の混み具合（5 mm の升）：最大 {v[0]:.2f}（x {ix * 5}–{ix * 5 + 5}、y {iy * 5}–{iy * 5 + 5}）、'
                      f'上から 1% {v[len(v) // 100]:.2f}、5% {v[len(v) // 20]:.2f}、0.6 を超える升 {sum(1 for x in v if x > 0.6)}')
        if a.cut:
            res = crossing(P, fpid, pd, net['nets'], W, H, layers, pad_r=a.pad / 2)
            for axis, rows in res.items():
                worst = max(rows, key=lambda v: v[1])
                print(f'{"横" if axis == "x" else "縦"}に走る配線（{axis} = c の線をまたぐ）：いちばん混む所 {axis}={worst[2]:.1f} '
                      f'{100 * worst[1]:.1f}%（帯ごと ' + ' '.join(f'{100 * r[1]:.0f}' for r in rows) + '）')
        if a.png:
            draw(a.png, W, H, boxes, holes, getattr(L, 'REGIONS', {}))
        if a.dsn and not bad:
            write_dsn(a.dsn[0], a.dsn[1], P, getattr(L, 'BACK', {}), OX, OY)
        if bad or not a.apply:
            return 1 if bad else 0
        # 下面に返した部品（flip は閉じた盤でしかできない）は、定義の BACK の位置と角度に置く。重なりの確かめは上面の箱のまま
        back = getattr(L, 'BACK', {})
        pls = [{'reference': r, 'x': round(OX + x, 4), 'y': round(OY + y, 4), 'rotation': rr}
               for r, (x, y, rr) in ((r, back.get(r, v)) for r, v in P.items())]
        res = k.call('set_component_placements', board=pcb, placements=pls)
        print('置いた', res.get('count'))
        for r, (x, y) in holes.items():
            if r in comps:
                k.call('set_component_placements', board=pcb, placements=[{'reference': r, 'x': OX + x, 'y': OY + y, 'rotation': 0}])
            else:
                k.call('add_mounting_hole', board=pcb, x=OX + x, y=OY + y, drill_diameter=3.2, reference=r)
        print('取付け穴', ', '.join(holes))
    return 0


if __name__ == '__main__':
    sys.exit(main())
