// DSP 子基板の試験台（DR-176）。エミュレータの記録（emulator/crates/board/tests/dsp_trace.rs の頭の注の形式）を読み、
// 68000、Data Fabric（TIM、STB1 の SI3・SO4・OE4N、FD、IL）、TMS32010、B 基板の ACK の TRIGGER 3 の代わりをして dboard を
// 動かし、出てきたものを記録と比べる。
//
//   vvp tb_dsp.vvp +cpu=<名前>.dcpu +fab=<名前>.dfab +dsp=<名前>.ddsp +trg=<名前>.dtrg +end=<名前>.dend
//       +prog=<名前>.dprog [+seed=<数>]
//
// - 時刻：16 MHz の縁 n は OFF＋62.5n ns（core の時刻 x は OFF＋x×62.5/945）。スロット s の q0 は縁 4s。縁 −24 から回し、
//   TIM は縁の 1 ns 後に PH1・PH0 を n mod 4 にする（tb_temporal.v と同じ）。RESN と 68000 の RESET は縁 −1 の 5 ns 後まで
//   Low（エミュレータの時刻 0 の電源投入の状態に、回路を先に合わせておく）。
// - DSP の時計：記録の命令サイクルの頭 t を、回路では PHI（87.5 ns）遅らせる（H ＝ tc(t)＋PHI）。CTRL の書込み（74LS175 の
//   WCN↑ は q1(K+2)）から DRS の RS1 までを、エミュレータ（スロット K＋1 の終わりで効かせ、その後の CLKOUT の頭で取る）と
//   そろえるため。t と書込みの時刻の差は 50 ns の倍数なので、零遅延では PHI が 62.5〜112.5 ns でそろう。MAILBOX から DSY の
//   INT までは 162.5〜212.5 ns でないとそろわないので、INT は窓で比べる（DR-176）。
//   - H で CLKOUT↓、H＋5 で前のサイクルの MEN・DEN・WE を戻し、H＋20 で番地、H＋40 で前のサイクルの書込みのデータを離し、
//     H＋45 で書込みのデータを出し（td9 の最小。WE↓ の前に RAM などとぶつからないことを H＋100 で見る）、H＋50 で
//     MEN・DEN↓、H＋100 で CLKOUT↑、H＋105 で WE↓（台帳 TMS32010.md §3.2 の時刻の範囲の中の零遅延の並び）。CLKOUT はそれまで x で、最初のサイクルの 100 ns 前の CLKOUT↑ で DSY を電源投入の
//     値から進める（DRS の最初の縁は最初のサイクルの CLKOUT↓。エミュレータの時刻 0 の CLKOUT にあたる）。
//   - 比べること：H−1 で BIO・INT（DSP が CLKOUT↓ で取る値）、H＋10 で RS・PRGBUS（DRS が CLKOUT↓ で替えた後）、H＋195 で
//     F・I の値（データバスが x・z でないことも）。BIO・INT と IN 2 の印の bit（0〜5）は、記録の「近」の bit が立っていれば
//     違ってよい（数を出す）。
// - TRIGGER 3（.dtrg）：拍の時刻に PHI−1 ns を足して High にし、8 MHz の 2 クロック後に Low（拍と CLKOUT↑ は 25 ns の格子に
//   あるので、DSY の取りの縁と同じ時刻にならないよう 1 ns 前へずらしても、どの縁で取るかは変わらない）。
// - 68000（.dcpu の C・R）：tb_temporal.v と同じ時刻で出す（S0 は縁 2at。AS・UDS・LDS は S2・S4 の縁の 26〜81 ns 後）。A 基板の
//   74LS138 の出力 2（Y2N）は AS と番地から 63 ns、ADEC0 の PRGSN は 45 ns 遅れて作り、B 基板の 74S260 の Z1・Z2 は番地から
//   作る。RESET 命令（R）は 124 クロックの間 RSTN を下げる。STATUS の読出しは「近」の bit を除いて比べ、IRQ2N も見る。
// - Fabric（.dfab）：port 3 の書込みは記録のスロット a で、FD を q2(a)＋20 から q0(a+1)＋35 まで出し、SI3 を q3(a)＋30 から
//   q0(a+1)＋30 まで High にする（SI3↑ の前に U53 の IR3 が 1 なこと）。port 4 の読出しは記録の順に、記録のスロットかその後で、
//   スロットの頭に U54 の OR4 が 1 の最初の空いたスロット s で行い、OE4N を q0(s)＋40 から q0(s+1)＋40 まで Low、SO4 を
//   q3(s)＋30 から q0(s+1)＋30 まで High にして、IL が取る q0(s+1) の 0.5 ns 前の FD を記録の値と比べる（回路の DSP の出力は
//   エミュレータより遅れて FIFO に入るので、Fabric の RDY の待ちの代わりに待つ。数を出す）。
// - 終わり（.dend・.dprog）：CTRL、COMMAND・RESPONSE・UNDERRUN・OVERRUN、port 3 の語あり、port 4 に残った語（同じ形の読出しで
//   取り出して比べ、その後 OR4 が 0）、プログラム RAM の中身。
//
// 最初の食い違いから 10 件まで出し、終わりに RESULT PASS か RESULT FAIL を 1 行出す。

