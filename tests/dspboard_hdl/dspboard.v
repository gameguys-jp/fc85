// DSP 子基板のつなぎ方（module dboard。docs/spec/dspboard.md §02〜§04 と §08 の部品表、DR-176）。Data Fabric の port 3・4
// の部品（67401×8、U51–U54。fabric.md §08、DR-099）も子基板に載るので、ここに含める。TTL とメモリは
// ../hostbus_hdl/ttl.v、PAL は dspboard_pal.v。
//
// - 遅れは 0（時間の予算は dspboard.md §06）。B 基板とのヘッダ（board.md §03）は module の口にした。74S244 は
//   74LS244 の module（DR-205）。
// - TMS32010 は試験台が代わりをする（CLKOUT、MEN・DEN・WE、A11–A0、データバスの出し入れ。RS・INT・BIO を見る）。
// - 68000 の側の口：A 基板の 74LS138 の出力 2（Y2N）、ADEC0 の PRGSN、B 基板の 74S260 の Z1・Z2、ホストバス。

`timescale 1ns / 1ps
`default_nettype none

module dboard (
    // ホストバスと Fabric の TIM（ヘッダ）
    input  wire        c16,
    input  wire        ph1,
    input  wire        ph0,
    input  wire        asn,
    input  wire        udsn,
    input  wire        ldsn,
    input  wire        rw,
    input  wire [12:1] a,
    input  wire        y2n,       // A 基板の 74LS138 の出力 2（DSP bridge 0x220000）
    input  wire        prgsn,     // ADEC0 のプログラムの窓（0x280000〜0x281FFF）
    input  wire        z1,        // B 基板の 74S260（A11–A7 が 0、A6・A5・A3 が 0）
    input  wire        z2,
    input  wire        resn,      // 電源投入のリセット
    input  wire        rstn,      // 68000 の RESET（電源投入と RESET 命令。DR-176 でヘッダに足した）
    inout  wire [15:0] bd,
    output wire        iodtkn,    // 開放コレクタ（引上げは A 基板）
    output wire        irq2n,     // 開放コレクタ（レベル 2 の線。引上げは A 基板）
    // Fabric の port 3・4（ヘッダ）
    input  wire        si3,       // STB1 の SI3（q3 の間 H。DR-175）
    input  wire        so4,       // STB1 の SO4
    input  wire        oe4n,      // STB1 の OE4N（U51–U52 の /G）
    input  wire        rst3n,     // PRST の PORT_RESET
    input  wire        rst4n,
    inout  wire [15:0] fd,
    output wire        ir3,       // U53：port 3 の 4 個の IR の AND（Fabric の RDY へ）
    output wire        or4,       // U54：port 4 の 4 個の OR の AND
    // B 基板の ACK の TRIGGER 3
    input  wire        trg3,
    // TMS32010
    input  wire        clkout,
    input  wire        men,
    input  wire        den,
    input  wire        we,
    input  wire [11:0] da,
    inout  wire [15:0] dd,
    output wire        rsn,       // RS（L でリセット）
    output wire        intn,      // INT
    output wire        bio,       // BIO（L で条件あり）
    // 試験台が見る線
    output wire        prgn,      // PRGBUS（L）
    output wire        pg,        // 16 MHz に取った PRGBUS
    output wire        or3,
    output wire        ir4,
    output wire        cmd,
    output wire        rsp,
    output wire        und,
    output wire        ovr,
    output wire        tick,
    output wire        ps1,
    output wire        si4,
    output wire        so3,
    output wire        reset,     // CTRL.RESET（74LS175 の Q̄0）
    output wire [1:0]  bsel,      // BIOSEL
    output wire        ie         // IRQ_EN
);
    // ---------------------------------------------------------------- TMS32010 の出力の緩衝（DR-205）
    // TMS32010 の出力（IOL 2 mA）に 74S の入力（L 2 mA）を 2 つ以上つながない。74S244×2 で A11–A0 と CLKOUT を受け、
    // 74S260・OUT の 74S138 の選択・74S04 に配る。74LS157・PAL・DSY の CLKOUT はピンのまま（RAM の番地の道と
    // DSY の時計を延ばさない）。3 個余る。
    wire [11:0] dab;
    wire clkoutb;
    wire [2:0] nc_ab;
    ttl_74ls244 u_ab0 (.gn(2'b00), .a(da[7:0]), .y(dab[7:0]));
    ttl_74ls244 u_ab1 (.gn(2'b00), .a({3'b000, clkout, da[11:8]}), .y({nc_ab, clkoutb, dab[11:8]}));

    // ---------------------------------------------------------------- 68000 の側（dspboard.md §03）
    // 74S04：AS、CLKOUTN（74S244 の後の CLKOUT から）、SI4N、BD0 の反転（2 個余る）
    wire as_h, clkoutn, si4n, bd0n;
    wire [1:0] nc_04;
    ttl_74s04 u04 (.a({1'b0, 1'b0, bd[0], si4, clkoutb, asn}), .y({nc_04, bd0n, si4n, clkoutn, as_h}));

    wire vseln, rln, rrn, psen;
    dsp_dbc u_dbc (.Y2N(y2n), .PRGSN(prgsn), .Z1(z1), .Z2(z2), .A4(a[4]), .A2(a[2]), .A1(a[1]), .RW(rw), .PG(pg),
                   .ASN(asn), .VSELN(vseln), .RLN(rln), .RRN(rrn), .PSEN(psen));

    wire sc0, sc1, sc2, spn, wq, asq, pg1;
    dsp_dbq u_dbq (.clk(c16), .ce(1'b1), .PH1(ph1), .PH0(ph0), .ASN(asn), .VSELN(vseln), .UDSN(udsn), .LDSN(ldsn),
                   .RW(rw), .A2(a[2]), .A1(a[1]), .PSEN(psen), .PRGN(prgn), .SC0(sc0), .SC1(sc1), .SC2(sc2),
                   .SPN(spn), .WQ(wq), .ASQ(asq), .PG1(pg1), .PG(pg));

    // 74S138（68000 のストローブ）：0 WCN、1 WSN、2 WMN、3 RRCN、4 WPRN
    wire [7:0] ys;
    ttl_74s138 u138a (.sel({sc2, sc1, sc0}), .g1(1'b1), .g2an(spn), .g2bn(1'b0), .yn(ys));
    wire wcn = ys[0], wsn = ys[1], wmn = ys[2], rrcn = ys[3], wprn = ys[4];

    // CTRL（74LS175）：D0 は BD0 の反転（RESET ＝ Q̄0）、BIOSEL ＝ Q2・Q1、IRQ_EN ＝ Q3。/CLR は RSTN（RESET 命令でも
    // 既定に戻す。DR-052。DR-171 では RESN だった。DR-176）
    wire [3:0] cq, cqn;
    ttl_74ls175 u175 (.clk(wcn), .clrn(rstn), .d({bd[3], bd[2], bd[1], bd0n}), .q(cq), .qn(cqn));
    assign reset = cqn[0];
    assign bsel = cq[2:1];
    assign ie = cq[3];

    // 74S03：DTACK（WQ と AS）、IRQ2N（IRQ_EN と RESPONSE）、UNDERRUN・OVERRUN の D（引上げ 1 kΩ は子基板）
`ifdef SYNTHESIS
    wire und_d, ovr_d;
`else
    tri1 und_d, ovr_d;
`endif
    wire und_qn, ovr_qn;
    ttl_74s03 u03 (.a({ir4, or3, ie, wq}), .b({ovr_qn, und_qn, rsp, as_h}), .y({ovr_d, und_d, irq2n, iodtkn}));

    // 74S08：RAM の /CS（RCS2N と MEN）、RAM の /WE（WE と XWN）、PS1 の /CLR（SI4N と RESN）、RESPONSE の /CLR。
    // DSP の WE のピンにはこの門だけをつなぎ、DIA と OUT の 74S138 は RAMWEN を WE とする（DR-205。XWN は PRGN が L の
    // 間だけ L で、そのとき DIA の WE の項と WSELN は効かないので、論理は WE と同じ）
    wire rcs2n, xwn, ramcsn, ramwen, ps1clrn, rspclrn;
    ttl_74s08 u08 (.a({rrcn, si4n, we, rcs2n}), .b({resn, resn, xwn, men}), .y({rspclrn, ps1clrn, ramwen, ramcsn}));

    // 読出し（DRD と上位 8 bit の 0 の 74LS244）
    dsp_drd u_drd (.RLN(rln), .A2(a[2]), .A1(a[1]), .RESET(reset), .BS0(bsel[0]), .BS1(bsel[1]), .IE(ie), .PG(pg),
                   .OR3(or3), .IR4(ir4), .CMD(cmd), .RSP(rsp), .UND(und), .OVR(ovr), .BD0(bd[0]), .BD1(bd[1]),
                   .BD2(bd[2]), .BD3(bd[3]), .BD4(bd[4]), .BD5(bd[5]), .BD6(bd[6]), .BD7(bd[7]));
    ttl_74ls244 u244h (.gn({rln, rln}), .a(8'h00), .y(bd[15:8]));

    // メールボックス（74LS374×2 と COMMAND の 74LS74）、応答（74LS374×2 と RESPONSE）
    wire w1n, w2n, r0n, r2n, r3n, wseln, cmcn, r2d, tkp, tks, rs1;
    ttl_74ls374 umb0 (.clk(wmn), .oen(r3n), .d(bd[7:0]), .q(dd[7:0]));
    ttl_74ls374 umb1 (.clk(wmn), .oen(r3n), .d(bd[15:8]), .q(dd[15:8]));
    ttl_74ls374 urp0 (.clk(w2n), .oen(rrn), .d(dd[7:0]), .q(bd[7:0]));
    ttl_74ls374 urp1 (.clk(w2n), .oen(rrn), .d(dd[15:8]), .q(bd[15:8]));

    // 74LS74×3：COMMAND・RESPONSE、UNDERRUN・OVERRUN、PS1（1 個余る）
    wire [1:0] f1q, f1qn, f2q, f2qn, f3q, f3qn;
    ttl_74s74 uff1 (.clk({w2n, wmn}), .prn(2'b11), .clrn({rspclrn, cmcn}), .d(2'b11), .q(f1q), .qn(f1qn));
    assign cmd = f1q[0];
    assign rsp = f1q[1];
    wire ucln, ocln;
    ttl_74s74 uff2 (.clk({si4, so3}), .prn(2'b11), .clrn({ocln, ucln}), .d({ovr_d, und_d}), .q(f2q), .qn(f2qn));
    assign und = f2q[0];
    assign ovr = f2q[1];
    assign und_qn = f2qn[0];
    assign ovr_qn = f2qn[1];
    ttl_74s74 uff3 (.clk({1'b0, w1n}), .prn(2'b11), .clrn({1'b1, ps1clrn}), .d(2'b01), .q(f3q), .qn(f3qn));
    assign ps1 = f3q[0];

    // ---------------------------------------------------------------- プログラム RAM（§03・§04）
    // 74S260：ZA ＝ A11–A7 が 0、ZB ＝ A6–A3 が 0（DSP の番地。74S244 の後）
    wire za, zb;
    ttl_74s260 u260 (.a(dab[11:7]), .b({dab[6:3], 1'b0}), .y1(za), .y2(zb));

    // DIA は TIBPAL16L8-15C（DR-205）
    wire bgn;
    dsp_dia u_dia (.ZA(za), .ZB(zb), .PRGN(prgn), .WE(ramwen), .PSEN(psen), .RESN(resn), .RW(rw), .WSN(wsn), .BD5(bd[5]),
                   .BD6(bd[6]), .RCS2N(rcs2n), .WPRN(wprn), .UCLN(ucln), .OCLN(ocln), .BGN(bgn), .XWN(xwn));

    // 74LS157×3：PRGN が L なら 68000 の A12–A1、H なら DSP の A11–A0
    wire [11:0] ra;
    ttl_74s157 u157a (.s(prgn), .gn(1'b0), .a(a[4:1]), .b(da[3:0]), .y(ra[3:0]));
    ttl_74s157 u157b (.s(prgn), .gn(1'b0), .a(a[8:5]), .b(da[7:4]), .y(ra[7:4]));
    ttl_74s157 u157c (.s(prgn), .gn(1'b0), .a(a[12:9]), .b(da[11:8]), .y(ra[11:8]));

    // HM6168H-55×4（4 bit ずつ）
    hm6168 uram0 (.a(ra), .d(dd[3:0]), .csn(ramcsn), .wen(ramwen));
    hm6168 uram1 (.a(ra), .d(dd[7:4]), .csn(ramcsn), .wen(ramwen));
    hm6168 uram2 (.a(ra), .d(dd[11:8]), .csn(ramcsn), .wen(ramwen));
    hm6168 uram3 (.a(ra), .d(dd[15:12]), .csn(ramcsn), .wen(ramwen));

    // 74LS245×2：A ＝ DSP のデータバス、B ＝ BD。DIR ＝ R/W（読出しで A → B）、/G ＝ BGN
    ttl_74ls245 u245a (.dir(rw), .gn(bgn), .a(dd[7:0]), .b(bd[7:0]));
    ttl_74ls245 u245b (.dir(rw), .gn(bgn), .a(dd[15:8]), .b(bd[15:8]));

    // ---------------------------------------------------------------- DSP の側（§04）
    dsp_drs u_drs (.clk(clkoutn), .ce(1'b1), .RESET(reset), .RS1(rs1), .RSN(rsn), .PRGN(prgn), .C2(), .C1(), .C0());

    dsp_dib u_dib (.DEN(den), .ZA(za), .ZB(zb), .A2(da[2]), .A1(da[1]), .A0(da[0]), .RSN(rsn), .RESN(resn),
                   .R0N(r0n), .SO3(so3), .R2N(r2n), .R3N(r3n), .WSELN(wseln), .CMCN(cmcn));

    // 74S138（DSP の OUT）：/G2A ＝ WE（RAMWEN。DR-205）、/G2B ＝ WSELN、C・B・A ＝ A2–A0（74S244 の後）。
    // Y1 ＝ W1N（OUT 1）、Y2 ＝ W2N（OUT 2）
    wire [7:0] yo;
    ttl_74s138 u138b (.sel(dab[2:0]), .g1(1'b1), .g2an(ramwen), .g2bn(wseln), .yn(yo));
    assign w1n = yo[1];
    assign w2n = yo[2];

    dsp_dsy u_dsy (.clk(clkout), .ce(1'b1), .OR3(or3), .IR4(ir4), .CMD(cmd), .TRG3(trg3), .RSN(rsn), .BS1(bsel[1]),
                   .BS0(bsel[0]), .DEN(den), .A2(da[2]), .A1(da[1]), .A0(da[0]), .BIO(bio), .R2D(r2d), .TICK(tick),
                   .TKP(tkp), .TKS(tks), .INTN(intn), .SI4(si4), .PS1(ps1));

    // IN 2（74LS244×2）：bit 0 語あり（OR3）、1 空きあり（IR4）、2 COMMAND、3 RESPONSE、4 UNDERRUN、5 OVERRUN、
    // 6 拍のラッチ、15–7 は 0
    ttl_74ls244 ust0 (.gn({r2n, r2n}), .a({1'b0, tick, ovr, und, rsp, cmd, ir4, or3}), .y(dd[7:0]));
    ttl_74ls244 ust1 (.gn({r2n, r2n}), .a(8'h00), .y(dd[15:8]));

    // OUT 1 のデータ（74LS374×2。出力はいつも出し、port 4 の 67401 の D へ）
    wire [15:0] od;
    ttl_74ls374 uod0 (.clk(w1n), .oen(1'b0), .d(dd[7:0]), .q(od[7:0]));
    ttl_74ls374 uod1 (.clk(w1n), .oen(1'b0), .d(dd[15:8]), .q(od[15:8]));

    // ---------------------------------------------------------------- Fabric の port 3・4（fabric.md §08）
    // port 3：67401×4。D は FD、SI は SI3、SO は SO3（DIB）、Q は IN 0 の 74LS244×2 へ
    wire [3:0] ir3s, or3s;
    wire [15:0] q3;
    genvar i;
    generate
        for (i = 0; i < 4; i = i + 1) begin : p3
            mmi_67401 f (.mrn(rst3n), .si(si3), .so(so3), .d(fd[4 * i + 3:4 * i]), .q(q3[4 * i + 3:4 * i]),
                         .ir(ir3s[i]), .or_(or3s[i]));
        end
    endgenerate
    ttl_74ls21 u53 (.a(ir3s), .b(or3s), .y1(ir3), .y2(or3));
    ttl_74ls244 uin0 (.gn({r0n, r0n}), .a(q3[7:0]), .y(dd[7:0]));
    ttl_74ls244 uin1 (.gn({r0n, r0n}), .a(q3[15:8]), .y(dd[15:8]));

    // port 4：67401×4。D は OUT 1 の 74LS374、SI は SI4（DSY）、SO は SO4、Q は U51–U52（74LS244、/G ＝ OE4N）で FD へ
    wire [3:0] ir4s, or4s;
    wire [15:0] q4;
    generate
        for (i = 0; i < 4; i = i + 1) begin : p4
            mmi_67401 f (.mrn(rst4n), .si(si4), .so(so4), .d(od[4 * i + 3:4 * i]), .q(q4[4 * i + 3:4 * i]),
                         .ir(ir4s[i]), .or_(or4s[i]));
        end
    endgenerate
    ttl_74ls21 u54 (.a(ir4s), .b(or4s), .y1(ir4), .y2(or4));
    ttl_74ls244 u51 (.gn({oe4n, oe4n}), .a(q4[7:0]), .y(fd[7:0]));
    ttl_74ls244 u52 (.gn({oe4n, oe4n}), .a(q4[15:8]), .y(fd[15:8]));
endmodule

`default_nettype wire
