// SPDX-License-Identifier: CERN-OHL-P-2.0
// 模擬の top（sim.py）：fc85 の 1 台（common/fc85_core.v）を、48 MHz のクロックと SDRAM の模型（sdram_chip.v）で
// そのまま動かし、フレームの終わりごとに、板が USB シリアルに送る値と同じものを 1 行で出す：
//   F <フレーム> C <CRC> L <late> K <コマンド> W <VRAM の書込み> S <stalls> B <バスエラー> P <命令の番地>
// その後ろに描画の stalls の理由ごとの数、VRAM の待ちの最大、本体 DAC の値の列（D <終わったブロックの数> <最後のブロックの検査値>。dac_crc.v）を、次の行（空白で始める）に SDRAM の使い方を足す。
// XM＝1（sim.py --xm）なら、Main RAM と Staging RAM を外の記憶の模型（xm_model.v）に置き（fc85_core の XT）、
// 行に X（外から入れた行）と Y（1 台の時計を止めた周期）を足す。
// 観察はどれも 1 台の時計（dut.u.sys）の縁で数える（止めた周期は数えない）。+frames=<数> のフレームで終える。
`timescale 1ns/1ps
`default_nettype none

module fc85_sim #(
    parameter integer ROM_AW = 13,
    parameter integer CART_AW = 0,
    // fc85_core の口（既定は 138K 向け。sim.py --t20k で 20K の組立てと同じにする）
    parameter integer DRAW_EXT = 1,
    parameter integer DSP = 1,
    parameter integer FABRIC = 1,
    parameter integer VRAM_BRAM = 1,
    parameter integer AUDIO = 1,
    parameter integer TEMPORAL = 1,
    parameter integer XM = 0,
    parameter integer MIDI_LOOP = 0,   // MIDI OUT を MIDI IN に戻す（sim.py --midi）
    parameter integer DOC = 0,         // DOC 子基板を挿す（sim.py --doc）
    parameter integer BEND = 0         // ベンドの回路を置く（sim.py --script）
);
    reg clk = 1'b0;
    always #10 clk = ~clk;

    wire sclk, cke, cs_n, ras_n, cas_n, we_n;
    wire [1:0] ba;
    wire [10:0] sa;
    wire [3:0] dqm;
    wire [31:0] dq;
    wire [5:0] led;
    wire uart_tx, tmds_clk_p, tmds_clk_n;
    wire [2:0] tmds_d_p, tmds_d_n;
    wire xsys, xok, xcv, xcr, xcw, xrv, xrr;
    wire [19:0] xca;
    wire [15:0] xcd;
    wire [1:0] xcm;
    wire [255:0] xrd;

    fc85_core #(.ROM_AW(ROM_AW), .CART_AW(CART_AW), .DRAW_EXT(DRAW_EXT), .DSP(DSP), .FABRIC(FABRIC),
                .VRAM_BRAM(VRAM_BRAM), .AUDIO(AUDIO), .TEMPORAL(TEMPORAL), .XT(XM), .MIDI_LOOP(MIDI_LOOP),
                .DOC(DOC), .BEND(BEND)) dut (
        .clk(clk), .led(led), .uart_tx(uart_tx), .uart_rx(1'b1),
        .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n),
        .O_sdram_clk(sclk), .O_sdram_cke(cke), .O_sdram_cs_n(cs_n), .O_sdram_cas_n(cas_n),
        .O_sdram_ras_n(ras_n), .O_sdram_wen_n(we_n), .O_sdram_dqm(dqm), .O_sdram_addr(sa), .O_sdram_ba(ba),
        .IO_sdram_dq(dq),
        .sysf_o(xsys), .xm_ok(xok), .xm_cv(xcv), .xm_cr(xcr), .xm_cw(xcw), .xm_ca(xca), .xm_cd(xcd), .xm_cm(xcm),
        .xm_rv(xrv), .xm_rr(xrr), .xm_rd(xrd), .xm_st(4'd0)
    );
    sdram_chip chip (
        .clk(sclk), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n), .we_n(we_n), .ba(ba), .a(sa), .dqm(dqm), .dq(dq)
    );
    generate
        if (XM != 0) begin : g_xm
            xm_model xmm (
                .clk(xsys), .ok(xok), .cv(xcv), .cr(xcr), .cw(xcw), .ca(xca), .cd(xcd), .cm(xcm),
                .rv(xrv), .rr(xrr), .rd(xrd)
            );
        end else begin : g_noxm
            assign xok = 1'b0;
            assign xcr = 1'b0;
            assign xrv = 1'b0;
            assign xrd = 256'd0;
        end
    endgenerate

    integer frames_max;
    initial begin
        if (!$value$plusargs("frames=%d", frames_max)) frames_max = 10;
    end
    wire usys = dut.u.sys;             // 1 台の時計（XM のときは外の記憶を待つ間止まる）

    // 描画の stalls を理由ごとに数える（acrtc_draw.v の数える所と同じ条件）：
    //   so 次の ov までに tick の処理が済まない、sc CRCL の点の数が分からないまま比べた、
    //   sg 点の生成が間に合わない、sr 読んだ値か頼みの列の空きが間に合わない、sv CPY・SCPY の元の語の値が
    //   間に合わない（どれもフレーム 1 からの和）
    integer so = 0, sc = 0, sg = 0, sr = 0, sv = 0;
    integer sf = 0;                  // sr のうち頼みの列が満ちていたもの
    wire [2:0] dsq = dut.u.ac.draw.sq;
    always @(posedge usys) begin
        if (dut.u.ac.draw.ov && dut.u.ac.draw.run && dsq != 3'd0) so = so + 1;
        if (dsq == 3'd6 && dut.u.ac.draw.ops_active && !dut.u.ac.draw.gap_now) begin
            if (dut.u.ac.draw.cmp_unknown) sc = sc + 1;
            if (dut.u.ac.draw.free_t && !dut.u.ac.draw.half && !dut.u.ac.draw.oq_v0 && !dut.u.ac.draw.gen_done) sg = sg + 1;
            if (dut.u.ac.draw.free_t && dut.u.ac.draw.half && dut.u.ac.draw.oq_ro0 && !dut.u.ac.draw.have0) sv = sv + 1;
            if (dut.u.ac.draw.free_t && dut.u.ac.draw.half && !dut.u.ac.draw.oq_ro0 &&
                !(dut.u.ac.draw.oq_rmw0 && !dut.u.ac.draw.phase) &&
                ((dut.u.ac.draw.oq_rmw0 && !dut.u.ac.draw.have0) || dut.u.ac.draw.mq_full)) begin
                sr = sr + 1;
                if (dut.u.ac.draw.mq_full) sf = sf + 1;
            end
        end
    end
    // VRAM の頼みが答えを待った周期の数の最大（描画の頼みと先読みの頼み）
    integer vw = 0, vmax = 0;
    always @(posedge usys) begin
        if (dut.u.ac.v_req && !dut.u.ac.v_ack) vw = vw + 1;
        else begin
            if (vw > vmax) vmax = vw;
            vw = 0;
        end
    end
    // SDRAM の使い方（フレームごと）：68000、描画の読出し・書込み、表示の先読みの頼みの数と、busy の周期の数
    integer nc = 0, ndr = 0, ndw = 0, npf = 0, nbusy = 0;
    always @(posedge usys) begin
        if (dut.u.c_req) nc = nc + 1;
        if (dut.u.arb.v_go) begin
            if (!dut.u.ac.v_draw) npf = npf + 1;
            else if (dut.u.ac.v_we) ndw = ndw + 1;
            else ndr = ndr + 1;
        end
        if (dut.u.s_busy) nbusy = nbusy + 1;
    end

    // +btrace で、68000 のバスサイクルを btrace.txt に出す（エミュレータの試験 hostbus_trace の C の行に近い形）：
    //   C <AS が下がった CPU クロック> <番地> <DS> <RW> <種類> <AS が Low の間の CPU の立上りの数>
    // 種類は D（DTACK）、B（BERR）、V（VPA）。番地は A0 を出さない。CPU クロックは電源投入から数える。
    // 時刻を見る行（core の時刻。時刻 0 は fc85_host の t0 の周期の終わり＝エミュレータの時刻 0）：
    //   H <時刻>  HSYNC の始まり（エミュレータの記録の H と同じ）  S <時刻>  表示を始めた 2CLK の縁
    //   RQ <時刻>  Main RAM のリフレッシュの要求  E <時刻>  E↑（最初の 4 つ）  I <時刻> <レベル>  IPL の変わり目
    //   R・Q  リセットの解除と最初のリフレッシュの要求（CPU クロックと 16 MHz の縁の数）
    //   VB <時刻> <レベル>  映像の出力段の VBlank の変わり目（Temporal・Fabric が取る時点を測る。DR-244）
    integer btr = 0, nclk = 0, nlow = 0;
    reg as_d = 1'b1, bseen = 1'b0, vseen = 1'b0;
    reg [1:0] dseen = 0;
    reg [23:1] baddr = 0;
    reg brw = 1'b1;
    integer bat = 0;
    initial if ($test$plusargs("btrace")) btr = $fopen("btrace.txt", "w");
    // リセットの解除と、最初のリフレッシュの要求（CPU クロックの数と 16 MHz の縁の数）
    reg resn_d = 1'b0, rfq_d = 1'b1, rfq_seen = 1'b0;
    integer nedge = 0;
    always @(posedge usys) begin
        if (dut.u.en16) nedge = nedge + 1;
        resn_d <= dut.u.host.resn;
        rfq_d <= dut.u.host.rfqn;
        if (btr != 0 && !resn_d && dut.u.host.resn) $fdisplay(btr, "R %0d %0d", nclk, nedge);
        if (btr != 0 && rfq_d && !dut.u.host.rfqn && !rfq_seen) begin
            rfq_seen <= 1'b1;
            $fdisplay(btr, "Q %0d %0d", nclk, nedge);
        end
    end
    always @(posedge usys) begin
        if (dut.u.cpu_rise) nclk = nclk + 1;
        as_d <= dut.u.asn;
        if (as_d && !dut.u.asn) begin
            bat = nclk; nlow = 0; bseen = 1'b0; vseen = 1'b0; dseen = 0;
            baddr = dut.u.a; brw = dut.u.rw;
        end
        if (!dut.u.asn) begin
            if (dut.u.cpu_rise) nlow = nlow + 1;
            if (!dut.u.berrn) bseen = 1'b1;
            if (!dut.u.vpan) vseen = 1'b1;
            dseen = dseen | {~dut.u.udsn, ~dut.u.ldsn};
        end
        if (!as_d && dut.u.asn && btr != 0)
            $fdisplay(btr, "C %0d %06X %0d %0d %s %0d", bat, {baddr, 1'b0}, dseen, brw,
                      bseen ? "B" : vseen ? "V" : "D", nlow);
    end

    // +btrace で、Data Fabric の port 0・1・9 のアクセスのスロットも出す（エミュレータの記録 <名前>.fab・.fab1 と
    // 同じ形。port 1 は行の頭が G）：
    //   F <スロット> <ポート> <RW> <番地> <語> <終わり> <データ>
    // スロットの終わりの縁で OP にあるアクセス。データは、書込みは FD に出した値、読出しはその縁で IL が取る FD
    // （DR-246、DR-248）
    generate
        if (FABRIC != 0) begin : g_ftr
            longint fe = 0;          // 時刻 0 からの 48 MHz の縁の番号（スロット k の終わりは 12(k＋1)）
            always @(posedge usys) begin
                fe = dut.u.t0 ? 0 : fe + 1;
                if (btr != 0 && dut.u.g_fab.fab.sclk_ce && dut.u.g_fab.fab.op_v &&
                    (dut.u.g_fab.fab.op_port == 4'd0 || dut.u.g_fab.fab.op_port == 4'd1 ||
                     dut.u.g_fab.fab.op_port == 4'd9))
                    $fdisplay(btr, "%s %0d %0d %0d %04X %0d %0d %04X", dut.u.g_fab.fab.op_port == 4'd1 ? "G" : "F",
                              fe / 12 - 1, dut.u.g_fab.fab.op_port,
                              !dut.u.g_fab.fab.op_w, dut.u.g_fab.fab.pa, dut.u.g_fab.fab.op_w16, dut.u.g_fab.fab.ODN,
                              dut.u.g_fab.fab.fd);
            end
        end
    endgenerate

    // +vlog で、描画が VRAM に書いた語（番地と値）を vlog.txt に順に出す。68000 から ACRTC へのアクセスは
    //   acc <A1> <書込み> <値> <T1 の 2CLK の縁の時刻>
    // フレームの終わりは frame <n>
    integer vlog = 0;
    initial if ($test$plusargs("vlog")) vlog = $fopen("vlog.txt", "w");
    integer nticks = 0;
    longint ncyc = 0;                // 時刻 0（fc85_host の t0）からの 48 MHz の周期の数
    reg e_d = 1'b0;
    reg [2:0] ipl_d = 3'b111;
    reg vb_d = 1'b0;
    integer ne = 0;
    always @(posedge usys) begin
        if (dut.u.tick) nticks = nticks + 1;
        ncyc = dut.u.t0 ? 0 : ncyc + 1;
        // HSYNC の始まり（この周期の 2CLK の縁で dot が 0 になる）の時刻
        if (btr != 0 && dut.u.tick && dut.u.ac.disp.str && dut.u.ac.disp.wrap && dut.u.ac.disp.started)
            $fdisplay(btr, "H %0d", (ncyc - 1) * 315 + 2816 - dut.u.nco);
        if (btr != 0 && dut.u.tick && dut.u.ac.disp.str && !dut.u.ac.disp.started)
            $fdisplay(btr, "S %0d", (ncyc - 1) * 315 + 2816 - dut.u.nco);
        if (btr != 0 && rfq_d && !dut.u.host.rfqn) $fdisplay(btr, "RQ %0d", (ncyc - 1) * 315 + 315);
        // IPL の変わり目（この周期の頭で変わった：前の周期の終わりの時刻）
        ipl_d <= dut.u.host.ipln;
        if (btr != 0 && dut.u.host.ipln != ipl_d) $fdisplay(btr, "I %0d %0d", (ncyc - 1) * 315, ~dut.u.host.ipln & 3'd7);
        // video_out の VBlank の変わり目（この周期の頭で変わった：前の周期の終わりの時刻）
        vb_d <= dut.u.vo.vblank;
        if (btr != 0 && dut.u.vo.vblank != vb_d) $fdisplay(btr, "VB %0d %0d", (ncyc - 1) * 315, dut.u.vo.vblank);
        // E↑ の時刻（この周期の頭で E が変わった：前の周期の終わり）。エミュレータは 1890(10k＋5.5)
        e_d <= dut.u.host.cpu.E;
        if (btr != 0 && dut.u.host.cpu.E && !e_d && ne < 4) begin
            $fdisplay(btr, "E %0d", (ncyc - 1) * 315);
            ne = ne + 1;
        end
        // T1 の 2CLK の縁の時刻（エミュレータの時刻の単位。時刻 0 は t0 の周期の終わり。この周期の頭から nco の
        // 残りの後）
        if (vlog != 0 && dut.u.acc_t1)
            $fdisplay(vlog, "acc %0d %0d %04x %0d", dut.u.ac.a1, !dut.u.ac.rw, dut.u.ac.din,
                      (ncyc - 1) * 315 + 2816 - dut.u.nco);
        if (vlog != 0 && dut.u.ac.draw.mirror_we) $fdisplay(vlog, "%04x %04x", dut.u.ac.draw.mirror_addr, dut.u.ac.draw.mirror_data);
        if (vlog != 0 && dut.u.frame_end) $fdisplay(vlog, "frame %0d", dut.u.frames);
    end

    // +dsplog で、DSP のポートの読み書きと本体 DAC の値を dsplog.txt に出す（エミュレータの DspTrace と比べる。DR-260）：
    //   I <周期> <ポート> <語>  IN（ポート 2 は、語が前と違うときだけ）
    //   O <周期> <ポート> <語>  OUT と、0〜7 番地への TBLW
    //   A <拍> <語>             本体 DAC の拍でのラッチの値
    // 周期は時刻 0 からの 48 MHz の周期の数（時刻 t の CLKOUT は t÷315＋1）
    integer dlog = 0;
    initial if ($test$plusargs("dsplog")) dlog = $fopen("dsplog.txt", "w");
    generate
        if (DSP != 0 && AUDIO != 0) begin : g_dlog
            longint dc = 0, da = 0;
            reg [15:0] in2 = 16'hFFFF;
            always @(posedge usys) begin
                dc = dut.u.t0 ? 0 : dc + 1;
                if (dlog != 0 && dut.u.g_dsp.dsp.den &&
                    (dut.u.g_dsp.dsp.port != 3'd2 || dut.u.g_dsp.dsp.dsp_din != in2)) begin
                    if (dut.u.g_dsp.dsp.port == 3'd2) in2 = dut.u.g_dsp.dsp.dsp_din;
                    $fdisplay(dlog, "I %0d %0d %04X", dc, dut.u.g_dsp.dsp.port, dut.u.g_dsp.dsp.dsp_din);
                end
                if (dlog != 0 && dut.u.g_dsp.dsp.o_en)
                    $fdisplay(dlog, "O %0d %0d %04X", dc, dut.u.g_dsp.dsp.o_port, dut.u.g_dsp.dsp.o_data);
                if (dut.u.dac_beat) begin
                    da = da + 1;
                    if (dlog != 0) $fdisplay(dlog, "A %0d %04X", da, dut.u.dac_latch);
                end
            end
        end
    endgenerate

    // +doclog で、DOC のサイクルごとに「SIG CSTRB CA 音量 L の和 R の和 替えたチャネル 片側の配線 音量の特性 波形」を doclog.txt に出す（sim.py --doclog。DR-264、DR-271）。
    // L・R の和は、そのサイクルの値を S/H に入れた後
    integer clog = 0;
    initial if ($test$plusargs("doclog")) clog = $fopen("doclog.txt", "w");
    generate
        if (DOC != 0) begin : g_clog
            always @(posedge usys)
                if (clog != 0 && dut.u.run && dut.u.g_fab.g_doc.doc.n == 6'd4)
                    $fdisplay(clog, "%0d %0d %x %0d %0d %0d %x %0d %0d %0d", dut.u.g_fab.g_doc.doc.sig, dut.u.g_fab.g_doc.doc.stb,
                              dut.u.g_fab.g_doc.doc.ca, dut.u.g_fab.g_doc.doc.vol, dut.u.g_fab.g_doc.doc.sum_l,
                              dut.u.g_fab.g_doc.doc.sum_r, dut.u.g_fab.g_doc.doc.cr,
                              dut.u.g_fab.g_doc.doc.one_q, dut.u.g_fab.g_doc.doc.lev_q, dut.u.g_fab.g_doc.doc.wav);
        end
    endgenerate

    // +midilog で、ACIA の線の 1 文字ごとに midi.txt に出す（時刻はエミュレータの縁の番号 k＝68000 のクロック
    // ÷16。sim.py --midi がエミュレータに渡す）：
    //   R <スタートを見た縁> <byte>  受け終えた（エミュレータでは、その縁の 1 つ前の縁に線に来た）
    //   T <送り終えた縁> <byte>      送り終えた（エミュレータの MIDI OUT の時刻）
    integer mlog = 0;
    initial if ($test$plusargs("midilog")) mlog = $fopen("midi.txt", "w");
    // +adplog で、MSM5205 の 12 bit の値が変わるたびに 1 行を adplog.txt に出す（sim.py --adplog。DR-271）
    integer plog = 0;
    initial if ($test$plusargs("adplog")) plog = $fopen("adplog.txt", "w");
    reg signed [11:0] adp_was = 12'sd0;
    always @(posedge usys) if (plog != 0 && dut.u.adpcm_signal != adp_was) begin
        $fdisplay(plog, "%0d", dut.u.adpcm_signal);
        adp_was = dut.u.adpcm_signal;
    end

    // +midirx で、midi_rx.txt の行「縁の番号 byte」を MIDI IN の線に置く（縁 k の後にスタートを出し、縁 k＋1 で見える）
    integer rf = 0, rn;
    longint rt = 0;
    reg [7:0] rb = 8'd0;
    reg [9:0] rs = 10'h3FF;
    reg rv = 1'b0;
    integer rc = -1;
    initial if ($test$plusargs("midirx")) begin
        rf = $fopen("midi_rx.txt", "r");
        rn = $fscanf(rf, "%d %h", rt, rb);
        rv = rn == 2;
    end
    longint mk = 0, mj = 0, nmj = -1;       // nmj：前の文字を受け終える前に始まった、次の文字の縁（DR-278）
    always @(posedge usys) begin
        if (dut.u.t0) mk = 0;
        else if (dut.u.io.g_acia.acia.tick) begin
            if (rc < 0 && rv && mk >= rt) begin
                rs = {1'b1, rb, 1'b0};
                rc = 0;
                rn = $fscanf(rf, "%d %h", rt, rb);
                rv = rn == 2;
            end
            if (rc >= 0) begin
                dut.sim_rx <= rs[rc / 16];
                rc = rc == 159 ? -1 : rc + 1;
            end
            if (dut.u.io.g_acia.acia.rx_start) begin
                if (dut.u.io.g_acia.acia.rb) nmj = mk; else mj = mk;
            end
            if (dut.u.io.g_acia.acia.rx_done) begin
                if (mlog != 0) $fdisplay(mlog, "R %0d %02x", mj, dut.u.io.g_acia.acia.rx_byte);
                if (nmj >= 0) mj = nmj;
                nmj = -1;
            end
            if (mlog != 0 && dut.u.io.g_acia.acia.tx_done)
                $fdisplay(mlog, "T %0d %02x", mk, dut.u.io.g_acia.acia.tx_byte);
            mk = mk + 1;
        end
    end

    // +bends で、bends.txt の行「時刻 番地 値」（時刻は 1/15.12 GHz、番地と値は 16 進。bendregs.py）をベンドの設定に
    // 書く。値が見えるのは、終わりの縁がその時刻になる周期から（列と register を通る 5 周期だけ早く入れる）
    integer bf = 0, bn;
    longint bt = 0, bc = -1;
    reg [3:0] br = 4'd0;
    reg [31:0] bd = 32'd0;
    reg bv = 1'b0;
    initial if ($test$plusargs("bends")) begin
        bf = $fopen("bends.txt", "r");
        bn = $fscanf(bf, "%d %h %h", bt, br, bd);
        bv = bn == 3;
    end
    always @(posedge usys) begin
        bc = dut.u.t0 ? 0 : bc < 0 ? bc : bc + 1;
        dut.sim_we <= 1'b0;
        if (bv && bc >= 0 && (bc + 6) * 315 >= bt) begin
            dut.sim_we <= 1'b1;
            dut.sim_d <= {br, bd};
            bn = $fscanf(bf, "%d %h %h", bt, br, bd);
            bv = bn == 3;
        end
    end

    always @(posedge usys) begin
        if (dut.u.frame_end) begin
            $display("F %0d C %08x L %0d K %0d W %0d S %0d B %0d P %06x  so %0d sc %0d sg %0d sr %0d sf %0d sv %0d vmax %0d D %0d %08x",
                     dut.u.frames, dut.u.crc, dut.u.late, dut.u.cmds, dut.u.vwrites, dut.u.stalls, dut.u.berr, dut.u.pc,
                     so, sc, sg, sr, sf, sv, vmax, dut.u.dac_n, dut.u.dac_crc);
            $display("    SDRAM：68000 %0d、描画の読出し %0d、書込み %0d、先読み %0d、busy %0d 周期", nc, ndr, ndw, npf,
                     nbusy);
            if (XM != 0) $display("    外の記憶：X %0d Y %0d", dut.u.xm_fills, dut.u.xm_stops);
            nc = 0; ndr = 0; ndw = 0; npf = 0; nbusy = 0;
            if (dut.u.frames >= frames_max) $finish;
        end
    end
endmodule

`default_nettype wire
