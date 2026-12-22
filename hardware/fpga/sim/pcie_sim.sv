// SPDX-License-Identifier: CERN-OHL-P-2.0
// PCI Express で送る部分（common/pcie_twin.v）の模擬。決まった式の画面と音を出す 2 台の代わりと、
// PC の側の模型（pcie_host.sv）をつなぎ、PC の記憶に着いたフレームと音を、式の値と 1 語ずつ突き合わせる。
// py hardware/fpga/sim_pcie.py が組んで走らせる。最後の行は RESULT PASS か RESULT FAIL。
`timescale 1ns/1ps
`default_nettype none

// 画面の代わり：video_out.v と同じ順（ラインの頭でパレット 16 色、次に画素を約 9 周期に 1 つ、フレームの終わり）で出す
module pcie_sim_unit #(
    parameter integer U = 0
) (
    input  wire         clk48,
    input  wire         stop,           // 1 台の時計を止める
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
    wire [15:0] px_x, px_y;
    wire [7:0] px_idx, pal_idx;
    wire [23:0] pal_rgb;
    wire [567:0] snap;
    genvar u;
    generate
        for (u = 0; u < 2; u = u + 1) begin : g
            pcie_sim_unit #(.U(u)) v (
                .clk48(clk48), .stop(stop[u]), .clk(uc[u]), .px_we(px_we[u]), .px_x(px_x[u*8 +: 8]),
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
    pcie_twin dut (
        .tap_clk(uc), .tap_px_we(px_we), .tap_px_x(px_x), .tap_px_y(px_y), .tap_px_idx(px_idx), .tap_pal_we(pal_we),
        .tap_pal_idx(pal_idx), .tap_pal_rgb(pal_rgb), .tap_fe(fe), .tap_snap(snap),
        .sysf(clk48), .tap_a_tog(tog), .tap_a_l(a_l), .tap_a_r(a_r),
        .clk(clk), .rx_sop(rx_sop), .rx_data(rx_data), .rx_valid(rx_valid), .rx_bardec(rx_bardec), .rx_err(8'd0),
        .rx_masknp(masknp), .tx_sop(tx_sop), .tx_eop(tx_eop), .tx_data(tx_data), .tx_valid(tx_valid), .tx_wait(tx_wait),
        .ltssm(5'h10), .linkup(linkup), .busdev(13'h0060), .credp(32'h80400200), .crednp(32'h11), .credcpl(32'h22),
        .dbg_h(), .dbg_n()
    );
    pcie_host #(.BUSDEV(16'h0300)) host (
        .clk(clk), .rx_sop(rx_sop), .rx_data(rx_data), .rx_valid(rx_valid), .rx_bardec(rx_bardec), .rx_masknp(masknp),
        .tx_sop(tx_sop), .tx_eop(tx_eop), .tx_data(tx_data), .tx_valid(tx_valid), .tx_wait(tx_wait)
    );

    // ---------------------------------------------------------------- 着いたフレームと音を見る
    integer errors = 0, frames_ok = 0, lines_ok = 0, lines_old = 0, ticks_ok = 0, gaps = 0;
    reg lossy = 1'b0;                   // 捨ててよい間（長く詰まらせた後）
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
        else if (host.ev_off < 20'h80000 && host.ev_off[15:0] == 16'hC000) check_frame(host.ev_off[18], host.ev_off);
    end

    // ---------------------------------------------------------------- 手順
    integer t, mark;
    reg [31:0] v;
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
            seen[0] = 0; seen[1] = 0; tseen = 0;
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
    initial begin
        repeat (200) @(posedge clk);
        // つながる前は、書いても送らない
        host.wr32(20'h08, 32'd1, 1'b0);
        expect32(20'h08, 32'd0);
        linkup = 1'b1;
        repeat (10) @(posedge clk);
        // ---- register と、いろいろな読出し
        expect32(20'h00, 32'h46433835);
        expect32(20'h04, 32'h00010002);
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
        if (lines_old != 0 || gaps != 0) bad("待ちだけで組を捨てた");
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
        // ---- つながりが切れたら止まる
        linkup = 1'b0;
        repeat (3000) @(posedge clk);
        mark = host.n_wr;
        repeat (300000) @(posedge clk);
        if (host.n_wr != mark) bad("切れても送り続けた");
        linkup = 1'b1;
        repeat (10) @(posedge clk);
        expect32(20'h08, 32'd0);
        $display("  書込み %0d、答え %0d、模型の誤り %0d、中身の誤り %0d", host.n_wr, host.n_cpl, host.errors, errors);
        if (errors + host.errors == 0) $display("RESULT PASS");
        else $display("RESULT FAIL");
        $finish;
    end
endmodule

`default_nettype wire
