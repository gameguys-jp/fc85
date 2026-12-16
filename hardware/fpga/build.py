#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-P-2.0
"""FPGA の設計を組む（Yosys＋slang → nextpnr-himbaechel → gowin_pack）。書込みは openFPGALoader。

  py hardware/fpga/build.py <設計>              組んで hardware/fpga/build/<設計>/<設計>.fs を作る
  py hardware/fpga/build.py <設計> --load       組んで SRAM に書く（電源を切ると消える）
  py hardware/fpga/build.py <設計> --flash      組んで内蔵の flash に書く
  py hardware/fpga/build.py <設計> --synth      合成だけ（使う量を見る）

設計は DESIGNS の名前。ソースと読み込むデータ（.mem）は、外部のコードの直し（PATCHES）をかけて
build/<設計>/src に写してから、そこで合成する。道具は環境変数 OSS_CAD_SUITE（OSS CAD Suite の根）の bin、
なければ PATH から探す。Python 3 の標準ライブラリだけで書く。
"""
import argparse
import json
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
BUILD = os.path.join(HERE, "build")

BOARDS = {
    "tang20k": {
        "device": "GW2AR-LV18QN88C8/I7",
        "family": "GW2A-18C",
        "yosys_family": "gw2a",
        "cst": "hardware/fpga/tang20k/tang20k.cst",
        "loader": "tangnano20k",
    },
}

FX68K = ["third_party/fx68k/fx68k.sv", "third_party/fx68k/fx68kAlu.sv", "third_party/fx68k/uaddrPla.sv"]
FX68K_DATA = ["third_party/fx68k/microrom.mem", "third_party/fx68k/nanorom.mem"]

# ROM のイメージを $readmemh の形にして写す。width は語の bit 数。param があれば、FF でない最後の語までが入る
# 2 の冪の語数に切り、その番地の幅を top の parameter に渡す（残りは HDL が FF を読ませる）
ROM_BOOT = {"src": "firmware/boot/build/boot.bin", "hex": "boot_rom.hex", "width": 16, "param": "ROM_AW",
            "make": "py firmware/boot/build.py"}
ROM_CHAR = {"src": "firmware/charrom/build/char.bin", "hex": "char_rom.hex", "width": 8,
            "make": "py firmware/charrom/build.py"}


def cart_rom(path):
    """カートリッジのイメージ（--cart）。リポジトリの根からの道か、絶対の道。"""
    return {"src": path, "hex": "cart_rom.hex", "width": 16, "param": "CART_AW", "make": "サンプルの build.py"}


def temporal_power_on():
    """Temporal RAM の電源投入時の中身（エミュレータ board/src/ports.rs の power_on_pattern と同じ。16 bit の LFSR の
    下位 8 bit）[P]。$readmemh の行。"""
    x, out = 0x1985, []
    for _ in range(0x10000):
        b = x & 1
        x >>= 1
        if b:
            x ^= 0xB400
        out.append(f"{x & 0xFF:02x}")
    return "\n".join(out) + "\n"


# 生成して置くデータ（名前と、中身を返す関数）
GEN_TEMPORAL = {"temporal0.hex": temporal_power_on}

