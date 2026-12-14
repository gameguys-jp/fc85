"""基板の結線表を、HDL の模型と基板の定義（boards/<基板>.toml）から作り、確かめる（DR-178）。

    py tools/schematic/netlist.py doc                 # 結線表を作り、確かめて、数を出す
    py tools/schematic/netlist.py doc --kicad X.net   # KiCad の回路図から書き出した結線表と照合する（pcb.md §03 の 4）

1. Yosys で HDL の模型の最上位を、部品の module を平らにしないまま JSON にする（-DSYNTHESIS。シミュレータの探し方は
   tests/hostbus_hdl/run.py と同じ）。部品の module のポートを models.toml（PAL は .pal の PIN の行）でピン番号にする。
   ブロックをつないだ最上位（B 基板）は、[hdl] flatten に書いたブロックの module だけを平らにする。
2. 基板の定義の [hdl.parts] にある部品だけをこの基板に載せる。ほかの部品や最上位のポート（試験台）につながる線は、
   定義に書いた部品（ヘッダ、ES5503 など）が受けていなければならない（基板の境の抜けを見つける）。
   [hdl.shared] の部品（2 つのブロックの模型が別々に持つが、基板では 1 個を分け合うもの）は載せず、境にも数えない。
3. 模型にない部品（[[part]]、[passive]、[[decouple]]）と、parts.toml の電源のピンを足す。子基板のヘッダは
   mate = "doc:J1" で子基板の定義のピンの並びを写す（rename で線の名前を読み替え、ここに書いた pins で置き換える）。
4. KiCad のシンボルのピン（kicadlib.py）と比べ、全部のピンが 1 つの線か「つながない」の印にあることを確かめる。
   [[sheet]] があれば、部品をシートに分ける（パスコンは相手の部品のシートへ）。
5. emulator/target/schematic/<基板>.json に書く（リポジトリには入れない。回路図を描く draw.py が読む）。

線の名前：HDL の線は Yosys の名前（最上位のポートの名前を優先）を大文字にし、[] を外す（'a[3]' → 'A3'）。
平らにしたブロックの中の線は、ブロックの名前を外しても重ならなければ外す（'u_fab.LCLK' → 'LCLK'）。
標準ライブラリだけを使う（Python 3.11 以降の tomllib）。
"""
import argparse
import collections
import importlib.util
import json
import pathlib
import re
import shlex
import sys
import tomllib

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / 'emulator' / 'target' / 'schematic'
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(ROOT / 'tools' / 'fabric'))
import kicadlib  # noqa: E402
import palasm  # noqa: E402

POWER = ('+5V', 'GND', '+12V', '-12V', '-5V', 'AGND')
CONST = {'0': 'GND', '1': '+5V'}
YOSYS_NOISE = ('tri-state', 'Replacing memory', 'floating point parameter', 'Complex async reset')


class BoardError(Exception):
    pass


def load_toml(path):
    return tomllib.loads(pathlib.Path(path).read_text(encoding='utf-8'))


def find_sim():
    spec = importlib.util.spec_from_file_location('hostbus_hdl_run', ROOT / 'tests' / 'hostbus_hdl' / 'run.py')
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod.find_sim()


def yosys_json(board, name):
    """HDL の模型を Yosys で JSON にする。"""
    sim = find_sim()
    if sim is None:
        raise BoardError('Yosys が見つからない（PATH か WSL。tests/hostbus_hdl/run.py）')
    OUT.mkdir(parents=True, exist_ok=True)
    out = OUT / f'{name}.yosys.json'
    out.unlink(missing_ok=True)
    files = ' '.join(shlex.quote(sim.path(ROOT / f)) for f in board['hdl']['files'])
    # ブロックの module（[hdl] flatten）は最上位に平らにし、部品の module は残す（部品の名前は 'u_fab.u39' になる）
    flat = ''
    if board['hdl'].get('flatten'):
        flat = (f'setattr -mod -set keep_hierarchy 1; setattr -mod -unset keep_hierarchy '
                f'{" ".join(board["hdl"]["flatten"])}; flatten; ')
    # opt_expr は generate の中の定数の選択（i == 0 ? 1'b1 : x）を線にたたむ
    cmd = (f'read_verilog -DSYNTHESIS {files}; hierarchy -top {board["hdl"]["top"]}; proc; {flat}opt_expr; '
           f'opt_clean; write_json {shlex.quote(sim.path(out))}')
    grep = ' '.join(f'-e {shlex.quote(n)}' for n in YOSYS_NOISE)
    code, text = sim.run(f'set -e\nyosys -q -p "{cmd}" 2>&1 | grep -v {grep} || true\n', name=f'schematic_{name}.sh')
    if code != 0 or not out.exists():
        raise BoardError(f'Yosys に失敗した：\n{text}')
    if 'ERROR' in text:
        raise BoardError(f'Yosys の誤り：\n{text}')
    return json.loads(out.read_text(encoding='utf-8'))


