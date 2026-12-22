// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Mega 138K Dock：段 3 の全部入り（tang138k/fc85_138k.v と同じ口）の Main RAM と Staging RAM を、ブロック RAM
// でなく DDR3 に置く（DR-253、DR-254）。fc85 の 1 台（common/fc85_core.v の XT）の前に記憶ごとのキャッシュ
// （common/xmem.v）を置き、外れた行を DDR3 から読む間、1 台の時計を止める。DDR3 の IP とピンは ddr3_test.v と同じ
// （tang138k/ddr3.cst。PLL は pll_ddr3.v）。DDR3 の口は tang138k/xm_ddr3.v。
// 状態の行は fc85_138k と同じで、後ろに X（DDR3 から入れた行）、Y（1 台の時計を止めた 48 MHz の周期）、
// Z（{較正済み, 使える, マスクの向き, 向きが確かめられない}）を足す。
// ROM_AW・CART_AW は build.py が組むときに既定の値を書き換える。
`default_nettype none

module fc85_ddr3_138k #(
    parameter integer ROM_AW = 13,
    parameter integer CART_AW = 0
) (
    input  wire        clk,             // 50 MHz
    output wire        uart_tx,
    input  wire        uart_rx,
    output wire        tmds_clk_p,
    output wire        tmds_clk_n,
    output wire [2:0]  tmds_d_p,
    output wire [2:0]  tmds_d_n,
    output wire [14:0] ddr_addr,
    output wire [2:0]  ddr_bank,
    output wire        ddr_cs,
    output wire        ddr_ras,
    output wire        ddr_cas,
    output wire        ddr_we,
    output wire        ddr_ck,
    output wire        ddr_ck_n,
    output wire        ddr_cke,
    output wire        ddr_odt,
    output wire        ddr_reset_n,
    output wire [3:0]  ddr_dm,
    inout  wire [31:0] ddr_dq,
    inout  wire [3:0]  ddr_dqs,
    inout  wire [3:0]  ddr_dqs_n
);
    // ------------------------------------------------------------ 1 台
    wire sysf, xok, xcv, xcr, xcw, xrv, xrr;
    wire [19:0] xca;
    wire [15:0] xcd;
    wire [1:0] xcm;
    wire [255:0] xrd;
    wire [3:0] xst;
    fc85_core #(
        .ROM_AW(ROM_AW), .CART_AW(CART_AW), .DRAW_EXT(1), .DSP(1), .FABRIC(1), .VRAM_BRAM(1), .AUDIO(1),
        .TEMPORAL(1), .MAIN_BRAM(1), .UART_ASK(1), .XT(1)
    ) core (
        .clk(clk), .led(), .uart_tx(uart_tx), .uart_rx(uart_rx),
        .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n),
        .O_sdram_clk(), .O_sdram_cke(), .O_sdram_cs_n(), .O_sdram_cas_n(), .O_sdram_ras_n(), .O_sdram_wen_n(),
        .O_sdram_dqm(), .O_sdram_addr(), .O_sdram_ba(), .IO_sdram_dq(),
        .sysf_o(sysf), .xm_ok(xok), .xm_cv(xcv), .xm_cr(xcr), .xm_cw(xcw), .xm_ca(xca), .xm_cd(xcd), .xm_cm(xcm),
        .xm_rv(xrv), .xm_rr(xrr), .xm_rd(xrd), .xm_st(xst)
    );

    // ------------------------------------------------------------ PLL と DDR3 の IP
    wire pll_lock, memory_clk, pll_stop, clk_x1;
    pll_ddr3 u_pll (.clkin(clk), .enclk2(pll_stop), .clkout2(memory_clk), .lock(pll_lock));

    wire         cmd_ready, wr_data_rdy, rd_data_valid, rd_data_end, calib;
    wire         sr_ack, ref_ack, ddr_rst;
    wire [255:0] rd_data;
    wire         cmd_en, wr_go;
    wire [2:0]   cmd;
    wire [28:0]  addr;
    wire [255:0] wr_data;
    wire [31:0]  wr_mask;
    DDR3_Memory_Interface_Top u_ddr3 (
        .memory_clk(memory_clk), .pll_stop(pll_stop), .clk(clk), .rst_n(1'b1),
        .cmd_ready(cmd_ready), .cmd(cmd), .cmd_en(cmd_en), .addr(addr),
        .wr_data_rdy(wr_data_rdy), .wr_data(wr_data), .wr_data_en(wr_go), .wr_data_end(wr_go),
        .wr_data_mask(wr_mask),
        .rd_data(rd_data), .rd_data_valid(rd_data_valid), .rd_data_end(rd_data_end),
        .sr_req(1'b0), .ref_req(1'b0), .sr_ack(sr_ack), .ref_ack(ref_ack),
        .init_calib_complete(calib), .clk_out(clk_x1), .pll_lock(pll_lock), .burst(1'b0),
        .ddr_rst(ddr_rst),
        .O_ddr_addr(ddr_addr), .O_ddr_ba(ddr_bank), .O_ddr_cs_n(ddr_cs), .O_ddr_ras_n(ddr_ras),
        .O_ddr_cas_n(ddr_cas), .O_ddr_we_n(ddr_we), .O_ddr_clk(ddr_ck), .O_ddr_clk_n(ddr_ck_n),
        .O_ddr_cke(ddr_cke), .O_ddr_odt(ddr_odt), .O_ddr_reset_n(ddr_reset_n), .O_ddr_dqm(ddr_dm),
        .IO_ddr_dq(ddr_dq), .IO_ddr_dqs(ddr_dqs), .IO_ddr_dqs_n(ddr_dqs_n)
    );

    // ------------------------------------------------------------ DDR3 の口
    xm_ddr3 xm (
        .clk48(sysf), .ok(xok), .cv(xcv), .cr(xcr), .cw(xcw), .ca(xca), .cd(xcd), .cm(xcm),
        .rv(xrv), .rr(xrr), .rd(xrd), .st(xst),
        .hclk(sysf), .hwe(1'b0), .hwd(274'd0), .hfull(), .hrv(), .hrr(1'b0), .hrd(),
        .clk_x1(clk_x1), .calib(calib), .cmd_ready(cmd_ready), .cmd(cmd), .cmd_en(cmd_en), .addr(addr),
        .wr_data_rdy(wr_data_rdy), .wr_data(wr_data), .wr_data_en(wr_go), .wr_data_mask(wr_mask),
        .rd_data(rd_data), .rd_data_valid(rd_data_valid)
    );
endmodule

`default_nettype wire
