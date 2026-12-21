// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Mega 138K Dock：段 3 の全部入り（docs/impl/fpga.md §04。DR-250）。fc85 の 1 台（common/fc85_core.v）を、
// 模擬 sim.py の既定と同じ口（描画の CPY・SCPY・APLL、DSP 子基板、Data Fabric と ACRTC の DMA、VRAM のブロック
// RAM、ADPCM・本体 DAC、Temporal 子基板）で置き、Main RAM もブロック RAM にして SDRAM を使わない。板ごとの部品は
// tang138k/pll48.v（50 → 48 MHz）と tang138k/hdmi_fb.v（720p に縦横 3 倍）。
// 状態の行は PC から 1 バイト受けると送り始め、もう 1 バイトで止まる（構成の直後は送らない。OI-145）。
// ROM_AW・CART_AW は build.py が組むときに既定の値を書き換える（Gowin の道具は top の parameter を外から
// 変えられない）。
`default_nettype none

module fc85_138k #(
    parameter integer ROM_AW = 13,
    parameter integer CART_AW = 0
) (
    input  wire       clk,          // 50 MHz
    output wire       uart_tx,
    input  wire       uart_rx,
    output wire       tmds_clk_p,
    output wire       tmds_clk_n,
    output wire [2:0] tmds_d_p,
    output wire [2:0] tmds_d_n
);
    fc85_core #(
        .ROM_AW(ROM_AW), .CART_AW(CART_AW), .DRAW_EXT(1), .DSP(1), .FABRIC(1), .VRAM_BRAM(1), .AUDIO(1),
        .TEMPORAL(1), .MAIN_BRAM(1), .UART_ASK(1)
    ) core (
        .clk(clk), .led(), .uart_tx(uart_tx), .uart_rx(uart_rx),
        .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n),
        .O_sdram_clk(), .O_sdram_cke(), .O_sdram_cs_n(), .O_sdram_cas_n(), .O_sdram_ras_n(), .O_sdram_wen_n(),
        .O_sdram_dqm(), .O_sdram_addr(), .O_sdram_ba(), .IO_sdram_dq(),
        .sysf_o(), .xm_ok(1'b0), .xm_cv(), .xm_cr(1'b0), .xm_cw(), .xm_ca(), .xm_cd(), .xm_cm(), .xm_rv(1'b0),
        .xm_rr(), .xm_rd(256'd0), .xm_st(4'd0)
    );
endmodule

`default_nettype wire
