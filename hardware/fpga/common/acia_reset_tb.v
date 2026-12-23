// SPDX-License-Identifier: CERN-OHL-P-2.0
// acia.v の試験台：受信の途中でマスタリセットを書いても、残りのビットを別の文字と読み違えないか（DR-277）。
// 31,250 bit/s で F8 を続けて 2 つ送り、1 文字の時間の中の 40 か所で、BIOS と同じに 0x03 と 0x95 を続けて書く。
// 受信の値は F8 だけで、数は 1 つ（書いた時に受けていた文字は捨てる）。書かなければ 2 つ。
// 違えば「BAD」の行を、終わりに「OK <見た回数>」を出す。
`timescale 1ns/1ps
`default_nettype none

module acia_reset_tb;
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg [2:0] div = 3'd0;
    wire rise = div == 3'd5;                    // CPU の立上り（48 MHz の 6 周期ごと）
    always @(posedge clk) div <= rise ? 3'd0 : div + 3'd1;
    reg t0 = 1'b0, asn = 1'b1, rw = 1'b1, udsn = 1'b1, sel = 1'b0, rs = 1'b0, rxd = 1'b1;
    reg [7:0] din = 8'h00;
    wire [7:0] q;
    wire irq;
    acia u (.clk(clk), .por(1'b0), .t0(t0), .cpu_rise(rise), .asn(asn), .rw(rw), .udsn(udsn), .sel(sel), .rs(rs),
            .din(din), .q(q), .irq(irq), .irq_s0(), .rxd(rxd), .txd(), .tick(), .rx_start(), .rx_done(), .rx_byte(),
            .tx_done(), .tx_byte());
    integer k, i, got, n = 0;

    task access(input r, input s, input [7:0] d);
        begin
            @(negedge clk);
            while (div != 3'd0) @(negedge clk);
            asn = 1'b0; rw = r; rs = s; din = d; udsn = 1'b0; sel = 1'b1;
            repeat (18) @(negedge clk);
            asn = 1'b1; udsn = 1'b1; sel = 1'b0;
            repeat (6) @(negedge clk);
        end
    endtask

    task send(input [7:0] b);                   // 1 ビットは 1,536 周期
        begin
            rxd = 1'b0;
            repeat (1536) @(negedge clk);
            for (i = 0; i < 8; i = i + 1) begin
                rxd = b[i];
                repeat (1536) @(negedge clk);
            end
            rxd = 1'b1;
            repeat (1536) @(negedge clk);
        end
    endtask

    task cut(input integer at);                 // at が負なら書かない
        begin
            got = 0;
            fork
                begin send(8'hF8); send(8'hF8); repeat (18000) @(negedge clk); end
                if (at >= 0) begin
                    repeat (at) @(negedge clk);
                    access(1'b0, 1'b0, 8'h03);
                    access(1'b0, 1'b0, 8'h95);
                end
            join
            n = n + 1;
        end
    endtask

    reg busy = 1'b0, on = 1'b0;
    always @(posedge irq) busy = on;
    always @(negedge clk) if (busy && asn && div == 3'd0) begin
        busy = 1'b0;
        got = got + 1;
        access(1'b1, 1'b1, 8'h00);
        if (q !== 8'hF8) $display("BAD step %0d value %02x", n, q);
    end

    initial begin
        repeat (4) @(negedge clk);
        t0 = 1'b1;
        @(negedge clk);
        t0 = 1'b0;
        repeat (20) @(negedge clk);
        access(1'b0, 1'b0, 8'h03);
        access(1'b0, 1'b0, 8'h95);
        on = 1'b1;
        cut(-1);
        if (got != 2) $display("BAD count %0d without a reset", got);
        for (k = 0; k < 40; k = k + 1) begin
            cut(200 + k * 380);
            if (got != 1) $display("BAD step %0d count %0d", k, got);
        end
        $display("OK %0d", n);
        $finish;
    end
endmodule

`default_nettype wire