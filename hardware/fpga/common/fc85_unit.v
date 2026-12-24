// SPDX-License-Identifier: CERN-OHL-P-2.0
// fc85 の 1 台の中身（docs/impl/fpga.md §04）。68000 と CPU・メモリ部（common/fc85_host.v）、HD63484
// （common/acrtc.v）と映像の出力段（common/video_out.v）、周辺。板の側（PLL、画面の緩衝と HDMI、状態の行）は
// 包む側が持つ：1 台は common/fc85_core.v、2 台は common/fc85_twin.v（DR-255）。
// 口（parameter）は fc85_core.v と同じ。ROM_EXT が 1 なら Boot ROM と文字 ROM を外（rom_* の口。2 台で分ける
// common/rom_share.v）に置く。
// CART_EXT が 1 なら（XT のときだけ）カートリッジも外の記憶に置き（DR-263）、cart_in が 1 の間だけ差してある。hold が
// 1 の間は 1 台を電源投入のリセットに止める。止めて 4,096 周期（85 µs）の後から、離すまで、キャッシュをない事に
// するので、外の記憶の中身（カートリッジと RAM）は、止めている間に外から書き換えてよい。
// DOC が 1 なら DOC 子基板（doc_fpga.v。FABRIC と AUDIO も 1 にする）を置き、doc_in が 1 の間だけ挿してある（DR-264）。
// 波形 RAM は、XT なら外の記憶、ほかはブロック RAM。
// BEND が 1 なら、ベンドの設定（bend_regs.v。DR-271）を外の時計（bw_clk）から受ける。0 なら工場出荷のまま。
// 画面は video_out の書く側（px_*・pal_*。1 台の時計）を出し、音は止めない 48 MHz で 48 kHz の標本（a_*）にして出す。
`default_nettype none

module fc85_unit #(
    parameter integer ROM_AW = 13,
    parameter integer CART_AW = 0,
    parameter CART_HEX = "cart_rom.hex",
    parameter integer DRAW_EXT = 1,
    parameter integer DSP = 1,
    parameter integer FABRIC = 1,
    parameter integer VRAM_BRAM = 1,
    parameter integer AUDIO = 1,
    parameter integer TEMPORAL = 1,
    parameter integer MAIN_BRAM = 0,
    parameter integer XT = 0,
    parameter integer ROM_EXT = 0,
    parameter integer CART_EXT = 0,
    parameter integer DOC = 0,
    parameter integer BEND = 0,
    parameter integer PACE = 0          // XT のとき：sysf は 50 MHz で、1 台の時計を平均 48 MHz に間引く（xmem.v。DR-283）
) (
    input  wire         sysf,           // 止めない 48 MHz（PACE なら 50 MHz）
    input  wire         lock,           // その PLL が引き込んだ
    output wire         sys_o,          // 1 台の時計（XT のときは外の記憶を待つ間止まる）
    output wire         O_sdram_clk,
    output wire         O_sdram_cke,
    output wire         O_sdram_cs_n,
    output wire         O_sdram_cas_n,
    output wire         O_sdram_ras_n,
    output wire         O_sdram_wen_n,
    output wire [3:0]   O_sdram_dqm,
    output wire [10:0]  O_sdram_addr,
    output wire [1:0]   O_sdram_ba,
    inout  wire [31:0]  IO_sdram_dq,
    // 外の記憶（XT。形は xmem.v。止めない 48 MHz の側）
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
    // 外の ROM（ROM_EXT。番地を出した縁の値を、次の周期に受ける。時計は sys_o）
    output wire [ROM_AW-1:0] rom_xa,
    input  wire [15:0]  rom_xq,
    output wire [14:0]  crom_xa,
    input  wire [7:0]   crom_xq,
    // 画面（video_fb.v の書く側。1 台の時計）
    output wire         px_we,
    output wire [7:0]   px_x,
    output wire [7:0]   px_y,
    output wire [3:0]   px_idx,
    output wire         pal_we,
    output wire [7:0]   pal_line,
    output wire [3:0]   pal_idx,
    output wire [11:0]  pal_rgb,
    // 音（止めない 48 MHz で 1,000 周期ごとに a_l・a_r を置いてから a_tog を返す）
    output reg          a_tog = 1'b0,
    output reg  signed [15:0] a_l = 0,
    output reg  signed [15:0] a_r = 0,
    // 外からの指図（ほかの時計の register から。止まっている値として扱い、ここで 2 段に受ける）
    input  wire         hold,           // 1 台を止める
    input  wire         cart_in,        // カートリッジが差してある（CART_EXT。変えるのは hold の間）
    input  wire         doc_in,         // DOC 子基板が挿してある（DOC。変えるのは hold の間）
    input  wire [7:0]   pad_a,          // パッド（押すと 1。io_stub.v）
    input  wire [7:0]   pad_b,
    // ベンドの設定（bend_regs.v。BEND が 0 なら使わない）と、共有の ROM への書込み（rom_share.v。1 台の時計）
    input  wire         bw_clk,
    input  wire         bw_we,
    input  wire [35:0]  bw_d,
    output wire         rom_we,
    output wire [31:0]  rom_wd,
    // MIDI の線（ACIA。common/acia.v。1 台の時計で読み書きする。High が休み）
    input  wire         midi_rxd,
    output wire         midi_txd,
    output wire [63:0]  midi_cnt,       // 観察：{送った数、その和、受けた数、その和}（io_stub.v）
    output wire [15:0]  dac_n,          // 観察：本体 DAC（DOC 子基板があれば DOC の出力）の値の列の、終わったブロックの
                                        // 数と検査値（dac_crc.v）
    output wire [31:0]  dac_crc,
    // 観察（1 台の時計）
    output wire         frame_end,
    output wire [15:0]  frames,
    output wire [31:0]  crc,
    output wire [15:0]  late,
    output wire [15:0]  cmds,
    output wire [15:0]  vwrites,
    output wire [15:0]  stalls,
    output wire [15:0]  dbg,
    output wire         mready,
    output wire         str,
    output wire         haltedn,
    output wire         por_o,
    output reg  [15:0]  berr = 0,
    output reg  [23:0]  pc = 0,
    output wire [31:0]  xm_fills,
    output wire [31:0]  xm_stops,
    output wire [95:0]  xm_dbg
);
    // 48 MHz：sysf は止めない。sys は 1 台の時計で、XT のときは外の記憶を待つ間、DCE で止める（go。xmem.v）。
    // 1 台の部品は全部 sys で動き、sysf で動くのは xmem.v と、音の標本だけ
    wire go, sys;
    generate
        if (XT != 0) begin : g_gate
            DCE gate (.CLKIN(sysf), .CE(go), .CLKOUT(sys));
        end else begin : g_nogate
            assign sys = sysf;
            assign go = 1'b1;
        end
    endgenerate
    assign sys_o = sys;

    // 外からの指図を受ける。inv は、止めてから十分に後（1 台の回路が止まり、書込みの列も空）で立てる
    reg [1:0] hold_s = 2'b00, cart_s = 2'b00, doc_s = 2'b00, hold_f = 2'b00;
    reg [11:0] hold_n = 12'd0;
    reg inv = 1'b0;
    always @(posedge sys) begin
        hold_s <= {hold_s[0], hold};
        cart_s <= {cart_s[0], cart_in};
        doc_s <= {doc_s[0], doc_in};
    end
    always @(posedge sysf) begin
        hold_f <= {hold_f[0], hold};
        if (!hold_f[1]) hold_n <= 12'd0;
        else if (!(&hold_n)) hold_n <= hold_n + 12'd1;
        inv <= &hold_n;
    end
    wire cart_on = CART_EXT != 0 ? cart_s[1] : CART_AW != 0;
    wire doc_on = DOC != 0 && doc_s[1];

    // リセット：PLL が引き込み、SDRAM の初期化が済んでから 68000 を放す
    reg [3:0] mrst_cnt = 4'd15;
    wire mrst = mrst_cnt != 0;
    always @(posedge sys) if (!lock) mrst_cnt <= 4'd15; else if (mrst) mrst_cnt <= mrst_cnt - 4'd1;
    reg [15:0] por_cnt = 16'hFFFF;
    wire por = por_cnt != 0;
    always @(posedge sys) if (mrst || !mready || hold_s[1]) por_cnt <= 16'hFFFF; else if (por) por_cnt <= por_cnt - 16'd1;
    assign por_o = por;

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
    // カートリッジを外に置くときの口（fc85_host.v の cart_x*）
    wire [18:0] cart_xa;
    wire cart_xneed;
    wire [15:0] cart_xq;
    // DOC の波形 RAM（doc_fpga.v）
    wire dw_v, dw_need, dn_v, dp_rd, dp_need, dp_we;
    wire [4:0] dw_osc;
    wire [15:0] dw_adr, dn_adr, dp_adr;
    wire [7:0] dp_wd, dw_q;
    generate
        if (XT != 0) begin : g_xmem
            // Main RAM と Staging RAM は外の記憶（xmem.v のキャッシュの向こう）。68000 の側の頼みは Main RAM だけ
            // （Staging RAM は FABRIC の staging_fpga.v から。VRAM はブロック RAM なので、mem_arb の s_* は 68000 の
            // c_* と同じ。外れの判定の道を短くするため、c_* から直に取る）
            xmem #(.CART(CART_EXT), .DOC(DOC), .PACE(PACE)) xm (
                .clk(sysf), .uclk(sys), .go(go), .inv(inv),
                .m_req(c_req), .m_we(c_we), .m_addr(c_addr[15:0]), .m_wdata(c_wdata), .m_wmask(c_wmask),
                .m_ack(s_ack), .m_rdata(s_rdata),
                .s_adr(stg_xa), .s_need(stg_xneed), .s_weu(stg_xweu), .s_wel(stg_xwel), .s_wd(stg_xwd),
                .s_q(stg_xq), .c_adr(cart_xa), .c_need(cart_xneed), .c_q(cart_xq),
                .dw_v(dw_v), .dw_need(dw_need), .dw_osc(dw_osc), .dw_adr(dw_adr), .dn_v(dn_v), .dn_adr(dn_adr),
                .dp_rd(dp_rd), .dp_need(dp_need), .dp_we(dp_we), .dp_adr(dp_adr), .dp_wd(dp_wd), .d_q(dw_q),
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
            assign xm_ca = 20'd0;
            assign cart_xq = 16'hFFFF;
            assign xm_cd = 16'd0;
            assign xm_cm = 2'b00;
            assign xm_rr = 1'b0;
            assign xm_fills = 32'd0;
            assign xm_stops = 32'd0;
            assign xm_dbg = 96'd0;
            if (DOC != 0) begin : g_wram
                reg [7:0] wram [0:65535] /* synthesis syn_ramstyle = "block_ram" */;
                reg [7:0] wq = 8'd0;
                integer wi;
                initial for (wi = 0; wi < 65536; wi = wi + 1) wram[wi] = 8'd0;
                always @(posedge sys) begin
                    if (dp_we) wram[dp_adr] <= dp_wd;
                    wq <= wram[dw_v ? dw_adr : dp_adr];
                end
                assign dw_q = wq;
            end else begin : g_nowram
                assign dw_q = 8'd0;
            end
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
    wire dtackn, berrn, vpan, iackn;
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
    wire doc_brgn;
    // ---------------------------------------------------------------- ベンドの設定
    wire [23:0] doc_half;
    wire [19:0] adp_per, adp_map;
    wire sig_one, sig_level, fifo_or1, fifo_or0;
    wire [15:0] ca_map, lf;
    wire [31:0] a_map, ad_map, cd_map;
    wire [74:0] ch_map;
    generate
        if (BEND != 0) begin : g_bend
            bend_regs bend (
                .wclk(bw_clk), .we(bw_we), .wd(bw_d), .clk(sys), .doc_half(doc_half), .adp_per(adp_per), .sig_one(sig_one), .sig_level(sig_level),
                .fifo_or1(fifo_or1), .fifo_or0(fifo_or0), .ca_map(ca_map), .adp_map(adp_map), .a_map(a_map),
                .ad_map(ad_map), .ch_map(ch_map), .cd_map(cd_map), .rom_we(rom_we), .rom_wd(rom_wd), .lf(lf)
            );
        end else begin : g_nobend
            assign doc_half = 24'd7560;
            assign adp_per = 20'd39375;
            assign adp_map = 20'h43210;
            assign {sig_one, sig_level, fifo_or1, fifo_or0} = 4'b0000;
            assign ca_map = 16'h3210;
            assign a_map = 32'h76543210;
            assign ad_map = 32'h76543210;
            assign cd_map = 32'h76543210;
            assign ch_map = {5'd14, 5'd13, 5'd12, 5'd11, 5'd10, 5'd9, 5'd8, 5'd7, 5'd6, 5'd5, 5'd4, 5'd3, 5'd2, 5'd1, 5'd0};
            assign lf = 16'd0;
            assign rom_we = 1'b0;
            assign rom_wd = 32'd0;
        end
    endgenerate

    fc85_host #(.ROM_AW(ROM_AW), .CART_AW(CART_AW), .CART_HEX(CART_HEX), .STG_EXT(FABRIC != 0), .ROM_EXT(ROM_EXT),
              .CART_EXT(CART_EXT)) host (
        .clk(sys), .por(por), .en16(en16), .hsync(hsync_la),
        .a(a), .asn(asn), .udsn(udsn), .ldsn(ldsn), .rw(rw), .dout(dout), .fc(fc), .win_n(win_n), .prgsn(prgsn),
        .cpu_rise(cpu_rise), .q0(q0), .t0(t0), .run(run), .resn(resn), .prstn(prstn), .io_rdata(io_rdata),
        .iodtkn(iodtkn), .brgn(doc_brgn),
        .iovpan(iovpan), .irqn(irqn),
        .mem_req(c_req), .mem_ref_ok(s_ref_ok), .mem_ok2(c_ok2), .mem_we(c_we), .mem_addr(c_addr),
        .mem_wdata(c_wdata), .mem_wmask(c_wmask), .mem_busy(c_busy), .mem_ack(c_ack), .mem_rdata(s_rdata),
        .bct_clk8(bct_clk8), .bct_f1(bct_f1), .bct_f0(bct_f0), .bct_xwn(bct_xwn), .stg_rd(stg_rd), .stg_q(stg_q),
        .fab_rq0n(fab_rq0n), .fab_rq9n(fab_rq9n), .fab_opw(fab_opw), .fab_pa(fab_pa[14:0]), .cra_fdoen(cra_fdoen),
        .cra_rboen(cra_rboen), .crom_fq(crom_fq),
        .rom_xa(rom_xa), .rom_xq(rom_xq), .crom_xa(crom_xa), .crom_xq(crom_xq),
        .ch_map(ch_map), .cd_map(cd_map), .lf(lf),
        .cart_in(cart_on), .cart_xa(cart_xa), .cart_xneed(cart_xneed), .cart_xq(cart_xq),
        .dtackn(dtackn), .berrn(berrn), .vpan(vpan), .iackn(iackn), .haltedn(haltedn)
    );

    // ---------------------------------------------------------------- 周辺
    wire [15:0] stub_rdata, ac_rdata, vo_rdata;
    wire stub_dtkn, ac_dtkn, vo_dtkn, vo_irqn6;
    wire [7:1] stub_irqn;
    wire midi_stb;
    wire [7:0] midi_byte;
    io_stub #(.STUB_VIDEO(0), .STUB_DSP(DSP == 0), .STUB_FABRIC(FABRIC == 0), .STUB_ADPCM(AUDIO == 0),
              .STUB_TEMPORAL(TEMPORAL == 0), .STUB_DOC(DOC == 0), .ACIA(1)) io (
        .clk(sys), .prstn(prstn), .por(por), .t0(t0), .cpu_rise(cpu_rise), .q0(q0), .a(a), .asn(asn), .udsn(udsn),
        .ldsn(ldsn), .rw(rw), .din(dout), .win_n(win_n), .rdata(stub_rdata), .iodtkn(stub_dtkn), .iovpan(iovpan),
        .irqn(stub_irqn), .hsync(), .vblank(), .line(), .midi_stb(midi_stb), .midi_byte(midi_byte),
        .cart_in(cart_on), .pad_a(pad_a), .pad_b(pad_b),
        .midi_rxd(midi_rxd), .midi_txd(midi_txd), .midi_cnt(midi_cnt), .pal_writes(), .pal_idx(4'd0), .pal_rgb()
    );

    wire ov, disp1, disp2, cud, fetch, attr_we, attr_blink1;
    wire [8:0] dot, raster;
    wire [15:0] fword;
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

    wire vblank, hblank;
    wire [15:0] pal_writes;
    video_out vo (
        .clk(sys), .prstn(prstn), .rst(por), .en16(en16), .cpu_rise(cpu_rise), .q0(q0), .hsync(hsync_la),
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
                .in_or1(fifo_or1), .in_or0(fifo_or0),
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

    // DOC の窓（$210000〜$2101FF）：上位の byte だけのアクセスに、子基板があるときだけ答える（ほかはバスエラー。
    // console.rs の doc）。HACK が取り込むのは S4 の立上り（AS が下がった後の最初の CPU の立上り）から。書込みの UDS・LDS は
    // その縁で出るので、次の周期から見る
    reg doc_seen = 1'b0;
    always @(posedge sys) if (asn) doc_seen <= 1'b0; else if (cpu_rise) doc_seen <= 1'b1;
    wire dcsn = !(doc_on && !win_n[1] && a[15:9] == 7'd0 && !asn && ldsn && (!udsn || (!rw && !doc_seen)) &&
                  (doc_seen || cpu_rise));
    wire [7:0] doc_rdata;
    wire doc_irq, doc_beat;
    wire [15:0] doc_chk;
    wire signed [18:0] doc_l, doc_r;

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
            wire p1_l2n, nxw, oe2n, p2_rn, syn1, syn2n, h_bwn, h_bcn;
            wire [7:0] p2_q;
            wire [15:0] p1_q;
            pal_p1a p1a (
                .clk(sys), .ce(en16), .WPHN(wphn), .OPLDN(opldn), .OPVD(opvd), .NXLG(nxlg), .NXP0(nxp0),
                .DTS(p1_dts), .DNF(p1_dnf), .ABQN(abqn), .DACKN(p1_dackn), .PNDN(), .DNMN(), .P1RN(p1_rn),
                .P1MN(p1_mn), .L2N(p1_l2n)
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
            // B 基板の側で FD に出すポート：port 4 の U51–U52（OE4N）、port 7 の Temporal RAM（T7RN。上位は 0）、DOC
            // 子基板の port 2 の U58（OE2N。上位は 0）。A 基板のポート（0、9）は U45–U47 を通す
            wire [15:0] b_fd = !fab_oe4n ? p4_q : (TEMPORAL != 0 && !fab_t7rn) ? {8'h00, tmp_fq}
                               : (DOC != 0 && !oe2n) ? {8'h00, p2_q} : 16'd0;
            wire [15:0] fd_in = {!abhn ? a_rd[15:8] : b_fd[15:8],
                                 !abln ? a_rd[7:0] : !absn ? a_rd[15:8] : b_fd[7:0]};
            // トリガ：1 VBlank、2 HBlank（vtrig。q1 の縁で取る）、3 音声クロック、5 ADPCM の V̄C̄K̄
            fabric_fpga fab (
                .clk(sys), .en16(en16), .en16p(en16p), .resn(resn), .cpu_a(a[11:1]), .cpu_rw(rw),
                .cpu_fcsn(win_n[5]), .cpu_udsn(udsn), .cpu_ldsn(ldsn), .cpu_d(dout), .cpu_q(fab_rdata),
                .cpu_rden(), .dtackn(fab_dtkn), .irq3n(fab_irqn3),
                .fd_in(fd_in), .fd_out(fd_out), .fd_wen(fd_wen), .fd(fab_fd), .pa(pa), .docpresn(!doc_on), .doc(),
                .presn(8'hFF), .rdy1(rdy1), .rdy2(AUDIO != 0 ? adp_ir2 || doc_on : 1'b1), .ir3(p3_ir), .or4(p4_or),
                .ir5(AUDIO != 0 ? adp_ir5 : 1'b1), .or10(1'b0), .xrdy(1'b0),
                .trig({AUDIO != 0 && adp_vck, 1'b0, audio_level, 1'b0, 1'b0}), .vtrig({hblank, vblank}),
                .p1rn(p1_rn), .p2rn(p2_rn),
                .p1mn(p1_mn), .abqn(abqn), .id(), .waudn(), .rstn(), .port_rst(fab_prst), .slot_end(fab_slot_end),
                .sclk(), .lclk(), .wphn(wphn), .ph1(ph1), .ph0(ph0), .opldn(opldn), .opvd(opvd), .nxlg(nxlg),
                .nxp0(nxp0), .nxw(nxw), .opp(),
                .rq0n(fab_rq0n), .rq9n(fab_rq9n), .abhn(abhn), .abln(abln), .absn(absn), .t67n(), .xsn(),
                .opw(fab_opw),
                .sid(fab_sid), .si3(fab_si3), .si5(fab_si5), .so4(fab_so4), .oe4n(fab_oe4n), .t6wn(fab_t6wn),
                .t7rn(fab_t7rn),
                .oe2n(oe2n), .syn1(syn1), .syn2n(syn2n), .dcsn(dcsn), .bwn(h_bwn), .bcn(h_bcn), .b374oen(),
                .brgn(doc_brgn), .opword(opword)
            );
            if (DOC != 0) begin : g_doc
                doc_fpga doc (
                    .clk(sys), .t0(t0), .run(run), .por(por), .prstn(prstn), .en16(en16), .on(doc_on),
                    .q2e(en16 & ~ph1 & ph0), .wphn(wphn), .l2n(p1_l2n), .opldn(opldn), .nxw(nxw), .abqn(abqn),
                    .pa(pa), .fd(fab_fd[7:0]), .p2rn(p2_rn), .u58(p2_q), .syn1(syn1), .syn2n(syn2n), .bwn(h_bwn),
                    .bcn(h_bcn), .rw(rw), .a(a[8:1]), .d(dout[15:8]), .rdata(doc_rdata), .irq(doc_irq),
                    .doc_half(doc_half), .sig_one(sig_one), .sig_level(sig_level), .ca_map(ca_map), .a_map(a_map), .ad_map(ad_map), .lf(lf),
                    .w_v(dw_v), .w_need(dw_need), .w_osc(dw_osc), .w_adr(dw_adr), .n_v(dn_v), .n_adr(dn_adr),
                    .p_rd(dp_rd), .p_need(dp_need), .p_we(dp_we), .p_adr(dp_adr), .p_wd(dp_wd), .q(dw_q),
                    .sum_l(doc_l), .sum_r(doc_r), .chk_beat(doc_beat), .chk_q(doc_chk)
                );
            end else begin : g_nodoc
                assign p2_rn = 1'b1;
                assign p2_q = 8'd0;
                assign syn1 = 1'b0;
                assign syn2n = 1'b1;
            end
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
            assign doc_brgn = 1'b1;
        end
        if (FABRIC == 0 || DOC == 0) begin : g_nodocsig
            assign doc_rdata = 8'hFF;
            assign doc_irq = 1'b0;
            assign doc_beat = 1'b0;
            assign doc_chk = 16'd0;
            assign doc_l = 19'sd0;
            assign doc_r = 19'sd0;
            assign {dw_v, dw_need, dn_v, dp_rd, dp_need, dp_we} = 6'd0;
            assign dw_osc = 5'd0;
            assign dw_adr = 16'd0;
            assign dn_adr = 16'd0;
            assign dp_adr = 16'd0;
            assign dp_wd = 8'd0;
        end
    endgenerate

    // ADPCM と本体 DAC（port 2・5。Fabric のアクセスはスロットの終わりの縁）
    wire [15:0] adp_rdata, dac_latch;
    wire signed [11:0] adpcm_signal;
    wire adp_dtkn, adp_irq, dac_beat;
    generate
        if (AUDIO != 0) begin : g_audio
            adpcm_dac adp (
                .clk(sys), .t0(t0), .run(run), .prstn(prstn), .cpu_rise(cpu_rise), .q0(q0), .a(a), .asn(asn),
                .udsn(udsn), .ldsn(ldsn), .rw(rw), .din(dout), .sel(~win_n[3]), .doc(doc_on), .rdata(adp_rdata),
                .dtackn(adp_dtkn), .irq(adp_irq), .si2(fab_slot_end & fab_sid), .si5(fab_slot_end & fab_si5),
                .fd(fab_fd), .mr2(fab_prst[2]), .mr5(fab_prst[5]), .ir2(adp_ir2), .ir5(adp_ir5), .beat(beat),
                .adp_per(adp_per), .adp_map(adp_map), .lf(lf[12:8]),
                .vck(), .vck_trig(adp_vck), .adpcm_signal(adpcm_signal), .dac_latch(dac_latch),
                .dac_beat(dac_beat)
            );
        end else begin : g_noaudio
            assign adpcm_signal = 12'sd0;
            assign dac_latch = 16'h8080;
            assign dac_beat = 1'b0;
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
        else if (DOC != 0 && !win_n[1]) io_rdata = {doc_rdata, 8'hFF};
    end
    assign iodtkn = stub_dtkn & ac_dtkn & vo_dtkn & dsp_dtkn & fab_dtkn & adp_dtkn & tmp_dtkn;
    assign irqn = {stub_irqn[7], stub_irqn[6] & vo_irqn6, stub_irqn[5], stub_irqn[4] & !(doc_irq && doc_on),
                   stub_irqn[3] & fab_irqn3 & !adp_irq,
                   stub_irqn[2] & dsp_irqn2, stub_irqn[1]};

    // ---------------------------------------------------------------- 音
    // 48 kHz（48 MHz の 1,000 周期ごと）に、エミュレータの console.rs の mix と同じ式で混ぜる（DOC 子基板がなければ
    // 本体 DAC。上位の byte が L、下位が R で、各 (u8−128)≪7。あれば DOC のチャネルの S/H の、偶数（L）と奇数（R）の和を
    // 1,000 周期で平均して 4 で割る。ADPCM は DAC の符号（signal≫2）≪3 の半分を両方に）。平均は 1,000 周期の和の
    // 1049÷2^22（≒1÷3,998）倍。
    // 標本は止めない時計（sysf）で取る：1 台の時計を止めている間は、止まった値を取る（DR-253）。1 台の時計の
    // register は、DCE の分だけ遅れた縁で変わるので、間の立下りで受けてから使う（値は同じで、保持の余裕が半周期。
    // DR-258）。PACE のとき（50 MHz）は、標本の周期を 1,042・1,042・1,041 の繰返しにして 48 kHz ちょうどにし、平均は
    // 初めの 1,000 周期で取る（標本ごとに大きさが変わらない。DR-283）
    reg [10:0] a_cnt = 0;
    reg [1:0] a_ph = 0;
    wire [10:0] a_last = PACE == 0 ? 11'd999 : a_ph == 2'd2 ? 11'd1040 : 11'd1041;
    wire a_in = PACE == 0 || a_cnt < 11'd1000;
    reg [15:0] dac_h = 16'd0;
    reg signed [11:0] adp_h = 12'sd0;
    always @(negedge sysf) begin
        dac_h <= dac_latch;
        adp_h <= adpcm_signal;
    end
    wire signed [15:0] a_dl = $signed({1'b0, dac_h[15:8], 7'd0}) - 16'sd16384;
    wire signed [15:0] a_dr = $signed({1'b0, dac_h[7:0], 7'd0}) - 16'sd16384;
    // DOC の平均（標本の周期の終わりに和を取り、次の標本の周期の頭で掛けておく：1 標本遅れる）。SIG+ だけの配線（sig one）では、
    // どの声にも片寄り（64×音量）が付いて端に当たるので、16 bit にする前に直流を抜く（1 次、512 標本≒15 Hz。LINE OUT の結合
    // コンデンサの代わり [P]）。ふつうの配線では通さない（エミュレータの mix と同じ値のまま）
    wire signed [17:0] a_wl, a_wr;
    generate
        if (DOC != 0) begin : g_mix
            reg signed [18:0] dl_h = 19'sd0, dr_h = 19'sd0;
            reg signed [28:0] al = 29'sd0, ar = 29'sd0, tl = 29'sd0, tr = 29'sd0;
            reg signed [39:0] ml1 = 40'sd0, ml2 = 40'sd0, mr1 = 40'sd0, mr2 = 40'sd0, ml = 40'sd0, mr = 40'sd0;
            always @(negedge sysf) begin
                dl_h <= doc_l;
                dr_h <= doc_r;
            end
            always @(posedge sysf) begin
                if (a_in) begin
                    al <= (a_cnt == 11'd0 ? 29'sd0 : al) + dl_h;
                    ar <= (a_cnt == 11'd0 ? 29'sd0 : ar) + dr_h;
                end
                if (a_cnt == 11'd0) begin
                    tl <= al;
                    tr <= ar;
                end
                ml1 <= (tl <<< 10) + tl;            // 1025
                ml2 <= (tl <<< 4) + (tl <<< 3);     // 24
                ml <= ml1 + ml2;
                mr1 <= (tr <<< 10) + tr;
                mr2 <= (tr <<< 4) + (tr <<< 3);
                mr <= mr1 + mr2;
            end
            reg [1:0] one_s = 2'b00;
            reg signed [27:0] el = 28'sd0, er = 28'sd0;
            wire signed [18:0] xl = $signed(ml[39:22]) - $signed(el[27:9]);
            wire signed [18:0] xr = $signed(mr[39:22]) - $signed(er[27:9]);
            reg signed [17:0] yl = 18'sd0, yr = 18'sd0;
            always @(posedge sysf) begin
                one_s <= {one_s[0], sig_one};
                if (a_cnt == 11'd998) begin
                    el <= one_s[1] ? el + xl : 28'sd0;
                    er <= one_s[1] ? er + xr : 28'sd0;
                end
                yl <= one_s[1] ? (xl > 19'sd131071 ? 18'sd131071 : xl < -19'sd131072 ? -18'sd131072 : xl[17:0]) : ml[39:22];
                yr <= one_s[1] ? (xr > 19'sd131071 ? 18'sd131071 : xr < -19'sd131072 ? -18'sd131072 : xr[17:0]) : mr[39:22];
            end
            assign a_wl = yl;
            assign a_wr = yr;
        end else begin : g_nomix
            assign a_wl = 18'sd0;
            assign a_wr = 18'sd0;
        end
    endgenerate
    reg doc_f = 1'b0;
    wire signed [15:0] s_l, s_r;
    snd_sum suml (.doc_on(doc_f), .doc(a_wl), .dac(a_dl), .adp(adp_h), .q(s_l));
    snd_sum sumr (.doc_on(doc_f), .doc(a_wr), .dac(a_dr), .adp(adp_h), .q(s_r));
    always @(posedge sysf) begin
        doc_f <= doc_on;
        if (a_cnt == a_last) begin
            a_cnt <= 0;
            a_ph <= a_ph == 2'd2 ? 2'd0 : a_ph + 2'd1;
            a_tog <= ~a_tog;
            a_l <= s_l;
            a_r <= s_r;
        end else begin
            a_cnt <= a_cnt + 11'd1;
        end
    end

    // ---------------------------------------------------------------- 観察
    wire [15:0] main_n, docc_n;
    wire [31:0] main_crc, docc_crc;
    dac_crc dcrc (.clk(sys), .rst(!run), .beat(dac_beat), .q(dac_latch), .count(main_n), .crc(main_crc));
    generate
        if (DOC != 0) begin : g_docc
            dac_crc #(.BLOCK(15)) ocrc (.clk(sys), .rst(!run), .beat(doc_beat), .q(doc_chk), .count(docc_n),
                                        .crc(docc_crc));
        end else begin : g_nodocc
            assign docc_n = 16'd0;
            assign docc_crc = 32'd0;
        end
    endgenerate
    assign dac_n = doc_on ? docc_n : main_n;
    assign dac_crc = doc_on ? docc_crc : main_crc;
    reg asn_d = 1'b1, berrn_d = 1'b1;
    always @(posedge sys) begin
        asn_d <= asn; berrn_d <= berrn;
        if (asn_d && !asn && fc[1:0] == 2'b10 && rw) pc <= {a, 1'b0};
        if (berrn_d && !berrn) berr <= berr + 16'd1;
    end
endmodule

// 音の和の片側（DR-054）：DOC（子基板があるとき）か本体 DAC に、ADPCM の (signal≫2)≪3 の半分を足し、16 bit に切る。
// 足す値はどれも符号付きの 18 bit の線にしてから足す：連接（{…}）は符号なしで、式に 1 つ混ざると全体が符号なしに
// なり、負の ADPCM が +65536 ずれて端に張り付く（DR-279。試験台は snd_sum_tb.v）
module snd_sum (
    input  wire               doc_on,
    input  wire signed [17:0] doc,
    input  wire signed [15:0] dac,
    input  wire signed [11:0] adp,
    output wire signed [15:0] q
);
    wire signed [17:0] main = {{2{dac[15]}}, dac};
    wire signed [17:0] voice = {{6{adp[11]}}, adp[11:2], 2'b00};
    wire signed [17:0] base = doc_on ? doc : main;
    wire signed [18:0] v = base + voice;
    assign q = v > 19'sd32767 ? 16'sd32767 : v < -19'sd32768 ? -16'sd32768 : v[15:0];
endmodule

`default_nettype wire
