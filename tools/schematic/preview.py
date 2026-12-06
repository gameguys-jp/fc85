"""Freerouting の SES を、盤の写しで下見し、よければ閉じた盤に入れる（pcb.md §05 の 7）。

  py tools/schematic/preview.py <基板> <SES> <作業のフォルダ> [--layers n 網:層:層 層=種類 ...] [--apply]

1. 写しに SES を入れ（KiCad の Python。kicad_preview.py import）、kicad-cli で面を塗り直して DRC をかける。
   --layers は、入れる前に写しの銅の層の数・面の層・層の種類を変える（例 `--layers 6 +5V:In2.Cu:In4.Cu In2.Cu=signal In4.Cu=power`）。
2. スポーク不足（starved_thermal）のパッドがあれば、パッドから面の塗りへ入る短い線を写しに足し
   （kicad_preview.py stubs）、もう一度 DRC をかける。足した線を入れた SES（<SES の名前>_stubs.ses）を書く。
3. --apply：写しの DRC がエラー 0・未接続 0 なら、同じ手順（層の変更、SES）を元の盤に当て、kicad-cli で
   塗り直して保存し、DRC をかける。KiCad でその盤を開いていないこと（開いていると、画面の保存で上書きされる）。
   元の盤を KiCad の Python で書く手は DR-189 で退けているので、使うのはユーザーの了解を得てから。
   了解がなければ、盤を KiCad で開いて `ses.py <基板> <SES> --replace` で描く（--layers の変更は Konnect とユーザーの手で）。

塗り直しと DRC は KiCad の画面を使わないので、大きい盤でも KiCad が落ちない（画面の塗り直しは A で落ちた。LOG-54）。
環境変数：KICAD_PYTHON（既定は C:/Program Files/KiCad/10.0/bin/python.exe）、KICAD_CLI（既定は同じフォルダの kicad-cli.exe）。
"""
import argparse
import collections
import json
import os
import re
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
PY = os.environ.get('KICAD_PYTHON', 'C:/Program Files/KiCad/10.0/bin/python.exe')
CLI = os.environ.get('KICAD_CLI', str(Path(PY).with_name('kicad-cli.exe')))
ENV = {**os.environ, 'PYTHONIOENCODING': 'utf-8'}


def kpy(*args):
    r = subprocess.run([PY, str(HERE / 'kicad_preview.py'), *map(str, args)], capture_output=True,
                       encoding='utf-8', errors='replace', env=ENV)
    print(r.stdout.strip() or r.stderr.strip()[-500:])
    return r.returncode


def drc(pcb, out):
    """面を塗り直して保存し、DRC の (エラーの種類ごとの数, 未接続の数, スポーク不足の [x,y,層]) を返す。"""
    subprocess.run([CLI, 'pcb', 'drc', '--refill-zones', '--save-board', '--format', 'json', '--severity-all',
                    '-o', str(out), str(pcb)], capture_output=True, env=ENV)
    d = json.loads(Path(out).read_text(encoding='utf-8'))
    err = collections.Counter(v['type'] for v in d['violations'] if v['severity'] == 'error')
    starved = []
    for v in d['violations']:
        if v['type'] == 'starved_thermal':
            lay = re.search(r'\b([FB]\.Cu|In\d+\.Cu)\b', v['description'])
            pad = v['items'][-1]['pos']
            starved.append(f"{pad['x']},{pad['y']},{lay.group(1) if lay else 'F.Cu'}")
    for v in d['violations']:
        if v['severity'] == 'error' and v['type'] != 'starved_thermal':
            print('  ', v['type'], [(i['description'][:70], i['pos']) for i in v['items']])
    un = len(d.get('unconnected_items', []))
    print('DRC のエラー', dict(err) or 0, '未接続', un)
    return err, un, starved


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('board')
    ap.add_argument('ses')
    ap.add_argument('work')
    ap.add_argument('--layers', nargs='+', metavar='SPEC', help='銅の層の数、網:前の層:後の層、層=signal|power')
    ap.add_argument('--apply', action='store_true', help='写しがよければ元の盤に入れる')
    ap.add_argument('--ignore-lock', action='store_true',
                    help='ロックのファイルがあっても入れる（KiCad が落ちた跡で、どの KiCad もその盤を開いていないとき）')
    a = ap.parse_args()
    ses, work = Path(a.ses).resolve(), Path(a.work).resolve()
    src = ROOT / 'hardware' / 'pcb' / a.board / f'fc85_{a.board}.kicad_pcb'
    cp = work / f'{ses.stem}_prev' / src.name
    if a.layers:
        if kpy('import', src, '-', cp):        # 写すだけ
            return 1
        kpy('layers', cp, *a.layers)
    if kpy('import', cp if a.layers else src, ses, cp):
        return 1
    err, un, starved = drc(cp, cp.with_suffix('.drc.json'))
    final = ses
    if starved:
        cp2 = work / f'{ses.stem}_stubs' / src.name
        cp2.parent.mkdir(parents=True, exist_ok=True)
        frag = cp2.with_suffix('.txt')
        kpy('stubs', cp, cp2, frag, *starved)
        err, un, starved = drc(cp2, cp2.with_suffix('.drc.json'))
        t = ses.read_text(encoding='utf-8')
        k = t.index('(network_out') + len('(network_out')
        add = frag.read_text(encoding='utf-8').rstrip('\n')
        final = ses.with_name(f'{ses.stem}_stubs.ses')
        final.write_text(t[:k] + '\n' + add + t[k:], encoding='utf-8')
        print('短い線', add.count('(wire'), '→', final)
    if err or un:
        return 1
    if not a.apply:
        return 0
    lock = src.with_name(f'~{src.name}.lck')
    if lock.exists() and not a.ignore_lock:
        print('ロックのファイルがある（KiCad で開いているか、落ちた跡）：', lock)
        return 1
    print('元の盤に入れる', src)
    if a.layers:
        kpy('layers', src, *a.layers)
    if kpy('import', src, final, src):
        return 1
    err, un, _ = drc(src, work / f'{ses.stem}_apply.drc.json')
    return 0 if not err and not un else 1


if __name__ == '__main__':
    sys.exit(main())
