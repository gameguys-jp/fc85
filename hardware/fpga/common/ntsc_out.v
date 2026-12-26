// SPDX-License-Identifier: CERN-OHL-P-2.0
// 外の記憶（DDR3）に置いた画を NTSC のコンポジット信号で出す（common/ntsc_enc.v）。時計は 1 つ（clk。138K では HDMI の
// 画素クロック 74.1667 MHz）で、記憶とは FIFO（tang138k/xm_ddr3.v の v*）でつながる。
// 画は 512×240 で、1 ライン 768 byte（24 行。1 行は 32 byte）、続けて 5,760 行：
//   byte 0〜511 が y（0〜255 が 0〜100 IRE）、512〜767 が 4 画素ごとの {u, v}（ntsc_enc.v の単位。符号付き）
// ctl（別の時計。めったに変わらない）：bit 16-0 画の先頭の行、17 画を出す（0 ならカラーバー）、19-18 点滅の速さ（ntsc_pdm の
// mode）、20 補正の表を使う、31-24 振幅。フィールドの頭で取るので、画の途中では替わらない。
// bit 23 が 1 なら補正の表を 1 つ書く（ほかの指図はそのまま）：bit 22-16 が番地（割合の上 7 bit）、11-0 が足す量（符号付き、
// 1/8192）。ピンの割合と電圧の関係の曲がりを、割合の側で打ち消す。
// 画は 1 ライン前に読み、間に合わなければ前の値のまま出して数える。
// st：bit 15-0 出したフィールドの数、23-16 間に合わなかったラインの数、26-24 いまの ctl の 20-18。
`default_nettype none

module ntsc_out #(
    parameter [31:0] INC = 32'd207290301,       // 74.1667 MHz（ntsc_enc.v）
    parameter [19:0] PXI = 20'd141381
) (
    input  wire         clk,
    input  wire [31:0]  ctl,
    output wire [31:0]  st,
    output wire         we,
    output wire [16:0]  wa,
    input  wire         full,
    input  wire         rv,
    output wire         rr,
    input  wire [255:0] rd,
    output wire [9:0]   q
);
    wire field_go, line_go, row_v, cur;
    wire [7:0] row;
    wire [8:0] px;

    // 指図：続けて 2 回同じなら取る
    reg [31:0] c1 = 0, c2 = 0, c3 = 0, cs = {8'd77, 24'd0}, cf = {8'd77, 24'd0};
    reg same = 1'b0;
    always @(posedge clk) begin
        c1 <= ctl;
        c2 <= c1;
        c3 <= c2;
        same <= c1 == c2;
        if (same && !c3[23]) cs <= c3;
        if (field_go) cf <= cs;
    end

    // 次のラインの 24 行を頼む
    reg [15:0] n_field = 0;
    reg [7:0] n_late = 0;
    assign st = {5'd0, cf[20:18], n_late, n_field};
    reg [4:0] nreq = 0;
    reg [2:0] nout = 0;                         // 頼んで返っていない行
    reg [3:0] sn = 0;                           // sh に残っている語
    reg f1 = 0, f2 = 0, bank = 0;
    reg [12:0] m24 = 0;
    reg [16:0] fa = 0;                          // 下 9 bit を先に足し、桁上がり fc は次の周期に上へ足す
    reg fc = 0;
    reg [7:0] li = 0;
    reg [255:0] sh = 0;
    wire busy = nreq != 5'd0 || nout != 3'd0 || sn != 4'd0;
    assign we = nreq != 5'd0 && !nout[2] && !full && !fc;
    assign wa = fa;
    assign rr = rv && sn == 4'd0;
    always @(posedge clk) begin
        if (field_go) n_field <= n_field + 16'd1;
        f1 <= line_go && row_v && cf[17] && !busy;
        if (line_go && busy) n_late <= n_late + 8'd1;
        if (line_go) m24 <= {1'b0, row, 4'd0} + {2'b00, row, 3'd0};
        f2 <= f1;
        fc <= 1'b0;
        if (fc) fa[16:9] <= fa[16:9] + 8'd1;
        if (f1) begin
            {fc, fa[8:0]} <= {1'b0, cf[8:0]} + {1'b0, m24[8:0]};
            fa[16:9] <= cf[16:9] + {4'd0, m24[12:9]};
            bank <= row[0];
            li <= 8'd0;
        end
        if (f2) nreq <= 5'd24;
        if (we) begin
            nreq <= nreq - 5'd1;
            {fc, fa[8:0]} <= {1'b0, fa[8:0]} + 10'd1;
        end
        nout <= nout + {2'd0, we} - {2'd0, rr};
        if (rr) begin
            sh <= rd;
            sn <= 4'd8;
        end else if (sn != 4'd0) begin
            sh <= {32'd0, sh[255:32]};
            sn <= sn - 4'd1;
            li <= li + 8'd1;
        end
    end

    // 2 ライン分の記憶（語 0〜127 が y、128〜191 が u・v）
    reg [31:0] ym [0:255] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [31:0] cm [0:127] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [31:0] yw = 0, cw = 0;
    reg [2:0] ps = 0;
    reg [7:0] y = 0, u = 0, v = 0;
    wire [7:0] by, bu, bv;
    always @(posedge clk) begin
        if (sn != 4'd0 && !li[7]) ym[{bank, li[6:0]}] <= sh[31:0];
        if (sn != 4'd0 && li[7]) cm[{bank, li[5:0]}] <= sh[31:0];
        yw <= ym[{cur, px[8:2]}];
        cw <= cm[{cur, px[8:3]}];
        ps <= px[2:0];
        y <= yw[8 * ps[1:0] +: 8];
        {v, u} <= ps[2] ? cw[31:16] : cw[15:0];
    end

    ntsc_bars bars (
        .clk(clk), .field_go(field_go), .line_go(line_go), .row_v(row_v), .row(row), .px(px), .y(by), .u(bu), .v(bv)
    );
    wire [15:0] dens;
    ntsc_enc #(.INC(INC), .PXI(PXI)) enc (
        .clk(clk), .gain(cf[31:24]), .base(8'd15), .field_go(field_go), .line_go(line_go), .row_v(row_v), .row(row),
        .cur(cur), .px(px), .y(cf[17] ? y : by), .u(cf[17] ? u : bu), .v(cf[17] ? v : bv), .dens(dens)
    );

    // 補正
    reg [11:0] tab [0:127] /* synthesis syn_ramstyle = "distributed_ram" */;
    integer i;
    initial for (i = 0; i < 128; i = i + 1) tab[i] = 12'd0;
    reg [11:0] t = 12'd0;
    reg [15:0] d1 = 16'd0, d2 = 16'd0, d3 = 16'd0;
    wire signed [17:0] dt = $signed({2'b00, d2}) + $signed({{3{t[11]}}, t, 3'd0});
    always @(posedge clk) begin
        if (same && c3[23]) tab[c3[22:16]] <= c3[11:0];
        d1 <= dens;
        t <= cf[20] ? tab[d1[15:9]] : 12'd0;
        d2 <= d1;
        d3 <= dt[17] ? 16'd0 : dt[16] ? 16'hFFFF : dt[15:0];
    end
    ntsc_pdm pdm (.clk(clk), .mode(cf[19:18]), .d(d3), .q(q));
endmodule

`default_nettype wire
