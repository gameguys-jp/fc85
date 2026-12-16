// FPGA の Temporal 子基板と窓（hardware/fpga/common/temporal_fpga.v）の試験台（DR-244）。tb_temporal.v と同じ
// エミュレータの記録（emulator/crates/board/tests/bports_trace.rs の頭の注の形式）を、FPGA の 48 MHz の周期で流して
// 比べる。部品ごとの模型（bwin・tboard）ではなく、FPGA に入れる HDL そのものを見る。
//
//   vvp tb_temporal_fpga.vvp +cpu=<名前>.bcpu +fab=<名前>.bfab +vbl=<名前>.bvbl +ram0=<名前>.tram0.hex
//       +ram=<名前>.tram.hex
//
// - 周期：縁 e（e＝0 が時刻 0 で、core の時刻 315e）。CPU の立上りは e≡0 (mod 6)（偶数のクロックが q0）、スロット
//   s の頭は縁 12s。
// - 68000（C）：tb_audio_fpga.v と同じ。S0 は縁 6at。AS は縁 6(at+1)+1 から 6(at+L−1)+3 まで（その縁で終わる周期）
//   Low。L は D なら 4＋n、B なら n。DTACK は CPU の立下り（縁 6c+3）で見て待ちを数え、読む値は S6 の立下りで取る。
// - PORT_RESET（P）：消去は、due のスロットの頭の縁 12due で終わる周期の 1 周期のパルス（fabric_fpga.v の port_rst
//   と同じ）。Fabric の窓のバスサイクルは出さない（この試験台に Fabric はない）。
// - RESET 命令（R）：RESET を縁 6at から 124 クロック Low にする。
// - Fabric（.bfab）：スロット s のアクセスは、縁 12(s+1) で終わる周期に wr6（と FD）か rd7 を出す（fabric_fpga.v
//   の slot_end と T6WN・T7RN）。読出しは、その周期の fd_q を記録の値と比べる（IL がその縁で取る）。
// - VBLANK（.bvbl）：時刻 t の変化を、video_out.v と同じく縁 ⌈t/315⌉＋2 で変える。t がスロットの境のちょうどに
//   来るものは数えて出す（エミュレータと 1 スロットずれる。temporal_fpga.v の注）。
// - 比べること：68000 の待ちと読む値（バスエラーのサイクルで DTACK を出さないこと）、port 7 で読んだ値、記録の
//   終わりのスロットの W・R・OVERRUN・UNDERRUN・SYNC・RSYNC・HOLD、終わりの RAM の中身。
//
// 最初の食い違いから 10 件まで出し、終わりに RESULT PASS か RESULT FAIL を 1 行出す。

