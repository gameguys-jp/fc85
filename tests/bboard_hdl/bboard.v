// B 基板の最上位（DR-184）。ブロックの模型をつなぎ、基板の縁（A 基板とのケーブル、子基板のヘッダ、模型の外の
// 部品）を口にした。回路図の結線表（tools/schematic/boards/b.toml）はこの模型から起こす。
//
// - Data Fabric（../fabric_hdl/fabric.v）、DOC のブリッジの B の側（../docboard_hdl/docboard.v の docb_b）、
//   2 つの窓の解読と答え（../bports_hdl/temporal.v の bwin）、ADPCM・本体 DAC・音声クロック（../bports_hdl/audio.v の
//   aboard）と、ポートの側の部品（P1A、U45–U47、U56、U57。fabric.md §08）。
// - 模型の外：MSM5205、HA17408×2、HD14050B（V̄C̄K̄ の緩衝）、発振子、ジャンパ、引上げ、ヘッダ（b.toml に書く）。
// - 口の名前は、子基板のヘッダの線の名前にそろえた（DOC 子基板の A・AD のバスは doca・docad）。ヘッダからヘッダへ
//   素通りする線（irq2n、irq4n）も口に置いた。
// - 試験台はない。動きはブロックごとの模型（tests/fabric_hdl、docboard_hdl、bports_hdl）で確かめ、ここは Yosys で
//   つながりを確かめるだけ（run.py）。

`timescale 1ns / 1ps
`default_nettype none

