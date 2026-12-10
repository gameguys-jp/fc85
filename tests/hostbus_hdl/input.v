// A 基板の入出力の部（docs/spec/input.md。DR-164）の部品のつなぎ方。入力基板（DR-165）の 22 個のうち ACIA を除く
// 21 個と、A に残る BUF・B 基板へのデータの緩衝器 74LS245×2。ACIA（HD6850）、PC900、MIDI の 7407、番地と制御の
// 74LS244×3（いつも開く）、拡張の 74LS244 は入れない（ACIA の答えの VPA と選択 ACS は DEC が出すので、それを見る）。
//
// 部品（input.md §11）：PAL×5（input_pal.v）、74LS377×2、74S374×2、74LS688×2、74S258×2、74S257、74LS670×4、
// 74LS244、74LS393、74LS74、74S74、74S03、ADC0809、74LS245×2。
//
// - IRQ・SEQ は CLK8 の立上り（16 MHz の縁と ce に直した）。74LS377・74S374・74LS74・74S74 は CLK8 の立上り、74LS393 の
//   前半は CLK8 の立下りで数え、QD（500 kHz）が ADC の CLOCK。後半は INC の立下りで数え、Q2–Q0 がチャネル。
// - パッド：padan・padbn（押すと Low。引上げは試験台の側）→ 1 段目の 74LS377 → 2 段目の 74S374（DR-214）→ 74S258
//   （A1 で選び、反転）→ D7–D0。74LS688 が 1 段目と 2 段目を比べて EQAN・EQBN。
// - STATUS・ENABLE の D0・D1・D3（縁で替わる保留と許可）は 74S257（usel。/G ＝ IRD の SENN、S ＝ A1）が出し、D2・D4–D7
//   は IRD が出す（DR-214）。
// - 74S74（uwq）は IRQ の WQ と同じく WSN を 1 縁遅らせ、/Q の WQF を 74S03 に渡す（PAL の tCO 15 を通さない。DR-214）。
//   2 つ目の FF は使わない。
// - 74S03：A ＝ AS（ASN の反転、引上げ）、B ＝ WQF∧AS → IODTKN、C ＝ IRQ → レベル 1 の線、D は使わない。
// - 74LS670：組 0（語 0〜3）は /GW ＝ WE0N、/GR ＝ AX0N、組 1 は WE1N・AX1N。書込みの番地 WB・WA ＝ Q1・Q0、
//   読出しの番地 RB・RA ＝ A2・A1。下位の 4 bit と上位の 4 bit で 2 個ずつ。
// - 74LS244：入力を接地し、/G ＝ ZRN で D15–D8 に 0。
// - 74LS245×2：/G ＝ BDEN、DIR ＝ BDIR（A 側が 68000 の D、B 側が B 基板への bd）。
// - 電源投入：IRQ・SEQ の登録は、RESET の間（RSTN が Low）にリセットの状態になる。模型の初めの値もその状態に
//   した（PAL の電源投入の値は資料にない [V]）。

`timescale 1ns / 1ps
`default_nettype none

