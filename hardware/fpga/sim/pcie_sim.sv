// SPDX-License-Identifier: CERN-OHL-P-2.0
// PCI Express で送る部分（common/pcie_twin.v）の模擬。決まった式の画面と音を出す 2 台の代わりと、
// PC の側の模型（pcie_host.sv）をつなぎ、PC の記憶に着いたフレームと音を、式の値と 1 語ずつ突き合わせる。
// py hardware/fpga/sim_pcie.py が組んで走らせる。手順は 4 つに分かれ（+part=1〜4。1 画面と音、2 PC からの指図、3 詰まりと
// リンク切れ、4 描いている途中のリセット）、同時に走らせられる。最後の行は RESULT PASS か RESULT FAIL。
`timescale 1ns/1ps
`default_nettype none

// 画面の代わり：video_out.v と同じ順（ラインの頭でパレット 16 色、次に画素を約 9 周期に 1 つ、フレームの終わり）で出す
module pcie_sim_unit #(
    parameter integer U = 0
) (
    input  wire         clk48,
    input  wire         stop,           // 1 台の時計を止める
    input  wire         cut,            // 描いている途中でも画面の頭に戻す（1 台のリセット）
    output wire         clk,
    output reg          px_we = 1'b0,
    output reg  [7:0]   px_x = 0,
    output reg  [7:0]   px_y = 0,
    output reg  [3:0]   px_idx = 0,
    output reg          pal_we = 1'b0,
    output reg  [3:0]   pal_idx = 0,
    output reg  [11:0]  pal_rgb = 0,
    output reg          frame_end = 1'b0,
    output wire [283:0] snap
);
    function [3:0] fpix(input integer u, input [15:0] f, input [7:0] y, input [7:0] x);
        reg [31:0] h;
        begin
            h = {f, y, x} * 32'h9E3779B1 + u * 32'h12345;
            fpix = h[31:28] ^ h[15:12];
        end
    endfunction
    function [11:0] fpal(input integer u, input [15:0] f, input [7:0] y, input [3:0] i);
        reg [31:0] h;
        begin
            h = {f, y, 4'd0, i} * 32'h85EBCA6B + u * 32'h777;
            fpal = h[27:16];
        end
    endfunction
    function [283:0] fsnap(input integer u, input [15:0] f);
        reg [31:0] h;
        begin
            h = {f, f} * 32'hC2B2AE35 + u;
            fsnap = {f, h, h[15:0], h[3:0], h[31:16], h[23:0], ~h, h ^ 32'h55, {h, ~h}, h[20:5], h + 32'd1};
        end
    endfunction

    reg gate = 1'b1;
    always @(negedge clk48) gate <= !stop;
    assign clk = clk48 && gate;
    reg [15:0] frames = 0;
    assign snap = fsnap(U, frames);
    reg [3:0] div = 0;
    reg [8:0] dot = 0;
    reg [7:0] ras = 0;
    reg [4:0] pk = 5'd16;
    wire [7:0] y = ras - 8'd4;
    always @(posedge clk) begin
        px_we <= 1'b0;
        pal_we <= 1'b0;
        frame_end <= 1'b0;
        div <= div == 4'd8 ? 4'd0 : div + 4'd1;
        if (div == 4'd8) begin
            dot <= dot == 9'd341 ? 9'd0 : dot + 9'd1;
            if (dot == 9'd341) ras <= ras == 8'd199 ? 8'd0 : ras + 8'd1;
            if (dot == 9'd0 && ras == 8'd0) begin
                frame_end <= 1'b1;
                frames <= frames + 16'd1;
            end
            if (dot == 9'd20 && ras >= 8'd4 && ras < 8'd196) pk <= 5'd0;
            if (dot >= 9'd64 && dot < 9'd320 && ras >= 8'd4 && ras < 8'd196) begin
                px_we <= 1'b1;
                px_x <= dot[7:0] - 8'd64;
                px_y <= y;
                px_idx <= fpix(U, frames, y, dot[7:0] - 8'd64);
            end
        end
        if (!pk[4]) begin
            pal_we <= 1'b1;
            pal_idx <= pk[3:0];
            pal_rgb <= fpal(U, frames, y, pk[3:0]);
            pk <= pk + 5'd1;
        end
        if (cut) begin
            div <= 4'd0;
            dot <= 9'd0;
            ras <= 8'd0;
            pk <= 5'd16;
        end
    end
endmodule

// 台の外の記憶の口の代わり：xmem.v と同じ約束（頼みは cv・cr、行は rv・rr。読みは 2 つまで）で、自分の 256 行に語を書き、
// 行を読んで、書いた値と比べる。flood の間は休まず書く
module pcie_sim_mem #(
    parameter integer U = 0
) (
    input  wire         clk,
    input  wire         ok,
    input  wire         run,
    input  wire         flood,
    output reg          cv = 1'b0,
    input  wire         cr,
    output reg          cw = 1'b0,
    output reg  [19:0]  ca = 0,
    output reg  [15:0]  cd = 0,
    output reg  [1:0]   cm = 0,
    input  wire         rv,
    output wire         rr,
    input  wire [255:0] rd
);
    reg [255:0] sh [0:255];
    reg [255:0] q [0:1];                // 読みを頼んだときの正しい値
    integer i, n_rd = 0, n_bad = 0;
    reg [1:0] w = 0, r = 0;
    initial for (i = 0; i < 256; i = i + 1) sh[i] = 256'd0;
    assign rr = rv;
    always @(posedge clk) begin
        if (rv) begin
            n_rd = n_rd + 1;
            if (rd != q[r[0]]) n_bad = n_bad + 1;
            r = r + 2'd1;
        end
        if (cv && cr) begin
            if (cw) begin
                if (cm[0]) sh[ca[11:4]][{ca[3:0], 4'd0} +: 8] = cd[7:0];
                if (cm[1]) sh[ca[11:4]][{ca[3:0], 4'd8} +: 8] = cd[15:8];
            end else begin
                q[w[0]] = sh[ca[11:4]];
                w = w + 2'd1;
            end
        end
        if (!cv || cr) begin
            cv <= ok && (flood || (run && $urandom_range(3) == 0));
            cw <= flood || (w - r) != 2'd0 || $urandom_range(3) != 0;
            ca <= {8'd0, 12'($urandom)};
            cd <= 16'($urandom);
            cm <= 2'($urandom);
        end
    end
endmodule

module pcie_sim;
    reg clk48 = 1'b0, clk = 1'b0;
    always #10.416 clk48 = ~clk48;
    initial begin
        #3.3;
        forever #5 clk = ~clk;
    end

    // ---------------------------------------------------------------- 2 台の代わりと音
    reg [1:0] stop = 0;
    always @(posedge clk48) stop <= {$urandom_range(99) < 7, $urandom_range(99) < 3};
    wire [1:0] uc, px_we, pal_we, fe;
    reg [1:0] cut = 2'b00;
    wire [15:0] px_x, px_y;
    wire [7:0] px_idx, pal_idx;
    wire [23:0] pal_rgb;
    wire [567:0] snap;
    genvar u;
    generate
        for (u = 0; u < 2; u = u + 1) begin : g
            pcie_sim_unit #(.U(u)) v (
                .clk48(clk48), .stop(stop[u]), .cut(cut[u]), .clk(uc[u]), .px_we(px_we[u]), .px_x(px_x[u*8 +: 8]),
                .px_y(px_y[u*8 +: 8]), .px_idx(px_idx[u*4 +: 4]), .pal_we(pal_we[u]), .pal_idx(pal_idx[u*4 +: 4]),
                .pal_rgb(pal_rgb[u*12 +: 12]), .frame_end(fe[u]), .snap(snap[u*284 +: 284])
            );
        end
    endgenerate
    reg [9:0] ac = 0;
    reg tog = 1'b0;
    reg [15:0] tick = 0;
    reg [31:0] a_l = 0, a_r = 0;
    always @(posedge clk48) begin
        ac <= ac == 10'd999 ? 10'd0 : ac + 10'd1;
        if (ac == 10'd999) begin
            tog <= ~tog;
            tick <= tick + 16'd1;
            a_l <= {tick ^ 16'h5A5A, tick};
            a_r <= {tick + 16'h1234, ~tick};
        end
    end

    // ---------------------------------------------------------------- 送る部分と PC の側
    wire rx_sop, masknp, tx_sop, tx_eop, tx_wait;
    wire [255:0] rx_data, tx_data;
    wire [7:0] rx_valid, tx_valid;
    wire [5:0] rx_bardec;
    reg linkup = 1'b0;
    wire [1:0] hold, cart, doc, rxd;
    wire [31:0] pad;
    wire [1:0] bw_we;
    wire [35:0] bw_d;
    wire link, dcut, xok, hwe, hfull, hrv, hrr;
    wire [273:0] hwd;
    wire [255:0] hrd;
    integer n_bw = 0;
    reg [37:0] l_bw = 38'd0;
    always @(posedge clk) if (bw_we != 2'b00) begin
        n_bw = n_bw + 1;
        l_bw = {bw_we, bw_d};
    end
    pcie_twin #(.ROM_AW(13), .BEND(1)) dut (
        .tap_clk(uc), .tap_px_we(px_we), .tap_px_x(px_x), .tap_px_y(px_y), .tap_px_idx(px_idx), .tap_pal_we(pal_we),
        .tap_pal_idx(pal_idx), .tap_pal_rgb(pal_rgb), .tap_fe(fe), .tap_snap(snap),
        .sysf(clk48), .tap_a_tog(tog), .tap_a_l(a_l), .tap_a_r(a_r),
        .ctl_hold(hold), .ctl_cart(cart), .ctl_doc(doc), .ctl_pad(pad), .ctl_link(link), .ctl_cut(dcut), .bw_we(bw_we), .bw_d(bw_d), .ctl_rxd(rxd), .ctl_txd({rxd[0], rxd[1]}),
        .ddr_ok(xok), .hwe(hwe), .hwd(hwd), .hfull(hfull), .hrv(hrv), .hrr(hrr), .hrd(hrd),
        .clk(clk), .rx_sop(rx_sop), .rx_data(rx_data), .rx_valid(rx_valid), .rx_bardec(rx_bardec), .rx_err(8'd0),
        .rx_masknp(masknp), .tx_sop(tx_sop), .tx_eop(tx_eop), .tx_data(tx_data), .tx_valid(tx_valid), .tx_wait(tx_wait),
        .ltssm(5'h10), .linkup(linkup), .busdev(13'h0060), .credp(32'h80400200), .crednp(32'h11), .credcpl(32'h22),
        .dbg_h(), .dbg_n()
    );
    pcie_host #(.BUSDEV(16'h0300)) host (
        .clk(clk), .rx_sop(rx_sop), .rx_data(rx_data), .rx_valid(rx_valid), .rx_bardec(rx_bardec), .rx_masknp(masknp),
        .tx_sop(tx_sop), .tx_eop(tx_eop), .tx_data(tx_data), .tx_valid(tx_valid), .tx_wait(tx_wait)
    );

    // ---------------------------------------------------------------- 2 台への指図の先：DDR3 と、その口を使う 2 台の代わり
    wire [1:0] xcv, xcr, xcw, xrv, xrr;
    wire [39:0] xca;
    wire [31:0] xcd;
    wire [3:0] xcm;
    wire [511:0] xrd;
    reg mrun = 1'b0, flood = 1'b0;
    generate
        for (u = 0; u < 2; u = u + 1) begin : gm
            pcie_sim_mem #(.U(u)) x (
                .clk(clk48), .ok(xok), .run(mrun), .flood(flood), .cv(xcv[u]), .cr(xcr[u]), .cw(xcw[u]), .ca(xca[u*20 +: 20]),
                .cd(xcd[u*16 +: 16]), .cm(xcm[u*2 +: 2]), .rv(xrv[u]), .rr(xrr[u]), .rd(xrd[u*256 +: 256])
            );
        end
    endgenerate
    wire clk_x1, calib, cmd_ready, cmd_en, wr_data_rdy, wr_go, rd_data_valid;
    wire [2:0] cmd;
    wire [28:0] addr;
    wire [255:0] wr_data, rd_data;
    wire [31:0] wr_mask;
    xm_ddr3 #(.N(2), .HOST(1)) xm (
        .clk48(clk48), .ok(xok), .cv(xcv), .cr(xcr), .cw(xcw), .ca(xca), .cd(xcd), .cm(xcm), .rv(xrv), .rr(xrr), .rd(xrd),
        .st(), .hclk(clk), .hwe(hwe), .hwd(hwd), .hfull(hfull), .hrv(hrv), .hrr(hrr), .hrd(hrd),
        .clk_x1(clk_x1), .calib(calib), .cmd_ready(cmd_ready), .cmd(cmd), .cmd_en(cmd_en), .addr(addr),
        .wr_data_rdy(wr_data_rdy), .wr_data(wr_data), .wr_data_en(wr_go), .wr_data_mask(wr_mask),
        .rd_data(rd_data), .rd_data_valid(rd_data_valid)
    );
    ddr3_model ddr (
        .clk_x1(clk_x1), .calib(calib), .cmd_ready(cmd_ready), .cmd(cmd), .cmd_en(cmd_en), .addr(addr),
        .wr_data_rdy(wr_data_rdy), .wr_data(wr_data), .wr_data_en(wr_go), .wr_data_mask(wr_mask),
        .rd_data(rd_data), .rd_data_valid(rd_data_valid)
    );

    // 台の MIDI OUT（ここでは相手の台の MIDI IN の線）が PC に着いた列と、語の置き場の順
    reg [7:0] mq [0:1][0:255];
    reg lossy = 1'b0;                   // 捨ててよい間（長く詰まらせた後）
    integer mn [0:1];
    initial begin mn[0] = 0; mn[1] = 0; end
    reg [10:0] mlast = 0;
    reg mseen = 1'b0;
    reg [31:0] mword = 0;
    task check_midi(input [19:0] at);
        integer j;
        begin
            mword = m(at);
            if (mseen && !lossy && at[12:2] != mlast + 11'd1) bad("MIDI の語の位置");
            mlast = at[12:2];
            mseen = 1'b1;
            if (mword[31:24] != 8'd0) bad("MIDI の語の上");
            for (j = 0; j < 2; j = j + 1) if (mword[16 + j]) begin
                mq[j][mn[j] & 255] = mword[8 * j +: 8];
                mn[j] = mn[j] + 1;
            end
        end
    endtask

    // ---------------------------------------------------------------- 着いたフレームと音を見る
    integer errors = 0, frames_ok = 0, lines_ok = 0, lines_old = 0, ticks_ok = 0, gaps = 0;
    reg swapped = 1'b0;
    task bad(input string s);
        begin
            errors = errors + 1;
            if (errors < 20) $display("NG %0t %s", $time, s);
        end
    endtask
    function [31:0] m(input [19:0] off);
        m = swapped ? host.bs(host.mem[off[19:2]]) : host.mem[off[19:2]];
    endfunction
    reg [15:0] lastf [0:1];
    reg seen [0:1];
    initial begin seen[0] = 0; seen[1] = 0; end
    task check_frame(input integer un, input [19:0] at);
        reg [15:0] f;
        reg [283:0] s;
        reg [31:0] w, e;
        integer y, x, wrong;
        begin
            f = m(at + 20'h4) >> 16;
            if (m(at) != 32'h46433835) bad("記録の頭");
            if (m(at + 20'h2C) != {f, ~f}) bad("記録の終わりの印");
            if (at[17:16] != f[1:0] - 2'd1) bad("記録の置き場");
            if (seen[un] && !lossy && f != lastf[un] + 16'd1) bad("フレームが飛んだ");
            seen[un] = 1'b1;
            lastf[un] = f;
            s = g[0].v.fsnap(un, f);
            if (m(at + 20'h8) != s[267:236]) bad("記録の CRC");
            if (m(at + 20'hC) != {s[235:220], s[215:200]}) bad("記録の 3");
            if (m(at + 20'h10) != {s[219:216], 4'd0, s[199:176]}) bad("記録の 4");
            if ({m(at + 20'h14), m(at + 20'h18)} != s[175:112]) bad("記録の 5・6");
            if ({m(at + 20'h1C), m(at + 20'h20)} != s[111:48]) bad("記録の 7・8");
            if (m(at + 20'h24) != {s[47:32], 16'd0} || m(at + 20'h28) != s[31:0]) bad("記録の 9・10");
            wrong = 0;
            for (y = 0; y < 192; y = y + 1) begin
                w = m({at[19:16], y[7:0], 8'hA0});
                if (w != {f - 16'd1, 8'd0, y[7:0]}) begin
                    if (!lossy) bad("ラインの印");
                    lines_old = lines_old + 1;
                end else begin
                    for (x = 0; x < 256; x = x + 1) begin
                        w = m({at[19:16], y[7:0], 1'b0, x[7:3], 2'b00});
                        if (w[4 * (x & 7) +: 4] != g[0].v.fpix(un, f - 16'd1, y[7:0], x[7:0])) wrong = wrong + 1;
                    end
                    for (x = 0; x < 16; x = x + 1) begin
                        w = m({at[19:16], y[7:0], 4'h8 + {3'd0, x[3]}, x[2:1], 2'b00});
                        e = x[0] ? w[31:16] : w[15:0];
                        if (e != {20'd0, g[0].v.fpal(un, f - 16'd1, y[7:0], x[3:0])}) wrong = wrong + 1;
                    end
                    lines_ok = lines_ok + 1;
                end
            end
            if (wrong != 0) bad($sformatf("台 %0d フレーム %0d の画素・パレットが %0d 個違う", un, f, wrong));
            frames_ok = frames_ok + 1;
        end
    endtask
    reg [15:0] nextt = 0;
    reg tseen = 1'b0;
    task check_audio;
        reg [31:0] tot;
        integer j;
        reg [19:0] o;
        reg [15:0] t;
        begin
            tot = m(20'h90000);
            for (j = 4; j > 0; j = j - 1) begin
                o = 20'h80000 + {4'd0, tot[12:0] - j[12:0], 3'd0};
                t = m(o);
                if (m(o) != {~t, t} || m(o + 20'd4) != {t + 16'h1234, t ^ 16'h5A5A}) bad("音の標本の中身");
                if (tseen && t != nextt) begin
                    gaps = gaps + 1;
                    if (!lossy) bad("音の標本が飛んだ");
                end
                nextt = t + 16'd1;
                tseen = 1'b1;
                ticks_ok = ticks_ok + 1;
            end
        end
    endtask
    always @(host.ev) begin
        if (host.ev_off == 20'h90000) check_audio;
        else if (host.ev_off[19:13] == 7'h50) check_midi(host.ev_off);
        else if (host.ev_off < 20'h80000 && host.ev_off[15:0] == 16'hC000) check_frame(host.ev_off[18], host.ev_off);
    end

    // ---------------------------------------------------------------- 2 台への指図（pcie_ctl.v）
    integer t, mark, lost = 0;
    reg [31:0] v;
    reg [255:0] ln [0:2047];
    // n 行を番号 at から休まず書き、読み返した検査値を比べる。strict が 0 なら、捨てた印と検査値の食い違いが合うことを見る
    task lines(input [16:0] at, input integer n, input strict);
        integer i, j;
        reg [255:0] acc, got;
        reg [31:0] n0;
        begin
            host.rd32(20'h54, n0);
            acc = 256'd0;
            host.wr32(20'h4C, {15'd0, at}, 1'b0);
            for (i = 0; i < n; i = i + 1) begin
                for (j = 0; j < 8; j = j + 1) begin
                    ln[i][32 * j +: 32] = $urandom;
                    host.wr32(20'h50, ln[i][32 * j +: 32], j[0]);
                end
                acc = {acc[254:0], acc[255]} ^ ln[i];
            end
            expect32(20'h4C, {15'd0, at + n[16:0]});
            host.rd32(20'h54, v);
            if (strict && v[1]) bad("行を捨てた");
            if (!v[1] && v[31:16] != 16'(n0[31:16] + n)) bad("受けた行の数");
            if (v[1]) lost = lost + 1;
            flood = 1'b0;
            host.wr32(20'h4C, {15'd0, at}, 1'b0);
            host.wr32(20'h54, n, 1'b0);
            j = v[1];
            do host.rd32(20'h54, v); while (v[0]);
            for (i = 0; i < 8; i = i + 1) host.rd32(20'h60 + 4 * i, got[32 * i +: 32]);
            if ((got != acc) != (j != 0)) bad("行の検査値");
        end
    endtask
    task control;
        integer i, j, k0, k1;
        reg [255:0] got;
        begin
            expect32(20'h40, 32'hD110);
            expect32(20'h44, 32'h0);
            do host.rd32(20'h54, v); while (!v[2]);
            mrun = 1'b1;
            // 台とパッド
            for (i = 0; i < 256; i = i + 1) begin
                host.wr32(20'h40, i, 1'b0);
                j = $urandom;
                host.wr32(20'h44, j, 1'b0);
                expect32(20'h40, 32'hD100 | i);
                expect32(20'h44, j);
                if ({dcut, doc, link, cart, hold} != i[7:0] || pad != j) bad("台とパッドの線");
            end
            // ベンドの設定：80〜BC は 1 台目、C0〜FC は 2 台目の線に、番地と値が 1 回ずつ出る
            for (i = 0; i < 32; i = i + 1) begin
                j = $urandom;
                n_bw = 0;
                host.wr32(20'h80 + 4 * i, j, 1'b0);
                expect32(20'h40, 32'hD1FF);
                if (n_bw != 1 || l_bw != {i[4] ? 2'b10 : 2'b01, i[3:0], j}) bad("ベンドの設定の線");
            end
            host.wr32(20'h40, 32'h10, 1'b0);
            // 台が使っている間に、カートリッジの置き場に書いて読む
            lines({1'b0, 16'h8000}, 2000, 1'b1);
            lines({1'b1, 16'h8000}, 2000, 1'b1);
            lines({1'b1, 16'hFFF0}, 16, 1'b1);
            for (i = 0; i < 16; i = i + 1) begin
                host.wr32(20'h4C, 32'h1FFF0 + i, 1'b0);
                host.wr32(20'h54, 32'd1, 1'b0);
                do host.rd32(20'h54, v); while (v[0]);
                for (j = 0; j < 8; j = j + 1) host.rd32(20'h60 + 4 * j, got[32 * j +: 32]);
                if (got != ln[i]) bad("1 行の読出し");
            end
            // 台が休まず書くと、行を捨てることがある。そのときは印が立つ
            for (i = 0; i < 4; i = i + 1) begin
                flood = 1'b1;
                lines({i[0], 16'h9000}, 500, 1'b0);
            end
            if (lost == 0) bad("詰まらせたのに行を捨てていない");
            repeat (20000) @(posedge clk);
            mrun = 1'b0;
            repeat (3000) @(posedge clk);
            if (gm[0].x.n_bad + gm[1].x.n_bad != 0 || gm[0].x.n_rd < 1000 || gm[1].x.n_rd < 1000) bad("台の側の記憶の値");
            $display("  台を動かしたまま行を書いて読む：台の側の読み %0d・%0d、食い違い %0d・%0d、詰まらせて捨てた回 %0d/4",
                     gm[0].x.n_rd, gm[1].x.n_rd, gm[0].x.n_bad, gm[1].x.n_bad, lost);
            // MIDI：1 台目に 64＋8 byte（列があふれる）、2 台目に 40 byte
            k0 = mn[0];
            k1 = mn[1];
            expect32(20'h48, 32'h0C);
            for (i = 0; i < 72; i = i + 1) host.wr32(20'h48, {24'd0, 8'(i * 37 + 5)}, 1'b0);
            for (i = 0; i < 40; i = i + 1) host.wr32(20'h48, {23'd0, 1'b1, 8'(i * 91 + 7)}, 1'b0);
            host.rd32(20'h48, v);
            if (v[5:0] != 6'b01_00_01) bad("MIDI の列の印");
            for (i = 0; i < 24000 && v[3:0] != 4'hC; i = i + 1) begin
                repeat (100) @(posedge clk);
                host.rd32(20'h48, v);
            end
            repeat (60000) @(posedge clk);
            // 列は 64 byte で、はじめの 1 つはすぐ線に出るので 65 個入る
            if (mn[1] - k1 != 65 || mn[0] - k0 != 40) bad($sformatf("MIDI の数 %0d・%0d", mn[1] - k1, mn[0] - k0));
            for (i = 0; i < 65; i = i + 1) if (mq[1][(k1 + i) & 255] != 8'(i * 37 + 5)) bad("1 台目の MIDI の値");
            for (i = 0; i < 40; i = i + 1) if (mq[0][(k0 + i) & 255] != 8'(i * 91 + 7)) bad("2 台目の MIDI の値");
            if (!v[4]) bad("MIDI を捨てた印");
            host.wr32(20'h40, 32'h12, 1'b0);
            expect32(20'h48, 32'h0C);
            repeat (20000) @(posedge clk);
            if (mword[23:18] != 6'b10_00_11) bad("語の印");
            host.wr32(20'h40, 32'h10, 1'b0);
            $display("  MIDI：1 台目へ %0d byte、2 台目へ %0d byte", mn[1] - k1, mn[0] - k0);
        end
    endtask

    // ---------------------------------------------------------------- 手順
    task expect32(input [19:0] off, input [31:0] e);
        begin
            host.rd32(off, v);
            if (v != e) bad($sformatf("BAR %05x：%08x（%08x のはず）", off, v, e));
        end
    endtask
    task start(input [63:0] b, input sw);
        begin
            host.base = b;
            swapped = sw;
            seen[0] = 0; seen[1] = 0; tseen = 0; mseen = 0;
            host.wr32(20'h10, b[31:0], 1'b0);
            host.wr32(20'h14, b[63:32], 1'b1);
            host.wr32(20'h08, {30'd0, sw, 1'b1}, 1'b0);
        end
    endtask
    task halt;
        begin
            host.wr32(20'h08, 32'd0, 1'b0);
            repeat (2000) @(posedge clk);
        end
    endtask
    task frames(input integer n);
        begin
            mark = frames_ok;
            t = 0;
            while (frames_ok < mark + 2 * n && t < 4000000 * (n + 2)) begin @(posedge clk); t = t + 1; end
            if (frames_ok < mark + 2 * n) bad("フレームが来ない");
        end
    endtask
    integer part;
    initial begin
        if (!$value$plusargs("part=%d", part)) part = 1;
        repeat (200) @(posedge clk);
        // つながる前は、書いても送らない
        host.wr32(20'h08, 32'd1, 1'b0);
        expect32(20'h08, 32'd0);
        linkup = 1'b1;
        repeat (10) @(posedge clk);
        // ---- register と、いろいろな読出し
        expect32(20'h00, 32'h46433835);
        expect32(20'h04, 32'h00020003);
        expect32(20'h0C, 32'h00000030);
        host.wr32(20'h18, 32'h01234567, 1'b0);
        expect32(20'h18, 32'h01234567);
        host.wr32(20'h18, 32'h89ABCDEF, 1'b1);
        expect32(20'h18, 32'h89ABCDEF);
        host.wr32(20'h118, 32'h0, 1'b0);
        expect32(20'h18, 32'h89ABCDEF);
        expect32(20'h118, 32'h0);
        expect32(20'h38, 32'h00000060);
        for (t = 0; t < 16; t = t + 1) host.rd_go(20'h00, 10'd1, t[3:0], 4'h0, t[7:0], t[0]);
        for (t = 0; t < 16; t = t + 1)
            host.rd_go(20'h10, 10'd4, 4'hF << t[1:0], 4'hF >> t[3:2], 8'd16 + t[7:0], t[0]);
        host.rd_go(20'h00, 10'd16, 4'hF, 4'hF, 8'd40, 1'b0);
        host.rd_go(20'h00, 10'd32, 4'hF, 4'hF, 8'd41, 1'b1);
        host.rd_go(20'h00, 10'd33, 4'hF, 4'hF, 8'd42, 1'b0);
        for (t = 0; t < 20000 && host.rq_open != 0; t = t + 1) @(posedge clk);
        if (host.rq_open != 0) bad("答えのない読出しがある");
        if (host.rq_data[40] != 32'h46433835 || host.rq_stat[42] != 3'd1) bad("まとめた読出し");
        if (host.n_wr != 0) bad("送る前に書いた");
        if (part == 1) pictures;
        else if (part == 2) begin
            // ---- 2 台への指図。画面と音も流したまま
            host.wait_pct = 50;
            start(64'h00000000_23400000, 1'b0);
            control;
            halt;
        end else if (part == 3) stalls;
        else resets;
        if (part < 3 && (lines_old != 0 || gaps != 0)) bad("待ちだけで組を捨てた");
        $display("  %0d：書込み %0d、答え %0d、模型の誤り %0d、中身の誤り %0d", part, host.n_wr, host.n_cpl, host.errors, errors);
        if (errors + host.errors == 0) $display("RESULT PASS");
        else $display("RESULT FAIL");
        $finish;
    end
    task pictures; begin
        // ---- 32 bit の番地、待ちなし
        start(64'h00000000_A5700000, 1'b0);
        frames(3);
        halt;
        $display("  32 bit の番地、待ちなし：フレーム %0d、ライン %0d、音 %0d", frames_ok, lines_ok, ticks_ok);
        // ---- 64 bit の番地、半分を待たせる、読出しも混ぜる
        host.wait_pct = 50;
        start(64'h00000012_34500000, 1'b0);
        fork
            frames(3);
            repeat (400) begin
                repeat ($urandom_range(9000)) @(posedge clk);
                expect32(20'h14, 32'h00000012);
            end
        join
        halt;
        $display("  64 bit の番地、待ち 50 %%：フレーム %0d、ライン %0d、音 %0d、読出しの答え %0d", frames_ok, lines_ok,
                 ticks_ok, host.n_cpl);
        // ---- バイトの順を逆に、9 割を待たせる
        host.wait_pct = 90;
        start(64'h00000000_00100000, 1'b1);
        frames(2);
        halt;
        $display("  バイトの順を逆に、待ち 90 %%：フレーム %0d、ライン %0d、音 %0d", frames_ok, lines_ok, ticks_ok);
    end endtask
    task resets; begin
        // ---- 1 台ずつ、ラインの途中でリセットに入る：書きかけのラインは残らず、次のフレームから元に戻る
        host.wait_pct = 20;
        start(64'h00000000_35500000, 1'b0);
        frames(1);
        lossy = 1'b1;
        wait (g[0].v.ras == 8'd90 && g[0].v.dot == 9'd107);
        @(negedge clk48) cut[0] = 1'b1;
        repeat (50) @(negedge clk48);
        cut[0] = 1'b0;
        wait (g[1].v.ras == 8'd120 && g[1].v.dot == 9'd290);
        @(negedge clk48) cut[1] = 1'b1;
        repeat (50) @(negedge clk48);
        cut[1] = 1'b0;
        frames(3);
        lossy = 1'b0;
        frames(2);
        halt;
        $display("  ラインの途中でリセット：フレーム %0d、ライン %0d", frames_ok, lines_ok);
    end endtask
    task stalls; begin
        // ---- 3 ms 詰まらせる：捨てるが、着いたものは正しく、あとは元に戻る
        host.wait_pct = 20;
        start(64'h00000000_7FF00000, 1'b0);
        frames(1);
        lossy = 1'b1;
        host.hold = 1'b1;
        #3000000;
        host.hold = 1'b0;
        frames(5);
        mark = lines_old;
        if (mark == 0) bad("詰まらせたのに捨てていない");
        lossy = 1'b0;
        frames(2);
        $display("  3 ms 詰まらせた後：古いままのライン %0d、音の飛び %0d、そのあとのフレーム %0d", mark, gaps, frames_ok);
        // ---- つながりが切れたら止まり、パッドは離した形になる
        host.wr32(20'h44, 32'hFFFFFFFF, 1'b0);
        expect32(20'h44, 32'hFFFFFFFF);
        linkup = 1'b0;
        repeat (3000) @(posedge clk);
        mark = host.n_wr;
        repeat (300000) @(posedge clk);
        if (host.n_wr != mark) bad("切れても送り続けた");
        if (pad != 32'd0) bad("切れてもパッドが残った");
        linkup = 1'b1;
        repeat (10) @(posedge clk);
        expect32(20'h08, 32'd0);
    end endtask
endmodule

`default_nettype wire
