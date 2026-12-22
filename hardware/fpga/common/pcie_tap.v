// SPDX-License-Identifier: CERN-OHL-P-2.0
// PCI Express で PC に送るために、1 台の画面と 2 台の音を 32 bit の語にそろえて、送る側の時計に渡す（DR-262）。
// 送るのは common/pcie_app.v。画面は、フレームをためずに、1 ラインずつ出てきた順に渡す。
//
// 1 台の画面（pcie_line）が作る組。組は、語を全部 FIFO に書いてから札を出す（読む側は札を見てから取る）：
//   種類 0  1 ラインの画素：32 語。画素 x の色番号は、語 x/8 の bit 4*(x%8) から 4 bit
//   種類 1  1 ラインのパレットと印：9 語。語 0〜7 は 0RGB の 16 bit が 2 つ（下が偶数番）、語 8 は {フレーム, 0, ライン}
//   種類 2  フレームの記録：12 語（下の rec）
// 札は {種類 2, 置き場 2, ライン 8}。置き場は、描いている間のフレームの数の下 2 bit（PC の側に 4 枚ぶんある）。
// 送る側が詰まったら、ラインの頭（とフレームの終わり）で見て、入らない組を丸ごと捨てて数える（1 台は待たせない）。
// 1 台がラインの途中でリセットに入ると、書きかけの画素の語が残るので、次の組（ラインの頭かフレームの記録）の前に
// 取り消す（DR-263）。
`default_nettype none

// 時計の違う 2 つの側の間の 32 bit の FIFO（ブロック RAM 1 個）。読む側は、札で語があると分かっているときだけ取る。
// 語を書いて 3 周期より後なら、rq は先頭の語。room は、書く側から見て 64 語より多く空いている。
// keep の周期より前に書いた語が残り、undo で、最後の keep より後に書いた語を取り消す（読む側はまだ見ていない）。
module pcie_fifo #(
    parameter integer AW = 9
) (
    input  wire        wclk,
    input  wire        we,
    input  wire [31:0] wd,
    input  wire        keep,
    input  wire        undo,
    output reg         room = 1'b1,
    input  wire        rclk,
    input  wire        re,
    output reg  [31:0] rq = 0
);
    reg [31:0] mem [0:(1<<AW)-1] /* synthesis syn_ramstyle = "block_ram" */;
    reg [AW:0] wb = 0, wk = 0, rb = 0, rg = 0, rg1 = 0, rg2 = 0, rbw = 0, used = 0;
    wire [AW:0] rbn = rb + {{AW{1'b0}}, re};
    integer k;
    always @(posedge wclk) begin
        if (we) begin
            mem[wb[AW-1:0]] <= wd;
            wb <= wb + 1'b1;
        end
        if (keep) wk <= wb;
        if (undo) wb <= wk;
        rg1 <= rg;
        rg2 <= rg1;
        for (k = 0; k <= AW; k = k + 1) rbw[k] <= ^(rg2 >> k);      // Gray 符号を 2 進に
        used <= wb - rbw;
        room <= used < (1 << AW) - 72;                              // 数えの遅れの分を余らせる
    end
    always @(posedge rclk) begin
        rb <= rbn;
        rg <= rbn ^ (rbn >> 1);
        rq <= mem[rbn[AW-1:0]];
    end
endmodule

module pcie_line (
    // 1 台の側（1 台の時計。video_out.v の口）
    input  wire         clk,
    input  wire         px_we,
    input  wire [7:0]   px_x,
    input  wire [7:0]   px_y,
    input  wire [3:0]   px_idx,
    input  wire         pal_we,
    input  wire [3:0]   pal_idx,
    input  wire [11:0]  pal_rgb,
    input  wire         frame_end,      // この周期に、snap の値は終わったフレームのもの
    input  wire [283:0] snap,           // {frames, crc, late, 旗 4, berr, pc, fills, stops, midi, dac_n, dac_crc}
    // 送る側
    input  wire         rclk,
    input  wire         d_re,
    output wire [31:0]  d_q,
    input  wire         g_re,
    output wire [11:0]  g_q,
    output wire         g_empty
);
    wire [15:0] frames = snap[283:268];
    wire room;

    // ---------------------------------------------------------------- パレットの写し（偶数番と奇数番）
    reg [11:0] pe [0:7];
    reg [11:0] po [0:7];
    always @(posedge clk) if (pal_we && !pal_idx[0]) pe[pal_idx[3:1]] <= pal_rgb;
    always @(posedge clk) if (pal_we && pal_idx[0]) po[pal_idx[3:1]] <= pal_rgb;

    // ---------------------------------------------------------------- 画素を 8 つずつ
    reg [27:0] sh = 0;
    reg [31:0] pix_d = 0;
    reg pix_go = 1'b0, eol = 1'b0, ok = 1'b0;
    reg [15:0] lfr = 0, drops = 0;
    reg [7:0] lno = 0;

    // ---------------------------------------------------------------- 後ろに付ける語（パレットか、フレームの記録）
    reg sp = 1'b0, sr = 1'b0;
    reg [3:0] n = 0;
    reg [383:0] rec = 0;
    wire [15:0] fr = frames;
    wire last = sr ? n == 4'd11 : n == 4'd8;
    wire [31:0] seq_d = sr ? rec[31:0] : n[3] ? {lfr, 8'd0, lno} : {4'd0, po[n[2:0]], 4'd0, pe[n[2:0]]};

    reg g_we = 1'b0;
    reg [11:0] g_d = 0;
    always @(posedge clk) begin
        pix_go <= 1'b0;
        eol <= 1'b0;
        g_we <= 1'b0;
        if (px_we) begin
            sh <= {px_idx, sh[27:4]};
            if (px_x == 8'd0) begin
                ok <= room;
                lfr <= frames;
                lno <= px_y;
                if (!room) drops <= drops + 16'd1;
            end
            if (px_x[2:0] == 3'd7) begin
                pix_d <= {px_idx, sh};
                pix_go <= ok;
                eol <= ok && px_x == 8'd255;
            end
        end
        if (eol) begin
            g_we <= 1'b1;
            g_d <= {2'd0, lfr[1:0], lno};
            sp <= 1'b1;
            n <= 4'd0;
        end
        if (frame_end) begin
            if (room) begin
                sr <= 1'b1;
                n <= 4'd0;
            end else begin
                drops <= drops + 16'd1;
            end
            rec <= {fr, ~fr,                                // 11 終わりの印
                    snap[31:0],                             // 10 本体 DAC の最後のブロックの検査値
                    snap[47:32], 16'd0,                     // 9  本体 DAC の終わったブロックの数
                    snap[79:48], snap[111:80],              // 8、7  ACIA の数（下、上）
                    snap[143:112], snap[175:144],           // 6 止めた周期、5 入れた行
                    snap[219:216], 4'd0, snap[199:176],     // 4 旗と命令の番地
                    snap[235:220], snap[215:200],           // 3 描き遅れとバスエラー
                    snap[267:236],                          // 2 画面の CRC
                    fr, drops,                              // 1 フレームの数と、捨てた組の数
                    32'h46433835};                          // 0 "FC85"
        end
        if (sp || sr) begin
            n <= n + 4'd1;
            if (sr) rec <= {32'd0, rec[383:32]};
            if (last) begin
                sp <= 1'b0;
                sr <= 1'b0;
                g_we <= 1'b1;
                g_d <= sr ? {2'd2, rec[17:16] - 2'd1, 8'd0} : {2'd1, lfr[1:0], lno};
            end
        end
    end

    pcie_fifo fifo (
        .wclk(clk), .we(pix_go || sp || sr), .wd(pix_go ? pix_d : seq_d), .keep(g_we),
        .undo((px_we && px_x == 8'd0) || frame_end), .room(room),
        .rclk(rclk), .re(d_re), .rq(d_q)
    );
    // 入っている語は 440 までで、1 ライン 41 語に札が 2 つなので、札は 24 より多くたまらない
    afifo #(.W(12), .AW(5)) tag (
        .wclk(clk), .we(g_we), .wd(g_d), .full(), .rclk(rclk), .re(g_re), .rq(g_q), .empty(g_empty)
    );
endmodule

// 2 台の音。48 kHz の標本ごとに 2 語（1 台目の {R, L}、2 台目の {R, L}）を並べ、4 標本（8 語）ごとに札を出す。
// 詰まったら標本を丸ごと捨てる。
module pcie_audio (
    input  wire         clk,            // 止めない 48 MHz
    input  wire         tog,            // 標本を置くたびに返る
    input  wire [31:0]  a_l,            // {2 台目, 1 台目}
    input  wire [31:0]  a_r,
    input  wire         rclk,
    input  wire         d_re,
    output wire [31:0]  d_q,
    input  wire         g_re,
    output wire         g_empty
);
    reg td = 1'b0, w0 = 1'b0, w1 = 1'b0, g_we = 1'b0;
    reg [1:0] k = 0;
    wire full;
    always @(posedge clk) begin
        td <= tog;
        w0 <= tog != td;
        w1 <= w0 && !full;              // 2 語ずつしか書かないので、1 語目が入れば 2 語目も入る
        g_we <= w1 && k == 2'd3;
        if (w1) k <= k + 2'd1;
    end
    afifo #(.W(32), .AW(5)) fifo (
        .wclk(clk), .we(w0 || w1), .wd(w1 ? {a_r[31:16], a_l[31:16]} : {a_r[15:0], a_l[15:0]}), .full(full),
        .rclk(rclk), .re(d_re), .rq(d_q), .empty()
    );
    afifo #(.W(1), .AW(3)) tag (
        .wclk(clk), .we(g_we), .wd(1'b0), .full(), .rclk(rclk), .re(g_re), .rq(), .empty(g_empty)
    );
endmodule

`default_nettype wire
