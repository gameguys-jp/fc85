"""mech.py の確かめの試験（作りものの盤で。KiCad は使わない）。"""
import copy
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import mech  # noqa: E402


def pins(x, y, n=4):
    """2 列のヘッダのピン（1 番が (x, y)、奇数が左の列）。"""
    return {str(i + 1): [x + 2.54 * (i % 2), y + 2.54 * (i // 2)] for i in range(n)}


def part(ref, fp, side, box, h, **kw):
    d = {'ref': ref, 'fp': fp, 'side': side, 'box': box, 'h': h, 'src': 'step', 'mated': None,
         'at': [(box[0] + box[2]) / 2, (box[1] + box[3]) / 2]}
    d.update(kw)
    return d


def hole(ref, x, y):
    return part(ref, 'MountingHole:MountingHole_3.2mm_M3', 'F', [x - 3, y - 3, x + 3, y + 3], 0.0, at=[x, y])


def boards():
    a = {'w': 100.0, 'h': 80.0, 'thick': 1.6, 'parts': [
        hole('H1', 4.0, 4.0), hole('H2', 96.0, 4.0),
        part('U1', 'fc85:DIP-16_W7.62mm_Pad1.5mm', 'F', [10, 10, 20, 30], 7.2),
        part('J1', 'fc85:IDC-Header_2x25_P2.54mm_Vertical_Pad1.5mm', 'F', [40, 10, 50, 20], 9.1, mated=13.0,
             pads=pins(42, 12)),
        part('J7', 'fc85:PinHeader_2x30_P2.54mm_Vertical_Pad1.5mm', 'F', [5, 70, 15, 80], 8.6, pads=pins(6, 72)),
    ]}
    b = {'w': 100.0, 'h': 80.0, 'thick': 1.6, 'parts': [
        hole('H1', 4.0, 4.0), hole('H2', 96.0, 4.0), hole('H5', 54.0, 44.0),
        part('J1', 'fc85:IDC-Header_2x25_P2.54mm_Vertical_Pad1.5mm', 'B', [40, 10, 50, 20], 9.1, mated=13.0,
             pads=pins(42, 12)),
        part('J6', 'fc85:PinHeader_2x25_P2.54mm_Vertical_Pad1.5mm', 'F', [60, 50, 66, 60], 8.6, pads=pins(61, 52)),
        part('U5', 'fc85:DIP-20_W7.62mm_Pad1.5mm', 'F', [70, 45, 80, 60], 7.2),
    ]}
    s = {'w': 40.0, 'h': 30.0, 'thick': 1.6, 'parts': [
        hole('H1', 4.0, 4.0),
        part('J1', 'Connector_PinSocket_2.54mm:PinSocket_2x25_P2.54mm_Vertical', 'B', [10, 10, 16, 20], 8.5,
             pads=pins(11, 12)),
        part('U1', 'Package_DIP:DIP-14_W7.62mm', 'F', [20, 5, 30, 25], 7.2),
    ]}
    return {'a': a, 'b': b, 's': s}


ASM = {'a': (None, (0.0, 0.0), {}), 'b': ('a', (0.0, 0.0), {}), 's': ('b', (50.0, 40.0), {'J6': 'J1'})}
EXTRA = {'cart': (0.0, 60.0, 30.0, 80.0), 'cart_ref': 'J7', 'cables': [('a', 'J1', 'b', 'J1')]}


def run(bs, cfg=None):
    cfg = cfg or mech.load_cfg()
    cfg = copy.deepcopy(cfg)
    cfg['edges'] = {}
    return mech.check(bs, cfg, ASM, EXTRA)


class TestCheck(unittest.TestCase):
    def test_good(self):
        errs, notes = run(boards())
        self.assertEqual(errs, [])
        self.assertTrue(any('ケーブルの対' in n for n in notes))

    def test_socket_moved(self):
        bs = boards()
        sk = bs['s']['parts'][1]
        sk['pads'] = {k: [x + 1.0, y] for k, (x, y) in sk['pads'].items()}
        errs, _ = run(bs)
        self.assertTrue(any('配置の定義' in e and '違う' in e for e in errs), errs)
        self.assertTrue(any('ピンの食い違い 1.000' in e for e in errs), errs)

    def test_socket_on_top(self):
        bs = boards()
        bs['s']['parts'][1]['side'] = 'F'
        errs, _ = run(bs)
        self.assertTrue(any('親は上面、子は下面' in e for e in errs), errs)

    def test_tall_under_daughter(self):
        bs = boards()
        bs['b']['parts'][-1]['box'] = [55, 45, 65, 49]      # 子基板の下に入れる
        bs['b']['parts'][-1]['h'] = 10.0
        errs, _ = run(bs)
        self.assertTrue(any('b:U5' in e and '当たる' in e for e in errs), errs)

    def test_header_under_its_socket_is_fine(self):
        errs, notes = run(boards())
        self.assertFalse(any('J6' in e for e in errs))

    def test_cable_pair_too_tall(self):
        bs = boards()
        bs['a']['parts'][3]['mated'] = 22.0
        errs, _ = run(bs)
        self.assertTrue(any('a:J1' in e and 'b:J1' in e for e in errs), errs)

    def test_missing_hole(self):
        bs = boards()
        bs['b']['parts'] = [p for p in bs['b']['parts'] if p['ref'] != 'H5']
        errs, _ = run(bs)
        self.assertTrue(any('s:H1 の下に b の穴がない' in e for e in errs), errs)

    def test_ab_holes(self):
        bs = boards()
        bs['a']['parts'][1]['at'] = [90.0, 4.0]
        errs, _ = run(bs)
        self.assertTrue(any('b:H2' in e for e in errs) and any('a:H2' in e for e in errs), errs)

    def test_cartridge(self):
        bs = boards()
        bs['a']['parts'].append(part('C9', 'Capacitor_THT:C_Disc_D3.0mm_W1.6mm_P2.50mm', 'F', [20, 70, 23, 72], 1.6))
        errs, _ = run(bs)
        self.assertTrue(any('カートリッジの所に a:C9' in e for e in errs), errs)

    def test_outside(self):
        bs = boards()
        asm = dict(ASM)
        asm['s'] = ('b', (70.0, 40.0), {'J6': 'J1'})
        cfg = copy.deepcopy(mech.load_cfg())
        cfg['edges'] = {}
        errs, _ = mech.check(bs, cfg, asm, EXTRA)
        self.assertTrue(any('外形からはみ出す' in e for e in errs), errs)

    def test_unknown_height(self):
        bs = boards()
        bs['b']['parts'][-1]['h'] = None
        errs, _ = run(bs)
        self.assertTrue(any('高さが分からない' in e for e in errs), errs)

    def test_edge(self):
        bs = boards()
        cfg = copy.deepcopy(mech.load_cfg())
        cfg['edges'] = {'a': {'front': ['J7', 'U1']}}
        cfg['edge_allow'] = {}
        errs, _ = mech.check(bs, cfg, ASM, EXTRA)
        self.assertEqual([e for e in errs if '縁' in e], ['a:U1 が front の縁から 50.00 mm 離れている'])


class TestHeight(unittest.TestCase):
    def test_rules(self):
        cfg = mech.load_cfg()
        with tempfile.TemporaryDirectory() as d:
            p = pathlib.Path(d) / 'Package_DIP.3dshapes'
            p.mkdir()
            (p / 'DIP-16_W7.62mm.step').write_text(
                "#1=CARTESIAN_POINT('',(0.,0.,-3.3));\n#2=CARTESIAN_POINT('',(1.,2.,3.68));\n", encoding='latin-1')
            h, src = mech.part_height('fc85:DIP-16_W7.62mm_Pad1.5mm', 'U3', [], cfg, pathlib.Path(d))
            self.assertEqual((h, src), (round(3.68 + cfg['stack']['socket'], 3), 'step+socket'))
            h, src = mech.part_height('fc85:DIP-16_W7.62mm_Pad1.5mm', 'RN1', [], cfg, pathlib.Path(d))
            self.assertEqual((h, src), (3.68, 'step'))
            h, src = mech.part_height('fc85:DIN-5_Jack', 'J9', [], cfg, pathlib.Path(d))
            self.assertEqual(src, 'table')
            self.assertEqual(mech.part_height('fc85:Unknown', 'X1', [], cfg, pathlib.Path(d)), (None, None))
        self.assertEqual(mech.mated_height('fc85:IDC-Header_2x25_P2.54mm_Vertical_Pad1.5mm', cfg), 13.0)


if __name__ == '__main__':
    unittest.main()
