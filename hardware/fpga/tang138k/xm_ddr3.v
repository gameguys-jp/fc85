// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Mega 138K Dock：fc85 の 1 台の外の記憶の口（common/xmem.v の xm_*）を、Gowin の DDR3 の IP（1:4、100 MHz、
// 256 bit＝BL8 の 1 バースト）につなぐ（DR-253、DR-254）。
// - 行（16 語、32 B）は DDR3 の 1 バースト。バーストの番号は {記憶, 行 12 bit}（Main RAM は 4,096 行、Staging RAM
//   は 2,048 行）で、DDR3 の番地の下の方だけを使う。
// - 書込みは 1 語ずつ：語を 16 回並べた値を、その語の byte だけを許して書く（wr_data_mask）。
// - 頼みは 48 MHz から 100 MHz に FIFO（common/afifo.v。16 段）で渡し、出した順に行う。読んだ行は 100 MHz から
//   48 MHz に FIFO（4 段）で返す。xmem.v は読みを 2 つまでしか重ねないので、返す側は満ちない。
// - 較正の後、wr_data_mask の向き（1 が書かない byte か）を、使わないバーストに書いて読み返して確かめ（DR-252 では
//   [V]）、それに合わせて 2 つの記憶の全部を 0 にしてから ok を立てる（エミュレータの記憶の初期値は 0）。
//   向きが確かめられなければ ok を立てない（st の bad）。
// st（48 MHz に写したもの）：{較正済み, ok, 向き（1：マスクの 1 が書かない byte）, 確かめられない}
`default_nettype none

module xm_ddr3 (
    // fc85 の側（止めない 48 MHz）
    input  wire         clk48,
    output wire         ok,
    input  wire         cv,
    output wire         cr,
    input  wire         cw,
    input  wire [16:0]  ca,
    input  wire [15:0]  cd,
    input  wire [1:0]   cm,
    output wire         rv,
    input  wire         rr,
    output wire [255:0] rd,
    output wire [3:0]   st,
    // DDR3 の IP の側（clk_out、100 MHz）
    input  wire         clk_x1,
    input  wire         calib,
    input  wire         cmd_ready,
    output wire [2:0]   cmd,
    output wire         cmd_en,
    output wire [28:0]  addr,
    input  wire         wr_data_rdy,
    output wire [255:0] wr_data,
    output wire         wr_data_en,
    output wire [31:0]  wr_data_mask,
    input  wire [255:0] rd_data,
    input  wire         rd_data_valid
);
    localparam [12:0] TB = 13'h1FFF;            // 向きを確かめるバースト（Staging RAM の外）
    localparam [15:0] TV = 16'hA55A;

    // ------------------------------------------------------------ 頼みと読んだ行の FIFO
    wire c_full, c_empty, c_re;
    wire [35:0] c_q;
    afifo #(.W(36), .AW(4)) cf (
        .wclk(clk48), .we(cv && !c_full), .wd({cw, ca, cd, cm}), .full(c_full),
        .rclk(clk_x1), .re(c_re), .rq(c_q), .empty(c_empty)
    );
    assign cr = !c_full;

    reg [3:0] s = 4'd0;
    localparam [3:0] S_CAL = 4'd0, S_T1 = 4'd1, S_T2 = 4'd2, S_T3 = 4'd3, S_T4 = 4'd4, S_T5 = 4'd5,
                     S_CLR = 4'd6, S_RUN = 4'd7, S_BAD = 4'd8;
    wire r_full, r_empty;
    afifo #(.W(256), .AW(2)) rf (
        .wclk(clk_x1), .we(rd_data_valid && s == S_RUN), .wd(rd_data), .full(r_full),
        .rclk(clk48), .re(rr), .rq(rd), .empty(r_empty)
    );
    assign rv = !r_empty;

    // ------------------------------------------------------------ DDR3 への頼み（clk_x1）
    // 次に出す頼みを 1 段の register（h_*）に置き、IP には register から渡す（FIFO の読出しとマスクの計算を、
    // IP への道から外す）
    reg        pol = 1'b1;                      // 1：wr_data_mask の 1 が書かない byte
    reg        bad = 1'b0;
    reg        okx = 1'b0;
    reg [12:0] n = 0;                           // 0 にするバースト
    wire       q_w = c_q[35];
    wire [12:0] q_b = {c_q[34], c_q[33:22]};    // {記憶, 行}（Staging RAM の行の上位は 0）
    wire [3:0] q_k = c_q[21:18];
    wire [15:0] q_d = c_q[17:2];
    wire [1:0] q_m = c_q[1:0];
    wire [31:0] q_e = ({30'd0, q_m[1], q_m[0]}) << {q_k, 1'b0};      // 書く byte

    reg        h_v = 1'b0, h_w = 1'b0;
    reg [12:0] h_b = 0;
    reg [15:0] h_d = 0;
    reg [31:0] h_m = 0;
    wire go = h_v && cmd_ready && (!h_w || wr_data_rdy);
    wire ld = !h_v || go;                       // h に次の頼みを置ける
    assign cmd_en = go;
    assign cmd = h_w ? 3'b000 : 3'b001;
    assign addr = {1'b0, 12'd0, h_b, 3'b000};
    assign wr_data = {16{h_d}};
    assign wr_data_mask = h_m;
    assign wr_data_en = go && h_w;
    assign c_re = ld && s == S_RUN;

    always @(posedge clk_x1) begin
        if (ld) begin
            h_v <= 1'b0;
            case (s)
                S_T1: begin h_v <= 1'b1; h_w <= 1'b1; h_b <= TB; h_d <= 16'd0; h_m <= 32'd0; end
                S_T2: begin h_v <= 1'b1; h_w <= 1'b1; h_b <= TB; h_d <= 16'd0; h_m <= 32'hFFFF_FFFF; end
                S_T3: begin h_v <= 1'b1; h_w <= 1'b1; h_b <= TB; h_d <= TV; h_m <= 32'hFFFF_FFFC; end
                S_T4: begin h_v <= 1'b1; h_w <= 1'b0; h_b <= TB; end
                S_CLR: begin h_v <= 1'b1; h_w <= 1'b1; h_b <= n; h_d <= 16'd0; h_m <= pol ? 32'd0 : 32'hFFFF_FFFF; end
                S_RUN: if (!c_empty) begin
                    h_v <= 1'b1; h_w <= q_w; h_b <= q_b; h_d <= q_d; h_m <= pol ? ~q_e : q_e;
                end
                default: ;
            endcase
        end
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
                n <= 13'd0;
            end
            S_CLR: if (ld) begin
                n <= n + 13'd1;
                if (n == 13'h1FFF) begin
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
