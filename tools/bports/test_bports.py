"""B 基板のポートのつなぎ（bports_logic.py）の試験。式を少し変えると、確かめが誤りを見つけるかも見る。"""
import math
import random
import sys
import unittest
from pathlib import Path
from unittest import mock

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


def _adpcm(pals, seed=9):
    return bl.check_adpcm(pals, random.Random(seed), runs=4, slots=2500)[1]


def _dac(pals, seed=10):
    return bl.check_dac(pals, random.Random(seed), runs=3, slots=2500)[1]


def _audio(pals, seed=11):
    return bl.check_audio(pals, random.Random(seed), runs=3, edges=12000)[1]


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

    def test_hlf(self):
        self.assertEqual(bl.check_hlf(self.pals), [])

    def test_adpcm(self):
        counts, errors = bl.check_adpcm(self.pals, random.Random(4), runs=4, slots=4000)
        self.assertEqual(errors, [])
        self.assertGreater(counts['acts'], 500)
        self.assertGreater(counts['under'], 30)
        self.assertGreater(counts['writes'], 1500)
        self.assertGreater(counts['reads'], 1000)
        self.assertGreater(counts['prst'], 10)
        self.assertGreater(counts['rst'], 3)
        self.assertGreater(counts['emu'], 500)

    def test_dac(self):
        counts, errors = bl.check_dac(self.pals, random.Random(5), runs=6, slots=3000)
        self.assertEqual(errors, [])
        self.assertGreater(counts['acts'], 2000)
        self.assertGreater(counts['under'], 200)
        self.assertGreater(counts['reads'], 1000)
        self.assertGreater(counts['prst'], 10)
        self.assertGreater(counts['rst'], 3)
        self.assertGreater(counts['emu'], 1000)

    def test_audio(self):
        counts, errors = bl.check_audio(self.pals, random.Random(6))
        self.assertEqual(errors, [])
        self.assertGreater(counts['beats'], 1000)
        self.assertGreater(counts['writes'], 100)

    def test_emulator_time_rules(self):
        # V̄C̄K̄ の立上りは (τ3(j−1), τ3(j)] で頭 j＋1、拍は (σ(h−1), σ(h)] で頭 h
        s, t3, sg = bl.SLOT, bl.TAU3, bl.SIGMA
        self.assertEqual(bl.emu_vck_head(5 * s + t3), 6)
        self.assertEqual(bl.emu_vck_head(5 * s + t3 + 0.1), 7)
        self.assertEqual(bl.emu_beat_head(5 * s + sg), 5)
        self.assertEqual(bl.emu_beat_head(5 * s + sg + 0.1), 6)
        # 8 MHz の拍：q2(s−1) と q0(s) は頭 s
        self.assertEqual(bl.emu_beat_head(4 * s + 2 * bl.P), 5)
        self.assertEqual(bl.emu_beat_head(5 * s), 5)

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

    def test_eqs_low_active(self):
        # CTRL の bit 4 の 74LS244 は反転しないので、EQS は H で有効（DR-173）
        pals = _mutated('/EQS := /WPHN*EQN', '/EQS := /WPHN*/EQN')
        self.assertNotEqual(_temporal(pals), [])

    def test_verilog_is_current(self):
        self.assertEqual(bl.stale(), [])

    # ---- ADPCM
    def test_half_at_33(self):
        pals = _mutated('/HALF = Q6 + Q5*Q4 + Q5*Q3 + Q5*Q2 + Q5*Q1 + Q5*Q0', '/HALF = Q6 + Q5*Q4 + Q5*Q3 + Q5*Q2 + Q5*Q1')
        self.assertNotEqual(bl.check_hlf(pals), [])

    def test_fd_during_reset(self):
        pals = _mutated('/FD := /PH1 + PH0 + /VS2 + VS3 + ARES', '/FD := /PH1 + PH0 + /VS2 + VS3')
        self.assertNotEqual(_adpcm(pals), [])

    def test_vs3_every_edge(self):
        pals = _mutated('/VS3 := PH1*/PH0*/VS2 + /PH1*/VS3 + PH0*/VS3', '/VS3 := /VS2')
        self.assertNotEqual(_adpcm(pals), [])

    def test_sec_not_toggled(self):
        pals = _mutated('/SEC := /RST5N + ARES + FD*SEC + /FD*/SEC', '/SEC := /RST5N + ARES + /FD*/SEC')
        self.assertNotEqual(_adpcm(pals), [])

    def test_underrun_never_cleared(self):
        pals = _mutated('/UNDA*ORQ + /ASTN*BD8', '/UNDA*ORQ')
        self.assertNotEqual(_adpcm(pals), [])

    def test_count_ignores_shift_out(self):
        pals = _mutated(' + PH1*PH0*/SI5N*/ORQ + SI5N*FD*/SEC*ORQ', ' + PH1*PH0*/SI5N*/ORQ')
        self.assertNotEqual(_adpcm(pals), [])

    def test_nibble_order(self):
        pals = _mutated('FD*/SEC*/REPL*LOWF*/D3 + FD*/SEC*/REPL*/LOWF*/D7 + FD*SEC*/O3',
                        'FD*/SEC*/REPL*LOWF*/D7 + FD*/SEC*/REPL*/LOWF*/D3 + FD*SEC*/O3')
        self.assertNotEqual(_adpcm(pals), [])

    def test_replace_despite_norep(self):
        pals = _mutated('/REPL = ORQ + NOREP', '/REPL = ORQ')
        self.assertNotEqual(_adpcm(pals), [])

    def test_reset_keeps_ares(self):
        pals = _mutated('/ARES := RSTN*/ACTN*/BD0 + RSTN*ACTN*/ARES', '/ARES := /ACTN*/BD0 + ACTN*/ARES')
        self.assertNotEqual(_adpcm(pals), [])

    def test_vck_rule_one_slot_early(self):
        with mock.patch.object(bl, 'emu_vck_head', lambda t: math.ceil((t - bl.TAU3) / bl.SLOT)):
            self.assertNotEqual(_adpcm(bl.load()), [])

    # ---- 本体 DAC
    def test_bs3_every_edge(self):
        pals = _mutated('/BS3 := /WPHN*/BS2 + WPHN*/BS3', '/BS3 := /BS2')
        self.assertNotEqual(_dac(pals), [])

    def test_load_in_direct(self):
        pals = _mutated('/LDDN := /WPHN*BS2*/BS3*/DIRECT*ORQD', '/LDDN := /WPHN*BS2*/BS3*ORQD')
        self.assertNotEqual(_dac(pals), [])

    def test_dac_underrun_w1c_wrong_bit(self):
        pals = _mutated('RESN*/UNDDN*/BD8', 'RESN*/UNDDN*/BD0')
        self.assertNotEqual(_dac(pals), [])

    def test_reset_keeps_direct(self):
        pals = _mutated('/DIRECT := /RSTN + /DCN*/BD0', '/DIRECT := /DCN*/BD0')
        self.assertNotEqual(_dac(pals), [])

    def test_orqd_only_at_q0(self):
        pals = _mutated('/ORQD := WPHN*/OR2 + /WPHN*/ORQD', '/ORQD := /WPHN*/OR2 + WPHN*/ORQD')
        self.assertNotEqual(_dac(pals), [])

    def test_dac_count_ignores_shift_out(self):
        pals = _mutated('\n+ /WPHN*SIDN*BS2*/BS3*/DIRECT*ORQD + /WPHN*SIDN*/BS2*BS3*/DIRECT*ORQD', '')
        self.assertNotEqual(_dac(pals), [])

    def test_beat_rule_one_slot_late(self):
        with mock.patch.object(bl, 'emu_beat_head', lambda t: math.ceil((t - bl.SIGMA) / bl.SLOT) + 1):
            self.assertNotEqual(_dac(bl.load()), [])

    # ---- 音声クロック
    def test_term_at_zero(self):
        pals = _mutated('/TERMN = /Q11*/Q10*/Q9*/Q8*/Q7*/Q6*/Q5*/Q4*/Q3*/Q2*/Q1*Q0',
                        '/TERMN = /Q11*/Q10*/Q9*/Q8*/Q7*/Q6*/Q5*/Q4*/Q3*/Q2*/Q1*/Q0')
        self.assertNotEqual(_audio(pals), [])

    def test_trigger_one_clock(self):
        pals = _mutated('/TRG3 := TERMN*/H1', '/TRG3 := TERMN')
        self.assertNotEqual(_audio(pals), [])

    def test_btg_with_doc(self):
        pals = _mutated('/BTG := /RESN + /BTG*TERMN + /BTG*DOC + BTG*/TERMN*/DOC', '/BTG := /RESN + /BTG*TERMN + BTG*/TERMN')
        self.assertNotEqual(_audio(pals), [])


if __name__ == '__main__':
    unittest.main()
