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
ROOT = HERE.parents[1]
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


PROM_Q = seq('O{}', 5, 4) + seq('O{}', 3, 1)     # 63S281A の Q0–Q7 は O4–O8、O1–O3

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
    'ttl_74s138': ('74xx:74LS138', {'sel': ['A0', 'A1', 'A2'], 'g1': ['E3'], 'g2an': ['E1'], 'g2bn': ['E2'],
                                    'yn': seq('O{}', 8)}),
    'ttl_74ls175': ('74xx:74LS175', {'clk': ['Cp'], 'clrn': ['~{Mr}'], 'd': seq('D{}', 4), 'q': seq('Q{}', 4),
                                     'qn': seq('~{{Q{}}}', 4)}),
    'ttl_74s157': ('74xx:74LS157', {'s': ['S'], 'gn': ['E'], 'a': ['I0a', 'I0b', 'I0c', 'I0d'],
                                    'b': ['I1a', 'I1b', 'I1c', 'I1d'], 'y': ['Za', 'Zb', 'Zc', 'Zd']}),
    'ttl_74s260': ('fc85:74S260', {'a': ['1A', '1B', '1C', '1D', '1E'], 'b': ['2A', '2B', '2C', '2D', '2E'],
                                   'y1': ['1Y'], 'y2': ['2Y']}),
    'hm6168': ('fc85:HM6168', {'a': seq('A{}', 12), 'd': seq('I/O{}', 4, 1), 'csn': ['~{CS}'], 'wen': ['~{WE}']}),
    'ttl_74ls163': ('74xx:74LS163', {'clk': ['CP'], 'clrn': ['~{MR}'], 'loadn': ['~{PE}'], 'enp': ['CEP'],
                                     'ent': ['CET'], 'd': seq('D{}', 4), 'q': seq('Q{}', 4), 'rco': ['TC']}),
    'ttl_74ls688': ('74xx:74LS688', {'gn': ['G'], 'p': seq('P{}', 8), 'q': seq('R{}', 8), 'peqn': ['P=R']}),
    'ttl_74ls240': ('74xx:74LS240', {'gn': ['OEa', 'OEb'], 'a': seq('I{}a', 4) + seq('I{}b', 4),
                                     'y': seq('O{}a', 4) + seq('O{}b', 4)}),
    'ttl_74ls283': ('74xx:74LS283', {'a': seq('A{}', 4, 1), 'b': seq('B{}', 4, 1), 'c0': ['C0'], 's': seq('S{}', 4, 1),
                                     'c4': ['C4']}),
    'hm6264': ('Memory_RAM:HY6264AxP', {'a': seq('A{}', 13), 'dq': seq('I/O{}', 8), 'cs1n': ['~{CS1}'], 'cs2': ['CS2'],
                                        'oen': ['~{OE}'], 'wen': ['~{WE}']}),
    'ttl_74s244': ('74xx:74LS244', {'gn': ['OEa', 'OEb'], 'a': seq('I{}a', 4) + seq('I{}b', 4),
                                    'y': seq('O{}a', 4) + seq('O{}b', 4)}),
    # KiCad の 74LS258 は 9–11 番の組を d、12–14 番を c と呼ぶ（74LS157 と逆）。組の中のそろいは同じ
    'ttl_74s258': ('74xx:74LS258', {'s': ['S'], 'gn': ['OE'], 'a': ['I0a', 'I0b', 'I0d', 'I0c'],
                                    'b': ['I1a', 'I1b', 'I1d', 'I1c'], 'y': ['Za', 'Zb', 'Zd', 'Zc']}),
    'ttl_74s257': ('74xx:74LS257', {'s': ['S'], 'gn': ['OE'], 'a': ['I0a', 'I0b', 'I0d', 'I0c'],
                                    'b': ['I1a', 'I1b', 'I1d', 'I1c'], 'y': ['Za', 'Zb', 'Zd', 'Zc']}),
    'ttl_74ls670': ('74xx:74LS670', {'d': seq('D{}', 4, 1), 'wa': ['Wa'], 'wb': ['Wb'], 'gwn': ['~{Ew}'], 'ra': ['Ra'],
                                     'rb': ['Rb'], 'grn': ['~{Er}'], 'q': seq('Q{}', 4, 1)}),
    'ttl_74ls393': ('74xx:74LS393', {'a': ['CP', 'CP'], 'clr': ['MR', 'MR'], 'q1': seq('Q{}', 4), 'q2': seq('Q{}', 4)}),
    'adc0809': ('fc85:ADC0809', {'clock': ['CLOCK'], 'start': ['START'], 'ale': ['ALE'],
                                 'add': ['ADD_A', 'ADD_B', 'ADD_C'], 'in': 'analog', 'eoc': ['EOC'], 'q': seq('D{}', 8)}),
    'mmi_67401': ('fc85:67401', {'mrn': ['~{MR}'], 'si': ['SI'], 'so': ['SO'], 'd': seq('D{}', 4), 'q': seq('Q{}', 4),
                                 'ir': ['IR'], 'or_': ['OR']}),
    # B 基板（DR-184）
    'ttl_74ls138': ('74xx:74LS138', {'sel': ['A0', 'A1', 'A2'], 'g1': ['E3'], 'g2an': ['E1'], 'g2bn': ['E2'],
                                     'yn': seq('O{}', 8)}),
    'ttl_74ls534': ('fc85:74LS534', {'ocn': ['~{OE}'], 'clk': ['CP'], 'd': seq('D{}', 8), 'qn': seq('~{{Q{}}}', 8)}),
    'ttl_74als534': ('fc85:74LS534', {'ocn': ['~{OE}'], 'clk': ['CP'], 'd': seq('D{}', 8), 'qn': seq('~{{Q{}}}', 8)}),
    'ttl_74ls151': ('74xx:74LS151', {'d': seq('I{}', 8), 'sel': ['S0', 'S1', 'S2'], 'gn': ['~{E}'], 'y': ['Z'],
                                     'w': ['~{Z}']}),
    'ttl_74ls169': ('74xx:74LS169', {'ud': ['U/~{D}'], 'clk': ['CP'], 'd': seq('P{}', 4), 'enpn': ['~{CEP}'],
                                     'loadn': ['~{PE}'], 'entn': ['~{CET}'], 'q': seq('Q{}', 4), 'rcon': ['~{TC}']}),
    'ttl_74ls173': ('74xx:74LS173', {'m': ['Oe1'], 'n': ['Oe2'], 'q': seq('Q{}', 4), 'clk': ['Cp'], 'g1n': ['E1'],
                                     'g2n': ['E2'], 'd': seq('D{}', 4), 'clr': ['Mr']}),
    'ttl_74ls174': ('74xx:74LS174', {'clrn': ['~{Mr}'], 'clk': ['Cp'], 'd': seq('D{}', 6), 'q': seq('Q{}', 6)}),
    'ttl_74ls253': ('74xx:74LS253', {'s1': ['A1'], 's0': ['A0'], 'gn': ['OEa', 'OEb'], 'c1': seq('I{}a', 4),
                                     'c2': seq('I{}b', 4), 'y': ['Za', 'Zb']}),
    'ttl_74ls273': ('74xx:74LS273', {'clrn': ['~{Mr}'], 'clk': ['Cp'], 'd': seq('D{}', 8), 'q': seq('Q{}', 8)}),
    'ttl_74ls298': ('74xx:74LS298', {'ws': ['S'], 'clk': ['Cp'], 'a': ['I0a', 'I0b', 'I0c', 'I0d'],
                                     'b': ['I1a', 'I1b', 'I1c', 'I1d'], 'q': ['Qa', 'Qb', 'Qc', 'Qd']}),
    'ttl_74ls74': ('74xx:74LS74', {'clk': [['C', 'C']], 'prn': ['~{S}', '~{S}'], 'clrn': ['~{R}', '~{R}'],
                                   'd': ['D', 'D'], 'q': ['Q', 'Q'], 'qn': ['~{Q}', '~{Q}']}),
    'ttl_74s189': ('fc85:74S189', {'a': seq('A{}', 4), 'csn': ['~{CS}'], 'wen': ['~{WE}'], 'd': seq('D{}', 4),
                                   'qn': seq('~{{Q{}}}', 4)}),
    'ttl_74s283': ('74xx:74LS283', {'a': seq('A{}', 4, 1), 'b': seq('B{}', 4, 1), 'c0': ['C0'], 's': seq('S{}', 4, 1),
                                    'c4': ['C4']}),
    # 63S281A は焼き込みで番地を逆順に、出力を O4 から回して並べる（DR-218）
    'prom_msk0': ('fc85:63S281A', {'A': seq('A{}', 8)[::-1], 'E1N': ['~{E1}'], 'E2N': ['~{E2}'], 'Q': PROM_Q}),
    'prom_msk1': ('fc85:63S281A', {'A': seq('A{}', 8)[::-1], 'E1N': ['~{E1}'], 'E2N': ['~{E2}'], 'Q': PROM_Q}),
    'prom_atr': ('fc85:63S281A', {'A': seq('A{}', 8)[::-1], 'E1N': ['~{E1}'], 'E2N': ['~{E2}'], 'Q': PROM_Q}),
    # A 基板
    'ttl_74ls148': ('74xx:74LS148', {'in_n': ['IO'] + seq('I{}', 7, 1), 'ein': ['EI'], 'an': ['S0', 'S1', 'S2']}),
    'ttl_74s158': ('74xx:74LS158', {'s': ['S'], 'gn': ['E'], 'a': ['I0a', 'I0b', 'I0d', 'I0c'],
                                    'b': ['I1a', 'I1b', 'I1d', 'I1c'], 'y': ['Za', 'Zb', 'Zd', 'Zc']}),
    'ttl_74ls194': ('74xx:74LS194', {'clk': ['Cp'], 'clrn': ['Mr'], 's1': ['S1'], 's0': ['S0'], 'sr': ['Dsr'],
                                     'sl': ['Dsl'], 'd': seq('P{}', 4), 'q': seq('Q{}', 4)}),
    'am27ls03': ('fc85:74S189', {'a': seq('A{}', 4), 'csn': ['~{CS}'], 'wen': ['~{WE}'], 'd': seq('D{}', 4),
                                 'qn': seq('~{{Q{}}}', 4)}),
    'mbm27256': ('Memory_EPROM:27256', {'a': seq('A{}', 15), 'q': seq('D{}', 8)}),
}
# ゲート：bit i の入力と出力が同じユニットにあり、入力は input、出力は output（74S03 は開放コレクタ）
GATES = {'ttl_74s00': ('74xx:74LS00', ['a', 'b'], 'y'), 'ttl_74s32': ('74xx:74LS32', ['a', 'b'], 'y'),
         'ttl_74s04': ('74xx:74HCT04', ['a'], 'y'), 'ttl_74s08': ('74xx:74LS08', ['a', 'b'], 'y'),
         'ttl_74s03': ('74xx:74LS03', ['a', 'b'], 'y'), 'ttl_74s86': ('74xx:74LS86', ['a', 'b'], 'y'),
         'ttl_74s10': ('74xx:74LS10', ['a', 'b', 'c'], 'y'), 'ttl_74ls27': ('74xx:74LS27', ['a', 'b', 'c'], 'y'),
         'ttl_74s02': ('74xx:74LS02', ['a', 'b'], 'y'), 'ttl_74ls14': ('74xx:74LS14', ['a'], 'y'),
         'ttl_7407': ('74xx:74LS07', ['a'], 'y'), 'ttl_74s11': ('74xx:74LS11', ['a', 'b', 'c'], 'y')}
