"""v1 の 7 枚の設計の点検（pcb.md §05 の 9 の「設計の点検」）。結線表と盤から、基板をまたいで調べる。

    py tools/schematic/review.py                 # 点検の結果
    py tools/schematic/review.py --all           # 負荷の比が 0.5 を超えるネットを全部
    py tools/schematic/review.py --net b:CLK8    # 1 本のネット（基板:名前）の内訳

部品とつながりは結線表（emulator/target/schematic/<基板>.json。netlist.py が書く）から読む。対になるコネクタ
（boards/*.toml の mate）は同じ番号のピンどうしをつなぎ、基板をまたぐ線を 1 本として数える。
型番ごとの入出力の電流は io.toml。盤（hardware/pcb/<基板>/*.kicad_pcb）からはパッドの位置と配線の長さを読む。

調べること
1. 浮いた入力：つながない入力のピン。CMOS の入力（io.toml の class）は不可。PAL の使わない入力は数だけ出す
   （使わない入力はヒューズを全部切るので、論理に効かない）
2. 開放コレクタ：+5 V への引上げの抵抗があるか
3. 出力の重なり：totem-pole の出力が 2 つ以上あるネット
4. 負荷：ネットごとに、駆動する出力の 1 つ 1 つについて、ほかのピンの入力の電流（3 ステートは切ったときの漏れ）と
   引上げ・引下げの抵抗の電流の和を IOL・IOH と比べる。L は VCC 5.25 V・VOL 0.4 V、H は VOH 2.4 V で数える。
   H では、引上げが VCC 4.75 V から VOH 2.4 V へ流す電流を負荷から引く。
   開放コレクタの H は、引上げが VCC 4.75 V から 2.4 V で流せる電流と比べる
5. 負荷の容量：入力の容量（io.toml の cin）と配線の長さ（1 pF/cm とみる [V]）の和
6. パスコン：IC ごとに、その IC の 0.1 µF（結線表の near）と IC の電源のピンの距離。+5 V と GND の面のある盤は
   両方の足が面に直につながるので、電源のピン（+5 V か GND）の近い方まで。面のない盤は +5 V のピンまで
7. 容量による遅れの増し：駆動する出力ごとに、5 の容量（自分のピンの容量を除く）が資料の試験の負荷（io.toml の cl）を
   超えた分に、1 pF あたりの増し（kpf・kpf2）を掛ける [P]。開放コレクタは、引上げの抵抗と容量で、0.4 V から 2.0 V まで
   上がる時間（VCC 4.75 V で 0.46 RC）を出す。時間の予算に足して確かめるための表で、終わりの値には効かない
比が 1 を超えるネット、CMOS の浮いた入力、引上げのない開放コレクタ、出力の重なり、パスコンのない IC があれば、
終わりの値を 1 にする。
"""
import argparse
import collections
import json
import math
import pathlib
import re
import sys
import tomllib

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import bom  # noqa: E402
import kicadlib  # noqa: E402

ROOT = HERE.parents[1]
POWER = re.compile(r'^([+-]\d|GND|AGND|VCC)')
DRIVE = ('output', 'tri_state', 'bidirectional', 'open_collector', 'open_emitter')
VCC_MAX, VCC_MIN, VOL, VOH = 5.25, 4.75, 0.4, 2.4
PF_PER_MM = 0.1          # 配線の容量の目安（1 pF/cm）[V]
CAP_LIMIT = 150          # 容量の目安の上限（pF）。TTL の資料の時間は 15〜50 pF で測ってある
DECOUPLE_MM = 15         # パスコンの距離の目安（mm）
DELAY_SHOW = 5           # 7 で並べる遅れの増し（ns）
RISE_K = math.log((VCC_MIN - VOL) / (VCC_MIN - 2.0))   # 開放コレクタの立上り：0.4 V から 2.0 V まで RC の何倍か


# ---------------------------------------------------------------- 表

def load_io():
    with open(HERE / 'io.toml', 'rb') as f:
        return tomllib.load(f)


