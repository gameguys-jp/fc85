"""盤ごとの電源の電流と、電源の入口・子基板のコネクタのピン 1 本あたりの電流を数える（pcb.md §07、§03 の 7）。

    py tools/schematic/power.py              # 7 枚の表
    py tools/schematic/power.py --parts b    # 1 枚の型番ごとの内訳

盤の部品は hardware/pcb/<基板>/*.kicad_pcb のフットプリントの値とパッドの線（読むだけ）、電流は power.toml。
子基板の電流は、その電源の線を通すコネクタ（boards/<基板>.toml の mate）を通って親の盤から来る。電源の入口は
電源ユニットからの 3.96 mm のコネクタ（A と B の J5、B の J13）で、入口のピンには電流が等しく分かれるとする。ピン 1 本あたりの電流が power.toml の [pin] の目安を超えると、終わりの値を 1 にする。
"""
import argparse
import collections
import pathlib
import re
import sys
import tomllib

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
RAILS = ('+5V', '+12V', '-12V')
PASSIVE = re.compile(r'^(C|R|L|D|DL|J|JP|NT|H|TP|SW|RN|FB)\d')


def load_table():
    with open(HERE / 'power.toml', 'rb') as f:
        return tomllib.load(f)


def board_files():
    """基板の名前 → .kicad_pcb。"""
    out = {}
    for p in sorted((ROOT / 'hardware' / 'pcb').glob('*/*.kicad_pcb')):
        out[p.parent.name] = p
    return out


def footprints(path):
    """(番号, 値, フットプリント, [(パッド, 線)])。"""
    t = path.read_text(encoding='utf-8')
    for m in re.finditer(r'\n\t\(footprint "([^"]*)"\s*\n(.*?)\n\t\)', t, re.S):
        body = m.group(2)
        ref = re.search(r'\(property "Reference" "([^"]+)"', body).group(1)
        val = re.search(r'\(property "Value" "([^"]+)"', body).group(1)
        pads = re.findall(r'\(pad "([^"]*)"[^\n]*\n(?:(?!\(pad ).)*?\(net (?:\d+ )?"([^"]*)"\)', body, re.S)
        yield ref, val, m.group(1), pads


def mates():
    """(基板, コネクタ) どうしの組。boards/*.toml の mate から（向きは問わない）。"""
    out = set()
    for p in (HERE / 'boards').glob('*.toml'):
        with open(p, 'rb') as f:
            d = tomllib.load(f)
        for part in d.get('part', []):
            if 'mate' in part:
                b, j = part['mate'].split(':')
                out.add(frozenset([(p.stem, part['ref']), (b, j)]))
    return out


def survey(table):
    """基板ごとの (自分の電流 {線: [典型, 最大]}, 型番ごとの数, コネクタ → {線: ピンの数})。"""
    parts = table['part']
    own, kinds, conns = {}, {}, {}
    missing = set()
    for name, path in board_files().items():
        cur = {r: [0.0, 0.0] for r in RAILS}
        cnt = collections.Counter()
        con = {}
        for ref, val, fp, pads in footprints(path):
            if ref.startswith('J'):
                nets = collections.Counter(n for _, n in pads if n in RAILS)
                if nets:
                    con[ref] = (val, dict(nets))
                continue
            if PASSIVE.match(ref):
                continue
            if val not in parts:
                missing.add((name, ref, val))
                continue
            cnt[val] += 1
            for r in RAILS:
                if r in parts[val]:
                    cur[r][0] += parts[val][r][0]
                    cur[r][1] += parts[val][r][1]
        own[name], kinds[name], conns[name] = cur, cnt, con
    if missing:
        raise SystemExit('power.toml に電流のない部品：' + '、'.join(f'{b}:{r}（{v}）' for b, r, v in sorted(missing)))
    return own, kinds, conns


def inlets(con):
    """電源ユニットからの入口：3.96 mm のコネクタ（J5。B は J13 も。DR-200）。"""
    return sorted((j for j, (v, _) in con.items() if v.startswith('KK396')), key=lambda j: int(j[1:]))


