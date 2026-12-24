// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Mega 138K Dock の PCI Express（第 2 世代、2 レーン）。Gowin の SerDes の IP（SerDes_Top）と、その起動の
// 設定の書き直し（serdes_reinit）に、TLP の時計を渡して口を出す（DR-262）。どちらもリポジトリに入れず、Sipeed の例の
// フォルダから写す（build.py の PCIE_IP、docs/impl/fpga.md）。
// PERST# は使わない（IP のリセットは serdes_reinit が書き直した後だけ。例を板で動かしたときと同じ）。
// 観察の行は、PC から文字 p を 1 つ受けたときだけ 1 行送る（fc85_twin.v の dbg_ask・dbg_tx）：
//   PCIE S 今の LTSSM（10 が L0） V 見た LTSSM（bit ごと） U つながった回数 R 設定を書き直した回数 T 書けなかった数
//     K 基準の時計が 100 MHz B バスと装置の番号 N 受けた TLP・返した答え・送った書込み H 最後に受けた TLP の頭 4 語
//     C 書込みを送れる量（IP の値） W 送るのを待たされている
`default_nettype none

module pll_pcie (
    input  wire clkin,                  // 50 MHz
    output wire clkout,                 // 100 MHz（VCO 800 MHz、÷8）
    output wire lock
);
    PLL #(
        .FCLKIN("50"),
        .IDIV_SEL(1),
        .FBDIV_SEL(1),
        .MDIV_SEL(16),
        .ODIV0_SEL(8),
        .CLKOUT0_EN("TRUE"), .CLKOUT1_EN("FALSE"), .CLKOUT2_EN("FALSE"), .CLKOUT3_EN("FALSE"),
        .CLKOUT4_EN("FALSE"), .CLKOUT5_EN("FALSE"), .CLKOUT6_EN("FALSE")
    ) PLL_inst (
        .CLKIN(clkin), .CLKFB(1'b0), .RESET(1'b0), .PLLPWD(1'b0), .RESET_I(1'b0), .RESET_O(1'b0),
        .FBDSEL(6'd0), .IDSEL(6'd0), .MDSEL(7'd0), .MDSEL_FRAC(3'd0), .ODSEL0(7'd0), .ODSEL0_FRAC(3'd0),
        .ODSEL1(7'd0), .ODSEL2(7'd0), .ODSEL3(7'd0), .ODSEL4(7'd0), .ODSEL5(7'd0), .ODSEL6(7'd0),
        .DT0(4'd0), .DT1(4'd0), .DT2(4'd0), .DT3(4'd0), .ICPSEL(6'd0), .LPFRES(3'd0), .LPFCAP(2'd0),
        .PSSEL(3'd0), .PSDIR(1'b0), .PSPULSE(1'b0),
        .ENCLK0(1'b1), .ENCLK1(1'b0), .ENCLK2(1'b0), .ENCLK3(1'b0), .ENCLK4(1'b0), .ENCLK5(1'b0),
        .ENCLK6(1'b0),
        .SSCPOL(1'b0), .SSCON(1'b0), .SSCMDSEL(7'd0), .SSCMDSEL_FRAC(3'd0),
        .LOCK(lock), .CLKOUT0(clkout), .CLKOUT1(), .CLKOUT2(), .CLKOUT3(), .CLKOUT4(), .CLKOUT5(),
        .CLKOUT6(), .CLKFBOUT()
    );
endmodule

module pcie_138k (
    input  wire         clk50,
    output wire         clk,            // TLP の時計（100 MHz）
    output wire         rx_sop,
    output wire [255:0] rx_data,
    output wire [7:0]   rx_valid,
    output wire [5:0]   rx_bardec,
    output wire [7:0]   rx_err,
    input  wire         rx_masknp,
    input  wire         tx_sop,
    input  wire         tx_eop,
    input  wire [255:0] tx_data,
    input  wire [7:0]   tx_valid,
    output wire         tx_wait,
    output wire [4:0]   ltssm,
    output wire         linkup,
    output wire [12:0]  busdev,
    output wire [31:0]  credp,
    output wire [31:0]  crednp,
    output wire [31:0]  credcpl,
    // 観察の行
    input  wire [127:0] dbg_h,
    input  wire [63:0]  dbg_n,
    input  wire         sysf,           // UART の側（50 MHz）
    input  wire         dbg_ask,
    output wire         dbg_tx
);
    pll_pcie pll (.clkin(clk50), .clkout(clk), .lock());

    wire refclk, drp_clk, drp_ready, drp_wr, drp_rd, hold, ref_ok;
    wire [23:0] drp_addr;
    wire [31:0] drp_wrdata;
    wire [7:0] drp_strb, replays, timeouts;
    serdes_reinit reinit (
        .clk(clk), .refclk(refclk), .drp_clk(drp_clk), .drp_ready(drp_ready), .drp_addr(drp_addr),
        .drp_wrdata(drp_wrdata), .drp_strb(drp_strb), .drp_wr(drp_wr), .drp_rd(drp_rd), .hold_reset(hold),
        .refclk_ok(ref_ok), .replays(replays), .timeouts(timeouts)
    );
    SerDes_Top serdes (
        .PCIE_Controller_Top_pcie_rstn_i(~hold),
        .PCIE_Controller_Top_pcie_tl_clk_i(clk),
        .PCIE_Controller_Top_pcie_tl_rx_sop_o(rx_sop),
        .PCIE_Controller_Top_pcie_tl_rx_eop_o(),
        .PCIE_Controller_Top_pcie_tl_rx_data_o(rx_data),
        .PCIE_Controller_Top_pcie_tl_rx_valid_o(rx_valid),
        .PCIE_Controller_Top_pcie_tl_rx_bardec_o(rx_bardec),
        .PCIE_Controller_Top_pcie_tl_rx_err_o(rx_err),
        .PCIE_Controller_Top_pcie_tl_rx_wait_i(1'b0),
        .PCIE_Controller_Top_pcie_tl_rx_masknp_i(rx_masknp),
        .PCIE_Controller_Top_pcie_tl_tx_sop_i(tx_sop),
        .PCIE_Controller_Top_pcie_tl_tx_eop_i(tx_eop),
        .PCIE_Controller_Top_pcie_tl_tx_data_i(tx_data),
        .PCIE_Controller_Top_pcie_tl_tx_valid_i(tx_valid),
        .PCIE_Controller_Top_pcie_tl_tx_wait_o(tx_wait),
        // 割込みは使わない（PC は記憶の中の記録を見る）
        .PCIE_Controller_Top_pcie_tl_int_status_i(1'b0),
        .PCIE_Controller_Top_pcie_tl_int_req_i(1'b0),
        .PCIE_Controller_Top_pcie_tl_int_msinum_i(5'd0),
        .PCIE_Controller_Top_pcie_tl_int_ack_o(),
        .PCIE_Controller_Top_pcie_ltssm_o(ltssm),
        .PCIE_Controller_Top_pcie_tl_tx_creditsp_o(credp),
        .PCIE_Controller_Top_pcie_tl_tx_creditsnp_o(crednp),
        .PCIE_Controller_Top_pcie_tl_tx_creditscpl_o(credcpl),
        .PCIE_Controller_Top_pcie_tl_cfg_busdev_o(busdev),
        .PCIE_Controller_Top_pcie_linkup_o(linkup),
        .PCIE_Controller_Top_pcie_tl_drp_addr_i(drp_addr),
        .PCIE_Controller_Top_pcie_tl_drp_wrdata_i(drp_wrdata),
        .PCIE_Controller_Top_pcie_tl_drp_strb_i(drp_strb),
        .PCIE_Controller_Top_pcie_tl_drp_wr_i(drp_wr),
        .PCIE_Controller_Top_pcie_tl_drp_rd_i(drp_rd),
        .PCIE_Controller_Top_pcie_tl_drp_clk_o(drp_clk),
        .PCIE_Controller_Top_pcie_tl_drp_ready_o(drp_ready),
        .PCIE_Controller_Top_pcie_tl_drp_rddata_o(),
        .PCIE_Controller_Top_pcie_tl_drp_rd_valid_o(),
        .PCIE_Controller_Top_pcie_tl_drp_resp_o(),
        .serdes_refclk_o(refclk)
    );

    // ---------------------------------------------------------------- 観察
    reg [4:0] lt1 = 0, lt2 = 0, lt3 = 0;
    reg [31:0] seen = 0;
    reg [2:0] up = 0;
    reg [7:0] ups = 0;
    reg wt = 1'b0;
    always @(posedge clk) begin
        lt1 <= ltssm;
        lt2 <= lt1;
        lt3 <= lt2;
        if (lt3 == lt2) seen[lt3] <= 1'b1;      // 移り変わりの途中の値は数えない
        up <= {up[1:0], linkup};
        if (up[2:1] == 2'b01) ups <= ups + 8'd1;
        wt <= tx_wait && tx_valid != 8'd0;
    end
    // ほとんど動かない値を UART の時計で取る（動いている最中なら桁が混ざることがある。もう一度頼めばよい）
    status_uart #(
        .LEN(118),
        .TPL({"PCIE S%% V%%%%%%%% U%% R%% T%% K% B%%%% N%%%% %%%% %%%%%%%% ",
              "H%%%%%%%% %%%%%%%% %%%%%%%% %%%%%%%% C%%%%%%%% W%"}),
        .NDIG(78),
        .DIV(434)
    ) st (
        .clk(sysf), .send(dbg_ask),
        .v({3'd0, lt3, seen, ups, replays, timeouts, 3'd0, ref_ok, 3'd0, busdev, dbg_n, dbg_h, credp, 3'd0, wt}),
        .tx(dbg_tx)
    );
endmodule

`default_nettype wire
