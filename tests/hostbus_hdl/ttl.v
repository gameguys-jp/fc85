// A 基板の HDL の模型（CPU・メモリ部、Staging RAM・文字 ROM の部、入出力の部、映像の部。映像の部は tests/video_hdl が
// 使う）と B 基板の模型（tests/bports_hdl）、DSP・DOC 子基板の模型（tests/dspboard_hdl、tests/docboard_hdl）の TTL・
// メモリ・遅延線・A/D の部品（動作の模型）。1 つの型番を 1 つの module にする。Data Fabric の模型（tests/fabric_hdl）
// もこれを土台にし、Fabric だけの部品と許可（ce）の口のある版を ../fabric_hdl/ttl.v に足す（同じ名前の module は置かない）。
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

// HM4864A-12：64K×1 の DRAM。DIN（din）と DOUT（dout。3 ステート）は別のピンで、Main RAM は結ぶ。RAS の
// 立下りで行、CAS の立下りで列を取り込み、WE が Low なら DIN を書き（早い書込み）、High なら CAS が Low の間に
// 読んだ値を DOUT に出す。RAS だけのサイクルは行のリフレッシュ（行の番地の下位 7 bit で 128 行。2 ms ごと
// [D MEM8505 p.192]）。
// CHECK が 1 の個体は、tRAS ≥ 120、tRP ≥ 90、tRAH ≥ 15（RAS の立下りの後、番地が変わらない）、tASC ≥ 0、
// 128 行の 2 ms を確かめ、食い違いを errors に数える [D MEM8505 p.192]。
// Main RAM は MB8264A-10（DR-216）。その最小の時間はどれも上の -12 の値以下で、厳しいのは tCRP（-12 は −10、
// -10 は 0）と tRRH（10 → 20）だけ [D FUJ84 PDF p.43]。そこで tCRP ≥ 0（RAS の立下りで CAS が Low でない）と、
// 読出しの tRCH ≥ 0（CAS が Low の間に WE が下がらない。tRRH と tRCH はどちらか一方でよい）も確かめる。
module hm4864 #(
    parameter CHECK = 0
) (
    input  wire       rasn,
    input  wire       casn,
    input  wire       wen,
    input  wire [7:0] a,
    input  wire       din,
    output wire       dout
);
`ifdef SYNTHESIS
    // Yosys ではつなぎ方だけを見る（64K bit の配列を展開させない）
    assign dout = 1'bz;
`else
    reg mem [0:65535];
    reg [7:0] row = 8'h00;
    reg out_en = 1'b0;
    reg out_v = 1'b0;
    integer i;
    initial for (i = 0; i < 65536; i = i + 1) mem[i] = 1'b0;
    assign dout = out_en ? out_v : 1'bz;

    always @(negedge rasn) row = a;
    always @(negedge casn)
        if (rasn === 1'b0) begin
            if (wen === 1'b0) begin
                mem[{row, a}] = din;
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
            if (casn === 1'b0) begin
                errors = errors + 1;
                $display("DRAM tCRP：RAS の立下り（%0.1f）で CAS が Low", $realtime);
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
    always @(negedge wen)
        if (CHECK && casn === 1'b0 && out_en) begin
            errors = errors + 1;
            $display("DRAM tRCH：読出しの CAS が Low の間（%0.1f）に WE が下がった", $realtime);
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

// ---------------------------------------------------------------- Staging RAM・文字 ROM の部（staging.v）

// 74S04：6 個の反転。
module ttl_74s04 (
    input  wire [5:0] a,
    output wire [5:0] y
);
    assign y = ~a;
endmodule

// 74S158：4 個の 2 → 1 の選択（反転の出力）。S が Low なら A、High なら B の否定。/G が High なら Y は High。
module ttl_74s158 (
    input  wire       s,
    input  wire       gn,
    input  wire [3:0] a,
    input  wire [3:0] b,
    output wire [3:0] y
);
    assign y = gn ? 4'hF : ~(s ? b : a);
endmodule

// 74S157：4 個の 2 → 1 の選択（反転しない）。S が Low なら A、High なら B。/G が High なら Y は Low。
module ttl_74s157 (
    input  wire       s,
    input  wire       gn,
    input  wire [3:0] a,
    input  wire [3:0] b,
    output wire [3:0] y
);
    assign y = gn ? 4'h0 : (s ? b : a);
endmodule

// 74S373・74LS373：8 個の D ラッチ（3 ステートの出力）。LE が High の間は通し、Low で保つ。/OE が High なら z。
module ttl_74x373 (
    input  wire       le,
    input  wire       oen,
    input  wire [7:0] d,
    output wire [7:0] q
);
    reg [7:0] r = 8'h00;
    always @*
        if (le) r = d;
    assign q = oen ? 8'hzz : r;
endmodule

// 74LS245：8 個の双方向の緩衝器。/G が Low のとき、DIR が High なら A → B、Low なら B → A。
module ttl_74ls245 (
    input  wire       dir,
    input  wire       gn,
    inout  wire [7:0] a,
    inout  wire [7:0] b
);
    assign b = (~gn & dir) ? a : 8'hzz;
    assign a = (~gn & ~dir) ? b : 8'hzz;
endmodule

// 74S244：4 個ずつ 2 組の緩衝器（3 ステート）。組ごとに /G。
module ttl_74s244 (
    input  wire [1:0] gn,
    input  wire [7:0] a,
    output wire [7:0] y
);
    assign y[3:0] = gn[0] ? 4'hz : a[3:0];
    assign y[7:4] = gn[1] ? 4'hz : a[7:4];
endmodule

// HM6264P-10：8K×8 の SRAM。選択は /CS1 が Low かつ CS2 が High。読出しは選択∧/OE Low∧/WE High で出す。
// 書込みは選択∧/WE Low の間で、終わり（/WE か選択が戻る時）の DQ を書く。書込みの間に番地が変わる、
// 書込みの間に /OE が Low（staging.md §03 の決まり）を errors に数える。電源投入の中身は 0（エミュレータと同じ）。
module hm6264 (
    input  wire [12:0] a,
    inout  wire [7:0]  dq,
    input  wire        cs1n,
    input  wire        cs2,
    input  wire        oen,
    input  wire        wen
);
`ifdef SYNTHESIS
    assign dq = 8'hzz;
`else
    reg [7:0] mem [0:8191];
    integer i;
    initial for (i = 0; i < 8192; i = i + 1) mem[i] = 8'h00;
    wire sel = ~cs1n & cs2;
    wire w = sel & ~wen;
    assign dq = (sel & ~oen & wen) ? mem[a] : 8'hzz;

    integer errors = 0;
    reg inw = 1'b0;
    reg [12:0] wa = 13'h0;
    reg [7:0] wd = 8'h00;
    always @(w or a or dq or oen)
        if (w === 1'b1) begin
            if (!inw) begin
                inw = 1'b1;
                wa = a;
            end else if (a !== wa) begin
                errors = errors + 1;
                $display("SRAM：書込みの間に番地が変わった（%0.1f）", $realtime);
            end
            wd = dq;
            if (oen === 1'b0) begin
                errors = errors + 1;
                $display("SRAM：書込みの間に /OE が Low（%0.1f）", $realtime);
            end
        end else if (inw) begin
            inw = 1'b0;
            mem[wa] = wd;
        end
`endif
endmodule

// MBM27256-20：32K×8 の EPROM。/CE・/OE は接地（いつも出す）。中身は試験台が $readmemh で入れる。
module mbm27256 (
    input  wire [14:0] a,
    output wire [7:0]  q
);
`ifdef SYNTHESIS
    assign q = 8'h00;
`else
    reg [7:0] mem [0:32767];
    integer i;
    initial for (i = 0; i < 32768; i = i + 1) mem[i] = 8'hFF;
    assign q = mem[a];
`endif
endmodule

// ---------------------------------------------------------------- 入出力の部（docs/spec/input.md。DR-166）

// 74LS377：8 個の D FF（/G が Low の縁だけ取る）。
module ttl_74ls377 #(
    parameter [7:0] INIT = 8'h00
) (
    input  wire       clk,
    input  wire       gn,
    input  wire [7:0] d,
    output reg  [7:0] q = INIT
);
    always @(posedge clk)
        if (~gn) q <= d;
endmodule

// 74LS688：8 bit の一致（P＝Q̄ は、/G が Low で P と Q が同じとき Low）。
module ttl_74ls688 (
    input  wire       gn,
    input  wire [7:0] p,
    input  wire [7:0] q,
    output wire       peqn
);
    assign peqn = gn | (p != q);
endmodule

// 74S258：4 個の 2 → 1 の選択（反転の出力、3 ステート）。S が Low なら A、High なら B の否定。/G が High なら z。
module ttl_74s258 (
    input  wire       s,
    input  wire       gn,
    input  wire [3:0] a,
    input  wire [3:0] b,
    output wire [3:0] y
);
    assign y = gn ? 4'hz : ~(s ? b : a);
endmodule

// 74S257：4 個の 2 → 1 の選択（反転しない出力、3 ステート。74S258 と同じ並び）。S が Low なら A、High なら B。
// /G が High なら z（DR-214）。
module ttl_74s257 (
    input  wire       s,
    input  wire       gn,
    input  wire [3:0] a,
    input  wire [3:0] b,
    output wire [3:0] y
);
    assign y = gn ? 4'hz : (s ? b : a);
endmodule

// 74LS670：4 語×4 bit のレジスタ（書込みと読出しの番地が別）。/GW が Low の間、語 WB・WA に D を通す（ラッチ）。
// /GR が Low なら語 RB・RA を Q に出す（同じ語を書いている間は D が通る）。High なら z。電源投入の中身は 0。
module ttl_74ls670 (
    input  wire [3:0] d,
    input  wire       wa,
    input  wire       wb,
    input  wire       gwn,
    input  wire       ra,
    input  wire       rb,
    input  wire       grn,
    output wire [3:0] q
);
    reg [3:0] w0 = 4'h0, w1 = 4'h0, w2 = 4'h0, w3 = 4'h0;
    always @*
        if (~gwn)
            case ({wb, wa})
                2'd0: w0 = d;
                2'd1: w1 = d;
                2'd2: w2 = d;
                default: w3 = d;
            endcase
    reg [3:0] r;
    always @*
        case ({rb, ra})
            2'd0: r = w0;
            2'd1: r = w1;
            2'd2: r = w2;
            default: r = w3;
        endcase
    assign q = grn ? 4'hz : r;
endmodule

// 74S03：4 個の 2 入力の NAND（開放コレクタ）。High は z（引上げは使う側）。
module ttl_74s03 (
    input  wire [3:0] a,
    input  wire [3:0] b,
    output wire [3:0] y
);
    genvar i;
    generate
        for (i = 0; i < 4; i = i + 1) begin : oc
            assign y[i] = (a[i] & b[i]) ? 1'b0 : 1'bz;
        end
    endgenerate
endmodule

// ADC0809：8 チャネルの 8 bit の逐次比較の A/D（National 1982 年の Linear Databook p.8-60〜8-62）。アナログの
// 入力は 8 bit の値で与え、変換は理想とする（量子化と 1 LSB の誤差は扱わない [V]）。ALE↑ で番地を取り、START↑ で
// 変換を止め、START↓ で始める（入力はこの時点の値を取る）。EOC は START↑ の後の CLOCK の立上りで数えて 1〜8 個目で
// L（「8 クロック＋2 µs 以内」を CLOCK の単位にした）、変換は START↓ の後の CLOCK の立上りで数えて 58〜74 個目で
// 終わり（640 kHz で 90〜116 µs をクロックの数にした）、その 1 クロック前に結果を出力のラッチに入れ、終わりで EOC を
// H に戻す。数は乱数（SEED）。OE は High に固定（出力はいつも出す）。errors：START と ALE の幅（tWS・tWALE 200 ns）、
// ALE↑ の前の番地のセットアップ（50 ns）。
module adc0809 #(
    parameter SEED = 1
) (
    input  wire        clock,
    input  wire        start,
    input  wire        ale,
    input  wire [2:0]  add,     // C、B、A
    input  wire [63:0] in,      // IN7（63:56）〜IN0（7:0）
    output reg         eoc = 1'b1,
    output reg  [7:0]  q = 8'h00
);
    integer errors = 0;
    integer conversions = 0;
`ifndef SYNTHESIS
    integer seed = SEED;
    reg [2:0] addr = 3'd0;
    reg [7:0] value = 8'h00;
    reg busy = 1'b0, pend = 1'b0;
    integer low_after = 0, low_cnt = 0, nclk = 0, cnt = 0;
    realtime t_add = -1.0e9, t_ale = 0.0, t_start = 0.0;
    always @(add) t_add = $realtime;
    always @(posedge ale) begin
        if ($realtime - t_add < 50.0) errors = errors + 1;
        addr = add;
        t_ale = $realtime;
    end
    always @(negedge ale)
        if ($realtime - t_ale < 200.0) errors = errors + 1;
    always @(posedge start) begin
        t_start = $realtime;
        busy = 1'b0;
        pend = 1'b1;
        low_cnt = 0;
        low_after = 1 + ({$random(seed)} % 8);
    end
    always @(negedge start) begin
        if ($realtime - t_start < 200.0) errors = errors + 1;
        value = in[8 * addr +: 8];
        nclk = 58 + ({$random(seed)} % 17);
        cnt = 0;
        busy = 1'b1;
    end
    always @(posedge clock) begin
        if (pend) begin
            low_cnt = low_cnt + 1;
            if (low_cnt >= low_after) begin
                eoc <= 1'b0;
                pend = 1'b0;
            end
        end
        if (busy && !start) begin
            cnt = cnt + 1;
            if (cnt == nclk - 1) q <= value;
            if (cnt == nclk) begin
                eoc <= 1'b1;
                busy = 1'b0;
                conversions = conversions + 1;
            end
        end
    end
`endif
endmodule

// ---------------------------------------------------------------- 映像の部（docs/spec/video.md。DR-167）
// 74LS157（パレットの番地）は ttl_74s157、74LS244 は ttl_74s244、74S373・74LS373 は ttl_74x373 を使う（働きは同じ）。

// 74S00：4 個の 2 入力の NAND。
module ttl_74s00 (
    input  wire [3:0] a,
    input  wire [3:0] b,
    output wire [3:0] y
);
    assign y = ~(a & b);
endmodule

// 74S260：2 個の 5 入力の NOR。
module ttl_74s260 (
    input  wire [4:0] a,
    input  wire [4:0] b,
    output wire       y1,
    output wire       y2
);
    assign y1 = ~|a;
    assign y2 = ~|b;
endmodule

// 74LS175：4 個の D FF（共通の CLK と /CLR。/CLR は非同期）。Q と /Q。
module ttl_74ls175 #(
    parameter [3:0] INIT = 4'h0
) (
    input  wire       clk,
    input  wire       clrn,
    input  wire [3:0] d,
    output wire [3:0] q,
    output wire [3:0] qn
);
    reg [3:0] r = INIT;
    always @(posedge clk or negedge clrn)
        if (~clrn) r <= 4'h0;
        else r <= d;
    assign q = r;
    assign qn = ~r;
endmodule

// 74LS194：4 bit の双方向のシフトレジスタ。d[0]〜d[3] が A〜D、q[0]〜q[3] が QA〜QD。S1・S0 が 00 で保つ、01 で
// 右へ（QA ← SR）、10 で左へ（QA ← QB、QD ← SL）、11 で読込み。/CLR は非同期。
module ttl_74ls194 (
    input  wire       clk,
    input  wire       clrn,
    input  wire       s1,
    input  wire       s0,
    input  wire       sr,
    input  wire       sl,
    input  wire [3:0] d,
    output wire [3:0] q
);
    reg [3:0] r = 4'h0;
    always @(posedge clk or negedge clrn)
        if (~clrn) r <= 4'h0;
        else case ({s1, s0})
            2'b01: r <= {r[2:0], sr};
            2'b10: r <= {sl, r[3:1]};
            2'b11: r <= d;
            default: r <= r;
        endcase
    assign q = r;
endmodule

// 74LS169：4 bit の同期の上下カウンタ。/LOAD は同期。/ENP と /ENT が両方 Low なら、U/D が High で上へ、Low で
// 下へ数える。/RCO は /ENT が Low で、上なら 15、下なら 0 のとき Low。
module ttl_74ls169 (
    input  wire       clk,
    input  wire       loadn,
    input  wire       ud,
    input  wire       enpn,
    input  wire       entn,
    input  wire [3:0] d,
    output wire [3:0] q,
    output wire       rcon
);
    reg [3:0] r = 4'h0;
    always @(posedge clk)
        if (~loadn) r <= d;
        else if (~enpn & ~entn) r <= ud ? r + 4'h1 : r - 4'h1;
    assign q = r;
    assign rcon = ~(~entn & (ud ? (r == 4'hF) : (r == 4'h0)));
endmodule

// 74LS374：8 個の D FF（3 ステートの出力）。/OE が High なら z。
module ttl_74ls374 (
    input  wire       clk,
    input  wire       oen,
    input  wire [7:0] d,
    output wire [7:0] q
);
    reg [7:0] r = 8'h00;
    always @(posedge clk) r <= d;
    assign q = oen ? 8'hzz : r;
endmodule

// Am27LS03：16 語×4 bit の RAM（74LS189 と同じピン）。/CS が Low で /WE が Low の間、語 A に D を書き（通す）、
// /WE が High なら語 A の反転を出す。書込みの間と /CS が High のときは、出力が浮く（z）[D AMDMEM84 p.3-27]。
// 電源投入の中身は INIT（資料にない [V]。使う側がエミュレータに合わせる）。
module am27ls03 #(
    parameter [3:0] INIT = 4'h0
) (
    input  wire [3:0] a,
    input  wire       csn,
    input  wire       wen,
    input  wire [3:0] d,
    output wire [3:0] qn
);
`ifdef SYNTHESIS
    assign qn = 4'hz;
`else
    reg [3:0] mem [0:15];
    integer i;
    initial for (i = 0; i < 16; i = i + 1) mem[i] = INIT;
    always @(csn or wen or a or d)
        if (~csn & ~wen) mem[a] = d;
    assign qn = (~csn & wen) ? ~mem[a] : 4'hz;
`endif
endmodule

// 以下は B 基板と Temporal 子基板の部品（tests/bports_hdl が使う）。

// 74S138：3 から 8 の解読（74LS138 と同じ振る舞い）。
module ttl_74s138 (
    input  wire [2:0] sel,   // C、B、A
    input  wire       g1,
    input  wire       g2an,
    input  wire       g2bn,
    output wire [7:0] yn
);
    wire en = g1 & ~g2an & ~g2bn;
    assign yn = en ? ~(8'b1 << sel) : 8'hFF;
endmodule

// 74LS244：8 個の緩衝器（4 個ずつ /G、3 ステート）。
module ttl_74ls244 (
    input  wire [1:0] gn,
    input  wire [7:0] a,
    output wire [7:0] y
);
    assign y[3:0] = gn[0] ? 4'hz : a[3:0];
    assign y[7:4] = gn[1] ? 4'hz : a[7:4];
endmodule

// 74LS240：8 個の反転の緩衝器（4 個ずつ /G、3 ステート）。
module ttl_74ls240 (
    input  wire [1:0] gn,
    input  wire [7:0] a,
    output wire [7:0] y
);
    assign y[3:0] = gn[0] ? 4'hz : ~a[3:0];
    assign y[7:4] = gn[1] ? 4'hz : ~a[7:4];
endmodule

// 74LS283：4 bit の全加算器（C0 から C4 へ）。
module ttl_74ls283 (
    input  wire [3:0] a,
    input  wire [3:0] b,
    input  wire       c0,
    output wire [3:0] s,
    output wire       c4
);
    assign {c4, s} = {1'b0, a} + {1'b0, b} + {4'b0, c0};
endmodule

// 74LS273：8 個の D FF（共通の CLK と /CLR。/CLR は非同期）。
module ttl_74ls273 (
    input  wire       clk,
    input  wire       clrn,
    input  wire [7:0] d,
    output wire [7:0] q
);
    reg [7:0] r = 8'h00;
    always @(posedge clk or negedge clrn)
        if (~clrn) r <= 8'h00;
        else r <= d;
    assign q = r;
endmodule

// 74LS298：4 bit の 2 入力の選択器とラッチ。WS が L なら 1 語目（a）、H なら 2 語目（b）を CLK の立下りで取る。
// 電源投入時の値は資料にないので INIT（既定 0）[V]。
module ttl_74ls298 #(
    parameter [3:0] INIT = 4'h0
) (
    input  wire       clk,
    input  wire       ws,
    input  wire [3:0] a,
    input  wire [3:0] b,
    output wire [3:0] q
);
    reg [3:0] r = INIT;
    always @(negedge clk) r <= ws ? b : a;
    assign q = r;
endmodule

// 74LS253：2 組の 4 入力の選択器（S1・S0 は共通、/G は組ごと、3 ステート）。c1[{S1,S0}] が 1Y、c2 が 2Y。
module ttl_74ls253 (
    input  wire       s1,
    input  wire       s0,
    input  wire [1:0] gn,
    input  wire [3:0] c1,
    input  wire [3:0] c2,
    output wire [1:0] y
);
    assign y[0] = gn[0] ? 1'bz : c1[{s1, s0}];
    assign y[1] = gn[1] ? 1'bz : c2[{s1, s0}];
endmodule

// 74LS21：2 個の 4 入力の AND。
module ttl_74ls21 (
    input  wire [3:0] a,
    input  wire [3:0] b,
    output wire       y1,
    output wire       y2
);
    assign y1 = &a;
    assign y2 = &b;
endmodule

// MMI 67401：64 語 × 4 bit の FIFO（docs/parts/review-digital.md 付録 A.1。MMI85 p.7-20〜7-24 の図 1〜10）。SI・SO は
// H のパルス（tests/fabric_hdl/ttl.v の ttl_67401 は、SI の H の間を見ず、SO の立上りで替える簡略）。
// - SI の立上りで、満杯でなければ D を入口に取る。語は SI が H の間は入口に留まり（IR は L。図 3）、SI↓ の後に出口へ
//   送られる。満杯のときの SI は捨てる。
// - SO の立上りで先頭の語を渡して OR を下げ、立下りで次の語を出す（図 7）。Q は先頭の語。空なら最後に出した語。
//   空のときに上げた SO は何もしない。
// - 扱わないもの [V]：通り抜け（tPT。語は SI↓ ですぐ出口に見える。エミュレータと同じ）と遅れ（tIRL・tIRH・tORL・
//   tORH）。H のままの SI・SO が、空きや語が着いたときに効くこと（図 4・図 9）。着くのは tPT の後で、本機のパルス
//   （62.5〜200 ns）の間には着かないとみる。
// - MR（L）で空にする。リセットの後の Q は資料にないので 0 [V]。
module mmi_67401 (
    input  wire       mrn,
    input  wire       si,
    input  wire       so,
    input  wire [3:0] d,
    output wire [3:0] q,
    output wire       ir,
    output wire       or_
);
    reg [3:0] mem [0:63];
    reg [6:0] wp = 7'd0;     // 書いた語の数（128 で回る。差が中の語の数。入口の語を含む）
    reg [6:0] rp = 7'd0;
    reg [3:0] last = 4'h0;
    reg take = 1'b0;         // SO の立上りで語があった
    reg lp = 1'b0;           // 最後の SI↑ で語を取った
    wire held = si & lp;     // SI が H の間、入口に留まる語
    wire [6:0] count = wp - rp;
    wire [6:0] avail = count - {6'd0, held};    // 出口の側に着いた語の数
    assign ir = (count != 7'd64) & ~held;
    assign or_ = (avail != 7'd0) & ~so;
    assign q = (avail != 7'd0) ? mem[rp[5:0]] : last;
    always @(posedge si or negedge mrn)
        if (~mrn) begin
            wp <= 7'd0;
            lp <= 1'b0;
        end else begin
            lp <= count != 7'd64;
            if (count != 7'd64) begin
                mem[wp[5:0]] <= d;
                wp <= wp + 7'd1;
            end
        end
    always @(posedge so or negedge mrn)
        if (~mrn) take <= 1'b0;
        else take <= avail != 7'd0;
    always @(negedge so or negedge mrn)
        if (~mrn) begin
            rp <= 7'd0;
            last <= 4'h0;
        end else if (take) begin
            last <= mem[rp[5:0]];
            rp <= rp + 7'd1;
        end
endmodule

// 74S08：4 個の 2 入力の AND。
module ttl_74s08 (
    input  wire [3:0] a,
    input  wire [3:0] b,
    output wire [3:0] y
);
    assign y = a & b;
endmodule

// HM6168H-55：4K×4 の SRAM（/OE なし。DSP 子基板のプログラム RAM。dspboard.md §03）。/CS が Low で /WE が High なら
// 語 A を出す。/CS と /WE が Low の間は書込みで、終わり（/WE か /CS が戻る時）の D を書く。書込みの間に番地が変わる
// ことを errors に数える。電源投入の中身は 0（エミュレータと同じ）。中身は試験台が mem に入れてよい。
module hm6168 (
    input  wire [11:0] a,
    inout  wire [3:0]  d,
    input  wire        csn,
    input  wire        wen
);
`ifdef SYNTHESIS
    assign d = 4'hz;
`else
    reg [3:0] mem [0:4095];
    integer i;
    initial for (i = 0; i < 4096; i = i + 1) mem[i] = 4'h0;
    wire w = ~csn & ~wen;
    assign d = (~csn & wen) ? mem[a] : 4'hz;

    integer errors = 0;
    reg inw = 1'b0;
    reg [11:0] wa = 12'h0;
    reg [3:0] wd = 4'h0;
    always @(w or a or d)
        if (w === 1'b1) begin
            if (!inw) begin
                inw = 1'b1;
                wa = a;
            end else if (a !== wa) begin
                errors = errors + 1;
                $display("HM6168：書込みの間に番地が変わった（%0.1f）", $realtime);
            end
            wd = d;
        end else if (inw) begin
            inw = 1'b0;
            mem[wa] = wd;
        end
`endif
endmodule

`undef HB_DLY
`default_nettype wire
