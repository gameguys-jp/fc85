// SPDX-License-Identifier: CERN-OHL-P-2.0
// fc85 の 2 台（DR-255）。全部入りの 1 台（common/fc85_unit.v。fc85_ddr3_138k と同じ口）を 2 つ置き、どちらも
// Main RAM と Staging RAM を外の記憶（xm_* の口を台ごとに。138K は tang138k/xm_ddr3.v が 1 つの DDR3 で受ける）
// に置く。Boot ROM と文字 ROM は 2 台で 1 つ（common/rom_share.v）。48 MHz の PLL も 1 つで、1 台の時計は台ごとに
// 止まる。止めない側は 50 MHz で、1 台の時計は平均でちょうど 48 MHz になるように間引く（外の記憶を待って止めた分は、
// 間引きを減らして返す。xmem.v の PACE。DR-283）。
// 画面：台ごとの緩衝（video_fb.v）を、hdmi_fb の TWIN で左右に並べる（左が 1 台目）。
// 音：2 台の標本を足し、16 bit に収まらなければ端で止める（1 台が黙っていれば、1 台のときと同じ値）。
// MIDI：1 台目の MIDI OUT を 2 台目の MIDI IN に、2 台目の MIDI OUT を 1 台目の MIDI IN につなぐ（2 本のケーブルで
// 互いにつないだ形）。台の時計は別々に止まるので、台の出口と入口で 1 文字ずつ受けて送り直し（midi_retime.v）、外の線
// （2 台の間、ctl_rxd、ctl_txd）はいつも実時間の 31,250 bit/s にする（DR-280）。
// 状態の行（1 台目のフレームの終わりごと。UART_ASK と同じく、PC から 1 バイト受けるたびに送る・止めるを切り替える）：
//   F C L H B P X Y  1 台目（fc85_core.v と同じ意味）
//   M                1 台目の ACIA が送った数、送った byte の和、受けた数、受けた byte の和（各 16 bit。io_stub.v）
//   D                1 台目の本体 DAC の値の列の、終わったブロック（256 拍）の数と、最後のブロックの検査値
//                    （16 bit と 32 bit。dac_crc.v）
//   f c l h b p x y m d  2 台目（そのときに終わっている最後のフレーム。y・m・d はその時点の値）
//   Z                外の記憶の口の状態（xm_st）
// 文字 p だけは切り替えに使わず、dbg_ask を返す（外の回路が自分の行を dbg_tx で送る。tang138k/pcie_138k.v）。
// ctl_*：外（PC。common/pcie_ctl.v）からの指図：台を止める、カートリッジ（CART_EXT が 1 なら外の記憶に置く。
// DR-263）、パッド、2 台の MIDI の線をつなぐか（ctl_cut が 1 なら、2 台目の OUT から 1 台目の IN への線だけを切る）、PC から来る
// MIDI の線（2 台のケーブルと同じ線に重ねる。High が休み）。
// bw_*：ベンドの設定と共有の ROM の中身（BEND が 1 のとき。common/bend_regs.v。台 u は bw_we の bit u。DR-271）。
// tap_*：2 台の画面と音をそのまま外に出す（common/pcie_twin.v が PC に送る。DR-262）。使わない板では空ける。
// ROM_AW・CART_AW・CART_B_AW は板の top を通して build.py が書き換える。カートリッジは台ごとに置く（1 台目は
// cart_rom.hex、2 台目は cart_b.hex。--cart-b がなければ同じ像。DR-258）。
`default_nettype none

module fc85_twin #(
    parameter integer ROM_AW = 13,
    parameter integer CART_AW = 0,
    parameter integer CART_B_AW = 0,
    parameter integer CART_EXT = 0,
    parameter integer DOC = 0,          // DOC 子基板を置く（ctl_doc が 1 の台に挿してある。DR-264）
    parameter integer BEND = 0          // ベンドの回路を置く（DR-271）
) (
    input  wire         clk,            // 板の水晶（138K は 50 MHz。pll48 と hdmi_fb が受ける）
    output wire         uart_tx,
    input  wire         uart_rx,
    output wire         tmds_clk_p,
    output wire         tmds_clk_n,
    output wire [2:0]   tmds_d_p,
    output wire [2:0]   tmds_d_n,
    // 外の記憶（台 u は bit u など。形は tang138k/xm_ddr3.v）。止めない 50 MHz（sysf_o）の側
    output wire         sysf_o,
    input  wire         xm_ok,
    output wire [1:0]   xm_cv,
    input  wire [1:0]   xm_cr,
    output wire [1:0]   xm_cw,
    output wire [39:0]  xm_ca,
    output wire [31:0]  xm_cd,
    output wire [3:0]   xm_cm,
    input  wire [1:0]   xm_rv,
    output wire [1:0]   xm_rr,
    input  wire [511:0] xm_rd,
    input  wire [3:0]   xm_st,
    // ベンドの設定（使わなければ 0）
    input  wire         bw_clk,
    input  wire [1:0]   bw_we,
    input  wire [35:0]  bw_d,
    // 外からの指図（台 u は bit u など。使わなければ ctl_link と ctl_rxd は 1、ほかは 0）
    input  wire [1:0]   ctl_hold,
    input  wire [1:0]   ctl_cart,
    input  wire [1:0]   ctl_doc,
    input  wire [31:0]  ctl_pad,        // {2 台目の B、A、1 台目の B、A}
    input  wire         ctl_link,       // 1：2 台の MIDI を互いにつなぐ
    input  wire         ctl_cut,        // 1：2 台目の OUT → 1 台目の IN はつながない
    input  wire [1:0]   ctl_rxd,
    output wire [1:0]   ctl_txd,        // 2 台の MIDI OUT の線
    // 画面と音の写し（台 u は bit u など。tap_clk は 1 台の時計、tap_a_* は sysf_o の側）
    output wire [1:0]   tap_clk,
    output wire [1:0]   tap_px_we,
    output wire [15:0]  tap_px_x,
    output wire [15:0]  tap_px_y,
    output wire [7:0]   tap_px_idx,
    output wire [1:0]   tap_pal_we,
    output wire [7:0]   tap_pal_idx,
    output wire [23:0]  tap_pal_rgb,
    output wire [1:0]   tap_fe,
    output wire [567:0] tap_snap,       // フレームの記録（common/pcie_tap.v の snap）
    output wire         tap_a_tog,
    output wire [31:0]  tap_a_l,
    output wire [31:0]  tap_a_r,
    // HDMI の画素クロックと 5 倍のクロック、リセット（NTSC の出力が使う）
    output wire         vclk_o,
    output wire         vclk5_o,
    output wire         vrst_o,
    // 外の回路の観察の行（使わなければ dbg_tx は 1）
    output wire         dbg_ask,
    input  wire         dbg_tx
);
    wire sysf, lock;
    pll48 #(.ODIV(24)) pll (.clkin(clk), .clkout(sysf), .lock(lock));
    assign sysf_o = sysf;

    // ------------------------------------------------------------ 2 台
    wire [1:0] sys, px_we, pal_we, frame_end, mready, str, haltedn, a_tog, midi;
    wire [15:0] px_x, px_y, pal_line;
    wire [7:0] px_idx, pal_idx;
    wire [23:0] pal_rgb;
    wire [63:0] crc, xm_fills, xm_stops;
    wire [127:0] midi_cnt;
    wire [31:0] dac_n;
    wire [63:0] dac_crc;
    wire [31:0] frames, late, berr;
    wire [47:0] pc;
    wire [31:0] a_l, a_r;
    wire [2*ROM_AW-1:0] rom_xa;
    wire [31:0] rom_xq;
    wire [29:0] crom_xa;
    wire [15:0] crom_xq;
    wire [1:0] u_out, u_in;               // 台の側の線（台の時計）
    wire [1:0] midi_in = {midi[0] | !ctl_link, midi[1] | !ctl_link | ctl_cut} & ctl_rxd;
    wire rom_we;
    wire [31:0] rom_wd;
    assign ctl_txd = midi;
    midi_retime #(.CO(1600)) mo0 (.ci(sys[0]), .rx(u_out[0]), .co(sysf), .tx(midi[0]));
    midi_retime #(.CO(1600)) mo1 (.ci(sys[1]), .rx(u_out[1]), .co(sysf), .tx(midi[1]));
    midi_retime #(.CI(1600)) mi0 (.ci(sysf), .rx(midi_in[0]), .co(sys[0]), .tx(u_in[0]));
    midi_retime #(.CI(1600)) mi1 (.ci(sysf), .rx(midi_in[1]), .co(sys[1]), .tx(u_in[1]));
    // 2 つは同じ形（u0 が 1 台目、u1 が 2 台目。時間の制約が名前で時計を指すので、生成の繰返しにしない）
    fc85_unit #(
        .ROM_AW(ROM_AW), .CART_AW(CART_AW), .DRAW_EXT(1), .DSP(1), .FABRIC(1), .VRAM_BRAM(1), .AUDIO(1),
        .TEMPORAL(1), .MAIN_BRAM(1), .XT(1), .ROM_EXT(1), .CART_EXT(CART_EXT),
        .DOC(DOC), .BEND(BEND), .PACE(1)
    ) u0 (
        .sysf(sysf), .lock(lock), .sys_o(sys[0]),
        .O_sdram_clk(), .O_sdram_cke(), .O_sdram_cs_n(), .O_sdram_cas_n(), .O_sdram_ras_n(),
        .O_sdram_wen_n(), .O_sdram_dqm(), .O_sdram_addr(), .O_sdram_ba(), .IO_sdram_dq(),
        .xm_ok(xm_ok), .xm_cv(xm_cv[0]), .xm_cr(xm_cr[0]), .xm_cw(xm_cw[0]), .xm_ca(xm_ca[19:0]),
        .xm_cd(xm_cd[15:0]), .xm_cm(xm_cm[1:0]), .xm_rv(xm_rv[0]), .xm_rr(xm_rr[0]), .xm_rd(xm_rd[255:0]),
        .rom_xa(rom_xa[ROM_AW - 1:0]), .rom_xq(rom_xq[15:0]), .crom_xa(crom_xa[14:0]), .crom_xq(crom_xq[7:0]),
        .px_we(px_we[0]), .px_x(px_x[7:0]), .px_y(px_y[7:0]), .px_idx(px_idx[3:0]),
        .pal_we(pal_we[0]), .pal_line(pal_line[7:0]), .pal_idx(pal_idx[3:0]), .pal_rgb(pal_rgb[11:0]),
        .a_tog(a_tog[0]), .a_l(a_l[15:0]), .a_r(a_r[15:0]),
        .hold(ctl_hold[0]), .cart_in(ctl_cart[0]), .doc_in(ctl_doc[0]), .pad_a(ctl_pad[7:0]), .pad_b(ctl_pad[15:8]),
        .bw_clk(bw_clk), .bw_we(bw_we[0]), .bw_d(bw_d), .rom_we(rom_we), .rom_wd(rom_wd),
        .midi_rxd(u_in[0]), .midi_txd(u_out[0]),
        .midi_cnt(midi_cnt[63:0]), .dac_n(dac_n[15:0]), .dac_crc(dac_crc[31:0]),
        .frame_end(frame_end[0]), .frames(frames[15:0]), .crc(crc[31:0]), .late(late[15:0]), .cmds(),
        .vwrites(), .stalls(), .dbg(), .mready(mready[0]), .str(str[0]), .haltedn(haltedn[0]), .por_o(),
        .berr(berr[15:0]), .pc(pc[23:0]), .xm_fills(xm_fills[31:0]), .xm_stops(xm_stops[31:0]), .xm_dbg()
    );
    fc85_unit #(
        .ROM_AW(ROM_AW), .CART_AW(CART_B_AW), .CART_HEX("cart_b.hex"), .DRAW_EXT(1), .DSP(1), .FABRIC(1),
        .VRAM_BRAM(1), .AUDIO(1), .TEMPORAL(1), .MAIN_BRAM(1), .XT(1), .ROM_EXT(1), .CART_EXT(CART_EXT),
        .DOC(DOC), .BEND(BEND), .PACE(1)
    ) u1 (
        .sysf(sysf), .lock(lock), .sys_o(sys[1]),
        .O_sdram_clk(), .O_sdram_cke(), .O_sdram_cs_n(), .O_sdram_cas_n(), .O_sdram_ras_n(),
        .O_sdram_wen_n(), .O_sdram_dqm(), .O_sdram_addr(), .O_sdram_ba(), .IO_sdram_dq(),
        .xm_ok(xm_ok), .xm_cv(xm_cv[1]), .xm_cr(xm_cr[1]), .xm_cw(xm_cw[1]), .xm_ca(xm_ca[39:20]),
        .xm_cd(xm_cd[31:16]), .xm_cm(xm_cm[3:2]), .xm_rv(xm_rv[1]), .xm_rr(xm_rr[1]), .xm_rd(xm_rd[511:256]),
        .rom_xa(rom_xa[2 * ROM_AW - 1:ROM_AW]), .rom_xq(rom_xq[31:16]), .crom_xa(crom_xa[29:15]),
        .crom_xq(crom_xq[15:8]),
        .px_we(px_we[1]), .px_x(px_x[15:8]), .px_y(px_y[15:8]), .px_idx(px_idx[7:4]),
        .pal_we(pal_we[1]), .pal_line(pal_line[15:8]), .pal_idx(pal_idx[7:4]), .pal_rgb(pal_rgb[23:12]),
        .a_tog(a_tog[1]), .a_l(a_l[31:16]), .a_r(a_r[31:16]),
        .hold(ctl_hold[1]), .cart_in(ctl_cart[1]), .doc_in(ctl_doc[1]), .pad_a(ctl_pad[23:16]), .pad_b(ctl_pad[31:24]),
        .bw_clk(bw_clk), .bw_we(bw_we[1]), .bw_d(bw_d), .rom_we(), .rom_wd(),
        .midi_rxd(u_in[1]), .midi_txd(u_out[1]),
        .midi_cnt(midi_cnt[127:64]), .dac_n(dac_n[31:16]), .dac_crc(dac_crc[63:32]),
        .frame_end(frame_end[1]), .frames(frames[31:16]), .crc(crc[63:32]), .late(late[31:16]), .cmds(),
        .vwrites(), .stalls(), .dbg(), .mready(mready[1]), .str(str[1]), .haltedn(haltedn[1]), .por_o(),
        .berr(berr[31:16]), .pc(pc[47:24]), .xm_fills(xm_fills[63:32]), .xm_stops(xm_stops[63:32]), .xm_dbg()
    );

    rom_share #(.ROM_AW(ROM_AW)) rom (
        .clka(sys[0]), .we(rom_we), .wd(rom_wd), .ra(rom_xa[ROM_AW - 1:0]), .rqa(rom_xq[15:0]), .ca(crom_xa[14:0]), .cqa(crom_xq[7:0]),
        .clkb(sys[1]), .rb(rom_xa[2 * ROM_AW - 1:ROM_AW]), .rqb(rom_xq[31:16]), .cb(crom_xa[29:15]),
        .cqb(crom_xq[15:8])
    );

    // ------------------------------------------------------------ 画面
    wire clk_px, hdmi_lock;
    wire [7:0] rx, ry, rp_line;
    wire [3:0] r_idx0, r_idx1, rp_idx0;
    wire [11:0] rp_rgb0, rp_rgb1;
    video_fb fb0 (
        .wclk(sys[0]), .px_we(px_we[0]), .px_x(px_x[7:0]), .px_y(px_y[7:0]), .px_idx(px_idx[3:0]),
        .pal_we(pal_we[0]), .pal_line(pal_line[7:0]), .pal_idx(pal_idx[3:0]), .pal_rgb(pal_rgb[11:0]),
        .rclk(clk_px), .rx(rx), .ry(ry), .r_idx(r_idx0), .rp_line(rp_line), .rp_idx(rp_idx0), .rp_rgb(rp_rgb0)
    );
    video_fb fb1 (
        .wclk(sys[1]), .px_we(px_we[1]), .px_x(px_x[15:8]), .px_y(px_y[15:8]), .px_idx(px_idx[7:4]),
        .pal_we(pal_we[1]), .pal_line(pal_line[15:8]), .pal_idx(pal_idx[7:4]), .pal_rgb(pal_rgb[23:12]),
        .rclk(clk_px), .rx(rx), .ry(ry), .r_idx(r_idx1), .rp_line(rp_line), .rp_idx(r_idx1), .rp_rgb(rp_rgb1)
    );

    // ------------------------------------------------------------ 音（2 台を足して 16 bit の端で止める）
    reg a_tg = 1'b0, tog_d = 1'b0;
    reg signed [15:0] m_l = 0, m_r = 0;
    wire signed [16:0] s_l = $signed(a_l[15:0]) + $signed(a_l[31:16]);
    wire signed [16:0] s_r = $signed(a_r[15:0]) + $signed(a_r[31:16]);
    function signed [15:0] clip(input signed [16:0] v);
        clip = (v > 17'sd32767) ? 16'sh7FFF : (v < -17'sd32768) ? 16'sh8000 : v[15:0];
    endfunction
    // 2 台の標本は同じ止めない時計の同じ周期に置かれる（fc85_unit.v の a_cnt）。足した値を置いてから返す
    always @(posedge sysf) begin
        tog_d <= a_tog[0];
        if (tog_d != a_tog[0]) begin
            m_l <= clip(s_l);
            m_r <= clip(s_r);
            a_tg <= ~a_tg;
        end
    end

    assign vclk_o = clk_px;
    hdmi_fb #(.TWIN(1)) hdmi (
        .clk27(clk), .clk_px(clk_px), .lock(hdmi_lock), .clk_x5_o(vclk5_o), .rst_o(vrst_o), .rx(rx), .ry(ry), .r_idx(r_idx0),
        .rp_line(rp_line), .rp_idx(rp_idx0), .rp_rgb(rp_rgb0), .rp_rgb_b(rp_rgb1), .border(12'h000),
        .a_tog(a_tg), .a_l(m_l), .a_r(m_r), .frame_end(),
        .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n)
    );

    // ------------------------------------------------------------ 状態の行
    reg send = 1'b0, fe_d = 1'b0, talk = 1'b0;
    reg [24:0] quiet = 0;            // フレームが来ないときも 0.5 秒ごとに送る
    reg fe_h = 1'b0;                 // 間の立下りで受けたもの（xwave.v の h_* と同じ理由）
    always @(negedge sysf) fe_h <= frame_end[0];
    wire fe = fe_h && !fe_d;
    wire rxv, st_tx;
    wire [7:0] rxb;
    wire ask = rxv && rxb != "p";
    assign dbg_ask = rxv && rxb == "p";
    assign uart_tx = st_tx && dbg_tx;
    uart_rx #(.DIV(434)) urx (.clk(sysf), .rx(uart_rx), .data(rxb), .valid(rxv));
    always @(posedge sysf) begin
        fe_d <= fe_h;
        if (ask) talk <= ~talk;
        send <= talk && (fe || quiet == 25'd25_000_000);
        quiet <= (fe || quiet == 25'd25_000_000) ? 25'd0 : quiet + 25'd1;
    end
    status_uart #(
        .LEN(184),                  // CR LF と合わせて 16.16 ms で、1 フレーム（16.69 ms）に収まる
        .TPL({"F%%%% C%%%%%%%% L%%%% H% B%%%% P%%%%%% X%%%%%%%% Y%%%%%%%% M%%%%%%%%%%%%%%%% D%%%%%%%%%%%% ",
              "f%%%% c%%%%%%%% l%%%% h% b%%%% p%%%%%% x%%%%%%%% y%%%%%%%% m%%%%%%%%%%%%%%%% d%%%%%%%%%%%% Z%"}),
        .NDIG(143),
        .DIV(434)
    ) st (
        .clk(sysf), .send(send),
        .v({frames[15:0], crc[31:0], late[15:0], 1'b0, mready[0], str[0], ~haltedn[0], berr[15:0], pc[23:0],
            xm_fills[31:0], xm_stops[31:0], midi_cnt[63:0], dac_n[15:0], dac_crc[31:0],
            frames[31:16], crc[63:32], late[31:16], 1'b0, mready[1], str[1], ~haltedn[1], berr[31:16], pc[47:24],
            xm_fills[63:32], xm_stops[63:32], midi_cnt[127:64], dac_n[31:16], dac_crc[63:32], xm_st}),
        .tx(st_tx)
    );

    // ------------------------------------------------------------ 画面と音の写し
    assign tap_clk = sys;
    assign tap_px_we = px_we;
    assign tap_px_x = px_x;
    assign tap_px_y = px_y;
    assign tap_px_idx = px_idx;
    assign tap_pal_we = pal_we;
    assign tap_pal_idx = pal_idx;
    assign tap_pal_rgb = pal_rgb;
    assign tap_fe = frame_end;
    assign tap_snap = {
        frames[31:16], crc[63:32], late[31:16], 1'b0, mready[1], str[1], ~haltedn[1], berr[31:16], pc[47:24],
        xm_fills[63:32], xm_stops[63:32], midi_cnt[127:64], dac_n[31:16], dac_crc[63:32],
        frames[15:0], crc[31:0], late[15:0], 1'b0, mready[0], str[0], ~haltedn[0], berr[15:0], pc[23:0],
        xm_fills[31:0], xm_stops[31:0], midi_cnt[63:0], dac_n[15:0], dac_crc[31:0]};
    assign tap_a_tog = a_tog[0];
    assign tap_a_l = a_l;
    assign tap_a_r = a_r;
endmodule

`default_nettype wire
