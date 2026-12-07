// DOC 子基板の HDL の模型のつなぎ方（DR-177）。docs/spec/docboard.md §02〜§04 の回路を、部品ごとの module で
// つなぐ。子基板のデジタルの部品の全部（§08 の部品表のうち、ES5503 とアナログを除くもの）と、B 基板の DOC の側
// （E の同期化の 74ALS74、P2A、HACK の DOC のブリッジの部分、U48–U50、U58、ブリッジの 74LS244・74LS245・74LS374）を
// 載せる。ES5503・Data Fabric・68000 は試験台（tb_doc.v）が代わりをする。B の側は DR-184 で module docb_b に分け
// （B 基板の最上位の模型も使う）、B では Data Fabric の中にある HACK とブリッジの /OE の門だけを docb に置く。
//
// - 部品の module は ../hostbus_hdl/ttl.v（遅れは 0。74HCT04・74ALS00・74LS153・74ALS74 は同じ働きの 74S の module で
//   代わりにし、74S244 は 74LS244 の module）。PAL は、DRC が docboard_pal.v（tools/docboard/docboard_logic.py --verilog）、P2A と HACK が
//   ../fabric_hdl/fabric_pal.v（tools/fabric の式）。
// - A のバスと AD のバスの 10 kΩ の引上げ（SIP×2）は、試験台の tri1 の線にする。
// - 電源投入では E が High（記録は E High から始める。エミュレータの set_phase と同じ置き方）なので、同期化の
//   1 段目（SYN1）と P2A の SYN2N は E High に落ち着いた値から始める。DRC の登録は docboard_logic.py の DRC_INIT と
//   同じ値（ピンの値）。U48–U50 は 0（エミュレータの U49 の電源投入の値と同じ。回路では決まらない [V]）。
// - 子基板と B のヘッダは 1 つの module の中の線にする（片道 5 ns の遅れは扱わない。時間は docboard.md §06）。
// - 回路をわざと変えた模型（test_docboard_hdl.py。tools/docboard/docboard_logic.py の MUTATIONS と同じ）：
//   MUT_NO_CAS_BLOCK（CAS̄ を止めない）、MUT_U58_EARLY（U58 のクロックを遅延線の 150 ns の口から）、
//   MUT_SWAP_ROWS（E Low と E High の行を取り違える）、MUT_MUX_NO_DELAY（MUX に遅延線を通さない）、
//   MUT_BRCK_ON_RAS（ブリッジのラッチのクロックを E でなく RAS̄ で切る）。

`timescale 1ns / 1ps
`default_nettype none

