# SPDX-License-Identifier: CERN-OHL-P-2.0
"""FPGA の組み方の試験：外部のコードの直しが当たること、自作の部品の試験台（Icarus があれば）。

  py -m unittest discover -s hardware/fpga
"""
import os
import random
import shutil
import subprocess
import tempfile
import unittest

import bendregs
import doc_level
import build


def iverilog():
    """Icarus の (iverilog, vvp) の道。なければ None。"""
    try:
        return build.tool("iverilog"), build.tool("vvp")
    except build.BuildError:
        return None


# TMS32010 の上位バイト：定義のあるものと、未定義のものをいくつか（tms32010.rs の execute）
TMS_HI = (list(range(0x00, 0x32)) + [0x38, 0x39] + list(range(0x40, 0x51)) + list(range(0x58, 0x80)) +
          list(range(0x80, 0xA0, 4)) + [0xF4, 0xF5, 0xF6, 0xF8, 0xF9, 0xFA, 0xFB, 0xFC, 0xFD, 0xFE, 0xFF] * 2 +
          [0x32, 0x3A, 0x51, 0x72, 0xA0, 0xF0, 0xF7] + [0x7F] * 6)
# 割込みが起きるように EINT を多めにする
TMS_7F = [0x80, 0x81, 0x82, 0x88, 0x89, 0x8A, 0x8B, 0x8C, 0x8D, 0x8E, 0x8F, 0x90, 0x9C, 0x9D, 0x83] + [0x82] * 6


def tms32010_program(seed):
    """4096 語の乱数の命令の列（どの語も命令にも分岐の先にもなりうる）。"""
    g = random.Random(seed)
    words = []
    for _ in range(4096):
        hi = g.choice(TMS_HI)
        lo = g.choice(TMS_7F) if hi == 0x7F else g.randrange(256)
        if hi >= 0x80 and hi < 0xA0:
            hi |= g.randrange(4)
        words.append(hi << 8 | lo)
    return words


def es5503_ops(seed, cycles=24000):
    """ES5503 の試験の手順（es5503_trace.rs の頭の形の語の列）と、波形 RAM の中身。"""
    g = random.Random(seed)
    # 波形の 0 はオシレータを止めるので少なくし、0 のない所と、0 の多い所を作る
    zero = [g.choice([0, 0, 0.002, 0.02, 0.3] + [1] * (seed % 2)) for _ in range(64)]
    wave = [0 if g.random() < zero[i >> 10] else g.randrange(1, 256) for i in range(0x10000)]
    ops = []

    def op(kind=0, reg=0, v=0, flags=0):
        ops.append(g.randrange(256) << 24 | flags << 18 | kind << 16 | reg << 8 | v)

    def osc(n, fast):
        mode = g.choice([0, 1, 2, 2, 3] + [1, 3, 3] * (seed % 2))                     # 組で働くもの（同期・スワップ）を多めに
        c = g.randrange(16) << 4 | (g.random() < 0.4) << 3 | mode << 1 | (g.random() < 0.15)
        size = g.randrange(128) if g.random() < 0.8 else g.randrange(8) << 3
        for r, v in ((0x00, g.randrange(256)), (0x20, g.randrange(256 if fast else 8)), (0x40, g.randrange(256)),
                     (0x80, g.randrange(256)), (0xC0, size), (0xA0, c)):
            op(1, r | n, v)

    n = g.choice([1, 2, 3, 8, 31, 32, 32])
    for _ in range(5):
        op(g.randrange(3), g.randrange(0xE1), g.randrange(256))         # 0xE1 に書くまでは走査しない
    op(1, 0xE1, (n - 1) << 1)
    for k in range(32):
        osc(k, g.random() < 0.4)
    while len(ops) < cycles:
        x = g.random()
        if x < 0.55:
            for _ in range(g.randrange(1, 60)):
                op()
        elif x < 0.70:
            op(2, 0xE0)                                                 # 割込みの読出し
        elif x < 0.80:
            op(2, g.randrange(256))
        elif x < 0.86:
            osc(g.randrange(n), g.random() < 0.5)
        elif x < 0.94:
            r = g.choice([0x00, 0x20, 0x40, 0x60, 0x80, 0xA0, 0xA0, 0xC0]) | g.randrange(32)
            op(1, r, g.randrange(256) & (0xFF if r & 0xE0 != 0xA0 or g.random() < 0.3 else 0xFE))
        elif x < 0.98:
            op(0, g.randrange(256), g.randrange(256), 1)                # 波形 RAM へ書く
        elif x < 0.992:
            n = g.choice([1, 2, 5, 16, 22, 23, 32])
            op(1, 0xE1, (n - 1) << 1 | g.randrange(2) << 6 | g.randrange(2))
        elif x < 0.994:
            op(0, 0, 0, 2)                                              # RES
            for _ in range(g.randrange(4)):
                op(g.randrange(3), g.randrange(0xE1), g.randrange(256))
            op(1, 0xE1, (n - 1) << 1)
    return ops[:cycles], wave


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
            extra = [r for k in ("cst", "sdc") if d.get(k) for r in (d[k] if isinstance(d[k], list) else [d[k]])]
            config = [rel for ip in d.get("gowin_ip", []) for rel in ip.get("config", [])]
            for rel in d["sources"] + d.get("data", []) + extra + config:
                self.assertTrue(os.path.isfile(os.path.join(build.ROOT, rel)), f"{name}: {rel}")


