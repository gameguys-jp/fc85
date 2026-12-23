// SPDX-License-Identifier: CERN-OHL-P-2.0
// 外の記憶（138K の DDR3）の前に置く、1 つの記憶（Main RAM か Staging RAM）のキャッシュ（xmem.v が 2 つ使う。
// DR-253、DR-254）。2 組（2-way）、行は 16 語（32 B。DDR3 の 1 バースト）、組ごとに LRU。
// 1 台の側からは、ブロック RAM と同じに見える：go の周期の終わりの縁（1 台の時計の縁）で、q に番地 adr の語を
// 読み、we_h・we_l の byte を書く（書いた縁の q は書いた値）。
// - need（この縁で読む値を 1 台が使う）で adr の行がなければ miss を立てる。xmem.v は、その行を外から読んで
//   入れ終わるまで、1 台の時計を止める（go を 0 にする）。止めている間、q は変わらない。
// - 書込みは、行があればキャッシュも直す（外の記憶には xmem.v が流す）。行がなくても取り込まない。
// - 入れる口（f_*）は、1 台の時計を止めている間だけ使う。入れた行は、その組で最後に使ったことにする。
// clk は止めない 48 MHz で、1 台の時計 uclk は clk を go で止めたもの（DCE）。1 台の側の口（語の RAM の口 A）は
// uclk で動かし、入れる口（口 B）と札は clk で動かす（2 つの口を同じ時計で書くと、合成が 1 つの口にまとめて、
// go が RAM の番地の選びに入る）。LRU は、1 台の縁で使った組を uclk で取り、次の clk の縁で書く。
// 札と LRU は分散 RAM に置き、引く口は 1 つ：f_sel が 1 の間（1 台の時計を止めている間だけ）は入れる側の f_line、ほかは
// 1 台の adr を引く（flip-flop に置いて 2 つの口で引くと、2 台で LUT 約 19,000 と FF 約 13,000 を食った。DR-266）。
// inv（clk）が 1 になると、下がった後の 2^SW 周期で、全部の行をない事にする（外の記憶の中身を外から書き換えた後。
// DR-263）。その間は 1 台がリセットの中にいて、読まない（fc85_unit.v の por）。電源投入の後も同じ。
`default_nettype none

module xcache #(
    parameter integer AW = 16,          // 語の番地の幅
    parameter integer SW = 8            // 組の番号の幅（大きさは 2 組 × 2^SW 行 × 32 B）
) (
    input  wire          clk,
    input  wire          uclk,
    input  wire          go,
    input  wire          inv,
    // 1 台の側
    input  wire [AW-1:0] adr,
    input  wire          need,
    input  wire          we_h,
    input  wire          we_l,
    input  wire [15:0]   wd,
    output wire [15:0]   q,
    output wire          miss,
    output wire          miss_h,        // miss と同じ値。need を間の立下りで受けてあるので、clk の register で直に受けてよい
    // 入れる側（xmem.v）
    input  wire          f_sel,         // f_line を引く（miss は意味を持たない）
    input  wire [AW-5:0] f_line,        // 調べる・入れる行
    output wire          f_have,        // f_line の行がある
    output wire          f_way,         // f_line の組で入れる側（空きか、最後に使っていない方）
    input  wire          f_we,          // f_line の行の語 f_word を f_wway に書く
    input  wire          f_wway,
    input  wire [3:0]    f_word,
    input  wire [15:0]   f_data,
    input  wire          f_tag_we,      // f_line の行を f_wway に入れ終えた
    output wire [2*AW-2*SW-7:0] d_tags      // 観察：引いている組の札 {組 0, 組 1}
);
    localparam integer TW = AW - 4 - SW;    // 札の幅
    localparam integer DW = SW + 4;         // 1 組の語の番地の幅
    localparam integer NS = 1 << SW;

    // 札（{有効, 札}）と LRU（1：組 1 を最後に使った）。読出しは非同期で、書いた値は次の周期に見える。ブロック RAM に
    // すると、合成が読出しを番地の register（1 台の時計）に寄せ、止めている間は古い札が見える（LOG-115）
    reg [TW:0] tag0 [0:NS-1] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [TW:0] tag1 [0:NS-1] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg        lru  [0:NS-1] /* synthesis syn_ramstyle = "distributed_ram" */;
    integer i;
    initial for (i = 0; i < NS; i = i + 1) begin
        tag0[i] = 0;
        tag1[i] = 0;
        lru[i] = 1'b0;
    end

    wire [AW-5:0] ln = f_sel ? f_line : adr[AW-1:4];
    wire [SW-1:0] set = ln[SW-1:0];
    wire [TW-1:0] tg = ln[AW-5:SW];
    wire [TW:0] t0 = tag0[set];
    wire [TW:0] t1 = tag1[set];
    wire h0 = t0[TW] && t0[TW-1:0] == tg;
    wire h1 = t1[TW] && t1[TW-1:0] == tg;
    assign miss = need && !(h0 || h1);
    reg need_h = 1'b0;                      // 間の立下りで受けた need（値は同じ）
    assign miss_h = need_h && !(h0 || h1);
    assign f_have = h0 || h1;
    assign f_way = !t0[TW] ? 1'b0 : !t1[TW] ? 1'b1 : !lru[set];
    assign d_tags = {t0, t1};

    wire [SW-1:0] fs = f_line[SW-1:0];
    wire [TW-1:0] ft = f_line[AW-5:SW];
    reg [SW:0] sc = 0;                      // ない事にした組の数
    wire sweep = !sc[SW];
    wire [SW-1:0] wa = f_tag_we ? fs : sc[SW-1:0];
    always @(posedge clk) begin
        if (inv) sc <= 0;
        else if (sweep && !f_tag_we) sc <= sc + 1'b1;
        if (f_tag_we ? !f_wway : sweep) tag0[wa] <= {f_tag_we, ft};
        if (f_tag_we ? f_wway : sweep) tag1[wa] <= {f_tag_we, ft};
    end
    // LRU：1 台の縁（uclk）で使った組を取り、その次の clk の縁で書く（go_d：直前の clk の縁が 1 台の縁だった）。
    // 間の立下りで受けてから使う（uclk と clk の届く時刻の差で、短い道の保持が足りない。xwave.v の h_*）
    reg lu_v = 1'b0, lu_w = 1'b0, go_d = 1'b0;
    reg [SW-1:0] lu_s = 0;
    always @(posedge uclk) begin
        lu_v <= (h0 || h1) && (need || we_h || we_l);
        lu_s <= adr[SW+3:4];
        lu_w <= h1;
    end
    reg lh_v = 1'b0, lh_w = 1'b0;
    reg [SW-1:0] lh_s = 0;
    always @(negedge clk) begin
        lh_v <= lu_v;
        lh_s <= lu_s;
        lh_w <= lu_w;
        need_h <= need;
    end
    always @(posedge clk) begin
        go_d <= go;
        if (f_tag_we || (go_d && lh_v)) lru[f_tag_we ? fs : lh_s] <= f_tag_we ? f_wway : lh_w;
    end

    // 語：組ごと、byte ごとの RAM。口 A は 1 台（uclk の縁で読み書き）、口 B は入れる側（clk。書くだけ）。口 A は
    // 書いた縁に書いた値を出す（GW5A の 2 口の RAM は、書く前の値を出す形を持たない）。1 台が値を使う読出しと
    // 書込みは同じ縁に重ならない（Main RAM は 1 つの頼みが読みか書きか、Staging RAM は /OE と書込みが重ならない）
    wire [DW-1:0] ua = adr[DW-1:0];
    wire [DW-1:0] fa = {fs, f_word};
    reg [7:0] m0h [0:(1<<DW)-1];
    reg [7:0] m0l [0:(1<<DW)-1];
    reg [7:0] m1h [0:(1<<DW)-1];
    reg [7:0] m1l [0:(1<<DW)-1];
    reg [7:0] q0h = 0, q0l = 0, q1h = 0, q1l = 0;
    reg hw = 1'b0;                      // 読んだ縁で組 1 に当たっていた
    always @(posedge uclk) begin
        if (we_h && h0) begin
            m0h[ua] <= wd[15:8];
            q0h <= wd[15:8];
        end else begin
            q0h <= m0h[ua];
        end
    end
    always @(posedge clk) if (f_we && !f_wway) m0h[fa] <= f_data[15:8];
    always @(posedge uclk) begin
        if (we_l && h0) begin
            m0l[ua] <= wd[7:0];
            q0l <= wd[7:0];
        end else begin
            q0l <= m0l[ua];
        end
    end
    always @(posedge clk) if (f_we && !f_wway) m0l[fa] <= f_data[7:0];
    always @(posedge uclk) begin
        if (we_h && h1) begin
            m1h[ua] <= wd[15:8];
            q1h <= wd[15:8];
        end else begin
            q1h <= m1h[ua];
        end
    end
    always @(posedge clk) if (f_we && f_wway) m1h[fa] <= f_data[15:8];
    always @(posedge uclk) begin
        if (we_l && h1) begin
            m1l[ua] <= wd[7:0];
            q1l <= wd[7:0];
        end else begin
            q1l <= m1l[ua];
        end
    end
    always @(posedge clk) if (f_we && f_wway) m1l[fa] <= f_data[7:0];
    always @(posedge uclk) hw <= h1;
    assign q = hw ? {q1h, q1l} : {q0h, q0l};
endmodule

`default_nettype wire
