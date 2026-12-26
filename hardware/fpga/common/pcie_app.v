// SPDX-License-Identifier: CERN-OHL-P-2.0
// fc85 の 2 台の画面と音を、PCI Express で PC の記憶に書き続ける（DR-262）。Gowin の PCIe の IP の TLP の口
// （IPUG1020 の §3.3。256 bit、語 0 が [255:224]、valid は語ごとで bit 7 が語 0、wait が 1 の間は値を保つ）に
// じかにつながる。時計は 1 つ（clk。TLP の時計）。
//
// PC の側の置き場（1 MB の境にそろえた 1 MB。番地は BASE）：
//   0x00000 ＋ 台×0x40000 ＋ 置き場×0x10000
//       ＋ ライン×0x100：＋0x00 画素 128 byte、＋0x80 パレット 32 byte と印 4 byte
//       ＋ 0xC000：フレームの記録 48 byte（common/pcie_tap.v の rec。そのフレームのほかの語より後に着く）
//   0x80000 音の輪 64 KB（1 標本 8 byte：1 台目の L・R、2 台目の L・R の 16 bit。8,192 標本）
//   0x90000 音の標本を書いた数（32 bit。輪の中の位置は下 13 bit）
//   0xA0000 音の 4 標本ごとの語の輪 8 KB（1 語 4 byte、2,048 語。位置は標本の数の [12:2]。台の MIDI OUT の byte など。
//           common/pcie_ctl.v の m_w）。4 標本、この語、標本の数の順に書く
//
// BAR0 の register（32 bit。1 語の読み書きだけ。0x80 から先は 0 が読める）：
//   00 ID "FC85"（0x46433835）      04 版（上 16 bit が版、下が台の数）
//   08 CTRL：bit 0 送る、bit 1 書く語のバイトの順を逆にする
//   0C 状態：bit 4-0 LTSSM、bit 5 つながった、bit 9・8 台ごとに送っている、bit 10 音を送っている
//   10・14 BASE の下・上（下の 20 bit は 0）  18 書いて読める語
//   1C 送った書込みの TLP の数   20 返した答えの数   24 受けた TLP の数   28 音の標本を書いた数
//   2C・30・34 送れる量（書込み・読出し・答え。IP の値のまま）  38 バスと装置の番号  3C 受けた誤りの印の和
//   40〜7C 2 台への指図（common/pcie_ctl.v）
// 送り始めと終わりは、台ごとにフレームの境でそろう。つながりが切れたら CTRL は 0 に戻る。
`default_nettype none

module pcie_app (
    input  wire         clk,
    // 受ける TLP。wait は使わない（読出しは 16 個までためて、8 個で masknp を上げる）
    input  wire         rx_sop,
    input  wire [255:0] rx_data,
    input  wire [7:0]   rx_valid,
    input  wire [5:0]   rx_bardec,
    input  wire [7:0]   rx_err,
    output reg          rx_masknp = 1'b0,
    // 送る TLP
    output reg          tx_sop = 1'b0,
    output reg          tx_eop = 1'b0,
    output reg  [255:0] tx_data = 0,
    output reg  [7:0]   tx_valid = 0,
    input  wire         tx_wait,
    // IP の状態
    input  wire [4:0]   ltssm,
    input  wire         linkup,
    input  wire [12:0]  busdev,
    input  wire [31:0]  credp,
    input  wire [31:0]  crednp,
    input  wire [31:0]  credcpl,
    // 2 台の画面（common/pcie_tap.v の pcie_line）と音（pcie_audio）
    output wire [1:0]   d_re,
    input  wire [63:0]  d_q,
    output reg  [1:0]   g_re = 0,
    input  wire [23:0]  g_q,
    input  wire [1:0]   g_empty,
    output wire         a_re,
    input  wire [31:0]  a_q,
    output reg          at_re = 1'b0,
    input  wire         at_empty,
    // 2 台への指図（common/pcie_ctl.v）
    output wire         x_up,
    output wire         x_wv,
    output wire [5:0]   x_wa,
    output wire [31:0]  x_wd,
    output wire [3:0]   x_ra,
    input  wire [31:0]  x_rd,
    output reg          m_take = 1'b0,
    input  wire [31:0]  m_w,
    // 観察（最後に受けた TLP の頭 4 語、受けた数、送った数）
    output reg  [127:0] dbg_h = 0,
    output wire [63:0]  dbg_n
);
    function [31:0] bs(input [31:0] v);
        bs = {v[7:0], v[15:8], v[23:16], v[31:24]};
    endfunction

    // ---------------------------------------------------------------- 受ける：1 段受けてから見る
    reg r_v = 1'b0;
    reg [159:0] r_d = 0;
    reg [5:0] r_b = 0;
    reg [7:0] errs = 0;
    always @(posedge clk) begin
        r_v <= rx_sop && rx_valid[7];
        r_d <= rx_data[255:96];
        r_b <= rx_bardec;
        if (rx_valid != 8'd0) errs <= errs | rx_err;
    end
    wire [31:0] h0 = r_d[159:128], h1 = r_d[127:96], h2 = r_d[95:64], h3 = r_d[63:32], d4 = r_d[31:0];
    wire r_rd = r_v && h0[31:30] == 2'b00 && h0[28:24] == 5'd0;                 // MRd（頭が 3 語か 4 語）
    wire r_wr = r_v && h0[31:30] == 2'b01 && h0[28:24] == 5'd0 && h0[9:0] == 10'd1 && r_b[0];     // MWr、1 語
    wire [31:0] r_a = h0[29] ? h3 : h2;
    reg [31:0] n_rx = 0;

    // 読出しの列：{頭の [23:12]、長さ、頭の語 1、番地 [19:2]}
    reg [71:0] cq [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [4:0] cq_w = 0, cq_r = 0;
    wire [4:0] cq_n = cq_w - cq_r;
    always @(posedge clk) begin
        if (r_v) begin
            dbg_h <= {h0, h1, h2, h3};
            n_rx <= n_rx + 32'd1;
        end
        if (r_rd) begin
            cq[cq_w[3:0]] <= {h0[23:12], h0[9:0], h1, r_a[19:2]};
            cq_w <= cq_w + 5'd1;
        end
        rx_masknp <= cq_n >= 5'd8;
    end

    // ---------------------------------------------------------------- register
    reg en = 1'b0, swap = 1'b0;
    reg [31:20] base = 0;
    reg [31:0] base_hi = 0, scratch = 0;
    reg hi4 = 1'b0;                     // 番地が 32 bit に収まらない（頭が 4 語）
    reg [1:0] act = 0;
    reg a_act = 1'b0;
    reg [31:0] n_post = 0, n_cpl = 0, a_tot = 0;
    reg [2:0] lk = 0;
    reg [4:0] lt1 = 0, lt2 = 0;
    reg [12:0] bd = 0;
    reg w_v = 1'b0;
    reg [5:0] w_a = 0;
    reg [31:0] w_d = 0;
    always @(posedge clk) begin
        lk <= {lk[1:0], linkup};
        lt1 <= ltssm;
        lt2 <= lt1;
        bd <= busdev;
        hi4 <= base_hi != 32'd0;
        w_v <= r_wr && r_a[19:8] == 12'd0;
        w_a <= r_a[7:2];
        w_d <= bs(h0[29] ? d4 : h3);
        if (w_v) case (w_a)
            6'h02: {swap, en} <= w_d[1:0];
            6'h04: base <= w_d[31:20];
            6'h05: base_hi <= w_d;
            6'h06: scratch <= w_d;
            default: ;
        endcase
        if (!lk[2]) en <= 1'b0;
    end
    reg [17:0] ra = 0;                  // 読む語の番地（[19:2]）
    reg [31:0] rl = 0, rd = 0;          // ここのレジスタの値（rl）と、窓を選んだ後の値
    reg [31:0] rg = 0, rh = 0, c1 = 0, c2 = 0, c3 = 0;
    reg [1:0] rx = 2'b01;
    assign x_up = lk[2];
    assign x_wv = w_v;
    assign x_wa = w_a;
    assign x_wd = w_d;
    assign x_ra = ra[3:0];              // x_rd は 2 周期後に出るので、rd には 3 周期で届く（CR・C1・C2 の間に間に合う）
    always @(posedge clk) begin
        // 番地は次の語まで動かないので、選ぶのは 2 周期に分ける（SerDes から遠い信号の数も 1 度受ける）
        c1 <= credp;
        c2 <= crednp;
        c3 <= credcpl;
        case (ra[2:0])
            3'd0: {rh, rg} <= {n_cpl, 32'h46433835};
            3'd1: {rh, rg} <= {n_rx, 32'h00020003};
            3'd2: {rh, rg} <= {a_tot, 30'd0, swap, en};
            3'd3: {rh, rg} <= {c1, 21'd0, a_act, act, 2'd0, lk[2], lt2};
            3'd4: {rh, rg} <= {c2, base, 20'd0};
            3'd5: {rh, rg} <= {c3, base_hi};
            3'd6: {rh, rg} <= {19'd0, bd, scratch};
            default: {rh, rg} <= {24'd0, errs, n_post};
        endcase
        rl <= ra[3] ? rh : rg;
        rx <= {ra[17:4] == 14'd1, ra[17:4] == 14'd0};
        rd <= rx[1] ? x_rd : rx[0] ? rl : 32'd0;
    end

    // ---------------------------------------------------------------- 送る：語を 8 つまで並べて 1 拍にする
    // 順の回路が pv・pd（と初め・終わりの印）を置き、受けられれば次の周期に lane に入る
    reg pv = 1'b0, pf = 1'b0, pl = 1'b0;
    reg [31:0] pd = 0;
    reg full = 1'b0, sf = 1'b0;
    reg [2:0] ln = 0;
    reg [7:0] vm = 0;
    wire go = !pv || !full;             // 次の語を置いてよい
    integer k;
    always @(posedge clk) begin
        if (full) begin
            if (!tx_wait) begin
                full <= 1'b0;
                tx_valid <= 8'd0;
                tx_sop <= 1'b0;
                tx_eop <= 1'b0;
            end
        end else if (pv) begin
            for (k = 0; k < 8; k = k + 1)
                if (ln == k[2:0]) tx_data[(7 - k) * 32 +: 32] <= pd;
            if (pl || ln == 3'd7) begin
                full <= 1'b1;
                tx_valid <= vm | (8'h80 >> ln);
                tx_sop <= sf || pf;
                tx_eop <= pl;
                ln <= 3'd0;
                vm <= 8'd0;
                sf <= 1'b0;
            end else begin
                ln <= ln + 3'd1;
                vm <= vm | (8'h80 >> ln);
                sf <= sf || pf;
            end
        end
    end

    // ---------------------------------------------------------------- 順
    localparam [3:0] IDLE = 4'd0, C0 = 4'd1, C1 = 4'd2, CH = 4'd3, CR = 4'd4, CD = 4'd5, G0 = 4'd6, PH = 4'd7,
                     PD = 4'd8, DR = 4'd9, AEND = 4'd10, C2 = 4'd11;
    reg [3:0] st = IDLE;
    reg [5:0] n = 0, len = 0;           // 語の数え
    reg [1:0] src = 0;                  // 0・1 台の画面、2 音、3 音の数
    reg [19:0] off = 0;
    reg [11:0] g = 0;
    reg rr = 1'b0, a_pend = 1'b0;
    reg m_pend = 1'b0, sm = 1'b0;       // MIDI の語を書く、いま書いている（src は 3）
    reg [31:0] mw = 0;
    reg [71:0] c = 0;
    reg [11:0] bc = 0;
    reg [6:0] la = 0;
    reg ur = 1'b0;
    wire u = g_empty[rr] ? !rr : rr;    // 次に見る台（交互）
    wire [3:0] fbe = c[21:18], lbe = c[25:22];
    wire [9:0] clen = c[59:50];
    wire [1:0] b_lo = fbe[0] ? 2'd0 : fbe[1] ? 2'd1 : fbe[2] ? 2'd2 : fbe[3] ? 2'd3 : 2'd0;
    wire [3:0] ebe = clen == 10'd1 ? fbe : lbe;
    wire [1:0] b_hi = ebe[3] ? 2'd0 : ebe[2] ? 2'd1 : ebe[1] ? 2'd2 : 2'd3;     // 終わりの使わない byte
    wire [31:0] q = src[1] ? (src[0] ? (sm ? mw : a_tot) : a_q) : (src[0] ? d_q[63:32] : d_q[31:0]);
    wire take = (st == PD && go) || st == DR;
    assign d_re = {take && src == 2'd1, take && src == 2'd0};
    assign a_re = take && src == 2'd2;
    always @(posedge clk) begin
        g_re <= 2'd0;
        at_re <= 1'b0;
        m_take <= 1'b0;
        if (pv && !full) pv <= 1'b0;
        case (st)
            IDLE: begin
                n <= 6'd0;
                if (!en) act <= 2'd0;
                if (!en) a_act <= 1'b0;
                if (cq_n != 5'd0) begin
                    c <= cq[cq_r[3:0]];
                    cq_r <= cq_r + 5'd1;
                    st <= C0;
                end else if (m_pend) begin
                    m_pend <= 1'b0;
                    m_take <= 1'b1;
                    mw <= m_w;
                    src <= 2'd3;
                    sm <= 1'b1;
                    len <= 6'd1;
                    off <= {4'hA, 3'd0, a_tot[12:2] - 11'd1, 2'd0};     // a_tot はもう進んでいる
                    st <= PH;
                end else if (a_pend) begin
                    a_pend <= 1'b0;
                    sm <= 1'b0;
                    src <= 2'd3;
                    len <= 6'd1;
                    off <= 20'h90000;
                    st <= PH;
                end else if (!at_empty && !at_re) begin
                    at_re <= 1'b1;
                    src <= 2'd2;
                    len <= 6'd8;
                    off <= {4'h8, a_act ? a_tot[12:2] : 11'd0, 5'd0};
                    if (!a_act) a_tot <= 32'd0;
                    a_act <= en;
                    st <= en ? PH : DR;
                end else if (!g_empty[u] && g_re == 2'd0) begin
                    g_re[u] <= 1'b1;
                    g <= u ? g_q[23:12] : g_q[11:0];
                    src <= {1'b0, u};
                    rr <= !u;
                    st <= G0;
                end
            end
            // ---- 読出しの答え
            C0: begin
                ur <= clen > 10'd32 || clen == 10'd0;
                la <= {c[4:0], b_lo};
                bc <= (fbe == 4'd0 && clen == 10'd1) ? 12'd1 : {clen, 2'b00} - {10'd0, b_lo} - {10'd0, b_hi};
                len <= clen[5:0];
                ra <= c[17:0];
                st <= CH;
            end
            CH: if (go) begin
                pv <= 1'b1;
                pf <= n == 6'd0;
                pl <= n == 6'd2 && ur;
                case (n[1:0])
                    // 要求の [23] [22:20] [19] [18] [13:12]（札の上の bit、TC、属性）は返す
                    2'd0: pd <= {ur ? 3'b000 : 3'b010, 5'b01010, c[71:66], 4'd0, c[61:60], 2'b00, ur ? 10'd0 : clen};
                    2'd1: pd <= {bd, 3'd0, ur ? 3'b001 : 3'b000, 1'b0, bc};
                    default: pd <= {c[49:26], 1'b0, la};
                endcase
                n <= n + 6'd1;
                if (n == 6'd2) begin
                    n <= 6'd0;
                    n_cpl <= n_cpl + 32'd1;
                    st <= ur ? IDLE : CR;
                end
            end
            CR: st <= C1;               // rd に出るのを待つ
            C1: st <= C2;
            C2: st <= CD;
            CD: if (go) begin
                pv <= 1'b1;
                pf <= 1'b0;
                pl <= n + 6'd1 == len;
                pd <= bs(rd);
                ra[9:0] <= ra[9:0] + 10'd1;     // 要求は 4 KB の境をまたがない
                n <= n + 6'd1;
                st <= n + 6'd1 == len ? IDLE : CR;
            end
            // ---- 画面の組：札を読んで、長さと置き場を決める
            G0: begin
                case (g[11:10])
                    2'd0: begin len <= 6'd32; off <= {1'b0, src[0], g[9:0], 8'h00}; end
                    2'd1: begin len <= 6'd9; off <= {1'b0, src[0], g[9:0], 8'h80}; end
                    default: begin len <= 6'd12; off <= {1'b0, src[0], g[9:8], 16'hC000}; end
                endcase
                st <= act[src[0]] ? PH : DR;
                // 送り始めは、フレームの記録（この組は捨てる）の次から
                if (en && g[11]) act[src[0]] <= 1'b1;
            end
            // ---- 書込みの TLP
            PH: if (go) begin
                pv <= 1'b1;
                pf <= n == 6'd0;
                pl <= 1'b0;
                case (n[1:0])
                    2'd0: pd <= {2'b01, hi4, 5'd0, 14'd0, 4'd0, len};
                    2'd1: pd <= {bd, 3'd0, 8'd0, len == 6'd1 ? 4'h0 : 4'hF, 4'hF};
                    2'd2: pd <= hi4 ? base_hi : {base, off};
                    default: pd <= {base, off};
                endcase
                n <= n + 6'd1;
                if (n == (hi4 ? 6'd3 : 6'd2)) begin
                    n <= 6'd0;
                    n_post <= n_post + 32'd1;
                    st <= PD;
                end
            end
            PD: if (go) begin
                pv <= 1'b1;
                pf <= 1'b0;
                pl <= n + 6'd1 == len;
                pd <= swap ? q : bs(q);
                n <= n + 6'd1;
                if (n + 6'd1 == len) st <= src == 2'd2 ? AEND : IDLE;
            end
            DR: begin
                n <= n + 6'd1;
                if (n + 6'd1 == len) st <= IDLE;
            end
            AEND: begin
                a_tot <= a_tot + 32'd4;
                a_pend <= 1'b1;
                m_pend <= 1'b1;
                st <= IDLE;
            end
            default: st <= IDLE;
        endcase
    end
    assign dbg_n = {n_rx[15:0], n_cpl[15:0], n_post};
endmodule

`default_nettype wire
