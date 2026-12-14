"""盤の線を線路として見る点検（OI-126。pcb.md §05 の 9）。

    py tools/schematic/lines.py                 # クロックの入力のあるネットを、駆動から最も遠い受け手までの時間の順に
    py tools/schematic/lines.py --all           # 全部のネット
    py tools/schematic/lines.py --net 'a:C16'   # 名前（盤:ネット）が正規表現に合うネットだけ

盤の .kicad_pcb の線（segment）を点でつないだグラフにし、駆動のパッドから受け手のパッドまでの道を、対のコネクタを渡って
最短の時間で求める（線の合計の長さではなく、木の中の道の長さ）。A と B の間の平らなケーブルは CABLE_MM の長さで足す。
外層・内層・ケーブルの速さは下の値 [P]。「負荷つき」は、受け手の入力の容量が線に分布するとして、
遅れを √(1 + 入力の容量 / 線の容量) 倍したもの [P]。

TTL の縁（S・PAL・ALS で 2〜3 ns）に対して、片道の遅れが縁の半分を超えると、反射が縁の途中に戻る（線路として扱う）。
多くの受け手を 1 本の出力で駆動する線では、駆動の側の受け手に、振幅の途中で止まった段の縁が届く [P]。
"""
import argparse
import collections
import contextlib
import heapq
import io
import math
import pathlib
import re
import sys
import tomllib

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import review  # noqa: E402

V_OUT = 6.1      # ns/m：外層（マイクロストリップ。FR-4 の実効の比誘電率 約 3.3）[P]
V_IN = 7.1       # ns/m：内層（ストリップ線。FR-4 の 4.5）[P]
V_CABLE = 5.3    # ns/m：平らなケーブル（PVC）[P]
CABLE_MM = 100   # A と B の間のケーブル：35 mm の間に、点検で B を持ち上げる余りを足す（DR-047、DR-184）[P]
CABLES = {('a', 'J1'), ('a', 'J2'), ('a', 'J3'), ('a', 'J4')}
PAD_MM = 0.8     # 線の端をパッドにつなぐ距離（パッドは 1.5 mm 角か丸。DR-190）
EDGE_NS = 2.5    # 縁の時間の目安（S・PAL・ALS）。片道がこの半分を超えると線路として扱う。印は片道がこれを超えるもの
CLKPIN = re.compile(r'(~\{)?(CLK|CK|CP|C|CLK\d|[12]CLK|[12]C|CLKA|CLKB|G|LE|CLOCK)\}?')


def read_board(path):
    """(パッド, 盤のネット → [(x1, y1, x2, y2, 層)])。"""
    pads, _ = review.pcb_read(path)
    t = path.read_text(encoding='utf-8')
    segs = collections.defaultdict(list)
    for m in re.finditer(r'\(segment\s*\(start ([-\d.]+) ([-\d.]+)\)\s*\(end ([-\d.]+) ([-\d.]+)\)'
                         r'(?:(?!\(segment).)*?\(layer "([^"]+)"\)(?:(?!\(segment).)*?\(net "([^"]*)"\)', t, re.S):
        x1, y1, x2, y2 = map(float, m.group(1, 2, 3, 4))
        segs[m.group(6)].append((x1, y1, x2, y2, m.group(5)))
    return pads, segs


def _key(x, y):
    return (round(x * 100), round(y * 100))


