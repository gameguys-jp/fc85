// SPDX-License-Identifier: CERN-OHL-P-2.0
// DOC 子基板（ES5503 と波形 RAM。docs/spec/docboard.md）と、B 基板の DOC の側（E の同期化、P2A、U48〜U50、U58、68000 の
// ブリッジのラッチ）。DR-264。部品ごとの模型 tests/docboard_hdl/docboard.v を 48 MHz の同期の論理に写した。P2A の PAL は
// 模型と同じ生成物（tests/fabric_hdl/fabric_pal.v）を 16 MHz の許可で回す。HACK（68000 のブリッジの窓）は fabric_fpga.v の中。
//
// - E（1 MHz）：時刻 0（t0 の周期の終わり）に下がり、24 周期の後に上がる。エミュレータ（board/src/doc.rs）と同じ位相。
//   8 MHz では E の変わる縁は 16 MHz の縁でもあり、同期化の 1 段目（SYN1）はその縁では前の値を取る。
// - 波形 RAM は外に置く（w_*・n_*・p_*。XT なら xwave.v）。E High の頭で P2A の書込み、同じ E High の中で次の DOC
//   サイクルの読出しと P2A の読出しを済ませる（es5503.v の順序）。
// - 波形 RAM の RAS̄・CAS̄ の時間、U49 の行だけの活性化、DOC のリフレッシュは入れていない（外の記憶は崩れない）。
// - IRQ̄ は E の立下りの 250 ns 後に変わる（資料に遅れの値はない [V]。エミュレータは、立下りのあるスロットの終わりから
//   割込みが見えるとする。これと同じ命令の境で受けられる遅れ）。
// - on が 0（子基板がない）なら、P2A の答えと波形 RAM への書込みを出さない。変えるのは台を止めている間だけ。
//   電源投入のリセット（por）の間は E を回し続け、P2A と HACK が持っている窓を済ませて空にする。
// - 出力段：CSTRB ごとに CA3〜CA0 のチャネルの S/H を SIG の値に替え、偶数（L）・奇数（R）の和を出す（DR-054）。
// - ベンド（bend_regs.v。DR-271）：CLK の周期、A・AD のバスの線、CA の線、SIG+ だけの配線。CLK は 12 MHz まで（E High が
//   48 MHz で 16 周期。es5503.v）。上げすぎて波形 RAM が間に合わないこと（DR-083。11.5 MHz あたりから）と、下げて波形
//   RAM・DOC のレジスタが崩れること（DR-072・DR-074）は入れていない。
// - A/D の入力は、AUDIO IN のないときの値で止めてある（board/src/analog.rs の ADC_IDLE_CODE）。
`default_nettype none

module doc_fpga (
    input  wire         clk,            // 48 MHz（1 台の時計）
    input  wire         t0,             // この周期の終わりが時刻 0
    input  wire         run,
    input  wire         por,
    input  wire         prstn,          // 68000 の RESET 命令とリセット（DOC の RES）
    input  wire         en16,
    input  wire         on,             // 子基板がある
    // Data Fabric（port 2）
    input  wire         q2e,            // LCLK が立つ縁
    input  wire         wphn,
    input  wire         l2n,
    input  wire         opldn,
    input  wire         nxw,
    input  wire         abqn,
    input  wire [15:0]  pa,
    input  wire [7:0]   fd,
    output wire         p2rn,
    output reg  [7:0]   u58 = 8'd0,     // 読んだ値（OE2N の間 FD に出す）
    output reg          syn1 = 1'b1,
    output wire         syn2n,
    input  wire         bwn,            // HACK
    input  wire         bcn,
    // 68000
    input  wire         rw,
    input  wire [8:1]   a,
    input  wire [7:0]   d,              // D15〜D8
    output reg  [7:0]   rdata = 8'hFF,
    output reg          irq = 1'b0,     // IRQ̄ が Low
    // ベンドの設定（bend_regs.v）
    input  wire [23:0]  doc_half,       // E の半周期（1/15.12 GHz。8 MHz で 7,560）
    input  wire         sig_one,
    input  wire         sig_level,      // S/H に入れる値を、音量の特性（doc_level.v）で数える（DR-274）
    input  wire [15:0]  ca_map,
    input  wire [31:0]  a_map,
    input  wire [31:0]  ad_map,
    input  wire [15:0]  lf,
    // 波形 RAM
    output wire         w_v,
    output wire         w_need,
    output wire [4:0]   w_osc,
    output wire [15:0]  w_adr,
    output wire         n_v,
    output wire [15:0]  n_adr,
    output wire         p_rd,
    output wire         p_need,
    output wire         p_we,
    output wire [15:0]  p_adr,
    output wire [7:0]   p_wd,
    input  wire [7:0]   q,
    // 音：チャネルの S/H の、偶数と奇数の和
    output reg  signed [18:0] sum_l = 19'sd0,
    output reg  signed [18:0] sum_r = 19'sd0,
    // 観察：DOC のサイクルごとに 2 語（SIG、{CSTRB, 000, CA, 00}）。dac_crc.v の beat・q の形
    output wire         chk_beat,
    output wire [15:0]  chk_q
);
    localparam [7:0] ADC_IDLE = 8'd128;

    // ---------------------------------------------------------------- E と同期化
    // tf は、この周期の頭から次の E の立下りまでの時刻（1/15.12 GHz。48 MHz の 1 周期が 315）。E の縁は、その時刻を含む
    // 周期の終わりの縁で効く。周期を変えても次の立下りは動かず、立上りは次の立下りの半周期前（doc.rs の next_e_edge）
    reg [25:0] tf = 26'd315;
    wire [24:0] hr = {1'b0, doc_half} + 25'd315;
    reg [5:0] n = 6'd63;                    // E の立下りからの周期（63 で止まる）
    reg e = 1'b1, pend = 1'b0, rise_d = 1'b0;
    wire turn = run || por;
    wire fall = t0 || (turn && tf <= 26'd315);
    wire rise = turn && !t0 && pend && tf <= {1'b0, hr};
    // 縁の時刻が周期の終わりより前なら、その周期の終わりの 16 MHz の縁の FF にはもう見える（8 MHz では E の縁は
    // いつも 16 MHz の縁で、FF は前の値を取る）
    wire fall_in = fall && !t0 && tf != 26'd315;
    // 1 段目（74ALS74）は、縁の SETUP 前の値を取る（7 ns。エミュレータの board/src/sync.rs の Family::Als の標準の値。DR-088）
    localparam [25:0] SETUP = 26'd106;
    wire fall_s = fall && !t0 && tf <= 26'd315 - SETUP;
    wire rise_s = rise && tf + SETUP <= {1'b0, hr};
    always @(posedge clk) begin
        rise_d <= rise;
        if (fall) begin
            n <= 6'd0;
            pend <= 1'b1;
        end else begin
            if (!turn) n <= 6'd63;
            else if (n != 6'd63) n <= n + 6'd1;
            if (rise || !turn) pend <= 1'b0;
        end
        if (t0) tf <= {1'b0, doc_half, 1'b0};
        else if (!turn) tf <= 26'd315;      // 時刻 0 を待つ
        else tf <= tf - 26'd315 + (fall ? {1'b0, doc_half, 1'b0} : 26'd0);
        if (fall) e <= 1'b0;
        else if (rise || !turn) e <= 1'b1;
        if (en16) syn1 <= fall_s ? 1'b0 : rise_s ? 1'b1 : e;
    end

    // ---------------------------------------------------------------- 子基板のバスの線（docbus。doc.rs の DocLines）
    // A のバス（A7〜A0）と AD のバス（A15/D7〜A8/D0）を通る転送の受け手で、線をつなぎ替える。番地を浮かせた線の値は、
    // オシレータごとに覚え、平均 4 回の訪問ごとに変える [P]（外の記憶の行の先読みが外れ続けて台が遅れないように。
    // エミュレータは通るたびに変える）。ほかの浮かせた線の値は、通るたびに変わる
    wire [15:0] c_pin, c_bus;
    wire [4:0] c_osc;
    wire c_nx;
    reg [7:0] zn [0:31] /* synthesis syn_ramstyle = "distributed_ram" */;
    wire [7:0] zo = zn[c_osc];
    wire [7:0] zr = (c_nx && lf[1:0] == 2'd0) ? lf[9:2] : zo;
    integer j;
    initial for (j = 0; j < 32; j = j + 1) zn[j] = 8'd0;
    always @(posedge clk) if (c_nx) zn[c_osc] <= zr;
    wire [7:0] z0 = lf[7:0], z1 = lf[15:8];
    pin_map mrow (.m(ad_map), .v(c_pin[15:8]), .z(zr), .q(c_bus[15:8]));
    pin_map mcol (.m(a_map), .v(c_pin[7:0]), .z({zr[3:0], zr[7:4]}), .q(c_bus[7:0]));
    wire [7:0] q_b, a_b, d_b, h_b, pa_b, pd_b, pq_b;
    pin_map mq (.m(ad_map), .v(q), .z(z0), .q(q_b));
    pin_map mha (.m(a_map), .v(a), .z(z0), .q(a_b));
    pin_map mhd (.m(ad_map), .v(d), .z(z1), .q(d_b));

    // ---------------------------------------------------------------- P2A と、番地・データのラッチ
    wire s1n, rdhn, p2r, ldqn;
    pal_p2a #(.INIT_SYN2N(1'b0)) p2a (
        .clk(clk), .ce(en16), .SYN1(syn1), .L2N(l2n), .OPLDN(opldn), .NXW(nxw), .ABQN(abqn), .WPHN(wphn), .BWN(bwn),
        .SYN2N(syn2n), .S1N(s1n), .S0N(), .RDHN(rdhn), .PNDN(), .P2RN(p2r), .LDQN(ldqn), .WQN()
    );
    assign p2rn = p2r || !on;
    reg [15:0] adr = 16'd0;                 // U48・U49
    reg [7:0] u50 = 8'd0;
    always @(posedge clk) begin
        if (en16 && !ldqn) adr <= pa;
        if (q2e && !p2r) u50 <= fd;
    end
    // E High の窓（DRC の PAL は、E High の RAS̄↓ で S1N・RDHN を取る。E が上がるときから変わらない）
    reg win_w = 1'b0, win_r = 1'b0;
    always @(posedge clk) begin
        if (rise) begin
            win_w <= !s1n && rdhn && on && run;
            win_r <= !s1n && !rdhn;
        end
        if (fall) begin
            win_w <= 1'b0;
            win_r <= 1'b0;
        end
    end
    reg [7:0] p_q = 8'd0;
    // 列の番地（U48）は A のバス、データ（U50・U58）は AD のバスを通る。行（U49）は通らない
    pin_map mpa (.m(a_map), .v(adr[7:0]), .z(z1), .q(pa_b));
    pin_map mpd (.m(ad_map), .v(u50), .z(z0), .q(pd_b));
    pin_map mpq (.m(ad_map), .v(p_q), .z(z1), .q(pq_b));
    reg [15:0] adr_b = 16'd0;
    always @(posedge clk) if (!(win_w || win_r)) adr_b <= {adr[15:8], pa_b};
    assign p_adr = adr_b;
    assign p_wd = pd_b;
    assign p_we = win_w && rise_d;
    assign p_rd = !s1n && !rdhn && on && run;
    assign p_need = win_r && p_rd && tf > 26'd630 && tf <= 26'd945;     // 立下りの 2 周期前
    always @(posedge clk) begin
        if (p_need) p_q <= q;
        if (fall && win_r) u58 <= pq_b;
    end

    // ---------------------------------------------------------------- ES5503 と 68000 のブリッジ
    wire [7:0] h_rd;
    wire [3:0] ca;
    wire stb, d_irq, d_irqn;
    wire signed [15:0] sig;
    wire [7:0] vol;
    wire signed [7:0] wav;
    // 68000 の番地とデータは、窓を取るより前から変わらない
    reg [7:0] h_reg = 8'd0, h_wd = 8'd0;
    always @(posedge clk) begin
        h_reg <= a_b;
        h_wd <= d_b;
    end
    pin_map mhr (.m(ad_map), .v(h_rd), .z(z0), .q(h_b));
    es5503 doc (
        .clk(clk), .por(por), .rstn(prstn), .rise(rise), .fall(fall),
        .h_sel(!bcn), .h_rw(rw), .h_reg(h_reg), .h_wd(h_wd), .h_rd(h_rd),
        .w_v(w_v), .w_osc(w_osc), .w_adr(w_adr), .w_need(w_need), .w_q(q_b), .n_v(n_v), .n_adr(n_adr),
        .a_pin(c_pin), .a_osc(c_osc), .a_nx(c_nx), .a_bus(c_bus),
        .ca(ca), .stb(stb), .sig(sig), .irq(d_irq), .irq_n(d_irqn), .o_vol(vol), .o_wav(wav), .ad_in(ADC_IDLE)
    );
    // 割込みは、変わった E の立下りのあるスロット（250 ns。時刻 0 から）の終わりから見える（doc.rs の irq_from）
    reg [3:0] c12 = 4'd0;
    always @(posedge clk) begin
        if (fall && !bcn && rw) rdata <= h_b;
        c12 <= (t0 || c12 == 4'd11) ? 4'd0 : c12 + 4'd1;
        if (por) irq <= 1'b0;
        else if (run && c12 == 4'd11) irq <= fall_in ? d_irqn : d_irq;
    end

    // ---------------------------------------------------------------- 出力段の S/H
    // 立下りの後の周期ごとに、チャネルと値を取り、前の値を読み、差をとり、書く（線の設定が途中で変わっても和がずれない）。
    // SIG+ だけの配線（sig one。analog.rs の SigWiring::One）は (波形＋128)×音量 の半分。sig_level なら、音量の代わりに
    // ES5503 の音量の特性の大きさ（doc.rs の sample_hold と同じ）を掛ける。0 なら単純な掛け算（DR-054 のデジタルの和）
    reg [15:0] ch [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [3:0] ci = 4'd0, cr = 4'd0, zc = 4'd0;
    reg signed [15:0] sg = 16'sd0, old = 16'sd0;
    reg signed [16:0] dif = 17'sd0;
    reg one_q = 1'b0, lev_q = 1'b0;         // 使った設定（lev_q は次の周期で使い、記録にも出す。sim.py --doclog）
    wire signed [16:0] level;
    doc_level lev (.vol(vol), .level(level));
    reg signed [16:0] lv = 17'sd0;
    reg signed [8:0] wq = 9'sd0;
    wire signed [25:0] lp = wq * lv;
    wire [3:0] cm;
    pin_map #(.N(4)) mca (.m(ca_map), .v(ca), .z(zc), .q(cm));
    wire signed [16:0] one = $signed({sig[15], sig}) + $signed({2'b00, vol, 7'd0});
    wire ch_we = por || (stb && n == 6'd3);
    integer i;
    initial for (i = 0; i < 16; i = i + 1) ch[i] = 16'd0;
    always @(posedge clk) begin
        ci <= ci + 4'd1;
        if (fall) zc <= lf[3:0];
        if (n == 6'd0) begin
            cr <= cm;
            sg <= sig_one ? one[16:1] : sig;
            one_q <= sig_one;
            lev_q <= sig_level;
            lv <= level;
            wq <= sig_one ? $signed({1'b0, ~wav[7], wav[6:0]}) : $signed({wav[7], wav});
        end
        if (n == 6'd1 && lev_q) sg <= one_q ? lp[24:9] : lp[23:8];
        old <= ch[cr];
        dif <= sg - old;
        if (ch_we) ch[por ? ci : cr] <= por ? 16'd0 : sg;
        if (stb && n == 6'd3) begin
            if (cr[0]) sum_r <= sum_r + {{2{dif[16]}}, dif};
            else sum_l <= sum_l + {{2{dif[16]}}, dif};
        end
        if (por) begin
            sum_l <= 19'sd0;
            sum_r <= 19'sd0;
        end
    end

    assign chk_beat = n == 6'd3 || n == 6'd5;
    assign chk_q = n == 6'd6 ? {stb, 3'd0, ca, 8'd0} : sig;
endmodule

`default_nettype wire