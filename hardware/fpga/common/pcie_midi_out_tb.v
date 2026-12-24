// SPDX-License-Identifier: CERN-OHL-P-2.0
// pcie_ctl の MIDI OUT の試験台：台の線に byte を送り、それが着く周期の前後 8 周期のどこで語（m_w）を取っても、
// どの byte もちょうど 1 度だけ語に出る（DR-282）。語の取り方は common/pcie_app.v と同じ：m_w を写した次の周期に
// m_take が立つ。2 台目の線は 1 台目より OFS 周期遅らせ、片方だけに届く周期も通る。
`timescale 1ns/1ps
`default_nettype none

module pcie_midi_out_tb;
    parameter integer OFS = 2;
    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg go = 1'b0;
    reg [7:0] b = 8'd0;
    wire line, busy;
    uart_tx #(.DIV(3200)) s (.clk(clk), .go(go), .data(b), .busy(busy), .tx(line));
    reg [OFS:0] dl = {(OFS + 1){1'b1}};
    always @(posedge clk) dl <= {dl[OFS-1:0], line};

    reg m_take = 1'b0, m_now = 1'b0;
    reg [31:0] mw = 32'd0;
    wire [31:0] m_w;
    pcie_ctl dut (.clk(clk), .up(1'b1), .w_v(1'b0), .w_a(6'd0), .w_d(32'd0), .r_a(4'd0), .r_d(), .m_take(m_take), .m_w(m_w),
                  .hold(), .cart(), .doc(), .pad(), .link(), .cut(), .bw_we(), .bw_d(), .rxd(), .txd({dl[OFS], line}),
                  .ddr_ok(1'b0), .hwe(), .hwd(), .hfull(1'b0), .hrv(1'b0), .hrr(), .hrd(256'd0));

    // 取った語の byte を数える
    integer n0 = 0, n1 = 0, bad = 0;
    reg seen = 1'b0;
    always @(posedge clk) begin
        m_take <= m_now;
        seen <= m_now;
        if (m_now) mw <= m_w;
        if (seen && mw[16]) begin
            n0 = n0 + 1;
            if (mw[7:0] != b) bad = bad + 1;
        end
        if (seen && mw[17]) begin
            n1 = n1 + 1;
            if (mw[15:8] != b) bad = bad + 1;
        end
    end

    // 1 つ目の byte で、送り始めから着くまでの周期の数を測り、そのあとは着く周期 ＋ at に取る
    integer cyc = 0, lat = 0, at, k, t0;
    always @(posedge clk) cyc = cyc + 1;
    task send;
        begin
            @(negedge clk) go = 1'b1;
            b = b + 8'h35;
            t0 = cyc;
            @(negedge clk) go = 1'b0;
        end
    endtask
    task take;
        begin
            m_now = 1'b1;
            @(negedge clk) m_now = 1'b0;
        end
    endtask
    initial begin
        repeat (10) @(negedge clk);
        send;
        while (!m_w[16]) @(negedge clk);
        lat = cyc - t0;
        repeat (20) @(negedge clk);
        take;
        k = 1;
        for (at = -8; at <= 8; at = at + 1) begin
            while (busy) @(negedge clk);
            send;
            while (cyc - t0 < lat + at) @(negedge clk);
            take;
            repeat (40) @(negedge clk);
            take;                                   // 次の語
            repeat (4) @(negedge clk);
            k = k + 1;
            if (n0 != k || n1 != k) begin
                $display("BAD at %0d: %0d and %0d of %0d", at, n0, n1, k);
                n0 = k;
                n1 = k;
            end
        end
        if (bad != 0) $display("BAD values %0d", bad);
        $display("OK %0d", k);
        $finish;
    end
endmodule

`default_nettype wire