DESIGNS = {
    # HDMI に試験の絵を出す（720×480p）
    "hdmi_test": {
        "board": "tang20k",
        "top": "hdmi_test",
        "sources": ["hardware/fpga/common/tmds_encoder.v", "hardware/fpga/common/uart_tx.v",
                    "hardware/fpga/common/status_uart.v", "hardware/fpga/tang20k/hdmi_test.v"],
    },
    # 中の SDRAM を書いて読み返す
    "sdram_test": {
        "board": "tang20k",
        "top": "sdram_test",
        "sources": ["hardware/fpga/common/uart_tx.v", "hardware/fpga/common/status_uart.v",
                    "hardware/fpga/common/sdram.v", "hardware/fpga/tang20k/pll48.v",
                    "hardware/fpga/tang20k/sdram_test.v"],
        "freq": 48,
    },
    # 段 2：68000 と CPU・メモリ部で BIOS を動かす（周辺は仮の答え）
    "cpu_test": {
        "board": "tang20k",
        "top": "cpu_test",
        "sources": FX68K + ["tests/hostbus_hdl/hostbus_pal.v", "tests/hostbus_hdl/staging_pal.v",
                            "hardware/fpga/common/uart_tx.v", "hardware/fpga/common/status_uart.v",
                            "hardware/fpga/common/sdram.v", "hardware/fpga/common/fc85_host.v",
                            "hardware/fpga/common/io_stub.v", "hardware/fpga/tang20k/pll48.v",
                            "hardware/fpga/tang20k/cpu_test.v"],
        "data": FX68K_DATA,
        "roms": [ROM_BOOT, ROM_CHAR],
        "freq": 48,
    },
    # 段 3：BIOS の画面を HD63484 で描いて HDMI に出す（ほかの周辺は仮の答え）
    "fc85_hdmi": {
        "board": "tang20k",
        "top": "fc85_hdmi",
        "sources": FX68K + ["tests/hostbus_hdl/hostbus_pal.v", "tests/hostbus_hdl/staging_pal.v",
                            "hardware/fpga/common/uart_tx.v", "hardware/fpga/common/status_uart.v",
                            "hardware/fpga/common/sdram.v", "hardware/fpga/common/mem_arb.v",
                            "hardware/fpga/common/fc85_host.v", "hardware/fpga/common/io_stub.v",
                            "hardware/fpga/common/acrtc_disp.v", "hardware/fpga/common/acrtc_draw.v",
                            "hardware/fpga/common/acrtc.v", "hardware/fpga/common/acrtc_cpu.v",
                            "hardware/fpga/common/acrtc_bridge.v", "hardware/fpga/common/frame_crc.v",
                            "hardware/fpga/common/video_out.v", "hardware/fpga/common/video_fb.v",
                            "hardware/fpga/common/tms32010.v", "hardware/fpga/common/fifo64.v",
                            "hardware/fpga/common/dsp_port.v", "hardware/fpga/common/audio_clk.v",
                            "tests/fabric_hdl/fabric_pal.v", "hardware/fpga/common/fabric_fpga.v",
                            "hardware/fpga/common/staging_fpga.v", "hardware/fpga/common/vram_bram.v",
                            "hardware/fpga/common/msm5205.v", "hardware/fpga/common/adpcm_dac.v",
                            "hardware/fpga/common/temporal_fpga.v",
                            "hardware/fpga/common/tmds_encoder.v", "hardware/fpga/tang20k/pll48.v",
                            "hardware/fpga/tang20k/hdmi_fb.v", "hardware/fpga/tang20k/fc85_hdmi.v"],
        "data": FX68K_DATA,
        "gen": GEN_TEMPORAL,
        "roms": [ROM_BOOT, ROM_CHAR],
        "cart": True,
        # 20K に収めるため、描画の CPY・SCPY・APLL、DSP 子基板、Data Fabric（と ACRTC の DMA。DR-248）、ADPCM・
        # 本体 DAC、Temporal 子基板を外し、VRAM は SDRAM に置く（模擬の sim.py は外さず、VRAM もブロック RAM。
        # --t20k で同じにする。DR-238、DR-240〜DR-244）
        "params": [("DRAW_EXT", 0), ("DSP", 0), ("FABRIC", 0), ("VRAM_BRAM", 0), ("AUDIO", 0), ("TEMPORAL", 0)],
        "freq": 48,
    },
    # 68000 だけを合成して大きさを見る（--synth）
    "fx68k": {
        "board": "tang20k",
        "top": "fx68k",
        "sources": FX68K,
        "data": FX68K_DATA,
    },
    # DSP 子基板（TMS32010、FIFO、プログラム RAM）だけを合成して大きさを見る（--synth。DR-240）
    "dsp_port": {
        "board": "tang20k",
        "top": "dsp_port",
        "sources": ["hardware/fpga/common/tms32010.v", "hardware/fpga/common/fifo64.v",
                    "hardware/fpga/common/dsp_port.v"],
    },
    # Data Fabric だけを合成して大きさを見る（--synth。DR-241）
    "fabric_fpga": {
        "board": "tang20k",
        "top": "fabric_fpga",
        "sources": ["tests/fabric_hdl/fabric_pal.v", "hardware/fpga/common/fabric_fpga.v"],
    },
    # ADPCM・本体 DAC（MSM5205、port 5・2 の FIFO、窓）だけを合成して大きさを見る（--synth。DR-243）
    "adpcm_dac": {
        "board": "tang20k",
        "top": "adpcm_dac",
        "sources": ["hardware/fpga/common/fifo64.v", "hardware/fpga/common/msm5205.v",
                    "hardware/fpga/common/adpcm_dac.v"],
    },
    # Temporal 子基板（Temporal RAM、窓）だけを合成して大きさを見る（--synth。DR-244）
    "temporal_fpga": {
        "board": "tang20k",
        "top": "temporal_fpga",
        "sources": ["hardware/fpga/common/temporal_fpga.v"],
    },
}

