#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-P-2.0
"""FPGA の設計 fc85_hdmi の 1 台の部品（common/fc85_core.v）を Verilator で模擬し、フレームごとの画面の CRC を出す
（板なしでエミュレータと突き合わせる）。

  py hardware/fpga/sim.py [フレーム数]          模擬してフレームごとに 1 行を出す
  py hardware/fpga/sim.py [フレーム数] --emu    エミュレータの例 frame_crc とも突き合わせる
  py hardware/fpga/sim.py [フレーム数] --bus    68000 のバスサイクルを、エミュレータの試験 hostbus_trace の
                                                 記録（筋書き bios）と時刻・待ちまで突き合わせる（Data Fabric
                                                 の port 0・1・9 のアクセスのスロットと値も。DR-246、DR-248）
  --cart <イメージ> でカートリッジを差す（模擬とエミュレータの両方）。--fabtest は試験のカートリッジ sim/fabtest.s
  （Data Fabric の port 0 の 8 bit、port 9 の文字 ROM、文字 ROM の調停、port 1 の ACRTC の DMA）を組んで差す。
  口は既定で 138K 向け（描画の全部、DSP 子基板、Data Fabric、VRAM はブロック RAM）。--t20k で 20K の組立てと同じ。
  --xm で Main RAM と Staging RAM を外の記憶の模型（sim/xm_model.v。乱数の待ち）に置く（138K の DDR3 の形。DR-254）。
  --twin で 2 台（common/fc85_twin.v。設計 fc85_twin_138k と同じ形）を、2 台で 1 つの DDR3 の口
  （tang138k/xm_ddr3.v）と DDR3 の IP の模型（sim/ddr3_model.v）で動かし、台ごとの CRC を出す（DR-255。--bus は
  使えない）。
  --midi は試験のカートリッジ sim/miditest.s（ACIA の送受信）を差し、1 台なら MIDI OUT を MIDI IN に戻す（--twin
  なら 2 台を互いにつないだ線）。--emu では、台ごとに模擬の ACIA が受けた byte を同じ時刻にエミュレータの
  MIDI IN の線に置き（--bus も）、送り終えた byte と時刻もエミュレータと比べる（--twin ではいつも）。
  --cart-b <イメージ> は --twin の 2 台目に差すカートリッジ（なければ --cart と同じ。DR-258）。
  --emu は、本体 DAC が出した値の列も比べる（256 拍のブロックごとの検査値。common/dac_crc.v）。
  --script <ファイル> は、決めた時刻に MIDI IN とベンド点の命令を入れる（1 台だけ。DR-271）。行は「<ms> midi <16 進>…」
  「<ms> clock <BPM> <数>」（MIDI のクロックを等間隔に）「<ms> bend <命令>」。エミュレータを先に回し、命令が効いた時刻を
  模擬に渡す（--emu を含む）。DOC の出力段は、模擬の記録から数え直した値とも比べる（--doclog を含む）。
  --bus も付けると、画面と音の代わりに、バスサイクルをベンドを入れたエミュレータの記録と比べる。
  --charrom <ファイル> は文字 ROM を替える（上演用の文字 ROM など）。
  --bendtest（--twin --pcie と）は、文字 ROM の書き換え（--charrom の中身。組み込むのは元のまま）、2 台へのベンドの設定の書込み、
  2 台目の OUT → 1 台目の IN を切ることを、PC の側から試す（DR-271）。
  --dir <名前> は作業のフォルダを build/sim-<名前> にする（いくつかの模擬を並べて走らせるとき）。

ソースは build.py の fc85_hdmi と同じものを同じ直しで写し、Gowin の部品と HDMI の側は sim/sim_stubs.v に、
SDRAM は模型（sim/sdram_chip.v）に替える。top は sim/fc85_sim.sv（--twin は sim/fc85_twin_sim.sv）。道具は
OSS CAD Suite の Verilator と、PATH の make・g++（Windows では w64devkit など）。組んだものは
hardware/fpga/build/sim。
"""
import argparse
import collections
import concurrent.futures
import os
import re
import subprocess
import sys

import bendregs
from doc_level import levels
import build

SIM = os.path.join(build.BUILD, "sim")
CHARS = None                            # --charrom
REPLACED = {"hardware/fpga/tang20k/pll48.v", "hardware/fpga/tang20k/hdmi_fb.v"}
SOURCES = ([s for s in build.DESIGNS["fc85_hdmi"]["sources"] if s not in REPLACED] +
           ["hardware/fpga/sim/sim_stubs.v", "hardware/fpga/sim/sdram_chip.v", "hardware/fpga/sim/xm_model.v",
            "hardware/fpga/sim/fc85_sim.sv"])
TWIN_SOURCES = SOURCES + ["hardware/fpga/common/rom_share.v", "hardware/fpga/common/midi_retime.v",
                          "hardware/fpga/common/fc85_twin.v",
                          "hardware/fpga/tang138k/xm_ddr3.v",
                          "hardware/fpga/common/pcie_tap.v", "hardware/fpga/common/pcie_app.v",
                          "hardware/fpga/common/pcie_ctl.v", "hardware/fpga/common/pcie_twin.v",
                          "hardware/fpga/sim/pcie_host.sv",
                          "hardware/fpga/common/ntsc_enc.v", "hardware/fpga/common/ntsc_bars.v",
                          "hardware/fpga/common/ntsc_out.v",
                          "hardware/fpga/sim/ddr3_model.v", "hardware/fpga/sim/fc85_twin_sim.sv"]
LEVELS = levels()


def verilator_env():
    e = build.env()
    root = os.environ.get("OSS_CAD_SUITE")
    if root:
        e["VERILATOR_ROOT"] = os.path.join(root, "share", "verilator")
    e.setdefault("PYTHON3", sys.executable)
    return e