# 1 個の門に入力が何本も入る部品：(シンボル, [(入力のポート, 出力のポート)])。同じユニットにある
WIDE = {'ttl_74ls21': ('74xx:74LS21', [('a', 'y1'), ('b', 'y2')]),
        'ttl_74s260': ('fc85:74S260', [('a', 'y1'), ('b', 'y2')]),
        'ttl_74s30': ('74xx:74LS30', [('a', 'y')]), 'ttl_74ls30': ('74xx:74LS30', [('a', 'y')])}


@unittest.skipUnless(HAVE_KICAD, 'KiCad のシンボルのライブラリがない')
class Models(unittest.TestCase):
    def setUp(self):
        self.models = netlist.load_toml(HERE / 'models.toml')

    def test_every_model_is_checked(self):
        self.assertEqual(set(self.models), set(NAMES) | set(GATES) | set(WIDE))

    def test_wide_gates(self):
        for model, (sym, groups) in WIDE.items():
            m = self.models[model]
            unit = {p.number: (p.unit, p.etype) for p in kicadlib.pins(sym)}
            units = set()
            for ins, out in groups:
                (u, et), = {unit[str(n)] for n in m[out]}
                self.assertEqual(et, 'output', f'{model}.{out}')
                self.assertEqual({unit[str(n)] for n in m[ins]}, {(u, 'input')}, f'{model}.{ins}')
                units.add(u)
            self.assertEqual(len(units), len(groups), model)

    def test_pin_names(self):
        for model, (sym, ports) in NAMES.items():
            pins = kicadlib.pins(sym)
            byno = {}
            for p in pins:
                byno.setdefault(p.number, p)
            self.assertEqual(set(ports), set(self.models[model]), model)
            for port, names in ports.items():
                if isinstance(names, str):          # "analog"：ピンは基板の定義の [hdl.pins]
                    self.assertEqual(self.models[model][port], names, f'{model}.{port}')
                    continue
                got = [[byno[str(x)].name for x in n] if isinstance(n, list) else byno[str(n)].name
                       for n in self.models[model][port]]
                self.assertEqual(got, names, f'{model}.{port}')
            if model == 'ttl_74ls393':
                units = {port: [byno[str(n)].unit for n in self.models[model][port]] for port in ports}
                self.assertEqual(units, {'a': [1, 2], 'clr': [1, 2], 'q1': [1] * 4, 'q2': [2] * 4})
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
                self.assertTrue(o and all(p.etype in ('output', 'open_collector') for p in o), f'{model}.{out}[{i}]')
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
            d = ROOT / 'hardware' / 'lib' if fl == 'fc85' else fpdir     # 自作のフットプリント（DR-185）
            self.assertTrue((d / f'{fl}.pretty' / f'{fn}.kicad_mod').exists(), f'{part}: {e["footprint"]}')
            sym = {p.number for p in kicadlib.pins(e['symbol'])}
            for pin in list(e.get('power', {})) + e.get('nc', []):
                self.assertIn(str(pin), sym, f'{part}: ピン {pin}')


