"""DSP が DOC の波形を作り続けるサンプル SAMPLE 11 の試験：py -m unittest discover -s sdk/samples/dspwave

表（model.py）と FC・音声クロックの表（main.c）を式と比べ、モデルで FILTER の状態があふれないことを確かめる。
DSP のプログラムを組み、1 標本のサイクル数が、いちばん速い音声クロックの 1 標本の時間に収まることをリストから
数える。68000 の GCC があれば組み、見出しを確かめる。エミュレータの窓口（fc85-api）と Boot ROM もあれば動かし、
DOC の頁（波形 RAM $1000〜）がモデルとビットまで同じこと、オシレータ、音、画面の波形、ボタン、DOC がないときの
本体 DAC への道を確かめる。
"""

import math
import os
import random
import re
import struct
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, "..", "..", ".."))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(ROOT, "sdk", "tools"))
sys.path.insert(0, os.path.join(ROOT, "sdk", "c"))

import build  # noqa: E402
import m68kgcc  # noqa: E402
import model  # noqa: E402
from test_devices import png_rows  # noqa: E402

TC = m68kgcc.find_toolchain()
SR = 1e6 / 18                  # DOC 8 MHz、走査 16（bios-abi.md §06）
DSP_HZ = 5e6                   # TMS32010 の命令サイクル（20 MHz ÷ 4）
AUDIO_HZ = 8e6                 # 音声クロック＝8 MHz ÷ N
AUDIO_N_DOC = 512
PAGE_LIVE, PAGE_SAW = 0x10, 0x11
SCOPE_BOTTOM = 181
CYAN = (68, 204, 238)          # 既定のパレットの色 7
PAD_UP, PAD_A, PAD_B, PAD_C = 0x01, 0x10, 0x20, 0x40
LISTING = re.compile(r"^([0-9A-F]{3})  [0-9A-F]{4}(?: [0-9A-F]{4})?\s+(\d)\s")


def c_table(name):
    with open(os.path.join(HERE, "main.c"), encoding="utf-8") as f:
        src = f.read()
    body = re.search(name + r"\[\d+\] = \{([^}]*)\}", src).group(1)
    return [int(x) for x in re.findall(r"\d+", body)]


def note_hz(n):
    return 440 * 2 ** ((n - 69) / 12)


def fc_of_note(n):
    """main.c の fc_of_note と同じ計算。"""
    o, s = divmod(n, 12)
    sh = 9 - o
    b = c_table("s_fc_top")[s]
    return (b + (1 << (sh - 1))) >> sh if sh else b


def window(seq, page):
    """page[i]＝seq[n]（n ≡ i mod 256）が、続いた 256 個の n で成り立つ窓の終わりの列。"""
    hits = []
    for k in range(255, len(seq)):
        if all(seq[n] == page[n & 255] for n in range(k - 255, k + 1)):
            hits.append(k)
    return hits


class TableTest(unittest.TestCase):
    def test_fc_table_follows_the_doc_formula(self):
        # T＝R＝0（256 byte のテーブル）で f＝SR×FC÷2^17（台帳 ES5503.md §4.3）
        want = [round(note_hz(n) * 2 ** 17 / SR) for n in range(108, 120)]
        self.assertEqual(c_table("s_fc_top"), want)
        for n in range(36, 108):                # 低音の C2 から
            cents = 1200 * math.log2(SR * fc_of_note(n) / 2 ** 17 / note_hz(n))
            self.assertLess(abs(cents), 6, f"ノート {n}")
        self.assertEqual(fc_of_note(69), 1038)

    def test_audio_clock_table(self):
        # DOC がないとき：1 周期 256 標本なので f＝8 MHz ÷ N ÷ 256
        self.assertEqual(c_table("s_audio_n"), [round(AUDIO_HZ / 256 / note_hz(n)) for n in range(24, 46)])

    def test_sweep_tables(self):
        f, pw, g = model.TAB_F, model.TAB_PW, model.TAB_GAIN
        for t in (f, pw, g):
            self.assertEqual(len(t), 256)
            self.assertEqual(t, sorted(t), "p とともに増える")
        self.assertTrue(0 < f[0] and f[-1] < 32768)
        self.assertEqual((pw[0], pw[-1]), (model.PW_MIN, model.PW_MAX))
        self.assertEqual((g[0], g[-1]), (4096, round(model.GAIN_MAX * 4096)))
        # 遮断は p＝0 で基音、255 で 40 倍音（F＝2 sin(π h / 256)）
        self.assertAlmostEqual(math.asin(f[0] / 65536) * 256 / math.pi, model.H_MIN, delta=0.01)
        self.assertAlmostEqual(math.asin(f[-1] / 65536) * 256 / math.pi, model.H_MAX, delta=0.05)


