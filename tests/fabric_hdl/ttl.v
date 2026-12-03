// Data Fabric の HDL の模型に使う TTL・RAM・FIFO の部品（動作の模型）。1 つの型番を 1 つの module にする。
//
// - ../hostbus_hdl/ttl.v を土台にし、その後に読む。ここには Fabric だけが使う部品と、許可（ce）の口のある版を置く。
//   土台と同じ型番で許可の口のある版は、名前の末尾を _ce にする（ttl_74ls374_ce など。ほかの口の名前は土台と同じ。
//   回路図の道具は _ce を外して土台の対応表を使う）。B 基板の最上位で、Fabric と B のほかの部の模型を 1 つの設計に読むため。
// - 口の名前はデータブックのピンの名前に合わせる（負の論理は末尾の n）。
// - 登録の部品のクロックのピンは、clk の立上りのうち ce が 1 のものとした。16 MHz から作るクロック（SCLK・MCLK・
//   LCLK、それを AFC1 の信号でゲートしたもの）で動く部品は、clk に 16 MHz、ce に「この縁でクロックが立ち上がる」
//   をつなぐ。CPU のストローブで動く部品（設定のレジスタ）は、clk にストローブそのもの、ce に 1 をつなぐ。
// - 遅れは扱わない（時刻はスロットの中の 16 MHz の縁だけ。fabric.md §03 の時間の予算は別に確かめる）。
// - 電源投入時の中身は parameter INIT（資料にないので、門の模型と同じ値をつなぎ方の側で与える [V]）。
// - クロックの立上りは、Low からの立上りだけを数える（シミュレーションの始めの x → 1 を縁にしない）。

`timescale 1ns / 1ns
`default_nettype none

// クロックの前のレベル（Low からの立上りだけを縁として数えるため）。
module ttl_edge (
    input  wire clk,
    output reg  was_low
);
    initial was_low = 1'b0;
    always @(clk) was_low <= (clk === 1'b0);
endmodule

// 74LS151：8 → 1 の選択。/G が High なら Y は Low（W は Y の反転）。
module ttl_74ls151 (
    input  wire [7:0] d,
    input  wire [2:0] sel,   // C、B、A
    input  wire       gn,
    output wire       y,
    output wire       w
);
    assign y = ~gn & d[sel];
    assign w = ~y;
endmodule

// 74LS173：4 bit の D レジスタ。/G1・/G2 が両方 Low の縁で取り込む。CLR は High で 0。出力は M・N が両方 Low で出す。
module ttl_74ls173 #(
    parameter [3:0] INIT = 4'h0
) (
    input  wire       clk,
    input  wire       ce,
    input  wire       clr,
    input  wire       g1n,
    input  wire       g2n,
    input  wire       m,
    input  wire       n,
    input  wire [3:0] d,
    output wire [3:0] q
);
    reg [3:0] r = INIT;
    wire lo;
    ttl_edge ed (.clk(clk), .was_low(lo));
    always @(posedge clk or posedge clr)
        if (clr) r <= 4'h0;
        else if (lo & ce & ~g1n & ~g2n) r <= d;
    assign q = (~m & ~n) ? r : 4'bz;
endmodule

// 74LS174：6 個の D FF（/CLR で 0）。
module ttl_74ls174 #(
    parameter [5:0] INIT = 6'h00
) (
    input  wire       clk,
    input  wire       ce,
    input  wire       clrn,
    input  wire [5:0] d,
    output wire [5:0] q
);
    reg [5:0] r = INIT;
    wire lo;
    ttl_edge ed (.clk(clk), .was_low(lo));
    always @(posedge clk or negedge clrn)
        if (~clrn) r <= 6'h00;
        else if (lo & ce) r <= d;
    assign q = r;
endmodule

// 74LS374：8 個の D FF（3 ステート、/OC で切る）。許可の口のある版（口の名前は ../hostbus_hdl/ttl.v の ttl_74ls374 と同じ）。
module ttl_74ls374_ce #(
    parameter [7:0] INIT = 8'h00
) (
    input  wire       clk,
    input  wire       ce,
    input  wire       oen,
    input  wire [7:0] d,
    output wire [7:0] q
);
    reg [7:0] r = INIT;
    wire lo;
    ttl_edge ed (.clk(clk), .was_low(lo));
    always @(posedge clk)
        if (lo & ce) r <= d;
    assign q = oen ? 8'bz : r;
