"""KiCad のシンボルのライブラリ（.kicad_sym）を読むだけの道具。ユニットごとのピン（番号、名前、種類、隠れ）を返す。

KiCad のファイルは書かない（書くのは Konnect の道具だけ。CLAUDE.md）。標準のライブラリの場所は、環境変数
KICAD10_SYMBOL_DIR か、Windows の既定の入れ場所。fc85 のライブラリは hardware/lib/fc85.kicad_sym。
"""
import os
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[2]
FC85_LIB = ROOT / 'hardware' / 'lib' / 'fc85.kicad_sym'


def std_dir():
    env = os.environ.get('KICAD10_SYMBOL_DIR')
    if env:
        return pathlib.Path(env)
    for p in (pathlib.Path(r'C:\Program Files\KiCad\10.0\share\kicad\symbols'),
              pathlib.Path('/usr/share/kicad/symbols')):
        if p.exists():
            return p
    raise SystemExit('KiCad のシンボルのライブラリが見つからない（KICAD10_SYMBOL_DIR を定める）')


def lib_path(lib):
    return FC85_LIB if lib == 'fc85' else std_dir() / f'{lib}.kicad_sym'


# ---------------------------------------------------------------- S 式

TOKEN = re.compile(r'\(|\)|"(?:[^"\\]|\\.)*"|[^\s()"]+')


def sexpr(text):
    stack = [[]]
    for m in TOKEN.finditer(text):
        t = m.group()
        if t == '(':
            stack.append([])
        elif t == ')':
            x = stack.pop()
            stack[-1].append(x)
        elif t.startswith('"'):
            stack[-1].append(bytes(t[1:-1], 'utf-8').decode('unicode_escape').encode('latin-1').decode('utf-8'))
        else:
            stack[-1].append(t)
    return stack[0]


def find(x, head):
    return [c for c in x if isinstance(c, list) and c and c[0] == head]


_cache = {}


def library(lib):
    """lib の全シンボルを {名前: S 式} で返す。"""
    if lib not in _cache:
        tree = sexpr(lib_path(lib).read_text(encoding='utf-8'))
        top = tree[0]
        _cache[lib] = {s[1]: s for s in find(top, 'symbol')}
    return _cache[lib]


class Pin:
    def __init__(self, number, name, etype, hidden, unit, x=0.0, y=0.0, angle=0.0, length=0.0):
        self.number, self.name, self.etype, self.hidden, self.unit = number, name, etype, hidden, unit
        self.x, self.y, self.angle, self.length = x, y, angle, length   # シンボルの座標（y は上が正）。x, y は線をつなぐ端

    def __repr__(self):
        return f'Pin({self.number} {self.name} {self.etype} u{self.unit}{" hidden" if self.hidden else ""})'


def pins(lib_id):
    """lib_id（'74xx:74LS00' など）のピンの並び。extends は元のシンボルをたどる。unit 0 は全ユニット共通。"""
    lib, name = lib_id.split(':', 1)
    syms = library(lib)
    sym = syms[name]
    ext = find(sym, 'extends')
    if ext:
        return pins(f'{lib}:{ext[0][1]}')
    out = []
    for sub in find(sym, 'symbol'):
        m = re.match(r'.*_(\d+)_(\d+)$', sub[1])
        unit = int(m.group(1)) if m else 0
        for p in find(sub, 'pin'):
            etype = p[1]
            hidden = 'hide' in p or any(isinstance(c, list) and c[:2] == ['hide', 'yes'] for c in p)
            num = find(p, 'number')[0][1]
            nm = find(p, 'name')[0][1]
            at = find(p, 'at')[0]
            ln = find(p, 'length')
            out.append(Pin(num, nm, etype, hidden, unit, float(at[1]), float(at[2]),
                           float(at[3]) if len(at) > 3 else 0.0, float(ln[0][1]) if ln else 0.0))
    return out


def bbox(lib_id, unit):
    """ユニットのピンの端の囲み（xmin, ymin, xmax, ymax。シンボルの座標）。ユニット共通のピンを含む。"""
    ps = [p for p in pins(lib_id) if p.unit in (0, unit) and not p.hidden]
    if not ps:
        return (-2.54, -2.54, 2.54, 2.54)
    xs = [p.x for p in ps]
    ys = [p.y for p in ps]
    return (min(xs), min(ys), max(xs), max(ys))


def units(lib_id):
    """使うユニットの番号の並び（unit 0 だけなら [1]）。"""
    us = sorted({p.unit for p in pins(lib_id) if p.unit > 0})
    return us or [1]


def unit_of(lib_id):
    """{ピン番号: ユニット}。unit 0（共通）のピンはユニット 1。"""
    return {p.number: (p.unit or 1) for p in pins(lib_id)}


if __name__ == '__main__':
    import sys
    for a in sys.argv[1:]:
        ps = pins(a)
        print(a, 'units', units(a))
        for p in sorted(ps, key=lambda p: (p.unit, int(p.number) if p.number.isdigit() else 999)):
            print('  ', p)
