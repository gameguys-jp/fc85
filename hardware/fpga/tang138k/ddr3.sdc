# SPDX-License-Identifier: CERN-OHL-P-2.0
# DDR3 の試験（ddr3_test_138k）の時間の制約。build.py が板の tang138k.sdc に足して使う。50 MHz の水晶、
# PLL の 400 MHz（memory_clk）、IP の 100 MHz（PHY の CLKDIV の出口。ddr3_test.v は clk_x1）。三つの間は
# 非同期として扱う（ddr3_test.v の受け渡しは 2 段の同期化と、値を止めてからの写し）。
create_clock -name clk50 -period 20 -waveform {0 10} [get_ports {clk}]
create_clock -name clk400 -period 2.5 -waveform {0 1.25} [get_nets {memory_clk}]
create_clock -name sysclk -period 10 -waveform {0 5} [get_pins {u_ddr3/gw3_top/u_ddr_phy_top/fclkdiv/CLKOUT}]
set_clock_groups -asynchronous -group [get_clocks {clk400}] -group [get_clocks {clk50}] -group [get_clocks {sysclk}]