def resolve(io, name, seen=()):
    """行を like をたどって 1 つの dict にする。"""
    row = io[name]
    if 'like' in row and row['like'] not in seen:
        base = dict(resolve(io, row['like'], seen + (name,)))
        pins = dict(base.get('pins', {}))
        pins.update(row.get('pins', {}))
        base.update({k: v for k, v in row.items() if k not in ('like', 'pins', 'src', 'note')})
        base['pins'] = pins
        base['row'] = name
        return base
    out = dict(row)
    out['row'] = name
    return out


def row_for(io, value, part):
    for key in (value, part):
        if key in io and key != 'match':
            return resolve(io, key)
    for pat, name in io['match'].items():
        if re.search(pat, value) or re.search(pat, part):
            return resolve(io, name)
    return None


def pin_params(row, pin_name):
    p = {k: v for k, v in row.items() if k != 'pins'}
    for pat, over in row.get('pins', {}).items():
        if re.search(pat, pin_name):
            p.update(over)
    return p


# ---------------------------------------------------------------- 結線表と盤

def resistance(v):
    m = re.match(r'^([\d.]+)\s*([kKmM]?)', v or '')
    if not m:
        return None
    x = float(m.group(1))
    return x * {'': 1, 'k': 1e3, 'K': 1e3, 'm': 1e6, 'M': 1e6}[m.group(2)]


class System:
    """7 枚の結線表を読み、対のコネクタでつないだネット（系のネット）を作る。"""

    def __init__(self):
        self.io = load_io()
        self.boards = bom.boards()
        self.data = {}
        for b in self.boards:
            self.data[b] = json.loads((bom.NETS / f'{b}.json').read_text(encoding='utf-8'))
        self.pins = {}       # (b, ref) → {番号: Pin}
        self.rows = {}       # (b, ref) → io の行（なければ None）
        self.netof = {}      # (b, ref, 番号) → ネットの名前
        for b, d in self.data.items():
            for ref, p in d['parts'].items():
                self.pins[(b, ref)] = {q.number: q for q in kicadlib.pins(p['symbol'])}
                self.rows[(b, ref)] = row_for(self.io, p['value'], p['part'])
            for name, ps in d['nets'].items():
                for ref, n in ps:
                    self.netof[(b, ref, n)] = name
        self.pal_inputs()
        # 対のコネクタ
        self.mated = set()
        parent = {}

        def find(x):
            while parent.get(x, x) != x:
                parent[x] = parent.get(parent[x], parent[x])
                x = parent[x]
            return x

        for b in self.boards:
            with open(HERE / 'boards' / f'{b}.toml', 'rb') as f:
                t = tomllib.load(f)
            for part in t.get('part', []):
                if 'mate' not in part:
                    continue
                b2, j2 = part['mate'].split(':')
                self.mated |= {(b, part['ref']), (b2, j2)}
                for (bb, ref, n), name in list(self.netof.items()):
                    if bb == b and ref == part['ref']:
                        other = self.netof.get((b2, j2, n))
                        if other is not None:
                            parent[find((b, name))] = find((b2, other))
        groups = collections.defaultdict(list)
        for b, d in self.data.items():
            for name in d['nets']:
                groups[find((b, name))].append((b, name))
        self.nets = sorted(groups.values(), key=lambda g: (self.boards.index(g[0][0]), g[0][1]))
        self.sysof = {m: i for i, g in enumerate(self.nets) for m in g}

    def pal_inputs(self):
        """PAL の I/O のピンで式のないもの（入力に使う）を入力にする。シンボルでは I/O は出力の型なので、
        駆動と数えてしまう（HDEC0 の A1 など）。"""
        sys.path.insert(0, str(ROOT / 'tools' / 'fabric'))
        import palasm
        cache = {}
        for b in self.boards:
            with open(HERE / 'boards' / f'{b}.toml', 'rb') as f:
                parts = tomllib.load(f).get('hdl', {}).get('parts', {})
            for spec in parts.values():
                if not isinstance(spec, dict) or 'pal' not in spec:
                    continue
                path, name = spec['pal'].rsplit(':', 1)
                if path not in cache:
                    cache[path] = {p.name: p for p in palasm.load(ROOT / path)}
                pal = cache[path][name]
                outs = {e.out for e in pal.eqs}
                ref = spec['ref']
                ps = self.pins[(b, ref)]
                for i, pn in enumerate(pal.pins, 1):
                    q = ps.get(str(i))
                    if q is None or q.etype not in DRIVE or pn in outs or (b, ref, str(i)) not in self.netof:
                        continue
                    ps[str(i)] = kicadlib.Pin(q.number, q.name, 'input', q.hidden, q.unit)

    def part(self, b, ref):
        return self.data[b]['parts'][ref]

    def members(self, i):
        """系のネットのピン（b, ref, 番号）。"""
        return [(b, ref, n) for b, name in self.nets[i] for ref, n in self.data[b]['nets'][name]]

    def label(self, i):
        names = []
        for b, name in self.nets[i]:
            s = f'{b}:{name}'
            if s not in names:
                names.append(s)
        return ' = '.join(names[:3]) + (' …' if len(names) > 3 else '')

    def is_power(self, i):
        return any(POWER.match(name) for _, name in self.nets[i])

    def far_end(self, b, ref, n):
        """抵抗の反対の端のネットの名前（抵抗でなければ None）。抵抗の並びは 1 番が共通。"""
        sym = self.part(b, ref)['symbol']
        if sym == 'Device:R':
            other = '2' if n == '1' else '1'
        elif sym.startswith('Device:R_Network'):
            if n == '1':
                return None
            other = '1'
        else:
            return None
        return self.netof.get((b, ref, other))


