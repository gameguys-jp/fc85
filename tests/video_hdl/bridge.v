// A 基板の映像の部の ACRTC のブリッジの模型（docs/spec/video.md §04。DR-168）：ABR・ADC と、CS の 74S74・74ALS32、
// R/W・RS の 74S157、CPU のデータの 74LS245×2、Fabric のデータの 74LS373×2・74LS244×2、同期化の 74LS175×2。
// ACRTC（HD63484）と B 基板（P1A と Fabric の OP・FD）は試験台が記録からピンを出す。
//
// - 部品は video.md §02・§11 の表のとおり。PAL は video_pal.v（tools/video/pal/video.pal から生成）、TTL は
//   tests/hostbus_hdl/ttl.v。
// - 74S260（Z1・Z2）と 74S74 は、基板では VDC・HS1 と分け合う（video.v）。ここでは別に置く。
// - CS の 74S74 の CLK→Q を 20 ns とし、CS↓ を CQ の縁の 51.25 ns 後にする（エミュレータの T_CS。74ALS32 は 0）。
// - 74LS175 の D は 10 ns 遅らせて入れる（151 単位。エミュレータの LS の判定点：縁の 10 ns 前までに変わった値を
//   取る）。ほかの部品の遅れは 0。
// - Fabric の RS は GND [P]（ACRTC は DMA のサイクルで RS を見ない）。74S157 の残りの 2 個は使わない。
// - 同期化の出力は High で効く：DTS（DTACK を見た。ABR と P1A へ）、RDY1（DREQ）、DNS（DONE。1 段）。