// 遅れの数（#）は周期の中の順を決めるだけで、単位は使わない（FPGA の HDL に `timescale がないので、ここにも置かない）。
`default_nettype none

module tb_temporal_fpga;
    localparam E_WAITS = 1, E_NOT_DTACK = 2, E_BERR_DTACK = 3, E_READ = 4, E_FREAD = 5, E_STATE = 6, E_RAM = 7,
               E_LINE = 8, E_ORDER = 9;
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
                    E_FREAD: $write("ERROR port 7 で読んだ値が違う");
                    E_STATE: $write("ERROR 終わりの状態が違う");
                    E_RAM: $write("ERROR 終わりの RAM の中身が違う");
                    E_LINE: $write("ERROR 記録の行が読めない");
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
    reg asn = 1'b1, udsn = 1'b1, ldsn = 1'b1, rw = 1'b1, sel = 1'b0;
    reg [15:0] din = 16'd0;
    reg wr6 = 1'b0, rd7 = 1'b0, mr6 = 1'b0, mr7 = 1'b0, vblank = 1'b0;
    reg [7:0] fd = 8'd0;
    wire [15:0] rdata;
    wire [7:0] fd_q;
    wire dtackn;

    temporal_fpga dut (
        .clk(clk), .t0(t0), .run(run), .prstn(prstn), .cpu_rise(cpu_rise), .q0(q0), .a(a), .asn(asn), .udsn(udsn),
        .ldsn(ldsn), .rw(rw), .din(din), .sel(sel), .rdata(rdata), .dtackn(dtackn), .wr6(wr6), .rd7(rd7), .fd(fd),
        .fd_q(fd_q), .mr6(mr6), .mr7(mr7), .vblank(vblank)
    );

    // ---------------------------------------------------------------- 記録
    integer cfile, ffile, vfile, rc, tmp;
    reg [8*8:1] tag;
    // .bcpu の次の行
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
                    c_start = 6 * c_at;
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
    reg op_v = 1'b0, op_rd = 1'b0, op_berr = 1'b0;
    integer op_at = 0, op_l = 0, op_n = 0, op_ds = 3, op_end = -100;
    reg [23:0] op_addr = 24'd0;
    reg [15:0] op_data = 16'd0;
    // PORT_RESET（いくつか重なってよい）と RESET 命令
    integer pr_due [0:7];
    reg [1:0] pr_mask [0:7];
    integer n_pr = 0, n_prst = 0;
    integer rst_from = -1, rst_to = -1, n_rst = 0;

    // .bfab の次の行
    reg f_more = 1'b0, z_have = 1'b0;
    integer f_slot, f_port, f_rw, n_fw = 0, n_fr = 0;
    reg [7:0] f_data;
    integer z_slot = -1, z_ovr, z_und, z_sync, z_rsync, z_hold;
    reg [15:0] z_w, z_r;
    task automatic fab_next;
        begin
            rc = $fscanf(ffile, "%s", tag);
            f_more = 1'b0;
            if (rc == 1 && tag == "F") begin
                rc = $fscanf(ffile, "%d %d %d %h", f_slot, f_port, f_rw, f_data);
                if (rc != 4) fail(E_LINE);
                else f_more = 1'b1;
            end else if (rc == 1 && tag == "Z") begin
                rc = $fscanf(ffile, "%d %h %h %d %d %d %d %d", z_slot, z_w, z_r, z_ovr, z_und, z_sync, z_rsync,
                             z_hold);
                if (rc != 8) fail(E_LINE);
                else z_have = 1'b1;
            end else fail(E_LINE);
        end
    endtask

    // .bvbl の次の変化
    reg b_more = 1'b0;
    reg [63:0] b_time;
    integer b_lvl, b_edge = 0, n_vb = 0, n_vb_edge = 0;
    task automatic vbl_next;
        begin
            rc = $fscanf(vfile, "%s", tag);
            b_more = rc == 1 && tag == "B";
            if (b_more) begin
                rc = $fscanf(vfile, "%d %d", b_time, b_lvl);
                if (rc != 2) fail(E_LINE);
                b_edge = (b_time + 314) / 315 + 2;      // 符号付きで比べる（e は負から始まる）
            end
        end
    endtask

    // ---------------------------------------------------------------- 回す
    reg [8*256:1] fn;
    reg [7:0] ram0 [0:65535];
    reg [7:0] ram1 [0:65535];
    reg done = 1'b0;
    integer n_cpu = 0, i, w, bad = 0;
    integer dbg_from = -1, dbg_to = -2;     // +dbg_from=・+dbg_to=：その間のスロットの状態を出す
    initial begin
        if ($value$plusargs("dbg_from=%d", tmp)) dbg_from = tmp;
        if ($value$plusargs("dbg_to=%d", tmp)) dbg_to = tmp;
        if (!$value$plusargs("cpu=%s", fn)) $fatal(1, "+cpu= がない");
        cfile = $fopen(fn, "r");
        if (!$value$plusargs("fab=%s", fn)) $fatal(1, "+fab= がない");
        ffile = $fopen(fn, "r");
        if (!$value$plusargs("vbl=%s", fn)) $fatal(1, "+vbl= がない");
        vfile = $fopen(fn, "r");
        if (cfile == 0 || ffile == 0 || vfile == 0) $fatal(1, "記録が開けない");
        for (i = 0; i < 65536; i = i + 1) begin
            ram0[i] = 8'h00;
            ram1[i] = 8'h00;
        end
        if ($value$plusargs("ram0=%s", fn)) $readmemh(fn, ram0);
        if ($value$plusargs("ram=%s", fn)) $readmemh(fn, ram1);
        for (i = 0; i < 65536; i = i + 1) dut.mem[i] = ram0[i];

        rc = $fscanf(cfile, "%s %d", tag, tmp);
        if (rc != 2 || tag != "V" || tmp != 1) fail(E_LINE);
        rc = $fscanf(ffile, "%s %d", tag, tmp);
        if (rc != 2 || tag != "V" || tmp != 1) fail(E_LINE);
        rc = $fscanf(vfile, "%s %d", tag, tmp);
        if (rc != 2 || tag != "V" || tmp != 1) fail(E_LINE);
        if (errors != 0) done = 1'b1;
        cpu_next;
        fab_next;
        vbl_next;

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
                    n_rst = n_rst + 1;
                end else if (c_tag == "P") begin
                    if (n_pr == 8) fail(E_LINE);
                    else begin
                        pr_due[n_pr] = c_due;
                        pr_mask[n_pr] = c_data[1:0];
                        n_pr = n_pr + 1;
                        n_prst = n_prst + 1;
                    end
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
                    op_l = op_berr ? c_n : 4 + c_n;
                    op_end = 6 * (op_at + op_l - 1) + 3;
                    n_cpu = n_cpu + 1;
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
                sel = op_addr[23:16] == 8'h24;
                udsn = !((op_rd || e >= 6 * (op_at + 2) + 1) && op_ds[1]);
                ldsn = !((op_rd || e >= 6 * (op_at + 2) + 1) && op_ds[0]);
            end else begin
                asn = 1'b1; udsn = 1'b1; ldsn = 1'b1; rw = 1'b1; sel = 1'b0;
            end
            // PORT_RESET
            mr6 = 1'b0; mr7 = 1'b0;
            for (i = 0; i < n_pr; i = i + 1)
                if (e == 12 * pr_due[i]) begin
                    mr6 = mr6 | pr_mask[i][0];
                    mr7 = mr7 | pr_mask[i][1];
                    pr_due[i] = -1;
                end
            while (n_pr > 0 && pr_due[0] < 0) begin
                for (i = 0; i + 1 < n_pr; i = i + 1) begin
                    pr_due[i] = pr_due[i + 1];
                    pr_mask[i] = pr_mask[i + 1];
                end
                n_pr = n_pr - 1;
            end
            // VBLANK（縁 ⌈t/315⌉＋2 で変わった値が、その次の周期から見える）
            while (b_more && e - 1 >= b_edge) begin
                vblank = b_lvl[0];
                if (dbg_from >= 0) $display("dbg VBLANK %0d（時刻 %0d）を縁 %0d から", b_lvl, b_time, e);
                if (b_lvl[0]) n_vb = n_vb + 1;
                if (b_time % 3780 == 0) n_vb_edge = n_vb_edge + 1;
                vbl_next;
            end
            // Fabric
            wr6 = 1'b0; rd7 = 1'b0;
            if (f_more && e == 12 * (f_slot + 1)) begin
                if (f_port == 6 && f_rw == 0) begin
                    wr6 = 1'b1;
                    fd = f_data;
                    n_fw = n_fw + 1;
                end else if (f_port == 7 && f_rw == 1) begin
                    rd7 = 1'b1;
                    n_fr = n_fr + 1;
                end else fail(E_LINE);
            end else if (f_more && e > 12 * (f_slot + 1)) begin
                fail(E_LINE);
                done = 1'b1;
            end
            #4;

            // ---------------- 縁 e で取る値
            if (rd7 && fd_q !== f_data) begin
                fail(E_FREAD);
                if (errors <= 10) $display("  スロット %0d：FPGA %02X、記録 %02X", f_slot, fd_q, f_data);
            end
            if (wr6 || rd7) fab_next;
            // 68000：DTACK と読む値
            if (op_v && e >= 6 * (op_at + 2) + 3 && (e - 3) % 6 == 0) begin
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
            // 記録の終わりのスロット（q1 の縁の後）
            if (z_have && e == 12 * z_slot + 5) begin
                if (dut.wptr !== z_w || dut.rptr !== z_r || dut.ovr !== z_ovr[0] || dut.und !== z_und[0] ||
                    dut.sync !== z_sync[0] || dut.rsync !== z_rsync[0] || dut.hold !== z_hold[0]) begin
                    fail(E_STATE);
                    $display("  FPGA W %04X R %04X OVR %0d UND %0d SYNC %0d RSYNC %0d HOLD %0d", dut.wptr, dut.rptr,
                             dut.ovr, dut.und, dut.sync, dut.rsync, dut.hold);
                    $display("  記録 W %04X R %04X OVR %0d UND %0d SYNC %0d RSYNC %0d HOLD %0d", z_w, z_r, z_ovr,
                             z_und, z_sync, z_rsync, z_hold);
                end
                done = 1'b1;
            end
            if (errors > 10) done = 1'b1;
            if (e / 12 >= dbg_from && e / 12 <= dbg_to && e % 12 == 4)
                $display("dbg スロット %0d：W %04X R %04X OVR %0d UND %0d SYNC %0d RSYNC %0d HOLD %0d vblank %0d vb_due %0d",
                         e / 12, dut.wptr, dut.rptr, dut.ovr, dut.und, dut.sync, dut.rsync, dut.hold, vblank,
                         dut.vb_due);

            clk = 1'b1;
            #5;
            clk = 1'b0;
            #1;
            e = e + 1;
        end
        if (c_more || b_more) begin
            fail(E_LINE);
            $display("  記録の終わりより後に 68000 か VBLANK の行が残っている");
        end
        for (i = 0; i < 65536; i = i + 1)
            if (dut.mem[i] !== ram1[i]) begin
                bad = bad + 1;
                if (bad <= 5) $display("ERROR 終わりの RAM の番地 %04X：FPGA %02X、記録 %02X", i, dut.mem[i], ram1[i]);
            end
        errors = errors + bad;
        $display("cpu %0d, port resets %0d, resets %0d, fabric writes %0d, reads %0d, vblank rises %0d (on the slot edge %0d)",
                 n_cpu, n_prst, n_rst, n_fw, n_fr, n_vb, n_vb_edge);
        if (errors == 0)
            $display("RESULT PASS cpu=%0d fabric=%0d vblank=%0d", n_cpu, n_fw + n_fr, n_vb);
        else
            $display("RESULT FAIL errors=%0d", errors);
        $finish;
    end
endmodule

`default_nettype wire
