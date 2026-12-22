"""2 台を MIDI でつないで鳴らすサンプル SAMPLE 13 の試験：py -m unittest discover -s sdk/samples/duet

表（model.py）を式と比べ、DSP のプログラムを組んで、1 標本のサイクル数が音声クロックの 1 標本の時間に収まることを
リストから数える。68000 の GCC があれば 2 つの像を組み、見出しと大きさを確かめる。エミュレータの窓口（fc85-api）と
Boot ROM もあれば、エミュレータを 2 つ動かし、送る側の MIDI OUT を同じ時刻に受ける側の MIDI IN の線に置いて、
送ったノートと受ける側の声、音、取りこぼしがないことを確かめる。
"""

import math
import os
import queue
import re
import struct
import sys
import tempfile
import threading
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, "..", "..", ".."))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(ROOT, "sdk", "tools"))

import build  # noqa: E402
import m68kgcc  # noqa: E402
import model  # noqa: E402

TC = m68kgcc.find_toolchain()
DSP_HZ = 5e6                    # TMS32010 の命令サイクル（20 MHz ÷ 4）
CONSTS = {n: v for n, v, _ in build.protocol()}
VOICES = CONSTS["VOICES"]
BYTE_US = 320                   # 31.25 kbit/s の 1 byte
LINE_US = 342 * 4 / 21.47727    # 342 ドット、ドットは 21.47727 MHz ÷ 4
RASTERS, VBLANK_RASTER = 262, 43 + 192
SEND_RASTER = 100               # main.c と同じ
LISTING = re.compile(r"^([0-9A-F]{3})  [0-9A-F]{4}(?: [0-9A-F]{4})?\s+(\d)\s")
VOICE = struct.Struct(">8BH")   # main.c の struct voice
PAD_A = 0x10
BAR_FRAMES = 16 * 8


class TableTest(unittest.TestCase):
    def test_notes_are_in_tune(self):
        for n in range(33, 97):                 # A1（この曲の低音）から C7
            f = model.TAB_NOTE[n] * model.SR / 65536
            self.assertLess(abs(1200 * math.log2(f / model.note_hz(n))), 5, f"ノート {n}")

    def test_waves_and_mix_stay_in_range(self):
        for w in model.WAVES:
            self.assertEqual(len(w), 256)
            self.assertEqual(max(abs(x) for x in w), model.PEAK)
            self.assertLess(abs(sum(w)) / 256, 40, "直流がない")
        d = model.Dsp(VOICES)                   # 全部の声が同じ音で最大でも、8 bit からあふれない
        for v in range(VOICES):
            d.note(v, 57)
            d.vol(v, 127)
            d.wave(v, CONSTS["WAVE_BRIGHT"])
        out = [d.sample() for _ in range(2000)]
        self.assertTrue(0 <= min(out) < 10 and 245 < max(out) <= 255, (min(out), max(out)))


class DspProgramTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.rc = build.dsp_program(cls.tmp.name)
        with open(os.path.join(cls.tmp.name, "synth.lst"), encoding="utf-8") as f:
            cls.listing = f.read()

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def symbol(self, name):
        return int(re.search(rf"^  {name}\s+\$([0-9A-F]{{4}})", self.listing, re.M).group(1), 16)

    def cycles(self, lo, hi):
        lo, hi = self.symbol(lo), self.symbol(hi)
        hits = [LISTING.match(ln) for ln in self.listing.splitlines()]
        return sum(int(m.group(2)) for m in hits if m and lo <= int(m.group(1), 16) < hi)

    def test_one_sample_fits_the_audio_clock(self):
        self.assertEqual(self.rc, 0)
        loop = self.cycles("vloop", "vend")
        # 待つ所・声のループ・出す所と、いちばん長いコマンド（全部足した値で上から押さえる）
        total = self.cycles("idle", "vloop") + VOICES * loop + self.cycles("vend", "code_end")
        self.assertGreater(loop, 15)
        self.assertLess(total, DSP_HZ / model.SR, f"{total} サイクル")


