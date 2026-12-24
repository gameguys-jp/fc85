// SPDX-License-Identifier: CERN-OHL-P-2.0
// MIDI の線を、時計の違う相手に渡す（DR-280）。1 台の時計は DDR3 を待つ間は止まるので、画を組み立てるフレームでは
// 実時間より 2〜3 % 遅れ、短い間ならもっと遅れる。1 本の線をそのままつなぐと、受ける側が読む位置がずれ、続く文字を
// 落とす。ここで 1 文字ずつ受けて（ci の時計で CI 周期が 1 ビット）、送り直す（co の時計で CO 周期が 1 ビット）。
// 台の OUT は、台の時計で受けて止めない時計で送る（線は実時間の 31,250 bit/s ちょうど）。台の IN は、その逆
// （台の ACIA から見ると、いつもちょうどの速さ）。遅れは 1 回につき 0.3 ms で、いつも同じ。受ける側が遅れている間の
// 文字は 16 個まで待たせる。
`default_nettype none

module midi_retime #(
    parameter integer CI = 1536,    // 1 ビットの周期（48 MHz で 1,536、50 MHz で 1,600）
    parameter integer CO = 1536
) (
    input  wire ci,             // 受ける線の側の時計
    input  wire rx,
    input  wire co,             // 送る線の側の時計
    output wire tx
);
    wire [7:0] b;
    wire v;
    uart_rx #(.DIV(CI)) r (.clk(ci), .rx(rx), .data(b), .valid(v));
    // 受けた値は次の文字まで（15,000 周期ほど）変わらないので、印の変わり目だけを 2 段で受けて取る
    reg [7:0] h = 8'd0;
    reg tg = 1'b0;
    always @(posedge ci) if (v) begin
        h <= b;
        tg <= ~tg;
    end
    reg [2:0] s = 3'd0;
    reg [7:0] f [0:15];
    reg [4:0] wp = 5'd0, rp = 5'd0;
    wire [4:0] n = wp - rp;
    wire busy;
    wire go = !busy && n != 5'd0;
    always @(posedge co) begin
        s <= {s[1:0], tg};
        if (s[2] != s[1] && !n[4]) begin
            f[wp[3:0]] <= h;
            wp <= wp + 5'd1;
        end
        if (go) rp <= rp + 5'd1;
    end
    uart_tx #(.DIV(CO)) t (.clk(co), .go(go), .data(f[rp[3:0]]), .busy(busy), .tx(tx));
endmodule

`default_nettype wire
