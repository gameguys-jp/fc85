// SPDX-License-Identifier: CERN-OHL-P-2.0
// acrtc_bridge.v の試験台：同期化の 1 段目の判定点の一致に使う擬似乱数の値を、前もって求めた時刻ごとに出す
// （DR-248）。「N1 <時刻> <DREQ> <DONE>」「N2 <時刻> <DTACK>」の行を 5 周期分。突き合わせは test_build.py。
`timescale 1ns/1ps
`default_nettype none

module acrtc_bridge_tb;
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg t0 = 1'b0;
    acrtc_bridge u (
        .clk(clk), .t0(t0), .en16(1'b0), .even(1'b0), .q2e(1'b0), .clk8(1'b0), .f0(1'b0), .tick(1'b0), .la(1'b1),
        .nco(12'd0), .ac_dreq(1'b0), .ac_dtack(1'b0), .ac_done(1'b0), .ac_dout(16'd0), .dack(), .bus_write(),
        .bus_data(), .cq_set(1'b0), .asn(1'b1), .cq_block(), .dackn(1'b1), .opw(1'b0), .fd_w(16'd0), .dts(), .dnf(),
        .rdy1(), .rhn(), .fd_q()
    );
    integer k1 = 0, k2 = 0;
    initial begin
        repeat (3) @(negedge clk);
        t0 = 1'b1;
        @(negedge clk);
        t0 = 1'b0;
        while (k1 < 5 || k2 < 5) begin
            @(negedge clk);
            if (u.tabs == u.n1) begin $display("N1 %0d %0d %0d", u.n1, u.b_dreq, u.b_done); k1 = k1 + 1; end
            if (u.tabs == u.n2) begin $display("N2 %0d %0d", u.n2, u.b_dtack); k2 = k2 + 1; end
        end
        $finish;
    end
endmodule

`default_nettype wire
