// FPGA の ADPCM・本体 DAC（hardware/fpga/common/adpcm_dac.v・msm5205.v・fifo64.v）と音声クロック（audio_clk.v）の
// 試験台（DR-243）。tb_audio.v と同じエミュレータの記録（emulator/crates/board/tests/audio_trace.rs の頭の注の形式）を、
// FPGA の 48 MHz の周期で流して比べる。部品ごとの模型（aboard）ではなく、FPGA に入れる HDL そのものを見る。
//
//   vvp tb_audio_fpga.vvp +cpu=<名前>.acpu +fab=<名前>.afab +vck=<名前>.avck +st=<名前>.ast
//
// - 周期：縁 e（e＝0 が時刻 0 で、core の時刻 315e）。CPU の立上りは e≡0 (mod 6)（偶数のクロックが q0）、スロット
//   s の頭は縁 12s。
// - 68000（C）：S0 は縁 6at。AS は縁 6(at+1)+1 から 6(at+L−1)+3 まで（その縁で終わる周期）Low。L は D なら 4＋n、
//   B なら n。読出しの UDS・LDS は AS と同じ、書込みは 6(at+2)+1 から（S4 の立上りの後）。DTACK は CPU の立下り
//   （縁 6c+3）で見て待ちを数え、読む値は S6 の立下り（縁 6(at+3+n)+3）で取る。窓は 23xxxx（ADPCM）と 25xxxx（Fabric）。
// - AUDIO_N（N）と PORT_RESET（P）の書込みも同じ形で Fabric の窓に出す（L＝5）。PORT_RESET の消去は、due の
//   スロットの頭の縁 12due で終わる周期の 1 周期のパルス（fabric_fpga.v の port_rst と同じ）。
// - RESET 命令（R）：RESET を縁 6at から 124 クロック Low にする。
// - Fabric（.afab）：スロット s の書込みは、縁 12(s+1) で終わる周期に SI と FD を出す（fabric_fpga.v の slot_end）。
// - 比べること：68000 の待ちと読む値（バスエラーのサイクルで DTACK を出さないこと）、スロット s の状態（縁 12(s+1)
//   の後。エミュレータはスロット s の Fabric のアクセスと、S0 が K のサイクルの窓の書込み（K＋1 の後に効く）までを
//   含み、次の頭の取込みを含まない。G の間は比べない）、V̄C̄K̄ の縁の時刻とレベル、K の区間の拍の数とその終わりの
//   TRIGGER 3、終わりの FIFO の中身。
// - 外部のクロックの記録（X が 39375 でないか、A が 1890 でない）は回せない（FPGA は 384 kHz と 8 MHz に固定）。
//
// 最初の食い違いから 10 件まで出し、終わりに RESULT PASS か RESULT FAIL を 1 行出す。

