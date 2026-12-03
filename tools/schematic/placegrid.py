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


class Packer:
    def __init__(self, court, caps=None):
        self.court = court
        self.caps = caps or {}
        self.P = {}
        self.taken = []          # (箱, 名前)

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
            for c, cx, cyy, cb in spots:
                self.P[c] = (round(cx, 4), round(cyy, 4), 0)
                self.taken.append((cb, c))
        return left