`timescale 1ns / 1ps
`default_nettype none
`ifndef HB_DLY
`ifdef SYNTHESIS
`define HB_DLY(x)
`else
`define HB_DLY(x) #(x)
`endif
`endif

module vbridge (
    // 68000 の側
    input  wire        c16,
    input  wire        clk8,
    input  wire        f0,
    input  wire [11:1] a,
    input  wire        winn,     // 74LS138 の ACRTC の窓（hostbus.md §04 の出力 0）
    input  wire        asn,
    input  wire        udsn,
    input  wire        ldsn,
    input  wire        rw,
    inout  wire [15:0] d,
    inout  wire        iodtkn,   // DTACK の線（ADC の IODTKN。3 ステート）
    inout  wire        brgn,     // ブリッジの待ちの印（ADC の BRGN。3 ステート。DR-079）
    // ACRTC の側
    output wire        csn,
    output wire        acrw,     // R/W（74S157）
    output wire        acrs,     // RS（74S157）
    output wire        dackn,    // DACK（ABR の FON）
    inout  wire [15:0] acd,
    input  wire        acdtn,    // ACRTC の DTACK
    input  wire        dreqn,
    input  wire        donen,
    // B 基板の側（P1A と Fabric）
    input  wire        dkfn,     // P1A の DACKN
    input  wire        opw,      // OP の向き（H が ACRTC への書込み）
    inout  wire [15:0] fd,
    output wire        dts,
    output wire        rdy1,
    output wire        dns
);
    localparam real TS = 151.0 * 62.5 / 945.0;   // 74LS175 の判定点（10 ns）

    // ---------------------------------------------------------------- 窓の解読と答え（ADC、74S260）
    wire z1, z2, seln, cbn, cqn, wqn;
    ttl_74s260 u_z (.a(a[6:2]), .b(a[11:7]), .y1(z1), .y2(z2));
    vid_adc u_adc (
        .WINN(winn), .Z1(z1), .Z2(z2), .RW(rw), .UDSN(udsn), .LDSN(ldsn), .ASN(asn), .CQN(cqn), .ACDTN(acdtn),
        .WQN(wqn), .SELN(seln), .CBN(cbn), .IODTKN(iodtkn), .BRGN(brgn));

    // ---------------------------------------------------------------- 調停（ABR）
    wire fsn, fsdn, fon, rl, rhn, fwn;
    vid_abr u_abr (
        .clk(c16), .ce(1'b1), .CLK8(clk8), .F0(f0), .ASN(asn), .SELN(seln), .DKFN(dkfn), .OPW(opw), .DTS(dts),
        .RW(rw), .CQN(cqn), .FSN(fsn), .FSDN(fsdn), .FON(fon), .RL(rl), .RHN(rhn), .FWN(fwn), .WQN(wqn));
    assign dackn = fon;

    // CS：CQN を C16N の立上りで 74S74 に取り直し、74ALS32 で ASN と OR する（74S32 の入力の 2 mA は ACRTC の DTACK と
    // 68000 の AS に重いので ALS にした。DR-203）
    wire cqdn, cq_nc;
    ttl_74s74 #(.TPD(20.0), .INIT(2'b01)) u_cs (
        .clk({1'b0, ~c16}), .prn(2'b11), .clrn(2'b11), .d({1'b0, cqn}), .q({cq_nc, cqdn}), .qn());
    wire [3:0] or_y;
    wire dtfn;
    ttl_74s32 u_or (.a({2'b00, acdtn, cqdn}), .b({2'b00, fon, asn}), .y(or_y));
    assign csn = or_y[0];
    assign dtfn = or_y[1];

    // R/W・RS：FSN が High なら CPU（R/W、A1）、Low なら Fabric（OPW、GND）
    wire [3:0] sel_y;
    ttl_74s157 u_sel (.s(fsn), .gn(1'b0), .a({2'b00, 1'b0, opw}), .b({2'b00, a[1], rw}), .y(sel_y));
    assign acrw = sel_y[0];
    assign acrs = sel_y[1];

    // ---------------------------------------------------------------- データ
    // CPU と ACRTC の間：DIR＝WQN（H で ACD → D）、/G＝CBN
    ttl_74ls245 u_cb0 (.dir(wqn), .gn(cbn), .a(acd[7:0]), .b(d[7:0]));
    ttl_74ls245 u_cb1 (.dir(wqn), .gn(cbn), .a(acd[15:8]), .b(d[15:8]));
    // DMA の読出し：ACD を RL の間通し、RHN の間 FD に出す
    ttl_74x373 u_rl0 (.le(rl), .oen(rhn), .d(acd[7:0]), .q(fd[7:0]));
    ttl_74x373 u_rl1 (.le(rl), .oen(rhn), .d(acd[15:8]), .q(fd[15:8]));
    // DMA の書込み：FD を FWN の間 ACD に出す
    ttl_74s244 u_fw0 (.gn({fwn, fwn}), .a(fd[7:0]), .y(acd[7:0]));
    ttl_74s244 u_fw1 (.gn({fwn, fwn}), .a(fd[15:8]), .y(acd[15:8]));

    // ---------------------------------------------------------------- 同期化（74LS175×2、C16）
    // u_sa：DREQ の 1 段目・2 段目、DTACK（DTF）の 1 段目・2 段目。u_sb：DONE の 1 段（残りの 3 個は使わない）
    wire dreqn_d, rq1_d, dtfn_d, dt1_d, donen_d;
    wire [3:0] sa_q, sa_qn, sb_q, sb_qn;
    assign `HB_DLY(TS) dreqn_d = dreqn;
    assign `HB_DLY(TS) rq1_d = sa_q[0];
    assign `HB_DLY(TS) dtfn_d = dtfn;
    assign `HB_DLY(TS) dt1_d = sa_q[2];
    assign `HB_DLY(TS) donen_d = donen;
    ttl_74ls175 #(.INIT(4'hF)) u_sa (
        .clk(c16), .clrn(1'b1), .d({dt1_d, dtfn_d, rq1_d, dreqn_d}), .q(sa_q), .qn(sa_qn));
    ttl_74ls175 #(.INIT(4'hF)) u_sb (.clk(c16), .clrn(1'b1), .d({3'b111, donen_d}), .q(sb_q), .qn(sb_qn));
    assign rdy1 = sa_qn[1];
    assign dts = sa_qn[3];
    assign dns = sb_qn[0];
endmodule

`default_nettype wire
