// SPDX-License-Identifier: CERN-OHL-P-2.0
// DVI 1.0 の TMDS の符号化（8 bit を 10 bit に。画素の間は直流の偏りを数えて反転を選び、空白の間は 2 bit の
// 制御の語を出す）。1 画素クロックに 1 語。出力は 1 クロック遅れる。
`default_nettype none

module tmds_encoder (
    input  wire       clk,
    input  wire       de,     // 画素の間
    input  wire [7:0] d,      // 画素の値
    input  wire [1:0] c,      // 空白の間の制御（青の線は {VSYNC, HSYNC}、ほかは 0）
    output reg  [9:0] q
);
    // 1 段目：遷移を減らす（XOR か XNOR で 9 bit に）
    wire [3:0] n1d = d[0] + d[1] + d[2] + d[3] + d[4] + d[5] + d[6] + d[7];
    wire use_xnor = (n1d > 4'd4) || (n1d == 4'd4 && d[0] == 1'b0);
    wire [8:0] qm;
    assign qm[0] = d[0];
    genvar i;
    generate
        for (i = 1; i < 8; i = i + 1) begin : g
            assign qm[i] = use_xnor ? ~(qm[i-1] ^ d[i]) : (qm[i-1] ^ d[i]);
        end
    endgenerate
    assign qm[8] = ~use_xnor;

    // 2 段目：直流の偏り（cnt、2 の補数）を見て反転を選ぶ
    wire [3:0] n1 = qm[0] + qm[1] + qm[2] + qm[3] + qm[4] + qm[5] + qm[6] + qm[7];
    wire [3:0] n0 = 4'd8 - n1;
    wire signed [4:0] diff = $signed({1'b0, n1}) - $signed({1'b0, n0});
    reg signed [4:0] cnt = 5'sd0;

    always @(posedge clk) begin
        if (!de) begin
            cnt <= 5'sd0;
            case (c)
                2'b00: q <= 10'b1101010100;
                2'b01: q <= 10'b0010101011;
                2'b10: q <= 10'b0101010100;
                default: q <= 10'b1010101011;
            endcase
        end else if (cnt == 0 || n1 == n0) begin
            q <= {~qm[8], qm[8], qm[8] ? qm[7:0] : ~qm[7:0]};
            if (qm[8]) cnt <= cnt + diff;
            else cnt <= cnt - diff;
        end else if ((cnt > 0 && n1 > n0) || (cnt < 0 && n0 > n1)) begin
            q <= {1'b1, qm[8], ~qm[7:0]};
            cnt <= cnt + $signed({3'b0, qm[8], 1'b0}) - diff;
        end else begin
            q <= {1'b0, qm[8], qm[7:0]};
            cnt <= cnt - $signed({3'b0, ~qm[8], 1'b0}) + diff;
        end
    end
endmodule

`default_nettype wire
