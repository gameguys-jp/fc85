// SPDX-License-Identifier: CERN-OHL-P-2.0
// 8N1 の UART の受信。受けた 1 バイトを `data` に置き、`valid` を 1 クロック立てる（止めのビットが L なら捨てる）。
// DIV はビットあたりのクロック数。入力は 2 段で同期化し、ビットの真ん中で読む。
`default_nettype none

module uart_rx #(parameter integer DIV = 234) (
    input  wire       clk,
    input  wire       rx,
    output reg  [7:0] data = 8'd0,
    output reg        valid = 1'b0
);
    reg [1:0] s = 2'b11;
    always @(posedge clk) s <= {s[0], rx};
    wire r = s[1];

    reg [3:0] n = 0;            // 0：待ち、1：開始、2〜9：データ、10：止め
    localparam integer TW = $clog2(DIV);
    reg [TW-1:0] t = 0;
    reg [7:0] sh = 0;
    always @(posedge clk) begin
        valid <= 1'b0;
        if (n == 0) begin
            if (!r) begin
                n <= 4'd1;
                t <= DIV / 2;   // 開始のビットの真ん中
            end
        end else if (t != 0) begin
            t <= t - 1'b1;
        end else begin
            t <= DIV - 1;
            if (n == 1) begin
                n <= r ? 4'd0 : 4'd2;           // 真ん中で H なら雑音
            end else if (n < 10) begin
                sh <= {r, sh[7:1]};
                n <= n + 4'd1;
            end else begin
                n <= 4'd0;
                if (r) begin
                    data <= sh;
                    valid <= 1'b1;
                end
            end
        end
    end
endmodule

`default_nettype wire