def graph(segs, padpts):
    """点 → [(点, ns, mm)]。端点は 0.01 mm で丸めてつなぐ。線の途中に乗る端点（T 字）と、パッドの近くの端点もつなぐ。
    層の間はビアと THT のパッドでつながるので、層は速さにだけ使う。"""
    g = collections.defaultdict(list)

    def edge(a, b, mm, v):
        g[a].append((b, mm * v / 1000, mm))
        g[b].append((a, mm * v / 1000, mm))

    ends = [(x, y) for x1, y1, x2, y2, _ in segs for x, y in ((x1, y1), (x2, y2))]
    for x1, y1, x2, y2, layer in segs:
        v = V_OUT if layer in ('F.Cu', 'B.Cu') else V_IN
        edge(_key(x1, y1), _key(x2, y2), math.hypot(x2 - x1, y2 - y1), v)
        dx, dy = x2 - x1, y2 - y1
        l2 = dx * dx + dy * dy
        if l2 == 0:
            continue
        for px, py in ends:
            u = ((px - x1) * dx + (py - y1) * dy) / l2
            if 0.001 < u < 0.999 and abs((px - x1) * dy - (py - y1) * dx) / math.sqrt(l2) < 0.01:
                edge(_key(px, py), _key(x1, y1), u * math.sqrt(l2), v)
                edge(_key(px, py), _key(x2, y2), (1 - u) * math.sqrt(l2), v)
    for name, (px, py) in padpts.items():
        for ex, ey in ends:
            if math.hypot(ex - px, ey - py) < PAD_MM:
                edge(('pad',) + name, _key(ex, ey), 0, 0)
        for x1, y1, x2, y2, layer in segs:          # 線の途中に乗ったパッド（線がパッドの上を通る）
            dx, dy = x2 - x1, y2 - y1
            l2 = dx * dx + dy * dy
            if l2 == 0:
                continue
            u = ((px - x1) * dx + (py - y1) * dy) / l2
            if 0.001 < u < 0.999 and abs((px - x1) * dy - (py - y1) * dx) / math.sqrt(l2) < PAD_MM:
                v = V_OUT if layer in ('F.Cu', 'B.Cu') else V_IN
                q = _key(x1 + u * dx, y1 + u * dy)
                edge(q, _key(x1, y1), u * math.sqrt(l2), v)
                edge(q, _key(x2, y2), (1 - u) * math.sqrt(l2), v)
                edge(('pad',) + name, q, 0, 0)
    return g


def dijkstra(g, src):
    dist = {src: (0.0, 0.0)}
    h = [(0.0, 0.0, 0, src)]
    k = 0
    while h:
        t, mm, _, u = heapq.heappop(h)
        if dist[u][0] < t:
            continue
        for v, dt, dm in g[u]:
            if t + dt < dist.get(v, (1e9,))[0]:
                dist[v] = (t + dt, mm + dm)
                k += 1
                heapq.heappush(h, (t + dt, mm + dm, k, v))
    return dist


