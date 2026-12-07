// Data Fabric（最終試作機）の HDL の模型：fabric.md §02〜§07・§09 の部品のつなぎ方。
//
// PAL と PROM は式から生成した module（fabric_pal.v。`py tools/fabric/fabric_logic.py --verilog`）、TTL は
// 型番ごとの動作の模型（../hostbus_hdl/ttl.v と、Fabric だけの部品と許可の口のある版の ttl.v）。範囲は門の模型（emulator/crates/board/tests/fabric_gate）と同じで、ポートの
// 向こう（P1A、P2A、STB の先、FIFO、ACRTC と DOC）は試験台が受け持つ。P1A・P2A の答え（P1R・P2R・P1M）と
// 読出しの FD は外から入れ、打切り（ABQ）、PA、FD（書込み）、PORT_RESET、AUDIO_N の書込みの信号を外に出す。
//
// クロック（fabric.md §03）：16 MHz（c16）の縁に、TIM の出すクロックの立上りを許可として与える。SCLK は q0 の縁
// （q3 の間 WPHN が Low）、MCLK・LCLK は q2 の縁（q1 の間）。AFC1 の PSC・PDC・HRC でゲートするラッチも、
// LCLK の許可にまとめた。CPU のストローブの終わりで変わる部品（設定のレジスタ、B ファイル、PORT_RESET、
// AUDIO_N）は、解読した書込みの信号そのものをクロックにする。論理合成（-DSYNTHESIS。回路図の道具）では、
// 許可の代わりに実物のクロックの線（U39 の分配と U72 の門）をクロックのピンにつなぐ（DR-182。下の `FCK_*`）。
//
// つなぎ（USEL、OKS、HOLD、LG、F4、BUSY、IMM、IRQ、チャネルの選択の反転など）は、DR-182 で門の包み（U40–U44、
// U62–U63、U68、U69–U72）に割り当てた（末尾の「つなぎの門」）。部品の割り当て（U22–U29 の MASK・XOR の順など）の
// うち fabric.md にないものは、この模型の仮の置き方。
//
// 電源投入時（資料にない [V]）：PAL の登録出力のピンは 1（PAL の電源投入のリセットでレジスタが 0、出力はその反転）。
// 門の模型は OPB の ODN・TOR と REQ の 5 本を 0 にするが、1 でも STOP の要求（STPQ）が START より先なので何も
// 起きず、突き合わせの結果は同じ。TTL のレジスタと A ファイル・B ファイルの中身は 0（設定の MASK は 0xFFFF、NX の
// STVN・STLN は 1）、TIM は RESN の縁で q3・X に戻る。いずれも門の模型・動作の模型と同じ値。
//
// STATUS の読出し（U9–U10）：CHS・STS のピン（DONEN など）は負の論理で、RD も反転のバス（U3–U4 で CPU へ反転）
// なので、反転しない緩衝器（74LS244）でつなぐ。fabric.md §09 の部品表は 74LS240 と書くが、それでは CPU が
// STATUS を反転して読む（74LS240 にすると突き合わせの CPU の読出しで食い違う）[V]。

`timescale 1ns / 1ns
`default_nettype none

