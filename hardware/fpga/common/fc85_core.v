// SPDX-License-Identifier: CERN-OHL-P-2.0
// fc85 の 1 台（docs/impl/fpga.md §04）。68000 と CPU・メモリ部（common/fc85_host.v）で Boot ROM の BIOS を動かし、
// HD63484（common/acrtc.v）が VRAM に描いた画面を、映像の出力段（common/video_out.v）から HDMI（hdmi_fb.v）に
// 出す。口（parameter）で、20K の板に入る組立て（周辺の一部は仮の答え common/io_stub.v、Main RAM・VRAM は
// SDRAM。common/mem_arb.v で 68000 が先）から、138K の全部入りまでを選ぶ。
// 1 台の中身は common/fc85_unit.v で、ここは板の側（PLL、画面の緩衝 video_fb.v と HDMI、状態の行）を持つ。2 台は
// common/fc85_twin.v（DR-255）。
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
    parameter integer XT = 0,          // 1 なら、Main RAM と Staging RAM を外の記憶に置き（xmem.v のキャッシュと
                                       // xm_* の口）、外れた行を待つ間 1 台の時計を止める（DR-253、DR-254。
                                       // FABRIC と VRAM_BRAM も 1 にする）
    parameter integer MIDI_LOOP = 0,   // 1 なら MIDI OUT の線を MIDI IN に戻す（模擬の試験。sim.py --midi）。0 なら
                                       // MIDI IN は休み
    parameter integer DOC = 0,         // 1 なら DOC 子基板を挿す（doc_fpga.v。DR-264。FABRIC と AUDIO も 1 にする）
    parameter integer BEND = 0         // 1 ならベンドの回路を置く（bend_regs.v。DR-271）。この 1 台の組立てには外からの
                                       // 口がなく、模擬（sim/fc85_sim.sv の +bends）が sim_* を動かして確かめる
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
    output wire [19:0]  xm_ca,
    output wire [15:0]  xm_cd,
    output wire [1:0]   xm_cm,
    input  wire         xm_rv,
    output wire         xm_rr,
    input  wire [255:0] xm_rd,
    input  wire [3:0]   xm_st           // 外の記憶の口の状態（状態の行の Z。形は口ごと）
);
    wire sysf, lock, sys;
    pll48 pll (.clkin(clk), .clkout(sysf), .lock(lock));
    assign sysf_o = sysf;

    wire px_we, pal_we, frame_end, mready, str, haltedn, por, a_tog;
    wire [7:0] px_x, px_y, pal_line;
    wire [3:0] px_idx, pal_idx;
    wire [11:0] pal_rgb;
    wire [31:0] crc;
    wire [15:0] frames, late, cmds, vwrites, stalls, dbg, berr;
    wire [23:0] pc;
    wire [31:0] xm_fills, xm_stops;
    wire [95:0] xm_dbg;
    wire signed [15:0] a_l, a_r;
    wire midi_txd;
    reg sim_we = 1'b0, sim_rx = 1'b1;               // 模擬だけが動かす（板では変わらない）
    reg [35:0] sim_d = 36'd0;
    fc85_unit #(
        .ROM_AW(ROM_AW), .CART_AW(CART_AW), .DRAW_EXT(DRAW_EXT), .DSP(DSP), .FABRIC(FABRIC), .VRAM_BRAM(VRAM_BRAM),
        .AUDIO(AUDIO), .TEMPORAL(TEMPORAL), .MAIN_BRAM(MAIN_BRAM), .XT(XT), .ROM_EXT(0),
        .DOC(DOC), .BEND(BEND)
    ) u (
        .sysf(sysf), .lock(lock), .sys_o(sys),
        .O_sdram_clk(O_sdram_clk), .O_sdram_cke(O_sdram_cke), .O_sdram_cs_n(O_sdram_cs_n),
        .O_sdram_cas_n(O_sdram_cas_n), .O_sdram_ras_n(O_sdram_ras_n), .O_sdram_wen_n(O_sdram_wen_n),
        .O_sdram_dqm(O_sdram_dqm), .O_sdram_addr(O_sdram_addr), .O_sdram_ba(O_sdram_ba), .IO_sdram_dq(IO_sdram_dq),
        .xm_ok(xm_ok), .xm_cv(xm_cv), .xm_cr(xm_cr), .xm_cw(xm_cw), .xm_ca(xm_ca), .xm_cd(xm_cd), .xm_cm(xm_cm),
        .xm_rv(xm_rv), .xm_rr(xm_rr), .xm_rd(xm_rd),
        .rom_xa(), .rom_xq(16'hFFFF), .crom_xa(), .crom_xq(8'hFF),
        .px_we(px_we), .px_x(px_x), .px_y(px_y), .px_idx(px_idx),
        .pal_we(pal_we), .pal_line(pal_line), .pal_idx(pal_idx), .pal_rgb(pal_rgb),
        .a_tog(a_tog), .a_l(a_l), .a_r(a_r),
        .hold(1'b0), .cart_in(1'b0), .doc_in(1'b1), .pad_a(8'd0), .pad_b(8'd0),
        .bw_clk(sys), .bw_we(sim_we), .bw_d(sim_d), .rom_we(), .rom_wd(),
        .midi_rxd(MIDI_LOOP != 0 ? midi_txd : sim_rx), .midi_txd(midi_txd), .midi_cnt(),
        .frame_end(frame_end), .frames(frames), .crc(crc), .late(late), .cmds(cmds), .vwrites(vwrites),
        .stalls(stalls), .dbg(dbg), .mready(mready), .str(str), .haltedn(haltedn), .por_o(por), .berr(berr),
        .pc(pc), .xm_fills(xm_fills), .xm_stops(xm_stops), .xm_dbg(xm_dbg)
    );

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
