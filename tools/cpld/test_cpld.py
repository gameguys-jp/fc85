"""tools/cpld/fit.py の試験。道具（Yosys・fitter）が要らない部分を確かめ、FC85_ATF15XX と Yosys があれば B の窓を
fit する。

    py -m unittest discover -s tools/cpld
"""
import hashlib
import os
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import fit  # noqa: E402

LIB = '''library(atf15xx) {
    cell(BUF) {
        pin(A) {
            direction: input;
        }
    }
    cell(TRI) {
        area: 0;
        pin(A) {
            direction: input;
        }
        pin(EN) {
            direction: input;
        }
        pin(Q) {
            direction: output;
        }
    }
    cell(bibuf) {
        pin(EN) {
            direction: input;
        }
    }
}
'''

REPORT = '''Total dedicated input used:\t1/4 \t(25%)
Total I/O pins used\t\t55/64 \t(85%)
Total Macro cells used \t\t36/128 \t(28%)
Total Flip-Flop used \t\t6/128 \t(4%)
Total Pts \t\t\t\t111
$Device PLCC84 fits; JTAG ON; Secure OFF
'''


class TestParts(unittest.TestCase):
    def test_fix_lib_only_tri(self):
        out = fit.fix_lib(LIB)
        tri = out[out.index('cell(TRI)'):out.index('cell(bibuf)')]
        self.assertIn('pin(ENA)', tri)
        self.assertNotIn('pin(EN)', tri)
        self.assertIn('pin(EN)', out[out.index('cell(bibuf)'):])   # bibuf の EN はそのまま

    def test_fix_lib_needs_tri(self):
        with self.assertRaises(ValueError):
            fit.fix_lib(fit.fix_lib(LIB))

    def test_parse_fit(self):
        r = fit.parse_fit(REPORT)
        self.assertTrue(r['fits'])
        self.assertEqual(r['mc'], (36, 128))
        self.assertEqual(r['io'], (55, 64))
        self.assertEqual(r['ff'], (6, 128))
        self.assertEqual(r['din'], (1, 4))
        self.assertEqual(r['pt'], 111)
        self.assertFalse(fit.parse_fit('Checking Extra wiring failed ...')['fits'])

    def test_prims(self):
        vo = 'AND15 AND15_9 (s_11, a, b);\nOR3 OR3_1 (x, y, z, w);\n  AND2 AND2_3 (p, q, r);\n'
        out = fit.prims(vo)
        for m in ('module AND2 ', 'module AND15 ', 'module OR3 ', 'module BUF ', 'module INV ', 'module XOR2 ',
                  'primitive PRIM_DFFE'):
            self.assertIn(m, out)
        self.assertIn('assign Q = I0 & I1 & I2', out)
        self.assertNotIn('module AND3 ', out)

    def test_rename_module(self):
        src = 'module bwin (\n);\nendmodule\nmodule bwin_x (\n);\nendmodule\n'
        out = fit.rename_module(src, 'bwin', 'bwin_rtl')
        self.assertIn('module bwin_rtl (', out)
        self.assertIn('module bwin_x (', out)
        with self.assertRaises(ValueError):
            fit.rename_module(src, 'tboard', 'x')

    def test_check_vendor(self):
        with tempfile.TemporaryDirectory() as d:
            v = Path(d)
            self.assertEqual(sorted(fit.check_vendor(v)), sorted(fit.SHA1))
            (v / 'aprim.lib').write_bytes(b'x')
            self.assertIn('aprim.lib', fit.check_vendor(v))
            self.assertNotEqual(hashlib.sha1(b'x').hexdigest(), fit.SHA1['aprim.lib'])

    def test_script_order(self):
        s = fit.yosys_script(['a.v'], 'top', 'cells.lib', 'techmap.v', 'top.edif').splitlines()
        # 平らにしてから 3 状態を拾い、定数の後を掃除してから口を写す（手当て 3）
        self.assertLess(s.index('flatten'), s.index('tribuf'))
        self.assertLess(s.index('opt_clean -purge'), next(i for i, x in enumerate(s) if x.startswith('iopadmap')))
        self.assertIn('-toutpad TRI ENA:A:Q', '\n'.join(s))
        self.assertEqual(s[-1], 'write_edif -lsbidx top.edif')


@unittest.skipUnless(os.environ.get('FC85_ATF15XX') and fit.find_tool('yosys')[0]
                     and not fit.check_vendor(Path(os.environ.get('FC85_ATF15XX', '.')) / 'vendor'),
                     'FC85_ATF15XX と Yosys と fitter がない')
class TestFit(unittest.TestCase):
    def test_bwin_fits(self):
        work = fit.ROOT / 'build' / 'cpld' / 'test_bwin'
        r = fit.fit('bwin', work)
        self.assertTrue(r['fits'])
        self.assertLessEqual(r['io'][0], r['io'][1])
        self.assertEqual(r['ff'][0], 6)
        self.assertTrue((work / 'bwin_cpld.jed').exists())


if __name__ == '__main__':
    unittest.main()