# 外部のコードを組む前に直す所：(ファイル, 元の文字列, 直した文字列)。元の文字列はちょうど 1 回現れること。
# 理由は third_party/<名前>/SOURCE.md。
PATCHES = [
    ("third_party/fx68k/fx68k.sv",
     "\t\t\tregs68L[i] <= '0;\n\t\t\tregs68H[i] <= '0;\n",
     "\t\t\tregs68L[i] = '0;\n\t\t\tregs68H[i] = '0;\n"),
    ("third_party/fx68k/fx68kAlu.sv",
     "\t\t\t\treg [1:0] stype;\n\t\t\t\t\n"
     "\t\t\t\tif( size11)\t\t\t\t\t// memory shift/rotate\n"
     "\t\t\t\t\tstype = ird[ 10:9];\n"
     "\t\t\t\telse\t\t\t\t\t\t// register shift/rotate\n"
     "\t\t\t\t\tstype = ird[ 4:3];\n\n"
     "\t\t\t\tcase( {stype, ird[8]})\n",
     "\t\t\t\tcase( {(size11 ? ird[ 10:9] : ird[ 4:3]), ird[8]})\n"),
]


class BuildError(Exception):
    pass


def tool(name):
    root = os.environ.get("OSS_CAD_SUITE")
    if root:
        for ext in ("", ".exe"):
            p = os.path.join(root, "bin", name + ext)
            if os.path.isfile(p):
                return p
    p = shutil.which(name)
    if not p:
        raise BuildError(f"{name} がない（OSS CAD Suite を入れて OSS_CAD_SUITE か PATH で示す）")
    return p


def env():
    e = dict(os.environ)
    root = os.environ.get("OSS_CAD_SUITE")
    if root:
        e["PATH"] = os.pathsep.join([os.path.join(root, "bin"), os.path.join(root, "lib"), e.get("PATH", "")])
    return e


def run(args, log, cwd):
    with open(log, "w", encoding="utf-8", errors="replace") as f:
        r = subprocess.run(args, stdout=f, stderr=subprocess.STDOUT, env=env(), cwd=cwd)
    if r.returncode != 0:
        with open(log, encoding="utf-8", errors="replace") as f:
            tail = f.read()[-3000:]
        raise BuildError(f"{os.path.basename(args[0])} が失敗した（{log}）：\n{tail}")


