// SPDX-License-Identifier: CERN-OHL-P-2.0
// NTSC のコンポジット信号を作る。262 ライン（ノンインタレース）、1 ラインは色副搬送波の 227.5 周期ちょうど。
// 時計は何 MHz でもよい（INC＝2^32×fsc÷時計、PXI＝2^20×512÷51.2 µs÷時計）。ラインの中の位置 h を副搬送波の周期で数えるので、
// 色の位相は h の小数部とラインの偶奇から出る。
// 画素は 1 ライン 512、画面 240 行。px を出してから 2 周期後に y・u・v を受ける。y は 0〜255 が 0〜100 IRE、u・v は
// 204×U、204×V（U＝0.492(B−Y)、V＝0.877(R−Y)。符号付き）。
// 出力 dens は、1 本のピンの「1」の割合（65536 が 100 %）：同期の底が base×256、1 IRE が 2.55×gain。
// line_go はラインの頭の 1 周期で、row_v が 1 なら、次のラインに出す行 row を用意してもらう。
`default_nettype none

module ntsc_enc #(
    parameter [31:0] INC = 32'h245D16F8,
    parameter [19:0] PXI = 20'd416102,
    parameter [8:0] LINES = 9'd262,
    parameter [8:0] TOP = 9'd18                 // 同期の頭から画面の 1 行目まで
) (
    input  wire        clk,
    input  wire [7:0]  gain,
    input  wire [7:0]  base,
    output reg         field_go = 1'b0,
    output reg         line_go = 1'b0,
    output reg         row_v = 1'b0,
    output reg  [7:0]  row = 8'd0,
    output wire        cur,                     // いま出している行の偶奇
    output wire [8:0]  px,
    input  wire [7:0]  y,
    input  wire signed [7:0] u,
    input  wire signed [7:0] v,
    output reg  [15:0] dens = 16'd0
);
    // 位置：h の [39:32] が周期、[31:0] が小数。1 ラインは 227.5 周期
    reg [39:0] h = 40'd0;
    reg [8:0] ln = 9'd0;
    reg odd = 1'b0;
    // 次に折り返すかは 1 周期前に決めておく（h に INC を 2 回足すと 1 ラインに届くか。折り返した次は届かない）
    localparam [39:0] LEN = {8'd227, 32'h8000_0000};
    localparam [39:0] NEAR = LEN - {7'd0, INC, 1'b0};
    localparam [39:0] BACK = {8'd0, INC} - LEN;
    reg wrap = 1'b0;
    wire last = ln == LINES - 9'd1;
    wire [8:0] nrow = ln + 9'd2 - TOP;          // 次のラインに出す行（ラインの頭で見る）
    always @(posedge clk) begin
        wrap <= !wrap && h >= NEAR;
        h <= h + (wrap ? BACK : {8'd0, INC});
        line_go <= wrap;
        field_go <= wrap && last;
        if (wrap) begin
            ln <= last ? 9'd0 : ln + 9'd1;
            odd <= !odd;
            row_v <= !nrow[8] && nrow < 9'd240;
            row <= nrow[7:0];
        end
    end
    reg lact = 1'b0, vs = 1'b0, lb = 1'b0;
    wire [8:0] r = ln - TOP;
    always @(posedge clk) begin
        lact <= !r[8] && r < 9'd240;
        vs <= ln < 9'd3;
        lb <= ln >= 9'd6;
    end
    assign cur = r[0];

    // 段 1：同期、バースト、画面の印と、色の位相、画素の番号
    wire [15:0] hc = h[39:24];                  // 1/256 周期（1.09 ns）
    reg s1 = 0, b1 = 0, a1 = 0;
    reg [7:0] p1 = 0;
    reg [29:0] pa = 0;
    always @(posedge clk) begin
        s1 <= hc < (vs ? 16'd53934 : 16'd4306);
        b1 <= lb && hc >= 16'd4857 && hc < 16'd7161;
        a1 <= lact && hc >= 16'd8980 && hc < 16'd55897;
        p1 <= {h[31] ^ odd, h[30:24]};
        if (!a1) pa <= 30'd0;
        else if (!pa[29]) pa <= pa + {10'd0, PXI};
    end
    assign px = pa[28:20];

    function [6:0] qs(input [6:0] i);
        case (i)
            7'd0: qs = 7'd0;
            7'd1: qs = 7'd3;
            7'd2: qs = 7'd6;
            7'd3: qs = 7'd9;
            7'd4: qs = 7'd12;
            7'd5: qs = 7'd16;
            7'd6: qs = 7'd19;
            7'd7: qs = 7'd22;
            7'd8: qs = 7'd25;
            7'd9: qs = 7'd28;
            7'd10: qs = 7'd31;
            7'd11: qs = 7'd34;
            7'd12: qs = 7'd37;
            7'd13: qs = 7'd40;
            7'd14: qs = 7'd43;
            7'd15: qs = 7'd46;
            7'd16: qs = 7'd49;
            7'd17: qs = 7'd51;
            7'd18: qs = 7'd54;
            7'd19: qs = 7'd57;
            7'd20: qs = 7'd60;
            7'd21: qs = 7'd63;
            7'd22: qs = 7'd65;
            7'd23: qs = 7'd68;
            7'd24: qs = 7'd71;
            7'd25: qs = 7'd73;
            7'd26: qs = 7'd76;
            7'd27: qs = 7'd78;
            7'd28: qs = 7'd81;
            7'd29: qs = 7'd83;
            7'd30: qs = 7'd85;
            7'd31: qs = 7'd88;
            7'd32: qs = 7'd90;
            7'd33: qs = 7'd92;
            7'd34: qs = 7'd94;
            7'd35: qs = 7'd96;
            7'd36: qs = 7'd98;
            7'd37: qs = 7'd100;
            7'd38: qs = 7'd102;
            7'd39: qs = 7'd104;
            7'd40: qs = 7'd106;
            7'd41: qs = 7'd107;
            7'd42: qs = 7'd109;
            7'd43: qs = 7'd111;
            7'd44: qs = 7'd112;
            7'd45: qs = 7'd113;
            7'd46: qs = 7'd115;
            7'd47: qs = 7'd116;
            7'd48: qs = 7'd117;
            7'd49: qs = 7'd118;
            7'd50: qs = 7'd120;
            7'd51: qs = 7'd121;
            7'd52: qs = 7'd122;
            7'd53: qs = 7'd122;
            7'd54: qs = 7'd123;
            7'd55: qs = 7'd124;
            7'd56: qs = 7'd125;
            7'd57: qs = 7'd125;
            7'd58: qs = 7'd126;
            7'd59: qs = 7'd126;
            7'd60: qs = 7'd126;
            7'd61: qs = 7'd127;
            7'd62: qs = 7'd127;
            7'd63: qs = 7'd127;
            default: qs = 7'd127;
        endcase
    endfunction
    function signed [7:0] sn(input [7:0] p);
        reg [6:0] m;
        begin
            m = qs(p[6] ? 7'd64 - {1'b0, p[5:0]} : {1'b0, p[5:0]});
            sn = p[7] ? -$signed({1'b0, m}) : $signed({1'b0, m});
        end
    endfunction
    // 段 2・3：正弦と余弦。印は y・u・v が着く段 3 まで送る
    reg signed [7:0] sa2 = 0, ca2 = 0, sa3 = 0, ca3 = 0;
    reg s2 = 0, b2 = 0, a2 = 0, s3 = 0, b3 = 0, a3 = 0;
    // 段 4：積、段 5：和、段 6：高さ、段 7・8：割合
    wire signed [7:0] um = b3 ? -8'sd41 : a3 ? u : 8'sd0;   // バーストは −U の向きに 20 IRE
    wire signed [7:0] vm = (a3 && !b3) ? v : 8'sd0;
    reg signed [15:0] pu = 0, pv = 0;
    reg [7:0] y4 = 0, y5 = 0;
    reg s4 = 0, s5 = 0;
    reg signed [16:0] ch = 0;
    wire signed [16:0] cq = ch >>> 2;
    wire signed [17:0] cs = ch + cq;                        // 1.25 倍
    wire signed [10:0] ck = cs[17:7];
    reg signed [11:0] lv = 0;
    wire [9:0] lp = lv[11] ? 10'd0 : lv[9:0];
    reg [17:0] dm = 0;
    wire [18:0] ds = {1'b0, dm} + {3'd0, base, 8'd0};
    always @(posedge clk) begin
        sa2 <= sn(p1); ca2 <= sn(p1 + 8'd64);
        {s2, b2, a2} <= {s1, b1, a1};
        sa3 <= sa2; ca3 <= ca2;
        {s3, b3, a3} <= {s2, b2, a2 && !pa[29]};
        pu <= um * sa3; pv <= vm * ca3;
        y4 <= a3 ? y : 8'd0; s4 <= s3;
        ch <= pu + pv; y5 <= y4; s5 <= s4;
        lv <= s5 ? 12'sd0 : $signed({4'd0, y5}) + 12'sd102 + ck;
        dm <= lp * gain;
        dens <= (ds[18:16] != 3'd0) ? 16'hFFFF : ds[15:0];
    end
endmodule

// 割合 d の 1 次のパルス密度変調。1 周期に 10 個の枠（OSER10 の D0〜9、q[0] が先）があり、1 bit を 2＋mode 個ずつ並べる
// （mode 0〜3 で、枠の速さの 1/2、1/3、1/4、1/5）。速いほど雑音が高い周波数へ逃げるが、ピンの立ち上がりと立ち下がりが追いつかない
// と、割合と電圧の関係が曲がる。途中の和 acc＋k×d を並べて作り、整数部が進んだ所を 1 にするので、速い時計はいらない。
module ntsc_pdm (
    input  wire        clk,
    input  wire [1:0]  mode,
    input  wire [15:0] d,
    output reg  [9:0]  q = 10'd0
);
    reg [16:0] kd [1:5];
    reg [15:0] acc = 16'd0;
    wire [5:0] c;
    wire [16:0] s [1:5];
    assign c[0] = 1'b0;
    genvar k;
    generate
        for (k = 1; k <= 5; k = k + 1) begin : g
            initial kd[k] = 17'd0;
            always @(posedge clk) kd[k] <= k * d;
            assign s[k] = {1'b0, acc} + kd[k];
            assign c[k] = s[k][16];
        end
    endgenerate

    // 段 1：この周期に始まる bit を作る。周期をまたぐ bit があるので、1/3 は 3 周期で 4＋3＋3、1/4 は 2 周期で 3＋2 bit
    reg [1:0] m = 2'd0, ph = 2'd0, m1 = 2'd0, p1 = 2'd0;
    reg [4:0] b = 5'd0;
    wire [1:0] pn = (m != mode) ? 2'd0 : (m == 2'd1) ? (ph == 2'd2 ? 2'd0 : ph + 2'd1) : (m == 2'd2) ? {1'b0, !ph[0]} : 2'd0;
    always @(posedge clk) begin
        m <= mode;
        ph <= pn;
        b <= c[5:1] ^ c[4:0];
        m1 <= m;
        p1 <= ph;
        case (m)
            2'd0: acc <= s[5][15:0];
            2'd1: acc <= ph == 2'd0 ? s[4][15:0] : s[3][15:0];
            2'd2: acc <= ph == 2'd0 ? s[3][15:0] : s[2][15:0];
            2'd3: acc <= s[2][15:0];
        endcase
    end
    // 段 2：並べる。sv は前の周期から続く bit
    reg sv = 1'b0;
    always @(posedge clk) begin
        sv <= (m1 == 2'd1 && p1 == 2'd0) ? b[3] : b[2];
        case ({m1, p1})
            4'b01_00: q <= {b[3], {3{b[2]}}, {3{b[1]}}, {3{b[0]}}};
            4'b01_01: q <= {{2{b[2]}}, {3{b[1]}}, {3{b[0]}}, {2{sv}}};
            4'b01_10: q <= {{3{b[2]}}, {3{b[1]}}, {3{b[0]}}, sv};
            4'b10_00: q <= {{2{b[2]}}, {4{b[1]}}, {4{b[0]}}};
            4'b10_01: q <= {{4{b[1]}}, {4{b[0]}}, {2{sv}}};
            4'b11_00: q <= {{5{b[1]}}, {5{b[0]}}};
            default: q <= {{2{b[4]}}, {2{b[3]}}, {2{b[2]}}, {2{b[1]}}, {2{b[0]}}};
        endcase
    end
endmodule

`default_nettype wire
