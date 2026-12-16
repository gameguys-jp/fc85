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
`default_nettype none

module staging_fpga (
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
    output wire [15:0] fd_q        // FD のラッチ（/OE は CRA の FDOEN）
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
    reg [7:0] mh [0:32767];
    reg [7:0] ml [0:32767];
`ifndef SYNTHESIS
    integer k;
    initial for (k = 0; k < 32768; k = k + 1) begin
        mh[k] = 8'd0;
        ml[k] = 8'd0;
    end
`endif
    reg [15:0] q = 16'd0;
    always @(posedge clk) begin
        if (en16 && weu) mh[adr] <= wd[15:8];
        if (en16 && wel) ml[adr] <= wd[7:0];
        q <= {mh[adr], ml[adr]};
    end

    reg [15:0] lat = 16'd0;
    always @(posedge clk) if (en16 && le2) lat <= q;
    assign cpu_q = le2 ? q : lat;
    assign fd_q = lat;
endmodule

`default_nettype wire
