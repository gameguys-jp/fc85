// SPDX-License-Identifier: CERN-OHL-P-2.0
// A 基板の Staging RAM（docs/spec/staging.md §03）の FPGA 版。部品ごとの模型 tests/hostbus_hdl/staging.v の RAM の
// 側を、ブロック RAM（32K 語、バイトごとの書込み）に写した。STC は模型と同じ生成物（staging_pal.v）を 16 MHz の縁の
// 許可で回す。文字 ROM の側（CRA）は fc85_host.v にある。
//
// - 番地：SEL（High で CPU の A15–A1、Low で Fabric の PA15–PA1）。S のスロットは Fabric、X は CPU。
// - 書込み：RAM の WE の立上り（データを取る時点）を、16 MHz の縁に寄せる。Fabric は FWUN・FWLN が Low の周期の
//   終わりの縁（q3 の縁。回路は 74S74 で延ばした h3）、CPU は CWEN と UDS・LDS が Low の周期の終わりの縁（q2 と
//   q3 の縁。最後は q3）。データは S のスロットは FD、X は CPU の D。
// - ラッチ：LE2（q2 の間 High）の周期の終わりの縁（q3 の縁）で、RAM の値を取る。CPU の読出しのラッチは LE2 の間は
//   素通し。FD のラッチ（回路は h3 で閉じる）も同じ値にする：q3 から h3 の間に RAM の中身と番地は変わらない
//   （S のスロットの読出しでは書かず、CPU は X のスロットだけ）。
// - 中身の初期値は 0（エミュレータと同じ [V]）。
// - XT＝1 なら RAM を外（xmem.v のキャッシュの向こうの DDR3）に置き、番地・書込み・読む値を x_* でやりとりする。
//   x_need は、この縁で読む値を使うか：読む値は LE2 が High で RAM の /OE（ROEN）が Low の周期に使うので、縁の
//   後の周期の LE2・ROEN を PAL の式（staging.pal の STC）から先に求める（16 MHz の縁でだけ変わる）。CPU の
//   X のスロットは、CPU が Staging RAM を読んでいる（cpu_rd）ときだけ（ROEN は書込みでない X ごとに Low になる）。
//   DR-254。
`default_nettype none

module staging_fpga #(
    parameter integer XT = 0
) (
    input  wire        clk,        // 48 MHz
    input  wire        en16,
    // CPU・メモリ部（BCT の位相と XWN、CPU の 16 MHz の 2 分周）
    input  wire        clk8,
    input  wire        f1,
    input  wire        f0,
    input  wire        xwn,
    input  wire [15:1] a,
    input  wire        udsn,
    input  wire        ldsn,
    input  wire [15:0] din,
    output wire [15:0] cpu_q,      // CPU の読出しのラッチ（/OE は ADEC1 の SOEN）
    // Data Fabric（STB0 の RQ0N、OP の向き・幅、PA、FD）
    input  wire        rq0n,
    input  wire        opw,
    input  wire        opword,
    input  wire [15:0] pa,
    input  wire [15:0] fd,
    output wire [15:0] fd_q,       // FD のラッチ（/OE は CRA の FDOEN）
    // XT：外の RAM（語の番地、この縁で読む値を使うか、byte ごとの書込み、書く値、読んだ値）
    input  wire        cpu_rd,     // CPU が Staging RAM を読んでいる（ADEC の STGN が Low で R/W が High）
    output wire [14:0] x_adr,
    output wire        x_need,
    output wire        x_weu,
    output wire        x_wel,
    output wire [15:0] x_wd,
    input  wire [15:0] x_q
);
    wire sel, le2, roen, cwbn, cwen, fwbn, fwun, fwln;
    stg_stc stc (
        .clk(clk), .ce(en16), .CLK8(clk8), .F0(f0), .F1(f1), .XWN(xwn), .RQ0N(rq0n), .OPW(opw), .OPWORD(opword),
        .PA0(pa[0]), .SEL(sel), .LE2(le2), .ROEN(roen), .CWBN(cwbn), .CWEN(cwen), .FWBN(fwbn), .FWUN(fwun),
        .FWLN(fwln));

    wire [14:0] adr = sel ? a[15:1] : pa[15:1];
    wire weu = !fwun || (!cwen && !udsn);
    wire wel = !fwln || (!cwen && !ldsn);
    wire [15:0] wd = sel ? din : fd;
    wire [15:0] q;
    generate
        if (XT != 0) begin : g_x
            wire le2_n = en16 ? !(clk8 | f0) : le2;
            wire roen_n = en16 ? !((!clk8 & !f0 & !f1 & !rq0n & !opw) | (clk8 & !f0 & f1 & xwn) |
                                   (clk8 & f0 & !roen) | (!clk8 & !f0 & f1 & !roen)) : roen;
            assign x_need = le2_n && !roen_n && (!sel || cpu_rd);
            assign x_adr = adr;
            assign x_weu = en16 && weu;
            assign x_wel = en16 && wel;
            assign x_wd = wd;
            assign q = x_q;
`ifndef SYNTHESIS
            // 先に求めた LE2・ROEN が、縁の後の PAL の出力と同じか（初めは PAL の初期値 1）
            reg le2_p = 1'b1, roen_p = 1'b1;
            always @(posedge clk) begin
                le2_p <= le2_n;
                roen_p <= roen_n;
                if (le2_p != le2 || roen_p != roen) $display("staging_fpga: LE2・ROEN の先読みが PAL と合わない");
            end
`endif
        end else begin : g_b
            reg [7:0] mh [0:32767];
            reg [7:0] ml [0:32767];
`ifndef SYNTHESIS
            integer k;
            initial for (k = 0; k < 32768; k = k + 1) begin
                mh[k] = 8'd0;
                ml[k] = 8'd0;
            end
`endif
            reg [15:0] qr = 16'd0;
            always @(posedge clk) begin
                if (en16 && weu) mh[adr] <= wd[15:8];
                if (en16 && wel) ml[adr] <= wd[7:0];
                qr <= {mh[adr], ml[adr]};
            end
            assign q = qr;
            assign x_need = 1'b0;
            assign x_adr = 15'd0;
            assign x_weu = 1'b0;
            assign x_wel = 1'b0;
            assign x_wd = 16'd0;
        end
    endgenerate

    reg [15:0] lat = 16'd0;
    always @(posedge clk) if (en16 && le2) lat <= q;
    assign cpu_q = le2 ? q : lat;
    assign fd_q = lat;
endmodule

`default_nettype wire
