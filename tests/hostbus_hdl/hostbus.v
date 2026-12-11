// A 基板の CPU・メモリ部（docs/spec/hostbus.md）の部品のつなぎ方。68000 と、窓の向こうのブロック（ACRTC、
// DOC などのブリッジ、入力、Staging RAM・文字 ROM・Boot ROM・カートリッジの本体）は試験台が受け持つ。
//
// 部品（hostbus.md §11）：PAL×5（hostbus_pal.v）、74S74×2、74LS14、7407、74LS138、74LS393×2、74LS163×3、
// 74LS30、74S11、74LS148、74S153×4、74S32、遅延線、MB8264A-10×16（DR-216。模型は ttl.v の hm4864）。
//
// - 74S74 の 1 個目：U1A が 16 MHz を 2 分周して CLK8（Q）と /CLK8（/Q）、U1B が HSYNC の同期化の 1 段目（HS1）。
//   A 基板では U1B を入力基板への CLK8I に使い、DRC の HS1 は映像の HS1（U84）を分け合う（a.toml の override。OI-134）
//   2 個目：U2A・U2B が電源投入のリセット（PORN）を /CLK8 の立上り（CPU の立下り）で 2 段に同期させて RESN。
//   CLK→Q は 9 ns とした（§03 の t_div）。
// - 時間切れ：74LS393（U8）を AS が High の間クリアし、/CLK8 の立下り（CPU の立上り）で数える。74LS30（U9）が
//   bit 0–5 の 63 を解読する（残りの 2 本は引上げ）。サイクルは 67 クロックで終わるので、64 から先は解読しない。
// - 見張り：74LS163×3（U10〜U12）が 16 MHz の立上りで数え、WCLN（DRC）で同期のクリア。桁上げは先見の
//   つなぎ（U10 の RCO を U11・U12 の ENP、U11 の RCO を U12 の ENT）。bit 7・bit 10 を DRC へ（DR-154）。
// - 行のカウンタ：74LS393（U13）を RCKN の立下りで数える。bit 0–7 が 74S153 のリフレッシュの行。
// - 74S153×4（U14〜U17）：S1＝RFBN、S0＝遅延線の 30 ns の口。C0・C1 がリフレッシュの行、C2 が列（A1–A8）、
//   C3 が行（A9–A16）。番地は A 基板の 74S244 で緩衝した LA（DR-203。68000 の番地の負荷を減らす）。
// - 74S11（U18）：DTACK（SDTKN・RASCN・IODTKN）、VPA（IACKN・IOVPAN）、RAS（RASCN・RRASN）。SDTKN は BCT の DTKN と
//   文字 ROM の調停器（CRA）の DTKN を、Staging RAM・文字 ROM の部の 74S11 の余りの 1 個で合わせたもの（DR-155。
//   docs/spec/staging.md §05。試験台が受け持つ）。
// - 74S32（U19）：CASU＝CASD＋UDS、CASL＝CASD＋LDS。3 個目と 4 個目は使わない。DRAM の WE は、A 基板の 74S244 で
//   緩衝した R/W（WEB。DR-203）。
// - 74LS148（U20）：IRQ1N〜IRQ7N を IPL2–IPL0 に（I0 は引上げ、/EI は接地）。
// - 74LS14（U21）：電源投入の RC を 2 段で整えて PORN、CPU の RESET を 2 段で周辺に配る（PRSTN）。PORN は 1 段目の
//   出力を 3 つの門で受けて分ける：U2 の 2 つの /CLR に 1 つずつと、7407 の 2 つ（74S74 の /CLR は 1 つ 6 mA で、
//   1 つの門の IOL 8 mA に 2 つは載らない。DR-203）。
//   7407（U22）：PORN で RESET と HALT を下げる。
// - 開放コレクタの線（IODTKN、IOVPAN、BRGN、IRQ）の引上げは試験台の側（tri1）。

`timescale 1ns / 1ps
`default_nettype none

