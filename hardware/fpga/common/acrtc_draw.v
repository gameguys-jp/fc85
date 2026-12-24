// SPDX-License-Identifier: CERN-OHL-P-2.0
// HD63484 の描画（エミュレータ chips/src/hd63484.rs の step・schedule・draw_cycle に合わせる）。
//
// 実装したコマンド：ORG、WPR、WPTN、DWT、CLR、AMOVE、ALINE、AFRCT、CRCL（BIOS が使うもの）と、CPY、SCPY、
// APLL（SAMPLE 6 が使うもの）、DRD・DMOD（DWT と合わせて、Data Fabric の port 1 の DMA。DR-247）、ARCT、ELPS、DOT と、
// 相対の RMOVE・RLINE・RRCT・RPLL・RFRCT（舞台のカートリッジが使うもの。DR-263）。ほかのコード（RPR、RPTN、RD、WT、
// MOD、SCLR、APLG・RPLG、弧、PAINT、PTN、AGCPY・RGCPY）は未定義のコマンドと同じに CER を立てて止まる（ABT まで）[P]。
// DRD は語ごとの段階で、読出し FIFO に 1 語の場所を取り（rf_push）、その語の読出しを列に積む。エミュレータは段階の
// 頭で読んだ値を FIFO に入れるので、メモリサイクルを待たずに、列の先頭の読出しの値が来たら FIFO に入れる
// （rf_fill。メモリサイクルは値を使わない読出しとして、同じ時刻に置く）。DMOD は語を読んで MASK と MM で合わせて
// 書く（点と同じ 2 つのメモリサイクル）。DWT・DMOD・DRD の実行の段階で、DMA の語の数（dma_total）を渡す。
// CPY・SCPY は語ごとに、元の語を読むメモリサイクル（読んだ値は sv に置く）と、先の語を書く（SCPY は先の語を
// 読んでから書く）メモリサイクルを列に積む（エミュレータの copy_words と同じ順）。APLL は頂点ごとの段階で
// ALINE と同じ線を引く（エミュレータの poly）。
//
// 時間（1 tick＝2CLK の 1 周期。acrtc_disp.v の ov の周期に、その tick の free を見て進める）：
//   - 段階（step）：描画の段階がなく（メモリサイクルが残らず busy＝0）、実行中か書込み FIFO に語があれば、
//     次の段階を始める。コマンドの語と、そのとき FIFO にあるだけのパラメータを取り、そろえば実行する。
//     足りなければ 1 tick の段階で待ち、そろったときの段階の数から 1 を引く（credit）。
//   - 段階の 2CLK の数 cost（U85 p.173 の式。エミュレータと同じ）と、メモリサイクルの数 n から、
//     n＝0 なら busy＝cost。n＞0 なら、余り spare＝cost−2n を各メモリサイクルの前に配る（i 番目の前に
//     ⌊spare(i＋1)/n⌋−⌊spare·i/n⌋）。ここでは割り算をせず、D（初めは spare）が n 以上なら D−＝n して
//     1 tick 待ち、メモリサイクルを終えるたびに D＋＝spare とする（同じ値になる）。
//   - メモリサイクル：free の tick が 2 つ続く所。1 つめで読出しを SDRAM に頼み、2 つめで書込みが VRAM に
//     入る（表示の写しにもその tick に渡す。SDRAM への書込みは順に頼む口から後で済む）。
//   - 点ごとの描画は、語の読出しと書込みの 2 つのメモリサイクル。読む値は、その前の書込みを済ませた後の
//     VRAM で、エミュレータの段階の頭で読んで同じ段階の書込みを重ねた値と同じになる。
//   - CRCL の点の数 d は段階の頭では分からない。(r,0) から x＝0 の手前までの点の数 q の 4 倍が d になる
//     （r＝1〜8191、両方の向きで確かめた）ので、別の追跡で q を 1 周期に 1 点ずつ数え、分かるまでは D を
//     ca·d＋cb の形で持つ（ca が 2 以上なら待ち、0 なら cb と 2d を比べる。数え終わる前に比べることはない
//     見込み。あれば stalls に数える）。
//   - ELPS も同じ形で、D の始めは 6d＋90。点の数 d は、同じになる値の扱い（進めない）のせいで 4 倍にならない
//     ことがあるので、半周（(−dX,0) まで）を 1 周期に 1 点ずつ数えて 2 倍にする。(−dX,0) を通らないごく細い
//     楕円だけは 1 周を数える。最初の比べ（始めから 4 tick め）に数えが数周期だけ間に合わないことがあるので、
//     その tick の中で 4 周期まで待つ（ec_w）。描く点と数える点は、同じ追跡の回路（conic_tr）を 1 つずつ使う。
//   - ARCT は 4 本の線を 1 つの段階で続けて引く（D は 4 本の点の数の合計で決まる）。
//   - 相対のコマンドは、SQ_EXEC で今の位置を足して絶対の座標に直す（16 bit で回り込む。エミュレータの rel）。
// 周期の割振り（48 MHz で 1 tick は 8〜9 周期。ov の周期を 0 として）：1 段階の頭（コマンドの語とパラメータを
// FIFO から一度に取る）、2 幾何の差、3 幾何の残りと点の生成の始め、4 面積の掛け算、5〜6 cost と最初の点を
// 待つ、7 その tick のメモリサイクル、8 次の ov を待つ。点の生成は 3 周期に 1 点の流れ作業（座標と円の
// 1 歩の前半、領域・色・番地の部品と円の 1 歩の後半、点を列に入れて次へ）で、メモリサイクル（2 tick に
// 1 つ）より十分に速い。
// 描かない点（AREA で飛ばす点と、COL＝01・10 で色のない点）は、バスを使わず空きも待たない同じ長さのサイクルに
// する（エミュレータと同じ。DR-238）。近似（BIOS と SAMPLE 6 は使わない）：AREA の打切りで止まっても、n と cost
// は全部の点を描くとして数える（エミュレータは止まった点までで数える）。点の生成やメモリの読出しが間に合わないときは、そのメモリサイクルを 1 tick 遅らせ、
// stalls に数える。
`default_nettype none

module acrtc_draw #(
    // 1：CPY・SCPY・APLL と、ARCT・ELPS・DOT・相対のコマンドを置く。0：置かずに、ほかの未実装のコードと同じに
    // CER を立てる（Tang Nano 20K に収めるため。CPY・SCPY・APLL だけで約 1,000 LUT と 190 ALU）
    parameter integer EXT = 1,
    // 1：DRD・DMOD を置く。0：置かずに CER を立てる（Data Fabric のない 20K の組立て。DR-248）
    parameter integer DMA = 1
) (
    input  wire        clk,
    input  wire        rst,           // RES と打切り
    input  wire        run,           // STR＝1、ABT＝0、PSE＝0
    input  wire        ov,            // tick（acrtc_disp の ov）
    input  wire        free,
    input  wire [15:0] ccr,
    input  wire [11:0] mw0,
    input  wire [11:0] mw1,
    input  wire [11:0] mw2,
    input  wire [11:0] mw3,
    input  wire [3:0]  wf_n,
    input  wire [15:0] wf_q0,         // 書込み FIFO の先頭から 4 語
    input  wire [15:0] wf_q1,
    input  wire [15:0] wf_q2,
    input  wire [15:0] wf_q3,
    input  wire [15:0] wf_q4,
    output reg  [2:0]  wf_take,       // この周期に FIFO から取る語の数
    output reg         set_ced = 1'b0,
    output reg         clr_ced = 1'b0,
    output reg         set_ard = 1'b0,
    output reg         set_cer = 1'b0,
    // 読出し FIFO（acrtc.v が持つ）：今の語の数、DRD の語の場所を取る、その語の値を入れる
    input  wire [3:0]  rf_n,
    output reg         rf_push = 1'b0,
    output reg         rf_fill = 1'b0,
    output reg  [15:0] rf_fill_d = 0,
    // データの DMA：DWT・DMOD・DRD の実行の段階で、矩形の語の数と向き（acrtc.v が DDM を見て決める）
    output reg         dma_set = 1'b0,
    output reg  [31:0] dma_total = 0,
    output reg         dma_rd = 1'b0,
    // VRAM の口（m_req を m_ack まで保つ。読出しの値は m_ack の周期）
    output wire        m_req,
    output wire        m_we,
    output wire [15:0] m_addr,
    output wire [15:0] m_wdata,
    input  wire        m_ack,
    input  wire [15:0] m_rdata,
    // VRAM に入った書込み（表示の写しへ）
    output reg         mirror_we = 1'b0,
    output reg  [15:0] mirror_addr = 0,
    output reg  [15:0] mirror_data = 0,
    // 表示の先読みの番地 pq_addr への書込みが、書込みの列にまだ残っているか（acrtc_disp.v は、残っている間は
    // その語を読みに行かない）
    input  wire [15:0] pq_addr,
    output reg         pq_hit,
    output reg  [15:0] cmds = 0,
    output reg  [15:0] vwrites = 0,
    output reg  [15:0] stalls = 0,
    output wire [15:0] dbg            // 見るための状態：{0、sq、0、ex、wf_n、gm、ops_active}
);
    // ---------------------------------------------------------------- 描画のパラメータ
    reg [15:0] cl0 = 0, cl1 = 0, ccmp = 0, edg = 0, mask = 0;
    reg [3:0] ppy = 0, pzcy = 0, ppx = 0, pzcx = 0, psy = 0, psx = 0, pey = 0, pzy = 0, pex = 0, pzx = 0;
    reg signed [15:0] xmin = 0, ymin = 0, xmax = 0, ymax = 0;
    reg [1:0] rwp_dn = 0;
    reg [19:0] rwp = 0;
    reg [1:0] org_dn = 0;
    reg [19:0] org = 0;
    reg [3:0] org_dpd = 0;
    reg signed [15:0] cpx = 0, cpy = 0;
    reg [15:0] pattern [0:15];
    integer i;
    initial for (i = 0; i < 16; i = i + 1) pattern[i] = 16'h0000;

    wire [2:0] lg = (ccr[10:8] <= 3'd4) ? ccr[10:8] : 3'd0;   // bit/画素 ＝ 1<<lg
    wire [11:0] mw_org = (org_dn == 0) ? mw0 : (org_dn == 1) ? mw1 : (org_dn == 2) ? mw2 : mw3;
    wire [11:0] mw_rwp = (rwp_dn == 0) ? mw0 : (rwp_dn == 1) ? mw1 : (rwp_dn == 2) ? mw2 : mw3;

    // ---------------------------------------------------------------- コマンドの解読
    // C_AMOVE・C_ALINE・C_ARCT・C_APLL・C_AFRCT は、コードの bit 10 が 1 なら相対（RMOVE・RLINE・RRCT・RPLL・RFRCT）
    localparam [4:0] C_ORG = 0, C_WPR = 1, C_WPTN = 2, C_DWT = 3, C_CLR = 4, C_AMOVE = 5, C_ALINE = 6,
                     C_CRCL = 7, C_AFRCT = 8, C_CPY = 9, C_SCPY = 10, C_APLL = 11, C_DRD = 12, C_DMOD = 13,
                     C_ARCT = 14, C_ELPS = 15, C_DOT = 16, C_BAD = 31;
    function [4:0] dec(input [15:0] w);
        begin
            if (w[15:12] == 4'h6) dec = (EXT != 0) ? C_CPY : C_BAD;
            else if (w[15:12] == 4'h7) dec = (EXT != 0) ? C_SCPY : C_BAD;
            else if (w[15:12] >= 4'hD) dec = C_BAD;
            else if (w[15:9] == 7'h54) dec = C_CRCL;
            else if (w[15:9] == 7'h56) dec = (EXT != 0) ? C_ELPS : C_BAD;
            else case (w[15:10])
                6'h01: dec = C_ORG;
                6'h02: dec = C_WPR;
                6'h06: dec = C_WPTN;
                6'h09: dec = (DMA != 0) ? C_DRD : C_BAD;
                6'h0A: dec = C_DWT;
                6'h0B: dec = (DMA != 0) ? C_DMOD : C_BAD;
                6'h16: dec = C_CLR;
                6'h20: dec = C_AMOVE;
                6'h21: dec = (EXT != 0) ? C_AMOVE : C_BAD;
                6'h22: dec = C_ALINE;
                6'h23: dec = (EXT != 0) ? C_ALINE : C_BAD;
                6'h24, 6'h25: dec = (EXT != 0) ? C_ARCT : C_BAD;
                6'h26, 6'h27: dec = (EXT != 0) ? C_APLL : C_BAD;
                6'h30: dec = C_AFRCT;
                6'h31: dec = (EXT != 0) ? C_AFRCT : C_BAD;
                6'h33: dec = (EXT != 0) ? C_DOT : C_BAD;
                default: dec = C_BAD;
            endcase
        end
    endfunction
    function [2:0] npar(input [4:0] c);
        case (c)
            C_WPR, C_WPTN, C_CRCL, C_APLL: npar = 3'd1;
            C_CLR, C_ELPS: npar = 3'd3;
            C_CPY, C_SCPY: npar = 3'd4;
            C_BAD, C_DOT: npar = 3'd0;
            default: npar = 3'd2;
        endcase
    endfunction

    // ---------------------------------------------------------------- 円の追跡の 1 歩（F＝x²＋y²−r²）
    // |F| を最も小さくする 8 近傍の 1 歩を、2 段に分ける。1 段目：進む向き（接線の大きい方の軸が major）と、
    // 2 つの候補の F（fb は主の軸だけ動く、fa は両方動く）。1 歩は ±1 なので、掛け算をせず符号で足し引きする。f1・f2 は
    // F＋1 と F＋2。符号の反転（−v）は、Gowin の合成が桁上げの回路を使わず LUT を 1 bit ずつ並べるので、2 つの値の
    // 足し引きの形で書く（この道が 50 MHz に届かなかった。DR-283）
    function [42:0] cstep1(input [15:0] x16, input [15:0] y16, input [19:0] f1, input [19:0] f2, input ccw_);
        reg signed [19:0] x, y, x2, y2, fb, fa;
        reg major, txp, tx0, typ, ty0, s1n, s2n, s2z;
        begin
            x = {{4{x16[15]}}, x16};
            y = {{4{y16[15]}}, y16};
            x2 = x <<< 1;
            y2 = y <<< 1;
            // |y| ≥ |x|：絶対値を作ってから比べると長いので、負なら 1 の補数にした値と符号を並べて比べる（|v|＝補数＋符号。
            // y が負、x が正で等しいときだけ外れるので、x＋y＝0 を足す）
            major = {y16[14:0] ^ {15{y16[15]}}, y16[15]} >= {x16[14:0] ^ {15{x16[15]}}, x16[15]} ||
                    (y16[15] && !x16[15] && (x16 ^ y16) == {x16[14:0] | y16[14:0], 1'b0});
            tx0 = y == 0;
            ty0 = x == 0;
            txp = ccw_ ? y[19] : (!y[19] && !tx0);      // tx＞0（左回りは tx＝−y）
            typ = ccw_ ? (!x[19] && !ty0) : x[19];      // ty＞0（左回りは ty＝x）
            if (major) begin
                s1n = !txp;
                s2z = ty0 && tx0;
                s2n = ty0 ? (!y[19] && !tx0) : !typ;
                fb = s1n ? $signed(f1) - x2 : $signed(f1) + x2;          // F(x+s1, y)
                fa = s1n ? $signed(f2) - x2 : $signed(f2) + x2;
                fa = s2z ? fb : s2n ? fa - y2 : fa + y2;       // F(x+s1, y+s2)
            end else begin
                s1n = !typ;
                s2z = tx0 && ty0;
                s2n = tx0 ? (!x[19] && !ty0) : !txp;
                fb = s1n ? $signed(f1) - y2 : $signed(f1) + y2;          // F(x, y+s1)
                fa = s1n ? $signed(f2) - y2 : $signed(f2) + y2;
                fa = s2z ? fb : s2n ? fa - x2 : fa + x2;       // F(x+s2, y+s1)
            end
            cstep1 = {major, s1n, s2n, fb, fa};
        end
    endfunction
    // 2 段目：|fa| と |fb| を比べて選び、次の点と F を返す（{x、y、F}）。
    function [51:0] cstep2(input [15:0] x16, input [15:0] y16, input [42:0] c);
        reg major, s1n, s2n, ta;
        reg signed [19:0] fb, fa, afa, afb;
        reg [15:0] nx, ny;
        begin
            {major, s1n, s2n, fb, fa} = c;
            afa = (fa[19] ? 20'sd0 : fa) - (fa[19] ? fa : 20'sd0);
            afb = (fb[19] ? 20'sd0 : fb) - (fb[19] ? fb : 20'sd0);
            ta = afa < afb;
            if (major) begin
                nx = s1n ? x16 - 16'd1 : x16 + 16'd1;
                ny = ta ? (s2n ? y16 - 16'd1 : y16 + 16'd1) : y16;
            end else begin
                ny = s1n ? y16 - 16'd1 : y16 + 16'd1;
                nx = ta ? (s2n ? x16 - 16'd1 : x16 + 16'd1) : x16;
            end
            cstep2 = {nx, ny, ta ? fa : fb};
        end
    endfunction

    // ---------------------------------------------------------------- 段階の進め方
    localparam [2:0] SQ_WAIT = 0, SQ_START = 1, SQ_EXEC = 2, SQ_EXEC2 = 3, SQ_EXEC3 = 4, SQ_PRIME = 5,
                     SQ_CYCLE = 6;
    // EX_HANG：プログラム転送の DRD の最後の語の後（ABT まで止まる。CER は立てない。U85 p.128）
    localparam [2:0] EX_IDLE = 0, EX_PARAMS = 1, EX_WPTN = 2, EX_XFER = 3, EX_DONE = 4, EX_ERROR = 5,
                     EX_POLY = 6, EX_HANG = 7;
    reg [2:0] sq = SQ_WAIT;
    reg [2:0] ex = EX_IDLE;
    reg free_t = 1'b0;
    reg [3:0] avail = 0;
    reg [15:0] op = 0;
    reg [4:0] cmd_r = 0;
    // EXT＝0 なら CPY・SCPY・APLL・ARCT・ELPS・DOT の値を、DMA＝0 なら DRD・DMOD の値を取らない（その枝の回路を合成で
    // 消す）
    wire [4:0] cmd = ((EXT == 0 && (cmd_r == C_CPY || cmd_r == C_SCPY || cmd_r == C_APLL || cmd_r == C_ARCT ||
                                    cmd_r == C_ELPS || cmd_r == C_DOT)) ||
                      (DMA == 0 && (cmd_r == C_DRD || cmd_r == C_DMOD))) ? C_BAD : cmd_r;
    reg [2:0] got = 0, need = 0;
    reg [15:0] p0 = 0, p1 = 0, p2 = 0, p3 = 0;
    reg credit = 1'b0;
    reg [3:0] wp_addr = 0;
    reg [15:0] wp_left = 0;
    reg [6:0] busy = 0;
    // APLL：残りの頂点、X だけ先に取った、領域の判定で止まった、この段階は頂点の線
    reg [15:0] pl_left = 0, pl_x = 0;
    reg pl_hx = 1'b0, pl_stop = 1'b0, pl_seg = 1'b0;

    // FIFO から取る語：コマンドの語と、あるだけのパラメータ（足りない分は後の段階で）。先頭の 5 語を見るので、
    // パラメータが 4 語の CPY・SCPY も、そろっていれば 1 つの段階で取る（エミュレータの collect と同じ）
    wire [4:0] q_cmd = dec(wf_q0);
    wire [2:0] q_need = npar(q_cmd);
    wire [3:0] av1 = avail - 4'd1;
    wire [2:0] k_idle = (q_cmd == C_BAD) ? 3'd0 : (av1 >= {1'b0, q_need}) ? q_need : av1[2:0];
    wire [2:0] rem = need - got;
    wire [2:0] k_par = (avail >= {1'b0, rem}) ? rem : avail[2:0];
    always @* begin
        wf_take = 3'd0;
        if (sq == SQ_START && avail != 0) begin
            case (ex)
                EX_IDLE: wf_take = 3'd1 + k_idle;
                EX_PARAMS: wf_take = k_par;
                EX_WPTN: wf_take = 3'd1;
                EX_XFER: wf_take = (cmd == C_DRD) ? 3'd0 : 3'd1;
                EX_POLY: wf_take = (EXT == 0) ? 3'd0 : (!pl_hx && avail >= 4'd2) ? 3'd2 : 3'd1;
                default: wf_take = 3'd0;
            endcase
        end
    end

    // メモリサイクルの配り方
    reg ops_active = 1'b0;
    reg half = 1'b0;
    reg phase = 1'b0;                // 今の点の読出しを済ませ、書込みを待つ
    reg [39:0] dd = 0, n_tot = 0, spare = 0;
    reg sym = 1'b0;                  // CRCL・ELPS の d がまだ分からない：D＝ca·d＋cb
    reg signed [3:0] ca = 0;
    reg [39:0] cb = 0;
    reg [7:0] sb = 0;

    // ---------------------------------------------------------------- 語の矩形（CLR、DWT）
    reg [19:0] rw_cur = 0, rw_row = 0, rw_step = 0;
    reg [16:0] rw_w = 0, rw_h = 0, rw_i = 0, rw_j = 0;
    reg rw_neg = 1'b0;
    reg [31:0] rw_k = 0;
    wire rw_rowend = rw_i == rw_w - 17'd1;
    wire rw_last = rw_rowend && rw_j == rw_h - 17'd1;
    wire [19:0] rw_next_row = rw_row + rw_step;
    // CPY・SCPY の元（cs）と先（cd）：今の語、今の走査の頭、1 番目の走査の向きの差、2 番目の走査の向きの差
    // （U85 p.212–213 の表。行の数え rw_i・rw_j と、1 番目の走査の長さ rw_w、2 番目の数 rw_h は CLR と共用）
    reg [19:0] cs_cur = 0, cs_row = 0, cs_in = 0, cs_out = 0;
    reg [19:0] cd_cur = 0, cd_row = 0, cd_in = 0, cd_out = 0;
    reg cp_ph = 1'b0;                // 0：元の語の読出しを積む、1：先の語の書込みを積む
    wire [19:0] cs_next_row = cs_row + cs_out;
    wire [19:0] cd_next_row = cd_row + cd_out;

    // ---------------------------------------------------------------- 点の生成
    localparam [2:0] G_NONE = 0, G_CLR = 1, G_LINE = 2, G_RECT = 3, G_CIRC = 4, G_COPY = 5, G_ELPS = 6;
    reg [2:0] gm = G_NONE;
    reg gen_done = 1'b1;
    reg [1:0] gph = 0;               // 流れ作業の段（0、1、2）
    reg [15:0] clr_data = 0;
    // 線
    reg signed [15:0] lx = 0, ly = 0, lx1 = 0, ly1 = 0;
    reg signed [19:0] lerr = 0;
    reg [16:0] ladx = 0, lady = 0, lk = 0, ll = 0;
    reg [15:0] lsx = 0, lsy = 0;     // −1、0、＋1
    reg lxmaj = 1'b0;
    // ARCT の 4 本の線：今の辺 rs（0 は X の向き、1 は Y、2 は X を戻る、3 は Y を戻る。向きの符号は rsxn・rsyn）。
    // 長さ 0 の辺は飛ばす。辺は軸に平行なので、副の向きの差分 lsx・lsy を 0 にして線の回路をそのまま使う
    reg [1:0] rs = 0;
    wire rc_more = EXT != 0 && cmd == C_ARCT && !(rs == 2'd3 || (rs == 2'd2 && lady == 0));
    wire [1:0] rs_n = rs + ((ladx == 0 || lady == 0) ? 2'd2 : 2'd1);
    // 矩形
    reg signed [15:0] rx0 = 0, rcx = 0, rcy = 0, ry1 = 0;
    reg rsxn = 1'b0, rsyn = 1'b0;
    reg [16:0] rww = 0, rhh = 0, ri = 0, rj = 0;
    reg [3:0] sv_ppx = 0, sv_pzcx = 0;
    // 円
    reg signed [15:0] ccx = 0, ccy = 0, cqx = 0, cqy = 0, cr = 0;
    reg [19:0] cf1 = 1, cf2 = 2;    // 円の F＋1 と F＋2
    reg ccw = 1'b1;
    reg [42:0] c1g = 0;
    reg [51:0] cn_r = 0;
    wire c_close = cn_r[51:36] == cr && cn_r[35:20] == 16'd0;   // 次が (r,0)：この点で終わる
    // 4 分の 1 周の数え（1 周期に 1 点）。F は x²＋y² で決まり向きによらないので、左回りの第 1 象限だけを
    // 追う。y＜x の間（y が主）は y を 1 進め、F(x, y＋1) ≥ x なら x も 1 戻す。y ≥ x の後（x が主）は x を
    // 1 戻し、F(x−1, y) ＜ −y なら y も 1 進める（|F| の小さい方。等しくなることはない。r＝1〜8191 で
    // 一般の追跡と同じ数になることを確かめた）。
    reg q_run = 1'b0, q_done = 1'b0;
    reg [15:0] qx = 0, qy = 0;
    reg signed [19:0] qf = 0;
    reg [15:0] qc = 0;
    wire q_xmaj = qy >= qx;
    wire signed [19:0] qx2 = {3'd0, qx, 1'b0};
    wire signed [19:0] qy2 = {3'd0, qy, 1'b0};
    wire signed [19:0] q_fb = q_xmaj ? qf - qx2 + 20'sd1 : qf + qy2 + 20'sd1;
    wire q_both = q_xmaj ? q_fb < -$signed({4'd0, qy}) : q_fb >= $signed({4'd0, qx});

    // ELPS：b·x²＋a·y²＝b·dX²。追跡 conic_tr を 2 つ、描く点（et）と数える点（ec）に使う
    reg [15:0] e_kx = 0, e_ky = 0;
    reg [31:0] e_kr = 0;             // b·dX
    reg is_elps = 1'b0;              // cmd が C_ELPS（EXT）
    wire e_init = sq == SQ_EXEC2 && is_elps;
    wire [15:0] et_u, et_v, ec_u, ec_v;
    wire [1:0] et_q, ec_q;
    reg e_close = 1'b0;              // 次の点で 1 周が終わる
    reg ec_run = 1'b0;
    reg [2:0] ec_w = 0;              // 数え終わるのを SQ_CYCLE で待った周期
    reg [17:0] ec_n = 0;             // 数えた点
    reg [20:0] ec_2d = 0;            // 2d（数え終わってから）
    reg [20:0] ec_lb = 0;            // 数え終わる前の 2d の下限
    wire ec_u0 = ec_u == 0, et_u0 = et_u == 0;
    wire ec_end = ec_v == 0 || ec_q == 2'd3 || (ec_q == 2'd1 && ec_v == p2);
    generate if (EXT != 0) begin : g_elps
        conic_tr et (.clk(clk), .init(e_init), .step(gm == G_ELPS && gph == 2'd0),
                     .turn(gm == G_ELPS && gph == 2'd1 && et_u0),
                     .r(p2), .kr(e_kr), .kx(e_kx), .ky(e_ky), .u(et_u), .v(et_v), .q(et_q));
        conic_tr ec (.clk(clk), .init(e_init), .step(ec_run && !ec_u0), .turn(ec_run && ec_u0),
                     .r(p2), .kr(e_kr), .kx(e_kx), .ky(e_ky), .u(ec_u), .v(ec_v), .q(ec_q));
    end else begin : g_no_elps
        assign et_u = 0; assign et_v = 0; assign et_q = 0;
        assign ec_u = 0; assign ec_v = 0; assign ec_q = 0;
    end endgenerate
    // 象限 0〜3 で (x, y)＝(u, v)、(−v, u)、(−u, −v)、(v, −u)。時計回りは y の符号を逆に
    wire [15:0] et_x = et_q[0] ? et_v : et_u;
    wire [15:0] et_y = et_q[0] ? et_u : et_v;
    wire et_xn = et_q[1] ^ et_q[0];
    wire et_yn = et_q[1] ^ !ccw;
    // 2d：CRCL は 4 分の 1 周の 8 倍
    wire [20:0] q_2d = is_elps ? ec_2d : {2'd0, qc, 3'b000};

    // 段 0：今の点の座標
    reg signed [15:0] gx, gy;
    always @* begin
        gx = 0; gy = 0;
        case (gm)
            G_LINE: begin gx = lx; gy = ly; end
            G_RECT: begin gx = rcx; gy = rcy; end
            G_CIRC: begin gx = ccx + cqx; gy = ccy + cqy; end
            G_ELPS: if (EXT != 0) begin
                gx = ccx + (et_x ^ {16{et_xn}}) + {15'd0, et_xn};
                gy = ccy + (et_y ^ {16{et_yn}}) + {15'd0, et_yn};
            end
            default: ;
        endcase
    end
    reg signed [15:0] pgx = 0, pgy = 0;
    reg p_rowfirst = 1'b0, p_rowlast = 1'b0, p_lastlr = 1'b0;

    // 段 1：領域、色とパターンの指、番地の部品（bit＝dpd＋x·bpp、語＝ORG＋⌊bit/16⌋−y·MW。VRAM は 64K 語
    // なので下位 16 bit で足りる）
    wire in_win = pgx >= xmin && pgx <= xmax && pgy >= ymin && pgy <= ymax;
    wire [3:0] e_ppx = (gm == G_RECT && p_rowfirst) ? sv_ppx : ppx;
    wire [3:0] e_pzcx = (gm == G_RECT && p_rowfirst) ? sv_pzcx : pzcx;
    wire [15:0] prow = pattern[ppy];
    wire pbit = prow[e_ppx];
    reg [15:0] colv;
    reg colok;
    always @* begin
        case (op[4:3])
            2'd3: begin colv = pattern[{ppy[1:0], e_ppx[1:0]}]; colok = 1'b1; end
            2'd0: begin colv = pbit ? cl1 : cl0; colok = 1'b1; end
            2'd1: begin colv = cl1; colok = pbit; end
            default: begin colv = cl0; colok = !pbit; end
        endcase
    end
    wire [3:0] dpd = org_dpd & ~((4'd1 << lg) - 4'd1);
    wire [20:0] xbits = {{5{pgx[15]}}, pgx} << lg;
    wire [20:0] bitpos = xbits + {17'd0, dpd};
    wire [3:0] p_shift = bitpos[3:0];
    wire [15:0] p_mask = (lg == 3'd4) ? 16'hFFFF : ((16'd1 << (5'd1 << lg)) - 16'd1) << p_shift;
    reg r_inwin = 1'b0, r_colok = 1'b0;
    reg [15:0] r_colv = 0, r_mask = 0, r_word = 0, r_ymw = 0;

    // 段 2：領域の判定（AREA＝op[7:5]）、番地、パターンの指の進め
    wire [2:0] amode = op[7:5];
    wire a_hit = amode[1:0] != 2'd0 && (amode[2] ? r_inwin : !r_inwin);
    // DOT は 1 点だけなので、止まる判定でも描かない点と同じに過ごす（エミュレータの Cmd::Dot）
    wire a_stop = a_hit && amode[1:0] == 2'd1 && cmd != C_DOT;
    wire a_skip = a_hit && (amode[1:0] != 2'd1 || cmd == C_DOT);
    wire a_ard = a_hit && amode[0];
    wire [15:0] p_addr = org[15:0] + r_word - r_ymw;
    wire g_last = (gm == G_CIRC) ? c_close : (EXT != 0 && gm == G_ELPS) ? e_close : p_lastlr;
    wire [3:0] nx_ppx = (e_pzcx >= pzx) ? ((e_ppx == pex) ? psx : e_ppx + 4'd1) : e_ppx;
    wire [3:0] nx_pzcx = (e_pzcx >= pzx) ? 4'd0 : e_pzcx + 4'd1;
    wire [3:0] ny_ppy = (pzcy >= pzy) ? ((ppy == pey) ? psy : ppy + 4'd1) : ppy;
    wire [3:0] ny_pzcy = (pzcy >= pzy) ? 4'd0 : pzcy + 4'd1;

    // ---------------------------------------------------------------- 点・語の列（2 つ）
    // 1 つの項は、点（rmw＝1：語を読んで点を合わせて書く。2 つのメモリサイクル）、語の書込み（rmw＝0）、語の
    // 読出し（ro＝1：読んだ値を sv に置く。1 つのメモリサイクル）、描かない点（id＝1：バスを使わず空きも待たない
    // 2 つのサイクル。DR-238）のどれか。s＝1 の書込みは、値を sv から取る
    reg oq_v0 = 1'b0, oq_v1 = 1'b0;
    reg oq_rmw0 = 1'b0, oq_rmw1 = 1'b0, oq_ro0 = 1'b0, oq_ro1 = 1'b0, oq_s0 = 1'b0, oq_s1 = 1'b0;
    reg oq_i0 = 1'b0, oq_i1 = 1'b0;
    reg oq_q0 = 1'b0, oq_q1 = 1'b0;  // 読んだ値を読出し FIFO に入れる（DRD。ro と一緒）
    reg dr_filled = 1'b0;            // 先頭の DRD の項の値を FIFO に入れた
    reg [15:0] oq_a0 = 0, oq_a1 = 0, oq_m0 = 0, oq_m1 = 0, oq_d0 = 0, oq_d1 = 0;
    reg [2:0] oq_o0 = 0, oq_o1 = 0;
    reg oq_push, oq_pop, oq_prmw, oq_pro, oq_ps, oq_pid, oq_pq;
    reg [15:0] oq_pa, oq_pm, oq_pd;
    reg [2:0] oq_po;
    reg [15:0] sv = 0;               // CPY・SCPY の元の語

    // 読んだ語に点を合わせる（OPM）。SCPY は sv を MASK で切って、OPM の 0〜3（置換・OR・AND・EOR）で合わせる
    reg [15:0] rd_data = 0;
    reg rd_valid = 1'b0;             // 列の先頭の項の語の値が rd_data にある
    // 先頭の項の語の値が、まだ rd_data に移していなくても、最後に書いた語か読んだ語の置き場にあれば、その周期に
    // 使う（移すのと同じ値。移す 1 周期を待つと、行の頭で生成に周期を使った tick の次の tick に読出しが間に
    // 合わないことがある。DR-242）。EXT＝0（20K の組立て）では置かない：LUT 約 800、MUX 約 500 を食って 20K の
    // 配置が通らなくなり、止まりが出たのは CPY・SCPY・APLL を含む描画だった（DR-245）
    wire lw_hit0, rb_hit0, ar_hit0;
    wire have0 = rd_valid || (EXT != 0 && (lw_hit0 || rb_hit0 || ar_hit0));
    wire [15:0] rd_eff;
    wire [15:0] pv = rd_eff & oq_m0;
    wire [15:0] cv = oq_s0 ? (sv & oq_m0) : oq_d0;
    wire [15:0] cmpv = ccmp & oq_m0;
    reg [15:0] vv;
    always @* begin
        case (oq_o0)
            3'd0: vv = cv;
            3'd1: vv = pv | cv;
            3'd2: vv = pv & cv;
            3'd3: vv = pv ^ cv;
            3'd4: vv = (pv == cmpv) ? cv : pv;
            3'd5: vv = (pv != cmpv) ? cv : pv;
            3'd6: vv = (pv < cv) ? cv : pv;
            default: vv = (pv > cv) ? cv : pv;
        endcase
    end
    wire [15:0] w_merge = oq_rmw0 ? ((rd_eff & ~oq_m0) | vv) : oq_s0 ? sv : oq_d0;

    // ---------------------------------------------------------------- メモリの頼み
    // 書込みの列（8 つ）と、点の語の読出し 1 つ。読出しを先に出す。VRAM に書くのは描画だけなので、読む語が
    // 最後に書いた語なら、その値をそのまま使う（SDRAM を読まない）。列の中のもっと前の書込みと同じ語なら、
    // その書込みが済むまで読出しを待つ。どちらでもなければ、列の書込みより先に読んでも同じ値になる。
    reg [15:0] mq_a [0:7];
    reg [15:0] mq_d [0:7];
    reg [2:0] mq_rd = 0, mq_wr = 0;
    reg [3:0] mq_n = 0;
    reg epoch = 1'b0;
    wire mq_full = mq_n >= 4'd7;     // 1 つは余して、同じ周期の答えを待たずに積めるように
    reg mq_push, mq_pwe;
    reg [15:0] mq_pa, mq_pd;
    reg rq_v = 1'b0, rq_ep = 1'b0;   // 出していない読出し
    reg [15:0] rq_a = 0;
    reg lw_v = 1'b0;                 // 最後に書いた語
    reg [15:0] lw_a = 0, lw_d = 0;
    // 出している頼み（m_ack まで変えない）：0 なし、1 読出し、2 書込み。pr が 0 の周期は、次に出すもの（読出しが
    // 先）をそのまま見せ、同じ縁で pr に取る。答えの次の周期にも頼みが切れないので、表示の先読みが、前に積んだ
    // 書込みを追い越さない
    reg [1:0] pr = 0;
    reg pr_ep = 1'b0;
    reg [15:0] pr_a = 0, pr_d = 0;
    wire sel_rd = rq_v;
    wire sel_wr = !rq_v && mq_n != 0;
    assign m_req = pr != 0 || sel_rd || sel_wr;
    assign m_we = pr != 0 ? pr == 2'd2 : sel_wr;
    assign m_addr = pr != 0 ? pr_a : sel_rd ? rq_a : mq_a[mq_rd];
    assign m_wdata = pr != 0 ? pr_d : mq_d[mq_rd];
    // 読んだ語の置き場（1 つ）。読出しの答えか、最後に書いた語の値を入れる。同じ語への書込みで消す
    reg rb_v = 1'b0;
    reg [15:0] rb_a = 0, rb_d = 0;
    // 列の中の書込みに、先頭の点（0）と次の点（1）の語と同じ番地があるか（出している書込みも、答えまでは
    // 列に残る）
    reg wq_hit0, wq_hit1;
    reg wq_hitp;                     // 列に入れる項の語（oq_pa）と同じ番地の書込みが列にある（下の always で決める）
    integer wi, wj;
    always @* begin
        wq_hit0 = 1'b0; wq_hit1 = 1'b0; pq_hit = 1'b0;
        for (wi = 0; wi < 8; wi = wi + 1)
            if ({1'b0, (wi[2:0] - mq_rd) & 3'd7} < mq_n) begin
                if (mq_a[wi] == oq_a0) wq_hit0 = 1'b1;
                if (mq_a[wi] == oq_a1) wq_hit1 = 1'b1;
                if (mq_a[wi] == pq_addr) pq_hit = 1'b1;
            end
    end
    // その語の読出しを頼んである
    wire rd_on0 = (rq_v && rq_a == oq_a0) || (pr == 2'd1 && pr_a == oq_a0);
    wire rd_on1 = (rq_v && rq_a == oq_a1) || (pr == 2'd1 && pr_a == oq_a1);
    wire head_need = oq_v0 && (oq_rmw0 || oq_ro0) && !rd_valid;
    assign lw_hit0 = lw_v && lw_a == oq_a0;
    assign rb_hit0 = rb_v && rb_a == oq_a0;
    assign ar_hit0 = m_ack && pr == 2'd1 && pr_ep == epoch && pr_a == oq_a0;   // 読出しの答えがこの周期に来た
    assign rd_eff = (rd_valid || EXT == 0) ? rd_data : lw_hit0 ? lw_d : rb_hit0 ? rb_d : m_rdata;

    // ---------------------------------------------------------------- 実行の値
    // SQ_EXEC で差を取り、SQ_EXEC2 で絶対値と大きさを、SQ_EXEC3 で面積を出す（1 周期の道を短くする）
    // 相対のコマンドの差は、パラメータそのもの（下位 16 bit）と、足して 16 bit で回り込んだかで決まる符号
    wire is_rel = EXT != 0 && op[10] && (cmd == C_AMOVE || cmd == C_ALINE || cmd == C_ARCT || cmd == C_AFRCT ||
                                         (cmd == C_APLL && pl_seg));
    wire [15:0] rl_x = cpx + p0;
    wire [15:0] rl_y = cpy + p1;
    wire signed [16:0] ldx = is_rel ? {p0[15] ^ (cpx[15] == p0[15] && rl_x[15] != p0[15]), p0}
                                    : $signed({p0[15], p0}) - $signed({cpx[15], cpx});
    wire signed [16:0] ldy = is_rel ? {p1[15] ^ (cpy[15] == p1[15] && rl_y[15] != p1[15]), p1}
                                    : $signed({p1[15], p1}) - $signed({cpy[15], cpy});
    reg signed [16:0] e_ldx = 0, e_ldy = 0;
    wire [16:0] adx = (e_ldx[16] ? 17'd0 : e_ldx) - (e_ldx[16] ? e_ldx : 17'd0);    // 絶対値（cstep1 と同じ理由の形）
    wire [16:0] ady = (e_ldy[16] ? 17'd0 : e_ldy) - (e_ldy[16] ? e_ldy : 17'd0);
    wire e_len0 = e_ldx == 0 && e_ldy == 0;
    wire e_xmaj = adx >= ady;
    wire [16:0] lmax = e_xmaj ? adx : ady;
    // CLR・DWT・CPY の矩形：AX、AY（CLR は p1・p2、DWT は p0・p1、CPY・SCPY は p2・p3）
    wire is_cpy = cmd == C_CPY || cmd == C_SCPY;
    wire [15:0] w_ax = (cmd == C_CLR) ? p1 : is_cpy ? p2 : p0;
    wire [15:0] w_ay = (cmd == C_CLR) ? p2 : is_cpy ? p3 : p1;
    // 絶対値＋1：負なら 1−v、ほかは v−(−1)
    wire [16:0] w_w = (w_ax[15] ? 17'd1 : {1'b0, w_ax}) - {1'b1, w_ax | {16{!w_ax[15]}}};
    wire [16:0] w_h = (w_ay[15] ? 17'd1 : {1'b0, w_ay}) - {1'b1, w_ay | {16{!w_ay[15]}}};
    // w_h×10 を 1 周期前に作っておく（SQ_PRIME の cost の和で使う。p0〜p3・cmd は SQ_START でしか変わらないので、
    // SQ_EXEC3 から SQ_PRIME の間は同じ値。138K の Gowin で 48 MHz に間に合わせるため。DR-250）
    reg [20:0] w_h10 = 0;
    always @(posedge clk) w_h10 <= {1'b0, w_h, 3'b000} + {3'b000, w_h, 1'b0};
    // CPY・SCPY の差：元は AX・AY の向き（+Y は画面の上で −MW）、先は DSD（bit 1 が X−、bit 0 が Y−）
    wire [19:0] c_mw = {8'd0, mw_rwp};
    wire [19:0] c_sx = w_ax[15] ? 20'hFFFFF : 20'd1;
    wire [19:0] c_sy = (w_ay[15] ? c_mw : 20'd0) - (w_ay[15] ? 20'd0 : c_mw);
    wire [19:0] c_dx = op[9] ? 20'hFFFFF : 20'd1;
    wire [19:0] c_dy = (op[8] ? c_mw : 20'd0) - (op[8] ? 20'd0 : c_mw);
    reg [33:0] prod = 0;                            // CLR の語の数、AFRCT の点の数
    reg [17:0] rc_h = 0;                            // ARCT の点の数の半分
    wire pcost6 = op[2];                            // OPM≥4 なら点ごとに 6
    wire [39:0] cred = {39'd0, credit};

    // この tick のメモリサイクルの前の待ち
    reg gap_now, cmp_unknown;
    always @* begin
        cmp_unknown = 1'b0;
        if (!sym) gap_now = dd >= n_tot;
        else if (ca >= 2) gap_now = 1'b1;
        else if (q_done) gap_now = cb >= {19'd0, q_2d};             // ca＝0：cb ≥ 2d
        else begin
            gap_now = 1'b0;
            cmp_unknown = cb >= {19'd0, is_elps ? ec_lb : {2'd0, qc, 3'b000}};
        end
    end

    reg ops_after;
    reg [6:0] busy_after;
    assign dbg = {1'b0, sq, 1'b0, ex, wf_n, gm, ops_active};

    always @(posedge clk) begin
        set_ced <= 1'b0; clr_ced <= 1'b0; set_ard <= 1'b0; set_cer <= 1'b0;
        mirror_we <= 1'b0;
        rf_push <= 1'b0; rf_fill <= 1'b0; dma_set <= 1'b0;
        oq_push = 1'b0; oq_pop = 1'b0;
        oq_prmw = 1'b0; oq_pro = 1'b0; oq_ps = 1'b0; oq_pid = 1'b0; oq_pq = 1'b0;
        oq_pa = 0; oq_pm = 0; oq_pd = 0; oq_po = 0;
        mq_push = 1'b0; mq_pwe = 1'b0; mq_pa = oq_a0; mq_pd = w_merge;

        // ---- 4 分の 1 周の数え
        if (q_run) begin
            if (qx == 0) begin
                q_run <= 1'b0;
                q_done <= 1'b1;
            end else begin
                qc <= qc + 16'd1;
                if (q_xmaj) begin
                    qx <= qx - 16'd1;
                    if (q_both) begin qy <= qy + 16'd1; qf <= q_fb + qy2 + 20'sd1; end
                    else qf <= q_fb;
                end else begin
                    qy <= qy + 16'd1;
                    if (q_both) begin qx <= qx - 16'd1; qf <= q_fb - qx2 + 20'sd1; end
                    else qf <= q_fb;
                end
            end
        end

        // ---- ELPS の点の数え：半周で (−dX,0) に来れば、残りの半周も同じ数（点対称）。来なければ 1 周を数える
        if (EXT != 0) begin
            e_kr <= p1 * p2;
            e_kx <= p1; e_ky <= p0;
            if (gph == 2'd1) e_close <= et_u0 && (et_q == 2'd3 || et_v == 0);
            // 下限：半周の残りは、今の象限で u、手前の象限ならさらに dX 点より少なくない
            ec_lb <= ec_q[1] ? {2'd0, ec_n, 1'b0} :
                     {1'b0, ec_n + {2'd0, ec_u} + (ec_q[0] ? 18'd0 : {2'd0, p2}), 2'b00};
            if (e_init) ec_n <= 0;
            else if (ec_run) begin
                if (!ec_u0) ec_n <= ec_n + 18'd1;
                else if (ec_end) begin
                    ec_run <= 1'b0;
                    q_done <= 1'b1;
                    ec_2d <= ec_q[1] || ec_v == 0 ? {2'd0, ec_n, 1'b0} : {1'b0, ec_n, 2'b00};
                end
            end
        end

        // ---- 点の生成
        if (gm == G_CLR) begin
            if (!oq_v1) begin
                oq_push = 1'b1; oq_prmw = 1'b0; oq_pa = rw_cur[15:0]; oq_pd = clr_data;
                if (rw_last) begin
                    gm <= G_NONE; gen_done <= 1'b1;
                    rwp <= rw_next_row;
                end else if (rw_rowend) begin
                    rw_i <= 0; rw_j <= rw_j + 17'd1; rw_row <= rw_next_row; rw_cur <= rw_next_row;
                end else begin
                    rw_i <= rw_i + 17'd1; rw_cur <= rw_neg ? rw_cur - 20'd1 : rw_cur + 20'd1;
                end
            end
        end else if (EXT != 0 && gm == G_COPY) begin
            if (!oq_v1) begin
                if (!cp_ph) begin
                    // 元の語を読む
                    oq_push = 1'b1; oq_pro = 1'b1; oq_pa = cs_cur[15:0];
                    cp_ph <= 1'b1;
                end else begin
                    // 先の語に書く（SCPY は先の語を読み、MASK と MM で合わせる）
                    oq_push = 1'b1; oq_ps = 1'b1; oq_pa = cd_cur[15:0];
                    oq_prmw = cmd == C_SCPY; oq_pm = (cmd == C_SCPY) ? mask : 16'hFFFF; oq_po = {1'b0, op[1:0]};
                    cp_ph <= 1'b0;
                    if (rw_last) begin
                        gm <= G_NONE; gen_done <= 1'b1;
                        rwp <= cd_next_row;      // RWPe：開始の位置から 2 番目の走査の向きへ 1 つ先
                    end else if (rw_rowend) begin
                        rw_i <= 0; rw_j <= rw_j + 17'd1;
                        cs_row <= cs_next_row; cs_cur <= cs_next_row;
                        cd_row <= cd_next_row; cd_cur <= cd_next_row;
                    end else begin
                        rw_i <= rw_i + 17'd1;
                        cs_cur <= cs_cur + cs_in; cd_cur <= cd_cur + cd_in;
                    end
                end
            end
        end else if (gm != G_NONE) begin
            case (gph)
                2'd0: begin
                    pgx <= gx; pgy <= gy;
                    p_rowfirst <= gm == G_RECT && ri == 0;
                    p_rowlast <= gm == G_RECT && ri == rww - 17'd1;
                    p_lastlr <= (gm == G_LINE) ? lk == ll - 17'd1 :
                                (gm == G_RECT) ? (ri == rww - 17'd1 && rj == rhh - 17'd1) : 1'b0;
                    c1g <= cstep1(cqx, cqy, cf1, cf2, ccw);
                    gph <= 2'd1;
                end
                2'd1: begin
                    r_inwin <= in_win;
                    r_colv <= colv & p_mask;
                    r_colok <= colok;
                    r_mask <= p_mask;
                    r_word <= bitpos[19:4];
                    r_ymw <= pgy * {4'd0, mw_org};
                    cn_r <= cstep2(cqx, cqy, c1g);
                    gph <= 2'd2;
                end
                default: if (!oq_v1) begin
                    gph <= 2'd0;
                    if (!a_stop) begin
                        // 描かない点（AREA で飛ばす、COL で色がない）も、同じ長さのサイクルを積む（DR-238）
                        oq_push = 1'b1; oq_pa = p_addr; oq_pm = r_mask; oq_pd = r_colv; oq_po = op[2:0];
                        if (a_skip || !r_colok) oq_pid = 1'b1;
                        else oq_prmw = 1'b1;
                    end
                    if (a_ard) set_ard <= 1'b1;
                    if (a_stop) begin
                        cpx <= pgx; cpy <= pgy;
                        gm <= G_NONE; gen_done <= 1'b1;
                        if (cmd == C_APLL) pl_stop <= 1'b1;   // 残りの頂点は読み捨てる
                        if (gm == G_RECT) begin ppx <= sv_ppx; pzcx <= sv_pzcx; end
                    end else begin
                        // パターンの指
                        if (gm == G_RECT && g_last) begin
                            ppx <= sv_ppx; pzcx <= sv_pzcx;
                        end else begin
                            ppx <= nx_ppx; pzcx <= nx_pzcx;
                        end
                        if (gm == G_RECT && p_rowlast) begin ppy <= ny_ppy; pzcy <= ny_pzcy; end
                        // 次の点
                        case (gm)
                            G_LINE: begin
                                if (g_last && !rc_more) begin
                                    gm <= G_NONE; gen_done <= 1'b1;
                                    cpx <= lx1; cpy <= ly1;
                                end
                                lk <= lk + 17'd1;
                                if (lxmaj) begin
                                    if (lerr > 0) begin
                                        ly <= ly + lsy;
                                        lerr <= lerr - {2'b0, ladx, 1'b0} + {2'b0, lady, 1'b0};
                                    end else lerr <= lerr + {2'b0, lady, 1'b0};
                                    lx <= lx + lsx;
                                end else begin
                                    if (lerr > 0) begin
                                        lx <= lx + lsx;
                                        lerr <= lerr - {2'b0, lady, 1'b0} + {2'b0, ladx, 1'b0};
                                    end else lerr <= lerr + {2'b0, ladx, 1'b0};
                                    ly <= ly + lsy;
                                end
                                if (g_last && rc_more) begin
                                    // ARCT の次の辺：角（この点の 1 つ先）から
                                    rs <= rs_n; lk <= 0; lxmaj <= !rs_n[0];
                                    ll <= rs_n[0] ? lady : ladx;
                                    lsx <= rs_n[0] ? 16'd0 : (rsxn ^ rs_n[1]) ? 16'hFFFF : 16'd1;
                                    lsy <= !rs_n[0] ? 16'd0 : (rsyn ^ rs_n[1]) ? 16'hFFFF : 16'd1;
                                end
                            end
                            G_RECT: begin
                                if (g_last) begin
                                    gm <= G_NONE; gen_done <= 1'b1;
                                    cpx <= rx0; cpy <= rsyn ? ry1 - 16'sd1 : ry1 + 16'sd1;
                                end else if (p_rowlast) begin
                                    ri <= 0; rj <= rj + 17'd1; rcx <= rx0;
                                    rcy <= rsyn ? rcy - 16'sd1 : rcy + 16'sd1;
                                end else begin
                                    ri <= ri + 17'd1; rcx <= rsxn ? rcx - 16'sd1 : rcx + 16'sd1;
                                end
                            end
                            G_CIRC: begin
                                if (g_last) begin
                                    gm <= G_NONE; gen_done <= 1'b1;
                                end
                                cqx <= cn_r[51:36]; cqy <= cn_r[35:20];
                                cf1 <= cn_r[19:0] + 20'd1; cf2 <= cn_r[19:0] + 20'd2;
                            end
                            G_ELPS: if (EXT != 0 && g_last) begin
                                gm <= G_NONE; gen_done <= 1'b1;
                            end
                            default: ;
                        endcase
                    end
                end
            endcase
        end

        // ---- tick の段階
        if (ov && run && sq != SQ_WAIT) stalls <= stalls + 16'd1;    // 1 tick の中で済まなかった
        case (sq)
            SQ_WAIT: begin
                if (sym && q_done) begin
                    // d が分かった：D を数に直す
                    sym <= 1'b0;
                    n_tot <= {19'd0, q_2d};
                    spare <= {18'd0, q_2d, 1'b0} + (is_elps ? {19'd0, q_2d} : 40'd0) + {32'd0, sb};
                    case (ca)
                        4'sd6: dd <= cb + {18'd0, q_2d, 1'b0} + {19'd0, q_2d};
                        4'sd4: dd <= cb + {18'd0, q_2d, 1'b0};
                        4'sd2: dd <= cb + {19'd0, q_2d};
                        4'sd0: dd <= cb;
                        default: dd <= cb - {19'd0, q_2d};
                    endcase
                end
                if (ov && run) begin
                    free_t <= free;
                    avail <= wf_n;
                    if (!ops_active && busy == 0 && (ex != EX_IDLE || wf_n != 0)) sq <= SQ_START;
                    else sq <= SQ_CYCLE;
                end
            end
            SQ_START: begin
                sq <= SQ_CYCLE;
                case (ex)
                    EX_IDLE: begin
                        op <= wf_q0;
                        cmd_r <= q_cmd;
                        is_elps <= EXT != 0 && q_cmd == C_ELPS;
                        clr_ced <= 1'b1;
                        cmds <= cmds + 16'd1;
                        credit <= 1'b0;
                        pl_seg <= 1'b0;
                        if (q_cmd == C_BAD) begin
                            set_cer <= 1'b1; ex <= EX_ERROR; busy <= 7'd1;
                        end else begin
                            need <= q_need;
                            got <= k_idle;
                            if (k_idle >= 3'd1) p0 <= wf_q1;
                            if (k_idle >= 3'd2) p1 <= wf_q2;
                            if (k_idle >= 3'd3) p2 <= wf_q3;
                            if (EXT != 0 && k_idle == 3'd4) p3 <= wf_q4;
                            if (k_idle == q_need) sq <= SQ_EXEC;
                            else begin
                                ex <= EX_PARAMS; credit <= 1'b1; busy <= 7'd1;
                            end
                        end
                    end
                    EX_PARAMS: begin
                        // 取った語を p[got] から順に置く
                        case (got)
                            3'd0: begin
                                if (k_par >= 3'd1) p0 <= wf_q0;
                                if (k_par >= 3'd2) p1 <= wf_q1;
                                if (k_par >= 3'd3) p2 <= wf_q2;
                                if (EXT != 0 && k_par == 3'd4) p3 <= wf_q3;
                            end
                            3'd1: begin
                                if (k_par >= 3'd1) p1 <= wf_q0;
                                if (k_par >= 3'd2) p2 <= wf_q1;
                                if (EXT != 0 && k_par >= 3'd3) p3 <= wf_q2;
                            end
                            3'd2: begin
                                if (k_par >= 3'd1) p2 <= wf_q0;
                                if (EXT != 0 && k_par >= 3'd2) p3 <= wf_q1;
                            end
                            default: if (EXT != 0 && k_par >= 3'd1) p3 <= wf_q0;
                        endcase
                        got <= got + k_par;
                        if (got + k_par == need) sq <= SQ_EXEC;
                        else begin
                            credit <= 1'b1; busy <= 7'd1;
                        end
                    end
                    EX_POLY: if (EXT != 0) begin
                        // 頂点の X と Y がそろうまで待つ。X だけなら先に取っておく（エミュレータの poly と同じ）
                        credit <= 1'b0;
                        if (pl_hx ? avail == 0 : avail < 4'd2) begin
                            if (!pl_hx && avail == 4'd1) begin pl_x <= wf_q0; pl_hx <= 1'b1; end
                            busy <= 7'd1;
                        end else begin
                            p0 <= pl_hx ? pl_x : wf_q0;
                            p1 <= pl_hx ? wf_q0 : wf_q1;
                            pl_hx <= 1'b0;
                            pl_left <= pl_left - 16'd1;
                            if (pl_stop) begin
                                // 止まった後の頂点は読み捨てる（1 サイクル）
                                busy <= 7'd1;
                                if (pl_left == 16'd1) ex <= EX_DONE;
                            end else begin
                                pl_seg <= 1'b1;
                                sq <= SQ_EXEC;
                            end
                        end
                    end
                    EX_WPTN: begin
                        if (avail == 0) busy <= 7'd1;
                        else begin
                            pattern[wp_addr] <= wf_q0;
                            wp_addr <= wp_addr + 4'd1;
                            wp_left <= wp_left - 16'd1;
                            if (wp_left == 16'd1) ex <= EX_DONE;
                            busy <= 7'd4;
                        end
                    end
                    EX_XFER: begin
                        // DRD は読出し FIFO が満杯なら、DWT・DMOD は書込み FIFO が空なら 1 サイクル待つ
                        if ((cmd == C_DRD) ? rf_n >= 4'd8 : avail == 0) busy <= 7'd1;
                        else begin
                            oq_push = 1'b1; oq_pa = rw_cur[15:0];
                            gen_done <= 1'b1;
                            ops_active <= 1'b1;
                            sym <= 1'b0;
                            if (cmd == C_DRD) begin
                                // 1 語を読む段階：cost＝4（＋8 語ごとに 12、行の終わりに 8）、メモリサイクル 1
                                oq_pro = 1'b1; oq_pq = 1'b1;
                                rf_push <= 1'b1;
                                n_tot <= 40'd1;
                                spare <= 40'd2 + ((rw_k[2:0] == 0) ? 40'd12 : 40'd0) + (rw_rowend ? 40'd8 : 40'd0);
                                dd <= 40'd2 + ((rw_k[2:0] == 0) ? 40'd12 : 40'd0) + (rw_rowend ? 40'd8 : 40'd0);
                            end else if (cmd == C_DMOD) begin
                                // 1 語を合わせる段階：cost は DWT と同じ、メモリサイクル 2（読んで、MASK と MM で
                                // 合わせて書く。エミュレータの modify）
                                oq_prmw = 1'b1; oq_pm = mask; oq_pd = wf_q0 & mask; oq_po = {1'b0, op[1:0]};
                                n_tot <= 40'd2;
                                spare <= ((rw_k[2:0] == 0) ? 40'd16 : 40'd0) + (rw_rowend ? 40'd8 : 40'd0);
                                dd <= ((rw_k[2:0] == 0) ? 40'd16 : 40'd0) + (rw_rowend ? 40'd8 : 40'd0);
                            end else begin
                                // 1 語を書く段階：cost＝4（＋8 語ごとに 16、行の終わりに 8）、メモリサイクル 1
                                oq_prmw = 1'b0; oq_pd = wf_q0;
                                n_tot <= 40'd1;
                                spare <= 40'd2 + ((rw_k[2:0] == 0) ? 40'd16 : 40'd0) + (rw_rowend ? 40'd8 : 40'd0);
                                dd <= 40'd2 + ((rw_k[2:0] == 0) ? 40'd16 : 40'd0) + (rw_rowend ? 40'd8 : 40'd0);
                            end
                            rw_k <= rw_k + 32'd1;
                            if (rw_last) begin
                                rwp <= rw_next_row;
                                ex <= (cmd == C_DRD && !ccr[13]) ? EX_HANG : EX_DONE;
                            end else if (rw_rowend) begin
                                rw_i <= 0; rw_j <= rw_j + 17'd1; rw_row <= rw_next_row; rw_cur <= rw_next_row;
                            end else begin
                                rw_i <= rw_i + 17'd1; rw_cur <= rw_neg ? rw_cur - 20'd1 : rw_cur + 20'd1;
                            end
                        end
                    end
                    EX_DONE: begin
                        set_ced <= 1'b1; ex <= EX_IDLE; busy <= 7'd1;
                    end
                    default: busy <= 7'd1;     // EX_ERROR
                endcase
            end
            SQ_EXEC: begin
                sq <= SQ_EXEC2;
                ex <= EX_DONE;
                e_ldx <= ldx;
                e_ldy <= ldy;
                if (is_rel) begin p0 <= rl_x; p1 <= rl_y; end
                case (cmd)
                    C_ORG: begin
                        org_dn <= p0[15:14];
                        org <= {p0[7:0], p1[15:4]};
                        org_dpd <= p1[3:0];
                        cpx <= 0; cpy <= 0;
                        busy <= 7'd8 - {6'd0, credit};
                    end
                    C_WPR: begin
                        case (op[4:0])
                            5'h00: cl0 <= p0;
                            5'h01: cl1 <= p0;
                            5'h02: ccmp <= p0;
                            5'h03: edg <= p0;
                            5'h04: mask <= p0;
                            5'h05: begin ppy <= p0[15:12]; pzcy <= p0[11:8]; ppx <= p0[7:4]; pzcx <= p0[3:0]; end
                            5'h06: begin psy <= p0[15:12]; psx <= p0[7:4]; end
                            5'h07: begin pey <= p0[15:12]; pzy <= p0[11:8]; pex <= p0[7:4]; pzx <= p0[3:0]; end
                            5'h08: xmin <= p0;
                            5'h09: ymin <= p0;
                            5'h0A: xmax <= p0;
                            5'h0B: ymax <= p0;
                            5'h0C: begin rwp_dn <= p0[15:14]; rwp[19:12] <= p0[7:0]; end
                            5'h0D: rwp[11:0] <= p0[15:4];
                            default: ;
                        endcase
                        busy <= 7'd6 - {6'd0, credit};
                    end
                    C_WPTN: begin
                        if (p0 != 0) begin ex <= EX_WPTN; wp_addr <= op[3:0]; wp_left <= p0; end
                        busy <= 7'd8 - {6'd0, credit};
                    end
                    C_AMOVE: begin
                        cpx <= is_rel ? rl_x : p0; cpy <= is_rel ? rl_y : p1;
                        busy <= 7'd56 - {6'd0, credit};
                    end
                    C_DWT, C_DMOD, C_DRD: begin
                        ex <= EX_XFER;
                        busy <= ((cmd == C_DRD) ? 7'd62 : 7'd34) - {6'd0, credit};
                        // データの DMA の語の数（DDM は acrtc.v が今の CCR で見る。エミュレータは実行の段階で決める）
                        dma_set <= 1'b1;
                        dma_total <= w_w * w_h;
                        dma_rd <= cmd == C_DRD;
                    end
                    C_APLL: begin
                        if (!pl_seg) begin
                            // コマンドの段階：頂点の数を取る（cost 8）
                            pl_stop <= 1'b0; pl_hx <= 1'b0; pl_left <= p0;
                            if (p0 != 0) ex <= EX_POLY;
                            busy <= 7'd8 - {6'd0, credit};
                        end else if (pl_left != 0) ex <= EX_POLY;   // 頂点の段階：線は次の周期から
                    end
                    default: ;
                endcase
            end
            SQ_EXEC2: begin
                sq <= SQ_EXEC3;
                case (cmd)
                    C_DWT, C_DMOD, C_DRD, C_CLR: begin
                        rw_cur <= rwp; rw_row <= rwp;
                        rw_step <= w_ay[15] ? {8'd0, mw_rwp} : -{8'd0, mw_rwp};
                        rw_neg <= w_ax[15];
                        rw_w <= w_w; rw_h <= w_h; rw_i <= 0; rw_j <= 0; rw_k <= 0;
                        if (cmd == C_CLR) begin
                            clr_data <= p0;
                            gm <= G_CLR; gen_done <= 1'b0;
                            ops_active <= 1'b1; sym <= 1'b0;
                        end
                    end
                    C_CPY, C_SCPY: begin
                        // S＝0 は X を先に、S＝1 は Y を先に走査する。先は DSD の bit 2 が 1 なら Y を先に
                        cs_cur <= {p0[7:0], p1[15:4]}; cs_row <= {p0[7:0], p1[15:4]};
                        cs_in <= op[11] ? c_sy : c_sx; cs_out <= op[11] ? c_sx : c_sy;
                        cd_cur <= rwp; cd_row <= rwp;
                        cd_in <= op[10] ? c_dy : c_dx; cd_out <= op[10] ? c_dx : c_dy;
                        rw_w <= op[11] ? w_h : w_w; rw_h <= op[11] ? w_w : w_h;
                        rw_i <= 0; rw_j <= 0; cp_ph <= 1'b0;
                        gm <= G_COPY; gen_done <= 1'b0;
                        ops_active <= 1'b1; sym <= 1'b0;
                    end
                    C_ALINE, C_APLL: if (cmd == C_ALINE || pl_seg) begin
                        // 線の値は、長さが 0 で使わないときも入れる（長さの判定を、値の書込みの許可の道から外す）
                        lx <= cpx; ly <= cpy; lx1 <= p0; ly1 <= p1;
                        ladx <= adx; lady <= ady; ll <= lmax; lk <= 0; lxmaj <= e_xmaj;
                        lsx <= (e_ldx == 0) ? 16'd0 : e_ldx[16] ? 16'hFFFF : 16'd1;
                        lsy <= (e_ldy == 0) ? 16'd0 : e_ldy[16] ? 16'hFFFF : 16'd1;
                        lerr <= e_xmaj ? ({2'b0, ady, 1'b0} - {3'b0, adx}) : ({2'b0, adx, 1'b0} - {3'b0, ady});
                        if (e_len0) begin
                            cpx <= p0; cpy <= p1;
                            busy <= ((cmd == C_APLL) ? 7'd16 : 7'd18) - {6'd0, credit};
                        end else begin
                            gm <= G_LINE; gen_done <= 1'b0; gph <= 2'd0;
                            ops_active <= 1'b1; sym <= 1'b0;
                        end
                    end
                    C_AFRCT: begin
                        rx0 <= cpx; rcx <= cpx; rcy <= cpy; ry1 <= p1;
                        rsxn <= e_ldx[16]; rsyn <= e_ldy[16];
                        rww <= adx + 17'd1; rhh <= ady + 17'd1; ri <= 0; rj <= 0;
                        sv_ppx <= ppx; sv_pzcx <= pzcx;
                        gm <= G_RECT; gen_done <= 1'b0; gph <= 2'd0;
                        ops_active <= 1'b1; sym <= 1'b0;
                    end
                    C_ARCT: begin
                        lx <= cpx; ly <= cpy; lx1 <= cpx; ly1 <= cpy;
                        ladx <= adx; lady <= ady; lk <= 0; lerr <= 0;
                        rsxn <= e_ldx[16]; rsyn <= e_ldy[16];
                        rs <= {1'b0, e_ldx == 0};
                        lxmaj <= e_ldx != 0;
                        ll <= (e_ldx != 0) ? adx : ady;
                        lsx <= (e_ldx == 0) ? 16'd0 : e_ldx[16] ? 16'hFFFF : 16'd1;
                        lsy <= (e_ldx != 0) ? 16'd0 : e_ldy[16] ? 16'hFFFF : 16'd1;
                        if (e_len0) busy <= 7'd54 - {6'd0, credit};
                        else begin
                            gm <= G_LINE; gen_done <= 1'b0; gph <= 2'd0;
                            ops_active <= 1'b1; sym <= 1'b0;
                        end
                    end
                    C_DOT: begin
                        // CP の 1 点。CP は動かない
                        lx <= cpx; ly <= cpy; lx1 <= cpx; ly1 <= cpy;
                        ll <= 17'd1; lk <= 0; lsx <= 0; lsy <= 0;
                        gm <= G_LINE; gen_done <= 1'b0; gph <= 2'd0;
                        ops_active <= 1'b1; sym <= 1'b0;
                    end
                    C_ELPS: begin
                        if (p0 == 0 || p1 == 0 || p2 == 0) busy <= 7'd90 - {6'd0, credit};
                        else begin
                            ccx <= cpx; ccy <= cpy;
                            ccw <= !op[8];
                            ec_run <= 1'b1; q_done <= 1'b0;
                            gm <= G_ELPS; gen_done <= 1'b0; gph <= 2'd0;
                            ops_active <= 1'b1; sym <= 1'b1;
                            ca <= 4'sd6;
                            cb <= 40'd90 - cred;
                            sb <= 8'd90 - {7'd0, credit};
                        end
                    end
                    C_CRCL: begin
                        if (p0[12:0] == 0) begin
                            busy <= 7'd66 - {6'd0, credit};
                        end else begin
                            ccx <= cpx; ccy <= cpy;
                            cqx <= {3'd0, p0[12:0]}; cqy <= 0; cf1 <= 20'd1; cf2 <= 20'd2; cr <= {3'd0, p0[12:0]};
                            ccw <= !op[8];
                            qx <= {3'd0, p0[12:0]}; qy <= 0; qf <= 0; qc <= 0;
                            q_run <= 1'b1; q_done <= 1'b0;
                            gm <= G_CIRC; gen_done <= 1'b0; gph <= 2'd0;
                            ops_active <= 1'b1; sym <= 1'b1;
                            ca <= 4'sd4;
                            cb <= 40'd66 - cred;
                            sb <= 8'd66 - {7'd0, credit};
                        end
                    end
                    default: ;
                endcase
            end
            SQ_EXEC3: begin
                sq <= SQ_PRIME;
                prod <= (cmd == C_CLR || is_cpy) ? rw_w * rw_h : rww * rhh;
                rc_h <= {1'b0, ladx} + {1'b0, lady};
            end
            SQ_PRIME: begin
                // cost を数に直し、最初の点が列に入るのを待つ
                if (ops_active) begin
                    case (cmd)
                        C_CLR: begin
                            n_tot <= {6'd0, prod};
                            spare <= {20'd0, rw_h, 3'b000} + 40'd12 - cred;
                            dd <= {20'd0, rw_h, 3'b000} + 40'd12 - cred;
                        end
                        C_ALINE, C_APLL: begin
                            // cost＝pcost·n＋18（APLL の頂点は＋16）
                            n_tot <= {22'd0, ll, 1'b0};
                            spare <= (pcost6 ? {22'd0, ll, 1'b0} : 40'd0) + ((cmd == C_APLL) ? 40'd16 : 40'd18) - cred;
                            dd <= (pcost6 ? {22'd0, ll, 1'b0} : 40'd0) + ((cmd == C_APLL) ? 40'd16 : 40'd18) - cred;
                        end
                        C_ARCT: begin
                            // cost＝pcost·n＋54、n＝2(|dx|＋|dy|)
                            n_tot <= {20'd0, rc_h, 2'b00};
                            spare <= (pcost6 ? {20'd0, rc_h, 2'b00} : 40'd0) + 40'd54 - cred;
                            dd <= (pcost6 ? {20'd0, rc_h, 2'b00} : 40'd0) + 40'd54 - cred;
                        end
                        C_DOT: begin
                            // cost＝8（点ごとの 4・6 によらない）
                            n_tot <= 40'd2;
                            spare <= 40'd4 - cred;
                            dd <= 40'd4 - cred;
                        end
                        C_CPY: begin
                            // cost＝(6x＋10)y＋12、メモリサイクルは語ごとに 2（読出し、書込み）
                            n_tot <= {5'd0, prod, 1'b0};
                            spare <= {5'd0, prod, 1'b0} + {19'd0, w_h10} + 40'd12 - cred;
                            dd <= {5'd0, prod, 1'b0} + {19'd0, w_h10} + 40'd12 - cred;
                        end
                        C_SCPY: begin
                            // メモリサイクルは語ごとに 3（元の読出し、先の読出し、書込み）
                            n_tot <= {5'd0, prod, 1'b0} + {6'd0, prod};
                            spare <= {19'd0, w_h10} + 40'd12 - cred;
                            dd <= {19'd0, w_h10} + 40'd12 - cred;
                        end
                        C_AFRCT: begin
                            n_tot <= {5'd0, prod, 1'b0};
                            spare <= (pcost6 ? {5'd0, prod, 1'b0} : 40'd0) + {20'd0, rhh, 3'b000} + 40'd18 - cred;
                            dd <= (pcost6 ? {5'd0, prod, 1'b0} : 40'd0) + {20'd0, rhh, 3'b000} + 40'd18 - cred;
                        end
                        default: ;
                    endcase
                end
                if (gm == G_NONE || oq_push || oq_v0 || gen_done) sq <= SQ_CYCLE;
            end
            SQ_CYCLE: if (EXT != 0 && ops_active && cmp_unknown && is_elps && ec_run && ec_w < 3'd4) begin
                ec_w <= ec_w + 3'd1;
            end else begin
                sq <= SQ_WAIT;
                ec_w <= 3'd0;
                ops_after = ops_active;
                busy_after = busy;
                if (ops_active) begin
                    if (gap_now) begin
                        if (sym) ca <= ca - 4'sd2; else dd <= dd - n_tot;
                    end else begin
                        if (cmp_unknown) stalls <= stalls + 16'd1;
                        if (oq_v0 && oq_i0) begin
                            // 描かない点：空きを待たない 2 tick を 2 回（読出しと書込みの長さ）
                            if (!half) half <= 1'b1;
                            else begin
                                half <= 1'b0;
                                phase <= !phase;
                                if (sym) begin ca <= ca + (is_elps ? 4'sd6 : 4'sd4); cb <= cb + {32'd0, sb}; end
                                else dd <= dd + spare;
                                if (phase) begin
                                    oq_pop = 1'b1;
                                    if (!oq_v1 && gen_done && !oq_push) ops_after = 1'b0;
                                end
                            end
                        end else if (!free_t) begin
                            half <= 1'b0;
                        end else if (!half) begin
                            // メモリサイクルの 1 つめ：点なら語の読出しを頼む
                            if (!oq_v0) begin
                                if (gen_done) ops_after = 1'b0;   // 描く点が残らなかった
                                else stalls <= stalls + 16'd1;
                            end else begin
                                // 点の語の読出しは、列の先頭に来たときに頼んである（下）
                                half <= 1'b1;
                            end
                        end else if (oq_rmw0 && !phase) begin
                            // 読出しのサイクルの終わり
                            half <= 1'b0;
                            phase <= 1'b1;
                            if (sym) begin ca <= ca + (is_elps ? 4'sd6 : 4'sd4); cb <= cb + {32'd0, sb}; end
                            else dd <= dd + spare;
                        end else if (oq_ro0) begin
                            // 語の読出しのサイクルの終わり：値を sv に置く
                            if (!have0) stalls <= stalls + 16'd1;
                            else begin
                                half <= 1'b0;
                                sv <= rd_eff;
                                oq_pop = 1'b1;
                                dd <= dd + spare;
                                if (!oq_v1 && gen_done && !oq_push) ops_after = 1'b0;
                            end
                        end else if ((oq_rmw0 && !have0) || mq_full) begin
                            stalls <= stalls + 16'd1;   // 読んだ値がまだ来ない：次の tick に
                        end else begin
                            // 書込みが VRAM に入る
                            half <= 1'b0;
                            phase <= 1'b0;
                            mirror_we <= 1'b1; mirror_addr <= oq_a0; mirror_data <= w_merge;
                            mq_push = 1'b1; mq_pwe = 1'b1;
                            oq_pop = 1'b1;
                            vwrites <= vwrites + 16'd1;
                            if (sym) begin ca <= ca + (is_elps ? 4'sd6 : 4'sd4); cb <= cb + {32'd0, sb}; end
                            else dd <= dd + spare;
                            if (!oq_v1 && gen_done && !oq_push) ops_after = 1'b0;
                        end
                    end
                end else if (busy != 0) begin
                    busy_after = busy - 7'd1;
                end
                ops_active <= ops_after;
                busy <= busy_after;
                // 段階の終わり（CED）
                if (ex == EX_DONE && busy_after == 0 && !ops_after) begin
                    set_ced <= 1'b1;
                    ex <= EX_IDLE;
                end
            end
            default: sq <= SQ_WAIT;
        endcase

        // ---- 点の語の読出し：メモリサイクルを待たずに、先頭の点と、その次の点の語を前もって読む（SDRAM の待ちを
        // 2 点分前から使える）。値の出どころは、最後に書いた語（その語へのいちばん新しい書込み）、読んだ語の
        // 置き場、SDRAM の順。次の点の語が先頭の点と同じなら、先頭の点の書込みの後に最後に書いた語から取る。
        // 前の点の書込みは、その点を列から出す周期に書込みの列に積む
        // 空の列の先頭に入れる項は、入れるのと同じ縁で読出しを頼む（行の頭では、生成に周期を使った tick の次の
        // tick までが短い。EXT＝0 では置かない。DR-245）
        wq_hitp = 1'b0;
        for (wj = 0; wj < 8; wj = wj + 1)
            if ({1'b0, (wj[2:0] - mq_rd) & 3'd7} < mq_n && mq_a[wj] == oq_pa) wq_hitp = 1'b1;
        if (EXT != 0 && oq_push && !oq_v0 && !oq_pop && (oq_prmw || oq_pro) && !oq_pid && !rq_v &&
            !(pr == 2'd1 && pr_a == oq_pa) && !(lw_v && lw_a == oq_pa) && !(rb_v && rb_a == oq_pa) && !wq_hitp) begin
            rq_v <= 1'b1; rq_a <= oq_pa; rq_ep <= epoch;
        end
        if (!oq_pop && !mq_push) begin
            if (head_need) begin
                if (lw_v && lw_a == oq_a0) begin
                    rd_data <= lw_d; rd_valid <= 1'b1;
                end else if (rb_v && rb_a == oq_a0) begin
                    rd_data <= rb_d; rd_valid <= 1'b1;
                end else if (!rd_on0 && !wq_hit0 && !rq_v) begin
                    rq_v <= 1'b1; rq_a <= oq_a0; rq_ep <= epoch;
                end
            end else if (oq_v1 && (oq_rmw1 || oq_ro1) && (oq_ro0 || oq_i0 || oq_a1 != oq_a0) &&
                         !(rb_v && rb_a == oq_a1) && !rd_on1) begin
                if (lw_v && lw_a == oq_a1) begin
                    rb_v <= 1'b1; rb_a <= oq_a1; rb_d <= lw_d;
                end else if (!wq_hit1 && !rq_v) begin
                    rq_v <= 1'b1; rq_a <= oq_a1; rq_ep <= epoch;
                end
            end
        end
        if (oq_pop) rd_valid <= 1'b0;

        // ---- DRD の項：先頭に来て語の値がそろったら、メモリサイクルを待たずに読出し FIFO に入れる（エミュレータは
        // 段階の頭で読んで入れる。DMA の相手が読むのは、DREQ が同期化を抜けた後で、ずっと後）
        if (oq_v0 && oq_q0 && !dr_filled && have0) begin
            rf_fill <= 1'b1; rf_fill_d <= rd_eff;
        end
        if (oq_pop) dr_filled <= 1'b0;
        else if (oq_v0 && oq_q0 && have0) dr_filled <= 1'b1;

        // ---- 点・語の列
        if (oq_pop && oq_push) begin
            if (oq_v1) begin
                oq_rmw0 <= oq_rmw1; oq_ro0 <= oq_ro1; oq_s0 <= oq_s1; oq_i0 <= oq_i1; oq_q0 <= oq_q1;
                oq_a0 <= oq_a1; oq_m0 <= oq_m1; oq_d0 <= oq_d1; oq_o0 <= oq_o1;
                oq_v1 <= 1'b1; oq_rmw1 <= oq_prmw; oq_ro1 <= oq_pro; oq_s1 <= oq_ps; oq_i1 <= oq_pid;
                oq_q1 <= oq_pq;
                oq_a1 <= oq_pa; oq_m1 <= oq_pm; oq_d1 <= oq_pd; oq_o1 <= oq_po;
            end else begin
                oq_rmw0 <= oq_prmw; oq_ro0 <= oq_pro; oq_s0 <= oq_ps; oq_i0 <= oq_pid; oq_q0 <= oq_pq;
                oq_a0 <= oq_pa; oq_m0 <= oq_pm; oq_d0 <= oq_pd; oq_o0 <= oq_po;
            end
        end else if (oq_pop) begin
            oq_v0 <= oq_v1;
            oq_rmw0 <= oq_rmw1; oq_ro0 <= oq_ro1; oq_s0 <= oq_s1; oq_i0 <= oq_i1; oq_q0 <= oq_q1;
            oq_a0 <= oq_a1; oq_m0 <= oq_m1; oq_d0 <= oq_d1; oq_o0 <= oq_o1;
            oq_v1 <= 1'b0;
        end else if (oq_push) begin
            if (!oq_v0) begin
                oq_v0 <= 1'b1; oq_rmw0 <= oq_prmw; oq_ro0 <= oq_pro; oq_s0 <= oq_ps; oq_i0 <= oq_pid;
                oq_q0 <= oq_pq;
                oq_a0 <= oq_pa; oq_m0 <= oq_pm; oq_d0 <= oq_pd; oq_o0 <= oq_po;
            end else begin
                oq_v1 <= 1'b1; oq_rmw1 <= oq_prmw; oq_ro1 <= oq_pro; oq_s1 <= oq_ps; oq_i1 <= oq_pid;
                oq_q1 <= oq_pq;
                oq_a1 <= oq_pa; oq_m1 <= oq_pm; oq_d1 <= oq_pd; oq_o1 <= oq_po;
            end
        end

        // ---- メモリの頼み：答えが来たら次を選ぶ（読出しが先）
        if (m_ack) begin
            if (pr == 2'd1) begin
                if (pr_ep == epoch) begin
                    rb_v <= 1'b1; rb_a <= pr_a; rb_d <= m_rdata;
                end
            end else begin
                mq_rd <= mq_rd + 3'd1;
            end
            pr <= 2'd0;
        end else if (pr == 2'd0) begin
            if (rq_v) begin
                pr <= 2'd1; pr_a <= rq_a; pr_ep <= rq_ep;
                rq_v <= 1'b0;
            end else if (mq_n != 0) begin
                pr <= 2'd2; pr_a <= mq_a[mq_rd]; pr_d <= mq_d[mq_rd];
            end
        end
        if (mq_push) begin
            mq_a[mq_wr] <= mq_pa;
            mq_d[mq_wr] <= mq_pd;
            mq_wr <= mq_wr + 3'd1;
            lw_v <= 1'b1; lw_a <= mq_pa; lw_d <= mq_pd;
            if (rb_a == mq_pa) rb_v <= 1'b0;
        end
        mq_n <= mq_n + {3'd0, mq_push} - {3'd0, m_ack && pr == 2'd2};

        if (rst) begin
            sq <= SQ_WAIT; ex <= EX_IDLE; busy <= 0;
            ops_active <= 1'b0; half <= 1'b0; phase <= 1'b0; sym <= 1'b0;
            gm <= G_NONE; gen_done <= 1'b1; gph <= 2'd0; q_run <= 1'b0; ec_run <= 1'b0;
            pl_hx <= 1'b0; pl_seg <= 1'b0;
            oq_v0 <= 1'b0; oq_v1 <= 1'b0; dr_filled <= 1'b0; rf_fill <= 1'b0;
            rd_valid <= 1'b0; rq_v <= 1'b0; rb_v <= 1'b0;
            epoch <= ~epoch;          // 頼んである読出しの答えは捨てる（書込みは済ませる）
        end
    end
endmodule

// 楕円 kx·x²＋ky·y²＝kx·r² の追跡（エミュレータの Conic::next）。(r,0) から 4 つの象限を順に回る。どの象限も、減る
// 座標 u と増える座標 v の同じ形にする（象限 0 は u＝|x|・v＝|y|、1 は u＝|y|・v＝|x|、…）。u が 0 になったら turn で
// 次の象限へ替える（u と v、その係数を入れ替える）。1 周期に 1 歩。
// 1 歩：接線の大きい方の座標（主）を 1 進め、もう 1 つも進めた方が式の値 F が 0 に近ければ両方を進める（同じなら
// 進めない）。両方が同じ大きさなら x が主。F の差は掛け算をせず、du＝2ku·u−ku（u を減らすと F が減る量）と
// dv＝2kv·v＋kv（v を増やすと F が増える量）を足し引きして持つ。
//   u が主：F(u−1, v＋1) が F(u−1, v) より 0 に近い ⇔ 2F − 2du ＋ dv ＜ 0（差の dv は正）
//   v が主：F(u−1, v＋1) が F(u, v＋1) より 0 に近い ⇔ 2F ＋ 2dv − du ＞ 0（差の du は正）
module conic_tr (
    input  wire        clk,
    input  wire        init,
    input  wire        step,
    input  wire        turn,
    input  wire [15:0] r,
    input  wire [31:0] kr,           // kx·r
    input  wire [15:0] kx,
    input  wire [15:0] ky,
    output reg  [15:0] u = 0,
    output reg  [15:0] v = 0,
    output reg  [1:0]  q = 0
);
    reg [15:0] ku = 0, kv = 0;
    reg [16:0] ks = 0;               // ku＋kv（象限 1・3 は＋1）
    reg signed [36:0] f = 0;
    reg [34:0] du = 0, dv = 0;
    wire signed [38:0] fx = {{2{f[36]}}, f};
    wire signed [38:0] ux = {4'd0, du};
    wire signed [38:0] vx = {4'd0, dv};
    // kv·v ≥ ku·u なら u が主。y が u の象限（1・3）では、同じ大きさなら x＝v が主なので ＞ にする
    wire signed [38:0] mj = vx - ux - $signed({22'd0, ks});
    wire signed [38:0] tu = (fx <<< 1) - (ux <<< 1) + vx;
    wire signed [38:0] tv = ux - (fx <<< 1) - (vx <<< 1);
    wire umaj = !mj[38];
    wire both = umaj ? tu[38] : tv[38];
    wire mu = umaj || both;
    wire mv = !umaj || both;
    wire signed [36:0] f_u = f - $signed({2'd0, du});
    wire signed [36:0] f_v = f + $signed({2'd0, dv});
    wire signed [36:0] f_b = f_u + $signed({2'd0, dv});
    always @(posedge clk) begin
        if (init) begin
            u <= r; v <= 16'd0; q <= 2'd0; f <= 37'sd0;
            ku <= kx; kv <= ky; ks <= {1'b0, kx} + {1'b0, ky};
            du <= {2'd0, kr, 1'b0} - {19'd0, kx};
            dv <= {19'd0, ky};
        end else if (turn) begin
            u <= v; v <= 16'd0; q <= q + 2'd1;
            ku <= kv; kv <= ku; ks <= q[0] ? ks - 17'd1 : ks + 17'd1;
            du <= dv - {18'd0, kv, 1'b0};
            dv <= {19'd0, ku};
        end else if (step) begin
            f <= both ? f_b : umaj ? f_u : f_v;
            if (mu) begin u <= u - 16'd1; du <= du - {18'd0, ku, 1'b0}; end
            if (mv) begin v <= v + 16'd1; dv <= dv + {18'd0, kv, 1'b0}; end
        end
    end
endmodule

`default_nettype wire
