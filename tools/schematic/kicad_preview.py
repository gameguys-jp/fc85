"""KiCad 同梱の Python（pcbnew）で盤を扱う。preview.py が呼ぶ。

  <KiCad の python> kicad_preview.py import <元の盤> <SES または -> <写しの盤>
      元の盤（と .kicad_pro）を写し、写しに SES を入れて保存する（盤にある線とビアは SES のものに替わる。- なら写すだけ）。
      写しの盤が元の盤と同じなら、写さずにその盤に入れる（preview.py --apply。KiCad で開いていない盤だけ）。
  <KiCad の python> kicad_preview.py nets <元の盤> <回路図の結線表（kicadxml）> <写しの盤> [網 ...]
      元の盤を写し、写しのパッドの網を回路図のとおりに付け替える（パッドを失った網の線ははがす。do_nets）。
      後ろに並べた網は、面のある網と同じく、失ったパッドに触る線だけをはがす（出口に抵抗を足すときなど）。
  <KiCad の python> kicad_preview.py add <元の盤> <回路図の結線表（kicadxml）> <写しの盤> 記号:x:y:向き[:B] ...
      元の盤を写し、回路図にあって盤にない部品の足を、ライブラリから読んで写しに置く（x・y は足の原点、向きは度、
      B は裏）。FPID・値・回路図の記号への path は結線表から取る。網は付けないので、続けて nets を回す。
  <KiCad の python> kicad_preview.py layers <盤> <銅の層の数> [網:層:層 ...] [層=signal|power ...]
      銅の層の数を変え、その網の面を前の層から後の層へ移し、層の種類を決める（その盤を書き換える）。
  <KiCad の python> kicad_preview.py stubs <塗った写しの盤> <出力の盤> <SES の断片> x,y,層 ...
      その位置のパッドから、同じ網の面の塗りへ入る短い線を探して写しに足し、SES の (net …) を書く。
      線は 0.4 mm、長さ 1.5〜3.5 mm、8 方向。ほかの網の線・パッド・穴・面から 0.25 mm 離れ、先が塗りの中に入るもの。
"""
import math
import os
import shutil
import sys

import pcbnew

MM = pcbnew.FromMM
CLR, W, ERR = MM(0.25), MM(0.4), MM(0.005)


def do_import(src, ses, cp):
    if os.path.abspath(src) != os.path.abspath(cp):
        os.makedirs(os.path.dirname(os.path.abspath(cp)), exist_ok=True)
        shutil.copyfile(src, cp)
        pro = src[:-len('.kicad_pcb')] + '.kicad_pro'
        if os.path.exists(pro):
            shutil.copyfile(pro, cp[:-len('.kicad_pcb')] + '.kicad_pro')
    if ses == '-':          # 写すだけ
        return 0
    board = pcbnew.LoadBoard(cp)
    ok = pcbnew.ImportSpecctraSES(board, ses)
    board.Save(cp)
    print('SES', 'ok' if ok else 'failed', '線とビア', len(board.GetTracks()))
    return 0 if ok else 1


def obstacles(board, layer, net, c, r):
    """c のまわり r の、ほかの網の銅（間隔の分だけ太らせた形）。"""
    ps = pcbnew.SHAPE_POLY_SET()
    box = pcbnew.BOX2I(pcbnew.VECTOR2I(c.x - r, c.y - r), pcbnew.VECTOR2I(2 * r, 2 * r))
    for t in board.GetTracks():
        if t.GetNetCode() != net and t.IsOnLayer(layer) and t.GetBoundingBox().Intersects(box):
            t.TransformShapeToPolygon(ps, layer, CLR, ERR, pcbnew.ERROR_OUTSIDE)
    for fp in board.GetFootprints():
        if not fp.GetBoundingBox().Intersects(box):
            continue
        for p in fp.Pads():
            if p.GetNetCode() != net and p.IsOnLayer(layer) and p.GetBoundingBox().Intersects(box):
                p.TransformShapeToPolygon(ps, layer, CLR, ERR, pcbnew.ERROR_OUTSIDE)
                p.TransformHoleToPolygon(ps, CLR, ERR, pcbnew.ERROR_OUTSIDE)
    for z in board.Zones():
        if z.GetNetCode() != net and z.IsOnLayer(layer) and not z.GetIsRuleArea():
            g = pcbnew.SHAPE_POLY_SET(z.GetFilledPolysList(layer))
            g.Inflate(CLR, pcbnew.CORNER_STRATEGY_ROUND_ALL_CORNERS, ERR)
            ps.BooleanAdd(g)
    return ps


def find_pad(board, x, y):
    p0 = pcbnew.VECTOR2I(MM(x), MM(y))
    for fp in board.GetFootprints():
        for p in fp.Pads():
            q = p.GetPosition()
            if abs(q.x - p0.x) < MM(0.01) and abs(q.y - p0.y) < MM(0.01):
                return p
    return None


