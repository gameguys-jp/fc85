// A 基板の Staging RAM・文字 ROM の部（docs/spec/staging.md）の部品のつなぎ方。68000 の側は hostbus と試験台、
// B 基板の側（STB0 の RQ0N・RQ9N、OP の向き・幅、PA、U45–U47 の A 基板の側の FD）は試験台が受け持つ。
//
// 部品（staging.md §08）：PAL×2（staging_pal.v の STC・CRA）、HM6264P-10×8、MBM27256-20、74S158×4、74S157×4、
// 74S373×4、74LS245×3、74S244×2、74LS373、74LS244、74S74×2、74S04、74S32、74S11。部品の番号はまだ
// 振っていないので、インスタンスの名前は役目で付けた。
//
// - 74S158×4（m158）：選択は STC の SEL（High で CPU）。A の入力が Fabric の PA15–PA1、B の入力が CPU の A15–A1。
//   出力は反転のまま、下の 13 本を RAM の A12–A0 に、上の 2 本をバンクにする（16 本目は使わない）。
// - 74S04（s04）：C16N（74S74 の時計）と、バンクの 2 本の正の線（P15・P14）。3 個は余り。
// - バンクの選択（HM6264 の /CS1・CS2。74S158 の線 N15＝¬A15、N14＝¬A14 と 74S04 の正の線）：
//   バンク 0（A15・A14 ＝ 00）は /CS1＝P15・CS2＝N14、1（01）は P15・P14、2（10）は P14・P15、3（11）は N15・P14。
//   各バンクは上位バイト（D15–D8）と下位の 2 個。
// - 74S74 の 1 個目（ff_we）：FWUN・FWLN を C16N の立上りで取り直す（WE を h3 まで延ばす）。2 個目（ff_le）：
//   LE2 を取り直して FD のラッチの LE（FDLE）。1 個は余り。CLK→Q は 9 ns（hostbus の 74S74 と同じ）。
// - 74S32（s32）：CPU の WE（CWEN＋UDS、CWEN＋LDS）。74S11（s11）：バイトレーンの WE（Fabric の WE、延ばした WE、
//   CPU の WE の AND）と、DTACK の合わせ（BCT の DTKN と CRA の DTKN。SDTKN を hostbus の U18 へ。staging.md §05）。
// - 74S373×2（lat_c）：CPU の読出しのラッチ（LE2、/OE は ADEC1 の SOEN）。74LS245×2（cwb）：CPU の書込みの緩衝器
//   （D から SD、/G は CWBN）。74S373×2（lat_f）：FD のラッチ（FDLE、/OE は CRA の FDOEN）。74S244×2（fwb）：
//   Fabric の書込みの緩衝器（FD から SD、/G は FWBN）。
// - 74S157×4（m157）：文字 ROM の番地。選択は CRA の MS（High で Fabric の PA14–PA0、Low で CPU の A15–A1）。
//   MBM27256（rom）の /CE・/OE は接地。74LS245（rfd）：ROM から FD の上位（/G は RBOEN）。74LS373（lat_r）：
//   ROM から D15–D8（LE は CLE、/OE は ADEC1 の CROEN）。D7–D0 は 74LS244（ffb）が $FF を出す（/G は CROEN。DR-203）。
// - 確かめ（errors）：SD の線の出し手が 2 つ以上（RAM、74LS245、74S244）、FD の線の出し手が 2 つ以上（FD の
//   ラッチ、ROM の 74LS245）。HM6264 は書込みの間の番地の変わりと /OE（hm6264 の errors）。

`timescale 1ns / 1ps
`default_nettype none

