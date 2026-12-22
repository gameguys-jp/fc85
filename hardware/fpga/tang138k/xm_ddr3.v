// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Mega 138K Dock：fc85 の外の記憶の口（common/xmem.v の xm_*）を、Gowin の DDR3 の IP（1:4、100 MHz、
// 256 bit＝BL8 の 1 バースト）につなぐ（DR-253、DR-254）。N 台（1 か 2）の口を 1 つの DDR3 で受ける（DR-255）。
// - 行（16 語、32 B）は DDR3 の 1 バースト。バーストの番号は {台, 記憶, 行 12 bit}（Main RAM は 4,096 行、Staging
//   RAM は 2,048 行）で、DDR3 の番地の下の方だけを使う。
// - 書込みは 1 語ずつ：語を 16 回並べた値を、その語の byte だけを許して書く（wr_data_mask）。
// - 頼みは台ごとに 48 MHz から 100 MHz に FIFO（common/afifo.v。16 段）で渡し、台ごとに 1 段の register に受けて、
//   台ごとには出した順に行う。2 台の頼みが両方あれば、交互に取る。DDR3 の IP は頼みの順に読んだ行を返すので、読みの頼みを出すたびに台の番号を
//   小さな列に入れ、返った行をその台の FIFO（4 段）に入れて 48 MHz に返す。xmem.v は読みを 2 つまでしか重ねない
//   ので、返す側は満ちない。
// - 較正の後、wr_data_mask の向き（1 が書かない byte か）を、使わないバーストに書いて読み返して確かめ（DR-252 では
//   [V]）、それに合わせて全部の台の 2 つの記憶を 0 にしてから ok を立てる（エミュレータの記憶の初期値は 0）。
//   向きが確かめられなければ ok を立てない（st の bad）。ok は全部の台で同じ。
// 台 u の口は、cv・cr・cw・rv・rr の bit u、ca の [17u+16:17u]、cd の [16u+15:16u]、cm の [2u+1:2u]、rd の
// [256u+255:256u]。
// st（48 MHz に写したもの）：{較正済み, ok, 向き（1：マスクの 1 が書かない byte）, 確かめられない}
`default_nettype none

module xm_ddr3 #(
    parameter integer N = 1             // 台の数（1 か 2）
) (
    // fc85 の側（止めない 48 MHz）
    input  wire           clk48,
    output wire           ok,
    input  wire [N-1:0]   cv,
    output wire [N-1:0]   cr,
    input  wire [N-1:0]   cw,
    input  wire [17*N-1:0] ca,
    input  wire [16*N-1:0] cd,
    input  wire [2*N-1:0] cm,
    output wire [N-1:0]   rv,
    input  wire [N-1:0]   rr,
    output wire [256*N-1:0] rd,
    output wire [3:0]     st,
    // DDR3 の IP の側（clk_out、100 MHz）
    input  wire           clk_x1,
    input  wire           calib,
    input  wire           cmd_ready,
    output wire [2:0]     cmd,
    output wire           cmd_en,
    output wire [28:0]    addr,
    input  wire           wr_data_rdy,
    output wire [255:0]   wr_data,
    output wire           wr_data_en,
    output wire [31:0]    wr_data_mask,
    input  wire [255:0]   rd_data,
    input  wire           rd_data_valid
);
    localparam integer UB = (N > 1) ? 1 : 0;   // 台の番号の bit 数
    localparam [12:0] TB = 13'h1FFF;            // 向きを確かめるバースト（台 0 の Staging RAM の外）
    localparam [15:0] TV = 16'hA55A;

    reg [3:0] s = 4'd0;
    localparam [3:0] S_CAL = 4'd0, S_T1 = 4'd1, S_T2 = 4'd2, S_T3 = 4'd3, S_T4 = 4'd4, S_T5 = 4'd5,
                     S_CLR = 4'd6, S_RUN = 4'd7, S_BAD = 4'd8;

    // ------------------------------------------------------------ 頼みの列（台ごと）と、読んだ行を返す FIFO
    // 返す行の台：読みの頼みを出した順の列（clk_x1）
    reg tq [0:7];
    integer i;
    initial for (i = 0; i < 8; i = i + 1) tq[i] = 1'b0;
    reg [2:0] tw = 0, tr = 0;
    wire t_u = tq[tr];
    // 読んだ行は 1 段の register に受けてから台の FIFO に入れる（状態の解読と台の列の選びを、256 bit に広がる
    // 書込みの許可の道から外す。DR-256）
    reg         r_v = 1'b0, r_u = 1'b0;
    reg [255:0] r_d = 0;
    always @(posedge clk_x1) begin
        r_v <= rd_data_valid && s == S_RUN;
        r_u <= t_u;
        r_d <= rd_data;
    end
    wire [N-1:0] c_full, c_empty, c_re, r_empty;
    wire [36*N-1:0] c_q;
    genvar u;
    generate
        for (u = 0; u < N; u = u + 1) begin : g_u
            afifo #(.W(36), .AW(4)) cf (
                .wclk(clk48), .we(cv[u] && !c_full[u]),
                .wd({cw[u], ca[17 * u +: 17], cd[16 * u +: 16], cm[2 * u +: 2]}), .full(c_full[u]),
                .rclk(clk_x1), .re(c_re[u]), .rq(c_q[36 * u +: 36]), .empty(c_empty[u])
            );
            afifo #(.W(256), .AW(2)) rf (
                .wclk(clk_x1), .we(r_v && (N == 1 || r_u == u)), .wd(r_d), .full(),
                .rclk(clk48), .re(rr[u]), .rq(rd[256 * u +: 256]), .empty(r_empty[u])
            );
        end
    endgenerate
    assign cr = ~c_full;
    assign rv = ~r_empty;

    // ------------------------------------------------------------ DDR3 への頼み（clk_x1）
    // 次に出す頼みを 1 段の register（h_*）に置き、IP には register から渡す（FIFO の読出しとマスクの計算を、
    // IP への道から外す）
    reg        pol = 1'b1;                      // 1：wr_data_mask の 1 が書かない byte
    reg        bad = 1'b0;
    reg        okx = 1'b0;
    reg [12+UB:0] n = 0;                        // 0 にするバースト {台, 記憶, 行}
    // 台ごとの頼みの 1 段（p_*）：FIFO の先頭を register に受けてから台を選ぶ（FIFO の読出しと台の選びとマスクの
    // 計算を 1 周期に重ねない。DR-255）
    reg [N-1:0] p_v = 0;
    reg [36*N-1:0] p_q = 0;
    // 取る台：両方にあれば前に取らなかった方、片方だけならその方
    reg        last = 1'b1;
    wire       want0 = p_v[0];
    wire       want1 = (N > 1) && p_v[N - 1];
    wire       pick = (want0 && want1) ? ~last : want1;
    wire [35:0] q = p_q[36 * (N > 1 ? pick : 0) +: 36];
    wire       q_w = q[35];
    wire [12:0] q_b = {q[34], q[33:22]};        // {記憶, 行}（Staging RAM の行の上位は 0）
    wire [3:0] q_k = q[21:18];
    wire [15:0] q_d = q[17:2];
    wire [1:0] q_m = q[1:0];
    wire [31:0] q_e = ({30'd0, q_m[1], q_m[0]}) << {q_k, 1'b0};      // 書く byte

    reg        h_v = 1'b0, h_w = 1'b0;
    reg        h_u = 1'b0;                      // 台（N が 1 なら 0）
    reg [12:0] h_b = 0;
    reg [15:0] h_d = 0;
    reg [31:0] h_m = 0;
    wire go = h_v && cmd_ready && (!h_w || wr_data_rdy);
    wire ld = !h_v || go;                       // h に次の頼みを置ける
    assign cmd_en = go;
    assign cmd = h_w ? 3'b000 : 3'b001;
    assign addr = {1'b0, 11'd0, h_u && N > 1, h_b, 3'b000};
    assign wr_data = {16{h_d}};
    assign wr_data_mask = h_m;
    assign wr_data_en = go && h_w;
    wire take = ld && s == S_RUN && (want0 || want1);
    // 1 段が空くか、h に取られたら、FIFO の先頭を受ける
    wire [N-1:0] p_ld;
    generate
        for (u = 0; u < N; u = u + 1) begin : g_re
            assign p_ld[u] = !p_v[u] || (take && (N > 1 ? pick : 1'b0) == u);
            assign c_re[u] = p_ld[u] && s == S_RUN;
        end
    endgenerate
    integer k;
    always @(posedge clk_x1)
        for (k = 0; k < N; k = k + 1)
            if (p_ld[k]) begin
                p_v[k] <= s == S_RUN && !c_empty[k];
                p_q[36 * k +: 36] <= c_q[36 * k +: 36];
            end

    always @(posedge clk_x1) begin
        if (ld) begin
            h_v <= 1'b0;
            case (s)
                S_T1: begin h_v <= 1'b1; h_w <= 1'b1; h_u <= 1'b0; h_b <= TB; h_d <= 16'd0; h_m <= 32'd0; end
                S_T2: begin
                    h_v <= 1'b1; h_w <= 1'b1; h_u <= 1'b0; h_b <= TB; h_d <= 16'd0; h_m <= 32'hFFFF_FFFF;
                end
                S_T3: begin h_v <= 1'b1; h_w <= 1'b1; h_u <= 1'b0; h_b <= TB; h_d <= TV; h_m <= 32'hFFFF_FFFC; end
                S_T4: begin h_v <= 1'b1; h_w <= 1'b0; h_u <= 1'b0; h_b <= TB; end
                S_CLR: begin
                    h_v <= 1'b1; h_w <= 1'b1; h_u <= N > 1 && n[12 + UB]; h_b <= n[12:0]; h_d <= 16'd0;
                    h_m <= pol ? 32'd0 : 32'hFFFF_FFFF;
                end
                S_RUN: if (want0 || want1) begin
                    h_v <= 1'b1; h_w <= q_w; h_u <= pick; h_b <= q_b; h_d <= q_d; h_m <= pol ? ~q_e : q_e;
                    last <= pick;
                end
                default: ;
            endcase
        end
        // 読みの頼みを出したら台を列に入れ、行が返ったら出す
        if (go && !h_w && s == S_RUN) begin
            tq[tw] <= h_u;
            tw <= tw + 3'd1;
        end
        if (rd_data_valid && s == S_RUN) tr <= tr + 3'd1;
        // T1：全部 0（向きが 1 なら）。T2：全部 0（向きが 0 なら）。T3：向きが 1 なら語 0 だけ TV。T4：読む
        case (s)
            S_CAL: if (calib) s <= S_T1;
            S_T1, S_T2, S_T3, S_T4: if (ld) s <= s + 4'd1;
            S_T5: if (rd_data_valid) begin
                if (rd_data[15:0] == TV && rd_data[31:16] == 16'd0) begin
                    pol <= 1'b1; s <= S_CLR;
                end else if (rd_data[15:0] == 16'd0 && rd_data[31:16] == TV) begin
                    pol <= 1'b0; s <= S_CLR;
                end else begin
                    bad <= 1'b1; s <= S_BAD;
                end
                n <= 0;
            end
            S_CLR: if (ld) begin
                n <= n + 1'b1;
                if (&n) begin
                    okx <= 1'b1; s <= S_RUN;    // 後の頼みは 0 にする書込みの後に出る
                end
            end
            default: ;
        endcase
    end

    // ------------------------------------------------------------ 48 MHz に写す
    reg [4:0] s1 = 0, s2 = 0;
    always @(posedge clk48) begin
        s1 <= {calib, okx, pol, bad, okx};
        s2 <= s1;
    end
    assign ok = s2[0];
    assign st = s2[4:1];
endmodule

`default_nettype wire
