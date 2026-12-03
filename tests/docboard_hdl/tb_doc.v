// DOC 子基板の試験台（DR-177）。エミュレータの記録（emulator/crates/board/tests/doc_trace.rs の頭の注の形式）を読み、
// ES5503、Data Fabric（TIM、P1A の L2、OPA の OPLD、NX の向き、打切り、OP の番地とデータ）、68000（DOC の窓の /DCS、
// R/W、A8–A1、D15–D8）の代わりをして docb を動かし、出てきたものを記録と比べる。
//
//   vvp tb_doc.vvp +cyc=<名前>.dcyc +fab=<名前>.dfab +cpu=<名前>.dcpu +wave=<名前>.dwave
//
// - 時刻：16 MHz の縁 n は OFF＋62.5n ns（core の時刻 x は OFF＋x×62.5/945）。スロット s の q0 は縁 4s。縁 −24 から回し、
//   TIM の出力（WPHN は q3 の間 Low、SCLK は q0・q1、LCLK は q2・q3 の間 High）は縁の 1 ns 後に変える。Fabric の出力
//   （L2N、OPLDN、NXW、ABQN、番地とデータ）も縁の 1 ns 後に変える。
// - ES5503（.dcyc）：E の縁は記録の時刻の 0.1 ns 後（記録の位相では E の縁が 16 MHz の縁と重なりうる。エミュレータの
//   FF はそのとき前の値を取る）。E の縁 s から（docboard.md §01 と同じ置き方）：
//   - E Low：s＋20 で前の E High の RAS̄・CAS̄ を戻し、s＋30 で前の E High のレジスタの値を離して番地を出す（オシレータの
//     読出しは A のバスに A0–A7、AD のバスに A8–A15。リフレッシュは AD のバスに行だけ）。s＋125 で RAS̄↓（止まって
//     いれば出さない）、s＋155 で AD のバスを離し（A8–A15 の保持 30）、s＋250 で CAS̄↓（オシレータの読出しだけ）、
//     s＋400 と s＋499 で AD のバスを記録の値と比べる（DOC のデータのセットアップ 100）。
//   - E High：s で A のバスを離し、s＋20 で RAS̄・CAS̄ を戻し、s＋125 で RAS̄↓、s＋250 で CAS̄↓（窓の振り分けは子基板が
//     決める）。CS̄ が Low なら、読出しでは s＋250 から次の E↓＋30 までレジスタの値（記録の値）を AD のバスに出す。
//   - 比べること：E High の RAS̄↓ の 1 ns 後に S1N・BCN・CS̄ が記録の窓と合うか、窓なしなら U49 の行が記録と同じか
//     （エミュレータは U49 を P2A のラッチの縁で、回路は次の縁で取るので、その間の E High では前の値でもよい。数を
//     出す）。CAS̄↓ の 1 ns 後に、波形 RAM の CAS̄・WE̅・列（P2A の窓は A のバスの U48）と、P2A の書込みの値が波形 RAM に
//     入ったか。E↓ の 1 ns 前に、68000 の窓のレジスタの番号（A のバス）と R/W̄・CS̄・書込みの値（AD のバス）、P2A の
//     読出しで U58 が取った値、P2A の書込みで U50 が AD のバスに出している値。A・AD のバスに x（出し手が重なる）がない
//     こと。
// - 68000（.dcpu）：S0＋40 で番地（A8–A1 ＝ レジスタの番号）・R/W・書込みのデータ、S0＋240 で /DCS↓（S4 の立上りの縁で
//   HACK が取る。エミュレータのブリッジと同じ）、サイクルの終わりの 52.5 ns 前に /DCS↑。HACK の DTKN が記録の縁で
//   Low になること（その 1 ns 前は High）、読出しでは認識の立下りの 120 ns 後の D15–D8（ブリッジの 74LS374）を比べる。
// - Fabric（.dfab）：アクセスの始まりのスロット s の前の q3 で OPLDN を Low に、NXW を向きにし（P2A の WQ が q0 の縁で
//   写す）、q0(s) で L2N を Low、番地とデータを出す。答えのスロットか打切りのスロットの次の q0 で L2N を戻す。打切りは
//   そのスロットの q3 の間 ABQN を Low（ABT ∧ WPH）。どのスロットも q0＋10 ns で P2RN を記録（答えのスロットだけ
//   Low）と比べ、読出しの答えでは U58 の値を比べる。
// - 終わり（.dwave）：波形 RAM の中身の全部と、波形 RAM の時間の確かめ（hm4864 の CHECK）の数。
//
// 最初の食い違いから 10 件まで出し、終わりに RESULT PASS か RESULT FAIL を 1 行出す。

