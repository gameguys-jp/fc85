// A 基板の CPU・メモリ部の HDL の模型に使う TTL・DRAM・遅延線の部品（動作の模型）。1 つの型番を 1 つの module にする。
//
// - 口の名前はデータブックのピンの名前に合わせる（負の論理は末尾の n）。
// - 登録の部品は、クロックのピンの縁で動く。遅れは、回路がそれに頼るところ（74S74 の CLK→Q、遅延線）だけを
//   parameter で与え、ほかは 0 にする（時間の予算は hostbus.md §09 で別に確かめる）。
// - 電源投入時の中身は 0（資料にない [V]）。
// - SYNTHESIS を定めて読むと（Yosys でつなぎ方を確かめるとき）、遅れと DRAM の時間の確かめを外す。

`timescale 1ns / 1ps
`default_nettype none
`ifdef SYNTHESIS
`define HB_DLY(x)
`else
`define HB_DLY(x) #(x)
`endif

// 74S74：2 個の D FF（/PR・/CLR は非同期、Low で効く）。TPD は CLK→Q の遅れ（ns）。
module ttl_74s74 #(
    parameter TPD = 0.0,
    parameter [1:0] INIT = 2'b00
) (
    input  wire [1:0] clk,
    input  wire [1:0] prn,
    input  wire [1:0] clrn,
    input  wire [1:0] d,
    output wire [1:0] q,
    output wire [1:0] qn
);
    reg [1:0] r = INIT;
    genvar i;
    generate
        for (i = 0; i < 2; i = i + 1) begin : ff
            always @(posedge clk[i] or negedge prn[i] or negedge clrn[i])
                if (~clrn[i]) r[i] <= `HB_DLY(TPD) 1'b0;
                else if (~prn[i]) r[i] <= `HB_DLY(TPD) 1'b1;
                else r[i] <= `HB_DLY(TPD) d[i];
        end
    endgenerate
    assign q = r;
    assign qn = ~r;
endmodule

// 74LS14：6 個のシュミットの反転。
module ttl_74ls14 (
    input  wire [5:0] a,
    output wire [5:0] y
);
    assign y = ~a;
endmodule

// 7407：6 個の緩衝器（反転しない、開放コレクタ）。High は z（引上げは使う側）。
module ttl_7407 (
    input  wire [5:0] a,
    output wire [5:0] y
);
    genvar i;
    generate
        for (i = 0; i < 6; i = i + 1) begin : oc
            assign y[i] = a[i] ? 1'bz : 1'b0;
        end
    endgenerate
endmodule

