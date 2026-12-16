// SPDX-License-Identifier: CERN-OHL-P-2.0
// fc85 の画面（256×192、4 bit の色番号）と、ラインごとのパレットの写し（16 色×12 bit×192 ライン）を
// ブロック RAM に置き、映像の出力の側（48 MHz）で書き、HDMI の側（画素クロック）で読む。
// パレットは次のラインから効く（registers.toml の PALETTE）ので、ラインの頭の写しを 1 ラインずつ持てば、
// ラインごとにパレットを替える絵もそのまま出る。HDMI のフレームの頻度（59.94 Hz）は fc85（59.92 Hz）と
// 少し違うので、約 50 秒に 1 回、同じフレームを 2 回出す（DR-230 の [O] のうち、フレームを 1 枚ためる案）。
`default_nettype none

module video_fb (
    // 書く側
    input  wire        wclk,
    input  wire        px_we,
    input  wire [7:0]  px_x,
    input  wire [7:0]  px_y,
    input  wire [3:0]  px_idx,
    input  wire        pal_we,
    input  wire [7:0]  pal_line,
    input  wire [3:0]  pal_idx,
    input  wire [11:0] pal_rgb,
    // 読む側（番地を出した次の周期に値）
    input  wire        rclk,
    input  wire [7:0]  rx,
    input  wire [7:0]  ry,
    output reg  [3:0]  r_idx = 0,
    input  wire [7:0]  rp_line,
    input  wire [3:0]  rp_idx,
    output reg  [11:0] rp_rgb = 0
);
    reg [3:0] fb [0:49151];
    always @(posedge wclk) if (px_we && px_y < 8'd192) fb[{px_y, px_x}] <= px_idx;
    always @(posedge rclk) r_idx <= fb[{ry, rx}];

    reg [11:0] lp [0:3071];
    always @(posedge wclk) if (pal_we && pal_line < 8'd192) lp[{pal_line, pal_idx}] <= pal_rgb;
    always @(posedge rclk) rp_rgb <= lp[{rp_line, rp_idx}];
endmodule

`default_nettype wire
