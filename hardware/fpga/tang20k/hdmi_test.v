// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Nano 20K：HDMI（DVI）に試験の絵を出す。720×480p（27 MHz、59.94 Hz）の中に、fc85 の 256×192 の画面を
// 縦横 2 倍（512×384）で置き、16 色の縦の帯と、毎フレーム 1 ドット動く四角を描く。LED は動いている印。
// クロック：27 MHz の水晶 → rPLL で 135 MHz（TMDS の 10 bit を 2 倍速の OSER10 で送る）→ CLKDIV で 27 MHz。
`default_nettype none

module hdmi_test (
    input  wire       clk,          // 27 MHz
    output wire       tmds_clk_p,
    output wire       tmds_clk_n,
    output wire [2:0] tmds_d_p,     // 0 青、1 緑、2 赤
    output wire [2:0] tmds_d_n,
    output wire [5:0] led,          // L で点く
    output wire       uart_tx       // 1 秒ごとの状態（115200 bit/s、8N1）
);
    // --- クロックとリセット ---
    wire clk_x5, lock, clk_px;
    rPLL #(
        .FCLKIN("27"),
        .IDIV_SEL(0),          // ÷1
        .FBDIV_SEL(4),         // ×5 → 135 MHz
        .ODIV_SEL(4),          // VCO 540 MHz
        .DYN_IDIV_SEL("false"),
        .DYN_FBDIV_SEL("false"),
        .DYN_ODIV_SEL("false"),
        .PSDA_SEL("0000"),
        .DYN_DA_EN("true"),
        .DUTYDA_SEL("1000"),
        .CLKOUT_FT_DIR(1'b1),
        .CLKOUTP_FT_DIR(1'b1),
        .CLKOUT_DLY_STEP(0),
        .CLKOUTP_DLY_STEP(0),
        .CLKFB_SEL("internal"),
        .CLKOUT_BYPASS("false"),
        .CLKOUTP_BYPASS("false"),
        .CLKOUTD_BYPASS("false"),
        .DYN_SDIV_SEL(2),
        .CLKOUTD_SRC("CLKOUT"),
        .CLKOUTD3_SRC("CLKOUT"),
        .DEVICE("GW2AR-18C")
    ) pll (
        .CLKOUT(clk_x5), .LOCK(lock), .CLKOUTP(), .CLKOUTD(), .CLKOUTD3(),
        .RESET(1'b0), .RESET_P(1'b0), .CLKIN(clk), .CLKFB(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0), .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0)
    );
    CLKDIV #(.DIV_MODE("5")) div5 (.CLKOUT(clk_px), .HCLKIN(clk_x5), .RESETN(lock), .CALIB(1'b0));

    reg [3:0] rst_cnt = 4'd15;
    wire rst = rst_cnt != 0;
    always @(posedge clk_px) begin
        if (!lock) rst_cnt <= 4'd15;
        else if (rst_cnt != 0) rst_cnt <= rst_cnt - 4'd1;
    end

    // --- 720×480p（CEA-861 の 2/3 番）：横 720+16+62+60＝858、縦 480+9+6+30＝525、同期は負 ---
    reg [9:0] hx = 0, vy = 0;
    always @(posedge clk_px) begin
        if (rst) begin
            hx <= 0; vy <= 0;
        end else if (hx == 10'd857) begin
            hx <= 0;
            vy <= (vy == 10'd524) ? 10'd0 : vy + 10'd1;
        end else begin
            hx <= hx + 10'd1;
        end
    end
    wire de = hx < 10'd720 && vy < 10'd480;
    wire hs = !(hx >= 10'd736 && hx < 10'd798);
    wire vs = !(vy >= 10'd489 && vy < 10'd495);

    reg [7:0] frame = 0;
    always @(posedge clk_px)
        if (hx == 10'd857 && vy == 10'd524) frame <= frame + 8'd1;

    // --- fc85 の画面（256×192 を 2 倍）。x0＝104、y0＝48 ---
    wire [9:0] sx = hx - 10'd104;
    wire [9:0] sy = vy - 10'd48;
    wire in_scr = hx >= 10'd104 && hx < 10'd616 && vy >= 10'd48 && vy < 10'd432;
    wire [7:0] dx = sx[8:1];          // fc85 のドット
    wire [7:0] dy = sy[8:1];
    wire [3:0] bar = dx[7:4];         // 16 ドットごとの帯
    wire [7:0] bx = frame;            // 四角の左上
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
        if (!in_scr) rgb = 12'h113;                          // 縁
        else if (box) rgb = 12'hFFF;
        else if (dy < 8'd96) rgb = pal(bar);                 // 上半分：16 色の帯
        else rgb = {dx[7:4], dy[6:3], dx[3:0] ^ dy[3:0]};    // 下半分：階調
    end

    // --- TMDS ---
    wire [9:0] qb, qg, qr;
    tmds_encoder eb (.clk(clk_px), .de(de), .d({rgb[3:0], rgb[3:0]}), .c({vs, hs}), .q(qb));
    tmds_encoder eg (.clk(clk_px), .de(de), .d({rgb[7:4], rgb[7:4]}), .c(2'b00), .q(qg));
    tmds_encoder er (.clk(clk_px), .de(de), .d({rgb[11:8], rgb[11:8]}), .c(2'b00), .q(qr));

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

    TLVDS_OBUF bclk (.I(clk_px), .O(tmds_clk_p), .OB(tmds_clk_n));
    TLVDS_OBUF b0 (.I(sb), .O(tmds_d_p[0]), .OB(tmds_d_n[0]));
    TLVDS_OBUF b1 (.I(sg), .O(tmds_d_p[1]), .OB(tmds_d_n[1]));
    TLVDS_OBUF b2 (.I(sr), .O(tmds_d_p[2]), .OB(tmds_d_n[2]));

    assign led = ~{lock, rst, frame[7:4]};

    // --- 1 秒ごとの状態：水晶の 27 MHz で 1 秒を測り、画素クロックの数、その秒のフレームの数、通算の
    // フレームの数、前のフレームの画素の和を送る ---
    reg [24:0] sec_cnt = 0;
    reg sec_tog = 0;
    always @(posedge clk) begin
        if (sec_cnt == 25'd26_999_999) begin
            sec_cnt <= 0;
            sec_tog <= ~sec_tog;
        end else begin
            sec_cnt <= sec_cnt + 25'd1;
        end
    end
    reg [2:0] sec_sync = 0;
    always @(posedge clk_px) sec_sync <= {sec_sync[1:0], sec_tog};
    wire sec = sec_sync[2] ^ sec_sync[1];

    reg [31:0] px_cnt = 0, px_last = 0, frames = 0, sum = 0, sum_last = 0;
    reg [7:0] fps_cnt = 0, fps_last = 0;
    wire frame_end = hx == 10'd857 && vy == 10'd524;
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
        end else if (de) begin
            sum <= sum + {20'd0, rgb};
        end
        if (sec) fps_cnt <= frame_end ? 8'd1 : 8'd0;
        else if (frame_end) fps_cnt <= fps_cnt + 8'd1;
    end
    reg send = 0;
    always @(posedge clk_px) send <= sec;

    status_uart #(
        .LEN(80),
        .TPL("fc85 hdmi_test lock=% px=%%%%%%%% fps=%% frames=%%%%%%%% sum=%%%%%%%%"),
        .NDIG(27),
        .DIV(234)               // 27 MHz ÷ 234 ＝ 115385 bit/s
    ) st (
        .clk(clk_px), .send(send),
        .v({3'b000, lock, px_last, fps_last, frames, sum_last}),
        .tx(uart_tx)
    );
endmodule

`default_nettype wire
