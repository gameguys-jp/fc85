// SPDX-License-Identifier: CERN-OHL-P-2.0
// fc85 の 1 台（docs/impl/fpga.md §04）。68000 と CPU・メモリ部（common/fc85_host.v）で Boot ROM の BIOS を動かし、
// HD63484（common/acrtc.v）が VRAM に描いた画面を、映像の出力段（common/video_out.v）から HDMI（hdmi_fb.v）に
// 出す。口（parameter）で、20K の板に入る組立て（周辺の一部は仮の答え common/io_stub.v、Main RAM・VRAM は
// SDRAM。common/mem_arb.v で 68000 が先）から、138K の全部入りまでを選ぶ。
// フレームごとに 1 行を USB シリアルに送る（エミュレータの例 frame_crc と突き合わせる）：
//   F  フレームの番号（表示を始めてから）    C  画面の CRC-32
//   L  VRAM の先読みが表示の読出しの点に間に合わなかった数（累計）
//   K  始めた描画のコマンドの数（累計）       W  描画が VRAM に書いた語の数（累計）
//   H  68000 が止まった    B  バスエラーの数（累計）    P  最後に読んだ命令の番地
//   X・Y（XT のとき）  外の記憶から読んで入れた行の数と、1 台の時計を止めた周期の数（累計）
//   Z（XT のとき）     外の記憶の口の状態（xm_st。138K の DDR3 は tang138k/xm_ddr3.v）
//   V（XT のとき）     xmem.v の観察（dbg）
// 板の top が包む：Tang Nano 20K は tang20k/fc85_hdmi.v、Tang Mega 138K Dock は tang138k/fc85_138k.v（DR-250）と
// tang138k/fc85_ddr3_138k.v（XT。Main RAM と Staging RAM を DDR3 に置く。DR-253、DR-254）。板ごとの部品
// （pll48、hdmi_fb）は、組むときに板のフォルダの同じ名前の module と差し替える（模擬の sim_stubs.v と同じ）。
`default_nettype none

module fc85_core #(
    parameter integer ROM_AW = 13,
    parameter integer CART_AW = 0,     // カートリッジ（0 は差していない。fc85_host.v）
    parameter integer DRAW_EXT = 1,    // 描画の CPY・SCPY・APLL を置く（acrtc_draw.v。20K の組立てでは 0）
    parameter integer DSP = 1,         // DSP 子基板と音声クロック（dsp_port.v、audio_clk.v。20K の組立てでは 0
                                       // で、DSP bridge の窓は仮の答え）
    parameter integer FABRIC = 1,      // Data Fabric と、ブロック RAM の Staging RAM（fabric_fpga.v、staging_fpga.v。
                                       // 20K の組立てでは 0 で、Fabric の窓は仮の答え、Staging RAM は SDRAM）
    parameter integer VRAM_BRAM = 1,   // VRAM をブロック RAM に置く（vram_bram.v。138K 向け。20K の組立てでは 0
                                       // で、VRAM は SDRAM）
    parameter integer AUDIO = 1,       // ADPCM と本体 DAC（adpcm_dac.v、msm5205.v。20K の組立てでは 0 で、ADPCM の
                                       // 窓は仮の答え）
    parameter integer TEMPORAL = 1,    // Temporal 子基板（temporal_fpga.v。Temporal RAM はブロック RAM。20K の組立て
                                       // では 0 で、Temporal の窓は仮の答え）
    parameter integer MAIN_BRAM = 0,   // Main RAM をブロック RAM に置く（mainram_bram.v。138K 向け。VRAM_BRAM も 1
                                       // なら SDRAM を使わない）
    parameter integer UART_ASK = 0,    // 1 なら、状態の行は PC から 1 バイト受けるたびに送る・止めるを切り替え、
                                       // 構成の直後は送らない（書込み器の橋を止めないため。OI-145、LOG-108）
    parameter integer XT = 0           // 1 なら、Main RAM と Staging RAM を外の記憶に置き（xmem.v のキャッシュと
                                       // xm_* の口）、外れた行を待つ間 1 台の時計を止める（DR-253、DR-254。
                                       // FABRIC と VRAM_BRAM も 1 にする）
) (
    input  wire        clk,             // 板の水晶（20K は 27 MHz、138K は 50 MHz。pll48 と hdmi_fb が受ける）
    output wire [5:0]  led,
    output wire        uart_tx,
    input  wire        uart_rx,
    output wire        tmds_clk_p,
    output wire        tmds_clk_n,
    output wire [2:0]  tmds_d_p,
    output wire [2:0]  tmds_d_n,
    output wire        O_sdram_clk,
    output wire        O_sdram_cke,
    output wire        O_sdram_cs_n,
    output wire        O_sdram_cas_n,
    output wire        O_sdram_ras_n,
    output wire        O_sdram_wen_n,
    output wire [3:0]  O_sdram_dqm,
    output wire [10:0] O_sdram_addr,
    output wire [1:0]  O_sdram_ba,
    inout  wire [31:0] IO_sdram_dq,
    // 外の記憶（XT。138K の DDR3 の口 tang138k/xm_ddr3.v か、模擬の sim/xm_model.v。形は xmem.v）。止めない
    // 48 MHz（sysf_o）の側。xm_ok が 1 になるまで 68000 を放さない
    output wire         sysf_o,
    input  wire         xm_ok,
    output wire         xm_cv,
    input  wire         xm_cr,
    output wire         xm_cw,
    output wire [16:0]  xm_ca,
    output wire [15:0]  xm_cd,
    output wire [1:0]   xm_cm,
    input  wire         xm_rv,
    output wire         xm_rr,
    input  wire [255:0] xm_rd,
    input  wire [3:0]   xm_st           // 外の記憶の口の状態（状態の行の Z。形は口ごと）
);
    // 48 MHz：sysf は止めない。sys は 1 台の時計で、XT のときは外の記憶を待つ間、DCE で止める（go。xmem.v）。
    // 1 台の部品は全部 sys で動き、sysf で動くのは xmem.v と、音の標本と、状態の行だけ
    wire sysf, lock, go, sys;
    pll48 pll (.clkin(clk), .clkout(sysf), .lock(lock));
    assign sysf_o = sysf;
    generate
        if (XT != 0) begin : g_gate
            DCE gate (.CLKIN(sysf), .CE(go), .CLKOUT(sys));
        end else begin : g_nogate
            assign sys = sysf;
            assign go = 1'b1;
        end
    endgenerate

    // リセット：PLL が引き込み、SDRAM の初期化が済んでから 68000 を放す
    reg [3:0] mrst_cnt = 4'd15;
    wire mrst = mrst_cnt != 0;
    always @(posedge sys) if (!lock) mrst_cnt <= 4'd15; else if (mrst) mrst_cnt <= mrst_cnt - 4'd1;
    wire mready;
    reg [15:0] por_cnt = 16'hFFFF;
    wire por = por_cnt != 0;
    always @(posedge sys) if (mrst || !mready) por_cnt <= 16'hFFFF; else if (por) por_cnt <= por_cnt - 16'd1;

    // 16 MHz の縁（3 周期に 1 回）と 2CLK（48 MHz×315/2816＝5.3693175 MHz。NCO の単位はエミュレータの時刻の
    // 1/15.12 GHz で、48 MHz の 1 周期が 315、2CLK の 1 周期が 2,816）
    reg [1:0] ph = 0;
    always @(posedge sys) ph <= (ph == 2'd2) ? 2'd0 : ph + 2'd1;
    wire en16 = ph == 2'd2;
    wire en16p = ph == 2'd1;           // 次の周期の終わりが 16 MHz の縁
    // 2CLK の位相はエミュレータに合わせ、時刻 0 に縁を置く（それまでは止める）。縁は、その時刻を含む周期の終わりの
    // クロックで効く（周期 c の CPU の立上りは時刻 315(c+1)）ので、時刻 0 は fc85_host の t0 の周期の終わりで、
    // 次の周期の頭の nco が 0
    wire q0, t0, run;
    reg [11:0] nco = 0;
    wire tick = nco >= 12'd2816 - 12'd315;
    always @(posedge sys) nco <= !run ? 12'd0 : tick ? nco + 12'd315 - 12'd2816 : nco + 12'd315;

    // ---------------------------------------------------------------- SDRAM と分け方
    wire c_req, c_we, c_busy, c_ack, c_ok2;
    wire [21:0] c_addr;
    wire [15:0] c_wdata;
    wire [1:0] c_wmask;
    wire s_req, s_we, s_busy, s_ack, s_ref_ok;
    wire [21:0] s_addr;
    wire [15:0] s_wdata, s_rdata;
    wire [1:0] s_wmask;
    // Staging RAM を外に置くときの口（staging_fpga.v の x_*）
    wire [14:0] stg_xa;
    wire stg_xneed, stg_xweu, stg_xwel;
    wire [15:0] stg_xwd, stg_xq;
    wire [31:0] xm_fills, xm_stops;
    wire [95:0] xm_dbg;
    generate
        if (XT != 0) begin : g_xmem
            // Main RAM と Staging RAM は外の記憶（xmem.v のキャッシュの向こう）。68000 の側の頼みは Main RAM だけ
            // （Staging RAM は FABRIC の staging_fpga.v から。VRAM はブロック RAM なので、mem_arb の s_* は 68000 の
            // c_* と同じ。外れの判定の道を短くするため、c_* から直に取る）
            xmem xm (
                .clk(sysf), .uclk(sys), .go(go),
                .m_req(c_req), .m_we(c_we), .m_addr(c_addr[15:0]), .m_wdata(c_wdata), .m_wmask(c_wmask),
                .m_ack(s_ack), .m_rdata(s_rdata),
                .s_adr(stg_xa), .s_need(stg_xneed), .s_weu(stg_xweu), .s_wel(stg_xwel), .s_wd(stg_xwd),
                .s_q(stg_xq),
                .xm_cv(xm_cv), .xm_cr(xm_cr), .xm_cw(xm_cw), .xm_ca(xm_ca), .xm_cd(xm_cd), .xm_cm(xm_cm),
                .xm_rv(xm_rv), .xm_rr(xm_rr), .xm_rd(xm_rd), .n_fill(xm_fills), .n_stop(xm_stops),
                .dbg(xm_dbg)
            );
            assign s_busy = 1'b0;
            assign mready = xm_ok;
            assign O_sdram_clk = 1'b0;
            assign O_sdram_cke = 1'b0;
            assign O_sdram_cs_n = 1'b1;
            assign O_sdram_ras_n = 1'b1;
            assign O_sdram_cas_n = 1'b1;
            assign O_sdram_wen_n = 1'b1;
            assign O_sdram_dqm = 4'hF;
            assign O_sdram_addr = 11'd0;
            assign O_sdram_ba = 2'd0;
        end else if (MAIN_BRAM != 0 && VRAM_BRAM != 0) begin : g_mbram
            // SDRAM を使わない：68000 の側の頼み（Main RAM だけ。Staging RAM は FABRIC で外）をブロック RAM に渡す
            mainram_bram mem (
                .clk(sys), .req(s_req), .we(s_we), .addr(s_addr), .wdata(s_wdata), .wmask(s_wmask),
                .busy(s_busy), .ack(s_ack), .rdata(s_rdata)
            );
            assign mready = 1'b1;
            assign O_sdram_clk = 1'b0;
            assign O_sdram_cke = 1'b0;
            assign O_sdram_cs_n = 1'b1;
            assign O_sdram_ras_n = 1'b1;
            assign O_sdram_cas_n = 1'b1;
            assign O_sdram_wen_n = 1'b1;
            assign O_sdram_dqm = 4'hF;
            assign O_sdram_addr = 11'd0;
            assign O_sdram_ba = 2'd0;
        end else begin : g_sdram
            sdram mem (
                .clk(sys), .rst(mrst), .ready(mready), .req(s_req), .we(s_we), .addr(s_addr), .wdata(s_wdata),
                .wmask(s_wmask), .ref_ok(s_ref_ok), .busy(s_busy), .ack(s_ack), .rdata(s_rdata),
                .sdram_clk(O_sdram_clk), .sdram_cke(O_sdram_cke), .sdram_cs_n(O_sdram_cs_n),
                .sdram_ras_n(O_sdram_ras_n), .sdram_cas_n(O_sdram_cas_n), .sdram_we_n(O_sdram_wen_n),
                .sdram_ba(O_sdram_ba), .sdram_a(O_sdram_addr), .sdram_dqm(O_sdram_dqm), .sdram_dq(IO_sdram_dq)
            );
        end
        if (XT == 0) begin : g_noxm
            assign xm_cv = 1'b0;
            assign xm_cw = 1'b0;
            assign xm_ca = 17'd0;
            assign xm_cd = 16'd0;
            assign xm_cm = 2'b00;
            assign xm_rr = 1'b0;
            assign xm_fills = 32'd0;
            assign xm_stops = 32'd0;
            assign xm_dbg = 96'd0;
        end
    endgenerate

    wire v_req, v_we, v_ack, va_ack;
    wire [15:0] v_addr, v_wdata, v_rdata;
    mem_arb arb (
        .clk(sys),
        .c_req(c_req), .c_we(c_we), .c_addr(c_addr), .c_wdata(c_wdata), .c_wmask(c_wmask), .c_ok2(c_ok2),
        .c_busy(c_busy), .c_ack(c_ack),
        // VRAM は SDRAM の語の番地 $100000 から（68000 の番地では I/O の窓 $200000 の所で、Main RAM などと重ならない）
        .v_req(v_req && VRAM_BRAM == 0), .v_we(v_we), .v_addr({6'b010000, v_addr}), .v_wdata(v_wdata),
        .v_wmask(2'b11), .v_ack(va_ack),
        .s_req(s_req), .s_we(s_we), .s_addr(s_addr), .s_wdata(s_wdata), .s_wmask(s_wmask), .s_busy(s_busy),
        .s_ack(s_ack)
    );
    generate
        if (VRAM_BRAM != 0) begin : g_vbram
            vram_bram vram (
                .clk(sys), .req(v_req), .we(v_we), .addr(v_addr), .wdata(v_wdata), .ack(v_ack), .rdata(v_rdata)
            );
        end else begin : g_vsdram
            assign v_ack = va_ack;
            assign v_rdata = s_rdata;
        end
    endgenerate

    // ---------------------------------------------------------------- 68000 と CPU・メモリ部
    wire [23:1] a;
    wire asn, udsn, ldsn, rw, cpu_rise, resn, prstn, prgsn;
    wire dtackn, berrn, vpan, iackn, haltedn;
    wire [15:0] dout;
    wire [2:0] fc;
    wire [7:0] win_n;
    wire hsync_n, hsync_la, vsync_n;
    reg [15:0] io_rdata;
    wire iodtkn, iovpan;
    wire [7:1] irqn;
    wire bct_clk8, bct_f1, bct_f0, bct_xwn, stg_rd, cra_fdoen, cra_rboen, fab_rq0n, fab_rq9n, fab_opw;
    wire [15:0] stg_q, fab_pa;
    wire [7:0] crom_fq;
    fc85_host #(.ROM_AW(ROM_AW), .CART_AW(CART_AW), .STG_EXT(FABRIC != 0)) host (
        .clk(sys), .por(por), .en16(en16), .hsync(hsync_la),
        .a(a), .asn(asn), .udsn(udsn), .ldsn(ldsn), .rw(rw), .dout(dout), .fc(fc), .win_n(win_n), .prgsn(prgsn),
        .cpu_rise(cpu_rise), .q0(q0), .t0(t0), .run(run), .resn(resn), .prstn(prstn), .io_rdata(io_rdata),
        .iodtkn(iodtkn),
        .iovpan(iovpan), .irqn(irqn),
        .mem_req(c_req), .mem_ref_ok(s_ref_ok), .mem_ok2(c_ok2), .mem_we(c_we), .mem_addr(c_addr),
        .mem_wdata(c_wdata), .mem_wmask(c_wmask), .mem_busy(c_busy), .mem_ack(c_ack), .mem_rdata(s_rdata),
        .bct_clk8(bct_clk8), .bct_f1(bct_f1), .bct_f0(bct_f0), .bct_xwn(bct_xwn), .stg_rd(stg_rd), .stg_q(stg_q),
        .fab_rq0n(fab_rq0n), .fab_rq9n(fab_rq9n), .fab_opw(fab_opw), .fab_pa(fab_pa[14:0]), .cra_fdoen(cra_fdoen),
        .cra_rboen(cra_rboen), .crom_fq(crom_fq),
        .dtackn(dtackn), .berrn(berrn), .vpan(vpan), .iackn(iackn), .haltedn(haltedn)
    );

    // ---------------------------------------------------------------- 周辺
    wire [15:0] stub_rdata, ac_rdata, vo_rdata;
    wire stub_dtkn, ac_dtkn, vo_dtkn, vo_irqn6;
    wire [7:1] stub_irqn;
    wire midi_stb;
    wire [7:0] midi_byte;
    io_stub #(.STUB_VIDEO(0), .STUB_DSP(DSP == 0), .STUB_FABRIC(FABRIC == 0), .STUB_ADPCM(AUDIO == 0),
              .STUB_TEMPORAL(TEMPORAL == 0), .CART(CART_AW != 0)) io (
        .clk(sys), .prstn(prstn), .cpu_rise(cpu_rise), .q0(q0), .a(a), .asn(asn), .udsn(udsn), .ldsn(ldsn),
        .rw(rw), .din(dout), .win_n(win_n), .rdata(stub_rdata), .iodtkn(stub_dtkn), .iovpan(iovpan), .irqn(stub_irqn),
        .hsync(), .vblank(), .line(), .midi_stb(midi_stb), .midi_byte(midi_byte),
        .pal_writes(), .pal_idx(4'd0), .pal_rgb()
    );

    wire str, ov, disp1, disp2, cud, fetch, attr_we, attr_blink1;
    wire [8:0] dot, raster;
    wire [15:0] fword, late, cmds, vwrites, stalls, dbg;
    wire [3:0] attr_hz;
    wire [1:0] attr_sda;
    wire acc_t1, acc_wr, acc_rd;
    // ACRTC の DMA と Data Fabric の port 1 のブリッジ（acrtc_bridge.v。Fabric のないときは何もしない）
    wire br_block, br_dack, br_write, cq_set, ac_dreq, ac_dtack, ac_done;
    wire [15:0] br_data, ac_dout;
    acrtc_cpu acpu (
        .clk(sys), .cpu_rise(cpu_rise), .tick(tick), .phase(nco), .sel(~win_n[0]), .asn(asn), .udsn(udsn),
        .ldsn(ldsn), .rw(rw), .block(br_block), .cq_set(cq_set), .t1(acc_t1), .wr(acc_wr), .rd(acc_rd),
        .dtackn(ac_dtkn)
    );
    acrtc #(.DRAW_EXT(DRAW_EXT), .DMA(FABRIC != 0 ? 1 : 0)) ac (
        .clk(sys), .prstn(prstn), .tick(tick), .la(nco != 12'd2816 - 12'd315),
        .acc_t1(acc_t1), .acc_wr(acc_wr), .acc_rd(acc_rd), .a1(a[1]), .rw(rw), .din(dout),
        .rdata(ac_rdata),
        .dma_dack(br_dack), .dma_to(br_write), .dma_din(br_data),
        .dma_dreq(ac_dreq), .dma_dtack(ac_dtack), .dma_done(ac_done), .dma_dout(ac_dout),
        .str(str), .ov(ov), .dot(dot), .raster(raster), .disp1(disp1), .disp2(disp2), .cud(cud),
        .fetch(fetch), .fword(fword), .attr_we(attr_we), .attr_blink1(attr_blink1), .attr_hz(attr_hz),
        .attr_sda(attr_sda), .hsync_n(hsync_n), .hsync_la(hsync_la), .vsync_n(vsync_n), .late(late),
        .v_req(v_req), .v_we(v_we), .v_addr(v_addr), .v_wdata(v_wdata), .v_ack(v_ack), .v_rdata(v_rdata),
        .cmds(cmds), .vwrites(vwrites), .stalls(stalls), .dbg(dbg)
    );

    wire px_we, pal_we, frame_end, vblank, hblank;
    wire [7:0] px_x, px_y, pal_line;
    wire [3:0] px_idx, pal_idx;
    wire [11:0] pal_rgb;
    wire [31:0] crc;
    wire [15:0] frames, pal_writes;
    video_out vo (
        .clk(sys), .prstn(prstn), .en16(en16), .cpu_rise(cpu_rise), .q0(q0), .hsync(hsync_la),
        .sel(~win_n[7]), .wa(a[11:1]), .asn(asn), .udsn(udsn), .ldsn(ldsn), .rw(rw), .din(dout),
        .rdata(vo_rdata), .dtackn(vo_dtkn), .irqn6(vo_irqn6),
        .str(str), .ov(ov), .dot(dot), .raster(raster), .disp1(disp1), .disp2(disp2), .cud(cud),
        .fetch(fetch), .fword(fword), .attr_we(attr_we), .attr_blink1(attr_blink1), .attr_hz(attr_hz),
        .attr_sda(attr_sda),
        .px_we(px_we), .px_x(px_x), .px_y(px_y), .px_idx(px_idx),
        .pal_we(pal_we), .pal_line(pal_line), .pal_idx(pal_idx), .pal_rgb(pal_rgb),
        .crc(crc), .frames(frames), .frame_end(frame_end), .pal_writes(pal_writes), .vblank(vblank),
        .hblank(hblank)
    );

    // 音声クロック、DSP 子基板、Data Fabric と Staging RAM（段 4）
    wire beat, audio_level;
    generate
        if (DSP != 0 || FABRIC != 0 || AUDIO != 0) begin : g_aclk
            audio_clk aclk (
                .clk(sys), .t0(t0), .run(run), .cpu_rise(cpu_rise), .q0(q0), .a(a), .asn(asn), .udsn(udsn),
                .ldsn(ldsn), .rw(rw), .din(dout), .sel_fab(~win_n[5]), .beat(beat), .level(audio_level)
            );
        end else begin : g_noaclk
            assign beat = 1'b0;
            assign audio_level = 1'b0;
        end
    endgenerate

    // port 3・4（DSP の FIFO）の線。67401 の SI・SO は q3 の間 H で、エミュレータと同じくスロットの終わりの縁で
    // 入れる・出す（fabric_fpga.v の slot_end）
    wire [15:0] fab_fd, fab_prst, p4_q;
    wire fab_slot_end, fab_si3, fab_so4, fab_oe4n, p3_ir, p4_or;
    wire fab_sid, fab_si5, adp_ir2, adp_ir5, adp_vck;
    wire fab_t6wn, fab_t7rn;
    wire [7:0] tmp_fq;
    wire [15:0] dsp_rdata;
    wire dsp_dtkn, dsp_irqn2;
    generate
        if (DSP != 0) begin : g_dsp
            dsp_port dsp (
                .clk(sys), .t0(t0), .prstn(prstn), .cpu_rise(cpu_rise), .q0(q0), .a(a), .asn(asn), .udsn(udsn),
                .ldsn(ldsn), .rw(rw), .din(dout), .sel_br(~win_n[2]), .sel_pg(~prgsn), .beat(beat),
                .rdata(dsp_rdata), .dtackn(dsp_dtkn), .irq2n(dsp_irqn2),
                .p3_mr(fab_prst[3]), .p3_si(fab_slot_end & fab_si3), .p3_d(fab_fd), .p3_ir(p3_ir),
                .p4_mr(fab_prst[4]), .p4_so(fab_slot_end & fab_so4), .p4_q(p4_q), .p4_or(p4_or)
            );
        end else begin : g_nodsp
            assign dsp_rdata = 16'd0;
            assign dsp_dtkn = 1'b1;
            assign dsp_irqn2 = 1'b1;
            assign p3_ir = 1'b0;
            assign p4_or = 1'b0;
            assign p4_q = 16'd0;
        end
    endgenerate

    wire [15:0] fab_rdata;
    wire fab_dtkn, fab_irqn3;
    generate
        if (FABRIC != 0) begin : g_fab
            wire [15:0] pa, stg_fd, fd_out;
            wire fd_wen, opword, abhn, abln, absn;
            assign fab_pa = pa;
            // A 基板の FD の線と B 基板の FD の間の U45–U47（74LS245。STB0 の ABHN・ABLN・ABSN。向きは OPW）：
            // U45 は上位どうし、U46 は下位どうし、U47 は B の下位と A の上位。port 0 の 8 bit の偶数番地と port 9 は
            // A の上位の線を使う（fabric.md §07、DR-046 (3)。DR-246）
            wire [15:0] a_wr = {!absn ? fab_fd[7:0] : fab_fd[15:8], fab_fd[7:0]};
            // port 1：ACRTC のブリッジ（acrtc_bridge.v）と B 基板の P1A（PAL。tests/fabric_hdl/fabric_pal.v）。
            // ブリッジのラッチは RHN の間、A の FD に出す（DR-248）
            wire p1_rhn, p1_dts, p1_dnf, p1_dackn, p1_rn, p1_mn, rdy1, abqn, wphn, opldn, opvd, nxlg, nxp0, ph1, ph0;
            wire [15:0] p1_q;
            pal_p1a p1a (
                .clk(sys), .ce(en16), .WPHN(wphn), .OPLDN(opldn), .OPVD(opvd), .NXLG(nxlg), .NXP0(nxp0),
                .DTS(p1_dts), .DNF(p1_dnf), .ABQN(abqn), .DACKN(p1_dackn), .PNDN(), .DNMN(), .P1RN(p1_rn),
                .P1MN(p1_mn), .L2N()
            );
            acrtc_bridge bridge (
                .clk(sys), .t0(t0), .en16(en16), .even(cpu_rise), .q2e(en16 & ~ph1 & ph0), .clk8(bct_clk8),
                .f0(bct_f0), .tick(tick), .la(nco != 12'd2816 - 12'd315), .nco(nco),
                .ac_dreq(ac_dreq), .ac_dtack(ac_dtack), .ac_done(ac_done), .ac_dout(ac_dout),
                .dack(br_dack), .bus_write(br_write), .bus_data(br_data),
                .cq_set(cq_set), .asn(asn), .cq_block(br_block),
                .dackn(p1_dackn), .opw(fab_opw), .fd_w(a_wr), .dts(p1_dts), .dnf(p1_dnf), .rdy1(rdy1),
                .rhn(p1_rhn), .fd_q(p1_q)
            );
            wire [15:0] a_rd = !p1_rhn ? p1_q : !cra_fdoen ? stg_fd : !cra_rboen ? {crom_fq, 8'hFF} : 16'hFFFF;
            staging_fpga #(.XT(XT)) stg (
                .clk(sys), .en16(en16), .clk8(bct_clk8), .f1(bct_f1), .f0(bct_f0), .xwn(bct_xwn), .a(a[15:1]),
                .udsn(udsn), .ldsn(ldsn), .din(dout), .cpu_q(stg_q), .rq0n(fab_rq0n), .opw(fab_opw),
                .opword(opword), .pa(pa), .fd(a_wr), .fd_q(stg_fd),
                .cpu_rd(stg_rd), .x_adr(stg_xa), .x_need(stg_xneed), .x_weu(stg_xweu), .x_wel(stg_xwel),
                .x_wd(stg_xwd), .x_q(stg_xq)
            );
            // B 基板の側で FD に出すポート：port 4 の U51–U52（OE4N）、port 7 の Temporal RAM（T7RN。上位は 0）。
            // A 基板のポート（0、9）は U45–U47 を通す
            wire [15:0] b_fd = !fab_oe4n ? p4_q : (TEMPORAL != 0 && !fab_t7rn) ? {8'h00, tmp_fq} : 16'd0;
            wire [15:0] fd_in = {!abhn ? a_rd[15:8] : b_fd[15:8],
                                 !abln ? a_rd[7:0] : !absn ? a_rd[15:8] : b_fd[7:0]};
            // トリガ：1 VBlank、2 HBlank（vtrig。q1 の縁で取る）、3 音声クロック、5 ADPCM の V̄C̄K̄
            fabric_fpga fab (
                .clk(sys), .en16(en16), .en16p(en16p), .resn(resn), .cpu_a(a[11:1]), .cpu_rw(rw),
                .cpu_fcsn(win_n[5]), .cpu_udsn(udsn), .cpu_ldsn(ldsn), .cpu_d(dout), .cpu_q(fab_rdata),
                .cpu_rden(), .dtackn(fab_dtkn), .irq3n(fab_irqn3),
                .fd_in(fd_in), .fd_out(fd_out), .fd_wen(fd_wen), .fd(fab_fd), .pa(pa), .docpresn(1'b1), .doc(),
                .presn(8'hFF), .rdy1(rdy1), .rdy2(AUDIO != 0 ? adp_ir2 : 1'b1), .ir3(p3_ir), .or4(p4_or),
                .ir5(AUDIO != 0 ? adp_ir5 : 1'b1), .or10(1'b0), .xrdy(1'b0),
                .trig({AUDIO != 0 && adp_vck, 1'b0, audio_level, 1'b0, 1'b0}), .vtrig({hblank, vblank}),
                .p1rn(p1_rn), .p2rn(1'b1),
                .p1mn(p1_mn), .abqn(abqn), .id(), .waudn(), .rstn(), .port_rst(fab_prst), .slot_end(fab_slot_end),
                .sclk(), .lclk(), .wphn(wphn), .ph1(ph1), .ph0(ph0), .opldn(opldn), .opvd(opvd), .nxlg(nxlg),
                .nxp0(nxp0), .nxw(), .opp(),
                .rq0n(fab_rq0n), .rq9n(fab_rq9n), .abhn(abhn), .abln(abln), .absn(absn), .t67n(), .xsn(),
                .opw(fab_opw),
                .sid(fab_sid), .si3(fab_si3), .si5(fab_si5), .so4(fab_so4), .oe4n(fab_oe4n), .t6wn(fab_t6wn),
                .t7rn(fab_t7rn),
                .oe2n(), .syn1(1'b0), .syn2n(1'b1), .dcsn(1'b1), .bwn(), .bcn(), .b374oen(), .brgn(),
                .opword(opword)
            );
        end else begin : g_nofab
            assign br_block = 1'b0;
            assign br_dack = 1'b0;
            assign br_write = 1'b0;
            assign br_data = 16'd0;
            assign stg_q = 16'hFFFF;
            assign stg_xa = 15'd0;
            assign stg_xneed = 1'b0;
            assign stg_xweu = 1'b0;
            assign stg_xwel = 1'b0;
            assign stg_xwd = 16'd0;
            assign fab_pa = 16'd0;
            assign fab_rq0n = 1'b1;
            assign fab_rq9n = 1'b1;
            assign fab_opw = 1'b1;
            assign fab_fd = 16'd0;
            assign fab_prst = 16'd0;
            assign fab_slot_end = 1'b0;
            assign fab_si3 = 1'b0;
            assign fab_sid = 1'b0;
            assign fab_si5 = 1'b0;
            assign fab_so4 = 1'b0;
            assign fab_oe4n = 1'b1;
            assign fab_t6wn = 1'b1;
            assign fab_t7rn = 1'b1;
            assign fab_rdata = 16'd0;
            assign fab_dtkn = 1'b1;
            assign fab_irqn3 = 1'b1;
        end
    endgenerate

    // ADPCM と本体 DAC（port 2・5。Fabric のアクセスはスロットの終わりの縁）
    wire [15:0] adp_rdata, dac_latch;
    wire signed [11:0] adpcm_signal;
    wire adp_dtkn, adp_irq;
    generate
        if (AUDIO != 0) begin : g_audio
            adpcm_dac adp (
                .clk(sys), .t0(t0), .run(run), .prstn(prstn), .cpu_rise(cpu_rise), .q0(q0), .a(a), .asn(asn),
                .udsn(udsn), .ldsn(ldsn), .rw(rw), .din(dout), .sel(~win_n[3]), .rdata(adp_rdata),
                .dtackn(adp_dtkn), .irq(adp_irq), .si2(fab_slot_end & fab_sid), .si5(fab_slot_end & fab_si5),
                .fd(fab_fd), .mr2(fab_prst[2]), .mr5(fab_prst[5]), .ir2(adp_ir2), .ir5(adp_ir5), .beat(beat),
                .vck(), .vck_trig(adp_vck), .adpcm_signal(adpcm_signal), .dac_latch(dac_latch)
            );
        end else begin : g_noaudio
            assign adpcm_signal = 12'sd0;
            assign dac_latch = 16'h8080;
            assign adp_rdata = 16'd0;
            assign adp_dtkn = 1'b1;
            assign adp_irq = 1'b0;
            assign adp_ir2 = 1'b1;
            assign adp_ir5 = 1'b1;
            assign adp_vck = 1'b0;
        end
    endgenerate

    // Temporal 子基板（port 6・7。Fabric のアクセスはスロットの終わりの縁）
    wire [15:0] tmp_rdata;
    wire tmp_dtkn;
    generate
        if (TEMPORAL != 0) begin : g_temporal
            temporal_fpga #(.INIT("temporal0.hex")) tmp (
                .clk(sys), .t0(t0), .run(run), .prstn(prstn), .cpu_rise(cpu_rise), .q0(q0), .a(a), .asn(asn),
                .udsn(udsn), .ldsn(ldsn), .rw(rw), .din(dout), .sel(~win_n[4]), .rdata(tmp_rdata),
                .dtackn(tmp_dtkn), .wr6(fab_slot_end & ~fab_t6wn), .rd7(fab_slot_end & ~fab_t7rn), .fd(fab_fd[7:0]),
                .fd_q(tmp_fq), .mr6(fab_prst[6]), .mr7(fab_prst[7]), .vblank(vblank)
            );
        end else begin : g_notemporal
            assign tmp_rdata = 16'd0;
            assign tmp_dtkn = 1'b1;
            assign tmp_fq = 8'd0;
        end
    endgenerate

    always @* begin
        io_rdata = stub_rdata;
        if (!win_n[0]) io_rdata = ac_rdata;
        else if (!win_n[7]) io_rdata = vo_rdata;
        else if (DSP != 0 && (!win_n[2] || !prgsn)) io_rdata = dsp_rdata;
        else if (FABRIC != 0 && !win_n[5]) io_rdata = fab_rdata;
        else if (AUDIO != 0 && !win_n[3]) io_rdata = adp_rdata;
        else if (TEMPORAL != 0 && !win_n[4]) io_rdata = tmp_rdata;
    end
    assign iodtkn = stub_dtkn & ac_dtkn & vo_dtkn & dsp_dtkn & fab_dtkn & adp_dtkn & tmp_dtkn;
    assign irqn = {stub_irqn[7], stub_irqn[6] & vo_irqn6, stub_irqn[5:4], stub_irqn[3] & fab_irqn3 & !adp_irq,
                   stub_irqn[2] & dsp_irqn2, stub_irqn[1]};

    // ---------------------------------------------------------------- 音（HDMI に載せる。138K の hdmi_fb）
    // 48 kHz（48 MHz の 1,000 周期ごと）に、エミュレータの console.rs の mix と同じ式で混ぜる（DOC 子基板はないので
    // 本体 DAC。上位の byte が L、下位が R で、各 (u8−128)≪7。ADPCM は DAC の符号（signal≫2）≪3 の半分を両方に）。
    // 標本は止めない時計（sysf）で取る：1 台の時計を止めている間は、止まった値を取る（DR-253）
    reg [9:0] a_cnt = 0;
    reg a_tog = 1'b0;
    reg signed [15:0] a_l = 0, a_r = 0;
    wire signed [15:0] a_adp = {{4{adpcm_signal[11]}}, adpcm_signal[11:2], 2'b00};   // (signal≫2)≪3 の半分
    wire signed [15:0] a_dl = $signed({1'b0, dac_latch[15:8], 7'd0}) - 16'sd16384;
    wire signed [15:0] a_dr = $signed({1'b0, dac_latch[7:0], 7'd0}) - 16'sd16384;
    always @(posedge sysf) begin
        if (a_cnt == 10'd999) begin
            a_cnt <= 0;
            a_tog <= ~a_tog;
            a_l <= a_dl + a_adp;
            a_r <= a_dr + a_adp;
        end else begin
            a_cnt <= a_cnt + 10'd1;
        end
    end

    // ---------------------------------------------------------------- HDMI
    wire clk_px, hdmi_lock;
    wire [7:0] rx, ry, rp_line;
    wire [3:0] r_idx, rp_idx;
    wire [11:0] rp_rgb;
    video_fb fb (
        .wclk(sys), .px_we(px_we), .px_x(px_x), .px_y(px_y), .px_idx(px_idx),
        .pal_we(pal_we), .pal_line(pal_line), .pal_idx(pal_idx), .pal_rgb(pal_rgb),
        .rclk(clk_px), .rx(rx), .ry(ry), .r_idx(r_idx), .rp_line(rp_line), .rp_idx(rp_idx), .rp_rgb(rp_rgb)
    );
    hdmi_fb hdmi (
        .clk27(clk), .clk_px(clk_px), .lock(hdmi_lock), .rx(rx), .ry(ry), .r_idx(r_idx),
        .rp_line(rp_line), .rp_idx(rp_idx), .rp_rgb(rp_rgb), .border(12'h000),
        .a_tog(a_tog), .a_l(a_l), .a_r(a_r), .frame_end(),
        .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n)
    );

    // ---------------------------------------------------------------- 観察
    reg asn_d = 1'b1, berrn_d = 1'b1;
    reg [23:0] pc = 0;
    reg [15:0] berr = 0;
    always @(posedge sys) begin
        asn_d <= asn; berrn_d <= berrn;
        if (asn_d && !asn && fc[1:0] == 2'b10 && rw) pc <= {a, 1'b0};
        if (berrn_d && !berrn) berr <= berr + 16'd1;
    end
    // 状態の行は止めない時計（sysf）で送る。フレームの終わりは 1 台の時計の 1 周期なので、立上りで見る
    reg send = 1'b0, fe_d = 1'b0;
    reg [24:0] quiet = 0;            // フレームが来ないときも 0.5 秒ごとに送る
    wire fe = frame_end && !fe_d;
    // UART_ASK：PC から 1 バイト受けるたびに、送る・止めるを切り替える（構成の直後は止めている）
    wire ask;
    reg talk = (UART_ASK == 0);
    generate
        if (UART_ASK != 0) begin : g_ask
            uart_rx #(.DIV(417)) urx (.clk(sysf), .rx(uart_rx), .data(), .valid(ask));
        end else begin : g_noask
            assign ask = 1'b0;
        end
    endgenerate
    always @(posedge sysf) begin
        fe_d <= frame_end;
        if (ask) talk <= ~talk;
        send <= talk && (fe || quiet == 25'd24_000_000);
        quiet <= (fe || quiet == 25'd24_000_000) ? 25'd0 : quiet + 25'd1;
    end
    generate
        if (XT != 0) begin : g_stx
            status_uart #(
                .LEN(111),
                .TPL("F%%%% C%%%%%%%% L%%%% K%%%% W%%%% S%%%% D%%%% H% B%%%% P%%%%%% X%%%%%%%% Y%%%%%%%% Z% V%%%%%%%%%%%%%%%%%%%%%%%%"),
                .NDIG(84),
                .DIV(417)
            ) st (
                .clk(sysf), .send(send),
                .v({frames, crc, late, cmds, vwrites, stalls, dbg, 1'b0, mready, str, ~haltedn, berr, pc,
                    xm_fills, xm_stops, xm_st, xm_dbg}),
                .tx(uart_tx)
            );
        end else begin : g_st
            status_uart #(
                .LEN(62),
                .TPL("F%%%% C%%%%%%%% L%%%% K%%%% W%%%% S%%%% D%%%% H% B%%%% P%%%%%%"),
                .NDIG(43),
                .DIV(417)
            ) st (
                .clk(sysf), .send(send),
                .v({frames, crc, late, cmds, vwrites, stalls, dbg, 1'b0, mready, str, ~haltedn, berr, pc}),
                .tx(uart_tx)
            );
        end
    endgenerate

    assign led = ~{lock, mready, !por, str, hdmi_lock, frames[5]};
endmodule

`default_nettype wire
