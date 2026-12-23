// SPDX-License-Identifier: CERN-OHL-P-2.0
// fc85_unit.v の snd_sum の試験台：DOC・本体 DAC・ADPCM の正と負の値を総当たりに近く組み合わせ、32 bit の整数で計算した
// 和と比べる（DR-279）。違えば「BAD」の行を、終わりに「OK <見た数>」を出す。
`timescale 1ns/1ps
`default_nettype none

module snd_sum_tb;
    reg doc_on;
    reg signed [17:0] doc;
    reg signed [15:0] dac;
    reg signed [11:0] adp;
    wire signed [15:0] q;
    snd_sum u (.doc_on(doc_on), .doc(doc), .dac(dac), .adp(adp), .q(q));
    integer d, i, j, want, n = 0;
    initial begin
        for (d = 0; d < 2; d = d + 1)
            for (i = -2048; i < 2048; i = i + 13)
                for (j = -131072; j < 131072; j = j + 997) begin
                    doc_on = d;
                    doc = j;
                    dac = j / 4;
                    adp = i;
                    #1;
                    want = (d ? j : j / 4) + (i - (i & 3));
                    if (want > 32767) want = 32767;
                    if (want < -32768) want = -32768;
                    if (q !== want) $display("BAD doc_on %0d base %0d adpcm %0d: %0d, not %0d", d, j, i, q, want);
                    n = n + 1;
                end
        $display("OK %0d", n);
        $finish;
    end
endmodule

`default_nettype wire