def tree(conns):
    """子基板 → (親, [親のコネクタ])。電源の入口（J5）のある盤が根。電源の線を通すコネクタだけを数える。"""
    roots = [b for b, c in conns.items() if 'J5' in c]
    edges = []
    for e in mates():
        (b1, j1), (b2, j2) = sorted(e)
        if j1 in conns.get(b1, {}) and j2 in conns.get(b2, {}):
            edges.append(((b1, j1), (b2, j2)))
    parent = {}
    seen = set(roots)
    todo = list(roots)
    while todo:
        p = todo.pop()
        for (b1, j1), (b2, j2) in edges:
            for (pb, pj), (cb, cj) in (((b1, j1), (b2, j2)), ((b2, j2), (b1, j1))):
                if pb == p and cb not in seen:
                    parent[cb] = (pb, [])
                    seen.add(cb)
                    todo.append(cb)
                if pb == p and parent.get(cb, (None,))[0] == p and pj not in parent[cb][1]:
                    parent[cb][1].append(pj)
    return roots, parent


def report(table, out=sys.stdout):
    own, kinds, conns = survey(table)
    roots, parent = tree(conns)
    total = {b: {r: list(v) for r, v in own[b].items()} for b in own}
    # 葉から順に親へ足す
    depth = {b: 0 for b in own}
    for b in own:
        x = b
        while x in parent:
            x = parent[x][0]
            depth[b] += 1
    for b in sorted(own, key=lambda b: -depth[b]):
        if b in parent:
            p = parent[b][0]
            for r in RAILS:
                total[p][r][0] += total[b][r][0]
                total[p][r][1] += total[b][r][1]
    budget = table.get('pin', {})
    over = []

    def amp(v):
        return f'{v / 1000:.2f}'

    print('盤ごとの電流（A。典型／最大。自分の分と、子基板を含めた分）', file=out)
    print(f'{"盤":10} {"IC":>4}  ' + '  '.join(f'{r:>17}' for r in RAILS) + '   子基板を含めて', file=out)
    for b in sorted(own, key=lambda b: (depth[b], b)):
        s = '  '.join(f'{amp(own[b][r][0]):>8}/{amp(own[b][r][1]):>8}' for r in RAILS)
        t = '  '.join(f'{amp(total[b][r][0])}/{amp(total[b][r][1])}' for r in RAILS) if b in roots else ''
        up = f'（{parent[b][0]} の {"・".join(parent[b][1])} から）' if b in parent else f'（{"・".join(inlets(conns[b]))} から）'
        print(f'{b:10} {sum(kinds[b].values()):>4}  {s}   {t} {up}', file=out)
    print('', file=out)
    print('ピン 1 本あたりの電流（A。典型／最大）と目安（最大と比べる）', file=out)
    rows = []
    for b in roots:
        js = inlets(conns[b])
        pins = collections.Counter()
        for j in js:
            pins.update(conns[b][j][1])
        rows.append((b, '・'.join(js), conns[b]['J5'][0], dict(pins), total[b]))
    for c, (p, js) in sorted(parent.items()):
        pins = collections.Counter()
        for j in js:
            pins.update(conns[p][j][1])
        rows.append((p, '・'.join(js), conns[p][js[0]][0], dict(pins), total[c]))
    for b, j, val, pins, cur in rows:
        lim = budget.get(val, budget.get('default'))
        cells = []
        for r in RAILS:
            n = pins.get(r, 0)
            if not n:
                if cur[r][1] > 0:
                    over.append(f'{b}:{j} に {r} のピンがない')
                continue
            per = cur[r][1] / 1000 / n
            mark = ''
            if lim is not None and per > lim:
                mark = ' 超'
                over.append(f'{b}:{j} の {r}（{per:.2f} A > {lim} A）')
            cells.append(f'{r} {n} 本 {cur[r][0] / 1000 / n:.2f}/{per:.2f}{mark}')
        print(f'{b}:{j:4} {val:14} 目安 {lim} A  ' + '、'.join(cells), file=out)
    return over


def parts_report(table, board):
    own, kinds, conns = survey(table)
    parts = table['part']
    rows = []
    for v, n in kinds[board].items():
        for r in RAILS:
            if r in parts[v]:
                rows.append((n * parts[v][r][1], v, n, r, parts[v][r], parts[v]['src']))
    for mx, v, n, r, (typ, m), src in sorted(rows, reverse=True):
        print(f'{v:16} ×{n:<3} {r:5} 1 個 {typ:6.1f}/{m:6.1f} mA  計 {n * typ / 1000:5.2f}/{mx / 1000:5.2f} A  {src}')


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--parts', metavar='基板', help='型番ごとの内訳')
    a = ap.parse_args(argv)
    table = load_table()
    if a.parts:
        parts_report(table, a.parts)
        return 0
    over = report(table)
    if over:
        print('\n目安を超える：' + '、'.join(over))
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
