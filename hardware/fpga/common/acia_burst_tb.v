// SPDX-License-Identifier: CERN-OHL-P-2.0
// acia.v の試験台：間を空けずに続く文字を、送る側と受ける側の時計が違っても 1 つも落とさず読むか（DR-278）。
// 31,250 bit/s で 128 文字を続けて送り、受ける側の時計を EPS（10 万分の 1。正なら受ける側が遅い）だけずらす。
// 違えば「BAD」の行を、終わりに「OK <正しく読んだ数>」を出す。
`timescale 1ps/1ps
`default_nettype none

module acia_burst_tb;
    parameter integer EPS = 0;
    parameter integer LEN = 128;
    reg clk = 1'b0;
    real half = 10416.6667 * (1.0 + EPS / 100000.0);
    always #(half) clk = ~clk;
    reg rxd = 1'b1, t0 = 1'b0, asn = 1'b1, rw = 1'b1, udsn = 1'b1, sel = 1'b0;
    reg [7:0] din = 8'h00;
    reg [2:0] div = 3'd0;
    wire rise = div == 3'd5;                    // CPU の立上り（48 MHz の 6 周期ごと）
    always @(posedge clk) div <= rise ? 3'd0 : div + 3'd1;
    wire done;
    wire [7:0] b;
    acia u (.clk(clk), .por(1'b0), .t0(t0), .cpu_rise(rise), .asn(asn), .rw(rw), .udsn(udsn), .sel(sel), .rs(1'b0),
            .din(din), .q(), .irq(), .irq_s0(), .rxd(rxd), .txd(), .tick(), .rx_start(), .rx_done(done), .rx_byte(b),
            .tx_done(), .tx_byte());
    function [7:0] v(input integer i);
        v = (i * 37 + 144) ^ (i >> 3);
    endfunction
    task wr(input [7:0] d);
        begin
            @(posedge clk);
            while (!rise) @(posedge clk);
            #1 asn = 1'b0; sel = 1'b1; rw = 1'b0; udsn = 1'b0; din = d;
            repeat (30) @(posedge clk);
            #1 asn = 1'b1; sel = 1'b0; rw = 1'b1; udsn = 1'b1;
            repeat (12) @(posedge clk);
        end
    endtask
    integer i, k, got = 0, good = 0;
    reg [7:0] s;
    always @(posedge clk) if (done) begin
        if (b === v(got)) good = good + 1;
        else $display("BAD byte %0d: %02x, not %02x", got, b, v(got));
        got = got + 1;
    end
    initial begin
        repeat (4) @(posedge clk);
        t0 = 1'b1;
        @(posedge clk);
        #1 t0 = 1'b0;
        wr(8'h03);
        wr(8'h95);
        #1000000000;
        for (i = 0; i < LEN; i = i + 1) begin
            s = v(i);
            rxd = 1'b0;
            #32000000;
            for (k = 0; k < 8; k = k + 1) begin
                rxd = s[k];
                #32000000;
            end
            rxd = 1'b1;
            #32000000;
        end
        #1000000000;
        if (got != LEN) $display("BAD count %0d, not %0d", got, LEN);
        $display("OK %0d", good);
        $finish;
    end
endmodule

`default_nettype wire
