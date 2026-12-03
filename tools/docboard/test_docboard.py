"""DOC 子基板（docboard_logic.py）の試験。式や回路を少し変えると、確かめが誤りを見つけるかも見る。"""
import random
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import docboard_logic as dl  # noqa: E402

TEXT = dl.PAL_FILE.read_text(encoding='utf-8')


def _mutated(old, new):
    assert TEXT.count(old) == 1, old
    return dl.load(TEXT.replace(old, new))


def _cycles(pals, mutate=(), seed=5, cycles=200):
    return dl.check_cycles(pals, random.Random(seed), cycles, mutate)[0]


class TestDocboard(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.pals = dl.load()

    def test_drc(self):
        self.assertEqual(dl.check_drc(self.pals), [])

    def test_cycles(self):
        errors, b = dl.check_cycles(self.pals, random.Random(1), 400)
        self.assertEqual(errors, [])
        for k in dl.KINDS:
            self.assertGreater(b.kind.count(k), 40, k)
        # E Low は毎回読み、P2A の窓は書くか読み、ほかの E High は RAS̄ だけ
        cas = [r['cas'] for r in b.rec]
        self.assertTrue(all(cas[0::2]))
        self.assertEqual(sum(cas[1::2]), sum(k.startswith('p2a') for k in b.kind))

    def test_budget(self):
        self.assertEqual(dl.check_budget(), [])

    def test_verilog_is_current(self):
        self.assertEqual(dl.stale(), [])

    def test_pal_mutations(self):
        for old, new in (
                ('/BLK := /E + /S1N', '/BLK := /S1N'),
                ('/WEN := E*/S1N*RDHN', '/WEN := E*/S1N'),
                ('/PRD := /E + S1N + RDHN', '/PRD := /E + S1N + /RDHN'),
                ('/BWCN := E*/BCN*/RW', '/BWCN := E*/BCN'),
                ('/BRD := /E + BCN + /RW', '/BRD := /E + BCN'),
                ('/PDON = E*/WEN', '/PDON = /WEN'),
                ('/BWEN = E*/BWCN', '/BWEN = /BWCN')):
            with self.subTest(old=old):
                pals = _mutated(old, new)
                self.assertNotEqual(dl.check_drc(pals), [])
                self.assertNotEqual(_cycles(pals), [])

    def test_circuit_mutations(self):
        for m in dl.MUTATIONS:
            with self.subTest(mutation=m):
                self.assertNotEqual(_cycles(self.pals, (m,)), [])

    def test_budget_mutations(self):
        for key, value in (('ls153_s', 60), ('tcac', 160), ('pal_tpd', 70), ('e_addr', 90)):
            with self.subTest(key=key):
                t = dict(dl.T)
                t[key] = value
                self.assertNotEqual(dl.check_budget(t), [])

    def test_budget_rows(self):
        names = [r[0] for r in dl.budget()]
        self.assertEqual(len(names), len(set(names)))
        # E の縁の受け渡しは [V] として出す
        self.assertTrue(all(r[4] for r in dl.budget() if r[0] in ('x_ad_off', 'x_dram_off', 'x_a_on', 'x_a_off')))


if __name__ == '__main__':
    unittest.main()