def pcb_path(b):
    ps = sorted((ROOT / 'hardware' / 'pcb' / b).glob('*.kicad_pcb'))
    return ps[0] if ps else None


def pcb_read(path):
    """(パッド {(ref, パッド): (x, y, 盤のネット)}, 盤のネット → 配線の長さ mm)。"""
    t = path.read_text(encoding='utf-8')
    pads = {}
    for m in re.finditer(r'\n\t\(footprint "([^"]*)"\s*\n(.*?)\n\t\)', t, re.S):
        body = m.group(2)
        ref = re.search(r'\(property "Reference" "([^"]+)"', body).group(1)
        at = re.search(r'^\t\t\(at ([-\d.]+) ([-\d.]+)(?: ([-\d.]+))?\)', body, re.M)
        fx, fy, fr = float(at.group(1)), float(at.group(2)), math.radians(float(at.group(3) or 0))
        for p in re.finditer(r'\(pad "([^"]*)" \w+ \w+\s*\(at ([-\d.]+) ([-\d.]+)[^)]*\)'
                             r'(?:(?!\(pad ).)*?\(net (?:\d+ )?"([^"]*)"\)', body, re.S):
            dx, dy = float(p.group(2)), float(p.group(3))
            pads[(ref, p.group(1))] = (fx + dx * math.cos(fr) + dy * math.sin(fr),
                                       fy - dx * math.sin(fr) + dy * math.cos(fr), p.group(4))
    length = collections.Counter()
    for m in re.finditer(r'\(segment\s*\(start ([-\d.]+) ([-\d.]+)\)\s*\(end ([-\d.]+) ([-\d.]+)\)'
                         r'(?:(?!\(segment).)*?\(net "([^"]*)"\)', t, re.S):
        x1, y1, x2, y2 = map(float, m.group(1, 2, 3, 4))
        length[m.group(5)] += math.hypot(x2 - x1, y2 - y1)
    return pads, length


def plane_nets(path):
    """塗りの面（zone）のあるネットの名前。"""
    t = path.read_text(encoding='utf-8')
    out = set()
    for z in re.finditer(r'\n\t\(zone\s*\n(.*?)\n\t\)', t, re.S):
        m = re.search(r'\(net (?:\d+ )?"([^"]*)"\)', z.group(1).split('(polygon')[0])
        if m:
            out.add(m.group(1))
    return out


# ---------------------------------------------------------------- 点検

