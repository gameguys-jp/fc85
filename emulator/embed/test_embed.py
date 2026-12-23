"""組込みの窓口（DR-104）の試験。

- C の ABI の共有ライブラリを ctypes で呼び（C から呼ぶのと同じ）、WebAssembly を Node で動かした結果
  （check.mjs）と、画面・音・状態がビットまで同じかを突き合わせる。WebAssembly は build.py と同じく、
  wasm-opt があれば最適化したもの（DR-108）。
- fc85emu.h が C99 の見出しとして通るか（GCC があれば。sdk/tools/m68kgcc.py で探す）。
- libretro のコアの共有ライブラリが libretro の関数をすべて出しているか。
- コンポジットの鎖のバンドル（DR-141）を、sha256 を確かめてから開くか（作った zip と file: の URL で。
  リリースから取りには行かない）。

cargo、Boot ROM・文字 ROM（firmware の組立て）、Node、wasm32 の target がなければ、その試験を飛ばす。
"""

import ctypes
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import build  # noqa: E402

sys.path.insert(0, os.path.join(build.REPO, "sdk", "tools"))
import m68kgcc  # noqa: E402

BOOT = build.FIRMWARE["boot.bin"]
CHARS = build.FIRMWARE["char.bin"]
CART = os.path.join(build.REPO, "sdk", "samples", "game", "build", "game.bin")
HEADER_DIR = os.path.join(build.EMULATOR, "crates", "capi", "include")
RIGHT = 0x08
VIEW, RASTER = 1, 2

LIBRETRO_API = """retro_set_environment retro_set_video_refresh retro_set_audio_sample
retro_set_audio_sample_batch retro_set_input_poll retro_set_input_state retro_init retro_deinit
retro_api_version retro_get_system_info retro_get_system_av_info retro_set_controller_port_device
retro_reset retro_run retro_serialize_size retro_serialize retro_unserialize retro_cheat_reset
retro_cheat_set retro_load_game retro_load_game_special retro_unload_game retro_get_region
retro_get_memory_data retro_get_memory_size""".split()