def base_type(t):
    """Yosys の部品の型（'$paramod\\hm4864\\CHECK=1' など）から module の名前を取る。"""
    if t.startswith('$paramod'):
        return t.split('\\')[1]
    return t.lstrip('\\')


def pal_pins(spec):
    path, name = spec.rsplit(':', 1)
    for p in palasm.load(ROOT / path):
        if p.name == name:
            return p.pins
    raise BoardError(f'{path} に PAL {name} がない')


def pretty(name):
    return re.sub(r'\[(\d+)\]', r'\1', name).replace('.', '_').upper()


class Netlist:
    def __init__(self, name):
        self.name = name
        self.board = load_toml(HERE / 'boards' / f'{name}.toml')
        self.lib = load_toml(HERE / 'parts.toml')
        self.models = load_toml(HERE / 'models.toml')
        self.parts = {}                      # ref → {part, value, symbol, footprint, near}
        self.conn = collections.defaultdict(list)   # 線の鍵 → [(ref, pin)]
        self.nc = set()
        self.errors = []
        self.keyname = {}                    # 線の鍵 → 名前

    # ------------------------------------------------------------ 部品
    def add_part(self, ref, part, value=None, near=None):
        if ref in self.parts:
            raise BoardError(f'{ref} が 2 回ある')
        if part not in self.lib:
            raise BoardError(f'{ref}：parts.toml に {part} がない')
        e = self.lib[part]
        # 基板ごとの足の置き換え（boards/<基板>.toml の [footprints]。主基板のパッドを 1.5 mm にした足など。DR-190）
        fp = self.board.get('footprints', {}).get(e['footprint'], e['footprint'])
        self.parts[ref] = {'part': part, 'value': value or part, 'symbol': e['symbol'],
                           'footprint': fp, 'near': near}
        for pin, net in e.get('power', {}).items():
            self.connect(ref, str(pin), net)
        for pin in e.get('nc', []):
            self.nc.add((ref, str(pin)))

    def connect(self, ref, pin, key):
        self.conn[key].append((ref, str(pin)))

    # ------------------------------------------------------------ HDL
    def hdl(self):
        h = self.board.get('hdl')
        if not h:
            return
        y = yosys_json(self.board, self.name)
        top = y['modules'][h['top']]
        cells = top['cells']
        # 線の名前（鍵は Yosys の bit の番号）
        bitnames = collections.defaultdict(list)
        self.byname = {}
        portbits = set()
        for pname, p in top['ports'].items():
            for i, b in enumerate(p['bits']):
                if isinstance(b, int):
                    portbits.add(b)
        for n, v in top['netnames'].items():
            if v.get('hide_name'):
                continue
            bits = v['bits']
            off = v.get('offset', 0)                       # [12:1] なら 1
            for i, b in enumerate(bits):
                if not isinstance(b, int):
                    continue
                idx = off + (len(bits) - 1 - i if v.get('upto') else i)
                nm = n if len(bits) == 1 and not off else f'{n}[{idx}]'
                self.byname[nm] = b
                bitnames[b].append((n in top['ports'], nm))
        # 平らにしたブロックの中の名前（'u_fab.SCLK'）より、最上位の名前を選ぶ。ブロックの名前は、外しても
        # ほかの線と重ならないときだけ外す
        for b, cands in bitnames.items():
            cands.sort(key=lambda c: (not c[0], '.' in c[1], bool(re.search(r'_y(\[|$)', c[1])), len(c[1]), c[1]))
            self.keyname[b] = cands[0][1]
        if h.get('flatten'):
            short = collections.defaultdict(set)
            for b, n in self.keyname.items():
                short[pretty(n.split('.', 1)[1] if '.' in n else n)].add(b)
            for b, n in self.keyname.items():
                s = pretty(n.split('.', 1)[1] if '.' in n else n)
                self.keyname[b] = s if len(short[s]) == 1 else pretty(n)
        else:
            self.keyname = {b: pretty(n) for b, n in self.keyname.items()}
        # 名前を決めて残す線（[hdl.names]。HDL の名前 → 線の名前）。模型を直してブロックの名前が重ならなくなっても、
        # 盤の線の名前を変えない（変わると、盤に引いた線を引き直すことになる。DR-203）
        for hn, nn in h.get('names', {}).items():
            if hn not in self.byname:
                self.errors.append(f'[hdl.names] の {hn} が模型にない')
                continue
            self.keyname[self.byname[hn]] = nn
        # どの部品がどの bit に触るか（基板の境を見るため）。[hdl.shared] の部品（2 つのブロックの模型がそれぞれ
        # 持つが、基板では 1 個を分け合うものの片方）は載せず、境にも数えない。使う側は override でつなぎ替える
        board_cells = h['parts']
        shared = h.get('shared', {})
        missing = (set(board_cells) | set(shared)) - set(cells)
        if missing:
            raise BoardError(f'HDL にない部品：{sorted(missing)}')
        if set(board_cells) & set(shared):
            raise BoardError(f'載せる部品と分け合う部品の両方にある：{sorted(set(board_cells) & set(shared))}')
        touch = collections.defaultdict(set)
        for cname, c in cells.items():
            if cname in shared:
                continue
            for port, bits in c['connections'].items():
                for b in bits:
                    if isinstance(b, int):
                        touch[b].add(cname)
        override = h.get('override', {})
        used_override = set()
        self.board_bits = set()
        for cname, spec in board_cells.items():
            c = cells[cname]
            ref = spec['ref']
            self.add_part(ref, spec['part'], spec.get('value'), near=cname)
            mtype = base_type(c['type'])
            if 'pal' in spec:
                # PAL の I/O のピンで帰還にだけ使う組合せの出力（ACK の TERMN など）は「つながない」にしてよい
                self.pal_refs = getattr(self, 'pal_refs', set()) | {ref}
                pins = pal_pins(spec['pal'])
                for i, pn in enumerate(pins, 1):
                    if pn == 'NC':
                        self.nc.add((ref, str(i)))
                    elif pn == 'GND' and i != len(pins) // 2:
                        self.connect(ref, str(i), 'GND')
                    elif pn == 'VCC' and i != len(pins):
                        self.connect(ref, str(i), '+5V')
                pmap = {}
                for port, bits in c['connections'].items():
                    if port == 'ce':
                        continue
                    if port == 'clk':
                        pmap[port] = [1]
                    elif port in pins and len(bits) == 1:
                        pmap[port] = [pins.index(port) + 1]
                    elif all(f'{port}{i}' in pins for i in range(len(bits))):
                        pmap[port] = [pins.index(f'{port}{i}') + 1 for i in range(len(bits))]
                    else:
                        raise BoardError(f'{cname}（{spec["pal"]}）：ポート {port} のピンがない')
                # 模型でつながない出力（.C2() など。PAL の中で帰還にだけ使う登録出力）は「つながない」
                used = {p for ps in pmap.values() for p in ps}
                sym = {q.number: q for q in kicadlib.pins(self.lib[spec['part']]['symbol'])}
                for i, pn in enumerate(pins, 1):
                    if i in used or pn in ('NC', 'GND', 'VCC'):
                        continue
                    if sym[str(i)].etype in ('output', 'tri_state', 'bidirectional'):
                        self.nc.add((ref, str(i)))
                    else:
                        raise BoardError(f'{cname}：入力のピン {i}（{pn}）が模型でつながっていない')
            else:
                if mtype not in self.models and mtype.endswith('_ce'):
                    mtype = mtype[:-3]      # 許可の口のある版（tests/fabric_hdl/ttl.v）は土台の対応表
                if mtype not in self.models:
                    raise BoardError(f'{cname}：models.toml に {mtype} がない')
                pmap = self.models[mtype]
            for port, bits in c['connections'].items():
                if port not in pmap:
                    if port == 'ce':
                        continue
                    raise BoardError(f'{cname}（{mtype}）：ポート {port} のピンがない')
                if isinstance(pmap[port], str):         # "analog"：模型のアナログの値の代わり。ピンは [hdl.pins]
                    continue
                if not bits:                            # .qn() のように空でつないだ口は、override がなければ「つながない」
                    for i, ps in enumerate(pmap[port]):
                        k = f'{cname}.{port}' if len(pmap[port]) == 1 else f'{cname}.{port}[{i}]'
                        for pin in map(str, ps if isinstance(ps, list) else [ps]):
                            if k in override:
                                used_override.add(k)
                                self.connect(ref, pin, self.key(override[k]))
                            else:
                                self.nc.add((ref, pin))
                    continue
                if len(pmap[port]) != len(bits):
                    raise BoardError(f'{cname}：ポート {port} の幅 {len(bits)} とピンの数 {len(pmap[port])} が違う')
                for i, b in enumerate(bits):
                    # 1 つの bit が 2 本のピンに行くもの（74LS74 の共通の CLK など）は [[3, 11]] と書く
                    ps = pmap[port][i] if isinstance(pmap[port][i], list) else [pmap[port][i]]
                    k = f'{cname}.{port}' if len(bits) == 1 else f'{cname}.{port}[{i}]'
                    for pin in map(str, ps):
                        if k in override:
                            used_override.add(k)
                            self.connect(ref, pin, self.key(override[k]))
                        elif isinstance(b, int):
                            self.connect(ref, pin, b)
                            self.board_bits.add(b)
                        elif b in CONST:
                            self.connect(ref, pin, CONST[b])
                        else:
                            self.nc.add((ref, pin))
        for k in set(override) - used_override:
            self.errors.append(f'使われない override：{k}')
        # ほかの基板の部品で、出力がこの基板では override で全部つなぎ替えた口にしか行かないもの（DR-219 の C16 の
        # ように、模型の 1 本の線を基板で別の出力に分けたときの元の駆動）は、境に数えない
        self.replaced = set()
        for cname, c in cells.items():
            if cname in board_cells or cname in shared:
                continue
            dirs = c.get('port_directions', {})
            outs = {b for port, bits in c['connections'].items() if dirs.get(port) == 'output'
                    for b in bits if isinstance(b, int)}
            ok = bool(outs)
            for b in outs:
                if b in portbits:
                    ok = False
                for c2 in touch[b] - {cname}:
                    if c2 not in board_cells:
                        ok = False
                        continue
                    for port, bits in cells[c2]['connections'].items():
                        for i, bb in enumerate(bits):
                            k = f'{c2}.{port}' if len(bits) == 1 else f'{c2}.{port}[{i}]'
                            if bb == b and k not in override:
                                ok = False
            if ok:
                self.replaced.add(cname)
        self.touch = touch
        self.portbits = portbits
        self.board_cell_names = set(board_cells)

    def key(self, name):
        """名前を線の鍵にする。小文字は HDL の線の名前でなければならない。"""
        if name in POWER:
            return name
        if hasattr(self, 'byname') and name in self.byname:
            return self.byname[name]
        if name != name.upper():
            raise BoardError(f'HDL にない線の名前：{name}（新しい線は大文字で書く）')
        return name

    # ------------------------------------------------------------ 模型にない部品
    def extras(self):
        self.extra_keys = set()
        # 模型の部品の、模型にないピン（ADC のアナログの入力など）：[hdl.pins] の "部品" = [[ピン, 線], ...]
        h = self.board.get('hdl', {})
        for cname, pins in h.get('pins', {}).items():
            ref = h['parts'][cname]['ref']
            for pin, net in pins:
                k = self.key(net)
                self.connect(ref, str(pin), k)
                self.extra_keys.add(k)
        for p in self.board.get('part', []):
            ref = p['ref']
            self.add_part(ref, p['part'], p.get('value'))
            if 'mate' in p:
                p = self.mated(p)
            pins = p.get('pins', {})
            for pin, net in (pins.items() if isinstance(pins, dict) else pins):
                k = self.key(net)
                self.connect(ref, str(pin), k)
                self.extra_keys.add(k)
            for bus, pins, *start in p.get('bus', []):    # [名前, ピンの並び, 初めの bit（省けば 0）]
                for i, pin in enumerate(pins, start[0] if start else 0):
                    k = self.key(f'{bus}[{i}]')
                    self.connect(ref, str(pin), k)
                    self.extra_keys.add(k)
            for pin in p.get('nc', []):
                self.nc.add((ref, str(pin)))
        pas = self.board.get('passive', {})
        for kind, part in (('r', 'R'), ('r_v', 'R_V'), ('c', 'C'), ('c_film', 'C_FILM'), ('c_ps', 'C_PS'), ('cp', 'CP')):
            for ref, value, n1, n2 in pas.get(kind, []):
                self.add_part(ref, part, value)
                for pin, net in (('1', n1), ('2', n2)):
                    k = self.key(net)
                    self.connect(ref, pin, k)
                    self.extra_keys.add(k)
        for ref, part, anode, cathode in pas.get('d', []):
            self.add_part(ref, part)
            for pin, net in (('2', anode), ('1', cathode)):    # 1N4148 のシンボルは 1 が陰極、2 が陽極
                k = self.key(net)
                self.connect(ref, pin, k)
                self.extra_keys.add(k)
        n = 40                          # パスコンの初めの番号。first があるブロックはそこから（部品を抜いても後の番号を保つ）
        for d in self.board.get('decouple', []):
            n = d.get('first', n)
            for item in d['parts']:
                for r in item.split('/'):
                    if r not in self.parts:
                        self.errors.append(f'パスコンの相手 {r} がない')
                ref = f'C{n}'
                n += 1
                self.add_part(ref, 'C', '0.1u', near=item)
                self.connect(ref, '1', d['rails'][0])
                self.connect(ref, '2', d['rails'][1])

    def mated(self, p):
        """子基板のヘッダ（mate = "doc:J1"）と同じピンの並びを、線の名前を rename で読み替えて写す。
        子基板の下面のソケットとこの基板のピンヘッダは、ピン n どうしが合う。"""
        board, ref = p['mate'].split(':')
        other = load_toml(HERE / 'boards' / f'{board}.toml')
        src = [q for q in other.get('part', []) if q['ref'] == ref]
        if not src:
            raise BoardError(f'{p["ref"]}：{board}.toml に {ref} がない')
        src = src[0]
        ren = p.get('rename', {})
        pins = src.get('pins', {})
        pins = list(pins.items()) if isinstance(pins, dict) else pins
        q = dict(p)
        # この基板の pins は同じ番号のピンを置き換える（子基板の側で GND にした /PRES を、こちらで引上げの線にするなど）
        own = {int(pin): net for pin, net in p.get('pins', [])}
        q['pins'] = [[pin, ren.get(net, net)] for pin, net in pins if int(pin) not in own] + list(own.items())
        q['bus'] = [[ren.get(b[0], b[0]), *b[1:]] for b in src.get('bus', [])] + list(p.get('bus', []))
        q['nc'] = list(src.get('nc', [])) + list(p.get('nc', []))
        return q

    # ------------------------------------------------------------ 確かめる
    def check(self):
        # 基板の境：この基板の HDL の部品につながる線が、ほかの部品か最上位のポートにもつながるなら、定義の部品が受ける
        probes = {self.byname[p] for p in self.board.get('hdl', {}).get('probe', [])} if hasattr(self, 'byname') else set()
        for b in sorted(getattr(self, 'board_bits', ())):
            off = [c for c in self.touch[b] if c not in self.board_cell_names and c not in self.replaced]
            if (off or (b in self.portbits and b not in probes)) and b not in self.extra_keys:
                why = ', '.join(sorted(off)[:4]) or '最上位のポート'
                self.errors.append(f'基板の境の抜け：{self.keyname.get(b, b)}（{why}）')
        # HDL の線で、この基板の 1 本のピンにしかつながらないもの：出力なら「つながない」（PAL の中だけで帰還に
        # 使う登録出力、余りのゲートの出力）、入力なら浮いているので誤り
        for k in [k for k, pins in self.conn.items() if isinstance(k, int) and len(set(pins)) == 1]:
            ref, pin = self.conn[k][0]
            q = {p.number: p for p in kicadlib.pins(self.parts[ref]['symbol'])}.get(pin)
            off = [c for c in self.touch[k] if c not in self.board_cell_names]
            if off or k in self.extra_keys:
                continue
            pal_io = q is not None and q.etype == 'bidirectional' and ref in getattr(self, 'pal_refs', ())
            if q is not None and (q.etype in ('output', 'tri_state', 'open_collector') or pal_io):
                del self.conn[k]
                self.nc.add((ref, pin))
            else:
                self.errors.append(f'浮いた入力：{ref}.{pin}（{self.keyname.get(k, k)}）')
        # 名前を決める
        nets = {}
        for k, pins in self.conn.items():
            name = k if isinstance(k, str) else self.keyname.get(k, f'N{k}')
            if name in nets:
                self.errors.append(f'線の名前が重なる：{name}')
                name = f'{name}_{k}'
            nets[name] = sorted(set(pins), key=lambda p: (p[0], int(p[1]) if p[1].isdigit() else 0))
        # ピン：シンボルにあるか、1 つの線だけか、全部埋まっているか
        seen = collections.defaultdict(list)
        for name, pins in nets.items():
            for ref, pin in pins:
                seen[(ref, pin)].append(name)
        for (ref, pin), names in seen.items():
            if len(names) > 1:
                self.errors.append(f'{ref}.{pin} が 2 つの線にある：{names}')
            if (ref, pin) in self.nc:
                self.errors.append(f'{ref}.{pin} は「つながない」のに線 {names} にある')
        for ref, p in self.parts.items():
            sym = {q.number: q for q in kicadlib.pins(p['symbol'])}
            for (r, pin) in list(seen) + list(self.nc):
                if r == ref and pin not in sym:
                    self.errors.append(f'{ref}（{p["symbol"]}）にピン {pin} がない')
            for num, q in sym.items():
                if (ref, num) not in seen and (ref, num) not in self.nc and q.etype != 'no_connect':
                    self.errors.append(f'{ref}.{num}（{q.name or "-"}）がどこにもつながっていない')
        # 1 本だけの線（電源を除く）
        for name, pins in nets.items():
            if len(pins) == 1 and name not in POWER:
                self.errors.append(f'1 本だけの線：{name}（{pins[0][0]}.{pins[0][1]}）')
        self.nets = nets
        self.sheets = self.split()
        return not self.errors

    def split(self):
        """[[sheet]]（A0 に入らない基板の回路図のシートの分け方）の refs を部品の番号に開く。
        "U106-U135" は U106 から U135 までのある番号、パスコンは相手（near）の部品のシートへ。全部の部品が 1 枚に入ること。"""
        sheets = self.board.get('sheet', [])
        if not sheets:
            return []
        where = {}
        for i, s in enumerate(sheets):
            for item in s['refs']:
                m = re.fullmatch(r'([A-Z]+)(\d+)-\1(\d+)', item)
                if m:
                    refs = [r for r in self.parts if re.fullmatch(rf'{m[1]}(\d+)', r)
                            and int(m[2]) <= int(r[len(m[1]):]) <= int(m[3])]
                else:
                    refs = [item] if item in self.parts else []
                if not refs:
                    self.errors.append(f'シート {s["name"]}：{item} に当たる部品がない')
                for r in refs:
                    if r in where:
                        self.errors.append(f'{r} が 2 枚のシートにある')
                    where[r] = i
        for ref, p in self.parts.items():
            if ref not in where and p.get('near'):
                where[ref] = where.get(p['near'].split('/')[0], -1)
            if where.get(ref, -1) < 0:
                self.errors.append(f'{ref} がどのシートにもない')
        return [{'name': s['name'], 'file': s['file'], 'refs': sorted(r for r, i in where.items() if i == k)}
                for k, s in enumerate(sheets)]

    def to_json(self):
        for ref, p in self.parts.items():
            p['units'] = kicadlib.units(p['symbol'])
        return {'board': self.name, 'title': self.board.get('title', self.name),
                'schematic': self.board.get('schematic'), 'project': self.board.get('project'),
                'sheets': getattr(self, 'sheets', []), 'parts': self.parts, 'nets': self.nets,
                'nc': sorted([list(x) for x in self.nc])}


