// SPDX-License-Identifier: CERN-OHL-P-2.0
// common/pcie_app.v の相手をする、PC の側の模型。Gowin の PCIe の IP の TLP の口（IPUG1020 の図 3-1〜3-6）の形で、
// 送られた TLP の形を PCI Express の決まりに照らし、書込みを 1 MB の記憶に入れる。決まりに反したら errors を増やす。
// 書込みを 1 つ受け終えるたびに ev を返す（ev_off・ev_len は置き場の中の番地と語の数）。
// cart_start は、2 台のカートリッジを DDR3 に入れて、2 台を同時に放す手順（DR-263。2 台の模擬が使う）。
`timescale 1ns/1ps
`default_nettype none

module pcie_host #(
    parameter [15:0] BUSDEV = 16'h0300
) (
    input  wire         clk,
    // PC から FPGA へ
    output reg          rx_sop = 1'b0,
    output reg  [255:0] rx_data = 0,
    output reg  [7:0]   rx_valid = 0,
    output reg  [5:0]   rx_bardec = 0,
    input  wire         rx_masknp,
    // FPGA から PC へ
    input  wire         tx_sop,
    input  wire         tx_eop,
    input  wire [255:0] tx_data,
    input  wire [7:0]   tx_valid,
    output reg          tx_wait = 1'b0
);
    integer errors = 0, n_wr = 0, n_cpl = 0;
    integer wait_pct = 0;               // 待たせる割合（%）
    reg hold = 1'b0;                    // 1 の間はずっと待たせる
    reg [63:0] base = 0;                // 書いてよい 1 MB の頭
    reg [31:0] mem [0:262143];
    reg ev = 1'b0;
    reg [19:0] ev_off = 0;
    integer ev_len = 0;
    integer i;
    initial for (i = 0; i < 262144; i = i + 1) mem[i] = 32'hDEADBEEF;

    // 出している読出し（札ごと）
    reg [255:0] rq_open = 0;
    reg [9:0] rq_len [0:255];
    reg [11:0] rq_bc [0:255];
    reg [6:0] rq_la [0:255];
    reg [31:0] rq_data [0:255];         // 答えの最初の語（PC から見た値）
    reg [31:0] rq_last [0:255];
    reg [2:0] rq_stat [0:255];

    function [31:0] bs(input [31:0] v);
        bs = {v[7:0], v[15:8], v[23:16], v[31:24]};
    endfunction
    task bad(input string s);
        begin
            errors = errors + 1;
            if (errors < 20) $display("NG %0t %s", $time, s);
        end
    endtask

    // ---------------------------------------------------------------- 送られた TLP を受ける
    reg [31:0] dw [0:63];
    integer nd = 0;
    reg open = 1'b0, held = 1'b0;
    reg [265:0] was = 0;
    integer k, len, hl;
    reg [63:0] a;
    task finish_tlp;
        reg [2:0] fmt;
        reg [4:0] typ;
        begin
            fmt = dw[0][31:29];
            typ = dw[0][28:24];
            len = dw[0][9:0];
            hl = fmt[0] ? 4 : 3;
            if (dw[0][23:10] != 14'd0 && typ == 5'd0) bad("MWr の頭の余りの bit");
            if (typ == 5'd0 && fmt[2:1] == 2'b01) begin
                a = fmt[0] ? {dw[2], dw[3]} : {32'd0, dw[2]};
                if (fmt[0] && dw[2] == 32'd0) bad("4 GB より下なのに頭が 4 語");
                if (nd != hl + len) bad("MWr の長さが合わない");
                if (len == 0 || len > 32) bad("MWr が 128 byte を超える");
                if (dw[1][31:16] != BUSDEV) bad("MWr の要求元");
                if (dw[1][3:0] != 4'hF || dw[1][7:4] != (len == 1 ? 4'h0 : 4'hF)) bad("MWr のバイト許可");
                if ((a[11:0] + len * 4) > 4096) bad("MWr が 4 KB の境をまたぐ");
                if (a[63:20] != base[63:20]) bad("MWr が置き場の外");
                else for (k = 0; k < len; k = k + 1) mem[a[19:2] + k] = bs(dw[hl + k]);
                n_wr = n_wr + 1;
                ev_off = a[19:0];
                ev_len = len;
                ev = ~ev;
            end else if (typ == 5'b01010) begin
                k = dw[2][15:8];
                if (!rq_open[k]) bad("出していない読出しの答え");
                if (dw[2][31:16] != 16'h0018) bad("答えの要求元");
                if (dw[1][31:16] != BUSDEV) bad("答えの答えた側");
                rq_stat[k] = dw[1][15:13];
                if (fmt == 3'b010) begin
                    if (dw[1][15:13] != 3'd0) bad("データのある答えの状態");
                    if (len != rq_len[k] || nd != 3 + len) bad("答えの長さ");
                    if (dw[1][11:0] != rq_bc[k]) bad("答えの残りの byte の数");
                    if (dw[2][6:0] != rq_la[k]) bad("答えの番地の下");
                    rq_data[k] = bs(dw[3]);
                    rq_last[k] = bs(dw[2 + len]);
                end else begin
                    if (fmt != 3'b000 || nd != 3 || dw[1][15:13] != 3'd1) bad("データのない答え");
                end
                rq_open[k] = 1'b0;
                n_cpl = n_cpl + 1;
            end else begin
                bad("知らない TLP");
            end
        end
    endtask
    always @(posedge clk) begin
        tx_wait <= hold || ($urandom_range(99) < wait_pct);
        // 待たせた拍は、次の周期も同じでなければならない
        if (held && was != {tx_sop, tx_eop, tx_data, tx_valid}) bad("待ちの間に値が変わった");
        held <= tx_valid != 8'd0 && tx_wait;
        was <= {tx_sop, tx_eop, tx_data, tx_valid};
        if (tx_valid == 8'd0 && (tx_sop || tx_eop)) bad("valid のない sop・eop");
        if (tx_valid != 8'd0 && !tx_wait) begin
            if (tx_sop == open) bad("sop の位置");
            if (tx_sop) nd = 0;
            if (!tx_eop && tx_valid != 8'hFF) bad("途中の拍が 8 語そろっていない");
            for (k = 0; k < 8; k = k + 1) begin
                if (tx_valid[7 - k]) begin
                    if (k > 0 && !tx_valid[8 - k]) bad("valid が続いていない");
                    dw[nd] = tx_data[(7 - k) * 32 +: 32];
                    nd = nd + 1;
                end
            end
            open = !tx_eop;
            if (tx_eop) finish_tlp;
        end
    end

    // ---------------------------------------------------------------- 読み書きを出す
    task put(input [31:0] w0, input [31:0] w1, input [31:0] w2, input [31:0] w3, input [31:0] w4, input [7:0] v);
        begin
            rx_sop <= 1'b1;
            rx_valid <= v;
            rx_data <= {w0, w1, w2, w3, w4, 96'd0};
            rx_bardec <= 6'h01;
            @(posedge clk);
            rx_sop <= 1'b0;
            rx_valid <= 8'd0;
        end
    endtask
    task wr32(input [19:0] off, input [31:0] v, input a64);
        if (a64) put({3'b011, 29'd1}, {16'h0018, 8'd0, 8'h0F}, 32'h5, {12'hC00, off}, bs(v), 8'hF8);
        else put({3'b010, 29'd1}, {16'h0018, 8'd0, 8'h0F}, {12'hC00, off}, bs(v), 0, 8'hF0);
    endtask
    // 読出しを 1 つ出す（待たない）
    task rd_go(input [19:0] off, input [9:0] n, input [3:0] fbe, input [3:0] lbe, input [7:0] tag, input a64);
        integer lo, hi;
        reg [3:0] e;
        begin
            while (rx_masknp) @(posedge clk);
            lo = fbe[0] ? 0 : fbe[1] ? 1 : fbe[2] ? 2 : fbe[3] ? 3 : 0;
            e = n == 1 ? fbe : lbe;
            hi = e[3] ? 0 : e[2] ? 1 : e[1] ? 2 : 3;
            if (rq_open[tag]) bad("札が重なった");
            rq_open[tag] = 1'b1;
            rq_len[tag] = n;
            rq_bc[tag] = (n == 1 && fbe == 0) ? 12'd1 : n * 4 - lo - hi;
            rq_la[tag] = {off[6:2], 2'd0} + lo;
            if (a64) put({3'b001, 5'd0, 14'd0, n}, {16'h0018, tag, lbe, fbe}, 32'h5, {12'hC00, off}, 0, 8'hF0);
            else put({3'b000, 5'd0, 14'd0, n}, {16'h0018, tag, lbe, fbe}, {12'hC00, off}, 0, 0, 8'hE0);
        end
    endtask
    task rd32(input [19:0] off, output [31:0] v);
        integer t;
        begin
            rd_go(off, 10'd1, 4'hF, 4'h0, 8'hFE, 1'b0);
            for (t = 0; t < 100000 && rq_open[8'hFE]; t = t + 1) @(posedge clk);
            if (rq_open[8'hFE]) begin bad("読出しの答えが来ない"); rq_open[8'hFE] = 1'b0; end
            v = rq_data[8'hFE];
        end
    endtask

    // ---------------------------------------------------------------- カートリッジ（common/pcie_ctl.v の 0x40〜）
    // +cart_a・+cart_b があれば cart_a.hex・cart_b.hex（1 MB を 32 bit の語で。sim.py の write_cart）を入れる
    reg [31:0] img [0:524287];
    reg [1:0] have = 2'b00;
    reg started = 1'b0;                 // 2 台を放した
    reg ready = 1'b0, go = 1'b1;        // 放す前に ready を立て、go が 1 になるのを待つ
    // 1 台ぶんの 1 MB を行ごとに書き、読み返して検査値を比べる
    task cart_load(input integer un);
        integer i, j;
        reg [255:0] acc, w;
        reg [31:0] v;
        begin
            acc = 256'd0;
            if (have[un]) begin
                wr32(20'h4C, {15'd0, un[0], 16'h8000}, 1'b0);
                for (i = 0; i < 32768; i = i + 1) begin
                    for (j = 0; j < 8; j = j + 1) begin
                        w[32 * j +: 32] = img[{un[0], i[14:0], j[2:0]}];
                        wr32(20'h50, w[32 * j +: 32], 1'b0);
                    end
                    acc = {acc[254:0], acc[255]} ^ w;
                end
                rd32(20'h54, v);
                if (v[1]) bad("カートリッジの行を捨てた");
                wr32(20'h4C, {15'd0, un[0], 16'h8000}, 1'b0);
                wr32(20'h54, 32'd32768, 1'b0);
                do rd32(20'h54, v); while (v[0]);
                for (j = 0; j < 8; j = j + 1) begin
                    rd32(20'h60 + 4 * j, v);
                    if (v != acc[32 * j +: 32]) bad("カートリッジの検査値");
                end
                $display("  %0d 台目のカートリッジを DDR3 に置いて読み返した（%0d µs）", un + 1, $time / 1000);
            end
        end
    endtask
    // +romload で、2 台を止めたまま、共有の ROM の文字 ROM を rom_new.hex（32 KB。1 行に 1 byte）に書き換える（DR-271）。8 語ごとに
    // 1 つ読んで、列が空くのを待つ
    reg [7:0] rimg [0:32767];
    task rom_load;
        integer i;
        reg [31:0] v;
        begin
            $readmemh("rom_new.hex", rimg);
            for (i = 0; i < 32768; i = i + 1) begin
                wr32(20'hBC, {1'b1, i[14:0], 8'd0, rimg[i]}, 1'b0);
                if (i % 8 == 7) rd32(20'h54, v);
            end
            $display("  文字 ROM を書き換えた（%0d µs）", $time / 1000);
        end
    endtask
    // boot µs だけカートリッジなしで動かし、1 台目を動かしたまま 2 台目に入れ、次に 1 台目にも入れて、同時に放す
    // （# の待ちの後は時計の縁にそろえる。終わりが縁と同じ時刻だと、put の書込みが消える）
    // doc なら、放すときに 2 台とも DOC 子基板を挿す（DR-264）
    task cart_start(input integer boot, input doc);
        integer i;
        reg [31:0] v;
        begin
            have = {$test$plusargs("cart_b") != 0, $test$plusargs("cart_a") != 0};
            if (have[0]) $readmemh("cart_a.hex", img, 0, 262143);
            if (have[1]) $readmemh("cart_b.hex", img, 262144, 524287);
            do rd32(20'h54, v); while (!v[2]);
            for (i = 0; i < boot; i = i + 1) #1000;
            @(posedge clk);
            wr32(20'h40, 32'h12, 1'b0);
            #100000;
            @(posedge clk);
            cart_load(1);
            wr32(20'h40, 32'h13, 1'b0);
            #100000;
            @(posedge clk);
            cart_load(0);
            if ($test$plusargs("romload")) rom_load;
            ready = 1'b1;
            while (!go) @(posedge clk);
            wr32(20'h40, {25'd0, {2{doc}}, 1'b1, have, 2'b11}, 1'b0);
            #2000;
            @(posedge clk);
            started = 1'b1;
            wr32(20'h40, {24'd0, $test$plusargs("cut") != 0, {2{doc}}, 1'b1, have, 2'b00}, 1'b0);
        end
    endtask
endmodule

`default_nettype wire
