// B 基板の Temporal RAM の部の試験台（DR-173）。エミュレータの記録（emulator/crates/board/tests/bports_trace.rs の頭の
// 注の形式）を読み、68000、Data Fabric（TIM、OP、STB1、U56・IL、PRST）、映像の VBLANK の代わりをして bwin と tboard を
// 動かし、出てきたものを記録と比べる。
//
//   vvp tb_temporal.vvp +cpu=<名前>.bcpu +fab=<名前>.bfab +vbl=<名前>.bvbl +ram0=<名前>.tram0.hex
//       +ram=<名前>.tram.hex [+seed=<数>]
//
// - 時刻：16 MHz の縁 n は OFF＋62.5n ns（core の時刻 x は OFF＋x×62.5/945）。スロット s の q0 は縁 4s。
// - TIM：縁 n の 1 ns 後に、位相 PH1・PH0 を n mod 4、WPHN を「n mod 4 が 3 でない」、SCLK を「n mod 4 が 0」にする
//   （fabric.md §03。縁で見る PH は q0 の縁で 3、q2 の縁で 1）。
// - 電源投入：RESN と 68000 の RESET を縁 8 まで Low（PRST は RESN の間 RST6N・RST7N も Low）。
// - Fabric（.bfab）：スロット a の port 6・7 のアクセスで、OP の bit 0（OPP0）を q0(a)＋5 に出す（port 7 なら 1。
//   アクセスのないスロットは乱数）。書込みは FD の下位を SRAM のデータに q2(a)＋20 から q0(a+1)＋60 まで出し、T6WN を
//   q2(a)＋30 から q0(a+1)＋30 まで Low。読出しは T7RN を q0(a)＋57 から q0(a+1)＋57 まで Low にし、IL が取る
//   q0(a+1) の 0.5 ns 前の SRAM のデータを記録の値と比べる（fabric.md の STB1・IL の時刻。STB1 は B 品。DR-175）。
// - PRST（.bcpu の P）：書込みの信号の間 Low（S4 の縁の 5〜135 ns 後から、q1(due−1) の 40 ns 後まで。due＝c＋2。
//   fabric.md「CPU のバスサイクル」）。
// - 68000（.bcpu の C）：tb_video.v と同じ時刻で出す（S0 は縁 2at。AS・UDS・LDS は B 基板に届く時刻で、S2・S4 の縁の
//   26〜81 ns 後）。A 基板の 74LS138 の出力 4（Y4N）は AS と番地から 63 ns 遅れて作る。RESET 命令（R）は、124 クロックの
//   間 RESET の線を下げる。
// - VBLANK（.bvbl）：記録の時刻に変える。エミュレータはスロットの終わりの縁の時刻までの変化をそのスロットのものと
//   するので、SCLK の縁（q0＋1 ns）の直前 1.5 ns の中の変化は SCLK の 1 ns 後にずらす（bports.md §09 の [P]）。
// - 比べること：68000 の読出しの値（S7 の立下り）、DTACK の待ちとバスエラーのサイクルで DTACK が出ないこと、
//   IODTKN と BD が x にならないこと、port 7 で読んだ値、記録の終わりのスロットの頭の W・R・OVERRUN・UNDERRUN・SYNC・
//   RSYNC・HOLD、終わりの SRAM の中身、SRAM の時間（書込みの間の番地と /OE）。
//
// 最初の食い違いから 10 件まで出し、終わりに RESULT PASS か RESULT FAIL を 1 行出す。

`timescale 1ns / 1ps
`default_nettype none

