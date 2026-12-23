// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Mega 138K Dock：fc85 の 2 台（fc85_twin_138k.v と同じもの）に、PCI Express で PC に画面と音を送る回路を足す
// （common/pcie_twin.v と pcie_138k.v。DR-262）。HDMI と音、状態の行は fc85_twin_138k と同じに出る。
// カートリッジは DDR3 に置き、PC が入れる（common/pcie_ctl.v。DR-263）。PC が入れるまでは、カートリッジのない 2 台が
// 動く。ROM_AW は build.py が組むときに既定の値を書き換える。
`default_nettype none

module fc85_twin_pcie_138k #(
    parameter integer ROM_AW = 13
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
    wire [1:0] tap_clk, tap_px_we, tap_pal_we, tap_fe;
    wire [15:0] tap_px_x, tap_px_y;
    wire [7:0] tap_px_idx, tap_pal_idx;
    wire [23:0] tap_pal_rgb;
    wire [567:0] tap_snap;
    wire tap_a_tog, dbg_ask, dbg_tx;
    wire [1:0] ctl_hold, ctl_cart, ctl_doc, ctl_rxd, ctl_txd;
    wire [31:0] ctl_pad;
    wire [1:0] bw_we;
    wire [35:0] bw_d;
    wire ctl_link, ctl_cut, tclk, hwe, hfull, hrv, hrr;
    wire [273:0] hwd;
    wire [255:0] hrd;
    wire [31:0] tap_a_l, tap_a_r;
    fc85_twin #(.ROM_AW(ROM_AW), .CART_EXT(1), .DOC(1), .BEND(1)) tw (
        .clk(clk), .uart_tx(uart_tx), .uart_rx(uart_rx),
        .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n),
        .sysf_o(sysf), .xm_ok(xok), .xm_cv(xcv), .xm_cr(xcr), .xm_cw(xcw), .xm_ca(xca), .xm_cd(xcd), .xm_cm(xcm),
        .xm_rv(xrv), .xm_rr(xrr), .xm_rd(xrd), .xm_st(xst),
        .ctl_hold(ctl_hold), .ctl_cart(ctl_cart), .ctl_doc(ctl_doc), .ctl_pad(ctl_pad), .ctl_link(ctl_link), .ctl_cut(ctl_cut), .ctl_rxd(ctl_rxd),
        .bw_clk(tclk), .bw_we(bw_we), .bw_d(bw_d),
        .ctl_txd(ctl_txd),
        .tap_clk(tap_clk), .tap_px_we(tap_px_we), .tap_px_x(tap_px_x), .tap_px_y(tap_px_y), .tap_px_idx(tap_px_idx),
        .tap_pal_we(tap_pal_we), .tap_pal_idx(tap_pal_idx), .tap_pal_rgb(tap_pal_rgb), .tap_fe(tap_fe),
        .tap_snap(tap_snap), .tap_a_tog(tap_a_tog), .tap_a_l(tap_a_l), .tap_a_r(tap_a_r),
        .dbg_ask(dbg_ask), .dbg_tx(dbg_tx)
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
    xm_ddr3 #(.N(2), .HOST(1)) xm (
        .clk48(sysf), .ok(xok), .cv(xcv), .cr(xcr), .cw(xcw), .ca(xca), .cd(xcd), .cm(xcm),
        .rv(xrv), .rr(xrr), .rd(xrd), .st(xst),
        .hclk(tclk), .hwe(hwe), .hwd(hwd), .hfull(hfull), .hrv(hrv), .hrr(hrr), .hrd(hrd),
        .clk_x1(clk_x1), .calib(calib), .cmd_ready(cmd_ready), .cmd(cmd), .cmd_en(cmd_en), .addr(addr),
        .wr_data_rdy(wr_data_rdy), .wr_data(wr_data), .wr_data_en(wr_go), .wr_data_mask(wr_mask),
        .rd_data(rd_data), .rd_data_valid(rd_data_valid)
    );

    // ------------------------------------------------------------ PCI Express
    wire rx_sop, rx_masknp, tx_sop, tx_eop, tx_wait, linkup;
    wire [255:0] rx_data, tx_data;
    wire [7:0] rx_valid, rx_err, tx_valid;
    wire [5:0] rx_bardec;
    wire [4:0] ltssm;
    wire [12:0] busdev;
    wire [31:0] credp, crednp, credcpl;
    wire [127:0] dbg_h;
    wire [63:0] dbg_n;
    pcie_twin #(.ROM_AW(ROM_AW), .BEND(1)) px (
        .tap_clk(tap_clk), .tap_px_we(tap_px_we), .tap_px_x(tap_px_x), .tap_px_y(tap_px_y), .tap_px_idx(tap_px_idx),
        .tap_pal_we(tap_pal_we), .tap_pal_idx(tap_pal_idx), .tap_pal_rgb(tap_pal_rgb), .tap_fe(tap_fe),
        .tap_snap(tap_snap), .tap_a_tog(tap_a_tog), .tap_a_l(tap_a_l), .tap_a_r(tap_a_r), .sysf(sysf),
        .ctl_hold(ctl_hold), .ctl_cart(ctl_cart), .ctl_doc(ctl_doc), .ctl_pad(ctl_pad), .ctl_link(ctl_link), .ctl_cut(ctl_cut), .ctl_rxd(ctl_rxd),
        .bw_we(bw_we), .bw_d(bw_d),
        .ctl_txd(ctl_txd), .ddr_ok(xok),
        .hwe(hwe), .hwd(hwd), .hfull(hfull), .hrv(hrv), .hrr(hrr), .hrd(hrd),
        .clk(tclk), .rx_sop(rx_sop), .rx_data(rx_data), .rx_valid(rx_valid), .rx_bardec(rx_bardec), .rx_err(rx_err),
        .rx_masknp(rx_masknp), .tx_sop(tx_sop), .tx_eop(tx_eop), .tx_data(tx_data), .tx_valid(tx_valid),
        .tx_wait(tx_wait), .ltssm(ltssm), .linkup(linkup), .busdev(busdev), .credp(credp), .crednp(crednp),
        .credcpl(credcpl), .dbg_h(dbg_h), .dbg_n(dbg_n)
    );
    pcie_138k pcie (
        .clk50(clk), .clk(tclk), .rx_sop(rx_sop), .rx_data(rx_data), .rx_valid(rx_valid), .rx_bardec(rx_bardec),
        .rx_err(rx_err), .rx_masknp(rx_masknp), .tx_sop(tx_sop), .tx_eop(tx_eop), .tx_data(tx_data),
        .tx_valid(tx_valid), .tx_wait(tx_wait), .ltssm(ltssm), .linkup(linkup), .busdev(busdev), .credp(credp),
        .crednp(crednp), .credcpl(credcpl), .dbg_h(dbg_h), .dbg_n(dbg_n),
        .sysf(sysf), .dbg_ask(dbg_ask), .dbg_tx(dbg_tx)
    );
endmodule

`default_nettype wire