endmodule

// 74LS377：8 個の D FF（/G が Low の縁だけ取り込む）。許可の口のある版。
module ttl_74ls377_ce #(
    parameter [7:0] INIT = 8'h00
) (
    input  wire       clk,
    input  wire       ce,
    input  wire       gn,
    input  wire [7:0] d,
    output wire [7:0] q
);
    reg [7:0] r = INIT;
    wire lo;
    ttl_edge ed (.clk(clk), .was_low(lo));
    always @(posedge clk)
        if (lo & ce & ~gn) r <= d;
    assign q = r;
endmodule

// 74LS534・74ALS534：8 個の D FF（反転の出力、3 ステート）。INIT は取り込んだ値（出力はその反転）。
module ttl_74ls534 #(
    parameter [7:0] INIT = 8'h00
) (
    input  wire       clk,
    input  wire       ce,
    input  wire       ocn,
    input  wire [7:0] d,
    output wire [7:0] qn
);
    reg [7:0] r = INIT;
    wire lo;
    ttl_edge ed (.clk(clk), .was_low(lo));
    always @(posedge clk)
        if (lo & ce) r <= d;
    assign qn = ocn ? 8'bz : ~r;
endmodule

module ttl_74als534 #(
    parameter [7:0] INIT = 8'h00
) (
    input  wire       clk,
    input  wire       ce,
    input  wire       ocn,
    input  wire [7:0] d,
    output wire [7:0] qn
);
    reg [7:0] r = INIT;
    wire lo;
    ttl_edge ed (.clk(clk), .was_low(lo));
    always @(posedge clk)
        if (lo & ce) r <= d;
    assign qn = ocn ? 8'bz : ~r;
endmodule

// 74LS74：2 個の D FF（/PR・/CLR は非同期）。この基板では 2 個とも同じクロック（U36 の LCLK）。
module ttl_74ls74 #(
    parameter [1:0] INIT = 2'b00
) (
    input  wire       clk,
    input  wire       ce,
    input  wire [1:0] prn,
    input  wire [1:0] clrn,
    input  wire [1:0] d,
    output wire [1:0] q,
    output wire [1:0] qn
);
    reg [1:0] r = INIT;
    wire lo;
    ttl_edge ed (.clk(clk), .was_low(lo));
    genvar i;
    generate
        for (i = 0; i < 2; i = i + 1) begin : ff
            always @(posedge clk or negedge prn[i] or negedge clrn[i])
                if (~clrn[i]) r[i] <= 1'b0;
                else if (~prn[i]) r[i] <= 1'b1;
                else if (lo & ce) r[i] <= d[i];
        end
    endgenerate
    assign q = r;
    assign qn = ~r;
endmodule

// 74LS163：4 bit の同期のカウンタ（/CLR・/LOAD も同期）。RCO ＝ 15 ∧ ENT。許可の口のある版。
module ttl_74ls163_ce #(
    parameter [3:0] INIT = 4'h0
) (
    input  wire       clk,
    input  wire       ce,
    input  wire       clrn,
    input  wire       loadn,
    input  wire       enp,
    input  wire       ent,
    input  wire [3:0] d,
    output wire [3:0] q,
    output wire       rco
);
    reg [3:0] r = INIT;
    wire lo;
    ttl_edge ed (.clk(clk), .was_low(lo));
    always @(posedge clk)
        if (lo & ce) begin
            if (~clrn) r <= 4'h0;
            else if (~loadn) r <= d;
            else if (enp & ent) r <= r + 4'h1;
        end
    assign q = r;
    assign rco = ent & (r == 4'hF);
endmodule

// 74S189：16 語 × 4 bit の RAM。出力は書いた値の反転（3 ステート。/CS が High か、書いている間は切る）。
// 書込みは /WE が Low の間で、/WE の立上り（パルスの終わり）の番地とデータが残るとした。INIT は書いた値。
module ttl_74s189 #(
    parameter [3:0] INIT = 4'h0
) (
    input  wire [3:0] a,
    input  wire [3:0] d,
    input  wire       csn,
    input  wire       wen,
    output wire [3:0] qn
);
    reg [3:0] mem [0:15];
    integer i;
    initial for (i = 0; i < 16; i = i + 1) mem[i] = INIT;
    wire lo;
    ttl_edge ed (.clk(wen), .was_low(lo));
    always @(posedge wen)
        if (lo & ~csn) mem[a] <= d;
    assign qn = (csn | ~wen) ? 4'bz : ~mem[a];
