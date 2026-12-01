"""staging_logic.py の確かめを unittest で回す（py -m unittest discover -s tools/staging）。"""
import random
import unittest

import staging_logic as sl


class StagingPal(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.pals = sl.load()

    def test_stc_follows_the_frame(self):
        n, errors = sl.check_stc(self.pals, random.Random(2), 1500)
        self.assertEqual(errors, [])

    def test_cra_matches_the_reference_and_the_emulator(self):
        n, max_w, margin, errors = sl.check_cra(self.pals, random.Random(3), 9)
        self.assertGreater(n, 300)
        self.assertGreater(max_w, 1)
        self.assertGreaterEqual(margin, 0)
        self.assertEqual(errors, [])

    def test_waits(self):
        # 取り合いがなければどの位相でも 1 ウェイト。混んだ並びで 7、切れた読出しを 1 つ挟んで 11（§04）
        for e0 in range(40, 48, 2):
            self.assertEqual(sl.emulator_waits(lambda k: False, e0), 1)
        self.assertEqual(sl.worst_wait(), (sl.W_DENSE, sl.W_MAX))

    def test_timing_budget(self):
        self.assertEqual(sl.check_budget(), [])

    def test_the_generated_verilog_is_current(self):
        self.assertEqual(sl.stale(), [])

    def _mutated(self, old, new):
        text = sl.PAL_FILE.read_text(encoding='utf-8')
        self.assertEqual(text.count(old), 1)
        return {p.name: p for p in sl.palasm.parse(text.replace(old, new))}

    def test_checks_catch_a_release_at_q0(self):
        # 2 スロット目の後の q0 の縁で CPU に戻すと、IL が取り込む前に ROM の番地が変わる
        pals = self._mutated('/MS := /CLK8*/F0*RQ9N + CLK8*/F0*K0', '/MS := /CLK8*/F0*RQ9N + /CLK8*F0*K0')
        _, _, _, errors = sl.check_cra(pals, random.Random(4), 3)
        self.assertNotEqual(errors, [])

    def test_checks_catch_a_short_write_buffer(self):
        # Fabric の書込みの緩衝器を q3 で離すと、74S74 で延ばした WE の間にデータがない
        pals = self._mutated('/FWBN := /CLK8*/F0*/F1*/RQ0N*OPW + CLK8*F0*/FWBN', '/FWBN := /CLK8*/F0*/F1*/RQ0N*OPW')
        _, errors = sl.check_stc(pals, random.Random(5), 300)
        self.assertNotEqual(errors, [])


if __name__ == '__main__':
    unittest.main()