`timescale 1ns / 1ps
`default_nettype none

module tb_dsp;
    localparam real OFF = 3000.0;
    localparam real U = 62.5 / 945.0;
    localparam real PHI = 87.5;
    localparam integer PERIOD_8M = 1890;

    function real T(input real n);
        T = OFF + 62.5 * n;
    endfunction
    function real tc(input real x);
        tc = OFF + x * U;
    endfunction
    task automatic wait_until(input real t);
        if (t > $realtime) #(t - $realtime);
    endtask
    // x（出し手が重なる）か z（誰も出していない）の bit がある
    function has_x(input [15:0] v);
        integer i;
        begin
            has_x = 1'b0;
            for (i = 0; i < 16; i = i + 1)
                if (v[i] !== 1'b0 && v[i] !== 1'b1) has_x = 1'b1;
        end
    endfunction
    // x の bit がある（z はよい）
    function clash(input [15:0] v);
        integer i;
        begin
            clash = 1'b0;
            for (i = 0; i < 16; i = i + 1)
                if (v[i] === 1'bx) clash = 1'b1;
        end
    endfunction

    // ---------------------------------------------------------------- 食い違い
    integer errors = 0;
    localparam E_WAITS = 1, E_NOT_DTACK = 2, E_BERR_DTACK = 3, E_READ = 4, E_OC = 5, E_ORDER = 6, E_LINE = 7,
               E_FREAD = 8, E_FULL = 9, E_EMPTY = 10, E_FETCH = 11, E_IN = 12, E_RS = 13, E_PRG = 14, E_BIO = 15,
               E_INT = 16, E_IRQ = 17, E_STATE = 18, E_RAM = 19, E_BUS = 20, E_DBUS = 21, E_DRAIN = 22, E_RAMT = 23;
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
                    E_FREAD: $write("ERROR port 4 で読んだ値が違う");
                    E_FULL: $write("ERROR port 3 の書込みで IR3 が 0");
                    E_EMPTY: $write("ERROR port 4 の読出しで OR4 が 0");
                    E_FETCH: $write("ERROR DSP がプログラム RAM から読んだ値が違う");
                    E_IN: $write("ERROR DSP の IN の値が違う");
                    E_RS: $write("ERROR RS が違う");
                    E_PRG: $write("ERROR PRGBUS が違う");
                    E_BIO: $write("ERROR BIO が違う");
                    E_INT: $write("ERROR INT が違う");
                    E_IRQ: $write("ERROR IRQ2N が違う");
                    E_STATE: $write("ERROR 終わりの状態が違う");
                    E_RAM: $write("ERROR 終わりのプログラム RAM の中身が違う");
                    E_BUS: $write("ERROR BD が x か z（出し手が重なるか、ない）");
                    E_DBUS: $write("ERROR DSP のデータバスが x か z（出し手が重なるか、ない）");
                    E_DRAIN: $write("ERROR port 4 に残った語が違う");
                    E_RAMT: $write("ERROR プログラム RAM の時間");
                    default: $write("ERROR %0d", code);
                endcase
                $display("（%0.1f ns）", $realtime);
            end
        end
    endtask

    // ---------------------------------------------------------------- クロックと TIM
    reg c16 = 1'b0, ph1 = 1'b1, ph0 = 1'b1;
    reg finished = 1'b0;
    initial begin : gen_c16
        integer n;
        for (n = -24; !finished; n = n + 1) begin
            wait_until(T(n));
            c16 = 1'b1;
            #1.0;
            ph1 = ((n + 400) % 4) >= 2;
            ph0 = (n + 400) % 2;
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
    tri1 iodtkn, irq2n;
    reg y2n = 1'b1, prgsn = 1'b1;
    always @(asn or a) y2n <= #63.0 ~(~asn & (a[23:16] == 8'h22) & (a[15:12] == 4'h0));
    always @(asn or a) prgsn <= #45.0 ~(~asn & (a[23:13] == 11'h140));
    wire z1 = ~|a[11:7];
    wire z2 = ~(a[6] | a[5] | a[3]);
    reg resn = 1'b0, rstn = 1'b0;
    // Fabric
    reg si3 = 1'b0, so4 = 1'b0, oe4n = 1'b1;
    reg [15:0] fdo = 16'h0000;
    reg fd_en = 1'b0;
    wire [15:0] fd;
    assign fd = fd_en ? fdo : 16'hzzzz;
    // TMS32010 と TRIGGER 3
    // CLKOUT は最初の CLKOUT↑ まで x（0 から始めると、74S04 の CLKOUTN が x から 1 になるのを DRS が縁として取り、
    // 数が 1 つ進む）
    reg clkout = 1'bx, men = 1'b1, den = 1'b1, we = 1'b1, trg3 = 1'b0;
    reg [11:0] da = 12'h000;
    reg [15:0] ddo = 16'h0000;
    reg dd_en = 1'b0;
    wire [15:0] dd;
    assign dd = dd_en ? ddo : 16'hzzzz;
    wire ir3, or4, rsn, intn, bio, prgn, pg, or3, ir4, cmd, rsp, und, ovr, tick, ps1, si4, so3, reset, ie;
    wire [1:0] bsel;

    dboard ud (.c16(c16), .ph1(ph1), .ph0(ph0), .asn(asn), .udsn(udsn), .ldsn(ldsn), .rw(rw), .a(a[12:1]), .y2n(y2n),
               .prgsn(prgsn), .z1(z1), .z2(z2), .resn(resn), .rstn(rstn), .bd(bd), .iodtkn(iodtkn), .irq2n(irq2n),
               .si3(si3), .so4(so4), .oe4n(oe4n), .rst3n(resn), .rst4n(resn), .fd(fd), .ir3(ir3), .or4(or4),
               .trg3(trg3), .clkout(clkout), .men(men), .den(den), .we(we), .da(da), .dd(dd), .rsn(rsn), .intn(intn),
               .bio(bio), .prgn(prgn), .pg(pg), .or3(or3), .ir4(ir4), .cmd(cmd), .rsp(rsp), .und(und), .ovr(ovr),
               .tick(tick), .ps1(ps1), .si4(si4), .so3(so3), .reset(reset), .bsel(bsel), .ie(ie));

    integer seed = 1;
    integer cfile = 0, ffile = 0, dfile = 0, tfile = 0, efile = 0;
    reg opened = 1'b0;

    // ---------------------------------------------------------------- 68000（.dcpu）
    reg [8 * 4:1] ctag;
    integer crc;
    integer v_at, v_ds, v_rw, v_n, v_irq;
    reg [23:0] v_addr;
    reg [8 * 2:1] v_kind;
    reg [15:0] v_data, v_near;
    integer ncyc = 0, n_rd = 0, n_wr = 0, n_berr = 0, n_rst = 0, n_st = 0, n_st_near = 0, n_irq_near = 0;
    integer next_s0 = -1000000000;
    reg cpu_done = 1'b0;

    task cpu_cycle;
        integer e0, f, k;
        reg dt, done;
        real das, dds, dneg;
        reg [15:0] got, m;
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
                m = ~v_near;
                if (has_x(got)) begin
                    fail(E_BUS);
                    if (errors <= 10) $display("  at %0d、番地 %06X：%04X", v_at, v_addr, got);
                end else if ((got & m) != (v_data & m)) begin
                    fail(E_READ);
                    if (errors <= 10)
                        $display("  at %0d、番地 %06X：回路 %04X、記録 %04X（近 %02X）", v_at, v_addr, got, v_data, v_near);
                end
                if (v_addr == 24'h220002) begin
                    n_st = n_st + 1;
                    if (got != v_data) n_st_near = n_st_near + 1;
                    if (irq2n !== !v_irq[0]) begin
                        if (v_near[4]) n_irq_near = n_irq_near + 1;
                        else begin
                            fail(E_IRQ);
                            if (errors <= 10) $display("  at %0d：回路 %b、記録 %0d", v_at, !irq2n, v_irq);
                        end
                    end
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

    initial begin : cpu
        integer at, tmp;
        wait (opened === 1'b1);
        crc = $fscanf(cfile, "%s %d", ctag, tmp);
        if (crc != 2 || ctag != "V" || tmp != 1) begin
            fail(E_LINE);
            crc = 0;
        end else crc = $fscanf(cfile, "%s", ctag);
        while (crc == 1 && errors <= 10) begin
            if (ctag == "C") begin
                crc = $fscanf(cfile, "%d %h %d %d %s %d %h %h %d", v_at, v_addr, v_ds, v_rw, v_kind, v_n, v_data, v_near,
                              v_irq);
                if (crc != 9) begin
                    fail(E_LINE);
                    crc = 0;
                end else begin
                    cpu_cycle;
                    ncyc = ncyc + 1;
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

    // ---------------------------------------------------------------- TMS32010（.ddsp）
    reg dsp_done = 1'b0;
    integer n_cyc = 0, n_f = 0, n_in = 0, n_out = 0, n_tw = 0, n_in_near = 0, n_bio_near = 0, n_int_near = 0;
    integer n_rs = 0, n_prg = 0;
    initial begin : dsp
        reg [8 * 4:1] tag, kind;
        integer rc, tmp, r_rs, r_prg, r_int, r_bio;
        reg [63:0] t;
        reg [11:0] r_addr;
        reg [15:0] r_data, r_near, got, m;
        real h;
        reg first, wrote;
        wait (opened === 1'b1);
        rc = $fscanf(dfile, "%s %d", tag, tmp);
        if (rc != 2 || tag != "V" || tmp != 1) begin
            fail(E_LINE);
            rc = 0;
        end else rc = $fscanf(dfile, "%s", tag);
        first = 1'b1;
        wrote = 1'b0;
        h = 0.0;
        while (rc == 1 && errors <= 10) begin
            rc = $fscanf(dfile, "%d %s %h %h %d %d %d %d %h", t, kind, r_addr, r_data, r_rs, r_prg, r_int, r_bio, r_near);
            if (rc != 9 || tag != "D") begin
                fail(E_LINE);
                rc = 0;
            end else begin
                h = tc(t) + PHI;
                if (first) begin
                    wait_until(h - 100.0);
                    clkout = 1'b1;
                    first = 1'b0;
                end
                // DSP が CLKOUT↓ で取る BIO・INT
                wait_until(h - 1.0);
                if (bio !== !r_bio[0]) begin
                    if (r_near[8]) n_bio_near = n_bio_near + 1;
                    else begin
                        fail(E_BIO);
                        if (errors <= 10)
                            $display("  t %0d：回路 %b、記録 %0d（BIOSEL %0d、OR3 %b、IR4 %b、PS1 %b、CMD %b、TICK %b）", t,
                                     !bio, r_bio, bsel, or3, ir4, ps1, cmd, tick);
                    end
                end
                if (intn !== !r_int[0]) begin
                    if (r_near[9]) n_int_near = n_int_near + 1;
                    else begin
                        fail(E_INT);
                        if (errors <= 10) $display("  t %0d：回路 %b、記録 %0d", t, !intn, r_int);
                    end
                end
                wait_until(h);
                clkout = 1'b0;
                wait_until(h + 5.0);
                men = 1'b1;
                den = 1'b1;
                we = 1'b1;
                wait_until(h + 10.0);
                if (rsn !== !r_rs[0]) begin
                    fail(E_RS);
                    if (errors <= 10) $display("  t %0d：回路 %b、記録 %0d", t, !rsn, r_rs);
                end
                if (prgn !== !r_prg[0]) begin
                    fail(E_PRG);
                    if (errors <= 10) $display("  t %0d：回路 %b、記録 %0d", t, !prgn, r_prg);
                end
                if (r_rs[0]) n_rs = n_rs + 1;
                if (r_prg[0]) n_prg = n_prg + 1;
                wait_until(h + 20.0);
                da = r_addr;
                wait_until(h + 40.0);
                dd_en = 1'b0;
                wait_until(h + 45.0);
                // OUT・TBLW：データバスを td9 の最小から出す（値が決まるのは td8 の H＋115 までだが、ぶつかりを見るため
                // 初めから出す）
                if (kind == "O" || kind == "W") begin
                    ddo = r_data;
                    dd_en = 1'b1;
                    if (kind == "O") n_out = n_out + 1;
                    else n_tw = n_tw + 1;
                end
                wait_until(h + 50.0);
                if (kind == "F" || kind == "f") men = 1'b0;
                if (kind == "I") den = 1'b0;
                wait_until(h + 100.0);
                if ((kind == "O" || kind == "W") && dd !== ddo) begin
                    fail(E_DBUS);
                    if (errors <= 10) $display("  t %0d、%0s %03X：WE↓ の前 %04X", t, kind, r_addr, dd);
                end
                clkout = 1'b1;
                wait_until(h + 105.0);
                if (kind == "O" || kind == "W") we = 1'b0;
                wait_until(h + 195.0);
                got = dd;
                if (kind == "F" || kind == "I") begin
                    m = (kind == "I" && r_addr == 12'h002) ? ~{6'h00, r_near[5:0]} : 16'hFFFF;
                    if (has_x(got)) begin
                        fail(E_DBUS);
                        if (errors <= 10) $display("  t %0d、%0s %03X：%04X", t, kind, r_addr, got);
                    end else if ((got & m) != (r_data & m)) begin
                        fail(kind == "F" ? E_FETCH : E_IN);
                        if (errors <= 10)
                            $display("  t %0d、%0s %03X：回路 %04X、記録 %04X（近 %03X）", t, kind, r_addr, got, r_data,
                                     r_near);
                    end else if (got != r_data) n_in_near = n_in_near + 1;
                    if (kind == "F") n_f = n_f + 1;
                    else n_in = n_in + 1;
                end else if (clash(got)) begin
                    fail(E_DBUS);
                    if (errors <= 10) $display("  t %0d、%0s %03X：%04X", t, kind, r_addr, got);
                end
                n_cyc = n_cyc + 1;
                rc = $fscanf(dfile, "%s", tag);
            end
        end
        // 最後のサイクルのストローブを戻す（CLKOUT はそのまま）
        wait_until(h + 205.0);
        men = 1'b1;
        den = 1'b1;
        we = 1'b1;
        wait_until(h + 240.0);
        dd_en = 1'b0;
        dsp_done = 1'b1;
    end

    // ---------------------------------------------------------------- TRIGGER 3（.dtrg）
    reg trg_done = 1'b0;
    integer n_beat = 0;
    initial begin : trg
        reg [8 * 4:1] tag;
        integer rc, tmp;
        reg [63:0] b;
        wait (opened === 1'b1);
        rc = $fscanf(tfile, "%s %d", tag, tmp);
        if (rc != 2 || tag != "V" || tmp != 1) begin
            fail(E_LINE);
            rc = 0;
        end else rc = $fscanf(tfile, "%s", tag);
        while (rc == 1 && errors <= 10) begin
            rc = $fscanf(tfile, "%d", b);
            if (rc != 1 || tag != "B") begin
                fail(E_LINE);
                rc = 0;
            end else begin
                wait_until(tc(b) + PHI - 1.0);
                trg3 = 1'b1;
                wait_until(tc(b + 2 * PERIOD_8M) + PHI - 1.0);
                trg3 = 1'b0;
                n_beat = n_beat + 1;
                rc = $fscanf(tfile, "%s", tag);
            end
        end
        trg_done = 1'b1;
    end

    // ---------------------------------------------------------------- Fabric（.dfab）と終わりの port 4
    reg fab_done = 1'b0;
    integer n_fw = 0, n_fr = 0, n_late = 0, late_max = 0, n_drain = 0;
    reg [15:0] rq_data [0:65535];
    integer rq_slot [0:65535];
    integer rq_head = 0, rq_tail = 0;
    // 終わりの状態（.dend の Z）
    reg [15:0] z_ctrl;
    integer z_cmd, z_rsp, z_und, z_ovr, z_in;
    reg z_have = 1'b0;
    initial begin : fab
        reg [8 * 4:1] tag;
        integer rc, tmp, s, l_slot;
        reg [15:0] l_data, want, w_data;
        reg l_have, l_w, eof, drained, rd, wr, prev_rd, prev_wr;
        wait (opened === 1'b1);
        rc = $fscanf(ffile, "%s %d", tag, tmp);
        if (rc != 2 || tag != "V" || tmp != 1) begin
            fail(E_LINE);
            eof = 1'b1;
        end else eof = 1'b0;
        l_have = 1'b0;
        drained = 1'b0;
        prev_rd = 1'b0;
        prev_wr = 1'b0;
        want = 16'h0000;
        for (s = 0; errors <= 10 && !(eof && drained && rq_head == rq_tail && !prev_rd && !l_have); s = s + 1) begin
            // IL が前のスロットの読出しを取る
            wait_until(T(4 * s) - 0.5);
            if (prev_rd) begin
                if (fd !== want) begin
                    fail(drained ? E_DRAIN : E_FREAD);
                    if (errors <= 10) $display("  スロット %0d：回路 %04X、記録 %04X", s - 1, fd, want);
                end
            end
            // 記録を、このスロットまで読む
            wr = 1'b0;
            while (!eof && (!l_have || l_slot <= s)) begin
                if (l_have) begin
                    if (l_w) begin
                        if (l_slot != s) fail(E_LINE);
                        wr = 1'b1;
                        w_data = l_data;
                    end else begin
                        rq_data[rq_tail] = l_data;
                        rq_slot[rq_tail] = l_slot;
                        rq_tail = rq_tail + 1;
                    end
                    l_have = 1'b0;
                end
                rc = $fscanf(ffile, "%s", tag);
                if (rc != 1) eof = 1'b1;
                else begin
                    rc = $fscanf(ffile, "%d %h", l_slot, l_data);
                    if (rc != 2 || (tag != "W" && tag != "R")) begin
                        fail(E_LINE);
                        eof = 1'b1;
                    end else begin
                        l_have = 1'b1;
                        l_w = (tag == "W");
                    end
                end
            end
            // 記録が尽き、DSP も終わったら、port 4 に残った語を読む
            if (eof && !drained && dsp_done && rq_head == rq_tail && !l_have) begin
                rc = $fscanf(efile, "%s %d", tag, tmp);
                if (rc != 2 || tag != "V" || tmp != 1) fail(E_LINE);
                rc = $fscanf(efile, "%s %h %d %d %d %d %d", tag, z_ctrl, z_cmd, z_rsp, z_und, z_ovr, z_in);
                if (rc != 7 || tag != "Z") fail(E_LINE);
                else z_have = 1'b1;
                rc = $fscanf(efile, "%s", tag);
                while (rc == 1) begin
                    rc = $fscanf(efile, "%h", l_data);
                    if (rc != 1 || tag != "Y") begin
                        fail(E_LINE);
                        rc = 0;
                    end else begin
                        rq_data[rq_tail] = l_data;
                        rq_slot[rq_tail] = s;
                        rq_tail = rq_tail + 1;
                        n_drain = n_drain + 1;
                        rc = $fscanf(efile, "%s", tag);
                    end
                end
                drained = 1'b1;
            end
            wait_until(T(4 * s) + 5.0);
            rd = !wr && rq_head != rq_tail && rq_slot[rq_head] <= s && or4 === 1'b1;
            // 前のスロットのアクセスの終わり
            wait_until(T(4 * s) + 30.0);
            si3 = 1'b0;
            so4 = 1'b0;
            wait_until(T(4 * s) + 35.0);
            if (prev_wr) fd_en = 1'b0;
            wait_until(T(4 * s) + 40.0);
            oe4n = !rd;
            if (wr) begin
                wait_until(T(4 * s + 2) + 20.0);
                fdo = w_data;
                fd_en = 1'b1;
            end
            wait_until(T(4 * s + 3) + 29.5);
            if (wr && ir3 !== 1'b1) begin
                fail(E_FULL);
                if (errors <= 10) $display("  スロット %0d", s);
            end
            if (rd && or4 !== 1'b1) fail(E_EMPTY);
            wait_until(T(4 * s + 3) + 30.0);
            if (wr) begin
                si3 = 1'b1;
                n_fw = n_fw + 1;
            end
            if (rd) begin
                so4 = 1'b1;
                want = rq_data[rq_head];
                if (s - rq_slot[rq_head] > 0) n_late = n_late + 1;
                if (s - rq_slot[rq_head] > late_max) late_max = s - rq_slot[rq_head];
                rq_head = rq_head + 1;
                n_fr = n_fr + 1;
            end
            prev_rd = rd;
            prev_wr = wr;
            // 待っても OR4 が立たない
            if (rq_head != rq_tail && s - rq_slot[rq_head] > 4000) begin
                fail(drained ? E_DRAIN : E_EMPTY);
                $display("  スロット %0d から待った語 %04X", rq_slot[rq_head], rq_data[rq_head]);
                rq_head = rq_tail;
            end
        end
        // 最後の読出しの後の SO4↓ と FD の戻り
        wait_until(T(4 * s) + 30.0);
        so4 = 1'b0;
        si3 = 1'b0;
        wait_until(T(4 * s) + 40.0);
        oe4n = 1'b1;
        fd_en = 1'b0;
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
    reg [15:0] prog [0:4095];
    reg [15:0] w;
    integer i, tmp, bad = 0, se;
    initial begin
        if ($value$plusargs("cpu=%s", fname)) cfile = $fopen(fname, "r");
        if ($value$plusargs("fab=%s", fname)) ffile = $fopen(fname, "r");
        if ($value$plusargs("dsp=%s", fname)) dfile = $fopen(fname, "r");
        if ($value$plusargs("trg=%s", fname)) tfile = $fopen(fname, "r");
        if ($value$plusargs("end=%s", fname)) efile = $fopen(fname, "r");
        if (cfile == 0 || ffile == 0 || dfile == 0 || tfile == 0 || efile == 0) begin
            $display("RESULT FAIL 記録を開けない");
            $finish;
        end
        if ($value$plusargs("seed=%d", tmp)) seed = tmp;
        for (i = 0; i < 4096; i = i + 1) prog[i] = 16'h0000;
        if ($value$plusargs("prog=%s", fname)) $readmemh(fname, prog);
        opened = 1'b1;
        // 電源投入
        wait_until(T(-1) + 5.0);
        resn = 1'b1;
        rstn = 1'b1;

        wait (cpu_done === 1'b1 && dsp_done === 1'b1 && trg_done === 1'b1 && fab_done === 1'b1);
        #100.0;
        if (!z_have) fail(E_LINE);
        else if ({ie, bsel, reset} !== z_ctrl[3:0] || cmd !== z_cmd[0] || rsp !== z_rsp[0] || und !== z_und[0]
                 || ovr !== z_ovr[0] || or3 !== (z_in != 0) || or4 !== 1'b0) begin
            fail(E_STATE);
            $display("  回路 CTRL %X CMD %0d RSP %0d UND %0d OVR %0d OR3 %0d OR4 %0d", {ie, bsel, reset}, cmd, rsp, und,
                     ovr, or3, or4);
            $display("  記録 CTRL %X CMD %0d RSP %0d UND %0d OVR %0d port 3 %0d 語", z_ctrl[3:0], z_cmd, z_rsp, z_und,
                     z_ovr, z_in);
        end
        se = ud.uram0.errors + ud.uram1.errors + ud.uram2.errors + ud.uram3.errors;
        if (se != 0) begin
            fail(E_RAMT);
            $display("  %0d 件", se);
        end
        for (i = 0; i < 4096; i = i + 1) begin
            w = {ud.uram3.mem[i], ud.uram2.mem[i], ud.uram1.mem[i], ud.uram0.mem[i]};
            if (w !== prog[i]) begin
                bad = bad + 1;
                if (bad <= 5) $display("ERROR 終わりのプログラム RAM の番地 %03X：回路 %04X、記録 %04X", i, w, prog[i]);
            end
        end
        errors = errors + bad;
        finished = 1'b1;
        $display("cpu %0d (reads %0d, writes %0d, bus errors %0d, status %0d near %0d, irq near %0d), resets %0d", ncyc,
                 n_rd, n_wr, n_berr, n_st, n_st_near, n_irq_near, n_rst);
        $display("dsp cycles %0d (rs %0d, prgbus %0d), fetches %0d, in %0d (near %0d), out %0d, tblw %0d, bio near %0d, int near %0d",
                 n_cyc, n_rs, n_prg, n_f, n_in, n_in_near, n_out, n_tw, n_bio_near, n_int_near);
        $display("fabric writes %0d, reads %0d (late %0d, at most %0d slots), drained %0d, beats %0d", n_fw, n_fr,
                 n_late, late_max, n_drain, n_beat);
        if (errors == 0)
            $display("RESULT PASS cpu=%0d dsp=%0d fabric=%0d", ncyc, n_cyc, n_fw + n_fr);
        else
            $display("RESULT FAIL errors=%0d", errors);
        $finish;
    end
endmodule

`default_nettype wire
