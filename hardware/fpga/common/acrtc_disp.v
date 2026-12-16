// SPDX-License-Identifier: CERN-OHL-P-2.0
// HD63484 の表示の時刻と VRAM の表示の読出し（エミュレータ hd63484.rs の plan_raster・display_tick に合わせる）。
// 1 tick は 2CLK の 1 周期（1 点）。tick ごとに dot を 1 進め、ラインの終わりで dot 0 に戻ってラスタを進め、
// そのときのレジスタからラスタの計画を立てる（途中で書いたレジスタは次のラスタから効く）：
//   1 ライン 2·HC 点（HC＝HSR[15:8]＋1）、表示は h_start＝2·(HSW＋HDS) から 2·HDW 点（HSW＝HSR[4:0]、
//   HDS＝HDR[15:8]＋1、HDW＝HDR[7:0]＋1）、ラスタは VC＝VSR[11:0]、画面は VSW＋VDS（VSW＝VDR[4:0]、
//   VDS＝VDR[15:8]＋1）から上画面（DCR[13:12]≥2 なら r8C）、基本画面（r8A）の順に積む。
//   表示の読出しは h_start−周期 から h_end の手前まで周期ごと（インタリーブなら 4 点、単一なら 2 点）。
//   番地はラスタごとに SAR1＋行×MW1（行は VZF＋1 ラスタごと）から始め、読むたびに 1 進む（GAI＝0）。
//   描画に使える点：dot＜2·HSW（OMR の RAM＝0 のリフレッシュ）、属性のサイクル（2·HSW−2 から 2 点）、
//   表示の読出しの点とその次の点、のどれでもない点。
//   HSYNC・VSYNC の端子は今のレジスタから（dot＜2·HSW、ラスタ＜VSW で Low）。STR＝0 の間は dot・ラスタが 0。
//   STR が立った最初の tick は、ラスタ 0 の計画を立てて dot 1 になる。
// 未実装（BIOS は使わない）：下画面とウィンドウ、HZF（横のズーム）、GAI≠0、DSK・CSK の遅れ、カーソル、点滅。
//
// FPGA の工夫：VRAM は SDRAM にあり、読出しの点ちょうどには読めない。ラスタの頭で、そのラスタで読む語を全部
// 先に読み（pf_*。1 語 10 周期ほどで、最初の読出しの点まで 60 点≈536 周期ある）、読出しの点ではその写しを
// 出す。描画が、まだ読出しの点の来ていない語に書いたら（mirror_*）、写しも書き替え、あとから来た先読みの値で
// 上書きしない。これで「読出しの点の時の VRAM」を出す（エミュレータも読出しの点で VRAM を読む）。
`default_nettype none

module acrtc_disp (
    input  wire        clk,
    input  wire        tick,         // この周期が 2CLK の 1 周期
    input  wire        la,           // この周期の 2CLK の縁は、周期の終わりより前（同じ時刻の 16 MHz の縁より前）
    input  wire        str,          // OMR の STR
    input  wire        interleave,   // OMR の ACM の上の bit（1：インタリーブ）
    input  wire        omr_ram,      // OMR の RAM（1：リフレッシュしない）
    input  wire [15:0] hsr,
    input  wire [15:0] hdr,
    input  wire [15:0] vsr,
    input  wire [15:0] vdr,
    input  wire [15:0] sp0,          // r8C
    input  wire [15:0] sp1,          // r8A
    input  wire [15:0] dcr,
    input  wire [15:0] mwr1,
    input  wire [15:0] sar1h,
    input  wire [15:0] sar1l,
    input  wire [15:0] zfr,
    // この tick の値：dot・raster は ev（tick の次の周期）から、ほかは ov（ev の次の周期）から、次の tick まで
    // 有効。fetch は ov の周期だけ
    output reg         ev = 1'b0,
    output reg         ov = 1'b0,
    output reg  [8:0]  dot = 0,
    output reg  [8:0]  raster = 0,
    output reg         disp1 = 1'b0,
    output reg         free = 1'b0,      // 描画がバスを使える
    output reg         fetch = 1'b0,     // 表示の読出しの点
    output reg  [15:0] fword = 0,        // その語
    output reg  [1:0]  hsd = 0,          // 属性の HSD（SAR1H[9:8]）
    output wire        hsync_n,
    output wire        hsync_la,         // 16 MHz の縁で取る HSYNC（High）：この周期の縁の後の値
    output wire        vsync_n,
    output reg  [15:0] late = 0,         // 読出しの点に先読みが間に合わなかった数
    // 先読みの口（VRAM の語の番地。ack まで保つ）
    output reg         pf_req = 1'b0,
    output reg  [15:0] pf_addr = 0,
    input  wire        pf_ack,
    input  wire [15:0] pf_data,
    // 描画の書込み（この周期に VRAM に書いたとみなす語）
    input  wire        mirror_we,
    input  wire [15:0] mirror_addr,
    input  wire [15:0] mirror_data
);
    wire [8:0] hc = {1'b0, hsr[15:8]} + 9'd1;
    wire [4:0] hsw = hsr[4:0];
    wire [8:0] hds = {1'b0, hdr[15:8]} + 9'd1;
    wire [8:0] hdw = {1'b0, hdr[7:0]} + 9'd1;
    wire [11:0] vc = (vsr[11:0] == 0) ? 12'd1 : vsr[11:0];
    wire [8:0] vds = {1'b0, vdr[15:8]} + 9'd1;
    wire [4:0] vsw = vdr[4:0];

    // ---------------------------------------------------------------- 計画
    reg [9:0] p_line = 0, p_hs = 0, p_hstart = 0, p_hend = 0, p_slot0 = 0, p_refresh = 0;
    reg p_period4 = 1'b1, p_shown = 1'b0, started = 1'b0;
    reg [8:0] row_n = 0;
    reg [3:0] vz = 0;

    // 次の dot とラスタ
    wire [9:0] nd_full = {1'b0, dot} + 10'd1;
    wire wrap = !started || nd_full >= p_line;
    wire [8:0] nr = !started ? 9'd0 : (({3'd0, raster} + 12'd1 >= vc) ? 9'd0 : raster + 9'd1);

    // nr のラスタの計画
    wire [8:0] v_start = {4'd0, vsw} + vds;
    wire [8:0] up_rows = (dcr[13:12] >= 2'd2) ? sp0[8:0] : 9'd0;
    wire [8:0] b_start = v_start + up_rows;
    wire [8:0] b_end = b_start + sp1[8:0];
    wire [9:0] c_line = {hc, 1'b0};
    wire [9:0] c_hs = {4'd0, hsw, 1'b0};
    wire [9:0] c_hstart = {({4'd0, hsw} + hds), 1'b0};
    wire [9:0] c_hend = c_hstart + {hdw, 1'b0};
    wire [9:0] c_slot0 = c_hstart - (interleave ? 10'd4 : 10'd2);
    wire c_shown = dcr[14] && nr >= b_start && nr < b_end;
    wire c_rowstart = nr == b_start;
    wire [8:0] c_row = c_rowstart ? 9'd0 : ((vz == zfr[11:8]) ? row_n + 9'd1 : row_n);
    wire [19:0] c_addr = {sar1h[3:0], sar1l} + c_row * mwr1[11:0];
    wire [9:0] c_span = c_hend - c_slot0;
    wire [7:0] c_n = interleave ? (c_span[9:2] + {7'd0, |c_span[1:0]}) : (c_span[8:1] + {7'd0, c_span[0]});

    // ---------------------------------------------------------------- 先読みの写し
    reg [15:0] lb [0:127];
    reg [127:0] own = 0;             // 描画が写しに書いた語
    reg [15:0] base = 0;             // このラスタの最初の語の番地
    reg [7:0] nfetch = 0;            // このラスタで読む語の数
    reg [7:0] fk = 0;                // 次の読出しの点の語の番号
    reg [7:0] pk = 0;                // 次に頼む語の番号
    reg [7:0] rk = 0;                // 次に来る語の番号
    reg drop = 1'b0;                 // 前のラスタの頼みの答えを捨てる
    reg st_v = 1'b0;                 // 先読みの値を 1 つ持っている（描画の写しと同じ周期に来たとき）
    reg [6:0] st_k = 0;
    reg [15:0] st_d = 0;

    wire [15:0] m_off = mirror_addr - base;
    wire m_hit = mirror_we && m_off < {8'd0, nfetch} && m_off >= {8'd0, fk};

    reg hold = 1'b0;
    always @(posedge clk) begin
        // 写しへの書込み（口は 1 つ：描画、先読みの値、持っていた値の順）
        if (m_hit) begin
            lb[m_off[6:0]] <= mirror_data;
            own[m_off[6:0]] <= 1'b1;
            if (pf_ack && !drop) begin
                st_v <= 1'b1; st_k <= rk[6:0]; st_d <= pf_data;
            end
        end else if (pf_ack && !drop) begin
            if (!own[rk[6:0]]) lb[rk[6:0]] <= pf_data;
        end else if (st_v) begin
            if (!own[st_k]) lb[st_k] <= st_d;
            st_v <= 1'b0;
        end
        if (pf_ack) begin
            pf_req <= 1'b0;
            if (drop) drop <= 1'b0;
            else rk <= rk + 8'd1;
        end
        if (!pf_req && !pf_ack && pk == rk && pk < nfetch) begin
            pf_req <= 1'b1;
            pf_addr <= base + {8'd0, pk};
            pk <= pk + 8'd1;
        end

        ev <= tick & str;
        ov <= ev;
        fetch <= 1'b0;
        if (tick) begin
            if (!str) begin
                started <= 1'b0; dot <= 0; raster <= 0; nfetch <= 0;
            end else if (wrap) begin
                started <= 1'b1;
                dot <= started ? 9'd0 : 9'd1;
                raster <= nr;
                p_line <= c_line;
                p_hs <= c_hs;
                p_hstart <= c_hstart;
                p_hend <= c_hend;
                p_slot0 <= c_slot0;
                p_period4 <= interleave;
                p_refresh <= omr_ram ? 10'd0 : c_hs;
                p_shown <= c_shown;
                hsd <= sar1h[9:8];
                if (c_rowstart) begin
                    row_n <= 0; vz <= 0;
                end else if (vz == zfr[11:8]) begin
                    row_n <= row_n + 9'd1; vz <= 0;
                end else begin
                    vz <= vz + 4'd1;
                end
                // 先読みを始める（前のラスタの読出しは h_end で終わっている。まだ答えの来ない頼みが
                // 残っていれば、その答えは捨てる）
                if (pf_req && !pf_ack) drop <= 1'b1;
                own <= 0;
                base <= c_addr[15:0];
                nfetch <= c_shown ? c_n : 8'd0;
                fk <= 0; pk <= 0; rk <= 0;
                st_v <= 1'b0;
            end else begin
                dot <= nd_full[8:0];
            end
        end
        // この tick の印
        if (ev) begin
            disp1 <= p_shown && {1'b0, dot} >= p_hstart && {1'b0, dot} < p_hend;
            if (p_shown && {1'b0, dot} >= p_slot0 && {1'b0, dot} < p_hend &&
                (p_period4 ? (dot[1:0] == p_slot0[1:0]) : (dot[0] == p_slot0[0]))) begin
                fetch <= 1'b1;
                if (!(rk > fk || own[fk[6:0]])) late <= late + 16'd1;
                fword <= lb[fk[6:0]];
                fk <= fk + 8'd1;
                free <= 1'b0;
                hold <= 1'b1;
            end else begin
                free <= !hold && {1'b0, dot} >= p_refresh &&
                        !(p_hs != 0 && {1'b0, dot} >= p_hs - 10'd2 && {1'b0, dot} < p_hs);
                hold <= 1'b0;
            end
        end else if (!str) begin
            disp1 <= 1'b0; free <= 1'b0; hold <= 1'b0;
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
