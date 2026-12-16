// SPDX-License-Identifier: CERN-OHL-P-2.0
// 模擬（sim.py）のための SDR SDRAM の模型：32 bit 幅、4 バンク×2048 行×256 列、CAS レイテンシ 2、バースト 1。
// 命令は SDRAM のクロックの立上りで取る。読んだ値は、READ の 2 つ後の立上りから次の立上りまで出す（sdram.v は
// 往復の遅れを見込んで READ の 3 つ後の立上りで取る。模型はその時刻に値が出ているように、1 クロック長く遅らせ
// て出す）。中身は 0 から始める。
`default_nettype none

module sdram_chip (
    input  wire        clk,
    input  wire        cs_n,
    input  wire        ras_n,
    input  wire        cas_n,
    input  wire        we_n,
    input  wire [1:0]  ba,
    input  wire [10:0] a,
    input  wire [3:0]  dqm,
    inout  wire [31:0] dq
);
    reg [31:0] mem [0:(1 << 21) - 1];
    integer i;
    initial for (i = 0; i < (1 << 21); i = i + 1) mem[i] = 32'h0;
    reg [10:0] row [0:3];
    reg [2:0] rv = 0;
    reg [20:0] ra0 = 0, ra1 = 0, ra2 = 0;
    reg [31:0] q = 0;
    assign dq = rv[2] ? q : 32'bz;

    wire [3:0] c = {cs_n, ras_n, cas_n, we_n};
    wire [20:0] ca = {ba, row[ba], a[7:0]};
    always @(posedge clk) begin
        rv <= {rv[1:0], c == 4'b0101};
        ra0 <= ca;
        ra1 <= ra0;
        ra2 <= ra1;
        if (rv[1]) q <= mem[ra1];
        case (c)
            4'b0011: row[ba] <= a;                                   // ACT
            4'b0100: begin                                           // WRITE
                if (!dqm[0]) mem[ca][7:0] <= dq[7:0];
                if (!dqm[1]) mem[ca][15:8] <= dq[15:8];
                if (!dqm[2]) mem[ca][23:16] <= dq[23:16];
                if (!dqm[3]) mem[ca][31:24] <= dq[31:24];
            end
            default: ;
        endcase
    end
endmodule

`default_nettype wire
