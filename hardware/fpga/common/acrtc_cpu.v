// SPDX-License-Identifier: CERN-OHL-P-2.0
// 68000 から ACRTC へのアクセスの時刻（DR-158、docs/spec/video.md §04。エミュレータの board/src/console.rs の
// acrtc_timing・acrtc と、acrtc.rs の abr_edge に合わせる）。ブリッジの調停（ABR）は、S4 からの偶数の縁で、
// Fabric の DMA が R/W・RS を取っていなければ（acrtc_bridge.v の FS・FSD。block）CQ を立てる（DR-248）。
//   T1：CQ の縁から T_CS＋T_CSS（1,379 単位＝91.2 ns）以後の最初の 2CLK の立上り。ACRTC はここで読み書きする。
//   DTACK：T1 の次の立上りから 1,019 単位（tDTKZL 35 ns、ADC 12.5 ns、68000 のセットアップ 20 ns の中央の値）
//   より後の最初の CPU の立下りで、68000 が認める。
//   バイトの読出しは ADC が選ばない（CQ を立てず、答えない）。バイトの書込みは ACRTC が語として受け、DTACK は
//   出ない（CPU・メモリ部の時間切れでバスエラー）。
// 単位は 1/15.12 GHz（エミュレータの時刻）：48 MHz の 1 周期は 315、2CLK の 1 周期は 2,816、CPU の 1 クロックは 1,890。
// phase は 2CLK の NCO（周期ごとに 315 進み、2,816 で 1 周）の値で、前の立上りから周期の頭までの時間。tick の
// 周期（phase ≥ 2,501）の中に立上りがある。CPU の縁は、許可の周期の終わりの立上り（fx68k が進む時刻）とする。
//
// FPGA の中では、ACRTC の表示は tick の周期にレジスタを使い、描画は tick の 2 周期後（ov）に FIFO の数を見て、
// 次の tick の 1 周期後まで前の tick を処理する。T1 のアクセスを 3 つの時点に分け、エミュレータと同じ「前の tick
// が済み、T1 の tick の前」の順にする：
//   t1：T1 の tick の 1 周期前（表示の側のレジスタの書込みと、RCR の写し）
//   wr：T1 の tick の 1 周期後（書込み。FIFO の語は ov の数に入る）
//   rd：T1 の tick の 2 周期後（読出し。前の tick の描画のフラグが出そろった後）
`default_nettype none

module acrtc_cpu (
    input  wire        clk,          // 48 MHz
    input  wire        cpu_rise,     // CPU の立上りの許可
    input  wire        tick,         // この周期に 2CLK の立上りがある
    input  wire [11:0] phase,        // 2CLK の NCO
    input  wire        sel,          // ACRTC の窓
    input  wire        asn,
    input  wire        udsn,
    input  wire        ldsn,
    input  wire        rw,
    input  wire        block,        // FS か FSD（この縁では CQ を立てない）
    output wire        cq_set,       // この周期の終わりの縁で CQ が立つ
    output wire        t1,
    output reg         wr = 1'b0,
    output reg         rd = 1'b0,
    output wire        dtackn
);
    localparam [13:0] T_CQ_T1 = 14'd1379;           // acrtc::T_CS＋T_CSS
    localparam [13:0] T_T1_DTACK = 14'd2816 + 14'd1019;  // console::acrtc_dtack

    reg cq = 1'b0, t1_seen = 1'b0, p1 = 1'b0, p2 = 1'b0;
    reg [13:0] el = 0;               // CQ の縁からこの周期の頭まで
    reg [13:0] dl = 0;               // CQ の縁から DTACK まで
    wire byte_rd = rw && (udsn != ldsn);
    // 次の周期の立上りの時刻（CQ の縁から）
    wire [13:0] next_edge = el + 14'd2816 - {2'd0, phase};
    assign t1 = cq && !t1_seen && !tick && phase >= 12'd2186 && next_edge >= T_CQ_T1;
    assign cq_set = !asn && cpu_rise && sel && !cq && !byte_rd && !block;

    always @(posedge clk) begin
        p1 <= t1;
        p2 <= p1;
        wr <= p1 && !rw;
        rd <= p2 && rw;
        if (asn) begin
            cq <= 1'b0;
            t1_seen <= 1'b0;
        end else if (cq_set) begin
            cq <= 1'b1;
            el <= 0;
        end else if (cq) begin
            if (el < 14'd16000) el <= el + 14'd315;
            if (t1) begin
                t1_seen <= 1'b1;
                dl <= next_edge + T_T1_DTACK;
            end
        end
    end
    // 立下りはこの周期の終わり（el＋315）。そこで DTACK の時刻を過ぎていれば認める
    assign dtackn = ~(t1_seen && !(udsn != ldsn) && el + 14'd315 > dl);
endmodule

`default_nettype wire
