// A 基板の映像の部の ACRTC のブリッジの試験台（DR-168）。エミュレータの記録（emulator/crates/board/tests/video_trace.rs
// の頭の注の `.brg`・`.acpu`）を読み、ACRTC（HD63484）、B 基板（P1A と Fabric の OP・FD）、68000 の代わりをして
// vbridge を動かし、出てきたものを記録と比べる。
//
//   vvp tb_bridge.vvp +brg=<名前>.brg +acpu=<名前>.acpu [+seed=<数>]
//
// - 時刻：core の時刻 x は OFF＋x×62.5/945 ns。16 MHz の縁 n は core の n×945（q＝n mod 4。q0 がスロットの頭）。
// - 68000：ACRTC の窓のバスサイクルを tb_video.v と同じ時刻で出す（S0 は縁 2at、ストローブの遅れは乱数。AS は S7 の
//   立下りの 10〜50 ns 後に戻し、次の S0 の縁で High に見える）。窓の選択（74LS138 の出力 0）は AS と番地から作る。
// - ACRTC：68000 のアクセス（`K`）は、読出しなら T1 の次の 2CLK の立上りの 10 ns 後に語を出し、DTACK を
//   T1＋2CLK＋1020 単位（tDTKZL・ADC・68000 の取込みの準備。エミュレータの acrtc_dtack）の 1 ps 前に出す。CS↑ の
//   10〜90 ns 後に両方を戻す（tDTKLH・tRDZ）。DMA の DTACK（`A` の DTACK↑）は、その 2CLK の立上り＋1164 単位
//   （tDDTZL と 74S32。エミュレータと同じ）に出し、読出しなら立上りの 5 ns 後に語を出す。DACK↑（FON↑）の
//   25〜90 ns 後に戻す（tDDTLH・tDRDH。DACK がもう戻っていれば記録の DTACK↓ の 10 ns 後）。DREQ・DONE は立上りの
//   756 単位（tDRQD・tDND）後に変える。
// - B 基板：P1A は `S` の q0 の縁の 5〜37 ns 後に DACKN を出し、`Y`・`X` の縁の 10 ns 後に戻す。OP の向き（OPW）は
//   `S` の q0 の 35〜75 ns 後にそのアクセスの値にし、IL が取り込む q0 の縁（d＋4 以後の最初の q0）まで保つ。その後と
//   port 1 のアクセスのない q0 では乱数にし、FD にもほかのポートの語を乱数で出す（q0 の 30〜230 ns）。書込みの語は
//   q0 の 122 ns 後から d＋2 の縁の 10 ns 後まで FD に出す（video.md §04、fabric.md §03）。
// - 比べること：
//   - 縁ごと（3 ns 後）：CQN（`Q` から `E` まで）、FON（`D`）、FWN・RHN・RL（video_logic.py の span と同じ区間）、
//     q2 の RDY1（縁の 1 ns 前、`R`）。P1A の間に DTS が早く立たない。
//   - `Y`（d）：DTS が d の縁の 1 ns 前に High で、d−1 の縁の前は Low、DONE（1 段）が記録と同じ。読出しは IL の q0 の
//     1 ns 前の FD が語と同じ。書込みは DACK↓ の 1 ns 後と DACK↑ の ACD が語と同じ。DACK↓ の R/W が OPW で、35 ns
//     前から変わらず、DACK の間も変わらない。
//   - `K`（T1）：CS が Low で、CS↓＋40 ns 以後の最初の 2CLK の立上りが T1、R/W・RS が記録と同じで CS↓ の 50 ns
//     前から変わらず、CS の間も変わらない。書込みは T1 と CS↑ の 3 ns 後の ACD が語と同じ。`E` で受けないアクセスは
//     T1 に CS が High。
//   - 68000：DTACK の待ち、BRGN、読んだ値、バスエラーのサイクルで DTACK も BRGN も出ない、IODTKN が x にならない。
//   - 出し手の重なり：ACD（ACRTC、74LS245、74LS244）、FD（74LS373 と B 基板）、D（68000 と 74LS245）。
//   - 74LS175 の 1 段目の D（10 ns 遅らせたもの）が C16 の縁の ±0.2 ns で変わると、エミュレータの準安定の乱数と
//     どちらにもなりうるので、その後 6 縁の間は同期化に関わる比べ（RDY1、DTS、DONE、RL）を飛ばして数える。
//
// 最初の食い違いから 10 件まで出し、終わりに RESULT PASS か RESULT FAIL を 1 行出す。

`timescale 1ns / 1ps
`default_nettype none

