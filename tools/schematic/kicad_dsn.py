"""KiCad 同梱の Python（pcbnew）で、盤の写しから Specctra DSN を書き出す。元の盤とプロジェクトは読むだけ。
route.py が呼ぶ：  <KiCad の python> kicad_dsn.py <board.kicad_pcb> <out.dsn>

ネットタイ（NT1 など）の銅の橋は DSN に出ない（パッドだけになる）ので、橋からパッドを除いた形を
銅の層ごとの keepout として足す。足さないと、Freerouting は橋の上やすぐ横に線やビアを置く（LOG-49・LOG-54）。
"""
import os
import re
import shutil
import sys
import tempfile

import pcbnew

src, out = sys.argv[1], sys.argv[2]


def subtract(a, b):
    try:
        a.BooleanSubtract(b)
    except TypeError:        # 古い版は速さの指定を取る
        a.BooleanSubtract(b, pcbnew.SHAPE_POLY_SET.PM_FAST)


def tie_keepouts(board):
    """ネットタイの足の銅の図形から、その足のパッドを除いた形（DSN の keepout の行）。"""
    lines = []
    err = pcbnew.FromMM(0.005)
    for fp in board.GetFootprints():
        if not fp.IsNetTie():
            continue
        for layer, name in ((pcbnew.F_Cu, 'F.Cu'), (pcbnew.B_Cu, 'B.Cu')):
            ps = pcbnew.SHAPE_POLY_SET()
            for g in fp.GraphicalItems():
                if g.IsOnLayer(layer) and g.GetClass() == 'PCB_SHAPE':
                    g.TransformShapeToPolygon(ps, layer, 0, err, pcbnew.ERROR_OUTSIDE)
            if ps.OutlineCount() == 0:
                continue
            pads = pcbnew.SHAPE_POLY_SET()
            for p in fp.Pads():
                if p.IsOnLayer(layer):
                    p.TransformShapeToPolygon(pads, layer, 0, err, pcbnew.ERROR_INSIDE)
            subtract(ps, pads)
            for i in range(ps.OutlineCount()):
                o = ps.Outline(i)
                pts = [o.CPoint(j) for j in range(o.PointCount())]
                pts.append(pts[0])
                xy = '  '.join(f'{p.x / 1000:.1f} {-p.y / 1000:.1f}' for p in pts)
                lines.append(f'    (keepout "{fp.GetReference()}_{name}_{i}" (polygon {name} 0  {xy}))')
    return lines


tmp = tempfile.mkdtemp(prefix='fc85dsn')
try:
    cp = os.path.join(tmp, os.path.basename(src))
    shutil.copyfile(src, cp)
    pro = src[:-len('.kicad_pcb')] + '.kicad_pro'
    if os.path.exists(pro):
        shutil.copyfile(pro, cp[:-len('.kicad_pcb')] + '.kicad_pro')
    board = pcbnew.LoadBoard(cp)
    ok = pcbnew.ExportSpecctraDSN(board, out)
    print('DSN', 'ok' if ok else 'failed', out)
    if ok:
        keep = tie_keepouts(board)
        if keep:
            with open(out, encoding='utf-8') as f:
                t = f.read()
            m = re.search(r'\n(\s*)\(via "', t[t.index('(structure'):])
            k = t.index('(structure') + m.start() + 1
            with open(out, 'w', encoding='utf-8') as f:
                f.write(t[:k] + '\n'.join(keep) + '\n' + t[k:])
            print('ネットタイの橋', len(keep))
    sys.exit(0 if ok else 1)
finally:
    shutil.rmtree(tmp, ignore_errors=True)
