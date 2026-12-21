// SPDX-License-Identifier: CERN-OHL-P-2.0
// 2 つの時計の間の FIFO（書く側の時計と読む側の時計が別）。番地は Gray 符号にして 2 段で相手の時計に写す。
// 深さは 2^AW（AW は 2 以上）。rq は先頭の値（empty でないとき）。満ちているときの we と、空のときの re は無視する。
`default_nettype none

module afifo #(
    parameter integer W = 8,
    parameter integer AW = 2
) (
    input  wire         wclk,
    input  wire         we,
    input  wire [W-1:0] wd,
    output wire         full,
    input  wire         rclk,
    input  wire         re,
    output wire [W-1:0] rq,
    output wire         empty
);
    // 読出しは番地の register の時計に寄せない（書く時計が別なので、寄せると書いた値が遅れて見える）
    reg [W-1:0] mem [0:(1<<AW)-1] /* synthesis syn_ramstyle = "registers" */;
    reg [AW:0] wb = 0, wg = 0, rb = 0, rg = 0;      // 番地（2 進）と Gray 符号
    reg [AW:0] rg1 = 0, rg2 = 0;                    // 読む側の Gray を書く側の時計で
    reg [AW:0] wg1 = 0, wg2 = 0;                    // 書く側の Gray を読む側の時計で
    wire [AW:0] wbn = wb + 1'b1;
    wire [AW:0] rbn = rb + 1'b1;
    assign full = wg == {~rg2[AW:AW-1], rg2[AW-2:0]};
    assign empty = rg == wg2;
    always @(posedge wclk) begin
        rg1 <= rg;
        rg2 <= rg1;
        if (we && !full) begin
            mem[wb[AW-1:0]] <= wd;
            wb <= wbn;
            wg <= wbn ^ (wbn >> 1);
        end
    end
    always @(posedge rclk) begin
        wg1 <= wg;
        wg2 <= wg1;
        if (re && !empty) begin
            rb <= rbn;
            rg <= rbn ^ (rbn >> 1);
        end
    end
    assign rq = mem[rb[AW-1:0]];
endmodule

`default_nettype wire
