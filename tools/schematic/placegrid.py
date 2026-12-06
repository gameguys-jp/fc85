"""配置の定義（boards/<基板>_place.py）が使う道具（pcb.md §05 の 7。DR-187）。

- turn・box：KiCad の回転とコートヤードの箱（place.py と同じ計算）
- decaps：boards/<基板>.toml の [[decouple]] から、IC ごとのパスコンの番号
- Packer：DIP を 11.43 mm の列の格子に、行ごとに詰める。パスコンは IC の下に縦に積む。
  予約の箱（ヘッダ、穴など）と、先に置いた部品の箱を避ける。

コートヤードは place.py が Konnect で読み、layout(court) の court(ref) で渡す（足の原点から、回転 0）。
"""
import importlib.util
import math
import pathlib
import tomllib

HERE = pathlib.Path(__file__).resolve().parent
PITCH = 11.43
GRID = 1.27
GAP = 0.25        # コートヤードどうしの隙間


def turn(x, y, r):
    """KiCad の回転（画面で反時計回り、y は下向き）。"""
    return {0: (x, y), 90: (y, -x), 180: (-x, -y), 270: (-y, x)}[round(r) % 360]


def box(cy, x, y, r):
    cs = [turn(a, b, r) for a in (cy[0], cy[2]) for b in (cy[1], cy[3])]
    return (x + min(c[0] for c in cs), y + min(c[1] for c in cs), x + max(c[0] for c in cs), y + max(c[1] for c in cs))


def hit(a, b, gap=GAP):
    return a[0] < b[2] + gap and b[0] < a[2] + gap and a[1] < b[3] + gap and b[1] < a[3] + gap


def up(v, g=GRID):
    return round(math.ceil(v / g - 1e-6) * g, 4)


def decaps(board):
    """IC → パスコンの番号の並び（netlist.py と同じ数え方：first がなければ前の続き）。"""
    t = tomllib.loads((HERE / 'boards' / f'{board}.toml').read_text(encoding='utf-8'))
    m, n = {}, None
    for dc in t.get('decouple', []):
        n = dc.get('first', n)
        for p in dc['parts']:
            m.setdefault(p, []).append(f'C{n}')
            n += 1
    return m


def layout_of(board):
    """ほかの基板の配置の定義（子基板のヘッダの位置を親の基板に写すため）。"""
    path = HERE / 'boards' / f'{board}_place.py'
    spec = importlib.util.spec_from_file_location(f'{board}_place', path)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


POWER = {'+5V', 'GND', 'AGND', '+12V', '-12V', '-5V', '+5VA'}


def adjacency(board):
    """結線表（netlist.py の emulator/target/schematic/<基板>.json）から、部品どうしの共有する線の数。電源は数えない。"""
    import collections
    import json
    d = json.loads((HERE.parents[1] / 'emulator' / 'target' / 'schematic' / f'{board}.json').read_text(encoding='utf-8'))
    adj = collections.defaultdict(collections.Counter)
    for name, pins in d['nets'].items():
        if name in POWER:
            continue
        refs = sorted({r for r, _ in pins})
        for a in refs:
            for b in refs:
                if a != b:
                    adj[a][b] += 1
    return adj


def chain(refs, adj, window=6):
    """refs を、直前に並べた数個と共有する線が多い順につなぐ（最初はそのまま）。同じなら元の順。"""
    rest = list(refs)
    out = [rest.pop(0)] if rest else []
    while rest:
        recent = out[-window:]
        best = max(rest, key=lambda r: (sum(adj[r][p] for p in recent), -rest.index(r)))
        rest.remove(best)
        out.append(best)
    return out


def hole_box(x, y, r=3.5):
    return (x - r, y - r, x + r, y + r)


def nets_of(board):
    """結線表のネット名 → 部品の集合（電源を除く）。"""
    import json
    d = json.loads((HERE.parents[1] / 'emulator' / 'target' / 'schematic' / f'{board}.json').read_text(encoding='utf-8'))
    return {name: {r for r, _ in pins} for name, pins in d['nets'].items() if name not in POWER}