// 74LS138：3 → 8 の解読（出力は負の論理）。G1 ∧ ¬/G2A ∧ ¬/G2B のときだけ出す。
module ttl_74ls138 (
    input  wire [2:0] sel,   // C、B、A
    input  wire       g1,
    input  wire       g2an,
    input  wire       g2bn,
    output wire [7:0] yn
);
    wire en = g1 & ~g2an & ~g2bn;
    assign yn = en ? ~(8'b1 << sel) : 8'hFF;
endmodule

// 74LS393：2 個の 4 bit の非同期のカウンタ。入力 A の立下りで数え、CLR（High）で 0（非同期）。
// 繰り上がりは QD の立下りが次の段の入力の立下り。2 つの段は別々の口（1A・1CLR と 2A・2CLR）。
module ttl_74ls393 (
    input  wire [1:0] a,
    input  wire [1:0] clr,
    output wire [3:0] q1,
    output wire [3:0] q2
);
    reg [3:0] c1 = 4'h0;
    reg [3:0] c2 = 4'h0;
    always @(negedge a[0] or posedge clr[0])
        if (clr[0]) c1 <= 4'h0;
        else c1 <= c1 + 4'h1;
    always @(negedge a[1] or posedge clr[1])
        if (clr[1]) c2 <= 4'h0;
        else c2 <= c2 + 4'h1;
    assign q1 = c1;
    assign q2 = c2;
endmodule

// 74LS163：4 bit の同期のカウンタ（/CLR・/LOAD も同期）。RCO ＝ ENT ∧（Q ＝ 15）。
module ttl_74ls163 (
    input  wire       clk,
    input  wire       clrn,
    input  wire       loadn,
    input  wire       enp,
    input  wire       ent,
    input  wire [3:0] d,
    output wire [3:0] q,
    output wire       rco
);
    reg [3:0] r = 4'h0;
    always @(posedge clk)
        if (~clrn) r <= 4'h0;
        else if (~loadn) r <= d;
        else if (enp & ent) r <= r + 4'h1;
    assign q = r;
    assign rco = ent & (r == 4'hF);
endmodule

// 74LS30：8 入力の NAND。
module ttl_74ls30 (
    input  wire [7:0] a,
    output wire       y
);
    assign y = ~&a;
endmodule

// 74S11：3 個の 3 入力の AND。
module ttl_74s11 (
    input  wire [2:0] a,
    input  wire [2:0] b,
    input  wire [2:0] c,
    output wire [2:0] y
);
    assign y = a & b & c;
endmodule

// 74S32：4 個の 2 入力の OR。
module ttl_74s32 (
    input  wire [3:0] a,
    input  wire [3:0] b,
    output wire [3:0] y
);
    assign y = a | b;
endmodule

// 74LS148：8 → 3 の優先の符号化（入出力は負の論理）。/EI が Low のとき、Low の入力のうち番号の大きいものを
// /A2–/A0 に出す（どれも High なら全部 High）。/GS・/EO は使わない。
module ttl_74ls148 (
    input  wire [7:0] in_n,
    input  wire       ein,
    output reg  [2:0] an
);
    integer i;
    always @* begin
        an = 3'b111;
        if (~ein)
            for (i = 0; i < 8; i = i + 1)
                if (~in_n[i]) an = ~i[2:0];
    end
endmodule

// 74S153：2 個の 4 → 1 の選択。選択は B（S1）・A（S0）で、C0〜C3 を Y に出す。/G が High なら Y は Low。
module ttl_74s153 (
    input  wire       sa,
    input  wire       sb,
    input  wire       g1n,
    input  wire       g2n,
    input  wire [3:0] c1,
    input  wire [3:0] c2,
    output wire       y1,
    output wire       y2
);
    wire [1:0] s = {sb, sa};
    assign y1 = ~g1n & c1[s];
    assign y2 = ~g2n & c2[s];
endmodule

// 遅延線（TTL の入出力、多タップ [P][V]）。使う口だけ：30 ns と 70 ns。伝わる遅れ（入力の変化をそのまま運ぶ）。
module delay_line #(
    parameter T1 = 30.0,
    parameter T2 = 70.0
) (
    input  wire in,
    output reg  t1,
    output reg  t2
);
`ifdef SYNTHESIS
    always @* begin
        t1 = in;
        t2 = in;
    end
`else
    initial begin
        t1 = 1'b1;
        t2 = 1'b1;
    end
    always @(in) begin
        t1 <= #(T1) in;
        t2 <= #(T2) in;
    end
`endif
endmodule

// HM4864A-12：64K×1 の DRAM（DIN と DOUT は結んで dq）。RAS の立下りで行、CAS の立下りで列を取り込み、
// WE が Low なら書き（早い書込み）、High なら CAS が Low の間に読んだ値を出す。RAS だけのサイクルは行の
// リフレッシュ（行の番地の下位 7 bit で 128 行。2 ms ごと [D MEM8505 p.192]）。
// CHECK が 1 の個体は、tRAS ≥ 120、tRP ≥ 90、tRAH ≥ 15（RAS の立下りの後、番地が変わらない）、tASC ≥ 0、
// 128 行の 2 ms を確かめ、食い違いを errors に数える [D MEM8505 p.192]。
module hm4864 #(
    parameter CHECK = 0
) (
    input  wire       rasn,
    input  wire       casn,
    input  wire       wen,
    input  wire [7:0] a,
    inout  wire       dq
);
`ifdef SYNTHESIS
    // Yosys ではつなぎ方だけを見る（64K bit の配列を展開させない）
    assign dq = 1'bz;
`else
    reg mem [0:65535];
    reg [7:0] row = 8'h00;
    reg out_en = 1'b0;
    reg out_v = 1'b0;
    integer i;
    initial for (i = 0; i < 65536; i = i + 1) mem[i] = 1'b0;
    assign dq = out_en ? out_v : 1'bz;

    always @(negedge rasn) row = a;
    always @(negedge casn)
        if (rasn === 1'b0) begin
            if (wen === 1'b0) begin
                mem[{row, a}] = dq;
                out_en = 1'b0;
            end else begin
                out_v = mem[{row, a}];
                out_en = 1'b1;
            end
        end
    always @(posedge casn) out_en = 1'b0;

    // 時間の確かめ（CHECK の個体だけ）
    integer errors = 0;
    realtime ras_fall = -1.0e9;
    realtime ras_rise = -1.0e9;
    realtime a_change = -1.0e9;
    realtime last [0:127];
    integer r;
    initial for (r = 0; r < 128; r = r + 1) last[r] = 0.0;
    always @(a) a_change = $realtime;
    always @(negedge rasn)
        if (CHECK) begin
            if ($realtime - ras_rise < 90.0) begin
                errors = errors + 1;
                $display("DRAM tRP %0.1f ns at %0.1f", $realtime - ras_rise, $realtime);
            end
            ras_fall = $realtime;
            if ($realtime - last[a[6:0]] > 2.0e6) begin
                errors = errors + 1;
                $display("DRAM 行 %0d のリフレッシュが %0.1f us 空いた（%0.1f）", a[6:0],
                         ($realtime - last[a[6:0]]) / 1000.0, $realtime);
            end
            last[a[6:0]] = $realtime;
            #15.0;
            if (a_change > ras_fall) begin
                errors = errors + 1;
                $display("DRAM tRAH：RAS の立下り（%0.1f）の後 %0.1f ns で番地が変わった", ras_fall,
                         a_change - ras_fall);
            end
        end
    always @(posedge rasn)
        if (CHECK) begin
            if ($realtime - ras_fall < 120.0) begin
                errors = errors + 1;
                $display("DRAM tRAS %0.1f ns at %0.1f", $realtime - ras_fall, $realtime);
            end
            ras_rise = $realtime;
        end
    always @(negedge casn)
        if (CHECK && rasn === 1'b0 && a_change >= $realtime && a_change > ras_fall) begin
            errors = errors + 1;
            $display("DRAM tASC：CAS の立下り（%0.1f）と同時に番地が変わった", $realtime);
        end

    // 終わりに、どの行も 2 ms の内にリフレッシュされているか
    task final_check;
        integer k;
        begin
            if (CHECK && $realtime > 2.0e6)
                for (k = 0; k < 128; k = k + 1)
                    if ($realtime - last[k] > 2.0e6) begin
                        errors = errors + 1;
                        $display("DRAM 行 %0d のリフレッシュが %0.1f us 空いた（終わり）", k,
                                 ($realtime - last[k]) / 1000.0);
                    end
        end
    endtask
`endif
endmodule

`undef HB_DLY
`default_nettype wire
