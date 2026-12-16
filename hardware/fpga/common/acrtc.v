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
// レジスタ（OMR、DCR、r82〜r8C、rCA〜rCE、rEA）は t1 の時点で表示の側に書く（表示は tick の周期に使う）。描画が
// 使う OMR の STR と MWR1 は、wr の時点の描画の側の写しを使う（前の tick を処理し終える前に変えない）。
//
// VRAM の口：描画の読み書きを先に、表示の先読みをあとに、1 つずつ順に頼む。描画の書込みは頼んだ周期に
// 表示の写しにも渡す（acrtc_disp.v。順に頼むので、あとの先読みは書いた値を読む）。
`default_nettype none

module acrtc (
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
    // 表示（video_out.v へ）
    output wire        str,
    output wire        ov,
    output wire [8:0]  dot,
    output wire [8:0]  raster,
    output wire        disp1,
    output wire        fetch,
    output wire [15:0] fword,
    output wire [1:0]  hsd,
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
    reg [15:0] regs [0:63];
    integer i;
    initial for (i = 0; i < 64; i = i + 1) regs[i] = 16'h0000;
    // 表示の側（t1 の時点で書く）
    reg [15:0] omr_v = 0;
    reg [15:0] hsr = 0, hdr = 0, vsr = 0, vdr = 0, sp0 = 0, sp1 = 0, mwr1 = 0, sar1h = 0, sar1l = 0, zfr = 0;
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

    // ---------------------------------------------------------------- 描画
    wire [2:0] d_take;
    wire d_ced, d_ced_clr, d_ard, d_cer;
    wire d_push = 1'b0;               // 読出し FIFO に入れるコマンドは未実装
    wire [15:0] d_push_data = 16'h0000;
    wire d_req, d_we;
    wire [15:0] d_addr, d_wdata;
    reg d_ack = 1'b0;
    reg [15:0] d_rdata = 0;
    wire free;
    reg abort = 1'b0;
    wire mirror_we;
    wire [15:0] mirror_addr, mirror_data;

    acrtc_draw draw (
        .clk(clk), .rst(abort | ~prstn), .run(run), .ov(ov), .free(free), .ccr(ccr),
        .mw0(mwr0), .mw1(mw1d), .mw2(mwr2), .mw3(mwr3),
        .wf_n(wf_n), .wf_q0(wf[wf_rd]), .wf_q1(wf[wf_rd + 3'd1]), .wf_q2(wf[wf_rd + 3'd2]),
        .wf_q3(wf[wf_rd + 3'd3]), .wf_take(d_take),
        .set_ced(d_ced), .clr_ced(d_ced_clr), .set_ard(d_ard), .set_cer(d_cer),
        .m_req(d_req), .m_we(d_we), .m_addr(d_addr), .m_wdata(d_wdata), .m_ack(d_ack), .m_rdata(d_rdata),
        .mirror_we(mirror_we), .mirror_addr(mirror_addr), .mirror_data(mirror_data),
        .cmds(cmds), .vwrites(vwrites), .stalls(stalls), .dbg(dbg)
    );

    // ---------------------------------------------------------------- 表示
    wire pf_req;
    wire [15:0] pf_addr;
    reg pf_ack = 1'b0;
    wire ev;

    acrtc_disp disp (
        .clk(clk), .tick(tick), .la(la), .str(str), .interleave(omr_v[3]), .omr_ram(omr_v[7]),
        .hsr(hsr), .hdr(hdr), .vsr(vsr), .vdr(vdr), .sp0(sp0), .sp1(sp1), .dcr(dcr),
        .mwr1(mwr1), .sar1h(sar1h), .sar1l(sar1l), .zfr(zfr),
        .ev(ev), .ov(ov), .dot(dot), .raster(raster), .disp1(disp1), .free(free), .fetch(fetch),
        .fword(fword), .hsd(hsd), .hsync_n(hsync_n), .hsync_la(hsync_la), .vsync_n(vsync_n), .late(late),
        .pf_req(pf_req), .pf_addr(pf_addr), .pf_ack(pf_ack), .pf_data(v_rdata),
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
    wire r_pop = r_reg && ar == 8'h00 && rf_n != 0;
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
                8'h82: hsr <= din;
                8'h84: hdr <= din;
                8'h86: vsr <= din;
                8'h88: vdr <= din;
                8'h8A: sp1 <= din;
                8'h8C: sp0 <= din;
                8'hCA: mwr1 <= din;
                8'hCC: sar1h <= din;
                8'hCE: sar1l <= din;
                8'hEA: zfr <= din;
                default: ;
            endcase
        end
        if (!prstn) omr_v <= omr_v & 16'h3FFF;
    end

    always @(posedge clk) begin
        abort <= 1'b0;

        flags <= (((flags & ~draw_clr) | flags_set) & ~cpu_clr);
        if (w_push) begin
            wf[wf_wr] <= din;
            wf_wr <= wf_wr + 3'd1;
        end
        wf_rd <= wf_rd + w_pop;
        wf_n <= wf_n + {3'd0, w_push} - {1'b0, w_pop};
        if (r_push) begin
            rf[rf_wr] <= d_push_data;
            rf_wr <= rf_wr + 3'd1;
        end
        if (r_pop) rf_rd <= rf_rd + 3'd1;
        rf_n <= rf_n + {3'd0, r_push} - {3'd0, r_pop};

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

        // 打切り（ABT が 0→1）と RES
        if (abort || !prstn) begin
            wf_rd <= 0; wf_wr <= 0; wf_n <= 0;
            rf_rd <= 0; rf_wr <= 0; rf_n <= 0;
            flags <= SR_CED;
        end
        if (!prstn) begin
            ccr <= 16'h8000;
            omr <= omr & 16'h3FFF;
        end
    end
endmodule

`default_nettype wire
