"""Freerouting の結果（SES）に残った未配線を、DSN と突き合わせて割り出す（pcb.md §05 の 7）。

    py tools/schematic/unrouted.py <DSN> <SES> [--png 図.png] [--csv 表.csv] [--top N]

盤に描く前に、残りがどのネットのどのピンの間か、盤のどこを通るはずだったかを見る。
ネットごとに、ピン・線・ビアのつながりを数え、つながらない群どうしを最短の組で結んで 1 本と数える
（Freerouting の「unrouted」とほぼ同じ数になる）。面（plane）のネットは数えない。
座標は KiCad の mm（y は下向き）。--png は部品の箱と未配線の線の図（上面は青、下面は緑）。
"""
import argparse
import math
from collections import defaultdict


def sexp(text):
    out = []
    stack = [out]
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c == '(':
            new = []
            stack[-1].append(new)
            stack.append(new)
            i += 1
        elif c == ')':
            stack.pop()
            i += 1
        elif c in ' \t\r\n':
            i += 1
        elif c == '"':
            j = text.index('"', i + 1)
            stack[-1].append(text[i + 1:j])
            i = j + 1
        else:
            j = i
            while j < n and text[j] not in ' \t\r\n()':
                j += 1
            stack[-1].append(text[i:j])
            i = j
    return out[0]


def kids(node, key):
    return [c for c in node if isinstance(c, list) and c and c[0] == key]


def kid(node, key):
    k = kids(node, key)
    return k[0] if k else None


def read_dsn(path):
    """部品・ピンの位置（DSN の um、y は上向き）・ネット・面のネットを返す。"""
    d = sexp(open(path, encoding='utf-8', errors='replace').read())
    planes = {p[1] for p in kids(kid(d, 'structure'), 'plane')}
    lib = kid(d, 'library')
    pads = {}       # パッドの形 → (半径, 層の集合)
    for ps in kids(lib, 'padstack'):
        layers, r = set(), 0.0
        for sh in kids(ps, 'shape'):
            g = sh[1]
            layers.add(g[1])
            if g[0] == 'circle':
                r = max(r, float(g[2]) / 2)
            elif g[0] == 'rect':
                x1, y1, x2, y2 = map(float, g[2:6])
                r = max(r, min(abs(x2 - x1), abs(y2 - y1)) / 2)
            elif g[0] in ('path', 'polygon'):
                xs, ys = list(map(float, g[3::2])), list(map(float, g[4::2]))
                r = max(r, (min(max(xs) - min(xs), max(ys) - min(ys)) + float(g[2])) / 2)
        pads[ps[1]] = (r, layers)
    images = {}
    for im in kids(lib, 'image'):
        pins = {}
        for p in kids(im, 'pin'):
            rest = [x for x in p[1:] if not isinstance(x, list)]
            pins[rest[1]] = (rest[0], float(rest[2]), float(rest[3]))
        images[im[1]] = pins
    pinpos, comp = {}, {}
    flip = {'F.Cu': 'B.Cu', 'B.Cu': 'F.Cu'}
    for c in kids(kid(d, 'placement'), 'component'):
        for pl in kids(c, 'place'):
            ref, x, y, side, rot = pl[1], float(pl[2]), float(pl[3]), pl[4], float(pl[5])
            comp[ref] = (x, y, side, rot, c[1])
            t = math.radians(rot)
            for name, (ps, px, py) in images[c[1]].items():
                if side == 'back':
                    px = -px
                qx = px * math.cos(t) - py * math.sin(t)
                qy = px * math.sin(t) + py * math.cos(t)
                r, layers = pads[ps]
                if side == 'back':
                    layers = {flip.get(l, l) for l in layers}
                pinpos[f'{ref}-{name}'] = (x + qx, y + qy, r, layers)
    nets = {}
    for n in kids(kid(d, 'network'), 'net'):
        pins = kid(n, 'pins')
        nets[n[1]] = pins[1:] if pins else []
    return pads, images, comp, pinpos, nets, planes


def read_ses(path, pads):
    """ネットごとの線（層, 半幅, 点の列）とビア（x, y, 半径）。単位は DSN と同じ um にそろえる。"""
    s = sexp(open(path, encoding='utf-8', errors='replace').read())
    res = kid(s, 'routes')
    resol = kid(res, 'resolution')
    scale = float(resol[2]) if resol else 1.0
    wires, vias = defaultdict(list), defaultdict(list)
    for n in kids(kid(res, 'network_out'), 'net'):
        for w in kids(n, 'wire'):
            p = kid(w, 'path')
            v = list(map(float, p[3:]))
            pts = [(v[i] / scale, v[i + 1] / scale) for i in range(0, len(v), 2)]
            wires[n[1]].append((p[1], float(p[2]) / scale / 2, pts))
        for v in kids(n, 'via'):
            vias[n[1]].append((float(v[2]) / scale, float(v[3]) / scale, pads.get(v[1], (500.0, set()))[0]))
    return wires, vias