def floating(s):
    """つながない入力：(CMOS のもの [(b, ref, 番号, 型番, ピン)], 型番ごとの数)。parts.toml の nc は除く。"""
    with open(HERE / 'parts.toml', 'rb') as f:
        parts_toml = tomllib.load(f)
    bad, count = [], collections.Counter()
    for b, d in s.data.items():
        for ref, n in d['nc']:
            q = s.pins[(b, ref)].get(n)
            p = s.part(b, ref)
            if q is None or q.etype != 'input':
                continue
            if int(n) in parts_toml.get(p['part'], {}).get('nc', []):
                continue
            row = s.rows[(b, ref)] or {}
            pp = pin_params(row, q.name)
            if pp.get('iil', None) == 0 and pp.get('iih', None) == 0:
                continue                      # 発振器の 1 番など、数えない入力
            count[p['value']] += 1
            if pp.get('class') == 'cmos':
                bad.append((b, ref, n, p['value'], q.name))
    return bad, count


def analyse(s, i):
    """系のネット i の負荷。dict（drivers、loads、pull、ext、ratio_l、ratio_h、cap など）。"""
    pins, pull_up, pull_dn, ext, oc = [], [], [], False, []
    for b, ref, n in s.members(i):
        p = s.part(b, ref)
        q = s.pins[(b, ref)].get(n)
        far = s.far_end(b, ref, n)
        if far is not None:
            r = resistance(p['value'])
            if r and POWER.match(far) and far.startswith('+5'):
                pull_up.append((b, ref, r))
            elif r and far in ('GND',):
                pull_dn.append((b, ref, r))
            elif any(r2.startswith('J') and (b, r2) not in s.mated for r2, _ in s.data[b]['nets'][far]):
                ext = True                    # 直列の抵抗の先が外へ出る（MIDI の電流のループなど）
            continue
        if ref.startswith('J') and (b, ref) not in s.mated:
            ext = True
            continue
        row = s.rows[(b, ref)]
        if row is None or q is None:
            continue
        pp = pin_params(row, q.name)
        if pp.get('class') in ('analog',) or q.etype in ('passive', 'power_in', 'no_connect'):
            continue
        if pp.get('oc') and q.etype == 'output':
            q = kicadlib.Pin(q.number, q.name, 'open_collector', q.hidden, q.unit)
        pins.append((b, ref, n, q, pp))
        if q.etype in ('open_collector', 'open_emitter'):
            oc.append((b, ref, n))
    up_l = sum((VCC_MAX - VOL) / r for _, _, r in pull_up) * 1e3      # mA
    up_h = sum((VCC_MIN - VOH) / r for _, _, r in pull_up) * 1e3
    dn_h = sum(VOH / r for _, _, r in pull_dn) * 1e3

    def load(pin, state):
        b, ref, n, q, pp = pin
        if q.etype in ('input', 'bidirectional'):
            return pp.get('iil' if state == 'L' else 'iih', 0)
        if q.etype in ('tri_state', 'open_collector', 'open_emitter'):
            return pp.get('ioz', 0)
        return 0

    drivers = [x for x in pins if x[3].etype in DRIVE and x[4].get('iol', 0) > 0]
    res = {'pins': pins, 'pull_up': pull_up, 'pull_dn': pull_dn, 'ext': ext, 'oc': oc, 'worst': None,
           'ratio_l': 0.0, 'ratio_h': 0.0, 'cap': sum(x[4].get('cin', 0) for x in pins)}
    for d in drivers:
        others = [x for x in pins if x is not d]
        ll = sum(load(x, 'L') for x in others) + up_l
        if d[3].etype in ('open_collector', 'open_emitter'):
            hh = sum(load(x, 'H') for x in others) + d[4].get('ioz', 0)
            rl, rh = ll / d[4]['iol'], (hh / up_h if up_h else (0.0 if ext else float('inf')))
        else:
            hh = max(0.0, sum(load(x, 'H') for x in others) + dn_h - up_h)   # 引上げは H を助ける
            rl, rh = ll / d[4]['iol'], hh / d[4]['ioh'] if d[4].get('ioh') else float('inf')
        if max(rl, rh) > max(res['ratio_l'], res['ratio_h']) or res['worst'] is None:
            res.update(worst=d, ratio_l=rl, ratio_h=rh, load_l=ll, load_h=hh)
    return res