def compile_sim(cart=None, t20k=False, xm=False, twin=False, midi=False, cart_b=None, pcie=False, doc=False, bend=False, ntsc=False):
    """写して Verilator で組む。実行ファイルの道と、動かすフォルダを返す。t20k なら、口を 20K の組立てと同じにする
    （描画の CPY・SCPY・APLL、DSP 子基板、Data Fabric を外し、VRAM を SDRAM に置く）。xm なら Main RAM と
    Staging RAM を外の記憶の模型に置く。twin なら 2 台（fc85_twin_sim）を組み、cart_b があれば 2 台目に差す。
    midi なら 1 台の MIDI OUT を MIDI IN に戻す。pcie なら 2 台の画面と音を PCI Express の模型に送り、カートリッジは
    PC の側の模型が DDR3 に入れる（DR-263）。doc なら DOC 子基板を挿す（DR-264）。"""
    src = os.path.join(SIM, "src")
    names = build.stage(TWIN_SOURCES if twin else SOURCES, src)
    build.stage(build.DESIGNS["fc85_hdmi"].get("data", []), src)
    build.make_gen("fc85_hdmi", src)
    if pcie:                            # カートリッジは組み込まず、模型が読むファイルにする
        for image, name in ((cart, "cart_a"), (cart_b or cart, "cart_b")):
            if image:
                write_cart(image, os.path.join(src, name + ".hex"))
        cart = cart_b = None
    roms = build.roms("fc85_twin_138k", cart, cart_b) if twin else build.roms("fc85_hdmi", cart)
    params = [p for p in (build.make_rom(r, src) for r in roms) if p]
    if not cart:
        params.append(("CART_AW", 0))
    if t20k:
        params += build.DESIGNS["fc85_hdmi"].get("params", [])
    if xm:
        params.append(("XM", 1))
    if midi and not twin:
        params.append(("MIDI_LOOP", 1))
    if pcie:
        params.append(("PCIE", 1))
    if ntsc:
        params.append(("NTSC", 1))
    if doc:
        params.append(("DOC", 1))
    if bend:
        params.append(("BEND", 1))
    top = "fc85_twin_sim" if twin else "fc85_sim"
    obj = os.path.join(SIM, "obj_twin" if twin else "obj_dir")
    args = [build.tool("verilator_bin"), "--binary", "--timing", "-j", "0", "--top-module", top,
            "-Wno-fatal", "-Wno-lint", "-Wno-style", "-Wno-TIMESCALEMOD", "-Wno-MULTIDRIVEN",
            # fx68k の unique case はリセットの前の値で当たらないことがある（合成では意味を持たない）
            "--no-assert",
            "--Mdir", obj, "-O3", "-CFLAGS", "-O2", "-MAKEFLAGS", "PYTHON3=" + sys.executable.replace("\\", "/")]
    args += [f"-G{n}={v}" for n, v in params]
    args += names
    log = os.path.join(SIM, "verilator.log")
    with open(log, "w", encoding="utf-8", errors="replace") as f:
        r = subprocess.run(args, stdout=f, stderr=subprocess.STDOUT, env=verilator_env(), cwd=src)
    if r.returncode != 0:
        with open(log, encoding="utf-8", errors="replace") as f:
            raise build.BuildError(f"Verilator が失敗した（{log}）：\n{f.read()[-3000:]}")
    exe = os.path.join(obj, f"V{top}" + (".exe" if os.name == "nt" else ""))
    return exe, src


def write_cart(image, path):
    """カートリッジの像を FF で 1 MB にそろえ、PC から書く語（68000 の語 2k が下 16 bit）の並びにする。"""
    with open(image, "rb") as f:
        b = f.read()
    if len(b) > 0x100000:
        raise build.BuildError(f"カートリッジが 1 MB を超える：{image}")
    b += b"\xff" * (0x100000 - len(b))
    with open(path, "w", encoding="ascii", newline="\n") as f:
        f.writelines("%02x%02x%02x%02x\n" % (b[i + 2], b[i + 3], b[i], b[i + 1]) for i in range(0, len(b), 4))


def run_sim(frames, plus=(), cart=None, t20k=False, xm=False, twin=False, midi=False, cart_b=None, pcie=False,
            doc=False, files=None, extra=None, ntsc=False):
    exe, src = compile_sim(cart, t20k, xm, twin, midi, cart_b, pcie, doc, files is not None, ntsc)
    for fname, text in {**(files or {}), **(extra or {})}.items():
        with open(os.path.join(src, fname), "w", encoding="ascii", newline="\n") as f:
            f.write(text)
    if pcie and cart:
        plus = [*plus, "cart_a", "cart_b"]
    r = subprocess.run([exe, f"+frames={frames}"] + [f"+{p}" for p in plus], cwd=src, env=verilator_env(),
                       capture_output=True,
                       encoding="utf-8", errors="replace")
    # フレームの行（2 台は A・B）と、部品の知らせ（acrtc_bridge.v の同期化の判定点の一致など）
    lines = [ln for ln in r.stdout.splitlines()
             if ln.startswith(("F ", "BEND ", "A F ", "B F ", "P0 F ", "P1 F ", "NG ", "  ", "acrtc_bridge:", "staging_fpga:", "ddr3_model:"))]
    if r.returncode != 0 and not lines:
        raise build.BuildError(f"模擬が失敗した：\n{r.stdout[-2000:]}\n{r.stderr[-2000:]}")
    return lines


