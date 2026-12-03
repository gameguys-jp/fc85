// B 基板の ADPCM・本体 DAC・音声クロックの部の試験台（DR-174）。エミュレータの記録（emulator/crates/board/tests/
// audio_trace.rs の頭の注の形式）を読み、68000、Data Fabric（TIM、STB1、PRST、AUDIO_N の書込みの信号）、MSM5205 の
// V̄C̄K̄、音声クロックの入力の代わりをして bwin と aboard を動かし、出てきたものを記録と比べる。
//
//   vvp tb_audio.vvp +cpu=<名前>.acpu +fab=<名前>.afab +vck=<名前>.avck +st=<名前>.ast [+seed=<数>]
//
// - 時刻：16 MHz の縁 n は OFF＋62.5n ns（core の時刻 x は OFF＋x×62.5/945）。縁 −24 から回し、RESN と 68000 の
//   RESET は縁 −1 の後まで Low（エミュレータの時刻 0 の電源投入の状態に、回路を先に合わせておく）。
// - TIM：縁 n の 15.01 ns 後（core の 227。エミュレータの TAU3・DAC_SIGMA と同じ）に、PH1・PH0 を n mod 4、WPHN を
//   「n mod 4 が 3 でない」にする。PH0↑ は q1＋15・q3＋15 で、74S175 がここで取る。
// - 音声クロックの入力 ACLK：エミュレータと同じく core の時刻 k×周期（k≧0）に立ち上げる。電源投入の間も k＜0 で回す。
//   MSM5205 の V̄C̄K̄：記録の時刻。どちらも、PH0↑ の前後 0.5 ns に入った縁は、エミュレータの規則（PH0↑ の時刻ちょうどは
//   その前に数える）の側へ 0.5 ns ずらす（bports.md §09 の同期化の [V]。数を出す）。
// - Fabric（.afab）：port 5・2 の書込みは、STB1 の SI5・SID を q3(a)＋30 から q0(a+1)＋30 まで High、FD を q2(a)＋20
//   から q0(a+1)＋60 まで出す（fabric.md。STB1 は B 品。DR-175）。
// - PRST（.acpu の P）：書込みの信号の間 Low（S4 の縁の 5〜135 ns 後から、q1(due−1) の 40 ns 後まで）。
// - AUDIO_N（N）：WAUDN を S4 の縁の 5〜135 ns 後から、q0(due) の 1.5 ns 前まで Low にし、その間 ID に値を出す。
//   書込みの信号の終わりは q1(c+1) の後から q0(c+2) の 1.5 ns 前までのどこかで（bports.md §04）、エミュレータは c＋2 の
//   頭から効かせるので、その範囲のいちばん後にした。間の ACLK の縁より後にする。
// - 68000（C、R）：tb_temporal.v と同じ。ADPCM の窓は A 基板の 74LS138 の出力 3（Y3N）。
// - 比べること：68000 の読出しの値と DTACK の待ち（バスエラーのサイクルで出さないこと）、スロット s ごとに q1(s+1) の
//   15 ns 後の状態（.ast の S：74S169 の数、FIFO の語の数と Q、UNDERRUN、SEC、もう片方のニブル、MSM5205 の D、CTRL、
//   半分空きの割込み、本体 DAC の語。G の間は比べない）、K の区間の終わりの拍の数の累計と TRIGGER 3、終わりの N の
//   レジスタと FIFO の中身。
//
// 最初の食い違いから 10 件まで出し、終わりに RESULT PASS か RESULT FAIL を 1 行出す。

`timescale 1ns / 1ps
`default_nettype none

