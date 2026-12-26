// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Mega 138K Dock：fc85 の画面（video_fb.v）と音を HDMI の 1280×720p（74.1667 MHz、59.94 Hz、同期は正）に、
// 縦横 3 倍（768×576、左上 256, 72）で出す。外は縁の色。tang20k/hdmi_fb.v と同じ口（common/fc85_core.v が使う。
// DR-250）で、clk27 には板の 50 MHz が来る。クロックと出し方は hdmi_test.v と同じ（DR-249：50 MHz → PLL の
// VCO 1112.5 MHz ÷3 → CLKDIV ÷5、OSER10 で TMDS、クロックの線は画素クロックをそのまま、ELVDS_OBUF）。
// 画面の読出しは video_fb の 2 段（色番号 → そのラインのパレット）で、その後に 1 段受けてから符号器に入れるので、
// 同期と表示の印は 3 周期遅らせる。3 倍の拡大は割り算をせず、画面の左上から数える。
// HDMI_AUDIO が 1 なら HDMI にして音を載せる（common/hdmi_island.v）。音の標本は 48 MHz の側で a_l・a_r を置いてから
// a_tog を返すので、こちらで a_tog の変わり目を同期化して取る。
// TWIN が 1 なら、2 台の画面を縦横 2 倍（512×384）で左右に並べる（左上 64, 168 と 704, 168。DR-255）。2 台目の画面
// の緩衝にも同じ rx・ry・rp_line を渡し、その色番号をそのまま 2 台目のパレットの番地にして、値を rp_rgb_b で受ける。
`default_nettype none

module hdmi_fb #(
    parameter integer HDMI_AUDIO = 1,
    parameter integer TWIN = 0
) (
    input  wire        clk27,           // 板の水晶（138K は 50 MHz）
    output wire        clk_px,
    output wire        lock,
    output wire        clk_x5_o,        // NTSC の出力（common/ntsc_out.v）が使う時計とリセット
    output wire        rst_o,
    output wire [7:0]  rx,
    output wire [7:0]  ry,
    input  wire [3:0]  r_idx,
    output wire [7:0]  rp_line,
    output wire [3:0]  rp_idx,
    input  wire [11:0] rp_rgb,
    input  wire [11:0] rp_rgb_b,        // 2 台目のパレットの値（TWIN）
    input  wire [11:0] border,
    input  wire        a_tog,           // 音の標本（48 kHz。変わるたびに 1 つ）
    input  wire [15:0] a_l,
    input  wire [15:0] a_r,
    output wire        frame_end,
    output wire        tmds_clk_p,
    output wire        tmds_clk_n,
    output wire [2:0]  tmds_d_p,
    output wire [2:0]  tmds_d_n
);
    wire clk_x5;
    assign clk_x5_o = clk_x5;
    PLL #(
        .FCLKIN("50"),
        .IDIV_SEL(1),               // 比較 50 MHz
        .FBDIV_SEL(1),
        .MDIV_SEL(22),              // VCO 50×22.25＝1112.5 MHz
        .MDIV_FRAC_SEL(2),
        .ODIV0_SEL(3),              // 370.833 MHz
        .CLKOUT0_EN("TRUE"),
        .CLKOUT1_EN("FALSE"), .CLKOUT2_EN("FALSE"), .CLKOUT3_EN("FALSE"), .CLKOUT4_EN("FALSE"),
        .CLKOUT5_EN("FALSE"), .CLKOUT6_EN("FALSE")
    ) pll (
        .CLKIN(clk27), .CLKFB(1'b0), .RESET(1'b0), .PLLPWD(1'b0), .RESET_I(1'b0), .RESET_O(1'b0),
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
    CLKDIV #(.DIV_MODE("5")) div5 (.CLKOUT(clk_px), .HCLKIN(clk_x5), .RESETN(lock), .CALIB(1'b0));

    reg [3:0] rst_cnt = 4'd15;
    wire rst = rst_cnt != 0;
    assign rst_o = rst;
    always @(posedge clk_px) if (!lock) rst_cnt <= 4'd15; else if (rst) rst_cnt <= rst_cnt - 4'd1;

    // 1280×720p：横 1280+110+40+220＝1650、縦 720+5+5+20＝750、同期は正。SC は拡大の倍率、X0・X1・Y0 は画面の左上
    localparam [10:0] HT = 11'd1649, VT = 11'd749;
    localparam [1:0] SC = TWIN != 0 ? 2'd2 : 2'd3;
    localparam [10:0] X0 = TWIN != 0 ? 11'd64 : 11'd256, X1 = 11'd704, Y0 = TWIN != 0 ? 11'd168 : 11'd72;
    localparam [10:0] WD = 11'd256 * SC, HG = 11'd192 * SC;
    reg [10:0] hx = 0, vy = 0;
    wire [10:0] vy_next = (vy == VT) ? 11'd0 : vy + 11'd1;
    always @(posedge clk_px) begin
        if (rst) begin
            hx <= 0; vy <= 0;
        end else if (hx == HT) begin
            hx <= 0;
            vy <= vy_next;
        end else begin
            hx <= hx + 11'd1;
        end
    end
    assign frame_end = hx == HT && vy == VT;
    wire de0 = hx < 11'd1280 && vy < 11'd720;
    wire hs0 = hx >= 11'd1390 && hx < 11'd1430;
    wire vs0 = vy >= 11'd725 && vy < 11'd730;
    wire in0 = hx >= X0 && hx < X0 + WD && vy >= Y0 && vy < Y0 + HG;
    wire in1 = TWIN != 0 && hx >= X1 && hx < X1 + WD && vy >= Y0 && vy < Y0 + HG;

    // SC 倍：画面の左上（X0, Y0。TWIN なら X1 も）で 0 にし、SC 画素・SC ラインごとに 1 進める（画面の外では印
    // in0・in1 が隠す）
    reg [7:0] rxc = 0, ryc = 0;
    reg [1:0] hsub = 0, vsub = 0;
    always @(posedge clk_px) begin
        if (hx == X0 - 11'd1 || (TWIN != 0 && hx == X1 - 11'd1)) begin
            rxc <= 0; hsub <= 0;
        end else if (hsub == SC - 2'd1) begin
            rxc <= rxc + 8'd1; hsub <= 0;
        end else begin
            hsub <= hsub + 2'd1;
        end
        if (hx == HT) begin
            if (vy_next == Y0) begin
                ryc <= 0; vsub <= 0;
            end else if (vsub == SC - 2'd1) begin
                ryc <= ryc + 8'd1; vsub <= 0;
            end else begin
                vsub <= vsub + 2'd1;
            end
        end
    end
    assign rx = rxc;
    assign ry = ryc;

    reg [7:0] ry1 = 0;
    reg [2:0] de_d = 0, hs_d = 0, vs_d = 0, in_d = 0, in1_d = 0;
    always @(posedge clk_px) begin
        ry1 <= ry;
        de_d <= {de_d[1:0], de0};
        hs_d <= {hs_d[1:0], hs0};
        vs_d <= {vs_d[1:0], vs0};
        in_d <= {in_d[1:0], in0};
        in1_d <= {in1_d[1:0], in1};
    end
    assign rp_line = ry1;
    assign rp_idx = r_idx;
    // パレットの値（rx を出してから 2 周期後）を 1 段受ける
    reg [11:0] rgb = 0;
    always @(posedge clk_px) rgb <= in_d[1] ? rp_rgb : in1_d[1] ? rp_rgb_b : border;

    // 符号器に入る段（3 周期後）の位置
    reg [10:0] hx1 = 0, hx2 = 0, hx3 = 0, vy1 = 0, vy2 = 0, vy3 = 0;
    always @(posedge clk_px) begin
        {hx3, hx2, hx1} <= {hx2, hx1, hx};
        {vy3, vy2, vy1} <= {vy2, vy1, vy};
    end

    wire [1:0] c1, c2;
    wire ovr;
    wire [9:0] s0, s1, s2;
    generate
        if (HDMI_AUDIO != 0) begin : g_hdmi
            reg [2:0] tog_s = 0;
            always @(posedge clk_px) tog_s <= {tog_s[1:0], a_tog};
            hdmi_island #(.HA(11'd1280), .HT(HT), .VA(11'd720), .VT(VT), .VIC(8'd4)) isl (
                .clk(clk_px), .hx(hx3), .vy(vy3), .hs(hs_d[2]), .vs(vs_d[2]),
                .a_stb(tog_s[2] ^ tog_s[1]), .a_l(a_l), .a_r(a_r),
                .c1(c1), .c2(c2), .ovr(ovr), .s0(s0), .s1(s1), .s2(s2)
            );
        end else begin : g_dvi
            assign c1 = 2'b00;
            assign c2 = 2'b00;
            assign ovr = 1'b0;
            assign s0 = 10'd0;
            assign s1 = 10'd0;
            assign s2 = 10'd0;
        end
    endgenerate

    wire [9:0] eqb, eqg, eqr;
    tmds_encoder eb (.clk(clk_px), .de(de_d[2]), .d({rgb[3:0], rgb[3:0]}), .c({vs_d[2], hs_d[2]}), .q(eqb));
    tmds_encoder eg (.clk(clk_px), .de(de_d[2]), .d({rgb[7:4], rgb[7:4]}), .c(c1), .q(eqg));
    tmds_encoder er (.clk(clk_px), .de(de_d[2]), .d({rgb[11:8], rgb[11:8]}), .c(c2), .q(eqr));
    wire [9:0] qb = ovr ? s0 : eqb;
    wire [9:0] qg = ovr ? s1 : eqg;
    wire [9:0] qr = ovr ? s2 : eqr;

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

    ELVDS_OBUF bclk (.I(clk_px), .O(tmds_clk_p), .OB(tmds_clk_n));
    ELVDS_OBUF b0 (.I(sb), .O(tmds_d_p[0]), .OB(tmds_d_n[0]));
    ELVDS_OBUF b1 (.I(sg), .O(tmds_d_p[1]), .OB(tmds_d_n[1]));
    ELVDS_OBUF b2 (.I(sr), .O(tmds_d_p[2]), .OB(tmds_d_n[2]));
endmodule

`default_nettype wire