def emu_crcs(frames, cart=None, midi_in=None, midi_out=None, dac_out=None, doc=False, doc_log=None, bends=None,
             bends_out=None, adpcm_log=None):
    """エミュレータの例 frame_crc のフレームごとの CRC。midi_in（「68000 のクロック byte」の行のファイル）があれば
    MIDI IN の線に置き、midi_out があれば ACIA が送り終えた byte を同じ形で、dac_out があれば本体 DAC の値の列
    （doc で DOC 子基板を挿したときは DOC の出力の列）のブロックごとの検査値を書かせる。"""
    env = dict(os.environ)
    env.pop("FC85_MIDI_IN", None)
    env.pop("FC85_MIDI_OUT", None)
    env.pop("FC85_DAC_OUT", None)
    env.pop("FC85_DOC", None)
    env.pop("FC85_DOC_LOG", None)
    for k, v in (("FC85_BENDS", bends), ("FC85_BENDS_OUT", bends_out), ("FC85_CHARS", CHARS), ("FC85_ADPCM_LOG", adpcm_log)):
        env.pop(k, None)
        if v:
            env[k] = os.path.abspath(v)
    if doc:
        env["FC85_DOC"] = "1"
    if doc_log:
        env["FC85_DOC_LOG"] = os.path.abspath(doc_log)
    if midi_in:
        env["FC85_MIDI_IN"] = os.path.abspath(midi_in)
    if midi_out:
        env["FC85_MIDI_OUT"] = os.path.abspath(midi_out)
    if dac_out:
        env["FC85_DAC_OUT"] = os.path.abspath(dac_out)
    r = subprocess.run(["cargo", "run", "--release", "-q", "--manifest-path",
                        os.path.join(build.ROOT, "emulator", "Cargo.toml"), "-p", "fc85-api",
                        "--example", "frame_crc", "--", str(frames)] + ([os.path.abspath(cart)] if cart else []),
                       cwd=build.ROOT, capture_output=True, text=True, check=True, env=env)
    return [ln.split()[1] for ln in r.stdout.splitlines() if ln.strip()]


def read_midi(path):
    """模擬の midi.txt を読み、受けた byte（エミュレータの MIDI IN の線に置く 68000 のクロックと byte。スタートを
    見た縁の 1 つ前の縁）と、送り終えた byte（68000 のクロックと byte）の列を返す。"""
    rx, tx = [], []
    with open(path, encoding="utf-8") as f:
        for ln in f:
            p = ln.split()
            if len(p) == 3 and p[0] == "R":
                rx.append((16 * (int(p[1]) - 1), int(p[2], 16)))
            elif len(p) == 3 and p[0] == "T":
                tx.append((16 * int(p[1]), int(p[2], 16)))
    return rx, tx


def write_midi_in(rx, path):
    with open(path, "w", encoding="utf-8") as f:
        for t, b in rx:
            f.write(f"{t} {b:02x}\n")


def compare_midi(tx, emu_out, name=""):
    """模擬が送り終えた byte と時刻を、エミュレータの MIDI OUT（midi_out のファイル）と順に比べる。"""
    emu = []
    with open(emu_out, encoding="utf-8") as f:
        for ln in f:
            p = ln.split()
            if len(p) == 2:
                emu.append((int(p[0]), int(p[1], 16)))
    n = min(len(tx), len(emu))
    bad = [k for k in range(n) if tx[k] != emu[k]]
    print(f"{name + '：' if name else ''}送り終えた MIDI の byte {n}（エミュレータ {len(emu)}、模擬 {len(tx)}）、"
          f"食い違い {len(bad)}" + (f"（最初は {bad[0]} 番目：エミュレータ {emu[bad[0]]}、模擬 {tx[bad[0]]}）"
                                   if bad else ""))
    return n, len(bad)


def compare_dac(lines, emu_dac, name="", what="本体 DAC"):
    """模擬のフレームの行の D（本体 DAC の値の列の、終わったブロックの数と最後のブロックの検査値）を、エミュレータの
    列（dac_out のファイル。n 行目が n 番目のブロック）と比べる。"""
    with open(emu_dac, encoding="utf-8") as f:
        emu = ["00000000"] + f.read().split()
    hdl = [(int(m.group(1)), m.group(2)) for m in (re.search(r" D (\d+) ([0-9a-f]{8})$", ln) for ln in lines) if m]
    same = sum(1 for n, c in hdl if n < len(emu) and emu[n] == c)
    print(f"{name + '：' if name else ''}{what} の値の列が一致したフレーム：{same}/{len(hdl)}"
          f"（{hdl[-1][0] if hdl else 0} ブロックまで）")
    return same, len(hdl)


def compare_doclog(emu_path, hdl_path):
    """DOC のサイクルごとの SIG・CSTRB・CA を順に比べ、最初に違う所を出す。"""
    with open(emu_path, encoding="ascii") as f:
        a = f.read().splitlines()
    with open(hdl_path, encoding="ascii") as f:
        b = [" ".join(ln.split()[:3]) for ln in f]
    n = min(len(a), len(b))
    k = next((i for i in range(n) if a[i] != b[i]), None)
    print(f"比べた DOC のサイクル {n}（エミュレータ {len(a)}、模擬 {len(b)}）" +
          ("、すべて同じ" if k is None else f"、最初に違うのは {k} 番目\n  エミュレータ {a[max(0, k - 2):k + 6]}\n"
           f"  模擬 {b[max(0, k - 2):k + 6]}"))
    if k is not None:
        bad = [i for i in range(n) if a[i] != b[i]]
        print(f"  違うサイクル {len(bad)}（{100 * len(bad) / n:.3f} %）、最後は {bad[-1]} 番目")


def compare_adplog(emu_path, hdl_path):
    """MSM5205 の値の列（変わるたびに 1 行）を比べる。模擬の側が短いので、その長さまで。"""
    with open(emu_path, encoding="ascii") as f:
        a = f.read().split()
    with open(hdl_path, encoding="ascii") as f:
        b = f.read().split()
    n = min(len(a), len(b))
    k = next((i for i in range(n) if a[i] != b[i]), None)
    print(f"比べた MSM5205 の値 {n}（エミュレータ {len(a)}、模擬 {len(b)}）、" +
          ("すべて同じ" if k is None else f"最初に違うのは {k} 番目：エミュレータ {a[k:k + 6]}、模擬 {b[k:k + 6]}"))


