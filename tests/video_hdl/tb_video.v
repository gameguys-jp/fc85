// A 基板の映像の部の試験台（DR-167）。エミュレータの記録（emulator/crates/board/tests/video_trace.rs の頭の注の形式）
// を読み、ACRTC（HD63484）と 68000 の代わりをして video を動かし、出てきたものを記録と比べる。
//
//   vvp tb_video.vvp +vid=<名前>.vid +cpu=<名前>.cpu +vram0=<名前>.vram0.hex +vram=<名前>.vram.hex [+seed=<数>]
//       [+as_late]
//
// - 時刻：core の時刻 x は OFF＋(x−T)×62.5/945 ns（T は記録の最初の 2CLK の立上り）。16 MHz の縁 n は core の n×945、
//   21.47727 MHz の立上りは記録の頭から 704 ごと（VTM が 4 分周して 2CLK を作り、その立上りが記録の 2CLK の時刻に
//   来る）。記録の前に、何もしないメモリサイクルを 2 つ（記録が後半の 2CLK から始まれば、前半を 1 つ足す）置く。
// - ACRTC：メモリサイクル（`M`）の頭 φ0（前半の 2CLK の立上りの 2 つ前の 21 MHz の立上り。2CLK の立下り）の 30 ns
//   後に MCYC・AS（表示の読出し、リフレッシュ、属性、描画）・DRAW・MRD、60 ns 後に MAD・MA（番地。リフレッシュは
//   MAD7–0 に行、属性は 20 bit。AS のないサイクルは前の値のまま。前の描画の読出しの 74S244 が φ1 で戻った後）、
//   φ4 の 30 ns 後に MCYC・AS を戻し、描画の読出しなら MAD を離し、書込みならデータを出す（video.md §03・§09）。
//   HSYNC・VSYNC・DISP・CUD は前半の 2CLK の立上りの 1 ps 後（エミュレータが変える時刻。同じ時刻の 16 MHz の縁には
//   取り込ませない）。`S` の 2CLK は MCYC を上げたまま AS を出さない。
// - 68000：映像の窓のバスサイクルを tb_hostbus.v と同じ時刻で出す（S0 は縁 2at。ストローブの遅れは乱数、+seed）。
//   AS は S7 の立下りの 10〜50 ns 後に戻し、次の S0 の縁で High に見えるようにする（エミュレータは AS の戻りを S0 の
//   縁で見るとした [P]。video.md §12）。+as_late なら 79 ns まで遅らせ、写しの始まりが 1 スロット遅れて待ちが 2 増える
//   ものが出る。
//   窓の選択（74LS138 の出力 7）は AS と番地から作る。レジスタ（0x20–0x27）の書込みの DTACK は入出力の部の WQ
//   なので、試験台が 1 ウェイトで出す。RESET 命令（`R`）は、124 クロックの間 RESET の線を下げる。
// - 比べること：
//   - 画素：ドット d の色（記録）を、ドット d＋2 の 2CLK の立上り＋2τ＋10 ns の RGB と。表のパレットの番地か WE が
//     切り替わっている間（DIRECT の書込みと写し。FSN か WFN が Low）が [t(d)−100 ns, t(d＋2)＋τ＋10 ns] にかかる
//     画素は飛ばす（エミュレータは 2CLK の時刻の縁の後の状態で見る [P]）。
//   - 表示のラッチ（74LS377×2）が取った語と、描画の読出しで ACRTC に返る語を、影の VRAM（vram0 から始め、描画の
//     書込みを足す）と。終わりの VRAM（DRAM の中身と影）を vram と。DRAM の時間（hm4864 の CHECK）。2CLK の位相。
//   - 2CLK ごと（次の立上りの 1 ns 前）の LINE・VBlank・HBlank と、VBL・HBL の保留（エミュレータのその 2CLK の値か、
//     1 つ前の値。VIDEO_IRQ・LINE_CMP の書込みと RESET の前後は飛ばす）。
//   - 同期（VSY の CSYNC・BFP・PCP）を、DCK ごとに規則（video.md §06）と。
//   - CPU：DTACK の待ち（パレットの書込み、VIDEO_IRQ・LINE の読出し）、読んだ値（エミュレータは S0 のころに読み、
//     回路は S7 で取るので、S0 の 300 ns 前から後に変わったビットは違ってよい）、バスエラーのサイクルで DTACK が
//     出ない、IODTKN が x にならない（出し手が重ならない）。
//
// 最初の食い違いから 10 件まで出し、終わりに RESULT PASS か RESULT FAIL を 1 行出す。