def partition(board, side0, fixed, size, seed=1985, tries=6, iters=200000, tol=0.05):
    """IC を 2 つの場所（0 と 1）に分け直し、両方にまたがるネットの数を減らす（焼きなまし。0 と 1 の IC を入れ替えるので、
    数は変わらない）。B では回路図のシートごとに Temporal の下と DSP の下に分けたので、そのあいだの壁（A とのケーブルと
    Temporal 子基板のヘッダの列）を数百のネットがまたいだ（LOG-56）。
    side0：IC → 0/1 の初め。fixed：ほかの部品 → 0/1（ネットの側を決める。ない部品は数えない）。
    size(ref)：面積の目安。1 の側の合計を初めの ±tol に保つ。種を決めてあるので、毎回同じ結果。新しい side を返す。"""
    nets = nets_of(board)
    hn, refnets = [], {}
    for refs in nets.values():
        mv = [r for r in refs if r in side0]
        if not mv or len(refs) < 2:
            continue
        k = len(hn)
        hn.append((mv, {fixed[r] for r in refs if r in fixed}))
        for r in mv:
            refnets.setdefault(r, []).append(k)
    refs = sorted(side0)
    up0 = sum(size(r) for r in refs if side0[r] == 1)

    def run(rng):
        side = dict(side0)

        def cut(k):
            mv, fx = hn[k]
            return 1 if len({side[r] for r in mv} | fx) == 2 else 0
        cur = sum(cut(k) for k in range(len(hn)))
        up = up0
        t0, t1 = 3.0, 0.02
        over = lambda u: max(0.0, abs(u - up0) - tol * up0)    # noqa: E731
        for i in range(iters):
            a, b = rng.choice(refs), rng.choice(refs)
            if side[a] == side[b]:
                continue
            ks = set(refnets.get(a, [])) | set(refnets.get(b, []))
            old = sum(cut(k) for k in ks)
            side[a], side[b] = side[b], side[a]
            nu = up + (size(b) - size(a) if side[b] == 1 else size(a) - size(b))
            new = sum(cut(k) for k in ks)
            d = new - old + (over(nu) - over(up)) / 50
            t = t0 * (t1 / t0) ** (i / iters)
            if d <= 0 or rng.random() < math.exp(-d / t):
                cur += new - old
                up = nu
            else:
                side[a], side[b] = side[b], side[a]
        return cur, side

    import random
    first = sum(1 for mv, fx in hn if len({side0[r] for r in mv} | fx) == 2)
    best = min((run(random.Random(seed + s)) for s in range(tries)), key=lambda v: v[0])
    print(f'分け直し：両方にまたがるネット {first} → {best[0]}、動いた IC {sum(1 for r in refs if best[1][r] != side0[r])}')
    return best[1]


def improve(P, board, pads, movable, caps, key, wx=1.5, wy=1.0, iters=300000, seed=1985, walls=()):
    """同じ形の IC どうしを入れ替えて、ネットの外接の箱の周長の和（横を wx、縦を wy 倍）を小さくする（焼きなまし）。
    Packer は組を領域の幅いっぱいに行で並べるので、組の中のバスが横に長く走る。B では横に走る配線が
    IC のピンの列を越える所で混み、Freerouting が収まらなかった（LOG-53）。
    P：ref → (x, y, r)。pads(ref)：パッドの番号 → 足の原点からの位置（回転 0）。movable：入れ替えてよい IC。
    caps：IC → パスコン（IC と一緒に動く）。key(ref)：入れ替えられる組の鍵（足とパスコンが同じもの）。
    walls：(x0, x1, y0, y1, w) の並び。ネットのピンが y0 より上と y1 より下の両方にあり、外接の箱が x0–x1 にかかれば、
    w（mm）を足す（コネクタの列のような、縦に越えにくい帯。LOG-56）。
    種を決めてあるので、毎回同じ結果になる。P を書き換えて返す。"""
    import json
    import random
    rng = random.Random(seed)
    d = json.loads((HERE.parents[1] / 'emulator' / 'target' / 'schematic' / f'{board}.json').read_text(encoding='utf-8'))
    netpins, refnets = [], {}
    for name, pins in d['nets'].items():
        if name in POWER:
            continue
        ps = []
        for ref, num in pins:
            if ref in P:
                off = pads(ref).get(str(num))
                if off is not None:
                    ps.append((ref, off[0], off[1]))
        if len({p[0] for p in ps}) < 2:
            continue
        k = len(netpins)
        netpins.append(ps)
        for ref, _, _ in ps:
            refnets.setdefault(ref, set()).add(k)
    pos = dict(P)

    def cost(k):
        xs, ys = [], []
        for ref, dx, dy in netpins[k]:
            x, y, r = pos[ref]
            ox, oy = turn(dx, dy, r)
            xs.append(x + ox)
            ys.append(y + oy)
        c = wx * (max(xs) - min(xs)) + wy * (max(ys) - min(ys))
        for x0, x1, y0, y1, w in walls:
            if min(ys) < y0 and max(ys) > y1 and min(xs) < x1 and max(xs) > x0:
                c += w
        return c

    cur = [cost(k) for k in range(len(netpins))]
    groups = {}
    for ref in movable:
        if ref in P and ref in refnets:
            groups.setdefault(key(ref), []).append(ref)
    groups = [g for g in groups.values() if len(g) > 1]
    if not groups:
        return P
    pool = [g for g in groups for _ in range(len(g))]     # 大きい組ほどよく選ぶ
    total0 = sum(cur)
    slot = {r: r for g in groups for r in g}               # ref → いま居る場所の元の持ち主
    t0, t1 = 20.0, 0.05
    for i in range(iters):
        g = rng.choice(pool)
        a, b = rng.sample(g, 2)
        ks = refnets[a] | refnets[b]
        old = sum(cur[k] for k in ks)
        pos[a], pos[b] = pos[b], pos[a]
        new = {k: cost(k) for k in ks}
        delta = sum(new.values()) - old
        t = t0 * (t1 / t0) ** (i / iters)
        if delta <= 0 or rng.random() < math.exp(-delta / t):
            for k, v in new.items():
                cur[k] = v
            slot[a], slot[b] = slot[b], slot[a]
        else:
            pos[a], pos[b] = pos[b], pos[a]
    out = dict(P)
    for ref, s in slot.items():
        out[ref] = P[s]
        for c, cs in zip(caps.get(ref, []), caps.get(s, [])):
            out[c] = P[cs]
    print(f'入れ替えの焼きなまし：外接の箱の周長（横 {wx}、縦 {wy} 倍）{total0 / 1000:.1f} → {sum(cur) / 1000:.1f} m、'
          f'動いた IC {sum(1 for r, s in slot.items() if r != s)}')
    return out