def read_script(path):
    """--script のファイル：（MIDI IN の線に置く 68000 のクロックと byte、ベンドの 68000 のクロックと命令）。"""
    midi, bends = [], []
    with open(path, encoding="utf-8") as f:
        for ln in f:
            p = ln.split("#")[0].split(None, 2)
            if not p:
                continue
            at = float(p[0]) * 8000
            if p[1] == "midi":
                midi += [(at + 2560 * k, int(b, 16)) for k, b in enumerate(p[2].split())]
            elif p[1] == "clock":
                bpm, count = p[2].split()
                midi += [(at + k * 8e6 * 60 / 24 / float(bpm), 0xF8) for k in range(int(count))]
            elif p[1] == "bend":
                bends.append((int(at), p[2].strip()))
            else:
                raise build.BuildError(f"--script の行が読めない：{ln}")
    # 線は 1 byte に 2,560 クロック（31,250 bit/s）かかる。重なったら後ろへずらす。縁（16 クロック）にそろえる
    out, free = [], 0
    for at, b in sorted(midi, key=lambda x: x[0]):
        t = max(16 * round(at / 16), free)
        out.append((t, b))
        free = t + 2560
    return out, sorted(bends, key=lambda x: x[0])


def bend_writes(path, level=False):
    """エミュレータが書いた「時刻 命令」の行から、模擬の bends.txt（時刻、番地、値）と、時刻ごとの設定を作る。"""
    b, was, rows, states = bendregs.Bends(), bendregs.Bends().regs(), [], []
    if level:                                       # 音量の特性で数える bit は、設定と一緒に立てておく
        rows.append("0 2 8\n")
        was[2] |= 8
    with open(path, encoding="utf-8") as f:
        for ln in f:
            at, cmd = ln.rstrip("\n").split(" ", 1)
            if cmd.split()[0] != "dram":        # 記憶の崩れの温度と個体は、板にない（--script では dram temp -20 で止める）
                b.command(cmd)
            now = b.regs()
            now[2] |= 8 if level else 0
            rows += [f"{at} {k:x} {v:x}\n" for k, v in now.items() if was[k] != v]
            was = now
            states.append((int(at), dict(now)))
    return "".join(rows), states


def check_mix(path, bends):
    """模擬の doclog.txt の、S/H の L・R の和を、SIG・CA・音量と、線の設定から数え直して比べる。替えたチャネルと
    片側の配線は記録のものを使い、bends のどれかの設定と合うことを見る（浮かせた CA は、どちらの値でもよい）。"""
    maps = {(r[3], r[2] & 1) for _, r in bends} | {(0x3210, 0)}

    def routes(m, ca):
        outs = [0]
        for k in range(4):
            s = m >> (4 * k) & 15
            bits = (0, 1) if s == bendregs.OPEN else ((ca >> s) & 1,) if s < 8 else (s - 8,)
            outs = [o | x << k for o in outs for x in bits]
        return outs

    ch, n, bad, n_lev, used = [0] * 16, 0, 0, 0, collections.Counter()
    with open(path, encoding="ascii") as f:
        for ln in f:
            p = ln.split()
            sig, stb, ca, vol, sl, sr = int(p[0]), p[1] == "1", int(p[2], 16), int(p[3]), int(p[4]), int(p[5])
            to, one, lev, wav = int(p[6], 16), int(p[7]), int(p[8]), int(p[9])
            n += 1
            if not stb:
                ok = sum(ch[0::2]) == sl and sum(ch[1::2]) == sr
            else:
                ok = False
                if lev:
                    ch[to] = (wav + 128 * one) * LEVELS[vol] >> 8 + one
                else:
                    ch[to] = (sig + 128 * vol) >> 1 if one else sig
                n_lev += lev
                if wav * vol != sig:
                    bad += 1
                if sum(ch[0::2]) == sl and sum(ch[1::2]) == sr:
                    for m in sorted(maps, key=lambda x: -used[x]):
                        if m[1] == one and to in routes(m[0], ca):
                            ok = True
                            used[m] += 1
                            break
            if not ok:
                bad += 1
                if bad <= 5:
                    print(f"  S/H の和が合わない：{n} 番目 {ln.strip()}")
                if bad > 100:
                    break
    print(f"S/H の和を数え直した DOC のサイクル {n}、食い違い {bad}（使った設定："
          + "、".join(f"docca {m:04x} {'one' if o else 'both'} × {c}" for (m, o), c in used.most_common())
          + f"。音量の特性で数えた {n_lev}）")


def emu_bus_trace(frames, cart=None, midi_in=None, doc=False, bends=None, bends_out=None):
    """エミュレータの試験 hostbus_trace を回し、筋書き bios の記録の道を返す（数秒）。bios は模擬より 1 フレーム
    長く記録する（FPGA のフレーム n はエミュレータのフレーム n−1）。cart があれば、bios でカートリッジを差す。
    midi_in があれば、その byte を MIDI IN の線に置く。doc なら DOC 子基板を挿す。"""
    out = os.path.join(SIM, "htrace")
    os.makedirs(out, exist_ok=True)
    env = dict(os.environ, FC85_HOSTBUS_TRACE=out, FC85_HOSTBUS_BIOS_FRAMES=str(frames + 1))
    env.pop("FC85_HOSTBUS_QUICK", None)
    env.pop("FC85_HOSTBUS_BIOS_CART", None)
    env.pop("FC85_HOSTBUS_BIOS_MIDI", None)
    env.pop("FC85_HOSTBUS_BIOS_DOC", None)
    for k, v in (("FC85_HOSTBUS_BIOS_BENDS", bends), ("FC85_HOSTBUS_BIOS_BENDS_OUT", bends_out),
                 ("FC85_HOSTBUS_BIOS_CHARS", CHARS)):
        env.pop(k, None)
        if v:
            env[k] = os.path.abspath(v)
    if doc:
        env["FC85_HOSTBUS_BIOS_DOC"] = "1"
    if cart:
        env["FC85_HOSTBUS_BIOS_CART"] = os.path.abspath(cart)
    if midi_in:
        env["FC85_HOSTBUS_BIOS_MIDI"] = os.path.abspath(midi_in)
    subprocess.run(["cargo", "test", "--release", "-q", "-p", "fc85-board", "--test", "hostbus_trace"],
                   cwd=os.path.join(build.ROOT, "emulator"), env=env, check=True, capture_output=True)
    return os.path.join(out, "bios.trace")


