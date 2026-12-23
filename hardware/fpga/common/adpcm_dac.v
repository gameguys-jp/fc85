// SPDX-License-Identifier: CERN-OHL-P-2.0
// B 基板の ADPCM（MSM5205 と port 5 の FIFO）と本体 DAC（port 2 の FIFO。DOC 子基板がないとき）、その窓（$230000）。
// エミュレータ board/src/adpcm.rs・audio.rs の MainDac・ports.rs の run_slot と、console.rs の adpcm_bridge に
// 合わせる（DR-017、DR-019、DR-053、DR-169、DR-170、bports.md §03・§05）。
//
// 時刻（48 MHz の縁の番号 n。n＝0 は t0 の縁＝時刻 0）：
// - スロットの頭は n≡0 (mod 12)。Fabric のアクセス（FIFO の Shift In）はスロットの終わり＝次の頭の縁。
// - 68000 の窓：S4 から、S0 が q0 なら 2 つ、q2 なら 1 つ後の CPU の立上り（エミュレータの sync(at/2×2＋4)。
//   スロット K＋2 の頭の縁 E）で書き、DTACK を出す。読む値は、E の Fabric のアクセスの後の値（E＋1 の縁で取る）。
// - スロットの頭の取込み（本体 DAC と ADPCM の APS の q0 の縁）は E＋2 の縁：E の Fabric のアクセスと窓の読み
//   書きの後で、エミュレータの run_slot の順と同じ。
// - 384 kHz の発振の立上りは n≡0 (mod 125)（時刻 0 が立上り。周期はベンドで変えられ、立上りは、その時刻を含む周期の
//   終わりの縁で効く。次の立上りまでの時刻 ta は 1/15.12 GHz の単位）。その縁で MSM5205 を進める。エミュレータは
//   スロットの終わりより前の立上りまで進めてからトリガを見る。Fabric（fabric_fpga.v）はトリガをスロットの最後の
//   周期の終わり（縁 E−1）で取るので、トリガ 5（vck_trig）にはその周期の縁の後の V̄C̄K̄ を渡す。
// - 本体 DAC：スロット h の頭で、q2(h−1) と q0(h) の拍の数が奇数なら FIFO から 1 語を取り込む（σ の窓。
//   audio.rs）。
// - ADPCM：V̄C̄K̄ の立上りがスロットの縁 m（n mod 12）にあれば、m≦9 なら次のスロットの頭、m≧10 なら 2 つ後の
//   スロットの頭で次のニブルを置く（rise_head。τ3＝q3＋15 ns）。STATUS の V̄C̄K̄ は、スロット K＋1 の m＝10 の
//   縁の前の値（VS2）。
// - MSM5205 の D3〜D0 と RESET の線のベンド（adp_map。bend_regs.v）：この回路の中の値はそのままで、MSM5205 だけが
//   線を通った値を受ける。浮かせた線の値は、ニブルを置くか CTRL を書くたびに決める（adpcm.rs の drive_pins）。
// - FIFO の外の語数のカウンタ（74S169）：Shift In で 1 上げ、Shift Out で 1 下げ、MR で 0。下位 7 bit。
`default_nettype none

module adpcm_dac (
    input  wire        clk,         // 48 MHz
    input  wire        t0,          // この周期の終わりが時刻 0
    input  wire        run,
    input  wire        prstn,       // RESET 命令（CTRL と DIRECT を戻す）
    input  wire        cpu_rise,
    input  wire        q0,
    input  wire [23:1] a,
    input  wire        asn,
    input  wire        udsn,
    input  wire        ldsn,
    input  wire        rw,
    input  wire [15:0] din,
    input  wire        sel,         // ADPCM の窓（$230000〜）
    input  wire        doc,         // DOC 子基板がある（本体 DAC の番地に答えない）
    output reg  [15:0] rdata = 16'd0,
    output wire        dtackn,
    output wire        irq,         // 半分空きの割込み（レベル 3。Fabric と同じ線）
    // Data Fabric（port 2・5）
    input  wire        si2,         // この周期の縁で port 2 の FIFO に入れる
    input  wire        si5,
    input  wire [15:0] fd,
    input  wire        mr2,         // PORT_RESET（この周期の縁で FIFO を空にする）
    input  wire        mr5,
    output wire        ir2,
    output wire        ir5,
    // 音声クロックの拍（beat はその縁で終わる周期に High。audio_clk.v）
    input  wire        beat,
    // ベンドの設定（bend_regs.v）
    input  wire [19:0] adp_per,     // 発振の周期（1/15.12 GHz。384 kHz で 39,375）
    input  wire [19:0] adp_map,
    input  wire [4:0]  lf,
    // トリガ 5 と出力
    output wire        vck,
    output wire        vck_trig,    // トリガ 5：この周期の縁の後の V̄C̄K̄
    output wire signed [11:0] adpcm_signal,
    output reg  [15:0] dac_latch = 16'd0,
    output wire        dac_beat     // 観察：この周期の縁が本体 DAC の拍の取込み（DIRECT と空の FIFO のときも）
);
    // ---------------------------------------------------------------- 時刻
    reg [3:0] n12 = 4'd0;           // この周期の終わりの縁の番号 mod 12
    reg [20:0] ta = 21'd0;
    wire tick = t0 || (run && ta <= 21'd315);
    always @(posedge clk) begin
        if (t0) begin
            n12 <= 4'd1; ta <= {1'b0, adp_per};
        end else if (run) begin
            n12 <= (n12 == 4'd11) ? 4'd0 : n12 + 4'd1;
            ta <= ta - 21'd315 + (tick ? {1'b0, adp_per} : 21'd0);
        end
    end
    wire live = run || t0;
    wire e_head = live && n12 == 4'd0;
    wire e_act = live && n12 == 4'd2;
    wire e_q2 = live && n12 == 4'd6;
    wire e_vs2 = live && n12 == 4'd10;
    wire e_384 = tick;

    // ---------------------------------------------------------------- FIFO
    wire so2, so5;
    wire [15:0] q2;
    wire [7:0] q5;
    wire or2, or5;
    fifo64 #(.W(16)) f2 (.clk(clk), .mr(mr2), .si(si2), .d(fd), .so(so2), .q(q2), .ir(ir2), .or_(or2));
    fifo64 #(.W(8)) f5 (.clk(clk), .mr(mr5), .si(si5), .d(fd[7:0]), .so(so5), .q(q5), .ir(ir5), .or_(or5));
    reg [6:0] cnt2 = 7'd0, cnt5 = 7'd0;
    always @(posedge clk) begin
        cnt2 <= mr2 ? 7'd0 : cnt2 + {6'd0, si2} - {6'd0, so2};
        cnt5 <= mr5 ? 7'd0 : cnt5 + {6'd0, si5} - {6'd0, so5};
    end

    // ---------------------------------------------------------------- 68000 の窓
    reg c_reset = 1'b1, c_s1 = 1'b1, c_s2 = 1'b0, c_low = 1'b0, c_norep = 1'b0, c_half = 1'b0;
    reg underrun = 1'b0, d_direct = 1'b0, d_underrun = 1'b0;
    reg vs2 = 1'b1;
    wire word = !udsn && !ldsn;
    wire [3:0] wo = a[4:1];
    wire ok = sel && word && a[15:5] == 11'd0 &&
              (wo == 4'h0 || wo == 4'h1 || (!doc && (wo == 4'h8 || wo == 4'h9 || wo == 4'hA)));
    reg go = 1'b0, dtk = 1'b0, rd_pend = 1'b0;
    reg [1:0] wl = 2'd0;
    reg [3:0] ro = 4'd0;
    wire apply = cpu_rise && !asn && sel && go && wl == 2'd1;
    wire w_ctrl = apply && ok && !rw && wo == 4'h0;
    assign dtackn = !dtk;
    assign irq = c_half && cnt5 <= 7'd32;

    // CTRL の書込みと RESET 命令は、同じ縁の 384 kHz の立上りより先に効く
    wire set_ctrl = w_ctrl || !prstn;
    wire n_reset = !prstn ? 1'b1 : w_ctrl ? din[0] : c_reset;
    wire n_s1 = !prstn ? 1'b1 : din[1];
    wire n_s2 = !prstn ? 1'b0 : din[2];

    // ---------------------------------------------------------------- MSM5205
    reg [3:0] nib = 4'd0;
    wire m_rise, m_rst;
    wire [3:0] m_nib;
    reg [4:0] zh = 5'd0;
    pin_map #(.N(5)) mpin (.m(adp_map), .v({n_reset, nib}), .z(zh), .q({m_rst, m_nib}));
    msm5205 msm (
        .clk(clk), .ce(e_384), .set_rate(set_ctrl), .s1(n_s1), .s2(n_s2), .reset(m_rst), .data(m_nib),
        .vck(vck), .vck_next(vck_trig), .rise(m_rise), .fall(), .signal(adpcm_signal), .step()
    );

    // ---------------------------------------------------------------- 取込み
    reg b_q2 = 1'b0, b_q0 = 1'b0;   // q2(h−1) と q0(h) の拍
    reg [1:0] ap = 2'd0;            // ADPCM：あといくつのスロットの頭で置くか
    reg a_go = 1'b0;                // この頭（E＋2）で置く
    reg second = 1'b0;
    reg [3:0] other = 4'd0;
    assign dac_beat = e_act && (b_q2 ^ b_q0);
    wire dac_act = dac_beat && !d_direct;
    assign so2 = dac_act && or2;
    wire adp_act = e_act && a_go && !c_reset;
    assign so5 = adp_act && !second && or5;
    wire [7:0] byte_in = or5 ? q5 : c_norep ? q5 : 8'h08;

    always @(posedge clk) begin
        // 窓
        if (cpu_rise) begin
            if (asn || !sel) begin
                go <= 1'b0; dtk <= 1'b0;
            end else if (!go) begin
                go <= 1'b1;
                wl <= q0 ? 2'd2 : 2'd1;          // S4
            end else if (wl != 2'd0) wl <= wl - 2'd1;
        end
        rd_pend <= 1'b0;
        if (apply) begin
            dtk <= ok;
            if (ok && rw) begin
                rd_pend <= 1'b1;
                ro <= wo;
            end
            if (ok && !rw) case (wo)
                4'h0: begin
                    c_reset <= din[0]; c_s1 <= din[1]; c_s2 <= din[2]; c_low <= din[3]; c_norep <= din[4];
                    c_half <= din[5];
                    if (din[0]) second <= 1'b0;
                end
                4'h1: if (din[8]) underrun <= 1'b0;
                4'h8: d_direct <= din[0];
                4'h9: if (din[8]) d_underrun <= 1'b0;
                4'hA: if (d_direct) dac_latch <= din;
                default: ;
            endcase
        end
        // 読む値：E の Fabric のアクセスと窓の書込みの後
        if (rd_pend) case (ro)
            4'h0: rdata <= {10'd0, c_half, c_norep, c_low, c_s2, c_s1, c_reset};
            4'h1: rdata <= {5'd0, vs2, cnt5 <= 7'd32, underrun, 1'b0, cnt5};
            4'h8: rdata <= {15'd0, d_direct};
            4'h9: rdata <= {7'd0, d_underrun, 1'b0, cnt2};
            default: rdata <= dac_latch;
        endcase

        // 拍
        if (e_q2) b_q2 <= beat;
        if (e_head) b_q0 <= beat;
        // V̄C̄K̄ の立上り（rise_head）と、置くスロットの頭
        if (e_384 && m_rise) ap <= (n12 <= 4'd9 || (n12 == 4'd10 && ta <= 21'd227)) ? 2'd1 : 2'd2;
        if (set_ctrl || (e_act && a_go)) zh <= lf;
        else if (e_head && ap != 2'd0) ap <= ap - 2'd1;
        if (e_head) a_go <= ap == 2'd1;
        else if (e_act) a_go <= 1'b0;
        if (e_vs2) vs2 <= vck;

        // 本体 DAC
        if (dac_act) begin
            if (or2) dac_latch <= q2;
            else d_underrun <= 1'b1;
        end
        // ADPCM（RESET の間は 1 つ目のニブルから）
        if (e_act && a_go && c_reset) second <= 1'b0;
        if (adp_act) begin
            if (second) nib <= other;
            else begin
                if (!or5) underrun <= 1'b1;
                nib <= c_low ? byte_in[3:0] : byte_in[7:4];
                other <= c_low ? byte_in[7:4] : byte_in[3:0];
            end
            second <= !second;
        end
        if (mr5) second <= 1'b0;                 // PORT_RESET の bit 5：byte の 1 つ目から

        if (!prstn) begin
            c_reset <= 1'b1; c_s1 <= 1'b1; c_s2 <= 1'b0; c_low <= 1'b0; c_norep <= 1'b0; c_half <= 1'b0;
            second <= 1'b0;
            d_direct <= 1'b0;
        end
    end
endmodule

`default_nettype wire
