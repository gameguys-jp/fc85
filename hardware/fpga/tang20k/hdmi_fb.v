// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Nano 20K：fc85 の画面（video_fb.v）を HDMI（DVI）の 720×480p（27 MHz、59.94 Hz）に、縦横 2 倍
// （512×384、左上 104, 48）で出す。外は縁の色。クロックは hdmi_test.v と同じ（27 MHz → rPLL 135 MHz →
// CLKDIV 27 MHz、OSER10 で TMDS）。画面の読出しは video_fb の 2 段（色番号 → そのラインのパレット）なので、
// 同期と表示の印も 2 周期遅らせる。
`default_nettype none

module hdmi_fb (
    input  wire        clk27,
    output wire        clk_px,
    output wire        lock,
    output wire [7:0]  rx,
    output wire [7:0]  ry,
    input  wire [3:0]  r_idx,
    output wire [7:0]  rp_line,
    output wire [3:0]  rp_idx,
    input  wire [11:0] rp_rgb,
    input  wire [11:0] border,
    input  wire        a_tog,           // 音（138K の hdmi_fb と同じ口。20K は DVI なので使わない）
    input  wire [15:0] a_l,
    input  wire [15:0] a_r,
    output wire        frame_end,
    output wire        tmds_clk_p,
    output wire        tmds_clk_n,
    output wire [2:0]  tmds_d_p,
    output wire [2:0]  tmds_d_n
);
    wire clk_x5;
    rPLL #(
        .FCLKIN("27"), .IDIV_SEL(0), .FBDIV_SEL(4), .ODIV_SEL(4),
        .DYN_IDIV_SEL("false"), .DYN_FBDIV_SEL("false"), .DYN_ODIV_SEL("false"),
        .PSDA_SEL("0000"), .DYN_DA_EN("true"), .DUTYDA_SEL("1000"),
        .CLKOUT_FT_DIR(1'b1), .CLKOUTP_FT_DIR(1'b1), .CLKOUT_DLY_STEP(0), .CLKOUTP_DLY_STEP(0),
        .CLKFB_SEL("internal"), .CLKOUT_BYPASS("false"), .CLKOUTP_BYPASS("false"), .CLKOUTD_BYPASS("false"),
        .DYN_SDIV_SEL(2), .CLKOUTD_SRC("CLKOUT"), .CLKOUTD3_SRC("CLKOUT"), .DEVICE("GW2AR-18C")
    ) pll (
        .CLKOUT(clk_x5), .LOCK(lock), .CLKOUTP(), .CLKOUTD(), .CLKOUTD3(),
        .RESET(1'b0), .RESET_P(1'b0), .CLKIN(clk27), .CLKFB(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0), .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0)
    );
    CLKDIV #(.DIV_MODE("5")) div5 (.CLKOUT(clk_px), .HCLKIN(clk_x5), .RESETN(lock), .CALIB(1'b0));

    reg [3:0] rst_cnt = 4'd15;
    wire rst = rst_cnt != 0;
    always @(posedge clk_px) if (!lock) rst_cnt <= 4'd15; else if (rst) rst_cnt <= rst_cnt - 4'd1;

    // 720×480p：横 720+16+62+60＝858、縦 480+9+6+30＝525、同期は負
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
    assign frame_end = hx == 10'd857 && vy == 10'd524;
    wire de0 = hx < 10'd720 && vy < 10'd480;
    wire hs0 = !(hx >= 10'd736 && hx < 10'd798);
    wire vs0 = !(vy >= 10'd489 && vy < 10'd495);
    wire in0 = hx >= 10'd104 && hx < 10'd616 && vy >= 10'd48 && vy < 10'd432;
    wire [9:0] sx = hx - 10'd104;
    wire [9:0] sy = vy - 10'd48;
    assign rx = sx[8:1];
    assign ry = sy[8:1];

    reg [7:0] ry1 = 0;
    reg [2:0] de_d = 0, hs_d = 3'b111, vs_d = 3'b111, in_d = 0;
    always @(posedge clk_px) begin
        ry1 <= ry;
        de_d <= {de_d[1:0], de0};
        hs_d <= {hs_d[1:0], hs0};
        vs_d <= {vs_d[1:0], vs0};
        in_d <= {in_d[1:0], in0};
    end
    assign rp_line = ry1;
    assign rp_idx = r_idx;
    wire [11:0] rgb = in_d[1] ? rp_rgb : border;

    wire [9:0] qb, qg, qr;
    tmds_encoder eb (.clk(clk_px), .de(de_d[1]), .d({rgb[3:0], rgb[3:0]}), .c({vs_d[1], hs_d[1]}), .q(qb));
    tmds_encoder eg (.clk(clk_px), .de(de_d[1]), .d({rgb[7:4], rgb[7:4]}), .c(2'b00), .q(qg));
    tmds_encoder er (.clk(clk_px), .de(de_d[1]), .d({rgb[11:8], rgb[11:8]}), .c(2'b00), .q(qr));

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
endmodule

`default_nettype wire
