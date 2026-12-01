"""hostbus_logic.py の確かめを unittest で回す（py -m unittest discover -s tools/hostbus）。"""
import random
import unittest

import hostbus_logic as hb


class HostBusPal(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.pals = hb.load()

    def test_decode_matches_the_address_map(self):
        n, errors = hb.check_decode(self.pals)
        self.assertGreater(n, 100000)
        self.assertEqual(errors, [])

    def test_cycle_waits(self):
        n, errors = hb.check_cycles(self.pals, random.Random(2))
        self.assertEqual(errors, [])

    def test_main_ram_arbitration(self):
        n, blocked, errors = hb.check_ram(self.pals, random.Random(5), 15)
        self.assertGreater(blocked, 20)
        self.assertEqual(errors, [])

    def test_the_cpu_waits_for_a_pending_burst(self):
        # 見張りの要求（100）の一続きが CPU の RAS（100〜105）の休みで 108 に遅れ、その縁の HSYNC の要求が
        # 134 からの 2 つ目になる。間の CPU のアクセス（S4 の縁 116）は 160 まで待つ（hostbus.md §07）
        ref = hb.RamArbiter([100, 108])
        self.assertEqual(ref.access(100), 100)
        self.assertEqual(ref.access(116), 160)

    def test_the_generated_verilog_is_current(self):
        self.assertEqual(hb.stale(), [])

    def test_checks_catch_a_wrong_refresh_start(self):
        text = hb.PAL_FILE.read_text(encoding='utf-8').replace(
            '/RFBN := /CLK8*/RFQN*RASCN*RFBN*RESN', '/RFBN := /CLK8*/RFQN*RFBN*RESN')
        pals = {p.name: p for p in hb.palasm.parse(text)}
        _, _, errors = hb.check_ram(pals, random.Random(3), 10)
        self.assertNotEqual(errors, [])


if __name__ == '__main__':
    unittest.main()
