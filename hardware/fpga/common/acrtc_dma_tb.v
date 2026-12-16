// SPDX-License-Identifier: CERN-OHL-P-2.0
// acrtc.v のデータの DMA（DWT・DMOD・DRD）の試験台：エミュレータの examples/acrtc_dma.rs と同じ手順で仕事の列を
// 流し、DMA の相手をして、ピン（DREQ・DTACK・DONE）の変わり目、受け渡した語、描画の VRAM への書込みを同じ形の
// 行で出す（突き合わせは test_build.py。DR-247）。
//   +jobs=<仕事の列（$readmemh。acrtc_dma_tb.hex）> +out=<出力>
// tick の間隔と CPU の書込みの時点は acrtc_tb.v と同じ。DMA の相手は、tick の 1 周期前（描画の段階が FIFO と
// 語の数を変え終えた後）にピンを見て、次の tick の DACK を決める。DACK・R/W・語は tick の周期に渡す。
`timescale 1ns/1ps
`default_nettype none

module acrtc_dma_tb;
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg tick = 1'b0;
    reg acc_t1 = 1'b0, acc_wr = 1'b0, a1 = 1'b0, rw = 1'b1;
    reg [15:0] din = 0;
    reg dack = 1'b0, to_acrtc = 1'b0;
    reg [15:0] wdata = 0;
    wire dreq, dtack, done;
    wire [15:0] dout;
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
        .dma_dack(dack), .dma_to(to_acrtc), .dma_din(wdata),
        .dma_dreq(dreq), .dma_dtack(dtack), .dma_done(done), .dma_dout(dout),
        .str(str), .ov(ov), .dot(dot), .raster(raster), .disp1(disp1), .disp2(), .cud(), .fetch(fetch),
        .fword(fword), .attr_we(), .attr_blink1(), .attr_hz(), .attr_sda(),
        .hsync_n(hsync_n), .hsync_la(), .vsync_n(vsync_n), .late(late),
        .v_req(v_req), .v_we(v_we), .v_addr(v_addr), .v_wdata(v_wdata), .v_ack(v_ack), .v_rdata(v_rdata),
        .cmds(cmds), .vwrites(vwrites), .stalls(stalls), .dbg()
    );

    // VRAM（エミュレータと同じ初めの値。頼みから 4 周期で答える）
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

    // 擬似乱数（エミュレータの例と同じ式）
    reg [31:0] seed = 32'h1985;
    function [31:0] lcg_next(input dummy);
        begin
            seed = seed * 32'd1103515245 + 32'd12345;
            lcg_next = seed >> 16;
        end
    endfunction

    reg [15:0] words [0:4095];
    integer nw, p, n, k, t, fd, cur_tick, nco, s, w_pend, job, st, cnt, fin, nxt;
    reg [2:0] pins = 3'b000;
    reg [2:0] pn;
    reg [15:0] ccr, r16;
    reg [31:0] r;
    reg [8*512-1:0] jobfile, outfile;

    always @(posedge clk)
        if (ac.mirror_we) $fdisplay(fd, "W %0d %04x %04x", cur_tick, ac.mirror_addr, ac.mirror_data);

    initial begin
        if (!$value$plusargs("jobs=%s", jobfile)) jobfile = "acrtc_dma_tb.hex";
        if (!$value$plusargs("out=%s", outfile)) outfile = "acrtc_dma_tb.out";
        for (i = 0; i < 4096; i = i + 1) words[i] = 16'hxxxx;
        $readmemh(jobfile, words);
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
        nco = 0;
        t = 0;
        st = 0; cnt = 0;
        p = 0; job = 0;
        while (p < nw) begin
            n = words[p];
            ccr = words[p + 1];
            p = p + 2;
            // 仕事の頭：CCR を書き、AR を 0 に（エミュレータは tick の間に書く）
            reg_write(8'h02, ccr);
            cpu_write(1'b0, 16'h0000);
            a1 = 1'b1;
            to_acrtc = (n > 0) && (words[p][15:10] != 6'h09);
            k = 0;
            w_pend = 0;
            fin = 0;
            @(negedge clk);
            while (!fin) begin
                // tick の 1 周期前：WFR なら語を 1 つ書く（この tick を T1 とするアクセス）
                if (k < n && ac.wf_n != 4'd8) begin
                    rw = 1'b0; din = words[p + k]; acc_t1 = 1'b1; w_pend = 1;
                    k = k + 1;
                end
                @(negedge clk);
                acc_t1 = 1'b0;
                cur_tick = t;
                tick = 1'b1;
                @(negedge clk);
                tick = 1'b0;
                // tick の間隔は実機の FPGA と同じ（48 MHz の中の NCO。8 か 9 周期）
                s = 0;
                while (nco < 2816) begin
                    nco = nco + 315;
                    s = s + 1;
                end
                nco = nco - 2816;
                acc_wr = w_pend != 0;
                @(negedge clk);
                acc_wr = 1'b0; rw = 1'b1; w_pend = 0;
                repeat (s - 3) @(negedge clk);
                // 次の tick の 1 周期前：この tick の後のピン
                pn = {dreq, dtack, done};
                if (pn != pins) begin
                    pins = pn;
                    $fdisplay(fd, "P %0d %0d %0d %0d", t, pn[2], pn[1], pn[0]);
                end
                nxt = 1;
                if (st == 2 && pn[1]) begin
                    $fdisplay(fd, "D %0d %s %04x %0d", t, to_acrtc ? "W" : "R", to_acrtc ? wdata : dout, pn[0]);
                    dack = 1'b0;
                    st = 3;
                    nxt = 0;
                end else if (st == 3)
                    st = 0;
                if (nxt && st == 0 && pn[2]) begin
                    r = lcg_next(1'b0);
                    cnt = r % 4;
                    st = 1;
                end
                if (nxt && st == 1) begin
                    if (cnt == 0) begin
                        dack = 1'b1;
                        r = lcg_next(1'b0);
                        r16 = r[15:0];
                        wdata = r16 ^ 16'hA5C3;
                        st = 2;
                    end else
                        cnt = cnt - 1;
                end
                t = t + 1;
                if (k == n && ac.draw.ex == 0 && ac.draw.busy == 0 && !ac.draw.ops_active && ac.wf_n == 0 &&
                    ac.rf_n == 0 && st == 0 && !dack && !pn[1])
                    fin = 1;
                if (t >= 4000000) begin
                    $display("job %0d did not finish", job);
                    fin = 1;
                end
            end
            $fdisplay(fd, "J %0d %0d", job, t);
            p = p + n;
            job = job + 1;
        end
        $fdisplay(fd, "END %0d", t);
        $fclose(fd);
        $display("writes=%0d end=%0d stalls=%0d late=%0d", vwrites, t, stalls, late);
        $finish;
    end
endmodule

`default_nettype wire