class ModelTest(unittest.TestCase):
    def test_filter_state_stays_in_16_bits(self):
        # FILTER の状態（L・B・H）の計算は飽和しない。止めた p でも、ばらばらに変えた p でも
        for p in range(0, 256, 15):
            d = model.Dsp()
            model.table(model.MODE_FILTER, p, 25, d)
            self.assertEqual(d.state_saturated, 0, f"p＝{p}")
            self.assertLess(d.peak_state, 32000)
        rnd = random.Random(11)
        d = model.Dsp()
        for _ in range(300):
            d.set_param(rnd.randrange(256))
            for _ in range(rnd.randrange(1, 300)):
                d.sample()
        self.assertEqual(d.state_saturated, 0)

    def test_outputs_never_stop_the_doc(self):
        for mode in range(model.MODE_COUNT):
            for p in (0, 1, 127, 254, 255):
                t = model.table(mode, p, 3)
                self.assertTrue(all(1 <= u <= 255 for u in t), (mode, p))
                self.assertGreater(max(t) - min(t), 60, "音になる振れ幅")

    def test_pwm_and_fold(self):
        self.assertEqual(model.table(model.MODE_PWM, 0, 1)[:5], [224, 224, 224, 224, 32])
        t = model.table(model.MODE_PWM, 255, 1)
        self.assertEqual(t.count(224), model.PW_MAX)
        # 利得 1 の FOLD は三角波（7/8 の振れ幅）。利得を上げると折り返して山が増える
        t0, t1 = model.table(model.MODE_FOLD, 0, 1), model.table(model.MODE_FOLD, 255, 1)
        self.assertEqual((t0[0], min(t0), max(t0)), (239, 16, 239))

        def turns(t):
            return sum(1 for i in range(1, 255) if (t[i] - t[i - 1]) * (t[i + 1] - t[i]) < 0)
        self.assertLessEqual(turns(t0), 2)
        self.assertGreaterEqual(turns(t1), 10)


class DspProgramTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.rc = build.dsp_program(cls.tmp.name)
        with open(os.path.join(cls.tmp.name, "wave.lst"), encoding="utf-8") as f:
            cls.listing = f.read()

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def symbol(self, name):
        return int(re.search(rf"^  {name}\s+\$([0-9A-F]{{4}})", self.listing, re.M).group(1), 16)

    def test_assembles(self):
        self.assertEqual(self.rc, 0)
        self.assertLessEqual(self.symbol("code_end"), 0x400, "表と重ならない")

    def test_one_sample_fits_the_fastest_audio_clock(self):
        # idle から params の前まで（待つ所・3 つの作り方・出す所）を全部足しても、DOC がないときのいちばん高い
        # 音（N＝284、1 標本 177 サイクル）に収まる。DOC があれば N＝512（320 サイクル）
        lo, hi = self.symbol("idle"), self.symbol("params")
        total = 0
        for line in self.listing.splitlines():
            m = LISTING.match(line)
            if m and lo <= int(m.group(1), 16) < hi:
                total += int(m.group(2))
        budget = DSP_HZ * min(c_table("s_audio_n")) / AUDIO_HZ
        self.assertGreater(total, 40)
        self.assertLess(total, budget, f"{total} サイクル")
        self.assertLess(budget, DSP_HZ * AUDIO_N_DOC / AUDIO_HZ)

    def test_protocol_header(self):
        with open(os.path.join(self.tmp.name, "protocol.h"), encoding="utf-8") as f:
            h = f.read()
        for name, v, _ in build.protocol():
            self.assertRegex(h, rf"#define {name}\s+(0x{v:04X}U|{v}U)")
        with open(os.path.join(self.tmp.name, "wave_dsp.h"), encoding="utf-8") as f:
            self.assertTrue("static const uint16_t wave_dsp[" in f.read())


