// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Nano 20K：中の SDRAM（8 MiB）の試験。全部の語に、番地と回の数から決めた値を書き、読み返して比べる。
// 1 秒ごとに状態の行（回の数、食い違いの数、最初の食い違いの番地と値）を UART に送る。48 MHz で回す。
// 足の名前（O_sdram_*・IO_sdram_dq）は、パッケージの中の SDRAM につながる決まった名前。
`default_nettype none

module sdram_test (
    input  wire        clk,             // 27 MHz
    output wire [5:0]  led,
    output wire        uart_tx,
    output wire        O_sdram_clk,
    output wire        O_sdram_cke,
    output wire        O_sdram_cs_n,
    output wire        O_sdram_cas_n,
    output wire        O_sdram_ras_n,
    output wire        O_sdram_wen_n,
    output wire [3:0]  O_sdram_dqm,
    output wire [10:0] O_sdram_addr,
    output wire [1:0]  O_sdram_ba,
    inout  wire [31:0] IO_sdram_dq
);
    wire sys, lock;
    pll48 pll (.clkin(clk), .clkout(sys), .lock(lock));
    reg [3:0] rst_cnt = 4'd15;
    wire rst = rst_cnt != 0;
    always @(posedge sys) if (!lock) rst_cnt <= 4'd15; else if (rst) rst_cnt <= rst_cnt - 4'd1;

    wire ready, busy, ack;
    wire [15:0] rdata;
    reg req = 0, we = 0;
    reg [21:0] a = 0;
    reg [15:0] wd = 0;
    sdram mem (
        .clk(sys), .rst(rst), .ready(ready), .req(req), .we(we), .addr(a), .wdata(wd), .wmask(2'b11), .ref_ok(1'b1),
        .busy(busy), .ack(ack), .rdata(rdata),
        .sdram_clk(O_sdram_clk), .sdram_cke(O_sdram_cke), .sdram_cs_n(O_sdram_cs_n),
        .sdram_ras_n(O_sdram_ras_n), .sdram_cas_n(O_sdram_cas_n), .sdram_we_n(O_sdram_wen_n),
        .sdram_ba(O_sdram_ba), .sdram_a(O_sdram_addr), .sdram_dqm(O_sdram_dqm), .sdram_dq(IO_sdram_dq)
    );

    // 値：番地を混ぜ、回ごとに変える
    reg [15:0] pass = 0;
    function [15:0] pat(input [21:0] x, input [15:0] p);
        pat = x[15:0] ^ {x[21:16], x[21:12]} ^ (p * 16'h9E37) ^ {p[7:0], p[15:8]};
    endfunction

    localparam W = 0, R = 1, CHECK = 2;
    reg [1:0] ph = W;
    reg waiting = 0;
    reg [31:0] errors = 0, first_a = 0, first_d = 0, passes = 0;
    always @(posedge sys) begin
        req <= 1'b0;
        if (rst || !ready) begin
            ph <= W; a <= 0; waiting <= 1'b0;
        end else if (waiting) begin
            if (ack) begin
                waiting <= 1'b0;
                if (ph == R && rdata != pat(a, pass)) begin
                    if (errors == 0) begin
                        first_a <= {10'd0, a};
                        first_d <= {rdata, pat(a, pass)};
                    end
                    errors <= errors + 32'd1;
                end
                if (a == 22'h3FFFFF) begin
                    a <= 0;
                    if (ph == W) ph <= R;
                    else begin
                        ph <= W;
                        pass <= pass + 16'd1;
                        passes <= passes + 32'd1;
                    end
                end else begin
                    a <= a + 22'd1;
                end
            end
        end else if (!busy && !req) begin
            req <= 1'b1;
            we <= ph == W;
            wd <= pat(a, pass);
            waiting <= 1'b1;
        end
    end

    // 1 秒ごとの状態
    reg [25:0] sec_cnt = 0;
    reg send = 0;
    always @(posedge sys) begin
        send <= 1'b0;
        if (sec_cnt == 26'd47_999_999) begin
            sec_cnt <= 0;
            send <= 1'b1;
        end else begin
            sec_cnt <= sec_cnt + 26'd1;
        end
    end
    status_uart #(
        .LEN(96),
        .TPL("fc85 sdram_test ready=% pass=%%%%%%%% errors=%%%%%%%% first=%%%%%%%% data=%%%%%%%% addr=%%%%%%%%"),
        .NDIG(41),
        .DIV(417)               // 48 MHz ÷ 417 ＝ 115108 bit/s
    ) st (
        .clk(sys), .send(send),
        .v({3'b000, ready, passes, errors, first_a, first_d, 10'd0, a}),
        .tx(uart_tx)
    );

    assign led = ~{lock, ready, errors != 0, passes[2:0]};
endmodule

`default_nettype wire
