// SPDX-License-Identifier: CERN-OHL-P-2.0
// tmds_encoder の試験：画素の語を復号して元に戻ること、直流の偏りが ±10 の中にとどまること、制御の語。
// iverilog -o tb common/tmds_encoder.v common/tmds_encoder_tb.v && vvp tb
`timescale 1ns/1ps
`default_nettype none

module tmds_encoder_tb;
    reg clk = 0, de = 0;
    reg [7:0] d = 0;
    reg [1:0] c = 0;
    wire [9:0] q;
    tmds_encoder dut (.clk(clk), .de(de), .d(d), .c(c), .q(q));

    function [7:0] decode(input [9:0] w);
        reg [7:0] x;
        integer i;
        begin
            x = w[9] ? ~w[7:0] : w[7:0];
            decode[0] = x[0];
            for (i = 1; i < 8; i = i + 1)
                decode[i] = w[8] ? (x[i] ^ x[i-1]) : ~(x[i] ^ x[i-1]);
        end
    endfunction

    integer k, ones, bal, errors, worst;
    reg [7:0] want;
    reg [31:0] seed;
    initial begin
        errors = 0; bal = 0; worst = 0; seed = 32'h1985;
        // 制御の語
        for (k = 0; k < 4; k = k + 1) begin
            c = k; de = 0; #1 clk = 1; #1 clk = 0;
            case (k)
                0: if (q != 10'b1101010100) errors = errors + 1;
                1: if (q != 10'b0010101011) errors = errors + 1;
                2: if (q != 10'b0101010100) errors = errors + 1;
                3: if (q != 10'b1010101011) errors = errors + 1;
            endcase
        end
        // 画素：すべての値と、乱数の並び
        de = 1;
        for (k = 0; k < 256 + 20000; k = k + 1) begin
            if (k < 256) d = k;
            else begin seed = seed * 1103515245 + 12345; d = seed[23:16]; end
            want = d;
            #1 clk = 1; #1 clk = 0;
            if (decode(q) != want) errors = errors + 1;
            ones = q[0] + q[1] + q[2] + q[3] + q[4] + q[5] + q[6] + q[7] + q[8] + q[9];
            bal = bal + ones - 5;
            if (bal > worst) worst = bal;
            if (-bal > worst) worst = -bal;
        end
        if (worst > 10) errors = errors + 1;
        $display("errors=%0d worst_balance=%0d", errors, worst);
        $finish;
    end
endmodule

`default_nettype wire
