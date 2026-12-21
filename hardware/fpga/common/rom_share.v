// SPDX-License-Identifier: CERN-OHL-P-2.0
// 2 台で分ける Boot ROM と文字 ROM（fc85_host.v の ROM_EXT。DR-255）。中身は 1 つで、口を 2 つ持つ（ブロック RAM の
// 2 口を、どちらも読むだけで使う）。口ごとに、その台の時計の縁で番地の値を取る（fc85_host.v の中に置くときと
// 同じ時刻）。
`default_nettype none

module rom_share #(
    parameter integer ROM_AW = 13,
    parameter ROM_HEX = "boot_rom.hex",
    parameter CROM_HEX = "char_rom.hex"
) (
    input  wire              clka,
    input  wire [ROM_AW-1:0] ra,
    output reg  [15:0]       rqa = 16'hFFFF,
    input  wire [14:0]       ca,
    output reg  [7:0]        cqa = 8'hFF,
    input  wire              clkb,
    input  wire [ROM_AW-1:0] rb,
    output reg  [15:0]       rqb = 16'hFFFF,
    input  wire [14:0]       cb,
    output reg  [7:0]        cqb = 8'hFF
);
    reg [15:0] rom [0:(1 << ROM_AW) - 1];
    initial $readmemh(ROM_HEX, rom);
    reg [7:0] crom [0:32767];
    initial $readmemh(CROM_HEX, crom);
    always @(posedge clka) begin
        rqa <= rom[ra];
        cqa <= crom[ca];
    end
    always @(posedge clkb) begin
        rqb <= rom[rb];
        cqb <= crom[cb];
    end
endmodule

`default_nettype wire
