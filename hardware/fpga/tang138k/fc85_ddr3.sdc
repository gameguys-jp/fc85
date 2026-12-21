# SPDX-License-Identifier: CERN-OHL-P-2.0
# 138K の全部入りの Main RAM と Staging RAM を DDR3 に置く設計（fc85_ddr3_138k）の時間の制約。build.py が板の
# tang138k.sdc に足して使う。1 台の 48 MHz（pll48.v の出口）と、それを DCE で止めた 1 台の時計（同じ時計として
# 見る。Gowin は DCE の出口を別の時計にするので、引き出した時計にする）、DDR3 の 400 MHz（memory_clk）と IP の
# 100 MHz（PHY の CLKDIV の出口）。48 MHz と DDR3 の二つの間は非同期として扱う（受け渡しは xm_ddr3.v の FIFO と
# 2 段の同期化）。HDMI の時計は、水晶から引き出したものを Gowin に任せる（fc85_138k と同じ）。
create_clock -name clk48 -period 20.833 -waveform {0 10.417} [get_pins {core/pll/pll_s1/CLKOUT0}]
create_generated_clock -name unit48 -source [get_pins {core/pll/pll_s1/CLKOUT0}] -master_clock clk48 -divide_by 1 [get_pins {core/u/g_gate.gate/CLKOUT}]
create_clock -name clk400 -period 2.5 -waveform {0 1.25} [get_nets {memory_clk}]
create_clock -name sysclk -period 10 -waveform {0 5} [get_pins {u_ddr3/gw3_top/u_ddr_phy_top/fclkdiv/CLKOUT}]
set_clock_groups -asynchronous -group [get_clocks {clk400}] -group [get_clocks {clk48 unit48}] -group [get_clocks {sysclk}]
