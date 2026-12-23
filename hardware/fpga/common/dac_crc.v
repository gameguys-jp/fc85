// SPDX-License-Identifier: CERN-OHL-P-2.0
// 本体 DAC が出した値の列の検査値：音声クロックの拍ごとの DAC のラッチの値（取り込んだ後の値。FIFO が空のときと
// DIRECT のときは、保っている値）を、時刻 0 から 256 拍ずつのブロックに区切り、frame_crc.v と同じ CRC-32（多項式
// 04C11DB7、上の bit から、初めは FFFFFFFF、反転なし）にかける。終わったブロックの数と、最後のブロックの値を出す。
// ブロックは約 16.4 ms（N＝512）で、1 フレームに 1 回見れば、ほぼ全部のブロックが見える。拍の数で区切るので、途中で
// 違っても、同じ値に戻ればまた一致する（DR-258）。エミュレータの例 frame_crc.rs（FC85_DAC_OUT）と同じ数え方。
// DOC 子基板があるときは、DOC のサイクルごとの 2 語（doc_fpga.v の chk_q）を、BLOCK＝2^15 語（16,384 サイクル＝16.4 ms）
// ずつに区切って同じ数え方をする（DR-264）。
`default_nettype none

module dac_crc #(
    parameter integer BLOCK = 8         // 1 ブロックの拍の数は 2^BLOCK
) (
    input  wire        clk,
    input  wire        rst,         // 時刻 0 の前（数えを 0 に戻す）
    input  wire        beat,        // この周期の縁で、DAC が拍の値を取り込む（adpcm_dac.v の dac_beat）
    input  wire [15:0] q,           // DAC のラッチ
    output reg  [15:0] count = 16'd0,
    output reg  [31:0] crc = 32'd0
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
    reg taken = 1'b0;               // 前の周期の縁で取り込んだ（q は新しい値）
    reg [BLOCK-1:0] n = 0;
    reg [31:0] c = 32'hFFFFFFFF;
    wire [31:0] cn = step(c, q);
    always @(posedge clk) begin
        taken <= beat;
        if (taken) begin
            n <= n + 1'b1;
            c <= (&n) ? 32'hFFFFFFFF : cn;
            if (&n) begin
                count <= count + 16'd1;
                crc <= cn;
            end
        end
        if (rst) begin
            taken <= 1'b0;
            n <= 0;
            c <= 32'hFFFFFFFF;
            count <= 16'd0;
        end
    end
endmodule

`default_nettype wire
