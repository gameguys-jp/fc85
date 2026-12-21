// SPDX-License-Identifier: CERN-OHL-P-2.0
// Main RAM（128 KiB、$100000〜$11FFFF）をブロック RAM に置く（138K 向け。DR-250）。SDRAM（sdram.v）と同じ口で、
// CPU・メモリ部（fc85_host.v）の mem_* の頼みに答える：req の次の周期に ack を 1 周期立て、読出しはその周期に
// rdata が有効。書込みは wmask の byte だけ。busy は立てない（頼みは 1 周期で済む）。語の番地の下位 16 bit だけを
// 使う（DRAM の上位の番地の線がないのと同じ。Main RAM の窓の中では番地はすべて別）。
`default_nettype none

module mainram_bram (
    input  wire        clk,
    input  wire        req,
    input  wire        we,
    input  wire [21:0] addr,
    input  wire [15:0] wdata,
    input  wire [1:0]  wmask,
    output wire        busy,
    output reg         ack = 1'b0,
    output reg  [15:0] rdata = 16'd0
);
    reg [7:0] hi [0:65535];
    reg [7:0] lo [0:65535];
    wire [15:0] wa = addr[15:0];
    always @(posedge clk) begin
        ack <= req;
        if (req && we && wmask[1]) hi[wa] <= wdata[15:8];
        if (req && we && wmask[0]) lo[wa] <= wdata[7:0];
        if (req) rdata <= {hi[wa], lo[wa]};
    end
    assign busy = 1'b0;
endmodule

`default_nettype wire