def do_stubs(src, out_pcb, out_ses, specs):
    board = pcbnew.LoadBoard(src)
    lines, miss = [], 0
    q = lambda v: int(round(pcbnew.ToMM(v) * 10000))      # SES の座標（0.1 µm、y は上向き）
    for spec in specs:
        x, y, lname = spec.split(',')
        layer = board.GetLayerID(lname)
        pad = find_pad(board, float(x), float(y))
        if pad is None:
            print(spec, 'パッドがない')
            miss += 1
            continue
        c, net = pad.GetPosition(), pad.GetNetCode()
        zone = next((z for z in board.Zones() if z.GetNetCode() == net and z.IsOnLayer(layer)), None)
        if zone is None:
            print(spec, '面がない')
            miss += 1
            continue
        fill = zone.GetFilledPolysList(layer)
        obs = obstacles(board, layer, net, c, MM(6))
        best = None
        for L in (1.5, 2.0, 2.5, 3.0, 3.5):
            for k in range(8):
                a = k * math.pi / 4
                e = pcbnew.VECTOR2I(c.x + int(MM(L) * math.cos(a)), c.y + int(MM(L) * math.sin(a)))
                if not fill.Contains(e):
                    continue
                t = pcbnew.PCB_TRACK(board)
                t.SetStart(c)
                t.SetEnd(e)
                t.SetWidth(W)
                t.SetLayer(layer)
                cand = pcbnew.SHAPE_POLY_SET()
                t.TransformShapeToPolygon(cand, layer, 0, ERR, pcbnew.ERROR_OUTSIDE)
                cand.BooleanIntersection(obs)
                if cand.OutlineCount() == 0:
                    best = (L, k * 45, e, t)
                    break
            if best:
                break
        ref = f'{pad.GetParentFootprint().GetReference()}-{pad.GetNumber()} {pad.GetNetname()} {lname}'
        if not best:
            print(ref, '短い線が見つからない')
            miss += 1
            continue
        L, deg, e, t = best
        t.SetNetCode(net)
        board.Add(t)
        print(ref, f'{L} mm、{deg}°')
        lines.append(f'      (net "{pad.GetNetname()}"\n        (wire\n          (path {lname} {q(W)}\n'
                     f'            {q(c.x)} {-q(c.y)}\n            {q(e.x)} {-q(e.y)}\n          )\n        )\n      )')
    shutil.copyfile(src[:-len('.kicad_pcb')] + '.kicad_pro', out_pcb[:-len('.kicad_pcb')] + '.kicad_pro')
    board.Save(out_pcb)
    with open(out_ses, 'w', encoding='utf-8') as f:
        f.write('\n'.join(lines) + '\n')
    return 1 if miss else 0


def do_layers(path, count, specs):
    board = pcbnew.LoadBoard(path)
    if board.GetCopperLayerCount() != int(count):
        board.SetCopperLayerCount(int(count))
    print('銅の層', board.GetCopperLayerCount())
    for s in specs:
        if '=' in s:
            lay, kind = s.split('=')
            board.SetLayerType(board.GetLayerID(lay), {'signal': pcbnew.LT_SIGNAL, 'power': pcbnew.LT_POWER}[kind])
            print(lay, kind)
            continue
        net, a, b = s.split(':')
        la, lb = board.GetLayerID(a), board.GetLayerID(b)
        for z in board.Zones():
            if z.GetNetname() == net and z.IsOnLayer(la) and not z.GetIsRuleArea():
                z.SetLayer(lb)
                print('面', net, a, '→', b)
    board.Save(path)
    return 0


def fp_dir(board_path, lib):
    """足のライブラリのフォルダ。盤のフォルダの fp-lib-table にあればそれ、なければ KiCad 同梱の footprints。"""
    import re
    table = os.path.join(os.path.dirname(os.path.abspath(board_path)), 'fp-lib-table')
    if os.path.exists(table):
        with open(table, encoding='utf-8') as f:
            for m in re.finditer(r'\(lib \(name "?([^")\s]+)"?\).*?\(uri "?([^")\s]+)"?\)', f.read()):
                if m.group(1) == lib:
                    return m.group(2).replace('${KIPRJMOD}', os.path.dirname(os.path.abspath(board_path)))
    base = os.environ.get('KICAD10_FOOTPRINT_DIR') or os.path.join(
        os.path.dirname(os.path.dirname(sys.executable)), 'share', 'kicad', 'footprints')
    return os.path.join(base, lib + '.pretty')


