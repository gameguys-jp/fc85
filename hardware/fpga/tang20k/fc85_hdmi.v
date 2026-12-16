// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Nano 20K：段 3 の試験（docs/impl/fpga.md §04）。68000 と CPU・メモリ部（common/fc85_host.v）で Boot ROM
// の BIOS を動かし、HD63484（common/acrtc.v）が SDRAM の中の VRAM に描いた画面を、映像の出力段
// （common/video_out.v）から HDMI（tang20k/hdmi_fb.v、720×480p に縦横 2 倍）に出す。SDRAM は 68000 と
// VRAM で分ける（common/mem_arb.v。68000 が先）。ほかの周辺は仮の答え（common/io_stub.v）。
// フレームごとに 1 行を USB シリアルに送る（エミュレータの例 frame_crc と突き合わせる）：
//   F  フレームの番号（表示を始めてから）    C  画面の CRC-32
//   L  VRAM の先読みが表示の読出しの点に間に合わなかった数（累計）
//   K  始めた描画のコマンドの数（累計）       W  描画が VRAM に書いた語の数（累計）
//   H  68000 が止まった    B  バスエラーの数（累計）    P  最後に読んだ命令の番地
`default_nettype none

module fc85_hdmi #(
    parameter integer ROM_AW = 13,
    parameter integer CART_AW = 0,     // カートリッジ（0 は差していない。fc85_host.v）
    parameter integer DRAW_EXT = 1,    // 描画の CPY・SCPY・APLL を置く（acrtc_draw.v。20K の組立てでは 0）
    parameter integer DSP = 1          // DSP 子基板と音声クロック（dsp_port.v、audio_clk.v。20K の組立てでは 0
                                       // で、DSP bridge の窓は仮の答え）
) (
    input  wire        clk,             // 27 MHz
    output wire [5:0]  led,
    output wire        uart_tx,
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
    inout  wire [31:0] IO_sdram_dq
);
    wire sys, lock;
    pll48 pll (.clkin(clk), .clkout(sys), .lock(lock));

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
    // 2CLK の位相はエミュレータに合わせ、時刻 0 に縁を置く（それまでは止める）。縁は、その時刻を含む周期の終わりの
    // クロックで効く（周期 c の CPU の立上りは時刻 315(c+1)）ので、時刻 0 は fc85_host の t0 の周期の終わりで、
    // 次の周期の頭の nco が 0
    wire q0, t0, run;
    reg [11:0] nco = 0;
    wire tick = nco >= 12'd2816 - 12'd315;
    always @(posedge sys) nco <= !run ? 12'd0 : tick ? nco + 12'd315 - 12'd2816 : nco + 12'd315;

    // ---------------------------------------------------------------- SDRAM と分け方
    wire s_req, s_we, s_busy, s_ack, s_ref_ok;
    wire [21:0] s_addr;
    wire [15:0] s_wdata, s_rdata;
    wire [1:0] s_wmask;
    sdram mem (
        .clk(sys), .rst(mrst), .ready(mready), .req(s_req), .we(s_we), .addr(s_addr), .wdata(s_wdata),
        .wmask(s_wmask), .ref_ok(s_ref_ok), .busy(s_busy), .ack(s_ack), .rdata(s_rdata),
        .sdram_clk(O_sdram_clk), .sdram_cke(O_sdram_cke), .sdram_cs_n(O_sdram_cs_n),
        .sdram_ras_n(O_sdram_ras_n), .sdram_cas_n(O_sdram_cas_n), .sdram_we_n(O_sdram_wen_n),
        .sdram_ba(O_sdram_ba), .sdram_a(O_sdram_addr), .sdram_dqm(O_sdram_dqm), .sdram_dq(IO_sdram_dq)
    );

    wire c_req, c_we, c_busy, c_ack, c_ok2;
    wire [21:0] c_addr;
    wire [15:0] c_wdata;
    wire [1:0] c_wmask;
    wire v_req, v_we, v_ack;
    wire [15:0] v_addr, v_wdata;
    mem_arb arb (
        .clk(sys),
        .c_req(c_req), .c_we(c_we), .c_addr(c_addr), .c_wdata(c_wdata), .c_wmask(c_wmask), .c_ok2(c_ok2),
        .c_busy(c_busy), .c_ack(c_ack),
        // VRAM は SDRAM の語の番地 $100000 から（68000 の番地では I/O の窓 $200000 の所で、Main RAM などと重ならない）
        .v_req(v_req), .v_we(v_we), .v_addr({6'b010000, v_addr}), .v_wdata(v_wdata), .v_wmask(2'b11),
        .v_ack(v_ack),
        .s_req(s_req), .s_we(s_we), .s_addr(s_addr), .s_wdata(s_wdata), .s_wmask(s_wmask), .s_busy(s_busy),
        .s_ack(s_ack)
    );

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
    fc85_host #(.ROM_AW(ROM_AW), .CART_AW(CART_AW)) host (
        .clk(sys), .por(por), .en16(en16), .hsync(hsync_la),
        .a(a), .asn(asn), .udsn(udsn), .ldsn(ldsn), .rw(rw), .dout(dout), .fc(fc), .win_n(win_n), .prgsn(prgsn),
        .cpu_rise(cpu_rise), .q0(q0), .t0(t0), .run(run), .resn(resn), .prstn(prstn), .io_rdata(io_rdata),
        .iodtkn(iodtkn),
        .iovpan(iovpan), .irqn(irqn),
        .mem_req(c_req), .mem_ref_ok(s_ref_ok), .mem_ok2(c_ok2), .mem_we(c_we), .mem_addr(c_addr),
        .mem_wdata(c_wdata), .mem_wmask(c_wmask), .mem_busy(c_busy), .mem_ack(c_ack), .mem_rdata(s_rdata),
        .dtackn(dtackn), .berrn(berrn), .vpan(vpan), .iackn(iackn), .haltedn(haltedn)
    );

    // ---------------------------------------------------------------- 周辺
    wire [15:0] stub_rdata, ac_rdata, vo_rdata;
    wire stub_dtkn, ac_dtkn, vo_dtkn, vo_irqn6;
    wire [7:1] stub_irqn;
    wire midi_stb;
    wire [7:0] midi_byte;
    io_stub #(.STUB_VIDEO(0), .STUB_DSP(DSP == 0), .CART(CART_AW != 0)) io (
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
    acrtc_cpu acpu (
        .clk(sys), .cpu_rise(cpu_rise), .tick(tick), .phase(nco), .sel(~win_n[0]), .asn(asn), .udsn(udsn),
        .ldsn(ldsn), .rw(rw), .t1(acc_t1), .wr(acc_wr), .rd(acc_rd), .dtackn(ac_dtkn)
    );
    acrtc #(.DRAW_EXT(DRAW_EXT)) ac (
        .clk(sys), .prstn(prstn), .tick(tick), .la(nco != 12'd2816 - 12'd315),
        .acc_t1(acc_t1), .acc_wr(acc_wr), .acc_rd(acc_rd), .a1(a[1]), .rw(rw), .din(dout),
        .rdata(ac_rdata),
        .str(str), .ov(ov), .dot(dot), .raster(raster), .disp1(disp1), .disp2(disp2), .cud(cud),
        .fetch(fetch), .fword(fword), .attr_we(attr_we), .attr_blink1(attr_blink1), .attr_hz(attr_hz),
        .attr_sda(attr_sda), .hsync_n(hsync_n), .hsync_la(hsync_la), .vsync_n(vsync_n), .late(late),
        .v_req(v_req), .v_we(v_we), .v_addr(v_addr), .v_wdata(v_wdata), .v_ack(v_ack), .v_rdata(s_rdata),
        .cmds(cmds), .vwrites(vwrites), .stalls(stalls), .dbg(dbg)
    );

    wire px_we, pal_we, frame_end;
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
        .crc(crc), .frames(frames), .frame_end(frame_end), .pal_writes(pal_writes)
    );

    // DSP 子基板と音声クロック（段 4）
    wire [15:0] dsp_rdata;
    wire dsp_dtkn, dsp_irqn2;
    generate
        if (DSP != 0) begin : g_dsp
            wire beat;
            audio_clk aclk (
                .clk(sys), .t0(t0), .run(run), .cpu_rise(cpu_rise), .q0(q0), .a(a), .asn(asn), .udsn(udsn),
                .ldsn(ldsn), .rw(rw), .din(dout), .sel_fab(~win_n[5]), .beat(beat), .level()
            );
            wire [15:0] p4_q;
            dsp_port dsp (
                .clk(sys), .t0(t0), .prstn(prstn), .cpu_rise(cpu_rise), .q0(q0), .a(a), .asn(asn), .udsn(udsn),
                .ldsn(ldsn), .rw(rw), .din(dout), .sel_br(~win_n[2]), .sel_pg(~prgsn), .beat(beat),
                .rdata(dsp_rdata), .dtackn(dsp_dtkn), .irq2n(dsp_irqn2),
                .p3_mr(1'b0), .p3_si(1'b0), .p3_d(16'd0), .p3_ir(), .p4_mr(1'b0), .p4_so(1'b0), .p4_q(p4_q),
                .p4_or()
            );
        end else begin : g_nodsp
            assign dsp_rdata = 16'd0;
            assign dsp_dtkn = 1'b1;
            assign dsp_irqn2 = 1'b1;
        end
    endgenerate

    always @* begin
        io_rdata = stub_rdata;
        if (!win_n[0]) io_rdata = ac_rdata;
        else if (!win_n[7]) io_rdata = vo_rdata;
        else if (DSP != 0 && (!win_n[2] || !prgsn)) io_rdata = dsp_rdata;
    end
    assign iodtkn = stub_dtkn & ac_dtkn & vo_dtkn & dsp_dtkn;
    assign irqn = {stub_irqn[7], stub_irqn[6] & vo_irqn6, stub_irqn[5:3], stub_irqn[2] & dsp_irqn2, stub_irqn[1]};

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
        .rp_line(rp_line), .rp_idx(rp_idx), .rp_rgb(rp_rgb), .border(12'h000), .frame_end(),
        .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n)
    );

    // ---------------------------------------------------------------- 観察
    reg asn_d = 1'b1, berrn_d = 1'b1;
    reg [23:0] pc = 0;
    reg [15:0] berr = 0;
    reg send = 1'b0;
    reg [24:0] quiet = 0;            // フレームが来ないときも 0.5 秒ごとに送る
    always @(posedge sys) begin
        asn_d <= asn; berrn_d <= berrn;
        send <= frame_end || quiet == 25'd24_000_000;
        quiet <= (frame_end || quiet == 25'd24_000_000) ? 25'd0 : quiet + 25'd1;
        if (asn_d && !asn && fc[1:0] == 2'b10 && rw) pc <= {a, 1'b0};
        if (berrn_d && !berrn) berr <= berr + 16'd1;
    end
    status_uart #(
        .LEN(62),
        .TPL("F%%%% C%%%%%%%% L%%%% K%%%% W%%%% S%%%% D%%%% H% B%%%% P%%%%%%"),
        .NDIG(43),
        .DIV(417)
    ) st (
        .clk(sys), .send(send),
        .v({frames, crc, late, cmds, vwrites, stalls, dbg, 1'b0, mready, str, ~haltedn, berr, pc}),
        .tx(uart_tx)
    );

    assign led = ~{lock, mready, !por, str, hdmi_lock, frames[5]};
endmodule

`default_nettype wire