endmodule

// 74S283：4 bit の加算器。
module ttl_74s283 (
    input  wire [3:0] a,
    input  wire [3:0] b,
    input  wire       c0,
    output wire [3:0] s,
    output wire       c4
);
    assign {c4, s} = {1'b0, a} + {1'b0, b} + {4'b0, c0};
endmodule

// 74S02：4 個の 2 入力の NOR。
module ttl_74s02 (
    input  wire [3:0] a,
    input  wire [3:0] b,
    output wire [3:0] y
);
    assign y = ~(a | b);
endmodule

// 74S30：8 入力の NAND。
module ttl_74s30 (
    input  wire [7:0] a,
    output wire       y
);
    assign y = ~&a;
endmodule

// つなぎの門（DR-182）。74S00・74S03・74S04・74S08・74S32 は ../hostbus_hdl/ttl.v のもの（74LS の品も同じ模型）。

// 74S10・74LS10：3 個の 3 入力の NAND（bit i が i 個目の門）。
module ttl_74s10 (
    input  wire [2:0] a,
    input  wire [2:0] b,
    input  wire [2:0] c,
    output wire [2:0] y
);
    assign y = ~(a & b & c);
endmodule

// 74LS27：3 個の 3 入力の NOR（bit i が i 個目の門）。
module ttl_74ls27 (
    input  wire [2:0] a,
    input  wire [2:0] b,
    input  wire [2:0] c,
    output wire [2:0] y
);
    assign y = ~(a | b | c);
endmodule

// 74S86・74LS86：4 個の 2 入力の XOR。
module ttl_74s86 (
    input  wire [3:0] a,
    input  wire [3:0] b,
    output wire [3:0] y
);
    assign y = a ^ b;
endmodule

// MMI 67401：64 語 × 4 bit の FIFO（docs/parts/review-digital.md 付録 A.1、emulator の fifo.rs と同じ範囲）。
// - SI の立上りで、IR が High なら取り込む（満杯の SI は捨てる）。
// - Q は先頭の語。SO の立上りで、OR が High なら先頭を捨てる。空のときは前の語のまま（空の SO は捨てる）。
// - MR（Low）で空にする。リセットの後の Q は資料にないので 0 にする [V]。
// - 通り抜けの時間は扱わない（書いた語はすぐ先頭に見える）[V]。
module ttl_67401 (
    input  wire       mrn,
    input  wire       si,
    input  wire       so,
    input  wire [3:0] d,
    output wire [3:0] q,
    output wire       ir,
    output wire       or_
);
    reg [3:0] mem [0:63];
    reg [6:0] wp = 7'd0;     // 書いた語の数（64 で回る。差が中の語の数）
    reg [6:0] rp = 7'd0;
    reg [3:0] last = 4'h0;
    wire [6:0] count = wp - rp;
    assign ir = count != 7'd64;
    assign or_ = count != 7'd0;
    assign q = or_ ? mem[rp[5:0]] : last;
    always @(posedge si or negedge mrn)
        if (~mrn) wp <= 7'd0;
        else if (ir) begin
            mem[wp[5:0]] <= d;
            wp <= wp + 7'd1;
        end
    always @(posedge so or negedge mrn)
        if (~mrn) begin
            rp <= 7'd0;
            last <= 4'h0;
        end else if (or_) begin
            last <= mem[rp[5:0]];
            rp <= rp + 7'd1;
        end
endmodule

`default_nettype wire
