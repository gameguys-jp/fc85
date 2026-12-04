"""Freerouting の SES（Specctra のセッション）を読み、配線とビアを Konnect の API で KiCad の開いた盤に描く。

Konnect の export_specctra_dsn と apply_specctra_ses は、2 層・表面の部品・丸と四角のパッドに限る（DIP の
1 番ピンの角丸や、下面のソケットで断る）。そこで DSN は KiCad 同梱の Python の pcbnew で盤の写しから書き出し
（tools/schematic/route.py）、配線の結果はこの道具で 1 本ずつ route_trace・add_via で入れる。盤のファイルは
文字で書き換えない。

  py tools/schematic/ses.py <基板> <in.ses> [--dry] [--missing | --replace]

描いたあと盤を保存し、保存した盤のファイル（読むだけ）と SES を突き合わせて、欠けた線とビアを入れ直す。
500 本ごとにも保存する。KiCad が落ちたら、開き直した盤に --missing で続ける。
--dry は数えるだけ。--missing は、前に描いた盤に欠けた分だけを入れる。
--replace は、盤にあって SES にない線とビアを先に消す（引き直した SES に差し替える）。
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
    ap.add_argument('--missing', action='store_true',
                    help='保存した盤と突き合わせ、欠けた線とビアだけ入れる（網の違うビアは消す）')
    ap.add_argument('--replace', action='store_true',
                    help='盤にあって SES にない線とビアを先に消し、欠けた分を入れる（引き直した SES に差し替える）')
    a = ap.parse_args()
    pcb = str(ROOT / 'hardware' / 'pcb' / a.board / f'fc85_{a.board}.kicad_pcb')
    wires, vias = read(a.ses)
    segs = [(n, l, w, p[i], p[i + 1]) for n, l, w, p in wires for i in range(len(p) - 1) if p[i] != p[i + 1]]
    nets = {n for n, *_ in wires} | {v[0] for v in vias}
    print(f'配線 {len(wires)} 本（線分 {len(segs)}）、ビア {len(vias)}、ネット {len(nets)}')
    if a.dry:
        return
    with Konnect() as k:
        k.load('pcb_routing', 'pcb_board', 'pcb_components', 'project')
        if a.replace:
            extra(k, pcb, segs, vias)
        if a.missing or a.replace:
            segs, vias = missing(k, pcb, segs, vias)
        # 描く → 保存 → 保存した盤と突き合わせて欠けを入れ直す（KiCad は、描いた直後に面の塗り直しなどが
        # 重なると、受け付けた変更を落とすことがある。LOG-48）
        for rnd in range(4):
            draw(k, pcb, segs, vias)
            segs, vias = missing(k, pcb, segs, vias)
            if not segs and not vias:
                print('保存した盤に全部ある')
                return 0
        print('欠けが残った', len(segs), len(vias))
        return 1


def draw(k, pcb, segs, vias):
    t0, bad = time.time(), []
    for i, (n, l, w, p, q) in enumerate(segs):
        for tries in range(6):
            try:
                k.call('route_trace', board=pcb, net_name=n, layer=l, width=w, x1=p[0], y1=p[1], x2=q[0], y2=q[1])
                break
            except KonnectError as e:
                if 'AS_NOT_READY' not in str(e) and 'AS_BUSY' not in str(e):
                    bad.append((n, l, p, q, str(e)[:200]))
                    break
                if tries == 5:
                    raise SystemExit(f'KiCad が答えない（線分 {i}）。盤を開き直し、--missing で続ける')
                time.sleep(5)
        if i % 500 == 499:
            # 途中で保存する（KiCad は数千本を続けて描くと落ちることがあり、保存した分から --missing で続ける）
            save(k, pcb)
            print(f'  線分 {i + 1}/{len(segs)}  {time.time() - t0:.0f} 秒', flush=True)
    for n, x, y, d, h in vias:
        try:
            k.call('add_via', board=pcb, net_name=n, x=x, y=y, pad_size=d, drill=h)
        except KonnectError as e:
            bad.append((n, 'via', (x, y), None, str(e)[:200]))
    print(f'描いた 線分 {len(segs)}、ビア {len(vias)}、失敗 {len(bad)}、{time.time() - t0:.0f} 秒')
    for b in bad[:10]:
        print('  失敗', b)


def saved(pcb):
    """保存した盤のファイルを読むだけで、線分 {(層, 網, 端, 端): uuid} とビア {位置: (網, uuid)} を出す。"""
    t = Path(pcb).read_text(encoding='utf-8')
    r = lambda v: round(float(v), 3)
    seg = {}
    for m in re.finditer(r'\(segment\s*\(start ([-\d.]+) ([-\d.]+)\)\s*\(end ([-\d.]+) ([-\d.]+)\)'
                         r'.*?\(layer "([^"]+)"\)\s*\(net "([^"]*)"\)\s*\(uuid "([^"]+)"\)', t, re.S):
        p, q = (r(m.group(1)), r(m.group(2))), (r(m.group(3)), r(m.group(4)))
        seg[(m.group(5), m.group(6), min(p, q), max(p, q))] = m.group(7)
    via = {}
    for m in re.finditer(r'\(via\s*(?:\(\w+[^()]*\)\s*)*?\(at ([-\d.]+) ([-\d.]+)\).*?\(net "([^"]*)"\)\s*'
                         r'\(uuid "([^"]+)"\)', t, re.S):
        via[(r(m.group(1)), r(m.group(2)))] = (m.group(3), m.group(4))
    return seg, via


def save(k, pcb):
    """KiCad が答えるようになるのを待って保存する。"""
    for _ in range(30):
        try:
            k.call('get_component_list', board=pcb)
            k.call('save_project')
            return
        except KonnectError as e:
            if not any(s in str(e) for s in ('AS_NOT_READY', 'AS_BUSY', 'AS_UNHANDLED', 'not running')):
                raise
            time.sleep(5)
    raise SystemExit('KiCad が答えない（落ちたら盤を開き直し、--missing で続ける）')


def key(s):
    r = lambda v: round(v, 3)
    p, q = (r(s[3][0]), r(s[3][1])), (r(s[4][0]), r(s[4][1]))
    return s[1], s[0], min(p, q), max(p, q)


def extra(k, pcb, segs, vias):
    """盤にあって SES にない線分とビアを消す（引き直した SES に差し替える）。"""
    save(k, pcb)
    have, hv = saved(pcb)
    want = {key(s) for s in segs}
    wv = {(round(v[1], 3), round(v[2], 3), v[0]) for v in vias}
    gone = [u for kk, u in have.items() if kk not in want] + \
           [u for (x, y), (n, u) in hv.items() if (x, y, n) not in wv]
    print(f'SES にない線分とビアを消す {len(gone)}')
    t0, via_ids = time.time(), {vu for _, vu in hv.values()}
    for i, u in enumerate(gone):
        tool = 'delete_via' if u in via_ids else 'delete_trace'
        for tries in range(6):
            try:
                k.call(tool, board=pcb, uuid=u)
                break
            except KonnectError as e:
                if 'AS_NOT_READY' not in str(e) and 'AS_BUSY' not in str(e):
                    print('  消せない', u, str(e)[:160])
                    break
                if tries == 5:
                    raise SystemExit('KiCad が答えない。盤を開き直し、--replace で続ける')
                time.sleep(5)
        if i % 500 == 499:
            save(k, pcb)
            print(f'  消した {i + 1}/{len(gone)}  {time.time() - t0:.0f} 秒', flush=True)


def missing(k, pcb, segs, vias):
    """盤を保存し、保存した盤にない線分とビアを返す。網の違うビア（KiCad が面の網に付け替えたもの）は消す。"""
    save(k, pcb)
    have, hv = saved(pcb)
    r = lambda v: round(v, 3)
    ms = [s for s in segs if key(s) not in have]
    mv = []
    for v in vias:
        got = hv.get((r(v[1]), r(v[2])))
        if got and got[0] == v[0]:
            continue
        if got:
            print('  網の違うビアを消す', v[0], got)
            k.call('delete_via', board=pcb, uuid=got[1])
        mv.append(v)
    print(f'保存した盤との突き合わせ：欠けた線分 {len(ms)}、ビア {len(mv)}')
    return ms, mv


if __name__ == '__main__':
    sys.exit(main())
