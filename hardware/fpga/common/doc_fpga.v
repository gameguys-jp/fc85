// SPDX-License-Identifier: CERN-OHL-P-2.0
// DOC 子基板（ES5503 と波形 RAM。docs/spec/docboard.md）と、B 基板の DOC の側（E の同期化、P2A、U48〜U50、U58、68000 の
// ブリッジのラッチ）。DR-264。部品ごとの模型 tests/docboard_hdl/docboard.v を 48 MHz の同期の論理に写した。P2A の PAL は
// 模型と同じ生成物（tests/fabric_hdl/fabric_pal.v）を 16 MHz の許可で回す。HACK（68000 のブリッジの窓）は fabric_fpga.v の中。
//
// - E（1 MHz）：時刻 0（t0 の周期の終わり）に下がり、24 周期の後に上がる。エミュレータ（board/src/doc.rs）と同じ位相。
//   E の変わる縁は 16 MHz の縁でもあり、同期化の 1 段目（SYN1）はその縁では前の値を取る。
// - 波形 RAM は外に置く（w_*・n_*・p_*。XT なら xwave.v）。E High の頭で P2A の書込み、同じ E High の中で次の DOC
//   サイクルの読出しと P2A の読出しを済ませる（es5503.v の順序）。
// - 波形 RAM の RAS̄・CAS̄ の時間、U49 の行だけの活性化、DOC のリフレッシュは入れていない（外の記憶は崩れない）。
// - IRQ̄ は E の立下りの 250 ns 後に変わる（資料に遅れの値はない [V]。エミュレータは、立下りのあるスロットの終わりから
//   割込みが見えるとする。これと同じ命令の境で受けられる遅れ）。
// - on が 0（子基板がない）なら、P2A の答えと波形 RAM への書込みを出さない。変えるのは台を止めている間だけ。
//   電源投入のリセット（por）の間は E を回し続け、P2A と HACK が持っている窓を済ませて空にする。
// - 出力段：CSTRB ごとに CA3〜CA0 のチャネルの S/H を SIG の値に替え、偶数（L）・奇数（R）の和を出す（DR-054）。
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
    reg [5:0] n = 6'd47;                    // E の立下りからの周期
    reg e = 1'b1;
    wire turn = run || por;
    wire fall = t0 || (turn && n == 6'd47);
    wire rise = turn && !t0 && n == 6'd23;
    always @(posedge clk) begin
        if (fall) n <= 6'd0;
        else if (turn) n <= n + 6'd1;
        else begin
            n <= 6'd47;                     // 時刻 0 を待つ
            e <= 1'b1;
        end
        if (fall) e <= 1'b0;
        if (rise) e <= 1'b1;
        if (en16) syn1 <= e;
    end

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
    assign p_adr = adr;
    assign p_wd = u50;
    assign p_we = win_w && n == 6'd24;
    assign p_rd = !s1n && !rdhn && on && run;
    assign p_need = win_r && p_rd && n == 6'd45;
    reg [7:0] p_q = 8'd0;
    always @(posedge clk) begin
        if (p_need) p_q <= q;
        if (fall && win_r) u58 <= p_q;
    end

    // ---------------------------------------------------------------- ES5503 と 68000 のブリッジ
    wire [7:0] h_rd;
    wire [3:0] ca;
    wire stb, d_irq;
    wire signed [15:0] sig;
    es5503 doc (
        .clk(clk), .por(por), .rstn(prstn), .rise(rise), .fall(fall),
        .h_sel(!bcn), .h_rw(rw), .h_reg(a), .h_wd(d), .h_rd(h_rd),
        .w_v(w_v), .w_osc(w_osc), .w_adr(w_adr), .w_need(w_need), .w_q(q), .n_v(n_v), .n_adr(n_adr),
        .ca(ca), .stb(stb), .sig(sig), .irq(d_irq), .ad_in(ADC_IDLE)
    );
    always @(posedge clk) begin
        if (fall && !bcn && rw) rdata <= h_rd;
        if (por) irq <= 1'b0;
        else if (n == 6'd11) irq <= d_irq;
    end

    // ---------------------------------------------------------------- 出力段の S/H
    reg [15:0] ch [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [3:0] ci = 4'd0;
    reg signed [15:0] old = 16'sd0;
    reg signed [16:0] dif = 17'sd0;
    wire ch_we = por || (stb && n == 6'd2);
    integer i;
    initial for (i = 0; i < 16; i = i + 1) ch[i] = 16'd0;
    always @(posedge clk) begin
        ci <= ci + 4'd1;
        if (ch_we) ch[por ? ci : ca] <= por ? 16'd0 : sig;
        old <= ch[ca];
        dif <= sig - old;
        if (stb && n == 6'd2) begin
            if (ca[0]) sum_r <= sum_r + {{2{dif[16]}}, dif};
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