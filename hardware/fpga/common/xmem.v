// SPDX-License-Identifier: CERN-OHL-P-2.0
// 1 台の Main RAM と Staging RAM を外の記憶（138K の DDR3）に置く（DR-253、DR-254）。記憶ごとのキャッシュ
// （xcache.v。Main RAM は 16 KiB、Staging RAM は 8 KiB）、記憶ごとの書込みの列、外れた行を外から読んで入れる
// 手順を持ち、1 台の時計を進めてよいか（go。fc85_core.v の DCE の CE）を出す。
// - go が 0 になるのは：読む値を使う縁で行がない（外れ）、書込みの列が満ちているのに書く、行を入れている間。
//   止めている間、1 台の側の入力は変わらない。機械の中から見た時刻と順序は、ブロック RAM のときと同じ。
// - 書込みは列に入れて外に流す（1 台は止めない）。外れた行を読むのは列を流し終えてから（外の記憶は頼みを
//   順に行うので、読んだ行は前の書込みを含む）。
// - 外れた行を読んだら、次の行もなければ読む（先読み）。2 つとも入れ終えてから、1 台の時計を進める。
// 外の記憶の口（xm_*。止めない 48 MHz の側）：
//   頼み：xm_cv が 1 で xm_cr が 1 の縁で 1 つ渡る。xm_cw が 1 なら書込み（語の番地 xm_ca、値 xm_cd、byte の
//   許可 xm_cm＝{上位, 下位}）、0 なら行の読出し（xm_ca の下位 4 bit は 0）。xm_ca は {記憶, 語の番地 16 bit}
//   （記憶は 0 が Main RAM、1 が Staging RAM。Staging RAM の語の番地は 15 bit）。
//   読んだ行：xm_rv が 1 で xm_rr が 1 の縁で 1 つ受ける。語 k は xm_rd[16k+15:16k]。頼みの順に返す。
`default_nettype none

module xmem #(
    parameter integer PF = 1            // 先読み
) (
    input  wire         clk,            // 止めない 48 MHz
    input  wire         uclk,           // 1 台の時計（clk を go で止めたもの）
    output wire         go,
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
    // 外の記憶
    output reg          xm_cv,
    input  wire         xm_cr,
    output reg          xm_cw,
    output reg  [16:0]  xm_ca,
    output reg  [15:0]  xm_cd,
    output reg  [1:0]   xm_cm,
    input  wire         xm_rv,
    output wire         xm_rr,
    input  wire [255:0] xm_rd,
    // 数え（累計）
    output reg  [31:0]  n_fill = 0,     // 外から読んで入れた行（先読みも）
    output reg  [31:0]  n_stop = 0,     // 1 台の時計を止めた周期
    output wire [95:0]  dbg             // 観察（板で外れの様子を見る）
);
    localparam [2:0] E_IDLE = 3'd0, E_RD1 = 3'd1, E_RD2 = 3'd2, E_WAIT = 3'd3, E_FILL = 3'd4;
    reg [2:0]   st = E_IDLE;
    reg         ec = 1'b0;              // 入れている記憶（0 Main RAM、1 Staging RAM）
    reg [11:0]  eline = 0;              // 外れた行
    reg         pf2 = 1'b0;             // 先読みの行も頼んだ
    reg         second = 1'b0;          // 先読みの行を待っている・入れている
    reg         fway = 1'b0;
    reg [3:0]   fk = 0;
    reg [255:0] fbuf = 0;
    wire [11:0] nxt = eline + 12'd1;
    wire        nxt_in = ec ? (eline[10:0] != 11'h7FF) : (eline != 12'hFFF);    // 次の行が記憶の中
    wire [11:0] f_line = (st == E_RD1 || second) ? nxt : eline;
    wire        f_we = st == E_FILL;
    wire        f_tag_we = f_we && fk == 4'd15;

    // ------------------------------------------------------------ キャッシュ
    wire m_rd = m_req && !m_we;
    wire m_wr = m_req && m_we;
    wire s_wr = s_weu || s_wel;
    wire m_miss, m_have, m_way, s_miss, s_have, s_way;
    wire [9:0] m_tags, s_tags;
    xcache #(.AW(16), .SW(8)) cm (
        .clk(clk), .uclk(uclk), .go(go), .adr(m_addr), .need(m_rd), .we_h(m_wr && m_wmask[1]), .we_l(m_wr && m_wmask[0]),
        .wd(m_wdata), .q(m_rdata), .miss(m_miss),
        .f_line(f_line), .f_have(m_have), .f_way(m_way), .f_we(f_we && !ec), .f_wway(fway), .f_word(fk),
        .f_data(fbuf[15:0]), .f_tag_we(f_tag_we && !ec), .d_tags(m_tags)
    );
    xcache #(.AW(15), .SW(7)) cs (
        .clk(clk), .uclk(uclk), .go(go), .adr(s_adr), .need(s_need), .we_h(s_weu), .we_l(s_wel), .wd(s_wd), .q(s_q),
        .miss(s_miss),
        .f_line(f_line[10:0]), .f_have(s_have), .f_way(s_way), .f_we(f_we && ec), .f_wway(fway), .f_word(fk),
        .f_data(fbuf[15:0]), .f_tag_we(f_tag_we && ec), .d_tags(s_tags)
    );
    always @(posedge uclk) m_ack <= m_req;
    reg [11:0] n_mf = 0, n_sf = 0;
    always @(posedge clk) if (f_tag_we) begin
        if (ec) n_sf <= n_sf + 12'd1;
        else n_mf <= n_mf + 12'd1;
    end
    assign dbg = {st, ec, m_miss, s_miss, m_rd, s_need, eline, m_addr, 1'b0, s_adr, m_tags, s_tags, n_mf, n_sf};

    // ------------------------------------------------------------ 書込みの列（記憶ごとに 8 つ）
    // 入れる時計（uclk）と読む時計（clk）が違うので flip-flop に置く（xcache.v の札と同じ）
    reg [33:0] mq [0:7] /* synthesis syn_ramstyle = "registers" */;     // {番地, 値, byte の許可}
    reg [32:0] sq [0:7] /* synthesis syn_ramstyle = "registers" */;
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
    assign go = !(m_miss || s_miss || stop_w || st != E_IDLE);

    // ------------------------------------------------------------ 外の記憶への頼みと、行を入れる手順
    always @* begin
        xm_cv = 1'b0;
        xm_cw = 1'b0;
        xm_ca = 17'd0;
        xm_cd = 16'd0;
        xm_cm = 2'b00;
        if (st == E_IDLE && !m_empty) begin
            xm_cv = 1'b1; xm_cw = 1'b1; xm_ca = {1'b0, mh[33:18]}; xm_cd = mh[17:2]; xm_cm = mh[1:0];
        end else if (st == E_IDLE && !s_empty) begin
            xm_cv = 1'b1; xm_cw = 1'b1; xm_ca = {2'b10, sh[32:18]}; xm_cd = sh[17:2]; xm_cm = sh[1:0];
        end else if (st == E_RD1) begin
            xm_cv = 1'b1; xm_ca = ec ? {2'b10, eline[10:0], 4'd0} : {1'b0, eline, 4'd0};
        end else if (st == E_RD2) begin
            xm_cv = 1'b1; xm_ca = ec ? {2'b10, nxt[10:0], 4'd0} : {1'b0, nxt, 4'd0};
        end
    end
    assign xm_rr = st == E_WAIT;
    wire f_have = ec ? s_have : m_have;
    wire f_way = ec ? s_way : m_way;
    wire pf_go = PF != 0 && nxt_in && !f_have;

    // 止めた周期は 1 周期遅れて数える（go を数えの足し算の桁上げに入れない。2 台の版で、1 台の番地から go を
    // 経て数えに入る道が 48 MHz に届かなかった。LOG-117）
    reg stop_d = 1'b0;
    // 外れは 1 段の register に受けてから手順を始める（1 台の番地から、札の比較を経て手順の状態に入る道が 48 MHz に
    // 届かなかった。DR-258）。外れた周期から 1 台の時計は止まっているので、番地は次の周期も同じ。入れ終わった
    // 周期の値は使わない（札はその縁で変わる）
    reg m_miss_d = 1'b0, s_miss_d = 1'b0;
    always @(posedge clk) begin
        stop_d <= !go;
        m_miss_d <= m_miss && st == E_IDLE;
        s_miss_d <= s_miss && st == E_IDLE;
        if (stop_d) n_stop <= n_stop + 32'd1;
        case (st)
            E_IDLE: begin
                if (!m_empty) begin
                    if (xm_cr) mrp <= mrp + 4'd1;
                end else if (!s_empty) begin
                    if (xm_cr) srp <= srp + 4'd1;
                end else if (m_miss_d) begin
                    ec <= 1'b0; eline <= m_addr[15:4]; st <= E_RD1;
                end else if (s_miss_d) begin
                    ec <= 1'b1; eline <= {1'b0, s_adr[14:4]}; st <= E_RD1;
                end
            end
            E_RD1: if (xm_cr) begin
                pf2 <= pf_go;
                second <= 1'b0;
                st <= pf_go ? E_RD2 : E_WAIT;
            end
            E_RD2: if (xm_cr) st <= E_WAIT;
            E_WAIT: if (xm_rv) begin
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
                        st <= E_WAIT;
                    end else begin
                        second <= 1'b0;
                        st <= E_IDLE;
                    end
                end
            end
            default: st <= E_IDLE;
        endcase
    end
endmodule

`default_nettype wire
