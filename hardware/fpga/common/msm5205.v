// SPDX-License-Identifier: CERN-OHL-P-2.0
// OKI MSM5205（ADPCM の復号）。エミュレータ chips/src/msm5205.rs に合わせる（台帳 docs/parts/MSM5205.md）。
// - ce の 1 回が発振（384 kHz）の 1 クロック（tick の 1 回）。
// - V̄C̄K̄ はデューティ 50%。立下りから 6 クロック後に D3〜D0 を取り込む（§3.2）。
// - 予測値は 12 bit で、あふれたら回り込む（本機の標準。§4.4）。RESET は取込みの時点で見る。
// - 取込みの次の周期に予測値とステップを計算する（ce の間隔は 1 周期よりずっと長い。1 周期では 48 MHz に届きにくい）。
// - S1＝S2＝H（V̄C̄K̄ が入力になる Bend のモード）では内部の分周が止まり、V̄C̄K̄ は動かない（外の入力は持たない）。
// - 4B ピンは H（4-bit）に固定。
// rate の変更（S1・S2）は ce と同じ周期に来てもよい：その tick は新しい rate で数える（エミュレータは set_rate_pins
// を tick より先に呼んだのと同じ）。
`default_nettype none

module msm5205 (
    input  wire        clk,
    input  wire        ce,          // 384 kHz の立上り
    input  wire        set_rate,    // この周期に S1・S2 を変える（ce より先に効く）
    input  wire        s1,
    input  wire        s2,
    input  wire        reset,       // RESET のピン（取込みの時点のレベル）
    input  wire [3:0]  data,        // D3〜D0
    output reg         vck = 1'b1,
    output wire        vck_next,    // この周期の縁の後の V̄C̄K̄
    output wire        rise,        // この周期の ce で V̄C̄K̄ が H になる
    output wire        fall,        // この周期の ce で V̄C̄K̄ が L になる
    output reg  signed [11:0] signal = 12'sd0,
    output reg  [5:0]  step = 6'd0
);
    // 分周（0 は Slave）
    reg r_s1 = 1'b1, r_s2 = 1'b0;   // 電源投入時は 8 kHz（H・L）
    wire n_s1 = set_rate ? s1 : r_s1;
    wire n_s2 = set_rate ? s2 : r_s2;
    wire [6:0] div = (n_s1 && n_s2) ? 7'd0 : n_s1 ? 7'd48 : n_s2 ? 7'd64 : 7'd96;
    reg [6:0] phase = 7'd0;
    // set_rate_pins：周期の中の位置を保ち、新しい周期を超えていれば 0 から
    wire [6:0] ph0 = (set_rate && div != 0 && phase >= div) ? 7'd0 : phase;
    wire [6:0] ph1 = (ph0 + 7'd1 >= div) ? 7'd0 : ph0 + 7'd1;
    assign rise = ce && div != 0 && ph1 == 7'd0 && !vck;
    assign fall = ce && div != 0 && !(ph1 == 7'd0 && !vck) && ph1 == {1'b0, div[6:1]} && vck;
    assign vck_next = rise || (vck && !fall);
    reg [2:0] cap = 3'd0;           // 取込みまでの残り（0 は待っていない）

    // ステップ値 floor(16 × 1.1^i)
    reg [10:0] st;
    always @* begin
        case (step)
            6'd0: st = 11'd16;   6'd1: st = 11'd17;   6'd2: st = 11'd19;   6'd3: st = 11'd21;
            6'd4: st = 11'd23;   6'd5: st = 11'd25;   6'd6: st = 11'd28;   6'd7: st = 11'd31;
            6'd8: st = 11'd34;   6'd9: st = 11'd37;   6'd10: st = 11'd41;  6'd11: st = 11'd45;
            6'd12: st = 11'd50;  6'd13: st = 11'd55;  6'd14: st = 11'd60;  6'd15: st = 11'd66;
            6'd16: st = 11'd73;  6'd17: st = 11'd80;  6'd18: st = 11'd88;  6'd19: st = 11'd97;
            6'd20: st = 11'd107; 6'd21: st = 11'd118; 6'd22: st = 11'd130; 6'd23: st = 11'd143;
            6'd24: st = 11'd157; 6'd25: st = 11'd173; 6'd26: st = 11'd190; 6'd27: st = 11'd209;
            6'd28: st = 11'd230; 6'd29: st = 11'd253; 6'd30: st = 11'd279; 6'd31: st = 11'd307;
            6'd32: st = 11'd337; 6'd33: st = 11'd371; 6'd34: st = 11'd408; 6'd35: st = 11'd449;
            6'd36: st = 11'd494; 6'd37: st = 11'd544; 6'd38: st = 11'd598; 6'd39: st = 11'd658;
            6'd40: st = 11'd724; 6'd41: st = 11'd796; 6'd42: st = 11'd876; 6'd43: st = 11'd963;
            6'd44: st = 11'd1060; 6'd45: st = 11'd1166; 6'd46: st = 11'd1282; 6'd47: st = 11'd1411;
            default: st = 11'd1552;
        endcase
    end
    reg take = 1'b0, d_rst = 1'b0;  // 前の周期に取り込んだ RESET と D3〜D0
    reg [3:0] d = 4'd0;
    // 差分 Δ = ±(s×B2 + ⌊s/2⌋×B1 + ⌊s/4⌋×B0 + ⌊s/8⌋)
    wire [12:0] mag = {2'd0, st[10:3]} + (d[2] ? {2'd0, st} : 13'd0) + (d[1] ? {3'd0, st[10:1]} : 13'd0) +
                      (d[0] ? {4'd0, st[10:2]} : 13'd0);
    wire signed [13:0] x = $signed({{2{signal[11]}}, signal}) + (d[3] ? -$signed({1'b0, mag}) : $signed({1'b0, mag}));
    // ステップ番号の増減：大きさ 0〜3 は −1、4〜7 は +2・4・6・8
    wire signed [7:0] sh = d[2] ? $signed({4'd0, d[1:0], 1'b0} + 8'sd2) : -8'sd1;
    wire signed [7:0] s2n = $signed({2'd0, step}) + sh;
    wire [5:0] step_n = s2n < 0 ? 6'd0 : s2n > 48 ? 6'd48 : s2n[5:0];

    always @(posedge clk) begin
        if (set_rate) begin
            r_s1 <= s1; r_s2 <= s2;
        end
        if (set_rate || ce) phase <= (ce && div != 0) ? ph1 : ph0;
        take <= ce && cap == 3'd1;
        if (ce) begin
            d <= data;
            d_rst <= reset;
        end
        if (take) begin
            signal <= d_rst ? 12'sd0 : x[11:0];
            step <= d_rst ? 6'd0 : step_n;
        end
        if (ce) begin
            if (rise) vck <= 1'b1;
            else if (fall) vck <= 1'b0;
            cap <= fall ? 3'd6 : (cap != 3'd0) ? cap - 3'd1 : 3'd0;
        end
    end
endmodule

`default_nettype wire
