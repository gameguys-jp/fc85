"""基板の部品を、配置の定義（boards/<基板>_place.py）のとおりに、Konnect の道具で PCB に置く（pcb.md §05 の 7）。

    py tools/schematic/place.py doc            # 定義を確かめるだけ（コートヤードの重なり、外形からのはみ出し、面積）
    py tools/schematic/place.py doc --apply    # KiCad で開いている PCB に置く（取付け穴がなければ足す）

KiCad を API を有効にして起動し、その基板を PCB エディタで開いておく（置くのは KiCad の中で、保存は別）。
配置の定義は、盤の左上を原点とする局所の座標（mm）で、部品ごとに pad 1 の位置と回転（反時計回りの度）を書く。
コートヤードは、Konnect が返すフットプリントのファイルを読んで求める（読むだけ）。Konnect の場所は環境変数 KONNECT。
"""
import argparse
import importlib.util
import math
import pathlib
import re
import sys
import tomllib

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
from konnect import Konnect  # noqa: E402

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


def turn(x, y, r):
    """KiCad の回転（画面で反時計回り、y は下向き）。"""
    return {0: (x, y), 90: (y, -x), 180: (-x, -y), 270: (-y, x)}[round(r) % 360]


def box(cy, x, y, r):
    cs = [turn(a, b, r) for a in (cy[0], cy[2]) for b in (cy[1], cy[3])]
    return (x + min(c[0] for c in cs), y + min(c[1] for c in cs), x + max(c[0] for c in cs), y + max(c[1] for c in cs))


def load_layout(name):
    path = HERE / 'boards' / f'{name}_place.py'
    spec = importlib.util.spec_from_file_location(f'{name}_place', path)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('board')
    ap.add_argument('--apply', action='store_true')
    a = ap.parse_args(argv)
    data = tomllib.loads((HERE / 'boards' / f'{a.board}.toml').read_text(encoding='utf-8'))
    pcb = str((ROOT / data['schematic']).with_suffix('.kicad_pcb'))
    L = load_layout(a.board)
    P = L.layout()
    W, H, OX, OY = L.W, L.H, L.OX, L.OY
    holes = getattr(L, 'HOLES', {})
    with Konnect() as k:
        k.load('pcb_components', 'pcb_board', 'library')
        comps = {c['reference']: c for c in k.call('get_component_list', board=pcb)['components']}
        fpid = {r: c.get('footprint') or c.get('footprint_id') or c.get('lib_id') for r, c in comps.items()}
        cache = {}

        def cy(f):
            if f not in cache:
                cache[f] = courtyard(k.call('get_footprint_info', footprint_path=f)['path'])
            return cache[f]

        missing = sorted(set(fpid) - set(P) - set(holes))
        extra = sorted(set(P) - set(fpid))
        if missing or extra:
            print('定義にない部品', missing, '基板にない部品', extra)
            return 1
        boxes = {r: box(cy(fpid[r]), x, y, rr) for r, (x, y, rr) in P.items()}
        hole_fp = 'MountingHole:MountingHole_3.2mm_M3'
        for r, (x, y) in holes.items():
            boxes[r] = box(cy(hole_fp), x, y, 0)
        bad = 0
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
        if bad or not a.apply:
            return 1 if bad else 0
        pls = [{'reference': r, 'x': round(OX + x, 4), 'y': round(OY + y, 4), 'rotation': rr} for r, (x, y, rr) in P.items()]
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