class Packer:
    def __init__(self, court, caps=None):
        self.court = court
        self.caps = caps or {}
        self.P = {}
        self.taken = []          # (箱, 名前)
        self.packed = set()      # pack が列に積んだ IC（spread が動かす）

    def reserve(self, b, name='予約'):
        self.taken.append((b, name))

    def free(self, b):
        return not any(hit(b, t) for t, _ in self.taken)

    def put(self, ref, x, y, r=0, check=True):
        """一つずつ置く。重なれば例外。"""
        b = box(self.court(ref), x, y, r)
        if check and not self.free(b):
            who = [n for t, n in self.taken if hit(b, t)]
            raise ValueError(f'{ref} が重なる：{who}')
        assert ref not in self.P, ref
        self.P[ref] = (round(x, 4), round(y, 4), r)
        self.taken.append((b, ref))
        return b

    def _ic_with_caps(self, ref, px, py):
        """IC とその下に積むパスコンの、置き場と全体の箱。"""
        ic = box(self.court(ref), px, py, 0)
        spots, bottom = [], ic[3]
        for c in self.caps.get(ref, []):
            cc = self.court(c)
            cy = up(bottom + GAP - cc[1] + 0.01, 0.635)
            cx = px + 2.54
            cb = box(cc, cx, cy, 0)
            spots.append((c, cx, cy, cb))
            bottom = cb[3]
        whole = (min([ic[0]] + [s[3][0] for s in spots]), ic[1], max([ic[2]] + [s[3][2] for s in spots]), bottom)
        return ic, spots, whole

    def flow(self, refs, area, rot=0):
        """小さい部品（抵抗、コンデンサ、ジャンパなど）を area に左上から流し込む。入らなかった部品の並びを返す。"""
        x0, y0, x1, y1 = area
        q = list(refs)
        cx, top, row_b = x0, y0, None
        while q:
            c = box(self.court(q[0]), 0, 0, rot)
            px, py = up(cx - c[0]), up(top - c[1])
            b = (px + c[0], py + c[1], px + c[2], py + c[3])
            if b[2] > x1:
                top = top + GRID if row_b is None else row_b + GAP
                cx, row_b = x0, None
                if top + (c[3] - c[1]) > y1:
                    break
                continue
            if b[3] > y1:
                break
            if not self.free(b):
                cx += GRID
                continue
            ref = q.pop(0)
            self.P[ref] = (round(px, 4), round(py, 4), rot)
            self.taken.append((b, ref))
            cx = b[2] + GAP
            row_b = b[3] if row_b is None else max(row_b, b[3])
        return q

    def _first_free(self, ref, px, py, y1):
        """列 px で、py から下へ、IC とパスコンが空きに入る最初の py。入らなければ None。"""
        cy = self.court(ref)
        while True:
            ic, spots, whole = self._ic_with_caps(ref, px, py)
            if whole[3] > y1:
                return None
            hits = [t for t, _ in self.taken if hit(whole, t)]
            if not hits:
                return py, ic, spots, whole
            py = up(max(t[3] for t in hits) + GAP - cy[1] + 0.01)

    def spread(self, area):
        """area の中で pack が列に積んだ IC（とその下のパスコン）を、列ごとに縦へ均等に広げる。
        詰めたままだと列が上から下までピンの並びになり、横に走る線はピンの間を 1 本ずつしか越えられない。
        IC の間を空けると、そこを横の線がまとめて通る（LOG-53）。列の下の端は、下にある別の部品か area の下の縁。"""
        x0, y0, x1, y1 = area
        units = {}        # 列の x → [(IC, 箱の全体, パスコン)]
        boxes = dict((n, b) for b, n in self.taken)
        for ref in self.packed:
            px, py, r = self.P[ref]
            b = boxes[ref]
            if not (x0 <= b[0] and b[2] <= x1 and y0 <= b[1] and b[3] <= y1):
                continue
            cs = [c for c in self.caps.get(ref, []) if c in boxes]
            whole = (min([b[0]] + [boxes[c][0] for c in cs]), b[1], max([b[2]] + [boxes[c][2] for c in cs]),
                     max([b[3]] + [boxes[c][3] for c in cs]))
            units.setdefault(px, []).append((ref, whole, cs))
        for px in sorted(units):
            us = sorted(units[px], key=lambda u: u[1][1])
            own = {n for u in us for n in [u[0]] + u[2]}
            cx0, cx1 = min(u[1][0] for u in us), max(u[1][2] for u in us)
            top = us[0][1][1]
            # 列の下の端：この列の幅にかかる、ほかの部品（隣の列の幅の広い IC、コネクタ、穴など）のうち、いちばん上のもの
            below = [b[1] for b, n in self.taken if n not in own and b[0] < cx1 + GAP and cx0 < b[2] + GAP and b[1] >= top]
            bottom = min([y1] + [v - GAP for v in below])
            free = bottom - top - sum(u[1][3] - u[1][1] for u in us)
            if free <= GRID:
                continue
            g = free / len(us)          # 列の下の端にも隙間を残す（下の部品やコネクタとの間を線が通る）
            moves, y = {}, top
            for ref, whole, cs in us:
                dy = max(0.0, math.floor((y - whole[1]) / GRID + 1e-6) * GRID)
                for n in [ref] + cs:
                    moves[n] = dy
                y += (whole[3] - whole[1]) + g
            new = [((b[0], b[1] + moves[n], b[2], b[3] + moves[n]), n) if n in moves else (b, n) for b, n in self.taken]
            moved = [(b, n) for b, n in new if n in moves and moves[n] > 0]
            others = [(b, n) for b, n in new if n not in own]
            if any(hit(b, o) for b, n in moved for o, _ in others):
                continue                # ほかの部品に当たる列は詰めたままにする
            self.taken = new
            for n, dy in moves.items():
                x, yy, r = self.P[n]
                self.P[n] = (x, round(yy + dy, 4), r)

    def pack(self, refs, area, x_pitch=PITCH):
        """refs を area（x0, y0, x1, y1）の格子の列に、順に、いちばん上の空き（同じなら左）へ詰める。
        予約やほかの部品で欠けた所も下へずらして使う。入らなかった部品の並びを返す。"""
        x0, y0, x1, y1 = area
        left = []
        for ref in refs:
            cy = self.court(ref)
            base = up(x0 - cy[0] + 0.01)
            best = None
            col = 0
            while True:
                px = base + col * x_pitch
                if px + cy[2] > x1:
                    break
                got = self._first_free(ref, px, up(y0 - cy[1] + 0.01), y1)
                if got and got[3][2] <= x1 and (best is None or got[0] < best[0] - 1e-6):
                    best = got + (px,)
                col += 1
            if best is None:
                left.append(ref)
                continue
            py, ic, spots, whole, px = best
            self.P[ref] = (round(px, 4), round(py, 4), 0)
            self.taken.append((ic, ref))
            self.packed.add(ref)
            for c, cx, cyy, cb in spots:
                self.P[c] = (round(cx, 4), round(cyy, 4), 0)
                self.taken.append((cb, c))
        return left