// 遅れの数（#）は周期の中の順を決めるだけで、単位は使わない（FPGA の HDL に `timescale がないので、ここにも置かない）。
`default_nettype none

module tb_audio_fpga;
    localparam E_WAITS = 1, E_NOT_DTACK = 2, E_BERR_DTACK = 3, E_READ = 4, E_STATE = 5, E_BEAT = 6, E_END = 7,
               E_LINE = 8, E_VCK = 9, E_CLOCK = 10, E_ORDER = 11;
    integer errors = 0;
    integer e = -24;                // この周期の終わりの縁
    task automatic fail(input integer code);
        begin
            errors = errors + 1;
            if (errors <= 10) begin
                case (code)
                    E_WAITS: $write("ERROR DTACK の待ちが違う");
                    E_NOT_DTACK: $write("ERROR DTACK が出ない");
                    E_BERR_DTACK: $write("ERROR バスエラーのサイクルで DTACK が出た");
                    E_READ: $write("ERROR 68000 が読んだ値が違う");
                    E_STATE: $write("ERROR スロットの終わりの状態が違う");
                    E_BEAT: $write("ERROR 拍の数か TRIGGER 3 が違う");
                    E_END: $write("ERROR 終わりの状態が違う");
                    E_LINE: $write("ERROR 記録の行が読めない");
                    E_VCK: $write("ERROR V̄C̄K̄ の縁が違う");
                    E_CLOCK: $write("ERROR 外部のクロックの記録は回せない");
                    E_ORDER: $write("ERROR 記録のサイクルが、前のサイクルの終わりより前に始まる");
                    default: $write("ERROR %0d", code);
                endcase
                $display("（縁 %0d、スロット %0d）", e, e / 12);
            end
        end
    endtask

    // ---------------------------------------------------------------- 被試験
    reg clk = 1'b0;
    reg t0 = 1'b0, run = 1'b0, cpu_rise = 1'b0, q0 = 1'b0, prstn = 1'b0;
    reg [23:1] a = 23'd0;
    reg asn = 1'b1, udsn = 1'b1, ldsn = 1'b1, rw = 1'b1, sel_adp = 1'b0, sel_fab = 1'b0;
    reg [15:0] din = 16'd0, fd = 16'd0;
    reg si2 = 1'b0, si5 = 1'b0, mr2 = 1'b0, mr5 = 1'b0;
    wire [15:0] rdata, dac;
    wire dtackn, irq, ir2, ir5, beat, level, vck, vck_trig;
    wire signed [11:0] sig;

    adpcm_dac dut (
        .clk(clk), .t0(t0), .run(run), .prstn(prstn), .cpu_rise(cpu_rise), .q0(q0), .a(a), .asn(asn), .udsn(udsn),
        .ldsn(ldsn), .rw(rw), .din(din), .sel(sel_adp), .rdata(rdata), .dtackn(dtackn), .irq(irq), .si2(si2),
        .si5(si5), .fd(fd), .mr2(mr2), .mr5(mr5), .ir2(ir2), .ir5(ir5), .beat(beat), .vck(vck), .vck_trig(vck_trig),
        .adpcm_signal(sig), .dac_latch(dac)
    );
    audio_clk aclk (
        .clk(clk), .t0(t0), .run(run), .cpu_rise(cpu_rise), .q0(q0), .a(a), .asn(asn), .udsn(udsn), .ldsn(ldsn),
        .rw(rw), .din(din), .sel_fab(sel_fab), .beat(beat), .level(level)
    );

    // ---------------------------------------------------------------- 記録
    integer cfile, ffile, vfile, sfile, rc, tmp;
    reg [8*8:1] tag;
    // .acpu の次の行
    reg c_more = 1'b0;
    reg [8*8:1] c_tag;
    integer c_at, c_ds, c_rw, c_n, c_due;
    reg [23:0] c_addr;
    reg [8*8:1] c_kind;
    reg [15:0] c_data;
    integer c_start;
    task automatic cpu_next;
        begin
            rc = $fscanf(cfile, "%s", c_tag);
            c_more = rc == 1;
            if (c_more) begin
                if (c_tag == "C") begin
                    rc = $fscanf(cfile, "%d %h %d %d %s %d %h", c_at, c_addr, c_ds, c_rw, c_kind, c_n, c_data);
                    if (rc != 7) fail(E_LINE);
                    c_start = 6 * c_at + 1;
                end else if (c_tag == "P") begin
                    rc = $fscanf(cfile, "%d %d %h", c_at, c_due, c_data);
                    if (rc != 3) fail(E_LINE);
                    c_addr = 24'h250100; c_ds = 3; c_rw = 0; c_kind = "D"; c_n = 1;
                    c_start = 6 * c_at + 1;
                end else if (c_tag == "N") begin
                    rc = $fscanf(cfile, "%d %d %h", c_at, c_due, c_data);
                    if (rc != 3) fail(E_LINE);
                    c_addr = 24'h250102; c_ds = 3; c_rw = 0; c_kind = "D"; c_n = 1;
                    c_start = 6 * c_at + 1;
                end else if (c_tag == "R") begin
                    rc = $fscanf(cfile, "%d", c_at);
                    if (rc != 1) fail(E_LINE);
                    c_start = 6 * c_at;
                end else begin
                    fail(E_LINE);
                    c_more = 1'b0;
                end
            end
        end
    endtask

    // 今のバスサイクル
    reg op_v = 1'b0, op_fab = 1'b0, op_rd = 1'b0, op_berr = 1'b0;
    integer op_at = 0, op_l = 0, op_n = 0, op_ds = 3, op_end = -100;
    reg [23:0] op_addr = 24'd0;
    reg [15:0] op_data = 16'd0;
    // PORT_RESET と RESET 命令
    reg pr_v = 1'b0;
    integer pr_due = 0;
    reg [1:0] pr_mask = 2'd0;
    integer rst_from = -1, rst_to = -1;

    // .afab の次の行
    reg f_more = 1'b0;
    integer f_slot, f_port, n_fab = 0;
    reg [15:0] f_data;
    task automatic fab_next;
        begin
            rc = $fscanf(ffile, "%s", tag);
            f_more = rc == 1 && tag == "F";
            if (f_more) begin
                rc = $fscanf(ffile, "%d %d %h", f_slot, f_port, f_data);
                if (rc != 3) fail(E_LINE);
            end
        end
    endtask

    // .avck の次の縁
    reg v_more = 1'b0;
    reg [63:0] v_time;
    integer v_lvl;
    task automatic vck_next;
        begin
            rc = $fscanf(vfile, "%s", tag);
            v_more = rc == 1 && tag == "E";
            if (v_more) begin
                rc = $fscanf(vfile, "%d %d", v_time, v_lvl);
                if (rc != 2) fail(E_LINE);
            end
        end
    endtask

    // .ast の次の行
    reg s_more = 1'b0;
    reg [8*8:1] s_tag;
    integer s_a, s_b, k_beats, k_trg;
    integer x_l5, x_u5, x_sec, x_irq, x_l2, x_u2, x_dir;
    reg [7:0] x_c5, x_p5, x_oth, x_d, x_ctrl, x_c2;
    reg [15:0] x_p2, x_dac;
    reg [15:0] z_n;
    integer z_l5, z_l2;
    task automatic st_next;
        begin
            rc = $fscanf(sfile, "%s", s_tag);
            s_more = rc == 1;
            if (s_more) begin
                if (s_tag == "S") begin
                    rc = $fscanf(sfile, "%d %h %d %h %d %d %h %h %h %d %h %d %h %d %d %h", s_a, x_c5, x_l5, x_p5,
                                 x_u5, x_sec, x_oth, x_d, x_ctrl, x_irq, x_c2, x_l2, x_p2, x_u2, x_dir, x_dac);
                    if (rc != 16) fail(E_LINE);
                    s_b = s_a;
                end else if (s_tag == "G") begin
                    rc = $fscanf(sfile, "%d %d", s_a, s_b);
                    if (rc != 2) fail(E_LINE);
                end else if (s_tag == "K") begin
                    rc = $fscanf(sfile, "%d %d %d %d", s_a, s_b, k_beats, k_trg);
                    if (rc != 4) fail(E_LINE);
                end else if (s_tag == "Z") begin
                    rc = $fscanf(sfile, "%d %h %d %d", s_a, z_n, z_l5, z_l2);
                    if (rc != 4) fail(E_LINE);
                    s_b = s_a;
                end else begin
                    fail(E_LINE);
                    s_more = 1'b0;
                end
            end
        end
    endtask

    // 期待する状態（最後の S）
    reg e_v = 1'b0;
    integer e_l5, e_u5, e_sec, e_irq, e_l2, e_u2, e_dir;
    reg [7:0] e_c5, e_p5, e_oth, e_d, e_ctrl, e_c2;
    reg [15:0] e_p2, e_dac;
    wire [7:0] ctrl_now = {2'b00, dut.c_half, dut.c_norep, dut.c_low, dut.c_s2, dut.c_s1, dut.c_reset};
    task automatic check_state;
        begin
            if (dut.cnt5 != e_c5[6:0] || dut.f5.n != e_l5 || dut.q5 != e_p5 || dut.underrun != e_u5[0] ||
                dut.second != e_sec[0] || dut.other != e_oth[3:0] || dut.nib != e_d[3:0] || ctrl_now != e_ctrl ||
                irq != e_irq[0] || dut.cnt2 != e_c2[6:0] || dut.f2.n != e_l2 || dut.q2 != e_p2 ||
                dut.d_underrun != e_u2[0] || dut.d_direct != e_dir[0] || dac != e_dac) begin
                fail(E_STATE);
                if (errors <= 10)
                    $display("  期待 %h %0d %h %0d %0d %h %h %h %0d | %h %0d %h %0d %0d %h", e_c5, e_l5, e_p5, e_u5, e_sec,
                             e_oth, e_d, e_ctrl, e_irq, e_c2, e_l2, e_p2, e_u2, e_dir, e_dac);
                if (errors <= 10)
                    $display("  FPGA %h %0d %h %0d %0d %h %h %h %0d | %h %0d %h %0d %0d %h", dut.cnt5, dut.f5.n, dut.q5,
                             dut.underrun, dut.second, dut.other, dut.nib, ctrl_now, irq, dut.cnt2, dut.f2.n, dut.q2,
                             dut.d_underrun, dut.d_direct, dac);
            end
        end
    endtask

    // ---------------------------------------------------------------- 回す
    reg [8*256:1] fn;
    reg done = 1'b0, vck_prev = 1'b1, lvl_end = 1'b0;
    integer s, beats = 0, beats_end = 0, beats_ref = 0, n_cpu = 0, n_slots = 0, n_vck = 0, i, w, y;
    reg [63:0] t_edge;
    reg [15:0] y_v;
    initial begin
        if (!$value$plusargs("cpu=%s", fn)) $fatal(1, "+cpu= がない");
        cfile = $fopen(fn, "r");
        if (!$value$plusargs("fab=%s", fn)) $fatal(1, "+fab= がない");
        ffile = $fopen(fn, "r");
        if (!$value$plusargs("vck=%s", fn)) $fatal(1, "+vck= がない");
        vfile = $fopen(fn, "r");
        if (!$value$plusargs("st=%s", fn)) $fatal(1, "+st= がない");
        sfile = $fopen(fn, "r");
        if (cfile == 0 || ffile == 0 || vfile == 0 || sfile == 0) $fatal(1, "記録が開けない");

        rc = $fscanf(cfile, "%s %d", tag, tmp);
        if (rc != 2 || tag != "V" || tmp != 1) fail(E_LINE);
        rc = $fscanf(ffile, "%s %d", tag, tmp);
        if (rc != 2 || tag != "V" || tmp != 1) fail(E_LINE);
        rc = $fscanf(sfile, "%s %d", tag, tmp);
        if (rc != 2 || tag != "V" || tmp != 1) fail(E_LINE);
        rc = $fscanf(vfile, "%s %d", tag, tmp);
        if (rc != 2 || tag != "V" || tmp != 1) fail(E_LINE);
        rc = $fscanf(vfile, "%s %d", tag, tmp);
        if (rc != 2 || tag != "X" || tmp != 39375) fail(E_CLOCK);
        rc = $fscanf(vfile, "%s %d", tag, tmp);
        if (rc != 2 || tag != "A" || tmp != 1890) fail(E_CLOCK);
        rc = $fscanf(vfile, "%s %d %d", tag, v_time, v_lvl);
        if (rc != 3 || tag != "E" || v_time != 0) fail(E_LINE);
        if (vck !== v_lvl[0]) fail(E_VCK);
        if (errors != 0) done = 1'b1;
        cpu_next;
        fab_next;
        vck_next;
        st_next;

        while (!done) begin
            // ---------------- 入力（縁 e で終わる周期）
            t0 = e == 0;
            run = e > 0;
            cpu_rise = ((e + 6000) % 6) == 0;
            q0 = (((e + 6000) / 6) % 2) == 0;
            // 記録の行を始める
            while (c_more && c_start <= e) begin
                if (c_tag == "R") begin
                    rst_from = 6 * c_at;
                    rst_to = 6 * (c_at + 124);
                end else begin
                    if (c_start <= op_end) fail(E_ORDER);
                    op_v = 1'b1;
                    op_at = c_at;
                    op_addr = c_addr;
                    op_ds = c_ds;
                    op_rd = c_rw == 1;
                    op_berr = c_kind == "B";
                    op_n = c_n;
                    op_data = c_data;
                    op_l = (c_tag != "C") ? 5 : op_berr ? c_n : 4 + c_n;
                    op_end = 6 * (op_at + op_l - 1) + 3;
                    op_fab = c_tag != "C";
                    if (c_tag == "C") n_cpu = n_cpu + 1;
                    if (c_tag == "P") begin
                        pr_v = 1'b1;
                        pr_due = c_due;
                        pr_mask = c_data[1:0];
                    end
                end
                cpu_next;
            end
            prstn = !(e < 0 || (e >= rst_from && e < rst_to));
            // バス
            if (op_v && e > op_end) op_v = 1'b0;
            if (op_v && e >= 6 * (op_at + 1) + 1) begin
                asn = 1'b0;
                a = op_addr[23:1];
                rw = op_rd;
                din = op_data;
                sel_adp = op_addr[23:16] == 8'h23;
                sel_fab = op_addr[23:16] == 8'h25;
                udsn = !((op_rd || e >= 6 * (op_at + 2) + 1) && op_ds[1]);
                ldsn = !((op_rd || e >= 6 * (op_at + 2) + 1) && op_ds[0]);
            end else begin
                asn = 1'b1; udsn = 1'b1; ldsn = 1'b1; rw = 1'b1; sel_adp = 1'b0; sel_fab = 1'b0;
            end
            // Fabric
            si2 = 1'b0; si5 = 1'b0;
            if (f_more && e == 12 * (f_slot + 1)) begin
                fd = f_data;
                if (f_port == 5) si5 = 1'b1;
                else if (f_port == 2) si2 = 1'b1;
                else fail(E_LINE);
                n_fab = n_fab + 1;
                fab_next;
            end
            mr2 = 1'b0; mr5 = 1'b0;
            if (pr_v && e == 12 * pr_due) begin
                mr5 = pr_mask[1];
                mr2 = pr_mask[0];
                pr_v = 1'b0;
            end
            #4;

            // ---------------- 縁 e で取る値
            // V̄C̄K̄（縁 e−1 で変わった）
            if (vck !== vck_prev) begin
                t_edge = 315 * (e - 1);
                n_vck = n_vck + 1;
                if (!v_more || v_time != t_edge || v_lvl[0] !== vck) begin
                    fail(E_VCK);
                    if (errors <= 10)
                        $display("  FPGA %0d %0d、記録 %0d %0d", t_edge, vck, v_time, v_lvl);
                end
                if (v_more && v_time <= t_edge) vck_next;
                vck_prev = vck;
            end
            if (e > 0 && v_more && v_time < 315 * (e - 1)) begin
                fail(E_VCK);
                if (errors <= 10) $display("  記録の縁 %0d %0d が FPGA にない", v_time, v_lvl);
                vck_next;
            end
            // 拍：縁 e の拍はスロット ⌊e/12⌋ のもの
            if (e > 0 && e % 12 == 0) begin
                beats_end = beats;
                lvl_end = level;
            end
            if (beat) beats = beats + 1;
            // 68000：DTACK と読む値
            if (op_v && !op_fab && e >= 6 * (op_at + 2) + 3 && (e - 3) % 6 == 0) begin
                w = (e - 3) / 6 - op_at - 2;          // 何番目の立下りか
                if (op_berr) begin
                    if (!dtackn) fail(E_BERR_DTACK);
                end else if (w < op_n) begin
                    if (!dtackn) fail(E_WAITS);
                end else if (w == op_n) begin
                    if (dtackn) fail(E_NOT_DTACK);
                end
                if (!op_berr && op_rd && w == op_n + 1 && rdata != op_data) begin
                    fail(E_READ);
                    if (errors <= 10) $display("  %h を読んで %h、記録は %h", op_addr, rdata, op_data);
                end
            end
            // スロット s の終わりの状態（縁 12(s+1) の後）
            if (e > 12 && e % 12 == 1) begin
                s = (e - 1) / 12 - 1;
                // G
                if (s_more && s_tag == "G" && s_a <= s) begin
                    if (s_b == s) st_next;
                end else begin
                    if (s_more && s_tag == "S" && s_a == s) begin
                        e_v = 1'b1;
                        e_c5 = x_c5; e_l5 = x_l5; e_p5 = x_p5; e_u5 = x_u5; e_sec = x_sec; e_oth = x_oth; e_d = x_d;
                        e_ctrl = x_ctrl; e_irq = x_irq; e_c2 = x_c2; e_l2 = x_l2; e_p2 = x_p2; e_u2 = x_u2;
                        e_dir = x_dir; e_dac = x_dac;
                        st_next;
                    end
                    if (e_v) begin
                        check_state;
                        n_slots = n_slots + 1;
                    end
                end
                if (s_more && s_tag == "K" && s_b == s) begin
                    if (beats_end - beats_ref != k_beats || lvl_end != k_trg[0]) begin
                        fail(E_BEAT);
                        if (errors <= 10)
                            $display("  スロット %0d〜%0d の拍 %0d、TRIGGER 3 %0d（記録 %0d、%0d）", s_a, s_b,
                                     beats_end - beats_ref, lvl_end, k_beats, k_trg);
                    end
                    beats_ref = beats_end;
                    st_next;
                end
                if (s_more && s_tag == "Z" && s_a == s) begin
                    // 終わり：FIFO の中身
                    if (dut.f5.n != z_l5 || dut.f2.n != z_l2) fail(E_END);
                    for (i = 0; i < z_l5 + z_l2; i = i + 1) begin
                        rc = $fscanf(sfile, "%s %h", tag, y_v);
                        if (rc != 2 || tag != "Y") fail(E_LINE);
                        y = i < z_l5 ? dut.f5.mem[(dut.f5.rd + i) % 64] : dut.f2.mem[(dut.f2.rd + i - z_l5) % 64];
                        if (y != y_v) fail(E_END);
                    end
                    done = 1'b1;
                end
                if (s_more && s_b < s) begin
                    fail(E_LINE);
                    done = 1'b1;
                end
                if (!s_more) done = 1'b1;
            end
            if (errors > 10) done = 1'b1;

            clk = 1'b1;
            #5;
            clk = 1'b0;
            #1;
            e = e + 1;
        end
        if (errors == 0)
            $display("RESULT PASS slots=%0d cpu=%0d fabric=%0d vck=%0d beats=%0d", n_slots, n_cpu, n_fab, n_vck, beats);
        else
            $display("RESULT FAIL errors=%0d", errors);
        $finish;
    end
endmodule

`default_nettype wire
