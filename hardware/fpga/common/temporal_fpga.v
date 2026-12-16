// SPDX-License-Identifier: CERN-OHL-P-2.0
// B 基板の上の Temporal 子基板（Temporal RAM 64 KiB、port 6 の書込み・port 7 の読出し）と、その窓（$240000）。
// エミュレータ board/src/ports.rs の TemporalRam と、console.rs の temporal・temporal_edge・RESET 命令に合わせる
// （DR-031、DR-053、DR-067、DR-169、bports.md §04）。
//
// 時刻（48 MHz の縁の番号 n。n＝0 は t0 の縁＝時刻 0。スロット s の q0・q1 は縁 12s・12s＋3）：
// - Fabric のアクセス a（wr6・rd7）はスロットの終わりの縁 E＝12(a+1)。書込みはその縁で RAM の W 番地に書き
//   （HOLD なら書かない）、読出しの値（fd_q）は R 番地の RAM を毎周期読んだもので、E より前の周期に出ている。
// - 回路と同じく、ポインタの進めは q1(a+1)、一致の判定は q0(a+2) の縁でする。q1 の縁では、消去（CPU の CLEAR、
//   VBlank の同期、PORT_RESET）が CPU の W・R の書込みとアクセスの進めに勝ち、アクセスの判定を取り消す。CPU の W・R
//   の書込みはアクセスの進めに勝つ。エミュレータはアクセスのときに進めと判定をまとめてし、q1 の縁の出来事で
//   直す（TemporalRam の last）ので、どちらも同じ値になる。
// - 68000 の窓：待ちは ADPCM の窓と同じ（S0 が q0 なら 2、q2 なら 1。スロット K＋2 の頭の縁で DTACK を出す）。
//   書込みは q1(K+2) の縁で効く。読む値は、q0(K+2) の判定の後、q1(K+2) の前の値（K＋2 の頭の次の縁で取る）。
// - VBlank：video_out.v の vblank は 2CLK の縁 t から ⌈t/315⌉＋2 の縁で変わる。q1 の縁 12(j+1)+3 で取ると、
//   スロット j の終わりより前（t≦12(j+1)×315）の 2CLK の縁までのレベルになる（エミュレータはスロット j の終わりの
//   レベル。縁がちょうどスロットの境に来るときだけ 1 スロットずれる [V]）。立上りを見たら、次の q1 の縁
//   （q1(j+2)）で、そのときの SYNC なら W と R を、RSYNC なら R を消す。
// - RESET 命令（prstn が Low の間）：SYNC・RSYNC・HOLD を 0 にする。ポインタと印は変えない。
// RAM の電源投入時の中身は INIT（$readmemh。build.py が作るエミュレータと同じ模様）。空なら置かない（試験台が置く）。
`default_nettype none

module temporal_fpga #(
    parameter INIT = ""
) (
    input  wire        clk,         // 48 MHz
    input  wire        t0,          // この周期の終わりが時刻 0
    input  wire        run,
    input  wire        prstn,       // RESET 命令（SYNC・RSYNC・HOLD を戻す）
    input  wire        cpu_rise,
    input  wire        q0,
    input  wire [23:1] a,
    input  wire        asn,
    input  wire        udsn,
    input  wire        ldsn,
    input  wire        rw,
    input  wire [15:0] din,
    input  wire        sel,         // Temporal の窓（$240000〜）
    output reg  [15:0] rdata = 16'd0,
    output wire        dtackn,
    // Data Fabric（port 6・7）
    input  wire        wr6,         // この周期の縁（スロットの終わり）で port 6 の書込み
    input  wire        rd7,         // この周期の縁で port 7 の読出し
    input  wire [7:0]  fd,
    output reg  [7:0]  fd_q = 8'd0, // R 番地の RAM（毎周期読む）
    input  wire        mr6,         // PORT_RESET（この周期の縁が、消すスロットの頭）
    input  wire        mr7,
    // 映像
    input  wire        vblank
);
    // ---------------------------------------------------------------- 時刻
    reg [3:0] n12 = 4'd0;           // この周期の終わりの縁の番号 mod 12
    always @(posedge clk) begin
        if (t0) n12 <= 4'd1;
        else if (run) n12 <= (n12 == 4'd11) ? 4'd0 : n12 + 4'd1;
    end
    wire live = run || t0;
    wire e_q0 = live && n12 == 4'd0;
    wire e_q1 = live && n12 == 4'd3;

    // ---------------------------------------------------------------- RAM
    reg [7:0] mem [0:65535];
    generate
        if (INIT != "") begin : g_init
            initial $readmemh(INIT, mem);
        end
    endgenerate
    reg [15:0] wptr = 16'd0, rptr = 16'd0;
    reg hold = 1'b0, sync = 1'b0, rsync = 1'b0, ovr = 1'b0, und = 1'b0;
    always @(posedge clk) begin
        if (wr6 && !hold) mem[wptr] <= fd;
        fd_q <= mem[rptr];
    end

    // ---------------------------------------------------------------- 68000 の窓
    wire word = !udsn && !ldsn;
    wire ok = sel && word && a[15:3] == 13'd0;          // W・R・CTRL・DIST（$00〜$06）
    reg go = 1'b0, dtk = 1'b0, rd_pend = 1'b0;
    reg [1:0] wl = 2'd0;
    reg [1:0] ro = 2'd0;
    wire apply = cpu_rise && !asn && sel && go && wl == 2'd1;
    assign dtackn = !dtk;
    // q1 の縁で効く CPU の書込み
    reg c_pend = 1'b0;
    reg [1:0] c_off = 2'd0;
    reg [15:0] c_d = 16'd0;

    // ---------------------------------------------------------------- q1 の縁の出来事
    reg adv_w = 1'b0, adv_r = 1'b0;  // アクセスの進めを待つ（次の q1）
    reg jw = 1'b0, jr = 1'b0;        // 判定を待つ（次の q0）
    reg clr_next = 1'b0;             // CPU の CLEAR：次の q1 で消す
    reg vb_prev = 1'b0, vb_due = 1'b0;
    reg p6 = 1'b0, p7 = 1'b0;        // PORT_RESET：次の q1 で消す
    wire c_w = c_pend && c_off == 2'd0;
    wire c_r = c_pend && c_off == 2'd1;
    wire c_ctrl = c_pend && c_off == 2'd2;
    wire c_clear = c_ctrl && c_d[0];
    wire clr_w = clr_next || (vb_due && sync) || p6;
    wire clr_r = clr_next || (vb_due && (sync || rsync)) || p7;
    wire [15:0] w_n = clr_w ? 16'd0 : c_w ? c_d : adv_w ? wptr + 16'd1 : wptr;
    wire [15:0] r_n = clr_r ? 16'd0 : c_r ? c_d : adv_r ? rptr + 16'd1 : rptr;
    wire cancel = clr_w || clr_r || c_clear;

    always @(posedge clk) begin
        // 窓
        if (cpu_rise) begin
            if (asn || !sel) begin
                go <= 1'b0; dtk <= 1'b0;
            end else if (!go) begin
                go <= 1'b1;
                wl <= q0 ? 2'd2 : 2'd1;          // S4
            end else if (wl != 2'd0) wl <= wl - 2'd1;
        end
        rd_pend <= 1'b0;
        if (apply) begin
            dtk <= ok;
            if (ok && rw) begin
                rd_pend <= 1'b1;
                ro <= a[2:1];
            end
            if (ok && !rw) begin
                c_pend <= 1'b1;
                c_off <= a[2:1];
                c_d <= din;
            end
        end
        // 読む値：q0(K+2) の判定の後
        if (rd_pend) case (ro)
            2'd0: rdata <= wptr;
            2'd1: rdata <= rptr;
            2'd2: rdata <= {6'd0, und, ovr, 3'd0, wptr == rptr, hold, rsync, sync, 1'b0};
            default: rdata <= wptr - rptr;
        endcase

        // Fabric のアクセス（スロットの終わりの縁）
        if (wr6) adv_w <= 1'b1;
        if (rd7) adv_r <= 1'b1;
        if (mr6) p6 <= 1'b1;
        if (mr7) p7 <= 1'b1;

        // q0 の縁：前の q1 で進めたアクセスの判定
        if (e_q0) begin
            if (jw && wptr == rptr) ovr <= 1'b1;
            if (jr && wptr == rptr) und <= 1'b1;
            jw <= 1'b0; jr <= 1'b0;
        end

        // q1 の縁
        if (e_q1) begin
            wptr <= w_n;
            rptr <= r_n;
            jw <= adv_w && !cancel;
            jr <= adv_r && !cancel;
            adv_w <= 1'b0; adv_r <= 1'b0;
            p6 <= 1'b0; p7 <= 1'b0;
            clr_next <= c_clear;
            // VBlank の立上り（このスロットの前のスロットの終わりのレベル）は次の q1 で消す
            vb_prev <= vblank;
            vb_due <= vblank && !vb_prev;
            c_pend <= 1'b0;
            if (c_ctrl) begin
                hold <= c_d[3];
                sync <= c_d[1];
                rsync <= c_d[2];
                if (c_d[0] || c_d[8]) ovr <= 1'b0;
                if (c_d[0] || c_d[9]) und <= 1'b0;
            end
        end

        if (!prstn) begin
            sync <= 1'b0; rsync <= 1'b0; hold <= 1'b0;
        end
    end
endmodule

`default_nettype wire
