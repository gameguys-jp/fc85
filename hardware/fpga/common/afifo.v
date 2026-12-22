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

// 幅の広い語（DDR3 の 1 行）を渡す、4 段の FIFO。書く側は、段ごとの書込みの許可を register に置いてから、次の縁で
// 書く（許可の解読を、W bit に広がる線の道から外す。DR-258）。満ちているときの we は無視しない（使う側が 4 つより
// 重ねないか、full を見る。full は読む側の番地が届くまで遅れて下がるだけで、早く下がることはない）。
module afifo_wide #(
    parameter integer W = 256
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
    reg [W-1:0] m0 = 0, m1 = 0, m2 = 0, m3 = 0, d = 0;
    reg [3:0] en = 4'd0;                            // この周期の縁で d を書く段
    reg [1:0] wn = 2'd0;                            // 次に受ける語の段
    reg [2:0] wb = 0, wg = 0, rb = 0, rg = 0;       // 書き終えた・読んだ数（2 進）と Gray 符号
    reg [2:0] wg1 = 0, wg2 = 0;                     // 書く側の Gray を読む側の時計で
    wire [2:0] wbn = wb + 3'd1;
    wire [2:0] rbn = rb + 3'd1;
    assign empty = rg == wg2;
    reg [2:0] wa = 0, rg1 = 0, rg2 = 0;             // 受けた数と、読む側の Gray を書く側の時計で
    assign full = (wa ^ (wa >> 1)) == {~rg2[2:1], rg2[0]};
    always @(posedge wclk) begin
        rg1 <= rg;
        rg2 <= rg1;
        if (we) wa <= wa + 3'd1;
        en <= we ? (4'd1 << wn) : 4'd0;
        if (we) wn <= wn + 2'd1;
        d <= wd;
        if (en[0]) m0 <= d;
        if (en[1]) m1 <= d;
        if (en[2]) m2 <= d;
        if (en[3]) m3 <= d;
        if (en != 4'd0) begin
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
    assign rq = rb[1] ? (rb[0] ? m3 : m2) : (rb[0] ? m1 : m0);
endmodule

`default_nettype wire
