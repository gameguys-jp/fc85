// SPDX-License-Identifier: CERN-OHL-P-2.0
// 模擬（sim.py --xm）の外の記憶：fc85_core.v の xm_* の口（形は common/xmem.v）に答える。中身は 0 から始める。
// 頼みは順に行い、読んだ行は頼みの順に、乱数の待ち（48 MHz の LMIN〜LMAX 周期。DDR3 の 1 回ずつの待ち
// 260〜670 ns と、時計をまたぐ受け渡しの見積り。LOG-113）の後に返す。頼みもときどき待たせる。
`timescale 1ns/1ps
`default_nettype none

module xm_model #(
    parameter integer LMIN = 14,
    parameter integer LMAX = 40,
    parameter integer OKD = 200         // xm_ok を立てるまでの周期
) (
    input  wire         clk,
    output reg          ok = 1'b0,
    input  wire         cv,
    output wire         cr,
    input  wire         cw,
    input  wire [19:0]  ca,
    input  wire [15:0]  cd,
    input  wire [1:0]   cm,
    output wire         rv,
    input  wire         rr,
    output wire [255:0] rd
);
    reg [15:0] mem [0:131071];
    integer i;
    initial for (i = 0; i < 131072; i = i + 1) mem[i] = 16'd0;
    reg [31:0] lfsr = 32'h1985_0601;
    reg [31:0] now = 0;
    reg [255:0] qd [0:7];
    reg [31:0]  qt [0:7];
    reg [3:0]   qw = 0, qr = 0;
    assign cr = ok && lfsr[2:0] != 3'd0 && (qw - qr) != 4'd8;
    assign rv = qw != qr && now >= qt[qr[2:0]];
    assign rd = qd[qr[2:0]];
    reg [255:0] line;
    integer k;
    always @* for (k = 0; k < 16; k = k + 1) line[16 * k +: 16] = mem[{ca[16:4], k[3:0]}];
    always @(posedge clk) begin
        now <= now + 32'd1;
        lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
        if (now == OKD) ok <= 1'b1;
        if (cv && cr) begin
            if (cw) begin
                if (cm[1]) mem[ca[16:0]][15:8] <= cd[15:8];
                if (cm[0]) mem[ca[16:0]][7:0] <= cd[7:0];
            end else begin
                qd[qw[2:0]] <= line;
                qt[qw[2:0]] <= now + LMIN + (lfsr[15:8] % (LMAX - LMIN + 1));
                qw <= qw + 4'd1;
            end
        end
        if (rv && rr) qr <= qr + 4'd1;
    end
endmodule

`default_nettype wire