module tb_bridge;
    localparam real U = 62.5 / 945.0;   // core の時刻の単位（ns）
    localparam real OFF = 1000.0;       // core の時刻 0（ns）
    localparam integer P2 = 2816;       // 2CLK の周期（core）
    localparam integer BIG = 2147483647;

    reg started = 1'b0;
    reg finished = 1'b0;

    function real tt(input real x);
        tt = OFF + x * U;
    endfunction
    // 16 MHz の縁 n
    function real T(input real n);
        T = OFF + 62.5 * n;
    endfunction
    // いくつもの流れから呼ぶ task は automatic にする（tb_video.v と同じ）
    task automatic wait_until(input real t);
        if (t > $realtime) #(t - $realtime);
    endtask

    // ---------------------------------------------------------------- 食い違い
    integer errors = 0;
    localparam E_CQ = 1, E_FO = 2, E_FW = 3, E_RH = 4, E_RL = 5, E_RDY = 6, E_DTS = 7, E_DTS_EARLY = 8,
               E_DONE = 9, E_IL = 10, E_WDATA = 11, E_DACK_RW = 12, E_CS_T1 = 13, E_RWRS = 14, E_ACD_W = 15,
               E_TAKE = 16, E_WAITS = 17, E_NOT_DTACK = 18, E_BERR_DTACK = 19, E_READ = 20, E_OC = 21, E_BRG = 22,
               E_CONT_ACD = 23, E_CONT_FD = 24, E_CONT_D = 25, E_ORDER = 26, E_LINE = 27;
    task automatic fail(input integer code);
        begin
            errors = errors + 1;
            if (errors <= 10) begin
                case (code)
                    E_CQ: $write("ERROR CQ が記録と違う");
                    E_FO: $write("ERROR FO（DACK）が記録と違う");
                    E_FW: $write("ERROR FWN（書込みの緩衝器）の区間が違う");
                    E_RH: $write("ERROR RHN（ラッチの出力）の区間が違う");
                    E_RL: $write("ERROR RL（ラッチの閉じ）の区間が違う");
                    E_RDY: $write("ERROR RDY1 が記録と違う");
                    E_DTS: $write("ERROR P1A が答える縁に DTS が立っていない（か早い）");
                    E_DTS_EARLY: $write("ERROR P1A が答えない縁に DTS が立っている");
                    E_DONE: $write("ERROR DONE が記録と違う");
                    E_IL: $write("ERROR IL が取り込む FD の語が違う");
                    E_WDATA: $write("ERROR DMA の書込みの ACD の語が違う");
                    E_DACK_RW: $write("ERROR DACK の R/W が違うか、変わる");
                    E_CS_T1: $write("ERROR CS と T1 が合わない");
                    E_RWRS: $write("ERROR CS の R/W・RS が違うか、変わる");
                    E_ACD_W: $write("ERROR CPU の書込みの ACD の語が違う");
                    E_TAKE: $write("ERROR 受けないはずのアクセスで T1 に CS が Low");
                    E_WAITS: $write("ERROR DTACK の待ちが違う");
                    E_NOT_DTACK: $write("ERROR DTACK が出ない");
                    E_BERR_DTACK: $write("ERROR バスエラーのサイクルで DTACK か BRGN が出た");
                    E_READ: $write("ERROR 読んだ値が違う");
                    E_OC: $write("ERROR IODTKN か BRGN が x（出し手が重なる）");
                    E_BRG: $write("ERROR DTACK のサイクルで BRGN が出ていない");
                    E_CONT_ACD: $write("ERROR ACD の出し手が重なる");
                    E_CONT_FD: $write("ERROR FD の出し手が重なる");
                    E_CONT_D: $write("ERROR D の出し手が重なる");
                    E_ORDER: $write("ERROR 記録の順序（時刻が戻る、前のサイクルの終わりより前に始まる）");
                    E_LINE: $write("ERROR 記録の行が読めない");
                    default: $write("ERROR %0d", code);
                endcase
                $display("（%0.1f ns）", $realtime);
            end
        end
    endtask

    // ---------------------------------------------------------------- クロック
    // CLK8 は偶数の縁の 8 ns 後に上がり、F0 は偶数の縁 n で n/2 の bit 0（q0 の縁では CLK8 が L、F0 が H）
    reg c16 = 1'b0, clk8 = 1'b0, f0 = 1'b1;
    initial begin : gen_c16
        integer n;
        wait (started === 1'b1);
        for (n = 0; !finished; n = n + 1) begin
            wait_until(T(n));
            c16 = 1'b1;
            wait_until(T(n) + 8.0);
            clk8 = ~n[0];
            if (!n[0]) f0 = (n / 2) & 1;
            wait_until(T(n) + 31.25);
            c16 = 1'b0;
        end
    end

    // ---------------------------------------------------------------- 回路
    integer seed = 1;
    reg [23:1] a = 23'h000000;
    reg asn = 1'b1, udsn = 1'b1, ldsn = 1'b1, rw = 1'b1;
    reg [15:0] dout = 16'h0000;
    reg dout_en = 1'b0;
    wire [15:0] d;
    assign d = dout_en ? dout : 16'hzzzz;
    tri1 iodtkn, brgn;
    wire winn = ~(~asn & (a[23:16] == 8'h20) & (a[15:12] == 4'h0));

    // ACRTC
    reg cpu_dtk = 1'b0, dma_dtk = 1'b0;
    reg [15:0] acd_cpu = 16'h0000, acd_dma = 16'h0000;
    reg acd_cpu_en = 1'b0, acd_dma_en = 1'b0;
    reg dreqn = 1'b1, donen = 1'b1;
    wire [15:0] acd;
    assign acd = acd_cpu_en ? acd_cpu : (acd_dma_en ? acd_dma : 16'hzzzz);
    wire acdtn = ~(cpu_dtk | dma_dtk);
    wire csn, acrw, acrs, dackn;

    // B 基板
    reg dkfn = 1'b1, opw = 1'b0;
    reg [15:0] fd_w = 16'h0000, fd_x = 16'h0000;
    reg fd_w_en = 1'b0, fd_x_en = 1'b0;
    wire [15:0] fd;
    assign fd = fd_w_en ? fd_w : (fd_x_en ? fd_x : 16'hzzzz);
    wire dts, rdy1, dns;

    vbridge dut (
        .c16(c16), .clk8(clk8), .f0(f0), .a(a[11:1]), .winn(winn), .asn(asn), .udsn(udsn), .ldsn(ldsn), .rw(rw),
        .d(d), .iodtkn(iodtkn), .brgn(brgn), .csn(csn), .acrw(acrw), .acrs(acrs), .dackn(dackn), .acd(acd),
        .acdtn(acdtn), .dreqn(dreqn), .donen(donen), .dkfn(dkfn), .opw(opw), .fd(fd), .dts(dts), .rdy1(rdy1),
        .dns(dns));

    // ---------------------------------------------------------------- 見張り
    // 出し手の重なり（0.1 ns 続けば）
    wire acd_e1 = acd_cpu_en | acd_dma_en;
    wire acd_e2 = ~dut.cbn & ~dut.wqn;
    wire acd_e3 = ~dut.fwn;
    wire acd_bad = (acd_e1 & acd_e2) | (acd_e1 & acd_e3) | (acd_e2 & acd_e3);
    wire fd_bad = (fd_w_en | fd_x_en) & ~dut.rhn;
    wire d_bad = dout_en & ~dut.cbn & dut.wqn;
    always @(posedge acd_bad) begin
        #0.1;
        if (acd_bad) fail(E_CONT_ACD);
    end
    always @(posedge fd_bad) begin
        #0.1;
        if (fd_bad) fail(E_CONT_FD);
    end
    always @(posedge d_bad) begin
        #0.1;
        if (d_bad) fail(E_CONT_D);
    end

    // R/W・RS の変わった時刻、CS↓ の時刻、DACK↓ の時刻
    real rw_chg = -1.0e12, rs_chg = -1.0e12, cs_fall = -1.0e12, dk_fall = -1.0e12;
    always @(acrw) rw_chg = $realtime;
    always @(acrs) rs_chg = $realtime;
    always @(negedge csn) cs_fall = $realtime;

    // 同期化の 1 段目の D が縁の近くで変わったら、その後 6 縁は同期化に関わる比べを飛ばす
    real last_in = -1.0e12, last_edge = -1.0e12, amb_until = -1.0e12;
    integer n_amb = 0, n_skip = 0;
    always @(dut.dreqn_d or dut.dtfn_d or dut.donen_d) begin
        last_in = $realtime;
        if ($realtime - last_edge < 0.2) begin
            amb_until = $realtime + 6.0 * 62.5;
            n_amb = n_amb + 1;
        end
    end
    always @(posedge c16) begin
        last_edge = $realtime;
        if ($realtime - last_in < 0.2) begin
            amb_until = $realtime + 6.0 * 62.5;
            n_amb = n_amb + 1;
        end
    end

    // ---------------------------------------------------------------- 記録の状態（driver が書き、縁の確かめが読む）
    integer cq_t = BIG, cq_end = BIG, q_t1 = -1;
    reg fo_exp = 1'b0;
    integer fw_lo = BIG, fw_hi = -1, rh_lo = BIG, rh_hi = -1, rl_lo = BIG, rl_hi = -1, skip_until = -1;
    reg rdy_exp = 1'b0;
    reg p1a_on = 1'b0;
    integer s_edge = -1;
    reg acc_write = 1'b0, acc_abort = 1'b0;
    reg [15:0] acc_data = 16'h0000;
    integer opw_hold = 0;       // この縁（q0）までは OPW を保つ
    integer z_end = BIG;        // 記録の終わり（core）
    reg drv_done = 1'b0;

    // ---------------------------------------------------------------- 縁ごとの確かめ
    reg pre_dts [0:7];
    reg pre_dns [0:7];
    reg pre_rdy [0:7];
    integer n_edges = 0, n_rdy = 0;
    reg chk_done = 1'b0;
    wire cqn_w = dut.cqn;

    function in_span(input integer n, input integer lo, input integer hi);
        in_span = (lo <= n) && (n <= hi);
    endfunction

    task check_edge(input integer n);
        reg amb, cq_e;
        begin
            amb = (T(n) <= amb_until);
            cq_e = (cq_t <= n * 945) && (n * 945 < cq_end);
            n_edges = n_edges + 1;
            if (cqn_w !== !cq_e) begin
                fail(E_CQ);
                if (errors <= 10) $display("  縁 %0d：回路 CQN %b、記録 CQ %0d〜%0d", n, cqn_w, cq_t, cq_end);
            end
            if (dackn !== !fo_exp) begin
                fail(E_FO);
                if (errors <= 10) $display("  縁 %0d：回路 FON %b、記録 FO %b", n, dackn, fo_exp);
            end
            if (n > skip_until) begin
                if (dut.fwn !== !in_span(n, fw_lo, fw_hi)) begin
                    fail(E_FW);
                    if (errors <= 10) $display("  縁 %0d：回路 FWN %b、区間 %0d〜%0d", n, dut.fwn, fw_lo, fw_hi);
                end
                if (dut.rhn !== !in_span(n, rh_lo, rh_hi)) begin
                    fail(E_RH);
                    if (errors <= 10) $display("  縁 %0d：回路 RHN %b、区間 %0d〜%0d", n, dut.rhn, rh_lo, rh_hi);
                end
                if (dut.rl !== !in_span(n, rl_lo, rl_hi)) begin
                    if (amb) n_skip = n_skip + 1;
                    else begin
                        fail(E_RL);
                        if (errors <= 10) $display("  縁 %0d：回路 RL %b、閉じる区間 %0d〜%0d", n, dut.rl, rl_lo, rl_hi);
                    end
                end
            end
            if (n % 4 == 2) begin
                n_rdy = n_rdy + 1;
                if (pre_rdy[n % 8] !== rdy_exp) begin
                    if (amb) n_skip = n_skip + 1;
                    else begin
                        fail(E_RDY);
                        if (errors <= 10) $display("  縁 %0d：回路 %b、記録 %b", n, pre_rdy[n % 8], rdy_exp);
                    end
                end
            end
            if (p1a_on && n > s_edge && pre_dts[n % 8] === 1'b1) begin
                if (amb) n_skip = n_skip + 1;
                else begin
                    fail(E_DTS_EARLY);
                    if (errors <= 10) $display("  縁 %0d（アクセスは縁 %0d から）", n, s_edge);
                end
            end
        end
    endtask

    initial begin : edges
        integer n;
        wait (started === 1'b1);
        for (n = 0; !(drv_done && n * 945 > z_end); n = n + 1) begin
            wait_until(T(n) - 1.0);
            pre_dts[n % 8] = dts;
            pre_dns[n % 8] = dns;
            pre_rdy[n % 8] = rdy1;
            wait_until(T(n) + 3.0);
            if (n * 945 <= z_end) check_edge(n);
        end
        chk_done = 1'b1;
    end

    // ---------------------------------------------------------------- B 基板：OP の向きと、ほかのポートの FD
    initial begin : opgen
        integer n;
        reg [15:0] v;
        wait (started === 1'b1);
        for (n = 0; !finished; n = n + 4) begin
            wait_until(T(n) + 1.0);
            if (n >= opw_hold && s_edge != n) begin
                opw <= #(19.0 + {$random(seed)} % 27) $random(seed);
                if ({$random(seed)} % 2) begin
                    v = $random(seed);
                    fd_x <= #30.0 v;
                    fd_x_en <= #30.0 1'b1;
                    fd_x_en <= #230.0 1'b0;
                end
            end
        end
    end

    // ---------------------------------------------------------------- ACRTC：68000 のアクセス
    event k_ev;
    integer k_e;
    reg k_rs, k_w, k_wait_up = 1'b0;
    reg [15:0] k_v;
    integer n_take = 0, n_nt = 0;
    always @(k_ev) begin : acrtc_cpu
        n_take = n_take + 1;
        if (csn !== 1'b0 || !(tt(k_e) >= cs_fall + 40.0 - 0.2 && tt(k_e - P2) < cs_fall + 40.0 + 0.2)) begin
            fail(E_CS_T1);
            if (errors <= 10) $display("  T1 %0d（%0.2f ns）：CS %b、CS↓ %0.2f ns", k_e, tt(k_e), csn, cs_fall);
        end
        if (acrw !== !k_w || acrs !== k_rs || rw_chg > cs_fall - 50.0 || rs_chg > cs_fall - 50.0) begin
            fail(E_RWRS);
            if (errors <= 10)
                $display("  T1 %0d：R/W %b・RS %b、記録 %b・%b、CS↓ %0.2f、変化 %0.2f・%0.2f", k_e, acrw, acrs, !k_w, k_rs,
                         cs_fall, rw_chg, rs_chg);
        end
        if (k_w && acd !== k_v) begin
            fail(E_ACD_W);
            if (errors <= 10) $display("  T1 %0d：ACD %04X、記録 %04X", k_e, acd, k_v);
        end
        k_wait_up = 1'b1;
        if (!k_w) begin
            wait_until(tt(k_e + P2) + 10.0);
            acd_cpu = k_v;
            acd_cpu_en = 1'b1;
        end
        // 68000 は立下りの 1 ns 前に見る：縁の時刻が T1＋2CLK＋1020 以後なら見える
        wait_until(tt(k_e + P2 + 1020) - 1.002);
        cpu_dtk = 1'b1;
        if (csn !== 1'b1) @(posedge csn);
        #(10.0 + {$random(seed)} % 81);
        cpu_dtk = 1'b0;
        acd_cpu_en = 1'b0;
    end
    // CS↑：CS の間の R/W・RS と、書込みの語（ACRTC が CS↑ で取る。保持 tWDH の分、3 ns 後にも ACD にある。68000 は
    // AS↑ の 5 ns 後まで D に出す）
    always @(posedge csn)
        if (k_wait_up) begin
            k_wait_up = 1'b0;
            if (rw_chg > cs_fall || rs_chg > cs_fall) begin
                fail(E_RWRS);
                if (errors <= 10) $display("  T1 %0d の CS の間に R/W・RS が変わった", k_e);
            end
            #3.0;
            if (k_w && acd !== k_v) begin
                fail(E_ACD_W);
                if (errors <= 10) $display("  T1 %0d の CS↑ の 3 ns 後：ACD %04X、記録 %04X", k_e, acd, k_v);
            end
        end

    // 受けないアクセス：T1 に CS が High
    event nt_ev;
    integer nt_t1;
    always @(nt_ev) begin
        n_nt = n_nt + 1;
        wait_until(tt(nt_t1));
        if (csn !== 1'b1) begin
            fail(E_TAKE);
            if (errors <= 10) $display("  T1 %0d", nt_t1);
        end
    end

    // ---------------------------------------------------------------- ACRTC：DMA のサイクル
    event dma_ev;
    integer dm_e;
    reg [15:0] dm_data;
    reg dm_read, dma_fall = 1'b0;
    always @(dma_ev) begin : acrtc_dma
        dma_fall = 1'b0;
        if (dm_read) begin
            wait_until(tt(dm_e) + 5.0);
            acd_dma = dm_data;
            acd_dma_en = 1'b1;
        end
        wait_until(tt(dm_e + 1164));
        dma_dtk = 1'b1;
        if (dackn === 1'b1) begin
            wait (dma_fall === 1'b1);
            #10.0;
        end else begin
            @(posedge dackn);
            #(25.0 + {$random(seed)} % 66);
        end
        dma_dtk = 1'b0;
        acd_dma_en = 1'b0;
    end

    // DACK↓・DACK↑：R/W と書込みの語
    integer n_wchk = 0;
    reg dk_on = 1'b0;
    always @(negedge dackn) begin
        dk_fall = $realtime;
        dk_on = 1'b1;
        if (!acc_abort && (acrw !== acc_write || $realtime - rw_chg < 35.0)) begin
            fail(E_DACK_RW);
            if (errors <= 10) $display("  DACK↓：R/W %b、記録 %b、変化 %0.2f ns 前", acrw, acc_write, $realtime - rw_chg);
        end
        #1.0;
        if (!acc_abort && acc_write && acd !== acc_data) begin
            fail(E_WDATA);
            if (errors <= 10) $display("  DACK↓：ACD %04X、記録 %04X", acd, acc_data);
        end
    end
    always @(posedge dackn)
        if (dk_on && !acc_abort) begin
            dk_on = 1'b0;
            if (acrw !== acc_write || rw_chg > dk_fall) begin
                fail(E_DACK_RW);
                if (errors <= 10) $display("  DACK↑：R/W %b、記録 %b", acrw, acc_write);
            end
            if (acc_write) begin
                n_wchk = n_wchk + 1;
                if (acd !== acc_data) begin
                    fail(E_WDATA);
                    if (errors <= 10) $display("  DACK↑：ACD %04X、記録 %04X", acd, acc_data);
                end
            end
        end

    // IL が取り込む q0 の縁の 1 ns 前の FD
    event il_ev;
    integer il_n, n_il = 0;
    reg [15:0] il_v;
    always @(il_ev) begin
        wait_until(T(il_n) - 1.0);
        n_il = n_il + 1;
        if (fd !== il_v) begin
            fail(E_IL);
            if (errors <= 10) $display("  縁 %0d：FD %04X、記録 %04X", il_n, fd, il_v);
        end
    end

    // ---------------------------------------------------------------- 記録の .brg
    integer bfile = 0, brc;
    reg [8 * 4:1] btag;
    integer b_t, b_t1, b_x, b_y, b_z, b_w;
    reg [15:0] b_data;
    reg p_dreq = 1'b0, p_dtk = 1'b0, p_done = 1'b0;
    integer n_q = 0, n_e = 0, n_k = 0, n_sw = 0, n_sr = 0, n_y = 0, n_done = 0, n_x = 0, n_r = 0, n_a = 0;
    real last_t = 0.0;

    task at_event(input integer t);
        begin
            if (tt(t) < last_t - 0.001) fail(E_ORDER);
            if (tt(t) > last_t) last_t = tt(t);
            wait_until(tt(t));
        end
    endtask

    task brg_line;
        integer n, r, e_il;
        begin
            if (btag == "Q") begin
                brc = $fscanf(bfile, "%d %d", b_t, b_t1);
                if (brc != 2) fail(E_LINE);
                at_event(b_t);
                cq_t = b_t;
                cq_end = BIG;
                q_t1 = b_t1;
                n_q = n_q + 1;
            end else if (btag == "E") begin
                brc = $fscanf(bfile, "%d %d", b_t, b_x);
                if (brc != 2) fail(E_LINE);
                cq_end = b_t;
                n_e = n_e + 1;
                if (b_x == 0 && q_t1 >= 0) begin
                    nt_t1 = q_t1;
                    -> nt_ev;
                end
            end else if (btag == "K") begin
                brc = $fscanf(bfile, "%d %d %d %h", b_t, b_x, b_y, b_data);
                if (brc != 4) fail(E_LINE);
                at_event(b_t);
                k_e = b_t;
                k_rs = b_x;
                k_w = b_y;
                k_v = b_data;
                n_k = n_k + 1;
                -> k_ev;
            end else if (btag == "D") begin
                brc = $fscanf(bfile, "%d %d", b_t, b_x);
                if (brc != 2) fail(E_LINE);
                at_event(b_t);
                n = b_t / 945;
                fo_exp = b_x;
                if (b_x && !acc_abort) begin
                    if (acc_write) begin
                        fw_lo = n;
                        fw_hi = BIG;
                    end else begin
                        rh_lo = n;
                        rh_hi = BIG;
                    end
                end
            end else if (btag == "S") begin
                brc = $fscanf(bfile, "%d %d %h", b_t, b_w, b_data);
                if (brc != 3) fail(E_LINE);
                at_event(b_t);
                n = b_t / 945;
                s_edge = n;
                p1a_on = 1'b1;
                acc_write = b_w;
                acc_data = b_data;
                acc_abort = 1'b0;
                opw_hold = BIG;
                dkfn <= #(5.0 + {$random(seed)} % 33) 1'b0;
                opw <= #(35.0 + {$random(seed)} % 41) b_w[0];
                if (b_w) begin
                    fd_w = b_data;
                    fd_w_en <= #122.0 1'b1;
                    n_sw = n_sw + 1;
                end else n_sr = n_sr + 1;
            end else if (btag == "Y") begin
                brc = $fscanf(bfile, "%d %h %d", b_t, b_data, b_x);
                if (brc != 3) fail(E_LINE);
                at_event(b_t);
                n = b_t / 945;
                n_y = n_y + 1;
                if (b_x) n_done = n_done + 1;
                if (!(pre_dts[n % 8] === 1'b1 && pre_dts[(n + 7) % 8] === 1'b0)) begin
                    if (T(n) <= amb_until) n_skip = n_skip + 1;
                    else begin
                        fail(E_DTS);
                        if (errors <= 10)
                            $display("  縁 %0d：DTS は縁 %0d の前 %b、縁 %0d の前 %b", n, n - 1, pre_dts[(n + 7) % 8], n,
                                     pre_dts[n % 8]);
                    end
                end
                if (pre_dns[n % 8] !== b_x[0]) begin
                    if (T(n) <= amb_until) n_skip = n_skip + 1;
                    else begin
                        fail(E_DONE);
                        if (errors <= 10) $display("  縁 %0d：回路 %b、記録 %0d", n, pre_dns[n % 8], b_x);
                    end
                end
                dkfn <= #10.0 1'b1;
                p1a_on = 1'b0;
                r = (n % 4 == 0) ? n : n + 4 - n % 4;
                e_il = r + 4;
                opw_hold = e_il;
                if (acc_write) begin
                    fw_hi = n + 1;
                    fd_w_en <= #(T(n + 2) + 10.0 - $realtime) 1'b0;
                end else begin
                    rh_hi = e_il - 1;
                    rl_lo = n;
                    rl_hi = e_il;
                    il_n = e_il;
                    il_v = b_data;
                    -> il_ev;
                end
            end else if (btag == "X") begin
                brc = $fscanf(bfile, "%d", b_t);
                if (brc != 1) fail(E_LINE);
                at_event(b_t);
                n = b_t / 945;
                n_x = n_x + 1;
                dkfn <= #10.0 1'b1;
                p1a_on = 1'b0;
                acc_abort = 1'b1;
                opw_hold = n;
                skip_until = n + 8;
                fw_lo = BIG;
                rh_lo = BIG;
                fd_w_en <= #10.0 1'b0;
            end else if (btag == "A") begin
                brc = $fscanf(bfile, "%d %d %d %d %h", b_t, b_x, b_y, b_z, b_data);
                if (brc != 5) fail(E_LINE);
                at_event(b_t);
                n_a = n_a + 1;
                if (b_x[0] != p_dreq) dreqn <= #(756.0 * U) ~b_x[0];
                if (b_z[0] != p_done) donen <= #(756.0 * U) ~b_z[0];
                if (b_y[0] && !p_dtk) begin
                    dm_e = b_t;
                    dm_data = b_data;
                    dm_read = !acc_write;
                    -> dma_ev;
                end
                if (!b_y[0] && p_dtk) dma_fall = 1'b1;
                p_dreq = b_x[0];
                p_dtk = b_y[0];
                p_done = b_z[0];
            end else if (btag == "R") begin
                brc = $fscanf(bfile, "%d %d", b_t, b_x);
                if (brc != 2) fail(E_LINE);
                at_event(b_t);
                rdy_exp = b_x[0];
                n_r = n_r + 1;
            end else if (btag == "Z") begin
                brc = $fscanf(bfile, "%d", b_t);
                if (brc != 1) fail(E_LINE);
                z_end = b_t;
                brc = 0;
            end else begin
                fail(E_LINE);
                brc = 0;
            end
        end
    endtask

    initial begin : driver
        wait (started === 1'b1);
        brc = $fscanf(bfile, "%s", btag);
        while (brc == 1 && errors <= 10) begin
            brg_line;
            if (brc != 0) brc = $fscanf(bfile, "%s", btag);
        end
        if (z_end == BIG) begin
            fail(E_LINE);
            z_end = 0;
        end
        drv_done = 1'b1;
    end

    // ---------------------------------------------------------------- 68000（記録の .acpu）
    integer cfile = 0, crc;
    reg [8 * 4:1] ctag;
    integer v_at, v_ds, v_rw, v_n;
    reg [23:0] v_addr;
    reg [8 * 2:1] v_kind;
    reg [15:0] v_data;
    integer ncyc = 0, n_rd = 0, n_wr = 0, n_berr = 0;
    integer next_s0 = -1000000000;
    reg cpu_done = 1'b0;

    task cpu_cycle;
        integer e0, f, k;
        reg dt, done;
        real das, dds, dneg;
        reg [15:0] got;
        begin
            e0 = 2 * v_at;
            if (e0 < next_s0) fail(E_ORDER);
            das = 10.0 + ({$random(seed)} % 60);
            dds = 10.0 + ({$random(seed)} % 60);
            dneg = 10.0 + ({$random(seed)} % 41);
            // S0：番地
            wait_until(T(e0) + 40.0);
            a = v_addr[23:1];
            rw = 1'b1;
            // S2：書込みの R/W、AS（読出しは UDS・LDS も）
            if (!v_rw) begin
                wait_until(T(e0 + 2) + 5.0);
                rw = 1'b0;
            end
            wait_until(T(e0 + 2) + das);
            asn = 1'b0;
            if (v_rw) begin
                udsn = ~v_ds[1];
                ldsn = ~v_ds[0];
            end
            // S3：書込みのデータ。S4：書込みの UDS・LDS
            if (!v_rw) begin
                wait_until(T(e0 + 3) + 10.0);
                dout = v_data;
                dout_en = 1'b1;
                wait_until(T(e0 + 4) + dds);
                udsn = ~v_ds[1];
                ldsn = ~v_ds[0];
            end
            // 立下りの縁ごとに DTACK を見る
            done = 1'b0;
            k = 0;
            while (!done) begin
                f = e0 + 5 + 2 * k;
                wait_until(T(f) - 1.0);
                if (iodtkn === 1'bx || brgn === 1'bx) fail(E_OC);
                dt = (iodtkn === 1'b0);
                if (v_kind == "B") begin
                    if (dt || brgn === 1'b0) begin
                        fail(E_BERR_DTACK);
                        if (errors <= 10) $display("  at %0d、番地 %06X、縁 %0d", v_at, v_addr, k);
                        done = 1'b1;
                    end else if (k >= 63) done = 1'b1;
                end else if (dt) begin
                    done = 1'b1;
                    if (k != v_n) begin
                        fail(E_WAITS);
                        if (errors <= 10)
                            $display("  at %0d、番地 %06X、RW %0d：回路の待ち %0d、記録 %0d", v_at, v_addr, v_rw, k, v_n);
                    end
                    if (brgn !== 1'b0) begin
                        fail(E_BRG);
                        if (errors <= 10) $display("  at %0d、番地 %06X", v_at, v_addr);
                    end
                end else if (k > 70) begin
                    fail(E_NOT_DTACK);
                    if (errors <= 10) $display("  at %0d、番地 %06X、RW %0d", v_at, v_addr, v_rw);
                    done = 1'b1;
                end
                k = k + 1;
            end
            f = e0 + 5 + 2 * (k - 1);
            // S7 の立下り：データを取る
            wait_until(T(f + 2) - 1.0);
            if (v_rw && v_kind == "D") begin
                got = d;
                n_rd = n_rd + 1;
                if (got !== v_data) begin
                    fail(E_READ);
                    if (errors <= 10) $display("  at %0d、番地 %06X：回路 %04X、記録 %04X", v_at, v_addr, got, v_data);
                end
            end
            // AS・UDS・LDS を戻す
            wait_until(T(f + 2) + dneg);
            asn = 1'b1;
            udsn = 1'b1;
            ldsn = 1'b1;
            #5.0;
            dout_en = 1'b0;
            #5.0;
            rw = 1'b1;
            next_s0 = f + 3;
            if (v_kind == "B") n_berr = n_berr + 1;
            else if (!v_rw) n_wr = n_wr + 1;
        end
    endtask

    initial begin : cpu
        integer at;
        wait (started === 1'b1);
        crc = (cfile != 0) ? $fscanf(cfile, "%s", ctag) : 0;
        if (crc == 1 && ctag == "V") begin
            crc = $fscanf(cfile, "%d", at);
            crc = $fscanf(cfile, "%s", ctag);
        end
        while (crc == 1 && errors <= 10) begin
            if (ctag == "C") begin
                crc = $fscanf(cfile, "%d %h %d %d %s %d %h", v_at, v_addr, v_ds, v_rw, v_kind, v_n, v_data);
                if (crc != 7) begin
                    fail(E_LINE);
                    crc = 0;
                end else begin
                    cpu_cycle;
                    ncyc = ncyc + 1;
                end
            end else begin
                fail(E_LINE);
                crc = 0;
            end
            if (crc != 0) crc = $fscanf(cfile, "%s", ctag);
        end
        cpu_done = 1'b1;
    end

    // 食い違いが 10 件を越えたら、そこで終える
    always @(errors)
        if (errors > 10 && !finished) begin
            finished = 1'b1;
            $display("RESULT FAIL errors=%0d", errors);
            $finish;
        end

    // ---------------------------------------------------------------- 本体
    reg [8 * 1024:1] fname;
    integer tmp;
    initial begin
        if (!$value$plusargs("brg=%s", fname)) begin
            $display("RESULT FAIL +brg がない");
            $finish;
        end
        bfile = $fopen(fname, "r");
        if ($value$plusargs("acpu=%s", fname)) cfile = $fopen(fname, "r");
        if (bfile == 0 || cfile == 0) begin
            $display("RESULT FAIL 記録を開けない");
            $finish;
        end
        if ($value$plusargs("seed=%d", tmp)) seed = tmp;
        brc = $fscanf(bfile, "%s %d", btag, tmp);
        if (brc != 2 || btag != "V" || tmp != 1) begin
            $display("RESULT FAIL 記録の形式の版");
            $finish;
        end
        started = 1'b1;
        wait (drv_done === 1'b1 && cpu_done === 1'b1 && chk_done === 1'b1);
        #100.0;
        finished = 1'b1;
        $display("bridge: cq %0d (release %0d, take %0d, not taken %0d), dma write %0d (checked %0d), read %0d (il %0d)",
                 n_q, n_e, n_take, n_nt, n_sw, n_wchk, n_sr, n_il);
        $display("replies %0d (done %0d), aborts %0d, pins %0d, rdy changes %0d (checked %0d), edges %0d",
                 n_y, n_done, n_x, n_a, n_r, n_rdy, n_edges);
        $display("ambiguous %0d (skipped %0d), cpu %0d (reads %0d, writes %0d, bus errors %0d)", n_amb, n_skip, ncyc,
                 n_rd, n_wr, n_berr);
        if (errors == 0)
            $display("RESULT PASS cycles=%0d cq=%0d dma=%0d edges=%0d", ncyc, n_q, n_sw + n_sr, n_edges);
        else
            $display("RESULT FAIL errors=%0d", errors);
        $finish;
    end
endmodule

`default_nettype wire