@unittest.skipUnless(HAVE_KICAD and netlist.find_sim() is not None, 'Yosys か KiCad がない')
class Boards(unittest.TestCase):
    def test_doc(self):
        n = netlist.build('doc')
        self.assertEqual(n.errors, [])
        self.assertEqual(len(n.parts), 164)
        # ES5503 の E は、74ALS00 の 3 個の門・テストピン J2・74S244（U38）へ。74S244 の後の EB が DRC・74LS153 の
        # 4 個の選択・ヘッダ J1 へ（DR-204）
        self.assertEqual(sorted(n.nets['E']), sorted([('J2', '19'), ('U1', '5'), ('U12', '1'), ('U12', '4'),
                                                      ('U12', '12'), ('U38', '4')]))
        self.assertEqual(sorted(n.nets['EB']), sorted([('J1', '40'), ('U10', '2'), ('U15', '2'), ('U16', '2'),
                                                       ('U17', '2'), ('U18', '2'), ('U38', '16')]))
        # 波形 RAM の CAS̄ は 74S244 の 2G の側（/2G ＝ BLK）と RN3 の引上げ
        self.assertIn(('U38', '9'), n.nets['CASW'])
        self.assertIn(('RN3', '5'), n.nets['CASW'])
        self.assertEqual(sorted(n.nets['BLK']), [('U10', '13'), ('U38', '19')])

    def test_dsp(self):
        n = netlist.build('dsp')
        self.assertEqual(n.errors, [])
        self.assertEqual(len(n.parts), 114)
        # DSP の WE のピンは RAM の /WE の 74S08 だけ。DIA と OUT の 74S138 は RAMWEN（DR-205）
        self.assertEqual(sorted(n.nets['WE']), [('U1', '31'), ('U18', '4')])
        self.assertIn(('U9', '4'), n.nets['RAMWEN'])
        self.assertIn(('U15', '4'), n.nets['RAMWEN'])
        # ヘッダの A1 は J1 の 21 番（[12:1] の bit の番号のずれがない）
        self.assertIn(('J1', '21'), n.nets['A1'])
        self.assertIn(('U20', '2'), n.nets['A1'])

    def test_temporal(self):
        n = netlist.build('temporal')
        self.assertEqual(n.errors, [])
        self.assertEqual(len(n.parts), 87)
        # generate の中の定数の選択（ENT ＝ 前段の RCO）が線にたたまれている
        self.assertEqual(sorted(n.nets['WRCO0']), [('U11', '15'), ('U12', '10')])
        # /CS は W・R の解読（U27・U41）を 74S157（U42・U43）で選ぶ。S は /SEL、パスコンは U26 の C35 を抜いて番号を保つ（DR-213）
        self.assertEqual(sorted(n.nets['SELN']), [('U21', '6'), ('U42', '1'), ('U43', '1')])
        self.assertNotIn('U26', n.parts)
        self.assertNotIn('C35', n.parts)
        self.assertIn(('C36', '1'), n.nets['+5V'])
        self.assertEqual(n.parts['U18']['value'], '74S163')

    def test_input(self):
        n = netlist.build('input')
        self.assertEqual(n.errors, [])
        self.assertEqual(len(n.parts), 61)
        # STATUS・ENABLE の D0 は 74S257（U23）の Za、/G は IRD の SENN。WQF は U24 の /Q から 74S03 へ（DR-214）
        self.assertIn(('U23', '4'), n.nets['D0'])
        self.assertEqual(sorted(n.nets['SENN']), [('U13', '19'), ('U23', '15')])
        self.assertEqual(sorted(n.nets['WQF']), [('U14', '4'), ('U24', '6')])
        self.assertEqual(n.parts['U4']['value'], '74S374')
        # IRQ・SEQ のクロックのピンは CLK8（模型の 16 MHz と ce の代わり）、16 MHz の線は基板にない
        self.assertIn(('U12', '1'), n.nets['CLK8'])
        self.assertIn(('U16', '1'), n.nets['CLK8'])
        self.assertNotIn('C16', n.nets)
        # AXIS0 ＝ IN2 ＝ コントローラ A のアナログ 0
        self.assertEqual(sorted(n.nets['ANA0']), [('J2', '9'), ('U17', '28')])

    def test_b(self):
        n = netlist.build('b')
        self.assertEqual(n.errors, [])
        self.assertEqual(len(n.parts), 385)
        # 電源の入口は J5 と J13（DR-200）
        self.assertIn(('J13', '3'), n.nets['+5V'])
        self.assertIn(('J13', '4'), n.nets['GND'])
        # 5 枚のシートに全部の部品が 1 回ずつ
        refs = [r for s in n.sheets for r in s['refs']]
        self.assertEqual(len(n.sheets), 5)
        self.assertEqual(sorted(refs), sorted(n.parts))
        # 子基板のヘッダは子基板の定義から写す（DSP の J1 の 21 番は A1）。DOC の 46 番は子基板の GND を引上げの線に
        self.assertIn(('J6', '21'), n.nets['A1'])
        self.assertIn(('J9', '46'), n.nets['DOCPRESN'])
        self.assertIn(('RN2', '7'), n.nets['DOCPRESN'])
        self.assertNotIn(('J9', '46'), n.nets['GND'])
        # HACK の DTACK は U69 の開放コレクタで、ケーブルと DSP 子基板と B の窓の IODTKN へ
        self.assertEqual(sorted(n.nets['IODTKN']), [('J1', '24'), ('J6', '15'), ('U206', '6'), ('U69', '11')])
        # 74LS74 の CLK は 2 個の FF に共通のピン 2 本
        clk = [pins for pins in n.nets.values() if ('U36', '3') in pins][0]
        self.assertIn(('U36', '11'), clk)
        # A ファイルは 74S189 の速い品（DR-215）
        self.assertEqual({n.parts[r]['value'] for r in ('U106', 'U107', 'U108', 'U109')}, {'74S189A'})

    def test_a(self):
        n = netlist.build('a')
        self.assertEqual(n.errors, [])
        self.assertEqual(len(n.parts), 423)     # 16 MHz と CLK8B の RC の終端 4 個（OI-126）
        refs = [r for s in n.sheets for r in s['refs']]
        self.assertEqual(len(n.sheets), 7)
        self.assertEqual(sorted(refs), sorted(n.parts))
        # B とのケーブルの番地は A の 74LS244 の出力（B の J1 の 31 番 ＝ A1）。拡張の端子と入力基板も同じ線（DR-203）
        self.assertIn(('J1', '31'), n.nets['BA1'])
        self.assertIn(('U78', '18'), n.nets['BA1'])
        self.assertIn(('J8', '23'), n.nets['BA1'])
        self.assertIn(('J6', '17'), n.nets['BA1'])
        # 基板の中の番地は 74S244（U95・U96）の LA。CPU の A1 は緩衝器の入力だけ（DR-203）
        self.assertIn(('U95', '18'), n.nets['LA1'])
        self.assertIn(('U97', '18'), n.nets['C16'])
        self.assertIn(('X1', '8'), n.nets['C16OSC'])
        # 16 MHz は 2 本：U97 の 1 個目は西の列、8 個目の C16AE は東の映像。CP・TK・CRCO で打ち合う VPC（U141）と
        # 74LS163（U144）は同じ C16AE（OI-126、LOG-84）
        self.assertIn(('U97', '3'), n.nets['C16AE'])
        self.assertIn(('U141', '1'), n.nets['C16AE'])
        self.assertIn(('U144', '2'), n.nets['C16AE'])
        self.assertIn(('R33', '1'), n.nets['C16'])
        # 映像とブリッジが分け合う 74S74（U84）：1 個目の CLK は C16N、2 個目は 16 MHz で HSYNC を取る
        # （74S244 で緩衝した HSB。DR-203）
        self.assertIn(('U84', '3'), n.nets['C16N'])
        self.assertIn(('U84', '11'), n.nets['C16AE'])
        self.assertIn(('U84', '12'), n.nets['HSB'])
        # C16 は U97 の 4 つの出力に分ける（DR-219、OI-126）：A の西（18）と東（3）、B の西と Temporal・DSP 子基板へ
        # （7 → J2.43）、B の東へ（5 → J2.47）。前の J1.2 は GND
        self.assertEqual(sorted(n.nets['C16T']), [('J2', '43'), ('U97', '7')])
        self.assertEqual(sorted(n.nets['C16E']), [('J2', '47'), ('U97', '5')])
        self.assertIn(('U97', '18'), n.nets['C16'])
        self.assertIn(('U1', '3'), n.nets['C16'])
        self.assertIn(('J1', '2'), n.nets['GND'])
        for p in ('2', '13', '15', '17'):
            self.assertIn(('U97', p), n.nets['C16OSC'])
        # Main RAM は MB8264A-10、VRAM は HM4864A-12 のまま（DR-216）
        self.assertEqual({n.parts[f'U{k}']['value'] for k in range(25, 41)}, {'MB8264A-10'})
        self.assertEqual({n.parts[f'U{k}']['value'] for k in range(110, 126)}, {'HM4864A-12'})
        self.assertIn(('U97', '4'), n.nets['HSYNC'])
        # 分け合う 74S260（U162）の Z1 はブリッジの ADC へ。ブリッジの模型の 74S260 は載せない
        self.assertEqual(sorted(n.nets['Z1']), [('U162', '5'), ('U83', '2')])
        # MIDI OUT は 7407 の 3 個目
        self.assertEqual(sorted(n.nets['MIDI_OUTN']), [('R27', '2'), ('U22', '6')])
        # BCT のクロックは CLK8（模型の 16 MHz と ce の代わり）
        self.assertIn(('U6', '1'), n.nets['CLK8'])

    def test_audio(self):
        n = netlist.build('audio')
        self.assertEqual(n.errors, [])
        self.assertEqual(len(n.parts), 63)
        # B の J10 の 16 番（DOC の有無）は 4066 の AGND への側の制御と、反転の入口へ
        self.assertEqual(sorted(n.nets['DOC']), [('J1', '16'), ('R29', '2'), ('R30', '1'), ('U6', '5'), ('U6', '6')])
        # 本体 DAC の L の電流は I/V の加算点（B の J10 の 8 番）
        self.assertEqual(sorted(n.nets['DACL']), [('J1', '8'), ('R1', '1'), ('R2', '2'), ('U1', '2')])
        # ミキサの L の出力は A の J16 の 5 番（LINE OUT の 100 Ω の前）
        self.assertIn(('J2', '5'), n.nets['LOUTL'])
        self.assertIn(('U5', '1'), n.nets['LOUTL'])


if __name__ == '__main__':
    unittest.main()
