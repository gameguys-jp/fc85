"""KiCad 同梱の Python（pcbnew）で盤を扱う。preview.py が呼ぶ。

  <KiCad の python> kicad_preview.py import <元の盤> <SES または -> <写しの盤>
      元の盤（と .kicad_pro）を写し、写しに SES を入れて保存する（盤にある線とビアは SES のものに替わる。- なら写すだけ）。
      写しの盤が元の盤と同じなら、写さずにその盤に入れる（preview.py --apply。KiCad で開いていない盤だけ）。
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


if __name__ == '__main__':
    if sys.argv[1] == 'import':
        sys.exit(do_import(*sys.argv[2:5]))
    if sys.argv[1] == 'layers':
        sys.exit(do_layers(sys.argv[2], sys.argv[3], sys.argv[4:]))
    sys.exit(do_stubs(sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5:]))