module hostbus (
    input  wire        c16,       // 16 MHz
    input  wire        por_rc,    // 電源投入の RC の節（立ち上がるまで Low）
    // 68000
    input  wire [23:1] a,
    input  wire [16:1] la,        // 74S244 で緩衝した A16–A1（74S153 へ。DR-203）
    input  wire [2:0]  fc,
    input  wire        asn,
    input  wire        udsn,
    input  wire        ldsn,
    input  wire        rw,
    input  wire        web,       // 74S244 で緩衝した R/W（DRAM の WE。DR-203）
    inout  wire [15:0] d,
    output wire        clk8,
    output wire        dtackn,
    output wire        berrn,
    output wire        vpan,
    output wire [2:0]  ipln,
    inout  wire        resetn,    // 開放の線（7407 と 68000 の RESET 命令）
    output wire        haltn,
    // 窓の向こうのブロック
    input  wire        hsync,
    input  wire        cartpn,    // カートリッジが接地する
    input  wire        iodtkn,    // 各ブロックの DTACK（開放コレクタ）
    output wire        dtkn,      // BCT の DTACK（Staging・文字 ROM の部へ）
    input  wire        sdtkn,     // それと文字 ROM の調停器の DTACK を合わせたもの
    input  wire        iovpan,    // ACIA などの VPA（開放コレクタ）
    input  wire        brgn,      // ACRTC・DOC のブリッジが受けて待っている
    input  wire [7:1]  irqn,
    output wire [7:0]  win_n,     // 74LS138 の窓の選択（ACRTC、DOC、DSP bridge、ADPCM、Temporal、Fabric、入力、映像）
    output wire        romn,
    output wire        cromn,
    output wire        stgn,
    output wire        cartn,
    output wire        prgsn,
    output wire        ioan,      // 周辺の窓（入出力の部の BUF へ）
    output wire        iackn,
    output wire        ramn,
    output wire        w1n,
    output wire        roen,
    output wire        crdn,
    output wire        soen,      // Staging RAM の CPU の読出しのラッチの /OE
    output wire        croen,     // 文字 ROM の CPU の読出しのラッチの /OE
    output wire        f1,
    output wire        f0,
    output wire        xwn,
    output wire        resn,
    output wire        prstn
);
    // ---------------------------------------------------------------- クロックとリセット
    wire clk8n, hs1, hs1n;
    wire u2_q1, u2_q1n, u2_q2n;
    wire porn;
    wire [5:0] u21_y;
    wire [5:0] u22_y;
    ttl_74s74 #(.TPD(9.0), .INIT(2'b00)) u1 (
        .clk({c16, c16}), .prn(2'b11), .clrn(2'b11), .d({hsync, clk8n}),
        .q({hs1, clk8}), .qn({hs1n, clk8n}));
    ttl_74s74 #(.TPD(9.0), .INIT(2'b00)) u2 (
        .clk({clk8n, clk8n}), .prn(2'b11), .clrn({u21_y[4], porn}), .d({u2_q1, 1'b1}),
        .q({resn, u2_q1}), .qn({u2_q2n, u2_q1n}));
    // 74LS14：RC → 1 段目 → 2 段目が PORN（電源投入の間 Low）。5 段目・6 段目も 1 段目を受けて、U2 のもう一つの /CLR と
    // 7407 へ（PORN と同じ値）。RESET の線 → 3 段目 → 4 段目が PRSTN（周辺へ）
    ttl_74ls14 u21 (.a({u21_y[0], u21_y[0], u21_y[2], resetn, u21_y[0], por_rc}), .y(u21_y));
    assign porn = u21_y[1];
    assign prstn = u21_y[3];
    ttl_7407 u22 (.a({4'b1111, u21_y[5], u21_y[5]}), .y(u22_y));
    assign resetn = u22_y[0];
    assign haltn = u22_y[1];

    // ---------------------------------------------------------------- 解読
    hb_adec0 u3 (
        .A23(a[23]), .A22(a[22]), .A21(a[21]), .A20(a[20]), .A19(a[19]), .A18(a[18]), .A17(a[17]),
        .A16(a[16]), .A15(a[15]), .A14(a[14]), .A13(a[13]), .ASN(asn), .FC1(fc[1]), .FC0(fc[0]),
        .ROMN(romn), .CROMN(cromn), .RAMN(ramn), .STGN(stgn), .CARTN(cartn), .IOAN(ioan), .PRGSN(prgsn),
        .IACKN(iackn));
    hb_adec1 u4 (
        .ROMN(romn), .CROMN(cromn), .CARTN(cartn), .CARTPN(cartpn), .ASN(asn), .RW(rw), .STGN(stgn),
        .W1N(w1n), .ROEN(roen), .CRDN(crdn), .SOEN(soen), .CROEN(croen));
    ttl_74ls138 u5 (.sel(a[18:16]), .g1(1'b1), .g2an(ioan), .g2bn(a[12]), .yn(win_n));

    // ---------------------------------------------------------------- サイクルの終わり
    wire [3:0] u8_q1, u8_q2;
    wire c63n;
    wire bct_berrn, asqn;
    ttl_74ls393 u8 (.a({u8_q1[3], clk8n}), .clr({asn, asn}), .q1(u8_q1), .q2(u8_q2));
    ttl_74ls30 u9 (.a({2'b11, u8_q2[1:0], u8_q1}), .y(c63n));
    hb_bct u6 (
        .clk(c16), .ce(~clk8), .ASN(asn), .RW(rw), .W1N(w1n), .STGN(stgn), .C63N(c63n), .BRGN(brgn),
        .RESN(resn), .F1(f1), .F0(f0), .ASQN(asqn), .DTKN(dtkn), .BERRN(bct_berrn), .XWN(xwn));
    assign berrn = bct_berrn;

    // ---------------------------------------------------------------- Main RAM の制御とリフレッシュ
    wire hs2, rfqn, rascn, r1n, r2n, wcln;
    wire rfbn, b4, b3, b2, b1, b0, rrasn, rckn;
    wire [3:0] wd0, wd1, wd2;
    wire rco0, rco1, rco2;
    hb_drc u7 (
        .clk(c16), .ce(1'b1), .HS1(hs1), .WD7(wd1[3]), .WD10(wd2[2]), .ASN(asn), .RAMN(ramn), .CLK8(clk8),
        .RFBN(rfbn), .RESN(resn), .HS2(hs2), .RFQN(rfqn), .RASCN(rascn), .R1N(r1n), .R2N(r2n), .WCLN(wcln));
    hb_rfs u23 (
        .clk(c16), .ce(1'b1), .RFQN(rfqn), .RASCN(rascn), .CLK8(clk8), .RESN(resn),
        .RFBN(rfbn), .B4(b4), .B3(b3), .B2(b2), .B1(b1), .B0(b0), .RRASN(rrasn), .RCKN(rckn));
    ttl_74ls163 u10 (.clk(c16), .clrn(wcln), .loadn(1'b1), .enp(1'b1), .ent(1'b1), .d(4'h0), .q(wd0), .rco(rco0));
    ttl_74ls163 u11 (.clk(c16), .clrn(wcln), .loadn(1'b1), .enp(rco0), .ent(1'b1), .d(4'h0), .q(wd1), .rco(rco1));
    ttl_74ls163 u12 (.clk(c16), .clrn(wcln), .loadn(1'b1), .enp(rco0), .ent(rco1), .d(4'h0), .q(wd2), .rco(rco2));

    // 行のカウンタ
    wire [3:0] row_lo, row_hi;
    ttl_74ls393 u13 (.a({row_lo[3], rckn}), .clr(2'b00), .q1(row_lo), .q2(row_hi));
    wire [7:0] rrow = {row_hi, row_lo};

    // 遅延線：RASCN の 30 ns（74S153 の S0）と 70 ns（CAS）
    wire muxs, casd;
    delay_line #(.T1(30.0), .T2(70.0)) u24 (.in(rascn), .t1(muxs), .t2(casd));

    // 74S153×4：DRAM の番地（MA0–MA7）
    wire [7:0] ma;
    genvar k;
    generate
        for (k = 0; k < 4; k = k + 1) begin : mux
            ttl_74s153 m (
                .sa(muxs), .sb(rfbn), .g1n(1'b0), .g2n(1'b0),
                .c1({la[9 + 2 * k], la[1 + 2 * k], rrow[2 * k], rrow[2 * k]}),
                .c2({la[10 + 2 * k], la[2 + 2 * k], rrow[2 * k + 1], rrow[2 * k + 1]}),
                .y1(ma[2 * k]), .y2(ma[2 * k + 1]));
        end
    endgenerate

    // 74S11：DTACK、VPA、RAS
    wire [2:0] u18_y;
    ttl_74s11 u18 (.a({rascn, iackn, sdtkn}), .b({rrasn, iovpan, rascn}), .c({1'b1, 1'b1, iodtkn}), .y(u18_y));
    assign dtackn = u18_y[0];
    assign vpan = u18_y[1];
    wire rasn = u18_y[2];

    // 74S32：CAS（3 個目と 4 個目は使わない）。DRAM の WE は WEB
    wire [3:0] u19_y;
    ttl_74s32 u19 (.a({1'b0, 1'b0, casd, casd}), .b({1'b0, 1'b0, ldsn, udsn}), .y(u19_y));
    wire casun = u19_y[0];
    wire casln = u19_y[1];
    wire wen = web;

    // MB8264A-10×16：上位バイト（D15–D8）は CASU、下位（D7–D0）は CASL
    generate
        for (k = 0; k < 16; k = k + 1) begin : ram
            hm4864 #(.CHECK(k == 0)) chip (
                .rasn(rasn), .casn(k >= 8 ? casun : casln), .wen(wen), .a(ma), .din(d[k]), .dout(d[k]));
        end
    endgenerate

    // 74LS148：割込み
    ttl_74ls148 u20 (.in_n({irqn, 1'b1}), .ein(1'b0), .an(ipln));
endmodule

`default_nettype wire
