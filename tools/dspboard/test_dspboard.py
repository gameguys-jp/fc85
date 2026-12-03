"""DSP 子基板（dspboard_logic.py）の試験。式を少し変えると、確かめが誤りを見つけるかも見る。"""
import random
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import dspboard_logic as dl  # noqa: E402

TEXT = dl.PAL_FILE.read_text(encoding='utf-8')


def _mutated(old, new):
    assert TEXT.count(old) == 1, old
    return dl.load(TEXT.replace(old, new))


def _bus(pals, seed=7):
    return dl.check_bus(pals, random.Random(seed), runs=2, n=3000)[2]


def _sync(pals, seed=8):
    return dl.check_sync(pals, random.Random(seed), runs=1, cycles=1500)[1]


class TestDspboard(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.pals = dl.load()

    def test_dbc(self):
        self.assertEqual(dl.check_dbc(self.pals), [])

    def test_drd(self):
        self.assertEqual(dl.check_drd(self.pals), [])

    def test_dia(self):
        self.assertEqual(dl.check_dia(self.pals), [])

    def test_ports(self):
        self.assertEqual(dl.check_ports(self.pals), [])

    def test_dsy(self):
        self.assertEqual(dl.check_dsy(self.pals), [])

    def test_sc(self):
        self.assertEqual(dl.check_sc(self.pals, random.Random(1)), [])

    def test_bus(self):
        cycles, good, errors = dl.check_bus(self.pals, random.Random(2), runs=4, n=4000)
        self.assertEqual(errors, [])
        self.assertGreater(cycles, 1000)
        self.assertGreater(good, 600)

    def test_reset(self):
        self.assertEqual(dl.check_reset(self.pals, random.Random(3)), [])

    def test_sync(self):
        counts, errors = dl.check_sync(self.pals, random.Random(4), runs=2, cycles=2500)
        self.assertEqual(errors, [])
        self.assertGreater(counts['beats'], 500)
        self.assertGreater(counts['reads'], 500)

    def test_short_trigger(self):
        """TRIGGER 3 の High が CLKOUT の周期より短いと、回路は拍の一部を落とす（エミュレータとの差）。"""
        n, got = dl.tick_misses(self.pals, random.Random(5), cycles=2000)
        self.assertGreater(n, 100)
        self.assertGreater(got, 0)
        self.assertLess(got, n)

    def test_cross(self):
        worst, errors = dl.check_cross(self.pals, random.Random(6), runs=150)
        self.assertEqual(errors, [])
        self.assertLessEqual(worst['PRGBUS→PG↑'], 3 * dl.P + 40)

    def test_budget(self):
        self.assertEqual(dl.check_budget(), [])

    def test_verilog_is_current(self):
        self.assertEqual(dl.stale(), [])

    # ---- 式を変えると見つかるか

    def test_dbc_without_prgbus(self):
        pals = _mutated('/VSELN = /ASN*/Y2N*Z1*Z2*/A4 + /ASN*/PRGSN*PG', '/VSELN = /ASN*/Y2N*Z1*Z2*/A4 + /ASN*/PRGSN')
        self.assertNotEqual(dl.check_dbc(pals), [])

    def test_drd_swapped_bit(self):
        self.assertNotEqual(dl.check_drd(_mutated('A1*/OR3', 'A1*/IR4')), [])

    def test_dia_ram_selected_before_we(self):
        """TBLW で番地だけで RAM を選ぶと、WE↓ の前に RAM が出して DSP とぶつかる。"""
        pals = _mutated('/RCS2N = PRGN*/ZA*/WE + PRGN*/ZB*/WE', '/RCS2N = PRGN*/ZA + PRGN*/ZB')
        self.assertNotEqual(dl.check_dia(pals), [])

    def test_dia_ram_selected_through_a_host_write(self):
        """68000 の書込みの間ずっと RAM を選ぶと、ストローブの前に RAM が出して 74LS245 とぶつかる。"""
        self.assertNotEqual(dl.check_dia(_mutated('/PRGN*/PSEN*RW', '/PRGN*/PSEN')), [])

    def test_dia_buffer_ungated(self):
        self.assertNotEqual(dl.check_dia(_mutated('/BGN = /PSEN*/PRGN', '/BGN = /PSEN')), [])

    def test_dib_ports_during_reset(self):
        self.assertNotEqual(dl.check_ports(_mutated('/WSELN = ZA*ZB*RSN', '/WSELN = ZA*ZB')), [])

    def test_dsy_int_not_gated(self):
        pals = _mutated('/INTN := CMD*DEN + CMD*A2 + CMD*/A1 + CMD*/A0 + CMD*/RSN', '/INTN := CMD')
        self.assertNotEqual(dl.check_dsy(pals), [])

    def test_dsy_bio_ignores_pending_si(self):
        self.assertNotEqual(dl.check_dsy(_mutated('IR4*/PS1', 'IR4')), [])

    def test_tick_cleared_at_once(self):
        """IN 2 で読んだ縁ですぐ消す（読んだ値に消した後の値が出る）と、エミュレータの規則と合わない。"""
        pals = _mutated('/TICK := /RSN + /TICK*/TKS + /TICK*TKP + R2D*/TKS + R2D*TKP',
                        '/TICK := /RSN + /TICK*/TKS + /TICK*TKP + R2D*/TKS + R2D*TKP + /DEN*/A2*A1*/A0')
        self.assertNotEqual(_sync(pals), [])

    def test_tick_never_cleared(self):
        pals = _mutated('/TICK := /RSN + /TICK*/TKS + /TICK*TKP + R2D*/TKS + R2D*TKP',
                        '/TICK := /RSN + /TICK*/TKS + /TICK*TKP')
        self.assertNotEqual(_sync(pals), [])

    def test_dtack_held(self):
        self.assertNotEqual(_bus(_mutated('/WQ := WQ*PH1*PH0 + ', '/WQ := ')), [])

    def test_no_response_strobe(self):
        pals = _mutated(' + PH1*PH0*ASQ*/VSELN*/UDSN*/LDSN*/WQ*RW*PSEN*A2*A1', '')
        self.assertNotEqual(_bus(pals), [])

    def test_sc_wrong(self):
        self.assertNotEqual(dl.check_sc(_mutated('/SC2 := PSEN', '/SC2 := /PSEN'), random.Random(1)), [])

    def test_rs_too_short(self):
        pals = _mutated('/RSN := RS1 + /RSN*/PRGN + /RSN*/C2', '/RSN := RS1 + /RSN*/PRGN')
        self.assertNotEqual(dl.check_reset(pals, random.Random(3), runs=10), [])

    def test_prgbus_early(self):
        pals = _mutated('/PRGN := RS1*/RSN*C2*C1', '/PRGN := RS1*/RSN*C2')
        self.assertNotEqual(dl.check_reset(pals, random.Random(3), runs=10), [])

    def test_budget_slow_mux(self):
        with mock.patch.dict(dl.TIMES, {'LS157': 50.0}):
            self.assertNotEqual(dl.check_budget(), [])


if __name__ == '__main__':
    unittest.main()