def segdist(p, a, b):
    dx, dy = b[0] - a[0], b[1] - a[1]
    L = dx * dx + dy * dy
    t = 0.0 if L == 0 else max(0.0, min(1.0, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / L))
    return math.hypot(p[0] - a[0] - t * dx, p[1] - a[1] - t * dy)


def unrouted(pinpos, nets, planes, wires, vias):
    """未配線の組 (ネット, ピン, ピン, 長さ mm) の一覧。"""
    out = []
    for net, pins in nets.items():
        if net in planes or len(pins) < 2:
            continue
        pins = [p for p in pins if p in pinpos]
        W, V = wires[net], vias[net]
        items = [('pin', p) for p in pins] + [('wire', i) for i in range(len(W))] + [('via', i) for i in range(len(V))]
        idx = {it: k for k, it in enumerate(items)}
        par = list(range(len(items)))

        def find(x):
            while par[x] != x:
                par[x] = par[par[x]]
                x = par[x]
            return x

        def join(x, y):
            par[find(x)] = find(y)

        for i, (lay, hw, pts) in enumerate(W):
            wi = idx[('wire', i)]
            segs = list(zip(pts, pts[1:]))
            for p in pins:
                x, y, r, layers = pinpos[p]
                if lay in layers and any(segdist((x, y), a, b) <= r + 1 for a, b in segs):
                    join(wi, idx[('pin', p)])
            for j, (vx, vy, vr) in enumerate(V):
                if any(segdist((vx, vy), a, b) <= vr + 1 for a, b in segs):
                    join(wi, idx[('via', j)])
            for e in (pts[0], pts[-1]):
                for j, (lay2, hw2, pts2) in enumerate(W):
                    if j != i and lay2 == lay and any(segdist(e, a, b) <= hw + hw2 for a, b in zip(pts2, pts2[1:])):
                        join(wi, idx[('wire', j)])
        groups = defaultdict(list)
        for p in pins:
            groups[find(idx[('pin', p)])].append(p)
        gl = list(groups.values())
        done, rest = [gl[0]], gl[1:]
        while rest:
            best = None
            for gi, g in enumerate(rest):
                for p in g:
                    for h in done:
                        for q in h:
                            dd = math.hypot(pinpos[p][0] - pinpos[q][0], pinpos[p][1] - pinpos[q][1])
                            if best is None or dd < best[0]:
                                best = (dd, gi, p, q)
            dd, gi, p, q = best
            out.append((net, q, p, dd / 1000))
            done.append(rest.pop(gi))
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('dsn')
    ap.add_argument('ses')
    ap.add_argument('--png')
    ap.add_argument('--csv')
    ap.add_argument('--top', type=int, default=40, help='長い順に示す本数')
    a = ap.parse_args()
    pads, images, comp, pinpos, nets, planes = read_dsn(a.dsn)
    wires, vias = read_ses(a.ses, pads)
    out = unrouted(pinpos, nets, planes, wires, vias)

    def mm(p):
        return pinpos[p][0] / 1000, -pinpos[p][1] / 1000

    rows = [(net, p, q, *mm(p), *mm(q), L) for net, p, q, L in sorted(out, key=lambda o: -o[3])]
    print(f'未配線 {len(rows)} 本（ネット {len({r[0] for r in rows})}）')
    for r in rows[:a.top]:
        print(f'{r[0]:<24} {r[1]:>9} ({r[3]:6.1f},{r[4]:6.1f}) - {r[2]:>9} ({r[5]:6.1f},{r[6]:6.1f})  {r[7]:5.1f} mm')
    if a.csv:
        with open(a.csv, 'w', encoding='utf-8') as fo:
            fo.write('net,a,b,x1,y1,x2,y2,len\n')
            for r in rows:
                fo.write(','.join(map(str, r)) + '\n')
    if a.png:
        import matplotlib
        matplotlib.use('Agg')
        import matplotlib.pyplot as plt
        fig, ax = plt.subplots(figsize=(16, 11))
        for ref, (x, y, side, rot, im) in comp.items():
            ps = [pinpos[f'{ref}-{n}'] for n in images[im]]
            if not ps:
                continue
            xs = [p[0] / 1000 for p in ps]
            ys = [-p[1] / 1000 for p in ps]
            ax.add_patch(plt.Rectangle((min(xs) - 0.8, min(ys) - 0.8), max(xs) - min(xs) + 1.6, max(ys) - min(ys) + 1.6,
                                       fill=False, lw=0.5, color='tab:blue' if side == 'front' else 'tab:green'))
            if len(ps) >= 6:
                ax.text((min(xs) + max(xs)) / 2, (min(ys) + max(ys)) / 2, ref, fontsize=5, ha='center', va='center',
                        color='gray')
        for r in rows:
            ax.plot([r[3], r[5]], [r[4], r[6]], color='red', lw=0.8)
        ax.set_aspect('equal')
        ax.invert_yaxis()
        ax.set_title(f'unrouted {len(rows)}')
        fig.savefig(a.png, dpi=130, bbox_inches='tight')
        print('図', a.png)


if __name__ == '__main__':
    main()
