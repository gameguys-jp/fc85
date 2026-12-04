"""Freerouting の SES（Specctra のセッション）を読み、配線とビアを Konnect の API で KiCad の開いた盤に描く。

Konnect の export_specctra_dsn と apply_specctra_ses は、2 層・表面の部品・丸と四角のパッドに限る（DIP の
1 番ピンの角丸や、下面のソケットで断る）。そこで DSN は KiCad 同梱の Python の pcbnew で盤の写しから書き出し
（tools/schematic/route.py）、配線の結果はこの道具で 1 本ずつ route_trace・add_via で入れる。盤のファイルは
文字で書き換えない。

  py tools/schematic/ses.py <基板> <in.ses> [--dry] [--clear]

--dry は数えるだけ。--clear は先に盤の配線とビアを消す（やり直し用）。
"""
import argparse
import re
import sys
import time
from pathlib import Path

from konnect import Konnect, KonnectError

ROOT = Path(__file__).resolve().parents[2]


def sexp(text):
    """S 式を入れ子のリストにする。文字列は "…" を外す。"""
    tok = re.findall(r'"[^"]*"|\(|\)|[^\s()]+', text)
    stack, cur = [], []
    for t in tok:
        if t == '(':
            stack.append(cur)
            cur = []
        elif t == ')':
            done, cur = cur, stack.pop()
            cur.append(done)
        else:
            cur.append(t[1:-1] if t.startswith('"') else t)
    return cur[0]


def find(node, key):
    for c in node:
        if isinstance(c, list) and c and c[0] == key:
            return c
    return None


def findall(node, key):
    return [c for c in node if isinstance(c, list) and c and c[0] == key]


def read(path):
    """SES から (配線, ビア) を出す。配線は (net, layer, 幅 mm, [(x, y) mm…])、ビアは (net, x, y, 外径, 穴)。"""
    s = sexp(Path(path).read_text(encoding='utf-8', errors='replace'))
    routes = find(s, 'routes')
    res = find(routes, 'resolution')
    per_mm = {'um': 1000.0, 'mil': 1 / 0.0254, 'mm': 1.0, 'inch': 1 / 25.4}[res[1]] * float(res[2])
    stacks = {}
    lib = find(routes, 'library_out')
    for ps in findall(lib or [], 'padstack'):
        m = re.search(r'_(\d+):(\d+)_um', ps[1])
        if m:
            stacks[ps[1]] = (int(m.group(1)) / 1000, int(m.group(2)) / 1000)
    wires, vias = [], []
    for net in findall(find(routes, 'network_out') or [], 'net'):
        name = net[1]
        for w in findall(net, 'wire'):
            p = find(w, 'path')
            if not p:
                continue
            layer, width = p[1], float(p[2]) / per_mm
            xy = [float(v) for v in p[3:] if not isinstance(v, list)]
            pts = [(round(xy[i] / per_mm, 4), round(-xy[i + 1] / per_mm, 4)) for i in range(0, len(xy) - 1, 2)]
            wires.append((name, layer, round(width, 4), pts))
        for v in findall(net, 'via'):
            d, h = stacks.get(v[1], (1.0, 0.6))
            vias.append((name, round(float(v[2]) / per_mm, 4), round(-float(v[3]) / per_mm, 4), d, h))
    return wires, vias


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('board')
    ap.add_argument('ses')
    ap.add_argument('--dry', action='store_true')
    ap.add_argument('--clear', action='store_true')
    a = ap.parse_args()
    pcb = str(ROOT / 'hardware' / 'pcb' / a.board / f'fc85_{a.board}.kicad_pcb')
    wires, vias = read(a.ses)
    segs = [(n, l, w, p[i], p[i + 1]) for n, l, w, p in wires for i in range(len(p) - 1) if p[i] != p[i + 1]]
    nets = {n for n, *_ in wires} | {v[0] for v in vias}
    print(f'配線 {len(wires)} 本（線分 {len(segs)}）、ビア {len(vias)}、ネット {len(nets)}')
    if a.dry:
        return
    with Konnect() as k:
        k.load('pcb_routing', 'pcb_board')
        if a.clear:
            old = k.call('query_traces', board=pcb)
            for t in old.get('traces', old.get('tracks', [])):
                k.call('delete_trace', board=pcb, uuid=t['uuid'])
        t0, bad = time.time(), []
        for i, (n, l, w, p, q) in enumerate(segs):
            try:
                k.call('route_trace', board=pcb, net_name=n, layer=l, width=w,
                       x1=p[0], y1=p[1], x2=q[0], y2=q[1])
            except KonnectError as e:
                bad.append((n, l, p, q, str(e)[:200]))
            if i % 500 == 499:
                print(f'  線分 {i + 1}/{len(segs)}  {time.time() - t0:.0f} 秒', flush=True)
        for n, x, y, d, h in vias:
            try:
                k.call('add_via', board=pcb, net_name=n, x=x, y=y, pad_size=d, drill=h)
            except KonnectError as e:
                bad.append((n, 'via', (x, y), None, str(e)[:200]))
        print(f'入れた 線分 {len(segs) - sum(1 for b in bad if b[1] != "via")}、'
              f'ビア {len(vias) - sum(1 for b in bad if b[1] == "via")}、失敗 {len(bad)}、{time.time() - t0:.0f} 秒')
        for b in bad[:10]:
            print('  失敗', b)


if __name__ == '__main__':
    sys.exit(main())
