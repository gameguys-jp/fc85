// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Mega 138K Dock の DDR3（1 GiB、32 bit、DDR3-800）を確かめる。Gowin の DDR3 の IP（コントローラと PHY、
// 400 MHz、1:4。build.py が Gowin のインストール先から写し、tang138k/ddr3_ip の設定で組む）を置き、全体に番地を
// 埋め込んだ値を書いて読み返すのを繰り返す。周ごとに値を変える（そのまま、反転、0101…、1010…）。
// 各周の終わりに、1 回ずつの待ち時間を測る：ばらばらの番地を 1 回ずつ読む（下半分）のと、ばらばらの番地に
// 書いた直後に同じ番地を読む（上半分）のを、それぞれ 32,768 回。待ち時間は、出そうとしたサイクルから値が
// 届いたサイクルまで（100 MHz。リフレッシュに重なった回も含む）。読んだ値も比べる。
// 状態の行は PC から 1 バイト受けるたびに送る・止めるを切り替える（構成の直後は送らない。OI-145）。
//   D: {生きている, PLL のロック, 0, 較正済み}  N: 済んだ周  E: 食い違ったバースト（累計）
//   M: 食い違ったビット（DQ の線ごと）  A: 最初に食い違ったバーストの番号
//   W: 書く周のサイクル数（100 MHz）  R: 読む周のサイクル数  T: 較正までのサイクル数
//   L: 読むだけの待ちの {最小, 最大, 平均}  Q: 書いた直後に読む待ちの {最小, 最大, 平均}（サイクル数、255 で止める）
//   O: 待ちが 24・32・48 サイクルを超えた回数（読むだけと書いて読むの合計、累計。各 16 bit で止める）
// 「生きている」が 0 なら、IP の 100 MHz（clk_out）が動いておらず、ほかの欄は古い。
`default_nettype none

module ddr3_test (
    input  wire        clk,             // 50 MHz
    input  wire        uart_rx,
    output wire        uart_tx,
    output wire [14:0] ddr_addr,
    output wire [2:0]  ddr_bank,
    output wire        ddr_cs,
    output wire        ddr_ras,
    output wire        ddr_cas,
    output wire        ddr_we,
    output wire        ddr_ck,
    output wire        ddr_ck_n,
    output wire        ddr_cke,
    output wire        ddr_odt,
    output wire        ddr_reset_n,
    output wire [3:0]  ddr_dm,
    inout  wire [31:0] ddr_dq,
    inout  wire [3:0]  ddr_dqs,
    inout  wire [3:0]  ddr_dqs_n
);
    localparam integer NB = 25;         // バーストの番号の幅（1 GiB / 32 B。番地は {rank, bank, row, col}）
    localparam [31:0] LSEED = 32'h0F0F_0F0F;    // 書いて読むときの値の変え方

    // ------------------------------------------------------------ PLL と DDR3 の IP
    wire pll_lock, memory_clk, pll_stop, clk_x1;
    pll_ddr3 u_pll (.clkin(clk), .enclk2(pll_stop), .clkout2(memory_clk), .lock(pll_lock));

    wire         cmd_ready, wr_data_rdy, rd_data_valid, rd_data_end, calib;
    wire         sr_ack, ref_ack, ddr_rst;
    wire [255:0] rd_data;
    wire         cmd_en, wr_go;
    wire [2:0]   cmd;
    wire [28:0]  addr;
    wire [255:0] wr_data;
    DDR3_Memory_Interface_Top u_ddr3 (
        .memory_clk(memory_clk), .pll_stop(pll_stop), .clk(clk), .rst_n(1'b1),
        .cmd_ready(cmd_ready), .cmd(cmd), .cmd_en(cmd_en), .addr(addr),
        .wr_data_rdy(wr_data_rdy), .wr_data(wr_data), .wr_data_en(wr_go), .wr_data_end(wr_go),
        .wr_data_mask(32'd0),
        .rd_data(rd_data), .rd_data_valid(rd_data_valid), .rd_data_end(rd_data_end),
        .sr_req(1'b0), .ref_req(1'b0), .sr_ack(sr_ack), .ref_ack(ref_ack),
        .init_calib_complete(calib), .clk_out(clk_x1), .pll_lock(pll_lock), .burst(1'b0),
        .ddr_rst(ddr_rst),
        .O_ddr_addr(ddr_addr), .O_ddr_ba(ddr_bank), .O_ddr_cs_n(ddr_cs), .O_ddr_ras_n(ddr_ras),
        .O_ddr_cas_n(ddr_cas), .O_ddr_we_n(ddr_we), .O_ddr_clk(ddr_ck), .O_ddr_clk_n(ddr_ck_n),
        .O_ddr_cke(ddr_cke), .O_ddr_odt(ddr_odt), .O_ddr_reset_n(ddr_reset_n), .O_ddr_dqm(ddr_dm),
        .IO_ddr_dq(ddr_dq), .IO_ddr_dqs(ddr_dqs), .IO_ddr_dqs_n(ddr_dqs_n)
    );

    // ------------------------------------------------------------ 試験（clk_x1、100 MHz）
    // バースト b の語 k（32 bit）は {b, k, 4'hA} ^ seed。b が全部の番地の線を通るので、線が足りずに
    // 別の番地に重なれば、あとで書いた値が読めて食い違う。
    function [255:0] pat;
        input [NB-1:0] b;
        input [31:0]   s;
        begin
            pat = {{b, 3'd7, 4'hA} ^ s, {b, 3'd6, 4'hA} ^ s, {b, 3'd5, 4'hA} ^ s, {b, 3'd4, 4'hA} ^ s,
                   {b, 3'd3, 4'hA} ^ s, {b, 3'd2, 4'hA} ^ s, {b, 3'd1, 4'hA} ^ s, {b, 3'd0, 4'hA} ^ s};
        end
    endfunction

    // 0 較正待ち、1 書く、2 読む、3 読んだ値の比べ終わりを待つ、4 待ち（読むだけ）、5 待ち（書いて読む）
    reg [2:0]    st = 3'd0;
    reg [NB:0]   wi = 0;                // 次に出すバースト
    reg [NB:0]   ri = 0;                // 次に届くバースト
    reg [31:0]   seed = 32'd0;
    reg [15:0]   passes = 0;
    reg [31:0]   errs = 0, mask = 0, wcyc = 0, rcyc = 0, cyc = 0, tcal = 0;
    reg [NB-1:0] first = 0;
    reg [3:0]    drain = 0;

    // 待ち時間：ph 0 書く（5 だけ）、1 読みを出す、2 届くのを待つ
    reg [1:0]    ph = 2'd0;
    reg [15:0]   ln = 0;                // 測った回数
    reg [31:0]   lfsr = 32'd1;
    reg [7:0]    lc = 0;                // 今の待ち
    reg [7:0]    l1min = 8'hFF, l1max = 0, l2min = 8'hFF, l2max = 0, l1avg = 0, l2avg = 0;
    reg [23:0]   lsum = 0;
    reg [15:0]   o24 = 0, o32 = 0, o48 = 0;
    wire [NB-1:0] lb = {st == 3'd5, lfsr[NB-2:0]};      // 読むだけは下半分、書いて読むは上半分

    // 命令は cmd_ready（書くときは wr_data_rdy も）の立っているサイクルに出し、書く値は同じサイクルに渡す
    wire   lat    = (st == 3'd4) || (st == 3'd5);
    wire   wr_seq = (st == 3'd1) && !wi[NB];
    wire   wr_lat = (st == 3'd5) && (ph == 2'd0);
    wire   rd_seq = (st == 3'd2) && !wi[NB];
    wire   rd_lat = lat && (ph == 2'd1);
    assign wr_go  = (wr_seq || wr_lat) && cmd_ready && wr_data_rdy;
    wire   rd_go  = (rd_seq || rd_lat) && cmd_ready;
    assign cmd_en = wr_go || rd_go;
    assign cmd    = (wr_seq || wr_lat) ? 3'b000 : 3'b001;
    assign addr   = {1'b0, lat ? lb : wi[NB-1:0], 3'b000};
    assign wr_data = lat ? pat(lb, seed ^ LSEED) : pat(wi[NB-1:0], seed);

    // 読んだ値：1 段で取り、2 段で比べ、3 段で数える（読んだ値は出した順に届く）
    reg          v1 = 0, v2 = 0;
    reg [255:0]  d1 = 0;
    reg [NB-1:0] b1 = 0, b2 = 0;
    reg [31:0]   s1 = 0;
    reg [31:0]   x2 = 0;
    wire [255:0] dx = d1 ^ pat(b1, s1);
    wire         got = rd_data_valid && (st == 3'd2 || lat);
    wire [7:0]   lc1 = (lc == 8'hFF) ? lc : lc + 8'd1;  // 待ちを 1 つ進めた値（255 で止める）

    always @(posedge clk_x1) begin
        v1 <= got;
        d1 <= rd_data;
        b1 <= lat ? lb : ri[NB-1:0];
        s1 <= (st == 3'd5) ? seed ^ LSEED : seed;
        if ((st == 3'd2) && rd_data_valid) ri <= ri + 1'b1;
        v2 <= v1;
        b2 <= b1;
        x2 <= dx[31:0] | dx[63:32] | dx[95:64] | dx[127:96] | dx[159:128] | dx[191:160] | dx[223:192] | dx[255:224];
        if (v2 && x2 != 32'd0) begin
            if (errs == 32'd0) first <= b2;
            if (errs != 32'hFFFF_FFFF) errs <= errs + 32'd1;
            mask <= mask | x2;
        end

        if (cmd_en && !lat) wi <= wi + 1'b1;
        cyc <= cyc + 32'd1;
        case (st)
            3'd0: begin
                if (calib) begin
                    st <= 3'd1; cyc <= 32'd0; wi <= 0; ri <= 0;
                end else begin
                    tcal <= tcal + 32'd1;
                end
            end
            3'd1: if (wi[NB]) begin
                st <= 3'd2; wcyc <= cyc; cyc <= 32'd0; wi <= 0; ri <= 0;
            end
            3'd2: if (ri[NB]) begin
                st <= 3'd3; drain <= 4'd0;
            end
            3'd3: begin
                drain <= drain + 4'd1;
                if (&drain) begin
                    st <= 3'd4; rcyc <= cyc; ph <= 2'd1; ln <= 0; lc <= 0; lsum <= 0;
                end
            end
            default: begin              // 4・5：待ち時間
                if (ph == 2'd0) begin
                    if (wr_go) begin
                        ph <= 2'd1; lc <= 0;
                    end
                end else begin
                    lc <= lc1;
                    if (ph == 2'd1 && rd_go) ph <= 2'd2;
                    if (ph == 2'd2 && rd_data_valid) begin
                        // lc は出そうとしたサイクルからの経過（値が届いたこのサイクルまで）
                        lsum <= lsum + lc;
                        if (lc > 8'd24 && o24 != 16'hFFFF) o24 <= o24 + 16'd1;
                        if (lc > 8'd32 && o32 != 16'hFFFF) o32 <= o32 + 16'd1;
                        if (lc > 8'd48 && o48 != 16'hFFFF) o48 <= o48 + 16'd1;
                        if (st == 3'd4) begin
                            if (lc < l1min) l1min <= lc;
                            if (lc > l1max) l1max <= lc;
                        end else begin
                            if (lc < l2min) l2min <= lc;
                            if (lc > l2max) l2max <= lc;
                        end
                        lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
                        ln <= ln + 16'd1;
                        lc <= 0;
                        ph <= (st == 3'd5) ? 2'd0 : 2'd1;
                        if (ln == 16'd32767) begin
                            ln <= 0; lsum <= 0;
                            if (st == 3'd4) begin
                                l1avg <= (lsum + lc) >> 15;
                                st <= 3'd5; ph <= 2'd0;
                            end else begin
                                l2avg <= (lsum + lc) >> 15;
                                st <= 3'd1; cyc <= 32'd0; wi <= 0; ri <= 0;
                                passes <= passes + 16'd1;
                                case (passes[1:0])
                                    2'd0: seed <= 32'hFFFF_FFFF;
                                    2'd1: seed <= 32'h5555_5555;
                                    2'd2: seed <= 32'hAAAA_AAAA;
                                    default: seed <= 32'h0000_0000;
                                endcase
                            end
                        end
                    end
                end
            end
        endcase
    end

    // ------------------------------------------------------------ 状態の行（clk、50 MHz）
    // clk の側が頼み（req を反転）、clk_x1 の側が値を hold に写して ack を返す。clk_x1 が動いていなければ、
    // 待ちきって「生きている」を 0 にして送る。
    localparam integer NDIG = 77;
    reg [NDIG*4-4:0] hold = 0;          // 較正済み、N、E、M、A、W、R、T、L、Q、O（305 bit）
    reg [2:0] req_s = 0;
    reg ack = 1'b0, req = 1'b0;
    always @(posedge clk_x1) begin
        req_s <= {req_s[1:0], req};
        if (req_s[2] != ack) begin
            hold <= {calib, passes, errs, mask, {(32 - NB){1'b0}}, first, wcyc, rcyc, tcal,
                     l1min, l1max, l1avg, l2min, l2max, l2avg, o24, o32, o48};
            ack <= req_s[2];
        end
    end

    wire ask;
    uart_rx #(.DIV(434)) urx (.clk(clk), .rx(uart_rx), .data(), .valid(ask));
    reg talk = 1'b0, pend = 1'b0, alive = 1'b0, send = 1'b0;
    reg [2:0]  ack_s = 0;
    reg [23:0] tick = 0;
    reg [15:0] wait_c = 0;
    always @(posedge clk) begin
        ack_s <= {ack_s[1:0], ack};
        send <= 1'b0;
        if (ask) talk <= ~talk;
        tick <= tick + 24'd1;
        if (!pend && talk && tick == 24'd0) begin
            req <= ~req; pend <= 1'b1; wait_c <= 16'd0;
        end
        if (pend) begin
            wait_c <= wait_c + 16'd1;
            if (ack_s[2] == req) begin
                pend <= 1'b0; send <= 1'b1; alive <= 1'b1;
            end else if (&wait_c) begin
                pend <= 1'b0; send <= 1'b1; alive <= 1'b0;
            end
        end
    end
    status_uart #(
        .LEN(98),
        .TPL("D% N%%%% E%%%%%%%% M%%%%%%%% A%%%%%%%% W%%%%%%%% R%%%%%%%% T%%%%%%%% L%%%%%% Q%%%%%% O%%%%%%%%%%%%"),
        .NDIG(NDIG),
        .DIV(434)
    ) stu (
        .clk(clk), .send(send),
        .v({alive, pll_lock, 1'b0, hold}),
        .tx(uart_tx)
    );
endmodule

`default_nettype wire