def build(name):
    n = Netlist(name)
    n.hdl()
    n.extras()
    n.check()
    return n


# ---------------------------------------------------------------- KiCad の結線表との照合

def kicad_netlist(path):
    tree = kicadlib.sexpr(pathlib.Path(path).read_text(encoding='utf-8'))[0]
    comps = {}
    for c in kicadlib.find(kicadlib.find(tree, 'components')[0], 'comp'):
        ref = kicadlib.find(c, 'ref')[0][1]
        val = kicadlib.find(c, 'value')[0][1]
        fp = kicadlib.find(c, 'footprint')
        comps[ref] = (val, fp[0][1] if fp else '')
    nets = {}
    for n in kicadlib.find(kicadlib.find(tree, 'nets')[0], 'net'):
        name = kicadlib.find(n, 'name')[0][1]
        pins = frozenset((kicadlib.find(x, 'ref')[0][1], kicadlib.find(x, 'pin')[0][1]) for x in kicadlib.find(n, 'node'))
        nets[name] = pins
    return comps, nets


def compare(n, path):
    comps, knets = kicad_netlist(path)
    errs = []
    for ref, p in n.parts.items():
        if ref not in comps:
            errs.append(f'回路図に {ref} がない')
            continue
        val, fp = comps[ref]
        if val != p['value']:
            errs.append(f'{ref} の値が違う：{val} ≠ {p["value"]}')
        if fp != p['footprint']:
            errs.append(f'{ref} のフットプリントが違う：{fp} ≠ {p["footprint"]}')
    for ref in comps:
        if ref not in n.parts and not ref.startswith('#'):
            errs.append(f'回路図だけにある部品：{ref}')
    ours = {frozenset(map(tuple, pins)): name for name, pins in n.nets.items() if len(pins) > 1 or name in POWER}
    theirs = {pins: name for name, pins in knets.items() if len(pins) > 1}
    # 電源の記号などの '#' の部品は外す
    theirs = {frozenset(p for p in pins if not p[0].startswith('#')): name for pins, name in theirs.items()}
    theirs = {pins: name for pins, name in theirs.items() if len(pins) > 1 or name.lstrip('/') in POWER}
    for pins, name in ours.items():
        if pins not in theirs:
            errs.append(f'線 {name} が回路図と違う')
    for pins, name in theirs.items():
        if pins not in ours:
            errs.append(f'回路図だけの線 {name}（{len(pins)} 本）')
    return errs


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('board')
    ap.add_argument('--kicad', type=pathlib.Path, help='KiCad の回路図から書き出した結線表（.net）と照合する')
    a = ap.parse_args(argv)
    try:
        n = build(a.board)
    except BoardError as e:
        print(f'誤り：{e}')
        return 1
    OUT.mkdir(parents=True, exist_ok=True)
    out = OUT / f'{a.board}.json'
    out.write_text(json.dumps(n.to_json(), ensure_ascii=False, indent=1), encoding='utf-8')
    kinds = collections.Counter(p['part'] for p in n.parts.values())
    pins = sum(len(v) for v in n.nets.values())
    print(f'{n.board.get("title", a.board)}：部品 {len(n.parts)}（{len(kinds)} 種）、線 {len(n.nets)}、ピン {pins}、'
          f'つながない {len(n.nc)} → {out.relative_to(ROOT)}')
    for e in n.errors:
        print('  ', e)
    if n.errors:
        return 1
    if a.kicad:
        errs = compare(n, a.kicad)
        for e in errs:
            print('  ', e)
        print('照合：' + ('食い違い 0' if not errs else f'食い違い {len(errs)}'))
        return 1 if errs else 0
    return 0


if __name__ == '__main__':
    sys.exit(main())
