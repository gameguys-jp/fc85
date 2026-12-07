"""v1 の盤を重ねたときの形を確かめる（pcb.md §05 の 8。DR-206）。盤は読むだけ。

  <KiCad の python> tools/schematic/mech.py              7 枚を読んで確かめる（誤りがあれば終了コード 1）
  <KiCad の python> tools/schematic/mech.py --json F     集めた形を F にも書く
  py tools/schematic/mech.py --from F                    書いた形から確かめる（KiCad なしで）

決まりは mech.toml、子基板の場所は配置の定義（boards/b_place.py の SUB・MATE、boards/a_place.py の INPUT・CART）。
確かめること：
 1. 対のヘッダ：親の上面のピンヘッダと子の下面のソケットが、ピンの番号ごとに同じ所にあり、
    子の場所が配置の定義と同じ。
 2. 外形：子基板が親の外形の中にあり、同じ親の上で互いに重ならない。
 3. 穴：子基板の穴の下に親の穴がある。子基板の使わない親の穴は、その下の盤の穴とそろう（A と B の柱）。
 4. 高さ：部品の上と、すぐ上の盤の下面（リードと隙間を引く）かその盤の下面の部品との間。対のヘッダは除き、
    ケーブルを差す端子は相手を差した高さ（mech.toml の [[mated]]）で見る。子基板の上の高さの目安、中の高さ。
 5. カートリッジの入る所に部品がない（A の上面、入力基板、B の下面で差し込みの高さにかかるもの）。
 6. 筐体の面に出す端子が、外形の縁から edge 以内にある。
"""
import argparse
import json
import pathlib
import re
import sys

try:
    import tomllib
except ImportError:          # KiCad の古い Python
    import tomli as tomllib  # type: ignore

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
BOARDS = ['a', 'b', 'doc', 'dsp', 'temporal', 'input', 'audio']
MODDIR = pathlib.Path(r'C:\Program Files\KiCad\10.0\share\kicad\3dmodels')
PT = re.compile(r"CARTESIAN_POINT\s*\(\s*'[^']*'\s*,\s*\(\s*[-0-9.Ee+]+\s*,\s*[-0-9.Ee+]+\s*,\s*([-0-9.Ee+]+)\s*\)")


def load_cfg():
    return tomllib.loads((HERE / 'mech.toml').read_text(encoding='utf-8'))


def step_top(path, cache={}):
    """STEP の点の z の最大（KiCad の 3D の形は盤の面が 0、mm）。"""
    key = str(path)
    if key not in cache:
        text = pathlib.Path(path).read_text(encoding='latin-1')
        cache[key] = max(float(m.group(1)) for m in PT.finditer(text))
    return cache[key]


def part_height(fpid, ref, models, cfg, moddir=MODDIR):
    """部品の上面からの高さと出どころ。models は (3D の形の道, z の位置, z の倍率) の並び。"""
    h, src = None, None
    for f, oz, sz in models:
        p = pathlib.Path(re.sub(r'\$\{KICAD\d*_3DMODEL_DIR\}', lambda _: str(moddir), f))
        if p.suffix.lower() in ('.wrl', '.wrz'):
            p = p.with_suffix('.step')
        if p.exists():
            h, src = step_top(p) * sz + oz, 'step'
            break
    if h is None:
        for rule in cfg.get('model', []):
            m = re.match(rule['pattern'], fpid)
            if m:
                p = moddir / m.expand(rule['file'])
                if p.exists():
                    h, src = step_top(p), 'step'
                    break
    if h is None:
        for rule in cfg.get('height', []):
            if re.match(rule['pattern'], fpid):
                h, src = float(rule['h']), 'table'
                break
    if h is None:
        return None, None
    sr = cfg.get('socket_rule')
    if sr and re.match(sr['ref'], ref) and re.search(sr['footprint'], fpid):
        h += cfg['stack']['socket']
        src += '+socket'
    return round(h, 3), src


