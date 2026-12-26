// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Mega 138K Dock：USB-A のホスト（common/usb_fx.v）だけを動かして、線と相手の様子を UART（115200）に出す。
// 1 文字受けるたびに、状態の行を約 0.17 秒ごとに出すのと止めるのを切り替える（構成の直後は出さない）。値は 1.4 秒ごとに、
// 0 と、1〜8 番の 1 つだけ（0x81〜0x88）を順に替える。
//   U 使っている組（1 か 2）、S usb_fx.v の st、D 同じく dbg、
//   H 22 ms の間に D+・D- が H だった割合（FFFF が全部）、
//   P 'p' を受けたときの線の試し（48 MHz の周期の数、FFFF は来なかった）：L に引いて放してから D+・D- が H になるまで、
//     H に引いて放してから D+・D- が L になるまで。相手の引上げは前の 2 つ、板の 15 kΩ の引下げは後の 2 つに出る
`default_nettype none

module usb_test_138k (
    input  wire clk,
    input  wire uart_rx,
    output wire uart_tx,
    inout  wire usb_dp,
    inout  wire usb_dn,
    inout  wire usb2_dp,            // もう 1 組（SW4 の側。'2' を受けるたびに、使う組を替える）
    inout  wire usb2_dn
);
    wire c, lock;
    pll48 pll (.clkin(clk), .clkout(c), .lock(lock));
    reg [2:0] rs = 3'b111;
    always @(posedge c) rs <= {rs[1:0], !lock};

    reg [63:0] fx = 64'd0;
    reg fx_t = 1'b0, fx_n = 1'b0;
    reg [25:0] t = 26'd0;
    reg [3:0] k = 4'd0;
    always @(posedge c) begin
        t <= t + 26'd1;
        fx_n <= t[22:0] == 23'd0;           // 0.17 秒ごとに知らせる
        if (t == 26'd0) begin
            k <= k + 4'd1;
            fx <= k[3] ? 64'd0 : (64'h81 + {61'd0, k[2:0]}) << {k[2:0], 3'd0};
        end
        if (fx_n) fx_t <= !fx_t;
    end

    wire dpo, dno, oe;
    wire [31:0] st, dbg;
    reg pr = 1'b0, prv = 1'b0, pro = 1'b0;
    usb_fx u (.clk(c), .rst(rs[2] | pr), .fx(fx), .fx_t(fx_t), .dp_i(dpi), .dn_i(dni), .dp_o(dpo), .dn_o(dno), .oe(oe),
              .st(st), .dbg(dbg));
    wire e = pr ? pro : oe;
    reg two = 1'b0;
    wire dpi = two ? usb2_dp : usb_dp, dni = two ? usb2_dn : usb_dn;
    assign usb_dp = (e && !two) ? (pr ? prv : dpo) : 1'bz;
    assign usb_dn = (e && !two) ? (pr ? prv : dno) : 1'bz;
    assign usb2_dp = (e && two) ? (pr ? prv : dpo) : 1'bz;
    assign usb2_dn = (e && two) ? (pr ? prv : dno) : 1'bz;

    reg [2:0] a = 3'd0, b = 3'd0;
    always @(posedge c) begin
        a <= {a[1:0], dpi};
        b <= {b[1:0], dni};
    end
    reg [19:0] w = 20'd0, hp = 20'd0, hn = 20'd0;
    reg [15:0] rp = 16'd0, rn = 16'd0;
    always @(posedge c) begin
        w <= w + 20'd1;
        if (w == 20'd0) begin
            rp <= hp[19:4];
            rn <= hn[19:4];
            hp <= {19'd0, a[2]};
            hn <= {19'd0, b[2]};
        end else begin
            if (&hp == 1'b0) hp <= hp + {19'd0, a[2]};
            if (&hn == 1'b0) hn <= hn + {19'd0, b[2]};
        end
    end

    wire [7:0] ch;
    wire got;
    uart_rx #(.DIV(417)) rx (.clk(c), .rx(uart_rx), .data(ch), .valid(got));
    reg on = 1'b0;
    // 線の試し：pq 0 L に引く、1 放して待つ、2 H に引く、3 放して待つ
    reg [1:0] pq = 2'd0;
    reg [16:0] pt = 17'd0;
    reg [15:0] r [0:3];
    always @(posedge c) begin
        if (got) begin
            if (ch == "p") begin
                pr <= 1'b1;
                pq <= 2'd0;
                pt <= 17'd0;
            end else if (ch == "2") two <= !two;
            else on <= !on;
        end
        if (pr) begin
            pt <= pt + 17'd1;
            prv <= pq[1];
            pro <= !pq[0];
            if (!pq[0]) begin
                r[{pq[1], 1'b0}] <= 16'hFFFF;
                r[{pq[1], 1'b1}] <= 16'hFFFF;
                if (pt[9]) begin
                    pq <= pq + 2'd1;
                    pt <= 17'd0;
                end
            end else begin
                if (a[2] != pq[1] && r[{pq[1], 1'b0}] == 16'hFFFF) r[{pq[1], 1'b0}] <= pt[15:0];
                if (b[2] != pq[1] && r[{pq[1], 1'b1}] == 16'hFFFF) r[{pq[1], 1'b1}] <= pt[15:0];
                if (pt[16]) begin
                    pt <= 17'd0;
                    pq <= pq + 2'd1;
                    if (pq == 2'd3) pr <= 1'b0;
                end
            end
        end
    end
    status_uart #(.LEN(70), .TPL("U % S %%%%%%%% D %%%%%%%% H %%%% %%%% P %%%% %%%% %%%% %%%%"), .NDIG(41), .DIV(417)) su (
        .clk(c), .send(on && t[22:0] == 23'd0), .v({2'd0, two, !two, st, dbg, rp, rn, r[0], r[1], r[2], r[3]}), .tx(uart_tx));
endmodule

`default_nettype wire
