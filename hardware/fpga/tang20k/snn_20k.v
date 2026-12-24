// SPDX-License-Identifier: CERN-OHL-P-2.0
// Tang Nano 20K：SNN の 1 刻みを計算する板（common/snn_core.v）。重みは中の SDRAM に置き、USB の UART（1 Mbit/s）で
// PC から入力を受け、スパイクと出力を返す。48 MHz。
`default_nettype none

module snn_20k (
    input  wire        clk,             // 27 MHz
    output wire [5:0]  led,
    input  wire        uart_rx,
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

    wire ready, busy, ack, req, we;
    wire [21:0] a;
    wire [15:0] wd, rd;
    sdram mem (
        .clk(sys), .rst(rst), .ready(ready), .req(req), .we(we), .addr(a), .wdata(wd), .wmask(2'b11), .ref_ok(1'b1),
        .busy(busy), .ack(ack), .rdata(rd),
        .sdram_clk(O_sdram_clk), .sdram_cke(O_sdram_cke), .sdram_cs_n(O_sdram_cs_n),
        .sdram_ras_n(O_sdram_ras_n), .sdram_cas_n(O_sdram_cas_n), .sdram_we_n(O_sdram_wen_n),
        .sdram_ba(O_sdram_ba), .sdram_a(O_sdram_addr), .sdram_dqm(O_sdram_dqm), .sdram_dq(IO_sdram_dq)
    );

    wire rx_v, tx_go, tx_busy, running;
    wire [7:0] rx_d, tx_d;
    uart_rx #(.DIV(48)) rx (.clk(sys), .rx(uart_rx), .data(rx_d), .valid(rx_v));
    uart_tx #(.DIV(48)) tx (.clk(sys), .go(tx_go), .data(tx_d), .busy(tx_busy), .tx(uart_tx));
    snn_core core (
        .clk(sys), .rst(rst || !ready), .rx_v(rx_v), .rx_d(rx_d), .tx_go(tx_go), .tx_d(tx_d), .tx_busy(tx_busy),
        .m_req(req), .m_we(we), .m_a(a), .m_wd(wd), .m_busy(busy), .m_ack(ack), .m_rd(rd), .running(running)
    );

    // LED：0 時計、1 SDRAM、2 計算の間（見えるように伸ばす）
    reg [21:0] hold = 0;
    always @(posedge sys) if (running) hold <= 22'h3FFFFF; else if (hold != 0) hold <= hold - 22'd1;
    assign led = ~{3'b000, hold != 0, ready, lock};
endmodule

`default_nettype wire