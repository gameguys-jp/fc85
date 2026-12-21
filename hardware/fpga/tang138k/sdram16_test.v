// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Mega 138K Dock の SDRAM の口（16 bit 幅の SDR SDRAM の子基板）の試験。挿した SDRAM が答えるか、大きさ
// （列と行の番地の幅）、読んだ値を取る時刻を調べてから、全部の語に値を書いて読み返すのを繰り返す。
// 50 MHz（水晶のまま）、CAS レイテンシ 2、1 語ずつの読み書き（バースト 1）。SDRAM のクロックは clk を反転して
// ODDR から出す（clk の立上りで出した命令と書く値を、半周期後の SDRAM の立上りが取る）。
// 手順：
//   1. 初期化：INIT_WAIT 周期（200 µs 以上）待ち、PRECHARGE ALL、AUTO REFRESH 8 回、モード（CL 2、BL 1）。
//   2. 較正：行 0 の 8 語に、隣どうしで全部の bit が逆になる値を書き、続けて読む。READ を出した縁から
//      0.5〜6 周期の 12 の時刻（clk の立上りと立下り）で DQ を取り、8 語とも合った時刻を P に出す。合った時刻
//      のうち、半周期後も合った最も早いものを使う（なければ合った最も早いもの。どれも合わなければ止まる）。
//   3. 大きさ：番地 0 と、番地の bit を 1 つだけ立てた 25 の番地（列 10 bit、バンク 2 bit、行 13 bit の並び）に
//      別の値を書いて読み返す。SDRAM が見ない線の bit は番地 0 に重なる。G に bit ごとの有無を出す。
//   4. 試験：G から決めた大きさの全部の語に、番地と回の数から決めた値を書き（256 語ずつ：行を開いて続けて
//      書き、閉じてから AUTO REFRESH を 1 回。約 5.5 µs ごと）、同じように読み返して比べるのを繰り返す。
// 状態の行は、UART に 1 文字届くたびに、送る（約 0.34 秒ごと）と止めるを切り替える（構成の直後は送らない）：
//   S 状態（bit 0 較正済み、1 大きさ済み、2 試験中、3 較正で合う時刻がない）、Q 使う時刻（P の bit の番号）、
//   P 較正で合った時刻（bit k は READ から (k+1)/2 周期。偶数の bit は立下り）、G 番地の bit の有無、
//   Z 大きさを調べたときの番地 0 の値、N 済んだ回、E 食い違った語、M 食い違った DQ の線、A 最初に食い違った
//   語の番地、V その値、X 正しい値
`default_nettype none

module sdram16_test #(
    parameter integer INIT_WAIT = 12000,    // 240 µs
    parameter integer MAXLOG = 25           // 試験する語の数の上限（2 の何乗。模擬で小さくする）
) (
    input  wire        clk,             // 50 MHz
    input  wire        uart_rx,
    output wire        uart_tx,
    output wire        O_sdram_clk,
    output reg         O_sdram_cs_n = 1'b1,
    output reg         O_sdram_ras_n = 1'b1,
    output reg         O_sdram_cas_n = 1'b1,
    output reg         O_sdram_wen_n = 1'b1,
    output reg  [1:0]  O_sdram_ba = 0,
    output reg  [12:0] O_sdram_addr = 0,
    output reg  [1:0]  O_sdram_dqm = 2'b11,
    inout  wire [15:0] IO_sdram_dq
);
    ODDR clkout (.Q0(O_sdram_clk), .Q1(), .D0(1'b0), .D1(1'b1), .TX(1'b0), .CLK(clk));

    reg [15:0] dq_out = 0;
    reg dq_oe = 1'b0;
    assign IO_sdram_dq = dq_oe ? dq_out : 16'bz;
    // DQ を立上りと立下りで取る。立下りの値は次の立上りで写す
    reg [15:0] dqp = 0, dqn = 0, dqn_p = 0;
    always @(posedge clk) dqp <= IO_sdram_dq;
    always @(negedge clk) dqn <= IO_sdram_dq;
    always @(posedge clk) dqn_p <= dqn;

    localparam [3:0] C_NOP = 4'b0111, C_ACT = 4'b0011, C_READ = 4'b0101, C_WRITE = 4'b0100,
                     C_PRE = 4'b0010, C_REF = 4'b0001, C_MRS = 4'b0000, C_INH = 4'b1111;

    // ------------------------------------------------------------ 値
    function [15:0] cal_v(input [2:0] k);
        case (k)
            3'd0: cal_v = 16'h5A3C;
            3'd1: cal_v = 16'hA5C3;
            3'd2: cal_v = 16'h0FF0;
            3'd3: cal_v = 16'hF00F;
            3'd4: cal_v = 16'h3355;
            3'd5: cal_v = 16'hCCAA;
            3'd6: cal_v = 16'h6699;
            default: cal_v = 16'h9966;
        endcase
    endfunction
    function [15:0] probe_v(input [4:0] k);         // k 0 は番地 0、k ≥ 1 は bit k-1 だけの番地
        probe_v = (k == 5'd0) ? 16'hA5A5 : {11'h618, k - 5'd1};
    endfunction
    function [24:0] probe_a(input [4:0] k);
        probe_a = (k == 5'd0) ? 25'd0 : (25'd1 << (k - 5'd1));
    endfunction
    function [15:0] pat(input [24:0] i, input [15:0] n);
        pat = i[15:0] ^ {i[24:16], i[24:18]} ^ {n[7:0], n[7:0]} ^ {16{n[0]}};
    endfunction

    // ------------------------------------------------------------ 手順
    localparam [2:0] PH_INIT = 3'd0, PH_CALW = 3'd1, PH_CALR = 3'd2, PH_PRW = 3'd3, PH_PRR = 3'd4,
                     PH_TW = 3'd5, PH_TR = 3'd6, PH_FAIL = 3'd7;
    localparam [2:0] E_IDLE = 3'd0, E_ACT = 3'd1, E_ACC = 3'd2, E_PRE = 3'd3, E_REF = 3'd4, E_DONE = 3'd5;
    reg [2:0]  ph = PH_INIT;
    reg [2:0]  st = E_IDLE;
    reg [15:0] w = 0;                   // 待ち（0 になるまで NOP）
    reg [3:0]  ini = 0;                 // 初期化の段
    reg [4:0]  pk = 0;                  // 大きさを調べる番地の番号
    reg [24:0] ti = 0;                  // 試験の 256 語の頭
    reg [15:0] pass = 0;
    reg [24:0] op_i = 0;                // 今の語（試験の通し番号。較正と大きさでは並びのままの番地）
    reg [8:0]  op_k = 0, op_n = 0;      // 行の中の何語目、何語
    reg        op_we = 1'b0;
    reg        raw = 1'b1;              // 番地を列 10 bit の並びで読む（較正と大きさ）
    reg        cw10 = 1'b1, rw13 = 1'b1;    // 試験の大きさ
    reg [3:0]  sel = 0;                 // 使う時刻（P の bit の番号）
    reg        sel_set = 1'b0;
    reg [15:0] r0 = 0;                  // 大きさを調べたときの番地 0 の値
    reg [24:0] pres = 0;                // 番地の bit の有無

    wire       c10 = raw || cw10;
    wire [9:0]  col_of = c10 ? op_i[9:0] : {1'b0, op_i[8:0]};
    wire [1:0]  bank_of = c10 ? op_i[11:10] : op_i[10:9];
    wire [12:0] row_of = c10 ? op_i[24:12] : op_i[23:11];
    wire [4:0]  tlog = (cw10 ? 5'd10 : 5'd9) + 5'd2 + (rw13 ? 5'd13 : 5'd12);
    localparam [4:0] ML = MAXLOG;
    wire [4:0]  tl = (tlog > ML) ? ML : tlog;
    wire [25:0] tsize = 26'd1 << tl;
    wire        last_chunk = ({1'b0, ti} + 26'd256) >= tsize;

    // 較正で合った時刻と、使う時刻の選び
    reg [11:0] okt = 12'hFFF;
    reg [3:0]  pick;
    reg        pick_ok;
    integer q;
    always @* begin
        pick = 0;
        pick_ok = 1'b0;
        for (q = 10; q >= 0; q = q - 1)
            if (okt[q] && okt[q+1]) begin pick = q[3:0]; pick_ok = 1'b1; end
        if (!pick_ok)
            for (q = 11; q >= 0; q = q - 1)
                if (okt[q]) begin pick = q[3:0]; pick_ok = 1'b1; end
    end

    // 読んだ語の印（READ を出した縁の次の縁で mk[0]。mk[j] が見える縁では、dqp は READ から j+1 周期の立上りの
    // 値、dqn_p は j+0.5 周期の立下りの値）
    reg [6:0]  mk = 0;
    reg [2:0]  mph [0:6];
    reg [24:0] mi [0:6];
    reg [4:0]  mkk [0:6];
    integer s;
    initial for (s = 0; s < 7; s = s + 1) begin mph[s] = 0; mi[s] = 0; mkk[s] = 0; end
    reg        rd_now = 1'b0;

    task cmd(input [3:0] c);
        {O_sdram_cs_n, O_sdram_ras_n, O_sdram_cas_n, O_sdram_wen_n} <= c;
    endtask

    always @(posedge clk) begin
        cmd(C_NOP);
        dq_oe <= 1'b0;
        rd_now <= 1'b0;
        if (w != 0) begin
            w <= w - 16'd1;
        end else if (ph == PH_INIT) begin
            case (ini)
                4'd0: begin cmd(C_INH); w <= INIT_WAIT[15:0]; ini <= 4'd1; end
                4'd1: begin cmd(C_PRE); O_sdram_addr <= 13'h400; w <= 16'd2; ini <= 4'd2; end
                4'd10: begin
                    cmd(C_MRS); O_sdram_ba <= 2'd0;
                    O_sdram_addr <= 13'b000_0_00_010_0_000;   // 書込みもバースト、CL 2、順に、BL 1
                    w <= 16'd3; ini <= 4'd11;
                end
                4'd11: begin O_sdram_dqm <= 2'b00; ph <= PH_CALW; end
                default: begin cmd(C_REF); w <= 16'd5; ini <= ini + 4'd1; end    // 2〜9：AUTO REFRESH 8 回
            endcase
        end else begin
            case (st)
                E_IDLE: begin
                    op_k <= 0;
                    case (ph)
                        PH_CALW, PH_CALR: begin
                            raw <= 1'b1; op_i <= 0; op_n <= 9'd8; op_we <= ph == PH_CALW; st <= E_ACT;
                        end
                        PH_PRW, PH_PRR: begin
                            raw <= 1'b1; op_i <= probe_a(pk); op_n <= 9'd1; op_we <= ph == PH_PRW; st <= E_ACT;
                        end
                        PH_TW, PH_TR: begin
                            raw <= 1'b0; op_i <= ti; op_n <= 9'd256; op_we <= ph == PH_TW; st <= E_ACT;
                        end
                        default: ;              // PH_FAIL：止まる
                    endcase
                end
                E_ACT: begin
                    cmd(C_ACT); O_sdram_ba <= bank_of; O_sdram_addr <= row_of;
                    w <= 16'd1; st <= E_ACC;
                end
                E_ACC: begin
                    cmd(op_we ? C_WRITE : C_READ);
                    O_sdram_ba <= bank_of;
                    O_sdram_addr <= {3'b000, col_of};
                    if (op_we) begin
                        dq_oe <= 1'b1;
                        dq_out <= (ph == PH_CALW) ? cal_v(op_k[2:0]) :
                                  (ph == PH_PRW) ? probe_v(pk) : pat(op_i, pass);
                    end else begin
                        rd_now <= 1'b1;
                    end
                    op_k <= op_k + 9'd1;
                    op_i <= op_i + 25'd1;
                    if (op_k + 9'd1 == op_n) begin
                        w <= 16'd8; st <= E_PRE;
                    end
                end
                E_PRE: begin cmd(C_PRE); O_sdram_addr <= 13'h400; w <= 16'd1; st <= E_REF; end
                E_REF: begin cmd(C_REF); w <= 16'd4; st <= E_DONE; end
                E_DONE: begin
                    st <= E_IDLE;
                    case (ph)
                        PH_CALW: ph <= PH_CALR;
                        PH_CALR: begin
                            sel <= pick; sel_set <= pick_ok;
                            ph <= pick_ok ? PH_PRW : PH_FAIL;
                            pk <= 0;
                        end
                        PH_PRW: begin pk <= pk + 5'd1; if (pk == 5'd25) begin pk <= 0; ph <= PH_PRR; end end
                        PH_PRR: begin
                            pk <= pk + 5'd1;
                            if (pk == 5'd25) begin
                                cw10 <= pres[9]; rw13 <= pres[24];
                                ti <= 0; ph <= PH_TW;
                            end
                        end
                        PH_TW: begin ti <= ti + 25'd256; if (last_chunk) begin ti <= 0; ph <= PH_TR; end end
                        PH_TR: begin
                            ti <= ti + 25'd256;
                            if (last_chunk) begin ti <= 0; pass <= pass + 16'd1; ph <= PH_TW; end
                        end
                        default: ;
                    endcase
                end
                default: st <= E_IDLE;
            endcase
        end
    end

    // ------------------------------------------------------------ 読んだ値
    // READ を出した縁の印と、その語の番号・手順を並べて送る
    always @(posedge clk) begin
        mk <= {mk[5:0], rd_now};
        mph[0] <= ph;
        mi[0] <= op_i - 25'd1;          // rd_now を立てた縁で op_i は 1 つ進めた
        mkk[0] <= (ph == PH_PRR) ? pk : {2'b00, op_k[2:0] - 3'd1};
        for (s = 1; s < 7; s = s + 1) begin
            mph[s] <= mph[s-1];
            mi[s] <= mi[s-1];
            mkk[s] <= mkk[s-1];
        end
    end

    // 較正：12 の時刻で比べる（印 j の段の値は、READ から j+1 周期の立上りと j+0.5 周期の立下り）
    integer j;
    always @(posedge clk) begin
        for (j = 0; j < 6; j = j + 1)
            if (mk[j] && mph[j] == PH_CALR) begin
                if (dqn_p != cal_v(mkk[j][2:0])) okt[2*j] <= 1'b0;
                if (dqp != cal_v(mkk[j][2:0])) okt[2*j+1] <= 1'b0;
            end
    end

    // 使う時刻の値
    wire [2:0]  sj = sel[3:1];
    wire        got_v = sel_set && mk[sj];
    wire [15:0] got = sel[0] ? dqp : dqn_p;
    wire [2:0]  gph = mph[sj];
    wire [24:0] gi = mi[sj];
    wire [4:0]  gk = mkk[sj];

    // 大きさ：番地 0 の値 r0 と、bit ごとの有無
    always @(posedge clk) begin
        if (got_v && gph == PH_PRR) begin
            if (gk == 5'd0) r0 <= got;
            else pres[gk - 5'd1] <= (got == probe_v(gk)) && (r0 != probe_v(gk));
        end
    end

    // 試験の比べ
    reg [31:0] errs = 0;
    reg [15:0] emask = 0, fv = 0, fx = 0;
    reg [24:0] fa = 0;
    wire [15:0] exp_v = pat(gi, pass);
    always @(posedge clk) begin
        if (got_v && gph == PH_TR && got != exp_v) begin
            errs <= errs + 32'd1;
            emask <= emask | (got ^ exp_v);
            if (errs == 0) begin fa <= gi; fv <= got; fx <= exp_v; end
        end
    end

    // ------------------------------------------------------------ 状態の行
    wire ask;
    uart_rx #(.DIV(434)) urx (.clk(clk), .rx(uart_rx), .data(), .valid(ask));
    reg talk = 1'b0, send = 1'b0;
    reg [23:0] tick = 0;
    always @(posedge clk) begin
        send <= 1'b0;
        if (ask) talk <= ~talk;
        tick <= tick + 24'd1;
        if (talk && tick == 24'd0) send <= 1'b1;
    end
    wire [3:0] stat = {ph == PH_FAIL, ph == PH_TW || ph == PH_TR, ph >= PH_TW && ph != PH_FAIL, sel_set};
    status_uart #(
        .LEN(72),
        .TPL("S% Q% P%%% G%%%%%%% Z%%%% N%%%% E%%%%%%%% M%%%% A%%%%%%% V%%%% X%%%%"),
        .NDIG(47),
        .DIV(434)
    ) stu (
        .clk(clk), .send(send),
        .v({stat, sel, okt, 3'b000, pres, r0, pass, errs, emask, 3'b000, fa, fv, fx}),
        .tx(uart_tx)
    );
endmodule

`default_nettype wire
