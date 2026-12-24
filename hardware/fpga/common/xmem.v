// SPDX-License-Identifier: CERN-OHL-P-2.0
// 1 台の Main RAM と Staging RAM を外の記憶（138K の DDR3）に置く（DR-253、DR-254）。記憶ごとのキャッシュ
// （xcache.v。Main RAM は 16 KiB、Staging RAM は 8 KiB）、記憶ごとの書込みの列、外れた行を外から読んで入れる
// 手順を持ち、1 台の時計を進めてよいか（go。fc85_core.v の DCE の CE）を出す。CART が 1 なら、カートリッジの ROM
// （読むだけ。1 MB まで）も外の記憶に置き、8 KiB のキャッシュを足す（DR-263）。DOC が 1 なら、DOC 子基板の波形 RAM も
// 外の記憶に置く（xwave.v。DR-264）。
// - go が 0 になるのは：読む値を使う縁で行がない（外れ）、書込みの列が満ちているのに書く、行を入れている間。
//   止めている間、1 台の側の入力は変わらない。機械の中から見た時刻と順序は、ブロック RAM のときと同じ。
// - 書込みは列に入れて外に流す（1 台は止めない）。外れた行を読むのは列を流し終えてから（外の記憶は頼みを
//   順に行うので、読んだ行は前の書込みを含む）。
// - 外れた行を読んだら、次の行もなければ読む（先読み）。2 つとも入れ終えてから、1 台の時計を進める。
// 外の記憶の口（xm_*。止めない 48 MHz の側）：
//   頼み：xm_cv が 1 で xm_cr が 1 の縁で 1 つ渡る。xm_cw が 1 なら書込み（語の番地 xm_ca、値 xm_cd、byte の
//   許可 xm_cm＝{上位, 下位}）、0 なら行の読出し（xm_ca の下位 4 bit は 0）。xm_ca は 20 bit の語の番地で、
//   Main RAM は 00000 から（16 bit）、Staging RAM は 10000 から（15 bit）、DOC の波形 RAM は 20000 から（15 bit）、
//   カートリッジは 80000 から（19 bit）。口は Main RAM・Staging RAM・カートリッジの手順が先で、波形 RAM は空いた周期に使う。
//   読んだ行：xm_rv が 1 で xm_rr が 1 の縁で 1 つ受ける。語 k は xm_rd[16k+15:16k]。頼みの順に返す。
// PACE が 1 なら clk は 50 MHz で、25 周期に 1 回だけ 1 台を止めて、平均を 48 MHz にする。外の記憶を待って止めた周期は
// 数えておき、その分は間引く番に止めずに返す（待っても、1 台は実時間から遅れたままにならない。DR-283）。
`default_nettype none

module xmem #(
    parameter integer PF = 1,           // 先読み
    parameter integer CART = 0,         // カートリッジも外の記憶に置く
    parameter integer DOC = 0,          // DOC の波形 RAM も外の記憶に置く
    parameter integer PACE = 0          // clk は 50 MHz で、1 台を平均 48 MHz に間引く
) (
    input  wire         clk,            // 止めない 48 MHz
    input  wire         uclk,           // 1 台の時計（clk を go で止めたもの）
    output wire         go,
    input  wire         inv,            // キャッシュの行を全部ない事にする（1 台をリセットで止めている間だけ使う）
    // Main RAM（fc85_host.v の mem_* の口。mainram_bram.v と同じ答え方：req の次の周期に ack、その周期に rdata）
    input  wire         m_req,
    input  wire         m_we,
    input  wire [15:0]  m_addr,
    input  wire [15:0]  m_wdata,
    input  wire [1:0]   m_wmask,
    output reg          m_ack = 1'b0,
    output wire [15:0]  m_rdata,
    // Staging RAM（staging_fpga.v の XT の口）
    input  wire [14:0]  s_adr,
    input  wire         s_need,
    input  wire         s_weu,
    input  wire         s_wel,
    input  wire [15:0]  s_wd,
    output wire [15:0]  s_q,
    // カートリッジ（CART）。c_need が 1 の縁で語 c_adr を読み、次の周期に c_q
    input  wire [18:0]  c_adr,
    input  wire         c_need,
    output wire [15:0]  c_q,
    // DOC の波形 RAM（DOC。xwave.v）
    input  wire         dw_v,
    input  wire         dw_need,
    input  wire [4:0]   dw_osc,
    input  wire [15:0]  dw_adr,
    input  wire         dn_v,
    input  wire [15:0]  dn_adr,
    input  wire         dp_rd,
    input  wire         dp_need,
    input  wire         dp_we,
    input  wire [15:0]  dp_adr,
    input  wire [7:0]   dp_wd,
    output wire [7:0]   d_q,
    // 外の記憶
    output reg          xm_cv,
    input  wire         xm_cr,
    output reg          xm_cw,
    output reg  [19:0]  xm_ca,
    output reg  [15:0]  xm_cd,
    output reg  [1:0]   xm_cm,
    input  wire         xm_rv,
    output wire         xm_rr,
    input  wire [255:0] xm_rd,
    // 数え（累計）
    output reg  [31:0]  n_fill = 0,     // 外から読んで入れた行（先読みも）
    output reg  [31:0]  n_stop = 0,     // 外の記憶を待って 1 台の時計を止めた周期
    output wire [95:0]  dbg             // 観察（板で外れの様子を見る）
);
    localparam [2:0] E_IDLE = 3'd0, E_RD1 = 3'd1, E_RD2 = 3'd2, E_WAIT = 3'd3, E_FILL = 3'd4;
    reg [2:0]   st = E_IDLE;
    localparam [1:0] MAIN = 2'd0, STG = 2'd1, CRT = 2'd2;
    reg [1:0]   ec = MAIN;              // 入れている記憶
    reg [14:0]  eline = 0;              // 外れた行
    reg         pf2 = 1'b0;             // 先読みの行も頼んだ
    reg         second = 1'b0;          // 先読みの行を待っている・入れている
    reg         fway = 1'b0;
    reg [3:0]   fk = 0;
    reg [255:0] fbuf = 0;
    wire [14:0] nxt = eline + 15'd1;
    wire        nxt_in = ec == CRT ? (eline != 15'h7FFF) : ec == STG ? (eline[10:0] != 11'h7FF)
                                                         : (eline[11:0] != 12'hFFF);    // 次の行が記憶の中
    // 札を引く行の選びは、状態から解かずに register に置く（f_sel は st が E_IDLE でない間、f_nx は次の行を調べる・待つ・
    // 入れる間）。先読みするかも 1 段の register に受ける（状態から札の比較を経て状態に戻る道が 48 MHz に届かなかった）
    reg         f_sel = 1'b0, f_nx = 1'b0;
    reg         pf_q = 1'b0;
    wire [14:0] f_line = f_nx ? nxt : eline;
    wire        f_we = st == E_FILL;
    wire        f_tag_we = f_we && fk == 4'd15;

    // ------------------------------------------------------------ キャッシュ
    wire m_rd = m_req && !m_we;
    wire m_wr = m_req && m_we;
    wire s_wr = s_weu || s_wel;
    wire m_miss, m_miss_h, m_have, m_way, s_miss, s_have, s_way;
    wire [9:0] m_tags, s_tags;
    xcache #(.AW(16), .SW(8)) cm (
        .clk(clk), .uclk(uclk), .go(go), .inv(inv), .adr(m_addr), .need(m_rd), .we_h(m_wr && m_wmask[1]), .we_l(m_wr && m_wmask[0]),
        .wd(m_wdata), .q(m_rdata), .miss(m_miss), .miss_h(m_miss_h),
        .f_sel(f_sel), .f_line(f_line[11:0]), .f_have(m_have), .f_way(m_way), .f_we(f_we && ec == MAIN), .f_wway(fway), .f_word(fk),
        .f_data(fbuf[15:0]), .f_tag_we(f_tag_we && ec == MAIN), .d_tags(m_tags)
    );
    xcache #(.AW(15), .SW(7)) cs (
        .clk(clk), .uclk(uclk), .go(go), .inv(inv), .adr(s_adr), .need(s_need), .we_h(s_weu), .we_l(s_wel), .wd(s_wd), .q(s_q),
        .miss(s_miss), .miss_h(),
        .f_sel(f_sel), .f_line(f_line[10:0]), .f_have(s_have), .f_way(s_way), .f_we(f_we && ec == STG), .f_wway(fway),
        .f_word(fk), .f_data(fbuf[15:0]), .f_tag_we(f_tag_we && ec == STG), .d_tags(s_tags)
    );
    wire c_miss, c_miss_h, c_have, c_way;
    generate
        if (CART != 0) begin : g_cart
            xcache #(.AW(19), .SW(7)) cc (
                .clk(clk), .uclk(uclk), .go(go), .inv(inv), .adr(c_adr), .need(c_need), .we_h(1'b0), .we_l(1'b0),
                .wd(16'd0), .q(c_q), .miss(c_miss), .miss_h(c_miss_h),
                .f_sel(f_sel), .f_line(f_line), .f_have(c_have), .f_way(c_way), .f_we(f_we && ec == CRT), .f_wway(fway),
                .f_word(fk), .f_data(fbuf[15:0]), .f_tag_we(f_tag_we && ec == CRT), .d_tags()
            );
        end else begin : g_nocart
            assign c_q = 16'hFFFF;
            assign c_miss = 1'b0;
            assign c_miss_h = 1'b0;
            assign c_have = 1'b0;
            assign c_way = 1'b0;
        end
    endgenerate
    always @(posedge uclk) m_ack <= m_req;
    reg [11:0] n_mf = 0, n_sf = 0;
    always @(posedge clk) if (f_tag_we) begin
        if (ec == STG) n_sf <= n_sf + 12'd1;
        if (ec == MAIN) n_mf <= n_mf + 12'd1;
    end
    assign dbg = {st, ec[0], m_miss, s_miss, m_rd, s_need, eline[11:0], m_addr, ec[1], s_adr, m_tags, s_tags, n_mf, n_sf};

    // ------------------------------------------------------------ 書込みの列（記憶ごとに 8 つ）
    // 入れる時計（uclk）と読む時計（clk）が違うので、読出しが非同期の分散 RAM に置く（xcache.v の札と同じ）
    reg [33:0] mq [0:7] /* synthesis syn_ramstyle = "distributed_ram" */;     // {番地, 値, byte の許可}
    reg [32:0] sq [0:7] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [3:0]  mwp = 0, mrp = 0, swp = 0, srp = 0;
    wire m_empty = mwp == mrp;
    wire s_empty = swp == srp;
    wire m_full = (mwp - mrp) == 4'd8;
    wire s_full = (swp - srp) == 4'd8;
    wire [33:0] mh = mq[mrp[2:0]];
    wire [32:0] sh = sq[srp[2:0]];
    // 入れるのは 1 台の縁（uclk）、流すのは clk
    always @(posedge uclk) begin
        if (m_wr) begin
            mq[mwp[2:0]] <= {m_addr, m_wdata, m_wmask};
            mwp <= mwp + 4'd1;
        end
        if (s_wr) begin
            sq[swp[2:0]] <= {s_adr, s_wd, s_weu, s_wel};
            swp <= swp + 4'd1;
        end
    end

    // ------------------------------------------------------------ 1 台の時計
    wire stop_w = (m_wr && m_full) || (s_wr && s_full);
    wire d_stop;
    wire hold = m_miss || s_miss || c_miss || stop_w || d_stop || f_sel;    // 外の記憶を待つ
    reg stop_d = 1'b0;                  // 前の周期に hold で止めた
    wire pace;                          // 実時間に合わせて間引く周期
    assign go = !(hold || pace);
    generate
        if (PACE != 0) begin : g_pace
            reg [4:0]  pn = 5'd0;
            reg        p_q = 1'b0, p_d = 1'b0;
            reg [16:0] lag = 17'd0;     // 返していない周期（約 2.6 ms で頭打ち）
            wire due = pn == 5'd24;
            wire add = stop_d && !p_d;  // 間引く番と重なった待ちは、間引きに数える
            assign pace = p_q;
            always @(posedge clk) begin
                pn <= due ? 5'd0 : pn + 5'd1;
                p_q <= due && !add && lag == 17'd0;
                p_d <= p_q;
                if (add && !due && !(&lag)) lag <= lag + 17'd1;
                if (!add && due && lag != 17'd0) lag <= lag - 17'd1;
            end
        end else begin : g_nopace
            assign pace = 1'b0;
        end
    endgenerate

    // ------------------------------------------------------------ DOC の波形 RAM
    // 読みの頼みを出した順に、どちらの頼みか（1 が波形 RAM）を列に入れ、返った行の行き先を決める
    wire d_cv, d_cw, d_cr, d_rr;
    wire [19:0] d_ca;
    wire [15:0] d_cd;
    wire [1:0] d_cm;
    wire d_head;
    generate
        if (DOC != 0) begin : g_doc
            reg [3:0] oq = 4'd0;
            reg [1:0] ow = 2'd0, ord = 2'd0;
            assign d_head = oq[ord];
            always @(posedge clk) begin
                if (xm_cv && xm_cr && !xm_cw) begin
                    oq[ow] <= d_cr;
                    ow <= ow + 2'd1;
                end
                if (xm_rv && xm_rr) ord <= ord + 2'd1;
            end
            xwave dw (
                .clk(clk), .uclk(uclk), .inv(inv), .w_v(dw_v), .w_need(dw_need), .w_osc(dw_osc), .w_adr(dw_adr),
                .n_v(dn_v), .n_adr(dn_adr), .p_rd(dp_rd), .p_need(dp_need), .p_we(dp_we), .p_adr(dp_adr), .p_wd(dp_wd),
                .q(d_q), .stop(d_stop),
                .c_v(d_cv), .c_w(d_cw), .c_ca(d_ca), .c_cd(d_cd), .c_cm(d_cm), .c_r(d_cr),
                .r_v(xm_rv && d_head), .r_d(xm_rd), .r_r(d_rr)
            );
        end else begin : g_nodoc
            assign d_head = 1'b0;
            assign d_cv = 1'b0;
            assign d_cw = 1'b0;
            assign d_ca = 20'd0;
            assign d_cd = 16'd0;
            assign d_cm = 2'b00;
            assign d_rr = 1'b0;
            assign d_q = 8'd0;
            assign d_stop = 1'b0;
        end
    endgenerate

    // ------------------------------------------------------------ 外の記憶への頼みと、行を入れる手順
    always @* begin
        xm_cv = 1'b0;
        xm_cw = 1'b0;
        xm_ca = 20'd0;
        xm_cd = 16'd0;
        xm_cm = 2'b00;
        if (st == E_IDLE && !m_empty) begin
            xm_cv = 1'b1; xm_cw = 1'b1; xm_ca = {4'b0000, mh[33:18]}; xm_cd = mh[17:2]; xm_cm = mh[1:0];
        end else if (st == E_IDLE && !s_empty) begin
            xm_cv = 1'b1; xm_cw = 1'b1; xm_ca = {5'b00010, sh[32:18]}; xm_cd = sh[17:2]; xm_cm = sh[1:0];
        end else if (st == E_RD1) begin
            xm_cv = 1'b1;
            xm_ca = ec == CRT ? {1'b1, eline, 4'd0} : ec == STG ? {5'b00010, eline[10:0], 4'd0}
                                                               : {4'b0000, eline[11:0], 4'd0};
        end else if (st == E_RD2) begin
            xm_cv = pf_q;
            xm_ca = ec == CRT ? {1'b1, nxt, 4'd0} : ec == STG ? {5'b00010, nxt[10:0], 4'd0}
                                                             : {4'b0000, nxt[11:0], 4'd0};
        end else if (DOC != 0) begin
            xm_cv = d_cv; xm_cw = d_cw; xm_ca = d_ca; xm_cd = d_cd; xm_cm = d_cm;
        end
    end
    assign d_cr = xm_cr && d_cv && !((st == E_IDLE && !(m_empty && s_empty)) || st == E_RD1 || st == E_RD2);
    assign xm_rr = d_head ? d_rr : st == E_WAIT;
    wire f_have = ec == CRT ? c_have : ec == STG ? s_have : m_have;
    wire f_way = ec == CRT ? c_way : ec == STG ? s_way : m_way;
    wire pf_go = PF != 0 && nxt_in && !f_have;

    // 止めた周期は 1 周期遅れて数える（go を数えの足し算の桁上げに入れない。2 台の版で、1 台の番地から go を
    // 経て数えに入る道が 48 MHz に届かなかった。LOG-117）
    // 外れは 1 段の register に受けてから手順を始める（1 台の番地から、札の比較を経て手順の状態に入る道が 48 MHz に
    // 届かなかった。DR-258）。外れた周期から 1 台の時計は止まっているので、番地は次の周期も同じ。入れ終わった
    // 周期の値は使わない（札はその縁で変わる）。Main RAM とカートリッジは、need から 1 段で届くので、間の立下りで
    // 受けた need を使う（xcache.v の miss_h）
    reg m_miss_d = 1'b0, s_miss_d = 1'b0, c_miss_d = 1'b0;
    always @(posedge clk) begin
        stop_d <= hold;
        m_miss_d <= m_miss_h && st == E_IDLE;
        s_miss_d <= s_miss && st == E_IDLE;
        c_miss_d <= c_miss_h && st == E_IDLE;
        if (stop_d) n_stop <= n_stop + 32'd1;
        if (st == E_RD1) pf_q <= pf_go;
        case (st)
            E_IDLE: begin
                if (!m_empty) begin
                    if (xm_cr) mrp <= mrp + 4'd1;
                end else if (!s_empty) begin
                    if (xm_cr) srp <= srp + 4'd1;
                end else if (m_miss_d) begin
                    ec <= MAIN; eline <= {3'd0, m_addr[15:4]}; st <= E_RD1; f_sel <= 1'b1; f_nx <= 1'b1;
                end else if (s_miss_d) begin
                    ec <= STG; eline <= {4'd0, s_adr[14:4]}; st <= E_RD1; f_sel <= 1'b1; f_nx <= 1'b1;
                end else if (c_miss_d) begin
                    ec <= CRT; eline <= c_adr[18:4]; st <= E_RD1; f_sel <= 1'b1; f_nx <= 1'b1;
                end
            end
            E_RD1: if (xm_cr) begin
                second <= 1'b0;
                f_nx <= 1'b0;
                st <= E_RD2;
            end
            E_RD2: if (xm_cr || !pf_q) begin
                pf2 <= pf_q;
                st <= E_WAIT;
            end
            E_WAIT: if (xm_rv && !d_head) begin
                fbuf <= xm_rd;
                fk <= 4'd0;
                fway <= f_way;
                st <= E_FILL;
            end
            E_FILL: begin
                fbuf <= fbuf >> 16;
                fk <= fk + 4'd1;
                if (fk == 4'd15) begin
                    n_fill <= n_fill + 32'd1;
                    if (pf2 && !second) begin
                        second <= 1'b1;
                        f_nx <= 1'b1;
                        st <= E_WAIT;
                    end else begin
                        second <= 1'b0;
                        f_nx <= 1'b0;
                        f_sel <= 1'b0;
                        st <= E_IDLE;
                    end
                end
            end
            default: st <= E_IDLE;
        endcase
    end
endmodule

`default_nettype wire