def extra_delay(pp, c):
    """出力の行 pp が容量 c（pF）を駆動するときの、資料の値への遅れの増し（ns）。cl・kpf がなければ None。"""
    cl, k = pp.get('cl'), pp.get('kpf')
    if cl is None or k is None:
        return None
    k2 = pp.get('kpf2', k)
    return k * max(0.0, min(c, 50.0) - cl) + k2 * max(0.0, c - max(cl, 50.0))


def delays(s, i, r, mm):
    """系のネット i（analyse の結果 r、配線 mm）の [(遅れの増し ns, 駆動のピン, 負荷の容量 pF)]。
    開放コレクタは、引上げの抵抗（並列）と容量での立上りの時間を遅れの増しとして返す。"""
    total = r['cap'] + PF_PER_MM * mm
    out = []
    up = sum(1 / rv for _, _, rv in r['pull_up'])
    for d in r['pins']:
        b, ref, n, q, pp = d
        if q.etype not in DRIVE or pp.get('iol', 0) <= 0:
            continue
        c = total - pp.get('cin', 0)
        if q.etype in ('open_collector', 'open_emitter'):
            if up:
                out.append((RISE_K * c / up * 1e-3, d, c))
            continue
        dt = extra_delay(pp, c)
        if dt is not None:
            out.append((dt, d, c))
    return sorted(out, key=lambda x: -x[0])


def describe(s, i, r):
    fam = collections.Counter()
    for b, ref, n, q, pp in r['pins']:
        if r['worst'] is not None and (b, ref, n) == r['worst'][:3]:
            continue
        fam[pp.get('row', '?') + ('' if q.etype == 'input' else f'（{q.etype}）')] += 1
    parts = [f'{k} {v}' for k, v in fam.most_common()]
    parts += [f'引上げ {ref} {int(rv)} Ω' for _, ref, rv in r['pull_up']]
    parts += [f'引下げ {ref} {int(rv)} Ω' for _, ref, rv in r['pull_dn']]
    w = r['worst']
    head = f'{w[0]}:{w[1]}（{s.part(w[0], w[1])["value"]} の {w[3].name}）' if w else '駆動なし'
    return head, '、'.join(parts)


def decoupling(s):
    """[(b, IC, 距離 mm または None)]。パスコンのない IC は距離 None。
    +5 V と GND の両方に面のある盤は、パスコンの足から IC の電源のピン（+5 V か GND）の近い方まで。
    面のない盤は、パスコンの +5 V の足から IC の +5 V のピンまで。"""
    out = []
    for b in s.boards:
        path = pcb_path(b)
        if path is None:
            continue
        pads, _ = pcb_read(path)
        planes = {'+5V', 'GND'} <= plane_nets(path)
        parts = s.data[b]['parts']
        caps = collections.defaultdict(list)
        for ref, p in parts.items():
            if ref.startswith('C') and p.get('near'):
                caps[p['near']].append(ref)
        for ref, p in parts.items():
            if not ref.startswith('U'):
                continue
            row = s.rows[(b, ref)]
            if row is None or row.get('class') == 'analog':
                continue
            nets = ('+5V', 'GND') if planes else ('+5V',)
            pw = [(x, y) for (r2, _), (x, y, net) in pads.items() if r2 == ref and net in nets]
            if not any(net == '+5V' for (r2, _), (_, _, net) in pads.items() if r2 == ref):
                continue
            if not caps.get(ref):
                out.append((b, ref, None))
                continue
            best = min(math.hypot(x - cx, y - cy) for c in caps[ref] for (r2, _), (cx, cy, net) in pads.items()
                       if r2 == c and net in nets for x, y in pw)
            out.append((b, ref, best))
    return out