def read_cycles(path, hdl):
    """C の行を読む。エミュレータは `C at 番地 FC DS RW 種類 待ち データ`、模擬は `C at 番地 DS RW 種類 立上りの数`
    （AS が Low の間の CPU の立上り。待ちはそれから 2 を引く）。"""
    out = []
    with open(path, encoding="utf-8") as f:
        for ln in f:
            p = ln.split()
            if not p or p[0] != "C":
                continue
            if hdl:
                out.append(dict(at=int(p[1]), addr=int(p[2], 16), ds=int(p[3]), rw=int(p[4]), kind=p[5],
                                n=int(p[6]) - 2))
            else:
                out.append(dict(at=int(p[1]), addr=int(p[2], 16), ds=int(p[4]), rw=int(p[5]), kind=p[6],
                                n=int(p[7])))
    if hdl:
        # 電源投入のリセットの間の名残を飛ばし、最初の 0 番地の読出しにそろえる
        out = out[next(i for i, c in enumerate(out) if c["addr"] == 0 and c["rw"] == 1):]
    return out


def compare_bus(emu_path, hdl_path, show=20):
    """バスサイクルを順に比べ、時刻（最初のサイクルからの CPU クロック）と待ちの違いを出す。番地は A0 を
    除き、DS（3 は語、2 は UDS、1 は LDS）と合わせて比べる（模擬の側は A0 を出さない）。隣り合う 2 つの入れ替え
    は数えて続ける。比べた数を返す。"""
    a, b = read_cycles(emu_path, False), read_cycles(hdl_path, True)

    def key(c):
        return (c["addr"] & ~1, c["ds"], c["rw"], c["kind"].replace("T", "D"))      # T はブリッジの時間切れの DTACK

    a0, b0 = a[0]["at"], b[0]["at"]
    drift, shown, swaps, waits = 0, 0, [], collections.Counter()
    k = -1
    for k, (x, y) in enumerate(zip(a, b)):
        if key(x) != key(y):
            if k + 1 < min(len(a), len(b)) and key(x) == key(b[k + 1]) and key(a[k + 1]) == key(y):
                swaps.append(k)
            elif not (swaps and swaps[-1] == k - 1):
                def show_cycle(c):
                    return f"{c['addr']:06X} RW {c['rw']} {c['kind']} 待ち {c['n']}"
                print(f"列が分かれた：{k} 番目 エミュレータ {show_cycle(x)}、模擬 {show_cycle(y)}")
                k -= 1
                break
        if x["kind"] == "D" and x["n"] != y["n"]:
            waits[(x["addr"] >> 16, x["rw"], x["n"], y["n"])] += 1
        d = (y["at"] - b0) - (x["at"] - a0)
        if d != drift:
            if shown < show:
                print(f"  {k} 番目 {x['addr']:06X} RW {x['rw']} {x['kind']} 待ち {x['n']}／{y['n']}：時刻の差 {drift} → {d}")
            shown += 1
            drift = d
    print(f"比べたバスサイクル {k + 1}（エミュレータ {len(a)}、模擬 {len(b)}）、時刻の差が変わった所 {shown}、"
          f"入れ替え {len(swaps)}")
    for (hi, rw, n1, n2), c in waits.most_common(10):
        print(f"  待ちの違い：番地 {hi:02X}xxxx RW {rw} エミュレータ {n1} 模擬 {n2} × {c}")
    return k + 1


def read_fab(path, tag="F"):
    """F の行（Data Fabric の port 0・9 のアクセスのスロット）か G の行（port 1）を読む。"""
    out = []
    with open(path, encoding="utf-8") as f:
        for ln in f:
            p = ln.split()
            if p and p[0] == tag:
                out.append(dict(slot=int(p[1]), port=int(p[2]), rd=int(p[3]), addr=int(p[4], 16), word=int(p[5]),
                                done=int(p[6]), data=int(p[7], 16)))
    return out


def compare_fab(emu_path, hdl_path, show=10, tag="F"):
    """Fabric の port 0・9（tag F）か port 1（tag G。記録は .fab1）のアクセスを順に比べる（スロット、ポート、向き、
    番地、幅、終わり、データ。データは終わったスロットだけで、8 bit は下位バイト。DR-246、DR-248）。比べた数を
    返す。"""
    if not os.path.exists(emu_path):
        return 0
    a, b = read_fab(emu_path, tag), read_fab(hdl_path, tag)
    what = "port 1" if tag == "G" else "port 0・9"
    bad = 0
    n = min(len(a), len(b))
    for k in range(n):
        x, y = a[k], b[k]
        same = all(x[f] == y[f] for f in ("slot", "port", "rd", "addr", "word", "done"))
        if same and x["done"]:
            m = 0xFFFF if x["word"] else 0xFF
            same = (x["data"] & m) == (y["data"] & m)
        if not same:
            bad += 1
            if bad <= show:
                print(f"  Fabric の {what} の {k} 番目：エミュレータ {x}、模擬 {y}")
    print(f"比べた Fabric の {what} のスロット {n}（エミュレータ {len(a)}、模擬 {len(b)}）、食い違い {bad}")
    return n


