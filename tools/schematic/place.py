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


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('board')
    ap.add_argument('--apply', action='store_true')
    ap.add_argument('--png', help='コートヤードの箱の図を書き出す（確かめる用）')
    ap.add_argument('--long', type=int, default=0, help='最短の木の長いネットを n 本示す')
    a = ap.parse_args(argv)
    data = tomllib.loads((HERE / 'boards' / f'{a.board}.toml').read_text(encoding='utf-8'))
    pcb = str((ROOT / data['schematic']).with_suffix('.kicad_pcb'))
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

        # 定義が court を受けるなら、部品のコートヤード（足の原点から、回転 0）を渡す（placegrid.Packer が使う）
        if 'court' in inspect.signature(L.layout).parameters:
            P = L.layout(court=lambda ref: cy(fpid[ref]))
        else:
            P = L.layout()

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
        if a.png:
            draw(a.png, W, H, boxes, holes, getattr(L, 'REGIONS', {}))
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
