// SPDX-License-Identifier: CERN-OHL-P-2.0
// acrtc.v の試験台：エミュレータの examples/acrtc_writes.rs と同じ手順でコマンドの列を流し、描画が VRAM に
// 書いた tick・番地・値を同じ形の行で出す（突き合わせは test_build.py）。
//   +cmds=<コマンドの列（$readmemh）> +out=<出力> [+limit=<止めるまでの tick>]
// 1 tick（2CLK）は実機の FPGA と同じ 8〜9 周期（48 MHz の NCO）。tick ごとに、その前に、書込み FIFO に空きが
// あれば残りの語を 1 つ書く（エミュレータの WFR を見て書くのと同じ）。書込みはその tick を T1 とするアクセスで、
// acrtc_cpu.v と同じ時点（tick の 1 周期前と 1 周期後）に渡す。VRAM は頼みから 4 周期で答える。
`timescale 1ns/1ps
`default_nettype none

module acrtc_tb;
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg tick = 1'b0;
    reg acc_t1 = 1'b0, acc_wr = 1'b0, a1 = 1'b0, rw = 1'b1;
    reg [15:0] din = 0;
    wire [15:0] rdata, fword, late, cmds, vwrites, stalls;
    wire str, ov, disp1, fetch, hsync_n, vsync_n;
    wire [8:0] dot, raster;
    wire v_req, v_we;
    wire [15:0] v_addr, v_wdata;
    reg v_ack = 1'b0;
    reg [15:0] v_rdata = 0;

    acrtc ac (
        .clk(clk), .prstn(1'b1), .tick(tick), .la(1'b1),
        .acc_t1(acc_t1), .acc_wr(acc_wr), .acc_rd(1'b0), .a1(a1), .rw(rw), .din(din),
        .rdata(rdata),
        .dma_dack(1'b0), .dma_to(1'b0), .dma_din(16'h0000),
        .dma_dreq(), .dma_dtack(), .dma_done(), .dma_dout(),
        .str(str), .ov(ov), .dot(dot), .raster(raster), .disp1(disp1), .disp2(), .cud(), .fetch(fetch),
        .fword(fword), .attr_we(), .attr_blink1(), .attr_hz(), .attr_sda(),
        .hsync_n(hsync_n), .hsync_la(), .vsync_n(vsync_n), .late(late),
        .v_req(v_req), .v_we(v_we), .v_addr(v_addr), .v_wdata(v_wdata), .v_ack(v_ack), .v_rdata(v_rdata),
        .cmds(cmds), .vwrites(vwrites), .stalls(stalls)
    );

    // VRAM（エミュレータと同じ初めの値）
    reg [15:0] mem [0:65535];
    integer i;
    initial for (i = 0; i < 65536; i = i + 1) mem[i] = (i * 32'h9E37) >> 3;
    reg [1:0] lat = 0;
    always @(posedge clk) begin
        v_ack <= 1'b0;
        if (v_req && !v_ack) begin
            if (lat == 2'd3) begin
                lat <= 0;
                v_ack <= 1'b1;
                if (v_we) mem[v_addr] <= v_wdata;
                v_rdata <= mem[v_addr];
            end else lat <= lat + 2'd1;
        end
    end

    // tick を回す前の書込み
    task cpu_write(input b, input [15:0] d);
        begin
            @(negedge clk);
            a1 = b; rw = 1'b0; din = d; acc_t1 = 1'b1;
            @(negedge clk);
            acc_t1 = 1'b0;
            @(negedge clk);
            acc_wr = 1'b1;
            @(negedge clk);
            acc_wr = 1'b0; rw = 1'b1;
        end
    endtask
    task reg_write(input [7:0] r, input [15:0] v);
        begin
            cpu_write(1'b0, {8'h00, r});
            cpu_write(1'b1, v);
        end
    endtask

    reg [15:0] words [0:4095];
    integer nw, k, t, done_at, fd, cur_tick, nco, s, w_pend, limit;
    reg [8*512-1:0] cmdfile, outfile;

    always @(posedge clk)
        if (ac.mirror_we) $fdisplay(fd, "W %0d %04x %04x", cur_tick, ac.mirror_addr, ac.mirror_data);

    initial begin
        if (!$value$plusargs("cmds=%s", cmdfile)) cmdfile = "acrtc_tb.hex";
        if (!$value$plusargs("out=%s", outfile)) outfile = "acrtc_tb.out";
        if (!$value$plusargs("limit=%d", limit)) limit = 4000000;
        for (i = 0; i < 4096; i = i + 1) words[i] = 16'hxxxx;
        $readmemh(cmdfile, words);
        nw = 0;
        while (nw < 4096 && words[nw] !== 16'hxxxx) nw = nw + 1;
        fd = $fopen(outfile, "w");
        cur_tick = -1;
        repeat (4) @(negedge clk);
        // BIOS の acrtc_init と同じ
        reg_write(8'h02, 16'h8200);
        reg_write(8'h82, 16'hAA0D); reg_write(8'h84, 16'h127F); reg_write(8'h86, 16'h0106);
        reg_write(8'h88, 16'h2703); reg_write(8'h8A, 16'h00C0);
        reg_write(8'hCA, 16'h0040); reg_write(8'hCC, 16'h0000); reg_write(8'hCE, 16'h0000);
        reg_write(8'h06, 16'h4000);
        reg_write(8'h02, 16'h0200);
        reg_write(8'h04, 16'hC008);
        cpu_write(1'b0, 16'h0000);
        k = 0;
        done_at = -1;
        nco = 0;
        w_pend = 0;
        a1 = 1'b1;
        // ここから、各回の頭は前の tick の次の周期の中
        @(negedge clk);
        for (t = 0; t < limit && done_at < 0; t = t + 1) begin
            // tick の間隔は実機の FPGA と同じ（48 MHz の中の NCO。8 か 9 周期）
            s = 0;
            while (nco < 2816) begin
                nco = nco + 315;
                s = s + 1;
            end
            nco = nco - 2816;
            // 前の tick を T1 とした書込みの wr
            acc_wr = w_pend != 0;
            @(negedge clk);
            acc_wr = 1'b0; rw = 1'b1; w_pend = 0;
            repeat (s - 3) @(negedge clk);
            // tick の 1 周期前：前の tick までで済んだか（エミュレータの、tick の後に idle を見るのと同じ）
            if (k == nw && ac.draw.ex == 0 && ac.draw.busy == 0 && !ac.draw.ops_active && ac.wf_n == 0)
                done_at = t;
            else begin
                if (k < nw && ac.wf_n != 4'd8) begin
                    rw = 1'b0; din = words[k]; acc_t1 = 1'b1; w_pend = 1;
                    k = k + 1;
                end
                @(negedge clk);
                acc_t1 = 1'b0;
                cur_tick = t;
                tick = 1'b1;
                @(negedge clk);
                tick = 1'b0;
            end
        end
        $fdisplay(fd, "END %0d CP %0d %0d", done_at, ac.draw.cpx, ac.draw.cpy);
        $fclose(fd);
        $display("writes=%0d end=%0d stalls=%0d late=%0d", vwrites, done_at, stalls, late);
        $finish;
    end
endmodule

`default_nettype wire
