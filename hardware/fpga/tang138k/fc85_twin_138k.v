// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Mega 138K Dock：fc85 の 2 台（common/fc85_twin.v。DR-255）。2 台の Main RAM と Staging RAM を 1 つの DDR3 に
// 置く（tang138k/xm_ddr3.v の N＝2。DDR3 の IP とピンは fc85_ddr3_138k と同じ）。画面は 2 台を左右に並べ、音は
// 足して HDMI に出す。状態の行は fc85_twin.v の頭。
// ROM_AW・CART_AW・CART_B_AW は build.py が組むときに既定の値を書き換える。
`default_nettype none

module fc85_twin_138k #(
    parameter integer ROM_AW = 13,
    parameter integer CART_AW = 0,
    parameter integer CART_B_AW = 0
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
    // ------------------------------------------------------------ 2 台
    wire sysf, xok;
    wire [1:0] xcv, xcr, xcw, xrv, xrr;
    wire [39:0] xca;
    wire [31:0] xcd;
    wire [3:0] xcm, xst;
    wire [511:0] xrd;
    fc85_twin #(.ROM_AW(ROM_AW), .CART_AW(CART_AW), .CART_B_AW(CART_B_AW)) tw (
        .clk(clk), .uart_tx(uart_tx), .uart_rx(uart_rx),
        .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n),
        .sysf_o(sysf), .xm_ok(xok), .xm_cv(xcv), .xm_cr(xcr), .xm_cw(xcw), .xm_ca(xca), .xm_cd(xcd), .xm_cm(xcm),
        .xm_rv(xrv), .xm_rr(xrr), .xm_rd(xrd), .xm_st(xst),
        .ctl_hold(2'b00), .ctl_cart(2'b00), .ctl_doc(2'b00), .ctl_pad(32'd0), .ctl_link(1'b1), .ctl_cut(1'b0), .bw_clk(1'b0), .bw_we(2'b00), .bw_d(36'd0),
        .ctl_rxd(2'b11), .ctl_txd(),
        .tap_clk(), .tap_px_we(), .tap_px_x(), .tap_px_y(), .tap_px_idx(), .tap_pal_we(), .tap_pal_idx(),
        .tap_pal_rgb(), .tap_fe(), .tap_snap(), .tap_a_tog(), .tap_a_l(), .tap_a_r(), .dbg_ask(), .dbg_tx(1'b1)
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

    // ------------------------------------------------------------ DDR3 の口（2 台）
    xm_ddr3 #(.N(2)) xm (
        .clk48(sysf), .ok(xok), .cv(xcv), .cr(xcr), .cw(xcw), .ca(xca), .cd(xcd), .cm(xcm),
        .rv(xrv), .rr(xrr), .rd(xrd), .st(xst),
        .hclk(sysf), .hwe(1'b0), .hwd(274'd0), .hfull(), .hrv(), .hrr(1'b0), .hrd(),
        .clk_x1(clk_x1), .calib(calib), .cmd_ready(cmd_ready), .cmd(cmd), .cmd_en(cmd_en), .addr(addr),
        .wr_data_rdy(wr_data_rdy), .wr_data(wr_data), .wr_data_en(wr_go), .wr_data_mask(wr_mask),
        .rd_data(rd_data), .rd_data_valid(rd_data_valid)
    );
endmodule

`default_nettype wire
