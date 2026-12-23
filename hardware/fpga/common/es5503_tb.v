// SPDX-License-Identifier: CERN-OHL-P-2.0
// ES5503 のコア（es5503.v）の試験台。エミュレータの例 es5503_trace と同じ手順の語を読み、DOC サイクルごとに同じ形の
// 行を書く（突き合わせは test_build.py）。波形 RAM は 1 周期で答える RAM で、ホストの書込みは E の立上りの縁で入る。
// 次の訪問の番地の見込み（n_*）が当たった数も数える（hit・miss）。
//   +ops=<手順> +wave=<波形> +out=<出力>
`timescale 1ns / 1ps
`default_nettype none

module es5503_tb;
    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg [31:0] ops [0:262143];
    reg [7:0]  wave [0:65535];
    reg [4095:0] f_ops, f_wave, f_out;
    integer fo, n, k, n_ops, hit, miss;
    reg [31:0] op = 0;
    reg por = 1'b1, rstn = 1'b0, rise = 1'b0, fall = 1'b0;
    wire [7:0] h_rd;
    wire [4:0] w_osc;
    wire [15:0] w_adr, n_adr;
    wire w_need, n_v, stb, irq;
    wire [3:0] ca;
    wire signed [15:0] sig;
    wire [15:0] a_pin;
    reg [7:0] w_q = 0;
    es5503 dut (
        .clk(clk), .por(por), .rstn(rstn), .rise(rise), .fall(fall), .h_sel(op[17:16] != 0 && op[17:16] != 3),
        .h_rw(op[17]), .h_reg(op[15:8]), .h_wd(op[7:0]), .h_rd(h_rd), .w_osc(w_osc), .w_adr(w_adr),
        .w_need(w_need), .w_q(w_q), .n_v(n_v), .n_adr(n_adr),
        .a_pin(a_pin), .a_osc(), .a_nx(), .a_bus(a_pin), .irq_n(), .o_vol(), .o_wav(), .ca(ca), .stb(stb), .sig(sig), .irq(irq),
        .ad_in(op[31:24])
    );
    always @(posedge clk) w_q <= wave[w_adr];

    // 読んだ番地と、見込みの当たり
    reg [15:0] exp_a [0:31];
    reg [31:0] exp_v = 0;
    reg got = 1'b0;
    reg [15:0] got_a = 0;
    reg [7:0] got_w = 0;
    always @(posedge clk) begin
        if (rise) got <= 1'b0;
        if (w_need) begin
            got <= 1'b1;
            got_a <= w_adr;
            got_w <= w_q;
            if (exp_v[w_osc]) begin
                if (exp_a[w_osc] == w_adr) hit = hit + 1;
                else miss = miss + 1;
            end
        end
        if (n_v) begin
            exp_a[w_osc] <= n_adr;
            exp_v[w_osc] <= 1'b1;
        end
    end

    initial begin
        hit = 0;
        miss = 0;
        for (k = 0; k < 262144; k = k + 1) ops[k] = 32'hxxxxxxxx;
        if (!$value$plusargs("ops=%s", f_ops) || !$value$plusargs("wave=%s", f_wave) ||
            !$value$plusargs("out=%s", f_out)) begin
            $display("+ops +wave +out");
            $finish;
        end
        $readmemh(f_ops, ops);
        $readmemh(f_wave, wave);
        fo = $fopen(f_out, "w");
        n_ops = 0;
        while (n_ops < 262144 && ops[n_ops] !== 32'hxxxxxxxx) n_ops = n_ops + 1;
        repeat (40) @(negedge clk);
        por = 1'b0;
        repeat (4) @(negedge clk);
        rstn = 1'b1;
        repeat (4) @(negedge clk);
        for (n = 0; n < n_ops; n = n + 1) begin
            // E High の始まりの縁（1 周期）、E High（24 周期）、E Low（23 周期）
            op = ops[n];
            rise = 1'b1;
            @(posedge clk);
            if (op[18]) wave[{op[15:8], op[7:0]}] <= op[7:0];
            @(negedge clk);
            rise = 1'b0;
            repeat (23) @(negedge clk);
            fall = 1'b1;
            @(negedge clk);
            fall = 1'b0;
            if (op[17]) $fwrite(fo, "%0d %02x ", n, h_rd);
            else $fwrite(fo, "%0d -- ", n);
            $fwrite(fo, "%x %0d %0d %0d ", ca, stb, sig, irq);
            if (got) $fwrite(fo, "%04x:%02x\n", got_a, got_w);
            else $fwrite(fo, "----:--\n");
            // RESET は E Low の間に
            if (n + 1 < n_ops && ops[n + 1][19]) begin
                rstn = 1'b0;
                repeat (3) @(negedge clk);
                rstn = 1'b1;
                repeat (20) @(negedge clk);
            end else begin
                repeat (23) @(negedge clk);
            end
        end
        $fclose(fo);
        $display("cycles=%0d hit=%0d miss=%0d", n_ops, hit, miss);
        $finish;
    end
endmodule

`default_nettype wire