@unittest.skipIf(TC is None, "68000 の GCC がない（sdk/docs/c.md §02）")
class CartridgeTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.bin = os.path.join(cls.tmp.name, "dspwave.bin")
        devnull = open(os.devnull, "w", encoding="utf-8")
        old = sys.stdout
        sys.stdout = devnull
        try:
            rc = build.main(["-o", cls.bin])
        finally:
            sys.stdout = old
            devnull.close()
        assert rc == 0
        with open(cls.bin, "rb") as f:
            cls.image = f.read()

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def test_header(self):
        magic, version, _flags, entry, size = struct.unpack(">IHHII", self.image[:16])
        self.assertEqual(magic, 0x43415254)
        self.assertEqual(version, 1)
        self.assertTrue(0x400000 <= entry < 0x500000 and entry % 2 == 0)
        self.assertEqual(size, len(self.image))
        self.assertEqual(self.image[16:32], b"SAMPLE 11       ")

    def emulator(self):
        from fc85emu import Emulator, find_api
        if not find_api(ROOT):
            self.skipTest("fc85-api がない")
        if not os.path.isfile(os.path.join(ROOT, "firmware", "boot", "build", "boot.bin")):
            self.skipTest("Boot ROM がない")
        return Emulator(ROOT)

    def run_frames(self, emu, frames, **kw):
        r = emu.call("run", frames=frames, stop_on_bus_error=True, **kw)
        self.assertEqual(r["bus_errors"], 0)
        return r

    def press(self, emu, button, frames=3):
        return self.run_frames(emu, frames, input=[[0, button], [1, 0]])

    def word(self, emu, label, n=2):
        return int(emu.call("peek", addr=label, len=n)["hex"], 16)

    def page(self, emu):
        return list(bytes.fromhex(emu.call("peek", space="wave", addr=PAGE_LIVE << 8, len=256)["hex"]))

    def check_scope(self, emu):
        """列ごとに、v_wave の値の点 (x, 181 − u÷2) が描いてある。1 フレームに描き替えるのは 64 列の帯 1 つで、
        ACRTC がその線を引き終える前に止めることがあるので、点のない列は 1 つの帯（と両隣の列）の中だけ。"""
        rows = png_rows(emu.screenshot())
        wave = list(bytes.fromhex(emu.call("peek", addr="v_wave", len=256)["hex"]))
        missing = [x for x in range(256) if rows[SCOPE_BOTTOM - (wave[x] >> 1)][x] != CYAN]
        if missing:
            self.assertLessEqual(missing[-1] - missing[0], 65, f"点のない列 {missing}")
        return wave

    def test_live_wavetable_on_the_doc(self):
        with self.emulator() as emu:
            emu.call("load", cart=self.bin)
            self.run_frames(emu, 45)
            self.assertEqual(self.word(emu, "v_magic"), 0x3211, "DSP のプログラムが動いている")
            self.assertEqual(self.word(emu, "v_doc"), 1)

            with self.subTest("起動の 1 秒：FILTER・p＝0 の音を、モデルとビットまで同じに頁へ"):
                self.assertEqual(self.word(emu, "v_param"), 0)
                d = model.Dsp()
                seq = [d.sample()[0] for _ in range(45 * 270)]
                self.assertTrue(window(seq, self.page(emu)), "頁が、モデルの続いた 256 標本と同じ")

            with self.subTest("掃引：p が動き、6 つのオシレータが頁 $10 を鳴らす"):
                r = self.run_frames(emu, 120)
                self.assertGreater(min(r["audio"]["peak"]), 300)
                self.assertNotEqual(self.word(emu, "v_param"), 0)
                osc = emu.call("doc")["oscillators"]
                self.assertEqual([o["on"] for o in osc[:7]], [True] * 6 + [False])
                self.assertEqual({o["wave_ptr"] for o in osc[:6]}, {PAGE_LIVE})
                self.assertEqual({o["wave_size"] for o in osc[:6]}, {0})
                self.assertEqual([o["control"] >> 4 for o in osc[:6]], [0, 1, 0, 1, 0, 1])
                self.assertEqual(osc[1]["freq"], osc[0]["freq"] + 1)
                self.check_scope(emu)

            with self.subTest("B で止め、A で PWM・FOLD：頁はモデルの表と同じ"):
                self.press(emu, PAD_B)
                self.assertEqual(self.word(emu, "v_sweep"), 0)
                p = self.word(emu, "v_param")
                for mode in (model.MODE_PWM, model.MODE_FOLD):
                    self.press(emu, PAD_A, 10)
                    self.assertEqual(self.word(emu, "v_mode"), mode)
                    self.assertEqual(self.page(emu), model.table(mode, p, 1))
                    self.assertEqual(self.check_scope(emu), self.page(emu))

            with self.subTest("FILTER に戻すと、止めた p の定常の波形に（丸めの揺れは 2 まで）"):
                self.press(emu, PAD_A, 60)
                self.assertEqual(self.word(emu, "v_mode"), model.MODE_FILTER)
                want = model.table(model.MODE_FILTER, p, 80)
                self.assertLessEqual(max(abs(a - b) for a, b in zip(self.page(emu), want)), 2)

            with self.subTest("C で のこぎり波の頁 $11 と比べる。上で掃引を速く"):
                self.press(emu, PAD_C)
                self.assertEqual({o["wave_ptr"] for o in emu.call("doc")["oscillators"][:6]}, {PAGE_SAW})
                self.press(emu, PAD_C)
                self.assertEqual({o["wave_ptr"] for o in emu.call("doc")["oscillators"][:6]}, {PAGE_LIVE})
                self.press(emu, PAD_UP)
                self.assertEqual(self.word(emu, "v_speed"), 3)

            with self.subTest("取りこぼしなし"):
                f0 = self.word(emu, "v_frame", 4)
                self.run_frames(emu, 60)
                self.assertEqual(self.word(emu, "v_frame", 4) - f0, 60, "1 フレームに 1 回まわる")
                self.assertEqual(self.word(emu, "v_errors"), 0)
                self.assertGreater(self.word(emu, "v_count", 4), 50000, "DSP が作った標本の数")
                self.assertEqual(emu.call("peek", addr="bios_exc_vector", len=2)["hex"], "0000")

    def test_main_dac_without_the_doc(self):
        with self.emulator() as emu:
            emu.call("load", cart=self.bin, doc=False)
            r = self.run_frames(emu, 100)
            self.assertEqual(self.word(emu, "v_doc"), 0)
            self.assertEqual(self.word(emu, "v_magic"), 0x3211)
            r = self.run_frames(emu, 60)
            self.assertGreater(min(r["audio"]["peak"]), 3000)
            self.assertIn(self.word(emu, "v_audio_n"), c_table("s_audio_n"), "音程は音声クロックで")
            for ch in (0, 1):                                  # 輪から DAC へ、DSP から輪へ。止まっていない
                st = emu.call("bus_read", addr=0x25001E + 0x40 * ch, size="word")["value"]
                self.assertEqual(st & 0x0015, 0x0001, f"ch{ch} の STATUS {st:04X}")
            ring = list(bytes.fromhex(emu.call("peek", addr=0x124200, len=512)["hex"]))
            self.assertEqual(ring[0::2], ring[1::2], "L と R に同じ値")
            self.assertGreater(max(ring) - min(ring), 60)
            wave = self.check_scope(emu)
            self.assertGreater(max(wave) - min(wave), 60)
            self.assertEqual(self.word(emu, "v_errors"), 0)


if __name__ == "__main__":
    unittest.main()
