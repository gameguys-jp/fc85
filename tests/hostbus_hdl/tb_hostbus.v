// A 基板の CPU・メモリ部、Staging RAM・文字 ROM の部、入出力の部の試験台。エミュレータのバスサイクルと Data Fabric の
// アクセスの記録（emulator/crates/board/tests/hostbus_trace.rs の頭の注の形式）を読み、68000、窓の向こうの
// ブロック、B 基板の Fabric の代わりをして hostbus・staging・inp を動かし、答えを記録と比べる。
//
//   vvp tb_hostbus.vvp +trace=<名前>.trace [+fab=<名前>.fab +crom=<名前>.crom.hex +stg=<名前>.stg.hex] [+seed=<数>]
//
// - 68000：S0 を縁 2at に置く（縁 0 は RESN が上がった後の最初の 16 MHz の縁）。番地・FC は S0 の 40 ns 後、
//   AS（読出しは UDS・LDS も）は S2 の縁から 10〜69 ns（t_div＋tCHSL）、書込みの R/W は S2 の縁から 30 ns、
//   データは S3 の縁から 10 ns、書込みの UDS・LDS は S4 の縁から 10〜69 ns。DTACK・BERR・VPA は S4 の後の
//   立下りの縁（奇数の縁）の 1 ns 前に見る。データは S7 の立下りの縁（f＋2）の 1 ns 前に取る。AS・UDS・LDS は
//   f＋2 の縁から 10〜79 ns で戻す（62.5 ns を越えると次の S0 の縁にまだ Low に見える）。遅れは乱数（+seed）。
// - ブロック：窓（74LS138 の出力と PRGSN）のアクセスは、記録が D なら n ウェイトで DTACK（IODTKN）を、T なら
//   ブリッジが受けた印（BRGN）を出す。どれも、その窓の選択が Low のときだけ（解読が外れれば答えない）。入力の窓と、
//   映像の窓のレジスタの書込みは、入出力の部の回路が答えるので出さない。B なら何も出さない。Main RAM、Staging RAM、文字 ROM は回路
//   （hostbus と staging）が答える。Boot ROM とカートリッジは、DTACK だけを回路が出す（値は比べない）。
// - Fabric（B 基板の STB0・OP・PA と U45–U47。DR-157）：記録の F の行のスロット k（頭は縁 4k）で、新しいアクセスなら
//   前のスロットの頭から 5〜34 ns で要求を戻して PA を乱数にし、40〜70 ns で PA・向き（OPW）・幅（OPWORD）を
//   出し、70〜82 ns で RQ0N か RQ9N を下げる（fabric.md §07 の 70・82 ns が遅い側）。port 9 の 2 スロット目は
//   そのまま保つ。port 0 の書込みは q0＋134 ns（ANX の 122 と U45 の 12）から次のスロットの頭の 5 ns 後まで
//   FD に出す（語は両方、8 bit は偶数が上位・奇数が下位。もう一方は出さない）。終わった読出しは、次のスロットの
//   頭（IL が取り込む SCLK）の 1 ns 前に FD を記録の値と比べる（port 0 の 8 bit は偶数が上位、port 9 は上位）。
// - 比べること：サイクルの終わり（DTACK の待ち、BERR、VPA）、解読（領域の選択、窓、W1N、ROEN、CRDN、SOEN、CROEN、IACKN）、
//   Main RAM・Staging RAM・文字 ROM の読んだ値、Staging の書込みの XWN、DRAM の時間（hm4864 の CHECK）、Fabric の
//   読んだ値、終わりの Staging RAM の中身（+stg）、staging の中の確かめ（SD・FD の出し手、HM6264 の書込み）。
//   初めに 74LS148 の 128 通り。
// - HSYNC は記録の時刻（core の単位）で上げ、4.8 µs（次までの半分より長くしない）で下げる。縁と同じ時刻は
//   その縁に取り込まない（1 ps 遅らせる。hostbus.md §07）。
// - 入出力の部（inp。input.md、DR-166）：入力の窓の答え（DTACK、ACIA の VPA）、映像の窓のレジスタ（0x20–0x27）の
//   書込みの DTACK（WQ）は回路が出し、試験台は出さない。記録の I（パッド）・X（AXIS）・R（RESET 命令）の行は、
//   その CPU クロックの縁の 20 ns 後に入れる（パッドは押すと Low、AXIS は ADC の IN((n＋2) mod 8)、RESET は 124
//   クロックの間 RESET の線を下げる）。STATUS の読出しの前に、記録の bit 2 からレベル 5 の線（ACIA の IRQ̅）を決める。
//   入力の窓の読んだ値は 16 bit を比べる。AXIS は、そのチャネルを替えてから AX_WINDOW クロックの間は前の値でもよい
//   （回路は掃引の 1 周まで遅れる）。ACIA の読出しでは、D に誰も出していないこと（ACIA は入れていない。D7–D0 は
//   staging の引上げで FF）。STATUS の読出しでは、レベル 1 の線が保留と許可（試験台の ENABLE の写し）に合うこと。
// - B 基板の側：B の窓（DOC、DSP bridge、ADPCM、Temporal、Fabric）と DSP のプログラムの窓の読出しは、記録の値を
//   緩衝器の向こう（bd）に S4 の縁の 5 ns 後から出し、68000 の D で比べる。書込みは bd で比べる。解読では、BDEN・
//   BDIR・EXPN・ACS も見る。開放コレクタの線（IODTKN・IOVPAN）が x になる（出し手が重なる）のも食い違い。
//
// 最初の食い違いから 10 件まで出し、終わりに RESULT PASS か RESULT FAIL を 1 行出す。