@unittest.skipIf(TC is None, "68000 の GCC がない（sdk/docs/c.md §02）")
class CartridgeTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        devnull = open(os.devnull, "w", encoding="utf-8")
        old = sys.stdout
        sys.stdout = devnull
        try:
            rc = build.main(["-o", cls.tmp.name])
        finally:
            sys.stdout = old
            devnull.close()
        assert rc == 0
        cls.lead, cls.follow = (os.path.join(cls.tmp.name, n) for n, _ in build.IMAGES)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def test_headers(self):
        for path in (self.lead, self.follow):
            with open(path, "rb") as f:
                image = f.read()
            magic, version, _flags, entry, size = struct.unpack(">IHHII", image[:16])
            self.assertEqual((magic, version, size), (0x43415254, 1, len(image)))
            self.assertTrue(0x400000 <= entry < 0x500000 and entry % 2 == 0)
            self.assertEqual(image[16:32], b"SAMPLE 13       ")
            self.assertLessEqual(size, 8192, "FPGA の 2 台の版はブロック RAM に 8 KiB ずつ置く")

    def emulator(self):
        from fc85emu import Emulator, find_api
        if not find_api(ROOT):
            self.skipTest("fc85-api がない")
        if not os.path.isfile(os.path.join(ROOT, "firmware", "boot", "build", "boot.bin")):
            self.skipTest("Boot ROM がない")
        return Emulator(ROOT)

    def word(self, emu, label, n=2):
        return int(emu.call("peek", addr=label, len=n)["hex"], 16)

    def held(self, emu):
        """押さえている声の (チャンネル, ノート) の集まり。"""
        raw = bytes.fromhex(emu.call("peek", addr="v_voices", len=VOICE.size * VOICES)["hex"])
        vs = [VOICE.unpack_from(raw, i * VOICE.size) for i in range(VOICES)]
        return {(v[1], v[0]) for v in vs if v[3] in (1, 2)}

    def run_frame(self, emu, **kw):
        r = emu.call("run", frames=1, stop_on_bus_error=True, **kw)
        self.assertEqual(r["bus_errors"], 0)
        return r

    def both(self, lead, follow, frames, **kw):
        """2 つを 1 フレームずつ進め、送る側が送った byte を、線に出た時刻に受ける側の線に置く。送った byte の列と、
        フレームの中で送り始めた・送り終えた時刻の範囲、受ける側の音の山を返す。"""
        sent, span, peak = [], [], 0
        ahead = queue.Queue(8)

        def run_lead():                         # 送る側は受ける側を見ないので、先に進めて並べて走らせる
            try:
                for _ in range(frames):
                    self.run_frame(lead, **kw)
                    ahead.put(lead.call("midi")["out"])
            except BaseException as e:          # noqa: B036  受ける側の手で投げ直す
                ahead.put(e)

        threading.Thread(target=run_lead, daemon=True).start()
        for _ in range(frames):
            out = ahead.get()
            if isinstance(out, BaseException):
                raise out
            now = follow.call("midi")["now_us"]
            for b in out:
                follow.call("midi", **{"in": [b["byte"]], "delay_us": max(0, b["us"] - BYTE_US - now)})
            if out:
                span.append((out[0]["us"] - BYTE_US - now, out[-1]["us"] - now))
            sent += [b["byte"] for b in out]
            peak = max(peak, *self.run_frame(follow)["audio"]["peak"])
        return sent, span, peak

    def test_two_units_play_together(self):
        with self.emulator() as lead, self.emulator() as follow:
            lead.call("load", cart=self.lead, doc=False)
            follow.call("load", cart=self.follow, doc=False)
            sent, _, _ = self.both(lead, follow, 40)
            self.assertEqual(sent, [], "曲を始める前は送らない")
            for emu in (lead, follow):
                self.assertEqual((self.word(emu, "v_dsp"), self.word(emu, "v_errors")), (1, 0))

            with self.subTest("1 小節目：和音 Dm と旋律 D5 が相手で鳴る"):
                sent = []
                while len(sent) < 12:
                    more, span, _ = self.both(lead, follow, 1)
                    sent += more
                self.assertEqual(sent, [0x90, 57, 72, 0x90, 62, 72, 0x90, 65, 72, 0x91, 74, 112])
                self.both(lead, follow, 2)
                self.assertEqual(self.held(follow), {(0, 57), (0, 62), (0, 65), (1, 74)})
                self.assertEqual(self.held(lead), {(2, 38), (3, 69)}, "自分は低音と分散和音")

            with self.subTest("4 小節を過ぎるまで：送った数だけ受け、送った音だけが鳴る"):
                f0 = [self.word(e, "v_frame", 4) for e in (lead, follow)]
                sent, span, peak = self.both(lead, follow, 4 * BAR_FRAMES)
                self.assertEqual([self.word(e, "v_frame", 4) - f for e, f in zip((lead, follow), f0)],
                                 [4 * BAR_FRAMES] * 2, "1 フレームに 1 回まわる")
                self.assertGreater(peak, 3000)
                self.assertEqual(self.held(follow), {(0, 57), (0, 62), (0, 65), (1, 74)}, "頭に戻った")
                self.assertEqual(self.word(follow, "v_msgs"), self.word(lead, "v_msgs"))
                self.assertEqual(self.word(follow, "bios_midi_lost"), 0)
                # 受ける側が次の VBlank を待つ間に、全部が届く（フレームの頭はラスタ 0）
                self.assertLess(self.word(follow, "v_work"), SEND_RASTER + RASTERS - VBLANK_RASTER - 5)
                self.assertGreater(min(a for a, _ in span), SEND_RASTER * LINE_US - 5)
                self.assertLess(max(b for _, b in span), (VBLANK_RASTER - 5) * LINE_US)

            with self.subTest("A で止めると、2 台とも黙る"):
                self.both(lead, follow, 1, input=[[0, PAD_A]])
                self.both(lead, follow, 60, input=[[0, 0]])
                self.assertEqual((self.held(lead), self.held(follow)), (set(), set()))
                raw = [emu.call("peek", addr="v_voices", len=VOICE.size * VOICES)["hex"] for emu in (lead, follow)]
                self.assertTrue(all(VOICE.unpack_from(bytes.fromhex(r), i * VOICE.size)[5] == 0
                                    for r in raw for i in range(VOICES)), "音量は 0")

            for emu in (lead, follow):
                self.assertEqual(self.word(emu, "v_errors"), 0)
                self.assertEqual(emu.call("peek", addr="bios_exc_vector", len=2)["hex"], "0000")

    def test_says_so_with_the_doc_board(self):
        with self.emulator() as emu:
            emu.call("load", cart=self.follow, doc=True)
            r = emu.call("run", frames=40, stop_on_bus_error=True)
            self.assertEqual(r["bus_errors"], 0)
            self.assertEqual(self.word(emu, "v_doc"), 1)


if __name__ == "__main__":
    unittest.main()
