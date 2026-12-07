// A 基板の映像の部の模型（docs/spec/video.md。DR-167）：VRAM の側（§03）と、出力の段・ラスタの番号と映像の割込み・
// パレットの書込みと映像の窓（§05〜§08）。ACRTC のブリッジ（§04。ABR・ADC と 74S157・74ALS32・74LS245・74LS373・
// 74LS244・74LS175 の同期化）は別の模型 bridge.v（DR-168）。ACRTC（HD63484）は試験台が記録からピンを出す。
//
// - 部品は video.md §02・§11 の表のとおり。PAL は video_pal.v（tools/video/pal/video.pal から生成）、TTL とメモリは
//   tests/hostbus_hdl/ttl.v。
// - ACRTC のピンの値は、HSYNC・VSYNC・AS・DISP1N・DISP2N・CUD1N・CUD2N が Low で効く。MCYC はメモリサイクルの前半で
//   Low、DRAW は描画のサイクルで Low、MRD は書込みで Low。
// - 74S260 の Z1（A6–A2）はブリッジの ADC が使うので、ここでは出すだけ。74S74 のブリッジの半分（CS の半周期の
//   遅れ）はつながない（bridge.v が別に持つ）。
// - 74S74 の CLK→Q（DCK、AV、HS1）だけに遅れ（TPD）を与える。DCK で動く登録の部品が、21.47727 MHz の同じ縁で
//   変わる VTM の出力を落ち着いた値で見るため。
// - 登録の PAL の電源投入時の値は、ACRTC が止まっている（HSYNC・VSYNC が Low）状態にそろえる [P]。

`timescale 1ns / 1ps
`default_nettype none

