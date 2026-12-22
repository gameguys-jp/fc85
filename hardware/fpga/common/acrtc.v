// SPDX-License-Identifier: CERN-OHL-P-2.0
// HD63484 ACRTC（エミュレータ chips/src/hd63484.rs に合わせる）：CPU との口、レジスタ、FIFO、表示
// （acrtc_disp.v）、描画（acrtc_draw.v）と、VRAM（SDRAM の中、64K 語）への 1 つの口。
//
// CPU との口（U85 p.59–60）：RS＝A1。RS＝0 の読出しは SR（上位バイトは 1）、書込みは AR（最下位 bit は 0）。
// RS＝1 は AR の指すレジスタ：00 は FIFO（書くと書込み FIFO に積み CED を 0 に、読むと読出し FIFO から出す）、
// 02 CCR（ABT が 0→1 で打切り）、04 OMR、06 DCR、80 RCR（今のラスタ。読出しだけ）、82〜FE は r82〜rFE。
// r80〜rFF に触れると AR は 2 進む。RES（prstn）で CCR は ABT だけ、SR は CED、OMR の M/S と STR は 0、
// FIFO は空。ほかのレジスタは変えない。電源投入ではレジスタは 0、DCR は $4000。
// アクセスの時刻と DTACK は acrtc_cpu.v（DR-158）が決め、T1 の前後の 3 つの時点（t1・wr・rd）を渡す。表示が使う
// レジスタ（OMR、DCR と、acrtc_disp.v が持つ r82〜rEA）は t1 の時点で表示の側に書く（表示は tick の周期に使う）。
// 描画が使う OMR の STR と MWR は、wr の時点の描画の側の写しを使う（前の tick を処理し終える前に変えない）。
//
// VRAM の口：描画の読み書きを先に、表示の先読みをあとに、1 つずつ順に頼む。描画の書込みは頼んだ周期に
// 表示の写しにも渡す（acrtc_disp.v。順に頼むので、あとの先読みは書いた値を読む）。
//
// DMA のピン（U85 p.49–50、p.66–67。エミュレータの dreq・dma_dtack・done・dma_edge。DR-247）：tick ごとに、
// その tick の DACK（dma_dack。tDAKS を見て決めるのは外のブリッジ）で DMA のサイクルを進める（Idle → DACK を
// 取り込んだ T1 → DTACK を出す Ack → DACK が戻った Tn で、書込みは書込み FIFO に積み、読出しは読出し FIFO から
// 出す）。DREQ は描画の段階の後の状態で決まる（描画は tick の 2〜5 周期後に FIFO と語の数を変える。外は tick の
// 6 周期後より後に読む）。DTACK・DONE は tick の次の周期から。CDM（コマンドの DMA）も式だけはエミュレータと同じ
// にした（DONE の入力はない）。
`default_nettype none

module acrtc #(
    parameter integer DRAW_EXT = 1,    // 描画の CPY・SCPY・APLL を置く（acrtc_draw.v の EXT）
    parameter integer DMA = 1          // 描画の DRD・DMOD と DMA のピンを置く（Data Fabric のない 20K の組立てでは 0。DR-248）
) (
    input  wire        clk,
    input  wire        prstn,
    input  wire        tick,          // 2CLK
    input  wire        la,            // この周期の 2CLK の縁は、周期の終わりより前（acrtc_disp.v）
    // CPU（時点は acrtc_cpu.v）
    input  wire        acc_t1,        // T1 の tick の 1 周期前
    input  wire        acc_wr,        // その 2 周期後（書込み）
    input  wire        acc_rd,        // その 3 周期後（読出し）
    input  wire        a1,
    input  wire        rw,
    input  wire [15:0] din,
    output reg  [15:0] rdata = 0,
    // DMA（ブリッジへ）。dma_dack・dma_to・dma_din は tick の周期の値を使う
    input  wire        dma_dack,      // この tick の DACK（Low がアクティブのピンを 1 で）
    input  wire        dma_to,        // DMA の R/W：ACRTC への書込み
    input  wire [15:0] dma_din,
    output wire        dma_dreq,      // 1 で要求（ピンは Low）
    output wire        dma_dtack,
    output wire        dma_done,
    output wire [15:0] dma_dout,      // 読出し FIFO の先頭（空なら 0）
    // 表示（video_out.v へ）
    output wire        str,
    output wire        ov,
    output wire [8:0]  dot,
    output wire [8:0]  raster,
    output wire        disp1,
    output wire        disp2,
    output wire        cud,
    output wire        fetch,
    output wire [15:0] fword,
    output wire        attr_we,
    output wire        attr_blink1,
    output wire [3:0]  attr_hz,
    output wire [1:0]  attr_sda,
    output wire        hsync_n,
    output wire        hsync_la,      // 16 MHz の縁で取る HSYNC（High。acrtc_disp.v）
    output wire        vsync_n,
    output wire [15:0] late,
    // VRAM（mem_arb の口へ。ack まで保つ）
    output reg         v_req = 1'b0,
    output reg         v_we = 1'b0,
    output reg  [15:0] v_addr = 0,
    output reg  [15:0] v_wdata = 0,
    input  wire        v_ack,
    input  wire [15:0] v_rdata,
    // 見るための値
    output wire [15:0] cmds,          // 始めたコマンドの数
    output wire [15:0] vwrites,       // 描画の VRAM への書込みの数
    output wire [15:0] stalls,        // 描画がエミュレータの時刻からずれた数（acrtc_draw.v）
    output wire [15:0] dbg            // 描画の状態（acrtc_draw.v）
);
    localparam [7:0] SR_CER = 8'h80, SR_ARD = 8'h40, SR_CED = 8'h20, SR_LPD = 8'h10;

    // ---------------------------------------------------------------- レジスタ
    reg [7:0] ar = 0;
    reg [15:0] ccr = 16'h8000, omr = 0, dcr = 16'h4000;
    reg [7:0] flags = SR_CED;
    reg [15:0] regs [0:63] /* synthesis syn_ramstyle = "distributed_ram" */;      // 小さいので、ブロック RAM を使わない
    integer i;
    initial for (i = 0; i < 64; i = i + 1) regs[i] = 16'h0000;
    // 表示の側（t1 の時点で書く。r82〜rEA は acrtc_disp.v）
    reg [15:0] omr_v = 0;
    // 描画の側（wr の時点で書く）
    reg [11:0] mwr0 = 0, mw1d = 0, mwr2 = 0, mwr3 = 0;
    reg [8:0] rcr = 0;               // T1 の tick の前のラスタ

    // FIFO（8 語）
    reg [15:0] wf [0:7];
    reg [2:0] wf_rd = 0, wf_wr = 0;
    reg [3:0] wf_n = 0;
    reg [15:0] rf [0:7];
    reg [2:0] rf_rd = 0, rf_wr = 0;
    reg [3:0] rf_n = 0;

    wire [7:0] status = flags | ((rf_n == 4'd8) ? 8'h08 : 8'h00) | ((rf_n != 0) ? 8'h04 : 8'h00) |
                        ((wf_n != 4'd8) ? 8'h02 : 8'h00) | ((wf_n == 0) ? 8'h01 : 8'h00);

    assign str = omr_v[14];
    wire run = omr[14] && !ccr[15] && !ccr[14];

    // ---------------------------------------------------------------- DMA
    reg [1:0] dcyc = 0;              // 0 Idle、1 T1、2 Ack（DTACK を出す）
    reg dcw = 1'b0;                  // このサイクルは ACRTC への書込み
    reg dlast = 1'b0;                // このサイクルが最後の語（DONE）
    reg dread = 1'b0;                // 転送の向き：VRAM から読む（DRD）
    reg [31:0] dcount = 0, dtotal = 0;
    wire cdm = ccr[12];
    wire dk = DMA != 0 && dma_dack;
    wire d_busy = dcyc != 2'd0;
    wire [31:0] d_cn = dcount + {31'd0, d_busy};
    assign dma_dreq = DMA != 0 && run &&
                      (cdm ? (!d_busy && wf_n != 4'd8) :
                       (dtotal != 0 && ccr[13] && !(d_busy && ccr[11]) && d_cn < dtotal &&
                        (dread ? rf_n > {3'd0, d_busy} : wf_n + {3'd0, d_busy} < 4'd8)));
    assign dma_dtack = dcyc == 2'd2;
    assign dma_done = d_busy && dlast;
    assign dma_dout = (rf_n != 0) ? rf[rf_rd] : 16'h0000;
    // Tn の tick：書込みは書込み FIFO に積み（満杯なら捨てる）、読出しは読出し FIFO から出す
    wire d_tn = tick && dcyc == 2'd2 && !dk;
    wire d_wpush = d_tn && dcw && wf_n != 4'd8;
    wire d_rpop = d_tn && !dcw && rf_n != 0;

    // ---------------------------------------------------------------- 描画
    wire [2:0] d_take;
    wire d_ced, d_ced_clr, d_ard, d_cer;
    wire d_push, d_fill;             // DRD：読出し FIFO の場所を取る、その値を入れる
    wire [15:0] d_fill_data;
    reg [2:0] rf_fp = 0;             // 次に値を入れる場所（場所を取った順に入れる）
    wire d_dma_set, d_dma_rd;
    wire [31:0] d_dma_total;
    wire d_req, d_we;
    wire [15:0] d_addr, d_wdata;
    reg d_ack = 1'b0;
    reg [15:0] d_rdata = 0;
    wire free;
    reg abort = 1'b0;
    wire mirror_we;
    wire [15:0] mirror_addr, mirror_data;
    wire [15:0] pq_addr;
    wire pq_hit;

    acrtc_draw #(.EXT(DRAW_EXT), .DMA(DMA)) draw (
        .clk(clk), .rst(abort | ~prstn), .run(run), .ov(ov), .free(free), .ccr(ccr),
        .mw0(mwr0), .mw1(mw1d), .mw2(mwr2), .mw3(mwr3),
        .wf_n(wf_n), .wf_q0(wf[wf_rd]), .wf_q1(wf[wf_rd + 3'd1]), .wf_q2(wf[wf_rd + 3'd2]),
        .wf_q3(wf[wf_rd + 3'd3]), .wf_q4(wf[wf_rd + 3'd4]), .wf_take(d_take),
        .set_ced(d_ced), .clr_ced(d_ced_clr), .set_ard(d_ard), .set_cer(d_cer),
        .rf_n(rf_n), .rf_push(d_push), .rf_fill(d_fill), .rf_fill_d(d_fill_data),
        .dma_set(d_dma_set), .dma_total(d_dma_total), .dma_rd(d_dma_rd),
        .m_req(d_req), .m_we(d_we), .m_addr(d_addr), .m_wdata(d_wdata), .m_ack(d_ack), .m_rdata(d_rdata),
        .mirror_we(mirror_we), .mirror_addr(mirror_addr), .mirror_data(mirror_data),
        .pq_addr(pq_addr), .pq_hit(pq_hit),
        .cmds(cmds), .vwrites(vwrites), .stalls(stalls), .dbg(dbg)
    );

    // ---------------------------------------------------------------- 表示
    wire pf_req;
    wire [15:0] pf_addr;
    reg pf_ack = 1'b0;
    wire ev;

    acrtc_disp disp (
        .clk(clk), .tick(tick), .la(la), .str(str), .omr(omr_v), .dcr(dcr),
        .wr_t1(acc_t1 && a1 && !rw && ar[7]), .ar(ar), .din(din),
        .ev(ev), .ov(ov), .dot(dot), .raster(raster), .disp1(disp1), .disp2(disp2), .cud(cud), .free(free),
        .fetch(fetch), .fword(fword), .attr_we(attr_we), .attr_blink1(attr_blink1), .attr_hz(attr_hz),
        .attr_sda(attr_sda), .hsync_n(hsync_n), .hsync_la(hsync_la), .vsync_n(vsync_n), .late(late),
        .pf_req(pf_req), .pf_addr(pf_addr), .pf_ack(pf_ack), .pf_data(v_rdata),
        .pq_addr(pq_addr), .pq_hit(pq_hit),
        .mirror_we(mirror_we), .mirror_addr(mirror_addr), .mirror_data(mirror_data)
    );

    // ---------------------------------------------------------------- VRAM の口
    reg v_draw = 1'b0;               // 今の頼みは描画のもの
    reg d_taken = 1'b0;              // 描画の頼みを受けた（ack を返すまで）
    always @(posedge clk) begin
        d_ack <= 1'b0;
        pf_ack <= 1'b0;
        if (v_req) begin
            if (v_ack) begin
                v_req <= 1'b0;
                if (v_draw) begin
                    d_ack <= 1'b1;
                    d_rdata <= v_rdata;
                end else begin
                    pf_ack <= 1'b1;
                end
            end
        end else if (d_req && !d_taken && !d_ack) begin
            v_req <= 1'b1;
            v_draw <= 1'b1;
            v_we <= d_we;
            v_addr <= d_addr;
            v_wdata <= d_wdata;
            d_taken <= 1'b1;
        end else if (pf_req && !pf_ack) begin
            v_req <= 1'b1;
            v_draw <= 1'b0;
            v_we <= 1'b0;
            v_addr <= pf_addr;
        end
        if (d_ack) d_taken <= 1'b0;
    end

    // ---------------------------------------------------------------- CPU のアクセス
    wire reg_hi = ar[7];
    wire [5:0] ri = ar[6:1];
    wire w_reg = acc_wr && a1 && !rw;
    wire r_reg = acc_rd && a1 && rw;
    wire w_push = w_reg && ar == 8'h00 && wf_n != 4'd8;
    wire [2:0] w_pop = (wf_n >= {1'b0, d_take}) ? d_take : wf_n[2:0];   // 描画は取れる数までしか取らない
    wire r_push = d_push && rf_n != 4'd8;
    wire r_pop = (r_reg && ar == 8'h00 && rf_n != 0) || d_rpop;   // CPU の読出しと DMA は同じ周期にない
    // SR のフラグ：描画が立て、FIFO にコマンドを書くと CED を、LPD のレジスタを読むと LPD を消す。CPU が消すのは
    // 前の tick の後なので、同じ周期に前の tick の描画が立てても消す（描画どうしは立てる方を先にする）
    wire [7:0] flags_set = (d_ced ? SR_CED : 8'h00) | (d_ard ? SR_ARD : 8'h00) | (d_cer ? SR_CER : 8'h00);
    wire [7:0] draw_clr = d_ced_clr ? SR_CED : 8'h00;
    wire [7:0] cpu_clr = ((w_reg && ar == 8'h00) ? SR_CED : 8'h00) |
                         ((r_reg && ar >= 8'hEC && ar <= 8'hEF) ? SR_LPD : 8'h00);

    // 表示の側のレジスタ（t1 の時点）
    always @(posedge clk) begin
        if (acc_t1) rcr <= raster;
        if (acc_t1 && a1 && !rw) begin
            case (ar)
                8'h04: omr_v <= din;
                8'h06: dcr <= din;
                default: ;
            endcase
        end
        if (!prstn) omr_v <= omr_v & 16'h3FFF;
    end

    always @(posedge clk) begin
        abort <= 1'b0;

        flags <= (((flags & ~draw_clr) | flags_set) & ~cpu_clr);
        // 書込み FIFO：CPU（T1 の次の周期）と DMA（tick の周期）は同じ周期に積まない
        if (w_push || d_wpush) begin
            wf[wf_wr] <= w_push ? din : dma_din;
            wf_wr <= wf_wr + 3'd1;
        end
        wf_rd <= wf_rd + w_pop;
        wf_n <= wf_n + {3'd0, w_push || d_wpush} - {1'b0, w_pop};
        // 読出し FIFO：DRD は場所を取り、値は後で入れる
        if (r_push) rf_wr <= rf_wr + 3'd1;
        if (d_fill) begin
            rf[rf_fp] <= d_fill_data;
            rf_fp <= rf_fp + 3'd1;
        end
        if (r_pop) rf_rd <= rf_rd + 3'd1;
        rf_n <= rf_n + {3'd0, r_push} - {3'd0, r_pop};

        // DMA のサイクル（tick ごと。エミュレータの dma_edge）。コマンドの DMA の語は数えず、DONE も出さない
        if (tick) begin
            case (dcyc)
                2'd0: if (dk) begin
                    dcyc <= 2'd1;
                    dcw <= dma_to;
                    dlast <= !cdm && dtotal != 0 && dcount + 32'd1 == dtotal;
                end
                2'd1: dcyc <= 2'd2;
                default: if (!dk) begin
                    dcyc <= 2'd0;
                    dlast <= 1'b0;
                    if (!cdm && dcount < dtotal) dcount <= dcount + 32'd1;
                end
            endcase
        end
        // 描画が DWT・DMOD・DRD を始めた：DDM ならデータの DMA の語の数（エミュレータは実行を始めたときの DDM）
        if (DMA != 0 && d_dma_set) begin
            dtotal <= ccr[13] ? d_dma_total : 32'd0;
            dcount <= 0;
            dread <= d_dma_rd;
        end

        if (acc_rd && rw) begin
            if (!a1) rdata <= {8'hFF, status};
            else begin
                case (ar)
                    8'h00: rdata <= (rf_n != 0) ? rf[rf_rd] : 16'h0000;
                    8'h02: rdata <= ccr;
                    8'h04: rdata <= omr;
                    8'h06: rdata <= dcr;
                    8'h80: rdata <= {7'd0, rcr};
                    default: rdata <= reg_hi ? regs[ri] : 16'h0000;
                endcase
                if (reg_hi) ar <= ar + 8'd2;
            end
        end
        if (acc_wr && !rw) begin
            if (!a1) ar <= {din[7:1], 1'b0};
            else begin
                case (ar)
                    8'h02: begin
                        ccr <= din;
                        if (din[15] && !ccr[15]) abort <= 1'b1;
                    end
                    8'h04: omr <= din;
                    default: ;
                endcase
                if (reg_hi && ar != 8'h80) begin
                    regs[ri] <= din;
                    case (ar)
                        8'hC2: mwr0 <= din[11:0];
                        8'hCA: mw1d <= din[11:0];
                        8'hD2: mwr2 <= din[11:0];
                        8'hDA: mwr3 <= din[11:0];
                        default: ;
                    endcase
                end
                if (reg_hi) ar <= ar + 8'd2;
            end
        end

        // 打切り（ABT が 0→1）と RES。DMA の要求をやめる（動いているサイクルは DACK が戻るまで続ける）
        if (abort || !prstn) begin
            wf_rd <= 0; wf_wr <= 0; wf_n <= 0;
            rf_rd <= 0; rf_wr <= 0; rf_n <= 0; rf_fp <= 0;
            flags <= SR_CED;
            dtotal <= 0; dcount <= 0;
        end
        if (!prstn) begin
            ccr <= 16'h8000;
            omr <= omr & 16'h3FFF;
        end
    end
endmodule

`default_nettype wire
