// SPDX-License-Identifier: CERN-OHL-P-2.0
// HD63484 の表示の時刻と VRAM の表示の読出し（エミュレータ hd63484.rs の plan_raster・display_tick に合わせる）。
// 1 tick は 2CLK の 1 周期（1 点）。tick ごとに dot を 1 進め、ラインの終わりで dot 0 に戻ってラスタを進め、
// そのときのレジスタからラスタの計画を立てる（途中で書いたレジスタは次のラスタから効く）：
//   1 ライン 2·HC 点（HC＝HSR[15:8]＋1）、背景の表示期間は h_start＝2·(HSW＋HDS) から 2·HDW 点（HSW＝HSR[4:0]、
//   HDS＝HDR[15:8]＋1、HDW＝HDR[7:0]＋1）、ラスタは VC＝VSR[11:0]。
//   縦の分割（U85 p.75–78）：VSW＋VDS（VSW＝VDR[4:0]、VDS＝VDR[15:8]＋1）から、上画面（DCR の SE0≥2 なら
//   SP0＝r8C ラスタ）、基本画面（SP1＝r8A）、下画面（SE2≥2 なら SP2＝r8E）の順に積む。表示（SE＝11、基本画面は
//   SE1＝1）なら番地を出し、ブランクなら場所だけ取る。画面 s の番地は SAR（rC4・rC6 から 8 byte ずつ）＋行×MW
//   （rC2 から 8 byte ずつ）。基本画面だけ縦横のズーム（ZFR＝rEA の HZF・VZF。U85 p.110）：行は VZF＋1 ラスタ
//   ごと、同じ番地を HZF＋1 回の表示サイクルで出す（2 回目からは読まない）。
//   ウィンドウ（SE3≥2。U85 p.83–84、p.89–90）：横は 2·(HSW＋HWS) から 2·HWW 点（HWS＝HWR[15:8]＋1、
//   HWW＝HWR[7:0]＋1）、縦は VSW＋VWS[11:0]＋1 から VWW[11:0] ラスタ。番地は SAR3＋(ラスタ−頭)×MW3。
//   ウィンドウの中の表示サイクルはウィンドウの語を読み（ブランクなら読まない）、背景の番地とズームは進める。
//   表示サイクルは h_start−周期 から（背景の前読み）周期ごと（インタリーブなら 4 点、単一なら 2 点）。
//   描画に使える点：dot＜2·HSW（OMR の RAM＝0 のリフレッシュ）、属性のサイクル（2·HSW−2 から 2 点）、
//   表示サイクル（ズームの 2 回目も。単一アクセスで ACP＝1 なら除く）の点とその次の点、のどれでもない点。
//   DISP は DSK（OMR[9:8]）×2 点遅らせる。DCR の DSP＝0 なら DISP1 は背景、DISP2 はウィンドウの表示期間、
//   DSP＝1 なら DISP1 は両方の横の範囲、DISP2 は両方の縦の範囲（U85 p.76）。
//   カーソル（CDR＝rE8、GCRX＝r98、GCRYS・GCRYE＝r9A・r9C。U85 p.94、p.107–109）：CDR[15:14]＝10 は CXS〜CXE の
//   メモリサイクル・CYS〜CYE のラスタ（VSYNC の終わりから）で CUD1、11 は十字（CYS〜CYE のラスタの全部が CUD1、
//   CXS〜CXE が CUD2。CSK＝0 なら CUD2 を出さない）。横は CSK（OMR[11:10]）×2 点遅らせる。
//   点滅（CDR の CON・COFF、BCR＝r90 の BLINK1）：ON が 4(on＋1)、OFF が 4(off＋1) フィールド（on＝0 は常に
//   OFF、off＝0 は常に ON）。点滅ごとの数えを 4 フィールドごとに 1 進め、m＝on＋off＋2 で 0 に戻し、数え≦on の
//   間を ON とする（DR-237）。フィールドはラスタが 0 に戻るたびに数える（電源投入で 0）。
//   属性（HSYNC の最後のメモリサイクルの 2 点目、dot＝2·HSW−1）：BLINK1、HZ（基本画面なら HZF）、SDA の下位
//   2 bit（分割の SAR の上の語の bit 9–8）を出力段（video_out.v）へ。
//   HSYNC・VSYNC の端子は今のレジスタから（dot＜2·HSW、ラスタ＜VSW で Low）。STR＝0 の間は dot・ラスタが 0。
//   STR が立った最初の tick は、ラスタ 0 の計画を立てて dot 1 になる。
// 未実装：GAI≠0（番地の増分は 1 とする）、ブロックカーソル。
//
// FPGA の工夫：VRAM は SDRAM にあり、読出しの点ちょうどには読めない。ラスタの頭で、そのラスタで読みうる語を、
// 背景とウィンドウの 2 つの写し（lbb・lbw）に先に読み（pf_*。1 語 10 周期ほど。両方に残りがあれば交互）、読出しの
// 点ではその写しを出す。描画が、まだ読出しの点の来ていない語に書いたら（mirror_*）、写しも書き替える。描画の
// 書込みは SDRAM の前の列（acrtc_draw.v）で待つことがあるので、その列に書込みが残っている語は読みに行かず、
// 頼んでから答えまでに描画が書いた語の答えは捨てる。これで「読出しの点の時の VRAM」を出す（エミュレータも
// 読出しの点で VRAM を読む）。
// 番地（行＝ラスタの相対の位置÷(VZF＋1)、と掛け算）はラスタの頭から 12〜24 周期ほどかけて求め、済んでから
// 先読みを始める（最初の読出しの点はふつう 60 点≈536 周期の後）。
// 表示の側のレジスタは、CPU の T1 の tick の 1 周期前（wr_t1）に書く（acrtc.v）。
`default_nettype none

module acrtc_disp (
    input  wire        clk,
    input  wire        tick,         // この周期が 2CLK の 1 周期
    input  wire        la,           // この周期の 2CLK の縁は、周期の終わりより前（同じ時刻の 16 MHz の縁より前）
    input  wire        str,          // OMR の STR
    input  wire [15:0] omr,          // OMR（表示の側の写し）：ACM[3]、RAM[7]、DSK[9:8]、CSK[11:10]、ACP[13]
    input  wire [15:0] dcr,
    // 表示の側のレジスタの書込み（r82〜rFE）
    input  wire        wr_t1,
    input  wire [7:0]  ar,
    input  wire [15:0] din,
    // この tick の値：dot・raster は ev（tick の次の周期）から、ほかは ov（ev の次の周期）から、次の tick まで
    // 有効。fetch と attr_we は ov の周期だけ
    output reg         ev = 1'b0,
    output reg         ov = 1'b0,
    output reg  [8:0]  dot = 0,
    output reg  [8:0]  raster = 0,
    output reg         disp1 = 1'b0,
    output reg         disp2 = 1'b0,
    output reg         cud = 1'b0,       // CUD1 か CUD2
    output reg         free = 1'b0,      // 描画がバスを使える
    output reg         fetch = 1'b0,     // 表示の読出しの点（ズームの 2 回目とブランクの穴は含まない）
    output wire [15:0] fword,            // その語
    output reg         attr_we = 1'b0,   // 属性を出す点
    output reg         attr_blink1 = 1'b0,
    output reg  [3:0]  attr_hz = 0,
    output reg  [1:0]  attr_sda = 0,
    output wire        hsync_n,
    output wire        hsync_la,         // 16 MHz の縁で取る HSYNC（High）：この周期の縁の後の値
    output wire        vsync_n,
    output reg  [15:0] late = 0,         // 読出しの点に先読みが間に合わなかった数
    // 先読みの口（VRAM の語の番地。ack まで保つ）
    output reg         pf_req = 1'b0,
    output reg  [15:0] pf_addr = 0,
    input  wire        pf_ack,
    input  wire [15:0] pf_data,
    // 次に頼む語の番地と、その語への描画の書込みが SDRAM の前の列に残っているか（acrtc_draw.v）
    output wire [15:0] pq_addr,
    input  wire        pq_hit,
    // 描画の書込み（この周期に VRAM に書いたとみなす語）
    input  wire        mirror_we,
    input  wire [15:0] mirror_addr,
    input  wire [15:0] mirror_data
);
    // ---------------------------------------------------------------- 表示の側のレジスタ
    // SAR の上位 4 bit（番地の 19–16）は、VRAM（64K 語）の番地に効かないので持たない
    reg [15:0] hsr = 0, hdr = 0, vsr = 0, vdr = 0, sp0 = 0, sp1 = 0, sp2 = 0, bcr = 0;
    reg [15:0] hwr = 0, vws = 0, vww = 0, gcrx = 0, gcrys = 0, gcrye = 0, cdr = 0, zfr = 0;
    reg [11:0] mw0 = 0, mw1 = 0, mw2 = 0, mw3 = 0;
    reg [1:0]  sd0 = 0, sd1 = 0, sd2 = 0;
    reg [15:0] sl0 = 0, sl1 = 0, sl2 = 0, sl3 = 0;
    always @(posedge clk) if (wr_t1) begin
        case (ar)
            8'h82: hsr <= din;
            8'h84: hdr <= din;
            8'h86: vsr <= din;
            8'h88: vdr <= din;
            8'h8A: sp1 <= din;
            8'h8C: sp0 <= din;
            8'h8E: sp2 <= din;
            8'h90: bcr <= din;
            8'h92: hwr <= din;
            8'h94: vws <= din;
            8'h96: vww <= din;
            8'h98: gcrx <= din;
            8'h9A: gcrys <= din;
            8'h9C: gcrye <= din;
            8'hC2: mw0 <= din[11:0];
            8'hC4: sd0 <= din[9:8];
            8'hC6: sl0 <= din;
            8'hCA: mw1 <= din[11:0];
            8'hCC: sd1 <= din[9:8];
            8'hCE: sl1 <= din;
            8'hD2: mw2 <= din[11:0];
            8'hD4: sd2 <= din[9:8];
            8'hD6: sl2 <= din;
            8'hDA: mw3 <= din[11:0];
            8'hDE: sl3 <= din;
            8'hE8: cdr <= din;
            8'hEA: zfr <= din;
            default: ;
        endcase
    end

    wire [8:0]  hc = {1'b0, hsr[15:8]} + 9'd1;
    wire [4:0]  hsw = hsr[4:0];
    wire [8:0]  hds = {1'b0, hdr[15:8]} + 9'd1;
    wire [8:0]  hdw = {1'b0, hdr[7:0]} + 9'd1;
    wire [11:0] vc = (vsr[11:0] == 0) ? 12'd1 : vsr[11:0];
    wire [8:0]  vds = {1'b0, vdr[15:8]} + 9'd1;
    wire [4:0]  vsw = vdr[4:0];
    wire interleave = omr[3];

    // ---------------------------------------------------------------- 次の dot とラスタ
    // ラインの長さとラスタの数は、今のラスタの計画の値（エミュレータの plan.line・plan.rasters）
    reg started = 1'b0;
    reg [10:0] p_line = 0;
    reg [11:0] p_vc = 12'd1;
    wire [9:0] nd_full = {1'b0, dot} + 10'd1;
    wire wrap = !started || {1'b0, nd_full} >= p_line;
    wire last_raster = {3'd0, raster} + 12'd1 >= p_vc;
    wire [8:0] nr = !started ? 9'd0 : (last_raster ? 9'd0 : raster + 9'd1);
    wire plan = tick && str && wrap;            // この周期に nr のラスタの計画を立てる
    wire field_inc = plan && started && last_raster;

    // ---------------------------------------------------------------- 点滅の数え（エミュレータの next_field・blink）
    // 4 フィールドごとに、今のレジスタの長さ m＝on＋off＋2 で数えを進めて m で 0 に戻し、数え≦on の間を ON とする。
    // 計画はこの周期に進めた後の値を使う
    reg [1:0] fs = 0;                           // フィールドの数の下位 2 bit
    reg [4:0] bk_c = 0, bk_b = 0;               // カーソル、BLINK1
    wire q_inc = field_inc && fs == 2'd3;
    wire [2:0] con = cdr[13:11], coff = cdr[10:8];
    wire [5:0] m_c = {3'd0, con} + {3'd0, coff} + 6'd2;
    wire [4:0] nk_c = !q_inc ? bk_c : ({1'b0, bk_c} + 6'd1 >= m_c) ? 5'd0 : bk_c + 5'd1;
    wire on_c = con != 0 && (coff == 0 || nk_c <= {2'd0, con});
    wire [3:0] bon = bcr[15:12], boff = bcr[11:8];
    wire [5:0] m_b = {2'd0, bon} + {2'd0, boff} + 6'd2;
    wire [4:0] nk_b = !q_inc ? bk_b : ({1'b0, bk_b} + 6'd1 >= m_b) ? 5'd0 : bk_b + 5'd1;
    wire on_b1 = bon != 0 && (boff == 0 || nk_b <= {1'b0, bon});
    always @(posedge clk) begin
        if (field_inc) fs <= fs + 2'd1;
        bk_c <= nk_c;
        bk_b <= nk_b;
    end

    // ---------------------------------------------------------------- nr のラスタの計画
    wire [13:0] r14 = {5'd0, nr};
    // 縦の分割
    wire [1:0] se0 = dcr[13:12], se2 = dcr[11:10], se3 = dcr[9:8];
    wire se1 = dcr[14];
    wire [13:0] y0 = {9'd0, vsw} + {5'd0, vds};
    wire [13:0] y1 = y0 + (se0[1] ? {2'd0, sp0[11:0]} : 14'd0);
    wire [13:0] y2 = y1 + {2'd0, sp1[11:0]};
    wire [13:0] y3 = y2 + (se2[1] ? {2'd0, sp2[11:0]} : 14'd0);
    wire in0 = se0[1] && r14 >= y0 && r14 < y1;
    wire in1 = !in0 && r14 >= y1 && r14 < y2;
    wire in2 = !in0 && !in1 && se2[1] && r14 >= y2 && r14 < y3;
    wire any = in0 | in1 | in2;
    wire shown = in0 ? (se0 == 2'd3) : in1 ? se1 : (se2 == 2'd3);
    wire [13:0] ys = in0 ? y0 : in1 ? y1 : y2;
    wire [13:0] rel14 = r14 - ys;
    wire [11:0] mw_s = in0 ? mw0 : in1 ? mw1 : mw2;
    wire [15:0] sl_s = in0 ? sl0 : in1 ? sl1 : sl2;
    wire [1:0]  sd_s = !any ? 2'd0 : in0 ? sd0 : in1 ? sd1 : sd2;
    wire [3:0]  hzf = in1 ? zfr[15:12] : 4'd0;
    wire [3:0]  vzf = in1 ? zfr[11:8] : 4'd0;
    // 横
    wire [10:0] c_line = {1'b0, hc, 1'b0};
    wire [10:0] c_hs = {5'd0, hsw, 1'b0};
    wire [10:0] c_hstart = {1'b0, ({4'd0, hsw} + hds), 1'b0};
    wire [10:0] c_hend = c_hstart + {1'b0, hdw, 1'b0};
    wire [10:0] c_slot0 = c_hstart - (interleave ? 11'd4 : 11'd2);
    wire [10:0] c_span = c_hend - c_slot0;
    wire [10:0] c_nb = interleave ? ({2'd0, c_span[10:2]} + {10'd0, |c_span[1:0]}) :
                                    ({1'b0, c_span[10:1]} + {10'd0, c_span[0]});
    // ウィンドウ
    wire [8:0]  hws = {1'b0, hwr[15:8]} + 9'd1;
    wire [8:0]  hww = {1'b0, hwr[7:0]} + 9'd1;
    wire [10:0] c_wstart = se3[1] ? {1'b0, ({4'd0, hsw} + hws), 1'b0} : 11'd0;
    wire [10:0] c_wend = se3[1] ? c_wstart + {1'b0, hww, 1'b0} : 11'd0;
    wire [10:0] c_wspan = c_wend - c_wstart;
    wire [10:0] c_nw = interleave ? ({2'd0, c_wspan[10:2]} + {10'd0, |c_wspan[1:0]}) :
                                    ({1'b0, c_wspan[10:1]} + {10'd0, c_wspan[0]});
    wire [13:0] wv = {9'd0, vsw} + {2'd0, vws[11:0]} + 14'd1;
    wire in_w = se3[1] && r14 >= wv && r14 < wv + {2'd0, vww[11:0]};
    wire [1:0]  c_win = !in_w ? 2'd0 : (se3 == 2'd3) ? 2'd2 : 2'd1;
    wire [13:0] wrel14 = r14 - wv;
    // カーソル
    wire [1:0]  csk = omr[11:10];
    wire [10:0] cx0 = {2'd0, gcrx[7:0], 1'b0} + {8'd0, csk, 1'b0};
    wire [10:0] cx1 = {2'd0, gcrx[15:8], 1'b0} + 11'd2 + {8'd0, csk, 1'b0};
    wire [13:0] cyr = r14 - {9'd0, vsw};
    wire in_cy = r14 >= {9'd0, vsw} && cyr >= {2'd0, gcrys[11:0]} && cyr <= {2'd0, gcrye[11:0]};
    wire [1:0]  cmode = cdr[15:14];
    wire c1_on = on_c && in_cy && cmode[1];
    wire [10:0] c_c1s = (c1_on && cmode == 2'd2) ? cx0 : 11'd0;
    wire [10:0] c_c1e = !c1_on ? 11'd0 : (cmode == 2'd2) ? cx1 : c_line;
    wire c2_on = on_c && cmode == 2'd3 && csk != 0;
    wire [10:0] c_c2s = c2_on ? cx0 : 11'd0;
    wire [10:0] c_c2e = c2_on ? cx1 : 11'd0;

    // 計画（plan の周期に取る）
    reg [10:0] p_hs = 0, p_hstart = 0, p_hend = 0, p_slot0 = 0, p_refresh = 0, p_wstart = 0, p_wend = 0;
    reg [10:0] p_c1s = 0, p_c1e = 0, p_c2s = 0, p_c2e = 0;
    reg [2:0]  p_dsk = 0;
    reg [4:0]  p_zoom = 5'd1;
    reg [1:0]  p_bg = 0, p_win = 0;
    reg p_period4 = 1'b1, p_dsp = 1'b0, p_steal = 1'b0, p_attr_en = 1'b0;
    reg p_blink1 = 1'b0;
    reg [3:0] p_hz = 0;
    reg [1:0] p_sda = 0;

    // ---------------------------------------------------------------- 番地の計算（plan の後）
    // 行＝rel÷(VZF＋1)（VZF≠0 なら引き戻しの割り算を 1 周期に 1 bit）、背景の頭＝SAR＋行×MW、ウィンドウの頭＝
    // SAR3＋相対×MW3（掛け算は 1 周期に 1 bit、下の bit から。頭の番地の reg に足していく）
    reg [11:0] q_quo = 0, q_wq = 0;
    reg [15:0] q_mb = 0, q_mw = 0;   // 掛ける数（1 周期ごとに左へ）
    reg [4:0]  q_div = 0, q_rem = 0;
    reg [7:0]  q_nb = 0, q_nw = 0;
    reg [3:0]  q_n = 0;              // 割り算の残りの bit
    reg [1:0]  q_st = 0;             // 背景：0 なし、1 割り算、2 掛け算
    reg        q_ws = 1'b0;          // ウィンドウの掛け算の途中
    wire [5:0] q_rem2 = {q_rem, q_quo[11]};
    wire q_ge = q_rem2 >= {1'b0, q_div};

    // ---------------------------------------------------------------- 先読みの写し
    // ブロック RAM が足りない板があるので、分散 RAM に置く（Gowin の Standard 版は指定しないとブロック RAM にする）
    reg [15:0] lbb [0:127] /* synthesis syn_ramstyle = "distributed_ram" */;          // 背景
    reg [15:0] lbw [0:127] /* synthesis syn_ramstyle = "distributed_ram" */;          // ウィンドウ
    reg [15:0] base_b = 0, base_w = 0;
    reg [7:0] nb = 0, nw = 0;        // このラスタで読みうる語の数（番地の計算が済むまで 0）
    reg [7:0] pkb = 0, rkb = 0, pkw = 0, rkw = 0;   // 次に頼む語、次に来る語の番号
    reg [7:0] rdb = 0, rdw = 0;      // まだ読出しの点の来ていない最初の語の番号
    reg [7:0] offb = 0, offw = 0;    // 次に出す語の番号（背景はズームの間も同じ）
    reg [3:0] zc = 0;                // ズームの何回目か
    reg drop = 1'b0;                 // 前のラスタの頼みの答えを捨てる
    reg dirty = 1'b0;                // 今の頼みの語に、頼んだ後で描画が書いた（答えは古いかもしれないので捨てる）
    reg pf_seg = 1'b0;               // 今の頼みはウィンドウのもの
    reg turn = 1'b0;                 // 両方に残りがあれば、次はウィンドウ
    reg stb_v = 1'b0, stw_v = 1'b0;  // 先読みの値を 1 つ持っている（描画の写しと同じ周期に来たとき）
    reg [6:0] stb_k = 0, stw_k = 0;
    reg [15:0] stb_d = 0, stw_d = 0;

    wire [15:0] mob = mirror_addr - base_b;
    wire [15:0] mow = mirror_addr - base_w;
    wire hit_b = mirror_we && mob < {8'd0, nb} && mob >= {8'd0, rdb};
    wire hit_w = mirror_we && mow < {8'd0, nw} && mow >= {8'd0, rdw};
    // 先読みの答えを写しに入れるか：頼んでから答えまでに同じ語への描画の書込みがあれば、その値が写しにあるので捨てる
    wire pf_ok = !drop && !dirty && !(mirror_we && mirror_addr == pf_addr);
    wire ack_b = pf_ack && pf_ok && !pf_seg;
    wire ack_w = pf_ack && pf_ok && pf_seg;
    wire want_b = pkb < nb, want_w = pkw < nw;
    // 次に頼む語。その語への書込みが SDRAM の前の列に残っている間（この周期に書く語も）は頼まない。頼んだ語より
    // 前の列の書込みは SDRAM に先に入るので、答えは頼んだ時点までの書込みを含む
    wire take_w = want_w && (!want_b || turn);
    // 語は 1 周期前に決めておく（番地の足し算と acrtc_draw.v の比べを続けると 48 MHz に届きにくい）。頼んだ後の値は、
    // 次に頼めるようになる（答えが来る）までに新しくなる
    reg pq_v = 1'b0, pq_w = 1'b0;
    reg [15:0] pq_a = 0;
    assign pq_addr = pq_a;
    wire pq_busy = pq_hit || (mirror_we && mirror_addr == pq_addr);

    // この tick の点
    wire [10:0] d11 = {2'd0, dot};
    wire [10:0] rs = d11 - p_slot0;
    wire slot = (p_bg != 0 || p_win != 0) && (p_period4 ? rs[1:0] == 2'd0 : !rs[0]);
    wire in_bg = p_bg != 0 && rs < p_hend - p_slot0;
    wire in_win = p_win != 0 && d11 >= p_wstart && d11 < p_wend;
    wire bg_on = slot && !in_win && in_bg && p_bg == 2'd2;
    wire f_w = slot && in_win && p_win == 2'd2;
    wire f_b = bg_on && zc == 0;
    wire blocked = (f_w || (slot && in_bg && p_bg == 2'd2 && !in_win)) && !p_steal;
    wire [10:0] x = d11 - {8'd0, p_dsk};

    // 写しの読出し（ブロック RAM に入るよう、読んだ値をそのまま reg に取る）。fword は ov の周期から
    reg [15:0] rq_b = 0, rq_w = 0;
    reg fsel = 1'b0;
    always @(posedge clk) begin
        if (ev && f_b) rq_b <= lbb[offb[6:0]];
        if (ev && f_w) rq_w <= lbw[offw[6:0]];
    end
    assign fword = fsel ? rq_w : rq_b;

    reg hold = 1'b0;
    always @(posedge clk) begin
        // ---- 番地の計算
        if (q_st == 2'd1) begin
            q_rem <= q_ge ? q_rem2[4:0] - q_div : q_rem2[4:0];
            q_quo <= {q_quo[10:0], q_ge};
            q_n <= q_n - 4'd1;
            if (q_n == 4'd1) q_st <= 2'd2;
        end else if (q_st == 2'd2) begin
            if (q_quo[0]) base_b <= base_b + q_mb;
            q_mb <= {q_mb[14:0], 1'b0};
            q_quo <= {1'b0, q_quo[11:1]};
            if (q_quo[11:1] == 0) begin
                nb <= q_nb;
                q_st <= 2'd0;
            end
        end
        if (q_ws) begin
            if (q_wq[0]) base_w <= base_w + q_mw;
            q_mw <= {q_mw[14:0], 1'b0};
            q_wq <= {1'b0, q_wq[11:1]};
            if (q_wq[11:1] == 0) begin
                nw <= q_nw;
                q_ws <= 1'b0;
            end
        end

        // ---- 写しへの書込み（口は 1 つずつ：描画、先読みの値、持っていた値の順）
        // 同じ周期の描画の書込みと先読みの答えは別の語（同じ語なら答えを捨てる）。持っていた値の語に描画が書いたら、
        // 持っていた値を捨てる
        if (hit_b) begin
            lbb[mob[6:0]] <= mirror_data;
            if (stb_v && stb_k == mob[6:0]) stb_v <= 1'b0;
            if (ack_b) begin stb_v <= 1'b1; stb_k <= rkb[6:0]; stb_d <= pf_data; end
        end else if (ack_b) begin
            lbb[rkb[6:0]] <= pf_data;
        end else if (stb_v) begin
            lbb[stb_k] <= stb_d;
            stb_v <= 1'b0;
        end
        if (hit_w) begin
            lbw[mow[6:0]] <= mirror_data;
            if (stw_v && stw_k == mow[6:0]) stw_v <= 1'b0;
            if (ack_w) begin stw_v <= 1'b1; stw_k <= rkw[6:0]; stw_d <= pf_data; end
        end else if (ack_w) begin
            lbw[rkw[6:0]] <= pf_data;
        end else if (stw_v) begin
            lbw[stw_k] <= stw_d;
            stw_v <= 1'b0;
        end
        // ---- 先読みの頼み（1 つずつ）
        if (pf_req && !pf_ack && mirror_we && mirror_addr == pf_addr) dirty <= 1'b1;
        if (pf_ack) begin
            pf_req <= 1'b0;
            if (drop) drop <= 1'b0;
            else if (pf_seg) rkw <= rkw + 8'd1;
            else rkb <= rkb + 8'd1;
        end
        pq_v <= want_b || want_w;
        pq_w <= take_w;
        pq_a <= (take_w ? base_w : base_b) + {8'd0, take_w ? pkw : pkb};
        if (!pf_req && !pf_ack && pkb == rkb && pkw == rkw && pq_v && !pq_busy) begin
            pf_req <= 1'b1;
            pf_addr <= pq_a;
            pf_seg <= pq_w;
            dirty <= 1'b0;
            if (pq_w) begin
                pkw <= pkw + 8'd1;
                turn <= 1'b0;
            end else begin
                pkb <= pkb + 8'd1;
                turn <= 1'b1;
            end
        end

        // ---- tick：dot とラスタ、計画
        ev <= tick & str;
        ov <= ev;
        fetch <= 1'b0;
        attr_we <= 1'b0;
        if (tick) begin
            if (!str) begin
                started <= 1'b0; dot <= 0; raster <= 0; nb <= 0; nw <= 0; pq_v <= 1'b0; q_st <= 2'd0; q_ws <= 1'b0;
            end else if (wrap) begin
                started <= 1'b1;
                dot <= started ? 9'd0 : 9'd1;
                raster <= nr;
                p_line <= c_line;
                p_vc <= vc;
                p_hs <= c_hs;
                p_hstart <= c_hstart;
                p_hend <= c_hend;
                p_slot0 <= c_slot0;
                p_period4 <= interleave;
                p_refresh <= omr[7] ? 11'd0 : c_hs;
                p_attr_en <= hsw != 0;
                p_bg <= !any ? 2'd0 : shown ? 2'd2 : 2'd1;
                p_zoom <= (any && shown) ? {1'b0, hzf} + 5'd1 : 5'd1;
                p_win <= c_win;
                p_wstart <= c_wstart;
                p_wend <= c_wend;
                p_dsk <= {omr[9:8], 1'b0};
                p_dsp <= dcr[15];
                p_steal <= !interleave && omr[13];
                p_c1s <= c_c1s; p_c1e <= c_c1e; p_c2s <= c_c2s; p_c2e <= c_c2e;
                p_blink1 <= on_b1;
                p_hz <= hzf;
                p_sda <= sd_s;
                // 番地の計算を始める
                q_quo <= rel14[11:0];
                q_div <= {1'b0, vzf} + 5'd1;
                q_rem <= 5'd0;
                q_n <= 4'd12;
                q_st <= !(any && shown) ? 2'd0 : (vzf != 0) ? 2'd1 : 2'd2;
                q_mb <= {4'd0, mw_s};
                base_b <= sl_s;
                q_wq <= wrel14[11:0];
                q_mw <= {4'd0, mw3};
                base_w <= sl3;
                q_ws <= c_win == 2'd2;
                q_nb <= (any && shown) ? ((c_nb > 11'd128) ? 8'd128 : c_nb[7:0]) : 8'd0;
                q_nw <= (c_win == 2'd2) ? ((c_nw > 11'd128) ? 8'd128 : c_nw[7:0]) : 8'd0;
                // 先読みを始め直す（まだ答えの来ない頼みが残っていれば、その答えは捨てる）
                if (pf_req && !pf_ack) drop <= 1'b1;
                nb <= 0; nw <= 0; pq_v <= 1'b0;
                pkb <= 0; rkb <= 0; pkw <= 0; rkw <= 0;
                rdb <= 0; rdw <= 0; offb <= 0; offw <= 0; zc <= 0;
                stb_v <= 1'b0; stw_v <= 1'b0;
                turn <= 1'b0;
            end else begin
                dot <= nd_full[8:0];
            end
        end
        // ---- この tick の印
        if (ev) begin
            fsel <= f_w;
            if (f_w) begin
                fetch <= 1'b1;
                if (!(rkw > offw)) late <= late + 16'd1;
                offw <= offw + 8'd1;
                rdw <= offw + 8'd1;
            end else if (f_b) begin
                fetch <= 1'b1;
                if (!(rkb > offb)) late <= late + 16'd1;
                rdb <= offb + 8'd1;
            end
            // 背景の番地とズームは、ウィンドウの中でも進める
            if (slot && in_bg && p_bg == 2'd2) begin
                if ({1'b0, zc} + 5'd1 >= p_zoom) begin
                    zc <= 0;
                    offb <= offb + 8'd1;
                end else begin
                    zc <= zc + 4'd1;
                end
            end
            free <= !blocked && !hold && d11 >= p_refresh &&
                    !(p_attr_en && d11 >= p_hs - 11'd2 && d11 < p_hs);
            hold <= blocked;
            if (p_dsp) begin
                disp1 <= (x >= p_hstart && x < p_hend) || (x >= p_wstart && x < p_wend);
                disp2 <= p_bg == 2'd2 || p_win == 2'd2;
            end else begin
                disp1 <= p_bg == 2'd2 && x >= p_hstart && x < p_hend;
                disp2 <= p_win == 2'd2 && x >= p_wstart && x < p_wend;
            end
            cud <= (d11 >= p_c1s && d11 < p_c1e) || (d11 >= p_c2s && d11 < p_c2e);
            attr_we <= p_attr_en && d11 == p_hs - 11'd1;
            attr_blink1 <= p_blink1;
            attr_hz <= p_hz;
            attr_sda <= p_sda;
        end else if (!str) begin
            disp1 <= 1'b0; disp2 <= 1'b0; cud <= 1'b0; free <= 1'b0; hold <= 1'b0;
        end
    end

    // HSYNC は、表示を始めてから最初のラインの頭（dot が 0 になる縁）より後だけ出す。止まっている間と、表示を始めた
    // 縁（dot 1 から数える）から最初のラインの頭までは出さない（エミュレータの HSYNC の始まりはラインの頭だけ
    // [P]。止まっている間に HSR を書いても、リフレッシュの要求やパレットの写しの印は立たない）
    reg lined = 1'b0;
    wire lined_next = str && (lined || (wrap && started));
    always @(posedge clk) if (tick) lined <= lined_next;
    assign hsync_n = !(lined && {1'b0, dot} < {4'd0, hsw, 1'b0});
    // dot はこの周期の tick の縁の後の周期から出るので、この周期の終わりに 16 MHz の縁があって、2CLK の縁がそれより
    // 前なら、縁の後の値を渡す（エミュレータの hsync_request：HSYNC の始まりの後の最初の 16 MHz の縁で取る。同じ
    // 時刻の縁では取らない）
    wire [8:0] dot_next = !str ? 9'd0 : wrap ? (started ? 9'd0 : 9'd1) : nd_full[8:0];
    assign hsync_la = (tick && la) ? (lined_next && {1'b0, dot_next} < {4'd0, hsw, 1'b0}) : !hsync_n;
    assign vsync_n = !(raster < {4'd0, vsw});
endmodule

`default_nettype wire
