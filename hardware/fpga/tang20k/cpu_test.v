// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Nano 20K：段 2 の試験（docs/impl/fpga.md §04）。68000 と CPU・メモリ部（common/fc85_host.v）で Boot ROM
// の BIOS を動かす。周辺は仮の答え（common/io_stub.v）。1 秒ごとに状態の行を USB シリアルに送る：
//   halt   68000 が止まった（二重のバスエラー）
//   pc:    最後に読んだ命令の空間（FC＝110）の番地（16 進のまま）
//   cyc    この 1 秒のバスサイクルの数
//   berr   バスエラーで終わったサイクルの数（累計）。berra: は最初のバスエラーの番地
//   irq6   レベル 6（映像）の割込みの応答の数（累計）
//   pal    パレットへの書込みの数、midi は MIDI OUT に書いたバイトの数と最後の値
`default_nettype none

module cpu_test #(
    parameter integer ROM_AW = 13
) (
    input  wire        clk,             // 27 MHz
    output wire [5:0]  led,
    output wire        uart_tx,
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

    // 16 MHz の縁（3 周期に 1 回）
    reg [1:0] ph = 0;
    always @(posedge sys) ph <= (ph == 2'd2) ? 2'd0 : ph + 2'd1;
    wire en16 = ph == 2'd2;

    wire mreq, mref_ok, mwe, mbusy, mack;
    wire [21:0] maddr;
    wire [15:0] mwdata, mrdata;
    wire [1:0] mwmask;
    sdram mem (
        .clk(sys), .rst(mrst), .ready(mready), .req(mreq), .we(mwe), .addr(maddr), .wdata(mwdata),
        .wmask(mwmask), .ref_ok(mref_ok), .busy(mbusy), .ack(mack), .rdata(mrdata),
        .sdram_clk(O_sdram_clk), .sdram_cke(O_sdram_cke), .sdram_cs_n(O_sdram_cs_n),
        .sdram_ras_n(O_sdram_ras_n), .sdram_cas_n(O_sdram_cas_n), .sdram_we_n(O_sdram_wen_n),
        .sdram_ba(O_sdram_ba), .sdram_a(O_sdram_addr), .sdram_dqm(O_sdram_dqm), .sdram_dq(IO_sdram_dq)
    );

    wire [23:1] a;
    wire asn, udsn, ldsn, rw, cpu_rise, q0, resn, prstn, iodtkn, iovpan, hsync;
    wire dtackn, berrn, vpan, iackn, haltedn;
    wire [15:0] dout, io_rdata;
    wire [2:0] fc;
    wire [7:0] win_n;
    wire [7:1] irqn;
    fc85_host #(.ROM_AW(ROM_AW)) host (
        .clk(sys), .por(por), .en16(en16), .hsync(hsync),
        .a(a), .asn(asn), .udsn(udsn), .ldsn(ldsn), .rw(rw), .dout(dout), .fc(fc), .win_n(win_n),
        .cpu_rise(cpu_rise), .q0(q0), .t0(), .run(), .resn(resn), .prstn(prstn), .io_rdata(io_rdata),
        .iodtkn(iodtkn), .iovpan(iovpan), .irqn(irqn),
        .mem_req(mreq), .mem_ref_ok(mref_ok), .mem_we(mwe), .mem_addr(maddr), .mem_wdata(mwdata),
        .mem_wmask(mwmask), .mem_busy(mbusy), .mem_ack(mack), .mem_rdata(mrdata),
        .bct_clk8(), .bct_f1(), .bct_f0(), .bct_xwn(), .stg_q(16'hFFFF), .fab_rq0n(1'b1), .fab_rq9n(1'b1),
        .fab_opw(1'b1), .fab_pa(15'd0), .cra_fdoen(), .cra_rboen(), .crom_fq(),
        .ch_map({5'd14, 5'd13, 5'd12, 5'd11, 5'd10, 5'd9, 5'd8, 5'd7, 5'd6, 5'd5, 5'd4, 5'd3, 5'd2, 5'd1, 5'd0}),
        .cd_map(32'h76543210), .lf(16'd0),
        .cart_in(1'b0), .cart_xa(), .cart_xneed(), .cart_xq(16'hFFFF),
        .dtackn(dtackn), .berrn(berrn), .vpan(vpan), .iackn(iackn), .haltedn(haltedn), .brgn(1'b1)
    );

    wire midi_stb, vblank;
    wire [7:0] midi_byte;
    wire [15:0] pal_writes;
    wire [8:0] line;
    wire [11:0] pal_rgb;
    io_stub io (
        .clk(sys), .prstn(prstn), .por(por), .t0(1'b0), .cpu_rise(cpu_rise), .q0(q0), .a(a), .asn(asn), .udsn(udsn),
        .ldsn(ldsn), .rw(rw), .din(dout), .win_n(win_n), .rdata(io_rdata), .iodtkn(iodtkn), .iovpan(iovpan),
        .irqn(irqn), .hsync(hsync), .vblank(vblank), .line(line), .midi_stb(midi_stb), .midi_byte(midi_byte),
        .cart_in(1'b0), .pad_a(8'd0), .pad_b(8'd0),
        .midi_rxd(1'b1), .midi_txd(), .midi_cnt(), .pal_writes(pal_writes), .pal_idx(4'd0), .pal_rgb(pal_rgb)
    );

    // ---------------------------------------------------------------- 観察
    reg asn_d = 1'b1, berrn_d = 1'b1, iackn_d = 1'b1;
    reg [23:0] pc = 0, berra = 0;
    reg [31:0] cyc = 0, cyc_last = 0, berr = 0, irq6 = 0;
    reg [15:0] midi_n = 0;
    reg [7:0] midi_last = 0;
    reg [25:0] sec_cnt = 0;
    reg send = 0;
    always @(posedge sys) begin
        asn_d <= asn; berrn_d <= berrn; iackn_d <= iackn;
        send <= 1'b0;
        if (asn_d && !asn) begin
            cyc <= cyc + 32'd1;
            if (fc[1:0] == 2'b10 && rw) pc <= {a, 1'b0};
        end
        if (berrn_d && !berrn) begin
            if (berr == 0) berra <= {a, 1'b0};
            berr <= berr + 32'd1;
        end
        if (iackn_d && !iackn && a[3:1] == 3'd6) irq6 <= irq6 + 32'd1;
        if (midi_stb) begin
            midi_n <= midi_n + 16'd1;
            midi_last <= midi_byte;
        end
        if (sec_cnt == 26'd47_999_999) begin
            sec_cnt <= 0;
            send <= 1'b1;
            cyc_last <= cyc;
            cyc <= 0;
        end else begin
            sec_cnt <= sec_cnt + 26'd1;
        end
    end
    status_uart #(
        .LEN(128),
        .TPL("fc85 cpu_test halt=% pc:%%%%%% cyc=%%%%%%%% berr=%%%%%%%% berra:%%%%%% irq6=%%%%%%%% pal=%%%% midi=%%%% last:%%"),
        .NDIG(47),
        .DIV(417)
    ) st (
        .clk(sys), .send(send),
        .v({3'b000, ~haltedn, pc, cyc_last, berr, berra, irq6, pal_writes, midi_n, midi_last}),
        .tx(uart_tx)
    );

    assign led = ~{lock, mready, !por, berr != 0, ~haltedn, irq6[5]};
endmodule

`default_nettype wire