def trace_lengths(s):
    """系のネット → 配線の長さ（mm）。盤のネットの名前はパッドで結線表のネットに写す。"""
    total = collections.Counter()
    for b in s.boards:
        path = pcb_path(b)
        if path is None:
            continue
        pads, length = pcb_read(path)
        m = {}
        for (ref, pad), (_, _, net) in pads.items():
            name = s.netof.get((b, ref, pad))
            if name is not None:
                m[net] = name
        for net, mm in length.items():
            if net in m:
                total[s.sysof[(b, m[net])]] += mm
    return total


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--all', action='store_true', help='負荷の比が 0.5 を超えるネットを全部出す')
    ap.add_argument('--net', help='1 本のネットの内訳（基板:名前）')
    ap.add_argument('--delay', type=float, metavar='NS', help='容量による遅れの増しが NS ns 以上のネットを全部出す')
    a = ap.parse_args(argv)
    s = System()
    if a.net:
        b, name = a.net.split(':', 1)
        i = s.sysof[(b, name)]
        r = analyse(s, i)
        mm = trace_lengths(s).get(i, 0)
        print(s.label(i))
        print(f'  容量の目安 {r["cap"] + PF_PER_MM * mm:.0f} pF（入力 {r["cap"]:.0f}、配線 {mm / 10:.0f} cm）')
        for b2, ref, n, q, pp in r['pins']:
            print(f'  {b2}:{ref}.{n} {s.part(b2, ref)["value"]} {q.name} {q.etype}  iil {pp.get("iil")} iih {pp.get("iih")} '
                  f'iol {pp.get("iol")} ioh {pp.get("ioh")} ioz {pp.get("ioz")}')
        for kind in ('pull_up', 'pull_dn'):
            for b2, ref, rv in r[kind]:
                print(f'  {kind} {b2}:{ref} {rv:.0f} Ω')
        head, rest = describe(s, i, r)
        print(f'  最も弱い駆動：{head}  L {r["ratio_l"]:.2f}・H {r["ratio_h"]:.2f}')
        for dt, (b2, ref, n, q, pp), c in delays(s, i, r, mm):
            kind = '立上り' if q.etype in ('open_collector', 'open_emitter') else f'cl {pp.get("cl")}'
            print(f'  遅れの増し {dt:5.1f} ns：{b2}:{ref}（{s.part(b2, ref)["value"]} の {q.name}）{c:.0f} pF、{kind}')
        return 0
    fail = False
    unknown = collections.Counter()
    for (b, ref), row in s.rows.items():
        if row is None and re.match(r'^(U|Q|X|Y|DL)\d', ref):
            unknown[s.part(b, ref)['value']] += 1
    if unknown:
        print('io.toml に行のない型番：' + '、'.join(f'{k} {v}' for k, v in sorted(unknown.items())))
        fail = True

    bad, count = floating(s)
    print(f'1. 浮いた入力：{sum(count.values())} 本（' + '、'.join(f'{k} {v}' for k, v in count.most_common()) + '）')
    for b, ref, n, v, nm in bad:
        print(f'   CMOS の入力が浮いている：{b}:{ref}.{n}（{v} の {nm}）')
    fail |= bool(bad)

    results = {}
    for i in range(len(s.nets)):
        if not s.is_power(i):
            results[i] = analyse(s, i)
    ocs = [(i, r) for i, r in results.items() if r['oc']]
    nopull = [(i, r) for i, r in ocs if not r['pull_up'] and not r['ext']]
    print(f'2. 開放コレクタのネット：{len(ocs)} 本、引上げのないもの {len(nopull)} 本'
          f'（外へ出る線 {sum(1 for _, r in ocs if r["ext"] and not r["pull_up"])} 本を除く）')
    for i, r in nopull:
        print(f'   {s.label(i)}')
    fail |= bool(nopull)

    multi = [i for i, r in results.items() if sum(1 for x in r['pins'] if x[3].etype == 'output') > 1]
    print(f'3. totem-pole の出力が重なるネット：{len(multi)} 本')
    for i in multi:
        print(f'   {s.label(i)}')
    fail |= bool(multi)

    lens = trace_lengths(s)
    rated = sorted(((max(r['ratio_l'], r['ratio_h']), i) for i, r in results.items() if r['worst']), reverse=True)
    over = [(x, i) for x, i in rated if x > 1]
    tight = [(x, i) for x, i in rated if 0.8 < x <= 1]
    print(f'4. 負荷：駆動のあるネット {len(rated)} 本。IOL・IOH を超えるもの {len(over)} 本、8 割を超えるもの {len(tight)} 本')
    for x, i in (rated if a.all else over + tight):
        if x <= 0.5:
            break
        r = results[i]
        head, rest = describe(s, i, r)
        print(f'   {x:5.2f}（L {r["ratio_l"]:.2f}・H {r["ratio_h"]:.2f}）{s.label(i)}：{head} → {rest}')
    fail |= bool(over)

    caps = sorted(((r['cap'] + PF_PER_MM * lens.get(i, 0), i) for i, r in results.items() if r['worst']), reverse=True)
    big = [(c, i) for c, i in caps if c > CAP_LIMIT]
    print(f'5. 負荷の容量の目安（入力 + 配線 1 pF/cm）が {CAP_LIMIT} pF を超えるネット：{len(big)} 本 [V]')
    for c, i in big[:25]:
        r = results[i]
        head, _ = describe(s, i, r)
        n_in = sum(1 for x in r['pins'] if x[3].etype in ('input', 'bidirectional', 'tri_state')) - 1
        print(f'   {c:5.0f} pF（入力 {n_in}、配線 {lens.get(i, 0) / 10:.0f} cm）{s.label(i)}：{head}')

    dec = decoupling(s)
    none = [(b, ref) for b, ref, d in dec if d is None]
    far = sorted(((d, b, ref) for b, ref, d in dec if d is not None and d > DECOUPLE_MM), reverse=True)
    ds = sorted(d for _, _, d in dec if d is not None)
    if ds:
        print(f'6. パスコン：IC {len(dec)} 個。距離の中央 {ds[len(ds) // 2]:.1f} mm、最大 {ds[-1]:.1f} mm。'
              f'{DECOUPLE_MM} mm を超えるもの {len(far)} 個、パスコンのないもの {len(none)} 個')
    for d, b, ref in far[:20]:
        print(f'   {b}:{ref}（{s.part(b, ref)["value"]}）{d:.1f} mm')
    for b, ref in none:
        print(f'   パスコンがない：{b}:{ref}（{s.part(b, ref)["value"]}）')
    fail |= bool(none)

    rows, rises, nokpf = [], [], collections.Counter()
    for i, r in results.items():
        if not r['worst']:
            continue
        ds = delays(s, i, r, lens.get(i, 0))
        for dt, d, c in ds:
            (rises if d[3].etype in ('open_collector', 'open_emitter') else rows).append((dt, i, d, c))
        for b, ref, n, q, pp in r['pins']:
            if q.etype in DRIVE and pp.get('iol', 0) > 0 and q.etype not in ('open_collector', 'open_emitter') \
                    and extra_delay(pp, 0) is None:
                nokpf[pp.get('row', '?')] += 1
    worst = {}
    for dt, i, d, c in rows:
        if dt > worst.get(i, (-1,))[0]:
            worst[i] = (dt, d, c)
    lim = a.delay if a.delay is not None else DELAY_SHOW
    bins = [sum(1 for dt, _, _ in worst.values() if dt >= x) for x in (2, 5, 10)]
    print(f'7. 容量による遅れの増し [P]：駆動のあるネット {len(worst)} 本のうち、2 ns 以上 {bins[0]} 本、5 ns 以上 {bins[1]} 本、'
          f'10 ns 以上 {bins[2]} 本（ネットごとに最も増す出力）')
    if nokpf:
        print('   cl・kpf のない出力：' + '、'.join(f'{k} {v}' for k, v in nokpf.most_common()))
    for i, (dt, (b, ref, n, q, pp), c) in sorted(worst.items(), key=lambda x: -x[1][0]):
        if dt < lim:
            break
        print(f'   {dt:5.1f} ns（{c:.0f} pF、cl {pp["cl"]}）{s.label(i)}：{b}:{ref}（{s.part(b, ref)["value"]} の {q.name}）')
    rises.sort(key=lambda x: -x[0])
    print(f'   開放コレクタの立上り（0.4→2.0 V）：{len(rises)} 本、最大 {rises[0][0]:.0f} ns' if rises else '   開放コレクタの立上り：なし')
    for dt, i, (b, ref, n, q, pp), c in rises:
        if dt < max(lim, 20):
            break
        print(f'   {dt:5.0f} ns（{c:.0f} pF）{s.label(i)}：{b}:{ref}（{s.part(b, ref)["value"]} の {q.name}）')
    return 1 if fail else 0


if __name__ == '__main__':
    sys.exit(main())
