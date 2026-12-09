"""review.py と io.toml の試験。結線表（netlist.py の JSON）がなければ、部品を読む試験は飛ばす。"""
import pathlib
import re
import sys
import unittest

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import bom  # noqa: E402
import review  # noqa: E402

FIELDS = {'iil', 'iih', 'iol', 'ioh', 'ioz', 'cin', 'cl', 'kpf', 'kpf2', 'ksrc', 'pins', 'like', 'class', 'oc', 'src',
          'note'}


class Rows(unittest.TestCase):
    def test_fields(self):
        io = review.load_io()
        for name, row in io.items():
            if name == 'match':
                for pat, target in row.items():
                    re.compile(pat)
                    self.assertIn(target, io, pat)
                continue
            self.assertLessEqual(set(row) - FIELDS, set(), name)
            if 'like' in row:
                self.assertIn(row['like'], io, name)
            for pat in row.get('pins', {}):
                re.compile(pat)
            for k in ('iil', 'iih', 'iol', 'ioh', 'ioz', 'cin'):
                if k in row:
                    self.assertGreaterEqual(row[k], 0, f'{name}.{k}（大きさだけ書く）')

    def test_resolve(self):
        io = review.load_io()
        r = review.resolve(io, '74LS244')
        self.assertEqual((r['iol'], r['ioh'], r['iil']), (24, 15, 0.2))
        self.assertEqual(review.pin_params(review.resolve(io, '74LS157'), 'S')['iil'], 0.8)
        self.assertEqual(review.row_for(io, '16MHz', 'OSC_DIP14')['row'], 'OSC_DIP14')

    def test_extra_delay(self):
        io = review.load_io()
        ls = review.pin_params(review.row_for(io, '74LS00', ''), 'Y')
        self.assertAlmostEqual(review.extra_delay(ls, 100), 0.108 * 85)
        self.assertEqual(review.extra_delay(ls, 10), 0)
        s = review.pin_params(review.resolve(io, '74S74'), 'Q')
        self.assertAlmostEqual(review.extra_delay(s, 150), 0.071 * 35 + 0.031 * 100)
        buf = review.pin_params(review.resolve(io, '74S244'), 'O0a')
        self.assertAlmostEqual(review.extra_delay(buf, 150), 0.02 * 100)
        self.assertAlmostEqual(review.extra_delay(review.resolve(io, 'HM4864'), 200), 0.145 * 100)
        self.assertIsNone(review.extra_delay({'iol': 1}, 100))

    def test_resistance(self):
        self.assertEqual(review.resistance('4.7k'), 4700)
        self.assertEqual(review.resistance('1k'), 1000)
        self.assertEqual(review.resistance('330'), 330)


@unittest.skipUnless(all((bom.NETS / f'{b}.json').exists() for b in bom.boards()), '結線表がない')
class Parts(unittest.TestCase):
    def test_known(self):
        s = review.System()
        unknown = sorted({s.part(b, ref)['value'] for (b, ref), row in s.rows.items()
                          if row is None and re.match(r'^(U|Q|X|Y|DL)\d', ref)})
        self.assertEqual(unknown, [], 'io.toml に行のない型番')

    def test_mates(self):
        s = review.System()
        i = s.sysof[('a', 'IODTKN')]
        self.assertIn(('b', 'IODTKN'), s.nets[i])


if __name__ == '__main__':
    unittest.main()
