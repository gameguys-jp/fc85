// SPDX-License-Identifier: CERN-OHL-P-2.0
// ACRTC の VRAM（128 KiB、64K 語）をブロック RAM に置く（138K 向け。docs/impl/fpga.md §03）。口は mem_arb.v の
// もう一方の口と同じ：req を ack まで保ち、読出しは ack の周期に rdata が有効。頼みは 2 周期ごとに 1 つ答える
// （DR-242）。中身の初期値は 0。
`default_nettype none

module vram_bram (
    input  wire        clk,
    input  wire        req,
    input  wire        we,
    input  wire [15:0] addr,
    input  wire [15:0] wdata,
    output reg         ack = 1'b0,
    output reg  [15:0] rdata = 16'd0
);
    reg [15:0] mem [0:65535];
`ifndef SYNTHESIS
    integer i;
    initial for (i = 0; i < 65536; i = i + 1) mem[i] = 16'd0;
`endif
    always @(posedge clk) begin
        ack <= req && !ack;
        // 書く周期は読まない（その値は使わない。GW5AST-138 の C 版のブロック RAM には、書きながら前の値を読む形がない）
        if (req && !ack && we) mem[addr] <= wdata;
        else rdata <= mem[addr];
    end
endmodule

`default_nettype wire
