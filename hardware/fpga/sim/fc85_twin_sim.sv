// SPDX-License-Identifier: CERN-OHL-P-2.0
// 模擬の top（sim.py --twin）：fc85 の 2 台（common/fc85_twin.v）を、2 台で 1 つの DDR3 の口（tang138k/xm_ddr3.v の
// N＝2）と DDR3 の IP の模型（ddr3_model.v）で動かす。台ごとに、フレームの終わりに 1 行を出す：
//   A|B F <フレーム> C <CRC> L <late> B <バスエラー> P <命令の番地> X <入れた行> Y <止めた周期> Z <xm_st>
//     D <DAC の値の列の終わったブロックの数> <最後のブロックの検査値（dac_crc.v）>
// PCIE＝1（sim.py --pcie）なら、画面と音を common/pcie_twin.v で PC の側の模型（pcie_host.sv）に送り、着いたフレームの
// 画素とパレットから CRC を数え直して、フレームの記録の CRC と突き合わせる：
//   P<台> F <フレーム> C <記録の CRC> <数え直した CRC>
// このときカートリッジは DDR3 に置く（DR-263）。はじめはカートリッジなしで動かし（+boot=<µs>。既定 3,000）、PC の側から、
// 1 台目を動かしたまま 2 台目を止めて像（cart_b.hex）を入れ、次に 1 台目も止めて像（cart_a.hex）を入れ、読み返した
// 検査値を確かめてから、2 台を同時に放す。上の行と MIDI の記録は、放した後の分だけを出す。
// +pcmidi で、PC の側から 2 台目の MIDI IN に byte を送る。台の MIDI OUT の byte（PC の記憶の 0xA0000 の輪）は、
// 着いた順に pcmidi_a.txt・pcmidi_b.txt に出す。
// +romload で、2 台を放す前に文字 ROM を書き換える。+cut で、2 台目の OUT → 1 台目の IN を切る。+pbends で、2 台を放す前に
// pbends.txt の行「番地 値」（16 進。BAR0 の 80〜FC）を書き、10 µs 後の 2 台の設定を BEND の行に出し、pfactory.txt で戻す（DR-271）。
// +pcin で、放した後に pcin.txt の行「µs byte」を 1 台目の MIDI IN に送る。
// NTSC＝1（sim.py --ntsc）なら、NTSC の出力（common/ntsc_out.v。設計 fc85_twin_ntsc_138k と同じ形）を 74.1667 MHz で動かし、
// DDR3 の画の読み（1 ラインごとに 24 行）を 2 台の読み書きと競わせる。終わりに、出したフィールドと間に合わなかったラインの数を出す。
// 観察は台ごとの 1 台の時計の縁で取る。2 台とも +frames=<数> のフレームに着いたら終える。
`timescale 1ns/1ps
`default_nettype none

