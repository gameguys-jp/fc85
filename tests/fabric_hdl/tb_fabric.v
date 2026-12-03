// Data Fabric の HDL の模型（fabric.v）を、動作の模型（emulator の fabric.rs）の記録と突き合わせる試験台。
//
// 記録は emulator の試験 fabric_lockstep が書く（環境変数 FC85_FABRIC_TRACE。tests/fabric_hdl/run.py）。
// 1 行が 1 スロットで、32 bit の 12 語（16 進、空白で区切る）。
//
//   W0  bit 0 有効、1 DOC 子基板、7–2 トリガのレベル（bit n が発生源 n）、31–16 モジュールの有無（bit n が port n）
//   W1  RDY の入力の線（bit 1 RDY1、2 RDY2、3 IR3、4 OR4、5 IR5、10 OR10、11 XRDY）。run_slot の後の値
//   W2  ポートへの呼出し：1–0 種類（0 なし、1 access、2 continue_access）、5–2 ポート、7–6 答え（0 Wait、1 Done、
//       2 Last）、9–8 答えの縁（reply_edge）、10 reply_edge を問うた、31–16 答えの値
//   W3  CPU のバスサイクル（このスロットで S0）：0 あり、1 S0 が q2、2 書込み、3 ストローブが早く見える、6–4 戻り
//       （使わない）、7 バスエラー、8 答えが読出しの値、31–16 待ちの数
//   W4  15–0 窓のオフセット、31–16 書込みの値
//   W5  読出しの答えの値
//   W6  スロットの記録：0 S、1 候補、4–2 AOP（0 None、1 Host、2 SrcStep、3 DstStep、4 Count、5–7 Reload 0–2）、
//       5 AOP のチャネル、7–6 判断（0 None、1 Start、2 Write、3 CountAfterWrite）、8 判断のチャネル、9 アクセス
//       あり、10 アクセスが終わった、11 アクセスのチャネル、15–12 ポート、16 書込み、17 16 bit
//   W7  15–0 アクセスの番地、31–16 データ
//   W8  7–0 ch0 の STATUS、15–8 ch1 の STATUS、19–16 ch0 の段階（1–0：0 Idle、1 Reload、2 Run。3–2：Reload の段）、
//       23–20 ch1 の段階、24 割込み
//   W9  0 アクセスを始めた（run_slot に渡した）、1 頭の打切り、5–2 そのポート、6 終わりの打切り（時間切れ）、
//       10–7 そのポート、11 PORT_RESET、12 AUDIO_N の書込み、31–16 PORT_RESET の値（bit 2–7、10）
//   W10 AUDIO_N の値
//   W11 スロットの番号
//
// 時刻：16 MHz の縁 e（スロット k の q0〜q3 が 4k〜4k＋3）の立上りを T(e) ＝ 20 ＋ 10e ns に置く（e ＝ −1 が
// TIM のリセットの縁）。試験台は縁の後 1 ns で値を見て、2 ns で入力を変える。CPU のストローブは縁の 4 ns 後、
// 番地とデータは 6 ns 後に変える（変わるのは縁と縁の間で、模型の中に同時の縁の競り合いはない）。
//
// ポートの側（fabric_gate と同じ範囲）：P1A・P2A の答え（q0 の縁の登録、q1〜q3 の縁の答えの預かり、ABQ の
// 打切り）と、読出しの FD は試験台が作る。68000 は fabric.md §07 の縁で動かし、DTACK を認識した立下り F で
// 読出しの値を取る。ストローブの戻りは F＋4 と F＋5 の縁の間（記録の「戻り」は使わない。設定のレジスタは
// S7 のスロットの LCLK の後、次の SCLK の前に変わる。B ファイルは fabric.v の WBFN_GW の遅れで、取込みの
// スロット c の LCLK から新しい値が入る。DR-150）。
//
// 最初の食い違いで、スロットの番号と信号の名前、HDL の値と記録の値を出して止める。最後の行が RESULT PASS か
// RESULT FAIL。

