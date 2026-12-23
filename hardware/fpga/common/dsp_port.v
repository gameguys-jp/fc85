// SPDX-License-Identifier: CERN-OHL-P-2.0
// DSP 子基板（エミュレータ board/src/dsp.rs と、console.rs の dsp_bridge・プログラムの窓に合わせる）：TMS32010
// （tms32010.v）、port 3・4 の FIFO（fifo64.v）、プログラム RAM（4K×16）、CTRL・STATUS・メールボックス・応答。
//
// 時刻（エミュレータの時刻の単位で、48 MHz の 1 周期が 315。時刻 0 は fc85_host の t0 の周期の終わり）：
// - CLKOUT（200 ns ＝ 9.6 周期。電源投入の位相 0）の時刻 t の出来事は、t を含む周期（t がちょうど周期の境なら、
//   その次の周期）の終わりの縁でまとめて決める。t より後の縁で見る側には見え、t の縁で見る側（同じ時刻の
//   68000 の窓の読み書き）には見えない（エミュレータは時刻 t より前の CLKOUT まで進めてから窓を読み書きし、
//   ちょうど t の CLKOUT はその後）。その縁は、時刻 0 の縁から数えて 48（＝1 µs、CLKOUT 5 つ）で割った余りが
//   1、10、20、29、39 の縁。
// - 拍のラッチ（dsp.rs の clkout）：最後の拍 b が b＋100 ns ≦ t なら取る（拍ごとに 1 回）。拍は CPU の立上りの縁
//   なので、b の縁から CLKOUT の縁までの周期の数で比べる（余り 29 の縁は 5 以上、ほかは 6 以上）。
//   エミュレータはスロット（250 ns）の終わりまで音声クロックを進めてから DSP を進めるので、同じスロットの中で
//   t より後に次の拍があると前の拍を取らない。拍の間が 550 ns より短い（N≦4）ときだけ違う [V]。
// - 68000 の窓の読み書き（DBC・DBQ。DR-171）：S4 の立上りから、S0 が q0 なら 2 つ、q2 なら 1 つ後の CPU の
//   立上り（エミュレータの sync(at/2×2＋4)）で読み書きし、同じ縁で DTACK を出す（BWQ と同じ待ち）。語でない
//   アクセス、bridge の $08 より上、PRGBUS＝0 のプログラムの窓は答えない（バスエラー）。
// - CTRL の RESET・BIOSEL・IRQ_EN は RESET 命令（prstn）で既定（1、0、0）に戻す（console.rs の peripheral_reset）。
`default_nettype none

module dsp_port (
    input  wire        clk,         // 48 MHz
    input  wire        t0,          // この周期の終わりが時刻 0
    input  wire        prstn,
    input  wire        cpu_rise,
    input  wire        q0,          // この CPU の立上りは q0
    input  wire [23:1] a,
    input  wire        asn,
    input  wire        udsn,
    input  wire        ldsn,
    input  wire        rw,
    input  wire [15:0] din,
    input  wire        sel_br,      // DSP bridge の窓（$220000〜）
    input  wire        sel_pg,      // プログラムの窓（$280000〜$281FFF）
    input  wire        beat,        // 音声クロックの拍（この周期の終わりの縁。audio_clk.v）
    input  wire        in_or1,      // ベンド：入力の FIFO の OR を 1・0 に固定（fifo dsp_in empty=0・1。bend_regs.v）
    input  wire        in_or0,
    output wire [15:0] rdata,
    output wire        dtackn,
    output wire        irq2n,
    // Data Fabric の port 3（DSP の入力）・port 4（DSP の出力）
    input  wire        p3_mr,
    input  wire        p3_si,
    input  wire [15:0] p3_d,
    output wire        p3_ir,
    input  wire        p4_mr,
    input  wire        p4_so,
    output wire [15:0] p4_q,
    output wire        p4_or
);
    // ---------------------------------------------------------------- CLKOUT の時刻
    reg started = 1'b0;
    reg [5:0] dm = 6'd0;
    always @(posedge clk) begin
        if (t0) begin
            started <= 1'b1;
            dm <= 6'd1;
        end else if (started) dm <= (dm == 6'd47) ? 6'd0 : dm + 6'd1;
    end
    wire dce = started && (dm == 6'd1 || dm == 6'd10 || dm == 6'd20 || dm == 6'd29 || dm == 6'd39);

    // 最後の拍からの周期の数（拍の縁の後で 0）と、まだ取っていないか
    reg [3:0] bs = 4'd0;
    reg bnew = 1'b0;
    always @(posedge clk) begin
        if (beat) bs <= 4'd0;
        else if (bs != 4'd15) bs <= bs + 4'd1;
    end
    wire latch_now = bnew && bs >= ((dm == 6'd29) ? 4'd4 : 4'd5);

    // ---------------------------------------------------------------- 基板の状態
    reg ctrl_reset = 1'b1, irq_en = 1'b0;
    reg [1:0] ctrl_bio = 2'd0;
    reg rs1 = 1'b1, rs_low = 1'b0, prgbus = 1'b0;
    reg [2:0] rc = 3'd0;
    reg tick = 1'b0, command = 1'b0, responded = 1'b0, underrun = 1'b0, overrun = 1'b0;
    reg [15:0] mailbox = 16'd0, response = 16'd0;

    // FIFO
    wire in_or, out_space, in_space, out_ready;
    wire in_ready = !in_or0 && (in_or1 || in_or);
    wire [15:0] in_q;
    wire in_so, out_si;
    wire [15:0] out_d;
    fifo64 f3 (.clk(clk), .mr(p3_mr), .si(p3_si), .d(p3_d), .so(in_so), .q(in_q), .ir(in_space), .or_(in_or));
    fifo64 f4 (.clk(clk), .mr(p4_mr), .si(out_si), .d(out_d), .so(p4_so), .q(p4_q), .ir(out_space), .or_(out_ready));
    assign p3_ir = in_space;
    assign p4_or = out_ready;

    // CLKOUT ごとの RS・PRGBUS・数（dsp.rs の pins。どれも前の値から決める）と、拍のラッチ、BIO の FF
    wire prgbus_n = rs1 && rs_low && rc >= 3'd6;
    wire [2:0] rc_n = rs_low ? ((rc == 3'd7) ? 3'd7 : rc + 3'd1) : (rs1 ? 3'd0 : rc);
    wire low_n = rs1 || (rs_low && (prgbus || rc < 3'd4));
    wire tick_n = !low_n && (tick || latch_now);
    wire bio_low = (ctrl_bio == 2'd0) ? in_ready : (ctrl_bio == 2'd1) ? out_space :
                   (ctrl_bio == 2'd2) ? command : tick_n;

    // ---------------------------------------------------------------- TMS32010
    wire [11:0] pa, pwa;
    wire pre, pwe, den, wen;
    wire [15:0] pwd, dout, opcode;
    wire [2:0] port, kind;
    reg [15:0] pq_a = 16'd0;
    wire [15:0] status = {9'd0, tick_n, overrun, underrun, responded, command, out_space, in_ready};
    wire [15:0] dsp_din = (port == 3'd0) ? in_q : (port == 3'd2) ? status : (port == 3'd3) ? mailbox : opcode;
    tms32010 cpu (
        .clk(clk), .ce(dce), .rs_n(!low_n), .int_n(!command), .bio_n(!bio_low),
        .pa(pa), .pre(pre), .pd(pq_a), .pwe(pwe), .pwa(pwa), .pwd(pwd),
        .port(port), .den(den), .din(dsp_din), .wen(wen), .dout(dout), .opcode(opcode), .kind(kind)
    );
    // OUT と、0〜7 番地への TBLW（OUT と同じになる。DR-029 (2)）
    wire o_en = wen || (pwe && pwa < 12'd8);
    wire [2:0] o_port = wen ? port : pwa[2:0];
    wire [15:0] o_data = wen ? dout : pwd;
    assign in_so = den && port == 3'd0;
    assign out_si = o_en && o_port == 3'd1;
    assign out_d = o_data;

    // ---------------------------------------------------------------- プログラム RAM（1 ポート）
    // 68000 が読み書きできるのは PRGBUS＝1 の間だけで、その間 DSP は RS が Low（リセット）なので、番地を PRGBUS で
    // 切り替える（DSP の読出しはその間は使われない）
    reg [15:0] prog [0:4095];
`ifndef SYNTHESIS
    // 電源投入時は 0（dsp.rs と同じ [V]。ブロック RAM は初期値を書かなければ 0）
    integer k;
    initial for (k = 0; k < 4096; k = k + 1) prog[k] = 16'd0;
