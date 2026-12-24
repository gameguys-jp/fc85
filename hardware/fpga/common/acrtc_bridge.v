// SPDX-License-Identifier: CERN-OHL-P-2.0
// ACRTC と Data Fabric の port 1 のつなぎ（A 基板のブリッジ）の FPGA 版（DR-248）：ABR の調停（FS・FSD・FO と、
// 68000 の CQ との取り合い）、ACRTC の DACK、同期化の 74LS175（DREQ と DTACK は 2 段、DONE は 1 段）、DMA の
// 読出しの語のラッチ（74LS373 と RL・RHN）。エミュレータの board/src/acrtc.rs の模型（DR-158、DR-088）に合わせる。
// B 基板の P1A は外に PAL の式（pal_p1a）で置き、その DACKN を受け、DTS・DNF を渡す。
//
// 時刻はエミュレータと同じ単位（1/15.12 GHz）。tabs は今の周期の頭の時刻（t0 の周期の終わりが 0）、2CLK の
// 立上りは tick の周期の e＝tabs＋2816−nco、16 MHz の縁は en16 の周期の終わり Q＝tabs＋315。
// - 線（ACRTC の DREQ・DTACK・DONE と、ABR の DACK）は、エミュレータの Line と同じく（値、前の値、変わった時刻）
//   で持つ。DREQ は e＋756、DONE は e＋756、DTACK は FO の間に ACRTC が DTACK を出したら e＋1164 に上がり、FO を
//   戻した縁 Q の Q＋333 に下がる。DACK は FO が変わった縁の Q＋227 に変わり、ACRTC は立上りの 605 前の値を取る。
// - FPGA の ACRTC は、tick の周期の後に段階を進めるので（acrtc.v）、DREQ の値が出そろうのは tick の 6 周期後。
//   そこで同期化の段を縁ごとに進めず、取る側（P1A、Fabric の RDY）が縁 Q で見る値を、線の過去の値から直接
//   求める：2 段の出力を縁 Q で取ると、1 段目が縁 Q−1890 で取った値（線の Q−2041 の値）、1 段の DONE は Q−945 で
//   取った値（Q−1096 の値）。2 段目と取る側の判定点に線の変わり目が来ることはない（16 MHz の縁の間隔で決まる）。
// - 1 段目の判定点（縁の 151 前）にちょうど線の変わり目が来たとき、エミュレータは擬似乱数で新旧を決める
//   （sync.rs の meta。`splitmix64(鍵 ^ 縁の時刻×0x9E3779B97F4A7C15)` の bit 63 が 0 なら新しい値）。2CLK と
//   16 MHz の位相は 2,661,120 単位ごとに繰り返すので、その時刻は前もって分かる。次の時刻の 3 つの値を、掛け算を
//   1 bit ずつ回して先に求めておく（約 400 周期。間隔は 8,448 周期）。1 段目が決まるまでの時間が延びて、DONE を
//   取る P1A の判定点に届く場合（擬似乱数がほぼ半分のとき。1 回の一致あたり約 1.5×10⁻⁶）は扱わない [V]。
// - 個体と温度（`dram unit`・`dram temp`）と、同期化の段のベンド点（`set_sync`）は扱わない（個体 0・25 °C・2 段）。
`default_nettype none

module acrtc_bridge (
    input  wire        clk,           // 48 MHz
    input  wire        t0,            // この周期の終わりが時刻 0
    input  wire        en16,          // この周期の終わりが 16 MHz の縁
    input  wire        even,          // その縁が偶数（CPU の立上り）
    input  wire        q2e,           // その縁が q2（Fabric の MCLK）
    input  wire        clk8,          // ABR の PAL の入力（縁の前の値）
    input  wire        f0,
    input  wire        tick,
    input  wire        la,            // この周期の 2CLK の縁は周期の終わりより前
    input  wire [11:0] nco,
    // ACRTC（acrtc.v）
    input  wire        ac_dreq,
    input  wire        ac_dtack,
    input  wire        ac_done,
    input  wire [15:0] ac_dout,
    output wire        dack,          // この tick の DACK
    output reg         bus_write = 1'b0,
    output reg  [15:0] bus_data = 0,
    // 68000（acrtc_cpu.v）
    input  wire        cq_set,        // この縁で CQ が立つ
    input  wire        asn,
    output wire        cq_block,      // FS か FSD（CQ を立てない）
    // B 基板（P1A と Fabric）
    input  wire        dackn,         // P1A の DACKN（縁の前の値）
    input  wire        opw,           // OP の向き（H が ACRTC への書込み）
    input  wire [15:0] fd_w,          // A 基板の FD の値（Fabric の書込みの語）
    output wire        dts,           // 2 段目の DTACK（P1A と ABR が縁で取る値）
    output wire        dnf,           // DONE（1 段）
    output reg         rdy1 = 1'b0,   // 2 段目の DREQ を q2 の縁で取った値
    output reg         rhn = 1'b1,    // ラッチの出力を FD に出す（Low）
    output wire [15:0] fd_q           // ラッチの出力
);
    // ---------------------------------------------------------------- 時刻
    reg [63:0] tabs = 0;
    reg tvalid = 1'b0;
    always @(posedge clk) begin
        tabs <= t0 ? 64'd0 : tabs + 64'd315;
        if (t0) tvalid <= 1'b1;
    end
    // tabs に決まった数を足した値は、1 周期前に作って register に置く（値は同じ。tabs は 1 周期に 315 進む。DR-283）
    reg [31:0] tq = 32'd315;                    // en16 の周期の縁：tabs＋315
    reg [31:0] tb = 32'd2816, tk = 32'd2211;    // tabs＋2816、その 605 前
    always @(posedge clk) begin
        tq <= t0 ? 32'd315 : tabs[31:0] + 32'd630;
        tb <= t0 ? 32'd2816 : tabs[31:0] + 32'd3131;
        tk <= t0 ? 32'd2211 : tabs[31:0] + 32'd2526;
    end
    wire [31:0] te = tb - {20'd0, nco};         // tick の周期の 2CLK の立上り

    // 線：値、前の値、変わった時刻
    reg dq_l = 1'b0, dq_p = 1'b0, dt_l = 1'b0, dt_p = 1'b0, dn_l = 1'b0, dn_p = 1'b0, dk_l = 1'b0, dk_p = 1'b0;
    reg [31:0] dq_at = 0, dt_at = 0, dn_at = 0, dk_at = 0;

    // 時刻は 32 bit で比べるので、線が変わってから半周（142 ms）たつと、x が at より前に見えて前の値に戻ってしまう。
    // そうなる前（1〜4 ms 後）に、前の値を今の値にそろえる（DR-276）
    wire [7:0] th = tq[31:24];
    wire dq_old = th - dq_at[31:24] == 8'd2, dt_old = th - dt_at[31:24] == 8'd2;
    wire dn_old = th - dn_at[31:24] == 8'd2, dk_old = th - dk_at[31:24] == 8'd2;

    // 時刻 x の値（x が at より前なら前の値）。ちょうど at なら擬似乱数（m が 1 なら前の値）
    function val(input l, input p, input [31:0] at, input [31:0] x, input m);
        reg [31:0] d;
        begin
            d = x - at;
            if (d[31]) val = p;
            else if (d == 0 && l != p) val = m ? p : l;
            else val = l;
        end
    endfunction

    // ---------------------------------------------------------------- 擬似乱数（1 段目の判定点の一致）
    localparam [63:0] C1 = 64'h9E3779B97F4A7C15, C2 = 64'hBF58476D1CE4E5B9, C3 = 64'h94D049BB133111EB;
    // 鍵：splitmix64(0x5EC0000000000000 ^ FF の番号)（個体 0）。番号は acrtc.rs の ID_DREQ[0]・ID_DTACK[0]・ID_DONE
    localparam [63:0] K_DREQ = 64'hD96D3223E9F9A0F4, K_DTACK = 64'h11454C352120689E, K_DONE = 64'hFD091021827B41DB;
    // 一致する縁の時刻：DREQ・DONE は e＋907、DTACK は e＋1315 が 945 の倍数になる縁。周期 2,661,120
    // PER と PER×C1 の下位 8 bit は 0 なので、時刻とその積の下位の byte は変わらない。変わらない bit は、レジスタで
    // なく定数で書く：レジスタで書くと、Gowin 1.9.12.04 の合成がその bit に、関係のない回路（HDMI の音の足し算の
    // 途中）の値をつないだ（LOG-125）
    localparam [63:0] PER = 64'd2661120, MPER = 64'h9BAF33B57C68B700;
    localparam [63:0] M1_0 = 64'h65C586FB12A48767, M2_0 = 64'hA037D1FE4D7BE6DF;    // 初めの時刻（2656395、2437155）×C1
    reg [63:8] m1h = M1_0[63:8], m2h = M2_0[63:8];
    wire [63:0] m1 = {m1h, M1_0[7:0]}, m2 = {m2h, M2_0[7:0]};
    // 次の周期へ進める判定（tabs＞n＋4096）は 1 周期前の値で見る（138K の Gowin で 48 MHz に間に合わせるため。DR-250）。
    // 1 周期遅れても、使うのは縁の 1,890 後までなので結果は同じ。t0 の周期は偽にして、0 に戻す前の tabs を持ち越さない
    localparam [63:0] N1X_0 = 64'd2656395 + 64'd4096, N2X_0 = 64'd2437155 + 64'd4096;
    reg [63:8] n1xh = N1X_0[63:8], n2xh = N2X_0[63:8];
    wire [63:0] n1x = {n1xh, N1X_0[7:0]}, n2x = {n2xh, N2X_0[7:0]};
    reg past1 = 1'b0, past2 = 1'b0;
    reg b_dreq = 1'b0, b_done = 1'b0, b_dtack = 1'b0;
    reg need1 = 1'b1, need2 = 1'b1;
    // 1 bit ずつの掛け算：job 1 DREQ、2 DONE、3 DTACK。st 0 は 1 回目、1 は 2 回目
    reg [1:0] job = 0;
    reg st = 1'b0;
    reg [63:0] ma = 0, mc = 0, acc = 0;
    reg [6:0] cnt = 0;
    always @(posedge clk) begin
        if (job == 0) begin
            if (need1) begin
                job <= 2'd1; st <= 1'b0; cnt <= 0; acc <= 0; mc <= C2;
                ma <= (((m1 ^ K_DREQ) + C1) ^ (((m1 ^ K_DREQ) + C1) >> 30));
                need1 <= 1'b0;
            end else if (need2) begin
                job <= 2'd3; st <= 1'b0; cnt <= 0; acc <= 0; mc <= C2;
                ma <= (((m2 ^ K_DTACK) + C1) ^ (((m2 ^ K_DTACK) + C1) >> 30));
                need2 <= 1'b0;
            end
        end else if (cnt != 7'd64) begin
            if (mc[0]) acc <= acc + ma;
            ma <= ma << 1;
            mc <= mc >> 1;
            cnt <= cnt + 7'd1;
        end else if (!st) begin
            st <= 1'b1; cnt <= 0; acc <= 0; mc <= C3;
            ma <= acc ^ (acc >> 27);
        end else begin
            case (job)
                2'd1: b_dreq <= acc[63];
                2'd2: b_done <= acc[63];
                default: b_dtack <= acc[63];
            endcase
            if (job == 2'd1) begin
                job <= 2'd2; st <= 1'b0; cnt <= 0; acc <= 0; mc <= C2;
                ma <= (((m1 ^ K_DONE) + C1) ^ (((m1 ^ K_DONE) + C1) >> 30));
            end else
                job <= 0;
        end
        // 一致の時刻を過ぎたら次の周期へ（使うのは縁の 1,890 後まで）
        past1 <= !t0 && tabs > n1x;
        past2 <= !t0 && tabs > n2x;
        if (tvalid && job == 0 && !need1 && past1) begin
            n1xh <= n1xh + PER[63:8]; m1h <= m1h + MPER[63:8]; need1 <= 1'b1;
        end
        if (tvalid && job == 0 && !need2 && past2) begin
            n2xh <= n2xh + PER[63:8]; m2h <= m2h + MPER[63:8]; need2 <= 1'b1;
        end
    end

    // ---------------------------------------------------------------- 取る側が縁 Q で見る値
    wire [31:0] xa = tq - 32'd2041;   // 2 段：1 段目は Q−1890 の縁で、その 151 前の値
    wire [31:0] xb = tq - 32'd1096;   // 1 段：Q−945 の縁で
    assign dts = val(dt_l, dt_p, dt_at, xa, b_dtack);
    assign dnf = val(dn_l, dn_p, dn_at, xb, b_done);
    wire rdy_in = val(dq_l, dq_p, dq_at, xa, b_dreq);
    // ACRTC は立上りの tDAKS（605）前の DACK を取る
    assign dack = val(dk_l, dk_p, dk_at, tk - {20'd0, nco}, 1'b0);

    // ---------------------------------------------------------------- ABR（16 MHz の縁）
    reg fs = 1'b0, fsd = 1'b0, fo = 1'b0, cq = 1'b0;
    wire dkf = !dackn;
    wire cq_new = (even && cq_set) ? 1'b1 : (even && cq && asn) ? 1'b0 : cq;
    wire fs_n = (dkf && (fs || !(cq || cq_new))) || (fs && fo);
    wire fo_n = dkf && fs && fsd;
    assign cq_block = fs || fsd;
    // ACRTC の立上りの時点の FO（同じ時刻の 16 MHz の縁を先に進める）
    wire fo_e = (!la && en16) ? fo_n : fo;
    reg rl = 1'b1;                    // ラッチを通す
    reg [15:0] lq = 0;
    assign fd_q = rl ? ac_dout : lq;

    // ---------------------------------------------------------------- ACRTC のピン（tick の後）
    reg [31:0] e_r = 0, fall_at = 0;
    reg fo_r = 1'b0, acdt = 1'b0, fall_r = 1'b0;
    reg [6:0] td = 0;                 // tick の後の周期
    always @(posedge clk) begin
        td <= {td[5:0], tick};
        // 長く変わらない線（この周期に変われば、下の代入が後なので勝つ）
        if (dq_old) dq_p <= dq_l;
        if (dt_old) dt_p <= dt_l;
        if (dn_old) dn_p <= dn_l;
        if (dk_old) dk_p <= dk_l;
        if (tick) begin
            e_r <= te;
            fo_r <= fo_e;
            // 立上りの後、同じ周期の終わりの縁で FO を戻す（DTACK の線は、上げてから下げる）
            fall_r <= en16 && la && fo && !fo_n;
            fall_at <= tq + 32'd333;
        end
        // DTACK・DONE は tick の次の周期に出ている（acrtc.v の dcyc・dlast）
        if (td[0]) begin
            acdt <= ac_dtack;
            if (ac_done != dn_l) begin dn_p <= dn_l; dn_l <= ac_done; dn_at <= e_r + 32'd756; end
        end
        // DREQ は描画の段階の後（tick の 6 周期後）
        if (td[5] && ac_dreq != dq_l) begin dq_p <= dq_l; dq_l <= ac_dreq; dq_at <= e_r + 32'd756; end

        // ABR の縁。DTACK の線は、FO の間に ACRTC が DTACK を出したら上がり（tick の次の周期）、FO を戻すと
        // 下がる（同じ周期なら下がる方が後）
        if (td[0] && ac_dtack && !acdt && fo_r && !dt_l) begin
            if (fall_r) begin
                dt_p <= 1'b1; dt_l <= 1'b0; dt_at <= fall_at;
            end else begin
                dt_p <= dt_l; dt_l <= 1'b1; dt_at <= e_r + 32'd1164;
            end
        end
        if (en16) begin
            fsd <= fs;
            fs <= fs_n;
            fo <= fo_n;
            cq <= cq_new;
            if (fo_n != fo) begin
                dk_p <= dk_l; dk_l <= fo_n; dk_at <= tq + 32'd227;
                if (!fo_n && (dt_l || (td[0] && ac_dtack && !acdt && fo_r))) begin
                    dt_p <= 1'b1; dt_l <= 1'b0; dt_at <= tq + 32'd333;
                end
            end
            if (q2e) rdy1 <= rdy_in;
            // RL・RHN（video.pal の ABR）：ラッチは FO の間の読出しで DTS を見た縁で閉じ、RHN の間は閉じたまま。
            // RHN は FO を出す縁から、偶数で F0 が H、FS も FSD も戻った縁まで
            rl <= !((fo && !opw && dts) || (!rl && !rhn));
            if (rl) lq <= ac_dout;
            rhn <= !((dkf && fs && fsd && !opw) || (!rhn && clk8) || (!rhn && !f0) || (!rhn && fs) || (!rhn && fsd));
        end

        // DMA の向きと書込みの語：P1A が DACKN を出している間の FD（エミュレータはアクセスの頭で取り、次まで保つ）
        if (!dackn) begin
            bus_write <= opw;
            bus_data <= fd_w;
        end
    end

`ifndef SYNTHESIS
    // 一致の時刻が、前もって求めた時刻と同じか。一致したら知らせる（擬似乱数の道を通ったか）
    wire [31:0] n1 = n1x[31:0] - 32'd4096, n2 = n2x[31:0] - 32'd4096;
    always @(posedge clk)
        if (en16 && tvalid) begin
            if (xa == dt_at && dt_l != dt_p)
                $display("acrtc_bridge: DTACK の 1 段目の一致（縁 %0d、%s）", tq - 32'd1890, b_dtack ? "前" : "新");
            if (xa == dq_at && dq_l != dq_p && q2e)
                $display("acrtc_bridge: DREQ の 1 段目の一致（縁 %0d、%s）", tq - 32'd1890, b_dreq ? "前" : "新");
            if (xb == dn_at && dn_l != dn_p)
                $display("acrtc_bridge: DONE の 1 段目の一致（縁 %0d、%s）", tq - 32'd945, b_done ? "前" : "新");
            if (xa == dt_at && dt_l != dt_p && {tq - 32'd1890} != n2)
                $display("acrtc_bridge: DTACK の一致の時刻 %0d が %0d でない", tq - 32'd1890, n2);
            if (xa == dq_at && dq_l != dq_p && {tq - 32'd1890} != n1)
                $display("acrtc_bridge: DREQ の一致の時刻 %0d が %0d でない", tq - 32'd1890, n1);
            if (xb == dn_at && dn_l != dn_p && {tq - 32'd945} != n1)
                $display("acrtc_bridge: DONE の一致の時刻 %0d が %0d でない", tq - 32'd945, n1);
        end
`endif
endmodule

`default_nettype wire
