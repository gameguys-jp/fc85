// SPDX-License-Identifier: CERN-OHL-P-2.0
// 設計 snn_20k の全体の模擬（snn/test_snn.py が組んで回す）。SDRAM の模型に重みを入れておき、UART で便りを送り、
// 返った byte を書き出す。len.txt：全部の byte の数、続けて命令ごとの {送る数, 返る数}。
`timescale 1ns/1ps
`default_nettype none

module snn_sim;
    reg clk = 0;
    always #10 clk = !clk;
    reg rx = 1;
    wire tx;
    wire [5:0] led;
    wire sc, cke, cs_n, cas_n, ras_n, we_n;
    wire [3:0] dqm;
    wire [10:0] a;
    wire [1:0] ba;
    wire [31:0] dq;
    snn_20k dut (.clk(clk), .led(led), .uart_rx(rx), .uart_tx(tx), .O_sdram_clk(sc), .O_sdram_cke(cke), .O_sdram_cs_n(cs_n),
        .O_sdram_cas_n(cas_n), .O_sdram_ras_n(ras_n), .O_sdram_wen_n(we_n), .O_sdram_dqm(dqm), .O_sdram_addr(a),
        .O_sdram_ba(ba), .IO_sdram_dq(dq));
    sdram_chip chip (.clk(sc), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n), .we_n(we_n), .ba(ba), .a(a), .dqm(dqm), .dq(dq));

    // PC の側の受信：1 bit は 48 周期
    wire rv;
    wire [7:0] rd;
    integer o, n_out = 0, quiet = 0;
    uart_rx #(.DIV(48)) pc (.clk(clk), .rx(tx), .data(rd), .valid(rv));
    always @(posedge clk) begin
        quiet <= rv || !rx ? 0 : quiet + 1;
        if (rv) begin $fwrite(o, "%02x\n", rd); n_out = n_out + 1; end
        if (quiet == 6000000) begin $display("HANG out %0d state %0d", n_out, dut.core.s); $fclose(o); $finish; end
    end
    reg [7:0] in [0:65535];
    integer n_in, f, r, i, j, b, k, w, want, bit_ns;
    initial begin
        #1 $readmemh("mem.hex", chip.mem);
        $readmemh("in.hex", in);
        if (!$value$plusargs("bit=%d", bit_ns)) bit_ns = 960;       // 時計が 20 ns なので、48 周期
        o = $fopen("out.hex", "w");
        f = $fopen("len.txt", "r");
        r = $fscanf(f, "%d", n_in);
        i = 0;
        #300000;                                                    // SDRAM の始めの待ち
        while (i < n_in) begin
            r = $fscanf(f, "%d %d", k, w);
            want = n_out + w;
            for (j = 0; j < k; j = j + 1) begin
                rx = 0; #(bit_ns);
                for (b = 0; b < 8; b = b + 1) begin rx = in[i][b]; #(bit_ns); end
                rx = 1; #(bit_ns);
                i = i + 1;
            end
            if (w == 0) #15000000;                                  // 途中で切れた便り：板が待つのをやめるまで
            while (n_out < want) #1000;
        end
        $display("DONE led %b", ~led);
        $fclose(o);
        $finish;
    end
endmodule

`default_nettype wire