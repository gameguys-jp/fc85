// SPDX-License-Identifier: CERN-OHL-P-2.0
// 映像の出力段と映像の窓（エミュレータ board/src/video.rs の Video::tick に合わせる）。HD63484 の表示
// （acrtc_disp.v）の 1 点ごとに：
//   - 属性（acrtc_disp の attr_we の点）：BLINK1、HZ、SDA の下位 2 bit（HSD）を取り、その点から使う。
//   - 表示のラッチとシフトレジスタ：読出しの点 d の語は d＋1 でラッチに入り、d＋4−HSD でシフトレジスタに
//     移り、その点から下位のニブルを左の画素として 4 画素出す。1 画素は HZ＋1 点（74LS169。横のズーム）。
//     シフトレジスタが空なら色番号 0。
//   - 色：DISP1 か DISP2 の間はその番号の表のパレットの色、外は黒（$000）。CUD1 か CUD2 の点は番号を反転
//     （XOR $F）し、BLINK1 の間は番号の bit 3 を 0 にする。
//   - パレット（VPC。16 MHz の縁 en16 で動く。偶数の縁が CPU の立上り、CPU の立上りの 1 つおきが q0。q0 の
//     位相は fc85_host の時刻 0 から）：
//     HSYNC を 2 段の FF で取り、2 段目が立った縁 A で写しの印を立てる。A の後の最初の q0 の縁 s（CPU の
//     パレットの書込みのバスサイクルの間なら、その終わりの後）から、縁 s＋4k＋3 で表の k に裏の k を入れ、
//     s＋64 で終える。CPU のパレットの書込みは、S4 の縁から、印が立っている間（A＜g≦s＋64）を除いた最初の
//     偶数の縁 g で受けて裏に入れ、DTACK を g＋3 の縁（DIRECT なら g＋7）で認めさせる（g＋2 の CPU の立上り
//     で出す）。DIRECT なら g＋4 で表にも入る。バイトの書込みも受けて（両方のレーンの値）、DTACK は出さない。
//     ほかのレジスタは語だけ：書込みは 1 待ち、$22・$24 の読出しは 0 待ち、ほかは答えない（バスエラー）。
//     エミュレータの console.rs の video_regs と video.rs の palette_grant・copy_start に合わせる（DR-162）。
//     DIRECT の書込みの WE の縁の黒い点は作らない [P]。
//   - VBlank：ラスタの頭で、前のラスタに DISP1 がなかったら 1。立上りで VBL の保留。
//   - HBlank：DISP1 でない。立上りで HBL の保留（LINE_CMP を許していれば LINE と比べる）。
//   - LINE：dot 0 のほかの点でラスタの番号。
//   - VBlank・HBlank のレベルは外にも出す（vblank・hblank）。
// 表示の範囲（エミュレータの Area::Active：dot 64〜319、ラスタ 43〜234）の色番号を video_fb に、写しが済んだ
// 表のパレットを video_fb のそのラインの写しに書き、色を frame_crc にかける（フレームの終わりはラスタ 0 の頭）。
// HDMI の側は色番号とそのラインのパレットから色を作るので、DISP1・DISP2 の外を範囲の中に作る設定（BIOS は
// しない）では、そこが黒ではなく 0 番の色になる（CRC は黒で数える）。DIRECT でライン中に変えた色も HDMI には出ない（CRC には入る）。
`default_nettype none

module video_out (
    input  wire        clk,
    input  wire        prstn,
    input  wire        rst,          // 1 台のリセットの間（フレームの数えを 0 に戻す）
    input  wire        en16,         // 16 MHz の縁（VPC の縁）
    input  wire        cpu_rise,     // CPU の立上り（en16 の偶数の縁）
    input  wire        q0,           // この CPU の立上りは q0（fc85_host）
    input  wire        hsync,        // HSYNC（High が同期）
    // CPU（映像の窓）
    input  wire        sel,          // 映像の窓（win_n[7] が Low）
    input  wire [11:1] wa,
    input  wire        asn,
    input  wire        udsn,
    input  wire        ldsn,
    input  wire        rw,
    input  wire [15:0] din,
    output reg  [15:0] rdata,
    output wire        dtackn,
    output wire        irqn6,
    // HD63484 の表示
    input  wire        str,
    input  wire        ov,           // この周期に下の値が有効（1 点に 1 回）
    input  wire [8:0]  dot,
    input  wire [8:0]  raster,
    input  wire        disp1,
    input  wire        disp2,
    input  wire        cud,
    input  wire        fetch,
    input  wire [15:0] fword,
    input  wire        attr_we,
    input  wire        attr_blink1,
    input  wire [3:0]  attr_hz,
    input  wire [1:0]  attr_sda,
    // 画面の写し
    output reg         px_we = 1'b0,
    output reg  [7:0]  px_x = 0,
    output reg  [7:0]  px_y = 0,
    output reg  [3:0]  px_idx = 0,
    output reg         pal_we = 1'b0,
    output reg  [7:0]  pal_line = 0,
    output reg  [3:0]  pal_idx = 0,
    output reg  [11:0] pal_rgb = 0,
    // 画面の CRC
    output wire [31:0] crc,
    output wire [15:0] frames,
    output reg         frame_end = 1'b0,
    output reg  [15:0] pal_writes = 0,
    // VBlank・HBlank（Data Fabric のトリガ 1・2 と Temporal の同期へ）。2CLK の縁 t から ⌈t/315⌉＋2 の縁で変わる
    // （t は時刻 0 からのエミュレータの時刻。48 MHz の 1 周期が 315）
    output reg         vblank = 1'b0,
    output reg         hblank = 1'b1
);
    // ---------------------------------------------------------------- 映像の窓
    reg [11:0] back [0:15];
    reg [11:0] front [0:15];
    integer i;
    initial for (i = 0; i < 16; i = i + 1) begin back[i] = 12'h000; front[i] = 12'h000; end
    reg [15:0] pal_ctrl = 0;
    reg [2:0] virq_en = 0;
    reg vbl_pend = 1'b0, hbl_pend = 1'b0;
    reg [7:0] line_cmp = 0;
    reg seen = 1'b0;
    reg [8:0] line = 0;

    wire pal_a = wa[11:5] == 7'd0;                              // $00〜$1F
    wire reg_a = wa[11:5] == 7'd1;                              // $20〜$3F
    wire word = !udsn && !ldsn;
    wire rd_ok = reg_a && (wa[4:1] == 4'd1 || wa[4:1] == 4'd2); // $22、$24 を読む
    wire wr_ok = reg_a && wa[4:1] <= 4'd3;                      // $20〜$26 に書く
    wire direct = pal_ctrl[0];

    // ---- パレットの書込み（縁の番号は S4 の縁を 0 とした po）
    reg pw = 1'b0, pg = 1'b0, pv = 1'b0, pd = 1'b0, pb = 1'b0;
    reg [7:0] po = 0, pgo = 0;
    reg [3:0] pn = 0;
    reg [11:0] pval = 0;
    wire pw_start = cpu_rise && sel && !asn && !rw && pal_a && !pw;       // S4
    wire [7:0] p_end = pb ? 8'd130 : pgo + (pd ? 8'd10 : 8'd6);         // バスサイクルの終わりの縁
    wire p_busy = pw && pg && po > pgo && po <= p_end;                  // 写しを始めない
    // ---- 写し
    reg h1 = 1'b0, h2 = 1'b0, arm = 1'b0, cpy = 1'b0;
    reg [6:0] cc = 0;

    reg dtk = 1'b0;
    reg [1:0] rc = 0;                // AS の後の CPU の立上りの数（S4 が 0）
    always @(posedge clk) begin
        if (cpu_rise) begin
            if (asn || !sel) begin
                rc <= 0;
                dtk <= 1'b0;
            end else begin
                if (rc != 2'd3) rc <= rc + 2'd1;
                if (rc == 2'd0 && rw && word && rd_ok) dtk <= 1'b1;                  // 0 待ち
                if (rc == 2'd1 && !rw && word && wr_ok) dtk <= 1'b1;                 // 1 待ち
                if (pw && pg && word && po == pgo + (pd ? 8'd6 : 8'd2)) dtk <= 1'b1; // パレット：g＋2
            end
        end
    end
    assign dtackn = ~dtk;

    reg wdone = 1'b0;
    wire wr = sel && !rw && word && reg_a && !wdone;

    always @* begin
        rdata = 16'h0000;
        if (wa[11:5] == 0) rdata = {4'h0, back[wa[4:1]]};
        else if (wa == 11'h010) rdata = pal_ctrl;
        else if (wa == 11'h011) rdata = {vblank, hblank, 4'b0, hbl_pend, vbl_pend, 5'b0, virq_en};
        else if (wa == 11'h012) rdata = {7'd0, line};
        else if (wa == 11'h013) rdata = {8'd0, line_cmp};
    end

    // ---------------------------------------------------------------- ラッチとシフトレジスタ
    reg [15:0] pend = 0, latch = 0, shift = 0;
    reg pend_v = 1'b0;
    reg [2:0] left = 0;
    reg [4:0] sub = 0;               // この画素の残りの点（74LS169）
    reg [3:0] ldq = 0;               // ldq[k]：k＋1 点後にシフトレジスタへ移す
    reg a_blink1 = 1'b0;
    reg [3:0] a_hz = 0;
    reg [1:0] a_sda = 0;
    // この点の属性（属性の点なら新しい値）
    wire blink_n = attr_we ? attr_blink1 : a_blink1;
    wire [4:0] zoom_n = {1'b0, attr_we ? attr_hz : a_hz} + 5'd1;
    wire [1:0] sda_n = attr_we ? attr_sda : a_sda;

    wire in_area = raster >= 9'd43 && raster < 9'd235 && dot >= 9'd64 && dot < 9'd320;
    reg [3:0] index;
    reg [15:0] sh_n;
    reg [2:0] left_n;
    reg [4:0] sub_n;
    reg [15:0] latch_n;
    always @* begin
        latch_n = pend_v ? pend : latch;
        sh_n = shift;
        left_n = left;
        sub_n = sub;
        if (ldq[0]) begin
            sh_n = latch_n;
            left_n = 3'd4;
            sub_n = zoom_n;
        end
        index = 4'd0;
        if (left_n != 0) begin
            index = sh_n[3:0];
            sub_n = sub_n - 5'd1;
            if (sub_n == 0) begin
                sh_n = {4'd0, sh_n[15:4]};
                left_n = left_n - 3'd1;
                sub_n = zoom_n;
            end
        end
    end
    wire [3:0] index_c = (index ^ {4{cud}}) & {~blink_n, 3'b111};
    wire [11:0] color = (disp1 || disp2) ? front[index_c] : 12'h000;

    // 表のパレットをラインの写しに書く（写しが済んだら）
    reg [4:0] pk = 5'd16;
    reg [7:0] py = 0, ln_y = 0;
    reg ln_area = 1'b0;

    frame_crc fc (.clk(clk), .rst(rst), .px(ov && str && in_area), .rgb(color),
        .frame(ov && str && dot == 0 && raster == 0), .crc(crc), .count(frames));

    always @(posedge clk) begin
        frame_end <= 1'b0;
        px_we <= 1'b0;
        pal_we <= 1'b0;
        if (asn) wdone <= 1'b0;
        else if (wr) wdone <= 1'b1;

        // ---- VPC：16 MHz の縁ごと
        if (en16) begin
            h1 <= hsync && str;
            h2 <= h1;
            if (h1 && !h2) arm <= 1'b1;                       // 縁 A（この縁で受ける書込みはまだ止めない）
            // パレットの書込み
            if (pw_start) begin
                pw <= 1'b1; pg <= 1'b0; pv <= 1'b0; pb <= 1'b0; po <= 8'd1; pn <= wa[4:1];
                if (!arm) begin pg <= 1'b1; pgo <= 8'd0; pd <= direct; end
            end else if (pw) begin
                if (po != 8'hFF) po <= po + 8'd1;
                if (!pg && cpu_rise && !arm) begin pg <= 1'b1; pgo <= po; pd <= direct; end
                if (pg && pd && po == pgo + 8'd4) front[pn] <= pval;          // DIRECT：g＋4 で表にも
                if (asn && (!pg || po > p_end)) pw <= 1'b0;
            end
            // 写し
            if (cpy) begin
                if (cc[1:0] == 2'd3 && !cc[6]) front[cc[5:2]] <= back[cc[5:2]];
                if (cc[6]) begin
                    cpy <= 1'b0; arm <= 1'b0;
                    if (ln_area) begin pk <= 0; py <= ln_y; end
                end
                cc <= cc + 7'd1;
            end else if (arm && q0 && !p_busy) begin
                cpy <= 1'b1; cc <= 7'd1;
            end
        end
        // 受けたパレットの書込みを裏に入れる（g の後、データが出ていれば）
        if (pw && pg && !pv && !(udsn && ldsn)) begin
            pv <= 1'b1;
            pb <= udsn != ldsn;
            pval <= din[11:0];
            back[pn] <= din[11:0];
            pal_writes <= pal_writes + 16'd1;
        end

        if (wr) begin
            if (wa == 11'h010) begin
                pal_ctrl <= din;
            end else if (wa == 11'h011) begin
                virq_en <= din[2:0];
                if (din[8] || !din[0]) vbl_pend <= 1'b0;
                if (din[9] || !din[1]) hbl_pend <= 1'b0;
            end else if (wa == 11'h013) begin
                line_cmp <= din[7:0];
            end
        end

        if (!str) begin
            hblank <= 1'b1;
        end else if (ov) begin
            if (dot == 0) begin
                if (!seen && !vblank && virq_en[0]) vbl_pend <= 1'b1;
                vblank <= !seen;
                seen <= disp1;
                ln_area <= raster >= 9'd43 && raster < 9'd235;
                ln_y <= raster[7:0] - 8'd43;
                if (raster == 0) frame_end <= 1'b1;
            end else begin
                line <= raster;
                seen <= seen | disp1;
            end
            if (!disp1 && !hblank && virq_en[1] && (!virq_en[2] || raster[7:0] == line_cmp))
                hbl_pend <= 1'b1;
            hblank <= !disp1;
            // 属性、ラッチとシフトレジスタ
            if (attr_we) begin
                a_blink1 <= attr_blink1;
                a_hz <= attr_hz;
                a_sda <= attr_sda;
            end
            pend_v <= 1'b0;
            latch <= latch_n;
            shift <= sh_n;
            left <= left_n;
            sub <= sub_n;
            ldq <= {1'b0, ldq[3:1]};
            if (fetch) begin
                pend <= fword;
                pend_v <= 1'b1;
                case (sda_n)
                    2'd0: ldq <= {1'b1, ldq[3:1]};
                    2'd1: ldq <= {1'b0, 1'b1, ldq[2:1]};
                    2'd2: ldq <= {1'b0, ldq[3], 1'b1, ldq[1]};
                    default: ldq <= {1'b0, ldq[3:2], 1'b1};
                endcase
            end
            if (in_area) begin
                px_we <= 1'b1;
                px_x <= dot[7:0] - 8'd64;
                px_y <= raster[7:0] - 8'd43;
                px_idx <= (disp1 || disp2) ? index_c : 4'd0;
            end
        end
        if (pk < 5'd16) begin
            pal_we <= 1'b1;
            pal_line <= py;
            pal_idx <= pk[3:0];
            pal_rgb <= front[pk[3:0]];
            pk <= pk + 5'd1;
        end
        if (!prstn) begin
            virq_en <= 0; vbl_pend <= 1'b0; hbl_pend <= 1'b0;
        end
    end
    // 実機では VPR が保留を C16 で取るので、CPU には C16 の 1 周期遅れて見える（video.md §07、DR-235）。ここは
    // C16 で取らないが、2CLK の縁を 48 MHz にそろえる分と fx68k が取り込むまでの段を合わせた遅れが、ちょうど
    // C16 の 1 周期（3 周期）になっている。段を足し引きしたら sim.py --bus で確かめる
    assign irqn6 = ~((vbl_pend & virq_en[0]) | (hbl_pend & virq_en[1]));
endmodule

`default_nettype wire