module bboard (
    // ---------------------------------------------------------------- A 基板（ケーブル 1：ホストバスの側）
    input  wire        c16,       // 16 MHz
    input  wire        clk8,      // 68000 のクロック（音声クロックの既定と DOC 子基板）
    input  wire        resn,      // 電源投入のリセット
    input  wire        rstn,      // 68000 の RESET
    input  wire [12:1] a,         // 74LS244×3 の後（いつも開く。input.md §08）
    input  wire        asn,
    input  wire        udsn,
    input  wire        ldsn,
    input  wire        rw,
    input  wire        dcsn,      // 74LS138 の出力 1：DOC の窓
    input  wire        y2n,       // 2：DSP bridge
    input  wire        y3n,       // 3：ADPCM
    input  wire        y4n,       // 4：Temporal
    input  wire        fcsn,      // 5：Data Fabric
    input  wire        prgsn,     // DSP のプログラムの窓（ADEC0）
    inout  wire [15:0] bd,        // 74LS245×2 の後
    output wire        iodtkn,    // 開放コレクタ（引上げは A 基板）
    output wire        brgn,
    output wire        irq3n,     // レベル 3（Data Fabric、ADPCM）
    inout  wire        irq2n,     // レベル 2（DSP 子基板から素通り）
    inout  wire        irq4n,     // レベル 4（DOC 子基板の IRQN から素通り）
    input  wire        vblank,    // TRIGGER 1・2（映像）と Temporal 子基板
    input  wire        hblank,
    input  wire        extrig,    // TRIGGER 4（拡張の端子）
    // ---------------------------------------------------------------- A 基板（ケーブル 2：ポートの側）
    inout  wire [15:0] afd,       // U45–U47 の A 基板の側（port 0・1・9）
    output wire [15:0] pa,
    output wire        rq0n,
    output wire        rq9n,
    output wire        opw,
    output wire        opword,
    output wire        dackn,     // P1A → ACRTC のブリッジ（DKFN）
    input  wire        dts,       // ACRTC のブリッジの同期化：DTACK、DONE、DREQ
    input  wire        dnf,
    input  wire        rdy1,
    inout  wire [7:0]  xd,        // U57 の拡張の側（port 8、10〜15）
    output wire        xsn,
    output wire [3:0]  opp,
    output wire        sclk,
    output wire        wphn,
    input  wire        xrdy,
    input  wire        or10,
    output wire        rst10n,
    input  wire        pres8n,
    input  wire [15:10] presn,
    // ---------------------------------------------------------------- DSP 子基板（J1・J2）
    output wire        ph1,
    output wire        ph0,
    output wire        z1,
    output wire        z2,
    inout  wire [15:0] fd,        // Fabric のデータ（port 3・4 の FIFO と U51–U52 は子基板）
    output wire        si3,
    output wire        so4,
    output wire        oe4n,
    output wire        rst3n,
    output wire        rst4n,
    output wire        trg3,
    input  wire        ir3,
    input  wire        or4,
    // ---------------------------------------------------------------- Temporal 子基板（J1）
    output wire        t6wn,
    output wire        t7rn,
    output wire        rst6n,
    output wire        rst7n,
    output wire        twn,
    output wire        trn,
    output wire        tcn,
    output wire        rtwn,
    output wire        rtrn,
    output wire        rtcn,
    output wire        rtdn,
    input  wire        ovrn,
    input  wire        undn,
    inout  wire [7:0]  sd,
    // ---------------------------------------------------------------- DOC 子基板（J1）
    input  wire        docpresn,  // 子基板の側で GND（B で引上げ）
    output wire        s1n,
    output wire        bcn,
    output wire        rdhn,
    input  wire        e,
    input  wire        csn,
    input  wire        bwen,
    input  wire        brck,
    input  wire        p2ck,
    output wire [7:0]  u48q,
    output wire [7:0]  u49q,
    output wire [7:0]  u50q,
    inout  wire [7:0]  doca,
    inout  wire [7:0]  docad,
    output wire        doc,       // DOC 子基板がある（音声子基板の 4066 へも）
    // ---------------------------------------------------------------- 模型の外の部品（MSM5205、HA17408、HD14050B、ジャンパ）
    input  wire        aclk,      // 音声クロックのジャンパの先（CLK8 か外部）
    input  wire        vck,       // MSM5205 の V̄C̄K̄ を HD14050B で受けたもの
    output wire [3:0]  adn,       // MSM5205 の D3–D0
    output wire        ares,      // MSM5205 の RESET、S1、S2
    output wire        as1,
    output wire        as2,
    output wire [15:0] dac        // HA17408 の入力（上位 byte が L、下位 byte が R）
);
    // ---------------------------------------------------------------- Data Fabric
    wire        lclk, opldn, opvd, nxlg, nxp0, nxw, abhn, abln, absn, t67n, sid, si5, oe2n;
    wire        syn1, syn2n, bwn, b374oen, abqn, p1rn, p1mn, p2rn, waudn, dtackn_nc;
    wire        rdy2, ir5;
    wire [15:0] id, rstn_p;
    wire [15:0] cpu_q;
    fabric u_fab (
        .c16(c16), .resn(resn), .cpu_a(a[11:1]), .cpu_rw(rw), .cpu_fcsn(fcsn), .cpu_udsn(udsn), .cpu_ldsn(ldsn),
        .cpu_d(bd), .cpu_q(bd), .dtackn(dtackn_nc), .iodtkn(iodtkn), .irq3n(irq3n),
        .fd(fd), .pa(pa), .docpresn(docpresn), .doc(doc), .presn({presn, 1'b1, pres8n}),
        .rdy1(rdy1), .rdy2(rdy2), .ir3(ir3), .or4(or4), .ir5(ir5), .or10(or10), .xrdy(xrdy),
        .trig({vck, extrig, trg3, hblank, vblank}),
        .p1rn(p1rn), .p2rn(p2rn), .p1mn(p1mn), .abqn(abqn), .id(id), .waudn(waudn), .rstn(rstn_p),
        .sclk(sclk), .lclk(lclk), .wphn(wphn), .ph1(ph1), .ph0(ph0), .opldn(opldn), .opvd(opvd), .nxlg(nxlg),
        .nxp0(nxp0), .nxw(nxw), .opp(opp), .rq0n(rq0n), .rq9n(rq9n), .abhn(abhn), .abln(abln), .absn(absn),
        .t67n(t67n), .xsn(xsn), .opw(opw), .sid(sid), .si3(si3), .si5(si5), .so4(so4), .oe4n(oe4n), .t6wn(t6wn),
        .t7rn(t7rn), .oe2n(oe2n), .syn1(syn1), .syn2n(syn2n), .dcsn(dcsn), .bwn(bwn), .bcn(bcn),
        .b374oen(b374oen), .brgn(brgn), .opword(opword));
    wire rst2n, rst5n;
    assign {rst10n, rst7n, rst6n, rst5n, rst4n, rst3n, rst2n} = {rstn_p[10], rstn_p[7:2]};

    // ---------------------------------------------------------------- port 0・1・9：U45–U47（74LS245。A ＝ FD、B ＝ A 基板。
    // DIR ＝ OPW で、書込みは FD から A 基板へ。U47 は FD の下位を A 基板の上位の線へ入れ替える）
    ttl_74ls245 u45 (.dir(opw), .gn(abhn), .a(fd[15:8]), .b(afd[15:8]));
    ttl_74ls245 u46 (.dir(opw), .gn(abln), .a(fd[7:0]), .b(afd[7:0]));
    ttl_74ls245 u47 (.dir(opw), .gn(absn), .a(fd[7:0]), .b(afd[15:8]));

    // ---------------------------------------------------------------- port 1：P1A（PAL16R6A）
    wire p1a_pndn, p1a_dnmn, l2n;
    pal_p1a u_p1a (.clk(c16), .ce(1'b1), .WPHN(wphn), .OPLDN(opldn), .OPVD(opvd), .NXLG(nxlg), .NXP0(nxp0),
                   .DTS(dts), .DNF(dnf), .ABQN(abqn), .DACKN(dackn), .PNDN(p1a_pndn), .DNMN(p1a_dnmn),
                   .P1RN(p1rn), .P1MN(p1mn), .L2N(l2n));

    // ---------------------------------------------------------------- port 2：DOC のブリッジの B の側
    docb_b u_docb (.c16(c16), .lclk(lclk), .wphn(wphn), .l2n(l2n), .opldn(opldn), .nxw(nxw), .abqn(abqn), .bwn(bwn),
                   .e(e), .syn1(syn1), .syn2n(syn2n), .s1n(s1n), .rdhn(rdhn), .p2rn(p2rn), .fa(pa), .fd(fd[7:0]),
                   .oe2n(oe2n), .p2ck(p2ck), .u48q(u48q), .u49q(u49q), .u50q(u50q), .csn(csn), .bwen(bwen),
                   .brck(brck), .b374oen(b374oen), .cpu_a(a[8:1]), .cpu_d(bd[15:8]), .a(doca), .ad(docad));

    // ---------------------------------------------------------------- port 6・7：U56（74LS245。Temporal 子基板の SD）
    ttl_74ls245 u56 (.dir(opw), .gn(t67n), .a(fd[7:0]), .b(sd));

    // ---------------------------------------------------------------- port 8、10〜15：U57（74LS245。拡張）
    ttl_74ls245 u57 (.dir(opw), .gn(xsn), .a(fd[7:0]), .b(xd));

    // ---------------------------------------------------------------- 2 つの窓の解読と答え
    wire [7:0] wsn;
    wire       unda, half, vcks, unddn, ran, rddn;
    bwin u_win (.c16(c16), .ph1(ph1), .ph0(ph0), .asn(asn), .udsn(udsn), .ldsn(ldsn), .rw(rw), .a(a[11:1]),
                .y3n(y3n), .y4n(y4n), .doc(doc), .unda(unda), .half(half), .vcks(vcks), .unddn(unddn), .ovrn(ovrn),
                .undn(undn), .iodtkn(iodtkn), .wsn(wsn), .rtwn(rtwn), .rtrn(rtrn), .rtcn(rtcn), .rtdn(rtdn),
                .ran(ran), .rddn(rddn), .z1(z1), .z2(z2), .bd(bd));
    assign {tcn, trn, twn} = {wsn[7], wsn[3], wsn[2]};

    // ---------------------------------------------------------------- ADPCM・本体 DAC・音声クロック
    aboard u_aud (.c16(c16), .aclk(aclk), .ph1(ph1), .ph0(ph0), .wphn(wphn), .vck(vck), .si5(si5), .sid(sid),
                  .fd(fd), .resn(resn), .rstn(rstn), .rst5n(rst5n), .rst2n(rst2n), .waudn(waudn),
                  .id(id[11:0]), .doc(doc), .actn(wsn[0]), .astn(wsn[1]), .dcn(wsn[4]), .dsn(wsn[5]), .ddn(wsn[6]),
                  .ran(ran), .rddn(rddn), .a4(a[4]), .a1(a[1]), .unda(unda), .half(half), .vcks(vcks), .unddn(unddn),
                  .irq3n(irq3n), .trg3(trg3), .ir5(ir5), .ir2(rdy2), .adn(adn), .ares(ares), .as1(as1), .as2(as2),
                  .dac(dac), .bd(bd));
endmodule

`default_nettype wire
