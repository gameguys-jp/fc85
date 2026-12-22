// SPDX-License-Identifier: CERN-OHL-P-2.0
// 模擬（sim.py --twin）の DDR3：Gowin の DDR3 の IP（1:4）の利用者の側の口だけを、tang138k/xm_ddr3.v が使う形で
// 真似る。clk_x1 は約 100 MHz（48 MHz の約 2.08 倍）。1 バースト（256 bit）を 1 語とし、番地の bit 19–3 で
// 131,072 バースト（4 MB）を持つ。中身は 0 でない値（DEAD）から始める（xm_ddr3.v が 0 にするのを確かめる）。
// wr_data_mask の 1 は書かない byte（138K の板と同じ。DR-254）。読んだ行は頼みの順に、乱数の待ち（LMIN〜LMAX
// 周期。DDR3 の 1 回ずつの待ち 260〜580 ns。LOG-113）の後に返す。cmd_ready・wr_data_rdy もときどき下げる。
`timescale 1ns/1ps
`default_nettype none

module ddr3_model #(
    parameter integer LMIN = 26,
    parameter integer LMAX = 58,
    parameter integer CALD = 300        // 較正が済むまでの周期
) (
    output reg          clk_x1 = 1'b0,
    output reg          calib = 1'b0,
    output wire         cmd_ready,
    input  wire [2:0]   cmd,
    input  wire         cmd_en,
    input  wire [28:0]  addr,
    output wire         wr_data_rdy,
    input  wire [255:0] wr_data,
    input  wire         wr_data_en,
    input  wire [31:0]  wr_data_mask,
    output wire [255:0] rd_data,
    output wire         rd_data_valid
);
    always #4.8 clk_x1 = ~clk_x1;

    reg [255:0] m [0:131071];
    integer i;
    initial for (i = 0; i < 131072; i = i + 1) m[i] = {16{16'hDEAD}};
    reg [31:0] lfsr = 32'h0601_1985;
    reg [31:0] now = 0;
    reg [255:0] qd [0:15];
    reg [31:0]  qt [0:15];
    reg [4:0]   qw = 0, qr = 0;
    reg [31:0]  last_t = 0;
    assign cmd_ready = calib && lfsr[3:0] != 4'd0 && (qw - qr) != 5'd16;
    assign wr_data_rdy = calib && lfsr[7:4] != 4'd0;
    assign rd_data_valid = qw != qr && now >= qt[qr[3:0]];
    assign rd_data = qd[qr[3:0]];
    wire [16:0] b = addr[19:3];
    reg [255:0] w;
    reg [31:0] due;
    integer k;
    always @(posedge clk_x1) begin
        now <= now + 32'd1;
        lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
        if (now == CALD) calib <= 1'b1;
        if (cmd_en) begin
            if (cmd == 3'b000) begin
                if (!wr_data_en) $display("ddr3_model: 書込みの頼みにデータがない（%0d）", now);
                w = m[b];
                for (k = 0; k < 32; k = k + 1) if (!wr_data_mask[k]) w[8 * k +: 8] = wr_data[8 * k +: 8];
                m[b] <= w;
            end else begin
                due = now + LMIN + (lfsr[23:16] % (LMAX - LMIN + 1));
                if (due <= last_t) due = last_t + 1;
                last_t <= due;
                qd[qw[3:0]] <= m[b];
                qt[qw[3:0]] <= due;
                qw <= qw + 5'd1;
            end
        end
        if (rd_data_valid) qr <= qr + 5'd1;
    end
endmodule

`default_nettype wire