def build_test_cart(name):
    """試験のカートリッジ sim/<name>.s（fabtest は DR-246、miditest は ACIA）を組み、像の道を返す。"""
    sys.path.insert(0, os.path.join(build.ROOT, "sdk", "m68kasm"))
    from m68kasm import Assembler
    asm = Assembler(include_dirs=[os.path.join(build.ROOT, "sdk", "include")], base=0x400000, fill=0xFF)
    image = asm.assemble_file(os.path.join(build.HERE, "sim", name + ".s"))
    os.makedirs(SIM, exist_ok=True)
    out = os.path.join(SIM, name + ".bin")
    with open(out, "wb") as f:
        f.write(image)
    return out


BENDTEST = {
    "A": {"clock": "clock doc 5000000", "adp": "clock adpcm 200000", "sig": "sig one", "bus": "docbus A3=A4,A4=A3,D7=Z"},
    "B": {"clock": "clock doc 9000000", "ca": "docca CA0=1,CA2=CA1", "adp": "adpcm D3=0,RESET=D0", "f": "fifo dsp_in empty=1",
          "ch": "char A14=1,A1=A2,A2=A1,D0=Z"},
}


def bendtest_bends(tag):
    b = bendregs.Bends()
    b.command("mode bend")
    for c in BENDTEST[tag].values():
        b.command(c)
    return b.regs()


def bendtest_files():
    """--bendtest の入力：書き換える文字 ROM と、2 台のベンドの設定（BAR0 の番地と値）。"""
    with open(CHARS, "rb") as f:
        rom = f.read()
    return {"rom_new.hex": "".join(f"{b:02x}\n" for b in rom),
            "pbends.txt": "".join(f"{base + 4 * k:x} {v:x}\n" for tag, base in (("A", 0x80), ("B", 0xC0))
                                  for k, v in bendtest_bends(tag).items()),
            "pfactory.txt": "".join(f"{base + 4 * k:x} {v:x}\n" for base in (0x80, 0xC0)
                                    for k, v in bendregs.Bends().regs().items())}


def bendtest_want():
    """BEND の行の値の並びにする。"""
    return {tag: bendtest_row(bendtest_bends(tag)) for tag in "AB"}


def bendtest_row(r):
    return [r[0], r[1], r[2], r[3], r[4], r[5], r[6], r[7] | r[8] << 30 | r[9] << 60, r[10]]


def run_script(a):
    """--script：エミュレータを先に回し、ベンドが効いた時刻に、模擬の回路の設定を替える。"""
    os.makedirs(SIM, exist_ok=True)
    at = {k: os.path.join(SIM, "script_" + k + ".txt") for k in ("midi", "bends", "applied", "sent", "dac", "doclog", "adplog")}
    midi, bends = read_script(a.script)
    write_midi_in(midi, at["midi"])
    with open(at["bends"], "w", encoding="utf-8", newline="\n") as f:
        f.writelines(f"{t} {c}\n" for t, c in [(0, "mode bend")] + bends)
    if a.bus:
        trace = emu_bus_trace(a.frames, a.cart, at["midi"], a.doc, at["bends"], at["applied"])
    else:
        emu = emu_crcs(a.frames + 60, a.cart, at["midi"], at["sent"], at["dac"], a.doc,
                       at["doclog"] if a.doc else None, at["bends"], at["applied"], at["adplog"])
    rows, states = bend_writes(at["applied"], a.level)
    files = {"bends.txt": rows, "midi_rx.txt": "".join(f"{t // 16} {b:02x}\n" for t, b in midi)}
    try:
        lines = run_sim(a.frames, ["midilog", "midirx", "bends", "adplog"] + (["btrace"] if a.bus else []) + (["doclog"] if a.doc else []) +
                        (["dsplog"] if a.dsplog else []), a.cart, xm=a.xm, doc=a.doc, files=files)
    except build.BuildError as e:
        print(e, file=sys.stderr)
        return 1
    for ln in lines[-6:]:
        print(ln)
    if a.bus:
        hdl = os.path.join(SIM, "src", "btrace.txt")
        compare_bus(trace, hdl)
        compare_fab(os.path.splitext(trace)[0] + ".fab", hdl)
        return 0
    hdl = [ln.split()[3] for ln in lines if ln.startswith("F ")]
    bad = [i + 1 for i, c in enumerate(hdl) if emu[i] != c]
    print(f"エミュレータの CRC と一致したフレーム：{len(hdl) - len(bad)}/{len(hdl)}" +
          (f"（違うのは {bad[:12]}{' …' if len(bad) > 12 else ''}）" if bad else ""))
    compare_dac([ln for ln in lines if ln.startswith("F ")], at["dac"], "", "DOC" if a.doc else "本体 DAC")
    if a.doc:
        compare_doclog(at["doclog"], os.path.join(SIM, "src", "doclog.txt"))
        check_mix(os.path.join(SIM, "src", "doclog.txt"), states)
    compare_adplog(at["adplog"], os.path.join(SIM, "src", "adplog.txt"))
    rx, tx = read_midi(os.path.join(SIM, "src", "midi.txt"))
    late = [k for k, (x, y) in enumerate(zip(rx, midi)) if x != y]
    print(f"MIDI IN の byte {len(rx)}/{len(midi)}、時刻か値の違うもの {len(late)}" +
          (f"（最初は {late[0]} 番目：{midi[late[0]]} → {rx[late[0]]}）" if late else ""))
    compare_midi(tx, at["sent"])
    return 0


