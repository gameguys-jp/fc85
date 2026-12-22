// SPDX-License-Identifier: CERN-OHL-P-2.0
// 模擬の top（sim.py --twin）：fc85 の 2 台（common/fc85_twin.v）を、2 台で 1 つの DDR3 の口（tang138k/xm_ddr3.v の
// N＝2）と DDR3 の IP の模型（ddr3_model.v）で動かす。台ごとに、フレームの終わりに 1 行を出す：
//   A|B F <フレーム> C <CRC> L <late> B <バスエラー> P <命令の番地> X <入れた行> Y <止めた周期> Z <xm_st>
//     D <DAC の値の列の終わったブロックの数> <最後のブロックの検査値（dac_crc.v）>
// 観察は台ごとの 1 台の時計の縁で取る。2 台とも +frames=<数> のフレームに着いたら終える。
`timescale 1ns/1ps
`default_nettype none

module fc85_twin_sim #(
    parameter integer ROM_AW = 13,
    parameter integer CART_AW = 0,
    parameter integer CART_B_AW = 0
);
    reg clk = 1'b0;
    always #10 clk = ~clk;

    wire sysf, xok;
    wire [1:0] xcv, xcr, xcw, xrv, xrr;
    wire [33:0] xca;
    wire [31:0] xcd;
    wire [3:0] xcm, xst;
    wire [511:0] xrd;
    wire uart_tx, tmds_clk_p, tmds_clk_n;
    wire [2:0] tmds_d_p, tmds_d_n;
    fc85_twin #(.ROM_AW(ROM_AW), .CART_AW(CART_AW), .CART_B_AW(CART_B_AW)) dut (
        .clk(clk), .uart_tx(uart_tx), .uart_rx(1'b1),
        .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n),
        .sysf_o(sysf), .xm_ok(xok), .xm_cv(xcv), .xm_cr(xcr), .xm_cw(xcw), .xm_ca(xca), .xm_cd(xcd), .xm_cm(xcm),
        .xm_rv(xrv), .xm_rr(xrr), .xm_rd(xrd), .xm_st(xst)
    );

    wire clk_x1, calib, cmd_ready, cmd_en, wr_data_rdy, wr_go, rd_data_valid;
    wire [2:0] cmd;
    wire [28:0] addr;
    wire [255:0] wr_data, rd_data;
    wire [31:0] wr_mask;
    xm_ddr3 #(.N(2)) xm (
        .clk48(sysf), .ok(xok), .cv(xcv), .cr(xcr), .cw(xcw), .ca(xca), .cd(xcd), .cm(xcm),
        .rv(xrv), .rr(xrr), .rd(xrd), .st(xst),
        .clk_x1(clk_x1), .calib(calib), .cmd_ready(cmd_ready), .cmd(cmd), .cmd_en(cmd_en), .addr(addr),
        .wr_data_rdy(wr_data_rdy), .wr_data(wr_data), .wr_data_en(wr_go), .wr_data_mask(wr_mask),
        .rd_data(rd_data), .rd_data_valid(rd_data_valid)
    );
    ddr3_model ddr (
        .clk_x1(clk_x1), .calib(calib), .cmd_ready(cmd_ready), .cmd(cmd), .cmd_en(cmd_en), .addr(addr),
        .wr_data_rdy(wr_data_rdy), .wr_data(wr_data), .wr_data_en(wr_go), .wr_data_mask(wr_mask),
        .rd_data(rd_data), .rd_data_valid(rd_data_valid)
    );

    integer frames_max;
    initial begin
        if (!$value$plusargs("frames=%d", frames_max)) frames_max = 10;
    end
    reg done0 = 1'b0, done1 = 1'b0;
    always @(posedge dut.u0.sys_o) begin
        if (dut.u0.frame_end && !done0) begin
            $display("A F %0d C %08x L %0d B %0d P %06x X %0d Y %0d Z %0d D %0d %08x", dut.u0.frames, dut.u0.crc, dut.u0.late,
                     dut.u0.berr, dut.u0.pc, dut.u0.xm_fills, dut.u0.xm_stops, xst, dut.u0.dac_n,
                     dut.u0.dac_crc);
            if (dut.u0.frames >= frames_max) done0 <= 1'b1;
        end
    end
    always @(posedge dut.u1.sys_o) begin
        if (dut.u1.frame_end && !done1) begin
            $display("B F %0d C %08x L %0d B %0d P %06x X %0d Y %0d Z %0d D %0d %08x", dut.u1.frames, dut.u1.crc, dut.u1.late,
                     dut.u1.berr, dut.u1.pc, dut.u1.xm_fills, dut.u1.xm_stops, xst, dut.u1.dac_n,
                     dut.u1.dac_crc);
            if (dut.u1.frames >= frames_max) done1 <= 1'b1;
        end
    end
    always @(posedge clk) if (done0 && done1) $finish;

    // +midilog で、台ごとの ACIA の線の 1 文字を midi_a.txt・midi_b.txt に出す（形は fc85_sim.sv の midi.txt）
    integer ma = 0, mb = 0;
    initial if ($test$plusargs("midilog")) begin
        ma = $fopen("midi_a.txt", "w");
        mb = $fopen("midi_b.txt", "w");
    end
    longint ka = 0, ja = 0, kb = 0, jb = 0;
    always @(posedge dut.u0.sys_o) begin
        if (dut.u0.t0) ka = 0;
        else if (dut.u0.io.g_acia.acia.tick) begin
            if (dut.u0.io.g_acia.acia.rx_start) ja = ka;
            if (ma != 0 && dut.u0.io.g_acia.acia.rx_done) $fdisplay(ma, "R %0d %02x", ja, dut.u0.io.g_acia.acia.rx_byte);
            if (ma != 0 && dut.u0.io.g_acia.acia.tx_done) $fdisplay(ma, "T %0d %02x", ka, dut.u0.io.g_acia.acia.tx_byte);
            ka = ka + 1;
        end
    end
    always @(posedge dut.u1.sys_o) begin
        if (dut.u1.t0) kb = 0;
        else if (dut.u1.io.g_acia.acia.tick) begin
            if (dut.u1.io.g_acia.acia.rx_start) jb = kb;
            if (mb != 0 && dut.u1.io.g_acia.acia.rx_done) $fdisplay(mb, "R %0d %02x", jb, dut.u1.io.g_acia.acia.rx_byte);
            if (mb != 0 && dut.u1.io.g_acia.acia.tx_done) $fdisplay(mb, "T %0d %02x", kb, dut.u1.io.g_acia.acia.tx_byte);
            kb = kb + 1;
        end
    end
endmodule

`default_nettype wire