def mated_height(fpid, cfg):
    for rule in cfg.get('mated', []):
        if re.match(rule['pattern'], fpid):
            return float(rule['h'])
    return None


# ---------------------------------------------------------------- 盤を読む（KiCad の python だけ）
def collect(names=BOARDS, cfg=None):
    import pcbnew
    cfg = cfg or load_cfg()
    mm = pcbnew.ToMM
    out = {}
    for name in names:
        bd = pcbnew.LoadBoard(str(ROOT / 'hardware' / 'pcb' / name / f'fc85_{name}.kicad_pcb'))
        xs, ys = [], []
        for d in bd.GetDrawings():
            if d.GetLayer() == pcbnew.Edge_Cuts:
                for p in (d.GetStart(), d.GetEnd()):
                    xs.append(mm(p.x))
                    ys.append(mm(p.y))
        ox, oy = min(xs), min(ys)
        parts = []
        for fp in bd.GetFootprints():
            ref, fpid = fp.GetReference(), fp.GetFPIDAsString()
            side = 'B' if fp.IsFlipped() else 'F'
            fp.BuildCourtyardCaches()
            cy = fp.GetCourtyard(pcbnew.B_CrtYd if side == 'B' else pcbnew.F_CrtYd)
            if cy.OutlineCount():
                bb = cy.BBox()
                box = [mm(bb.GetX()), mm(bb.GetY()), mm(bb.GetRight()), mm(bb.GetBottom())]
            else:
                bb = fp.GetBoundingBox(False)
                box = [mm(bb.GetX()), mm(bb.GetY()), mm(bb.GetRight()), mm(bb.GetBottom())]
            box = [round(box[0] - ox, 3), round(box[1] - oy, 3), round(box[2] - ox, 3), round(box[3] - oy, 3)]
            models = [(m.m_Filename, m.m_Offset.z, m.m_Scale.z) for m in fp.Models()]
            h, src = part_height(fpid, ref, models, cfg)
            p = fp.GetPosition()
            item = {'ref': ref, 'fp': fpid, 'side': side, 'box': box, 'h': h, 'src': src,
                    'mated': mated_height(fpid, cfg), 'at': [round(mm(p.x) - ox, 3), round(mm(p.y) - oy, 3)]}
            if ref.startswith('J'):
                item['pads'] = {pd.GetNumber(): [round(mm(pd.GetPosition().x) - ox, 3),
                                                 round(mm(pd.GetPosition().y) - oy, 3)] for pd in fp.Pads()}
            parts.append(item)
        out[name] = {'w': round(max(xs) - ox, 3), 'h': round(max(ys) - oy, 3),
                     'thick': mm(bd.GetDesignSettings().GetBoardThickness()), 'parts': parts}
    return out


# ---------------------------------------------------------------- 重ね方
def assembly(cfg):
    """盤ごとの (親, A の座標での左上, 対のヘッダ {親の番号: 子の番号})。"""
    sys.path.insert(0, str(HERE))
    from placegrid import layout_of
    b, a = layout_of('b'), layout_of('a')
    asm = {'a': (None, (0.0, 0.0), {}), 'b': ('a', (0.0, 0.0), {})}
    for sub, at in b.SUB.items():
        asm[sub] = ('b', tuple(at), {pj: sj for pj, (s, sj) in b.MATE.items() if s == sub})
    asm['input'] = ('a', tuple(a.INPUT), {'J6': 'J1'})
    return asm, {'cart': tuple(a.CART), 'cart_ref': 'J7', 'cables': [('a', f'J{i}', 'b', f'J{i}') for i in (1, 2, 3, 4)]}


def levels(boards, asm, cfg):
    """盤ごとの (下面, 上面) の高さ（A の上面が 0）。"""
    st = cfg['stack']
    z = {}
    for name in ['a', 'b'] + [n for n in boards if n not in ('a', 'b')]:
        if name not in boards:
            continue
        t = boards[name]['thick']
        parent = asm[name][0]
        if parent is None:
            z[name] = (-t, 0.0)
        elif name == 'b':
            z[name] = (st['ab'], st['ab'] + t)
        else:
            bot = z[parent][1] + st['mate']
            z[name] = (bot, bot + t)
    return z