def fnv(data):
    h = 0xCBF29CE484222325
    for b in data:
        h = ((h ^ b) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return f"{h:016x}"


def read(p):
    with open(p, "rb") as f:
        return f.read()


def load_copy(path):
    """共有ライブラリを一時のフォルダに写して読む（Windows で元のファイルを掴んだままにしない）。"""
    d = tempfile.mkdtemp(prefix="fc85-embed-")
    p = os.path.join(d, os.path.basename(path))
    shutil.copyfile(path, p)
    return ctypes.CDLL(p)


class Native:
    """C の ABI（fc85emu.h）を ctypes で。"""

    def __init__(self, lib):
        c = ctypes
        self.lib = lib
        sig = {
            "fc85_new": ([c.c_char_p, c.c_size_t, c.c_char_p, c.c_size_t, c.c_uint32], c.c_void_p),
            "fc85_free": ([c.c_void_p], None),
            "fc85_load_cart": ([c.c_void_p, c.c_char_p, c.c_size_t], c.c_int32),
            "fc85_set_input": ([c.c_void_p, c.c_uint16, c.c_uint16], c.c_int32),
            "fc85_run_frames": ([c.c_void_p, c.c_uint32], c.c_int32),
            "fc85_run_us": ([c.c_void_p, c.c_uint32], c.c_int32),
            "fc85_frame": ([c.c_void_p], c.c_uint64),
            "fc85_screen": ([c.c_void_p, c.c_int32, c.POINTER(c.c_uint32), c.c_size_t], c.c_int32),
            "fc85_screen_rgba": ([c.c_void_p, c.c_int32, c.c_char_p, c.c_size_t], c.c_int32),
            "fc85_screen_width": ([c.c_int32], c.c_uint32),
            "fc85_screen_height": ([c.c_int32], c.c_uint32),
            "fc85_audio": ([c.c_void_p, c.POINTER(c.c_int16), c.c_size_t], c.c_int32),
            "fc85_save_state": ([c.c_void_p, c.POINTER(c.c_size_t)], c.c_void_p),
            "fc85_load_state": ([c.c_void_p, c.c_char_p, c.c_size_t], c.c_int32),
            "fc85_free_bytes": ([c.c_void_p, c.c_size_t], None),
            "fc85_peek": ([c.c_void_p, c.c_int32, c.c_uint32, c.c_char_p, c.c_size_t], c.c_int32),
            "fc85_poke": ([c.c_void_p, c.c_int32, c.c_uint32, c.c_char_p, c.c_size_t], c.c_int32),
            "fc85_call": ([c.c_void_p, c.c_char_p], c.c_void_p),
            "fc85_free_string": ([c.c_void_p], None),
            "fc85_last_error": ([], c.c_char_p),
            "fc85_frame_rate": ([], c.c_double),
            "fc85_abi_version": ([], c.c_uint32),
            "fc85_time_us": ([c.c_void_p], c.c_uint64),
            "fc85_midi_in": ([c.c_void_p, c.c_char_p, c.c_size_t, c.c_uint32], c.c_int32),
            "fc85_midi_out": ([c.c_void_p, c.c_char_p, c.POINTER(c.c_uint64), c.c_size_t], c.c_int32),
            "fc85_audio_in": ([c.c_void_p, c.POINTER(c.c_int16), c.c_size_t], c.c_int32),
        }
        for name, (args, res) in sig.items():
            f = getattr(lib, name)
            f.argtypes = args
            f.restype = res
        self.m = None

    def check(self, r, what):
        if r is None or (isinstance(r, int) and r < 0):
            raise RuntimeError(f"{what}: {self.lib.fc85_last_error().decode('utf-8', 'replace')}")
        return r

    def create(self, boot, chars):
        self.m = self.check(self.lib.fc85_new(boot, len(boot), chars, len(chars), 0), "fc85_new")

    def screen(self, area):
        n = self.lib.fc85_screen_width(area) * self.lib.fc85_screen_height(area)
        buf = (ctypes.c_uint32 * n)()
        self.check(self.lib.fc85_screen(self.m, area, buf, n), "fc85_screen")
        return bytes(buf)

    def screen_rgba(self, area, size=None):
        """fc85_screen_rgba の戻り値と、書かれた byte 列（size は渡す領域の大きさ。既定は画面の分）。"""
        n = self.lib.fc85_screen_width(area) * self.lib.fc85_screen_height(area)
        size = 4 * n if size is None else size
        buf = ctypes.create_string_buffer(size)
        return self.lib.fc85_screen_rgba(self.m, area, buf, size), buf.raw

    def audio(self):
        out = b""
        chunk = 4096
        buf = (ctypes.c_int16 * (2 * chunk))()
        while True:
            n = self.check(self.lib.fc85_audio(self.m, buf, chunk), "fc85_audio")
            out += bytes(buf)[: 4 * n]
            if n < chunk:
                return out

    def midi_out(self):
        """MIDI OUT の byte と時刻（µs）。"""
        cap = 256
        data = ctypes.create_string_buffer(cap)
        times = (ctypes.c_uint64 * cap)()
        out, us = [], []
        while True:
            n = self.check(self.lib.fc85_midi_out(self.m, data, times, cap), "fc85_midi_out")
            out += list(data.raw[:n])
            us += list(times[:n])
            if n < cap:
                return out, us

    def save_state(self):
        n = ctypes.c_size_t()
        p = self.check(self.lib.fc85_save_state(self.m, ctypes.byref(n)), "fc85_save_state")
        data = ctypes.string_at(p, n.value)
        self.lib.fc85_free_bytes(p, n.value)
        return data

    def call(self, method, params=None):
        req = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params or {}}).encode()
        p = self.check(self.lib.fc85_call(self.m, req), "fc85_call")
        s = ctypes.string_at(p).decode("utf-8")
        self.lib.fc85_free_string(p)
        return json.loads(s)


def have_roms():
    return os.path.exists(BOOT) and os.path.exists(CHARS)