`timescale 1ns / 1ns
`default_nettype none

module tb_fabric;
    // ------------------------------------------------------------------ クロック
    reg c16 = 1'b0;
    initial begin
        #10;
        forever begin
            c16 = 1'b1;
            #5;
            c16 = 1'b0;
            #5;
        end
    end

    function integer T(input integer e);
        T = 20 + 10 * e;
    endfunction

    // ------------------------------------------------------------------ 模型
    reg         resn = 1'b0;
    reg  [11:1] cpu_a = 11'h0;
    reg         cpu_rw = 1'b1;
    reg         cpu_fcsn = 1'b1;
    reg         cpu_udsn = 1'b1;
    reg         cpu_ldsn = 1'b1;
    reg  [15:0] cpu_d = 16'h0;
    wire [15:0] cpu_q;
    wire        dtackn, irq3n;
    pullup pu_irq (irq3n);          // レベル 3 の線の引上げ（開放コレクタ。DR-182）
    wire        irq = ~irq3n;
    reg  [15:0] fd_drv = 16'h0;
    reg         fd_en = 1'b0;
    wire [15:0] fd;
    assign fd = fd_en ? fd_drv : 16'bz;
    wire [15:0] pa, id, rstn;
    reg         doc = 1'b0;
    reg  [15:8] presn = 8'hFF;
    reg         rdy1 = 1'b0, rdy2 = 1'b0, ir3 = 1'b0, or4 = 1'b0, ir5 = 1'b0, or10 = 1'b0, xrdy = 1'b0;
    reg  [5:1]  trig = 5'h0;
    reg         p1rn = 1'b1, p2rn = 1'b1, p1mn = 1'b1;
    wire        abqn, waudn;

    fabric dut (
        .c16(c16), .resn(resn), .cpu_a(cpu_a), .cpu_rw(cpu_rw), .cpu_fcsn(cpu_fcsn), .cpu_udsn(cpu_udsn),
        .cpu_ldsn(cpu_ldsn), .cpu_d(cpu_d), .cpu_q(cpu_q), .dtackn(dtackn), .irq3n(irq3n), .fd(fd), .pa(pa),
        .docpresn(~doc), .presn(presn), .rdy1(rdy1), .rdy2(rdy2), .ir3(ir3), .or4(or4), .ir5(ir5), .or10(or10),
        .xrdy(xrdy), .trig(trig), .p1rn(p1rn), .p2rn(p2rn), .p1mn(p1mn), .abqn(abqn), .id(id), .waudn(waudn),
        .rstn(rstn), .syn1(1'b0), .syn2n(1'b1), .dcsn(1'b1)    // DOC の窓のブリッジは門の模型と同じく使わない
    );

    // ------------------------------------------------------------------ 食い違いの報告
    integer slot = -1;
    reg [31:0] w0, w1, w2, w3, w4, w5, w6, w7, w8, w9, w10, w11;

    task fail(input [8*64-1:0] name, input [31:0] hdl, input [31:0] exp);
        begin
            $display("MISMATCH slot %0d (t=%0t) %0s: HDL %h, fabric.rs %h", slot, $time, name, hdl, exp);
            $display("  trace: %h %h %h %h %h %h %h %h %h %h %h %h",
                     w0, w1, w2, w3, w4, w5, w6, w7, w8, w9, w10, w11);
            $display("RESULT FAIL");
            $finish;
        end
    endtask

    task check(input [8*64-1:0] name, input [31:0] hdl, input [31:0] exp);
        if (hdl !== exp) fail(name, hdl, exp);
    endtask

    task wait_until(input integer t);
        begin
            if ($time > t) fail("tb.time", $time, t);
            if ($time < t) #(t - $time);
        end
    endtask

    // ------------------------------------------------------------------ 68000
    reg         cur_act = 1'b0;     // バスサイクルがある（終わっていても次が来るまで）
    integer     cur_e0, cur_on, cur_F;
    reg         cur_write, cur_berr, cur_dtk, cur_isdata, cur_pending = 1'b0;
    reg  [15:0] cur_off, cur_wdata, cur_value;
    integer     cur_waits;
    integer     cur_end = -1;       // このサイクルのストローブを、この縁の後で戻す（F＋4。バスエラーは S7）
    integer     old_end = -1;       // 前のサイクルのストローブを、この縁の後で戻す
    reg         bus_free = 1'b1;    // 番地を変えてよい（戻していないストローブがない）
    reg         dtk_prev = 1'b1;
    // ストローブの終わりで起きたこと（次のスロットの記録と比べる）
    reg         ev_reset = 1'b0, ev_audio = 1'b0;
    reg  [15:0] ev_mask = 16'h0;
    reg  [11:0] ev_audio_v = 12'h0;
    integer     n_host = 0, n_berr = 0, n_reset = 0, n_audio = 0;

    always @(posedge waudn)
        if ($time > 0) begin
            ev_audio = 1'b1;
            ev_audio_v = id[11:0];
        end

    task drive_cur;
        begin
            cpu_a = cur_off[11:1];
            cpu_rw = ~cur_write;
            if (cur_write) cpu_d = cur_wdata;
            cur_pending = 1'b0;
            bus_free = 1'b0;
        end
    endtask

    // 立上りの 1 ns 前：q1・q3 の縁（68000 の立下り）で DTACK を見る
    task cpu_pre(input integer e);
        if (e % 2 == 1 && cur_act && !cur_berr && cur_F < 0 && cur_dtk && e >= cur_e0 + 5 && dtackn === 1'b0)
        begin
            cur_F = e;
            check("host.waits", (e - cur_e0 - 5) / 2, cur_waits);
            if (!cur_write) check("host.read_value", cpu_q, cur_value);
            cur_end = e + 4;
            n_host = n_host + 1;
        end
    endtask

    // 立上りの 1 ns 後：このサイクルの DTACK の立下り
    task cpu_post(input integer e);
        begin
            if (cur_act && cur_F < 0 && dtk_prev === 1'b1 && dtackn === 1'b0) begin
                if (cur_berr) fail("host.dtack_on_bus_error", 0, 1);
                cur_dtk = 1'b1;
            end
            dtk_prev = dtackn;
            if (cur_act && !cur_berr && cur_F < 0 && e > cur_e0 + 80) fail("host.no_dtack", 0, 0);
        end
    endtask

    // 立上りの 4 ns 後：ストローブ
    task cpu_neg(input integer e);
        begin
            if (e == old_end || e == cur_end) begin
                if (dut.WPRSTN === 1'b0) begin
                    ev_reset = 1'b1;
                    ev_mask = ~rstn & 16'h04FC;
                end
                cpu_fcsn = 1'b1;
                cpu_udsn = 1'b1;
                cpu_ldsn = 1'b1;
                if (e == old_end) old_end = -1;
                if (e == cur_end) cur_end = -1;
                bus_free = 1'b1;
            end
            if (cur_act && e == cur_on) begin
                cpu_fcsn = 1'b0;
                cpu_udsn = 1'b0;
                cpu_ldsn = 1'b0;
            end
        end
    endtask

    // 立上りの 6 ns 後：次のサイクルの番地とデータ
    task cpu_addr(input integer e);
        if (bus_free && cur_pending) drive_cur;
    endtask

    task host_begin(input integer k);
        begin
            if (cur_act && !cur_berr && cur_F < 0) fail("host.overlap", 0, 0);
            if (old_end >= 0) fail("host.strobes_pending", old_end, cur_end);
            old_end = cur_end;
            cur_end = -1;
            cur_act = 1'b1;
            cur_e0 = 4 * k + 2 * w3[1];
            cur_write = w3[2];
            cur_berr = w3[7];
            cur_isdata = w3[8];
            cur_waits = w3[31:16];
            cur_off = w4[15:0];
            cur_wdata = w4[31:16];
            cur_value = w5[15:0];
            cur_on = cur_e0 + (cur_write ? 4 : 2) + (w3[3] ? 0 : 1);
            cur_F = -1;
            cur_dtk = 1'b0;
            if (!cur_berr) check("host.reply_is_data", cur_isdata, !cur_write);
            if (cur_berr) n_berr = n_berr + 1;
            if (cur_off[0]) begin
                // 奇数の番地の語のアクセスは 68000 のアドレスエラー（バスサイクルにならない）
                check("host.odd_bus_error", 1, cur_berr);
                cur_act = 1'b0;
            end else begin
                // バスエラーのサイクルも、ストローブを S7 まで出して DTACK が来ないことを見る
                if (cur_berr) cur_end = cur_e0 + 7;
                cur_pending = 1'b1;
                if (bus_free) drive_cur;
            end
        end
    endtask

    // ------------------------------------------------------------------ ポートの側と、スロットの記録
    reg         pnd_v = 1'b0, pnd_last = 1'b0;
    reg  [15:0] pnd_val = 16'h0;
    reg  [15:0] two_data = 16'h0;
    reg         new_op, la, held, got, last, need_edge, p1r, p2r, p1m, acc_done;
    reg  [15:0] val, v;
    reg  [1:0]  exp_call;
    reg         acc_ch = 1'b0, acc_dir = 1'b0, acc_word = 1'b0;
    reg  [3:0]  acc_port = 4'h0;
    reg  [15:0] acc_addr = 16'h0, acc_data = 16'h0;
    reg         cand, stop_abort;
    reg  [2:0]  aop;
    reg  [1:0]  dec;
    reg         dec_ch;
    integer     n_acc = 0, n_long = 0;

    function [3:0] phase_of(input p2n, input p1n, input p0n);
        case ({~p2n, ~p1n, ~p0n})
            3'b011, 3'b111: phase_of = 4'h2;
            3'b100: phase_of = 4'h1;
            3'b101: phase_of = 4'h5;
            3'b110: phase_of = 4'h9;
            default: phase_of = 4'h0;
        endcase
    endfunction

    // スロットの頭（q0 の縁の前）
    task slot_head(input integer k);
        begin
            // 前のスロットの終わりのストローブの戻りで起きたこと
            check("port_reset", ev_reset, w9[11]);
            if (ev_reset) check("port_reset.mask", ev_mask, w9[31:16]);
            check("audio_n", ev_audio, w9[12]);
            if (ev_audio) check("audio_n.value", ev_audio_v, w10[11:0]);
            n_reset = n_reset + ev_reset;
            n_audio = n_audio + ev_audio;
            ev_reset = 1'b0;
            ev_audio = 1'b0;
            doc = w0[1];
            presn = ~w0[31:24];
            if (w3[0]) host_begin(k);
            // OPA の打切り（STOP の項。TOR の項は前のスロットの終わり）
            stop_abort = dut.op_v & dut.op_lg & ~dut.ODN & (dut.op_ch ? dut.STPQ1 : dut.STPQ0);
            check("abort_head", stop_abort, w9[1]);
            if (stop_abort) check("abort_head.port", dut.op_port, w9[5:2]);
            // ABQ（ABT ∧ WPH）：P1A・P2A が預かった答えを捨てる
            if (abqn === 1'b0) pnd_v = 1'b0;
            new_op = ~dut.OPLDN & dut.OPVD;
            cand = ~dut.DBCHN;
        end
    endtask

    // q0 の縁の後：アクセスの始まりと、ポートの答え（P1A・P2A が q0 の縁で登録するもの）
    task slot_q0;
        begin
            aop = {~dut.AOP2N, ~dut.AOP1N, ~dut.AOP0N};
            if (~dut.ACCRN) begin
                dec = 2'd1;
                dec_ch = ~dut.ACHN;
            end else if (~dut.ACCWN) begin
                dec = 2'd2;
                dec_ch = ~dut.ACHN;
            end else if (aop == 3'd4 && ~dut.INFN && ~dut.Q1N) begin
                dec = 2'd3;
                dec_ch = ~dut.ACHN;
            end else begin
                dec = 2'd0;
                dec_ch = 1'b0;
            end
            check("run_slot.starting", new_op, w9[0]);
            p1r = 1'b0;
            p2r = 1'b0;
            p1m = 1'b0;
            v = 16'h0;
            if (dut.op_v) begin
                n_acc = n_acc + 1;
                if (new_op) begin
                    acc_ch = dut.op_ch;
                    acc_port = dut.op_port;
                    acc_dir = dut.op_w;
                    acc_addr = pa;
                    acc_word = dut.op_w16;
                    acc_data = dut.op_w ? fd : 16'h0;
                end
                la = ~dut.LAN;
                n_long = n_long + la;
                got = 1'b0;
                last = 1'b0;
                val = 16'h0;
                if (pnd_v) begin
                    held = 1'b1;
                    exp_call = 2'd0;
                    got = 1'b1;
                    val = pnd_val;
                    last = pnd_last;
                    pnd_v = 1'b0;
                end else begin
                    held = 1'b0;
                    exp_call = new_op ? 2'd1 : la ? 2'd2 : 2'd0;
                end
                check("port.call", exp_call, w2[1:0]);
                if (exp_call != 2'd0) begin
                    check("port.call.port", dut.op_port, w2[5:2]);
                    got = w2[7:6] != 2'd0;
                    last = w2[7:6] == 2'd2;
                    val = w2[31:16];
                end
                need_edge = got & la & ~held;
                check("port.reply_edge", need_edge, w2[10]);
                if (need_edge && w2[9:8] != 2'd0) begin
                    pnd_v = 1'b1;
                    pnd_val = val;
                    pnd_last = last;
                    got = 1'b0;
                end
                if (dut.op_two) begin
                    if (new_op) two_data = got ? val : 16'h0;
                    v = two_data;
                end else if (got) v = val;
                p1r = la & got & (dut.op_port == 4'd1);
                p2r = la & got & (dut.op_port != 4'd1);
                p1m = p1r & last;
                if (~dut.op_w) begin
                    fd_drv = v;
                    fd_en = 1'b1;
                end
            end else
                check("port.call", 2'd0, w2[1:0]);
            p1rn = ~p1r;
            p2rn = ~p2r;
            p1mn = ~p1m;
            // 準備の線（MCLK）とトリガのレベル（LCLK）
            rdy1 = w1[1];
            rdy2 = w1[2];
            ir3 = w1[3];
            or4 = w1[4];
            ir5 = w1[5];
            or10 = w1[10];
            xrdy = w1[11];
            trig = w0[7:3];
        end
    endtask

    // q2 の縁（LCLK）の後：時間切れの打切りとアクセスの終わり
    task slot_q2;
        begin
            check("abort_tail", dut.TOR, w9[6]);
            if (dut.TOR) check("abort_tail.port", dut.op_port, w9[10:7]);
            acc_done = dut.op_v & dut.ODN & ~dut.TOR;
            if (acc_done & ~acc_dir) acc_data = v;
        end
    endtask

    // q3 の縁の後：スロットの記録、STATUS、段階、割込み
    task slot_q3;
        reg [7:0] st0, st1;
        begin
            check("rec.s", dut.u_tim.SX, w6[0]);
            check("rec.candidate", cand, w6[1]);
            check("rec.aop", aop, w6[4:2]);
            if (aop >= 3'd2) check("rec.aop.ch", !dut.ACHN, w6[5]);
            check("rec.decision", dec, w6[7:6]);
            if (dec != 2'd0) check("rec.decision.ch", dec_ch, w6[8]);
            check("rec.access", dut.op_v, w6[9]);
            if (dut.op_v) begin
                check("rec.access_done", acc_done, w6[10]);
                check("rec.access.ch", acc_ch, w6[11]);
                check("rec.access.port", acc_port, w6[15:12]);
                check("rec.access.dir", acc_dir, w6[16]);
                check("rec.access.word", acc_word, w6[17]);
                check("rec.access.addr", acc_addr, w7[15:0]);
                check("rec.access.data", acc_data, w7[31:16]);
            end
            st0 = {2'b00, ~dut.WAITN0, ~dut.MISSN0, ~dut.ERRN0, ~dut.STALN0, ~dut.DONEN0, ~(dut.P2N0 & dut.P1N0)};
            st1 = {2'b00, ~dut.WAITN1, ~dut.MISSN1, ~dut.ERRN1, ~dut.STALN1, ~dut.DONEN1, ~(dut.P2N1 & dut.P1N1)};
            check("status0", st0, w8[7:0]);
            check("status1", st1, w8[15:8]);
            check("phase0", phase_of(dut.P2N0, dut.P1N0, dut.P0N0), w8[19:16]);
            check("phase1", phase_of(dut.P2N1, dut.P1N1, dut.P0N1), w8[23:20]);
            check("irq", irq, w8[24]);
        end
    endtask

    // ------------------------------------------------------------------ 進め方
    integer fh, nr, k, e0;
    reg [8*512-1:0] path;

    task read_line;
        nr = $fscanf(fh, "%h %h %h %h %h %h %h %h %h %h %h %h\n", w0, w1, w2, w3, w4, w5, w6, w7, w8, w9, w10, w11);
    endtask

    initial begin
        if (!$value$plusargs("trace=%s", path)) begin
            $display("+trace=<記録のファイル> がない");
            $display("RESULT FAIL");
            $finish;
        end
        fh = $fopen(path, "r");
        if (fh == 0) begin
            $display("記録のファイルを開けない：%0s", path);
            $display("RESULT FAIL");
            $finish;
        end
        read_line;
        if (nr != 12) begin
            $display("記録が空");
            $display("RESULT FAIL");
            $finish;
        end
        doc = w0[1];
        presn = ~w0[31:24];
        // TIM のリセットの縁（e ＝ −1）
        wait_until(T(-1) + 5);
        resn = 1'b1;
        k = 0;
        while (nr == 12) begin
            slot = k;
            e0 = 4 * k;
            wait_until(T(e0) - 3);
            check("slot_number", k, w11);
            slot_head(k);
            // q0（SCLK）
            wait_until(T(e0) - 1); cpu_pre(e0);
            wait_until(T(e0) + 1); cpu_post(e0); fd_en = 1'b0;
            wait_until(T(e0) + 2); slot_q0;
            wait_until(T(e0) + 4); cpu_neg(e0);
            wait_until(T(e0) + 6); cpu_addr(e0);
            // q1
            wait_until(T(e0 + 1) - 1); cpu_pre(e0 + 1);
            wait_until(T(e0 + 1) + 1); cpu_post(e0 + 1);
            wait_until(T(e0 + 1) + 4); cpu_neg(e0 + 1);
            wait_until(T(e0 + 1) + 6); cpu_addr(e0 + 1);
            // q2（MCLK・LCLK）
            wait_until(T(e0 + 2) - 1); cpu_pre(e0 + 2);
            wait_until(T(e0 + 2) + 1); cpu_post(e0 + 2); slot_q2;
            wait_until(T(e0 + 2) + 4); cpu_neg(e0 + 2);
            wait_until(T(e0 + 2) + 6); cpu_addr(e0 + 2);
            // q3（WPH）
            wait_until(T(e0 + 3) - 1); cpu_pre(e0 + 3);
            wait_until(T(e0 + 3) + 1); cpu_post(e0 + 3); slot_q3;
            wait_until(T(e0 + 3) + 4); cpu_neg(e0 + 3);
            wait_until(T(e0 + 3) + 6); cpu_addr(e0 + 3);
            k = k + 1;
            read_line;
        end
        $display("RESULT PASS slots=%0d accesses=%0d long=%0d host=%0d buserror=%0d reset=%0d audio=%0d",
                 k, n_acc, n_long, n_host, n_berr, n_reset, n_audio);
        $finish;
    end
endmodule

`default_nettype wire
