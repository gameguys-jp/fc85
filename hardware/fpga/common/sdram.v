// SPDX-License-Identifier: CERN-OHL-P-2.0
// SDR SDRAM（32 bit 幅、4 バンク×2048 行×256 列。GW2AR-18 の中の 64 Mbit）の 16 bit の口。1 度に 1 つの
// 読み書きを、行を開いて自動のプリチャージ付きで済ませる。頼みは受けた周期に ACT を出す。
// 自動のリフレッシュは REFRESH クロックごとに要求を立て、ref_ok が 1 の周期に頼みがなければ出す
// （使う側が、頼みの来ない時刻を ref_ok で教える。いつでもよければ 1）。
// SDRAM のクロックは clk を反転して ODDR から出す。読んだ値は clk の立下りで取り、READ を出してから RLAT
// クロック後の立上りで渡す（48 MHz で CL 2 なら、READ から 3.5 周期後の立下りが値の窓の真ん中に近い）。
// 時刻（48 MHz）：req の周期の終わりに ACT、2 周期後に READ、その 4 周期後に ack と rdata。busy の間は
// req を出さない。
// 番地（16 bit の語）：bit 0 は 32 bit の上下、bit 8–1 は列、bit 19–9 は行、bit 21–20 はバンク。
`default_nettype none

module sdram #(
    parameter integer INIT_WAIT = 10000,  // 電源の後の待ち（200 µs 以上）
    parameter integer REFRESH = 370,      // リフレッシュの間隔（7.8 µs 以下）
    parameter integer RLAT = 4,           // READ から値を渡すまで（CL 2 ＋ 往復の遅れ）
    parameter integer T_RFC = 5,
    parameter integer T_RP = 2,
    parameter integer T_RCD = 2,
    parameter integer T_WR = 2
) (
    input  wire        clk,
    input  wire        rst,
    output reg         ready = 1'b0,     // 初期化が済んだ
    input  wire        req,              // busy でないときの 1 クロック
    input  wire        we,
    input  wire [21:0] addr,
    input  wire [15:0] wdata,
    input  wire [1:0]  wmask,            // 書き込むバイト（1 が書く）：{上位, 下位}
    input  wire        ref_ok,
    output wire        busy,
    output reg         ack = 1'b0,       // 済んだ 1 クロック（読出しは rdata が有効）
    output reg  [15:0] rdata = 0,

    output wire        sdram_clk,
    output wire        sdram_cke,
    output reg         sdram_cs_n = 1'b1,
    output reg         sdram_ras_n = 1'b1,
    output reg         sdram_cas_n = 1'b1,
    output reg         sdram_we_n = 1'b1,
    output reg  [1:0]  sdram_ba = 0,
    output reg  [10:0] sdram_a = 0,
    output reg  [3:0]  sdram_dqm = 4'hF,
    inout  wire [31:0] sdram_dq
);
    // SDRAM のクロックは反転して出す：clk の立上りで出した命令と書く値を、半周期後の SDRAM の立上りが取る
    ODDR clkout (.Q0(sdram_clk), .Q1(), .D0(1'b0), .D1(1'b1), .TX(1'b0), .CLK(clk));
    assign sdram_cke = 1'b1;

    reg [31:0] dq_out = 0;
    reg dq_oe = 0;
    assign sdram_dq = dq_oe ? dq_out : 32'bz;

    // 読んだ値は clk の立下りで取る（SDRAM が値を出す窓の真ん中に近い）
    reg [31:0] dq_neg = 0;
    always @(negedge clk) dq_neg <= sdram_dq;

    localparam [3:0] C_NOP = 4'b0111, C_ACT = 4'b0011, C_READ = 4'b0101, C_WRITE = 4'b0100,
                     C_PRE = 4'b0010, C_REF = 4'b0001, C_MRS = 4'b0000;
    task cmd(input [3:0] c);
        {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} <= c;
    endtask

    localparam S_INIT = 0, S_PRE_ALL = 1, S_INIT_REF = 2, S_MRS = 3, S_IDLE = 4, S_RW = 5, S_WAIT = 6;
    reg [3:0] s = S_INIT;
    reg [15:0] t = 0;              // 待ちの残り
    reg [3:0] n = 0;
    reg [15:0] rcnt = 0;
    reg ref_due = 0;
    reg op_we = 0;
    reg [21:0] op_a = 0;
    reg [15:0] op_d = 0;
    reg [1:0] op_m = 0;
    reg [7:0] rpipe = 0;           // 読出しの値を渡す時刻
    reg pend = 0;                  // 受けて、まだ始めていない頼み
    assign busy = !ready || pend || s != S_IDLE || t != 0;

    always @(posedge clk) begin
        ack <= 1'b0;
        cmd(C_NOP);
        if (req) begin
            op_we <= we; op_a <= addr; op_d <= wdata; op_m <= wmask;
            pend <= 1'b1;
        end
        if (rcnt == REFRESH - 1) begin
            rcnt <= 0;
            if (ready) ref_due <= 1'b1;
        end else begin
            rcnt <= rcnt + 16'd1;
        end
        // 読出しの値（READ から RLAT クロック後）
        rpipe <= {rpipe[6:0], 1'b0};
        if (rpipe[RLAT - 1]) begin
            rdata <= op_a[0] ? dq_neg[31:16] : dq_neg[15:0];
            ack <= 1'b1;
        end
        if (rst) begin
            s <= S_INIT; t <= INIT_WAIT; ready <= 1'b0; ref_due <= 1'b0; dq_oe <= 1'b0; pend <= 1'b0;
            sdram_dqm <= 4'hF;
        end else if (t != 0) begin
            t <= t - 16'd1;
        end else begin
            case (s)
            S_INIT: begin
                cmd(C_PRE); sdram_a[10] <= 1'b1;      // すべてのバンクを閉じる
                t <= T_RP; s <= S_PRE_ALL; n <= 4'd8;
            end
            S_PRE_ALL, S_INIT_REF: begin
                if (n != 0) begin
                    cmd(C_REF); t <= T_RFC; n <= n - 4'd1; s <= S_INIT_REF;
                end else begin
                    // バースト 1、順、CAS レイテンシ 2
                    cmd(C_MRS); sdram_ba <= 2'b00; sdram_a <= 11'b000_0_010_0_000;
                    t <= 3; s <= S_MRS;
                end
            end
            S_MRS: begin
                ready <= 1'b1; s <= S_IDLE;
            end
            S_IDLE: begin
                if (req || pend) begin
                    pend <= 1'b0;
                    cmd(C_ACT);
                    sdram_ba <= req ? addr[21:20] : op_a[21:20];
                    sdram_a <= req ? addr[19:9] : op_a[19:9];
                    t <= T_RCD - 1; s <= S_RW;
                end else if (ref_due && ref_ok) begin
                    cmd(C_REF); ref_due <= 1'b0; t <= T_RFC;
                end
            end
            S_RW: begin
                sdram_a <= {3'b100, op_a[8:1]};      // A10＝1：自動のプリチャージ
                if (op_we) begin
                    cmd(C_WRITE);
                    dq_out <= {op_d, op_d};
                    dq_oe <= 1'b1;
                    sdram_dqm <= op_a[0] ? {~op_m, 2'b11} : {2'b11, ~op_m};
                    t <= T_WR + T_RP; s <= S_WAIT;
                end else begin
                    cmd(C_READ);
                    sdram_dqm <= 4'h0;
                    rpipe[0] <= 1'b1;
                    t <= RLAT + T_RP; s <= S_WAIT;
                end
            end
            S_WAIT: begin
                if (op_we) ack <= 1'b1;
                dq_oe <= 1'b0;
                sdram_dqm <= 4'hF;
                s <= S_IDLE;
            end
            default: s <= S_IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