def shift(box, at):
    return (box[0] + at[0], box[1] + at[1], box[2] + at[0], box[3] + at[1])


def overlap(p, q):
    return p[0] < q[2] and q[0] < p[2] and p[1] < q[3] and q[1] < p[3]


def check(boards, cfg, asm=None, extra=None):
    """誤りの並びと、報告の行の並び。"""
    if asm is None:
        asm, extra = assembly(cfg)
    st = cfg['stack']
    tol = st['hole']
    errs, notes = [], []
    z = levels(boards, asm, cfg)
    origin = {n: asm[n][1] for n in boards}
    for n in boards:                       # 親の座標を足して A の座標にする
        p = asm[n][0]
        if p is not None and p in origin:
            origin[n] = (asm[n][1][0] + origin[p][0], asm[n][1][1] + origin[p][1])

    def parts(n):
        return {pt['ref']: pt for pt in boards[n]['parts']}

    def outline(n):
        o = origin[n]
        return (o[0], o[1], o[0] + boards[n]['w'], o[1] + boards[n]['h'])

    def holes(n):
        o = origin[n]
        return {pt['ref']: (pt['at'][0] + o[0], pt['at'][1] + o[1]) for pt in boards[n]['parts']
                if pt['fp'].startswith('MountingHole')}

    for pt in (pt for n in boards for pt in boards[n]['parts']):
        if pt['h'] is None:
            errs.append(f"高さが分からない：{pt['ref']}（{pt['fp']}）")
    if errs:
        return errs, notes

    # 1. 対のヘッダ
    mated_pairs = set()
    for n in boards:
        parent, at, mates = asm[n]
        if parent is None or parent not in boards:
            continue
        offs = []
        for pj, sj in mates.items():
            pp, sp = parts(parent).get(pj), parts(n).get(sj)
            if pp is None or sp is None:
                errs.append(f'{parent}:{pj} と {n}:{sj} の対がない')
                continue
            mated_pairs.add((parent, pj, n, sj))
            if pp['side'] != 'F' or sp['side'] != 'B':
                errs.append(f"{parent}:{pj}（{pp['side']}）と {n}:{sj}（{sp['side']}）：親は上面、子は下面")
            if set(pp['pads']) != set(sp['pads']):
                errs.append(f'{parent}:{pj} と {n}:{sj} のピンの数が違う')
                continue
            d = (pp['pads']['1'][0] - sp['pads']['1'][0], pp['pads']['1'][1] - sp['pads']['1'][1])
            offs.append(d)
            if abs(d[0] - at[0]) > tol or abs(d[1] - at[1]) > tol:
                errs.append(f'{n}：{parent}:{pj} から求めた場所 ({d[0]:.3f}, {d[1]:.3f}) が配置の定義 {at} と違う')
            worst = max(max(abs(pp['pads'][k][0] - sp['pads'][k][0] - at[0]), abs(pp['pads'][k][1] - sp['pads'][k][1] - at[1]))
                        for k in pp['pads'])
            if worst > tol:
                errs.append(f'{parent}:{pj} と {n}:{sj}：ピンの食い違い {worst:.3f} mm')
        if offs:
            notes.append(f'対のヘッダ {n}：{len(mates)} 本、ピンの位置は配置の定義と {tol} mm 以内')

    # 2. 外形
    for n in boards:
        parent = asm[n][0]
        if parent is None or parent not in boards:
            continue
        o, po = outline(n), outline(parent)
        if o[0] < po[0] - tol or o[1] < po[1] - tol or o[2] > po[2] + tol or o[3] > po[3] + tol:
            errs.append(f'{n} が {parent} の外形からはみ出す：{o}')
    subs = [n for n in boards if asm[n][0] is not None and n != 'b']
    for i, n in enumerate(subs):
        for m in subs[i + 1:]:
            if asm[n][0] == asm[m][0] and overlap(outline(n), outline(m)):
                errs.append(f'{n} と {m} の外形が重なる')

    # 3. 穴
    used = {n: set() for n in boards}
    for n in boards:
        parent = asm[n][0]
        if parent is None or parent not in boards or n == 'b':
            continue
        ph = holes(parent)
        for r, (x, y) in holes(n).items():
            hit = [pr for pr, (px, py) in ph.items() if abs(px - x) <= tol and abs(py - y) <= tol]
            if not hit:
                errs.append(f'{n}:{r} の下に {parent} の穴がない（{x:.3f}, {y:.3f}）')
            used[parent].update(hit)
    if 'a' in boards and 'b' in boards:
        ha, hb = holes('a'), holes('b')
        for r, (x, y) in hb.items():
            if r in used['b']:
                continue
            if not any(abs(px - x) <= tol and abs(py - y) <= tol for px, py in ha.values()):
                errs.append(f'b:{r} は子基板が使わず、下の A に穴がない')
        for r, (x, y) in ha.items():
            if r in used['a']:
                continue
            if not any(abs(px - x) <= tol and abs(py - y) <= tol for px, py in hb.values()):
                errs.append(f'a:{r} は入力基板が使わず、上の B に穴がない')
        notes.append(f"穴：A と B の柱 {sum(1 for r in ha if r not in used['a'])} 本、"
                     f"子基板の柱 {sum(len(v) for v in used.values())} 本（重ねで共にするものを含む）")

    # 4. 高さ
    cables = {(a, ra): (b, rb) for a, ra, b, rb in extra['cables']}
    cables.update({(b, rb): (a, ra) for a, ra, b, rb in extra['cables']})
    pairs = {(p, pj): (n, sj) for p, pj, n, sj in mated_pairs}
    pairs.update({(n, sj): (p, pj) for p, pj, n, sj in mated_pairs})
    top_z = 0.0
    worst = {}
    for n in boards:
        bot, top = z[n]
        for pt in boards[n]['parts']:
            if pt['side'] != 'F':
                continue
            box = shift(pt['box'], origin[n])
            h = pt['mated'] or pt['h']
            ztop = top + h
            top_z = max(top_z, ztop)
            above = [u for u in boards if z[u][0] >= top and overlap(box, outline(u))]
            nearest = min((z[u][0] for u in above), default=None)
            for u in above:
                ubot = z[u][0]
                if ubot > nearest:
                    continue                      # 間に別の盤がある
                if pairs.get((n, pt['ref']), (None,))[0] == u:
                    continue                      # 子基板のソケットに差すヘッダ
                ceil = ubot - st['lead'] - st['clear']
                why = f'{u} の下面'
                for q in boards[u]['parts']:
                    if q['side'] != 'B' or not overlap(box, shift(q['box'], origin[u])):
                        continue
                    if pairs.get((u, q['ref'])) == (n, pt['ref']):
                        continue
                    qh = q['mated'] or q['h']
                    c = ubot - qh - st['clear']
                    if c < ceil:
                        ceil, why = c, f"{u}:{q['ref']}"
                    if cables.get((n, pt['ref'])) == (u, q['ref']):
                        why += '（ケーブルの対）'
                margin = ceil - ztop
                key = (n, u)
                if key not in worst or margin < worst[key][0]:
                    worst[key] = (margin, pt['ref'], why, h)
                if margin < 0:
                    errs.append(f"{n}:{pt['ref']}（{pt['fp']}、{h:.1f} mm）が {why} に当たる（{margin:.2f} mm）")
            if n not in ('a', 'b', 'input') and asm[n][0] == 'b':
                rise = ztop - z['b'][1]
                if rise > st['sub_top']:
                    errs.append(f"{n}:{pt['ref']} が B の上面から {rise:.1f} mm（目安 {st['sub_top']}）")
    for (n, u), (m, r, why, h) in sorted(worst.items()):
        notes.append(f'高さ {n} の上 → {u}：いちばん近いのは {r}（{h:.1f} mm）と {why}、余裕 {m:.2f} mm')
    for n in boards:
        if asm[n][0] == 'b':
            hi = max((pt['h'] for pt in boards[n]['parts'] if pt['side'] == 'F'), default=0.0)
            notes.append(f"高さ {n}：B の上面から {z[n][1] - z['b'][1] + hi:.1f} mm（目安 {st['sub_top']}）")
    total = st['floor'] + boards['a']['thick'] + top_z if 'a' in boards else top_z
    notes.append(f"中の高さ：床から部品の上まで {total:.1f} mm（{st['inner']} 以内）")
    if total > st['inner']:
        errs.append(f"中の高さ {total:.1f} mm が {st['inner']} を超える")

    # 5. カートリッジ
    if 'a' in boards:
        cart = extra['cart']
        for n in boards:
            for pt in boards[n]['parts']:
                box = shift(pt['box'], origin[n])
                if not overlap(box, cart) or (n == 'a' and pt['ref'] == extra['cart_ref']):
                    continue
                if n == 'b' and pt['side'] == 'B' and z['b'][0] - pt['h'] >= 30.0:
                    continue
                if n == 'b' and pt['side'] == 'F':
                    continue
                if n not in ('a', 'b', 'input'):
                    continue
                errs.append(f"カートリッジの所に {n}:{pt['ref']}（{pt['fp']}）")
        if 'input' in boards and overlap(outline('input'), cart):
            errs.append('入力基板がカートリッジの所にかかる')
        notes.append(f'カートリッジの所 {cart}：A の上面は {extra["cart_ref"]} だけ。B の下面で A の上 30 mm より下に出るものを見た')

    # 6. 縁の端子
    for n, sides in cfg.get('edges', {}).items():
        if n not in boards:
            continue
        w, hh = boards[n]['w'], boards[n]['h']
        ps = parts(n)
        for side, refs in sides.items():
            for r in refs:
                if r not in ps:
                    errs.append(f'{n}:{r} がない（縁の端子）')
                    continue
                b0 = ps[r]['box']
                d = {'back': b0[1], 'front': hh - b0[3], 'left': b0[0], 'right': w - b0[2]}[side]
                allow = cfg.get('edge_allow', {}).get(f'{n}:{r}', st['edge'])
                if d > allow:
                    errs.append(f'{n}:{r} が {side} の縁から {d:.2f} mm 離れている')
                elif d > st['edge']:
                    notes.append(f'縁の端子 {n}:{r}：{side} の縁から {d:.2f} mm（個別に {allow} mm まで許す）')
        notes.append(f"縁の端子 {n}：{sum(len(v) for v in sides.values())} 個")
    return errs, notes


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--json', help='集めた形を書く')
    ap.add_argument('--from', dest='src', help='書いた形から確かめる')
    args = ap.parse_args(argv)
    cfg = load_cfg()
    if args.src:
        boards = json.loads(pathlib.Path(args.src).read_text(encoding='utf-8'))
    else:
        boards = collect(cfg=cfg)
    if args.json:
        pathlib.Path(args.json).write_text(json.dumps(boards, ensure_ascii=False, indent=1), encoding='utf-8')
    srcs = {}
    for b in boards.values():
        for pt in b['parts']:
            srcs[pt['src']] = srcs.get(pt['src'], 0) + 1
    print('高さの出どころ：' + '、'.join(f'{k} {v}' for k, v in sorted(srcs.items(), key=str)))
    errs, notes = check(boards, cfg)
    for line in notes:
        print(line)
    for e in errs:
        print('誤り：' + e)
    print(f'誤り {len(errs)}')
    return 1 if errs else 0


if __name__ == '__main__':
    sys.exit(main())
