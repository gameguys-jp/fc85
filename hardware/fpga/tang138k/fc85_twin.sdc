# SPDX-License-Identifier: CERN-OHL-P-2.0
# fc85 の 2 台（fc85_twin_138k。DR-255）の時間の制約。build.py が板の tang138k.sdc に足して使う。形は
# fc85_ddr3.sdc と同じで、1 台の時計（DCE で止めた 48 MHz）が台ごとに 1 つずつある。2 台の時計の間に道はない
# （ROM は 2 口のブロック RAM を口ごとに 1 台の時計で読む）。
# 止めない時計は 50 MHz（20 ns）で、1 台の時計は 1 周期ずつ間引いて平均 48 MHz にする（DR-283）ので、どちらも 50 MHz に
# 間に合わせる。19.6 ns（約 51 MHz）で制約する（要る速さのままで制約すると、配置が数本を残して止まった。LOG-117）。
create_clock -name clk48 -period 19.6 -waveform {0 9.8} [get_pins {tw/pll/pll_s1/CLKOUT0}]
create_generated_clock -name unit48a -source [get_pins {tw/pll/pll_s1/CLKOUT0}] -master_clock clk48 -divide_by 1 [get_pins {tw/u0/g_gate.gate/CLKOUT}]
create_generated_clock -name unit48b -source [get_pins {tw/pll/pll_s1/CLKOUT0}] -master_clock clk48 -divide_by 1 [get_pins {tw/u1/g_gate.gate/CLKOUT}]
create_clock -name clk400 -period 2.5 -waveform {0 1.25} [get_nets {memory_clk}]
create_clock -name sysclk -period 10 -waveform {0 5} [get_pins {u_ddr3/gw3_top/u_ddr_phy_top/fclkdiv/CLKOUT}]
set_clock_groups -asynchronous -group [get_clocks {clk400}] -group [get_clocks {clk48 unit48a unit48b}] -group [get_clocks {sysclk}]