`timescale 1ns / 1ps
`default_nettype none

module tb_doc;
    localparam real OFF = 3000.0;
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
    // x（出し手が重なる）の bit がある
    function clash(input [7:0] v);
        integer i;
        begin
            clash = 1'b0;
            for (i = 0; i < 8; i = i + 1)
                if (v[i] !== 1'b0 && v[i] !== 1'b1) clash = 1'b1;
        end
    endfunction

    // ---------------------------------------------------------------- 食い違い
    integer errors = 0;
    localparam E_LINE = 1, E_WAVE = 2, E_ABUS = 3, E_ADBUS = 4, E_WIN = 5, E_CS = 6, E_ROW = 7, E_PW = 8, E_PR = 9,
               E_HW = 10, E_HR = 11, E_CAS = 12, E_DTACK = 13, E_READ = 14, E_P2R = 15, E_FREAD = 16, E_DRAMT = 17,
               E_FINAL = 18, E_ORDER = 19, E_RAH = 20, E_CLKS = 21;
    task automatic fail(input integer code);
        begin
            errors = errors + 1;
            if (errors <= 10) begin
                case (code)
                    E_LINE: $write("ERROR 記録の行が読めない");
                    E_WAVE: $write("ERROR DOC が読んだ波形の値が違う");
                    E_ABUS: $write("ERROR A のバスが x（出し手が重なる）");
                    E_ADBUS: $write("ERROR AD のバスが x（出し手が重なる）");
                    E_WIN: $write("ERROR E High の窓（S1N・BCN）が記録と違う");
                    E_CS: $write("ERROR CS̄ が違う");
                    E_ROW: $write("ERROR E High の行（U49）が違う");
                    E_PW: $write("ERROR P2A の書込みの値が違う");
                    E_PR: $write("ERROR P2A の読出しで U58 が取った値が違う");
                    E_HW: $write("ERROR DOC のレジスタの書込み（番号、R/W̄、値）が違う");
                    E_HR: $write("ERROR DOC のレジスタの読出し（番号、R/W̄）が違う");
                    E_CAS: $write("ERROR 波形 RAM の CAS̄・WE̅・列が違う");
                    E_DTACK: $write("ERROR DTACK の縁が違う");
                    E_READ: $write("ERROR 68000 が読んだ値が違う");
                    E_P2R: $write("ERROR P2A の答え（P2RN）が違う");
                    E_FREAD: $write("ERROR port 2 で読んだ値（U58）が違う");
                    E_DRAMT: $write("ERROR 波形 RAM の時間");
                    E_FINAL: $write("ERROR 終わりの波形 RAM が違う");
                    E_ORDER: $write("ERROR 68000 のサイクルが、前のサイクルの終わりより前に始まる");
                    E_RAH: $write("ERROR 波形 RAM の行の番地が RAS̄↓ の 15 ns の内に変わった（tRAH）");
                    E_CLKS: $write("ERROR U58 かブリッジのラッチのクロックの数が窓の数と違う");
                    default: $write("ERROR %0d", code);
                endcase
                $display("（%0.1f ns）", $realtime);
            end
        end
    endtask

    // ---------------------------------------------------------------- クロックと TIM
    reg c16 = 1'b0, sclk = 1'b0, lclk = 1'b1, wphn = 1'b1;
    reg finished = 1'b0;
    initial begin : gen_c16
        integer n;
        for (n = -24; !finished; n = n + 1) begin
            wait_until(T(n));
            c16 = 1'b1;
            #1.0;
            wphn = (n + 400) % 4 != 3;
            sclk = (n + 400) % 4 < 2;
            lclk = (n + 400) % 4 >= 2;
            wait_until(T(n) + 31.25);
            c16 = 1'b0;
        end
    end

    // ---------------------------------------------------------------- 回路
    // Fabric
    reg l2n = 1'b1, opldn = 1'b1, nxw = 1'b0, abqn = 1'b1, fdr = 1'b0;
    reg [15:0] fa = 16'h0000;
    reg [7:0] fd = 8'h00;
    // 68000
    reg dcsn = 1'b1, rw = 1'b1, cpu_den = 1'b0;
    reg [7:0] cpu_a = 8'h00, cpu_do = 8'h00;
    tri1 [7:0] cpu_d;
    assign cpu_d = cpu_den ? cpu_do : 8'hzz;
    // ES5503 と、子基板の A・AD のバス（10 kΩ の引上げ）
    reg e = 1'b1, rasn = 1'b1, casn = 1'b1;
    reg [7:0] doc_a = 8'h00, doc_ad = 8'h00;
    reg doc_a_en = 1'b0, doc_ad_en = 1'b0;
    tri1 [7:0] abus, adbus;
    assign abus = doc_a_en ? doc_a : 8'hzz;
    assign adbus = doc_ad_en ? doc_ad : 8'hzz;
    wire dtkn, p2rn, s1n, bcn, csn, casw, wen;
    wire [7:0] u58q, u49q;

    docb ub (.c16(c16), .sclk(sclk), .lclk(lclk), .wphn(wphn), .l2n(l2n), .opldn(opldn), .nxw(nxw), .abqn(abqn),
             .fa(fa), .fd(fd), .fdr(fdr), .dcsn(dcsn), .rw(rw), .cpu_a(cpu_a), .cpu_d(cpu_d), .e(e), .rasn(rasn), .casn(casn),
             .a(abus), .ad(adbus), .dtkn(dtkn), .p2rn(p2rn), .s1n(s1n), .bcn(bcn), .csn(csn), .u58q(u58q), .u49q(u49q),
             .casw(casw), .wen(wen));

    // 波形 RAM の 1 byte
    function [7:0] dram(input integer addr);
        dram = {ub.ram7.mem[addr], ub.ram6.mem[addr], ub.ram5.mem[addr], ub.ram4.mem[addr], ub.ram3.mem[addr],
                ub.ram2.mem[addr], ub.ram1.mem[addr], ub.ram0.mem[addr]};
    endfunction

    // 波形 RAM の番地のピンが最後に変わった時刻（RAS̄↓ と同じ時刻の変化も見る。ttl.v の hm4864 は後だけを見る）
    real ma_t = -1.0e9;
    always @(ub.ma) ma_t = $realtime;
    // U58 とブリッジのラッチのクロックの立上りの数（時刻 0 の x から 1 は数えない）
    integer n_p2ck = 0, n_brck = 0;
    always @(posedge ub.p2ck) if ($realtime > 0.0) n_p2ck = n_p2ck + 1;
    always @(posedge ub.brck) if ($realtime > 0.0) n_brck = n_brck + 1;

    // U49 が最後に変わった時刻と、その前の値
    real u49_t = -1.0e9;
    reg [7:0] u49_prev = 8'h00, u49_last = 8'h00;
    always @(u49q) begin
        u49_prev = u49_last;
        u49_last = u49q;
        u49_t = $realtime;
    end

    integer cfile = 0, ffile = 0, pfile = 0;
    reg opened = 1'b0;

    // ---------------------------------------------------------------- ES5503（.dcyc）
    reg [8 * 2:1] tag, lk, hk, phk;
    integer rc, ver, fall, laddr, lval, haddr, hval, ph_addr, ph_val;
    integer n_cyc = 0, n_osc = 0, n_ref = 0, n_stop = 0, n_idle = 0, n_row_near = 0, n_pw = 0, n_pr = 0, n_hw = 0,
            n_hr = 0;
    reg have_prev = 1'b0, doc_done = 1'b0;
    real tf, tr;

    task bus_check;
        begin
            if (clash(abus)) fail(E_ABUS);
            if (clash(adbus)) fail(E_ADBUS);
        end
    endtask

    // 前の E High の終わり（E↓ の 1 ns 前）
    task high_end;
        begin
            if (phk == "w") begin
                n_hw = n_hw + 1;
                if (csn !== 1'b0 || rw !== 1'b0 || abus !== ph_addr[7:0] || adbus !== ph_val[7:0]) begin
                    fail(E_HW);
                    if (errors <= 10)
                        $display("  回路 CS̄ %b R/W̄ %b A %02X AD %02X、記録 %02X ← %02X", csn, rw, abus, adbus,
                                 ph_addr[7:0], ph_val[7:0]);
                end
            end else if (phk == "r") begin
                n_hr = n_hr + 1;
                if (csn !== 1'b0 || rw !== 1'b1 || abus !== ph_addr[7:0]) begin
                    fail(E_HR);
                    if (errors <= 10)
                        $display("  回路 CS̄ %b R/W̄ %b A %02X、記録 %02X", csn, rw, abus, ph_addr[7:0]);
                end
            end else if (phk == "R") begin
                n_pr = n_pr + 1;
                if (u58q !== ph_val[7:0]) begin
                    fail(E_PR);
                    if (errors <= 10) $display("  番地 %04X：回路 %02X、記録 %02X", ph_addr, u58q, ph_val[7:0]);
                end
            end else if (phk == "W") begin
                n_pw = n_pw + 1;
                if (adbus !== ph_val[7:0]) begin
                    fail(E_PW);
                    if (errors <= 10) $display("  E↓ の前の AD：回路 %02X、記録 %02X", adbus, ph_val[7:0]);
                end
            end else begin
                n_idle = n_idle + 1;
                if (csn !== 1'b1) fail(E_CS);
            end
            bus_check;
        end
    endtask

    // E High の RAS̄↓ の後：窓の振り分け
    task high_window;
        reg want_p, want_b;
        begin
            want_p = hk == "W" || hk == "R";
            want_b = hk == "w" || hk == "r";
            if (s1n !== !want_p || bcn !== !want_b) begin
                fail(E_WIN);
                if (errors <= 10) $display("  回路 S1N %b BCN %b、記録 %0s %04X", s1n, bcn, hk, haddr);
            end
            if (csn !== !want_b) fail(E_CS);
            if (hk == "N") begin
                if (u49q !== haddr[15:8]) begin
                    if (u49_t > tr - 0.5 && u49_prev === haddr[15:8]) n_row_near = n_row_near + 1;
                    else begin
                        fail(E_ROW);
                        if (errors <= 10) $display("  回路 %02X、記録 %02X", u49q, haddr[15:8]);
                    end
                end
            end else if (want_p && u49q !== haddr[15:8]) begin
                fail(E_ROW);
                if (errors <= 10) $display("  P2A の窓：回路 %02X、記録 %02X", u49q, haddr[15:8]);
            end
        end
    endtask

    // E High の CAS̄↓ の後
    task high_cas;
        begin
            if (hk == "W" || hk == "R") begin
                if (casw !== 1'b0 || wen !== (hk == "R") || abus !== haddr[7:0]) begin
                    fail(E_CAS);
                    if (errors <= 10) $display("  P2A の窓：CAS̄ %b WE̅ %b 列 %02X、記録 %0s %04X", casw, wen, abus, hk,
                                               haddr);
                end
                if (hk == "W" && dram(haddr) !== hval[7:0]) begin
                    fail(E_PW);
                    if (errors <= 10) $display("  番地 %04X：回路 %02X、記録 %02X", haddr, dram(haddr), hval[7:0]);
                end
            end else if (casw !== 1'b1 || wen !== 1'b1) begin
                fail(E_CAS);
                if (errors <= 10) $display("  窓 %0s：CAS̄ %b WE̅ %b", hk, casw, wen);
            end
        end
    endtask

    task doc_cycle;
        begin
            tf = tc(fall) + 0.1;
            if (have_prev) begin
                wait_until(tf - 1.0);
                high_end;
            end
            // E Low
            wait_until(tf);
            e = 1'b0;
            wait_until(tf + 20.0);
            rasn = 1'b1;
            casn = 1'b1;
            wait_until(tf + 30.0);
            doc_ad_en = 1'b0;
            if (lk == "O") begin
                n_osc = n_osc + 1;
                doc_a = laddr[7:0];
                doc_a_en = 1'b1;
                doc_ad = laddr[15:8];
                doc_ad_en = 1'b1;
            end else if (lk == "F") begin
                n_ref = n_ref + 1;
                doc_ad = laddr[15:8];
                doc_ad_en = 1'b1;
            end else n_stop = n_stop + 1;
            wait_until(tf + 100.0);
            bus_check;
            wait_until(tf + 125.0);
            if (lk != "S") rasn = 1'b0;
            wait_until(tf + 140.0);
            if (lk != "S" && ma_t >= tf + 125.0) fail(E_RAH);
            wait_until(tf + 155.0);
            doc_ad_en = 1'b0;
            wait_until(tf + 250.0);
            if (lk == "O") casn = 1'b0;
            wait_until(tf + 251.0);
            if (casw !== (lk != "O") || wen !== 1'b1) begin
                fail(E_CAS);
                if (errors <= 10) $display("  E Low %0s：CAS̄ %b WE̅ %b", lk, casw, wen);
            end
            wait_until(tf + 400.0);
            if (lk == "O" && adbus !== lval[7:0]) begin
                fail(E_WAVE);
                if (errors <= 10) $display("  番地 %04X（E↑ の 100 ns 前）：回路 %02X、記録 %02X", laddr, adbus, lval[7:0]);
            end
            wait_until(tf + 499.0);
            if (lk == "O" && adbus !== lval[7:0]) begin
                fail(E_WAVE);
                if (errors <= 10) $display("  番地 %04X（E↑ の 1 ns 前）：回路 %02X、記録 %02X", laddr, adbus, lval[7:0]);
            end
            bus_check;
            // E High
            tr = tf + 500.0;
            wait_until(tr);
            e = 1'b1;
            doc_a_en = 1'b0;
            wait_until(tr + 20.0);
            rasn = 1'b1;
            casn = 1'b1;
            n_cyc = n_cyc + 1;
            if (hk == "-") have_prev = 1'b0;
            else begin
                wait_until(tr + 125.0);
                rasn = 1'b0;
                wait_until(tr + 126.0);
                high_window;
                wait_until(tr + 140.0);
                if (ma_t >= tr + 125.0) fail(E_RAH);
                wait_until(tr + 250.0);
                casn = 1'b0;
                if (hk == "r" && csn === 1'b0 && rw === 1'b1) begin
                    doc_ad = hval[7:0];
                    doc_ad_en = 1'b1;
                end
                wait_until(tr + 251.0);
                high_cas;
                wait_until(tr + 400.0);
                bus_check;
                phk = hk;
                ph_addr = haddr;
                ph_val = hval;
                have_prev = 1'b1;
            end
        end
    endtask

    initial begin : doc_proc
        reg go;
        wait (opened === 1'b1);
        go = 1'b1;
        while (go) begin
            rc = $fscanf(cfile, "%s", tag);
            if (rc != 1) go = 1'b0;
            else if (tag == "V") rc = $fscanf(cfile, "%d", ver);
            else if (tag == "C") begin
                rc = $fscanf(cfile, "%d %s %h %h %s %h %h", fall, lk, laddr, lval, hk, haddr, hval);
                if (rc != 7) begin
                    fail(E_LINE);
                    go = 1'b0;
                end else doc_cycle;
            end else begin
                fail(E_LINE);
                go = 1'b0;
            end
        end
        doc_done = 1'b1;
    end

    // ---------------------------------------------------------------- 68000（.dcpu）
    integer c_s0, c_reg, c_val, c_dtack, c_recog, c_waits, ncpu = 0, n_cw = 0, n_cr = 0;
    reg [8 * 2:1] c_dir;
    reg cpu_done = 1'b0;
    real next_free = -1.0e9;

    task cpu_cycle;
        real t0, td, tend;
        begin
            t0 = tc(c_s0);
            if (t0 < next_free) fail(E_ORDER);
            wait_until(t0 + 40.0);
            cpu_a = c_reg[7:0];
            rw = c_dir != "W";
            if (c_dir == "W") begin
                cpu_do = c_val[7:0];
                cpu_den = 1'b1;
                n_cw = n_cw + 1;
            end else n_cr = n_cr + 1;
            wait_until(t0 + 240.0);
            dcsn = 1'b0;
            td = tc(c_dtack);
            wait_until(td - 1.0);
            if (dtkn !== 1'b1) begin
                fail(E_DTACK);
                if (errors <= 10) $display("  レジスタ %02X：記録の縁より前に DTKN が Low", c_reg);
            end
            wait_until(td + 1.0);
            if (dtkn !== 1'b0) begin
                fail(E_DTACK);
                if (errors <= 10) $display("  レジスタ %02X：記録の縁で DTKN が Low にならない", c_reg);
            end
            if (c_dir != "W") begin
                wait_until(tc(c_recog) + 120.0);
                if (cpu_d !== c_val[7:0]) begin
                    fail(E_READ);
                    if (errors <= 10) $display("  レジスタ %02X：回路 %02X、記録 %02X", c_reg, cpu_d, c_val[7:0]);
                end
            end
            tend = t0 + (4 + c_waits) * 125.0;
            wait_until(tend - 52.5);
            dcsn = 1'b1;
            wait_until(tend);
            rw = 1'b1;
            cpu_den = 1'b0;
            next_free = tend;
            ncpu = ncpu + 1;
        end
    endtask

    initial begin : cpu_proc
        reg go;
        reg [8 * 2:1] ctag;
        integer crc, cver;
        wait (opened === 1'b1);
        go = 1'b1;
        while (go) begin
            crc = $fscanf(pfile, "%s", ctag);
            if (crc != 1) go = 1'b0;
            else if (ctag == "V") crc = $fscanf(pfile, "%d", cver);
            else if (ctag == "C") begin
                crc = $fscanf(pfile, "%d %h %s %h %d %d %d", c_s0, c_reg, c_dir, c_val, c_dtack, c_recog, c_waits);
                if (crc != 7) begin
                    fail(E_LINE);
                    go = 1'b0;
                end else cpu_cycle;
            end else begin
                fail(E_LINE);
                go = 1'b0;
            end
        end
        cpu_done = 1'b1;
    end

    // ---------------------------------------------------------------- Data Fabric（.dfab）
    reg [8 * 2:1] ev_kind, ev_dir;
    integer ev_slot, ev_addr, ev_data, frc, fver, end_slot = -1;
    reg ev_have = 1'b0, fab_done = 1'b0;
    integer n_fs = 0, n_fd = 0, n_fx = 0;

    // 次の S・D・X を読む（E はスロットの数として覚える）
    task next_ev;
        reg more;
        begin
            ev_have = 1'b0;
            more = 1'b1;
            while (more) begin
                frc = $fscanf(ffile, "%s", ev_kind);
                if (frc != 1) more = 1'b0;
                else if (ev_kind == "V") frc = $fscanf(ffile, "%d", fver);
                else if (ev_kind == "E") frc = $fscanf(ffile, "%d", end_slot);
                else if (ev_kind == "S") begin
                    frc = $fscanf(ffile, "%d %s %h %h", ev_slot, ev_dir, ev_addr, ev_data);
                    if (frc != 4) fail(E_LINE);
                    ev_have = 1'b1;
                    more = 1'b0;
                end else if (ev_kind == "D") begin
                    frc = $fscanf(ffile, "%d %h", ev_slot, ev_data);
                    if (frc != 2) fail(E_LINE);
                    ev_have = 1'b1;
                    more = 1'b0;
                end else if (ev_kind == "X") begin
                    frc = $fscanf(ffile, "%d", ev_slot);
                    if (frc != 1) fail(E_LINE);
                    ev_have = 1'b1;
                    more = 1'b0;
                end else begin
                    fail(E_LINE);
                    more = 1'b0;
                end
            end
        end
    endtask

    initial begin : fab_proc
        integer s;
        reg active, act_read, ends, abort;
        wait (opened === 1'b1);
        next_ev;
        active = 1'b0;
        act_read = 1'b0;
        ends = 1'b0;
        abort = 1'b0;
        // 記録の終わり（E）は最後に読むので、事象が尽きるまでと、その後のスロット E まで回す
        for (s = 0; ev_have || s < end_slot; s = s + 1) begin
            // スロット s−1 の q3：OP に入るアクセスの向き、打切り
            wait_until(T(4 * s - 1) + 1.0);
            if (ev_have && ev_kind == "S" && ev_slot == s) begin
                opldn = 1'b0;
                nxw = ev_dir == "W";
            end
            if (abort) abqn = 1'b0;
            // q0(s)
            wait_until(T(4 * s) + 1.0);
            opldn = 1'b1;
            abqn = 1'b1;
            abort = 1'b0;
            if (ends) begin
                active = 1'b0;
                ends = 1'b0;
            end
            if (ev_have && ev_kind == "S" && ev_slot == s) begin
                active = 1'b1;
                act_read = ev_dir != "W";
                fa = ev_addr[15:0];
                if (!act_read) fd = ev_data[7:0];
                n_fs = n_fs + 1;
                next_ev;
            end
            l2n = !active;
            fdr = active && act_read;
            // q0(s)＋10：P2A の答え
            wait_until(T(4 * s) + 10.0);
            if (ev_have && ev_kind == "D" && ev_slot == s) begin
                if (p2rn !== 1'b0) begin
                    fail(E_P2R);
                    if (errors <= 10) $display("  スロット %0d：答えがない", s);
                end
                if (act_read && u58q !== ev_data[7:0]) begin
                    fail(E_FREAD);
                    if (errors <= 10) $display("  スロット %0d：回路 %02X、記録 %02X", s, u58q, ev_data[7:0]);
                end
                n_fd = n_fd + 1;
                ends = 1'b1;
                next_ev;
            end else begin
                if (p2rn !== 1'b1) begin
                    fail(E_P2R);
                    if (errors <= 10) $display("  スロット %0d：記録にない答え", s);
                end
                if (ev_have && ev_kind == "X" && ev_slot == s) begin
                    n_fx = n_fx + 1;
                    ends = 1'b1;
                    abort = 1'b1;
                    next_ev;
                end
            end
            if (ev_have && ev_slot < s) begin
                fail(E_LINE);
                if (errors <= 10) $display("  スロット %0d の事象 %0s が順でない", ev_slot, ev_kind);
                next_ev;
            end
        end
        // 最後のアクセスの答えか打切りの次の q0 で、OP を空ける
        wait_until(T(4 * s - 1) + 1.0);
        if (abort) abqn = 1'b0;
        wait_until(T(4 * s) + 1.0);
        abqn = 1'b1;
        l2n = 1'b1;
        fdr = 1'b0;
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
    reg [7:0] wave_end [0:65535];
    integer i, bad = 0, dt;
    initial begin
        if ($value$plusargs("cyc=%s", fname)) cfile = $fopen(fname, "r");
        if ($value$plusargs("fab=%s", fname)) ffile = $fopen(fname, "r");
        if ($value$plusargs("cpu=%s", fname)) pfile = $fopen(fname, "r");
        if (cfile == 0 || ffile == 0 || pfile == 0) begin
            $display("RESULT FAIL 記録を開けない");
            $finish;
        end
        for (i = 0; i < 65536; i = i + 1) wave_end[i] = 8'hxx;
        if ($value$plusargs("wave=%s", fname)) $readmemh(fname, wave_end);
        opened = 1'b1;

        wait (doc_done === 1'b1 && cpu_done === 1'b1 && fab_done === 1'b1);
        #100.0;
        ub.ram0.final_check;
        ub.ram1.final_check;
        ub.ram2.final_check;
        ub.ram3.final_check;
        ub.ram4.final_check;
        ub.ram5.final_check;
        ub.ram6.final_check;
        ub.ram7.final_check;
        dt = ub.ram0.errors + ub.ram1.errors + ub.ram2.errors + ub.ram3.errors + ub.ram4.errors + ub.ram5.errors
             + ub.ram6.errors + ub.ram7.errors;
        if (dt != 0) begin
            fail(E_DRAMT);
            $display("  %0d 件", dt);
        end
        for (i = 0; i < 65536; i = i + 1)
            if (dram(i) !== wave_end[i]) begin
                bad = bad + 1;
                if (bad <= 5) $display("ERROR 終わりの波形 RAM の番地 %04X：回路 %02X、記録 %02X", i, dram(i), wave_end[i]);
            end
        errors = errors + bad;
        if (n_p2ck != n_pr || n_brck != n_hr) begin
            fail(E_CLKS);
            $display("  U58 %0d（P2A の読出しの窓 %0d）、ブリッジ %0d（68000 の読出しの窓 %0d）", n_p2ck, n_pr, n_brck,
                     n_hr);
        end
        finished = 1'b1;
        $display("doc cycles %0d (osc %0d, refresh %0d, stopped %0d)", n_cyc, n_osc, n_ref, n_stop);
        $display("windows: idle %0d (row near %0d), p2a writes %0d reads %0d, cpu writes %0d reads %0d", n_idle,
                 n_row_near, n_pw, n_pr, n_hw, n_hr);
        $display("cpu %0d (writes %0d, reads %0d)", ncpu, n_cw, n_cr);
        $display("fabric port 2 %0d (answers %0d, aborts %0d), slots %0d", n_fs, n_fd, n_fx, end_slot);
        if (errors == 0)
            $display("RESULT PASS cycles=%0d cpu=%0d fabric=%0d", n_cyc, ncpu, n_fs);
        else
            $display("RESULT FAIL errors=%0d", errors);
        $finish;
    end
endmodule

`default_nettype wire