module docb (
    // Data Fabric（TIM、P1A の L2、OPA の OPLD、NX の向き、打切り、OP の番地とデータ）
    input  wire        c16,
    input  wire        sclk,
    input  wire        lclk,
    input  wire        wphn,
    input  wire        l2n,
    input  wire        opldn,
    input  wire        nxw,
    input  wire        abqn,
    input  wire [15:0] fa,       // port 2 の番地（U48–U49 の D）
    input  wire [7:0]  fd,       // port 2 の書込みのデータ（ANX が FD に出す）
    input  wire        fdr,      // OP が port 2 の読出しを持つ（U58 が FD に出す [P]）
    // 68000（DOC の窓の /DCS、R/W、A8–A1、D15–D8）
    input  wire        dcsn,
    input  wire        rw,
    input  wire [7:0]  cpu_a,
    inout  wire [7:0]  cpu_d,
    // ES5503 のピン（E、RAS̄、CAS̄）と、子基板の A・AD のバス
    input  wire        e,
    input  wire        rasn,
    input  wire        casn,
    inout  wire [7:0]  a,
    inout  wire [7:0]  ad,
    // 試験台が見るもの
    output wire        dtkn,     // HACK の DTK（A 基板の DTACK の集めへ）
    output wire        p2rn,     // P2A の答え
    output wire        s1n,      // P2A が窓を取った（ヘッダへ）
    output wire        bcn,      // HACK が窓を取った（ヘッダへ）
    output wire        csn,      // DOC の CS̄
    output wire [7:0]  u58q,     // U58（P2A の読出しのラッチ）の Q
    output wire [7:0]  u49q,     // U49（E High の行）の Q
    output wire        casw,     // 波形 RAM の CAS̄
    output wire        wen       // 波形 RAM の WE̅
);
    // ================================================================ B 基板の DOC の側

    // HACK（PAL16R8A）の DOC のブリッジの部分（A ファイルの要求と CPU の窓は使わない）と、ブリッジの 74LS374 の
    // /OE ＝ ¬(DCS ∧ R/W)。B 基板ではどちらも Data Fabric の中（HACK、U62・U71。DR-183）なので、ここで代わりに置く
    wire syn1, syn2n, rdhn, bwn, bdtn, hack_yn, hack_capn, hack_hreqn;
    pal_hack u_hack (
        .clk(c16), .ce(1'b1), .AREQN(1'b1), .VLDN(1'b1), .SCLK(sclk), .SYN1(syn1), .SYN2N(syn2n), .DCSN(dcsn),
        .YN(hack_yn), .CAPN(hack_capn), .HREQN(hack_hreqn), .DTKN(dtkn), .BWN(bwn), .BCN(bcn), .BDTN(bdtn));
    wire b374_oen = ~(~dcsn & rw);

    // 残りの B の側（SYN1、P2A、U48–U50、U58、ブリッジ）は docb_b（下。B 基板の最上位 bboard も使う。DR-184）。
    // 試験台は FD を port 2 の読出しの間だけ離し（fdr）、その間は U58 が出す（/OE ＝ STB1 の OE2N ＝ ¬fdr。DR-183）
    wire p2ck, bwen, brck;
    wire [7:0] u48q, u50q;
    wire [7:0] fdbus;
    assign fdbus = fdr ? 8'bz : fd;
    docb_b u_b (.c16(c16), .lclk(lclk), .wphn(wphn), .l2n(l2n), .opldn(opldn), .nxw(nxw), .abqn(abqn), .bwn(bwn),
                .e(eb), .syn1(syn1), .syn2n(syn2n), .s1n(s1n), .rdhn(rdhn), .p2rn(p2rn), .fa(fa), .fd(fdbus),
                .oe2n(~fdr), .p2ck(p2ck), .u48q(u48q), .u49q(u49q), .u50q(u50q), .csn(csn), .bwen(bwen),
                .brck(brck), .b374oen(b374_oen), .cpu_a(cpu_a), .cpu_d(cpu_d), .a(a), .ad(ad));
    // 試験台が見る U58 の中身（/OE の前の値）
`ifdef SYNTHESIS
    assign u58q = 8'h00;
`else
    assign u58q = u_b.u58.r;
`endif

    // ================================================================ DOC 子基板（§02〜§04）

    // 74HCT04：DOC の CLK（試験台の DOC は CLK を使わないので 0）、RAS、BC、P2A（2 個余る）
    wire [5:0] hct_y;
    ttl_74s04 u_hct04 (.a({1'b0, 1'b0, s1n, bcn, rasn, 1'b0}), .y(hct_y));
    wire ras = hct_y[1];
    wire bc = hct_y[2];
    wire p2a = hct_y[3];

    // 74S244（DR-204）：ES5503 の NMOS の出力（IOL 1.6 mA）を TTL の重い入力から分ける。1G の側は RAS̄（遅延線と
    // MUX へ）、E（74LS153 の選択、DRC、ヘッダ）、CSTRB̄・CA3（4051 の INH の門へ。模型にないので結線表の override）。
    // 2G の側は CAS̄ だけで、/2G ＝ BLK：BLK の間は出力を切り、波形 RAM の CAS̄ は 4.7 kΩ の引上げで High のまま
    // （BLK が変わるのは RAS̄↓ の後で、そのとき DOC の CAS̄ は High）。DRAM の RAS̄、74LS373 の LE、74HCT04、
    // 74LS00 の E は ES5503 のピンのまま
`ifdef MUT_NO_CAS_BLOCK
    wire blk_g = 1'b0;
`else
    wire blk_g;
`endif
    wire [7:0] cb_y;
    ttl_74ls244 u_cb (.gn({blk_g, 1'b0}), .a({3'b000, casn, 1'b0, 1'b0, e, rasn}), .y(cb_y));
    wire rasb = cb_y[0];
    wire eb = cb_y[1];
`ifdef SYNTHESIS
    assign casw = cb_y[4];
`else
    tri1 casw_p;
    assign casw_p = cb_y[4];
    assign casw = casw_p;
`endif

    // 遅延線（5 タップ、1 タップ 60 ns）：60 ns の口（MUX）と 300 ns の口（U58 のクロック）[V]
    wire tap60, tap300;
`ifdef MUT_U58_EARLY
    delay_line #(.T1(60.0), .T2(150.0)) u_dl (.in(rasb), .t1(tap60), .t2(tap300));
`else
    delay_line #(.T1(60.0), .T2(300.0)) u_dl (.in(rasb), .t1(tap60), .t2(tap300));
`endif

    // DRC（PAL16R6A。RAS の立上り ＝ DOC の RAS̄↓ で登録する）
    wire pdon, blk, prd, bwcn, brd;
    doc_drc #(.INIT_BLK(1'b0), .INIT_WEN(1'b1), .INIT_PRD(1'b0), .INIT_BWCN(1'b1), .INIT_BRD(1'b0)) u_drc (
        .clk(ras), .ce(1'b1), .E(eb), .S1N(s1n), .BCN(bcn), .RDHN(rdhn), .RW(rw),
        .PDON(pdon), .BLK(blk), .WEN(wen), .PRD(prd), .BWCN(bwcn), .BRD(brd), .BWEN(bwen));
`ifndef MUT_NO_CAS_BLOCK
    assign blk_g = blk;
`endif

    // 74ALS00（DR-204 で 74LS00 から）：CSN ＝ ¬(E ∧ BC)、PAON ＝ ¬(E ∧ P2A)、P2CK ＝ ¬(PRD ∧ 300 ns の口)、
    // BRCK ＝ ¬(E ∧ BRD)。E は ES5503 のピンのまま（A のバスの受け渡しとブリッジの読出しの保持を延ばさない）
    wire [3:0] nand_y;
`ifdef MUT_BRCK_ON_RAS
    ttl_74s00 u_ls00 (.a({rasn, prd, e, e}), .b({brd, tap300, p2a, bc}), .y(nand_y));
`else
    ttl_74s00 u_ls00 (.a({e, prd, e, e}), .b({brd, tap300, p2a, bc}), .y(nand_y));
`endif
    assign csn = nand_y[0];
    wire paon = nand_y[1];
    assign p2ck = nand_y[2];
    assign brck = nand_y[3];

    // 74S32：MUX ＝ RAS̄ ∨ 60 ns の口（74S244 の後の RAS̄）。残りの 2 個は 4051 の INH（結線表の override）、1 個余る
    // （DR-204 で波形 RAM の CAS̄ の門は 74S244 の /2G に移した）
    wire [3:0] or_y;
`ifdef MUT_MUX_NO_DELAY
    wire tap_g = 1'b0;
`else
    wire tap_g = tap60;
`endif
    ttl_74s32 u_s32 (.a({1'b0, 1'b0, rasb, 1'b0}), .b({1'b0, 1'b0, tap_g, 1'b0}), .y(or_y));
    wire mux = or_y[1];

    // 74LS373：E Low の行（LE ＝ DOC の RAS̄。AD のバスの A8–A15 を RAS̄↓ で取る）
    wire [7:0] lat;
    ttl_74x373 u_373 (.le(rasn), .oen(1'b0), .d(ad), .q(lat));

    // 74LS153×4：選択 B ＝ E、A ＝ MUX。C0 ＝ A のバス（E Low の列）、C1 ＝ 74LS373（E Low の行）、C2 ＝ A のバス
    // （E High の列）、C3 ＝ U49（E High の行）
    wire [7:0] ma;
    genvar i;
    generate
        for (i = 0; i < 4; i = i + 1) begin : mx
`ifdef MUT_SWAP_ROWS
            ttl_74s153 u_153 (.sa(mux), .sb(eb), .g1n(1'b0), .g2n(1'b0),
                              .c1({lat[2 * i], a[2 * i], u49q[2 * i], a[2 * i]}),
                              .c2({lat[2 * i + 1], a[2 * i + 1], u49q[2 * i + 1], a[2 * i + 1]}),
                              .y1(ma[2 * i]), .y2(ma[2 * i + 1]));
`else
            ttl_74s153 u_153 (.sa(mux), .sb(eb), .g1n(1'b0), .g2n(1'b0),
                              .c1({u49q[2 * i], a[2 * i], lat[2 * i], a[2 * i]}),
                              .c2({u49q[2 * i + 1], a[2 * i + 1], lat[2 * i + 1], a[2 * i + 1]}),
                              .y1(ma[2 * i]), .y2(ma[2 * i + 1]));
`endif
        end
    endgenerate

    // P2A の緩衝器（74LS244×2）：U48 → A のバス（/G ＝ PAON）、U50 → AD のバス（/G ＝ PDON）
    ttl_74ls244 u_p244 (.gn({paon, paon}), .a(u48q), .y(a));
    ttl_74ls244 u_d244 (.gn({pdon, pdon}), .a(u50q), .y(ad));

    // 波形 RAM（HM4864A-15×8。DIN と DOUT を AD のバスにつなぐ。早い書込み）。時間の確かめ（CHECK）は -12 の値。
    // ttl.v の hm4864 は CAS̄↓ ですぐ出すので、ここで tCAC（75 ns。tRAC 150 は RAS̄↓ が CAS̄↓ の 125 ns 前なので
    // 先に満ちる）だけ遅らせる。離すのは CAS̄↑ ですぐ（tOFF は docboard_logic.py の時間の表で見る）
    wire [7:0] dq;
`ifdef SYNTHESIS
    assign ad = dq;
`else
    assign #(75.0, 75.0, 0.0) ad = dq;
`endif
    hm4864 #(.CHECK(1)) ram0 (.rasn(rasn), .casn(casw), .wen(wen), .a(ma), .din(ad[0]), .dout(dq[0]));
    hm4864 #(.CHECK(1)) ram1 (.rasn(rasn), .casn(casw), .wen(wen), .a(ma), .din(ad[1]), .dout(dq[1]));
    hm4864 #(.CHECK(1)) ram2 (.rasn(rasn), .casn(casw), .wen(wen), .a(ma), .din(ad[2]), .dout(dq[2]));
    hm4864 #(.CHECK(1)) ram3 (.rasn(rasn), .casn(casw), .wen(wen), .a(ma), .din(ad[3]), .dout(dq[3]));
    hm4864 #(.CHECK(1)) ram4 (.rasn(rasn), .casn(casw), .wen(wen), .a(ma), .din(ad[4]), .dout(dq[4]));
    hm4864 #(.CHECK(1)) ram5 (.rasn(rasn), .casn(casw), .wen(wen), .a(ma), .din(ad[5]), .dout(dq[5]));
    hm4864 #(.CHECK(1)) ram6 (.rasn(rasn), .casn(casw), .wen(wen), .a(ma), .din(ad[6]), .dout(dq[6]));
    hm4864 #(.CHECK(1)) ram7 (.rasn(rasn), .casn(casw), .wen(wen), .a(ma), .din(ad[7]), .dout(dq[7]));
endmodule

// B 基板の DOC の側（DR-184 で docb から分けた。B 基板の最上位 ../bboard_hdl/bboard.v も使う）：E の同期化の 1 段目
// （74ALS74 の半分。DR-088）、P2A、U48–U50、U58、ブリッジの 74LS244・74LS245・74LS374（DR-051）。HACK とブリッジの
// /OE は Data Fabric の中（外から受ける）。
module docb_b (
    input  wire        c16,
    input  wire        lclk,      // Fabric の TIM の LCLK（U50）
    input  wire        wphn,
    input  wire        l2n,       // P1A の L2
    input  wire        opldn,     // OPA の OPLD
    input  wire        nxw,       // NX の向き
    input  wire        abqn,      // 打切り（U68）
    input  wire        bwn,       // HACK：ブリッジが窓を待っていない
    input  wire        e,         // DOC の E（ヘッダ）
    output wire        syn1,      // E の同期化の 1 段目（P2A と HACK へ）
    output wire        syn2n,     // P2A の 2 段目（HACK へ）
    output wire        s1n,       // P2A が窓を取った（ヘッダへ）
    output wire        rdhn,      // P2A の預かりが読出し（ヘッダへ）
    output wire        p2rn,      // P2A の答え（Fabric の OPB へ）
    input  wire [15:0] fa,        // port 2 の番地（PA。U48–U49 の D）
    inout  wire [7:0]  fd,        // FD の下位（U50 の D、U58 の Q）
    input  wire        oe2n,      // STB1 の OE2N：U58 を FD に出す（DR-183）
    input  wire        p2ck,      // ヘッダ：U58 のクロック
    output wire [7:0]  u48q,      // ヘッダへ：U48–U50 の Q
    output wire [7:0]  u49q,
    output wire [7:0]  u50q,
    input  wire        csn,       // ヘッダ：ブリッジの 74LS244 の /G
    input  wire        bwen,      // ヘッダ：ブリッジの 74LS245 の /G
    input  wire        brck,      // ヘッダ：ブリッジの 74LS374 のクロック
    input  wire        b374oen,   // ブリッジの 74LS374 の /OE（Fabric の U71）
    input  wire [7:0]  cpu_a,     // A8–A1
    inout  wire [7:0]  cpu_d,     // D15–D8
    inout  wire [7:0]  a,         // ヘッダ：DOC の A のバス
    inout  wire [7:0]  ad         // ヘッダ：DOC の AD のバス
);
    // E の同期化の 1 段目（もう半分は使わない）
    wire [1:0] syn_q, syn_qn;
    ttl_74s74 #(.INIT(2'b01)) u_syn (.clk({1'b0, c16}), .prn(2'b11), .clrn(2'b11), .d({1'b0, e}), .q(syn_q),
                                     .qn(syn_qn));
    assign syn1 = syn_q[0];

    // P2A（PAL16R8A）
    wire s0n, pndn, ldqn, wqn;
    pal_p2a #(.INIT_SYN2N(1'b0)) u_p2a (
        .clk(c16), .ce(1'b1), .SYN1(syn1), .L2N(l2n), .OPLDN(opldn), .NXW(nxw), .ABQN(abqn), .WPHN(wphn), .BWN(bwn),
        .SYN2N(syn2n), .S1N(s1n), .S0N(s0n), .RDHN(rdhn), .PNDN(pndn), .P2RN(p2rn), .LDQN(ldqn), .WQN(wqn));

    // U58（74LS374。P2A の読出しのラッチ。CLK ＝ 子基板の P2CK、/OE ＝ OE2N）
    ttl_74ls374 u58 (.clk(p2ck), .oen(oe2n), .d(ad), .q(fd));

    // U48・U49（74LS377。番地。16 MHz、/EN ＝ LDQ）、U50（74LS377。書込みのデータ。LCLK、/EN ＝ P2R。読出しの
    // 答えのスロットにも FD を取る）
    ttl_74ls377 u48 (.clk(c16), .gn(ldqn), .d(fa[7:0]), .q(u48q));
    ttl_74ls377 u49 (.clk(c16), .gn(ldqn), .d(fa[15:8]), .q(u49q));
    ttl_74ls377 u50 (.clk(lclk), .gn(p2rn), .d(fd), .q(u50q));

    // ブリッジ（DR-051）：74LS244（A8–A1 → A のバス。/G ＝ CSN）、74LS245（D15–D8 → AD のバスの一方向。/G ＝ BWEN、
    // DIR 固定）、74LS374（AD のバス → D15–D8。CLK ＝ BRCK、/OE ＝ ¬(DCS ∧ R/W)。DR-183）
    ttl_74ls244 u_b244 (.gn({csn, csn}), .a(cpu_a), .y(a));
    ttl_74ls245 u_b245 (.dir(1'b1), .gn(bwen), .a(cpu_d), .b(ad));
    ttl_74ls374 u_b374 (.clk(brck), .oen(b374oen), .d(ad), .q(cpu_d));
endmodule

`default_nettype wire