def main(argv=None):
    global SIM, CHARS
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("frames", nargs="?", type=int, default=10)
    ap.add_argument("--emu", action="store_true", help="エミュレータとも突き合わせる")
    ap.add_argument("--vlog", action="store_true", help="描画が VRAM に書いた語を build/sim/src/vlog.txt に出す")
    ap.add_argument("--btrace", action="store_true", help="68000 のバスサイクルを build/sim/src/btrace.txt に出す")
    ap.add_argument("--dsplog", action="store_true",
                    help="DSP のポートの読み書きと本体 DAC の値を build/sim/src/dsplog.txt に出す")
    ap.add_argument("--bus", action="store_true", help="バスサイクルをエミュレータの記録と突き合わせる（--btrace を含む）")
    ap.add_argument("--cart", help="カートリッジのイメージを差す（例 sdk/samples/video/build/video.bin）")
    ap.add_argument("--t20k", action="store_true",
                    help="20K の組立てと同じ口で組む（CPY・SCPY・APLL、DSP、Fabric、ADPCM、Temporal なし、VRAM は SDRAM）")
    ap.add_argument("--xm", action="store_true", help="Main RAM と Staging RAM を外の記憶の模型に置く（DR-254）")
    ap.add_argument("--fabtest", action="store_true",
                    help="試験のカートリッジ sim/fabtest.s（Fabric の port 0・1・9 と文字 ROM の調停）を差す")
    ap.add_argument("--twin", action="store_true",
                    help="2 台（fc85_twin）を 1 つの DDR3 の口と IP の模型で動かす（DR-255）")
    ap.add_argument("--midi", action="store_true",
                    help="試験のカートリッジ sim/miditest.s（ACIA の送受信）を差し、MIDI OUT を MIDI IN に戻す")
    ap.add_argument("--doc", action="store_true",
                    help="DOC 子基板を挿す（DR-264。--emu は本体 DAC の代わりに DOC の出力の列を比べる）")
    ap.add_argument("--level", action="store_true", help="--script で、DOC の音量を ES5503 の特性で数える（DR-274。DOC の値はエミュレータのデジタルの和と合わなくなる）")
    ap.add_argument("--doclog", action="store_true",
                    help="DOC のサイクルごとの SIG・CSTRB・CA を build/sim/src/doclog.txt に出す（1 台だけ。--emu は最初に違う所も出す）")
    ap.add_argument("--doctest", action="store_true",
                    help="試験のカートリッジ sim/doctest.s（DOC の port 2・レジスタ・割込み）を差す（--doc を含む）")
    ap.add_argument("--cart-b", help="--twin の 2 台目に差すイメージ（なければ --cart と同じ）")
    ap.add_argument("--pcie", action="store_true",
                    help="--twin の画面と音を PCI Express で PC の側の模型に送り、着いた画面の CRC を数え直す（DR-262）")
    ap.add_argument("--ntsc", action="store_true",
                    help="--twin で、NTSC の出力（common/ntsc_out.v）の DDR3 の読みを 2 台と競わせる")
    ap.add_argument("--pcmidi", action="store_true", help="--pcie で、PC の側から 2 台目の MIDI IN に送る（DR-263）")
    ap.add_argument("--boot", type=int, help="--pcie で、カートリッジを入れる前に動かす時間（µs。既定 3000）")
    ap.add_argument("--adptest", action="store_true",
                    help="試験のカートリッジ sim/adptest.s（MSM5205 と文字 ROM。DR-271）を差す")
    ap.add_argument("--script", help="決めた時刻に MIDI IN とベンド点の命令を入れる（1 台だけ。DR-271）")
    ap.add_argument("--bendtest", action="store_true", help="--pcie で、文字 ROM・ベンドの設定・MIDI の切離しを試す")
    ap.add_argument("--pcin", help="--pcie で、PC の側から 1 台目の MIDI IN に送る byte（行は「放してからの µs byte」）")
    ap.add_argument("--charrom", help="文字 ROM のイメージを替える")
    ap.add_argument("--dir", help="作業のフォルダを build/sim-<名前> にする（並べて走らせるとき）")
    a = ap.parse_args(argv)
    if a.dir:
        SIM = os.path.join(build.BUILD, "sim-" + a.dir)
    if a.cart_b and not a.twin:
        ap.error("--cart-b は --twin と使う")
    if a.pcie and not a.twin:
        ap.error("--pcie は --twin と使う")
    if a.twin and (a.bus or a.btrace or a.vlog or a.t20k or a.xm):
        ap.error("--twin は --bus・--btrace・--vlog・--t20k・--xm と使えない")
    if a.fabtest and a.midi:
        ap.error("--fabtest と --midi は一緒に使えない")
    if a.charrom:
        CHARS = os.path.abspath(a.charrom)
        if not a.bendtest:
            build.ROM_CHAR["src"] = CHARS
    if a.bendtest and not (a.pcie and a.charrom):
        ap.error("--bendtest は --pcie と --charrom が要る")
    if a.script and (a.twin or a.midi or a.t20k):
        ap.error("--script は 1 台だけで、--midi・--t20k と使えない")
    if a.fabtest:
        a.cart = build_test_cart("fabtest")
    if a.midi:
        a.cart = build_test_cart("miditest")
    if a.adptest:
        a.cart = build_test_cart("adptest")
    if a.doctest:
        a.cart = build_test_cart("doctest")
        a.doc = True
    if a.script:
        return run_script(a)
    midi = a.midi or a.twin             # ACIA の線の記録を取り、エミュレータに渡す
    files = bendtest_files() if a.bendtest else {}
    if a.pcin:
        with open(a.pcin, encoding="utf-8") as f:
            files["pcin.txt"] = f.read()
    try:
        lines = run_sim(a.frames, (["vlog"] if a.vlog else []) + (["btrace"] if a.btrace or a.bus else []) +
                        (["midilog"] if midi else []) + (["dsplog"] if a.dsplog else []) + (["doclog"] if a.doclog else []) +
                        (["pcmidi"] if a.pcmidi else []) + ([f"boot={a.boot}"] if a.boot is not None else []) +
                        (["romload", "cut", "pbends"] if a.bendtest else []) + (["pcin"] if a.pcin else []), a.cart, a.t20k, a.xm, a.twin, a.midi,
                        a.cart_b, a.pcie, a.doc, extra=files, ntsc=a.ntsc)
    except build.BuildError as e:
        print(e, file=sys.stderr)
        return 1
    for ln in lines:
        print(ln)
    if a.pcie:
        for k, name in enumerate(("1 台目", "2 台目")):
            got = [ln.split()[4:6] for ln in lines if ln.startswith(f"P{k} F ")]
            print(f"{name}：PC に着いて CRC が合ったフレーム：{sum(x == y for x, y in got)}/{len(got)}")
        # PC の記憶の 1 MB（pcie_win/fc85pci_view の file で読める）
        with open(os.path.join(SIM, "src", "pcie_mem.hex"), encoding="ascii") as f:
            words = [int(w, 16) for ln in f for w in ln.split() if not ln.startswith(("//", "@"))]
        with open(os.path.join(SIM, "pcie_mem.bin"), "wb") as f:
            f.write(b"".join(w.to_bytes(4, "little") for w in words))
    # 台ごと：（フレームの行の頭、名前、模擬の MIDI の記録とエミュレータの記録のファイルの名前、カートリッジ）
    units = ((("A F ", "1 台目", "midi_a", a.cart), ("B F ", "2 台目", "midi_b", a.cart_b or a.cart)) if a.twin
             else (("F ", "", "midi", a.cart),))
    midi_in = {}
    for _, _, m, _ in units:
        if midi:
            rx, tx = read_midi(os.path.join(SIM, "src", m + ".txt"))
            midi_in[m] = (os.path.join(SIM, m + "_in.txt"), tx)
            write_midi_in(rx, midi_in[m][0])
    if a.bendtest:
        want = bendtest_want()
        for tag in "AB":
            got = [[int(x, 2 if i == 2 else 16) for i, x in enumerate(ln.split()[2:])]
                   for ln in lines if ln.startswith(f"BEND {tag} ")]
            ok = got == [want[tag], bendtest_row(bendregs.Bends().regs())]
            print(f"{'  ' if ok else 'NG '}ベンドの設定が {tag} の台に着き、工場出荷に戻った：{ok}")
        rx, tx = read_midi(os.path.join(SIM, "src", "midi_a.txt")), read_midi(os.path.join(SIM, "src", "midi_b.txt"))
        ab = [b for _, b in rx[1]][:len(tx[0])] == [b for _, b in tx[0]] and len(rx[1]) - len(tx[0]) <= 2
        pcs = [int(ln.split()[1], 16) for ln in files.get("pcin.txt", "").splitlines() if ln.strip()]
        sent = len(pcs)
        same = [b for _, b in rx[0]] == pcs[:len(rx[0])]
        print(f"{'  ' if ab else 'NG '}A の OUT {len(rx[1])} byte → B の IN {len(tx[0])} byte：{ab}")
        print(f"{'  ' if same else 'NG '}A の IN {len(rx[0])} byte（PC から {sent}）が送った順のまま：{same}、B の OUT {len(tx[1])} byte は A に戻らない")
    if a.pcie:
        # 台の MIDI OUT が、1 byte も欠けずに PC に着いたか（終わりぎわの 2 byte は届く途中のことがある）
        for m, name in (("midi_a", "1 台目"), ("midi_b", "2 台目")):
            with open(os.path.join(SIM, "src", "pc" + m + ".txt"), encoding="ascii") as f:
                pc = f.read().split()
            sent = ["%02x" % b for _, b in midi_in[m][1]]
            ok = pc == sent[:len(pc)] and len(sent) - len(pc) <= 2
            print(f"{'  ' if ok else 'NG '}{name}：MIDI OUT が PC に着いた byte：{len(pc)}/{len(sent)}")
    if a.emu:
        def emulate(unit):
            _, _, m, cart = unit
            return emu_crcs(a.frames + 60, cart, midi_in[m][0] if midi else None,
                            os.path.join(SIM, m + "_out.txt") if midi else None, os.path.join(SIM, m + "_dac.txt"),
                            a.doc, os.path.join(SIM, "doclog_emu.txt") if a.doclog else None)

        with concurrent.futures.ThreadPoolExecutor() as pool:
            emus = list(pool.map(emulate, units))
        for (tag, name, m, _), emu in zip(units, emus):
            hdl = [ln[len(tag):].split()[2] for ln in lines if ln.startswith(tag)]
            # FPGA のフレーム n（1 から）の CRC は、エミュレータのフレーム n−1（0 から）のもの
            same = [i for i, c in enumerate(hdl) if i < len(emu) and emu[i] == c]
            bad = next((i for i, c in enumerate(hdl) if i >= len(emu) or emu[i] != c), None)
            print(f"{name + '：' if name else ''}エミュレータの CRC と一致したフレーム：{len(same)}/{len(hdl)}" +
                  (f"（最初に違うのは FPGA のフレーム {bad + 1}）" if bad is not None else ""))
            compare_dac([ln for ln in lines if ln.startswith(tag)], os.path.join(SIM, m + "_dac.txt"), name,
                        "DOC" if a.doc else "本体 DAC")
            if a.doclog:
                compare_doclog(os.path.join(SIM, "doclog_emu.txt"), os.path.join(SIM, "src", "doclog.txt"))
            if midi:
                compare_midi(midi_in[m][1], os.path.join(SIM, m + "_out.txt"), name)
    if a.bus:
        emu = emu_bus_trace(a.frames, a.cart, midi_in["midi"][0] if a.midi else None, a.doc)
        hdl = os.path.join(SIM, "src", "btrace.txt")
        compare_bus(emu, hdl)
        compare_fab(emu[:-len(".trace")] + ".fab", hdl)
        compare_fab(emu[:-len(".trace")] + ".fab1", hdl, tag="G")
    return 0


if __name__ == "__main__":
    sys.exit(main())
