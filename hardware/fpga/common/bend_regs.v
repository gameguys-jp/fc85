// SPDX-License-Identifier: CERN-OHL-P-2.0
// ベンドの設定（仕様書 §11 のベンド点のうち、板の中で要るもの）と、共有の ROM への書込みを、外（PC。common/pcie_ctl.v）の
// 時計から 1 台の時計に順に受ける。1 台に 1 つ置く。語は {番地 4 bit, 値 32 bit} で、16 個まで列にためる（1 台の時計が
// 外の記憶を待って止まる間もためておく）。
//
//   0 DOC の E の半周期（時刻の単位 1/15.12 GHz。CLK 4 つ。8 MHz で 7,560。24 bit。5,040＝12 MHz より短くしない）
//   1 MSM5205 の発振の周期（同じ単位。384 kHz で 39,375。20 bit）
//   2 bit 0 DOC の SIG+ だけの配線（sig one）、bit 1・2 DSP の入力の FIFO の OR を 1・0 に固定（fifo dsp_in empty=…）、
//     bit 3 音量を ES5503 の特性で数える（doc_level.v。LINE OUT の音にするとき。DR-274）
//   3 bit 15-0 DOC の CA3〜CA0 の線（docca）   4 bit 19-0 MSM5205 の RESET・D3〜D0 の線（adpcm）
//   5 DOC の A7〜A0 の線（docbus）   6 DOC の A15/D7〜A8/D0 の線（docbus）
//   7・8・9 文字 ROM の A5〜A0・A11〜A6・A14〜A12 の線（char。1 本 5 bit）   10 文字 ROM の D7〜D0 の線
//   15 共有の ROM に書く：{文字 ROM か, 番地 15 bit, 値 16 bit}（文字 ROM の値は下 8 bit。1 台目の列だけが使う）
//
// 線の表し方：受け手のピン k に来るものを 4 bit で k の順に並べる。0〜7 は同じバスの線の番号、8 は GND、9 は +5 V、
// 10 は浮かせ。文字 ROM の番地は 5 bit で、0〜14 が線、16 GND、17 +5 V、18 浮かせ。エミュレータの bend.rs の
// BusLines・RomLines、doc.rs の DocLines と同じ数え方。浮かせた線の値は 16 bit の LFSR（lf）で決める [P][V]。
`default_nettype none

module bend_regs #(
    parameter [74:0] CH0 = {5'd14, 5'd13, 5'd12, 5'd11, 5'd10, 5'd9, 5'd8, 5'd7, 5'd6, 5'd5, 5'd4, 5'd3, 5'd2,
                            5'd1, 5'd0}
) (
    // 外の側
    input  wire         wclk,
    input  wire         we,
    input  wire [35:0]  wd,
    // 1 台の側
    input  wire         clk,
    output reg  [23:0]  doc_half = 24'd7560,
    output reg  [19:0]  adp_per = 20'd39375,
    output reg          sig_one = 1'b0,
    output reg          sig_level = 1'b0,
    output reg          fifo_or1 = 1'b0,
    output reg          fifo_or0 = 1'b0,
    output reg  [15:0]  ca_map = 16'h3210,
    output reg  [19:0]  adp_map = 20'h43210,
    output reg  [31:0]  a_map = 32'h76543210,
    output reg  [31:0]  ad_map = 32'h76543210,
    output reg  [74:0]  ch_map = CH0,
    output reg  [31:0]  cd_map = 32'h76543210,
    output reg          rom_we = 1'b0,
    output reg  [31:0]  rom_wd = 32'd0,
    output reg  [15:0]  lf = 16'hACE1
);
    wire empty;
    wire [35:0] q;
    afifo #(.W(36), .AW(4)) f (.wclk(wclk), .we(we), .wd(wd), .full(), .rclk(clk), .re(!empty), .rq(q), .empty(empty));
    reg v = 1'b0;
    reg [3:0] a = 4'd0;
    reg [31:0] d = 32'd0;
    always @(posedge clk) begin
        v <= !empty;
        a <= q[35:32];
        d <= q[31:0];
        rom_we <= v && a == 4'd15;
        rom_wd <= d;
        lf <= {1'b0, lf[15:1]} ^ (lf[0] ? 16'hB400 : 16'h0000);
        if (v) case (a)
            4'd0: doc_half <= d[23:0];
            4'd1: adp_per <= d[19:0];
            4'd2: {sig_level, fifo_or0, fifo_or1, sig_one} <= d[3:0];
            4'd3: ca_map <= d[15:0];
            4'd4: adp_map <= d[19:0];
            4'd5: a_map <= d;
            4'd6: ad_map <= d;
            4'd7: ch_map[29:0] <= d[29:0];
            4'd8: ch_map[59:30] <= d[29:0];
            4'd9: ch_map[74:60] <= d[14:0];
            4'd10: cd_map <= d;
            default: ;
        endcase
    end
endmodule

// 8 本までのバスの線のつなぎ替え（1 本 4 bit の表 m。送り手 v、浮かせた線の値 z）。
module pin_map #(
    parameter integer N = 8
) (
    input  wire [4*N-1:0] m,
    input  wire [N-1:0]   v,
    input  wire [N-1:0]   z,
    output wire [N-1:0]   q
);
    wire [7:0] w = v;
    genvar k;
    generate
        for (k = 0; k < N; k = k + 1) begin : g_pin
            wire [3:0] s = m[4 * k +: 4];
            assign q[k] = s[3] ? (s[1] ? z[k] : s[0]) : w[s[2:0]];
        end
    endgenerate
endmodule

// 文字 ROM の番地（1 本 5 bit の表 m）。
module pin_map15 (
    input  wire [74:0] m,
    input  wire [14:0] v,
    input  wire [14:0] z,
    output wire [14:0] q
);
    wire [15:0] w = {1'b0, v};
    genvar k;
    generate
        for (k = 0; k < 15; k = k + 1) begin : g_pin
            wire [4:0] s = m[5 * k +: 5];
            assign q[k] = s[4] ? (s[1] ? z[k] : s[0]) : w[s[3:0]];
        end
    endgenerate
endmodule

`default_nettype wire
