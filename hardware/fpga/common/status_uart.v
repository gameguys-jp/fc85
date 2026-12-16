// SPDX-License-Identifier: CERN-OHL-P-2.0
// 状態を 1 行の文字にして UART で送る。TPL の '%' を、値 `v` の 16 進の桁に上の桁から順に置き換え、最後に
// CR LF を足す。`send` の 1 クロックで `v` を取る（送っている間の `send` は捨てる）。TPL は LEN 文字より短くて
// よい（頭の NUL を飛ばす）。
`default_nettype none

module status_uart #(
    parameter integer LEN = 1,          // TPL の文字数
    parameter [8*LEN-1:0] TPL = "%",
    parameter integer NDIG = 1,         // TPL の '%' の数
    parameter integer DIV = 234
) (
    input  wire              clk,
    input  wire              send,
    input  wire [4*NDIG-1:0] v,
    output wire              tx
);
    reg [4*NDIG-1:0] val = 0;
    reg [15:0] i = 0;                   // 次に送る文字（LEN と LEN+1 は CR と LF）
    reg active = 0;
    reg go = 0;
    reg [7:0] ch = 0;
    wire busy;
    uart_tx #(.DIV(DIV)) u (.clk(clk), .go(go), .data(ch), .busy(busy), .tx(tx));

    wire [7:0] tc = TPL[8*(LEN-1-i) +: 8];
    wire [3:0] nib = val[4*NDIG-1 -: 4];

    always @(posedge clk) begin
        go <= 1'b0;
        if (!active) begin
            if (send) begin
                val <= v;
                i <= 0;
                active <= 1'b1;
            end
        end else if (!busy && !go) begin
            if (i < LEN && tc == 8'd0) begin
                i <= i + 16'd1;         // TPL を広く取ったときの頭の NUL は飛ばす
            end else if (i < LEN) begin
                if (tc == "%") begin
                    ch <= nib < 4'd10 ? 8'd48 + nib : 8'd55 + nib;
                    val <= val << 4;
                end else begin
                    ch <= tc;
                end
                go <= 1'b1;
                i <= i + 16'd1;
            end else if (i == LEN) begin
                ch <= 8'd13; go <= 1'b1; i <= i + 16'd1;
            end else if (i == LEN + 1) begin
                ch <= 8'd10; go <= 1'b1; i <= i + 16'd1;
            end else begin
                active <= 1'b0;
            end
        end
    end
endmodule

`default_nettype wire