def stage(paths, dst):
    """ソースとデータを dst に写し、PATCHES をかける。写した名前の一覧を返す。"""
    os.makedirs(dst, exist_ok=True)
    names = []
    for rel in paths:
        with open(os.path.join(ROOT, rel), encoding="utf-8", newline="") as f:
            text = f.read().replace("\r\n", "\n")
        for file, old, new in PATCHES:
            if file == rel:
                n = text.count(old)
                if n != 1:
                    raise BuildError(f"直しの元が {rel} に {n} 回ある（1 回のはず）")
                text = text.replace(old, new)
        name = os.path.basename(rel)
        if name in names:
            raise BuildError(f"同じ名前のファイルが 2 つある：{name}")
        with open(os.path.join(dst, name), "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
        names.append(name)
    return names


def make_rom(rom, dst):
    """ROM のイメージを dst に 16 進の行で書く。(parameter の名前, 番地の幅) か None を返す。"""
    p = os.path.join(ROOT, rom["src"])
    if not os.path.isfile(p):
        raise BuildError(f"{rom['src']} がない（{rom['make']} で作る）")
    with open(p, "rb") as f:
        data = f.read()
    if rom["width"] == 16:
        words = [data[i] << 8 | data[i + 1] for i in range(0, len(data) - 1, 2)]
        fill, fmt = 0xFFFF, "{:04x}"
    else:
        words = list(data)
        fill, fmt = 0xFF, "{:02x}"
    param = None
    if "param" in rom:
        used = max((i for i, w in enumerate(words) if w != fill), default=0) + 1
        aw = max(10, (used - 1).bit_length())
        words = (words + [fill] * (1 << aw))[:1 << aw]
        param = (rom["param"], aw)
    with open(os.path.join(dst, rom["hex"]), "w", encoding="ascii", newline="\n") as f:
        f.write("\n".join(fmt.format(w) for w in words) + "\n")
    return param


def make_gen(name, dst):
    """設計の生成するデータ（DESIGNS の gen）を dst に書く。"""
    for fname, fn in DESIGNS[name].get("gen", {}).items():
        with open(os.path.join(dst, fname), "w", encoding="ascii", newline="\n") as f:
            f.write(fn())


def roms(name, cart=None):
    """設計の ROM の列。cart があれば、カートリッジを差す（CART_AW を持つ設計だけ）。"""
    d = DESIGNS[name]
    if cart and not d.get("cart"):
        raise BuildError(f"{name} はカートリッジを差せない")
    return d.get("roms", []) + ([cart_rom(cart)] if cart else [])


def synth(name, cart=None):
    d = DESIGNS[name]
    b = BOARDS[d["board"]]
    work = os.path.join(BUILD, name)
    src = os.path.join(work, "src")
    if os.path.isdir(src):
        shutil.rmtree(src)
    names = stage(d["sources"], src)
    stage(d.get("data", []), src)
    make_gen(name, src)
    params =[p for p in (make_rom(r, src) for r in roms(name, cart)) if p] + d.get("params", [])
    out = os.path.join(work, name)
    # SystemVerilog の外部のコード（.sv）は slang で、自作の .v は Yosys の読込みで読む（Gowin の部品を
    # 黒箱のまま置けるのは Yosys の読込みだけ）。.v は .sv の部品を使ってよいので、.sv を先に読む
    sv = [n for n in names if n.endswith(".sv")]
    v = [n for n in names if not n.endswith(".sv")]
    reads = []
    if sv:
        reads.append(f"read_slang {' '.join(sv)}")
    if v:
        reads.append(f"read_verilog -sv {' '.join(v)}")
    for pname, pval in params:
        reads.append(f"chparam -set {pname} {pval} {d['top']}")
    script = (f"{'; '.join(reads)}; "
              f"synth_gowin -top {d['top']} -family {b['yosys_family']} -json {out}-synth.json; "
              f"tee -o {out}-stat.txt stat")
    run([tool("yosys"), "-q", "-m", "slang", "-l", out + "-yosys.log", "-p", script], out + "-yosys.out", src)
    return out


def place(name, out):
    d = DESIGNS[name]
    b = BOARDS[d["board"]]
    # 目標の周波数（MHz）。書かないと nextpnr は 12 MHz で測り、速いクロックの遅れを見逃す
    freq = ["--freq", str(d["freq"])] if "freq" in d else []
    run([tool("nextpnr-himbaechel"), "--json", out + "-synth.json", "--write", out + "-pnr.json",
         "--device", b["device"], "--vopt", "family=" + b["family"],
         "--vopt", "cst=" + os.path.join(ROOT, b["cst"]), "--report", out + "-report.json"] + freq,
        out + "-pnr.log", os.path.dirname(out))
    run([tool("gowin_pack"), "-d", b["family"], "-o", out + ".fs", out + "-pnr.json"],
        out + "-pack.log", os.path.dirname(out))
    return out + ".fs"


def report(out):
    """配置配線の報告から、使った量と、クロックごとの最高の周波数を返す。"""
    p = out + "-report.json"
    if not os.path.isfile(p):
        return None
    with open(p, encoding="utf-8") as f:
        r = json.load(f)
    use = {k: f"{v['used']}/{v['available']}" for k, v in r.get("utilization", {}).items() if v.get("used")}
    fmax = {k: round(v["achieved"], 1) for k, v in r.get("fmax", {}).items()}
    return use, fmax


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("design", choices=sorted(DESIGNS))
    g = ap.add_mutually_exclusive_group()
    g.add_argument("--load", action="store_true", help="SRAM に書く")
    g.add_argument("--flash", action="store_true", help="内蔵の flash に書く")
    g.add_argument("--synth", action="store_true", help="合成だけ")
    ap.add_argument("--cart", help="カートリッジのイメージ（fc85_hdmi。ブロック RAM に置く）")
    a = ap.parse_args(argv)
    try:
        out = synth(a.design, a.cart)
        if a.synth:
            with open(out + "-stat.txt", encoding="utf-8", errors="replace") as f:
                print(f.read())
            return 0
        fs = place(a.design, out)
        use, fmax = report(out) or ({}, {})
        print(fs)
        print("使った量：" + "、".join(f"{k} {v}" for k, v in use.items()))
        print("最高の周波数（MHz）：" + "、".join(f"{k} {v}" for k, v in fmax.items()))
        want = DESIGNS[a.design].get("freq")
        slow = [k for k, v in fmax.items() if want and v < want]
        if slow:
            raise BuildError(f"目標の {want} MHz に届かないクロックがある：{'、'.join(slow)}（書き込まない）")
        if a.load or a.flash:
            b = BOARDS[DESIGNS[a.design]["board"]]
            args = [tool("openFPGALoader"), "-b", b["loader"]] + (["-f"] if a.flash else []) + [fs]
            r = subprocess.run(args, env=env())
            if r.returncode != 0:
                raise BuildError("openFPGALoader が失敗した")
    except BuildError as e:
        print(e, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