module tb_temporal;
    localparam real OFF = 1000.0;
    localparam real U = 62.5 / 945.0;

    function real T(input real n);
        T = OFF + 62.5 * n;
    endfunction
    function real tc(input real x);
        tc = OFF + x * U;
    endfunction
    task automatic wait_until(input real t);
        if (t > $realtime) #(t - $realtime);
    endtask

    // ---------------------------------------------------------------- 食い違い
    integer errors = 0;
    localparam E_WAITS = 1, E_NOT_DTACK = 2, E_BERR_DTACK = 3, E_READ = 4, E_OC = 5, E_ORDER = 6, E_LINE = 7,
               E_FREAD = 8, E_STATE = 9, E_RAM = 10, E_SRAM = 11, E_BUS = 12, E_OPEN = 13;
    task automatic fail(input integer code);
        begin
            errors = errors + 1;
            if (errors <= 10) begin
                case (code)
                    E_WAITS: $write("ERROR DTACK の待ちが違う");
                    E_NOT_DTACK: $write("ERROR DTACK が出ない");
                    E_BERR_DTACK: $write("ERROR バスエラーのサイクルで DTACK が出た");
                    E_READ: $write("ERROR 68000 が読んだ値が違う");
                    E_OC: $write("ERROR IODTKN が x");
                    E_ORDER: $write("ERROR 記録のサイクルが、前のサイクルの終わりより前に始まる");
                    E_LINE: $write("ERROR 記録の行が読めない");
                    E_FREAD: $write("ERROR port 7 で読んだ値が違う");
                    E_STATE: $write("ERROR 終わりの状態が違う");
                    E_RAM: $write("ERROR 終わりの SRAM の中身が違う");
                    E_SRAM: $write("ERROR SRAM の時間");
                    E_BUS: $write("ERROR BD が x（出し手が重なる）");
                    E_OPEN: $write("ERROR ファイルを開けない");
                    default: $write("ERROR %0d", code);
                endcase
                $display("（%0.1f ns）", $realtime);
            end
        end
    endtask

    // ---------------------------------------------------------------- クロックと TIM
    reg c16 = 1'b0, ph1 = 1'b1, ph0 = 1'b1, wphn = 1'b0, sclk = 1'b0;
    reg finished = 1'b0;
    initial begin : gen_c16
        integer n;
        for (n = 0; !finished; n = n + 1) begin
            wait_until(T(n));
            c16 = 1'b1;
            #1.0;
            ph1 = (n % 4) >= 2;
            ph0 = n % 2;
            wphn = (n % 4) != 3;
            sclk = (n % 4) == 0;
            wait_until(T(n) + 31.25);
            c16 = 1'b0;
        end
    end

    // ---------------------------------------------------------------- 回路
    reg asn = 1'b1, udsn = 1'b1, ldsn = 1'b1, rw = 1'b1;
    reg [23:1] a = 23'h000000;
    reg [15:0] dout = 16'h0000;
    reg dout_en = 1'b0;
    wire [15:0] bd;
    assign bd = dout_en ? dout : 16'hzzzz;
    tri1 iodtkn;
    reg y4n = 1'b1;
    always @(asn or a) y4n <= #63.0 ~(~asn & (a[23:16] == 8'h24) & (a[15:12] == 4'h0));
    reg resn = 1'b0, rstn = 1'b0, pr6 = 1'b0, pr7 = 1'b0, vblank = 1'b0;
    wire rst6n = resn & ~pr6;
    wire rst7n = resn & ~pr7;
    reg opp0 = 1'b0, t6wn = 1'b1, t7rn = 1'b1;
    reg [7:0] sdo = 8'h00;
    reg sd_en = 1'b0;
    wire [7:0] sd;
    assign sd = sd_en ? sdo : 8'hzz;
    wire [7:0] wsn;
    wire rtwn, rtrn, rtcn, rtdn, ran, rddn, ovrn, undn;

    bwin uw (.c16(c16), .ph1(ph1), .ph0(ph0), .asn(asn), .udsn(udsn), .ldsn(ldsn), .rw(rw), .a(a[11:1]), .y3n(1'b1),
             .y4n(y4n), .doc(1'b0), .unda(1'b0), .half(1'b0), .vcks(1'b0), .unddn(1'b1), .ovrn(ovrn), .undn(undn),
             .iodtkn(iodtkn), .wsn(wsn), .rtwn(rtwn), .rtrn(rtrn), .rtcn(rtcn), .rtdn(rtdn), .ran(ran), .rddn(rddn),
             .bd(bd));
    tboard ut (.c16(c16), .wphn(wphn), .sclk(sclk), .ph0(ph0), .opp0(opp0), .t6wn(t6wn), .t7rn(t7rn), .sd(sd),
               .resn(resn), .rstn(rstn), .rst6n(rst6n), .rst7n(rst7n), .vblank(vblank), .twn(wsn[2]), .trn(wsn[3]),
               .tcn(wsn[7]), .rtwn(rtwn), .rtrn(rtrn), .rtcn(rtcn), .rtdn(rtdn), .bd(bd), .ovrn(ovrn), .undn(undn));

    integer seed = 1;
    integer cfile = 0, ffile = 0, vfile = 0;
    reg opened = 1'b0;      // 記録を開き、SRAM の初めの中身を置いた

    // ---------------------------------------------------------------- 68000（.bcpu）
    reg [8 * 4:1] ctag;
    integer crc;
    integer v_at, v_ds, v_rw, v_n;
    reg [23:0] v_addr;
    reg [8 * 2:1] v_kind;
    reg [15:0] v_data;
    integer ncyc = 0, n_rd = 0, n_wr = 0, n_berr = 0, n_rst = 0, n_prst = 0;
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
            das = 26.0 + ({$random(seed)} % 56);
            dds = 26.0 + ({$random(seed)} % 56);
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
            // 立下りの縁ごとに DTACK を見る（バスエラーは記録のサイクルの長さの間、出ないこと）
            done = 1'b0;
            k = 0;
            while (!done) begin
                f = e0 + 5 + 2 * k;
                wait_until(T(f) - 1.0);
                if (iodtkn === 1'bx) fail(E_OC);
                dt = (iodtkn === 1'b0);
                if (v_kind == "B") begin
                    if (dt) begin
                        fail(E_BERR_DTACK);
                        if (errors <= 10) $display("  at %0d、番地 %06X、立下り %0d", v_at, v_addr, k);
                        done = 1'b1;
                    end else if (f + 2 >= e0 + 2 * v_n - 1) done = 1'b1;
                end else if (dt) begin
                    done = 1'b1;
                    if (k != v_n) begin
                        fail(E_WAITS);
                        if (errors <= 10)
                            $display("  at %0d、番地 %06X、RW %0d：回路の待ち %0d、記録 %0d", v_at, v_addr, v_rw, k, v_n);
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
                got = bd;
                if (^got === 1'bx) begin
                    fail(E_BUS);
                    if (errors <= 10) $display("  at %0d、番地 %06X：%04X", v_at, v_addr, got);
                end else if (got != v_data) begin
                    fail(E_READ);
                    if (errors <= 10) $display("  at %0d、番地 %06X：回路 %04X、記録 %04X", v_at, v_addr, got, v_data);
                end
                n_rd = n_rd + 1;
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
            next_s0 = (v_kind == "B") ? e0 + 2 * v_n : f + 3;
            if (v_kind == "B") n_berr = n_berr + 1;
            else if (!v_rw) n_wr = n_wr + 1;
        end
    endtask

    // PRST：書込みの信号の間 Low（別の流れ）
    integer p_at, p_due;
    reg [1:0] p_mask;
    event prst_ev;
    always @(prst_ev) begin : prst
        integer due;
        reg [1:0] m;
        due = p_due;
        m = p_mask;
        wait_until(T(2 * p_at + 4) + 5.0 + ({$random(seed)} % 131));
        pr6 = m[0];
        pr7 = m[1];
        wait_until(T(4 * (due - 1) + 1) + 40.0);
        pr6 = 1'b0;
        pr7 = 1'b0;
    end

    initial begin : cpu
        integer at, tmp;
        wait_until(T(8) + 5.0);
        crc = $fscanf(cfile, "%s %d", ctag, tmp);
        if (crc != 2 || ctag != "V" || tmp != 1) begin
            fail(E_LINE);
            crc = 0;
        end else crc = $fscanf(cfile, "%s", ctag);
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
            end else if (ctag == "P") begin
                crc = $fscanf(cfile, "%d %d %h", p_at, p_due, p_mask);
                if (crc != 3) begin
                    fail(E_LINE);
                    crc = 0;
                end else begin
                    if (2 * p_at < next_s0) fail(E_ORDER);
                    -> prst_ev;
                    next_s0 = 2 * p_at + 8;
                    n_prst = n_prst + 1;
                end
            end else if (ctag == "R") begin
                crc = $fscanf(cfile, "%d", at);
                if (crc != 1) fail(E_LINE);
                else begin
                    if (2 * at < next_s0) fail(E_ORDER);
                    wait_until(T(2 * at) + 20.0);
                    rstn = 1'b0;
                    wait_until(T(2 * (at + 124)) + 20.0);
                    rstn = 1'b1;
                    next_s0 = 2 * (at + 124);
                    n_rst = n_rst + 1;
                end
            end else begin
                fail(E_LINE);
                crc = 0;
            end
            if (crc != 0) crc = $fscanf(cfile, "%s", ctag);
        end
        cpu_done = 1'b1;
    end

    // ---------------------------------------------------------------- VBLANK（.bvbl）
    reg vbl_done = 1'b0;
    integer n_vb = 0, n_vb_near = 0;
    initial begin : vbl
        reg [8 * 4:1] tag;
        integer rc, tmp, lvl, s;
        real t, x;
        wait (opened === 1'b1);
        rc = $fscanf(vfile, "%s %d", tag, tmp);
        if (rc != 2 || tag != "V" || tmp != 1) begin
            fail(E_LINE);
            rc = 0;
        end else rc = $fscanf(vfile, "%s", tag);
        while (rc == 1 && errors <= 10) begin
            rc = $fscanf(vfile, "%f %d", x, lvl);
            if (rc != 2 || tag != "B") begin
                fail(E_LINE);
                rc = 0;
            end else begin
                t = tc(x);
                s = $rtoi($floor((t - OFF) / 250.0));
                if (t > T(4 * s) && t <= T(4 * s) + 1.5) begin
                    t = T(4 * s) + 2.0;
                    n_vb_near = n_vb_near + 1;
                end
                wait_until(t);
                vblank = lvl[0];
                if (lvl[0]) n_vb = n_vb + 1;
                rc = $fscanf(vfile, "%s", tag);
            end
        end
        vbl_done = 1'b1;
    end

    // ---------------------------------------------------------------- Fabric（.bfab）
    reg fab_done = 1'b0;
    integer n_fw = 0, n_fr = 0;
    // 次の行を読む（F なら have、Z なら z_slot。読めなければ stop）
    reg [8 * 4:1] ftag;
    integer frc, f_slot, f_port, f_rw, z_slot = -1;
    reg [7:0] f_data;
    reg have = 1'b0, stop = 1'b0;
    reg [15:0] z_w, z_r;
    integer z_ovr, z_und, z_sync, z_rsync, z_hold;
    task fab_next;
        begin
            have = 1'b0;
            frc = $fscanf(ffile, "%s", ftag);
            if (frc == 1 && ftag == "F") begin
                frc = $fscanf(ffile, "%d %d %d %h", f_slot, f_port, f_rw, f_data);
                have = (frc == 4);
                if (!have) stop = 1'b1;
            end else if (frc == 1 && ftag == "Z") begin
                frc = $fscanf(ffile, "%d %h %h %d %d %d %d %d", z_slot, z_w, z_r, z_ovr, z_und, z_sync, z_rsync, z_hold);
                if (frc != 8) stop = 1'b1;
            end else stop = 1'b1;
            if (stop) fail(E_LINE);
        end
    endtask

    initial begin : fab
        integer tmp, s;
        reg [7:0] r_want;
        reg rd, wr, prev_rd, prev_wr;
        wait (opened === 1'b1);
        frc = $fscanf(ffile, "%s %d", ftag, tmp);
        if (frc != 2 || ftag != "V" || tmp != 1) begin
            fail(E_LINE);
            stop = 1'b1;
        end else fab_next;
        prev_rd = 1'b0;
        prev_wr = 1'b0;
        r_want = 8'h00;
        for (s = 0; !stop && errors <= 10; s = s + 1) begin
            rd = have && f_slot == s && f_rw == 1;
            wr = have && f_slot == s && f_rw == 0;
            if (have && f_slot < s) begin
                fail(E_LINE);
                stop = 1'b1;
            end
            // IL が前のスロットの読出しを取る
            wait_until(T(4 * s) - 0.5);
            if (prev_rd) begin
                if (sd !== r_want) begin
                    fail(E_FREAD);
                    if (errors <= 10) $display("  スロット %0d：回路 %02X、記録 %02X", s - 1, sd, r_want);
                end
                n_fr = n_fr + 1;
            end
            if (s == z_slot) begin
                // 記録の終わりのスロットの頭（q0 の縁の後）の状態
                wait_until(T(4 * s) + 0.5);
                if (ut.w !== z_w || ut.r !== z_r || ovrn !== !z_ovr[0] || undn !== !z_und[0] || ut.sync !== z_sync[0]
                    || ut.rsync !== z_rsync[0] || ut.hold !== z_hold[0]) begin
                    fail(E_STATE);
                    $display("  回路 W %04X R %04X OVR %0d UND %0d SYNC %0d RSYNC %0d HOLD %0d", ut.w, ut.r, !ovrn,
                             !undn, ut.sync, ut.rsync, ut.hold);
                    $display("  記録 W %04X R %04X OVR %0d UND %0d SYNC %0d RSYNC %0d HOLD %0d", z_w, z_r, z_ovr,
                             z_und, z_sync, z_rsync, z_hold);
                end
                stop = 1'b1;
            end else begin
                wait_until(T(4 * s) + 5.0);
                opp0 = rd ? 1'b1 : wr ? 1'b0 : $random(seed);
                if (prev_wr) begin
                    wait_until(T(4 * s) + 30.0);
                    t6wn = 1'b1;
                end
                wait_until(T(4 * s) + 57.0);
                t7rn = ~rd;
                if (prev_wr) begin
                    wait_until(T(4 * s) + 60.0);
                    sd_en = 1'b0;
                end
                if (wr) begin
                    wait_until(T(4 * s + 2) + 20.0);
                    sdo = f_data;
                    sd_en = 1'b1;
                    wait_until(T(4 * s + 2) + 30.0);
                    t6wn = 1'b0;
                    n_fw = n_fw + 1;
                end
                prev_rd = rd;
                prev_wr = wr;
                if (rd) r_want = f_data;
                if (rd || wr) fab_next;
            end
        end
        fab_done = 1'b1;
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
    reg [7:0] ram0 [0:65535];
    reg [7:0] ram1 [0:65535];
    integer i, tmp, bad = 0, se;
    initial begin
        if ($value$plusargs("cpu=%s", fname)) cfile = $fopen(fname, "r");
        if ($value$plusargs("fab=%s", fname)) ffile = $fopen(fname, "r");
        if ($value$plusargs("vbl=%s", fname)) vfile = $fopen(fname, "r");
        if (cfile == 0 || ffile == 0 || vfile == 0) begin
            $display("RESULT FAIL 記録を開けない");
            $finish;
        end
        if ($value$plusargs("seed=%d", tmp)) seed = tmp;
        for (i = 0; i < 65536; i = i + 1) begin
            ram0[i] = 8'h00;
            ram1[i] = 8'h00;
        end
        if ($value$plusargs("ram0=%s", fname)) $readmemh(fname, ram0);
        if ($value$plusargs("ram=%s", fname)) $readmemh(fname, ram1);
        for (i = 0; i < 65536; i = i + 1) ut.ram_poke(i, ram0[i]);
        opened = 1'b1;
        // 電源投入
        wait_until(T(8) + 5.0);
        resn = 1'b1;
        rstn = 1'b1;

        wait (cpu_done === 1'b1 && vbl_done === 1'b1 && fab_done === 1'b1);
        se = ut.ram_errors(0);
        if (se != 0) begin
            errors = errors + se;
            $display("ERROR SRAM の時間の食い違い %0d", se);
        end
        for (i = 0; i < 65536; i = i + 1)
            if (ut.ram_peek(i) !== ram1[i]) begin
                bad = bad + 1;
                if (bad <= 5) $display("ERROR 終わりの SRAM の番地 %04X：回路 %02X、記録 %02X", i, ut.ram_peek(i), ram1[i]);
            end
        errors = errors + bad;
        finished = 1'b1;
        $display("cpu %0d (reads %0d, writes %0d, bus errors %0d), port resets %0d, resets %0d", ncyc, n_rd, n_wr,
                 n_berr, n_prst, n_rst);
        $display("fabric writes %0d, reads %0d, vblank rises %0d (near the edge %0d)", n_fw, n_fr, n_vb, n_vb_near);
        if (errors == 0)
            $display("RESULT PASS cpu=%0d fabric=%0d vblank=%0d", ncyc, n_fw + n_fr, n_vb);
        else
            $display("RESULT FAIL errors=%0d", errors);
        $finish;
    end
endmodule

`default_nettype wire
