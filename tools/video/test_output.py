"""output_logic.py の確かめを unittest で回す（py -m unittest discover -s tools/video）。"""
import random
import unittest

import output_logic as ol
import video_logic as vl


class OutputPal(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.pals = vl.load()

    def test_pixels_match_the_reference(self):
        n, c, shown, errors = ol.check_pixels(self.pals, random.Random(2), 8)
        self.assertEqual(errors, [])
        self.assertGreater(shown, 4000)

    def test_sync_and_vertical_blank(self):
        n, errors = ol.check_sync(self.pals, random.Random(3), 6)
        self.assertEqual(errors, [])

    def test_palette_matches_the_reference(self):
        writes, copies, wait, errors = ol.check_palette(self.pals, random.Random(4), 4, 16000)
        self.assertEqual(errors, [])
        self.assertGreater(writes, 1000)
        self.assertGreater(copies, 150)
        self.assertLessEqual(wait, ol.W_PALETTE)

    def test_back_to_back_writes_do_not_hold_off_the_copy(self):
        # パレットの書込みだけを続け、AS の戻りをいつも遅らせる
        for seed in range(4):
            w, c, m, errors = ol.run_palette(self.pals, random.Random(seed), 12000, kinds=(('pw', 1),), late=True)
            self.assertEqual(errors, [])
            self.assertGreater(c, 30)

    def test_combinational_logic(self):
        self.assertEqual(ol.check_vdc(self.pals), [])
        self.assertEqual(ol.check_vrd(self.pals), [])
        self.assertEqual(ol.check_fad(self.pals), [])

    def test_vpr_follows_write_irq(self):
        n, errors = ol.check_vpr(self.pals, random.Random(5), 3)
        self.assertEqual(errors, [])
        self.assertGreater(n, 1000)

    def test_vpr_has_no_hazard_at_the_end_of_a_write(self):
        self.assertEqual(ol.check_vpr_hazard(self.pals), [])

    def test_timing_budget(self):
        self.assertEqual(ol.check_budget(), [])

    # ---- 式を壊すと捕まるか

    def _mutated(self, old, new):
        text = vl.PAL_FILE.read_text(encoding='utf-8')
        self.assertEqual(text.count(old), 1, old)
        return {p.name: p for p in vl.palasm.parse(text.replace(old, new))}

    def test_checks_catch_a_wrong_skew(self):
        # HSD＝0 を 1 縁早く読み込む
        pals = self._mutated('/HSD1*/HSD0*/W3N', '/HSD1*/HSD0*/W2N')
        self.assertNotEqual(ol.check_pixels(pals, random.Random(6), 4)[-1], [])

    def test_checks_catch_early_blanking(self):
        pals = self._mutated('/B3N := B2', '/B3N := /B1N')
        self.assertNotEqual(ol.check_pixels(pals, random.Random(7), 4)[-1], [])

    def test_checks_catch_a_wrong_blink(self):
        pals = self._mutated('/FA3 = /FSN*/BA3 + FSN*BLINK1 + ', '/FA3 = /FSN*/BA3 + ')
        self.assertNotEqual(ol.check_fad(pals), [])

    def test_checks_catch_vblank_from_the_same_raster(self):
        pals = self._mutated('/VB := HSQ*/HSYNC*/DLN + HSYNC*/VB + /HSQ*/VB', '/VB := /DLN')
        self.assertNotEqual(ol.check_sync(pals, random.Random(8), 3)[-1], [])

    def test_checks_catch_burst_flag_in_vsync(self):
        pals = self._mutated('/BFPN := HSYNC*VSYNC*/K3*K0', '/BFPN := HSYNC*/K3*K0')
        self.assertNotEqual(ol.check_sync(pals, random.Random(9), 3)[-1], [])

    def test_checks_catch_grants_while_armed(self):
        # ARM の間も q2 で書込みを受けると、写しの始まりが割り込んだ書込みの分だけ遅れる
        pals = self._mutated('/WBN := /CLK8*/ASN*/PSELN*/RW*/CP*WBN*FSN*DKN*ARMN + /WBN*CLK8',
                             '/WBN := /CLK8*/ASN*/PSELN*/RW*/CP*WBN*FSN*DKN*ARMN + '
                             '/CLK8*/ASN*/PSELN*/RW*/CP*WBN*FSN*DKN*/F0 + /WBN*CLK8')
        self.assertNotEqual(ol.check_palette(pals, random.Random(12), 2, 8000, use_ref=False)[-1], [])

    def test_checks_catch_dtack_on_an_even_edge(self):
        # DK を受けた縁で立てると、68000 が DTACK を見る縁が部品の速さで変わる
        pals = self._mutated('/DKN := /WBN*/DIRECT + ',
                             '/DKN := /CLK8*/ASN*/PSELN*/RW*/CP*WBN*FSN*DKN*ARMN*/DIRECT + ')
        self.assertNotEqual(ol.check_palette(pals, random.Random(10), 2, 8000)[-1], [])

    def test_checks_catch_a_second_front_write(self):
        pals = self._mutated('/FSN*/CP*WBN*WFN*DKN*/TK', '/FSN*/CP*WBN*WFN*DKN')
        self.assertNotEqual(ol.check_palette(pals, random.Random(11), 2, 8000)[-1], [])

    def test_checks_catch_a_hazard_in_vpr(self):
        pals = self._mutated(' + A1*/D0*/EN0', '')
        self.assertNotEqual(ol.check_vpr_hazard(pals), [])

    def test_checks_catch_psel_through_rw(self):
        pals = self._mutated('/PSELN = /VWINN*Z2*/A6*/A5', '/PSELN = /VWINN*Z2*/A6*/A5*/RW')
        self.assertNotEqual(ol.check_vdc(pals), [])


if __name__ == '__main__':
    unittest.main()
