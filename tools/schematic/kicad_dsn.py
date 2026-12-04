"""KiCad 同梱の Python（pcbnew）で、盤の写しから Specctra DSN を書き出す。元の盤とプロジェクトは読むだけ。
route.py が呼ぶ：  <KiCad の python> kicad_dsn.py <board.kicad_pcb> <out.dsn>"""
import os
import shutil
import sys
import tempfile

import pcbnew

src, out = sys.argv[1], sys.argv[2]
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
    sys.exit(0 if ok else 1)
finally:
    shutil.rmtree(tmp, ignore_errors=True)