`timescale 1ns / 1ps
`default_nettype none

module tb_hostbus;
    localparam real P = 62.5;
    localparam NHS = 1 << 18;

    // 領域
    localparam R_NONE = 0, R_ROM = 1, R_CROM = 2, R_RAM = 3, R_STG = 4, R_CART = 5, R_PRG = 6, R_IACK = 7,
               R_WIN = 8;   // 8〜15：窓 0〜7

    reg c16 = 1'b0;
    always #31.25 c16 = ~c16;

    reg por_rc = 1'b0;
    reg [23:1] a = 23'h7FFFFF;
    reg [2:0] fc = 3'd0;
    reg asn = 1'b1, udsn = 1'b1, ldsn = 1'b1, rw = 1'b1;
    reg [15:0] dout = 16'h0000;
    reg dout_en = 1'b0;
    wire [15:0] d;
    assign d = dout_en ? dout : 16'hzzzz;
    // A 基板の D15–D8 の引上げ（RN4。DR-203）
    genvar pi;
    generate
        for (pi = 8; pi < 16; pi = pi + 1) begin : dpu
            pullup p (d[pi]);
        end
    endgenerate
    reg hsync = 1'b0;
    reg cartpn = 1'b1;
    reg iodtk = 1'b0, brg = 1'b0;
    reg [7:1] irq = 7'd0;
    tri1 iodtkn, iovpan, brgn, resetn, haltn;
    tri1 [7:1] irqn;
    assign iodtkn = iodtk ? 1'b0 : 1'bz;
    assign brgn = brg ? 1'b0 : 1'bz;
    genvar gi;
    generate
        for (gi = 1; gi <= 7; gi = gi + 1) begin : irqs
            assign irqn[gi] = irq[gi] ? 1'b0 : 1'bz;
        end
    endgenerate

    wire clk8, dtackn, berrn, vpan, romn, cromn, stgn, cartn, prgsn, ioan, iackn, ramn, w1n, roen, crdn, soen, croen;
    wire f1, f0, xwn, resn, prstn, dtkn, sdtkn;
    wire [2:0] ipln;
    wire [7:0] win_n;
    reg reset_cpu = 1'b0;   // 68000 の RESET 命令（開放の線を下げる）
    assign resetn = reset_cpu ? 1'b0 : 1'bz;
    // A 基板の 74S244（amain.v の U_LA0・U_LA1 と U_MB の WE。DR-203）
    wire [16:1] la;
    wire [7:0] mb_y;
    ttl_74s244 u_la0 (.gn(2'b00), .a(a[8:1]), .y(la[8:1]));
    ttl_74s244 u_la1 (.gn(2'b00), .a(a[16:9]), .y(la[16:9]));
    ttl_74s244 u_mb (.gn(2'b00), .a({7'd0, rw}), .y(mb_y));
    hostbus dut (
        .c16(c16), .por_rc(por_rc), .a(a), .la(la), .fc(fc), .asn(asn), .udsn(udsn), .ldsn(ldsn), .rw(rw),
        .web(mb_y[0]), .d(d),
        .clk8(clk8), .dtackn(dtackn), .berrn(berrn), .vpan(vpan), .ipln(ipln), .resetn(resetn), .haltn(haltn),
        .hsync(hsync), .cartpn(cartpn), .iodtkn(iodtkn), .dtkn(dtkn), .sdtkn(sdtkn), .iovpan(iovpan),
        .brgn(brgn), .irqn(irqn),
        .win_n(win_n), .romn(romn), .cromn(cromn), .stgn(stgn), .cartn(cartn), .prgsn(prgsn), .ioan(ioan),
        .iackn(iackn), .ramn(ramn), .w1n(w1n), .roen(roen), .crdn(crdn), .soen(soen), .croen(croen), .f1(f1),
        .f0(f0), .xwn(xwn), .resn(resn), .prstn(prstn));

    // 入出力の部（DR-166）と、B 基板の側のデータ
    wire z2 = ~|a[11:7];   // 映像の部の 74S260（A11–A7 の NOR）の代わり
    reg [7:0] pad_a = 8'h00, pad_b = 8'h00;   // 押したビットが 1（エミュレータの PORT_A・PORT_B）
    reg [63:0] ain = 64'h0;                   // ADC の IN7〜IN0
    reg [15:0] bdo = 16'h0000;
    reg bdo_en = 1'b0;
    tri1 [15:0] bd;
    assign bd = bdo_en ? bdo : 16'hzzzz;
    wire acs, bden, bdir, expn;
    inp io (
        .c16(c16), .clk8(clk8), .a(a), .asn(asn), .udsn(udsn), .ldsn(ldsn), .rw(rw), .d(d), .inpn(win_n[6]),
        .vwinn(win_n[7]), .z2(z2), .ioan(ioan), .prgsn(prgsn), .rstn(prstn), .cartpn(cartpn), .irq5n(irqn[5]),
        .extrig(1'b0), .padan(~pad_a), .padbn(~pad_b), .ain(ain), .iodtkn(iodtkn), .iovpan(iovpan),
        .irq1n(irqn[1]), .bd(bd), .acs(acs), .bden(bden), .bdir(bdir), .expn(expn));

    // Staging RAM・文字 ROM の部と、B 基板の側（Fabric）の代わり
    reg frq0n = 1'b1, frq9n = 1'b1, fopw = 1'b0, fopword = 1'b0;
    reg [15:0] fpa = 16'h0000;
    reg [15:0] fdo = 16'h0000;
    reg [15:0] fdo_en = 16'h0000;
    wire [15:0] fd;
    generate
        for (gi = 0; gi < 16; gi = gi + 1) begin : fdb
            assign fd[gi] = fdo_en[gi] ? fdo[gi] : 1'bz;
        end
    endgenerate
    staging stg (
        .c16(c16), .clk8(clk8), .f1(f1), .f0(f0), .xwn(xwn), .a(la[15:1]), .asn(asn), .udsn(udsn), .ldsn(ldsn),
        .d(d), .cromn(cromn), .soen(soen), .croen(croen), .dtkn(dtkn), .sdtkn(sdtkn), .rq0n(frq0n), .rq9n(frq9n),
        .opw(fopw), .opword(fopword), .pa(fpa), .fd(fd));

    // ---------------------------------------------------------------- 縁 0
    realtime t0 = 0.0;
    reg started = 1'b0;
    event go;
    always @(posedge c16)
        if (!started && resn === 1'b1) begin
            started = 1'b1;
            t0 = $realtime;
            -> go;
        end

    function real T(input [63:0] e);
        T = t0 + e * P;
    endfunction

    // いくつもの流れから呼ぶ task は automatic にする（Icarus は task の呼出しを別の流れにするので、同じ時刻に
    // 2 つの流れが呼ぶと、静的な引数が後の呼出しの値で上書きされる。DR-167）
    task automatic wait_until(input real t);
        if (t > $realtime) #(t - $realtime);
    endtask

    // ---------------------------------------------------------------- 食い違い
    reg [63:0] v_at = 0;
    reg [23:0] v_addr = 0;
    integer v_fc = 0, v_ds = 0, v_rw = 1, v_n = 0;
    reg [8 * 2:1] v_kind = "-";
    reg [15:0] v_data = 0;
    integer errors = 0;
    integer ncyc = 0;
    // 食い違いの種類（Icarus は task に渡した日本語の文字列を崩すので、番号で渡して書式で出す）
    localparam E_ORDER = 1, E_VPA_NONE = 2, E_VPA_OTHER = 3, E_NOT_BERR = 4, E_NOT_DTACK = 5, E_BERR_EDGE = 6,
               E_WAITS = 7, E_XWN_W = 8, E_XWN_R = 9, E_HANG = 10, E_RAM_DATA = 11, E_DECODE = 12,
               E_STG_DATA = 13, E_CROM_DATA = 14, E_INP_DATA = 15, E_AXIS = 16, E_IRQ = 17, E_BD = 18,
               E_ACIA_D = 19, E_OC = 20, E_LINE = 21;
    task automatic fail(input integer code, input [8 * 8:1] sig);
        begin
            errors = errors + 1;
            if (errors <= 10) begin
                case (code)
                    E_ORDER: $write("ERROR 記録のサイクルが、前のサイクルの終わりより前に始まる");
                    E_VPA_NONE: $write("ERROR VPA が出ない");
                    E_VPA_OTHER: $write("ERROR VPA のサイクルで DTACK か BERR が出た");
                    E_NOT_BERR: $write("ERROR BERR で終わらない");
                    E_NOT_DTACK: $write("ERROR DTACK で終わらない");
                    E_BERR_EDGE: $write("ERROR BERR の縁が違う");
                    E_WAITS: $write("ERROR DTACK の待ちが違う");
                    E_XWN_W: $write("ERROR Staging の書込みの DTACK で XWN が Low でない");
                    E_XWN_R: $write("ERROR Staging の読出しで XWN が Low");
                    E_HANG: $write("ERROR サイクルが終わらない");
                    E_RAM_DATA: $write("ERROR Main RAM の読んだ値が違う");
                    E_STG_DATA: $write("ERROR Staging RAM の読んだ値が違う");
                    E_CROM_DATA: $write("ERROR 文字 ROM の読んだ値が違う");
                    E_INP_DATA: $write("ERROR 入力の窓の読んだ値が違う");
                    E_AXIS: $write("ERROR AXIS の読んだ値が違う");
                    E_IRQ: $write("ERROR 入力の割込みの線が STATUS と ENABLE に合わない");
                    E_BD: $write("ERROR B 基板の側の緩衝器のデータが違う");
                    E_ACIA_D: $write("ERROR ACIA の読出しで D に誰かが出している");
                    E_OC: $write("ERROR 開放コレクタの線が x（出し手が重なる）");
                    E_LINE: $write("ERROR 記録の行が読めない");
                    E_DECODE: $write("ERROR 解読 %0s", sig);
                    default: $write("ERROR %0d", code);
                endcase
                $display("（サイクル %0d、at %0d、番地 %06X、種類 %0s、n %0d）", ncyc, v_at, v_addr, v_kind, v_n);
            end
        end
    endtask

    function [3:0] region_of(input [23:0] ad, input [2:0] f);
        reg [7:0] hi;
        begin
            hi = ad[23:16];
            if (f == 3'd7) region_of = R_IACK;
            else if (hi == 8'h00) region_of = R_ROM;
            else if (hi == 8'h01) region_of = R_CROM;
            else if (hi == 8'h10 || hi == 8'h11) region_of = R_RAM;
            else if (hi == 8'h12) region_of = R_STG;
            else if (hi[7:4] == 4'h4) region_of = R_CART;
            else if (hi >= 8'h20 && hi <= 8'h27 && ad[15:12] == 4'h0) region_of = R_WIN + hi[2:0];
            else if (hi == 8'h28 && ad[15:13] == 3'd0) region_of = R_PRG;
            else region_of = R_NONE;
        end
    endfunction

    // ---------------------------------------------------------------- HSYNC
    reg [63:0] hs [0:NHS - 1];
    integer nhs = 0;
    event hs_go;
    integer h;
    reg [63:0] ps, tps;
    real th, width, gap;
    initial begin
        @hs_go;
        for (h = 0; h < nhs; h = h + 1) begin
            ps = hs[h] * 64'd62500;
            tps = ps / 64'd945;
            if (ps % 64'd945 == 0) tps = tps + 1;
            th = t0 + tps / 1000.0;
            width = 4800.0;
            if (h + 1 < nhs) begin
                gap = (hs[h + 1] - hs[h]) * 62.5 / 945.0;
                if (width > gap / 2.0) width = gap / 2.0;
            end
            if (th < $realtime) begin
                errors = errors + 1;
                $display("ERROR HSYNC %0d の時刻 %0.3f が過ぎている", h, th);
            end
            wait_until(th);
            hsync = 1'b1;
            wait_until(th + width);
            hsync = 1'b0;
        end
    end

    // ---------------------------------------------------------------- 記録の 1 サイクル
    integer seed = 1;
    integer ram_reads = 0, waited = 0, late = 0, stg_reads = 0, crom_reads = 0;
    reg [63:0] next_s0 = 0;

    // 入出力の部：AXIS の替えた時刻と前の値（替えてから AX_WINDOW クロックの間は前の値も認める）、ENABLE の写し
    localparam AX_WINDOW = 14000;
    reg [7:0] ax_now [0:7];
    reg [7:0] ax_prev [0:7];
    reg ax_known [0:7];
    reg [63:0] ax_t [0:7];
    reg [3:0] en_shadow = 4'h0;
    integer inp_reads = 0, inp_irqs = 0, ax_late = 0, bd_reads = 0, bd_writes = 0, npads = 0, naxes = 0, nresets = 0;

    task cycle;
        reg [63:0] e0, f;
        reg [3:0] r;
        integer k, want, sel_w, n_ax;
        reg done, dt, be, vp, xw;
        real das, dds, dneg;
        reg sel, inp, inp_own, bwin, bexp;
        reg [4:0] off;
        begin
            e0 = 2 * v_at;
            if (e0 < next_s0) fail(E_ORDER, "");
            r = region_of(v_addr, v_fc[2:0]);
            // 入力の窓と、映像の窓のレジスタの書込み（0x20–0x27）は入出力の部が答える。B 基板の窓と DSP の
            // プログラムの窓は緩衝器の向こう。拡張の窓も緩衝器を開く
            inp = (r == R_WIN + 6);
            inp_own = inp || (r == R_WIN + 7 && !v_rw && v_addr[11:3] == 9'h004);
            bwin = (r >= R_WIN + 1 && r <= R_WIN + 5) || r == R_PRG;
            bexp = (v_addr[23:20] == 4'h3);
            das = 10.0 + ({$random(seed)} % 60);
            dds = 10.0 + ({$random(seed)} % 60);
            dneg = 10.0 + ({$random(seed)} % 70);
            // S0：番地と FC。STATUS の読出しなら、記録の bit 2 からレベル 5 の線（ACIA の IRQ̅）を決める
            wait_until(T(e0) + 40.0);
            a = v_addr[23:1];
            fc = v_fc[2:0];
            rw = 1'b1;
            if (inp && v_rw && v_addr[11:0] == 12'h018) irq[5] = v_data[2];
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
            // S3：書込みのデータ
            if (!v_rw) begin
                wait_until(T(e0 + 3) + 10.0);
                dout = v_data;
                dout_en = 1'b1;
            end
            // S4：解読を見る
            wait_until(T(e0 + 4) + 3.0);
            check_decode(r);
            if (v_kind == "T") begin
                sel = (r == R_WIN + 0 || r == R_WIN + 1) && win_n[r - R_WIN] === 1'b0;
                if (sel) brg = 1'b1;
            end
            // B 基板の側の読んだ値：緩衝器の向こうに出す
            if (bwin && v_rw && v_kind == "D") begin
                wait_until(T(e0 + 4) + 5.0);
                bdo = v_data;
                bdo_en = 1'b1;
            end
            // 待ちなしのブロックは、S4 の縁の後すぐに DTACK（書込みの UDS・LDS より前のこともある）
            if (v_kind == "D" && v_n == 0 && (r >= R_WIN || r == R_PRG) && !inp_own) begin
                wait_until(T(e0 + 4) + 10.0);
                sel_w = (r == R_PRG) ? prgsn : win_n[r - R_WIN];
                if (sel_w === 0) iodtk = 1'b1;
            end
            if (!v_rw) begin
                wait_until(T(e0 + 4) + dds);
                udsn = ~v_ds[1];
                ldsn = ~v_ds[0];
            end
            // 立下りの縁ごとに DTACK・BERR・VPA を見る
            done = 1'b0;
            k = 0;
            want = (v_kind == "T" || v_kind == "B") ? 63 : v_n;
            while (!done) begin
                f = e0 + 5 + 2 * k;
                if (v_kind == "D" && v_n > 0 && k == v_n && (r >= R_WIN || r == R_PRG) && !inp_own) begin
                    wait_until(T(f - 1) + 10.0);
                    sel_w = (r == R_PRG) ? prgsn : win_n[r - R_WIN];
                    if (sel_w === 0) iodtk = 1'b1;
                end
                wait_until(T(f) - 1.0);
                dt = (dtackn === 1'b0);
                be = (berrn === 1'b0);
                vp = (vpan === 1'b0);
                xw = (xwn === 1'b0);
                if (iodtkn === 1'bx || iovpan === 1'bx) fail(E_OC, "");
                if (v_kind == "V") begin
                    if (k == 0 && !vp) fail(E_VPA_NONE, "");
                    if (dt || be) fail(E_VPA_OTHER, "");
                    if (k == v_n) done = 1'b1;
                end else if (dt || be) begin
                    done = 1'b1;
                    if (v_kind == "B") begin
                        if (!be || dt) fail(E_NOT_BERR, "");
                    end else if (!dt || be) fail(E_NOT_DTACK, "");
                    if (k != want) begin
                        fail(v_kind == "B" ? E_BERR_EDGE : E_WAITS, "");
                        if (errors <= 10) $display("  回路の待ち %0d", k);
                    end
                    if (r == R_STG && !v_rw && !xw) fail(E_XWN_W, "");
                    if (r == R_STG && v_rw && xw) fail(E_XWN_R, "");
                end else if (k > 70) begin
                    fail(E_HANG, "");
                    done = 1'b1;
                end
                k = k + 1;
            end
            f = e0 + 5 + 2 * (k - 1);
            if (r == R_RAM && v_kind == "D" && v_n > 0) waited = waited + 1;
            // B 基板の側に書いた値（緩衝器の向こう）
            if (!v_rw && (bwin || bexp)) begin
                bd_writes = bd_writes + 1;
                if ((v_ds[1] && bd[15:8] !== v_data[15:8]) || (v_ds[0] && bd[7:0] !== v_data[7:0])) begin
                    fail(E_BD, "");
                    if (errors <= 10) $display("  B 基板の側 %04X、記録 %04X", bd, v_data);
                end
            end
            // S7 の立下り：データを取る
            wait_until(T(f + 2) - 1.0);
            if (r == R_RAM && v_rw && v_kind == "D") begin
                ram_reads = ram_reads + 1;
                if ((v_ds[1] && d[15:8] !== v_data[15:8]) || (v_ds[0] && d[7:0] !== v_data[7:0])) begin
                    fail(E_RAM_DATA, "");
                    if (errors <= 10) $display("  回路 %04X、記録 %04X", d, v_data);
                end
            end
            if ((r == R_STG || r == R_CROM) && v_rw && v_kind == "D") begin
                if (r == R_STG) stg_reads = stg_reads + 1;
                else crom_reads = crom_reads + 1;
                if ((v_ds[1] && d[15:8] !== v_data[15:8]) || (v_ds[0] && d[7:0] !== v_data[7:0])) begin
                    fail(r == R_STG ? E_STG_DATA : E_CROM_DATA, "");
                    if (errors <= 10) $display("  回路 %04X、記録 %04X", d, v_data);
                end
            end
            // 入力の窓：PORT・STATUS・ENABLE は 16 bit が同じ。AXIS は替えてから AX_WINDOW の間は前の値でもよい。
            // STATUS を読む時には、入力の割込みの線が、保留と許可（ENABLE の写し）に合う
            if (inp && v_rw && v_kind == "D" && v_addr[11:5] == 7'h00) begin
                off = v_addr[4:0];
                inp_reads = inp_reads + 1;
                if (off >= 5'h04 && off <= 5'h12) begin
                    n_ax = (off - 4) >> 1;
                    if (d !== v_data) begin
                        if (v_at < ax_t[n_ax] + AX_WINDOW && ^d !== 1'bx
                            && (!ax_known[n_ax] || d === {8'h00, ax_prev[n_ax]}))
                            ax_late = ax_late + 1;
                        else begin
                            fail(E_AXIS, "");
                            if (errors <= 10)
                                $display("  回路 %04X、記録 %04X、前の値 %02X（%0d クロック前に替えた）", d, v_data,
                                         ax_prev[n_ax], v_at - ax_t[n_ax]);
                        end
                    end
                end else begin
                    if (d !== v_data) begin
                        fail(E_INP_DATA, "");
                        if (errors <= 10) $display("  回路 %04X、記録 %04X", d, v_data);
                    end
                    if (off == 5'h18 && irqn[1] !== !(|(v_data[3:0] & en_shadow & 4'hB))) begin
                        fail(E_IRQ, "");
                        if (errors <= 10) $display("  線 %b、STATUS %04X、ENABLE %01X", irqn[1], v_data, en_shadow);
                    end
                    if (off == 5'h18 && irqn[1] === 1'b0) inp_irqs = inp_irqs + 1;
                end
            end
            // ACIA の読出し：D15–D8 は誰も出さない（ACIA は入れていない。基板の引上げで H）。D7–D0 も誰も出さない
            if (inp && v_rw && v_kind == "V" && d !== 16'hFFzz) begin
                fail(E_ACIA_D, "");
                if (errors <= 10) $display("  D %04X", d);
            end
            // B 基板の側から読んだ値が 68000 に届く
            if (bwin && v_rw && v_kind == "D") begin
                bd_reads = bd_reads + 1;
                if ((v_ds[1] && d[15:8] !== v_data[15:8]) || (v_ds[0] && d[7:0] !== v_data[7:0])) begin
                    fail(E_BD, "");
                    if (errors <= 10) $display("  回路 %04X、記録 %04X", d, v_data);
                end
            end
            // AS・UDS・LDS を戻す。ブロックもそれを見て答えを引っ込める
            wait_until(T(f + 2) + dneg);
            if (dneg > P) late = late + 1;
            asn = 1'b1;
            udsn = 1'b1;
            ldsn = 1'b1;
            #5.0;
            iodtk = 1'b0;
            brg = 1'b0;
            dout_en = 1'b0;
            bdo_en = 1'b0;
            #5.0;
            rw = 1'b1;
            next_s0 = f + 3;
            if (inp && !v_rw && v_kind == "D" && v_addr[11:0] == 12'h01A) en_shadow = v_data[3:0] & 4'hB;
        end
    endtask

    task check_decode(input [3:0] r);
        integer w;
        reg cart_on;
        begin
            cart_on = (cartpn === 1'b0);
            if (romn !== (r != R_ROM)) fail(E_DECODE, "ROMN");
            if (cromn !== (r != R_CROM)) fail(E_DECODE, "CROMN");
            if (ramn !== (r != R_RAM)) fail(E_DECODE, "RAMN");
            if (stgn !== (r != R_STG)) fail(E_DECODE, "STGN");
            if (cartn !== (r != R_CART)) fail(E_DECODE, "CARTN");
            if (prgsn !== (r != R_PRG)) fail(E_DECODE, "PRGSN");
            if (iackn !== (r != R_IACK)) fail(E_DECODE, "IACKN");
            for (w = 0; w < 8; w = w + 1)
                if (win_n[w] !== (r != R_WIN + w)) fail(E_DECODE, "74LS138");
            if (w1n !== !(r == R_ROM || (r == R_CART && cart_on))) fail(E_DECODE, "W1N");
            if (roen !== !(r == R_ROM && v_rw)) fail(E_DECODE, "ROEN");
            if (crdn !== !(r == R_CART && v_rw)) fail(E_DECODE, "CRDN");
            if (soen !== !(r == R_STG && v_rw)) fail(E_DECODE, "SOEN");
            if (croen !== !(r == R_CROM && v_rw)) fail(E_DECODE, "CROEN");
            // 入出力の部：B 基板への緩衝器（窓 1〜5、DSP のプログラム、拡張）、拡張の窓、ACIA の選択
            if (bden !== !((r >= R_WIN + 1 && r <= R_WIN + 5) || r == R_PRG || v_addr[23:20] == 4'h3))
                fail(E_DECODE, "BDEN");
            if (bdir !== (v_rw == 0)) fail(E_DECODE, "BDIR");
            if (expn !== !(v_addr[23:20] == 4'h3)) fail(E_DECODE, "EXPN");
            if (acs !== (r == R_WIN + 6 && v_addr[11:5] == 7'h00 && (v_addr[4:1] == 4'hA || v_addr[4:1] == 4'hB)))
                fail(E_DECODE, "ACS");
        end
    endtask

    // ---------------------------------------------------------------- 74LS148
    task check_ipl;
        integer m, lv, i;
        begin
            for (m = 0; m < 128; m = m + 1) begin
                irq = m[6:0];
                #1.0;
                lv = 0;
                for (i = 1; i <= 7; i = i + 1)
                    if (m[i - 1]) lv = i;
                if (ipln !== ~lv[2:0]) begin
                    errors = errors + 1;
                    $display("ERROR 74LS148：要求 %07b で IPL %03b", m[6:0], ipln);
                end
            end
            irq = 7'd0;
        end
    endtask

    // ---------------------------------------------------------------- B 基板の側（Fabric）
    integer ffile = 0, frc, fseed = 1;
    integer nfab = 0, fab_reads = 0, fab_writes = 0;
    reg fab_done = 1'b0;
    reg [8 * 4:1] ftag;
    reg [63:0] f_slot, p_slot;
    integer f_port, f_rw, f_word, f_done, p_port, p_rw, p_done;
    reg [15:0] f_addr, f_data, p_addr, f_got, f_want;
    reg have_prev, cont;

    task fab_error(input integer code);
        begin
            errors = errors + 1;
            if (errors <= 10) begin
                case (code)
                    1: $write("ERROR Fabric の記録の行が読めない");
                    2: $write("ERROR Fabric の記録のスロットが昇順でない");
                    3: $write("ERROR port 0 のアクセスが X のスロットにある");
                    4: $write("ERROR Fabric の書込みの FD を Staging の部も出している");
                    5: $write("ERROR Fabric の読んだ値が違う（回路 %04X、記録 %04X）", f_got, f_want);
                    default: $write("ERROR Fabric %0d", code);
                endcase
                $display("（スロット %0d、port %0d、RW %0d、番地 %04X、語 %0d、終わり %0d）", f_slot, f_port, f_rw,
                         f_addr, f_word, f_done);
            end
        end
    endtask

    initial begin : fabric
        wait (started === 1'b1);
        have_prev = 1'b0;
        frc = (ffile != 0) ? $fscanf(ffile, "%s", ftag) : 0;
        while (frc == 1 && ftag == "F" && errors <= 10) begin
            frc = $fscanf(ffile, "%d %d %d %h %d %d %h", f_slot, f_port, f_rw, f_addr, f_word, f_done, f_data);
            if (frc != 7) begin
                fab_error(1);
                fab_done = 1'b1;
                disable fabric;
            end
            if (have_prev && f_slot <= p_slot) fab_error(2);
            if (f_port == 0 && f_slot[0]) fab_error(3);
            // port 9 の読出しの 2 スロット目は、同じアクセスが続く
            cont = have_prev && f_slot == p_slot + 1 && f_port == p_port && f_rw == p_rw && f_addr == p_addr
                   && !p_done;
            if (have_prev) begin
                wait_until(T(4 * (p_slot + 1)) + 5.0);
                fdo_en = 16'h0000;
                if (!cont) begin
                    wait_until(T(4 * (p_slot + 1)) + 5.0 + ({$random(fseed)} % 30));
                    frq0n = 1'b1;
                    frq9n = 1'b1;
                    fpa = $random(fseed);
                    fopw = $random(fseed);
                    fopword = $random(fseed);
                end
            end
            if (!cont) begin
                wait_until(T(4 * f_slot) + 40.0 + ({$random(fseed)} % 31));
                fpa = f_addr;
                fopw = (f_rw == 0);
                fopword = f_word[0];
                wait_until(T(4 * f_slot) + 70.0 + ({$random(fseed)} % 13));
                if (f_port == 0) frq0n = 1'b0;
                else frq9n = 1'b0;
            end
            // port 0 の書込み：U45–U47 が A 基板の側に出す
            if (f_rw == 0 && f_port == 0) begin
                wait_until(T(4 * f_slot) + 134.0);
                if (stg.fdoen !== 1'b1 || stg.rboen !== 1'b1) fab_error(4);
                if (f_word) begin
                    fdo = f_data;
                    fdo_en = 16'hFFFF;
                end else if (!f_addr[0]) begin
                    fdo = {f_data[7:0], ~f_data[7:0]};
                    fdo_en = 16'hFF00;
                end else begin
                    fdo = {~f_data[7:0], f_data[7:0]};
                    fdo_en = 16'h00FF;
                end
                fab_writes = fab_writes + 1;
            end
            // 終わった読出し：IL が次のスロットの頭で取り込む
            if (f_rw == 1 && f_done) begin
                wait_until(T(4 * (f_slot + 1)) - 1.0);
                if (f_port == 9 || (!f_word && !f_addr[0])) begin
                    f_got = {8'h00, fd[15:8]};
                    f_want = {8'h00, f_data[7:0]};
                end else if (!f_word) begin
                    f_got = {8'h00, fd[7:0]};
                    f_want = {8'h00, f_data[7:0]};
                end else begin
                    f_got = fd;
                    f_want = f_data;
                end
                if (f_got !== f_want) fab_error(5);
                fab_reads = fab_reads + 1;
            end
            p_slot = f_slot;
            p_port = f_port;
            p_rw = f_rw;
            p_addr = f_addr;
            p_done = f_done;
            have_prev = 1'b1;
            nfab = nfab + 1;
            frc = $fscanf(ffile, "%s", ftag);
        end
        if (have_prev) begin
            wait_until(T(4 * (p_slot + 1)) + 5.0);
            fdo_en = 16'h0000;
            frq0n = 1'b1;
            frq9n = 1'b1;
        end
        fab_done = 1'b1;
    end

    // ---------------------------------------------------------------- RESET 命令（124 クロック）
    reg [63:0] rst_at = 0;
    event rst_go;
    always @(rst_go) begin
        reset_cpu = 1'b1;
        wait_until(T(2 * (rst_at + 124)) + 20.0);
        reset_cpu = 1'b0;
    end

    // ---------------------------------------------------------------- 本体
    integer tfile, rc, tmp, w, stg_bad = 0;
    reg [8 * 4:1] tag;
    reg [8 * 1024:1] fname;
    reg [7:0] stg_want [0:65535];
    reg stg_check = 1'b0;
    reg [15:0] got16, want16;
    reg [63:0] e_at;
    integer e_n;
    reg [7:0] e_a, e_b, e_v;
    initial begin
        for (w = 0; w < 8; w = w + 1) begin
            ax_now[w] = 8'h00;
            ax_prev[w] = 8'h00;
            ax_known[w] = 1'b0;
            ax_t[w] = 0;
        end
        if (!$value$plusargs("trace=%s", fname)) begin
            $display("RESULT FAIL +trace がない");
            $finish;
        end
        if ($value$plusargs("seed=%d", tmp)) seed = tmp;
        fseed = seed + 7919;
        io.u17.seed = seed + 104729;
        tfile = $fopen(fname, "r");
        if (tfile == 0) begin
            $display("RESULT FAIL 記録を開けない");
            $finish;
        end
        if ($value$plusargs("fab=%s", fname)) begin
            ffile = $fopen(fname, "r");
            if (ffile == 0) begin
                $display("RESULT FAIL Fabric の記録を開けない");
                $finish;
            end
        end
        if ($value$plusargs("crom=%s", fname)) $readmemh(fname, stg.rom.mem);
        if ($value$plusargs("stg=%s", fname)) begin
            $readmemh(fname, stg_want);
            stg_check = 1'b1;
        end
        check_ipl;
        // 頭：V、P、W、H（C・I・X・R の前に全部）
        rc = $fscanf(tfile, "%s", tag);
        while (rc == 1 && tag != "C" && tag != "I" && tag != "X" && tag != "R") begin
            if (tag == "H") begin
                rc = $fscanf(tfile, "%d", hs[nhs]);
                if (nhs > 0 && hs[nhs] <= hs[nhs - 1]) begin
                    errors = errors + 1;
                    $display("ERROR HSYNC の時刻が昇順でない（%0d）", nhs);
                end
                nhs = nhs + 1;
            end else begin
                rc = $fscanf(tfile, "%d", tmp);
                if (tag == "P") cartpn = (tmp == 0);
                else if (tag == "W" && tmp != 1) begin
                    errors = errors + 1;
                    $display("ERROR 見張りを切った記録は回せない");
                end else if (tag == "V" && tmp != 3) begin
                    errors = errors + 1;
                    $display("ERROR 記録の形式の版 %0d", tmp);
                end
            end
            rc = $fscanf(tfile, "%s", tag);
        end
        // 電源投入：RC が上がり、RESN が上がった後の最初の縁が縁 0
        #1000.0 por_rc = 1'b1;
        @go;
        -> hs_go;
        while (rc == 1 && (tag == "C" || tag == "I" || tag == "X" || tag == "R") && errors <= 10) begin
            if (tag == "C") begin
                rc = $fscanf(tfile, "%d %h %d %d %d %s %d %h", v_at, v_addr, v_fc, v_ds, v_rw, v_kind, v_n, v_data);
                if (rc != 8) begin
                    errors = errors + 1;
                    $display("ERROR 記録の行が読めない（サイクル %0d）", ncyc);
                end else begin
                    cycle;
                    ncyc = ncyc + 1;
                end
            end else begin
                // 入出力の部の出来事：その CPU クロックの縁の 20 ns 後に入れる
                if (tag == "I") rc = $fscanf(tfile, "%d %h %h", e_at, e_a, e_b) == 3;
                else if (tag == "X") rc = $fscanf(tfile, "%d %d %h", e_at, e_n, e_v) == 3 && e_n >= 0 && e_n < 8;
                else rc = $fscanf(tfile, "%d", e_at) == 1;
                if (rc != 1) fail(E_LINE, tag);
                else begin
                    if (2 * e_at < next_s0) fail(E_ORDER, tag);
                    wait_until(T(2 * e_at) + 20.0);
                    if (tag == "I") begin
                        pad_a = e_a;
                        pad_b = e_b;
                        npads = npads + 1;
                    end else if (tag == "X") begin
                        ax_prev[e_n] = ax_now[e_n];
                        ax_known[e_n] = 1'b1;
                        ax_now[e_n] = e_v;
                        ax_t[e_n] = e_at;
                        ain[8 * ((e_n + 2) % 8) +: 8] = e_v;   // AXISn は IN((n＋2) mod 8)
                        naxes = naxes + 1;
                    end else begin
                        rst_at = e_at;
                        -> rst_go;
                        en_shadow = 4'h0;
                        next_s0 = 2 * (e_at + 124);
                        nresets = nresets + 1;
                    end
                end
            end
            rc = $fscanf(tfile, "%s", tag);
        end
        wait (fab_done === 1'b1);
        #(10 * P);
        dut.ram[0].chip.final_check;
        errors = errors + dut.ram[0].chip.errors + stg.total_errors(0) + io.u17.errors;
        if (io.u17.errors != 0) $display("ERROR ADC0809 の START・ALE の幅か番地のセットアップ（%0d）", io.u17.errors);
        // AXIS の掃引が進む（1 周は約 1.2 ms）
        if ($realtime - t0 > 3.0e6 && io.u17.conversions < 8) begin
            errors = errors + 1;
            $display("ERROR AXIS の掃引が進まない（変換 %0d）", io.u17.conversions);
        end
        // 終わりの Staging RAM の中身
        if (stg_check)
            for (w = 0; w < 32768; w = w + 1) begin
                got16 = stg.peek(w[14:0]);
                want16 = {stg_want[2 * w], stg_want[2 * w + 1]};
                if (got16 !== want16) begin
                    errors = errors + 1;
                    stg_bad = stg_bad + 1;
                    if (stg_bad <= 5)
                        $display("ERROR 終わりの Staging RAM の %04X：回路 %04X、記録 %04X", 2 * w, got16, want16);
                end
            end
        if (errors == 0)
            $display("RESULT PASS cycles=%0d hsync=%0d ram_reads=%0d waited=%0d late=%0d stg_reads=%0d crom_reads=%0d fab=%0d fab_reads=%0d fab_writes=%0d inp_reads=%0d inp_irqs=%0d ax_late=%0d pads=%0d axes=%0d resets=%0d conv=%0d bd_reads=%0d bd_writes=%0d",
                     ncyc, nhs, ram_reads, waited, late, stg_reads, crom_reads, nfab, fab_reads, fab_writes,
                     inp_reads, inp_irqs, ax_late, npads, naxes, nresets, io.u17.conversions, bd_reads, bd_writes);
        else
            $display("RESULT FAIL errors=%0d cycles=%0d", errors, ncyc);
        $finish;
    end
endmodule

`default_nettype wire
