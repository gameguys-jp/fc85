// SPDX-License-Identifier: CERN-OHL-P-2.0
// 確かめるための絵：75 % のカラーバー、灰色の 16 段、縦じま（4・8・16 画素）、動く白い四角。px の 2 周期後に y・u・v を出す
`default_nettype none
module ntsc_bars (
    input  wire       clk,
    input  wire       field_go,
    input  wire       line_go,
    input  wire       row_v,
    input  wire [7:0] row,
    input  wire [8:0] px,
    output reg  [7:0] y = 0,
    output reg  [7:0] u = 0,
    output reg  [7:0] v = 0
);
    reg [7:0] f = 0, ro = 0, rn = 0;
    always @(posedge clk) begin
        if (field_go) f <= f + 8'd1;
        if (line_go) begin ro <= rn; end
        if (row_v) rn <= row;
    end
    function [23:0] bar(input [2:0] i);
        case (i)
            3'd0: bar = {8'd191, 8'h00, 8'h00};
            3'd1: bar = {8'd169, 8'hBD, 8'h0F};
            3'd2: bar = {8'd134, 8'h17, 8'hA2};
            3'd3: bar = {8'd112, 8'hD4, 8'hB1};
            3'd4: bar = {8'd79, 8'h2C, 8'h4F};
            3'd5: bar = {8'd57, 8'hE9, 8'h5E};
            3'd6: bar = {8'd22, 8'h43, 8'hF1};
            3'd7: bar = {8'd0, 8'h00, 8'h00};
        endcase
    endfunction
    reg [23:0] a = 0;
    wire box = ro[7:4] == 4'd11 && px[8:4] == f[7:3];
    always @(posedge clk) begin
        a <= ro < 8'd144 ? bar(px[8:6]) :
             ro < 8'd176 ? {px[8:5], px[8:5], 16'd0} :
             ro < 8'd192 ? {{8{box}}, 16'd0} :
             ro < 8'd216 ? {{8{px[8] ? px[4] : px[7] ? px[3] : px[2]}}, 16'd0} : {8'd128, 16'd0};
        {y, u, v} <= a;
    end
endmodule
`default_nettype wire
