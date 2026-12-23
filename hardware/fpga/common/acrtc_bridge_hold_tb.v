// SPDX-License-Identifier: CERN-OHL-P-2.0
// acrtc_bridge.v の試験台：線（DREQ・DONE・DACK）が長い間変わらなくても、取る側の見る値が今の値のままか（DR-276）。
// 時刻を 2^23 単位（約 0.55 ms）ずつ飛ばして、線を変えるたびに約 330 ms（32 bit の時刻の 1 周より長い）を見る。
// 違えば「BAD」の行を、終わりに「OK <見た回数>」を出す。
`timescale 1ns/1ps
`default_nettype none

module acrtc_bridge_hold_tb;
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg t0 = 1'b0, en16 = 1'b0, tick = 1'b0, dreq = 1'b0, done = 1'b0, dackn = 1'b1;
    wire dack, dnf;
    acrtc_bridge u (
        .clk(clk), .t0(t0), .en16(en16), .even(1'b0), .q2e(1'b0), .clk8(1'b0), .f0(1'b0), .tick(tick), .la(1'b1),
        .nco(12'd0), .ac_dreq(dreq), .ac_dtack(1'b0), .ac_done(done), .ac_dout(16'd0), .dack(dack), .bus_write(),
        .bus_data(), .cq_set(1'b0), .asn(1'b1), .cq_block(), .dackn(dackn), .opw(1'b0), .fd_w(16'd0), .dts(),
        .dnf(dnf), .rdy1(), .rhn(), .fd_q()
    );
    integer k, n = 0, bad = 0;

    task ticks(input integer c);
        repeat (c) begin
            tick = 1'b1; en16 = 1'b1;
            @(negedge clk);
            tick = 1'b0; en16 = 1'b0;
            repeat (8) @(negedge clk);
        end
    endtask

    task hold(input r, input o, input a);
        begin
            ticks(6);
            repeat (20) @(negedge clk);
            for (k = 0; k < 600; k = k + 1) begin
                u.tabs = u.tabs + 64'd8388608;
                repeat (3) @(negedge clk);
                n = n + 1;
                if ({u.rdy_in, dnf, dack} !== {r, o, a}) begin
                    if (bad < 6) $display("BAD step %0d DREQ %b DONE %b DACK %b", k, u.rdy_in, dnf, dack);
                    bad = bad + 1;
                end
            end
        end
    endtask

    initial begin
        repeat (3) @(negedge clk);
        t0 = 1'b1;
        @(negedge clk);
        t0 = 1'b0;
        hold(1'b0, 1'b0, 1'b0);
        dreq = 1'b1; hold(1'b1, 1'b0, 1'b0);
        done = 1'b1; hold(1'b1, 1'b1, 1'b0);
        done = 1'b0; hold(1'b1, 1'b0, 1'b0);
        dackn = 1'b0; hold(1'b1, 1'b0, 1'b1);
        dackn = 1'b1; hold(1'b1, 1'b0, 1'b0);
        dreq = 1'b0; hold(1'b0, 1'b0, 1'b0);
        if (bad == 0) $display("OK %0d", n);
        $finish;
    end
endmodule

`default_nettype wire