# SPDX-License-Identifier: CERN-OHL-P-2.0
"""FPGA の組み方の試験：外部のコードの直しが当たること、自作の部品の試験台（Icarus があれば）。

  py -m unittest discover -s hardware/fpga
"""
import os
import shutil
import subprocess
import tempfile
import unittest

import build


def iverilog():
    """Icarus の (iverilog, vvp) の道。なければ None。"""
    try:
        return build.tool("iverilog"), build.tool("vvp")
    except build.BuildError:
        return None


class Patches(unittest.TestCase):
    def test_every_patch_applies_once(self):
        files = sorted({p[0] for p in build.PATCHES})
        with tempfile.TemporaryDirectory() as d:
            build.stage(files, d)
            for rel in files:
                with open(os.path.join(d, os.path.basename(rel)), encoding="utf-8") as f:
                    text = f.read()
                for file, old, new in build.PATCHES:
                    if file == rel:
                        self.assertNotIn(old, text)
                        self.assertIn(new, text)

    def test_designs_name_existing_files(self):
        for name, d in build.DESIGNS.items():
            for rel in d["sources"] + d.get("data", []):
                self.assertTrue(os.path.isfile(os.path.join(build.ROOT, rel)), f"{name}: {rel}")


class Roms(unittest.TestCase):
    def test_boot_rom_is_cut_to_used_power_of_two(self):
        with tempfile.TemporaryDirectory() as d:
            img = bytes(range(256)) * 33 + b"\xff" * (65536 - 256 * 33)   # 8448 バイト（4224 語）
            src = os.path.join(d, "boot.bin")
            with open(src, "wb") as f:
                f.write(img)
            rom = dict(build.ROM_BOOT, src=src)
            self.assertEqual(build.make_rom(rom, d), ("ROM_AW", 13))
            with open(os.path.join(d, rom["hex"]), encoding="ascii") as f:
                lines = f.read().split()
            self.assertEqual(len(lines), 8192)
            self.assertEqual(lines[:2], ["0001", "0203"])
            self.assertEqual(lines[-1], "ffff")

    def test_char_rom_keeps_every_byte(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "char.bin")
            with open(src, "wb") as f:
                f.write(bytes([0x5A]) * 32768)
            rom = dict(build.ROM_CHAR, src=src)
            self.assertIsNone(build.make_rom(rom, d))
            with open(os.path.join(d, rom["hex"]), encoding="ascii") as f:
                self.assertEqual(f.read().split(), ["5a"] * 32768)


class Benches(unittest.TestCase):
    def test_tmds_encoder(self):
        t = iverilog()
        if t is None:
            self.skipTest("Icarus Verilog がない")
        e = build.env()
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "tb")
            subprocess.run([t[0], "-g2012", "-o", out, "common/tmds_encoder.v", "common/tmds_encoder_tb.v"],
                           cwd=build.HERE, env=e, check=True)
            r = subprocess.run([t[1], "-n", out], cwd=build.HERE, env=e, capture_output=True, text=True, check=True)
        self.assertIn("errors=0", r.stdout)

    def test_acrtc_draw_matches_emulator(self):
        """HD63484 の描画：同じコマンドの列で、VRAM への書込みの tick・番地・値がエミュレータと同じ。"""
        t = iverilog()
        if t is None:
            self.skipTest("Icarus Verilog がない")
        cargo = shutil.which("cargo")
        if cargo is None:
            self.skipTest("cargo がない")
        e = build.env()
        cmds = os.path.join(build.HERE, "common", "acrtc_tb.hex")
        with tempfile.TemporaryDirectory() as d:
            emu, hdl, out = os.path.join(d, "emu.txt"), os.path.join(d, "hdl.txt"), os.path.join(d, "tb")
            subprocess.run([cargo, "run", "--release", "-q", "--manifest-path",
                            os.path.join(build.ROOT, "emulator", "Cargo.toml"), "-p", "fc85-chips",
                            "--example", "acrtc_writes", "--", cmds, emu], check=True, capture_output=True)
            subprocess.run([t[0], "-g2012", "-o", out, "common/acrtc_tb.v", "common/acrtc.v",
                            "common/acrtc_disp.v", "common/acrtc_draw.v"], cwd=build.HERE, env=e, check=True)
            r = subprocess.run([t[1], "-n", out, "+cmds=" + cmds, "+out=" + hdl], cwd=build.HERE, env=e,
                               capture_output=True, text=True, check=True)
            with open(emu, encoding="ascii") as f:
                a = f.read().splitlines()
            with open(hdl, encoding="ascii") as f:
                b = f.read().splitlines()
        self.assertIn("stalls=0", r.stdout)
        self.assertGreater(len(a), 10000)
        for i, (x, y) in enumerate(zip(a, b)):
            self.assertEqual(x, y, f"{i} 行目")
        self.assertEqual(len(a), len(b))

    def test_acrtc_cpu_waits_match_emulator(self):
        """68000 から ACRTC へのアクセス：2CLK の位相ごとの T1 と待ちがエミュレータと同じ（DR-158）。"""
        t = iverilog()
        if t is None:
            self.skipTest("Icarus Verilog がない")
        cargo = shutil.which("cargo")
        if cargo is None:
            self.skipTest("cargo がない")
        e = build.env()
        with tempfile.TemporaryDirectory() as d:
            emu, hdl, out = os.path.join(d, "emu.txt"), os.path.join(d, "hdl.txt"), os.path.join(d, "tb")
            subprocess.run([cargo, "run", "--release", "-q", "--manifest-path",
                            os.path.join(build.ROOT, "emulator", "Cargo.toml"), "-p", "fc85-board",
                            "--example", "acrtc_waits", "--", emu], check=True, capture_output=True)
            subprocess.run([t[0], "-g2012", "-o", out, "common/acrtc_cpu_tb.v", "common/acrtc_cpu.v"],
                           cwd=build.HERE, env=e, check=True)
            r = subprocess.run([t[1], "-n", out, "+out=" + hdl], cwd=build.HERE, env=e,
                               capture_output=True, text=True, check=True)
            with open(emu, encoding="ascii") as f:
                a = f.read().splitlines()
            with open(hdl, encoding="ascii") as f:
                b = f.read().splitlines()
        self.assertNotIn("rd=", r.stdout)            # 語の読出しは rd を 1 回だけ出す
        self.assertEqual(len(a), 2816)
        self.assertEqual(a, b[:2816])
        waits = [int(x.split()[2]) for x in a]
        self.assertEqual((waits.count(3), waits.count(4)), (1401, 1415))
        self.assertEqual(b[2816], "BR -1 -1")        # バイトの読出しは選ばれない
        br = b[2817].split()
        self.assertEqual((br[0], br[2], br[3]), ("BW", "-1", "1"))   # バイトの書込みは受けるが DTACK なし
        self.assertNotEqual(br[1], "-1")


if __name__ == "__main__":
    unittest.main()
