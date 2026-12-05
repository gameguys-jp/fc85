"""主基板（A・B）の、パッドを 1.5 mm にした足を本機のライブラリ（hardware/lib/fc85.pretty）に作る（DR-190。LOG-53）。

  py tools/schematic/narrow_fp.py [--dry]

KiCad の標準の足（DIP と 2.54 mm の 2 列のヘッダ）を読み、パッドの径だけを 1.5 mm にして、Konnect の create_footprint で
<名前>_Pad1.5mm を書く。穴、パッドの位置と形（1 番の角丸）、本体の大きさ、3D の形は元のまま。
DIP の 1.6 mm（ヘッダは 1.7 mm）のパッドでは、2.54 mm のピンの間に 0.2 mm の線が 1 本しか通らない（隙間 0.94 mm。
2 本には線 0.4 と間隔 0.6 で 1.0 mm が要る）。1.5 mm なら隙間 1.04 mm で 2 本通る。穴 0.8 mm（ヘッダは 1.0 mm）との
間の銅の輪は 0.35 mm（0.25 mm）。
"""
import argparse
import sys

from kicadlib import find, sexpr, std_dir
from konnect import Konnect

HERE = __import__('pathlib').Path(__file__).resolve().parent
OUT = HERE.parents[1] / 'hardware' / 'lib' / 'fc85.pretty'
PAD = 1.5
SUFFIX = '_Pad1.5mm'

NAMES = [f'Package_DIP:DIP-{n}_W7.62mm' for n in (6, 8, 14, 16, 18, 20, 24)] + [
    'Package_DIP:DIP-28_W15.24mm', 'Package_DIP:DIP-28_W15.24mm_Socket', 'Package_DIP:DIP-64_W22.86mm',
    'Connector_IDC:IDC-Header_2x25_P2.54mm_Vertical'] + [
    f'Connector_PinHeader_2.54mm:PinHeader_2x{n}_P2.54mm_Vertical' for n in (10, 25, 30, 40)]


def narrow(fp):
    return 'fc85:' + fp.split(':', 1)[1] + SUFFIX


def bbox(items):
    xs, ys = [], []
    for it in items:
        for head in ('start', 'end', 'mid', 'center'):
            for v in find(it, head):
                xs.append(float(v[1]))
                ys.append(float(v[2]))
    return (min(xs), min(ys), max(xs), max(ys)) if xs else None


def read(fp):
    lib, name = fp.split(':', 1)
    path = std_dir().parent / 'footprints' / f'{lib}.pretty' / f'{name}.kicad_mod'
    tree = sexpr(path.read_text(encoding='utf-8'))[0]
    pads = []
    for p in find(tree, 'pad'):
        at, size = find(p, 'at')[0], find(p, 'size')[0]
        d = {'number': p[1], 'type': p[2], 'shape': p[3], 'x': float(at[1]), 'y': float(at[2]),
             'width': min(float(size[1]), PAD), 'height': min(float(size[2]), PAD)}
        if find(p, 'drill'):
            d['drill'] = float(find(p, 'drill')[0][1])
        if find(p, 'roundrect_rratio'):
            d['roundrect_rratio'] = float(find(p, 'roundrect_rratio')[0][1])
        pads.append(d)
    graphics = [g for head in ('fp_line', 'fp_rect', 'fp_arc', 'fp_circle') for g in find(tree, head)]
    layer = lambda g: find(g, 'layer')[0][1]
    fab = bbox([g for g in graphics if layer(g) == 'F.Fab'])
    court = bbox([g for g in graphics if layer(g) == 'F.CrtYd'])
    model = find(tree, 'model')
    descr = find(tree, 'descr')
    return {'pads': pads, 'fab': fab, 'court': court, 'model': model[0][1] if model else None,
            'descr': descr[0][1] if descr else '', 'graphics': {l: [shape(g) for g in graphics if layer(g) == l]
                                                                for l in LAYERS}}


LAYERS = ('F.CrtYd', 'F.SilkS', 'F.Fab')     # 元の足の図形を、この層ごとにそのまま写す（create_footprint の図形は使わない）


def shape(g):
    """標準の足の図形を、Konnect の set_footprint_graphics の形にする。"""
    pt = lambda head: {'x': float(find(g, head)[0][1]), 'y': float(find(g, head)[0][2])}
    st = find(g, 'stroke')
    w = float(find(st[0], 'width')[0][1]) if st else float(find(g, 'width')[0][1])
    kind = g[0]
    if kind == 'fp_line':
        return {'type': 'line', 'start': pt('start'), 'end': pt('end'), 'stroke_width_mm': w}
    if kind == 'fp_arc':
        return {'type': 'arc', 'start': pt('start'), 'mid': pt('mid'), 'end': pt('end'), 'stroke_width_mm': w}
    fill = find(g, 'fill')
    fill = 'solid' if fill and fill[0][1] in ('solid', 'yes') else 'none'
    if kind == 'fp_rect':
        return {'type': 'rect', 'start': pt('start'), 'end': pt('end'), 'stroke_width_mm': w, 'fill': fill}
    c, e = pt('center'), pt('end')
    return {'type': 'circle', 'center': c, 'radius_mm': round(((c['x'] - e['x']) ** 2 + (c['y'] - e['y']) ** 2) ** 0.5, 4),
            'stroke_width_mm': w, 'fill': fill}


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument('--dry', action='store_true')
    a = ap.parse_args(argv)
    OUT.mkdir(parents=True, exist_ok=True)
    with Konnect() as k:
        k.load('library')
        for fp in NAMES:
            s = read(fp)
            name = fp.split(':', 1)[1] + SUFFIX
            args = {'output': str(OUT / f'{name}.kicad_mod'), 'name': name, 'pads': s['pads'],
                    'package_type': 'through_hole', 'courtyard_clearance': 0.25,
                    'description': f'{s["descr"]}。パッドを {PAD} mm にした（ピンの間に 0.2 mm の線を 2 本。fc85 DR-190）'}
            if s['fab']:
                args['body_width'] = round(s['fab'][2] - s['fab'][0], 3)
                args['body_height'] = round(s['fab'][3] - s['fab'][1], 3)
            if s['model']:
                args['model'] = {'path': s['model']}
            if a.dry:
                print(name, len(s['pads']), 'pads', 'body', args.get('body_width'), args.get('body_height'), 'court', s['court'])
                continue
            k.call('create_footprint', **args)
            for layer, gs in s['graphics'].items():
                if gs:
                    k.call('set_footprint_graphics', footprint_path=args['output'], selector={'layer': layer},
                           mode='replace', graphics=gs)
            got = k.call('get_footprint_info', footprint_path=args['output'], include_graphics=True)
            cy = bbox_info(got)
            print(f'{name}: パッド {got.get("pad_count")}、コートヤード {cy}（元 {tuple(round(v, 2) for v in s["court"])}）')
    return 0


def bbox_info(info):
    xs, ys = [], []
    for g in info.get('graphics', []):
        if g.get('layer') == 'F.CrtYd':
            for head in ('start', 'end'):
                if head in g:
                    xs.append(g[head]['x'])
                    ys.append(g[head]['y'])
    return (round(min(xs), 2), round(min(ys), 2), round(max(xs), 2), round(max(ys), 2)) if xs else None


if __name__ == '__main__':
    sys.exit(main())
