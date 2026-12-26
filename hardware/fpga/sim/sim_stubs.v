// SPDX-License-Identifier: CERN-OHL-P-2.0
// 模擬（sim.py）のための代わりの部品：Gowin の部品と、HDMI の出力の側。
//   pll48：入力をそのまま 48 MHz（2 台の版は 50 MHz）として出す（模擬のクロックをその速さとみなす）。
//   ODDR：D0 を立上りから、D1 を立下りから出す（sdram.v の SDRAM のクロック）。
//   hdmi_fb：何もしない（画面は CRC で見る）。
//   DCE：Gowin のクロックの止め口。CE を CLKIN が Low の間に取り（ここでは立下りで取る）、CLKOUT は CLKIN と
//   取った CE の AND（fc85_core.v の XT。DR-254）。
`default_nettype none

module DCE (
    input  wire CLKIN,
    input  wire CE,
    output wire CLKOUT
);
    reg ce_r = 1'b1;
    always @(negedge CLKIN) ce_r <= CE;
    assign CLKOUT = CLKIN & ce_r;
endmodule

module pll48 #(
    parameter integer ODIV = 25
) (
    input  wire clkin,
    output wire clkout,
    output wire lock
);
    assign clkout = clkin;
    assign lock = 1'b1;
endmodule

module ODDR (
    output wire Q0,
    output wire Q1,
    input  wire D0,
    input  wire D1,
    input  wire TX,
    input  wire CLK
);
    assign Q0 = CLK ? D0 : D1;
    assign Q1 = 1'b0;
endmodule

module hdmi_fb #(
    parameter integer HDMI_AUDIO = 1,
    parameter integer TWIN = 0
) (
    input  wire        clk27,
    output wire        clk_px,
    output wire        lock,
    output wire        clk_x5_o,
    output wire        rst_o,
    output wire [7:0]  rx,
    output wire [7:0]  ry,
    input  wire [3:0]  r_idx,
    output wire [7:0]  rp_line,
    output wire [3:0]  rp_idx,
    input  wire [11:0] rp_rgb,
    input  wire [11:0] rp_rgb_b,
    input  wire [11:0] border,
    input  wire        a_tog,
    input  wire [15:0] a_l,
    input  wire [15:0] a_r,
    output wire        frame_end,
    output wire        tmds_clk_p,
    output wire        tmds_clk_n,
    output wire [2:0]  tmds_d_p,
    output wire [2:0]  tmds_d_n
);
    assign clk_px = 1'b0;
    assign lock = 1'b1;
    assign clk_x5_o = 1'b0;
    assign rst_o = 1'b0;
    assign rx = 0;
    assign ry = 0;
    assign rp_line = 0;
    assign rp_idx = 0;
    assign frame_end = 1'b0;
    assign tmds_clk_p = 1'b0;
    assign tmds_clk_n = 1'b1;
    assign tmds_d_p = 0;
    assign tmds_d_n = 3'b111;
endmodule

`default_nettype wire
