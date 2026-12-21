// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Nano 20K：段 3 の top（docs/impl/fpga.md §04）。fc85 の 1 台（common/fc85_core.v）を、20K の板の口（SDRAM、
// HDMI、UART）で包む。外の記憶（XT）は使わない。口の既定は fc85_core と同じで、20K の組立ては build.py が
// 一部を外す（DESIGNS の fc85_hdmi の params）。
`default_nettype none

module fc85_hdmi #(
    parameter integer ROM_AW = 13,
    parameter integer CART_AW = 0,
    parameter integer DRAW_EXT = 1,
    parameter integer DSP = 1,
    parameter integer FABRIC = 1,
    parameter integer VRAM_BRAM = 1,
    parameter integer AUDIO = 1,
    parameter integer TEMPORAL = 1,
    parameter integer MAIN_BRAM = 0,
    parameter integer UART_ASK = 0
) (
    input  wire        clk,             // 27 MHz
    output wire [5:0]  led,
    output wire        uart_tx,
    input  wire        uart_rx,
    output wire        tmds_clk_p,
    output wire        tmds_clk_n,
    output wire [2:0]  tmds_d_p,
    output wire [2:0]  tmds_d_n,
    output wire        O_sdram_clk,
    output wire        O_sdram_cke,
    output wire        O_sdram_cs_n,
    output wire        O_sdram_cas_n,
    output wire        O_sdram_ras_n,
    output wire        O_sdram_wen_n,
    output wire [3:0]  O_sdram_dqm,
    output wire [10:0] O_sdram_addr,
    output wire [1:0]  O_sdram_ba,
    inout  wire [31:0] IO_sdram_dq
);
    fc85_core #(
        .ROM_AW(ROM_AW), .CART_AW(CART_AW), .DRAW_EXT(DRAW_EXT), .DSP(DSP), .FABRIC(FABRIC),
        .VRAM_BRAM(VRAM_BRAM), .AUDIO(AUDIO), .TEMPORAL(TEMPORAL), .MAIN_BRAM(MAIN_BRAM), .UART_ASK(UART_ASK)
    ) core (
        .clk(clk), .led(led), .uart_tx(uart_tx), .uart_rx(uart_rx),
        .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n),
        .O_sdram_clk(O_sdram_clk), .O_sdram_cke(O_sdram_cke), .O_sdram_cs_n(O_sdram_cs_n),
        .O_sdram_cas_n(O_sdram_cas_n), .O_sdram_ras_n(O_sdram_ras_n), .O_sdram_wen_n(O_sdram_wen_n),
        .O_sdram_dqm(O_sdram_dqm), .O_sdram_addr(O_sdram_addr), .O_sdram_ba(O_sdram_ba), .IO_sdram_dq(IO_sdram_dq),
        .sysf_o(), .xm_ok(1'b0), .xm_cv(), .xm_cr(1'b0), .xm_cw(), .xm_ca(), .xm_cd(), .xm_cm(), .xm_rv(1'b0),
        .xm_rr(), .xm_rd(256'd0), .xm_st(4'd0)
    );
endmodule

`default_nettype wire