def do_add(src, netfile, cp, specs):
    import xml.etree.ElementTree as ET
    do_import(src, '-', cp)
    board = pcbnew.LoadBoard(cp)
    comps = {c.get('ref'): c for c in ET.parse(netfile).getroot().iter('comp')}
    for spec in specs:
        f = spec.split(':')
        ref, x, y, rot = f[0], float(f[1]), float(f[2]), float(f[3])
        if board.FindFootprintByReference(ref) is not None:
            raise SystemExit(f'{ref} はもう盤にある')
        c = comps[ref]
        lib, name = c.findtext('footprint').split(':', 1)
        fp = pcbnew.FootprintLoad(fp_dir(src, lib), name)
        if fp is None:
            raise SystemExit(f'{lib}:{name} が読めない')
        fp.SetFPID(pcbnew.LIB_ID(lib, name))
        fp.SetReference(ref)
        fp.SetValue(c.findtext('value'))
        fp.SetPath(pcbnew.KIID_PATH(c.find('sheetpath').get('tstamps') + c.findtext('tstamps')))
        board.Add(fp)
        fp.SetPosition(pcbnew.VECTOR2I(MM(x), MM(y)))
        fp.SetOrientationDegrees(rot)
        if len(f) > 4 and f[4] == 'B':
            fp.Flip(fp.GetPosition(), pcbnew.FLIP_DIRECTION_LEFT_RIGHT)
        print('置いた', ref, f'{lib}:{name}', c.findtext('value'), f'({x},{y}) {rot}°', 'B' if len(f) > 4 else 'F')
    board.Save(cp)
    return 0


def do_nets(src, netfile, cp, keep=()):
    """回路図の結線表（kicad-cli sch export netlist --format kicadxml）のとおりに、写しのパッドの網を付け替える。
    名前だけ変わった網（パッドの組が同じ）は線・ビア・面ごと名前を替える。パッドを失った網は、面のない網なら線と
    ビアを全部はがし（失ったパッドへの線が別の網とつながるのを防ぐ）、面のある網（電源）は失ったパッドに触る線だけ
    はがす。パッドが増えただけの網は線を残す（増えた分は配線で足す）。"""
    import collections
    import xml.etree.ElementTree as ET
    do_import(src, '-', cp)
    board = pcbnew.LoadBoard(cp)
    new = {}
    for n in ET.parse(netfile).getroot().iter('net'):
        for nd in n.iter('node'):
            new[(nd.get('ref'), nd.get('pin'))] = n.get('name')
    # 結線表の XML は名前の中の / を戻して書く（盤では {slash}）。盤の名前に合うものは盤の名前で数える
    plain = {}
    for fp in board.GetFootprints():
        for p in fp.Pads():
            plain[p.GetNetname().replace('{slash}', '/')] = p.GetNetname()
    new = {k: plain.get(v, v) for k, v in new.items()}
    pads, old_m, new_m = {}, collections.defaultdict(set), collections.defaultdict(set)
    for fp in board.GetFootprints():
        for p in fp.Pads():
            k = (fp.GetReference(), p.GetNumber())
            if k in new:
                pads[k] = p
                old_m[p.GetNetname()].add(k)
                new_m[new[k]].add(k)
    rename = {o: new[next(iter(ks))] for o, ks in old_m.items()
              if new[next(iter(ks))] != o and new_m[new[next(iter(ks))]] == ks}
    moved = [k for k, p in pads.items() if new[k] != rename.get(p.GetNetname(), p.GetNetname())]
    lost = {pads[k].GetNetname() for k in moved}
    zones = list(board.Zones())          # 線を外した後に Zones() をたどると型を失う（KiCad 10 の swig）
    zone_nets = {z.GetNetname() for z in zones} | set(keep)
    lost_pads = collections.defaultdict(list)
    for k in moved:
        lost_pads[pads[k].GetNetname()].append(pads[k])

    def net(name):
        ni = board.FindNet(name)
        if ni is None:
            ni = pcbnew.NETINFO_ITEM(board, name)
            board.Add(ni)
        return ni

    gone = collections.Counter()
    for t in list(board.GetTracks()):
        t.thisown = False                # 終わりに swig が「destructor がない」と 1 本ずつ書くのを止める
        n = t.GetNetname()
        if n in rename:
            t.SetNet(net(rename[n]))
        elif n in lost:
            if n in zone_nets:
                ends = [t.GetPosition()] if t.Type() == pcbnew.PCB_VIA_T else [t.GetStart(), t.GetEnd()]
                if not any(p.HitTest(e) for p in lost_pads[n] for e in ends):
                    continue
            board.Remove(t)
            gone[n] += 1
    for z in zones:
        if z.GetNetname() in rename:
            z.SetNet(net(rename[z.GetNetname()]))
    for k in moved:
        pads[k].SetNet(net(new[k]))
    board.Save(cp)
    print('名前だけ変わった網', len(rename), '付け替えたパッド', len(moved))
    for o in sorted(rename):
        print('  ', o, '→', rename[o])
    for k in sorted(moved):
        print('  ', f'{k[0]}.{k[1]}', '→', new[k])
    print('はがした線とビア', dict(gone))
    return 0


if __name__ == '__main__':
    if sys.argv[1] == 'import':
        sys.exit(do_import(*sys.argv[2:5]))
    if sys.argv[1] == 'nets':
        sys.exit(do_nets(*sys.argv[2:5], keep=sys.argv[5:]))
    if sys.argv[1] == 'add':
        sys.exit(do_add(*sys.argv[2:5], sys.argv[5:]))
    if sys.argv[1] == 'layers':
        sys.exit(do_layers(sys.argv[2], sys.argv[3], sys.argv[4:]))
    sys.exit(do_stubs(sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5:]))
