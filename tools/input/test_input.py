"""入出力の部（input_logic.py）の試験。式を少し変えると、確かめが誤りを見つけるかも見る。"""
import random
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import input_logic as il  # noqa: E402

TEXT = il.PAL_FILE.read_text(encoding='utf-8')


def _mutated(old, new):
    assert TEXT.count(old) == 1, old
    return il.load(TEXT.replace(old, new))


class TestInput(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.pals = il.load()

    def test_dec(self):
        self.assertEqual(il.check_dec(self.pals), [])

    def test_ird(self):
        self.assertEqual(il.check_ird(self.pals), [])

    def test_buf(self):
        self.assertEqual(il.check_buf(self.pals), [])

    def test_seq_reset(self):
        self.assertEqual(il.check_seq_reset(self.pals), [])

    def test_irq(self):
        writes, sets, errors = il.check_irq(self.pals, random.Random(3), runs=4)
        self.assertEqual(errors, [])
        self.assertGreater(writes, 500)
        self.assertGreater(sets, 2000)

    def test_seq(self):
        writes, worst, errors = il.check_seq(self.pals, random.Random(4), runs=1)
        self.assertEqual(errors, [])
        self.assertGreater(writes, 30)
        self.assertLess(worst * il.P8, 1.5e6)       # 1 チャネルが 1.5 ms 以内に読み直される

    def test_budget(self):
        self.assertEqual(il.check_budget(), [])

    def test_main(self):
        self.assertEqual(il.main(['--seed', '5']), 0)

    def test_the_generated_verilog_is_current(self):
        self.assertEqual(il.stale(), [])

    def test_verilog_modules_have_the_pins(self):
        src = il.verilog_source(self.pals)
        for name in ('dec', 'irq', 'ird', 'seq', 'buf'):
            self.assertIn(f'module inp_{name}', src)
        self.assertIn('input  wire ce,', src)
        self.assertIn('output wire IODTKN', src)


class TestMutations(unittest.TestCase):
    """式の変異：確かめが誤りを出すこと。"""

    def test_dec_dtack_on_acia(self):
        pals = _mutated('/IODTKN = /A4 + /A2', '/IODTKN = /A4 + /A3')
        self.assertNotEqual(il.check_dec(pals), [])

    def test_dec_vpa_on_odd_read(self):
        pals = _mutated('/IOVPAN = RW*/UDSN + /RW', '/IOVPAN = RW + /RW')
        self.assertNotEqual(il.check_dec(pals), [])

    def test_ird_status_bit(self):
        pals = _mutated('/D2 = /A1*IRQ5N + A1', '/D2 = /A1*/IRQ5N + A1')
        self.assertNotEqual(il.check_ird(pals), [])

    def test_buf_expansion_without_as(self):
        pals = _mutated('/EXPN = /ASN*/A23*/A22*A21*A20', '/EXPN = /A23*/A22*A21*A20')
        self.assertNotEqual(il.check_buf(pals), [])

    def test_irq_wrong_data_bit(self):
        pals = _mutated('/EQAN*/WSN*A4*A3*/WQ*/A1*D0', '/EQAN*/WSN*A4*A3*/WQ*/A1*D1')
        self.assertNotEqual(il.check_irq(pals, random.Random(6), runs=2)[2], [])

    def test_irq_reset_kept(self):
        pals = _mutated('/FE := /RSTN + /X1*/FE', '/FE := /X1*/FE')
        self.assertNotEqual(il.check_irq(pals, random.Random(7), runs=2)[2], [])

    def test_irq_enable_every_edge(self):
        pals = _mutated('/EA := /RSTN + /WSN*A4*A3*/WQ*A1*/D0', '/EA := /RSTN + /WSN*A4*A3*A1*/D0')
        self.assertNotEqual(il.check_irq(pals, random.Random(8), runs=4)[2], [])

    def test_irq_dtack_late(self):
        pals = _mutated('/WQ := WSN', '/WQ := WSN + /WQ')
        self.assertNotEqual(il.check_irq(pals, random.Random(9), runs=1)[2], [])

    def test_seq_write_under_as(self):
        pals = _mutated('/WE0N := RSTN*S2*S1*/S0*ES*ASN*/Q2', '/WE0N := RSTN*S2*S1*/S0*ES*/Q2')
        self.assertNotEqual(il.check_seq(pals, random.Random(10), runs=1)[2], [])

    def test_seq_short_start(self):
        pals = _mutated('/STRT := /RSTN + S2 + S1*/S0', '/STRT := /RSTN + S2 + S1')
        self.assertNotEqual(il.check_seq(pals, random.Random(11), runs=1)[2], [])

    def test_seq_reset_missing(self):
        pals = _mutated('/S1 := /RSTN + S2*/S1', '/S1 := S2*/S1')
        self.assertNotEqual(il.check_seq_reset(pals), [])


if __name__ == '__main__':
    unittest.main()
