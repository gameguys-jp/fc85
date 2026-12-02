"""B 基板のポートのつなぎ（bports_logic.py）の試験。式を少し変えると、確かめが誤りを見つけるかも見る。"""
import random
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import bports_logic as bl  # noqa: E402

TEXT = bl.PAL_FILE.read_text(encoding='utf-8')


def _mutated(old, new):
    assert TEXT.count(old) == 1, old
    return bl.load(TEXT.replace(old, new))


def _bus(pals, seed=7):
    return bl.check_bus(pals, random.Random(seed), runs=3, n=3000)[2]


def _temporal(pals, seed=8):
    return bl.check_temporal(pals, random.Random(seed), runs=1, slots=4000)[1]


class TestBports(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.pals = bl.load()

    def test_bdc(self):
        self.assertEqual(bl.check_bdc(self.pals), [])

    def test_rmx(self):
        self.assertEqual(bl.check_rmx(self.pals), [])

    def test_wc(self):
        self.assertEqual(bl.check_wc(self.pals, random.Random(1)), [])

    def test_bus(self):
        cycles, good, errors = bl.check_bus(self.pals, random.Random(2), runs=6, n=4000)
        self.assertEqual(errors, [])
        self.assertGreater(cycles, 1500)
        self.assertGreater(good, 1000)

    def test_temporal(self):
        counts, errors = bl.check_temporal(self.pals, random.Random(3), runs=2, slots=5000)
        self.assertEqual(errors, [])
        self.assertGreater(counts['reads'], 800)
        self.assertGreater(counts['ops'], 800)
        self.assertGreater(counts['ovr'], 100)
        self.assertGreater(counts['und'], 100)
        self.assertGreater(counts['vclr'], 10)
        self.assertGreater(counts['prst'], 10)
        self.assertGreater(counts['rst'], 3)

    def test_budget(self):
        self.assertEqual(bl.check_budget(), [])

    def test_main(self):
        self.assertEqual(bl.main(['--seed', '5']), 0)


class TestMutations(unittest.TestCase):
    """式の変異：確かめが誤りを出すこと。"""

    # ---- 解読と読出し
    def test_bdc_without_as(self):
        pals = _mutated('/VSELN = /ASN*/Y3N*Z1*Z2*/A4*/A2 +', '/VSELN = /Y3N*Z1*Z2*/A4*/A2 +')
        self.assertNotEqual(bl.check_bdc(pals), [])

    def test_bdc_dac_with_doc(self):
        pals = _mutated('/RDDN = /ASN*/Y3N*Z1*Z2*RW*A4*A2*/A1*/DOC', '/RDDN = /ASN*/Y3N*Z1*Z2*RW*A4*A2*/A1')
        self.assertNotEqual(bl.check_bdc(pals), [])

    def test_bdc_ctrl_read(self):
        pals = _mutated('/RTCN = /ASN*/Y4N*Z1*Z2*/A4*RW*A2*/A1', '/RTCN = /ASN*/Y4N*Z1*Z2*/A4*A2*/A1')
        self.assertNotEqual(bl.check_bdc(pals), [])

    def test_rmx_half(self):
        pals = _mutated('RTCN*/A1 + RTCN*/HALF', 'RTCN*/A1 + RTCN*HALF')
        self.assertNotEqual(bl.check_rmx(pals), [])

    def test_wc_code(self):
        pals = _mutated('/WC1 := /Y3N*/A2', '/WC1 := /Y3N*/A1')
        self.assertNotEqual(bl.check_wc(pals, random.Random(1)), [])

    # ---- 窓の答え
    def test_wq_never_released(self):
        pals = _mutated('/WQ := WQ*PH1*PH0 + ', '/WQ := ')
        self.assertNotEqual(_bus(pals), [])

    def test_wq_without_asq(self):
        pals = _mutated(' + /WQ*/ASQ + ', ' + ')
        self.assertNotEqual(_bus(pals), [])

    def test_wq_without_uds(self):
        pals = _mutated(' + /WQ*UDSN + ', ' + ')
        self.assertNotEqual(_bus(pals), [])

    def test_strobe_on_dist(self):
        old = ('/WPN := PH1*PH0*ASQ*/VSELN*/UDSN*/LDSN*/RW*/WQ*/Y3N + PH1*PH0*ASQ*/VSELN*/UDSN*/LDSN*/RW*/WQ*/A2\n'
               '+ PH1*PH0*ASQ*/VSELN*/UDSN*/LDSN*/RW*/WQ*/A1')
        pals = _mutated(old, '/WPN := PH1*PH0*ASQ*/VSELN*/UDSN*/LDSN*/RW*/WQ')
        self.assertNotEqual(_bus(pals), [])

    def test_strobe_twice(self):
        pals = _mutated('/WPN := PH1*PH0*ASQ*/VSELN*/UDSN*/LDSN*/RW*/WQ*/Y3N',
                        '/WPN := PH1*PH0*ASQ*/VSELN*/UDSN*/LDSN*/RW*/Y3N')
        self.assertNotEqual(_bus(pals), [])

    # ---- Temporal RAM
    def test_check_not_cancelled_by_clear(self):
        # ポインタの消去（SYNC の VBlank で W と R の両方）で、W の側の判定を取り消さない
        pals = _mutated('/CWN := IW*CLRWN*CLRRN*TCN + IW*CLRWN*CLRRN*/BD0', '/CWN := IW*TCN + IW*/BD0')
        self.assertNotEqual(_temporal(pals), [])

    def test_overrun_without_write(self):
        pals = _mutated('RESN*/WPHN*/CWN*/EQN', 'RESN*/WPHN*/EQN')
        self.assertNotEqual(_temporal(pals), [])

    def test_w1c_wrong_bit(self):
        pals = _mutated('RESN*/OVRN*/BD0*/BD8', 'RESN*/OVRN*/BD0*/BD9')
        self.assertNotEqual(_temporal(pals), [])

    def test_cpu_clear_not_held(self):
        pals = _mutated('/PCLRN := /TCN*BD0 + WPHN*/PCLRN', '/PCLRN := /TCN*BD0')
        self.assertNotEqual(_temporal(pals), [])

    def test_port_reset_not_remembered(self):
        pals = _mutated('/CPWN := WPHN*/RST6N + WPHN*/CPWN', '/CPWN := WPHN*/CPWN')
        self.assertNotEqual(_temporal(pals), [])

    def test_vblank_edge_not_detected(self):
        pals = _mutated('/VB2N := /WPHN*VB1 + WPHN*/VB2N', '/VB2N := VB1')
        self.assertNotEqual(_temporal(pals), [])

    def test_sync_does_not_clear_r(self):
        pals = _mutated(' + /WPHN*/PCLRN + /WPHN*VB1*VB2N*SYNC + /WPHN*VB1*VB2N*RSYNC',
                        ' + /WPHN*/PCLRN + /WPHN*VB1*VB2N*RSYNC')
        self.assertNotEqual(_temporal(pals), [])

    def test_hold_wrong_bit(self):
        pals = _mutated('/HOLD := /RSTN + /TCN*/BD3', '/HOLD := /RSTN + /TCN*/BD2')
        self.assertNotEqual(_temporal(pals), [])

    def test_reset_keeps_sync(self):
        pals = _mutated('/SYNC := /RSTN + /TCN*/BD1', '/SYNC := /TCN*/BD1')
        self.assertNotEqual(_temporal(pals), [])

    def test_increment_at_q0(self):
        pals = _mutated('/IW := WPHN + T6WN', '/IW := T6WN')
        self.assertNotEqual(_temporal(pals), [])


if __name__ == '__main__':
    unittest.main()
