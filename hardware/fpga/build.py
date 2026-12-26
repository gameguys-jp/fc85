#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-P-2.0
"""FPGA の設計を組む（Yosys＋slang → nextpnr-himbaechel → gowin_pack）。書込みは openFPGALoader。

  py hardware/fpga/build.py <設計>              組んで hardware/fpga/build/<設計>/<設計>.fs を作る
  py hardware/fpga/build.py <設計> --load       組んで SRAM に書く（電源を切ると消える）
  py hardware/fpga/build.py <設計> --flash      組んで内蔵の flash に書く
  py hardware/fpga/build.py <設計> --synth      合成だけ（使う量を見る。Yosys）

設計は DESIGNS の名前。ソースと読み込むデータ（.mem）は、外部のコードの直し（PATCHES）をかけて
build/<設計>/src に写してから、そこで合成する。道具は環境変数 OSS_CAD_SUITE（OSS CAD Suite の根）の bin、
なければ PATH から探す。Python 3 の標準ライブラリだけで書く。

Tang Mega 138K Dock（GW5AST-138C）は、OSS CAD Suite が PLL を置けないので、Gowin EDA（教育版 1.9.11.03 以降）の
gw_sh で組む（書くのは openFPGALoader）。Gowin EDA の根（IDE のあるフォルダ）を環境変数 GOWIN_HOME で示す（なければ
PATH から探す）。作業のフォルダは build/<設計>/gowin。Gowin の IP を使う設計（DESIGNS の gowin_ip）は、IP の
ソースを Gowin のインストール先から写し、リポジトリの設定を include して一緒に組む（Gowin のソースはリポジトリに
入れない。DR-252）。
"""
import argparse
import json
import os
import re
import shutil
import stat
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
    # Tang Mega 138K Dock。組むのは Gowin EDA（上の説明）
    "tang138k": {
        "flow": "gowin",
        "device": "GW5AST-LV138PG484AC1/I0",
        "device_version": "C",
        "family": "GW5AST-138C",
        "yosys_family": "gw5a",
        "cst": "hardware/fpga/tang138k/tang138k.cst",
        # 時間の制約（クロックは Gowin が PLL の設定から導く。ここでは報告する道の数を増やすだけ）
        "sdc": "hardware/fpga/tang138k/tang138k.sdc",
        # Gowin の programmer_cli（1.9.11.03 教育版）は Sipeed の書込み器（BL616）で止まるので、openFPGALoader で書く
        # （書込み器の Interface 0 を WinUSB にしておく。板の名前は Tang Console のものだが、同じ書込み器とチップで書ける）
        "loader": "tangconsole",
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


def cart_rom(path, second=False):
    """カートリッジのイメージ（--cart。second は 2 台目の --cart-b）。リポジトリの根からの道か、絶対の道。"""
    return {"src": path, "hex": "cart_b.hex" if second else "cart_rom.hex", "width": 16,
            "param": "CART_B_AW" if second else "CART_AW", "make": "サンプルの build.py"}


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

# 段 3 の fc85_hdmi のソース（20K の板の部品つき）。138K は板の部品を差し替えて包む（DR-250）
FC85_SOURCES = FX68K + [
    "tests/hostbus_hdl/hostbus_pal.v", "tests/hostbus_hdl/staging_pal.v",
    "hardware/fpga/common/uart_tx.v", "hardware/fpga/common/uart_rx.v", "hardware/fpga/common/status_uart.v",
    "hardware/fpga/common/sdram.v", "hardware/fpga/common/mem_arb.v", "hardware/fpga/common/mainram_bram.v",
    "hardware/fpga/common/afifo.v", "hardware/fpga/common/bend_regs.v",
    "hardware/fpga/common/fc85_host.v", "hardware/fpga/common/io_stub.v", "hardware/fpga/common/acia.v",
    "hardware/fpga/common/acrtc_disp.v", "hardware/fpga/common/acrtc_draw.v",
    "hardware/fpga/common/acrtc.v", "hardware/fpga/common/acrtc_cpu.v",
    "hardware/fpga/common/acrtc_bridge.v", "hardware/fpga/common/frame_crc.v",
    "hardware/fpga/common/dac_crc.v", "hardware/fpga/common/video_out.v", "hardware/fpga/common/video_fb.v",
    "hardware/fpga/common/tms32010.v", "hardware/fpga/common/fifo64.v",
    "hardware/fpga/common/dsp_port.v", "hardware/fpga/common/audio_clk.v",
    "tests/fabric_hdl/fabric_pal.v", "hardware/fpga/common/fabric_fpga.v",
    "hardware/fpga/common/staging_fpga.v", "hardware/fpga/common/vram_bram.v",
    "hardware/fpga/common/msm5205.v", "hardware/fpga/common/adpcm_dac.v",
    "hardware/fpga/common/temporal_fpga.v", "hardware/fpga/common/es5503.v",
    "hardware/fpga/common/doc_level.v", "hardware/fpga/common/doc_fpga.v", "hardware/fpga/common/xcache.v", "hardware/fpga/common/xwave.v",
    "hardware/fpga/common/xmem.v",
    "hardware/fpga/common/tmds_encoder.v", "hardware/fpga/tang20k/pll48.v",
    "hardware/fpga/tang20k/hdmi_fb.v", "hardware/fpga/common/fc85_unit.v", "hardware/fpga/common/fc85_core.v",
    "hardware/fpga/tang20k/fc85_hdmi.v"]
# Gowin の DDR3 の IP（コントローラと PHY、1:4）。dir は Gowin の根からの道、files は add_file するもの、include は
# 写すだけのもの、config はリポジトリの設定（IP の中に include される）。教育版 1.9.11.03 にもある
DDR3_IP = {"dir": "IDE/ipcore/DDR3/data/ddr3_1_4code_hs",
           "files": ["ddr3_1_4code_hs.v", "DDR3_TOP.v"],
           "include": ["gwmc_local_param.v"],
           "config": ["hardware/fpga/tang138k/ddr3_ip/gwmc_param.v",
                      "hardware/fpga/tang138k/ddr3_ip/DDR3_define.v",
                      "hardware/fpga/tang138k/ddr3_ip/ddr3_name.v"]}

# Gowin の SerDes・PCIe の IP（第 2 世代、2 レーン）と、その起動の設定を書き直す回路。リポジトリには入れない。
# Sipeed の例（github.com/sipeed の TangMega の PCIe の DMA の例）の gen2/src を環境変数 FC85_PCIE_IP で示す（DR-262）
PCIE_IP = {"env": "FC85_PCIE_IP",
           "files": ["serdes/pcie_controller/pcie_controller.v", "serdes/serdes.v",
                     "serdes/upar_arbiter/upar_arbiter.v", "serdes_reinit.v"],
           "include": ["include/serdes_reinit_rom.vh"],
           "csr": "serdes/serdes.csr"}      # SerDes の起動の設定（gw_sh の set_csr）

FC85_138K_CORE = ([s.replace("/tang20k/pll48.v", "/tang138k/pll48.v").replace("/tang20k/hdmi_fb.v",
                                                                              "/tang138k/hdmi_fb.v")
                   for s in FC85_SOURCES if not s.endswith("/fc85_hdmi.v")] + ["hardware/fpga/common/hdmi_island.v"])
FC85_138K_SOURCES = FC85_138K_CORE + ["hardware/fpga/tang138k/fc85_138k.v"]

DESIGNS = {
    # HDMI に試験の絵を出す（720×480p）
    "hdmi_test": {
        "board": "tang20k",
        "top": "hdmi_test",
        "sources": ["hardware/fpga/common/tmds_encoder.v", "hardware/fpga/common/uart_tx.v",
                    "hardware/fpga/common/status_uart.v", "hardware/fpga/tang20k/hdmi_test.v"],
    },
    # 同じ絵を Tang Mega 138K Dock で。状態の行は PC から 1 バイト受けたときだけ返す
    "hdmi_test_138k": {
        "board": "tang138k",
        "top": "hdmi_test",
        "sources": ["hardware/fpga/common/tmds_encoder.v", "hardware/fpga/common/uart_tx.v",
                    "hardware/fpga/common/uart_rx.v", "hardware/fpga/common/status_uart.v",
                    "hardware/fpga/tang138k/hdmi_test.v"],
        "cst": "hardware/fpga/tang138k/hdmi.cst",     # 板の制約に足す
        "freq": 74.17,                  # 720p（hdmi_test.v の MODE720）。480p にしたら 27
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
    # SNN の 1 刻みを計算する（OI-159）。重みは入れず、PC から UART で送る
    "snn_20k": {
        "board": "tang20k",
        "top": "snn_20k",
        "sources": ["hardware/fpga/common/uart_rx.v", "hardware/fpga/common/uart_tx.v", "hardware/fpga/common/sdram.v",
                    "hardware/fpga/common/snn_core.v", "hardware/fpga/tang20k/pll48.v", "hardware/fpga/tang20k/snn_20k.v"],
        "freq": 48,
    },
    # 段 2：68000 と CPU・メモリ部で BIOS を動かす（周辺は仮の答え）
    "cpu_test": {
        "board": "tang20k",
        "top": "cpu_test",
        "sources": FX68K + ["tests/hostbus_hdl/hostbus_pal.v", "tests/hostbus_hdl/staging_pal.v",
                            "hardware/fpga/common/uart_tx.v", "hardware/fpga/common/status_uart.v",
                            "hardware/fpga/common/sdram.v", "hardware/fpga/common/fc85_host.v",
                            "hardware/fpga/common/io_stub.v", "hardware/fpga/common/acia.v",
                            "hardware/fpga/tang20k/pll48.v",
                            "hardware/fpga/tang20k/cpu_test.v"],
        "data": FX68K_DATA,
        "roms": [ROM_BOOT, ROM_CHAR],
        "freq": 48,
    },
    # 段 3：BIOS の画面を HD63484 で描いて HDMI に出す（ほかの周辺は仮の答え）
    "fc85_hdmi": {
        "board": "tang20k",
        "top": "fc85_hdmi",
        "sources": FC85_SOURCES,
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
    # 段 3 を 138K で：模擬の既定と同じ全部入り。Main RAM もブロック RAM で、HDMI は 720p（DR-250）
    "fc85_138k": {
        "board": "tang138k",
        "top": "fc85_138k",
        "sources": FC85_138K_SOURCES,
        "data": FX68K_DATA,
        "gen": GEN_TEMPORAL,
        "roms": [ROM_BOOT, ROM_CHAR],
        "cart": True,
        "cst": "hardware/fpga/tang138k/hdmi.cst",
        "freq": 48,
        "freq_by": {"div5": 74.17},     # HDMI の画素クロック（hdmi_fb.v の CLKDIV）
    },
    # 138K の全部入りの Main RAM と Staging RAM を DDR3 に置く（記憶ごとのキャッシュで、外れたら 1 台の時計を止めて
    # 待つ。DR-253、DR-254）。状態の行の後ろに X（入れた行）、Y（止めた周期）、Z（DDR3 の口の状態）
    "fc85_ddr3_138k": {
        "board": "tang138k",
        "top": "fc85_ddr3_138k",
        "sources": FC85_138K_CORE + ["hardware/fpga/tang138k/pll_ddr3.v",
                                     "hardware/fpga/tang138k/xm_ddr3.v", "hardware/fpga/tang138k/fc85_ddr3_138k.v"],
        "data": FX68K_DATA,
        "gen": GEN_TEMPORAL,
        "roms": [ROM_BOOT, ROM_CHAR],
        "cart": True,
        "gowin_ip": [DDR3_IP],
        "cst": ["hardware/fpga/tang138k/hdmi.cst", "hardware/fpga/tang138k/ddr3.cst"],
        "sdc": "hardware/fpga/tang138k/fc85_ddr3.sdc",
        "freq": 48,
        "freq_by": {"div5": 74.17, "clk400": 400, "sysclk": 100},
    },
    # fc85 の 2 台（common/fc85_twin.v）。2 台の Main RAM と Staging RAM を 1 つの DDR3 に置き、ROM は 2 台で 1 つ。
    # 画面は左右に並べ、音は足す。状態の行は 2 台ぶん（DR-255）。カートリッジは台ごと（--cart と --cart-b。DR-258）
    "fc85_twin_138k": {
        "board": "tang138k",
        "top": "fc85_twin_138k",
        "sources": FC85_138K_CORE + ["hardware/fpga/common/rom_share.v", "hardware/fpga/common/midi_retime.v", "hardware/fpga/common/fc85_twin.v",
                                     "hardware/fpga/tang138k/pll_ddr3.v",
                                     "hardware/fpga/tang138k/xm_ddr3.v", "hardware/fpga/tang138k/fc85_twin_138k.v"],
        "data": FX68K_DATA,
        "gen": GEN_TEMPORAL,
        "roms": [ROM_BOOT, ROM_CHAR],
        "cart": True,
        "cart_b": True,
        "gowin_ip": [DDR3_IP],
        "cst": ["hardware/fpga/tang138k/hdmi.cst", "hardware/fpga/tang138k/ddr3.cst"],
        "sdc": "hardware/fpga/tang138k/fc85_twin.sdc",
        "freq": 50,
        "freq_by": {"div5": 74.17, "clk400": 400, "sysclk": 100},
    },
    # 2 台に、PCI Express で PC に画面と音を送る回路を足す（DR-262）。Gowin の Standard 版で組む。カートリッジは PC が
    # DDR3 に入れるので、組み込まない（DR-263）
    "fc85_twin_pcie_138k": {
        "board": "tang138k",
        "top": "fc85_twin_pcie_138k",
        "sources": FC85_138K_CORE + ["hardware/fpga/common/rom_share.v", "hardware/fpga/common/midi_retime.v", "hardware/fpga/common/fc85_twin.v",
                                     "hardware/fpga/tang138k/pll_ddr3.v",
                                     "hardware/fpga/tang138k/xm_ddr3.v", "hardware/fpga/common/pcie_tap.v",
                                     "hardware/fpga/common/pcie_app.v", "hardware/fpga/common/pcie_ctl.v",
                                     "hardware/fpga/common/pcie_twin.v", "hardware/fpga/tang138k/pcie_138k.v",
                                     "hardware/fpga/tang138k/fc85_twin_pcie_138k.v"],
        "data": FX68K_DATA,
        "gen": GEN_TEMPORAL,
        "roms": [ROM_BOOT, ROM_CHAR],
        "gowin_ip": [DDR3_IP, PCIE_IP],
        "cst": ["hardware/fpga/tang138k/hdmi.cst", "hardware/fpga/tang138k/ddr3.cst"],
        "sdc": ["hardware/fpga/tang138k/fc85_twin.sdc", "hardware/fpga/tang138k/pcie.sdc"],
        "freq": 50,
        "freq_by": {"div5": 74.17, "clk400": 400, "sysclk": 100, "tlp100": 100, "pcieref": 100},
    },
    # 上の版に、PC から受けた画を NTSC のコンポジット信号で PMOD に出す回路を足す（common/ntsc_out.v）
    "fc85_twin_ntsc_138k": {
        "board": "tang138k",
        "top": "fc85_twin_ntsc_138k",
        "sources": FC85_138K_CORE + ["hardware/fpga/common/rom_share.v", "hardware/fpga/common/midi_retime.v", "hardware/fpga/common/fc85_twin.v",
                                     "hardware/fpga/tang138k/pll_ddr3.v",
                                     "hardware/fpga/tang138k/xm_ddr3.v", "hardware/fpga/common/pcie_tap.v",
                                     "hardware/fpga/common/pcie_app.v", "hardware/fpga/common/pcie_ctl.v",
                                     "hardware/fpga/common/pcie_twin.v", "hardware/fpga/tang138k/pcie_138k.v",
                                     "hardware/fpga/common/ntsc_enc.v", "hardware/fpga/common/ntsc_bars.v",
                                     "hardware/fpga/common/ntsc_out.v", "hardware/fpga/common/usb_fx.v",
                                     "hardware/fpga/tang138k/fc85_twin_ntsc_138k.v"],
        "data": FX68K_DATA,
        "gen": GEN_TEMPORAL,
        "roms": [ROM_BOOT, ROM_CHAR],
        "gowin_ip": [DDR3_IP, PCIE_IP],
        "cst": ["hardware/fpga/tang138k/hdmi.cst", "hardware/fpga/tang138k/ddr3.cst",
                "hardware/fpga/tang138k/ntsc.cst"],
        "sdc": ["hardware/fpga/tang138k/fc85_twin.sdc", "hardware/fpga/tang138k/pcie.sdc",
                "hardware/fpga/tang138k/ntsc.sdc"],
        "freq": 50,
        "freq_by": {"pix74": 74.17, "usb48": 48, "clk400": 400, "sysclk": 100, "tlp100": 100, "pcieref": 100},
    },
    # DDR3（1 GiB）の全体に書いて読み返すのを繰り返す。状態の行は PC から 1 バイト受けたときだけ返す（DR-252）
    "ddr3_test_138k": {
        "board": "tang138k",
        "top": "ddr3_test",
        "sources": ["hardware/fpga/common/uart_tx.v", "hardware/fpga/common/uart_rx.v",
                    "hardware/fpga/common/status_uart.v", "hardware/fpga/tang138k/pll_ddr3.v",
                    "hardware/fpga/tang138k/ddr3_test.v"],
        "gowin_ip": [DDR3_IP],
        "cst": "hardware/fpga/tang138k/ddr3.cst",     # 板の制約に足す
        "sdc": "hardware/fpga/tang138k/ddr3.sdc",
        "freq_by": {"clk50": 50, "clk400": 400, "sysclk": 100},
    },
    # Dock の SDRAM の口に挿した子基板の大きさと読む時刻を調べ、書いて読み返す
    "sdram_test_138k": {
        "board": "tang138k",
        "top": "sdram16_test",
        "sources": ["hardware/fpga/common/uart_tx.v", "hardware/fpga/common/uart_rx.v",
                    "hardware/fpga/common/status_uart.v", "hardware/fpga/tang138k/sdram16_test.v"],
        "cst": "hardware/fpga/tang138k/sdram.cst",    # 板の制約に足す
        "sdc": "hardware/fpga/tang138k/sdram.sdc",
        "freq_by": {"clk50": 50},
    },
    # USB-A のホスト（common/usb_fx.v）だけの試し。状態は UART に、1 文字送るたびに出す・止める
    "usb_test_138k": {
        "board": "tang138k",
        "top": "usb_test_138k",
        "sources": ["hardware/fpga/common/uart_tx.v", "hardware/fpga/common/uart_rx.v", "hardware/fpga/common/status_uart.v",
                    "hardware/fpga/common/usb_fx.v", "hardware/fpga/tang138k/pll48.v", "hardware/fpga/tang138k/usb_test_138k.v"],
        "cst": "hardware/fpga/tang138k/usb_test.cst",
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
        "sources": ["hardware/fpga/common/fifo64.v", "hardware/fpga/common/msm5205.v", "hardware/fpga/common/afifo.v",
                    "hardware/fpga/common/bend_regs.v", "hardware/fpga/common/adpcm_dac.v"],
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
    ("third_party/fx68k/fx68kAlu.sv",
     "\tlogic [MASK_NBITS-1:0] ccrMask1;\n\n\talways_comb begin\n\t\tunique case( col)\n",
     "\tlogic [MASK_NBITS-1:0] ccrMask1;\n\n\talways_comb begin\n\t\tccrMask = CUNUSED;\n\t\tunique case( col)\n"),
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


def gowin_tool(name):
    """Gowin EDA の道具（GOWIN_HOME の IDE/bin か Programmer/bin、なければ PATH）。"""
    root = os.environ.get("GOWIN_HOME")
    if root:
        for sub in ("IDE", "Programmer"):
            for ext in (".exe", ""):
                p = os.path.join(root, sub, "bin", name + ext)
                if os.path.isfile(p):
                    return p
    p = shutil.which(name)
    if not p:
        raise BuildError(f"{name} がない（Gowin EDA を入れて GOWIN_HOME か PATH で示す）")
    return p


def gowin_home():
    """Gowin EDA の根（GOWIN_HOME、なければ PATH の gw_sh の 3 つ上）。"""
    root = os.environ.get("GOWIN_HOME")
    if root:
        return root
    return os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(gowin_tool("gw_sh")))))


def gowin_ip(d, src, home=None):
    """設計の Gowin の IP（DESIGNS の gowin_ip）のソースを Gowin のインストール先から src に写し、リポジトリの
    設定を置く。add_file するソースの名前を返す（include されるものは写すだけ）。"""
    names = []
    for ip in d.get("gowin_ip", []):
        var = ip.get("env", "GOWIN_HOME")
        if "env" in ip:
            base = os.environ.get(var)
            if not base:
                raise BuildError(f"環境変数 {var} で IP のソースのフォルダを示す（docs/impl/fpga.md）")
        else:
            base = os.path.join(home or gowin_home(), *ip["dir"].split("/"))
        for fn in ip["files"] + ip.get("include", []) + ([ip["csr"]] if "csr" in ip else []):
            p = os.path.join(base, *fn.split("/"))
            if not os.path.isfile(p):
                raise BuildError(f"IP のソース {p} がない（Gowin EDA の版と {var} を確かめる）")
            shutil.copyfile(p, os.path.join(src, os.path.basename(p)))    # 暗号化された部分を変えずに、そのまま写す
        stage(ip.get("config", []), src)
        names += [os.path.basename(fn) for fn in ip["files"]]
    return names


def join_files(rels, dst):
    """板と設計の制約のファイルをつないで dst に書く（Gowin は CST を 1 つしか使わない）。dst か None を返す。
    設計の制約は、ファイルの道の並びでもよい。"""
    rels = [r for x in rels for r in (x if isinstance(x, list) else [x]) if r]
    if not rels:
        return None
    text = ""
    for rel in rels:
        with open(os.path.join(ROOT, rel), encoding="utf-8", newline="") as f:
            text += f.read().replace("\r\n", "\n").rstrip("\n") + "\n"
    with open(dst, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    return dst


def gowin_env():
    """Gowin の道具の環境。Gowin の道具の中の Python（programmer_cli など）は PYTHONIOENCODING の
    'utf-8:surrogateescape' を読めずに止まるので、Python の変数を外す。"""
    e = dict(os.environ)
    for k in ("PYTHONIOENCODING", "PYTHONUTF8", "PYTHONHOME", "PYTHONPATH"):
        e.pop(k, None)
    return e


def run(args, log, cwd, e=None):
    with open(log, "w", encoding="utf-8", errors="replace") as f:
        r = subprocess.run(args, stdout=f, stderr=subprocess.STDOUT, env=e or env(), cwd=cwd)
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


def roms(name, cart=None, cart_b=None):
    """設計の ROM の列。cart があれば、カートリッジを差す（CART_AW を持つ設計だけ）。2 台の設計では、2 台目に
    cart_b（なければ cart と同じ像）を差す。"""
    d = DESIGNS[name]
    if cart and not d.get("cart"):
        raise BuildError(f"{name} はカートリッジを差せない")
    if cart_b and not d.get("cart_b"):
        raise BuildError(f"{name} は 2 台目のカートリッジを差せない")
    second = (cart_b or cart) if d.get("cart_b") else None
    return (d.get("roms", []) + ([cart_rom(cart)] if cart else []) +
            ([cart_rom(second, True)] if second else []))


def prepare(name, cart=None, cart_b=None, sub=None):
    """ソース・データ・ROM を build/<設計>/src（sub があれば build/<設計>-<sub>/src）に置く。(作業のフォルダ, src, ソースの名前, top の parameter)。"""
    d = DESIGNS[name]
    work = os.path.join(BUILD, name + ("-" + sub if sub else ""))
    src = os.path.join(work, "src")
    if os.path.isdir(src):
        shutil.rmtree(src)
    names = stage(d["sources"], src)
    stage(d.get("data", []), src)
    make_gen(name, src)
    params = [p for p in (make_rom(r, src) for r in roms(name, cart, cart_b)) if p] + d.get("params", [])
    return work, src, names, params


def synth(name, cart=None, cart_b=None):
    d = DESIGNS[name]
    b = BOARDS[d["board"]]
    work, src, names, params = prepare(name, cart, cart_b)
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


def set_top_params(src, names, top, params):
    """Gowin の道具は top の parameter を外から変えられないので、写した top の既定の値を書き換える。"""
    path = next((os.path.join(src, n) for n in names
                 if re.search(rf"^\s*module\s+{top}\b", open(os.path.join(src, n), encoding="utf-8").read(), re.M)),
                None)
    if path is None:
        raise BuildError(f"top の module {top} が見つからない")
    with open(path, encoding="utf-8") as f:
        text = f.read()
    for pname, pval in params:
        pat = rf"(parameter\s+(?:integer\s+)?{pname}\s*=\s*)[^,)\s]+"
        text, n = re.subn(pat, rf"\g<1>{pval}", text, count=1)
        if n != 1:
            raise BuildError(f"top の {top} に parameter {pname} がない")
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)


PROM_RE = re.compile(r"module (prom_\w+) \(\n    input  wire \[(\d+):0\] A,\n    input  wire       E1N,\n"
                     r"    input  wire       E2N,\n    output wire \[(\d+):0\] Q\n\);\n(.*?)endmodule", re.S)


def flat_proms(src):
    """写しの fabric_pal.v の PROM（全番地の case と、許可で 'z にする出力）を、定数の表を番地で引く形に
    書き換える。Gowin の合成は属性の PROM（prom_atr）を板の上で違う値にした（FMT_16_16 で W16 が 0。
    DR-251）。値は同じ。fabric_fpga.v は許可を Low につなぐので、許可のないときの 'z は 1 にする。"""
    p = os.path.join(src, "fabric_pal.v")
    if not os.path.isfile(p):
        return

    def repl(m):
        name, aw, w = m.group(1), int(m.group(2)) + 1, int(m.group(3)) + 1
        tab = {int(a, 16): int(q, 16) for a, q in re.findall(r"'h([0-9A-Fa-f]+): v = \d+'h([0-9A-Fa-f]+);", m.group(4))}
        n = 1 << aw
        if sorted(tab) != list(range(n)):
            raise BuildError(f"{name} の表が {n} 語そろっていない")
        val = 0
        for a in range(n):
            val |= tab[a] << (a * w)
        return (f"module {name} (\n    input  wire [{aw - 1}:0] A,\n    input  wire       E1N,\n"
                f"    input  wire       E2N,\n    output wire [{w - 1}:0] Q\n);\n"
                f"    // build.py の flat_proms が書き換えた（元は全番地の case。DR-251）\n"
                f"    localparam [{n * w - 1}:0] T = {n * w}'h{val:0{(n * w + 3) // 4}X};\n"
                f"    assign Q = (~E1N & ~E2N) ? T[A * {w} +: {w}] : {{{w}{{1'b1}}}};\n"
                "endmodule")

    with open(p, encoding="utf-8") as f:
        text = f.read()
    text, k = PROM_RE.subn(repl, text)
    if k == 0:
        raise BuildError("fabric_pal.v に PROM が見つからない")
    with open(p, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)


def dpb_inits(bits):
    """16 Kbit の中身（整数。bit 0 が番地 0 の下位）を、DPB の INIT_RAM_00〜3F の parameter の文字列にする。"""
    return ", ".join(f".INIT_RAM_{k:02X}(256'h{(bits >> (256 * k)) & ((1 << 256) - 1):064X})" for k in range(64))


def rom_share_dpb(boot, char):
    """2 台で分ける ROM（common/rom_share.v と同じ口）を、Gowin の 2 口のブロック RAM（DPB。bypass で番地を取った縁の
    次に値。A の口からは外が書ける）を直に置く形で書く。boot は Boot ROM の語（2^n 語、1,024 語以上）、char は文字 ROM の
    byte（32,768）。DPB は 1 つ 16 Kbit で、Boot ROM は 16 bit 幅で 1,024 語、文字 ROM は 8 bit 幅で 2,048 byte ずつ。
    出口は、番地を取った縁で覚えた DPB の番号で選ぶ。"""
    aw = (len(boot) - 1).bit_length()
    if len(boot) != 1 << aw or aw < 10 or len(char) != 32768:
        raise BuildError(f"共有の ROM の大きさが合わない（Boot ROM {len(boot)} 語、文字 ROM {len(char)} byte）")
    nb, sw = 1 << (aw - 10), aw - 10
    out = ["// SPDX-License-Identifier: CERN-OHL-P-2.0",
           "// build.py の gowin_rom_share が書いた（元は common/rom_share.v。Gowin の合成は 2 つの時計で読む ROM を",
           "// 2 つに写したので、2 口のブロック RAM（DPB）を直に置く。DR-255）",
           "`default_nettype none", "",
           "module rom_share #(", f"    parameter integer ROM_AW = {aw},",
           '    parameter ROM_HEX = "boot_rom.hex",', '    parameter CROM_HEX = "char_rom.hex"', ") (",
           "    input  wire              clka,", "    input  wire              we,", "    input  wire [31:0]       wd,",
           "    input  wire [ROM_AW-1:0] ra,", "    output wire [15:0]       rqa,",
           "    input  wire [14:0]       ca,", "    output wire [7:0]        cqa,",
           "    input  wire              clkb,", "    input  wire [ROM_AW-1:0] rb,", "    output wire [15:0]       rqb,",
           "    input  wire [14:0]       cb,", "    output wire [7:0]        cqb", ");",
           f"    wire [{16 * nb - 1}:0] boa, bob;", "    wire [127:0] coa, cob;",
           "    reg [3:0] ta = 0, tb = 0;",
           "    // 書く間（1 台目は止めてある）は、A の口の番地を書く番地に替える",
           f"    wire [{aw - 1}:0] xa = we ? wd[{aw + 15}:16] : ra;", "    wire [14:0] ya = we ? wd[30:16] : ca;"]
    if sw:
        out += [f"    reg [{sw - 1}:0] sa = 0, sb = 0;",
                f"    always @(posedge clka) begin sa <= ra[{aw - 1}:10]; ta <= ca[14:11]; end",
                f"    always @(posedge clkb) begin sb <= rb[{aw - 1}:10]; tb <= cb[14:11]; end",
                "    assign rqa = boa[16 * sa +: 16];", "    assign rqb = bob[16 * sb +: 16];"]
    else:
        out += ["    always @(posedge clka) ta <= ca[14:11];", "    always @(posedge clkb) tb <= cb[14:11];",
                "    assign rqa = boa;", "    assign rqb = bob;"]
    out += ["    assign cqa = coa[8 * ta +: 8];", "    assign cqb = cob[8 * tb +: 8];"]
    common = (".BLKSELA(3'b000), .BLKSELB(3'b000), .WREB(1'b0), .CLKA(clka), .CLKB(clkb), "
              ".CEA(1'b1), .CEB(1'b1), .OCEA(1'b1), .OCEB(1'b1), .RESETA(1'b0), .RESETB(1'b0)")

    def dpb(name, width, bits, doa, dob, ada, adb, di, we):
        return [f"    DPB #(.READ_MODE0(1'b0), .READ_MODE1(1'b0), .WRITE_MODE0(2'b00), .WRITE_MODE1(2'b00), "
                f".BIT_WIDTH_0({width}), .BIT_WIDTH_1({width}), .BLK_SEL_0(3'b000), .BLK_SEL_1(3'b000), "
                f'.RESET_MODE("SYNC"), {dpb_inits(bits)}) {name} (',
                f"        .DOA({doa}), .DOB({dob}), .DIA({di}), .DIB(16'd0), .WREA({we}), .ADA({ada}), .ADB({adb}), {common});"]

    for i in range(nb):
        bits = sum(w << (16 * j) for j, w in enumerate(boot[1024 * i:1024 * (i + 1)]))
        out += dpb(f"b{i}", 16, bits, f"boa[{16 * i + 15}:{16 * i}]", f"bob[{16 * i + 15}:{16 * i}]",
                   "{xa[9:0], 4'b0011}", "{rb[9:0], 4'b0000}", "wd[15:0]",
                   "we && !wd[31]" + (f" && xa[{aw - 1}:10] == {sw}'d{i}" if sw else ""))
    for i in range(16):
        bits = sum(b << (8 * j) for j, b in enumerate(char[2048 * i:2048 * (i + 1)]))
        # 8 bit 幅の DIA・DOA は下位の 8 bit を使う
        out += [f"    wire [7:0] coa{i}_h, cob{i}_h;"]
        out += dpb(f"c{i}", 8, bits, f"{{coa{i}_h, coa[{8 * i + 7}:{8 * i}]}}", f"{{cob{i}_h, cob[{8 * i + 7}:{8 * i}]}}",
                   "{ya[10:0], 3'b000}", "{cb[10:0], 3'b000}", "{8'd0, wd[7:0]}", f"we && wd[31] && ya[14:11] == 4'd{i}")
    out += ["endmodule", "", "`default_nettype wire", ""]
    return "\n".join(out)


def gowin_rom_share(src):
    """写しの rom_share.v があれば、src の boot_rom.hex と char_rom.hex から、DPB を直に置く形（rom_share_dpb）に
    書き換える（DR-255）。"""
    p = os.path.join(src, "rom_share.v")
    if not os.path.isfile(p):
        return

    def read(fn):
        with open(os.path.join(src, fn), encoding="ascii") as f:
            return [int(x, 16) for x in f.read().split()]

    with open(p, "w", encoding="utf-8", newline="\n") as f:
        f.write(rom_share_dpb(read("boot_rom.hex"), read("char_rom.hex")))


def gowin_build(name, cart=None, cart_b=None, sub=None, options=()):
    """Gowin EDA の gw_sh で合成から書込みのファイルまで組む。build/<設計>/<設計> を返す（.fs はその隣）。sub で作業の
    フォルダを分け、options（gw_sh の set_option の引数）を足して、並べて組める。"""
    d = DESIGNS[name]
    b = BOARDS[d["board"]]
    work, src, names, params = prepare(name, cart, cart_b, sub)
    if params:
        set_top_params(src, names, d["top"], params)
    flat_proms(src)
    gowin_rom_share(src)
    names = gowin_ip(d, src) + names
    proj = os.path.join(work, "gowin")
    if os.path.isdir(proj):
        def writable(fn, path, _exc):    # Gowin は書込みのファイルを読取り専用で作る
            os.chmod(path, stat.S_IWRITE)
            fn(path)
        shutil.rmtree(proj, onerror=writable)
    os.makedirs(proj)
    # $readmemh・$readmemb のデータ（.hex・.mem）は、道具が走るフォルダにも置く
    for fn in os.listdir(src):
        if fn.endswith((".hex", ".mem")):
            shutil.copyfile(os.path.join(src, fn), os.path.join(proj, fn))

    def fwd(p):
        return p.replace("\\", "/")

    lines = [f"set_device -device_version {b['device_version']} {b['device']}"]
    lines += [f"add_file {fwd(os.path.join(src, n))}" for n in names]
    for ext in ("cst", "sdc"):
        p = join_files([b.get(ext), d.get(ext)], os.path.join(proj, f"{name}.{ext}"))
        if p:
            lines.append(f"add_file {fwd(p)}")
    lines += [f"set_csr {fwd(os.path.join(src, os.path.basename(ip['csr'])))}" for ip in d.get("gowin_ip", []) if "csr" in ip]
    lines += [f"set_option -top_module {d['top']}",
              f"set_option -output_base_name {name}",
              "set_option -verilog_std sysv2017",
              # 記憶を消す initial の for（65,536 語まで）が、既定の 2,000 回で止まらないように
              "set_option -looplimit 100000",
              f"set_option -include_path {fwd(src)}",
              # Standard 版 1.9.12 にはこの設定がない（文字の報告はいつも出る）
              "catch {set_option -gen_text_timing_rpt 1}"]
    lines += [f"set_option {o}" for o in d.get("gowin_options", []) + list(options)]
    lines += ["run all"]
    with open(os.path.join(proj, "build.tcl"), "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines) + "\n")
    out = os.path.join(work, name)
    run([gowin_tool("gw_sh"), "build.tcl"], out + "-gowin.log", proj, gowin_env())
    fs = os.path.join(proj, "impl", "pnr", name + ".fs")
    if not os.path.isfile(fs):
        raise BuildError(f"{fs} ができなかった（{out}-gowin.log）")
    if os.path.isfile(out + ".fs"):
        os.chmod(out + ".fs", stat.S_IWRITE)
    shutil.copyfile(fs, out + ".fs")
    return out


def gowin_report(out):
    """Gowin の配置配線の報告から、使った量の行と、クロックごとの最高の周波数を返す。"""
    pnr = os.path.join(os.path.dirname(out), "gowin", "impl", "pnr")
    name = os.path.basename(out)
    use, fmax = {}, {}
    p = os.path.join(pnr, name + ".rpt.txt")
    if os.path.isfile(p):
        with open(p, encoding="utf-8", errors="replace") as f:
            for ln in f:
                m = re.match(r"\s*(Logic|Register|BSRAM|SSRAM|DSP|PLL|I/O Port)\s*\|\s*(\S+)", ln)
                if m and m.group(1) not in use:
                    use[m.group(1)] = m.group(2)
    for fn in os.listdir(pnr) if os.path.isdir(pnr) else []:
        if fn.startswith(name) and fn.endswith(".tr"):
            with open(os.path.join(pnr, fn), encoding="utf-8", errors="replace") as f:
                for ln in f:
                    m = re.match(r"\s*\d+\s+(\S+)\s+[\d.]+\(MHz\)\s+([\d.]+)\(MHz\)", ln)
                    if m and m.group(1) not in fmax:
                        fmax[m.group(1)] = float(m.group(2))
    return use, fmax


def gowin_hold(out):
    """Gowin の時間の報告から、保持の足りない道を (出す側の時計, 受ける側の時計) ごとに {組: [余裕 ns, 出す所, 受ける所]} で
    返す（余裕の小さい順。報告に出る本数は .sdc の report_timing -hold の数まで）。周波数の表には出ない。"""
    p = os.path.join(os.path.dirname(out), "gowin", "impl", "pnr", os.path.basename(out) + "_tr_content.html")
    if not os.path.isfile(p):
        return {}
    with open(p, encoding="utf-8", errors="replace") as f:
        rows = [[re.sub(r"<[^>]+>", "", c).strip() for c in re.findall(r"<t[dh][^>]*>(.*?)</t[dh]>", r, re.S)]
                for r in re.findall(r"<tr[^>]*>(.*?)</tr>", f.read(), re.S)]
    heads = [i for i, r in enumerate(rows) if r[:2] == ["Path Number", "Path Slack"]]
    found = {}
    for r in rows[heads[1] + 1:] if len(heads) > 1 else []:      # 表は setup、hold、recovery、removal の順
        if len(r) != len(rows[heads[1]]) or not r[0].isdigit():
            break
        if float(r[1]) < 0:
            found.setdefault((r[4].split(":")[0], r[5].split(":")[0]), []).append([float(r[1]), r[2], r[3]])
    return found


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
    ap.add_argument("--cart-b", help="2 台の設計で、2 台目に差すイメージ（なければ --cart と同じ）")
    ap.add_argument("--dir", help="作業のフォルダを build/<設計>-<名前> にする（Gowin の設計を並べて組むとき）")
    ap.add_argument("--gowin-option", action="append", default=[], metavar="OPT",
                    help="gw_sh の set_option に足す引数（例 '-place_option 2'。= でつなぐ）")
    a = ap.parse_args(argv)
    b = BOARDS[DESIGNS[a.design]["board"]]
    gowin = b.get("flow") == "gowin"
    try:
        if a.synth or not gowin:
            out = synth(a.design, a.cart, a.cart_b)
        if a.synth:
            with open(out + "-stat.txt", encoding="utf-8", errors="replace") as f:
                print(f.read())
            return 0
        if gowin:
            out = gowin_build(a.design, a.cart, a.cart_b, a.dir, a.gowin_option)
            fs = out + ".fs"
            use, fmax = gowin_report(out)
        else:
            fs = place(a.design, out)
            use, fmax = report(out) or ({}, {})
        print(fs)
        print("使った量：" + "、".join(f"{k} {v}" for k, v in use.items()))
        print("最高の周波数（MHz）：" + "、".join(f"{k} {v}" for k, v in fmax.items()))
        for (ck, to), v in gowin_hold(out).items():
            print(f"保持の足りない道：{ck} → {to} が {len(v)} 本（最悪 {v[0][0]} ns、{v[0][1]} → {v[0][2]}）")
        want = DESIGNS[a.design].get("freq")
        by = DESIGNS[a.design].get("freq_by", {})     # クロックの名前に含む文字列ごとの目標

        def target(k):
            return next((v for s, v in by.items() if s in k), want)
        slow = [k for k, v in fmax.items() if target(k) and v < target(k)]
        if slow:
            raise BuildError("目標の周波数に届かないクロックがある："
                             f"{'、'.join(f'{k}（{target(k)} MHz）' for k in slow)}（書き込まない）")
        if a.flash and gowin:
            raise BuildError("138K の flash への書込みはまだ用意していない（SRAM で確かめてから）")
        if a.load or a.flash:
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
