// SPDX-License-Identifier: CERN-OHL-P-2.0
// スパイキングニューラルネットの 1 刻みを、整数だけで計算する。適応する LIF 512 個 × 2 層、入力 139、出力 93。
// 重み（8 bit）と定数は外の記憶（16 bit の口）に置き、発火した行だけを読んで足す。
// 語の番地：0〜 重みの行（1 行 512 個＝256 語。1 層の入力 139 行・再帰 512 行、2 層の入力 651 行・再帰 512 行）、
// OBASE〜 出力の行（1,024 行、1 行 48 語）、CBASE〜 定数（1 個に 4 語：b・α・ρ・β）。語の下位バイトが偶数の列。
// 口（byte の列）：I、W 番地3 数2 値…（語）、C 番地3 数3（和）、Z（状態を 0 に）、S 入力139×2 和1（1 刻み）。
`default_nettype none

module snn_core (
    input  wire        clk,
    input  wire        rst,
    input  wire        rx_v,
    input  wire [7:0]  rx_d,
    output reg         tx_go = 1'b0,
    output reg  [7:0]  tx_d = 0,
    input  wire        tx_busy,
    output reg         m_req = 1'b0,
    output reg         m_we = 1'b0,
    output reg  [21:0] m_a = 0,
    output reg  [15:0] m_wd = 0,
    input  wire        m_busy,
    input  wire        m_ack,
    input  wire [15:0] m_rd,
    output wire        running
);
    localparam [21:0] OBASE = 22'd464384, CBASE = 22'd513536;
    localparam integer NX = 139, NOUT = 93;

    // ---------------------------------------------------------------- 記憶
    reg [11:0] xr [0:255];              // 入力（1.0 ＝ 256）
    reg [35:0] st [0:1023];             // {s, a 17, v 18}
    reg [27:0] ac0 [0:255], ac1 [0:255];    // 和（1.0 ＝ 2^16）。偶数・奇数の列
    reg [7:0] xa = 0;  reg xwe = 0; reg [11:0] xwd = 0; reg [11:0] xq = 0;
    reg [9:0] sa = 0;  reg swe = 0; reg [35:0] swd = 0; reg [35:0] sq = 0;
    reg [7:0] ra = 0, wa = 0; reg awe = 0; reg signed [27:0] wd0 = 0, wd1 = 0, aq0 = 0, aq1 = 0;
    always @(posedge clk) begin
        if (xwe) xr[xa] <= xwd;
        xq <= xr[xa];
        if (swe) st[sa] <= swd;
        sq <= st[sa];
        if (awe) begin ac0[wa] <= wd0; ac1[wa] <= wd1; end
        aq0 <= ac0[ra];
        aq1 <= ac1[ra];
    end
    wire signed [17:0] q_v = sq[17:0];
    wire [16:0] q_a = sq[34:18];
    wire q_s = sq[35];

    // ---------------------------------------------------------------- 行の足し込み：語が届いてから 3 周期で書く
    reg signed [11:0] xv = 0;
    reg [1:0] sh = 0;
    reg [15:0] d1 = 0;
    reg [7:0] c1 = 0, c2 = 0;
    reg p1 = 0, p2 = 0;
    reg signed [19:0] m0 = 0, m1 = 0;
    wire signed [27:0] t0 = $signed(m0) <<< sh, t1 = $signed(m1) <<< sh;

    // ---------------------------------------------------------------- 膜の計算の掛け算器（1 つ）
    reg signed [17:0] ma = 0, mb = 0;
    reg signed [35:0] mp = 0;
    always @(posedge clk) mp <= ma * mb;

    localparam IDLE = 0, HDR = 1, WRD = 2, CSM = 3, ZCL = 4, XIN = 5, ACLR = 6, SEG = 7, SCN0 = 8, SCN1 = 9, SCN2 = 10,
               ROW = 11, DRN = 12, UPR = 13, UPC = 14, UPM = 15, UPN = 16, REP = 17, REP1 = 18, REP2 = 19, REP3 = 20,
               KSUM = 21, TXW = 22, TXS = 23, ERR = 24;
    reg [4:0] s = IDLE, ret = IDLE;
    reg [7:0] op = 0;
    reg [2:0] hn = 0;
    reg [47:0] h = 0;
    reg [23:0] cnt = 0;
    reg [21:0] adr = 0;
    reg hi = 0;
    reg [7:0] lo = 0;
    reg [31:0] sum = 0;
    reg wt = 0;                         // 記憶の答え待ち
    reg [2:0] seg = 0;
    reg [10:0] idx = 0;
    reg [8:0] col = 0;
    reg [21:0] rowa = 0;
    reg layer = 0;
    reg [3:0] u = 0;
    reg [2:0] cj = 0;
    reg signed [15:0] k_b = 0, k_al = 0, k_rh = 0, k_be = 0;
    reg signed [27:0] acs = 0;
    reg signed [17:0] cur = 0, vsat = 0;
    reg signed [23:0] vs = 0;
    reg [17:0] tp = 0;
    reg [16:0] a2 = 0;
    reg s2 = 0;
    reg [7:0] ck = 0, sbyte = 0;
    reg [8:0] rn = 0;
    reg [2:0] rb = 0;
    reg [31:0] cyc = 0;
    reg [19:0] idle_t = 0;
    assign running = s >= ACLR && s <= UPN;

    // 区間：0 入力→1 層、1 前の 1 層→1 層、2 今の 1 層→2 層、3 入力→2 層、4 前の 2 層→2 層、5 両方→出力
    wire seg_x = seg == 3'd0 || seg == 3'd3;
    wire [10:0] seg_n = seg_x ? NX : seg == 3'd5 ? 11'd1024 : 11'd512;
    wire [8:0] ncol = seg == 3'd5 ? 9'd48 : 9'd256;
    wire m_go = !m_busy && !m_req && !wt;
    function signed [17:0] sat18(input signed [27:0] v);
        sat18 = v > 28'sd131071 ? 18'sd131071 : v < -28'sd131072 ? -18'sd131072 : v[17:0];
    endfunction
    wire signed [27:0] raw = u[0] ? aq1 : aq0;      // REP で使う

    task send(input [7:0] b, input [4:0] r);
        begin tx_d <= b; ck <= ck + b; ret <= r; s <= TXW; end
    endtask

    always @(posedge clk) begin
        m_req <= 1'b0; tx_go <= 1'b0; xwe <= 1'b0; swe <= 1'b0; awe <= 1'b0;
        if (m_ack) wt <= 1'b0;
        // 足し込み
        p1 <= m_ack && s == ROW;
        d1 <= m_rd; c1 <= col[7:0];
        p2 <= p1; c2 <= c1;
        m0 <= xv * $signed(d1[7:0]);
        m1 <= xv * $signed(d1[15:8]);
        if (p1) ra <= ra;
        if (p2) begin awe <= 1'b1; wa <= c2; wd0 <= aq0 + t0; wd1 <= aq1 + t1; end
        if (running) cyc <= cyc + 32'd1;
        idle_t <= (rx_v || !(s == HDR || s == WRD || s == XIN)) ? 20'd0 : idle_t + 20'd1;

        case (s)
            IDLE: if (rx_v) begin
                op <= rx_d; hn <= 0; ck <= 0; sum <= 0; hi <= 1'b0; cnt <= 0; cyc <= 0;
                case (rx_d)
                    "I": send("N", IDLE);
                    "W", "C": s <= HDR;
                    "Z": begin sa <= 0; swe <= 1'b1; swd <= 0; s <= ZCL; end
                    "S": begin xa <= 8'hFF; s <= XIN; end
                    default: ;
                endcase
            end
            HDR: if (rx_v) begin
                h <= {rx_d, h[47:8]};
                hn <= hn + 3'd1;
                if (op == "W" && hn == 3'd4) begin
                    adr <= h[37:16]; cnt <= {8'd0, rx_d, h[47:40]}; s <= WRD;
                end
                if (op == "C" && hn == 3'd5) begin
                    adr <= h[29:8]; cnt <= {rx_d, h[47:32]}; s <= CSM;
                end
            end
            WRD: if (rx_v) begin
                hi <= !hi;
                lo <= rx_d;
                if (hi) begin
                    m_req <= 1'b1; m_we <= 1'b1; m_a <= adr; m_wd <= {rx_d, lo};
                    adr <= adr + 22'd1;
                    sum <= {sum[30:0], sum[31]} + {16'd0, rx_d, lo};
                    cnt <= cnt - 24'd1;
                    if (cnt == 24'd1) begin rn <= 0; s <= KSUM; end
                end
            end
            CSM: begin
                if (m_go && !m_ack) begin m_req <= 1'b1; m_we <= 1'b0; m_a <= adr; wt <= 1'b1; end
                if (m_ack) begin
                    sum <= {sum[30:0], sum[31]} + {16'd0, m_rd};
                    adr <= adr + 22'd1;
                    cnt <= cnt - 24'd1;
                    if (cnt == 24'd1) begin rn <= 0; s <= KSUM; end
                end
            end
            KSUM: begin                 // K と和の 4 byte
                rn <= rn + 9'd1;
                case (rn[2:0])
                    3'd0: send("K", KSUM);
                    3'd1: send(sum[7:0], KSUM);
                    3'd2: send(sum[15:8], KSUM);
                    3'd3: send(sum[23:16], KSUM);
                    default: send(sum[31:24], IDLE);
                endcase
            end
            ZCL: begin
                sa <= sa + 10'd1; swe <= 1'b1; swd <= 0;
                if (sa == 10'd1023) begin swe <= 1'b0; send("K", IDLE); end
            end
            XIN: if (rx_v) begin
                hi <= !hi;
                lo <= rx_d;
                ck <= ck + rx_d;
                cnt <= cnt + 24'd1;
                if (cnt == 24'd278) begin
                    ck <= 0;
                    if (ck + rx_d == 8'd0) begin seg <= 0; layer <= 1'b0; ra <= 0; col <= 0; s <= ACLR; end
                    else send("E", IDLE);
                end else if (hi) begin
                    xa <= xa + 8'd1; xwe <= 1'b1; xwd <= {rx_d[3:0], lo};
                end
            end
            ACLR: begin
                awe <= 1'b1; wa <= col[7:0]; wd0 <= 0; wd1 <= 0;
                col <= col + 9'd1;
                if (col == 9'd255) begin
                    s <= SEG;
                    case (seg)
                        3'd0: rowa <= 22'd0;
                        3'd2: rowa <= 22'd166656;           // 651 行目
                        default: rowa <= OBASE;
                    endcase
                end
            end
            SEG: begin
                idx <= 0;
                sh <= seg == 3'd5 ? 2'd0 : seg == 3'd1 ? 2'd2 : 2'd3;
                s <= SCN0;
            end
            SCN0: begin
                xa <= idx[7:0];
                sa <= seg == 3'd5 ? idx[9:0] : {seg == 3'd4, idx[8:0]};
                s <= SCN1;
            end
            SCN1: s <= SCN2;
            SCN2: begin
                xv <= seg_x ? xq : seg == 3'd5 ? 12'sd1 : 12'sd256;
                col <= 0;
                ra <= 0;
                if (seg_x ? xq != 0 : q_s) s <= ROW;
                else begin
                    rowa <= rowa + ncol;
                    idx <= idx + 11'd1;
                    s <= idx + 11'd1 == seg_n ? DRN : SCN0;
                end
                u <= 0;
            end
            ROW: begin
                if (m_go && !m_ack && col != ncol) begin
                    m_req <= 1'b1; m_we <= 1'b0; m_a <= rowa + col; wt <= 1'b1;
                    ra <= col[7:0];
                end
                if (m_ack) col <= col + 9'd1;
                if (col == ncol && !p1 && !p2 && !awe) begin
                    rowa <= rowa + ncol;
                    idx <= idx + 11'd1;
                    s <= idx + 11'd1 == seg_n ? DRN : SCN0;
                end
            end
            DRN: begin
                idx <= 0;
                cj <= 0;
                case (seg)
                    3'd1: begin layer <= 1'b0; s <= UPR; end
                    3'd4: begin layer <= 1'b1; s <= UPR; end
                    3'd5: begin rn <= 0; s <= REP; end
                    default: begin seg <= seg + 3'd1; s <= SEG; end
                endcase
            end
            // ニューロン 1 個：状態と和を読み、定数を 4 語取り、掛け算 5 回
            UPR: begin
                sa <= {layer, idx[8:0]};
                ra <= idx[8:1];
                cj <= 0;
                s <= UPC;
            end
            UPC: begin
                if (m_go && !m_ack && cj != 3'd4) begin
                    m_req <= 1'b1; m_we <= 1'b0; m_a <= CBASE + {layer, idx[8:0], cj[1:0]}; wt <= 1'b1;
                end
                if (m_ack) begin
                    cj <= cj + 3'd1;
                    case (cj[1:0])
                        2'd0: k_b <= m_rd;
                        2'd1: k_al <= m_rd;
                        2'd2: k_rh <= m_rd;
                        default: k_be <= m_rd;
                    endcase
                end
                if (cj == 3'd4) begin u <= 0; s <= UPM; end
            end
            UPM: begin
                u <= u + 4'd1;
                case (u)
                    4'd0: begin
                        acs <= (idx[0] ? aq1 : aq0) + {{11{k_b[15]}}, k_b, 1'b0};
                        ma <= {2'd0, k_be}; mb <= {1'b0, q_a};
                    end
                    4'd1: begin cur <= sat18(acs >>> 6); ma <= {2'd0, k_al}; mb <= q_v; end
                    4'd2: begin
                        tp <= 18'd2048 + mp[35:19];
                        ma <= 18'd65536 - {2'd0, k_al}; mb <= cur;
                    end
                    4'd3: begin vs <= mp >>> 16; ma <= {2'd0, k_rh}; mb <= {1'b0, q_a}; end
                    4'd4: vs <= vs + $signed(mp[35:15]);
                    4'd5: begin
                        a2 <= mp[32:16] + (q_s ? 17'd65536 - {1'b0, k_rh} : 17'd0);
                        vs <= vs - (q_s ? $signed({6'd0, tp}) : 24'sd0);
                    end
                    4'd6: begin vsat <= sat18({{4{vs[23]}}, vs}); ma <= {2'd0, k_be}; mb <= {1'b0, a2}; end
                    4'd7: ;
                    4'd8: s2 <= vsat > $signed(18'd2048 + mp[35:19]);
                    default: begin
                        swe <= 1'b1; swd <= {s2, a2, vsat};
                        s <= UPN;
                    end
                endcase
            end
            UPN: begin
                idx <= idx + 11'd1;
                col <= 0;
                if (idx == 11'd511) begin seg <= seg + 3'd1; s <= ACLR; end
                else s <= UPR;
            end
            // 答え：S、スパイク 128 byte、和 93 × 3 byte、周期の数 ÷256 の 3 byte、和の打ち消し
            REP: begin sa <= 0; rb <= 0; rn <= 0; send("S", REP1); end
            REP1: begin                 // 8 個を 1 byte に（番地を出して 2 周期後に読む）
                u <= u + 4'd1;
                if (u == 4'd2) begin
                    u <= 0;
                    sbyte <= {q_s, sbyte[7:1]};
                    sa <= sa + 10'd1;
                    rb <= rb + 3'd1;
                    if (rb == 3'd7) begin
                        rn <= rn + 9'd1;
                        ra <= 0; u <= 0;
                        send({q_s, sbyte[7:1]}, rn == 9'd127 ? REP2 : REP1);
                        if (rn == 9'd127) begin rn <= 0; rb <= 0; end
                    end
                end
            end
            REP2: begin                 // u[0]：偶数・奇数の列、rb：3 byte のどれか
                rb <= rb + 3'd1;
                case (rb)
                    3'd0: send(raw[7:0], REP2);
                    3'd1: send(raw[15:8], REP2);
                    default: begin
                        rb <= 0;
                        rn <= rn + 9'd1;
                        u[0] <= !u[0];
                        if (u[0]) ra <= ra + 8'd1;
                        send(raw[23:16], rn == NOUT - 1 ? REP3 : REP2);
                    end
                endcase
            end
            REP3: begin
                rb <= rb + 3'd1;
                case (rb)
                    3'd0: send(cyc[15:8], REP3);
                    3'd1: send(cyc[23:16], REP3);
                    3'd2: send(cyc[31:24], REP3);
                    default: begin tx_d <= 8'd0 - ck; ret <= IDLE; s <= TXW; end
                endcase
            end
            TXW: if (!tx_busy && !tx_go) begin tx_go <= 1'b1; s <= TXS; end
            TXS: s <= ret;
            default: s <= IDLE;
        endcase
        if (idle_t[19]) s <= IDLE;      // 便りが途中で切れた（約 11 ms）
        if (rst) begin s <= IDLE; wt <= 1'b0; end
    end
endmodule

`default_nettype wire