module staging (
    input  wire        c16,
    // hostbus（BCT の位相と XWN、CPU の 16 MHz の 2 分周）
    input  wire        clk8,
    input  wire        f1,
    input  wire        f0,
    input  wire        xwn,
    // 68000
    input  wire [15:1] a,
    input  wire        asn,
    input  wire        udsn,
    input  wire        ldsn,
    inout  wire [15:0] d,
    // 解読（ADEC0・ADEC1）と DTACK
    input  wire        cromn,
    input  wire        soen,
    input  wire        croen,
    input  wire        dtkn,      // BCT の DTACK
    output wire        sdtkn,     // それと CRA の DTACK を合わせたもの（hostbus の U18 へ）
    // B 基板（STB0・OP・PA、U45–U47 の A 基板の側の FD）
    input  wire        rq0n,
    input  wire        rq9n,
    input  wire        opw,
    input  wire        opword,
    input  wire [15:0] pa,
    inout  wire [15:0] fd
);
    // ---------------------------------------------------------------- PAL
    wire sel, le2, roen, cwbn, cwen, fwbn, fwun, fwln;
    wire ms, k1n, k0, aq, cle, cra_dtkn, rboen, fdoen;
    stg_stc stc (
        .clk(c16), .ce(1'b1), .CLK8(clk8), .F0(f0), .F1(f1), .XWN(xwn), .RQ0N(rq0n), .OPW(opw), .OPWORD(opword),
        .PA0(pa[0]), .SEL(sel), .LE2(le2), .ROEN(roen), .CWBN(cwbn), .CWEN(cwen), .FWBN(fwbn), .FWUN(fwun),
        .FWLN(fwln));
    stg_cra cra (
        .clk(c16), .ce(1'b1), .CLK8(clk8), .F0(f0), .RQ9N(rq9n), .RQ0N(rq0n), .OPW(opw), .ASN(asn), .CROMN(cromn),
        .MS(ms), .K1N(k1n), .K0(k0), .AQ(aq), .CLE(cle), .DTKN(cra_dtkn), .RBOEN(rboen), .FDOEN(fdoen));

    // ---------------------------------------------------------------- Staging RAM の番地とバンク
    // 選択の部品の 16 本目は使わない（入力は 0）
    wire [16:1] a_p = {1'b0, a[15:1]};
    wire [16:1] pa_p = {1'b0, pa[15:1]};
    wire [15:0] pa_r = {1'b0, pa[14:0]};
    wire [15:0] ma_n;
    genvar k;
    generate
        for (k = 0; k < 4; k = k + 1) begin : m158
            ttl_74s158 m (
                .s(sel), .gn(1'b0), .a(pa_p[4 * k + 4:4 * k + 1]), .b(a_p[4 * k + 4:4 * k + 1]),
                .y(ma_n[4 * k + 3:4 * k]));
        end
    endgenerate
    wire [5:0] s04_y;
    ttl_74s04 s04 (.a({3'b111, ma_n[13], ma_n[14], c16}), .y(s04_y));
    wire c16n = s04_y[0];
    wire p15 = s04_y[1];
    wire p14 = s04_y[2];
    wire n15 = ma_n[14];
    wire n14 = ma_n[13];
    wire [12:0] ra = ma_n[12:0];

    // ---------------------------------------------------------------- WE、FD のラッチの LE、DTACK
    wire [1:0] ffwe_q, ffwe_qn, ffle_q, ffle_qn;
    ttl_74s74 #(.TPD(9.0), .INIT(2'b11)) ff_we (
        .clk({c16n, c16n}), .prn(2'b11), .clrn(2'b11), .d({fwln, fwun}), .q(ffwe_q), .qn(ffwe_qn));
    ttl_74s74 #(.TPD(9.0), .INIT(2'b00)) ff_le (
        .clk({c16n, c16n}), .prn(2'b11), .clrn(2'b11), .d({1'b0, le2}), .q(ffle_q), .qn(ffle_qn));
    wire fdle = ffle_q[0];
    wire [3:0] s32_y;
    ttl_74s32 s32 (.a({2'b00, cwen, cwen}), .b({2'b00, ldsn, udsn}), .y(s32_y));
    wire [2:0] s11_y;
    ttl_74s11 s11 (.a({dtkn, fwln, fwun}), .b({cra_dtkn, ffwe_q[1], ffwe_q[0]}), .c({1'b1, s32_y[1], s32_y[0]}),
                   .y(s11_y));
    wire weun = s11_y[0];
    wire weln = s11_y[1];
    assign sdtkn = s11_y[2];

    // ---------------------------------------------------------------- HM6264×8（SD の上位・下位）
    wire [15:0] sd;
    hm6264 r0h (.a(ra), .dq(sd[15:8]), .cs1n(p15), .cs2(n14), .oen(roen), .wen(weun));
    hm6264 r0l (.a(ra), .dq(sd[7:0]),  .cs1n(p15), .cs2(n14), .oen(roen), .wen(weln));
    hm6264 r1h (.a(ra), .dq(sd[15:8]), .cs1n(p15), .cs2(p14), .oen(roen), .wen(weun));
    hm6264 r1l (.a(ra), .dq(sd[7:0]),  .cs1n(p15), .cs2(p14), .oen(roen), .wen(weln));
    hm6264 r2h (.a(ra), .dq(sd[15:8]), .cs1n(p14), .cs2(p15), .oen(roen), .wen(weun));
    hm6264 r2l (.a(ra), .dq(sd[7:0]),  .cs1n(p14), .cs2(p15), .oen(roen), .wen(weln));
    hm6264 r3h (.a(ra), .dq(sd[15:8]), .cs1n(n15), .cs2(p14), .oen(roen), .wen(weun));
    hm6264 r3l (.a(ra), .dq(sd[7:0]),  .cs1n(n15), .cs2(p14), .oen(roen), .wen(weln));

    // ---------------------------------------------------------------- CPU の側
    ttl_74x373 lat_cu (.le(le2), .oen(soen), .d(sd[15:8]), .q(d[15:8]));
    ttl_74x373 lat_cl (.le(le2), .oen(soen), .d(sd[7:0]), .q(d[7:0]));
    ttl_74ls245 cwb_u (.dir(1'b1), .gn(cwbn), .a(d[15:8]), .b(sd[15:8]));
    ttl_74ls245 cwb_l (.dir(1'b1), .gn(cwbn), .a(d[7:0]), .b(sd[7:0]));

    // ---------------------------------------------------------------- Fabric の側
    ttl_74x373 lat_fu (.le(fdle), .oen(fdoen), .d(sd[15:8]), .q(fd[15:8]));
    ttl_74x373 lat_fl (.le(fdle), .oen(fdoen), .d(sd[7:0]), .q(fd[7:0]));
    ttl_74s244 fwb_u (.gn({fwbn, fwbn}), .a(fd[15:8]), .y(sd[15:8]));
    ttl_74s244 fwb_l (.gn({fwbn, fwbn}), .a(fd[7:0]), .y(sd[7:0]));

    // ---------------------------------------------------------------- 文字 ROM
    wire [15:0] rom_a;
    generate
        for (k = 0; k < 4; k = k + 1) begin : m157
            ttl_74s157 m (
                .s(ms), .gn(1'b0), .a(a_p[4 * k + 4:4 * k + 1]), .b(pa_r[4 * k + 3:4 * k]),
                .y(rom_a[4 * k + 3:4 * k]));
        end
    endgenerate
    wire [7:0] rom_q;
    mbm27256 rom (.a(rom_a[14:0]), .q(rom_q));
    ttl_74ls245 rfd (.dir(1'b1), .gn(rboen), .a(rom_q), .b(fd[15:8]));
    ttl_74x373 lat_r (.le(cle), .oen(croen), .d(rom_q), .q(d[15:8]));
    // D7–D0 の $FF：74LS244（入力は +5 V、/G は CROEN。DR-203。前は引上げの抵抗で、文字 ROM の 1 個の負荷に重かった）
    ttl_74ls244 ffb (.gn({croen, croen}), .a(8'hFF), .y(d[7:0]));

`ifndef SYNTHESIS
    // ---------------------------------------------------------------- 確かめ
    integer errors = 0;
    integer n;
    always @(c16) begin
        #20.0;
        n = (roen === 1'b0 && weun === 1'b1) + (cwbn === 1'b0) + (fwbn === 1'b0);
        if (n > 1) begin
            errors = errors + 1;
            $display("Staging：SD の上位を %0d つが出している（%0.1f）", n, $realtime);
        end
        n = (roen === 1'b0 && weln === 1'b1) + (cwbn === 1'b0) + (fwbn === 1'b0);
        if (n > 1) begin
            errors = errors + 1;
            $display("Staging：SD の下位を %0d つが出している（%0.1f）", n, $realtime);
        end
        if (fdoen === 1'b0 && rboen === 1'b0) begin
            errors = errors + 1;
            $display("Staging：FD を FD のラッチと文字 ROM が出している（%0.1f）", $realtime);
        end
    end

    // 部の中の食い違いの数（HM6264 の分を含む）
    function integer total_errors(input dummy);
        total_errors = errors + r0h.errors + r0l.errors + r1h.errors + r1l.errors + r2h.errors + r2l.errors
                       + r3h.errors + r3l.errors;
    endfunction

    // Staging RAM の語 w（68000 の番地の A15–A1）の中身。74S158 が番地を反転するので、RAM の中の位置は ¬w
    function [15:0] peek(input [14:0] w);
        reg [12:0] x;
        begin
            x = ~w[12:0];
            case (w[14:13])
                2'd0: peek = {r0h.mem[x], r0l.mem[x]};
                2'd1: peek = {r1h.mem[x], r1l.mem[x]};
                2'd2: peek = {r2h.mem[x], r2l.mem[x]};
                default: peek = {r3h.mem[x], r3l.mem[x]};
            endcase
        end
    endfunction
`endif
endmodule

`default_nettype wire
