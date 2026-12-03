"""tools/schematic の試験（DR-178）。

- models.toml のピンの対応を、KiCad のシンボルのピンの名前（ゲートはユニット）と照らす。回路図と HDL の照合
  （netlist.py --kicad）は同じ対応表を両側で使うので、対応表の誤りはここでしか見つからない。
- parts.toml のシンボルとフットプリントが KiCad のライブラリにある。
- 基板の結線表が誤りなしに作れる（Yosys がなければ飛ばす）。

    py -m unittest discover -s tools/schematic
"""
import pathlib
import sys
import unittest

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import kicadlib  # noqa: E402
import netlist  # noqa: E402

try:
    kicadlib.std_dir()
    HAVE_KICAD = True
except SystemExit:
    HAVE_KICAD = False


def seq(fmt, n, start=0):
    return [fmt.format(i) for i in range(start, start + n)]


# 模型 → (シンボル, {ポート: ピンの名前の並び})
NAMES = {
    'ttl_74ls244': ('74xx:74LS244', {'gn': ['OEa', 'OEb'], 'a': seq('I{}a', 4) + seq('I{}b', 4),
                                     'y': seq('O{}a', 4) + seq('O{}b', 4)}),
    'ttl_74x373': ('74xx:74LS373', {'oen': ['OE'], 'le': ['LE'], 'd': seq('D{}', 8), 'q': seq('O{}', 8)}),
    'ttl_74ls374': ('74xx:74LS374', {'oen': ['OE'], 'clk': ['Cp'], 'd': seq('D{}', 8), 'q': seq('O{}', 8)}),
    'ttl_74ls377': ('74xx:74LS377', {'gn': ['~{E}'], 'clk': ['CP'], 'd': seq('D{}', 8), 'q': seq('Q{}', 8)}),
    'ttl_74s153': ('74xx:74LS153', {'sa': ['S0'], 'sb': ['S1'], 'g1n': ['Ea'], 'g2n': ['Eb'], 'c1': seq('I{}a', 4),
                                    'c2': seq('I{}b', 4), 'y1': ['Za'], 'y2': ['Zb']}),
    'ttl_74ls245': ('74xx:74LS245', {'dir': ['A->B'], 'gn': ['CE'], 'a': seq('A{}', 8), 'b': seq('B{}', 8)}),
    'ttl_74s74': ('74xx:74LS74', {'clk': ['C', 'C'], 'prn': ['~{S}', '~{S}'], 'clrn': ['~{R}', '~{R}'],
                                  'd': ['D', 'D'], 'q': ['Q', 'Q'], 'qn': ['~{Q}', '~{Q}']}),
    'hm4864': ('Memory_RAM:MK4164N', {'din': ['DIN'], 'wen': ['~{WRITE}'], 'rasn': ['~{RAS}'], 'a': seq('A{}', 8),
                                      'dout': ['DOUT'], 'casn': ['~{CAS}']}),
    'delay_line': ('fc85:DELAY_5TAP', {'in': ['IN'], 't1': ['T1'], 't2': ['T5']}),
}
# ゲート：bit i の入力と出力が同じユニットにあり、入力は input、出力は output
GATES = {'ttl_74s00': ('74xx:74LS00', ['a', 'b'], 'y'), 'ttl_74s32': ('74xx:74LS32', ['a', 'b'], 'y'),
         'ttl_74s04': ('74xx:74HCT04', ['a'], 'y')}


@unittest.skipUnless(HAVE_KICAD, 'KiCad のシンボルのライブラリがない')
class Models(unittest.TestCase):
    def setUp(self):
        self.models = netlist.load_toml(HERE / 'models.toml')

    def test_every_model_is_checked(self):
        self.assertEqual(set(self.models), set(NAMES) | set(GATES))

    def test_pin_names(self):
        for model, (sym, ports) in NAMES.items():
            pins = kicadlib.pins(sym)
            byno = {}
            for p in pins:
                byno.setdefault(p.number, p)
            self.assertEqual(set(ports), set(self.models[model]), model)
            for port, names in ports.items():
                got = [byno[str(n)].name for n in self.models[model][port]]
                self.assertEqual(got, names, f'{model}.{port}')
            if model == 'ttl_74s74':
                for port in ports:
                    units = [byno[str(n)].unit for n in self.models[model][port]]
                    self.assertEqual(units, [1, 2], f'{model}.{port}')

    def test_gates(self):
        for model, (sym, ins, out) in GATES.items():
            m = self.models[model]
            pins = kicadlib.pins(sym)
            for i, opin in enumerate(m[out]):
                o = [p for p in pins if p.number == str(opin)]
                self.assertTrue(o and all(p.etype == 'output' for p in o), f'{model}.{out}[{i}]')
                unit = o[0].unit
                for port in ins:
                    q = [p for p in pins if p.number == str(m[port][i])]
                    self.assertTrue(q and all(p.etype == 'input' and p.unit == unit for p in q), f'{model}.{port}[{i}]')


@unittest.skipUnless(HAVE_KICAD, 'KiCad のライブラリがない')
class Parts(unittest.TestCase):
    def test_symbols_and_footprints_exist(self):
        lib = netlist.load_toml(HERE / 'parts.toml')
        fpdir = kicadlib.std_dir().parent / 'footprints'
        for part, e in lib.items():
            kicadlib.pins(e['symbol'])
            fl, fn = e['footprint'].split(':')
            self.assertTrue((fpdir / f'{fl}.pretty' / f'{fn}.kicad_mod').exists(), f'{part}: {e["footprint"]}')
            sym = {p.number for p in kicadlib.pins(e['symbol'])}
            for pin in list(e.get('power', {})) + e.get('nc', []):
                self.assertIn(str(pin), sym, f'{part}: ピン {pin}')


@unittest.skipUnless(HAVE_KICAD and netlist.find_sim() is not None, 'Yosys か KiCad がない')
class Boards(unittest.TestCase):
    def test_doc(self):
        n = netlist.build('doc')
        self.assertEqual(n.errors, [])
        self.assertEqual(len(n.parts), 162)
        # ES5503 の E は、DRC・74LS00 の 3 個の門・74LS153 の 4 個の選択・2 つのヘッダ（J1、J2）へ
        self.assertEqual(sorted(n.nets['E']), sorted([('J1', '40'), ('J2', '19'), ('U1', '5'), ('U10', '2'),
                                                      ('U12', '1'), ('U12', '4'), ('U12', '12'), ('U15', '2'),
                                                      ('U16', '2'), ('U17', '2'), ('U18', '2')]))


if __name__ == '__main__':
    unittest.main()
