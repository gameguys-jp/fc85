"""基板の回路図を、netlist.py の結線表（emulator/target/schematic/<基板>.json）から、Konnect の道具で描く（DR-178）。

    py tools/schematic/netlist.py doc && py tools/schematic/draw.py doc
    py tools/schematic/draw.py doc --check        # 描いた回路図の結線表を書き出し、HDL の結線表と照合し、ERC をかける

描き方（1 枚のシート）：部品を番号の順に棚に並べ（ユニットごと）、全部のピンに短い線とラベルを付けて線の名前でつなぐ。
電源の線は、空いた所に電源の記号と PWR_FLAG を 1 つずつ置いて、同じ名前のラベルでつなぐ。使わないピンには
「つながない」の印。描く先の回路図が空でなければ止まる（描き直すときは KiCad で中身を消してから）。
Konnect の場所は環境変数 KONNECT（konnect.py）。
"""
import argparse
import json
import pathlib
import re
import sys

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / 'emulator' / 'target' / 'schematic'
sys.path.insert(0, str(HERE))
import kicadlib  # noqa: E402
import netlist  # noqa: E402
from konnect import Konnect, KonnectError  # noqa: E402

G = 2.54
MX = 7 * G           # ピンの左右のラベルの場所
MY = 4 * G           # 上下
PAGES = [('A2', 594, 420), ('A1', 841, 594), ('A0', 1189, 841)]
BORDER = 20 * 1.27
POWER_SYMBOL = {'+5V': 'power:+5V', 'GND': 'power:GND', '+12V': 'power:+12V', '-12V': 'power:-12V',
                '-5V': 'power:-5V', 'AGND': 'power:GNDA'}


def natural(ref):
    m = re.match(r'([A-Z#]+)(\d+)', ref)
    order = ['U', 'DL', 'J', 'JP', 'RN', 'NT', 'R', 'D', 'C']
    head = m.group(1) if m else ref
    return (order.index(head) if head in order else len(order), head, int(m.group(2)) if m else 0)


def snap(v):
    return round(v / G) * G


def layout(parts):
    """部品のユニットを棚に並べ、紙の大きさと、ユニットごとの置き場所（記号の原点）を返す。"""
    cells = []
    for ref in sorted(parts, key=natural):
        p = parts[ref]
        for u in p['units']:
            x0, y0, x1, y1 = kicadlib.bbox(p['symbol'], u)
            w = max(x1 - x0 + 2 * MX, 6 * G)
            h = y1 - y0 + 2 * MY
            cells.append((ref, u, w, h, x0, y1))
    for size, pw, ph in PAGES:
        place, x, y, rowh = [], BORDER, BORDER, 0.0
        for ref, u, w, h, x0, y1 in cells:
            if x + w > pw - BORDER:
                x, y, rowh = BORDER, y + rowh, 0.0
            place.append((ref, u, snap(x + MX - x0), snap(y + MY + y1)))
            x += w
            rowh = max(rowh, h)
        bottom = y + rowh
        if bottom + 40 < ph - BORDER:
            return size, place, bottom
    raise SystemExit('A0 に入らない（シートを分ける）')


def chunks(xs, n):
    for i in range(0, len(xs), n):
        yield xs[i:i + n]