module inp #(
    parameter SEED = 1
) (
    input  wire        c16,
    input  wire        clk8,
    input  wire [23:1] a,
    input  wire        asn,
    input  wire        udsn,
    input  wire        ldsn,
    input  wire        rw,
    inout  wire [15:0] d,
    input  wire        inpn,      // 74LS138 の出力 6（入力の窓）
    input  wire        vwinn,     // 74LS138 の出力 7（映像の窓）
    input  wire        z2,        // 74S260（A11–A7 の NOR。映像の部）
    input  wire        ioan,      // ADEC0 の周辺の窓
    input  wire        prgsn,     // ADEC0 の DSP のプログラムの窓
    input  wire        rstn,      // RESET（hostbus の PRSTN）
    input  wire        cartpn,
    input  wire        irq5n,     // レベル 5 の線（ACIA の IRQ̅）
    input  wire        extrig,
    input  wire [7:0]  padan,     // コントローラ A（押すと Low）
    input  wire [7:0]  padbn,
    input  wire [63:0] ain,       // ADC の IN7〜IN0（8 bit の値）
    inout  wire        iodtkn,    // 開放コレクタの線（引上げは試験台）
    inout  wire        iovpan,
    inout  wire        irq1n,     // レベル 1 の線
    inout  wire [15:0] bd,        // B 基板の側のデータ
    output wire        acs,       // ACIA の CS0
    output wire        bden,
    output wire        bdir,
    output wire        expn
);
    // ---------------------------------------------------------------- 解読（DEC）
    wire zrn, wsn, prdn, ax0n, ax1n;
    inp_dec u1 (
        .INPN(inpn), .VWINN(vwinn), .Z2(z2), .A6(a[6]), .A5(a[5]), .A4(a[4]), .A3(a[3]), .A2(a[2]), .A1(a[1]),
        .ASN(asn), .RW(rw), .UDSN(udsn), .LDSN(ldsn),
        .ZRN(zrn), .IODTKN(iodtkn), .IOVPAN(iovpan), .WSN(wsn), .PRDN(prdn), .AX0N(ax0n), .AX1N(ax1n), .ACS(acs));
    ttl_74s244 u2 (.gn({zrn, zrn}), .a(8'h00), .y(d[15:8]));

    // ---------------------------------------------------------------- パッド
    wire [7:0] s1a, s2a, s1b, s2b;
    wire eqan, eqbn;
    ttl_74ls377 u3 (.clk(clk8), .gn(1'b0), .d(padan), .q(s1a));
    ttl_74ls374 u4 (.clk(clk8), .oen(1'b0), .d(s1a), .q(s2a));
    ttl_74ls377 u5 (.clk(clk8), .gn(1'b0), .d(padbn), .q(s1b));
    ttl_74ls374 u6 (.clk(clk8), .oen(1'b0), .d(s1b), .q(s2b));
    ttl_74ls688 u7 (.gn(1'b0), .p(s1a), .q(s2a), .peqn(eqan));
    ttl_74ls688 u8 (.gn(1'b0), .p(s1b), .q(s2b), .peqn(eqbn));
    ttl_74s258 u9 (.s(a[1]), .gn(prdn), .a(s2a[3:0]), .b(s2b[3:0]), .y(d[3:0]));
    ttl_74s258 u10 (.s(a[1]), .gn(prdn), .a(s2a[7:4]), .b(s2b[7:4]), .y(d[7:4]));

    // ---------------------------------------------------------------- EXTRIG
    wire x1, x2;
    wire [1:0] u11_qn;
    ttl_74s74 #(.TPD(0.0), .INIT(2'b00)) u11 (
        .clk({clk8, clk8}), .prn(2'b11), .clrn(2'b11), .d({x1, extrig}), .q({x2, x1}), .qn(u11_qn));

    // ---------------------------------------------------------------- 割込み（IRQ・IRD・74S257・74S74・74S03）
    wire fa, fb, fe, ea, eb, ee, irq, wq, senn, wqf;
    inp_irq #(
        .INIT_IRQ(1'b0), .INIT_WQ(1'b0), .INIT_EE(1'b0), .INIT_EB(1'b0), .INIT_EA(1'b0),
        .INIT_FE(1'b0), .INIT_FB(1'b0), .INIT_FA(1'b0)
    ) u12 (
        .clk(c16), .ce(~clk8), .WSN(wsn), .A4(a[4]), .A3(a[3]), .A1(a[1]), .D0(d[0]), .D1(d[1]), .D3(d[3]),
        .EQAN(eqan), .EQBN(eqbn), .X1(x1), .X2(x2), .RSTN(rstn),
        .IRQ(irq), .WQ(wq), .EE(ee), .EB(eb), .EA(ea), .FE(fe), .FB(fb), .FA(fa));
    inp_ird u13 (
        .ZRN(zrn), .A4(a[4]), .A3(a[3]), .A1(a[1]), .IRQ5N(irq5n), .CARTPN(cartpn),
        .D7(d[7]), .D6(d[6]), .D5(d[5]), .D4(d[4]), .SENN(senn), .D2(d[2]));
    wire usel_nc;
    ttl_74s257 usel (.s(a[1]), .gn(senn), .a({1'b0, fe, fb, fa}), .b({1'b0, ee, eb, ea}),
                     .y({usel_nc, d[3], d[1], d[0]}));
    wire [1:0] uwq_q;
    wire uwq_qn1;
    ttl_74s74 #(.TPD(0.0), .INIT(2'b00)) uwq (
        .clk({1'b0, clk8}), .prn(2'b11), .clrn(2'b11), .d({1'b0, wsn}), .q(uwq_q), .qn({uwq_qn1, wqf}));
`ifdef SYNTHESIS
    wire as_p;   // 回路図の道具（Yosys）は tri1 を読まない。引上げは boards/input.toml の R6
`else
    tri1 as_p;   // AS（1 kΩ の引上げ）
`endif
    wire [3:0] u14_y;
    ttl_74s03 u14 (.a({1'b0, irq, wqf, asn}), .b({1'b0, irq, as_p, asn}), .y(u14_y));
    assign as_p = u14_y[0];
    assign iodtkn = u14_y[1];
    assign irq1n = u14_y[2];

    // ---------------------------------------------------------------- AXIS（SEQ・74LS393・ADC0809・74LS670）
    wire [3:0] div, ch;
    wire inc, we0n, we1n, strt, es, st0, st1, st2, eoc;
    wire [7:0] adc;
    ttl_74ls393 u15 (.a({inc, clk8}), .clr(2'b00), .q1(div), .q2(ch));
    inp_seq #(
        .INIT_INC(1'b0), .INIT_WE1N(1'b1), .INIT_WE0N(1'b1), .INIT_STRT(1'b0), .INIT_ES(1'b0),
        .INIT_S0(1'b0), .INIT_S1(1'b0), .INIT_S2(1'b0)
    ) u16 (
        .clk(c16), .ce(~clk8), .EOC(eoc), .ASN(asn), .Q2(ch[2]), .RSTN(rstn),
        .INC(inc), .WE1N(we1n), .WE0N(we0n), .STRT(strt), .ES(es), .S0(st0), .S1(st1), .S2(st2));
    adc0809 #(.SEED(SEED)) u17 (.clock(div[3]), .start(strt), .ale(strt), .add(ch[2:0]), .in(ain), .eoc(eoc), .q(adc));
    ttl_74ls670 u18 (.d(adc[3:0]), .wa(ch[0]), .wb(ch[1]), .gwn(we0n), .ra(a[1]), .rb(a[2]), .grn(ax0n), .q(d[3:0]));
    ttl_74ls670 u19 (.d(adc[7:4]), .wa(ch[0]), .wb(ch[1]), .gwn(we0n), .ra(a[1]), .rb(a[2]), .grn(ax0n), .q(d[7:4]));
    ttl_74ls670 u20 (.d(adc[3:0]), .wa(ch[0]), .wb(ch[1]), .gwn(we1n), .ra(a[1]), .rb(a[2]), .grn(ax1n), .q(d[3:0]));
    ttl_74ls670 u21 (.d(adc[7:4]), .wa(ch[0]), .wb(ch[1]), .gwn(we1n), .ra(a[1]), .rb(a[2]), .grn(ax1n), .q(d[7:4]));

    // ---------------------------------------------------------------- B 基板へのホストバスと拡張の窓（A 基板）
    inp_a u_a (.a(a), .asn(asn), .rw(rw), .ioan(ioan), .prgsn(prgsn), .d(d), .bd(bd), .bden(bden), .bdir(bdir),
               .expn(expn));
endmodule

// A 基板に残る入出力の部（BUF と B 基板へのデータの 74LS245×2）。A 基板の最上位（../amain_hdl）も使う（DR-185）。
module inp_a (
    input  wire [23:1] a,
    input  wire        asn,
    input  wire        rw,
    input  wire        ioan,
    input  wire        prgsn,
    inout  wire [15:0] d,
    inout  wire [15:0] bd,
    output wire        bden,
    output wire        bdir,
    output wire        expn
);
    inp_buf u22 (
        .IOAN(ioan), .A18(a[18]), .A17(a[17]), .A16(a[16]), .A12(a[12]), .PRGSN(prgsn), .A23(a[23]), .A22(a[22]),
        .A21(a[21]), .A20(a[20]), .ASN(asn), .RW(rw), .BDEN(bden), .EXPN(expn), .BDIR(bdir));
    ttl_74ls245 u23 (.dir(bdir), .gn(bden), .a(d[7:0]), .b(bd[7:0]));
    ttl_74ls245 u24 (.dir(bdir), .gn(bden), .a(d[15:8]), .b(bd[15:8]));
endmodule

`default_nettype wire
