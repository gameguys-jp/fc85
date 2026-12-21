// SPDX-License-Identifier: CERN-OHL-P-2.0
// DVI の出力を HDMI にして、2 チャネル 48 kHz の L-PCM の音を載せる（DR-250）。符号器（tmds_encoder.v）の前と後に
// 置く：preamble の制御の語（c1・c2）を符号器 1・2 に渡し、ガードバンドとデータアイランドの間は、符号器の出力を
// この module の 10 bit の語で置き換える（ovr）。入力の位置と同期は符号器に入る段のもので、出力の語は符号器の
// 出力と同じ 1 周期後。
//
// 置き方（HDMI 1.4 の 5.2。hdl-util/hdmi（MIT）の作りを参考に、ここで書いた）：
// - 見える幅の後、制御 4 → データアイランドの preamble 8（CTL0＝1、CTL2＝1）→ ガード 2 → パケット NPK 個（各 32）
//   → ガード 2。次の行に画素があれば、行の最後の 10 画素に映像の preamble 8（CTL0＝1）とガード 2。
// - パケットの 1 つ目は音の標本（たまった分を 4 つまで。なければ空）、2 つ目は行 0 で AVI InfoFrame、行 1 で
//   Audio InfoFrame、ほかの行は、CTS の周期（約 1 ms）が終わった後の最初の行で Audio Clock Regeneration（N＝6144。
//   CTS は 74166.67 なので、周期を 74167、74167、74166 と回し、終わった周期の長さを送る。画素クロックと 48 kHz は
//   同じ水晶から作る）。それ以外は空のパケット。
// - データアイランドの線 0 の 4 bit は {1, ヘッダの bit, VSYNC, HSYNC}（bit 3 を常に 1 にするのは hdl-util と同じ。
//   規格の読み方は確かめていない [V]）。線 1・2 は 4 つのサブパケットの偶数・奇数の bit。BCH の ECC は
//   ecc' ＝ (ecc >> 1) ^ ((ecc[0] ^ b) ? 8'h83 : 0) を下位の bit から。
// - 画素の値は全域（0〜255）なので、AVI InfoFrame の Q を全域にする。
`default_nettype none

module hdmi_island #(
    parameter [10:0] HA = 11'd1280,         // 見える幅
    parameter [10:0] HT = 11'd1649,         // 一行の最後の画素
    parameter [10:0] VA = 11'd720,          // 見える行の数
    parameter [10:0] VT = 11'd749,          // 最後の行
    parameter [7:0]  VIC = 8'd4,
    parameter [19:0] N = 20'd6144,
    parameter [19:0] CTS_HI = 20'd74167,
    parameter [19:0] CTS_LO = 20'd74166
) (
    input  wire        clk,                 // 画素クロック
    input  wire [10:0] hx,
    input  wire [10:0] vy,
    input  wire        hs,                  // 同期（そのままの値）
    input  wire        vs,
    input  wire        a_stb,               // 音の標本（1 周期）
    input  wire [15:0] a_l,
    input  wire [15:0] a_r,
    output wire [1:0]  c1,                  // 符号器 1 の制御の語 {CTL1, CTL0}
    output wire [1:0]  c2,                  // 符号器 2 の制御の語 {CTL3, CTL2}
    output reg         ovr = 1'b0,          // 次の周期は s0〜s2 で置き換える
    output reg  [9:0]  s0 = 10'd0,
    output reg  [9:0]  s1 = 10'd0,
    output reg  [9:0]  s2 = 10'd0
);
    localparam integer NPK = 2;
    localparam [10:0] DI_PRE = HA + 11'd4;
    localparam [10:0] DI_GB = HA + 11'd12;
    localparam [10:0] DI_P = HA + 11'd14;
    localparam [10:0] DI_END = DI_P + 11'd32 * NPK;

    // --- 区間 ---
    wire next_active = (vy == VT) || (vy < VA - 11'd1);
    wire in_vpre = next_active && hx >= HT - 11'd9 && hx < HT - 11'd1;
    wire in_vgb = next_active && hx >= HT - 11'd1;
    wire in_dpre = hx >= DI_PRE && hx < DI_GB;
    wire in_dgb = (hx >= DI_GB && hx < DI_P) || (hx >= DI_END && hx < DI_END + 11'd2);
    wire in_di = hx >= DI_P && hx < DI_END;
    wire [10:0] dp = hx - DI_P;
    wire [4:0] pc = dp[4:0];                // パケットの中の画素
    assign c1 = (in_vpre || in_dpre) ? 2'b01 : 2'b00;
    assign c2 = in_dpre ? 2'b01 : 2'b00;

    function [9:0] terc4(input [3:0] d);
        case (d)
            4'h0: terc4 = 10'b1010011100; 4'h1: terc4 = 10'b1001100011;
            4'h2: terc4 = 10'b1011100100; 4'h3: terc4 = 10'b1011100010;
            4'h4: terc4 = 10'b0101110001; 4'h5: terc4 = 10'b0100011110;
            4'h6: terc4 = 10'b0110001110; 4'h7: terc4 = 10'b0100111100;
            4'h8: terc4 = 10'b1011001100; 4'h9: terc4 = 10'b0100111001;
            4'hA: terc4 = 10'b0110011100; 4'hB: terc4 = 10'b1011000110;
            4'hC: terc4 = 10'b1010001110; 4'hD: terc4 = 10'b1001110001;
            4'hE: terc4 = 10'b0101100011; default: terc4 = 10'b1011000011;
        endcase
    endfunction

    function [7:0] bch(input [7:0] e, input b);
        bch = (e >> 1) ^ ((e[0] ^ b) ? 8'h83 : 8'h00);
    endfunction

    // --- 音の標本の溜め（4 つ） ---
    reg [31:0] abuf [0:3];
    reg [1:0] wr = 0, rd = 0;
    reg [2:0] cnt = 0;
    reg [7:0] fidx = 0;                     // IEC 60958 のフレームの番号（0〜191）
    wire [2:0] k = cnt;                     // 今のパケットに入れる数（多くても 4）
    wire [3:0] sp = (k >= 3'd4) ? 4'hF : (4'h1 << k) - 4'h1;

    // チャネルの状態の bit（民生、L-PCM、コピー可、48 kHz、16 bit。L はチャネル 1、R は 2）
    function cs_bit(input [7:0] f, input right);
        cs_bit = f == 8'd2 || f == (right ? 8'd21 : 8'd20) || f == 8'd25 || f == 8'd33;
    endfunction
    function [7:0] fadd(input [7:0] f, input [2:0] j);
        fadd = (f + j >= 8'd192) ? f + j - 8'd192 : f + j;
    endfunction
    function [55:0] asub(input [31:0] lr, input [7:0] f);
        reg [23:0] l, r;
        reg cl, cr;
        begin
            l = {lr[31:16], 8'h00};
            r = {lr[15:0], 8'h00};
            cl = cs_bit(f, 1'b0);
            cr = cs_bit(f, 1'b1);
            asub = {^r ^ cr, cr, 1'b0, 1'b0, ^l ^ cl, cl, 1'b0, 1'b0, r, l};
        end
    endfunction

    wire [7:0] f0 = fidx, f1 = fadd(fidx, 3'd1), f2 = fadd(fidx, 3'd2), f3 = fadd(fidx, 3'd3);
    wire [1:0] rd1 = rd + 2'd1, rd2 = rd + 2'd2, rd3 = rd + 2'd3;
    wire [55:0] as0 = sp[0] ? asub(abuf[rd], f0) : 56'd0;
    wire [55:0] as1 = sp[1] ? asub(abuf[rd1], f1) : 56'd0;
    wire [55:0] as2 = sp[2] ? asub(abuf[rd2], f2) : 56'd0;
    wire [55:0] as3 = sp[3] ? asub(abuf[rd3], f3) : 56'd0;
    wire [3:0] bflag = {sp[3] && f3 == 0, sp[2] && f2 == 0, sp[1] && f1 == 0, sp[0] && f0 == 0};
    wire [23:0] as_hdr = (k == 0) ? 24'd0 : {bflag, 4'h0, 4'h0, sp, 8'h02};

    // --- InfoFrame と ACR ---
    localparam [7:0] AVI_CK = 8'd0 - (8'h82 + 8'h02 + 8'h0D + 8'h08 + 8'h88 + VIC);
    localparam [23:0] AVI_HDR = {8'h0D, 8'h02, 8'h82};
    localparam [55:0] AVI_PB0 = {8'h00, 8'h00, VIC, 8'h88, 8'h08, 8'h00, AVI_CK};   // RGB、全域、IT
    localparam [7:0] AIF_CK = 8'd0 - (8'h84 + 8'h01 + 8'h0A + 8'h01);
    localparam [23:0] AIF_HDR = {8'h0A, 8'h01, 8'h84};
    localparam [55:0] AIF_PB0 = {8'h00, 8'h00, 8'h00, 8'h00, 8'h00, 8'h01, AIF_CK};  // 2 チャネル
    // CTS の周期を数える（74167、74167、74166 の順）。終わった周期の長さを cts に残し、acr_due を立てる
    reg [1:0] cts_n = 0;
    reg [16:0] cts_cnt = 0;
    reg [19:0] cts = CTS_HI;
    reg acr_due = 1'b0;
    wire [19:0] cts_len = (cts_n == 2'd2) ? CTS_LO : CTS_HI;
    wire cts_end = cts_cnt == cts_len[16:0] - 17'd1;
    wire [55:0] acr_sub = {N[7:0], N[15:8], 4'h0, N[19:16], cts[7:0], cts[15:8], 4'h0, cts[19:16], 8'h00};
    wire send_acr = acr_due && vy != 11'd0 && vy != 11'd1;

    // --- 送るパケット（ヘッダとサブパケットを下位の bit から押し出す） ---
    reg [23:0] hdr = 0;
    reg [55:0] sub0 = 0, sub1 = 0, sub2 = 0, sub3 = 0;
    reg [7:0] hecc = 0, e0 = 0, e1 = 0, e2 = 0, e3 = 0;
    wire load0 = hx == DI_P - 11'd1;            // 1 つ目のパケット（音の標本）
    wire load1 = hx == DI_P + 11'd31;           // 2 つ目
    wire take = load0 && k != 0;

    always @(posedge clk) begin
        // 溜め
        if (a_stb && cnt != 3'd4) begin
            abuf[wr] <= {a_l, a_r};
            wr <= wr + 2'd1;
        end
        cnt <= cnt + ((a_stb && cnt != 3'd4) ? 3'd1 : 3'd0) - (take ? k : 3'd0);
        if (take) begin
            rd <= rd + k[1:0];
            fidx <= fadd(fidx, k);
        end

        // CTS の周期
        if (cts_end) begin
            cts_cnt <= 0;
            cts <= cts_len;
            cts_n <= (cts_n == 2'd2) ? 2'd0 : cts_n + 2'd1;
        end else begin
            cts_cnt <= cts_cnt + 17'd1;
        end
        if (cts_end) acr_due <= 1'b1;
        else if (load1 && send_acr) acr_due <= 1'b0;

        if (load0) begin
            hdr <= as_hdr;
            {sub3, sub2, sub1, sub0} <= {as3, as2, as1, as0};
            {hecc, e0, e1, e2, e3} <= 40'd0;
        end else if (load1) begin
            {hecc, e0, e1, e2, e3} <= 40'd0;
            if (vy == 11'd0) begin
                hdr <= AVI_HDR;
                {sub3, sub2, sub1, sub0} <= {56'd0, 56'd0, 56'd0, AVI_PB0};
            end else if (vy == 11'd1) begin
                hdr <= AIF_HDR;
                {sub3, sub2, sub1, sub0} <= {56'd0, 56'd0, 56'd0, AIF_PB0};
            end else if (send_acr) begin
                hdr <= 24'h000001;
                {sub3, sub2, sub1, sub0} <= {acr_sub, acr_sub, acr_sub, acr_sub};
            end else begin
                hdr <= 24'h000000;
                {sub3, sub2, sub1, sub0} <= 224'd0;
            end
        end else if (in_di) begin
            if (pc < 5'd24) begin
                hecc <= bch(hecc, hdr[0]);
                hdr <= hdr >> 1;
            end else begin
                hecc <= hecc >> 1;
            end
            if (pc < 5'd28) begin
                e0 <= bch(bch(e0, sub0[0]), sub0[1]); sub0 <= sub0 >> 2;
                e1 <= bch(bch(e1, sub1[0]), sub1[1]); sub1 <= sub1 >> 2;
                e2 <= bch(bch(e2, sub2[0]), sub2[1]); sub2 <= sub2 >> 2;
                e3 <= bch(bch(e3, sub3[0]), sub3[1]); sub3 <= sub3 >> 2;
            end else begin
                e0 <= e0 >> 2; e1 <= e1 >> 2; e2 <= e2 >> 2; e3 <= e3 >> 2;
            end
        end

        // 出力の語
        ovr <= in_vgb || in_dgb || in_di;
        if (in_vgb) begin
            s0 <= 10'b1011001100;
            s1 <= 10'b0100110011;
            s2 <= 10'b1011001100;
        end else if (in_dgb) begin
            s0 <= terc4({2'b11, vs, hs});
            s1 <= 10'b0100110011;
            s2 <= 10'b0100110011;
        end else begin
            s0 <= terc4({1'b1, (pc < 5'd24) ? hdr[0] : hecc[0], vs, hs});
            s1 <= terc4(pc < 5'd28 ? {sub3[0], sub2[0], sub1[0], sub0[0]} : {e3[0], e2[0], e1[0], e0[0]});
            s2 <= terc4(pc < 5'd28 ? {sub3[1], sub2[1], sub1[1], sub0[1]} : {e3[1], e2[1], e1[1], e0[1]});
        end
    end
endmodule

`default_nettype wire
