// SPDX-License-Identifier: CERN-OHL-P-2.0
// 段 2 の仮の周辺（docs/impl/fpga.md §04）。HDL をまだ書いていないブロックの窓に、BIOS が進めるだけの答えを返す。
// 実機の回路ではないので、値は仮のもの。待ちは、BIOS が使う窓だけエミュレータ（console.rs）と同じにする：
//   - ADPCM（$23、BWQ。DR-169）：語の $00・$02・$10・$12・$14。S0 が q0 なら 2 待ち、q2 なら 1 待ち。
//   - Data Fabric（$25、DR-098 の HACK）：語の正しいオフセット（fabric.rs の host_class）。書込みは S0 が q0 なら
//     3 待ち・q2 なら 2 待ち、読出しは 1・2 待ち、A ファイルはその 2 つ後（Fabric が空いているとき）。
//   - 入力（$26、DR-164）：語の $00〜$12・$18・$1A。書込みは 1 待ち、読出しは 0 待ち。ACIA は VPA。
//   ほかの語でないアクセスと正しくないオフセットは答えない（バスエラー）。DOC（STUB_DOC）・DSP・Temporal は、どの番地も
//   どの幅も待ち 0 の DTACK で答える。段 4 で、ブロックごとに実機の式の HDL に置き換える。
//
// - ACRTC：SR を読むと $FF23（書込み FIFO が空で空きあり、コマンドの終わり）。ほかは 0。書込みは捨てる。
// - DOC、DSP bridge、ADPCM、Temporal、Data Fabric：読むと 0（FABRIC_MODULES も 0＝子基板なし）、書込みは捨てる。
// - 入力：PORT_A・PORT_B（pad_a・pad_b。押すと 1）と入力の割込みは、実機の 2 段の同期化、変化の検出、保留と許可、
//   IRQ の 1 縁の遅れのとおり（docs/spec/input.md §05。DR-263）。EXTRIG と AXIS は 0。cart_in が 1 なら
//   INPUT_IRQ_STATUS の bit 4（カートリッジ）を立てる。ACIA（MIDI_CTRL・MIDI_DATA）は VPA で答える（読出しは UDS のときだけ。奇数番地のバイトの読出しは答えずバスエラー）。ACIA＝1 なら HD6850 の
//   HDL（common/acia.v。線は midi_rxd・midi_txd、IRQ̅ はレベル 5 と INPUT_IRQ_STATUS の bit 2）、0 なら仮の答え
//   （状態は TDRE＝1）。MIDI OUT へ書いた値は midi_stb・midi_byte にも出す。
// - 映像の窓：PALETTE（16 語）、PAL_CTRL、VIDEO_IRQ（許可、W1C の保留、今のレベル）、VIDEO_LINE、LINE_CMP。
//   VBlank・HBlank は fc85 の 2CLK（5.3693175 MHz ＝ 48 MHz×945/8448）の点で数えた 342 点×262 ラインから作る。
//   表示の位置は BIOS の ACRTC の設定（ACRTC_B_HSR・HDR・VSR・VDR）から見積もった仮の値 [P]。
//   HSYNC はラインの頭の 26 点（CPU・メモリ部のリフレッシュの要求に使う）。
// STUB_VIDEO＝0 なら、ACRTC と映像の窓には答えない（段 3 で acrtc.v・video_out.v が答える）。
// STUB_DSP＝0 なら、DSP bridge の窓には答えない（段 4 で dsp_port.v が答える）。
// STUB_FABRIC＝0 なら、Data Fabric の窓には答えない（段 4 で fabric_fpga.v が答える）。
// STUB_ADPCM＝0 なら、ADPCM の窓には答えない（段 4 で adpcm_dac.v が答える）。
// STUB_TEMPORAL＝0 なら、Temporal の窓には答えない（段 4 で temporal_fpga.v が答える）。
// STUB_DOC＝0 なら、DOC の窓には答えない（doc_fpga.v と fabric_fpga.v の HACK が答える。DR-264）。
`default_nettype none

module io_stub #(
    parameter integer STUB_VIDEO = 1,
    parameter integer STUB_DSP = 1,
    parameter integer STUB_FABRIC = 1,
    parameter integer STUB_ADPCM = 1,
    parameter integer STUB_TEMPORAL = 1,
    parameter integer STUB_DOC = 1,
    parameter integer ACIA = 0
) (
    input  wire        clk,        // 48 MHz
    input  wire        prstn,      // RESET 命令とリセット（Low で周辺を戻す）
    input  wire        por,        // 電源投入のリセットの間
    input  wire        t0,         // 時刻 0 の周期（fc85_host。ACIA の送受信のクロックの位相）
    input  wire        cpu_rise,
    input  wire        q0,         // この CPU の立上りは q0（偶数のクロック）
    input  wire [23:1] a,
    input  wire        asn,
    input  wire        udsn,
    input  wire        ldsn,
    input  wire        rw,
    input  wire [15:0] din,        // CPU の書く値
    input  wire [7:0]  win_n,
    output wire [15:0] rdata,
    output wire        iodtkn,
    output wire        iovpan,
    output wire [7:1]  irqn,
    output wire        hsync,
    output wire        vblank,
    output wire [8:0]  line,
    output reg         midi_stb = 1'b0,
    output reg  [7:0]  midi_byte = 0,
    input  wire        cart_in,    // カートリッジが差してある
    input  wire [7:0]  pad_a,      // パッドの線（非同期でよい。押すと 1）
    input  wire [7:0]  pad_b,
    input  wire        midi_rxd,   // MIDI IN の線（ACIA＝1。High が休み）
    output wire        midi_txd,   // MIDI OUT の線
    output wire [63:0] midi_cnt,   // 観察：{送った数、送った byte の和、受けた数、受けた byte の和}（各 16 bit。
                                   // 受けたものは OVRN で捨てたものも数える）
    output reg  [15:0] pal_writes = 0,
    input  wire [3:0]  pal_idx,    // パレットの読出し（映像の出力へ）
    output wire [11:0] pal_rgb
);
    localparam integer DOTS = 342, LINES = 262;
    localparam integer HSW = 26, HBL_DOT = 320;           // HSYNC の幅、HBlank の始まり
    localparam integer VDISP = 42, VBL_LINE = 234;        // 表示の始まりのライン、VBlank の始まり

    // ---------------------------------------------------------------- 映像の時刻（仮）
    reg [13:0] nco = 0;
    reg [8:0] dot = 0, ln = 0;
    wire dot_tick = nco >= 14'd8448 - 14'd945;
    always @(posedge clk) begin
        nco <= dot_tick ? nco + 14'd945 - 14'd8448 : nco + 14'd945;
        if (dot_tick) begin
            if (dot == DOTS - 1) begin
                dot <= 0;
                ln <= (ln == LINES - 1) ? 9'd0 : ln + 9'd1;
            end else begin
                dot <= dot + 9'd1;
            end
        end
    end
    assign hsync = dot < HSW;
    assign line = ln;
    assign vblank = ln < VDISP || ln >= VBL_LINE;
    wire hblank = dot >= HBL_DOT || dot < 64;
    wire vbl_edge = dot_tick && dot == DOTS - 1 && ln == VBL_LINE - 1;
    wire hbl_edge = dot_tick && dot == HBL_DOT - 1 && !vblank;

    // ---------------------------------------------------------------- 窓
    wire [10:0] wa = a[11:1];
    wire sel_acrtc = ~win_n[0] && STUB_VIDEO != 0;
    wire sel_input = ~win_n[6];
    wire sel_video = ~win_n[7] && STUB_VIDEO != 0;
    wire [7:0] stub_n = win_n | {STUB_VIDEO == 0, 1'b0, STUB_FABRIC == 0, STUB_TEMPORAL == 0, STUB_ADPCM == 0,
                                 STUB_DSP == 0, STUB_DOC == 0, STUB_VIDEO == 0};
    wire sel_any = ~&stub_n;
    wire sel_acia = sel_input && wa[10:1] == 10'h005;     // 0x014（制御・状態）、0x016（データ）
    assign iovpan = ~(sel_acia && (!rw || !udsn));

    wire [7:0] acia_q;
    wire acia_irq, acia_irq_s0;
    generate
        if (ACIA != 0) begin : g_acia
            wire rx_done, tx_done;
            wire [7:0] rx_byte, tx_byte;
            acia acia (
                .clk(clk), .por(por), .t0(t0), .cpu_rise(cpu_rise), .asn(asn), .rw(rw), .udsn(udsn), .sel(sel_acia),
                .rs(wa[0]), .din(din[15:8]), .q(acia_q), .irq(acia_irq), .irq_s0(acia_irq_s0),
                .rxd(midi_rxd), .txd(midi_txd), .tick(), .rx_start(), .rx_done(rx_done), .rx_byte(rx_byte),
                .tx_done(tx_done), .tx_byte(tx_byte)
            );
            reg [15:0] tn = 0, ts = 0, rn = 0, rs = 0;
            always @(posedge clk) begin
                if (tx_done) begin
                    tn <= tn + 16'd1;
                    ts <= ts + {8'd0, tx_byte};
                end
                if (rx_done) begin
                    rn <= rn + 16'd1;
                    rs <= rs + {8'd0, rx_byte};
                end
            end
            assign midi_cnt = {tn, ts, rn, rs};
        end else begin : g_noacia
            assign acia_q = wa[0] ? 8'h00 : 8'h02;
            assign acia_irq = 1'b0;
            assign acia_irq_s0 = 1'b0;
            assign midi_txd = 1'b1;
            assign midi_cnt = 64'd0;
        end
    endgenerate

    // 待ち（S4 の立上りで決め、その w 個あとの立上りで DTACK を出す）
    wire word = !udsn && !ldsn;
    wire [7:0] ia = a[8:1] << 1;                          // 入力の窓のオフセット（$00〜$FE）
    wire [11:0] fo = {a[11:1], 1'b0};                     // Fabric の窓のオフセット
    wire f_afile = fo[11:7] == 0 && (fo[5:0] == 6'h06 || fo[5:0] == 6'h0A || fo[5:0] == 6'h0C);
    wire f_ok = a[15:13] == 0 &&
                ((fo[11:7] == 0 && fo[5:0] <= 6'h1E) || fo == 12'h100 || fo == 12'h102 || fo == 12'h104);
    wire a_ok = a[15:5] == 0 && (a[4:1] == 4'h0 || a[4:1] == 4'h1 || a[4:1] == 4'h8 || a[4:1] == 4'h9 ||
                                 a[4:1] == 4'hA);
    wire i_ok = a[15:8] == 0 && (ia <= 8'h12 || ia == 8'h18 || ia == 8'h1A);
    // 書込みの UDS・LDS は S4 の立上りで出るので、S4 では語かどうかを読出しだけで見る（書込みの待ちは 1 以上で、
    // 語かどうかはその後の立上りで見る）
    wire wd_ok = word || !rw;
    reg [2:0] w;                     // 待ちの数（7 は答えない）
    always @* begin
        w = 3'd0;
        if (~win_n[3]) w = !(wd_ok && a_ok) ? 3'd7 : q0 ? 3'd2 : 3'd1;
        else if (~win_n[5]) w = !(wd_ok && f_ok) ? 3'd7 : (!rw ? (q0 ? 3'd3 : 3'd2) : (q0 ? 3'd1 : 3'd2)) +
                                                          (f_afile ? 3'd2 : 3'd0);
        else if (sel_input && !sel_acia) w = !(wd_ok && i_ok) ? 3'd7 : rw ? 3'd0 : 3'd1;
    end
    reg dtk = 1'b0, wgo = 1'b0, wno = 1'b0;
    reg [2:0] wleft = 0;
    always @(posedge clk) if (cpu_rise) begin
        if (asn || !(sel_any & ~sel_acia)) begin
            dtk <= 1'b0; wgo <= 1'b0;
        end else if (!wgo) begin
            wgo <= 1'b1;             // S4
            wleft <= w;
            wno <= w == 3'd7;
            if (w == 3'd0) dtk <= 1'b1;
        end else begin
            if (!word) wno <= 1'b1;
            if (!wno && word && wleft == 3'd1) dtk <= 1'b1;
            if (wleft != 3'd0 && wleft != 3'd7) wleft <= wleft - 3'd1;
        end
    end
    assign iodtkn = ~dtk;

    // 入力（input.md §05）：74LS377・74S374 の 2 段、74LS688（1 段目と 2 段目が違う縁で保留を立てる。消去より勝つ）、
    // PAL の IRQ（語の書込みの最初の CPU の立上りで 1 回だけ書く。IRQ は 1 縁遅れ）。EXTRIG の線はない
    reg [7:0] pa1 = 0, pa2 = 0, pb1 = 0, pb2 = 0;
    reg fa = 1'b0, fb = 1'b0, ea = 1'b0, eb = 1'b0, ee = 1'b0, irq1 = 1'b0, wq = 1'b0;
    wire ws = sel_input && !sel_acia && !asn && !rw && word && a[15:8] == 0 && (ia == 8'h18 || ia == 8'h1A);
    always @(posedge clk) if (cpu_rise) begin
        pa1 <= pad_a;
        pa2 <= pa1;
        pb1 <= pad_b;
        pb2 <= pb1;
        wq <= ws;
        fa <= pa1 != pa2 || (fa && !(ws && !wq && !ia[1] && din[0]));
        fb <= pb1 != pb2 || (fb && !(ws && !wq && !ia[1] && din[1]));
        if (ws && !wq && ia[1]) {ee, eb, ea} <= {din[3], din[1:0]};
        irq1 <= (fa && ea) || (fb && eb);
        if (!prstn) begin
            fa <= 1'b0; fb <= 1'b0; ea <= 1'b0; eb <= 1'b0; ee <= 1'b0;
        end
    end

    // 映像の窓のレジスタ
    reg [11:0] pal [0:15];
    integer i;
    initial for (i = 0; i < 16; i = i + 1) pal[i] = 12'h000;
    reg [15:0] pal_ctrl = 0;
    reg [2:0] virq_en = 0;
    reg vbl_pend = 0, hbl_pend = 0;
    reg [7:0] line_cmp = 0;
    assign pal_rgb = pal[pal_idx];

    // 書込み（UDS・LDS を見た周期に 1 回）
    reg wdone = 1'b0;
    wire wr = sel_any && !rw && !(udsn && ldsn) && !wdone;
    always @(posedge clk) begin
        midi_stb <= 1'b0;
        if (asn) wdone <= 1'b0;
        else if (wr) wdone <= 1'b1;
        if (vbl_edge) vbl_pend <= 1'b1;
        if (hbl_edge && (!virq_en[2] || ln[7:0] == line_cmp)) hbl_pend <= 1'b1;
        if (wr && sel_video) begin
            if (wa[10:4] == 0) begin
                pal[wa[3:0]] <= din[11:0];
                pal_writes <= pal_writes + 16'd1;
            end else if (wa == 11'h010) begin
                pal_ctrl <= din;
            end else if (wa == 11'h011) begin
                virq_en <= din[2:0];
                if (din[8]) vbl_pend <= 1'b0;
                if (din[9]) hbl_pend <= 1'b0;
            end else if (wa == 11'h013) begin
                line_cmp <= din[7:0];
            end
        end
        if (wr && sel_acia && wa[0] && !udsn) begin
            midi_stb <= 1'b1;
            midi_byte <= din[15:8];
        end
        if (!prstn) begin
            virq_en <= 0; vbl_pend <= 1'b0; hbl_pend <= 1'b0;
        end
    end
    assign irqn = {1'b1, ~((vbl_pend & virq_en[0]) | (hbl_pend & virq_en[1])) | (STUB_VIDEO == 0), ~acia_irq,
                   3'b111, ~irq1};

    // 読出し
    reg [15:0] r;
    always @* begin
        r = 16'h0000;
        if (sel_acrtc) r = wa[0] ? 16'h0000 : 16'hFF23;
        else if (sel_acia) r = {acia_q, 8'hFF};
        else if (sel_input && ia == 8'h00) r = {8'd0, pa2};
        else if (sel_input && ia == 8'h02) r = {8'd0, pb2};
        else if (sel_input && ia == 8'h18) r = {11'd0, cart_in, 1'b0, acia_irq_s0, fb, fa};
        else if (sel_input && ia == 8'h1A) r = {12'd0, ee, 1'b0, eb, ea};
        else if (sel_video) begin
            if (wa[10:4] == 0) r = {4'h0, pal[wa[3:0]]};
            else if (wa == 11'h010) r = pal_ctrl;
            else if (wa == 11'h011) r = {vblank, hblank, 4'b0, hbl_pend, vbl_pend, 5'b0, virq_en};
            else if (wa == 11'h012) r = {7'd0, ln};
            else if (wa == 11'h013) r = {8'd0, line_cmp};
        end
    end
    assign rdata = r;
endmodule

`default_nettype wire