`endif
    wire dsp_we = pwe && pwa >= 12'd8;
    wire cpu_we;
    wire [11:0] adr = prgbus ? a[12:1] : dsp_we ? pwa : pa;
    always @(posedge clk) begin
        // 書く周期は読まない（次の周期に読み直すので、その値は使わない。vram_bram.v と同じ理由）
        if (prgbus ? cpu_we : dsp_we) prog[adr] <= prgbus ? din : pwd;
        else pq_a <= prog[adr];
    end

    // ---------------------------------------------------------------- 68000 の窓
    wire sel = sel_br || sel_pg;
    wire word = !udsn && !ldsn;
    wire br_ok = sel_br && word && a[15:5] == 11'd0 && a[4:3] == 2'b00;
    wire pg_ok = sel_pg && word && prgbus;
    reg go = 1'b0, dtk = 1'b0;
    reg [1:0] wl = 2'd0;
    reg [15:0] rq = 16'd0;
    wire apply = cpu_rise && !asn && sel && go && wl == 2'd1;
    assign cpu_we = apply && pg_ok && !rw;
    assign rdata = rq;
    assign dtackn = !dtk;
    assign irq2n = !(irq_en && responded);

    always @(posedge clk) begin
        // 68000 の窓
        if (cpu_rise) begin
            if (asn || !sel) begin
                go <= 1'b0; dtk <= 1'b0;
            end else if (!go) begin
                go <= 1'b1;
                wl <= q0 ? 2'd2 : 2'd1;          // S4
            end else if (wl != 2'd0) wl <= wl - 2'd1;
        end
        if (apply) begin
            dtk <= br_ok || pg_ok;
            if (pg_ok) rq <= pq_a;
            if (br_ok) case ({a[2:1], rw})
                3'b000: begin
                    ctrl_reset <= din[0]; ctrl_bio <= din[2:1]; irq_en <= din[3];
                end
                3'b001: rq <= {12'd0, irq_en, ctrl_bio, ctrl_reset};
                3'b010: begin
                    if (din[5]) underrun <= 1'b0;
                    if (din[6]) overrun <= 1'b0;
                end
                3'b011: rq <= {9'd0, overrun, underrun, responded, command, out_space, in_ready, prgbus};
                3'b100: begin
                    mailbox <= din; command <= 1'b1;
                end
                3'b101: rq <= 16'd0;
                3'b110: ;
                3'b111: begin
                    rq <= response; responded <= 1'b0;
                end
            endcase
        end

        // CLKOUT
        if (beat) bnew <= 1'b1;
        else if (dce && latch_now) bnew <= 1'b0;
        if (dce) begin
            rs1 <= ctrl_reset; prgbus <= prgbus_n; rc <= rc_n; rs_low <= low_n;
            tick <= tick_n;
            if (den) case (port)
                3'd0: if (!in_ready) underrun <= 1'b1;
                3'd2: tick <= 1'b0;
                3'd3: command <= 1'b0;
                default: ;
            endcase
            if (o_en && o_port == 3'd1 && !out_space) overrun <= 1'b1;
            if (o_en && o_port == 3'd2) begin
                response <= o_data; responded <= 1'b1;
            end
        end

        if (!prstn) begin
            ctrl_reset <= 1'b1; ctrl_bio <= 2'd0; irq_en <= 1'b0;
        end
    end
endmodule

`default_nettype wire
