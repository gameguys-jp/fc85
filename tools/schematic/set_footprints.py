"""回路図の部品の足の欄を、結線表（netlist.py の JSON）の足にそろえる（Konnect で。回路図は読むだけで探す）。
boards/<基板>.toml の [footprints] で足を替えたとき、回路図を描き直さずに足だけを直す（DR-190）。

  py tools/schematic/set_footprints.py <基板> [--dry]

本機のライブラリ（fc85）がプロジェクトの足のライブラリの表にないときは登録する。
"""
import argparse
import json
import re
import sys
import tomllib
from pathlib import Path

from konnect import Konnect

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument('board')
    ap.add_argument('--dry', action='store_true')
    a = ap.parse_args(argv)
    board = tomllib.loads((HERE / 'boards' / f'{a.board}.toml').read_text(encoding='utf-8'))
    want = {r: p['footprint'] for r, p in
            json.loads((ROOT / 'emulator' / 'target' / 'schematic' / f'{a.board}.json').read_text(encoding='utf-8'))['parts'].items()}
    folder = (ROOT / board['schematic']).parent
    edits = {}
    for s in board['sheet']:
        sch = folder / s['file']
        t = sch.read_text(encoding='utf-8')
        for blk in t.split('\n\t(symbol\n')[1:]:
            ref = re.search(r'\(property "Reference" "([^"]+)"', blk)
            fp = re.search(r'\(property "Footprint" "([^"]*)"', blk)
            if ref and fp and ref.group(1) in want and fp.group(1) != want[ref.group(1)]:
                edits.setdefault(str(sch), {})[ref.group(1)] = want[ref.group(1)]
    n = sum(len(v) for v in edits.values())
    print(f'足を直す部品 {n}（シート {len(edits)}）')
    if a.dry or not n:
        return 0
    with Konnect() as k:
        k.load('sch_components', 'sch_batch', 'library')
        if any(fp.startswith('fc85:') for v in edits.values() for fp in v.values()):
            table = folder / 'fp-lib-table'
            if not table.exists() or '"fc85"' not in table.read_text(encoding='utf-8'):
                # 表には盤のフォルダからの相対の場所を書く（ローカルの絶対パスを残さない。A の表と同じ）
                print(k.call('register_footprint_library', nickname='fc85', library_path='${KIPRJMOD}/../../lib/fc85.pretty',
                             scope='project', project=str(ROOT / board['project'])))
        for sch, v in edits.items():
            items = [{'reference': r, 'footprint': f} for r, f in sorted(v.items())]
            for i in range(0, len(items), 60):
                k.call('batch_edit_schematic_components', schematic=sch, edits=items[i:i + 60])
            print(Path(sch).name, len(items))
    return 0


if __name__ == '__main__':
    sys.exit(main())
