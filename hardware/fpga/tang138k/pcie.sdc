# SPDX-License-Identifier: CERN-OHL-P-2.0
# PCI Express の部分（pcie_138k.v の実体 pcie）の時間の制約。TLP の時計（100 MHz）と、SerDes から来る基準の時計は、
# ほかの時計と位相の決まりがない（受け渡しは afifo.v・pcie_tap.v の Gray 符号と札）。
create_clock -name tlp100 -period 10 -waveform {0 5} [get_pins {pcie/pll/PLL_inst/CLKOUT0}]
create_clock -name pcieref -period 10 -waveform {0 5} [get_pins {pcie/serdes/gtr12_quad_inst0/FABRIC_CMU_CK_REF_O}]
set_clock_groups -asynchronous -group [get_clocks {tlp100}] -group [get_clocks {pcieref}] -group [get_clocks {clk48 unit48a unit48b}] -group [get_clocks {sysclk}] -group [get_clocks {clk400}]
