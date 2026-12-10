// B 基板の 2 つの窓の解読と答え（module bwin。docs/spec/bports.md §03）と、Temporal 子基板（module tboard。§04）の
// つなぎ方（DR-173）。部品は bports.md §08 の表のとおり。TTL とメモリは ../hostbus_hdl/ttl.v、PAL は bports_pal.v。
//
// - 遅れは 0（時間の予算は bports.md §06）。Fabric の TIM（PH1・PH0・WPHN・SCLK）は試験台が 16 MHz の縁の 1 ns 後に
//   出すので、SCLK と PH0 で動く部品（74LS374、74S74）は、同じ縁で動く PAL とカウンタの後の値を見る。
// - B 基板と Temporal 子基板の間のヘッダ（bports.md §02）は、2 つの module の口にした。
// - ADPCM・本体 DAC の部（§05）はまだつながない（RMX の UNDA・HALF・VCKS・UNDDN は口のまま）。

`timescale 1ns / 1ps
`default_nettype none

// B 基板：BDC・BWQ・RMX、74S260（Z1・Z2）、74S138（書込みのストローブ）、74S03（AS の反転と DTACK）。
module bwin (
    input  wire        c16,
    input  wire        ph1,       // Fabric の TIM の位相
    input  wire        ph0,
    input  wire        asn,       // B 基板の AS（A 基板からの 74LS244 の後）
    input  wire        udsn,
    input  wire        ldsn,
    input  wire        rw,
    input  wire [11:1] a,
    input  wire        y3n,       // A 基板の 74LS138 の出力 3（ADPCM の窓）
    input  wire        y4n,       // 出力 4（Temporal の窓）
    input  wire        doc,       // DOC 子基板がある
    input  wire        unda,      // RMX へ：ADPCM の UNDERRUN、半分空き、V̄C̄K̄、本体 DAC の UNDERRUN（§05）
    input  wire        half,
    input  wire        vcks,
    input  wire        unddn,
    input  wire        ovrn,      // Temporal 子基板の TA から（ヘッダ）
    input  wire        undn,
    output wire        iodtkn,    // 開放コレクタ（引上げは A 基板）
    output wire [7:0]  wsn,       // 74S138 の Y0–Y7：ACTRL、ASTAT、TW、TR、DCTRL、DSTAT、DDATA、TCTRL
    output wire        rtwn,      // 読出しの許可（BDC）
    output wire        rtrn,
    output wire        rtcn,
    output wire        rtdn,
    output wire        ran,
    output wire        rddn,
    output wire        z1,        // 74S260 の出力（DSP 子基板のヘッダへも。dspboard.md §02、DR-184）
    output wire        z2,
    inout  wire [15:0] bd
);
    // 74S260：Z1 ＝ A11–A7 がみな 0、Z2 ＝ A6・A5・A3 が 0（残りの 2 入力は GND）
    ttl_74s260 u260 (.a({a[11], a[10], a[9], a[8], a[7]}), .b({a[6], a[5], a[3], 1'b0, 1'b0}), .y1(z1), .y2(z2));

    wire vseln, rhn;
    bp_bdc u_bdc (.Y3N(y3n), .Y4N(y4n), .Z1(z1), .Z2(z2), .A4(a[4]), .A2(a[2]), .A1(a[1]), .RW(rw), .DOC(doc),
                  .ASN(asn), .VSELN(vseln), .RTWN(rtwn), .RTRN(rtrn), .RTCN(rtcn), .RTDN(rtdn), .RAN(ran),
                  .RDDN(rddn), .RHN(rhn));

    wire wc0, wc1, wc2, wpn, wq, asq;
    bp_bwq u_bwq (.clk(c16), .ce(1'b1), .PH1(ph1), .PH0(ph0), .ASN(asn), .VSELN(vseln), .UDSN(udsn), .LDSN(ldsn),
                  .RW(rw), .A4(a[4]), .A2(a[2]), .A1(a[1]), .Y3N(y3n), .WC0(wc0), .WC1(wc1), .WC2(wc2), .WPN(wpn),
                  .WQ(wq), .ASQ(asq));

    // 74S138：C・B・A ＝ WC2–WC0、/G2A ＝ WPN
    ttl_74s138 u138 (.sel({wc2, wc1, wc0}), .g1(1'b1), .g2an(wpn), .g2bn(1'b0), .yn(wsn));

    // 74S03：1 つ目で AS を反転し（開放コレクタなので引上げ R1 を足す。DR-173）、2 つ目で WQ と NAND して IODTKN へ。
    // 残りの 2 つは入力を GND
`ifdef SYNTHESIS
    wire as_h;
`else
    tri1 as_h;
`endif
    wire [1:0] nc_03;
    ttl_74s03 u03 (.a({1'b0, 1'b0, wq, asn}), .b({1'b0, 1'b0, as_h, asn}), .y({nc_03[1], nc_03[0], iodtkn, as_h}));

    bp_rmx u_rmx (.RHN(rhn), .RTCN(rtcn), .A4(a[4]), .A1(a[1]), .UNDA(unda), .HALF(half), .VCKS(vcks),
                  .UNDDN(unddn), .OVRN(ovrn), .UNDN(undn), .BD8(bd[8]), .BD9(bd[9]), .BD10(bd[10]), .BD11(bd[11]),
                  .BD12(bd[12]), .BD13(bd[13]), .BD14(bd[14]), .BD15(bd[15]));
endmodule

// Temporal 子基板：TA・TB、HM6264P-10×8、74LS163A×7、74S163、74S157×6、74S138×2、74S74、74LS688×2、74LS374×6、
// 74LS283×4、74LS240×2、74LS244。
module tboard (
    input  wire        c16,
    input  wire        wphn,      // Fabric の TIM（q3 の間 Low）
    input  wire        sclk,      // q0 の縁の後に立つ
    input  wire        ph0,       // q1・q3 の縁の後に立つ
    input  wire        opp0,      // Fabric の OP の port の bit 0（port 7 なら 1）
    input  wire        t6wn,      // Fabric の STB1：port 6 の書込み（SRAM の /WE）
    input  wire        t7rn,      // port 7 の読出し（SRAM の /OE）
    inout  wire [7:0]  sd,        // SRAM のデータ（Fabric の U56・IL へ）
    input  wire        resn,      // 電源投入
    input  wire        rstn,      // 68000 の RESET
    input  wire        rst6n,     // Fabric の PRST
    input  wire        rst7n,
    input  wire        vblank,
    input  wire        twn,       // B 基板の 74S138：TW、TR、TCTRL
    input  wire        trn,
    input  wire        tcn,
    input  wire        rtwn,      // B 基板の BDC：読出しの許可
    input  wire        rtrn,
    input  wire        rtcn,
    input  wire        rtdn,
    inout  wire [15:0] bd,
    output wire        ovrn,      // B 基板の RMX へ
    output wire        undn
);
    wire iw, ir, cwn, crn, eqs, pclrn, eqn;
    wire clrrn, clrwn, cprn, cpwn, hold, rsync, sync, vb2n, vb1;
    bp_ta u_ta (.clk(c16), .ce(1'b1), .WPHN(wphn), .T6WN(t6wn), .T7RN(t7rn), .EQN(eqn), .TCN(tcn), .BD0(bd[0]),
                .BD8(bd[8]), .BD9(bd[9]), .RESN(resn), .CLRWN(clrwn), .PCLRN(pclrn), .EQS(eqs), .UNDN(undn),
                .OVRN(ovrn), .CRN(crn), .CWN(cwn), .IR(ir), .IW(iw), .CLRRN(clrrn));
    bp_tb u_tb (.clk(c16), .ce(1'b1), .WPHN(wphn), .TCN(tcn), .BD1(bd[1]), .BD2(bd[2]), .BD3(bd[3]), .RSTN(rstn),
                .RST6N(rst6n), .RST7N(rst7n), .VB1(vb1), .PCLRN(pclrn), .CLRRN(clrrn), .CLRWN(clrwn), .CPRN(cprn),
                .CPWN(cpwn), .HOLD(hold), .RSYNC(rsync), .SYNC(sync), .VB2N(vb2n));

    // W・R：74LS163A×4 ずつ（C16。/CLR は TB、/LOAD は CPU のストローブ、ENP は TA の IW・IR、ENT は前段の RCO）。
    // R の上位の 4 bit（ptr[3].ur）は 74S163（働きは同じで、クロックから出力まで速い。DR-213）
    wire [15:0] w, r;
    wire [3:0] wrco, rrco;
    genvar i;
    generate
        for (i = 0; i < 4; i = i + 1) begin : ptr
            ttl_74ls163 uw (.clk(c16), .clrn(clrwn), .loadn(twn), .enp(iw), .ent(i == 0 ? 1'b1 : wrco[i - 1]),
                            .d(bd[4 * i + 3:4 * i]), .q(w[4 * i + 3:4 * i]), .rco(wrco[i]));
            ttl_74ls163 ur (.clk(c16), .clrn(clrrn), .loadn(trn), .enp(ir), .ent(i == 0 ? 1'b1 : rrco[i - 1]),
                            .d(bd[4 * i + 3:4 * i]), .q(r[4 * i + 3:4 * i]), .rco(rrco[i]));
        end
    endgenerate

    // 一致：74LS688×2（下位の P=Q を上位の /G へ）
    wire eq0n;
    ttl_74ls688 ueq0 (.gn(1'b0), .p(w[7:0]), .q(r[7:0]), .peqn(eq0n));
    ttl_74ls688 ueq1 (.gn(eq0n), .p(w[15:8]), .q(r[15:8]), .peqn(eqn));

    // 74S74：SEL（PH0 で OPP0）と VB1（SCLK で VBLANK）
    wire sel, seln, vb1n;
    ttl_74s74 u74 (.clk({sclk, ph0}), .prn(2'b11), .clrn(2'b11), .d({vblank, opp0}), .q({vb1, sel}),
                   .qn({vb1n, seln}));

    // 番地の切替：74S157×4（S ＝ SEL：0 で W、1 で R）。SRAM の番地は下位 13 bit で、4 つ目は bit 12 だけ使う
    wire [12:0] ma;
    wire [2:0] nc_ma;
    generate
        for (i = 0; i < 3; i = i + 1) begin : mux
            ttl_74s157 um (.s(sel), .gn(1'b0), .a(w[4 * i + 3:4 * i]), .b(r[4 * i + 3:4 * i]), .y(ma[4 * i + 3:4 * i]));
        end
    endgenerate
    ttl_74s157 um3 (.s(sel), .gn(1'b0), .a({3'b000, w[12]}), .b({3'b000, r[12]}), .y({nc_ma, ma[12]}));

    // /CS1：W と R の上位 3 bit を別の 74S138 で解読し、74S157×2 で選ぶ（SEL から /CS が 74S157 の 1 段。DR-213）。
    // W の側は /G2A ＝ HOLD（HOLD の間は書込みの側を選ばない）。74S157 の S は /SEL（74S74 の /Q）で、A が R の側。
    wire [7:0] cswn, csrn, csn;
    ttl_74s138 ucw (.sel(w[15:13]), .g1(1'b1), .g2an(hold), .g2bn(1'b0), .yn(cswn));
    ttl_74s138 ucr (.sel(r[15:13]), .g1(1'b1), .g2an(1'b0), .g2bn(1'b0), .yn(csrn));
    generate
        for (i = 0; i < 2; i = i + 1) begin : csel
            ttl_74s157 us (.s(seln), .gn(1'b0), .a(csrn[4 * i + 3:4 * i]), .b(cswn[4 * i + 3:4 * i]),
                           .y(csn[4 * i + 3:4 * i]));
        end
    endgenerate

    generate
        for (i = 0; i < 8; i = i + 1) begin : ram
            hm6264 chip (.a(ma[12:0]), .dq(sd), .cs1n(csn[i]), .cs2(1'b1), .oen(t7rn), .wen(t6wn));
        end
    endgenerate

    // DIST ＝ W − R ＝ W ＋ ¬R ＋ 1：74LS240×2 と 74LS283×4
    wire [15:0] rn, dist;
    wire [4:0] cy;
    assign cy[0] = 1'b1;
    ttl_74ls240 uinv0 (.gn(2'b00), .a(r[7:0]), .y(rn[7:0]));
    ttl_74ls240 uinv1 (.gn(2'b00), .a(r[15:8]), .y(rn[15:8]));
    generate
        for (i = 0; i < 4; i = i + 1) begin : sub
            ttl_74ls283 ua (.a(w[4 * i + 3:4 * i]), .b(rn[4 * i + 3:4 * i]), .c0(cy[i]), .s(dist[4 * i + 3:4 * i]),
                            .c4(cy[i + 1]));
        end
    endgenerate

    // 読出しの写し：74LS374×6（SCLK）
    ttl_74ls374 uwl (.clk(sclk), .oen(rtwn), .d(w[7:0]), .q(bd[7:0]));
    ttl_74ls374 uwh (.clk(sclk), .oen(rtwn), .d(w[15:8]), .q(bd[15:8]));
    ttl_74ls374 url (.clk(sclk), .oen(rtrn), .d(r[7:0]), .q(bd[7:0]));
    ttl_74ls374 urh (.clk(sclk), .oen(rtrn), .d(r[15:8]), .q(bd[15:8]));
    ttl_74ls374 udl (.clk(sclk), .oen(rtdn), .d(dist[7:0]), .q(bd[7:0]));
    ttl_74ls374 udh (.clk(sclk), .oen(rtdn), .d(dist[15:8]), .q(bd[15:8]));

    // CTRL の下位 8 bit：74LS244（bit 1 SYNC、2 RSYNC、3 HOLD、4 一致 EQS、ほかは GND）
    ttl_74ls244 uctl (.gn({rtcn, rtcn}), .a({3'b000, eqs, hold, rsync, sync, 1'b0}), .y(bd[7:0]));

`ifndef SYNTHESIS
    // 試験台が SRAM の中身を置く・読む（番地 x の上位 3 bit が 74S138 の選ぶ SRAM）
    task ram_poke(input [15:0] x, input [7:0] v);
        case (x[15:13])
            3'd0: ram[0].chip.mem[x[12:0]] = v;
            3'd1: ram[1].chip.mem[x[12:0]] = v;
            3'd2: ram[2].chip.mem[x[12:0]] = v;
            3'd3: ram[3].chip.mem[x[12:0]] = v;
            3'd4: ram[4].chip.mem[x[12:0]] = v;
            3'd5: ram[5].chip.mem[x[12:0]] = v;
            3'd6: ram[6].chip.mem[x[12:0]] = v;
            default: ram[7].chip.mem[x[12:0]] = v;
        endcase
    endtask

    function [7:0] ram_peek(input [15:0] x);
        case (x[15:13])
            3'd0: ram_peek = ram[0].chip.mem[x[12:0]];
            3'd1: ram_peek = ram[1].chip.mem[x[12:0]];
            3'd2: ram_peek = ram[2].chip.mem[x[12:0]];
            3'd3: ram_peek = ram[3].chip.mem[x[12:0]];
            3'd4: ram_peek = ram[4].chip.mem[x[12:0]];
            3'd5: ram_peek = ram[5].chip.mem[x[12:0]];
            3'd6: ram_peek = ram[6].chip.mem[x[12:0]];
            default: ram_peek = ram[7].chip.mem[x[12:0]];
        endcase
    endfunction

    // SRAM の時間の食い違い（書込みの間の番地と /OE）
    function integer ram_errors(input integer dummy);
        ram_errors = ram[0].chip.errors + ram[1].chip.errors + ram[2].chip.errors + ram[3].chip.errors
                     + ram[4].chip.errors + ram[5].chip.errors + ram[6].chip.errors + ram[7].chip.errors;
    endfunction
`endif
endmodule

`default_nettype wire
