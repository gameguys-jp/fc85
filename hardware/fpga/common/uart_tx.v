// SPDX-License-Identifier: CERN-OHL-P-2.0
// 8N1 の UART の送信。`go` の 1 クロックで `data` を取り、`busy` の間は次を受けない。DIV はビットあたりのクロック数。
`default_nettype none

module uart_tx #(parameter integer DIV = 234) (
    input  wire       clk,
    input  wire       go,
    input  wire [7:0] data,
    output wire       busy,
    output reg        tx = 1'b1
);
    reg [8:0] sh = 9'h1FF;      // {止め, データ}。下から送る
    reg [3:0] n = 0;            // 残りのビット（開始 10、データ 9〜2、止め 1）
    reg [15:0] t = 0;
    assign busy = n != 0;
    always @(posedge clk) begin
        if (n == 0) begin
            tx <= 1'b1;
            if (go) begin
                sh <= {1'b1, data};
                tx <= 1'b0;     // 開始
                n <= 4'd10;
                t <= 0;
            end
        end else if (t == DIV - 1) begin
            t <= 0;
            n <= n - 4'd1;
            if (n != 4'd1) begin
                tx <= sh[0];
                sh <= {1'b1, sh[8:1]};
            end
        end else begin
            t <= t + 16'd1;
        end
    end
endmodule

`default_nettype wire