class Gowin(unittest.TestCase):
    def test_join_files_appends_design_constraints_to_board(self):
        with tempfile.TemporaryDirectory() as d:
            dst = os.path.join(d, "x.cst")
            self.assertEqual(build.join_files(["hardware/fpga/tang138k/tang138k.cst",
                                               "hardware/fpga/tang138k/ddr3.cst"], dst), dst)
            with open(dst, encoding="utf-8") as f:
                text = f.read()
            self.assertLess(text.index('IO_LOC  "clk" V22;'), text.index('INS_LOC "u_pll/PLL_inst"'))
            self.assertIn('"ddr_dq[31]"', text)
            self.assertIsNone(build.join_files([None, None], dst))

    def test_gowin_hold_lists_only_negative_hold_paths(self):
        head = "<tr><th>Path Number</th><th>Path Slack</th><th>From Node</th><th>To Node</th><th>From Clock</th><th>To Clock</th></tr>"

        def row(n, slack, a, b):
            return f"<tr><td>{n}</td><td>{slack}</td><td>x/Q</td><td>y{n}/D</td><td>{a}:[R]</td><td>{b}:[R]</td></tr>"
        with tempfile.TemporaryDirectory() as d:
            pnr = os.path.join(d, "gowin", "impl", "pnr")
            os.makedirs(pnr)
            with open(os.path.join(pnr, "t_tr_content.html"), "w", encoding="utf-8") as f:
                f.write(head + row(1, -0.5, "a", "b") + head + row(1, -0.2, "u", "s") + row(2, -0.1, "u", "s")
                        + row(3, 0.1, "u", "s") + head + row(1, -9, "c", "d"))
            self.assertEqual(build.gowin_hold(os.path.join(d, "t")),
                             {("u", "s"): [[-0.2, "x/Q", "y1/D"], [-0.1, "x/Q", "y2/D"]]})
            self.assertEqual(build.gowin_hold(os.path.join(d, "none")), {})

    def test_gowin_ip_copies_sources_and_stages_config(self):
        ip = dict(build.DDR3_IP)
        with tempfile.TemporaryDirectory() as home, tempfile.TemporaryDirectory() as src:
            base = os.path.join(home, *ip["dir"].split("/"))
            os.makedirs(base)
            for fn in ip["files"] + ip["include"]:
                with open(os.path.join(base, fn), "wb") as f:
                    f.write(b"`pragma protect\r\n" + fn.encode())   # CR LF も変えずに写すこと
            names = build.gowin_ip({"gowin_ip": [ip]}, src, home)
            self.assertEqual(names, ip["files"])
            with open(os.path.join(src, "DDR3_TOP.v"), "rb") as f:
                self.assertEqual(f.read(), b"`pragma protect\r\nDDR3_TOP.v")
            for rel in ip["config"]:
                self.assertTrue(os.path.isfile(os.path.join(src, os.path.basename(rel))))
            os.remove(os.path.join(base, "gwmc_local_param.v"))
            with self.assertRaises(build.BuildError):
                build.gowin_ip({"gowin_ip": [ip]}, src, home)

    def test_rom_share_dpb_places_words_from_bit_0(self):
        # 2 台で分ける ROM（DR-255）：INIT_RAM_00 の下位の桁が番地 0。Boot ROM は 1,024 語ずつ、文字 ROM は
        # 2,048 byte ずつ DPB に入る
        boot = list(range(2048))
        char = [i & 0xFF for i in range(32768)]
        v = build.rom_share_dpb(boot, char)
        self.assertEqual(v.count("    DPB #("), 2 + 16)
        b1 = v[v.index(") b1 ("):]
        self.assertIn("INIT_RAM_00(256'h" + "".join(f"{w:04X}" for w in range(1024 + 15, 1024 - 1, -1)) + ")",
                      v[:v.index(") b1 (")].rsplit("DPB #(", 1)[1])
        self.assertIn("boa[31:16]", b1[:200])
        self.assertIn("INIT_RAM_00(256'h" + "".join(f"{b:02X}" for b in range(31, -1, -1)) + ")", v)
        with self.assertRaises(build.BuildError):
            build.rom_share_dpb(boot[:1000], char)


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

    def test_second_unit_takes_its_own_cartridge(self):
        # 2 台の設計（DR-258）：--cart-b がなければ 2 台とも同じ像、あれば台ごと。1 台の設計では使えない
        def carts(name, *c):
            return [(r["src"], r["hex"], r["param"]) for r in build.roms(name, *c) if "cart" in r["hex"]]
        self.assertEqual(carts("fc85_twin_138k"), [])
        self.assertEqual(carts("fc85_twin_138k", "a.bin"),
                         [("a.bin", "cart_rom.hex", "CART_AW"), ("a.bin", "cart_b.hex", "CART_B_AW")])
        self.assertEqual(carts("fc85_twin_138k", "a.bin", "b.bin")[1], ("b.bin", "cart_b.hex", "CART_B_AW"))
        self.assertEqual(carts("fc85_138k", "a.bin"), [("a.bin", "cart_rom.hex", "CART_AW")])
        with self.assertRaises(build.BuildError):
            build.roms("fc85_138k", "a.bin", "b.bin")

    def test_char_rom_keeps_every_byte(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "char.bin")
            with open(src, "wb") as f:
                f.write(bytes([0x5A]) * 32768)
            rom = dict(build.ROM_CHAR, src=src)
            self.assertIsNone(build.make_rom(rom, d))
            with open(os.path.join(d, rom["hex"]), encoding="ascii") as f:
                self.assertEqual(f.read().split(), ["5a"] * 32768)


