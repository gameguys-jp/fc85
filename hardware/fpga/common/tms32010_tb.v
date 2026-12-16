// SPDX-License-Identifier: CERN-OHL-P-2.0
// tms32010.v の試験台。エミュレータの例 tms32010_trace（emulator/crates/chips/examples）と同じ手順で、同じ形の
// 行を書く（決めごとはその頭の注）。+prog=<プログラム> +cycles=<数> +seed=<種> +out=<出力>
`timescale 1ns / 1ps
`default_nettype none

module tms32010_tb;
    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg ce = 1'b0, rs_n = 1'b0, int_n = 1'b1, bio_n = 1'b1;
    reg [31:0] r = 32'd0;
    wire [11:0] pa, pwa;
    wire pre, pwe, den, wen;
    wire [15:0] pwd, dout, opcode;
    wire [2:0] port, kind;
    reg [15:0] pmem [0:4095];
    reg [15:0] pd = 16'd0;
    wire [15:0] din = r[19:4] ^ {1'b0, port, 12'd0};

    tms32010 dut (
        .clk(clk), .ce(ce), .rs_n(rs_n), .int_n(int_n), .bio_n(bio_n),
        .pa(pa), .pre(pre), .pd(pd), .pwe(pwe), .pwa(pwa), .pwd(pwd),
        .port(port), .den(den), .din(din), .wen(wen), .dout(dout), .opcode(opcode), .kind(kind)
    );

    always @(posedge clk) begin
        pd <= pmem[pa];
        if (pwe) pmem[pwa] <= pwd;
    end

    // そのサイクル（ce の周期）の出来事
    reg [11:0] rd0, rd1, wa;
    reg [15:0] wd, iv, ov;
    reg [2:0] ip, op_;
    reg h0, h1, hw, hi, ho, hb, bv;
    always @(posedge clk) if (ce) begin
        h0 <= 1'b0; h1 <= 1'b0; hw <= 1'b0; hi <= 1'b0; ho <= 1'b0; hb <= 1'b0;
        if (dut.exec) begin
            h0 <= 1'b1; rd0 <= dut.pc;
            if (dut.op[15:8] == 8'hF4 || dut.op[15:8] == 8'hF5 || dut.op[15:8] == 8'hF6 || dut.op[15:8] >= 8'hF8) begin
                h1 <= 1'b1; rd1 <= dut.pc + 12'd1;
            end
            if (dut.op[15:8] == 8'hF6) begin hb <= 1'b1; bv <= !bio_n; end
        end
        if (dut.table2 && !dut.pend_w) begin h0 <= 1'b1; rd0 <= dut.pend_a; end
        if (pwe) begin hw <= 1'b1; wa <= pwa; wd <= pwd; end
        if (den) begin hi <= 1'b1; ip <= port; iv <= din; end
        if (wen) begin ho <= 1'b1; op_ <= port; ov <= dout; end
    end

    function [31:0] xs(input [31:0] x);
        reg [31:0] y;
        begin
            y = x ^ (x << 13);
            y = y ^ (y >> 17);
            xs = y ^ (y << 5);
        end
    endfunction

    reg [1023:0] prog, out;
    integer cycles, seed, n, fd, i;
    initial begin
        if (!$value$plusargs("prog=%s", prog) || !$value$plusargs("cycles=%d", cycles) ||
            !$value$plusargs("seed=%d", seed) || !$value$plusargs("out=%s", out)) begin
            $display("使い方：+prog= +cycles= +seed= +out=");
            $finish;
        end
        for (i = 0; i < 4096; i = i + 1) pmem[i] = 16'd0;
        $readmemh(prog, pmem);
        r = seed;
        fd = $fopen(out, "w");
        repeat (3) @(posedge clk);
        for (n = 0; n < cycles; n = n + 1) begin
            #1;
            r = xs(r);
            rs_n = !(n < 5 || (n >= cycles / 2 && n < cycles / 2 + 5));
            int_n = (r[31:26] != 6'd0);
            bio_n = !r[0];
            @(posedge clk); @(posedge clk);
            #1 ce = 1'b1;
            @(posedge clk);
            #1 ce = 1'b0;
            repeat (5 + n % 4) @(posedge clk);     // ce の間は 8〜11 周期（基板の CLKOUT と同じ幅）
            #1;
            $fwrite(fd, "%0d %s ", n, kind == 3'd0 ? "Z" : kind == 3'd1 ? "S" : kind == 3'd2 ? "X" :
                    kind == 3'd3 ? "U" : "N");
            if (h0) $fwrite(fd, "%h ", rd0); else $fwrite(fd, "--- ");
            if (h1) $fwrite(fd, "%h ", rd1); else $fwrite(fd, "--- ");
            if (hw) $fwrite(fd, "%h:%h ", wa, wd); else $fwrite(fd, "---:---- ");
            if (hi) $fwrite(fd, "%0d:%h ", ip, iv); else $fwrite(fd, "-:---- ");
            if (ho) $fwrite(fd, "%0d:%h ", op_, ov); else $fwrite(fd, "-:---- ");
            if (hb) $fwrite(fd, "%0d ", bv); else $fwrite(fd, "- ");
            $fwrite(fd, "%h %h %h %h %h %h %h %h%h%h%h\n", dut.pc, dut.acc, dut.p, dut.t, dut.ar0, dut.ar1,
                    dut.status, dut.s0, dut.s1, dut.s2, dut.s3);
        end
        $fwrite(fd, "RAM");
        for (i = 0; i < 144; i = i + 1) $fwrite(fd, " %h", dut.ram[i]);
        $fwrite(fd, "\nILLEGAL %h\n", dut.illegal);
        $fclose(fd);
        $finish;
    end
endmodule

`default_nettype wire