module fc85_twin_sim #(
    parameter integer ROM_AW = 13,
    parameter integer CART_AW = 0,
    parameter integer CART_B_AW = 0,
    parameter integer PCIE = 0,
    parameter integer NTSC = 0,
    parameter integer DOC = 0           // DOC 子基板を 2 台に挿す（sim.py --doc。PCIE では PC の側から）
);
    reg clk = 1'b0;
    always #10 clk = ~clk;

    wire sysf, xok;
    wire [1:0] xcv, xcr, xcw, xrv, xrr;
    wire [39:0] xca;
    wire [31:0] xcd;
    wire [3:0] xcm, xst;
    wire [511:0] xrd;
    wire uart_tx, tmds_clk_p, tmds_clk_n;
    wire [2:0] tmds_d_p, tmds_d_n;
    wire [1:0] tap_clk, tap_px_we, tap_pal_we, tap_fe;
    wire [15:0] tap_px_x, tap_px_y;
    wire [7:0] tap_px_idx, tap_pal_idx;
    wire [23:0] tap_pal_rgb;
    wire [567:0] tap_snap;
    wire tap_a_tog;
    wire [31:0] tap_a_l, tap_a_r;
    wire [1:0] ctl_hold, ctl_cart, ctl_doc, ctl_rxd, ctl_txd;
    wire [31:0] ctl_pad;
    wire [1:0] bw_we;
    wire [35:0] bw_d;
    wire ctl_link, ctl_cut, tclk, hwe, hfull, hrv, hrr;
    wire [273:0] hwd;
    wire [255:0] hrd;
    wire started;                       // 比べるフレームが始まった
    fc85_twin #(.ROM_AW(ROM_AW), .CART_AW(CART_AW), .CART_B_AW(CART_B_AW), .CART_EXT(PCIE),
                .DOC(DOC), .BEND(PCIE)) dut (
        .clk(clk), .uart_tx(uart_tx), .uart_rx(1'b1),
        .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n),
        .sysf_o(sysf), .xm_ok(xok), .xm_cv(xcv), .xm_cr(xcr), .xm_cw(xcw), .xm_ca(xca), .xm_cd(xcd), .xm_cm(xcm),
        .xm_rv(xrv), .xm_rr(xrr), .xm_rd(xrd), .xm_st(xst),
        .ctl_hold(ctl_hold), .ctl_cart(ctl_cart), .ctl_doc(ctl_doc), .ctl_pad(ctl_pad), .ctl_link(ctl_link), .ctl_cut(ctl_cut), .ctl_rxd(ctl_rxd),
        .bw_clk(tclk), .bw_we(bw_we), .bw_d(bw_d),
        .ctl_txd(ctl_txd),
        .tap_clk(tap_clk), .tap_px_we(tap_px_we), .tap_px_x(tap_px_x), .tap_px_y(tap_px_y), .tap_px_idx(tap_px_idx),
        .tap_pal_we(tap_pal_we), .tap_pal_idx(tap_pal_idx), .tap_pal_rgb(tap_pal_rgb), .tap_fe(tap_fe),
        .tap_snap(tap_snap), .tap_a_tog(tap_a_tog), .tap_a_l(tap_a_l), .tap_a_r(tap_a_r),
        .dbg_ask(), .dbg_tx(1'b1)
    );

    generate
        if (PCIE != 0) begin : g_pcie
            reg tc = 1'b0;
            always #5 tc = ~tc;
            assign tclk = tc;
            wire rx_sop, masknp, tx_sop, tx_eop, tx_wait;
            wire [255:0] rx_data, tx_data;
            wire [7:0] rx_valid, tx_valid;
            wire [5:0] rx_bardec;
            pcie_twin #(.ROM_AW(ROM_AW), .BEND(1)) px (
                .tap_clk(tap_clk), .tap_px_we(tap_px_we), .tap_px_x(tap_px_x), .tap_px_y(tap_px_y), .tap_px_idx(tap_px_idx),
                .tap_pal_we(tap_pal_we), .tap_pal_idx(tap_pal_idx), .tap_pal_rgb(tap_pal_rgb), .tap_fe(tap_fe),
                .tap_snap(tap_snap), .tap_a_tog(tap_a_tog), .tap_a_l(tap_a_l), .tap_a_r(tap_a_r), .sysf(sysf),
                .ctl_hold(ctl_hold), .ctl_cart(ctl_cart), .ctl_doc(ctl_doc), .ctl_pad(ctl_pad), .ctl_link(ctl_link), .ctl_cut(ctl_cut), .ctl_rxd(ctl_rxd),
                .bw_we(bw_we), .bw_d(bw_d),
                .ctl_txd(ctl_txd), .ddr_ok(xok),
                .hwe(hwe), .hwd(hwd), .hfull(hfull), .hrv(hrv), .hrr(hrr), .hrd(hrd),
                .clk(tclk), .rx_sop(rx_sop), .rx_data(rx_data), .rx_valid(rx_valid), .rx_bardec(rx_bardec),
                .rx_err(8'd0), .rx_masknp(masknp), .tx_sop(tx_sop), .tx_eop(tx_eop), .tx_data(tx_data),
                .tx_valid(tx_valid), .tx_wait(tx_wait), .ltssm(5'h10), .linkup(1'b1), .busdev(13'h0060),
                .credp(32'd0), .crednp(32'd0), .credcpl(32'd0), .dbg_h(), .dbg_n()
            );
            pcie_host #(.BUSDEV(16'h0300)) host (
                .clk(tclk), .rx_sop(rx_sop), .rx_data(rx_data), .rx_valid(rx_valid), .rx_bardec(rx_bardec),
                .rx_masknp(masknp), .tx_sop(tx_sop), .tx_eop(tx_eop), .tx_data(tx_data), .tx_valid(tx_valid),
                .tx_wait(tx_wait)
            );
            reg [31:0] v;
            integer boot, k;
            assign started = host.started;
            initial begin
                repeat (100) @(posedge tclk);
                host.wait_pct = 30;
                host.base = 64'h00000000_40000000;
                host.wr32(20'h10, 32'h40000000, 1'b0);
                host.wr32(20'h08, 32'd1, 1'b0);
                if (!$value$plusargs("boot=%d", boot)) boot = 3000;
                host.cart_start(boot, DOC != 0);
                if ($test$plusargs("pcin")) begin : pcin
                    // pcin.txt の行「放してからの µs byte」（10 進と 16 進）を、1 台目の MIDI IN に送る
                    integer f, at, b;
                    realtime t0;
                    t0 = $realtime;
                    f = $fopen("pcin.txt", "r");
                    while ($fscanf(f, "%d %h", at, b) == 2) begin
                        while (($realtime - t0) < at * 1000.0) #1000;
                        @(posedge tclk);
                        host.wr32(20'h48, {24'd0, b[7:0]}, 1'b0);
                    end
                    $fclose(f);
                end
                if ($test$plusargs("pcmidi")) for (k = 0; k < 4000; k = k + 1) begin
                    // 長さの違う間を置いて、鍵を押す・離す
                    host.rd32(20'h48, v);
                    if (!v[1]) host.wr32(20'h48, {23'd0, 1'b1,
                                                  k % 3 == 0 ? 8'h90 : k % 3 == 1 ? 8'(48 + k / 6 % 24) : k % 6 == 2 ? 8'd100 : 8'd0}, 1'b0);
                    #($urandom_range(600000, 100000));
                    @(posedge tclk);
                end
            end
            initial if ($test$plusargs("pbends")) begin : pbends
                // 2 台を放す前に、ベンドの設定を書いて BEND の行に出し、工場出荷の値に戻す
                integer f, a, n, k;
                reg [31:0] v;
                host.go = 1'b0;
                wait (host.ready);
                for (n = 0; n < 2; n = n + 1) begin
                    f = $fopen(n == 0 ? "pbends.txt" : "pfactory.txt", "r");
                    k = 0;
                    while ($fscanf(f, "%h %h", a, v) == 2) begin
                        @(posedge tclk);
                        host.wr32(a[19:0], v, 1'b0);
                        k = k + 1;
                        if (k % 8 == 0) host.rd32(20'h54, v);
                    end
                    $fclose(f);
                    #10000;
                    @(posedge tclk);
                    $display("BEND A %h %h %b %h %h %h %h %h %h", dut.u0.doc_half, dut.u0.adp_per,
                             {dut.u0.sig_level, dut.u0.fifo_or0, dut.u0.fifo_or1, dut.u0.sig_one}, dut.u0.ca_map, dut.u0.adp_map, dut.u0.a_map,
                             dut.u0.ad_map, dut.u0.ch_map, dut.u0.cd_map);
                    $display("BEND B %h %h %b %h %h %h %h %h %h", dut.u1.doc_half, dut.u1.adp_per,
                             {dut.u1.sig_level, dut.u1.fifo_or0, dut.u1.fifo_or1, dut.u1.sig_one}, dut.u1.ca_map, dut.u1.adp_map, dut.u1.a_map,
                             dut.u1.ad_map, dut.u1.ch_map, dut.u1.cd_map);
                end
                host.go = 1'b1;
            end
            // 台の MIDI OUT
            integer pa, pb;
            initial begin
                pa = $fopen("pcmidi_a.txt", "w");
                pb = $fopen("pcmidi_b.txt", "w");
            end
            always @(host.ev) if (host.ev_off[19:13] == 7'h50 && started) begin : midi_out
                reg [31:0] mw;
                mw = host.mem[host.ev_off[19:2]];
                if (mw[16]) $fdisplay(pa, "%02x", mw[7:0]);
                if (mw[17]) $fdisplay(pb, "%02x", mw[15:8]);
            end
            task frame_in(input [19:0] at);
                reg [31:0] c, w, p;
                reg [15:0] v;
                integer x, y, b;
                begin
                    c = 32'hFFFFFFFF;
                    for (y = 0; y < 192; y = y + 1) for (x = 0; x < 256; x = x + 1) begin
                        w = host.mem[{at[19:16], y[7:0], 1'b0, x[7:3]}];
                        w = w >> {x[2:0], 2'b00};
                        p = host.mem[{at[19:16], y[7:0], 3'b100, w[3:1]}];
                        v = w[0] ? p[31:16] : p[15:0];
                        for (b = 15; b >= 0; b = b - 1)
                            c = (c[31] ^ v[b]) ? ({c[30:0], 1'b0} ^ 32'h04C11DB7) : {c[30:0], 1'b0};
                    end
                    w = host.mem[at[19:2] + 18'd1];
                    $display("P%0d F %0d C %08x %08x", at[18], w[31:16], host.mem[at[19:2] + 18'd2], c);
                end
            endtask
            always @(host.ev) if (!host.ev_off[19] && host.ev_off[15:0] == 16'hC000 && started) frame_in(host.ev_off);
            final begin
                $fclose(pa);
                $fclose(pb);
                $display("  PCIE 書込み %0d、模型の誤り %0d", host.n_wr, host.errors);
                $writememh("pcie_mem.hex", host.mem);
            end
        end else begin : g_nopcie
            assign {ctl_hold, ctl_cart, ctl_doc, ctl_pad, ctl_link, ctl_rxd} = {2'b00, 2'b00, 2'b11, 32'd0, 1'b1, 2'b11};
            assign {tclk, hwe, hwd, hrr, ctl_cut, bw_we, bw_d} = 0;
            assign started = 1'b1;
        end
    endgenerate

    wire clk_x1, calib, cmd_ready, cmd_en, wr_data_rdy, wr_go, rd_data_valid;
    wire [2:0] cmd;
    wire [28:0] addr;
    wire [255:0] wr_data, rd_data;
    wire [31:0] wr_mask;
    reg vclk = 1'b0;
    wire vwe, vfull, vrv, vrr;
    wire [16:0] vwa;
    wire [255:0] vrd;
    generate
        if (NTSC != 0) begin : g_ntsc
            wire [31:0] st;
            always #6.7415 vclk = ~vclk;
            ntsc_out nt (.clk(vclk), .ctl({8'd77, 7'd1, 17'h02800}), .st(st), .we(vwe), .wa(vwa), .full(vfull), .rv(vrv), .rr(vrr),
                         .rd(vrd), .q());
            integer n = 0;
            always @(posedge vclk) if (vrr) n = n + 1;
            final $display("  NTSC フィールド %0d、読んだ行 %0d、間に合わなかったライン %0d", st[15:0], n, st[23:16]);
        end else begin : g_nontsc
            assign {vwe, vwa, vrr} = 0;
        end
    endgenerate
    xm_ddr3 #(.N(2), .HOST(PCIE), .VID(NTSC)) xm (
        .vclk(vclk), .vwe(vwe), .vwa(vwa), .vfull(vfull), .vrv(vrv), .vrr(vrr), .vrd(vrd),
        .clk48(sysf), .ok(xok), .cv(xcv), .cr(xcr), .cw(xcw), .ca(xca), .cd(xcd), .cm(xcm),
        .rv(xrv), .rr(xrr), .rd(xrd), .st(xst),
        .hclk(tclk), .hwe(hwe), .hwd(hwd), .hfull(hfull), .hrv(hrv), .hrr(hrr), .hrd(hrd),
        .clk_x1(clk_x1), .calib(calib), .cmd_ready(cmd_ready), .cmd(cmd), .cmd_en(cmd_en), .addr(addr),
        .wr_data_rdy(wr_data_rdy), .wr_data(wr_data), .wr_data_en(wr_go), .wr_data_mask(wr_mask),
        .rd_data(rd_data), .rd_data_valid(rd_data_valid)
    );
    ddr3_model ddr (
        .clk_x1(clk_x1), .calib(calib), .cmd_ready(cmd_ready), .cmd(cmd), .cmd_en(cmd_en), .addr(addr),
        .wr_data_rdy(wr_data_rdy), .wr_data(wr_data), .wr_data_en(wr_go), .wr_data_mask(wr_mask),
        .rd_data(rd_data), .rd_data_valid(rd_data_valid)
    );

    integer frames_max;
    initial begin
        if (!$value$plusargs("frames=%d", frames_max)) frames_max = 10;
    end
    reg done0 = 1'b0, done1 = 1'b0;
    always @(posedge dut.u0.sys_o) begin
        if (dut.u0.frame_end && !done0 && started) begin
            $display("A F %0d C %08x L %0d B %0d P %06x X %0d Y %0d Z %0d D %0d %08x", dut.u0.frames, dut.u0.crc, dut.u0.late,
                     dut.u0.berr, dut.u0.pc, dut.u0.xm_fills, dut.u0.xm_stops, xst, dut.u0.dac_n,
                     dut.u0.dac_crc);
            if (dut.u0.frames >= frames_max) done0 <= 1'b1;
        end
    end
    always @(posedge dut.u1.sys_o) begin
        if (dut.u1.frame_end && !done1 && started) begin
            $display("B F %0d C %08x L %0d B %0d P %06x X %0d Y %0d Z %0d D %0d %08x", dut.u1.frames, dut.u1.crc, dut.u1.late,
                     dut.u1.berr, dut.u1.pc, dut.u1.xm_fills, dut.u1.xm_stops, xst, dut.u1.dac_n,
                     dut.u1.dac_crc);
            if (dut.u1.frames >= frames_max) done1 <= 1'b1;
        end
    end
    always @(posedge clk) if (done0 && done1) $finish;
    // 1 台の時計が実時間に付いているか（DR-283）：止めない 50 MHz の 25 周期に 24 回。ずれは、まだ返していない待ちだけ
    longint nf = 0, n0 = 0, n1 = 0;
    int top0 = 0, top1 = 0;
    always @(posedge dut.u0.sys_o) n0 = n0 + 1;
    always @(posedge dut.u1.sys_o) n1 = n1 + 1;
    always @(negedge sysf) begin
        nf = nf + 1;
        if (int'(dut.u0.g_xmem.xm.g_pace.lag) > top0) top0 = int'(dut.u0.g_xmem.xm.g_pace.lag);
        if (int'(dut.u1.g_xmem.xm.g_pace.lag) > top1) top1 = int'(dut.u1.g_xmem.xm.g_pace.lag);
    end
    mix_check #("A") mc0 (.clk(sysf), .on(dut.u0.doc_on && started), .tog(dut.u0.a_tog), .doc(dut.u0.doc_l), .adp(dut.u0.adpcm_signal), .q(dut.u0.a_l));
    mix_check #("B") mc1 (.clk(sysf), .on(dut.u1.doc_on && started), .tog(dut.u1.a_tog), .doc(dut.u1.doc_l), .adp(dut.u1.adpcm_signal), .q(dut.u1.a_l));
    final $display("  実時間からの遅れ（µs）：終わりに A %.2f、B %.2f。いちばん遅れたとき A %.1f、B %.1f", real'(nf * 24 - n0 * 25) / 1200.0,
                   real'(nf * 24 - n1 * 25) / 1200.0, top0 / 48.0, top1 / 48.0);
    // 台が動き出さなければ、いつまでも終わらない：予定の時間を大きく過ぎたら打ち切る
    initial begin
        #1;
        repeat (frames_max + 5) #17000000;
        $display("NG 予定の時間に終わらない（A %0d、B %0d フレーム、止めている %b・%b、DDR3 %b）", dut.u0.frames, dut.u1.frames,
                 dut.u0.por, dut.u1.por, xst);
        $finish;
    end

    // +midilog で、台ごとの ACIA の線の 1 文字を midi_a.txt・midi_b.txt に出す（形は fc85_sim.sv の midi.txt）
    integer ma = 0, mb = 0;
    initial if ($test$plusargs("midilog")) begin
        ma = $fopen("midi_a.txt", "w");
        mb = $fopen("midi_b.txt", "w");
    end
    longint ka = 0, ja = 0, kb = 0, jb = 0;
    longint nja = -1, njb = -1;             // 前の文字を受け終える前に始まった、次の文字の縁（DR-278）
    always @(posedge dut.u0.sys_o) begin
        if (dut.u0.t0) ka = 0;
        else if (dut.u0.io.g_acia.acia.tick) begin
            if (dut.u0.io.g_acia.acia.rx_start) begin
                if (dut.u0.io.g_acia.acia.rb) nja = ka; else ja = ka;
            end
            if (dut.u0.io.g_acia.acia.rx_done) begin
                if (ma != 0 && started) $fdisplay(ma, "R %0d %02x", ja, dut.u0.io.g_acia.acia.rx_byte);
                if (nja >= 0) ja = nja;
                nja = -1;
            end
            if (ma != 0 && started && dut.u0.io.g_acia.acia.tx_done) $fdisplay(ma, "T %0d %02x", ka, dut.u0.io.g_acia.acia.tx_byte);
            ka = ka + 1;
        end
    end
    always @(posedge dut.u1.sys_o) begin
        if (dut.u1.t0) kb = 0;
        else if (dut.u1.io.g_acia.acia.tick) begin
            if (dut.u1.io.g_acia.acia.rx_start) begin
                if (dut.u1.io.g_acia.acia.rb) njb = kb; else jb = kb;
            end
            if (dut.u1.io.g_acia.acia.rx_done) begin
                if (mb != 0 && started) $fdisplay(mb, "R %0d %02x", jb, dut.u1.io.g_acia.acia.rx_byte);
                if (njb >= 0) jb = njb;
                njb = -1;
            end
            if (mb != 0 && started && dut.u1.io.g_acia.acia.tx_done) $fdisplay(mb, "T %0d %02x", kb, dut.u1.io.g_acia.acia.tx_byte);
            kb = kb + 1;
        end
    end
endmodule

// 48 kHz の標本（L）が、DOC の和の平均になっているか（DR-283）：標本の周期の全部で平均した値（回路は初めの 1,000 周期で
// 平均し、1 標本遅れて出す）に ADPCM を足したものと比べ、大きさの比と差を出す
module mix_check #(parameter string NAME = "A") (
    input wire clk, input wire on, input wire tog,
    input wire signed [18:0] doc, input wire signed [11:0] adp, input wire signed [15:0] q
);
    reg t = 1'b0;
    real s = 0, m = 0, w, ee = 0, qe = 0, dd = 0;
    int n = 0, k = 0, lo = 1000000, hi = 0;
    longint cyc = 0;
    always @(negedge clk) begin
        if (tog != t) begin
            t = tog;
            w = m * 0.2501 + real'(int'(adp) >>> 2) * 4.0;
            if (on && k > 4 && w < 32000.0 && w > -32000.0) begin
                ee += w * w;
                qe += w * real'(q);
                dd += (w - real'(q)) * (w - real'(q));
            end
            if (on) begin
                k++;
                cyc += longint'(n);
                if (n < lo && k > 1) lo = n;
                if (n > hi && k > 1) hi = n;
            end
            m = n != 0 ? s / n : 0;
            s = 0;
            n = 0;
        end
        s += real'(doc);
        n++;
    end
    final if (k > 5) $display("  %s の音：%0d 標本（周期 %0d〜%0d、平均 %.4f）、大きさの比 %.4f、実効値 %.1f、差 %.2f", NAME, k, lo, hi, real'(cyc) / k,
                              ee > 0 ? qe / ee : 0.0, $sqrt(ee / k), $sqrt(dd / k));
endmodule

`default_nettype wire