def midi_echo_rom():
    """ACIA に来た byte を送り返す小さな Boot ROM（check.mjs と同じ）。"""
    rom = bytearray(b"\xff" * 0x10000)
    rom[:8] = bytes([0x00, 0x12, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00])
    code = [0x13FC, 0x0003, 0x0026, 0x0014, 0x13FC, 0x0015, 0x0026, 0x0014, 0x0839, 0x0000, 0x0026,
            0x0014, 0x67F6, 0x1039, 0x0026, 0x0016, 0x0839, 0x0001, 0x0026, 0x0014, 0x67F6, 0x13C0,
            0x0026, 0x0016, 0x60DE]
    for i, w in enumerate(code):
        rom[0x100 + 2 * i:0x102 + 2 * i] = w.to_bytes(2, "big")
    return bytes(rom)


@unittest.skipIf(shutil.which("cargo") is None, "cargo がない")
class EmbedTest(unittest.TestCase):
    def native_run(self):
        """check.mjs と同じ手順を C の ABI で。"""
        n = Native(load_copy(build.build_native()))
        self.assertEqual(n.lib.fc85_abi_version(), 1)
        n.create(read(BOOT), read(CHARS))
        if os.path.exists(CART):
            cart = read(CART)
            n.check(n.lib.fc85_load_cart(n.m, cart, len(cart)), "fc85_load_cart")
        n.check(n.lib.fc85_run_frames(n.m, 120), "fc85_run_frames")
        out = {
            "frame": n.lib.fc85_frame(n.m),
            "screen": fnv(n.screen(VIEW)),
            "audio": fnv(n.audio()),
        }
        # RGBA は 0x00RRGGBB（リトルエンディアンの u32 の byte は B・G・R・0）を並べ替えたもの
        xrgb = n.screen(VIEW)
        want = bytearray()
        for i in range(0, len(xrgb), 4):
            want += bytes([xrgb[i + 2], xrgb[i + 1], xrgb[i], 255])
        self.assertEqual(n.screen_rgba(VIEW), (320 * 240, bytes(want)))
        r, _ = n.screen_rgba(VIEW, len(want) - 1)
        self.assertEqual(r, -1, "fc85_screen_rgba が足りない領域を誤りにしない")
        st = n.save_state()
        out["state_len"] = len(st)

        def go():
            n.check(n.lib.fc85_set_input(n.m, RIGHT, 0), "fc85_set_input")
            n.check(n.lib.fc85_run_frames(n.m, 30), "fc85_run_frames")
            return f"{fnv(n.screen(RASTER))} {fnv(n.audio())} {n.lib.fc85_frame(n.m)}"

        a = go()
        n.check(n.lib.fc85_load_state(n.m, st, len(st)), "fc85_load_state")
        out["round_trip"] = a == go()
        out["after"] = a
        n.check(n.lib.fc85_poke(n.m, 0, 0x100800, b"\x12\x34", 2), "fc85_poke")
        buf = ctypes.create_string_buffer(2)
        n.check(n.lib.fc85_peek(n.m, 0, 0x100800, buf, 2), "fc85_peek")
        out["peek"] = list(buf.raw)
        out["pc"] = n.call("regs")["result"]["pc"]
        # MIDI（DR-126）：BIOS は受けた byte を受信のリングに入れる。送り返す Boot ROM で、送り終えた時刻
        msg = bytes([0x90, 60, 100])
        n.check(n.lib.fc85_midi_in(n.m, msg, len(msg), 0), "fc85_midi_in")
        n.check(n.lib.fc85_run_frames(n.m, 1), "fc85_run_frames")
        buf = ctypes.create_string_buffer(12)
        n.check(n.lib.fc85_peek(n.m, 0, 0x100612, buf, 12), "fc85_peek")
        out["midi_ring"] = list(buf.raw)
        out["midi_out_bios"] = len(n.midi_out()[0])
        # Audio IN（DR-129）：1 kHz ののこぎり波（±24000）を L に入れて 2 フレーム（check.mjs と同じ）
        saw = (ctypes.c_int16 * 3200)(*[((i // 2) % 48 - 24) * 1000 if i % 2 == 0 else 0 for i in range(3200)])
        n.audio()
        out["audio_in_pending"] = n.check(n.lib.fc85_audio_in(n.m, saw, 1600), "fc85_audio_in")
        n.check(n.lib.fc85_run_frames(n.m, 2), "fc85_run_frames")
        out["audio_in"] = fnv(n.audio())
        # µs で区切って進める（DR-198。check.mjs と同じ）：5 ms ずつ 5 回で終えたフレームの数と、途中までの音
        out["run_us"] = [n.check(n.lib.fc85_run_us(n.m, 5000), "fc85_run_us") for _ in range(5)]
        out["run_us_audio"] = fnv(n.audio())
        e = Native(n.lib)
        e.create(midi_echo_rom(), b"")
        e.check(e.lib.fc85_run_frames(e.m, 1), "fc85_run_frames")
        t0 = e.lib.fc85_time_us(e.m)
        msg = bytes([0x90, 64, 1, 0x80, 64, 0])
        e.check(e.lib.fc85_midi_in(e.m, msg, len(msg), 0), "fc85_midi_in")
        e.check(e.lib.fc85_run_frames(e.m, 1), "fc85_run_frames")
        b, us = e.midi_out()
        out["midi_echo"] = {"bytes": b, "us": [u - t0 for u in us]}
        e.lib.fc85_free(e.m)
        # 頁の「ベンド」の欄（worker.js、DR-124）と同じ手順：bend で Bend モードに入り、誤った命令は error
        r = n.call("bend", {"cmd": "mode bend"})
        self.assertEqual(r["result"]["mode"], "bend", r)
        self.assertIn("error", n.call("bend", {"cmd": "no-such-point 1"}))
        self.assertEqual(n.call("info")["result"]["mode"], "bend")
        self.assertEqual(n.lib.fc85_load_state(n.m, b"\x01\x02\x03", 3), -1)
        self.assertIn("印", n.lib.fc85_last_error().decode("utf-8"))
        n.lib.fc85_free(n.m)
        return out

    @unittest.skipUnless(have_roms(), "Boot ROM か文字 ROM がない（firmware を組む）")
    def test_native_and_webassembly_agree(self):
        native = self.native_run()
        self.assertTrue(native["round_trip"], "状態を戻して同じ入力で進めた結果が違う（C の ABI）")
        self.assertEqual(native["frame"], 120)
        self.assertEqual(native["peek"], [0x12, 0x34])
        ring = native["midi_ring"]
        head, tail = ring[0] << 8 | ring[1], ring[2] << 8 | ring[3]
        self.assertEqual((head - tail) % 64, 3, ring)
        self.assertEqual([ring[4 + (tail + i) % 64] for i in range(3)], [0x90, 60, 100], ring)
        self.assertEqual(native["midi_out_bios"], 0)
        self.assertEqual(native["audio_in_pending"], 1600)
        echo = native["midi_echo"]
        self.assertEqual(echo["bytes"], [0x90, 64, 1, 0x80, 64, 0])
        self.assertTrue(640 <= echo["us"][0] < 660, echo)
        self.assertTrue(all(320 <= b - a < 330 for a, b in zip(echo["us"], echo["us"][1:])), echo)
        # 25 ms で 1 フレーム（16.7 ms）を終え、2 つ目は途中
        self.assertEqual(sum(native["run_us"]), 1, native["run_us"])
        if shutil.which("node") is None:
            self.skipTest("Node がない（WebAssembly は確かめない）")
        if not build.has_wasm_target():
            self.skipTest("wasm32-unknown-unknown がない（WebAssembly は確かめない）")
        wasm = build.build_wasm(copy_firmware=False)
        args = ["node", os.path.join(HERE, "check.mjs"), wasm, BOOT, CHARS]
        if os.path.exists(CART):
            args.append(CART)
        r = subprocess.run(args, capture_output=True)
        self.assertEqual(r.returncode, 0, r.stderr.decode("utf-8", "replace"))
        web = json.loads(r.stdout.decode("utf-8"))
        self.assertTrue(web["round_trip"], "状態を戻して同じ入力で進めた結果が違う（WebAssembly）")
        self.assertEqual(web["bios_version"], [0, 2])
        self.assertIn("印", web["bad_state"])
        self.assertEqual(web["rgba_len"], 256 * 192 * 4)
        self.assertTrue(web["rgba_ok"], "fc85_screen_rgba が fc85_screen の並べ替えになっていない（WebAssembly）")
        for k in ("frame", "screen", "audio", "state_len", "after", "peek", "pc", "midi_ring", "midi_out_bios",
                  "midi_echo", "audio_in_pending", "audio_in", "run_us", "run_us_audio"):
            self.assertEqual(web[k], native[k], f"{k} が C の ABI と WebAssembly で違う")
        self.assertEqual(web["midi_assembled"],
                         [[0x90, 60, 100], [0xF8], [0x90, 62, 90], [0xC1, 5], [0xF0, 0x7E, 0xF7], [0xF2, 0x10, 0x20]])

    def test_samples_are_listed_for_the_page(self):
        """build.py が組んであるサンプルだけを carts/ に写し、題の順に carts.json に載せる（DR-115）。"""
        samples = tempfile.mkdtemp(prefix="fc85-samples-")
        out = tempfile.mkdtemp(prefix="fc85-carts-")

        def put(name, file, data):
            os.makedirs(os.path.join(samples, name, "build"), exist_ok=True)
            with open(os.path.join(samples, name, "build", file), "wb") as f:
                f.write(data)

        def cart(title):
            return b"CART" + bytes(12) + title.ljust(16).encode("ascii") + b"\x4e\x75"

        put("zeta", "zeta.bin", cart("SAMPLE 1"))
        put("alpha", "alpha.bin", cart("SAMPLE 2"))
        put("data", "data.bin", b"\x00" * 64)            # 見出しがない
        put("other", "sfx.bin", cart("SAMPLE 3"))         # 名前と違うファイル
        put("alpha", "alpha-x.bin", cart("SAMPLE 4"))     # <名前>.bin があれば、ほかは載せない
        put("pair", "pair-a.bin", cart("SAMPLE 5"))       # 2 つで 1 組
        put("pair", "pair-b.bin", cart("SAMPLE 5"))
        os.makedirs(os.path.join(samples, "unbuilt"))
        self.assertEqual(build.copy_samples(out, samples), 4)
        with open(os.path.join(out, "carts.json"), encoding="utf-8") as f:
            listed = json.load(f)
        self.assertEqual(listed, [
            {"name": "zeta", "sample": "zeta", "file": "carts/zeta.bin", "title": "SAMPLE 1"},
            {"name": "alpha", "sample": "alpha", "file": "carts/alpha.bin", "title": "SAMPLE 2"},
            {"name": "pair-a", "sample": "pair", "file": "carts/pair-a.bin", "title": "SAMPLE 5"},
            {"name": "pair-b", "sample": "pair", "file": "carts/pair-b.bin", "title": "SAMPLE 5"}])
        self.assertEqual(read(os.path.join(out, "carts", "alpha.bin")), cart("SAMPLE 2"))
        self.assertEqual(sorted(os.listdir(os.path.join(out, "carts"))), ["alpha.bin", "pair-a.bin", "pair-b.bin", "zeta.bin"])
        shutil.rmtree(samples)
        shutil.rmtree(out)

    def test_a_missing_wasm_opt_is_reported(self):
        missing = os.path.join(tempfile.mkdtemp(prefix="fc85-wasm-opt-"), "wasm-opt.exe")
        with self.assertRaises(build.BuildError):
            build.find_wasm_opt(missing)

    def test_header_compiles_as_c99(self):
        tc = m68kgcc.find_toolchain()
        if tc is None:
            self.skipTest("GCC がない（sdk/docs/c.md §02）")
        d = tempfile.mkdtemp(prefix="fc85-header-")
        src = os.path.join(d, "use.c")
        with open(src, "w", encoding="utf-8", newline="\n") as f:
            f.write(USE_C)
        argv = [tc.tool("gcc"), "-std=c99", "-pedantic", "-Wall", "-Wextra", "-Werror", "-fsyntax-only",
                "-ffreestanding", "-nostdinc", "-isystem", m68kgcc.GCC_INCLUDE,
                "-I", tc.path(HEADER_DIR), tc.path(src)]
        try:
            tc.run([(argv, None)])
        except m68kgcc.ToolchainError as e:
            self.fail(f"fc85emu.h が C99 で通らない：{e}")
        finally:
            shutil.rmtree(d, ignore_errors=True)

    def test_libretro_core_exports_the_api(self):
        lib = load_copy(build.build_libretro())
        missing = [n for n in LIBRETRO_API if not hasattr(lib, n)]
        self.assertEqual(missing, [])
        lib.retro_api_version.restype = ctypes.c_uint
        self.assertEqual(lib.retro_api_version(), 1)

        class Info(ctypes.Structure):
            _fields_ = [("library_name", ctypes.c_char_p), ("library_version", ctypes.c_char_p),
                        ("valid_extensions", ctypes.c_char_p), ("need_fullpath", ctypes.c_bool),
                        ("block_extract", ctypes.c_bool)]

        info = Info()
        lib.retro_get_system_info(ctypes.byref(info))
        self.assertEqual(info.library_name, b"fc85")
        self.assertEqual(info.valid_extensions, b"bin")
        self.assertFalse(info.need_fullpath)
        lib.retro_get_region.restype = ctypes.c_uint
        self.assertEqual(lib.retro_get_region(), 0)


class SiteTest(unittest.TestCase):
    """静的に配る頁（DR-144）。頁・build/ のファイル・外のクレートのライセンスの一覧を置き、組んでいない
    サンプルがあれば作らない。前に作った頁でないフォルダは消さない。"""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="fc85-site-")
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)

    def fake_build(self, built, unbuilt=()):
        """サンプル（どれも build.py を持つ）のうち built だけを組んだ build/ を作り、(build, samples) を返す。"""
        samples = os.path.join(self.tmp, "samples")
        out = os.path.join(self.tmp, "build")
        for n in list(built) + list(unbuilt):
            os.makedirs(os.path.join(samples, n, "build"))
            open(os.path.join(samples, n, "build.py"), "w").close()
        for n in built:
            with open(os.path.join(samples, n, "build", n + ".bin"), "wb") as f:
                f.write(b"CART" + bytes(12) + n.upper().ljust(16).encode("ascii") + b"\x4e\x75")
        build.copy_samples(out, samples)
        for f in ("fc85emu.wasm", "boot.bin", "char.bin"):
            with open(os.path.join(out, f), "wb") as fh:
                fh.write(f.encode("ascii"))
        return out, samples

    def test_the_site_has_what_the_page_loads(self):
        if shutil.which("cargo") is None:
            self.skipTest("cargo がない")
        out, samples = self.fake_build(["alpha", "beta"])
        site = os.path.join(self.tmp, "site")
        build.make_site(site, out, samples)
        build.make_site(site, out, samples)      # 前に作った頁は作り直す
        have = {str(p.relative_to(site)).replace(os.sep, "/") for p in pathlib.Path(site).rglob("*") if p.is_file()}
        self.assertEqual(have, {"index.html", "worker.js", "fc85emu.js", "audio.js", "LICENSE.txt", ".nojekyll",
                                "build/fc85emu.wasm", "build/boot.bin", "build/char.bin", "build/carts.json",
                                "build/carts/alpha.bin", "build/carts/beta.bin", "build/third_party.txt"})
        # 頁と Worker が読む同じ所のファイル（./x.js と build/…）は、すべて置いてある
        for name in build.PAGE_FILES:
            text = pathlib.Path(build.HERE, name).read_text(encoding="utf-8")
            for ref in re.findall(r"[\"'`](?:\./)?((?:build/)?[\w-]+\.(?:js|wasm|bin|json|txt))[\"'`]", text):
                if ref.startswith("build/") or ref.endswith(".js"):
                    self.assertIn(ref, have, f"{name} が読む {ref} が頁にない")
        lic = pathlib.Path(site, "build", "third_party.txt").read_text(encoding="utf-8")
        self.assertIn("\nserde ", lic)
        self.assertIn("Apache License", lic)
        self.assertNotIn("fc85-core", lic, "自分のクレートは載せない")

    def test_every_sample_in_the_repository_can_be_listed(self):
        """組んだ像の名前が、一覧に載る形（<名前>.bin か <名前>-*.bin）になっている。手元で組んだ分だけを見る。"""
        for p in pathlib.Path(build.SAMPLES).glob("*/build.py"):
            carts = [f for f in p.parent.glob("build/*.bin") if f.read_bytes()[:4] == build.CART_MAGIC]
            if carts:
                name = p.parent.name
                self.assertTrue([f for f in carts if f.stem == name or f.stem.startswith(name + "-")], name)

    def test_an_unbuilt_sample_stops_the_site(self):
        out, samples = self.fake_build(["alpha"], unbuilt=["gamma"])
        site = os.path.join(self.tmp, "site")
        with self.assertRaisesRegex(build.BuildError, "gamma"):
            build.make_site(site, out, samples)
        self.assertFalse(os.path.exists(site))

    def test_an_unrelated_folder_is_not_removed(self):
        out, samples = self.fake_build(["alpha"])
        site = os.path.join(self.tmp, "site")
        os.makedirs(site)
        pathlib.Path(site, "keep.txt").write_text("x")
        with self.assertRaises(build.BuildError):
            build.make_site(site, out, samples)
        self.assertTrue(os.path.isfile(os.path.join(site, "keep.txt")))


class CompositeBundleTest(unittest.TestCase):
    """コンポジットの鎖のバンドルを取る口（DR-141）。ネットワークには出ない。"""

    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="fc85-composite-")
        self.out = os.path.join(self.dir, "out")

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def bundle_zip(self, file, entries):
        path = os.path.join(self.dir, file)
        with zipfile.ZipFile(path, "w") as z:
            for name, data in entries.items():
                z.writestr(name, data)
        return path, build.sha256_file(path)

    def test_the_release_is_from_the_runtime_commit(self):
        """取るリリースのタグが、crate fc85-composite の依存の rev と同じコミット。"""
        toml = read(os.path.join(build.EMULATOR, "crates", "composite", "Cargo.toml")).decode("utf-8")
        rev = re.search(r'compositesim_rt = \{[^}]*rev = "([0-9a-f]{40})"', toml).group(1)
        self.assertEqual(build.COMPOSITE_TAG, "fc85-" + rev[:7])
        self.assertIn(build.COMPOSITE_DEFAULT, build.COMPOSITE_BUNDLES)
        self.assertTrue(all(re.fullmatch("[0-9a-f]{64}", s) for s in build.COMPOSITE_BUNDLES.values()))

    def test_a_bundle_is_unpacked_after_its_hash_matches(self):
        z, sha = self.bundle_zip("b.zip", {"b/manifest.json": b"{}", "b/data.bin": b"\x01\x02"})
        got = build.fetch_composite("b", zip_path=z, dst_dir=self.out, bundles={"b": sha})
        self.assertEqual(got, os.path.join(self.out, "b"))
        self.assertEqual(read(os.path.join(got, "data.bin")), b"\x01\x02")
        self.assertEqual(sorted(os.listdir(got)), ["data.bin", "manifest.json"])
        # sha256 が合わなければ開かず、前に開いたものも消さない
        with self.assertRaises(build.BuildError):
            build.fetch_composite("b", zip_path=z, dst_dir=self.out, bundles={"b": "0" * 64})
        self.assertEqual(read(os.path.join(got, "manifest.json")), b"{}")
        with self.assertRaises(build.BuildError):
            build.fetch_composite("c", zip_path=z, dst_dir=self.out, bundles={"b": sha})

    def test_unexpected_members_are_refused(self):
        z, sha = self.bundle_zip("e.zip", {"b/manifest.json": b"{}", "b/data.bin": b"",
                                           "b/../evil.txt": b"x"})
        with self.assertRaises(build.BuildError):
            build.fetch_composite("b", zip_path=z, dst_dir=self.out, bundles={"b": sha})
        self.assertFalse(os.path.exists(os.path.join(self.out, "evil.txt")))
        self.assertFalse(os.path.exists(os.path.join(self.out, "b")))

    def test_a_download_is_checked_and_kept(self):
        """url から取った zip を dst_dir に置き、次は sha256 が合えば取り直さない。合わない zip は消す。"""
        src = os.path.join(self.dir, "release")
        os.makedirs(src)
        z, sha = self.bundle_zip(os.path.join("release", "b.zip"), {"b/manifest.json": b"{}", "b/data.bin": b"d"})
        url = pathlib.Path(src).as_uri() + "/"
        build.fetch_composite("b", dst_dir=self.out, bundles={"b": sha}, url=url)
        self.assertEqual(build.sha256_file(os.path.join(self.out, "b.zip")), sha)
        os.remove(z)  # 取りに行けば失敗する
        self.assertTrue(os.path.isdir(build.fetch_composite("b", dst_dir=self.out, bundles={"b": sha}, url=url)))
        shutil.rmtree(self.out)
        with self.assertRaises(build.BuildError):  # 取れない
            build.fetch_composite("b", dst_dir=self.out, bundles={"b": sha}, url=url)
        self.bundle_zip(os.path.join("release", "b.zip"), {"b/manifest.json": b"{}", "b/data.bin": b"other"})
        with self.assertRaises(build.BuildError):  # 中身が変わった
            build.fetch_composite("b", dst_dir=self.out, bundles={"b": sha}, url=url)
        self.assertFalse(os.path.exists(os.path.join(self.out, "b.zip")))


# 見出しのすべての関数を、型の合う引数で呼ぶ（呼ぶだけで、動かさない）
USE_C = r"""
#include "fc85emu.h"

int use(void);

int use(void)
{
    fc85_t *m = fc85_new((const uint8_t *)0, 0, (const uint8_t *)0, 0, FC85_NO_DOC | FC85_DIGITAL_AUDIO);
    uint32_t px[1];
    int16_t pcm[2];
    uint8_t b[2];
    size_t n = 0;
    uint8_t *st;
    char *s;
    int32_t r = 0;
    double fps = fc85_frame_rate();
    (void)fps;
    r += (int32_t)fc85_abi_version() + (int32_t)fc85_audio_rate();
    r += (int32_t)fc85_screen_width(FC85_AREA_VIEW) + (int32_t)fc85_screen_height(FC85_AREA_RASTER);
    (void)fc85_version();
    (void)fc85_last_error();
    r += fc85_load_cart(m, b, sizeof b);
    r += fc85_reset(m);
    r += fc85_set_input(m, FC85_PAD_UP | FC85_PAD_START, 0);
    r += fc85_run_frames(m, 1);
    r += (int32_t)fc85_frame(m);
    r += fc85_screen(m, FC85_AREA_ACTIVE, px, 1);
    r += fc85_screen_rgba(m, FC85_AREA_VIEW, b, sizeof b);
    r += fc85_audio(m, pcm, 1);
    st = fc85_save_state(m, &n);
    r += fc85_load_state(m, st, n);
    fc85_free_bytes(st, n);
    r += fc85_peek(m, FC85_SPACE_CPU, 0x480u, b, 2);
    r += fc85_poke(m, FC85_SPACE_VRAM, 0, b, 2);
    s = fc85_call(m, "{\"method\":\"info\"}");
    fc85_free_string(s);
    st = fc85_alloc(16);
    fc85_dealloc(st, 16);
    fc85_free(m);
    return r + FC85_SPACE_PALETTE + FC85_SPACE_CHAR_ROM + FC85_SPACE_TEMPORAL + FC85_SPACE_DSP_PROG
        + FC85_SPACE_WAVE + FC85_PAD_DOWN + FC85_PAD_LEFT + FC85_PAD_RIGHT + FC85_PAD_A + FC85_PAD_B
        + FC85_PAD_C + FC85_ABI_VERSION;
}
"""


if __name__ == "__main__":
    unittest.main()
