// SPDX-License-Identifier: CERN-OHL-P-2.0
// midi_retime.v の試験台（DR-280、DR-283）：止めない側は 50 MHz。2 台の時計を、別々に、平均で 4 %（48 MHz）、1 ms ほどの間は 25 % まで止めながら、間を空けない
// LEN 文字を (1) 止めない側 → 1 台目、(2) 1 台目 → 2 台目に送り、1 つも欠けずに順に着くか。DIRECT を 1 にすると線を
// そのままつなぐ（前の形。落ちるはず）。違えば「BAD」の行を、終わりに「OK <着いた数>」を出す。
`timescale 1ns/1ps
`default_nettype none

module midi_retime_tb;
    parameter integer DIRECT = 0;
    parameter integer LEN = 150;
    reg clk = 1'b0;
    always #10 clk = ~clk;
    // 台の時計：DCE と同じに、Low の間に決めた許可で次の High を通す
    reg [1:0] en = 2'b11;
    reg [15:0] cyc = 16'd0;
    integer sa = 7, sb = 99;
    always @(negedge clk) begin
        cyc <= cyc + 16'd1;
        en[0] <= $unsigned($random(sa)) % 100 >= (cyc[15:12] == 4'd3 || cyc[15:12] == 4'd4 ? 25 : 4);
        en[1] <= $unsigned($random(sb)) % 100 >= (cyc[15:12] == 4'd4 || cyc[15:12] == 4'd9 ? 25 : 4);
    end
    wire ca = clk & en[0], cb = clk & en[1];
    function [7:0] val(input integer i);
        val = (i * 37 + 144) ^ (i >> 3);
    endfunction

    integer s0 = 0, s1 = 0, g0 = 0, g1 = 0, bad = 0;
    wire b0, b1, l0, l1, m0, m1, w1, v0, v1;
    wire [7:0] d0, d1;
    reg run = 1'b0;
    uart_tx #(.DIV(1600)) t0 (.clk(clk), .go(run && s0 < LEN && !b0), .data(val(s0)), .busy(b0), .tx(l0));
    always @(posedge clk) if (run && s0 < LEN && !b0) s0 <= s0 + 1;
    uart_tx #(.DIV(1536)) t1 (.clk(ca), .go(run && s1 < LEN && !b1), .data(val(s1)), .busy(b1), .tx(l1));
    always @(posedge ca) if (run && s1 < LEN && !b1) s1 <= s1 + 1;
    midi_retime #(.CI(1600)) i0 (.ci(clk), .rx(l0), .co(ca), .tx(m0));
    midi_retime #(.CO(1600)) o1 (.ci(ca), .rx(l1), .co(clk), .tx(w1));
    midi_retime #(.CI(1600)) i1 (.ci(clk), .rx(w1), .co(cb), .tx(m1));
    uart_rx #(.DIV(1536)) r0 (.clk(ca), .rx(DIRECT != 0 ? l0 : m0), .data(d0), .valid(v0));
    uart_rx #(.DIV(1536)) r1 (.clk(cb), .rx(DIRECT != 0 ? l1 : m1), .data(d1), .valid(v1));
    always @(posedge ca) if (v0) begin
        if (d0 !== val(g0)) bad = bad + 1;
        g0 = g0 + 1;
    end
    always @(posedge cb) if (v1) begin
        if (d1 !== val(g1)) bad = bad + 1;
        g1 = g1 + 1;
    end
    initial begin
        #2000 run = 1'b1;
        wait (s0 == LEN && s1 == LEN);
        #6000000;
        if (g0 != LEN || g1 != LEN || bad != 0) $display("BAD arrived %0d and %0d of %0d, wrong %0d", g0, g1, LEN, bad);
        $display("OK %0d", g0 + g1 - bad);
        $finish;
    end
endmodule

`default_nettype wire
