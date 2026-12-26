# SPDX-License-Identifier: CERN-OHL-P-2.0
# NTSC の出力（common/ntsc_out.v）は HDMI の画素クロックで動き、ほかの時計とは FIFO か、2 回同じ値を見てから取る受け渡し
# だけでつながる（fc85_twin_ntsc_138k）。
create_clock -name pix74 -period 13.483 -waveform {0 6.741} [get_pins {tw/hdmi/div5/CLKOUT}]
# USB のホスト（common/usb_fx.v）の 48 MHz。受け渡しは、動かない値と 3 段で受ける札だけ
create_clock -name usb48 -period 20.833 -waveform {0 10.416} [get_nets {uclk}]
set_clock_groups -asynchronous -group [get_clocks {usb48}] -group [get_clocks {pix74}] -group [get_clocks {tlp100}] -group [get_clocks {sysclk}] -group [get_clocks {clk48 unit48a unit48b}]
