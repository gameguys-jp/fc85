"""部品表の点検（bom.py、era.toml）の試験。結線表（netlist.py が書く JSON）がなければ飛ばす。"""
import pathlib
import sys
import unittest

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import bom  # noqa: E402

HAVE = all((bom.NETS / f'{b}.json').exists() for b in bom.boards())


class TestEra(unittest.TestCase):
    def test_rows(self):
        """era.toml の行は src・doc・note を持ち、src は「ID 頁」か「ID」の形。"""
        for k, e in bom.load_era().items():
            self.assertEqual(set(e), {'src', 'doc', 'note'}, k)
            for s in e['src']:
                self.assertRegex(s, r'^[A-Z][A-Za-z0-9]*( (PDF )?p\.\S+)?$', k)
            if not e['src']:
                self.assertTrue(e['note'], f'{k}：出典がないなら note に書く')

    @unittest.skipUnless(HAVE, '結線表がない（py tools/schematic/netlist.py <基板>）')
    def test_parts(self):
        """全部品にシンボルとフットプリントがあり、出典を求める型番はすべて era.toml に行がある。"""
        era = bom.load_era()
        kinds, bad = bom.survey()
        self.assertEqual(bad, [])
        miss = [v for v, k in kinds.items() if k['active'] and bom.era_of(era, v, k['part']) is None]
        self.assertEqual(miss, [])


if __name__ == '__main__':
    unittest.main()
