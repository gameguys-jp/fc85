"""基板の回路図を、netlist.py の結線表（emulator/target/schematic/<基板>.json）から、Konnect の道具で描く（DR-178）。

    py tools/schematic/netlist.py doc && py tools/schematic/draw.py doc
    py tools/schematic/draw.py doc --check        # 描いた回路図の結線表を書き出し、HDL の結線表と照合し、ERC をかける
    py tools/schematic/draw.py b --add J13        # 描いた後で増えた部品だけを足し、照合する

描き方（1 枚のシート）：部品を番号の順に棚に並べ（ユニットごと）、全部のピンに短い線とラベルを付けて線の名前でつなぐ。
電源の線は、空いた所に電源の記号と PWR_FLAG を 1 つずつ置いて、同じ名前のラベルでつなぐ。使わないピンには
「つながない」の印。描く先の回路図が空でなければ止まる（描き直すときは KiCad で中身を消してから）。
A0 に入らない基板は、基板の定義の [[sheet]] でシートを分ける：子のシートを 1 枚ずつ上の形で描き、シートをまたぐ線は
ピンごとのグローバルラベル、電源の記号はシートごと、PWR_FLAG は基板に 1 つ。最上位の回路図にはシートの箱だけを置く。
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


def must_be_empty(k, sch):
    have = k.call('list_schematic_components', schematic=sch)
    comps = have.get('components', have.get('symbols', []))
    if comps:
        raise SystemExit(f'{sch} は空でない（{len(comps)} 個）。描き直すときは中身を消してから')


def draw(name, k):
    data = json.loads((OUT / f'{name}.json').read_text(encoding='utf-8'))
    root = ROOT / data['schematic']
    k.load('sch_components', 'sch_wiring', 'sch_batch', 'sch_export', 'sch_hierarchy')
    parts, nets = data['parts'], data['nets']
    # PWR_FLAG は、基板の中に電源の出力（レギュレータ）がない電源の線だけ（ヘッダから来る電源）。基板に 1 つ
    flag = {net for net in netlist.POWER if net in nets and not any(
        q.etype == 'power_out' for r, pin in nets[net] for q in kicadlib.pins(parts[r]['symbol']) if q.number == pin)}
    state = {'pwr': 0, 'flag': flag}
    sheets = data.get('sheets') or []
    must_be_empty(k, str(root))
    if not sheets:
        draw_sheet(k, str(root), parts, nets, {}, data['nc'], state)
        return
    # 親（最上位の回路図）にシートの箱を置いて子のシートのファイルを作り（Konnect は親のない回路図に部品を置かない）、
    # 子を 1 枚ずつ描く
    k.call('set_schematic_page', schematic=str(root), size='A3')
    h = k.call('get_sheet_hierarchy', schematic=str(root))
    have = {c.get('file') for c in h.get('children', h.get('sheets', []))}
    for i, s in enumerate(sheets):
        if s['file'] not in have:
            k.call('add_hierarchical_sheet', schematic=str(root), sheet_file=s['file'], sheet_name=s['name'],
                   x=snap(30 + (i % 4) * 90), y=snap(50 + (i // 4) * 60), width=snap(70), height=snap(35))
    where = {r: i for i, s in enumerate(sheets) for r in s['refs']}
    for i, s in enumerate(sheets):
        sch = root.parent / s['file']
        must_be_empty(k, str(sch))
        local, glob = {}, {}
        for net, pins in nets.items():
            mine = [p for p in pins if where[p[0]] == i]
            if mine:
                one = net in netlist.POWER or all(where[r] == i for r, _ in pins)
                (local if one else glob)[net] = mine
        print(f'シート {i + 1}「{s["name"]}」：部品 {len(s["refs"])}')
        draw_sheet(k, str(sch), {r: parts[r] for r in s['refs']}, local, glob,
                   [x for x in data['nc'] if where[x[0]] == i], state)


def draw_sheet(k, sch, parts, nets, glob, nc, state):
    """1 枚のシートを描く。nets はこのシートの中だけの線（ラベル）、glob はシートをまたぐ線（グローバルラベル）。"""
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
    for i, (net, pins) in enumerate(sorted(nets.items())):
        k.call('batch_connect_to_net', schematic=sch, net_name=net,
               pins=[{'reference': r, 'pin_number': p} for r, p in pins])
    for net, pins in sorted(glob.items()):
        for r, p in pins:
            k.call('connect_to_net', schematic=sch, net=net, reference=r, pin_number=p, label_type='global_label')
    print(f'線 {len(nets)} をつないだ' + (f'（ほかにシートをまたぐ線 {len(glob)}）' if glob else ''))
    # 電源の記号（電源の線ごとに 1 つ。下の空いた所）と PWR_FLAG
    x, y = BORDER + 10 * G, snap(bottom + 8 * G)
    for n, net in enumerate([n for n in netlist.POWER if n in nets]):
        px = snap(x + n * 16 * G)
        state['pwr'] += 1
        comps = [{'lib_id': POWER_SYMBOL[net], 'reference': f'#PWR{state["pwr"]:02d}', 'unit': 1, 'value': net,
                  'x': px, 'y': y, 'rotation': 0}]
        if net in state['flag']:
            state['flag'].discard(net)
            comps.append({'lib_id': 'power:PWR_FLAG', 'reference': f'#FLG{state["pwr"]:02d}', 'unit': 1,
                          'value': 'PWR_FLAG', 'x': px + 6 * G, 'y': y, 'rotation': 0})
        k.call('batch_place_components', schematic=sch, components=comps)
        for c in comps:
            k.call('connect_to_net', schematic=sch, net=net, reference=c['reference'], pin_number='1',
                   direction='down')
    # つながないピン
    ncs = {(r, p) for r, p in nc}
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


def add(name, k, refs):
    """描いた後で増えた部品だけを、そのシートの電源の記号の列の右に足す（DR-200）。線は描くときと同じく、
    シートの中の線はラベル、シートをまたぐ線はグローバルラベル。シートの中だけだった線が、足す部品でシートを
    またぐようになるときは描き直す（今あるラベルを変えない）。"""
    data = json.loads((OUT / f'{name}.json').read_text(encoding='utf-8'))
    root = ROOT / data['schematic']
    k.load('sch_components', 'sch_wiring', 'sch_batch')
    parts, nets = data['parts'], data['nets']
    sheets = data.get('sheets') or []
    where = {r: i for i, s in enumerate(sheets) for r in s['refs']}
    for ref in refs:
        if ref not in parts:
            raise SystemExit(f'{ref} が結線表にない（先に netlist.py）')
        i = where.get(ref)
        sch = str(root if i is None else root.parent / sheets[i]['file'])
        have = k.call('list_schematic_components', schematic=sch)
        comps = have.get('components', have.get('symbols', []))
        if any(c.get('reference') == ref for c in comps):
            print(f'{ref} はもう描いてある')
            continue
        mine = {}
        for net, pins in nets.items():
            pp = [(r, q) for r, q in pins if r == ref]
            if not pp:
                continue
            others = {where.get(r) for r, _ in pins if r != ref}
            if net not in netlist.POWER and len(others) == 1 and others != {i}:
                raise SystemExit(f'{net} はシート {others} の中だけの線だった。{ref} を足すとシートをまたぐので、描き直す')
            mine[net] = (pp, net in netlist.POWER or not sheets or others <= {i})
        pwr = [c for c in comps if c['reference'].startswith(('#PWR', '#FLG'))]
        if not pwr:
            raise SystemExit(f'{sch} に電源の記号がない')
        y = max(c['y'] for c in pwr)
        x = max(c['x'] for c in comps if abs(c['y'] - y) < 30) + 30 * G
        p = parts[ref]
        place = [{'lib_id': p['symbol'], 'reference': ref, 'unit': u, 'value': p['value'],
                  'x': snap(x + n * 30 * G), 'y': y, 'rotation': 0} for n, u in enumerate(p['units'])]
        k.call('batch_place_components', schematic=sch, components=place)
        k.call('batch_edit_schematic_components', schematic=sch, edits=[{'reference': ref, 'footprint': p['footprint']}])
        for net, (pp, local) in sorted(mine.items()):
            if local:
                k.call('batch_connect_to_net', schematic=sch, net_name=net,
                       pins=[{'reference': r, 'pin_number': q} for r, q in pp])
            else:
                for r, q in pp:
                    k.call('connect_to_net', schematic=sch, net=net, reference=r, pin_number=q, label_type='global_label')
        ncs = {(r, q) for r, q in data['nc'] if r == ref}
        if ncs:
            loc = k.call('batch_get_schematic_pin_locations', schematic=sch, references=[ref])
            flags = {}
            for comp in loc.get('components', loc.get('results', [])):
                for pin in comp.get('pins', []):
                    key = (ref, str(pin.get('number', pin.get('pin_number'))))
                    if key in ncs:
                        flags.setdefault(key, {'x': pin['x'], 'y': pin['y']})
            k.call('batch_add_no_connect', schematic=sch, positions=list(flags.values()))
        print(f'{ref} を {pathlib.Path(sch).name} の ({snap(x)}, {y}) に足した。線 {len(mine)}、つながない {len(ncs)}')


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
    ap.add_argument('--add', action='append', metavar='REF', help='描いた後で増えた部品だけを足す（DR-200）')
    a = ap.parse_args(argv)
    try:
        with Konnect() as k:
            if a.check:
                return check(a.board, k)
            if a.add:
                add(a.board, k, a.add)
                return check(a.board, k)
            draw(a.board, k)
            return check(a.board, k)
    except (KonnectError, netlist.BoardError) as e:
        print(f'誤り：{e}')
        return 1


if __name__ == '__main__':
    sys.exit(main())
