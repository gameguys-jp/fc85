// SPDX-License-Identifier: CERN-OHL-P-2.0
// PC から 2 台への指図（DR-263）：台を止める・放す、カートリッジを外の記憶（DDR3）に置く、パッド、MIDI、ベンド。
// common/pcie_app.v が BAR0 の 0x40〜0x7F の読み書きと 0x80〜0xFF の書込みをここに渡す。時計は TLP の時計 1 つ（clk、100 MHz）で、
// 2 台へ行く線（hold・cart・doc・pad・link・rxd）は受ける側が 2 段で受ける。
//
//   40 台：bit 1-0 止める（台ごと。1 の間は電源投入のリセット）、bit 3-2 カートリッジが差してある、
//      bit 4 2 台の MIDI を互いにつなぐ（はじめは 1）、bit 6-5 DOC 子基板が挿してある（台ごと。DR-264）、
//      bit 7 そのうち 2 台目の OUT → 1 台目の IN はつながない（DR-271）。読むと、ほかに bit 8 ベンドの設定と ROM の
//      書込みがある、bit 15-12 共有の Boot ROM の番地の bit 数（語。DR-271 より前の像では 0）
//   44 パッド：bit 7-0 1 台目の PORT_A、15-8 1 台目の B、23-16 2 台目の A、31-24 2 台目の B（押すと 1）。つながりが
//      切れたら 0 に戻る
//   48 MIDI IN：書くと bit 7-0 を bit 8 の台の列（64 byte）に入れ、31,250 bit/s で線に出す。読むと bit 1-0 満ちて
//      いる、3-2 空、5-4 満ちていて捨てたことがある（台ごと。0x40 を書くと 0 に戻る）
//   4C 行の番号（17 bit。{台, 行 16 bit}。1 行は 32 byte。置き方は common/xmem.v：カートリッジは台×0x10000＋0x8000
//      から）。書くと、途中の語の数えも 0 に戻る
//   50 行の値：8 語書くと 1 行を DDR3 に書き、番号を 1 進める。語 k は行の [32k+31:32k]（68000 の語 2k が下 16 bit）
//   54 書くと、番号の行から bit 15-0 の数の行を読んで検査値を作る（番号は進む）。読むと bit 0 読んでいる途中、
//      bit 1 行を捨てた（速すぎた。0x4C を書くと 0 に戻る）、bit 2 DDR3 が使える、31-16 受けた行の数
//   58 USB-A の先の板へ渡す 8 つの値（common/usb_fx.v。ある像だけ）：bit 25-24 の組（0：1〜3 番、1：4〜6 番、2：7・8 番）に、bit 23-0 の
//      値（下から 8 bit ずつ）を入れる。組 2 を書いたときに 8 つがそろって替わる。読むと usb_fx.v の st（ない像では 0）
//   5C NTSC の出力（common/ntsc_out.v。ある像だけ）：bit 16-0 出す画の先頭の行、bit 17 画を出す（0 ならカラーバー）、
//      20-18 と 23 は ntsc_out.v、31-24 振幅。次のフィールドの頭から効く。読むと bit 15-0 出したフィールドの数、23-16 間に合わなかったラインの数
//   80〜BC 1 台目、C0〜FC 2 台目の、ベンドの設定（common/bend_regs.v の番地 0〜15。書くだけ。80＋4×15 は共有の ROM に
//      書く）。台ごとの 16 語の列に入る。PC は 8 語ごとに何かを読み、列が空くのを待つ（DR-271）
//   60〜7C 検査値（256 bit）：0 から始め、1 行ごとに 1 bit 左へ回して行の値と排他的論理和をとる。1 行なら行の値そのもの
//
// カートリッジと RAM を書き換えるのと、カートリッジと DOC 子基板の bit を変えるのは、台を止めて 100 µs たってから
// （common/fc85_unit.v）。
// 台の MIDI OUT は、線を受けて 1 byte ずつ、音の 4 標本ごとの語（m_w。common/pcie_app.v が PC の記憶に置く）に入れる：
// bit 7-0 と 15-8 が台ごとの byte、16・17 がその byte がある、19-18 MIDI IN の列が空、21-20 半分より多い、23-22 止めている。
`default_nettype none

module pcie_ctl #(
    parameter integer ROM_AW = 0,
    parameter integer BEND = 0
) (
    input  wire         clk,
    input  wire         up,             // つながっている
    input  wire         w_v,            // BAR0 への書込み（番地は語）
    input  wire [5:0]   w_a,
    input  wire [31:0]  w_d,
    input  wire [3:0]   r_a,            // 0x40 からの語の番地。r_d は 2 周期後
    output reg  [31:0]  r_d = 0,
    input  wire         m_take,         // m_w を取った
    output wire [31:0]  m_w,
    // 2 台
    output reg  [1:0]   hold = 2'b00,
    output reg  [1:0]   cart = 2'b00,
    output reg  [1:0]   doc = 2'b00,
    output reg  [31:0]  pad = 32'd0,
    output reg          link = 1'b1,
    output reg          cut = 1'b0,
    output reg  [1:0]   bw_we = 2'b00,
    output reg  [35:0]  bw_d = 36'd0,
    output reg  [31:0]  vid = {8'd77, 24'd0},
    input  wire [31:0]  vst,
    output reg  [63:0]  fx = 64'd0,     // 1 番が下。fx_t の反転の前後で動かない
    output reg          fx_t = 1'b0,
    input  wire [31:0]  ust,
    output wire [1:0]   rxd,
    input  wire [1:0]   txd,
    // DDR3（tang138k/xm_ddr3.v の h*）
    input  wire         ddr_ok,
    output wire         hwe,
    output wire [273:0] hwd,
    input  wire         hfull,
    input  wire         hrv,
    output wire         hrr,
    input  wire [255:0] hrd
);
    // ---------------------------------------------------------------- 台とパッド
    wire w_ctl = w_v && w_a == 6'h10;
    wire w_fx = w_v && w_a == 6'h16;
    reg [47:0] fx_l = 48'd0;
    reg fx_n = 1'b0;
    always @(posedge clk) begin
        if (w_fx && w_d[25:24] == 2'd0) fx_l[23:0] <= w_d[23:0];
        if (w_fx && w_d[25:24] == 2'd1) fx_l[47:24] <= w_d[23:0];
        if (w_fx && w_d[25:24] == 2'd2) fx <= {w_d[15:0], fx_l};
        fx_n <= w_fx && w_d[25:24] == 2'd2;
        if (fx_n) fx_t <= !fx_t;
        if (w_ctl) {cut, doc, link, cart, hold} <= w_d[7:0];
        if (w_v && w_a == 6'h17) vid <= w_d;
        bw_we <= {w_v && w_a[5:4] == 2'b11, w_v && w_a[5:4] == 2'b10};
        bw_d <= {w_a[3:0], w_d};
        if (!up) pad <= 32'd0;
        else if (w_v && w_a == 6'h11) pad <= w_d;
    end

    // ---------------------------------------------------------------- MIDI
    wire [1:0] f_full, f_empty, f_half;
    reg [1:0] f_drop = 2'b00;
    wire w_midi = w_v && w_a == 6'h12;
    reg [1:0] mo_v = 2'b00;
    reg [15:0] mo_b = 16'd0;
    genvar u;
    generate
        for (u = 0; u < 2; u = u + 1) begin : g_midi
            reg [7:0] f [0:63] /* synthesis syn_ramstyle = "distributed_ram" */;
            reg [6:0] wp = 7'd0, rp = 7'd0;
            wire [6:0] n = wp - rp;
            wire busy, got;
            reg got_q = 1'b0;
            wire [7:0] gb;
            wire go = !busy && n != 7'd0;
            assign f_full[u] = n[6];
            assign f_half[u] = n[6] || n[5];
            assign f_empty[u] = n == 7'd0;
            always @(posedge clk) begin
                if (w_midi && w_d[8] == u && !f_full[u]) begin
                    f[wp[5:0]] <= w_d[7:0];
                    wp <= wp + 7'd1;
                end
                if (w_ctl) f_drop[u] <= 1'b0;
                else if (w_midi && w_d[8] == u && f_full[u]) f_drop[u] <= 1'b1;
                if (go) rp <= rp + 7'd1;
                // m_w は m_take が立つ 1 周期前に写された。その周期に着いた byte は写しに入っていないので、
                // 消さずに次の語へ回す（DR-282）
                got_q <= got;
                if (m_take && !got_q) mo_v[u] <= 1'b0;
                if (got) begin
                    mo_v[u] <= 1'b1;
                    mo_b[8 * u +: 8] <= gb;
                end
            end
            uart_tx #(.DIV(3200)) tx (.clk(clk), .go(go), .data(f[rp[5:0]]), .busy(busy), .tx(rxd[u]));
            uart_rx #(.DIV(3200)) rx (.clk(clk), .rx(txd[u]), .data(gb), .valid(got));
        end
    endgenerate
    assign m_w = {8'd0, hold, f_half, f_empty, mo_v, mo_b};

    // ---------------------------------------------------------------- DDR3 の行
    reg [16:0] ma = 17'd0;
    reg [255:0] sh = 256'd0, acc = 256'd0;
    reg [2:0] wn = 3'd0;
    reg go = 1'b0, ovf = 1'b0;
    reg [15:0] n_ln = 16'd0, sc_n = 16'd0;
    reg sc_nz = 1'b0;                           // sc_n が 0 でない
    reg [2:0] sc_o = 3'd0;                      // 出したまま返っていない読み
    // 満ちているかは 1 周期前の値を見る（FIFO が遠く、100 MHz に届かなかった）。続けては頼まないので、見る値は
    // それまでの頼みを全部含む。行を書く頼み（go）の直前の周期には、読む頼みを出さない
    reg hfull_q = 1'b1, iss = 1'b0;
    wire w_dat = w_v && w_a == 6'h14;
    wire last = w_dat && wn == 3'd7;
    wire put = go && !hfull_q;
    wire get = !go && !last && !iss && sc_nz && !sc_o[2] && !hfull_q;
    assign hwe = put || get;
    assign hwd = {!go, ma, sh};
    assign hrr = hrv;
    wire w_adr = w_v && w_a == 6'h13;
    wire w_scn = w_v && w_a == 6'h15;
    always @(posedge clk) begin
        hfull_q <= hfull;
        iss <= hwe;
        go <= last;
        if (w_dat) begin
            sh <= {w_d, sh[255:32]};
            wn <= wn + 3'd1;
        end
        if (hwe || go) ma <= ma + 17'd1;
        if (put) n_ln <= n_ln + 16'd1;
        if (go && hfull_q) ovf <= 1'b1;
        if (get) begin
            sc_n <= sc_n - 16'd1;
            sc_nz <= sc_n[15:1] != 15'd0;
        end
        sc_o <= sc_o + {2'd0, get} - {2'd0, hrv};
        if (hrv) acc <= {acc[254:0], acc[255]} ^ hrd;
        if (w_adr) begin
            ma <= w_d[16:0];
            wn <= 3'd0;
            ovf <= 1'b0;
        end
        if (w_scn) begin
            sc_n <= w_d[15:0];
            sc_nz <= w_d[15:0] != 16'd0;
            acc <= 256'd0;
        end
    end

    // ---------------------------------------------------------------- 読出し
    reg [1:0] ok_s = 2'b00;
    reg [31:0] vs1 = 32'd0, vs2 = 32'd0, us1 = 32'd0, us2 = 32'd0;
    reg [3:0] ra = 4'd0;
    always @(posedge clk) begin
        ra <= r_a;
        ok_s <= {ok_s[0], ddr_ok};
        vs1 <= vst;
        vs2 <= vs1;
        us1 <= ust;
        us2 <= us1;
        case (ra)
            4'h0: r_d <= {16'd0, ROM_AW[3:0], 3'd0, BEND != 0, cut, doc, link, cart, hold};
            4'h1: r_d <= pad;
            4'h2: r_d <= {26'd0, f_drop, f_empty, f_full};
            4'h3: r_d <= {15'd0, ma};
            4'h5: r_d <= {n_ln, 13'd0, ok_s[1], ovf, sc_nz || sc_o != 3'd0};
            4'h6: r_d <= us2;
            4'h7: r_d <= vs2;
            default: r_d <= ra[3] ? acc[32 * ra[2:0] +: 32] : 32'd0;
        endcase
    end
endmodule

`default_nettype wire