module fabric (
    input  wire        c16,       // 16 MHz
    input  wire        resn,      // 電源投入のリセット（TIM、PRST）
    // CPU のインタフェース（A 基板から。DR-098）
    input  wire [11:1] cpu_a,
    input  wire        cpu_rw,
    input  wire        cpu_fcsn,
    input  wire        cpu_udsn,
    input  wire        cpu_ldsn,
    input  wire [15:0] cpu_d,     // 68000 の書込みデータ（U1–U2 へ）
    output wire [15:0] cpu_q,     // U3–U4 の出力（RDEN の間。ほかは z）
    output wire        dtackn,    // HACK の DTK（試験台が見る。基板では下の iodtkn）
    output wire        iodtkn,    // HACK の DTK を U62・U69 で開放コレクタにしたもの（A 基板の DTACK の集めの IODTKN へ。DR-184）
    output wire        irq3n,     // IRQ_EN ∧ (DONE ∨ ERROR) の 2 チャネル。開放コレクタ（U69）でレベル 3 の線へ（DR-182）
    // ポートの側
    inout  wire [15:0] fd,        // Fabric のデータ（W のスロットは ANX が、R のスロットはポートが出す）
    output wire [15:0] pa,        // ポートの番地（PS か PD）
    input  wire        docpresn,  // DOC 子基板の /PRES（子基板の側で GND、B 基板で引上げ。DR-184）。DOCN はこの線
    output wire        doc,       // DOC 子基板がある（U40 の反転。STB1、U68・U71 と B の窓・ADPCM の部へ）
    input  wire [15:8] presn,     // モジュールの /PRES（port 8、10〜15。9 は使わない）
    input  wire        rdy1,      // RDY の PAL の入力の線（fabric.md §06）
    input  wire        rdy2,
    input  wire        ir3,
    input  wire        or4,
    input  wire        ir5,
    input  wire        or10,
    input  wire        xrdy,
    input  wire [5:1]  trig,      // トリガの発生源 1〜5 のレベル
    input  wire        p1rn,      // P1A の P1R（q0 の縁の登録）
    input  wire        p2rn,      // P2A の P2R
    input  wire        p1mn,      // P1A の P1M（port 1 の DONE の印）
    output wire        abqn,      // 打切り（ABQ ＝ ABT ∧ WPH。U68）→ P1A・P2A
    output wire [15:0] id,        // 内部の書込みバス（AUDIO_N のラッチへ）
    output wire        waudn,     // AUDIO_N の書込みの信号（HDEC1）
    output wire [15:0] rstn,      // PORT_RESET（bit n が port n。2〜7、10 のほかは 1）
    // B 基板の最上位でつなぐ口（DR-183）。この模型の試験台は、入力を今までの定数にし、出力はつながない
    output wire        sclk,      // TIM の SCLK・LCLK・WPHN・位相（P1A・P2A・U50、子基板のヘッダへ）
    output wire        lclk,
    output wire        wphn,
    output wire        ph1,
    output wire        ph0,
    output wire        opldn,     // OPA：OP が空く（OP に NX を取り込む）、OP の有効（P1A・P2A）
    output wire        opvd,
    output wire        nxlg,      // NX の LG・ポートの bit 0・向き（P1A・P2A）
    output wire        nxp0,
    output wire        nxw,
    output wire [3:0]  opp,       // OP のポート（bit 0 は Temporal 子基板、全部を拡張のモジュールへ。DR-184）
    output wire        rq0n,      // STB0：port 0・9 の要求、A 側の緩衝器（U45–U47）の /G、port 6・7 と拡張の緩衝器の /G
    output wire        rq9n,
    output wire        abhn,
    output wire        abln,
    output wire        absn,
    output wire        t67n,
    output wire        xsn,
    output wire        opw,       // OP の向き（1 で書込み。U45–U47・U56・U57 の DIR）
    output wire        sid,       // STB1：FIFO の SI・SO（q3 の間 H）、U51–U52 の /OE、Temporal RAM、U58 の /OE
    output wire        si3,
    output wire        si5,
    output wire        so4,
    output wire        oe4n,
    output wire        t6wn,
    output wire        t7rn,
    output wire        oe2n,
    input  wire        syn1,      // HACK の DOC の窓のブリッジの側（E の同期化、/DCS）。試験台は 0・1・1
    input  wire        syn2n,
    input  wire        dcsn,
    output wire        bwn,       // HACK：ブリッジが窓を待っていない（P2A へ）、窓を取った（DOC 子基板へ）
    output wire        bcn,
    output wire        b374oen,   // ブリッジの 74LS374 の /OE ＝ ¬(DCS ∧ R/W)（U62・U71 の余り。DR-183）
    output wire        brgn,      // DOC のブリッジが受けて待っている（DR-079 の時間切れを DTACK に）＝ ¬(DCS ∧ DOC)。U69 の開放コレクタ（DR-184）
    output wire        opword     // OP の W16（A 基板の Staging の調停へ）
);
    // ------------------------------------------------------------------ 時刻（TIM、U68）とクロックの分配（U39）
    wire PH1, PH0, SX, SCLK, MCLK, LCLK, WPHN, AWQN, AWN;
    pal_tim u_tim (.clk(c16), .ce(1'b1), .RESN(resn), .AWN(AWN), .PH1(PH1), .PH0(PH0), .SX(SX),
                   .SCLK(SCLK), .MCLK(MCLK), .LCLK(LCLK), .WPHN(WPHN), .AWQN(AWQN));
    assign sclk = SCLK;
    assign lclk = LCLK;
    assign wphn = WPHN;
    assign ph1 = PH1;
    assign ph0 = PH0;

    // クロック（DR-182）。模型は 16 MHz の縁と許可（ce）で数える：`FCK_*` は c16、`FCE_S` は SCLK が立つ縁、`FCE_L` は
    // MCLK・LCLK が立つ縁。論理合成（回路図）では、TIM の SCLK・LCLK・MCLK を U39（74LS244）の 8 本に分けて部品の
    // クロックのピンへ配り、許可は 1 にする。S1：NX・OP、S2：SEQ・OPA・AFC0–1、S3：IL、L1：CHS・STS、L2：ELS・OPB・
    // REQ、L3：U38・U36・SL、L4：U72 の門（下の PS・PD・U7–U8）、M：RDY。U39 の遅れは、どの取込みにも同じだけ入る [V]。
`ifdef SYNTHESIS
    wire ck_s1, ck_s2, ck_s3, ck_l1, ck_l2, ck_l3, ck_l4, ck_m;
    ttl_74ls244 u39 (.gn({1'b0, 1'b0}), .a({MCLK, LCLK, LCLK, LCLK, LCLK, SCLK, SCLK, SCLK}),
                     .y({ck_m, ck_l4, ck_l3, ck_l2, ck_l1, ck_s3, ck_s2, ck_s1}));
`define FCK_S1 ck_s1
`define FCK_S2 ck_s2
`define FCK_S3 ck_s3
`define FCK_L1 ck_l1
`define FCK_L2 ck_l2
`define FCK_L3 ck_l3
`define FCK_M ck_m
`define FCE_S 1'b1
`define FCE_L 1'b1
`else
    wire sclk_ce = ~WPHN;           // この縁で SCLK が立つ
    wire lclk_ce = ~PH1 & PH0;      // この縁で MCLK・LCLK が立つ
`define FCK_S1 c16
`define FCK_S2 c16
`define FCK_S3 c16
`define FCK_L1 c16
`define FCK_L2 c16
`define FCK_L3 c16
`define FCK_M c16
`define FCE_S sclk_ce
`define FCE_L lclk_ce
`endif

    wire ABTN;
    wire [3:0] u68_y;               // U68（74S32）は末尾のつなぎの門
    assign abqn = u68_y[0];         // ABQN ＝ ABTN ∨ WPHN
    wire awen = u68_y[1];           // /AWE ＝ AWQN ∨ C16（q3 の後半）

    // ------------------------------------------------------------------ CPU の窓（HDEC0–1、HACK、REQ、U1–U6）
    ttl_74ls244 u1 (.gn({1'b0, 1'b0}), .a(cpu_d[7:0]), .y(id[7:0]));
    ttl_74ls244 u2 (.gn({1'b0, 1'b0}), .a(cpu_d[15:8]), .y(id[15:8]));

    wire VLDN, AREQN, CHN, GLN, RAFN, RMODN, RDENN;
    pal_hdec0 u_hdec0 (.FCSN(cpu_fcsn), .UDSN(cpu_udsn), .LDSN(cpu_ldsn), .RW(cpu_rw),
                       .A11(cpu_a[11]), .A10(cpu_a[10]), .A9(cpu_a[9]), .A8(cpu_a[8]), .A7(cpu_a[7]),
                       .A6(cpu_a[6]), .A5(cpu_a[5]), .A4(cpu_a[4]), .A3(cpu_a[3]), .A2(cpu_a[2]), .A1(cpu_a[1]),
                       .VLDN(VLDN), .AREQN(AREQN), .CHN(CHN), .GLN(GLN), .RAFN(RAFN), .RMODN(RMODN),
                       .RDENN(RDENN));
    wire W1XN, WSRCN, WDSTN, WBFN, WPRSTN, RDST0N, RDST1N;
    pal_hdec1 u_hdec1 (.CHN(CHN), .GLN(GLN), .RW(cpu_rw), .A6(cpu_a[6]), .A4(cpu_a[4]), .A3(cpu_a[3]),
                       .A2(cpu_a[2]), .A1(cpu_a[1]), .W1XN(W1XN), .WSRCN(WSRCN), .WDSTN(WDSTN), .WBFN(WBFN),
                       .WPRSTN(WPRSTN), .WAUDN(waudn), .RST0N(RDST0N), .RST1N(RDST1N));

    // HACK の DOC の窓のブリッジの側（SYN1、SYN2、/DCS）は外から（B 基板の SYN1・P2A と A の解読）。この模型の試験台は
    // 門の模型と同じく使わない（0・1・1）。
    wire YN, CAPN, HREQN, DTKN, BWN, BCN, BDTN;
    pal_hack u_hack (.clk(c16), .ce(1'b1), .AREQN(AREQN), .VLDN(VLDN), .SCLK(SCLK), .SYN1(syn1),
                     .SYN2N(syn2n), .DCSN(dcsn), .YN(YN), .CAPN(CAPN), .HREQN(HREQN), .DTKN(DTKN), .BWN(BWN),
                     .BCN(BCN), .BDTN(BDTN));
    assign dtackn = DTKN;
    assign bwn = BWN;
    assign bcn = BCN;

    // U5–U6（74LS138）：チャネルごとに 0x10〜0x1E の書込みの信号（A6 でチャネル）。Y1 FORMAT、Y2 MASK、Y3 XOR、
    // Y4 SHIFT、Y5 TRIGGER、Y6 CTRL、Y7 STATUS。
    wire [7:0] u5_yn, u6_yn;
    ttl_74ls138 u5 (.sel(cpu_a[3:1]), .g1(1'b1), .g2an(W1XN), .g2bn(cpu_a[6]), .yn(u5_yn));
    ttl_74ls138 u6 (.sel(cpu_a[3:1]), .g1(cpu_a[6]), .g2an(W1XN), .g2bn(1'b0), .yn(u6_yn));

    // ------------------------------------------------------------------ 設定のレジスタ（U14–U31）と B ファイル
    wire DBCHN;
    wire DBCH, CH6N;                         // U40：DBCHN と A6 の反転
    wire [3:0] db_src, db_dst, db_fmt4;      // 判断バス（DBCH のチャネルの SRC・DST・FORMAT）
    wire [2:0] db_fmt = db_fmt4[2:0];
    ttl_74ls173 u14 (.clk(WSRCN), .ce(1'b1), .clr(1'b0), .g1n(cpu_a[6]), .g2n(1'b0), .m(DBCH), .n(1'b0),
                     .d(id[3:0]), .q(db_src));
    ttl_74ls173 u15 (.clk(WSRCN), .ce(1'b1), .clr(1'b0), .g1n(CH6N), .g2n(1'b0), .m(DBCHN), .n(1'b0),
                     .d(id[3:0]), .q(db_src));
    ttl_74ls173 u16 (.clk(WDSTN), .ce(1'b1), .clr(1'b0), .g1n(cpu_a[6]), .g2n(1'b0), .m(DBCH), .n(1'b0),
                     .d(id[3:0]), .q(db_dst));
    ttl_74ls173 u17 (.clk(WDSTN), .ce(1'b1), .clr(1'b0), .g1n(CH6N), .g2n(1'b0), .m(DBCHN), .n(1'b0),
                     .d(id[3:0]), .q(db_dst));
    ttl_74ls173 u18 (.clk(u5_yn[1]), .ce(1'b1), .clr(1'b0), .g1n(1'b0), .g2n(1'b0), .m(DBCH), .n(1'b0),
                     .d({1'b0, id[2:0]}), .q(db_fmt4));
    ttl_74ls173 u19 (.clk(u6_yn[1]), .ce(1'b1), .clr(1'b0), .g1n(1'b0), .g2n(1'b0), .m(DBCHN), .n(1'b0),
                     .d({1'b0, id[2:0]}), .q(db_fmt4));

    // 変換の設定（OP の CH のチャネルが出す）：SHIFT（U20–U21）、MASK（U22–U25）、XOR（U26–U29）
    wire [15:0] op;
    wire op_ch = op[1];
    wire OPCHN;                     // U40：OP の CH の反転（ch1 の設定を出す）
    wire [7:0] k_shift8;
    wire [15:0] k_mask, k_xor;
    ttl_74ls374_ce u20 (.clk(u5_yn[4]), .ce(1'b1), .oen(op_ch), .d(id[7:0]), .q(k_shift8));
    ttl_74ls374_ce u21 (.clk(u6_yn[4]), .ce(1'b1), .oen(OPCHN), .d(id[7:0]), .q(k_shift8));
    ttl_74ls374_ce #(.INIT(8'hFF)) u22 (.clk(u5_yn[2]), .ce(1'b1), .oen(op_ch), .d(id[7:0]), .q(k_mask[7:0]));
    ttl_74ls374_ce #(.INIT(8'hFF)) u23 (.clk(u5_yn[2]), .ce(1'b1), .oen(op_ch), .d(id[15:8]), .q(k_mask[15:8]));
    ttl_74ls374_ce #(.INIT(8'hFF)) u24 (.clk(u6_yn[2]), .ce(1'b1), .oen(OPCHN), .d(id[7:0]), .q(k_mask[7:0]));
    ttl_74ls374_ce #(.INIT(8'hFF)) u25 (.clk(u6_yn[2]), .ce(1'b1), .oen(OPCHN), .d(id[15:8]), .q(k_mask[15:8]));
    ttl_74ls374_ce u26 (.clk(u5_yn[3]), .ce(1'b1), .oen(op_ch), .d(id[7:0]), .q(k_xor[7:0]));
    ttl_74ls374_ce u27 (.clk(u5_yn[3]), .ce(1'b1), .oen(op_ch), .d(id[15:8]), .q(k_xor[15:8]));
    ttl_74ls374_ce u28 (.clk(u6_yn[3]), .ce(1'b1), .oen(OPCHN), .d(id[7:0]), .q(k_xor[7:0]));
    ttl_74ls374_ce u29 (.clk(u6_yn[3]), .ce(1'b1), .oen(OPCHN), .d(id[15:8]), .q(k_xor[15:8]));
    wire [4:0] k_shift = k_shift8[4:0];

    // TRIGGER（U30–U31）：bit 2–0 発生源、3 EACH、4 LOOP、5 IRQ_EN
    wire [5:0] trg0, trg1;
    ttl_74ls174 u30 (.clk(u5_yn[5]), .ce(1'b1), .clrn(1'b1), .d(id[5:0]), .q(trg0));
    ttl_74ls174 u31 (.clk(u6_yn[5]), .ce(1'b1), .clrn(1'b1), .d(id[5:0]), .q(trg1));
    wire imm0, imm1;                // 即時のトリガ（発生源 0）：U43

    // B ファイル（BF0–BF3、74LS670）：書込みの番地は A6（チャネル）と A4（DST の STEP）、読出しは AFC1 の BA1・BA0。
    // 出さないときは引上げで 0xFFFF。74LS670 の語は /GW が Low の間に入力に従い、書込みの信号の始まりから新しい
    // 値が読める。実機では、ストローブの縁（S4）から HDEC0・HDEC1 の解読と 74LS670 の書込みの許可 → Q の後、
    // 取込みのスロット c の LCLK の和のラッチに必ず新しい値が入り、q0 の位相の c−1 は決まらない（fabric.md §07、
    // DR-150）。模型の遅れは 0 なので、/GW（WBFN）の立下りだけを 21 ns 遅らせる：試験台の時間（16 MHz の縁が
    // 10 ns、ストローブは縁の 4 ns 後か、1 つ後の縁の 4 ns 後）で、4 通りとも LCLK(c−1) の後、LCLK(c) の前に
    // 新しい値が出る（エミュレータと同じく c−1 は古い値）。立上りは遅らせない（語は同じ値を保つ）。
    wire WBFN_GW;
`ifdef SYNTHESIS
    assign WBFN_GW = WBFN;
`else
    assign #(0, 21) WBFN_GW = WBFN;
`endif
    wire BENN, BA1, BA0, SLOEN, HWOEN, PSCN, PDCN, HRCN;
    wire [15:0] bbus;
`ifndef SYNTHESIS
    pullup pu_b [15:0] (bbus);      // 引上げ（論理合成では外す）
`endif
    ttl_74ls670 bf0 (.wb(cpu_a[6]), .wa(cpu_a[4]), .gwn(WBFN_GW), .d(id[3:0]), .rb(BA1), .ra(BA0),
                     .grn(BENN), .q(bbus[3:0]));
    ttl_74ls670 bf1 (.wb(cpu_a[6]), .wa(cpu_a[4]), .gwn(WBFN_GW), .d(id[7:4]), .rb(BA1), .ra(BA0),
                     .grn(BENN), .q(bbus[7:4]));
    ttl_74ls670 bf2 (.wb(cpu_a[6]), .wa(cpu_a[4]), .gwn(WBFN_GW), .d(id[11:8]), .rb(BA1), .ra(BA0),
                     .grn(BENN), .q(bbus[11:8]));
    ttl_74ls670 bf3 (.wb(cpu_a[6]), .wa(cpu_a[4]), .gwn(WBFN_GW), .d(id[15:12]), .rb(BA1), .ra(BA0),
                     .grn(BENN), .q(bbus[15:12]));

    // PORT_RESET（PRST）と AUDIO_N（WAUD は HDEC1 から外へ）
    wire RST2N, RST3N, RST4N, RST5N, RST6N, RST7N, RST10N;
    pal_prst u_prst (.WPRSTN(WPRSTN), .D2(id[2]), .D3(id[3]), .D4(id[4]), .D5(id[5]), .D6(id[6]), .D7(id[7]),
                     .D10(id[10]), .RESN(resn), .RST2N(RST2N), .RST3N(RST3N), .RST4N(RST4N), .RST5N(RST5N),
                     .RST6N(RST6N), .RST7N(RST7N), .RST10N(RST10N));
    assign rstn = {5'b11111, RST10N, 2'b11, RST7N, RST6N, RST5N, RST4N, RST3N, RST2N, 2'b11};

    // ------------------------------------------------------------------ 順序と状態
    wire AC2N, AC1N, AC0N, GRN, GWN, KEEPN, STVN, STLN;
    wire CRUNN, CRAN, CRLDN, CARMN, CK1N, CK0N, ORLDN, ORUNN;
    wire ACHN, AOP2N, AOP1N, AOP0N, ACCRN, ACCWN;
    wire INFN, Q1N, Q0N, EPCN, ELASTN, TLN, TCHN, TLASTN;
    wire P2N0, P1N0, P0N0, OKN0, DONEN0, ERRN0, NBSYXN0, NRUN0N0;
    wire P2N1, P1N1, P0N1, OKN1, DONEN1, ERRN1, NBSYXN1, NRUN0N1;
    wire SYN2N0, RISEN0, ARMN0, PENDN0, MISSN0, STALN0, ARMXN0, WAITN0;
    wire SYN2N1, RISEN1, ARMN1, PENDN1, MISSN1, STALN1, ARMXN1, WAITN1;
    wire STRQ0, STPQ0, WDQ0, WEQ0, WMQ0, STRQ1, STPQ1, WDQ1, WEQ1, WMQ1;
    wire ERN0, ERN1, KILN0, KILN1, KEN, KTN, BLKN0, BLKN1;
    wire RLDN0, RLDN1, CNTN0, CNTN1, STEN0, STEN1, SVN0, SVN1;
    wire SRDY, DRDY, READY;
    wire GOKS, ADDRS, SOKD, ADDRD;
    wire OPLDN, OPVD, CD, SDN, LAN;
    wire DNR, DNW, ERRKN, ODN, TOR, DNRQN;
    wire CY;

    // つなぎ：BUSY（段階が 000 でない）。U9–U10 へ BUSYN（U41）、REQ へ BUSY（U63）
    wire busyn0, busyn1, BUSY0, BUSY1;

    // 判断バスの次のポート（U32、74S157）：要素が動いているか再設定の 2 段目なら書込み先（USEL ＝ ¬INF ∨ (CRLD ∧ CK0)。
    // U68・U70）。U32 は DR-182 で 74LS157 から（下の NX と START の検査の時間）
    wire usel;
    wire [3:0] nxport;
    ttl_74s157 u32 (.s(usel), .gn(1'b0), .a(db_src), .b(db_dst), .y(nxport));

    // ATR（63S281A）：bit 0 SONLY、1 ADDR、2 FLAG、3 OKD、4 OKN、5 W16、6 F4（使わない）、7 TWO
    wire [7:0] atr;
    prom_atr u_atr (.A({db_fmt, usel, nxport}), .E1N(1'b0), .E2N(1'b0), .Q(atr));

    // U33（74LS151）：port 8〜15 の /PRES（port 9 は常にある。port 0〜7 は /G で「ある」。/G は U40 の反転）
    wire u33_y, u33_w, NX3N;
    ttl_74ls151 u33 (.d({presn[15:10], 1'b0, presn[8]}), .sel(nxport[2:0]), .gn(NX3N), .y(u33_y), .w(u33_w));
    // START の検査（OKS ＝ (DOC ? OKD : OKN) ∧ W。U71・U70。DOCN は DOC 子基板の /PRES そのもの、DOC は U40 の反転。DR-184）
    wire oks;
    wire DOCN = docpresn;

    // つなぎ：LG（延びたアクセス：port 1、DOC 子基板の port 2。U44・U68・U70・U42）、HOLD（S のスロットの port 0 の
    // 候補。U42・U41）、NX の有効（U70）
    wire lg, hold, nxv;

    // NX（74LS374×2、SCLK）：bit 0 有効、1 CH、5–2 ポート、6 向き（1 で書込み）、9–7 FORMAT、10 W16、11 LG、
    // 12 FLAG、13 TWO、14 STVN、15 STLN
    wire [15:0] nx;
    wire [15:0] nx_d = {STLN, STVN, atr[7], atr[2], lg, atr[5], db_fmt, usel, nxport, DBCH, nxv};
    ttl_74ls374_ce nx0 (.clk(`FCK_S1), .ce(`FCE_S), .oen(1'b0), .d(nx_d[7:0]), .q(nx[7:0]));
    ttl_74ls374_ce #(.INIT(8'hC0)) nx1 (.clk(`FCK_S1), .ce(`FCE_S), .oen(1'b0), .d(nx_d[15:8]), .q(nx[15:8]));

    // OP（74LS377×2、SCLK、/G ＝ OPLDN）：NX と同じ並び（有効は OPA の OPVD）
    ttl_74ls377_ce op0 (.clk(`FCK_S1), .ce(`FCE_S), .gn(OPLDN), .d({nx[7:1], OPVD}), .q(op[7:0]));
    ttl_74ls377_ce op1 (.clk(`FCK_S1), .ce(`FCE_S), .gn(OPLDN), .d({2'b00, nx[13:8]}), .q(op[15:8]));
    wire op_v = op[0];
    wire [3:0] op_port = op[5:2];
    wire op_w = op[6];
    assign opldn = OPLDN;
    assign opvd = OPVD;
    assign nxlg = nx[11];
    assign nxp0 = nx[2];
    assign nxw = nx[6];
    assign opp = op_port;
    assign opw = op_w;
    wire [2:0] op_fmt = op[9:7];
    wire op_w16 = op[10];
    assign opword = op_w16;
    wire op_lg = op[11];
    wire op_flag = op[12];
    wire op_two = op[13];

    pal_cst u_cst (.P2N0(P2N0), .P1N0(P1N0), .P0N0(P0N0), .P2N1(P2N1), .P1N1(P1N1), .P0N1(P0N1),
                   .STRQ0(STRQ0), .STRQ1(STRQ1), .STPQ0(STPQ0), .STPQ1(STPQ1), .DBCHN(DBCHN),
                   .ARMXN0(ARMXN0), .ARMXN1(ARMXN1), .CRUNN(CRUNN), .CRAN(CRAN), .CRLDN(CRLDN), .CARMN(CARMN),
                   .CK1N(CK1N), .CK0N(CK0N), .ORLDN(ORLDN), .ORUNN(ORUNN));
    pal_dpa u_dpa (.S0(db_src[0]), .S1(db_src[1]), .S2(db_src[2]), .S3(db_src[3]), .D0(db_dst[0]), .D1(db_dst[1]),
                   .D2(db_dst[2]), .D3(db_dst[3]), .X(SX), .OPV(op_v), .GOKS(GOKS), .OPFL(op_flag), .OPVD(OPVD),
                   .NXFL(nx[12]), .ADDRS(ADDRS), .SOKD(SOKD), .ADDRD(ADDRD));
    pal_rdy u_rdy (.clk(`FCK_M), .ce(`FCE_L), .S0(db_src[0]), .S1(db_src[1]), .S2(db_src[2]), .S3(db_src[3]),
                   .D0(db_dst[0]), .D1(db_dst[1]), .D2(db_dst[2]), .D3(db_dst[3]), .RDY1(rdy1), .RDY2(rdy2),
                   .OR4(or4), .OR10(or10), .IR3(ir3), .SRDY(SRDY), .DRDY(DRDY), .IR5(ir5), .READY(READY),
                   .XRDY(xrdy));
    pal_elg u_elg (.INFN(INFN), .Q1N(Q1N), .EPCN(EPCN), .CRUNN(CRUNN), .CRAN(CRAN), .CRLDN(CRLDN), .CARMN(CARMN),
                   .READY(READY), .GOKS(GOKS), .ADDRS(ADDRS), .SOKD(SOKD), .CD(CD), .HREQN(HREQN), .GRN(GRN),
                   .AC2N(AC2N), .AC1N(AC1N), .AC0N(AC0N), .GWN(GWN), .KEEPN(KEEPN), .STVN(STVN), .STLN(STLN),
                   .ADDRD(ADDRD));
    pal_seq u_seq (.clk(`FCK_S2), .ce(`FCE_S), .AC2N(AC2N), .AC1N(AC1N), .AC0N(AC0N), .GRN(GRN), .GWN(GWN),
                   .KEEPN(KEEPN), .CK1N(CK1N), .CK0N(CK0N), .CRLDN(CRLDN), .ORLDN(ORLDN), .ORUNN(ORUNN),
                   .DBCHN(DBCHN), .ACHN(ACHN), .AOP2N(AOP2N), .AOP1N(AOP1N), .AOP0N(AOP0N), .ACCRN(ACCRN),
                   .ACCWN(ACCWN), .HOLD(hold));
    pal_opa u_opa (.clk(`FCK_S2), .ce(`FCE_S), .NXV(nx[0]), .NXCH(nx[1]), .NXTW(nx[13]), .NXLG(nx[11]), .OPV(op_v),
                   .OPCH(op_ch), .OPTW(op_two), .OPLG(op_lg), .ODN(ODN), .STPQ0(STPQ0), .STPQ1(STPQ1),
                   .OPLDN(OPLDN), .OPVD(OPVD), .SDN(SDN), .LAN(LAN), .CD(CD), .ABTN(ABTN), .TOR(TOR));

    // U38（74LS163、LCLK、/CLR ＝ LA。LA は U40 の反転）：延びたアクセスの間の LCLK を数え、16 スロット目に TOUT（RCO）
    wire [3:0] u38_q;
    wire TOUT, LA;
    ttl_74ls163_ce u38 (.clk(`FCK_L3), .ce(`FCE_L), .clrn(LA), .loadn(1'b1), .enp(1'b1), .ent(1'b1), .d(4'h0),
                     .q(u38_q), .rco(TOUT));
    pal_opb u_opb (
                   .clk(`FCK_L2), .ce(`FCE_L), .SDN(SDN), .LAN(LAN), .OPW(op_w), .P1RN(p1rn), .P2RN(p2rn),
                   .P1MN(p1mn), .TOUT(TOUT), .INFN(INFN), .Q1N(Q1N), .EPCN(EPCN), .ELASTN(ELASTN), .TLN(TLN),
                   .DNR(DNR), .ODN(ODN), .TOR(TOR), .DNRQN(DNRQN), .DNW(DNW), .ERRKN(ERRKN), .TLASTN(TLASTN));

    pal_els u_els (.clk(`FCK_L2), .ce(`FCE_L), .ACCRN(ACCRN), .ACCWN(ACCWN), .AOP2N(AOP2N), .AOP1N(AOP1N), .CY(CY),
                   .DNR(DNR), .DNW(DNW), .ACHN(ACHN), .KEN(KEN), .KTN(KTN), .INFN(INFN), .Q1N(Q1N), .Q0N(Q0N),
                   .EPCN(EPCN), .ELASTN(ELASTN), .TLN(TLN), .TCHN(TCHN), .TLASTN(TLASTN));
    pal_evt u_evt (.STPQ0(STPQ0), .STPQ1(STPQ1), .ERRKN(ERRKN), .OPCH(op_ch), .TLN(TLN), .TCHN(TCHN),
                   .TLASTN(TLASTN), .DNW(DNW), .INFN(INFN), .Q1N(Q1N), .Q0N(Q0N), .AOP2N(AOP2N), .CY(CY),
                   .ERN0(ERN0), .KILN0(KILN0), .KILN1(KILN1), .KEN(KEN), .KTN(KTN), .BLKN0(BLKN0),
                   .BLKN1(BLKN1), .ERN1(ERN1), .ACHN(ACHN));
    pal_adc u_adc (.AOP2N(AOP2N), .AOP1N(AOP1N), .AOP0N(AOP0N), .ACHN(ACHN), .ACCRN(ACCRN), .STVN(nx[14]),
                   .EACH0(trg0[3]), .EACH1(trg1[3]), .IMM0(imm0), .IMM1(imm1), .RLDN0(RLDN0), .RLDN1(RLDN1),
                   .CNTN0(CNTN0), .CNTN1(CNTN1), .STEN0(STEN0), .STEN1(STEN1), .SVN0(SVN0), .SVN1(SVN1));

    pal_chs u_chs0 (.clk(`FCK_L1), .ce(`FCE_L), .RLDN(RLDN0), .CNTN(CNTN0), .CY(CY), .OKS(oks), .BLKN(BLKN0),
                    .KILN(KILN0), .ERN(ERN0), .STRQ(STRQ0), .LOOP(trg0[4]), .WDQ(WDQ0), .WEQ(WEQ0),
                    .NBSYXN(NBSYXN0), .P2N(P2N0), .P1N(P1N0), .P0N(P0N0), .OKN(OKN0), .DONEN(DONEN0), .ERRN(ERRN0),
                    .NRUN0N(NRUN0N0));
    pal_chs u_chs1 (.clk(`FCK_L1), .ce(`FCE_L), .RLDN(RLDN1), .CNTN(CNTN1), .CY(CY), .OKS(oks), .BLKN(BLKN1),
                    .KILN(KILN1), .ERN(ERN1), .STRQ(STRQ1), .LOOP(trg1[4]), .WDQ(WDQ1), .WEQ(WEQ1),
                    .NBSYXN(NBSYXN1), .P2N(P2N1), .P1N(P1N1), .P0N(P0N1), .OKN(OKN1), .DONEN(DONEN1), .ERRN(ERRN1),
                    .NRUN0N(NRUN0N1));

    // トリガ：発生源の選択（U34–U35、74LS151。入力 0、6、7 は Low）と同期化の 1 段目（U36、74LS74、LCLK）
    wire u34_y, u35_y, u34_w, u35_w;
    wire [1:0] s1q, s1qn;
    ttl_74ls151 u34 (.d({2'b00, trig, 1'b0}), .sel(trg0[2:0]), .gn(1'b0), .y(u34_y), .w(u34_w));
    ttl_74ls151 u35 (.d({2'b00, trig, 1'b0}), .sel(trg1[2:0]), .gn(1'b0), .y(u35_y), .w(u35_w));
    ttl_74ls74 u36 (.clk(`FCK_L3), .ce(`FCE_L), .prn(2'b11), .clrn(2'b11), .d({u35_y, u34_y}), .q(s1q), .qn(s1qn));

    pal_sts u_sts0 (.clk(`FCK_L1), .ce(`FCE_L), .S1Q(s1q[0]), .NBSYXN(NBSYXN0), .NRUN0N(NRUN0N0), .STRQ(STRQ0),
                    .STEN(STEN0), .WMQ(WMQ0), .IMM(imm0), .SVN(SVN0), .STLN(nx[15]), .P1N(P1N0), .P0N(P0N0),
                    .ARMXN(ARMXN0), .SYN2N(SYN2N0), .RISEN(RISEN0), .ARMN(ARMN0), .PENDN(PENDN0),
                    .MISSN(MISSN0), .STALN(STALN0), .WAITN(WAITN0), .BLKN(BLKN0));
    pal_sts u_sts1 (.clk(`FCK_L1), .ce(`FCE_L), .S1Q(s1q[1]), .NBSYXN(NBSYXN1), .NRUN0N(NRUN0N1), .STRQ(STRQ1),
                    .STEN(STEN1), .WMQ(WMQ1), .IMM(imm1), .SVN(SVN1), .STLN(nx[15]), .P1N(P1N1), .P0N(P0N1),
                    .ARMXN(ARMXN1), .SYN2N(SYN2N1), .RISEN(RISEN1), .ARMN(ARMN1), .PENDN(PENDN1),
                    .MISSN(MISSN1), .STALN(STALN1), .WAITN(WAITN1), .BLKN(BLKN1));

    // REQ0–1（PAL16R6A-2、LCLK）
    pal_req u_req0 (
                    .clk(`FCK_L2), .ce(`FCE_L), .CAPN(CAPN), .CTRLN(u5_yn[6]), .STATN(u5_yn[7]), .D0(id[0]), .D1(id[1]),
                    .D3(id[3]), .D4(id[4]), .BUSY(BUSY0), .STRQ(STRQ0), .STPQ(STPQ0), .WDQ(WDQ0), .WEQ(WEQ0),
                    .WMQ(WMQ0));
    pal_req u_req1 (
                    .clk(`FCK_L2), .ce(`FCE_L), .CAPN(CAPN), .CTRLN(u6_yn[6]), .STATN(u6_yn[7]), .D0(id[0]), .D1(id[1]),
                    .D3(id[3]), .D4(id[4]), .BUSY(BUSY1), .STRQ(STRQ1), .STPQ(STPQ1), .WDQ(WDQ1), .WEQ(WEQ1),
                    .WMQ(WMQ1));

    // ------------------------------------------------------------------ 番地と COUNT（fabric.md §05）
    wire AA3N, AA2N, AA1N, AR0N, AW0N, CIN;
    pal_afc0 u_afc0 (.clk(`FCK_S2), .ce(`FCE_S), .AC2N(AC2N), .AC1N(AC1N), .AC0N(AC0N), .CK1N(CK1N), .CK0N(CK0N),
                     .DBCHN(DBCHN), .HCH(cpu_a[6]), .HA3(cpu_a[3]), .HA2(cpu_a[2]), .HRW(cpu_rw), .AA3N(AA3N),
                     .AA2N(AA2N), .AA1N(AA1N), .AR0N(AR0N), .AW0N(AW0N), .AWN(AWN), .CIN(CIN));
    pal_afc1 u_afc1 (.clk(`FCK_S2), .ce(`FCE_S), .AC2N(AC2N), .AC1N(AC1N), .AC0N(AC0N), .DBCHN(DBCHN), .HRW(cpu_rw),
                     .BENN(BENN), .BA1(BA1), .BA0(BA0), .SLOEN(SLOEN), .HWOEN(HWOEN), .PSCN(PSCN), .PDCN(PDCN),
                     .HRCN(HRCN));

    // U64（74S10、DR-182）：語の bit 0。q3（PH1 ∧ PH0）は書き（AW0N）、q0〜q2 は読み（AR0N）。NAND の 2 段の選択
    // （1 個目 ¬(AR0N ∧ WPHN)、2 個目 ¬(AW0N ∧ PH1 ∧ PH0)、3 個目がその NAND。使わない入力は同じ線を重ねる）。DR-091 の
    // 74S157（PH1 で q2〜q3 を書き）は、q2 の縁で A バスが変わり、同じ縁の LCLK の取込み（SL、PS・PD、U7–U8）の保持が
    // 最小の遅れ頼みだった。
    wire [2:0] u64_y;
    ttl_74s10 u64 (.a({u64_y[0], AW0N, AR0N}), .b({u64_y[1], PH1, WPHN}), .c({u64_y[1], PH0, AR0N}), .y(u64_y));
    wire [3:0] aan = {AA3N, AA2N, AA1N, u64_y[2]};   // 74S189 の番地（負の論理のまま）

    // A ファイル（AF0–AF3、74S189）。反転して出すので、反転した値を書く（SL と U12–U13）。中身は門の模型と同じく 0。
    wire [15:0] abus;     // A バス（値そのもの）
    wire [15:0] adin;     // A ファイルへのデータ（反転）
    ttl_74s189 #(.INIT(4'hF)) af0 (.a(aan), .d(adin[3:0]), .csn(1'b0), .wen(awen), .qn(abus[3:0]));
    ttl_74s189 #(.INIT(4'hF)) af1 (.a(aan), .d(adin[7:4]), .csn(1'b0), .wen(awen), .qn(abus[7:4]));
    ttl_74s189 #(.INIT(4'hF)) af2 (.a(aan), .d(adin[11:8]), .csn(1'b0), .wen(awen), .qn(abus[11:8]));
    ttl_74s189 #(.INIT(4'hF)) af3 (.a(aan), .d(adin[15:12]), .csn(1'b0), .wen(awen), .qn(abus[15:12]));

    // 加算器（AD0–AD3、74S283）と和のラッチ（SL0–SL1、74ALS534、LCLK）
    wire [15:0] sum;
    wire c4, c8, c12, c16_out;
    ttl_74s283 ad0 (.a(abus[3:0]), .b(bbus[3:0]), .c0(CIN), .s(sum[3:0]), .c4(c4));
    ttl_74s283 ad1 (.a(abus[7:4]), .b(bbus[7:4]), .c0(c4), .s(sum[7:4]), .c4(c8));
    ttl_74s283 ad2 (.a(abus[11:8]), .b(bbus[11:8]), .c0(c8), .s(sum[11:8]), .c4(c12));
    ttl_74s283 ad3 (.a(abus[15:12]), .b(bbus[15:12]), .c0(c12), .s(sum[15:12]), .c4(c16_out));
    ttl_74als534 sl0 (.clk(`FCK_L3), .ce(`FCE_L), .ocn(SLOEN), .d(sum[7:0]), .qn(adin[7:0]));
    ttl_74als534 sl1 (.clk(`FCK_L3), .ce(`FCE_L), .ocn(SLOEN), .d(sum[15:8]), .qn(adin[15:8]));
    // U12–U13（74LS240）：CPU の書込み → A ファイル
    ttl_74ls240 u12 (.gn({HWOEN, HWOEN}), .a(id[7:0]), .y(adin[7:0]));
    ttl_74ls240 u13 (.gn({HWOEN, HWOEN}), .a(id[15:8]), .y(adin[15:8]));

    // 桁上げ（CY ＝ A ≠ 0）：U65–U66（74S02）と U67（74S30）
    wire [3:0] u65_y, u66_y;
    ttl_74s02 u65 (.a({abus[6], abus[4], abus[2], abus[0]}), .b({abus[7], abus[5], abus[3], abus[1]}), .y(u65_y));
    ttl_74s02 u66 (.a({abus[14], abus[12], abus[10], abus[8]}), .b({abus[15], abus[13], abus[11], abus[9]}),
                   .y(u66_y));
    ttl_74s30 u67 (.a({u66_y, u65_y}), .y(CY));

    // ゲートしたクロック（DR-182）：PS・PD・U7–U8 は LCLK ∧ PSC・PDC・HRC（U72、74S08）の縁で取り込む。PSC・PDC・HRC は
    // AFC1 の出力（負の論理）を U62 で反転したもの。AFC1 は SCLK（q0 の縁）で変わり、LCLK は q2 の間だけ High なので、
    // 門の出力には LCLK の縁だけが出る。門の遅れ（74S08 の 7.5 ns）は、U39 の後のほかの LCLK の取込みより遅い側に入る。
    wire PSC, PDC, HRC, OPWN;
`ifdef SYNTHESIS
    wire [3:0] u72_y;
    ttl_74s08 u72 (.a({1'b0, ck_l4, ck_l4, ck_l4}), .b({1'b0, HRC, PDC, PSC}), .y(u72_y));
`define FCK_PS u72_y[0]
`define FCK_PD u72_y[1]
`define FCK_HR u72_y[2]
`define FCE_PS 1'b1
`define FCE_PD 1'b1
`define FCE_HR 1'b1
`else
`define FCK_PS c16
`define FCK_PD c16
`define FCK_HR c16
`define FCE_PS (lclk_ce & PSC)
`define FCE_PD (lclk_ce & PDC)
`define FCE_HR (lclk_ce & HRC)
`endif

    // PS0–PS1・PD0–PD1（74LS374）→ PA（R のアクセスは PS、W は PD。PD の /OE は U62 の反転）
    ttl_74ls374_ce ps0 (.clk(`FCK_PS), .ce(`FCE_PS), .oen(op_w), .d(abus[7:0]), .q(pa[7:0]));
    ttl_74ls374_ce ps1 (.clk(`FCK_PS), .ce(`FCE_PS), .oen(op_w), .d(abus[15:8]), .q(pa[15:8]));
    ttl_74ls374_ce pd0 (.clk(`FCK_PD), .ce(`FCE_PD), .oen(OPWN), .d(abus[7:0]), .q(pa[7:0]));
    ttl_74ls374_ce pd1 (.clk(`FCK_PD), .ce(`FCE_PD), .oen(OPWN), .d(abus[15:8]), .q(pa[15:8]));

    // ------------------------------------------------------------------ 読出しの経路（RD は反転で、引上げ）
    wire [15:0] rd;
`ifndef SYNTHESIS
    pullup pu_rd [15:0] (rd);
`endif
    // U7–U8 は 74ALS534（DR-201。74LS534 は 1985年の資料にない）
    ttl_74als534 u7 (.clk(`FCK_HR), .ce(`FCE_HR), .ocn(RAFN), .d(abus[7:0]), .qn(rd[7:0]));
    ttl_74als534 u8 (.clk(`FCK_HR), .ce(`FCE_HR), .ocn(RAFN), .d(abus[15:8]), .qn(rd[15:8]));
    // STATUS：bit 0 BUSY、1 DONE、2 STALL、3 ERROR、4 MISS、5 WAIT。PAL のピンは負の論理なので、RD（反転のバス）へは
    // 反転しない緩衝器で出す（fabric.md §09 は 74LS240 と書く。下の注）。
    wire [5:0] status0n = {WAITN0, MISSN0, ERRN0, STALN0, DONEN0, busyn0};
    wire [5:0] status1n = {WAITN1, MISSN1, ERRN1, STALN1, DONEN1, busyn1};
    ttl_74ls244 u9 (.gn({RDST0N, RDST0N}), .a({2'b11, status0n}), .y(rd[7:0]));
    ttl_74ls244 u10 (.gn({RDST1N, RDST1N}), .a({2'b11, status1n}), .y(rd[7:0]));
    // MODULES（U11、74LS244）：bit 2 DOC 子基板（DOCN ＝ /PRES）、8・10〜15 のモジュール（/PRES）
    ttl_74ls244 u11 (.gn({RMODN, RMODN}), .a({presn[15:10], presn[8], DOCN}), .y({rd[15:10], rd[8], rd[2]}));
    // U3–U4（74LS240）：RD → CPU
    ttl_74ls240 u3 (.gn({RDENN, RDENN}), .a(rd[7:0]), .y(cpu_q[7:0]));
    ttl_74ls240 u4 (.gn({RDENN, RDENN}), .a(rd[15:8]), .y(cpu_q[15:8]));

    // ------------------------------------------------------------------ 変換部（fabric.md §04）と STB
    wire [15:0] il;
    ttl_74ls377_ce il0 (.clk(`FCK_S3), .ce(`FCE_S), .gn(DNRQN), .d(fd[7:0]), .q(il[7:0]));
    ttl_74ls377_ce il1 (.clk(`FCK_S3), .ce(`FCE_S), .gn(DNRQN), .d(fd[15:8]), .q(il[15:8]));
    wire f4, T3;                                      // F4 ＝ FORMAT が 4（U43・U41）、T3 ＝ S3 ⊕ F4（U44）
    wire [3:0] t = {T3, k_shift[2:0]};
    wire [15:0] fr, rr, msk;
    pal_rot0 u_rot0 (.D0(il[0]), .D1(il[1]), .D2(il[2]), .D3(il[3]), .D4(il[4]), .D5(il[5]), .D6(il[6]),
                     .D7(il[7]), .D13(il[13]), .D14(il[14]), .D15(il[15]), .T0(t[0]), .T1(t[1]), .F0(fr[0]),
                     .F1(fr[1]), .F2(fr[2]), .F3(fr[3]), .F4(fr[4]), .F5(fr[5]), .F6(fr[6]), .F7(fr[7]));
    pal_rot1 u_rot1 (.D5(il[5]), .D6(il[6]), .D7(il[7]), .D8(il[8]), .D9(il[9]), .D10(il[10]), .D11(il[11]),
                     .D12(il[12]), .D13(il[13]), .D14(il[14]), .D15(il[15]), .T0(t[0]), .T1(t[1]), .F8(fr[8]),
                     .F9(fr[9]), .F10(fr[10]), .F11(fr[11]), .F12(fr[12]), .F13(fr[13]), .F14(fr[14]), .F15(fr[15]));
    pal_rot2 u_rot2 (.F0(fr[0]), .F1(fr[1]), .F4(fr[4]), .F5(fr[5]), .F8(fr[8]), .F9(fr[9]), .F12(fr[12]),
                     .F13(fr[13]), .T2(t[2]), .T3(t[3]), .R0(rr[0]), .R1(rr[1]), .R4(rr[4]), .R5(rr[5]), .R8(rr[8]),
                     .R9(rr[9]), .R12(rr[12]), .R13(rr[13]));
    pal_rot3 u_rot3 (.F2(fr[2]), .F3(fr[3]), .F6(fr[6]), .F7(fr[7]), .F10(fr[10]), .F11(fr[11]), .F14(fr[14]),
                     .F15(fr[15]), .T2(t[2]), .T3(t[3]), .R2(rr[2]), .R3(rr[3]), .R6(rr[6]), .R7(rr[7]),
                     .R10(rr[10]), .R11(rr[11]), .R14(rr[14]), .R15(rr[15]));
    prom_msk0 u_msk0 (.A({op_fmt, k_shift}), .E1N(1'b0), .E2N(1'b0), .Q(msk[7:0]));
    prom_msk1 u_msk1 (.A({op_fmt, k_shift}), .E1N(1'b0), .E2N(1'b0), .Q(msk[15:8]));

    // STB0・STB1（ポートごとのアクセスの信号）。WEN が ANX の出力の許可
    wire RQ0N, RQ9N, ABHN, ABLN, ABSN, T67N, XSN, WEN;
    pal_stb0 u_stb0 (.OPV(op_v), .OPW(op_w), .OPP0(op_port[0]), .OPP1(op_port[1]), .OPP2(op_port[2]),
                     .OPP3(op_port[3]), .OPWORD(op_w16), .PA0(pa[0]), .RQ0N(RQ0N), .RQ9N(RQ9N), .ABHN(ABHN),
                     .ABLN(ABLN), .ABSN(ABSN), .T67N(T67N), .XSN(XSN), .WEN(WEN));
    wire SID, SI3, SI5, SO4, OE4N, T6WN, T7RN, OE2N;   // 67401 の SI・SO は q3 の間 H（DR-175）。OE2N は DR-183
    pal_stb1 u_stb1 (.OPV(op_v), .OPP0(op_port[0]), .OPP1(op_port[1]), .OPP2(op_port[2]), .OPP3(op_port[3]),
                     .DOC(doc), .PH1(PH1), .WPHN(WPHN), .OPW(op_w), .SID(SID), .SI3(SI3), .SI5(SI5), .SO4(SO4),
                     .OE4N(OE4N), .T6WN(T6WN), .T7RN(T7RN), .OE2N(OE2N));
    assign {rq0n, rq9n, abhn, abln, absn, t67n, xsn} = {RQ0N, RQ9N, ABHN, ABLN, ABSN, T67N, XSN};
    assign {sid, si3, si5, so4, oe4n, t6wn, t7rn, oe2n} = {SID, SI3, SI5, SO4, OE4N, T6WN, T7RN, OE2N};

    pal_anx0 u_anx0 (.R0(rr[0]), .R1(rr[1]), .R2(rr[2]), .R3(rr[3]), .M0(msk[0]), .M1(msk[1]), .M2(msk[2]),
                     .M3(msk[3]), .K0(k_mask[0]), .K1(k_mask[1]), .K2(k_mask[2]), .K3(k_mask[3]), .X0(k_xor[0]),
                     .X1(k_xor[1]), .X2(k_xor[2]), .X3(k_xor[3]), .WEN(WEN), .Q0(fd[0]), .Q1(fd[1]), .Q2(fd[2]),
                     .Q3(fd[3]));
    pal_anx1 u_anx1 (.R4(rr[4]), .R5(rr[5]), .R6(rr[6]), .R7(rr[7]), .M4(msk[4]), .M5(msk[5]), .M6(msk[6]),
                     .M7(msk[7]), .K4(k_mask[4]), .K5(k_mask[5]), .K6(k_mask[6]), .K7(k_mask[7]), .X4(k_xor[4]),
                     .X5(k_xor[5]), .X6(k_xor[6]), .X7(k_xor[7]), .WEN(WEN), .Q4(fd[4]), .Q5(fd[5]), .Q6(fd[6]),
                     .Q7(fd[7]));
    pal_anx2 u_anx2 (.R8(rr[8]), .R9(rr[9]), .R10(rr[10]), .R11(rr[11]), .M8(msk[8]), .M9(msk[9]), .M10(msk[10]),
                     .M11(msk[11]), .K8(k_mask[8]), .K9(k_mask[9]), .K10(k_mask[10]), .K11(k_mask[11]),
                     .X8(k_xor[8]), .X9(k_xor[9]), .X10(k_xor[10]), .X11(k_xor[11]), .WEN(WEN), .Q8(fd[8]),
                     .Q9(fd[9]), .Q10(fd[10]), .Q11(fd[11]));
    pal_anx3 u_anx3 (.R12(rr[12]), .R13(rr[13]), .R14(rr[14]), .R15(rr[15]), .M12(msk[12]), .M13(msk[13]),
                     .M14(msk[14]), .M15(msk[15]), .K12(k_mask[12]), .K13(k_mask[13]), .K14(k_mask[14]),
                     .K15(k_mask[15]), .X12(k_xor[12]), .X13(k_xor[13]), .X14(k_xor[14]), .X15(k_xor[15]),
                     .WEN(WEN), .Q12(fd[12]), .Q13(fd[13]), .Q14(fd[14]), .Q15(fd[15]));

    // ------------------------------------------------------------------ つなぎの門（DR-182）
    // 速さの要る経路（START の検査、NX の取込み、頭の判断）は 74S、ほかは 74LS。使わない門の入力は Low。
    wire usel_or = u68_y[2];        // CRLDN ∨ CK0N
    wire lg_or = u68_y[3];          // NXP0 ∨ DOC
    wire lg_x, lg_n, oks_a, oks_b, h0, h1, f4a, irqs0, irqs1;
    wire [1:0] u44_nc;
    wire DCS, DTK;
    // U68（74S32）：ABQN、/AWE、USEL の OR、LG の OR
    ttl_74s32 u68 (.a({nxport[0], CRLDN, AWQN, ABTN}), .b({doc, CK0N, c16, WPHN}), .y(u68_y));
    // U40（74LS04）：DBCH、A6 の反転（ch1 の SRC・DST の取込み）、OP の CH の反転、LA、NXP3 の反転（U33 の /G）、
    // DOC（DOC 子基板の /PRES の反転。DR-184 で DOC から DOCN を作るのをやめた）
    ttl_74s04 u40 (.a({docpresn, nxport[3], LAN, op_ch, cpu_a[6], DBCHN}), .y({doc, NX3N, LA, OPCHN, CH6N, DBCH}));
    // U62（74LS04）：OP の向きの反転（PD の /OE）、PSC・PDC・HRC（U72 の門）、DOC の窓の DCS（U71 へ。DR-183）、
    // HACK の DTK（U69 で開放コレクタにして IODTKN の線へ。DR-184）
    ttl_74s04 u62 (.a({DTKN, dcsn, HRCN, PDCN, PSCN, op_w}), .y({DTK, DCS, HRC, PDC, PSC, OPWN}));
    // U41（74LS08）：BUSYN ＝ P2N ∧ P1N（U9–U10 へ）、HOLD、F4
    ttl_74s08 u41 (.a({op_fmt[2], h0, P2N1, P2N0}), .b({f4a, h1, P1N1, P1N0}), .y({f4, hold, busyn1, busyn0}));
    // U42（74LS27）：LG ＝ ¬(NXP3 ∨ NXP2 ∨ ¬((NXP1 ⊕ NXP0) ∧ (NXP0 ∨ DOC)))、HOLD の 2 個の NOR
    // （HOLD ＝ ¬SX ∧ ¬CRUNN ∧ SRC ＝ 0）
    ttl_74ls27 u42 (.a({db_src[1], SX, nxport[3]}), .b({db_src[2], CRUNN, nxport[2]}), .c({db_src[3], db_src[0], lg_n}),
                    .y({h1, h0, lg}));
    // U43（74LS27）：IMM0・IMM1（発生源 0）、F4 の NOR（FORMAT の bit 1・0）
    ttl_74ls27 u43 (.a({op_fmt[1], trg1[0], trg0[0]}), .b({op_fmt[0], trg1[1], trg0[1]}), .c({1'b0, trg1[2], trg0[2]}),
                    .y({f4a, imm1, imm0}));
    // U63（74LS00）：BUSY（REQ へ）、DONE ∨ ERROR
    ttl_74s00 u63 (.a({DONEN1, DONEN0, P2N1, P2N0}), .b({ERRN1, ERRN0, P1N1, P1N0}), .y({irqs1, irqs0, BUSY1, BUSY0}));
    // U69（74LS03）：IRQ ＝ IRQ_EN ∧ (DONE ∨ ERROR) を開放コレクタで（引上げはレベル 3 の線の側）
    // 3 つ目は DOC のブリッジの BRGN ＝ ¬(DCS ∧ DOC)（A 基板の BCT が時間切れを DTACK にする。DR-079）、4 つ目は
    // HACK の DTACK を IODTKN の線へ（HACK の出力はいつも出ているので、ほかの窓の開放コレクタと並べるため。DR-184）
    ttl_74s03 u69 (.a({DTK, DCS, trg1[5], trg0[5]}), .b({DTK, doc, irqs1, irqs0}), .y({iodtkn, brgn, irq3n, irq3n}));
    // U44（74S86）：T3 ＝ S3 ⊕ F4、LG の XOR
    ttl_74s86 u44 (.a({2'b00, nxport[1], k_shift[3]}), .b({2'b00, nxport[0], f4}), .y({u44_nc, lg_x, T3}));
    // U70（74S00）：USEL、OKS、NX の有効（NXV ＝ GR ∨ GW）、LG の NAND
    ttl_74s00 u70 (.a({lg_x, GRN, oks_a, INFN}), .b({lg_or, GWN, oks_b, usel_or}), .y({lg_n, nxv, oks, usel}));
    // U71（74S10）：OKS の 2 個の NAND（DOC で OKD か OKN、W ＝ U33 の /Y）、ブリッジの 74LS374 の /OE ＝ ¬(DCS ∧ R/W)
    // （DOC の窓の読出しの間だけ D15–D8 に出す。3 つ目の入力は DCS をもう 1 本。DR-183、OI-122）
    ttl_74s10 u71 (.a({DCS, DOCN, doc}), .b({cpu_rw, atr[4], atr[3]}), .c({DCS, u33_w, u33_w}), .y({b374oen, oks_b, oks_a}));

`undef FCK_S1
`undef FCK_S2
`undef FCK_S3
`undef FCK_L1
`undef FCK_L2
`undef FCK_L3
`undef FCK_M
`undef FCK_PS
`undef FCK_PD
`undef FCK_HR
`undef FCE_S
`undef FCE_L
`undef FCE_PS
`undef FCE_PD
`undef FCE_HR
endmodule

`default_nettype wire
