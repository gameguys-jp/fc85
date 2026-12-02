"""video_logic.py の確かめを unittest で回す（py -m unittest discover -s tools/video）。"""
import random
import unittest

import video_logic as vl


class VideoPal(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.pals = vl.load()

    def test_vtm_follows_the_acrtc(self):
        n, lock, errors = vl.check_vtm(self.pals, random.Random(2), 1000)
        self.assertEqual(errors, [])
        self.assertLessEqual(lock, 8)

    def test_adc_logic(self):
        self.assertEqual(vl.check_adc(self.pals), [])

    def test_bridge_matches_the_reference(self):
        n_cpu, n_fab, wc, wf, bw, errors = vl.check_bridge(self.pals, random.Random(3), 9, 4000)
        self.assertEqual(errors, [])
        self.assertGreater(n_cpu, 500)
        self.assertGreater(n_fab, 800)
        # CPU の待ちは計算の上限（DMA の 1 語）まで届く
        self.assertEqual(wc, vl.W_CPU)
        self.assertLessEqual(wf, vl.W_FAB)

    def test_bridge_settles_from_power_on(self):
        self.assertEqual(vl.check_bridge_power_on(self.pals), [])

    def test_timing_budget(self):
        self.assertEqual(vl.check_budget(), [])

    def test_the_generated_verilog_is_current(self):
        self.assertEqual(vl.stale(), [])

    def test_verilog_modules_have_the_pins(self):
        src = vl.verilog_source(self.pals)
        for name in ('vtm', 'abr', 'adc', 'vld', 'fad', 'viq', 'vsy', 'vpc', 'vdc', 'vpr', 'vrd'):
            self.assertIn(f'module vid_{name}', src)
        self.assertIn('input  wire ce,', src)

    def _mutated(self, old, new):
        text = vl.PAL_FILE.read_text(encoding='utf-8')
        self.assertEqual(text.count(old), 1)
        return {p.name: p for p in vl.palasm.parse(text.replace(old, new))}

    def _bridge_errors(self, pals, seed):
        # 参照と比べず、出来事の並びの確かめだけで捕まるか
        return vl.check_bridge(pals, random.Random(seed), 6, 3000, use_ref=False)[-1]

    def test_checks_catch_cs_right_after_the_switch(self):
        # FSD を見ずに CQ を立てると、R/W を CPU に戻した次の縁で CS が出る（tRWS が足りない）
        pals = self._mutated('/CLK8*/ASN*/SELN*FSN*FSDN + CLK8*/CQN', '/CLK8*/ASN*/SELN*FSN + CLK8*/CQN')
        self.assertNotEqual(self._bridge_errors(pals, 4), [])

    def test_checks_catch_dack_right_after_the_switch(self):
        pals = self._mutated('/FON := /DKFN*/FSN*/FSDN', '/FON := /DKFN*/FSN')
        self.assertNotEqual(self._bridge_errors(pals, 5), [])

    def test_checks_catch_an_early_switch_back(self):
        # FO の戻りと同じ縁で切替を戻すと、R/W のホールド（tDRWH）が取れない
        pals = self._mutated('+ /FSN*/DKFN + /FSN*/FON', '+ /FSN*/DKFN')
        self.assertNotEqual(self._bridge_errors(pals, 6), [])

    def test_checks_catch_read_data_dropped_before_il(self):
        # RH を q2 の縁でも戻すと、IL が取り込む q0 の前に FD から消える
        pals = self._mutated('+ /RHN*CLK8 + /RHN*/F0 +', '+ /RHN*CLK8 +')
        self.assertNotEqual(self._bridge_errors(pals, 7), [])

    def test_checks_catch_a_latch_that_reopens(self):
        pals = self._mutated('/RL := /FON*/OPW*DTS + /RL*/RHN', '/RL := /FON*/OPW*DTS')
        self.assertNotEqual(self._bridge_errors(pals, 8), [])

    def test_checks_catch_a_short_write_buffer(self):
        # 書込みの緩衝器を DACK と一緒に戻すと、ACRTC のデータの保持（tDWDH）が取れない
        pals = self._mutated('/FWN := /DKFN*/FSN*/FSDN*OPW + /FSN*/FON*OPW', '/FWN := /DKFN*/FSN*/FSDN*OPW')
        self.assertNotEqual(self._bridge_errors(pals, 9), [])

    def test_checks_catch_a_write_flag_that_drops(self):
        # WQ を奇数の縁で保たないと、CPU の書込みのデータの緩衝器が CS↑ の前に切れる
        pals = self._mutated('+ CLK8*/WQN', '')
        self.assertNotEqual(self._bridge_errors(pals, 10), [])

    def test_checks_catch_a_byte_read_select(self):
        pals = self._mutated('/WINN*Z1*Z2*/UDSN*/LDSN', '/WINN*Z1*Z2*/UDSN')
        self.assertNotEqual(vl.check_adc(pals), [])

    def test_checks_catch_a_buffer_on_display_reads(self):
        pals = self._mutated('P2*/P1*P0*MRD*/DRAW*HSYNC', 'P2*/P1*P0*MRD*HSYNC')
        self.assertNotEqual(vl.check_vtm(pals, random.Random(11), 200)[-1], [])

    def test_checks_catch_cas_in_refresh(self):
        pals = self._mutated('P2*/P1*/P0*MRD*HSYNC', 'P2*/P1*/P0*MRD')
        self.assertNotEqual(vl.check_vtm(pals, random.Random(12), 200)[-1], [])

    def test_checks_catch_a_free_running_phase(self):
        # MCYC を取り直さないと、電源投入の位相によっては ACRTC のサイクルとずれたままになる
        pals = self._mutated('P1*/P0*/MCYC', 'P1*/P0*/P2')
        self.assertNotEqual(vl.check_vtm(pals, random.Random(13), 200)[-1], [])


if __name__ == '__main__':
    unittest.main()