class DocLevel(unittest.TestCase):
    def test_table(self):
        t = doc_level.levels()
        self.assertEqual((t[0], t[255]), (0, 255 * 256))
        self.assertTrue(all(v < 0 for v in t[1:20]) and all(a <= b for a, b in zip(t[20:], t[21:])))
        self.assertAlmostEqual(t[128] / 256, 106.2, delta=0.1)
        with open(doc_level.OUT, encoding="utf-8") as f:
            self.assertEqual(f.read(), doc_level.verilog())


class BendRegs(unittest.TestCase):
    def test_cases(self):
        with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "sim", "bend_cases.txt"), encoding="utf-8") as f:
            cases = [ln.split("|") for ln in f if ln.strip() and not ln.startswith("#")]
        self.assertGreater(len(cases), 20)
        for commands, want in cases:
            b = bendregs.Bends()
            for c in commands.split(";"):
                b.command(c)
            r = b.regs()
            self.assertEqual([r[k] for k in range(11)], [int(v, 16) for v in want.split()], commands)

    def test_unknown_commands_are_refused(self):
        b = bendregs.Bends()
        for c in ("clock dsp 1", "rgb R0=1", "docca CA9=1", "fifo adpcm full=1", "nonsense"):
            with self.assertRaises(bendregs.BendError):
                b.command(c)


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

    def test_acrtc_dma_matches_emulator(self):
        """HD63484 のデータの DMA（DWT・DMOD・DRD）：同じ仕事の列と DMA の相手で、ピンの変わり目、受け渡した語、
        VRAM への書込みがエミュレータと同じ（DR-247）。"""
        t = iverilog()
        if t is None:
            self.skipTest("Icarus Verilog がない")
        cargo = shutil.which("cargo")
        if cargo is None:
            self.skipTest("cargo がない")
        e = build.env()
        jobs = os.path.join(build.HERE, "common", "acrtc_dma_tb.hex")

        def key(line):
            # 同じ tick の中の順：仕事の終わり、書込み、ピン、語（試験台は書込みを別の always で書く）
            f = line.split()
            if f[0] == "END":
                return (1 << 40, 0)
            return (int(f[2] if f[0] == "J" else f[1]), "JWPD".index(f[0]))

        with tempfile.TemporaryDirectory() as d:
            emu, hdl, out = os.path.join(d, "emu.txt"), os.path.join(d, "hdl.txt"), os.path.join(d, "tb")
            subprocess.run([cargo, "run", "--release", "-q", "--manifest-path",
                            os.path.join(build.ROOT, "emulator", "Cargo.toml"), "-p", "fc85-chips",
                            "--example", "acrtc_dma", "--", jobs, emu], check=True, capture_output=True)
            subprocess.run([t[0], "-g2012", "-o", out, "common/acrtc_dma_tb.v", "common/acrtc.v",
                            "common/acrtc_disp.v", "common/acrtc_draw.v"], cwd=build.HERE, env=e, check=True)
            r = subprocess.run([t[1], "-n", out, "+jobs=" + jobs, "+out=" + hdl], cwd=build.HERE, env=e,
                               capture_output=True, text=True, check=True)
            with open(emu, encoding="ascii") as f:
                a = f.read().splitlines()
            with open(hdl, encoding="ascii") as f:
                b = sorted(f.read().splitlines(), key=key)
        self.assertIn("stalls=0", r.stdout)
        self.assertEqual(a, sorted(a, key=key))
        # DMA で 85 語を読み、40 語を書き、6 つの仕事で DONE を出した
        dl = [x.split() for x in a if x.startswith("D ")]
        self.assertEqual(([x[2] for x in dl].count("R"), [x[2] for x in dl].count("W")), (85, 40))
        self.assertEqual(sum(x[4] == "1" for x in dl), 6)
        for i, (x, y) in enumerate(zip(a, b)):
            self.assertEqual(x, y, f"{i} 行目")
        self.assertEqual(len(a), len(b))

    def test_tms32010_matches_emulator(self):
        """TMS32010：乱数の命令の列で、マシンサイクルごとのバスの動きとレジスタがエミュレータと同じ。"""
        t = iverilog()
        if t is None:
            self.skipTest("Icarus Verilog がない")
        cargo = shutil.which("cargo")
        if cargo is None:
            self.skipTest("cargo がない")
        e = build.env()
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "tb")
            subprocess.run([t[0], "-g2012", "-o", out, "common/tms32010_tb.v", "common/tms32010.v"],
                           cwd=build.HERE, env=e, check=True)
            seen = set()
            for seed in (1, 2, 3):
                prog = os.path.join(d, f"prog{seed}.hex")
                with open(prog, "w", encoding="ascii") as f:
                    f.write("\n".join(f"{w:04x}" for w in tms32010_program(seed)) + "\n")
                emu, hdl = os.path.join(d, f"emu{seed}.txt"), os.path.join(d, f"hdl{seed}.txt")
                args = [prog, "40000", str(seed * 7919)]
                subprocess.run([cargo, "run", "--release", "-q", "--manifest-path",
                                os.path.join(build.ROOT, "emulator", "Cargo.toml"), "-p", "fc85-chips",
                                "--example", "tms32010_trace", "--"] + args + [emu], check=True,
                               capture_output=True)
                subprocess.run([t[1], "-n", out, "+prog=" + prog, "+cycles=" + args[1], "+seed=" + args[2],
                                "+out=" + hdl], cwd=build.HERE, env=e, capture_output=True, check=True)
                with open(emu, encoding="ascii") as f:
                    a = f.read().splitlines()
                with open(hdl, encoding="ascii") as f:
                    b = f.read().splitlines()
                for i, (x, y) in enumerate(zip(a, b)):
                    self.assertEqual(x, y, f"種 {seed} の {i} 行目")
                self.assertEqual(len(a), len(b))
                for x in a[:-2]:
                    f = x.split()
                    seen.add(f[1])
                    seen.update(k for k, v in (("W", f[4]), ("I", f[5]), ("O", f[6]), ("B", f[7]))
                                if "-" not in v)
        # RS、再開、命令、途中、割込みと、TBLW・IN・OUT・BIO を通った
        self.assertEqual(seen, set("ZSXUNWIOB"))

    def test_es5503_matches_emulator(self):
        """ES5503：乱数のレジスタの読み書きと波形で、DOC サイクルごとの読んだ値・CA・CSTRB・SIG・IRQ・波形の番地が
        エミュレータと同じ（DR-264）。"""
        t = iverilog()
        if t is None:
            self.skipTest("Icarus Verilog がない")
        cargo = shutil.which("cargo")
        if cargo is None:
            self.skipTest("cargo がない")
        e = build.env()
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "tb")
            subprocess.run([t[0], "-g2012", "-o", out, "common/es5503_tb.v", "common/es5503.v"],
                           cwd=build.HERE, env=e, check=True)
            irq = sound = 0
            for seed in range(1, 7):
                ops, wave = es5503_ops(seed)
                p = {k: os.path.join(d, f"{k}{seed}.txt") for k in ("ops", "wave", "emu", "hdl")}
                for k, v in (("ops", [f"{x:08x}" for x in ops]), ("wave", [f"{x:02x}" for x in wave])):
                    with open(p[k], "w", encoding="ascii") as f:
                        f.write("\n".join(v) + "\n")
                subprocess.run([cargo, "run", "--release", "-q", "--manifest-path",
                                os.path.join(build.ROOT, "emulator", "Cargo.toml"), "-p", "fc85-chips",
                                "--example", "es5503_trace", "--", p["ops"], p["wave"], p["emu"]], check=True,
                               capture_output=True)
                subprocess.run([t[1], "-n", out, "+ops=" + p["ops"], "+wave=" + p["wave"], "+out=" + p["hdl"]],
                               cwd=build.HERE, env=e, capture_output=True, check=True)
                with open(p["emu"], encoding="ascii") as f:
                    a = f.read().splitlines()
                with open(p["hdl"], encoding="ascii") as f:
                    b = f.read().splitlines()
                for i, (x, y) in enumerate(zip(a, b)):
                    self.assertEqual(x, y, f"種 {seed} の {i} 行目")
                self.assertEqual(len(a), len(b))
                irq += sum(x.split()[5] == "1" for x in a)
                sound += sum(x.split()[4] != "0" for x in a)
        self.assertGreater(irq, 1000)
        self.assertGreater(sound, 10000)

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

    def test_acrtc_bridge_meta_bits(self):
        """port 1 のブリッジ：同期化の 1 段目の判定点の一致の時刻と、そこで使う擬似乱数の値が、エミュレータの
        sync.rs の式（鍵と縁の時刻の splitmix64 の bit 63。鍵の番号は acrtc.rs の ID_DREQ・ID_DTACK・ID_DONE）と
        同じ（DR-248）。"""
        t = iverilog()
        if t is None:
            self.skipTest("Icarus Verilog がない")
        m = (1 << 64) - 1

        def sm(x):
            z = (x + 0x9E3779B97F4A7C15) & m
            z = ((z ^ (z >> 30)) * 0xBF58476D1CE4E5B9) & m
            z = ((z ^ (z >> 27)) * 0x94D049BB133111EB) & m
            return z ^ (z >> 31)

        def bit(fid, at):
            return sm(sm(0x5EC0000000000000 ^ fid) ^ ((at * 0x9E3779B97F4A7C15) & m)) >> 63

        e = build.env()
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "tb")
            subprocess.run([t[0], "-g2012", "-o", out, "common/acrtc_bridge_tb.v", "common/acrtc_bridge.v"],
                           cwd=build.HERE, env=e, check=True)
            r = subprocess.run([t[1], "-n", out], cwd=build.HERE, env=e, capture_output=True, text=True,
                               check=True)
        rows = [x.split() for x in r.stdout.splitlines() if x[:2] in ("N1", "N2")]
        self.assertEqual(len(rows), 10)
        for p in rows:
            at = int(p[1])
            # DREQ・DONE は 2CLK の立上り＋907、DTACK は＋1,315 が 16 MHz の縁（945 の倍数）に重なる時刻
            self.assertEqual((at % 945, at % 2816), (0, 907 if p[0] == "N1" else 1315), p)
            if p[0] == "N1":
                self.assertEqual((int(p[2]), int(p[3])), (bit(0xAC000001, at), bit(0xAC000005, at)), p)
            else:
                self.assertEqual(int(p[2]), bit(0xAC000003, at), p)

    def test_acia_drops_a_byte_that_a_master_reset_cuts(self):
        """ACIA：受信の途中でマスタリセットを書かれた文字を捨て、残りのビットを別の文字と読み違えない（DR-277）。"""
        t = iverilog()
        if t is None:
            self.skipTest("Icarus Verilog がない")
        e = build.env()
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "tb")
            subprocess.run([t[0], "-g2012", "-o", out, "common/acia_reset_tb.v", "common/acia.v"],
                           cwd=build.HERE, env=e, check=True)
            r = subprocess.run([t[1], "-n", out], cwd=build.HERE, env=e, capture_output=True, text=True,
                               check=True)
        self.assertNotIn("BAD", r.stdout)
        self.assertIn("OK 41", r.stdout)

    def test_acia_reads_every_byte_of_a_burst(self):
        """ACIA：続けて来る文字を、送る側と受ける側の時計が 3 % まで違っても、1 つも落とさず読む（DR-278）。"""
        t = iverilog()
        if t is None:
            self.skipTest("Icarus Verilog がない")
        e = build.env()
        with tempfile.TemporaryDirectory() as d:
            runs = []
            for eps in (-2000, -112, 0, 112, 3000):
                out = os.path.join(d, f"tb{eps}")
                subprocess.run([t[0], "-g2012", "-P", f"acia_burst_tb.EPS={eps}", "-o", out, "common/acia_burst_tb.v",
                                "common/acia.v"], cwd=build.HERE, env=e, check=True)
                runs.append((eps, subprocess.Popen([t[1], "-n", out], cwd=build.HERE, env=e, stdout=subprocess.PIPE,
                                                   text=True)))
            for eps, r in runs:
                got = r.communicate()[0]
                self.assertEqual(r.returncode, 0, eps)
                self.assertNotIn("BAD", got, eps)
                self.assertIn("OK 128", got, eps)

    def test_usb_host_opens_passes_and_recovers(self):
        """全速の USB ホスト（usb_fx.v）が、USB シリアルの機器の模型を開き、値を渡し、返事の化け・無言・抜き挿しから戻る。"""
        t = iverilog()
        if t is None:
            self.skipTest("Icarus Verilog がない")
        e = build.env()
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "tb")
            subprocess.run([t[0], "-g2012", "-s", "usb_fx_tb", "-Pusb_fx_tb.PPM=2500", "-o", out, "common/usb_fx_tb.sv",
                            "common/usb_fx.v"], cwd=build.HERE, env=e, check=True)
            r = subprocess.run([t[1], "-n", out], cwd=build.HERE, env=e, capture_output=True, text=True, check=True)
        self.assertIn("RESULT PASS", r.stdout)

    def test_midi_retime_loses_nothing_while_the_clocks_stop(self):
        """MIDI の線の渡し：2 台の時計が別々に止まっても（短い間は 25 %）、続く文字が全部、順に着く（DR-280）。"""
        t = iverilog()
        if t is None:
            self.skipTest("Icarus Verilog がない")
        e = build.env()
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "tb")
            subprocess.run([t[0], "-g2012", "-o", out, "-P", "midi_retime_tb.LEN=80", "common/midi_retime_tb.v",
                            "common/midi_retime.v", "common/uart_rx.v", "common/uart_tx.v"],
                           cwd=build.HERE, env=e, check=True)
            r = subprocess.run([t[1], "-n", out], cwd=build.HERE, env=e, capture_output=True, text=True, check=True)
        self.assertNotIn("BAD", r.stdout)
        self.assertIn("OK 160", r.stdout)

    def test_midi_out_reaches_the_pc_whenever_it_comes(self):
        """PC へ送る MIDI OUT：語を写すのと同じ周期に着いた byte も、次の語で届く（DR-282）。"""
        t = iverilog()
        if t is None:
            self.skipTest("Icarus Verilog がない")
        e = build.env()
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "tb")
            subprocess.run([t[0], "-g2012", "-o", out, "common/pcie_midi_out_tb.v", "common/pcie_ctl.v",
                            "common/uart_rx.v", "common/uart_tx.v"], cwd=build.HERE, env=e, check=True)
            r = subprocess.run([t[1], "-n", out], cwd=build.HERE, env=e, capture_output=True, text=True, check=True)
        self.assertNotIn("BAD", r.stdout)
        self.assertIn("OK 18", r.stdout)

    def test_sound_sum_keeps_the_sign(self):
        """音の和：DOC・本体 DAC・ADPCM のどれが負でも、32 bit の整数の和を 16 bit に切った値になる（DR-279）。"""
        t = iverilog()
        if t is None:
            self.skipTest("Icarus Verilog がない")
        e = build.env()
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "tb")
            subprocess.run([t[0], "-g2012", "-s", "snd_sum_tb", "-o", out, "common/snd_sum_tb.v", "common/fc85_unit.v"],
                           cwd=build.HERE, env=e, check=True)
            r = subprocess.run([t[1], "-n", out], cwd=build.HERE, env=e, capture_output=True, text=True, check=True)
        self.assertNotIn("BAD", r.stdout)
        self.assertIn("OK 166216", r.stdout)

    def test_acrtc_bridge_keeps_a_line_that_does_not_change(self):
        """port 1 のブリッジ：線が 142 ms（32 bit の時刻の半周）より長く変わらなくても、取る側の見る値が前の値に
        戻らない（DR-276）。"""
        t = iverilog()
        if t is None:
            self.skipTest("Icarus Verilog がない")
        e = build.env()
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "tb")
            subprocess.run([t[0], "-g2012", "-o", out, "common/acrtc_bridge_hold_tb.v", "common/acrtc_bridge.v"],
                           cwd=build.HERE, env=e, check=True)
            r = subprocess.run([t[1], "-n", out], cwd=build.HERE, env=e, capture_output=True, text=True,
                               check=True)
        self.assertNotIn("BAD", r.stdout)
        self.assertIn("OK 4200", r.stdout)


if __name__ == "__main__":
    unittest.main()