class Lines:
    def __init__(self):
        with contextlib.redirect_stdout(io.StringIO()):
            self.s = review.System()
            self.lens = review.trace_lengths(self.s)
        self.boards = {b: read_board(review.pcb_path(b)) for b in self.s.boards if review.pcb_path(b)}
        self.mate = {}
        for b in self.s.boards:
            with open(HERE / 'boards' / f'{b}.toml', 'rb') as f:
                for p in tomllib.load(f).get('part', []):
                    if 'mate' in p:
                        b2, j2 = p['mate'].split(':')
                        self.mate[(b, p['ref'])] = (b2, j2)
                        self.mate[(b2, j2)] = (b, p['ref'])
        self.graphs = {}

    def _graph(self, b, net):
        if (b, net) not in self.graphs:
            pads, segs = self.boards[b]
            pts = {(ref, n): (x, y) for (ref, n), (x, y, nn) in pads.items() if nn == net}
            self.graphs[(b, net)] = graph(segs.get(net, []), pts)
        return self.graphs[(b, net)]

    def reach(self, b, ref, n):
        """(盤, 記号, ピン) から系の全部のパッドへの (ns, mm)。コネクタを渡る。"""
        out = {}
        todo = [((b, ref, n), 0.0, 0.0)]
        seen = set()
        while todo:
            (bb, rr, nn), t0, m0 = todo.pop()
            if (bb, rr, nn) in seen or bb not in self.boards:
                continue
            seen.add((bb, rr, nn))
            net = self.boards[bb][0].get((rr, nn), (0, 0, None))[2]
            if net is None:
                continue
            for k, (t, mm) in dijkstra(self._graph(bb, net), ('pad', rr, nn)).items():
                if k[0] != 'pad':
                    continue
                at = (bb, k[1], k[2])
                if at not in out or out[at][0] > t0 + t:
                    out[at] = (t0 + t, m0 + mm)
                if (bb, k[1]) in self.mate and at != (bb, rr, nn):
                    cable = (bb, k[1]) in CABLES or self.mate[(bb, k[1])] in CABLES
                    b3, j3 = self.mate[(bb, k[1])]
                    todo.append(((b3, j3, k[2]), t0 + t + (CABLE_MM * V_CABLE / 1000 if cable else 0),
                                 m0 + mm + (CABLE_MM if cable else 0)))
        return out

    def row(self, i):
        """ネット i の (最も遠い受け手までの ns, mm, 駆動, 受け手, 受け手の数, クロックの入力の数, 入力 pF, 線 pF, 負荷つき ns)。"""
        s = self.s
        members = s.members(i)
        drivers = [m for m in members if s.pins[(m[0], m[1])][m[2]].etype in review.DRIVE]
        recv = [m for m in members if s.pins[(m[0], m[1])][m[2]].etype == 'input']
        if not drivers or not recv:
            return None
        clk = [m for m in recv if CLKPIN.fullmatch(s.pins[(m[0], m[1])][m[2]].name or '')]
        best = None
        for d in drivers[:4]:
            out = self.reach(*d)
            far = [(out[m], m) for m in recv if m in out]
            if far:
                (t, mm), m = max(far)
                if best is None or t > best[0]:
                    best = (t, mm, d, m)
        if best is None:
            return None
        t, mm, d, m = best
        cin = review.analyse(s, i)['cap']
        cline = review.PF_PER_MM * self.lens.get(i, 0)
        loaded = t * math.sqrt(1 + cin / cline) if cline else t
        return t, mm, d, m, len(recv), len(clk), cin, cline, loaded


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--all', action='store_true', help='クロックの入力のないネットも並べる')
    ap.add_argument('--net', metavar='正規表現', help='盤:ネットの名前が合うものだけ')
    ap.add_argument('--top', type=int, default=30)
    a = ap.parse_args(argv)
    L = Lines()
    s = L.s
    pat = re.compile(a.net) if a.net else None
    rows = []
    for i, grp in enumerate(s.nets):
        if s.is_power(i) or any(n == 'GND' for _, n in grp):
            continue
        if pat and not any(pat.fullmatch(f'{b}:{n}') for b, n in grp):
            continue
        r = L.row(i)
        if r is None or (not a.all and not pat and r[5] == 0):
            continue
        rows.append(r + (s.label(i),))
    rows.sort(key=lambda r: -r[8])
    print(f'駆動から最も遠い受け手まで（ケーブル {CABLE_MM} mm。外層 {V_OUT}・内層 {V_IN}・ケーブル {V_CABLE} ns/m）[P]')
    print('  負荷つき  道の時間   道の長さ  受け手 クロック  入力/線 の容量   駆動 → 最も遠い受け手   ネット')
    for t, mm, d, m, nr, nc, cin, cline, loaded, lab in rows[:a.top]:
        flag = ('＊' if loaded > 2 * EDGE_NS else '・' if loaded > EDGE_NS else '  ') if nc else '  '
        drv = f'{d[0]}:{d[1]}（{s.part(d[0], d[1])["value"]}）'
        print(f'{flag}{loaded:5.1f} ns  {t:5.2f} ns  {mm:6.0f} mm  {nr:4d}  {nc:4d}   {cin:4.0f}/{cline:4.0f} pF   '
              f'{drv} → {m[0]}:{m[1]}.{m[2]}   {lab[:48]}')
    print(f'クロックの入力があり、負荷つきの片道が縁（{EDGE_NS} ns）を超えるもの：・、その 2 倍を超えるもの：＊。'
          f'片道が縁の半分を超える線は 40 cm の盤では普通で、TTL の入力の留めのダイオードが反射を抑える [P]')


if __name__ == '__main__':
    main()