module video (
    // 映像系の 21.47727 MHz
    input  wire        c21,
    // ACRTC のメモリの側と表示のピン
    input  wire        mcyc,
    input  wire        mrd,
    input  wire        draw,
    input  wire        hsync,
    input  wire        vsync,
    input  wire        asn_v,
    input  wire        disp1n,
    input  wire        disp2n,
    input  wire        cud1n,
    input  wire        cud2n,
    inout  wire [15:0] mad,
    input  wire [19:16] ma,
    output wire        clk2,     // ACRTC の 2CLK（VTM の P1）
    // 68000 の側
    input  wire        c16,
    input  wire        clk8,
    input  wire        f0,
    input  wire [11:1] a,
    input  wire        vwinn,    // 74LS138 の映像の窓（hostbus.md §04）
    input  wire        asn,
    input  wire        udsn,
    input  wire        ldsn,
    input  wire        rw,
    input  wire        rstn,     // RESET（74LS14 の後）
    inout  wire [15:0] d,
    inout  wire        iodtkn,   // DTACK の線（VDC の IODTKN と PDTKN。3 ステート）
    inout  wire        irq6n,    // レベル 6 の線（VPR の IRQ1N と IRQ2N。3 ステート）
    // 出力
    inout  wire [11:0] rgb,      // 画素のレジスタ（74LS374×2）の出力。浮けば抵抗で 0 V
    output wire        csync,
    output wire        bfpn,
    output wire        pcpn,
    // A 基板の最上位でつなぐ線（DR-185）：B 基板の TRIGGER 1・2、ACRTC のブリッジと入力基板の Z1・Z2
    output wire        vblank,
    output wire        hblank,
    output wire        z1,
    output wire        z2
);
    genvar k;

    // ---------------------------------------------------------------- VRAM の側（§03）
    wire p0, p1, p2, rasn, casn, wen, bufn, coen;
    // 電源投入は前半の φ2 の直前（最初の C21 の立上りで P1 が上がる。試験台はその前にメモリサイクルの前半を置く）
    vid_vtm #(.INIT_P0(1'b1), .INIT_P1(1'b0), .INIT_P2(1'b0)) u_vtm (
        .clk(c21), .ce(1'b1), .MCYC(mcyc), .MRD(mrd), .DRAW(draw), .HSYNC(hsync),
        .P0(p0), .P1(p1), .P2(p2), .RASN(rasn), .CASN(casn), .WEN(wen), .BUFN(bufn), .COEN(coen));
    assign clk2 = p1;

    // 番地のラッチ（74S373×2。LE＝RASN）：行（MAD7–0）は P2（ROEN）が Low の間、列（MAD15–8）は COEN が Low の間
    wire [7:0] da;
    ttl_74x373 u_row (.le(rasn), .oen(p2), .d(mad[7:0]), .q(da));
    ttl_74x373 u_col (.le(rasn), .oen(coen), .d(mad[15:8]), .q(da));

    // HM4864A-12×16（Din は MAD、Dout は描画の読出しの緩衝器と表示のラッチへ）
    wire [15:0] dout;
    generate
        for (k = 0; k < 16; k = k + 1) begin : vram
            hm4864 #(.CHECK(k == 0)) chip (
                .rasn(rasn), .casn(casn), .wen(wen), .a(da), .din(mad[k]), .dout(dout[k]));
        end
    endgenerate

    // 描画の読出しの緩衝器（74S244×2。BUFN）
    ttl_74s244 u_rb0 (.gn({bufn, bufn}), .a(dout[7:0]), .y(mad[7:0]));
    ttl_74s244 u_rb1 (.gn({bufn, bufn}), .a(dout[15:8]), .y(mad[15:8]));

    // ---------------------------------------------------------------- 表示の読出しと画素（§05）
    // 74S74：DCK（P1 を 21.47727 MHz で取り直す）と AV（AS で立て、COEN↑ で消す）
    wire dck, av;
    ttl_74s74 #(.TPD(3.0)) u_dck (
        .clk({coen, c21}), .prn({asn_v, 1'b1}), .clrn(2'b11), .d({1'b0, p1}), .q({av, dck}), .qn());

    // 属性のラッチ（74LS377。/G＝HSYNC）：HZ（MAD15–12）、HSD（MAD9–8）、BLINK1（MA18）
    wire [7:0] attr;
    ttl_74ls377 u_attr (.clk(dck), .gn(hsync), .d({1'b0, ma[18], mad[9:8], mad[15:12]}), .q(attr));
    wire [3:0] hz = attr[3:0];
    wire hsd0 = attr[4], hsd1 = attr[5], blink1 = attr[6];

    wire vqn, w1n, w2n, w3n, s0n, c1n, b1n, b3n;
    wire b2;
    vid_vld u_vld (
        .clk(dck), .ce(1'b1), .AV(av), .DRAW(draw), .MRD(mrd), .HSYNC(hsync), .P2(p2), .HSD1(hsd1), .HSD0(hsd0),
        .CUD1N(cud1n), .CUD2N(cud2n), .DISP1N(disp1n), .DISP2N(disp2n), .B2(b2),
        .VQN(vqn), .W1N(w1n), .W2N(w2n), .W3N(w3n), .S0N(s0n), .C1N(c1n), .B1N(b1n), .B3N(b3n));

    // 表示のラッチ（74LS377×2。CLK＝COEN、/G＝VQN）
    wire [15:0] lq;
    ttl_74ls377 u_lat0 (.clk(coen), .gn(vqn), .d(dout[7:0]), .q(lq[7:0]));
    ttl_74ls377 u_lat1 (.clk(coen), .gn(vqn), .d(dout[15:8]), .q(lq[15:8]));

    // 74S00：74LS194 の S0＝S0N の反転、S1＝NAND(S0N, /RCO)、74LS169 の /LOAD＝S1 の反転（1 個余る）
    wire rcon;
    wire [3:0] nand_y;
    ttl_74s00 u_nand (.a({1'b1, nand_y[1], s0n, s0n}), .b({1'b1, nand_y[1], rcon, s0n}), .y(nand_y));
    wire s0 = nand_y[0], s1 = nand_y[1], zloadn = nand_y[2];

    // 横のズーム（74LS169。下へ数え、/LOAD で HZ を取る）
    wire [3:0] zc;
    ttl_74ls169 u_zoom (
        .clk(dck), .loadn(zloadn), .ud(1'b0), .enpn(1'b0), .entn(1'b0), .d(hz), .q(zc), .rcon(rcon));

    // シフトレジスタ（74LS194×4。面 k の A〜D に語の bit k・k＋4・k＋8・k＋12、QA が画素の番号の bit k）
    wire [3:0] q;
    generate
        for (k = 0; k < 4; k = k + 1) begin : plane
            wire [3:0] sq;
            ttl_74ls194 sr (
                .clk(dck), .clrn(1'b1), .s1(s1), .s0(s0), .sr(1'b0), .sl(1'b0),
                .d({lq[k + 12], lq[k + 8], lq[k + 4], lq[k]}), .q(sq));
            assign q[k] = sq[0];
        end
    endgenerate

    // 74LS175（DCK）：C2・B2（C1N・B1N の 1 縁遅れ）、HB（DISP1N）、HBQ（HB の 1 縁遅れ）
    wire [3:0] f175, f175n;
    wire hb = f175[2], hbq = f175[3];
    ttl_74ls175 #(.INIT(4'hF)) u_175 (.clk(dck), .clrn(1'b1), .d({hb, disp1n, b1n, c1n}), .q(f175), .qn(f175n));
    wire c2 = f175n[0];
    assign b2 = f175n[1];

    // ---------------------------------------------------------------- パレット（§05、§08）
    wire fsn, wbn, wfn, cp, tk, crco;
    wire [3:0] ba, fa, cq;
    vid_fad u_fad (
        .Q0(q[0]), .Q1(q[1]), .Q2(q[2]), .Q3(q[3]), .C2(c2), .BLINK1(blink1),
        .BA0(ba[0]), .BA1(ba[1]), .BA2(ba[2]), .BA3(ba[3]), .FSN(fsn),
        .FA0(fa[0]), .FA1(fa[1]), .FA2(fa[2]), .FA3(fa[3]));

    // 裏と表の番地：74LS157（CP で CPU の A4–A1 か写しの番地）と 74LS163（写しの番地）
    ttl_74s157 u_bam (.s(cp), .gn(1'b0), .a(a[4:1]), .b(cq), .y(ba));
    ttl_74ls163 u_cpy (.clk(c16), .clrn(cp), .loadn(1'b1), .enp(cp), .ent(tk), .d(4'h0), .q(cq), .rco(crco));

    // Am27LS03×6：裏は CPU の D11–D0 を取って反転を出し、表はそれを取って元の値を出す。表の出力は 1 kΩ で GND。
    // 電源投入の中身は、エミュレータ（色 0）に合わせ、裏は 0、表は F（出力が 0）にする
    wire [11:0] bq;
`ifdef SYNTHESIS
    wire [11:0] fq;
`else
    tri0 [11:0] fq;
`endif
    generate
        for (k = 0; k < 3; k = k + 1) begin : pal
            am27ls03 #(.INIT(4'h0)) back (
                .a(ba), .csn(1'b0), .wen(wbn), .d(d[4 * k + 3:4 * k]), .qn(bq[4 * k + 3:4 * k]));
            am27ls03 #(.INIT(4'hF)) front (
                .a(fa), .csn(1'b0), .wen(wfn), .d(bq[4 * k + 3:4 * k]), .qn(fq[4 * k + 3:4 * k]));
        end
    endgenerate

    // 画素のレジスタ（74LS374×2。/OE＝B3N）
    wire [3:0] px_nc;
    ttl_74ls374 u_px0 (.clk(dck), .oen(b3n), .d(fq[7:0]), .q(rgb[7:0]));
    ttl_74ls374 u_px1 (.clk(dck), .oen(b3n), .d({4'h0, fq[11:8]}), .q({px_nc, rgb[11:8]}));

    // ---------------------------------------------------------------- 同期（§06）
    wire [3:0] kk;
    vid_vsy #(.INIT_K0(1'b0), .INIT_K1(1'b0), .INIT_K2(1'b0), .INIT_K3(1'b0)) u_vsy (
        .clk(dck), .ce(1'b1), .HSYNC(hsync), .VSYNC(vsync),
        .K0(kk[0]), .K1(kk[1]), .K2(kk[2]), .K3(kk[3]), .BFPN(bfpn), .PCPN(pcpn), .CSYNC(csync));

    // ---------------------------------------------------------------- ラスタの番号と映像の割込み（§07）
    wire hsq, hsp, vsq, clrn_l, l8, dln, vb, vben, lrco, rco0;
    vid_viq #(.INIT_HSQ(1'b0), .INIT_HSP(1'b0), .INIT_VSQ(1'b0), .INIT_L8(1'b0), .INIT_VB(1'b0)) u_viq (
        .clk(dck), .ce(1'b1), .HSYNC(hsync), .VSYNC(vsync), .DISP1N(disp1n), .LRCO(lrco),
        .HSQ(hsq), .HSP(hsp), .VSQ(vsq), .CLRN(clrn_l), .L8(l8), .DLN(dln), .VB(vb), .VBEN(vben));
    wire [7:0] line_lo;
    ttl_74ls163 u_line0 (
        .clk(dck), .clrn(clrn_l), .loadn(1'b1), .enp(hsp), .ent(hsp), .d(4'h0), .q(line_lo[3:0]), .rco(rco0));
    ttl_74ls163 u_line1 (
        .clk(dck), .clrn(clrn_l), .loadn(1'b1), .enp(hsp), .ent(rco0), .d(4'h0), .q(line_lo[7:4]), .rco(lrco));

    // LINE_CMP（74LS377。CLK＝C16、/G＝CMPCKN）と一致（74LS688）
    wire cmpckn, eqn;
    wire [7:0] cmp;
    ttl_74ls377 u_cmp (.clk(c16), .gn(cmpckn), .d(d[7:0]), .q(cmp));
    ttl_74ls688 u_eq (.gn(1'b0), .p(line_lo), .q(cmp), .peqn(eqn));

    wire rwsn, en0, en1, en2, direct, vblpn, hblpn;
    vid_vpr #(.INIT_EN0(1'b0), .INIT_EN1(1'b0), .INIT_EN2(1'b0), .INIT_DIRECT(1'b0)) u_vpr (
        .clk(c16), .ce(1'b1), .RWSN(rwsn), .A1(a[1]), .D0(d[0]), .D1(d[1]), .D2(d[2]), .D8(d[8]), .D9(d[9]),
        .VBEN(vben), .HB(hb), .HBQ(hbq), .EQN(eqn), .RSTN(rstn),
        .IRQ1N(irq6n), .EN0(en0), .EN1(en1), .EN2(en2), .DIRECT(direct), .VBLPN(vblpn), .HBLPN(hblpn),
        .IRQ2N(irq6n));

    // ---------------------------------------------------------------- パレットの書込みと映像の窓（§08）
    // 74S74 の残りの半分：HS1（HSYNC を C16 で取る。もう半分はブリッジの CS の遅れで、bridge.v が別に持つ）。
    // A 基板では D は 74S244 で緩衝した HSB（a.toml。DR-203）
    wire hs1, hs1_nc, hs2, armn, dkn;
    wire pseln, lrdn, irdn, rdn;
    ttl_74s74 #(.TPD(3.0)) u_hs1 (
        .clk({1'b0, c16}), .prn(2'b11), .clrn(2'b11), .d({1'b0, hsync}), .q({hs1_nc, hs1}), .qn());
    vid_vpc #(.INIT_HS2(1'b0), .INIT_CP(1'b0), .INIT_TK(1'b0)) u_vpc (
        .clk(c16), .ce(1'b1), .ASN(asn), .PSELN(pseln), .CLK8(clk8), .F0(f0), .HS1(hs1), .CRCO(crco),
        .DIRECT(direct), .RW(rw),
        .HS2(hs2), .ARMN(armn), .CP(cp), .WBN(wbn), .FSN(fsn), .WFN(wfn), .DKN(dkn), .TK(tk));

    // 74S260：Z1（A6–A2）と Z2（A11–A7）
    ttl_74s260 u_z (.a(a[6:2]), .b(a[11:7]), .y1(z1), .y2(z2));
    assign vblank = vb;
    assign hblank = hb;

    vid_vdc u_vdc (
        .VWINN(vwinn), .Z2(z2), .A6(a[6]), .A5(a[5]), .A4(a[4]), .A3(a[3]), .A2(a[2]), .A1(a[1]), .ASN(asn),
        .RW(rw), .UDSN(udsn), .LDSN(ldsn), .DKN(dkn),
        .IODTKN(iodtkn), .PSELN(pseln), .LRDN(lrdn), .IRDN(irdn), .RDN(rdn), .CMPCKN(cmpckn), .RWSN(rwsn),
        .PDTKN(iodtkn));

    // 読出し：上位 8 bit は VRD、下位 8 bit は 74LS244×2（LINE は L7–L0、VIDEO_IRQ は 0 と EN2–EN0）
    vid_vrd u_vrd (
        .RDN(rdn), .IRDN(irdn), .L8(l8), .VB(vb), .HB(hb), .HBLPN(hblpn), .VBLPN(vblpn),
        .D8(d[8]), .D9(d[9]), .D10(d[10]), .D11(d[11]), .D12(d[12]), .D13(d[13]), .D14(d[14]), .D15(d[15]));
    ttl_74s244 u_lrd (.gn({lrdn, lrdn}), .a(line_lo), .y(d[7:0]));
    ttl_74s244 u_ird (.gn({irdn, irdn}), .a({5'b00000, en2, en1, en0}), .y(d[7:0]));

`ifndef SYNTHESIS
    // 試験台のための VRAM の読み書き（語番地 w の bit k は、行 w[7:0]・列 w[15:8] の DRAM k）
    task vram_poke(input [15:0] w, input [15:0] v);
        begin
            vram[0].chip.mem[{w[7:0], w[15:8]}] = v[0];
            vram[1].chip.mem[{w[7:0], w[15:8]}] = v[1];
            vram[2].chip.mem[{w[7:0], w[15:8]}] = v[2];
            vram[3].chip.mem[{w[7:0], w[15:8]}] = v[3];
            vram[4].chip.mem[{w[7:0], w[15:8]}] = v[4];
            vram[5].chip.mem[{w[7:0], w[15:8]}] = v[5];
            vram[6].chip.mem[{w[7:0], w[15:8]}] = v[6];
            vram[7].chip.mem[{w[7:0], w[15:8]}] = v[7];
            vram[8].chip.mem[{w[7:0], w[15:8]}] = v[8];
            vram[9].chip.mem[{w[7:0], w[15:8]}] = v[9];
            vram[10].chip.mem[{w[7:0], w[15:8]}] = v[10];
            vram[11].chip.mem[{w[7:0], w[15:8]}] = v[11];
            vram[12].chip.mem[{w[7:0], w[15:8]}] = v[12];
            vram[13].chip.mem[{w[7:0], w[15:8]}] = v[13];
            vram[14].chip.mem[{w[7:0], w[15:8]}] = v[14];
            vram[15].chip.mem[{w[7:0], w[15:8]}] = v[15];
        end
    endtask

    function [15:0] vram_peek(input [15:0] w);
        begin
            vram_peek = {
                vram[15].chip.mem[{w[7:0], w[15:8]}], vram[14].chip.mem[{w[7:0], w[15:8]}],
                vram[13].chip.mem[{w[7:0], w[15:8]}], vram[12].chip.mem[{w[7:0], w[15:8]}],
                vram[11].chip.mem[{w[7:0], w[15:8]}], vram[10].chip.mem[{w[7:0], w[15:8]}],
                vram[9].chip.mem[{w[7:0], w[15:8]}], vram[8].chip.mem[{w[7:0], w[15:8]}],
                vram[7].chip.mem[{w[7:0], w[15:8]}], vram[6].chip.mem[{w[7:0], w[15:8]}],
                vram[5].chip.mem[{w[7:0], w[15:8]}], vram[4].chip.mem[{w[7:0], w[15:8]}],
                vram[3].chip.mem[{w[7:0], w[15:8]}], vram[2].chip.mem[{w[7:0], w[15:8]}],
                vram[1].chip.mem[{w[7:0], w[15:8]}], vram[0].chip.mem[{w[7:0], w[15:8]}]};
        end
    endfunction
`endif
endmodule

`default_nettype wire