`timescale 1ns / 1ps
`default_nettype none

module tb_video;
    localparam real U = 62.5 / 945.0;   // core の時刻の単位（ns）
    localparam real C2 = 2816.0;        // 2CLK の周期（core）
    localparam real CT = 704.0;         // 21.47727 MHz の周期（core）
    localparam real OFF = 2000.0;       // 記録の最初の 2CLK の立上り（ns）
    localparam R = 64;                  // 2CLK の記録の輪

    real t0c = 0.0;
    reg started = 1'b0;
    reg finished = 1'b0;

    function real tt(input real x);
        tt = OFF + (x - t0c) * U;
    endfunction
    // 16 MHz の縁 n
    function real T(input real n);
        T = OFF + (945.0 * n - t0c) * U;
    endfunction
    // 2CLK k の立上り（core）
    function real tk(input integer k);
        tk = t0c + C2 * k;
    endfunction
    function integer ri(input integer k);
        ri = ((k % R) + R) % R;
    endfunction
    // いくつもの流れから呼ぶ task は automatic にする（Icarus は task の呼出しを別の流れにするので、同じ時刻に
    // 2 つの流れが呼ぶと、静的な引数が後の呼出しの値で上書きされる）
    task automatic wait_until(input real t);
        if (t > $realtime) #(t - $realtime);
    endtask

    // ---------------------------------------------------------------- 食い違い
    integer errors = 0;
    // 食い違いの種類（Icarus は task に渡した日本語の文字列を崩すので、番号で渡して書式で出す）
    localparam E_PIXEL = 1, E_LATCH = 2, E_DRAWRD = 3, E_STATE = 4, E_PEND = 5, E_SYNC = 6, E_WAITS = 7,
               E_NOT_DTACK = 8, E_BERR_DTACK = 9, E_READ = 10, E_OC = 11, E_ORDER = 12, E_LINE = 13,
               E_VRAM = 14, E_SHADOW = 15, E_DRAM = 16, E_CLK2 = 17, E_OPEN = 18;
    task automatic fail(input integer code);
        begin
            errors = errors + 1;
            if (errors <= 10) begin
                case (code)
                    E_PIXEL: $write("ERROR 画素の色が違う");
                    E_LATCH: $write("ERROR 表示のラッチの語が違う");
                    E_DRAWRD: $write("ERROR 描画の読出しの語が違う");
                    E_STATE: $write("ERROR LINE・VBlank・HBlank が違う");
                    E_PEND: $write("ERROR 映像の割込みの保留が違う");
                    E_SYNC: $write("ERROR 同期（CSYNC・BFP・PCP）が規則と違う");
                    E_WAITS: $write("ERROR DTACK の待ちが違う");
                    E_NOT_DTACK: $write("ERROR DTACK が出ない");
                    E_BERR_DTACK: $write("ERROR バスエラーのサイクルで DTACK が出た");
                    E_READ: $write("ERROR 読んだ値が違う");
                    E_OC: $write("ERROR IODTKN が x（出し手が重なる）");
                    E_ORDER: $write("ERROR 記録のサイクルが、前のサイクルの終わりより前に始まる");
                    E_LINE: $write("ERROR 記録の行が読めない");
                    E_VRAM: $write("ERROR 終わりの VRAM（DRAM）が違う");
                    E_SHADOW: $write("ERROR 終わりの VRAM（影）が違う");
                    E_DRAM: $write("ERROR DRAM の時間");
                    E_CLK2: $write("ERROR 2CLK の位相が記録と違う");
                    E_OPEN: $write("ERROR ファイルを開けない");
                    default: $write("ERROR %0d", code);
                endcase
                $display("（%0.1f ns）", $realtime);
            end
        end
    endtask

    // ---------------------------------------------------------------- クロック
    reg c21 = 1'b0, c16 = 1'b0, clk8 = 1'b0, f0 = 1'b0;
    real c21_first = 0.0;   // 最初の 21 MHz の立上り（core）
    integer n0 = 0;         // 最初の 16 MHz の縁

    initial begin : gen_c21
        integer j;
        real t;
        wait (started === 1'b1);
        for (j = 0; !finished; j = j + 1) begin
            t = tt(c21_first + CT * j);
            wait_until(t);
            c21 = 1'b1;
            wait_until(t + CT * U / 2.0);
            c21 = 1'b0;
        end
    end

    // CLK8 は偶数の縁で上がり（偶数の縁の前は L）、F1F0 は CPU の立上り R の後に R mod 4（F0 は偶数の縁 n で
    // n/2 の bit 0 になる。縁 4m の前は 1）。hostbus.md §03
    initial begin : gen_c16
        integer n;
        real t;
        wait (started === 1'b1);
        for (n = n0; !finished; n = n + 1) begin
            t = T(n);
            wait_until(t);
            c16 = 1'b1;
            wait_until(t + 8.0);
            clk8 = ~n[0];
            if (!n[0]) f0 = (n / 2) & 1;
            wait_until(t + 31.25);
            c16 = 1'b0;
        end
    end

    // ---------------------------------------------------------------- 回路
    reg mcyc = 1'b1, mrd = 1'b1, draw = 1'b1, asn_v = 1'b1;
    reg hsync = 1'b0, vsync = 1'b0, disp1n = 1'b1, disp2n = 1'b1, cud1n = 1'b1, cud2n = 1'b1;
    reg [15:0] mad_o = 16'h0000;
    reg mad_en = 1'b1;
    reg [3:0] ma = 4'h0;
    wire [15:0] mad;
    assign mad = mad_en ? mad_o : 16'hzzzz;

    reg [23:1] a = 23'h000000;
    reg asn = 1'b1, udsn = 1'b1, ldsn = 1'b1, rw = 1'b1, rstn = 1'b0;
    reg [15:0] dout = 16'h0000;
    reg dout_en = 1'b0;
    wire [15:0] d;
    assign d = dout_en ? dout : 16'hzzzz;
    reg iodtk = 1'b0;
    tri1 iodtkn;
    assign iodtkn = iodtk ? 1'b0 : 1'bz;
    tri1 irq6n;
    tri0 [11:0] rgb;
    wire vwinn = ~(~asn & (a[23:16] == 8'h27) & (a[15:12] == 4'h0));
    wire clk2, csync, bfpn, pcpn;

    video dut (
        .c21(c21), .mcyc(mcyc), .mrd(mrd), .draw(draw), .hsync(hsync), .vsync(vsync), .asn_v(asn_v),
        .disp1n(disp1n), .disp2n(disp2n), .cud1n(cud1n), .cud2n(cud2n), .mad(mad), .ma(ma), .clk2(clk2),
        .c16(c16), .clk8(clk8), .f0(f0), .a(a[11:1]), .vwinn(vwinn), .asn(asn), .udsn(udsn), .ldsn(ldsn),
        .rw(rw), .rstn(rstn), .d(d), .iodtkn(iodtkn), .irq6n(irq6n), .rgb(rgb), .csync(csync), .bfpn(bfpn),
        .pcpn(pcpn));

    // ---------------------------------------------------------------- 見張り
    // 表のパレットの番地か WE が切り替わっている間（FSN か WFN が Low）
    wire fs_act = (dut.fsn === 1'b0) || (dut.wfn === 1'b0);
    real fs_since = -1.0e12, fs_end = -1.0e12;
    reg fs_on = 1'b0;
    always @(fs_act)
        if (fs_act) begin
            if (!fs_on) fs_since = $realtime;
            fs_on = 1'b1;
        end else begin
            if (fs_on) fs_end = $realtime;
            fs_on = 1'b0;
        end
    function fs_overlap(input real lo, input real hi);
        fs_overlap = (fs_on && fs_since <= hi) || fs_end >= lo;
    endfunction

    // VIDEO_IRQ と LINE の読出しの元の値と、ビットごとの変わった時刻
    wire [15:0] irq_src = {dut.vb, dut.hb, 4'b0000, ~dut.hblpn, ~dut.vblpn, 5'b00000, dut.en2, dut.en1, dut.en0};
    wire [15:0] line_src = {7'b0000000, dut.l8, dut.line_lo};
    real irq_chg [0:15];
    real line_chg [0:15];
    reg [15:0] irq_prev = 16'h0000, line_prev = 16'h0000;
    integer bi, bj;
    initial for (bi = 0; bi < 16; bi = bi + 1) begin
        irq_chg[bi] = -1.0e12;
        line_chg[bi] = -1.0e12;
    end
    always @(irq_src) begin
        for (bi = 0; bi < 16; bi = bi + 1)
            if (irq_src[bi] !== irq_prev[bi]) irq_chg[bi] = $realtime;
        irq_prev = irq_src;
    end
    always @(line_src) begin
        for (bj = 0; bj < 16; bj = bj + 1)
            if (line_src[bj] !== line_prev[bj]) line_chg[bj] = $realtime;
        line_prev = line_src;
    end

    // 保留を比べない時間（VIDEO_IRQ・LINE_CMP の書込み、RESET）
    real win_lo [0:7];
    real win_hi [0:7];
    integer nwin = 0;
    initial for (bi = 0; bi < 8; bi = bi + 1) begin
        win_lo[bi] = 1.0e12;
        win_hi[bi] = -1.0e12;
    end
    task add_window(input real lo, input real hi);
        begin
            win_lo[nwin % 8] = lo;
            win_hi[nwin % 8] = hi;
            nwin = nwin + 1;
        end
    endtask
    function in_window(input real x);
        integer i;
        begin
            in_window = 1'b0;
            for (i = 0; i < 8; i = i + 1)
                if (win_lo[i] <= x && x <= win_hi[i]) in_window = 1'b1;
        end
    endfunction

    // 同期（VSY）：DCK ごとに、HSYNC の終わりからの数（15 で止まる）と規則（video.md §06）
    reg [3:0] vk = 4'd0, vk_old;
    reg vs_h, vs_v;
    integer n_sync = 0;
    always @(posedge dut.dck) begin
        vs_h = hsync;
        vs_v = vsync;
        vk_old = vk;
        vk = !vs_h ? 4'd0 : (vk == 4'd15 ? 4'd15 : vk + 4'd1);
        #20.0;
        n_sync = n_sync + 1;
        if (csync !== ~(vs_h ^ vs_v) || bfpn !== ~(vs_h & vs_v & vk_old >= 4'd1 & vk_old <= 4'd13)
            || pcpn !== ~(vs_h & vs_v & vk_old >= 4'd5 & vk_old <= 4'd13)) begin
            fail(E_SYNC);
            if (errors <= 10)
                $display("  HSYNC %b、VSYNC %b、数 %0d：CSYNC %b、BFPN %b、PCPN %b", vs_h, vs_v, vk_old, csync, bfpn,
                         pcpn);
        end
    end

    // ---------------------------------------------------------------- ACRTC（記録の .vid）
    reg [15:0] shadow [0:65535];
    reg [15:0] vfinal [0:65535];
    reg [11:0] r_color [0:R - 1];
    reg [12:0] r_state [0:R - 1];
    integer vfile = 0, cfile = 0, vrc;
    reg [8 * 4:1] vtag;
    reg s_first = 1'b0;
    integer k_cur = 0;          // 次の 2CLK の番号（記録の最初の 2CLK が 0）
    integer k_end = 0;          // 記録の終わりの 2CLK の番号
    reg drv_done = 1'b0;
    integer p_kind = 0;         // 前のメモリサイクル
    reg [19:0] p_addr = 20'h00000;
    reg [15:0] p_data = 16'h0000;
    integer n_mcyc = 0, n_fetch = 0, n_dread = 0, n_dwrite = 0, n_single = 0;
    integer m_pins, m_kind, m_n, m_c0, m_c1, m_s0, m_s1;
    reg [19:0] m_addr;
    reg [15:0] m_data;

    task set_pins(input [7:0] p);
        begin
            hsync = ~p[0];
            vsync = ~p[1];
            disp1n = ~p[2];
            disp2n = ~p[3];
            cud1n = ~p[4];
            cud2n = ~p[5];
        end
    endtask

    // 前のメモリサイクルの終わり（次の φ0）：描画の読出しの語（ACRTC が 2CLK↓ で取る）、表示のラッチ（COEN↑）、
    // 描画の書込みを影に足す
    task finish_prev(input real phi0);
        reg [15:0] w;
        begin
            if (p_kind == 6) begin
                wait_until(tt(phi0) + 5.0);
                w = shadow[p_addr[15:0]];
                n_dread = n_dread + 1;
                if (mad !== w) begin
                    fail(E_DRAWRD);
                    if (errors <= 10) $display("  番地 %05X：回路 %04X、影 %04X", p_addr, mad, w);
                end
            end else if (p_kind == 1) begin
                wait_until(tt(phi0) + 20.0);
                w = shadow[p_addr[15:0]];
                n_fetch = n_fetch + 1;
                if (dut.lq !== w) begin
                    fail(E_LATCH);
                    if (errors <= 10) $display("  番地 %05X：回路 %04X、影 %04X", p_addr, dut.lq, w);
                end
            end else if (p_kind == 7) begin
                wait_until(tt(phi0) + 20.0);
                shadow[p_addr[15:0]] = p_data;
                n_dwrite = n_dwrite + 1;
            end
            p_kind = 0;
        end
    endtask

    // メモリサイクル（2CLK k_cur・k_cur＋1）
    task mcycle(input integer kind, input [19:0] addr, input [15:0] data, input [7:0] pins);
        real tf, phi0;
        reg as_kind;
        begin
            tf = tk(k_cur);
            phi0 = tf - 1408.0;
            finish_prev(phi0);
            as_kind = (kind == 1 || kind >= 4);
            wait_until(tt(phi0) + 30.0);
            mcyc = 1'b0;
            if (as_kind) asn_v = 1'b0;
            draw = !(kind == 6 || kind == 7);
            mrd = !(kind == 7);
            wait_until(tt(phi0) + 60.0);
            mad_en = 1'b1;
            if (as_kind) begin
                mad_o = (kind == 4) ? {8'h00, addr[7:0]} : addr[15:0];
                ma = (kind == 4) ? 4'h0 : addr[19:16];
            end
            if (k_cur >= 0) begin
                wait_until(tt(tf) + 0.001);
                set_pins(pins);
            end
            wait_until(tt(tf + 1408.0) + 30.0);
            mcyc = 1'b1;
            asn_v = 1'b1;
            if (kind == 6) mad_en = 1'b0;
            if (kind == 7) mad_o = data;
            p_kind = kind;
            p_addr = addr;
            p_data = data;
            k_cur = k_cur + 2;
            n_mcyc = n_mcyc + 1;
        end
    endtask

    // 組にならない 2CLK（MCYC は上げたまま、AS なし）。pre が 1 なら記録の前に置く前半（MCYC を下げる）
    task single(input [7:0] pins, input pre);
        real t, phi;
        begin
            t = tk(k_cur);
            phi = t - 1408.0;
            finish_prev(phi);
            wait_until(tt(phi) + 30.0);
            mcyc = pre ? 1'b0 : 1'b1;
            asn_v = 1'b1;
            draw = 1'b1;
            mrd = 1'b1;
            if (!pre) begin
                wait_until(tt(t) + 0.001);
                set_pins(pins);
                n_single = n_single + 1;
            end
            k_cur = k_cur + 1;
        end
    endtask

    initial begin : acrtc
        integer i;
        wait (started === 1'b1);
        // 記録の前：何もしないメモリサイクル（HSYNC・VSYNC は Low のまま）
        k_cur = -(4 + s_first);
        for (i = -R; i < 0; i = i + 1) begin
            r_color[ri(i)] = 12'h000;
            r_state[ri(i)] = 13'h0400;
        end
        mcycle(0, 20'h00000, 16'h0000, 8'h03);
        mcycle(0, 20'h00000, 16'h0000, 8'h03);
        if (s_first) single(8'h03, 1'b1);
        while (vrc == 1 && errors <= 10) begin
            if (vtag == "M") begin
                vrc = $fscanf(vfile, "%h %d %h %h %h %h %h %h", m_pins, m_kind, m_addr, m_data, m_c0, m_c1, m_s0,
                              m_s1);
                if (vrc != 8) begin
                    fail(E_LINE);
                    vrc = 0;
                end else begin
                    r_color[ri(k_cur)] = m_c0;
                    r_color[ri(k_cur + 1)] = m_c1;
                    r_state[ri(k_cur)] = m_s0;
                    r_state[ri(k_cur + 1)] = m_s1;
                    mcycle(m_kind, m_addr, m_data, m_pins);
                end
            end else if (vtag == "N") begin
                vrc = $fscanf(vfile, "%d", m_n);
                if (vrc != 1) begin
                    fail(E_LINE);
                    vrc = 0;
                end else
                    for (i = 0; i < m_n && errors <= 10; i = i + 1) begin
                        r_color[ri(k_cur)] = m_c0;
                        r_color[ri(k_cur + 1)] = m_c1;
                        r_state[ri(k_cur)] = m_s0;
                        r_state[ri(k_cur + 1)] = m_s1;
                        mcycle(m_kind, m_addr, m_data, m_pins);
                    end
            end else if (vtag == "S") begin
                vrc = $fscanf(vfile, "%h %h %h", m_pins, m_c0, m_s0);
                if (vrc != 3) begin
                    fail(E_LINE);
                    vrc = 0;
                end else begin
                    r_color[ri(k_cur)] = m_c0;
                    r_state[ri(k_cur)] = m_s0;
                    single(m_pins, 1'b0);
                end
            end else begin
                fail(E_LINE);
                vrc = 0;
            end
            if (vrc != 0) vrc = $fscanf(vfile, "%s", vtag);
        end
        // 記録の後も、終えるまで何もしないメモリサイクルを続ける（MCYC を止めると VTM の位相が崩れる）
        k_end = k_cur;
        finish_prev(tk(k_cur) - 1408.0);
        drv_done = 1'b1;
        while (!finished) mcycle(0, 20'h00000, 16'h0000, 8'h03);
    end

    // ---------------------------------------------------------------- 2CLK ごとの確かめ
    reg [12:0] c_state [0:R - 1];
    reg chk_done = 1'b0;
    integer n_px = 0, n_px_lit = 0, n_px_skip = 0, n_state = 0, n_pend_skip = 0, n_pend = 0;

    task cmp_state(input integer j);
        reg [12:0] c, e, ep;
        begin
            c = c_state[ri(j)];
            e = r_state[ri(j)];
            ep = r_state[ri(j - 1)];
            n_state = n_state + 1;
            if (c[10:0] !== e[10:0]) begin
                fail(E_STATE);
                if (errors <= 10)
                    $display("  2CLK %0d：回路 LINE %0d・VB %b・HB %b、記録 LINE %0d・VB %b・HB %b", j, c[8:0], c[9],
                             c[10], e[8:0], e[9], e[10]);
            end
            if (c[12:11] != 2'b00 || e[12:11] != 2'b00) n_pend = n_pend + 1;
            if (c[12:11] !== e[12:11] && c[12:11] !== ep[12:11]) begin
                if (in_window(tt(tk(j + 1)) - 1.0)) n_pend_skip = n_pend_skip + 1;
                else begin
                    fail(E_PEND);
                    if (errors <= 10)
                        $display("  2CLK %0d：回路 HBL %b・VBL %b、記録 HBL %b・VBL %b（前 %b・%b）", j, c[12], c[11],
                                 e[12], e[11], ep[12], ep[11]);
                end
            end
        end
    endtask

    initial begin : checker
        integer k, j;
        reg [11:0] want;
        wait (started === 1'b1);
        k = 0;
        while (!(drv_done && k >= k_end)) begin
            // 2CLK の立上り（VTM の P1）
            wait_until(tt(tk(k)) + 5.0);
            if (clk2 !== 1'b1) begin
                fail(E_CLK2);
                if (errors <= 10) $display("  2CLK %0d の立上りの 5 ns 後に %b", k, clk2);
            end
            // 画素：ドット k−2 は、ドット k の 2CLK の立上り＋2τ に画素のレジスタから出る
            wait_until(tt(tk(k) + 1408.0) + 10.0);
            if (k >= 4) begin
                want = r_color[ri(k - 2)];
                if (fs_overlap(tt(tk(k - 2)) - 100.0, tt(tk(k) + CT) + 10.0)) n_px_skip = n_px_skip + 1;
                else begin
                    n_px = n_px + 1;
                    if (want != 12'h000) n_px_lit = n_px_lit + 1;
                    if (rgb !== want) begin
                        fail(E_PIXEL);
                        if (errors <= 10) $display("  ドット（2CLK）%0d：回路 %03X、記録 %03X", k - 2, rgb, want);
                    end
                end
            end
            // 状態：2CLK k の後（次の立上りの 1 ns 前）。比べるのは 8 つ後（その間の CPU の書込みを知ってから）
            wait_until(tt(tk(k + 1)) - 1.0);
            if (clk2 !== 1'b0) begin
                fail(E_CLK2);
                if (errors <= 10) $display("  2CLK %0d の次の立上りの 1 ns 前に %b", k, clk2);
            end
            c_state[ri(k)] = {~dut.hblpn, ~dut.vblpn, dut.hb, dut.vb, dut.l8, dut.line_lo};
            if (k >= 8) cmp_state(k - 8);
            k = k + 1;
        end
        for (j = (k >= 8 ? k - 8 : 0); j < k; j = j + 1) cmp_state(j);
        chk_done = 1'b1;
    end

    // ---------------------------------------------------------------- 68000（記録の .cpu）
    integer seed = 1;
    reg [8 * 4:1] ctag;
    integer crc;
    integer v_at, v_ds, v_rw, v_n;
    reg [23:0] v_addr;
    reg [8 * 2:1] v_kind;
    reg [15:0] v_data;
    integer ncyc = 0, n_pal = 0, n_rd = 0, n_rd_late = 0, n_berr = 0, n_regw = 0, n_rst = 0;
    integer next_s0 = -1000000000;
    reg cpu_done = 1'b0;
    reg as_late = 1'b0;     // +as_late：AS を S7 の立下りの 79 ns 後まで遅らせて戻す（次の S0 の縁にまだ Low に見える）

    task cpu_cycle;
        integer e0, f, k, b;
        reg dt, done, regw, late;
        real das, dds, dneg, chg;
        reg [15:0] got, diff;
        begin
            e0 = 2 * v_at;
            if (e0 < next_s0) fail(E_ORDER);
            regw = !v_rw && v_addr[11:3] == 9'h004;
            das = 10.0 + ({$random(seed)} % 60);
            dds = 10.0 + ({$random(seed)} % 60);
            dneg = 10.0 + ({$random(seed)} % (as_late ? 70 : 41));
            // VIDEO_IRQ・LINE_CMP の書込みは、エミュレータが S0 のころ、回路が DS の間の縁で取る
            if (!v_rw && (v_addr[11:0] == 12'h022 || v_addr[11:0] == 12'h026))
                add_window(T(e0) - 300.0, T(e0 + 20) + 300.0);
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
            // 立下りの縁ごとに DTACK を見る（レジスタの書込みは、入出力の部の WQ の代わりに 1 ウェイトで出す）
            done = 1'b0;
            k = 0;
            while (!done) begin
                f = e0 + 5 + 2 * k;
                if (regw && v_kind == "D" && k == 1) begin
                    wait_until(T(f - 1) + 10.0);
                    iodtk = 1'b1;
                end
                wait_until(T(f) - 1.0);
                if (iodtkn === 1'bx) fail(E_OC);
                dt = (iodtkn === 1'b0);
                if (v_kind == "B") begin
                    if (dt) begin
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
                diff = got ^ v_data;
                late = 1'b0;
                if (^got === 1'bx) begin
                    fail(E_READ);
                    if (errors <= 10) $display("  at %0d、番地 %06X：回路 %04X、記録 %04X", v_at, v_addr, got, v_data);
                end else if (diff != 16'h0000) begin
                    for (b = 0; b < 16; b = b + 1)
                        if (diff[b]) begin
                            chg = v_addr[2] ? line_chg[b] : irq_chg[b];
                            if (chg >= T(e0) - 300.0) late = 1'b1;
                            else begin
                                fail(E_READ);
                                if (errors <= 10)
                                    $display("  at %0d、番地 %06X、bit %0d：回路 %04X、記録 %04X", v_at, v_addr, b, got,
                                             v_data);
                            end
                        end
                end
                if (late) n_rd_late = n_rd_late + 1;
                n_rd = n_rd + 1;
            end
            // AS・UDS・LDS を戻す
            wait_until(T(f + 2) + dneg);
            asn = 1'b1;
            udsn = 1'b1;
            ldsn = 1'b1;
            #5.0;
            iodtk = 1'b0;
            dout_en = 1'b0;
            #5.0;
            rw = 1'b1;
            next_s0 = f + 3;
            if (v_kind == "B") n_berr = n_berr + 1;
            else if (regw) n_regw = n_regw + 1;
            else if (!v_rw) n_pal = n_pal + 1;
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
            end else if (ctag == "R") begin
                crc = $fscanf(cfile, "%d", at);
                if (crc != 1) fail(E_LINE);
                else begin
                    if (2 * at < next_s0) fail(E_ORDER);
                    add_window(T(2 * at) - 300.0, T(2 * (at + 124)) + 300.0);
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

    // 食い違いが 10 件を越えたら（DRAM の時間の食い違いも）、そこで終える
    always @(errors or dut.vram[0].chip.errors)
        if ((errors > 10 || dut.vram[0].chip.errors > 10) && !finished) begin
            finished = 1'b1;
            $display("RESULT FAIL errors=%0d dram=%0d", errors, dut.vram[0].chip.errors);
            $finish;
        end

    // ---------------------------------------------------------------- 本体
    reg [8 * 1024:1] fname;
    integer tmp, w, bad = 0, sbad = 0;
    reg [15:0] got16;
    real t0r;
    initial begin
        if (!$value$plusargs("vid=%s", fname)) begin
            $display("RESULT FAIL +vid がない");
            $finish;
        end
        vfile = $fopen(fname, "r");
        if ($value$plusargs("cpu=%s", fname)) cfile = $fopen(fname, "r");
        if (vfile == 0 || cfile == 0) begin
            $display("RESULT FAIL 記録を開けない");
            $finish;
        end
        if ($value$plusargs("seed=%d", tmp)) seed = tmp;
        if ($test$plusargs("as_late")) as_late = 1'b1;
        for (w = 0; w < 65536; w = w + 1) begin
            shadow[w] = 16'h0000;
            vfinal[w] = 16'h0000;
        end
        if ($value$plusargs("vram0=%s", fname)) $readmemh(fname, shadow);
        if ($value$plusargs("vram=%s", fname)) $readmemh(fname, vfinal);
        for (w = 0; w < 65536; w = w + 1) dut.vram_poke(w, shadow[w]);
        // 頭：V 1、T <時刻>
        vrc = $fscanf(vfile, "%s %d", vtag, tmp);
        if (vrc != 2 || vtag != "V" || tmp != 1) begin
            $display("RESULT FAIL 記録の形式の版");
            $finish;
        end
        vrc = $fscanf(vfile, "%s %d", vtag, tmp);
        if (vrc != 2 || vtag != "T") begin
            $display("RESULT FAIL 記録の頭がない");
            $finish;
        end
        t0c = tmp;
        vrc = $fscanf(vfile, "%s", vtag);
        s_first = (vrc == 1 && vtag == "S");
        // 最初の 21 MHz の立上り（前に置くメモリサイクルの前半の φ2）と、その前の偶数の 16 MHz の縁
        c21_first = t0c - C2 * (4 + s_first);
        n0 = $rtoi($floor(c21_first / 945.0)) - 2;
        if (n0 % 2 != 0) n0 = n0 - 1;
        f0 = ((n0 / 2) - 1) & 1;
        started = 1'b1;
        // RESET（電源投入）は縁 0 まで
        wait_until(T(0) + 20.0);
        rstn = 1'b1;

        wait (drv_done === 1'b1 && cpu_done === 1'b1 && chk_done === 1'b1);
        // DRAM の時間と、終わりの VRAM
        dut.vram[0].chip.final_check;
        if (dut.vram[0].chip.errors != 0) begin
            errors = errors + dut.vram[0].chip.errors;
            $display("ERROR DRAM の時間の食い違い %0d", dut.vram[0].chip.errors);
        end
        for (w = 0; w < 65536; w = w + 1) begin
            got16 = dut.vram_peek(w);
            if (got16 !== vfinal[w]) begin
                bad = bad + 1;
                if (bad <= 5) $display("ERROR 終わりの VRAM の語 %04X：DRAM %04X、記録 %04X", w, got16, vfinal[w]);
            end
            if (shadow[w] !== vfinal[w]) begin
                sbad = sbad + 1;
                if (sbad <= 5) $display("ERROR 終わりの VRAM の語 %04X：影 %04X、記録 %04X", w, shadow[w], vfinal[w]);
            end
        end
        errors = errors + bad + sbad;
        finished = 1'b1;
        $display("memory cycles %0d (fetch %0d, draw read %0d, draw write %0d, single %0d)", n_mcyc, n_fetch, n_dread,
                 n_dwrite, n_single);
        $display("pixels %0d (lit %0d, skipped %0d), states %0d (pending %0d, skipped %0d), sync %0d", n_px,
                 n_px_lit, n_px_skip, n_state, n_pend, n_pend_skip, n_sync);
        $display("cpu %0d (palette %0d, reads %0d, late %0d, bus errors %0d, register writes %0d), resets %0d", ncyc,
                 n_pal, n_rd, n_rd_late, n_berr, n_regw, n_rst);
        if (errors == 0)
            $display("RESULT PASS cycles=%0d pixels=%0d states=%0d cpu=%0d", n_mcyc, n_px, n_state, ncyc);
        else
            $display("RESULT FAIL errors=%0d", errors);
        $finish;
    end
endmodule

`default_nettype wire