def draw(name, k):
    data = json.loads((OUT / f'{name}.json').read_text(encoding='utf-8'))
    sch = str(ROOT / data['schematic'])
    k.load('sch_components', 'sch_wiring', 'sch_batch', 'sch_export')
    have = k.call('list_schematic_components', schematic=sch)
    comps = have.get('components', have.get('symbols', []))
    if comps:
        raise SystemExit(f'{data["schematic"]} は空でない（{len(comps)} 個）。描き直すときは中身を消してから')
    parts = data['parts']
    size, place, bottom = layout(parts)
    k.call('set_schematic_page', schematic=sch, size=size)
    print(f'紙 {size}、ユニット {len(place)}')
    comps = [{'lib_id': parts[ref]['symbol'], 'reference': ref, 'unit': u, 'value': parts[ref]['value'],
              'x': x, 'y': y, 'rotation': 0} for ref, u, x, y in place]
    for c in chunks(comps, 40):
        k.call('batch_place_components', schematic=sch, components=c)
    edits = [{'reference': ref, 'footprint': p['footprint']} for ref, p in parts.items()]
    for e in chunks(edits, 60):
        k.call('batch_edit_schematic_components', schematic=sch, edits=e)
    print(f'部品 {len(parts)} を置いた')
    nets = data['nets']
    for i, (net, pins) in enumerate(sorted(nets.items())):
        k.call('batch_connect_to_net', schematic=sch, net_name=net,
               pins=[{'reference': r, 'pin_number': p} for r, p in pins])
    print(f'線 {len(nets)} をつないだ')
    # 電源の記号と PWR_FLAG（電源の線ごとに 1 組。下の空いた所）
    # PWR_FLAG は、基板の中に電源の出力（レギュレータ）がない線だけ（ヘッダから来る電源）
    x, y = BORDER + 10 * G, snap(bottom + 8 * G)
    for n, net in enumerate([n for n in netlist.POWER if n in nets]):
        px = snap(x + n * 16 * G)
        driven = any(q.etype == 'power_out' for r, pin in nets[net]
                     for q in kicadlib.pins(parts[r]['symbol']) if q.number == pin)
        comps = [{'lib_id': POWER_SYMBOL[net], 'reference': f'#PWR{n + 1:02d}', 'unit': 1, 'value': net, 'x': px,
                  'y': y, 'rotation': 0}]
        if not driven:
            comps.append({'lib_id': 'power:PWR_FLAG', 'reference': f'#FLG{n + 1:02d}', 'unit': 1,
                          'value': 'PWR_FLAG', 'x': px + 6 * G, 'y': y, 'rotation': 0})
        k.call('batch_place_components', schematic=sch, components=comps)
        for c in comps:
            k.call('connect_to_net', schematic=sch, net=net, reference=c['reference'], pin_number='1',
                   direction='down')
    # つながないピン
    ncs = {(r, p) for r, p in data['nc']}
    refs = sorted({r for r, _ in ncs})
    flags = {}                    # 74LS00 などはド・モルガンの形の分も同じ場所で返るので、ピンごとに 1 つ
    for rs in chunks(refs, 20):
        loc = k.call('batch_get_schematic_pin_locations', schematic=sch, references=rs)
        for comp in loc.get('components', loc.get('results', [])):
            ref = comp.get('reference')
            for pin in comp.get('pins', []):
                key = (ref, str(pin.get('number', pin.get('pin_number'))))
                if key in ncs:
                    flags.setdefault(key, {'x': pin['x'], 'y': pin['y']})
    flags = list(flags.values())
    if len(flags) != len(ncs):
        print(f'  注意：つながないピン {len(ncs)} のうち、場所が分かったのは {len(flags)}')
    for f in chunks(flags, 100):
        k.call('batch_add_no_connect', schematic=sch, positions=f)
    print(f'つながない印 {len(flags)}')


def check(name, k):
    data = json.loads((OUT / f'{name}.json').read_text(encoding='utf-8'))
    sch = str(ROOT / data['schematic'])
    net = OUT / f'{name}.kicad.net'
    k.load('sch_export')
    k.call('generate_netlist', schematic=sch, output=str(net))
    n = netlist.build(name)
    errs = netlist.compare(n, net)
    for e in errs[:40]:
        print('  ', e)
    print('結線の照合：' + ('食い違い 0' if not errs else f'食い違い {len(errs)}'))
    erc = k.call('run_erc', schematic=sch, severity='warning')
    vs = erc.get('violations', [])
    kinds = {}
    for v in vs:
        kinds.setdefault(f'{v.get("severity")}:{v.get("type")}', []).append(v)
    print(f'ERC：{len(vs)} 件')
    for kk, items in sorted(kinds.items()):
        print(f'   {kk} ×{len(items)}  例：{str(items[0].get("description", items[0]))[:150]}')
    return 0 if not errs else 1


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('board')
    ap.add_argument('--check', action='store_true', help='描かずに、照合と ERC だけ')
    a = ap.parse_args(argv)
    try:
        with Konnect() as k:
            if a.check:
                return check(a.board, k)
            draw(a.board, k)
            return check(a.board, k)
    except (KonnectError, netlist.BoardError) as e:
        print(f'誤り：{e}')
        return 1


if __name__ == '__main__':
    sys.exit(main())
