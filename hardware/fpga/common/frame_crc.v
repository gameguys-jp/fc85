// SPDX-License-Identifier: CERN-OHL-P-2.0
// フレームの画面の CRC-32：表示の範囲の画素の色（0RGB の 12 bit を 16 bit の語にしたもの）を、左上から 1 ライン
// ずつ流し、多項式 04C11DB7、上の bit から、初めは FFFFFFFF、反転なしでかける。frame で値を crc に移して
// 初めに戻す。エミュレータの例 emulator/crates/api/examples/frame_crc.rs と同じ数え方で、USB シリアルに出した
// 値を突き合わせる。
`default_nettype none

module frame_crc (
    input  wire        clk,
    input  wire        rst,         // 数えを 0 に戻す（1 台のリセットの間）
    input  wire        px,          // この周期の画素
    input  wire [11:0] rgb,
    input  wire        frame,       // フレームの終わり
    output reg  [31:0] crc = 0,
    output reg  [15:0] count = 0    // 終わったフレームの数
);
    function [31:0] step(input [31:0] c, input [15:0] d);
        integer k;
        reg [31:0] x;
        begin
            x = c;
            for (k = 15; k >= 0; k = k - 1)
                x = (x[31] ^ d[k]) ? ({x[30:0], 1'b0} ^ 32'h04C11DB7) : {x[30:0], 1'b0};
            step = x;
        end
    endfunction
    reg [31:0] c = 32'hFFFFFFFF;
    always @(posedge clk) begin
        if (frame) begin
            crc <= c;
            count <= count + 16'd1;
            c <= 32'hFFFFFFFF;
        end else if (px) begin
            c <= step(c, {4'h0, rgb});
        end
        if (rst) begin
            count <= 16'd0;
            c <= 32'hFFFFFFFF;
        end
    end
endmodule

`default_nettype wire
