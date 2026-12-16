// SPDX-License-Identifier: CERN-OHL-P-2.0
// 映像の出力段と映像の窓（エミュレータ board/src/video.rs の Video::tick に合わせる）。HD63484 の表示
// （acrtc_disp.v）の 1 点ごとに：
//   - 表示のラッチとシフトレジスタ：読出しの点 d の語は d＋1 でラッチに入り、d＋4−HSD でシフトレジスタに
//     移り、その点から下位のニブルを左の画素として 4 点出す。シフトレジスタが空なら色番号 0。
//   - 色：DISP1 の間はその番号の表のパレットの色、外は黒（$000）。
//   - 表のパレット：ラスタの頭（dot 0）で裏（CPU が書く PALETTE）を写す。実機の写しはラインの頭の HSYNC の
//     間に済み、その時より前に書いた値がそのラインに効く（DR-162）。ここではラスタの頭の点の値を写す [P]。
//   - VBlank：ラスタの頭で、前のラスタに DISP1 がなかったら 1。立上りで VBL の保留。
//   - HBlank：DISP1 でない。立上りで HBL の保留（LINE_CMP を許していれば LINE と比べる）。
//   - LINE：dot 0 のほかの点でラスタの番号。
// 表示の範囲（エミュレータの Area::Active：dot 64〜319、ラスタ 43〜234）の色番号を video_fb に、ラスタごとの
// 表のパレットを video_fb のそのラインの写しに書き、色を frame_crc にかける（フレームの終わりはラスタ 0 の頭）。
// HDMI の側は色番号とそのラインのパレットから色を作るので、DISP1 の外を範囲の中に作る設定（BIOS はしない）
// では、そこが黒にならない（CRC は黒で数える）。
// 映像の窓の待ちは io_stub と同じ仮のもの（実機の答えの時刻とパレットの書込みの待ちは DR-162）。
`default_nettype none

module video_out (
    input  wire        clk,
    input  wire        prstn,
    input  wire        cpu_rise,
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
    input  wire        fetch,
    input  wire [15:0] fword,
    input  wire [1:0]  hsd,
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
    output reg  [15:0] pal_writes = 0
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
    reg vblank = 1'b0, hblank = 1'b1, seen = 1'b0;
    reg [8:0] line = 0;

    reg dtk = 1'b0;
    always @(posedge clk) if (cpu_rise) dtk <= sel;
    assign dtackn = ~dtk;

    reg wdone = 1'b0;
    wire wr = sel && !rw && !(udsn && ldsn) && !wdone;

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
    reg [3:0] ldq = 0;               // ldq[k]：k＋1 点後にシフトレジスタへ移す

    wire in_area = raster >= 9'd43 && raster < 9'd235 && dot >= 9'd64 && dot < 9'd320;
    reg [3:0] index;
    reg [15:0] sh_n;
    reg [2:0] left_n;
    reg [15:0] latch_n;
    always @* begin
        latch_n = pend_v ? pend : latch;
        sh_n = shift;
        left_n = left;
        if (ldq[0]) begin
            sh_n = latch_n;
            left_n = 3'd4;
        end
        index = 4'd0;
        if (left_n != 0) begin
            index = sh_n[3:0];
            sh_n = {4'd0, sh_n[15:4]};
            left_n = left_n - 3'd1;
        end
    end
    wire [11:0] color = disp1 ? front[index] : 12'h000;

    // 表のパレットをラインの写しに書く
    reg [4:0] pk = 5'd16;
    reg [7:0] py = 0;

    frame_crc fc (.clk(clk), .px(ov && str && in_area), .rgb(color),
        .frame(ov && str && dot == 0 && raster == 0), .crc(crc), .count(frames));

    always @(posedge clk) begin
        frame_end <= 1'b0;
        px_we <= 1'b0;
        pal_we <= 1'b0;
        if (asn) wdone <= 1'b0;
        else if (wr) wdone <= 1'b1;
        if (wr) begin
            if (wa[11:5] == 0) begin
                back[wa[4:1]] <= din[11:0];
                pal_writes <= pal_writes + 16'd1;
            end else if (wa == 11'h010) begin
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
                for (i = 0; i < 16; i = i + 1) front[i] <= back[i];
                if (raster >= 9'd43 && raster < 9'd235) begin
                    pk <= 0;
                    py <= raster[7:0] - 8'd43;
                end
                if (raster == 0) frame_end <= 1'b1;
            end else begin
                line <= raster;
                seen <= seen | disp1;
            end
            if (!disp1 && !hblank && virq_en[1] && (!virq_en[2] || raster[7:0] == line_cmp))
                hbl_pend <= 1'b1;
            hblank <= !disp1;
            // ラッチとシフトレジスタ
            pend_v <= 1'b0;
            latch <= latch_n;
            shift <= sh_n;
            left <= left_n;
            ldq <= {1'b0, ldq[3:1]};
            if (fetch) begin
                pend <= fword;
                pend_v <= 1'b1;
                case (hsd)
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
                px_idx <= index;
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
    assign irqn6 = ~((vbl_pend & virq_en[0]) | (hbl_pend & virq_en[1]));
endmodule

`default_nettype wire
