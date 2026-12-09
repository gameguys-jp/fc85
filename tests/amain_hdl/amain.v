// A 基板の最上位（DR-185）：CPU・メモリ部（hostbus）、Staging RAM・文字 ROM の部（staging）、映像の部（video）、
// ACRTC のブリッジ（vbridge）、入出力の部の A の分（inp_a）と、B 基板・拡張の端子への番地と制御の 74LS244×4 を
// つなぐ。回路図の結線表（tools/schematic/boards/a.toml）はこの模型を Yosys で平らにして作る。動きは確かめない
// （ブロックごとの模型 tests/hostbus_hdl・video_hdl がエミュレータと突き合わせる）。
//
// - 口は基板の縁ごと：模型にない部品（68000、Boot ROM、ACRTC、発振器、電源投入の RC、DAC の抵抗と BA7230LS）、
//   B 基板とのケーブル①〜③（名前は B 基板の J1–J3 に合わせ、B の側と違う線は a.toml で読み替える）、入力基板の
//   ヘッダ、カートリッジと拡張の端子。
// - 番地と制御の 74LS244（いつも開く。input.md §08）：U_AB0 が A8–A1、U_AB1 が A12–A9・AS・UDS・LDS・R/W、
//   U_AB2 が RESN・RESET（PRSTN）・PRGSN と B の窓の選択 5 本（74LS138 の出力 1〜5）、U_XB が拡張の A19–A13 と EXPN。
//   B 基板と拡張の端子は同じ緩衝した線を見る。
// - 74S260 と 74S74 の半分は、video と vbridge で 1 個ずつを分け合う（video.md §11）。模型では両方にあるので、
//   a.toml で vbridge の側を外し、video の部品へつなぎ替える。
// - 開放コレクタの線（IODTKN、IOVPAN、BRGN、IRQ1–IRQ7）と RESET・HALT の引上げは a.toml。
// - 色副搬送波の ÷6（74S175）はここで足した（video.md にない）。
// - 負荷を分ける 74S244×3（DR-203）：U_LA0・U_LA1 が A16–A1 を LA にし、DRAM・Staging・映像・ブリッジの選択器と
//   映像の PAL へ配る（68000 の番地は PAL・74LS138・Boot ROM・カートリッジ・74LS244 だけを見る）。U_MB は 16 MHz の
//   発振器、HSYNC（16 MHz で取る 74S74 の 2 個へ）、ACRTC の AS（74S74 の PRE へ）、DRAM の WE（R/W）を受ける。

`timescale 1ns / 1ps
`default_nettype none