module tb_audio;
    localparam real OFF = 3000.0;
    localparam real U = 62.5 / 945.0;
    localparam real TIM = 227.0 * 62.5 / 945.0;

    function real T(input real n);
        T = OFF + 62.5 * n;
    endfunction
    function real tc(input real x);
        tc = OFF + x * U;
    endfunction
    task automatic wait_until(input real t);
        if (t > $realtime) #(t - $realtime);
    endtask

    // PH0↑ の前後 0.5 ns の縁を、エミュレータの規則の側へずらす
    integer n_near = 0;
    function real unnear(input real t);
        real ph;
        integer j;
        begin
            j = $rtoi($floor((t - OFF - 62.5 - TIM) / 125.0 + 0.5));
            ph = OFF + 62.5 + 125.0 * j + TIM;
            unnear = t;
            if (t > ph - 0.5 && t <= ph) unnear = ph - 0.5;
            else if (t > ph && t < ph + 0.5) unnear = ph + 0.5;
        end
    endfunction

    // ---------------------------------------------------------------- 食い違い
    integer errors = 0;
    localparam E_WAITS = 1, E_NOT_DTACK = 2, E_BERR_DTACK = 3, E_READ = 4, E_OC = 5, E_ORDER = 6, E_LINE = 7,
               E_STATE = 8, E_BEAT = 9, E_END = 10, E_BUS = 11, E_FIFO = 12;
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
                    E_STATE: $write("ERROR スロットの終わりの状態が違う");
                    E_BEAT: $write("ERROR 拍の数か TRIGGER 3 が違う");
                    E_END: $write("ERROR 終わりの状態が違う");
                    E_BUS: $write("ERROR BD が x（出し手が重なる）");
                    E_FIFO: $write("ERROR 67401 の幅の組の語の数がそろわない");
                    default: $write("ERROR %0d", code);
                endcase
                $display("（%0.1f ns）", $realtime);
            end
        end
    endtask

    // ---------------------------------------------------------------- クロックと TIM
    reg c16 = 1'b0, ph1 = 1'b1, ph0 = 1'b1, wphn = 1'b0;
    reg finished = 1'b0;
    initial begin : gen_c16
        integer n;
        for (n = -24; !finished; n = n + 1) begin
            wait_until(T(n));
            c16 = 1'b1;
            wait_until(T(n) + TIM);
            ph1 = ((n + 400) % 4) >= 2;
            ph0 = (n + 400) % 2;
            wphn = ((n + 400) % 4) != 3;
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
    reg y3n = 1'b1;
    always @(asn or a) y3n <= #63.0 ~(~asn & (a[23:16] == 8'h23) & (a[15:12] == 4'h0));
    reg resn = 1'b0, rstn = 1'b0, pr5 = 1'b0, pr2 = 1'b0;
    wire rst5n = resn & ~pr5;
    wire rst2n = resn & ~pr2;
    reg si5 = 1'b0, sid = 1'b0, fd_en = 1'b0, waudn = 1'b1, aclk = 1'b0, vck = 1'b1;
    reg [15:0] fdo = 16'h0000;
    wire [15:0] fd = fd_en ? fdo : 16'h0000;
    reg [11:0] id = 12'h000;
    wire [7:0] wsn;
    wire rtwn, rtrn, rtcn, rtdn, ran, rddn, unda, half, vcks, unddn, irq3n, trg3;

    bwin uw (.c16(c16), .ph1(ph1), .ph0(ph0), .asn(asn), .udsn(udsn), .ldsn(ldsn), .rw(rw), .a(a[11:1]), .y3n(y3n),
             .y4n(1'b1), .doc(1'b0), .unda(unda), .half(half), .vcks(vcks), .unddn(unddn), .ovrn(1'b1),
             .undn(1'b1), .iodtkn(iodtkn), .wsn(wsn), .rtwn(rtwn), .rtrn(rtrn), .rtcn(rtcn), .rtdn(rtdn), .ran(ran),
             .rddn(rddn), .bd(bd));
    aboard ua (.c16(c16), .aclk(aclk), .ph1(ph1), .ph0(ph0), .wphn(wphn), .vck(vck), .si5(si5), .sid(sid),
               .fd(fd), .resn(resn), .rstn(rstn), .rst5n(rst5n), .rst2n(rst2n), .waudn(waudn), .id(id), .doc(1'b0),
               .actn(wsn[0]), .astn(wsn[1]), .dcn(wsn[4]), .dsn(wsn[5]), .ddn(wsn[6]), .ran(ran), .rddn(rddn),
               .a4(a[4]), .a1(a[1]), .unda(unda), .half(half), .vcks(vcks), .unddn(unddn), .irq3n(irq3n),
               .trg3(trg3), .bd(bd));

    integer seed = 1;
    integer cfile = 0, ffile = 0, vfile = 0, sfile = 0;
    reg opened = 1'b0;
    reg [63:0] aper = 64'd1890;        // 音声クロックの入力の周期（core）

    // ---------------------------------------------------------------- 68000（.acpu）
    reg [8 * 4:1] ctag;
    integer crc;
    integer v_at, v_ds, v_rw, v_n;
    reg [23:0] v_addr;
    reg [8 * 2:1] v_kind;
    reg [15:0] v_data;
    integer ncyc = 0, n_rd = 0, n_wr = 0, n_berr = 0, n_rst = 0, n_prst = 0, n_aud = 0;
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
            wait_until(T(e0) + 40.0);
            a = v_addr[23:1];
            rw = 1'b1;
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
            if (!v_rw) begin
                wait_until(T(e0 + 3) + 10.0);
                dout = v_data;
                dout_en = 1'b1;
                wait_until(T(e0 + 4) + dds);
                udsn = ~v_ds[1];
                ldsn = ~v_ds[0];
            end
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

    // PRST：書込みの信号の間 Low（別の流れ。前の信号が終わるまで、次を始めない）
    integer p_at, p_due;
    reg [1:0] p_mask;
    reg p_busy = 1'b0;
    event prst_ev;
    always @(prst_ev) begin : prst
        integer due;
        reg [1:0] m;
        due = p_due;
        m = p_mask;
        wait_until(T(2 * p_at + 4) + 5.0 + ({$random(seed)} % 131));
        pr5 = m[1];
        pr2 = m[0];
        wait_until(T(4 * (due - 1) + 1) + 40.0);
        pr5 = 1'b0;
        pr2 = 1'b0;
        p_busy = 1'b0;
    end

    // AUDIO_N：WAUDN の L と ID
    integer w_at, w_due;
    reg [11:0] w_val;
    reg w_busy = 1'b0;
    event aud_ev;
    integer n_aud_near = 0;
    always @(aud_ev) begin : aud
        integer due;
        reg [11:0] v;
        real w, e;
        reg [63:0] k;
        due = w_due;
        v = w_val;
        wait_until(T(2 * w_at + 4) + 5.0 + ({$random(seed)} % 131));
        id = v;
        waudn = 1'b0;
        // 終わり：q0(due) の 1.5 ns 前。その前に ACLK の縁があれば、その後（ACLK の縁は core の k×周期）
        w = T(4 * due) - 1.5;
        k = (64'd3780 * due - 1) / aper;          // q0(due) より前の最後の縁
        e = unnear(tc($itor(k * aper)));
        if (e >= w && e < T(4 * due)) begin
            w = e + 0.05;
            n_aud_near = n_aud_near + 1;
        end
        wait_until(w);
        waudn = 1'b1;
        #5.0;
        id = 12'h000;
        w_busy = 1'b0;
    end

    initial begin : cpu
        integer at, tmp;
        wait (opened === 1'b1);
        wait_until(T(0));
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
                    wait (p_busy === 1'b0);
                    p_busy = 1'b1;
                    -> prst_ev;
                    next_s0 = 2 * p_at + 8;
                    n_prst = n_prst + 1;
                    #0.001;
                end
            end else if (ctag == "N") begin
                crc = $fscanf(cfile, "%d %d %h", w_at, w_due, w_val);
                if (crc != 3) begin
                    fail(E_LINE);
                    crc = 0;
                end else begin
                    if (2 * w_at < next_s0) fail(E_ORDER);
                    wait (w_busy === 1'b0);
                    w_busy = 1'b1;
                    -> aud_ev;
                    next_s0 = 2 * w_at + 8;
                    n_aud = n_aud + 1;
                    // WAUDN の流れが値を取ってから、次の行を読む
                    #0.001;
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

    // ---------------------------------------------------------------- V̄C̄K̄ と ACLK（.avck）
    event aclk_go;
    reg vck_done = 1'b0;
    integer n_vck = 0;
    initial begin : vckp
        reg [8 * 4:1] tag;
        integer rc, tmp, lvl;
        real x, t;
        reg [63:0] xt;
        wait (opened === 1'b1);
        rc = $fscanf(vfile, "%s %d", tag, tmp);
        if (rc != 2 || tag != "V" || tmp != 1) fail(E_LINE);
        rc = $fscanf(vfile, "%s %d", tag, xt);
        if (rc != 2 || tag != "X") fail(E_LINE);
        rc = $fscanf(vfile, "%s %d", tag, aper);
        if (rc != 2 || tag != "A") fail(E_LINE);
        rc = $fscanf(vfile, "%s %f %d", tag, x, lvl);
        if (rc != 3 || tag != "E") fail(E_LINE);
        vck = lvl[0];
        -> aclk_go;
        rc = $fscanf(vfile, "%s", tag);
        while (rc == 1 && errors <= 10) begin
            rc = $fscanf(vfile, "%f %d", x, lvl);
            if (rc != 2 || tag != "E") begin
                fail(E_LINE);
                rc = 0;
            end else begin
                t = unnear(tc(x));
                if (t != tc(x)) n_near = n_near + 1;
                wait_until(t);
                vck = lvl[0];
                n_vck = n_vck + 1;
                rc = $fscanf(vfile, "%s", tag);
            end
        end
        vck_done = 1'b1;
    end

    // ACLK：k×周期（k は −8 から）。縁ごとに、拍（TERMN が L で来た立上り）と、その後の TRIGGER 3 を覚える
    integer a_slot = -1;             // 今のスロット（縁の core の時刻 ÷ 3780）
    integer a_cum = 0, a_cum_before = 0;
    reg a_trg = 1'b0, a_trg_before = 1'b0;
    always @(aclk_go) begin : gen_aclk
        reg [63:0] k;
        integer sl;
        real t, t0;
        reg beat;
        for (k = -64'sd8; !finished; k = k + 1) begin
            t0 = OFF + $itor($signed(k)) * $itor(aper) * U;
            t = unnear(t0);
            if (t != t0) n_near = n_near + 1;
            wait_until(t);
            beat = (ua.termn === 1'b0) && resn;
            aclk = 1'b1;
            #0.01;
            sl = ($signed(k) < 0) ? -1 : (k * aper) / 3780;
            if (sl != a_slot) begin
                a_cum_before = a_cum;
                a_trg_before = a_trg;
                a_slot = sl;
            end
            if (sl >= 0 && beat) a_cum = a_cum + 1;
            a_trg = (trg3 === 1'b1);
            wait_until(t + $itor(aper) * U / 2.0);
            aclk = 1'b0;
        end
    end

    // ---------------------------------------------------------------- Fabric（.afab）
    reg fab_done = 1'b0;
    integer n_f5 = 0, n_f2 = 0;
    initial begin : fab
        reg [8 * 4:1] tag;
        integer rc, tmp, s, port;
        reg [15:0] v;
        wait (opened === 1'b1);
        rc = $fscanf(ffile, "%s %d", tag, tmp);
        if (rc != 2 || tag != "V" || tmp != 1) begin
            fail(E_LINE);
            rc = 0;
        end else rc = $fscanf(ffile, "%s", tag);
        while (rc == 1 && errors <= 10) begin
            rc = $fscanf(ffile, "%d %d %h", s, port, v);
            if (rc != 3 || tag != "F") begin
                fail(E_LINE);
                rc = 0;
            end else begin
                wait_until(T(4 * s + 2) + 20.0);
                fdo = v;
                fd_en = 1'b1;
                wait_until(T(4 * s + 3) + 30.0);
                if (port == 5) begin
                    si5 = 1'b1;
                    n_f5 = n_f5 + 1;
                end else begin
                    sid = 1'b1;
                    n_f2 = n_f2 + 1;
                end
                wait_until(T(4 * s + 4) + 30.0);
                si5 = 1'b0;
                sid = 1'b0;
                wait_until(T(4 * s + 4) + 60.0);
                fd_en = 1'b0;
                rc = $fscanf(ffile, "%s", tag);
            end
        end
        fab_done = 1'b1;
    end

    // ---------------------------------------------------------------- スロットの状態（.ast）
    reg st_done = 1'b0;
    integer n_st = 0, n_k = 0, n_gap = 0;
    reg [8 * 4:1] stag;
    integer src, skey;               // 先読みした行と、その行のスロット
    integer s_a, s_b;
    reg [63:0] l_a;
    integer e_cum = 0;
    // S の値
    reg have = 1'b0;
    reg [7:0] x_c5, x_ctrl, x_c2;
    integer x_l5, x_l2, x_u5, x_sec, x_irq, x_u2, x_dir;
    reg [15:0] x_p5, x_p2, x_dac;
    reg [3:0] x_oth, x_d;
    integer k_beats, k_trg;
    integer z_slot = -1, z_l5, z_l2;
    reg [11:0] z_n;

    task st_next;
        begin
            src = $fscanf(sfile, "%s", stag);
            if (src != 1) skey = 1 << 30;
            else if (stag == "S") begin
                src = $fscanf(sfile, "%d %h %d %h %d %d %h %h %h %d %h %d %h %d %d %h", s_a, x_c5, x_l5, x_p5, x_u5,
                              x_sec, x_oth, x_d, x_ctrl, x_irq, x_c2, x_l2, x_p2, x_u2, x_dir, x_dac);
                if (src != 16) fail(E_LINE);
                skey = s_a;
            end else if (stag == "G") begin
                src = $fscanf(sfile, "%d %d", s_a, s_b);
                if (src != 2) fail(E_LINE);
                skey = s_a;
            end else if (stag == "K") begin
                src = $fscanf(sfile, "%d %d %d %d", s_a, s_b, k_beats, k_trg);
                if (src != 4) fail(E_LINE);
                skey = s_b;
            end else if (stag == "Z") begin
                src = $fscanf(sfile, "%d %h %d %d", z_slot, z_n, z_l5, z_l2);
                if (src != 4) fail(E_LINE);
                skey = z_slot;
            end else begin
                fail(E_LINE);
                skey = 1 << 30;
            end
        end
    endtask

    // 前の S の値（G の後は持たない）
    reg [7:0] w_c5, w_ctrl, w_c2;
    integer w_l5, w_l2, w_u5, w_sec, w_irq, w_u2, w_dir;
    reg [15:0] w_p5, w_p2, w_dac;
    reg [3:0] w_oth, w_d;

    task check_state(input integer s);
        integer h_l5, h_l2, h_sec;
        reg [7:0] h_ctrl;
        begin
            h_l5 = ua.f5l.count;
            h_l2 = ua.fifo2[0].chip.count;
            if (ua.f5h.count != h_l5 || ua.fifo2[1].chip.count != h_l2 || ua.fifo2[2].chip.count != h_l2
                || ua.fifo2[3].chip.count != h_l2) fail(E_FIFO);
            h_ctrl = {2'b00, ua.hirq, ua.norep, ua.lowf, ua.as2, ua.as1, ua.ares};
            h_sec = ua.sec & ~ua.ares;
            if (ua.cnt5[6:0] !== w_c5[6:0] || h_l5 != w_l5 || {8'h00, ua.q5} !== w_p5 || unda !== w_u5[0]
                || h_sec != w_sec || ua.o !== w_oth || ua.n !== w_d || h_ctrl !== w_ctrl
                || (irq3n === 1'b0) != w_irq[0] || ua.cnt2[6:0] !== w_c2[6:0] || h_l2 != w_l2 || ua.q2 !== w_p2
                || !unddn !== w_u2[0] || ua.direct !== w_dir[0] || ua.latch !== w_dac) begin
                fail(E_STATE);
                if (errors <= 10) begin
                    $display("  スロット %0d：数5 語5 Q5 UND5 SEC O D CTRL IRQ 数2 語2 Q2 UND2 DIRECT DAC", s);
                    $display("  回路 %02X %0d %02X %0d %0d %X %X %02X %0d %02X %0d %04X %0d %0d %04X", ua.cnt5[6:0],
                             h_l5, ua.q5, unda, h_sec, ua.o, ua.n, h_ctrl, irq3n === 1'b0, ua.cnt2[6:0], h_l2,
                             ua.q2, !unddn, ua.direct, ua.latch);
                    $display("  記録 %02X %0d %02X %0d %0d %X %X %02X %0d %02X %0d %04X %0d %0d %04X", w_c5, w_l5,
                             w_p5, w_u5, w_sec, w_oth, w_d, w_ctrl, w_irq, w_c2, w_l2, w_p2, w_u2, w_dir, w_dac);
                end
            end
        end
    endtask

    initial begin : st
        integer tmp, s, gap_until, i, cum;
        reg trg, k_due, z_due;
        reg [15:0] y;
        wait (opened === 1'b1);
        src = $fscanf(sfile, "%s %d", stag, tmp);
        if (src != 2 || stag != "V" || tmp != 1) begin
            fail(E_LINE);
            skey = 1 << 30;
        end else st_next;
        gap_until = -1;
        for (s = 0; skey < (1 << 30) && errors <= 10; s = s + 1) begin
            k_due = 1'b0;
            z_due = 1'b0;
            while (skey == s && !z_due) begin
                if (stag == "S") begin
                    have = 1'b1;
                    w_c5 = x_c5; w_l5 = x_l5; w_p5 = x_p5; w_u5 = x_u5; w_sec = x_sec; w_oth = x_oth; w_d = x_d;
                    w_ctrl = x_ctrl; w_irq = x_irq; w_c2 = x_c2; w_l2 = x_l2; w_p2 = x_p2; w_u2 = x_u2;
                    w_dir = x_dir; w_dac = x_dac;
                end else if (stag == "G") begin
                    if (s_b > gap_until) gap_until = s_b;
                    have = 1'b0;
                    n_gap = n_gap + (s_b - s_a + 1);
                end else if (stag == "K") begin
                    k_due = 1'b1;
                    e_cum = e_cum + k_beats;
                    trg = k_trg[0];
                end else if (stag == "Z") z_due = 1'b1;
                if (!z_due) st_next;
            end
            if (skey < s) begin
                fail(E_LINE);
                skey = 1 << 30;
            end
            // 拍の累計と TRIGGER 3（スロット s の終わり。次のスロットの縁を 1 つ見ても、その前の値を使う）
            if (k_due) begin
                wait_until(T(4 * s + 4) + 0.05);
                cum = (a_slot > s) ? a_cum_before : a_cum;
                if (cum != e_cum || ((a_slot > s) ? a_trg_before : a_trg) != trg) begin
                    fail(E_BEAT);
                    if (errors <= 10)
                        $display("  スロット %0d：回路の拍 %0d・TRG3 %0d、記録 %0d・%0d", s, cum,
                                 (a_slot > s) ? a_trg_before : a_trg, e_cum, trg);
                end
                n_k = n_k + 1;
            end
            if (s > gap_until && have) begin
                wait_until(T(4 * s + 5) + 15.0);
                check_state(s);
                n_st = n_st + 1;
            end
            if (z_due) begin
                wait_until(T(4 * s + 5) + 15.0);
                if (ua.nreg !== z_n || ua.f5l.count != z_l5 || ua.fifo2[0].chip.count != z_l2) begin
                    fail(E_END);
                    $display("  回路 N %03X 語 %0d・%0d、記録 N %03X 語 %0d・%0d", ua.nreg, ua.f5l.count,
                             ua.fifo2[0].chip.count, z_n, z_l5, z_l2);
                end
                for (i = 0; i < z_l5 + z_l2; i = i + 1) begin
                    src = $fscanf(sfile, "%s %h", stag, y);
                    if (src != 2 || stag != "Y") fail(E_LINE);
                    else if (i < z_l5 ? ({8'h00, ua.f5_item(i)} !== y) : (ua.f2_item(i - z_l5) !== y)) begin
                        fail(E_END);
                        if (errors <= 10) $display("  FIFO の %0d 番目：記録 %04X", i, y);
                    end
                end
                skey = 1 << 30;
            end
        end
        st_done = 1'b1;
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
    integer tmp2;
    initial begin
        if ($value$plusargs("cpu=%s", fname)) cfile = $fopen(fname, "r");
        if ($value$plusargs("fab=%s", fname)) ffile = $fopen(fname, "r");
        if ($value$plusargs("vck=%s", fname)) vfile = $fopen(fname, "r");
        if ($value$plusargs("st=%s", fname)) sfile = $fopen(fname, "r");
        if (cfile == 0 || ffile == 0 || vfile == 0 || sfile == 0) begin
            $display("RESULT FAIL 記録を開けない");
            $finish;
        end
        if ($value$plusargs("seed=%d", tmp2)) seed = tmp2;
        opened = 1'b1;
        // 電源投入：縁 −24 から −1 まで RESN と RESET
        wait_until(T(-1) + 10.0);
        resn = 1'b1;
        rstn = 1'b1;

        wait (cpu_done === 1'b1 && vck_done === 1'b1 && fab_done === 1'b1 && st_done === 1'b1);
        finished = 1'b1;
        $display("cpu %0d (reads %0d, writes %0d, bus errors %0d), port resets %0d, audio_n %0d (near %0d), resets %0d",
                 ncyc, n_rd, n_wr, n_berr, n_prst, n_aud, n_aud_near, n_rst);
        $display("fabric port 5 %0d, port 2 %0d, vck edges %0d, beats %0d, slots compared %0d (skipped %0d), near %0d",
                 n_f5, n_f2, n_vck, e_cum, n_st, n_gap, n_near);
        if (errors == 0)
            $display("RESULT PASS cpu=%0d fabric=%0d slots=%0d beats=%0d", ncyc, n_f5 + n_f2, n_st, e_cum);
        else
            $display("RESULT FAIL errors=%0d", errors);
        $finish;
    end
endmodule

`default_nettype wire
