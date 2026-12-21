# SPDX-License-Identifier: CERN-OHL-P-2.0
# SDRAM の口の試験（sdram_test_138k）の時間の制約。build.py が板の tang138k.sdc に足して使う。50 MHz の水晶のまま。
create_clock -name clk50 -period 20 -waveform {0 10} [get_ports {clk}]
