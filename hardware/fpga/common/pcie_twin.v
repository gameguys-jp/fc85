// SPDX-License-Identifier: CERN-OHL-P-2.0
// fc85 の 2 台（common/fc85_twin.v の tap_*）の画面と音を、PCI Express の TLP の口につなぐ（DR-262）。
// 台ごとの画面（pcie_line）、2 台の音（pcie_audio）、2 台への指図（pcie_ctl。DR-263）、TLP（pcie_app）を並べるだけ。IP に依らないので、
// 模擬（sim/pcie_sim.sv、sim/fc85_twin_sim.sv）でもこのまま使う。
`default_nettype none

module pcie_twin #(
    parameter integer ROM_AW = 0,       // pcie_ctl.v の 0x40 で PC に知らせる
    parameter integer BEND = 0
) (
    // 2 台（台 u は bit u など）
    input  wire [1:0]   tap_clk,
    input  wire [1:0]   tap_px_we,
    input  wire [15:0]  tap_px_x,
    input  wire [15:0]  tap_px_y,
    input  wire [7:0]   tap_px_idx,
    input  wire [1:0]   tap_pal_we,
    input  wire [7:0]   tap_pal_idx,
    input  wire [23:0]  tap_pal_rgb,
    input  wire [1:0]   tap_fe,
    input  wire [567:0] tap_snap,
    input  wire         sysf,           // 音の側の時計（止めない 48 MHz）
    input  wire         tap_a_tog,
    input  wire [31:0]  tap_a_l,
    input  wire [31:0]  tap_a_r,
    // 2 台への指図（common/fc85_twin.v の ctl_*。pcie_ctl.v）と、DDR3 の口（tang138k/xm_ddr3.v の h*。時計は clk）
    output wire [1:0]   ctl_hold,
    output wire [1:0]   ctl_cart,
    output wire [1:0]   ctl_doc,
    output wire [31:0]  ctl_pad,
    output wire         ctl_link,
    output wire         ctl_cut,
    output wire [1:0]   ctl_rxd,
    input  wire [1:0]   ctl_txd,
    output wire [1:0]   bw_we,          // ベンドの設定（時計は clk）
    output wire [35:0]  bw_d,
    output wire [31:0]  vid,            // NTSC の出力（common/ntsc_out.v）
    input  wire [31:0]  vst,
    output wire [63:0]  fx,             // USB-A の先の板へ渡す値（common/usb_fx.v）
    output wire         fx_t,
    input  wire [31:0]  ust,
    input  wire         ddr_ok,
    output wire         hwe,
    output wire [273:0] hwd,
    input  wire         hfull,
    input  wire         hrv,
    output wire         hrr,
    input  wire [255:0] hrd,
    // TLP の口（common/pcie_app.v）
    input  wire         clk,
    input  wire         rx_sop,
    input  wire [255:0] rx_data,
    input  wire [7:0]   rx_valid,
    input  wire [5:0]   rx_bardec,
    input  wire [7:0]   rx_err,
    output wire         rx_masknp,
    output wire         tx_sop,
    output wire         tx_eop,
    output wire [255:0] tx_data,
    output wire [7:0]   tx_valid,
    input  wire         tx_wait,
    input  wire [4:0]   ltssm,
    input  wire         linkup,
    input  wire [12:0]  busdev,
    input  wire [31:0]  credp,
    input  wire [31:0]  crednp,
    input  wire [31:0]  credcpl,
    output wire [127:0] dbg_h,
    output wire [63:0]  dbg_n
);
    wire [1:0] d_re, g_re, g_empty;
    wire [63:0] d_q;
    wire [23:0] g_q;
    wire a_re, at_re, at_empty;
    wire [31:0] a_q;
    pcie_line l0 (
        .clk(tap_clk[0]), .px_we(tap_px_we[0]), .px_x(tap_px_x[7:0]), .px_y(tap_px_y[7:0]), .px_idx(tap_px_idx[3:0]),
        .pal_we(tap_pal_we[0]), .pal_idx(tap_pal_idx[3:0]), .pal_rgb(tap_pal_rgb[11:0]), .frame_end(tap_fe[0]),
        .snap(tap_snap[283:0]),
        .rclk(clk), .d_re(d_re[0]), .d_q(d_q[31:0]), .g_re(g_re[0]), .g_q(g_q[11:0]), .g_empty(g_empty[0])
    );
    pcie_line l1 (
        .clk(tap_clk[1]), .px_we(tap_px_we[1]), .px_x(tap_px_x[15:8]), .px_y(tap_px_y[15:8]), .px_idx(tap_px_idx[7:4]),
        .pal_we(tap_pal_we[1]), .pal_idx(tap_pal_idx[7:4]), .pal_rgb(tap_pal_rgb[23:12]), .frame_end(tap_fe[1]),
        .snap(tap_snap[567:284]),
        .rclk(clk), .d_re(d_re[1]), .d_q(d_q[63:32]), .g_re(g_re[1]), .g_q(g_q[23:12]), .g_empty(g_empty[1])
    );
    pcie_audio au (
        .clk(sysf), .tog(tap_a_tog), .a_l(tap_a_l), .a_r(tap_a_r),
        .rclk(clk), .d_re(a_re), .d_q(a_q), .g_re(at_re), .g_empty(at_empty)
    );
    wire x_up, x_wv, m_take;
    wire [5:0] x_wa;
    wire [3:0] x_ra;
    wire [31:0] x_wd, x_rd, m_w;
    pcie_ctl #(.ROM_AW(ROM_AW), .BEND(BEND)) ctl (
        .clk(clk), .up(x_up), .w_v(x_wv), .w_a(x_wa), .w_d(x_wd), .r_a(x_ra), .r_d(x_rd), .m_take(m_take), .m_w(m_w),
        .hold(ctl_hold), .cart(ctl_cart), .doc(ctl_doc), .pad(ctl_pad), .link(ctl_link), .cut(ctl_cut), .bw_we(bw_we), .bw_d(bw_d),
        .rxd(ctl_rxd), .txd(ctl_txd), .vid(vid), .vst(vst), .fx(fx), .fx_t(fx_t), .ust(ust),
        .ddr_ok(ddr_ok), .hwe(hwe), .hwd(hwd), .hfull(hfull), .hrv(hrv), .hrr(hrr), .hrd(hrd)
    );
    pcie_app app (
        .clk(clk), .rx_sop(rx_sop), .rx_data(rx_data), .rx_valid(rx_valid), .rx_bardec(rx_bardec), .rx_err(rx_err),
        .rx_masknp(rx_masknp), .tx_sop(tx_sop), .tx_eop(tx_eop), .tx_data(tx_data), .tx_valid(tx_valid),
        .tx_wait(tx_wait), .ltssm(ltssm), .linkup(linkup), .busdev(busdev), .credp(credp), .crednp(crednp),
        .credcpl(credcpl), .d_re(d_re), .d_q(d_q), .g_re(g_re), .g_q(g_q), .g_empty(g_empty),
        .a_re(a_re), .a_q(a_q), .at_re(at_re), .at_empty(at_empty),
        .x_up(x_up), .x_wv(x_wv), .x_wa(x_wa), .x_wd(x_wd), .x_ra(x_ra), .x_rd(x_rd), .m_take(m_take), .m_w(m_w),
        .dbg_h(dbg_h), .dbg_n(dbg_n)
    );
endmodule

`default_nettype wire
