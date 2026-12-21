// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Mega 138K Dock：HDMI（DVI）に試験の絵を出す。絵は Tang Nano 20K の hdmi_test と同じ（256×192 を縦横 2 倍で
// 置き、16 色の縦の帯と、毎フレーム 1 ドット動く四角）。時刻は MODE720 で選ぶ：1 なら 1280×720p（CEA-861 の 4 番の
// 59.94 Hz の版。画素クロックは 74.1667 MHz で、74.176 MHz との差は 0.01%。同期は正）、0 なら 20K と同じ
// 720×480p（2/3 番、27 MHz、59.94 Hz、同期は負）。Gowin の道具は
// 頭の parameter を外から変えられないので、ここの既定を書き換えて選ぶ。
// 経緯：480p で出した版は、FPGA の中は正しく回った（PLL の引込み、画素クロック 27,000,000 Hz、毎秒 60 フレーム）が、
// キャプチャ機（20K の 480p は映ったもの）が信号を見つけなかった。画素クロックを PLL の別の出口から取る作りと、
// CLKDIV で割る作り（20K と同じ）の両方で同じだった。Tang Console で HDMI が映っている例（snestang、nestang、
// Sipeed の例）はどれも 720p で出しているので、同じ時刻で確かめる。
// クロック：50 MHz の水晶 → GW5A の PLL で 5 倍のクロック（TMDS の 10 bit を 2 倍速の OSER10 で送る）→ CLKDIV で
// 画素クロック。TMDS のクロックの線には画素クロックをそのまま出す（20K の版、Sipeed の 138K の例と同じ）。
// VCO ＝ 50 MHz × FBDIV × (MDIV ＋ MDIV_FRAC/8) ÷ IDIV（GW5AST-138 の範囲は 650〜1300 MHz。比較の周波数
// 50 ÷ IDIV は 19〜81.25 MHz なので IDIV は 1 か 2）。74.25 MHz ちょうどは出力の分周にも端数が要るので避けた。
// 状態の行は、PC から 1 バイト受けたときだけ返す（構成の直後は何も送らない。書込み器の BL616 は、JTAG の最中に
// UART のデータが届くと止まる疑いがある。LOG-108）。
`default_nettype none

module hdmi_test #(
    parameter integer MODE720 = 1
) (
    input  wire       clk,          // 50 MHz
    output wire       tmds_clk_p,
    output wire       tmds_clk_n,
    output wire [2:0] tmds_d_p,     // 0 青、1 緑、2 赤
    output wire [2:0] tmds_d_n,
    output wire       uart_tx,      // 状態（115200 bit/s、8N1）
    input  wire       uart_rx       // 1 バイト受けると状態を 1 行返す
);
    // --- 時刻 ---
    localparam [10:0] HA = MODE720 ? 11'd1280 : 11'd720;    // 見える幅
    localparam [10:0] HS0 = MODE720 ? 11'd1390 : 11'd736;   // 同期の始まり（幅＋前の縁）
    localparam [10:0] HS1 = MODE720 ? 11'd1430 : 11'd798;   // 同期の終わり
    localparam [10:0] HT = MODE720 ? 11'd1649 : 11'd857;    // 一行の最後
    localparam [10:0] VA = MODE720 ? 11'd720 : 11'd480;
    localparam [10:0] VS0 = MODE720 ? 11'd725 : 11'd489;
    localparam [10:0] VS1 = MODE720 ? 11'd730 : 11'd495;
    localparam [10:0] VT = MODE720 ? 11'd749 : 11'd524;
    localparam SYNC_POS = MODE720 ? 1'b1 : 1'b0;
    localparam [10:0] X0 = MODE720 ? 11'd384 : 11'd104;     // 512×384 の左上
    localparam [10:0] Y0 = MODE720 ? 11'd168 : 11'd48;
    localparam integer UDIV = MODE720 ? 644 : 234;          // 74.1667 MHz ÷ 644 ＝ 115166、27 MHz ÷ 234 ＝ 115385 bit/s

    // --- クロックとリセット ---
    wire clk_x5, clk_px, lock;
    PLL #(
        .FCLKIN("50"),
        .IDIV_SEL(MODE720 ? 1 : 2),         // PFD 50 MHz ／ 25 MHz
        .FBDIV_SEL(1),
        .MDIV_SEL(MODE720 ? 22 : 27),       // VCO 50×22.25＝1112.5 MHz ／ 25×27＝675 MHz
        .MDIV_FRAC_SEL(MODE720 ? 2 : 0),
        .ODIV0_SEL(MODE720 ? 3 : 5),        // 370.833 MHz ／ 135 MHz
        .CLKOUT0_EN("TRUE"),
        .CLKOUT1_EN("FALSE"), .CLKOUT2_EN("FALSE"), .CLKOUT3_EN("FALSE"), .CLKOUT4_EN("FALSE"),
        .CLKOUT5_EN("FALSE"), .CLKOUT6_EN("FALSE")
    ) pll (
        .CLKIN(clk), .CLKFB(1'b0), .RESET(1'b0), .PLLPWD(1'b0), .RESET_I(1'b0), .RESET_O(1'b0),
        .FBDSEL(6'd0), .IDSEL(6'd0), .MDSEL(7'd0), .MDSEL_FRAC(3'd0), .ODSEL0(7'd0), .ODSEL0_FRAC(3'd0),
        .ODSEL1(7'd0), .ODSEL2(7'd0), .ODSEL3(7'd0), .ODSEL4(7'd0), .ODSEL5(7'd0), .ODSEL6(7'd0),
        .DT0(4'd0), .DT1(4'd0), .DT2(4'd0), .DT3(4'd0), .ICPSEL(6'd0), .LPFRES(3'd0), .LPFCAP(2'd0),
        .PSSEL(3'd0), .PSDIR(1'b0), .PSPULSE(1'b0),
        .ENCLK0(1'b1), .ENCLK1(1'b0), .ENCLK2(1'b0), .ENCLK3(1'b0), .ENCLK4(1'b0), .ENCLK5(1'b0),
        .ENCLK6(1'b0),
        .SSCPOL(1'b0), .SSCON(1'b0), .SSCMDSEL(7'd0), .SSCMDSEL_FRAC(3'd0),
        .LOCK(lock), .CLKOUT0(clk_x5), .CLKOUT1(), .CLKOUT2(), .CLKOUT3(), .CLKOUT4(), .CLKOUT5(),
        .CLKOUT6(), .CLKFBOUT()
    );
    // 画素クロックは 5 倍のクロックを割って作り、OSER10 の 2 つのクロックの位相をそろえる
    CLKDIV #(.DIV_MODE("5")) div5 (.CLKOUT(clk_px), .HCLKIN(clk_x5), .RESETN(lock), .CALIB(1'b0));

    reg [3:0] rst_cnt = 4'd15;
    wire rst = rst_cnt != 0;
    always @(posedge clk_px) begin
        if (!lock) rst_cnt <= 4'd15;
        else if (rst_cnt != 0) rst_cnt <= rst_cnt - 4'd1;
    end

    reg [10:0] hx = 0, vy = 0;
    always @(posedge clk_px) begin
        if (rst) begin
            hx <= 0; vy <= 0;
        end else if (hx == HT) begin
            hx <= 0;
            vy <= (vy == VT) ? 11'd0 : vy + 11'd1;
        end else begin
            hx <= hx + 11'd1;
        end
    end
    wire de = hx < HA && vy < VA;
    wire hs = (hx >= HS0 && hx < HS1) ~^ SYNC_POS;   // 同期の間だけ SYNC_POS
    wire vs = (vy >= VS0 && vy < VS1) ~^ SYNC_POS;

    reg [7:0] frame = 0;
    wire frame_end = hx == HT && vy == VT;
    always @(posedge clk_px)
        if (frame_end) frame <= frame + 8'd1;

    // --- fc85 の画面（256×192 を 2 倍） ---
    wire [10:0] sx = hx - X0;
    wire [10:0] sy = vy - Y0;
    wire in_scr = hx >= X0 && hx < X0 + 11'd512 && vy >= Y0 && vy < Y0 + 11'd384;
    wire [7:0] dx = sx[8:1];
    wire [7:0] dy = sy[8:1];
    wire [3:0] bar = dx[7:4];
    wire [7:0] bx = frame;
    wire box = (dx - bx) < 8'd24 && dy >= 8'd120 && dy < 8'd144;

    function [11:0] pal(input [3:0] i);   // $0RGB
        case (i)
            4'd0: pal = 12'h000;  4'd1: pal = 12'h00A;  4'd2: pal = 12'hA00;  4'd3: pal = 12'hA0A;
            4'd4: pal = 12'h0A0;  4'd5: pal = 12'h0AA;  4'd6: pal = 12'hAA0;  4'd7: pal = 12'hAAA;
            4'd8: pal = 12'h555;  4'd9: pal = 12'h55F;  4'd10: pal = 12'hF55; 4'd11: pal = 12'hF5F;
            4'd12: pal = 12'h5F5; 4'd13: pal = 12'h5FF; 4'd14: pal = 12'hFF5; default: pal = 12'hFFF;
        endcase
    endfunction

    reg [11:0] rgb;
    always @(*) begin
        if (!in_scr) rgb = 12'h113;
        else if (box) rgb = 12'hFFF;
        else if (dy < 8'd96) rgb = pal(bar);
        else rgb = {dx[7:4], dy[6:3], dx[3:0] ^ dy[3:0]};
    end
    // 色と同期を 1 段受けてから符号器に入れる（74 MHz では位置から色を決める道と符号器を 1 クロックに収められない）
    reg [11:0] rgb_q = 0;
    reg de_q = 0, hs_q = 0, vs_q = 0;
    always @(posedge clk_px) begin
        rgb_q <= rgb;
        de_q <= de;
        hs_q <= hs;
        vs_q <= vs;
    end

    // --- TMDS ---
    wire [9:0] qb, qg, qr;
    tmds_encoder eb (.clk(clk_px), .de(de_q), .d({rgb_q[3:0], rgb_q[3:0]}), .c({vs_q, hs_q}), .q(qb));
    tmds_encoder eg (.clk(clk_px), .de(de_q), .d({rgb_q[7:4], rgb_q[7:4]}), .c(2'b00), .q(qg));
    tmds_encoder er (.clk(clk_px), .de(de_q), .d({rgb_q[11:8], rgb_q[11:8]}), .c(2'b00), .q(qr));

    wire sb, sg, sr;
    OSER10 ob (.PCLK(clk_px), .FCLK(clk_x5), .RESET(rst), .Q(sb),
        .D0(qb[0]), .D1(qb[1]), .D2(qb[2]), .D3(qb[3]), .D4(qb[4]),
        .D5(qb[5]), .D6(qb[6]), .D7(qb[7]), .D8(qb[8]), .D9(qb[9]));
    OSER10 og (.PCLK(clk_px), .FCLK(clk_x5), .RESET(rst), .Q(sg),
        .D0(qg[0]), .D1(qg[1]), .D2(qg[2]), .D3(qg[3]), .D4(qg[4]),
        .D5(qg[5]), .D6(qg[6]), .D7(qg[7]), .D8(qg[8]), .D9(qg[9]));
    OSER10 orr (.PCLK(clk_px), .FCLK(clk_x5), .RESET(rst), .Q(sr),
        .D0(qr[0]), .D1(qr[1]), .D2(qr[2]), .D3(qr[3]), .D4(qr[4]),
        .D5(qr[5]), .D6(qr[6]), .D7(qr[7]), .D8(qr[8]), .D9(qr[9]));

    // TMDS のクロックの線は画素クロックをそのまま出す（20K の版と Sipeed の 138K の HDMI の例と同じ）
    ELVDS_OBUF bclk (.I(clk_px), .O(tmds_clk_p), .OB(tmds_clk_n));
    ELVDS_OBUF b0 (.I(sb), .O(tmds_d_p[0]), .OB(tmds_d_n[0]));
    ELVDS_OBUF b1 (.I(sg), .O(tmds_d_p[1]), .OB(tmds_d_n[1]));
    ELVDS_OBUF b2 (.I(sr), .O(tmds_d_p[2]), .OB(tmds_d_n[2]));

    // --- 状態：水晶の 50 MHz で 1 秒を測り、画素クロックの数、その秒のフレームの数、通算のフレームの数、前の
    // フレームの画素の和を数えておく。PC から 1 バイト受けたら 1 行返す ---
    reg [25:0] sec_cnt = 0;
    reg sec_tog = 0;
    always @(posedge clk) begin
        if (sec_cnt == 26'd49_999_999) begin
            sec_cnt <= 0;
            sec_tog <= ~sec_tog;
        end else begin
            sec_cnt <= sec_cnt + 26'd1;
        end
    end
    reg [2:0] sec_sync = 0;
    always @(posedge clk_px) sec_sync <= {sec_sync[1:0], sec_tog};
    wire sec = sec_sync[2] ^ sec_sync[1];

    reg [31:0] px_cnt = 0, px_last = 0, frames = 0, sum = 0, sum_last = 0;
    reg [7:0] fps_cnt = 0, fps_last = 0;
    always @(posedge clk_px) begin
        px_cnt <= sec ? 32'd1 : px_cnt + 32'd1;
        if (sec) begin
            px_last <= px_cnt;
            fps_last <= fps_cnt;
        end
        if (frame_end) begin
            frames <= frames + 32'd1;
            sum_last <= sum;
            sum <= 0;
        end else if (de_q) begin
            sum <= sum + {20'd0, rgb_q};
        end
        if (sec) fps_cnt <= frame_end ? 8'd1 : 8'd0;
        else if (frame_end) fps_cnt <= fps_cnt + 8'd1;
    end

    wire ask;
    uart_rx #(.DIV(UDIV)) urx (.clk(clk_px), .rx(uart_rx), .data(), .valid(ask));

    status_uart #(
        .LEN(80),
        .TPL("fc85 hdmi_test 138k lock=% px=%%%%%%%% fps=%% frames=%%%%%%%% sum=%%%%%%%%"),
        .NDIG(27),
        .DIV(UDIV)
    ) st (
        .clk(clk_px), .send(ask),
        .v({3'b000, lock, px_last, fps_last, frames, sum_last}),
        .tx(uart_tx)
    );
endmodule

`default_nettype wire