module amain (
    // ---------------------------------------------------------------- 発振器と電源投入
    input  wire        c16osc,    // 16 MHz の発振器（U_MB で緩衝して C16）
    input  wire        c21,       // 21.47727 MHz（ジャンパの後。DR-035）
    input  wire        por_rc,    // 電源投入の RC の節
    // ---------------------------------------------------------------- 68000
    input  wire [23:1] a,
    input  wire [2:0]  fc,
    input  wire        asn,
    input  wire        udsn,
    input  wire        ldsn,
    input  wire        rw,
    inout  wire [15:0] d,
    output wire        clk8,
    output wire        dtackn,
    output wire        berrn,
    output wire        vpan,
    output wire [2:0]  ipln,
    inout  wire        resetn,
    output wire        haltn,
    // ---------------------------------------------------------------- Boot ROM とカートリッジ
    output wire        romn,
    output wire        roen,
    output wire        cartn,
    output wire        crdn,
    input  wire        cartpn,
    // ---------------------------------------------------------------- ACRTC（HD63484）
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
    output wire        clk2,
    output wire        acsn,
    output wire        acrw,
    output wire        acrs,
    output wire        adackn,
    inout  wire [15:0] acd,
    input  wire        acdtn,
    input  wire        dreqn,
    input  wire        donen,
    // ---------------------------------------------------------------- 映像の出力（DAC の抵抗と BA7230LS）
    inout  wire [11:0] rgb,
    output wire        csync,
    output wire        bfpn,
    output wire        pcpn,
    output wire        fsc,       // 色副搬送波（21.47727 MHz÷6。BA7230LS の VC へ）
    // ---------------------------------------------------------------- B 基板とのケーブル①〜③
    output wire [12:1] ba,        // 緩衝した番地（B の a）
    output wire        basn,
    output wire        budsn,
    output wire        bldsn,
    output wire        brw,
    output wire        bresn,
    output wire        brstn,
    output wire        bprgsn,
    output wire        dcsn,      // B の窓（74LS138 の出力 1〜5）
    output wire        y2n,
    output wire        y3n,
    output wire        y4n,
    output wire        fcsn,
    inout  wire        iodtkn,    // 開放コレクタの線（引上げは a.toml）
    inout  wire        iovpan,
    inout  wire        brgn,
    inout  wire        irq1n,
    inout  wire        irq2n,
    inout  wire        irq3n,
    inout  wire        irq4n,
    inout  wire        irq5n,
    inout  wire        irq6n,
    inout  wire        irq7n,
    inout  wire [15:0] bd,
    output wire        vblank,
    output wire        hblank,
    input  wire        rq0n,
    input  wire        rq9n,
    input  wire        opw,
    input  wire        opword,
    input  wire        dkfn,      // B の P1A の DACKN（B では dackn）
    output wire        dts,
    output wire        rdy1,
    output wire        dns,       // B では dnf
    inout  wire [15:0] fd,        // B では afd
    input  wire [15:0] pa,
    // ---------------------------------------------------------------- 入力基板のヘッダ
    output wire        inpn,
    output wire        vwinn,
    output wire        z2,
    output wire        prstn,
    // ---------------------------------------------------------------- 拡張の端子
    output wire [19:13] xa,
    output wire        xexpn
);
    // ---------------------------------------------------------------- 負荷を分ける緩衝器（74S244×3。いつも開く。DR-203）
    // U_LA0・U_LA1：A16–A1 → LA。U_MB：発振器 → C16、HSYNC → HSB、ACRTC の AS → ASVB、R/W → WEB（DRAM の WE）。
    // U_MB の残りの 4 個は入力を GND にし、出力はつながない。基板では 5 個目で CLK8 を緩衝して CLK8B にし、C16 で
    // 数える PAL と B へ配る（a.toml の override。U1B は入力基板への CLK8I。OI-134）
    wire [16:1] la;
    wire c16, hsb, asvb, web;
    wire [3:0] mb_nc;
    ttl_74s244 u_la0 (.gn(2'b00), .a(a[8:1]), .y(la[8:1]));
    ttl_74s244 u_la1 (.gn(2'b00), .a(a[16:9]), .y(la[16:9]));
    ttl_74s244 u_mb (.gn(2'b00), .a({4'b0000, rw, asn_v, hsync, c16osc}), .y({mb_nc, web, asvb, hsb, c16}));

    // ---------------------------------------------------------------- CPU・メモリ部
    wire dtkn, sdtkn, cromn, stgn, prgsn, ioan, iackn, ramn, w1n, soen, croen, f1, f0, xwn, resn;
    wire [7:0] win_n;
    hostbus u_hb (
        .c16(c16), .por_rc(por_rc), .a(a), .la(la), .fc(fc), .asn(asn), .udsn(udsn), .ldsn(ldsn), .rw(rw),
        .web(web), .d(d),
        .clk8(clk8), .dtackn(dtackn), .berrn(berrn), .vpan(vpan), .ipln(ipln), .resetn(resetn), .haltn(haltn),
        .hsync(hsb), .cartpn(cartpn), .iodtkn(iodtkn), .dtkn(dtkn), .sdtkn(sdtkn), .iovpan(iovpan), .brgn(brgn),
        .irqn({irq7n, irq6n, irq5n, irq4n, irq3n, irq2n, irq1n}), .win_n(win_n), .romn(romn), .cromn(cromn),
        .stgn(stgn), .cartn(cartn), .prgsn(prgsn), .ioan(ioan), .iackn(iackn), .ramn(ramn), .w1n(w1n), .roen(roen),
        .crdn(crdn), .soen(soen), .croen(croen), .f1(f1), .f0(f0), .xwn(xwn), .resn(resn), .prstn(prstn));
    assign inpn = win_n[6];
    assign vwinn = win_n[7];

    // ---------------------------------------------------------------- Staging RAM・文字 ROM の部
    staging u_stg (
        .c16(c16), .clk8(clk8), .f1(f1), .f0(f0), .xwn(xwn), .a(la[15:1]), .asn(asn), .udsn(udsn), .ldsn(ldsn),
        .d(d), .cromn(cromn), .soen(soen), .croen(croen), .dtkn(dtkn), .sdtkn(sdtkn), .rq0n(rq0n), .rq9n(rq9n),
        .opw(opw), .opword(opword), .pa(pa), .fd(fd));

    // ---------------------------------------------------------------- 映像の部と ACRTC のブリッジ
    wire z1;
    video u_vid (
        .c21(c21), .mcyc(mcyc), .mrd(mrd), .draw(draw), .hsync(hsync), .vsync(vsync), .asn_v(asvb),
        .disp1n(disp1n), .disp2n(disp2n), .cud1n(cud1n), .cud2n(cud2n), .mad(mad), .ma(ma), .clk2(clk2),
        .c16(c16), .clk8(clk8), .f0(f0), .a(la[11:1]), .vwinn(win_n[7]), .asn(asn), .udsn(udsn), .ldsn(ldsn),
        .rw(rw), .rstn(prstn), .d(d), .iodtkn(iodtkn), .irq6n(irq6n), .rgb(rgb), .csync(csync), .bfpn(bfpn),
        .pcpn(pcpn), .vblank(vblank), .hblank(hblank), .z1(z1), .z2(z2));
    vbridge u_vb (
        .c16(c16), .clk8(clk8), .f0(f0), .a(la[11:1]), .winn(win_n[0]), .asn(asn), .udsn(udsn), .ldsn(ldsn),
        .rw(rw), .d(d), .iodtkn(iodtkn), .brgn(brgn), .csn(acsn), .acrw(acrw), .acrs(acrs), .dackn(adackn),
        .acd(acd), .acdtn(acdtn), .dreqn(dreqn), .donen(donen), .dkfn(dkfn), .opw(opw), .fd(fd), .dts(dts),
        .rdy1(rdy1), .dns(dns));

    // 色副搬送波：74S175 の 3 段のジョンソンカウンタで ÷6（デューティ 50 %）。使わない形（010・101）から抜けるよう、
    // RESN で 000 にそろえる。4 個目は使わない
    wire [3:0] sc_q, sc_qn;
    ttl_74ls175 #(.INIT(4'h0)) u_sc (.clk(c21), .clrn(resn), .d({1'b0, sc_q[1], sc_q[0], sc_qn[2]}), .q(sc_q),
                                     .qn(sc_qn));
    assign fsc = sc_q[2];

    // ---------------------------------------------------------------- B 基板へのデータと拡張の窓
    wire bden, bdir, expn;
    inp_a u_ia (.a(a), .asn(asn), .rw(rw), .ioan(ioan), .prgsn(prgsn), .d(d), .bd(bd), .bden(bden), .bdir(bdir),
                .expn(expn));

    // ---------------------------------------------------------------- 番地と制御の緩衝器（74LS244×4。いつも開く）
    ttl_74s244 u_ab0 (.gn(2'b00), .a(a[8:1]), .y(ba[8:1]));
    ttl_74s244 u_ab1 (.gn(2'b00), .a({rw, ldsn, udsn, asn, a[12:9]}), .y({brw, bldsn, budsn, basn, ba[12:9]}));
    ttl_74s244 u_ab2 (.gn(2'b00), .a({win_n[5:1], prgsn, prstn, resn}),
                      .y({fcsn, y4n, y3n, y2n, dcsn, bprgsn, brstn, bresn}));
    ttl_74s244 u_xb (.gn(2'b00), .a({expn, a[19:13]}), .y({xexpn, xa}));
endmodule

`default_nettype wire
