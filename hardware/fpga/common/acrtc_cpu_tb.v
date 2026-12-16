// SPDX-License-Identifier: CERN-OHL-P-2.0
// acrtc_cpu.v の試験台：2CLK の位相 p（S4 の縁の p 単位前に立上り。0〜2815）ごとに、語の読出しを 1 回して、
// T1（S4 の縁から、単位は 1/15.12 GHz）と 68000 の待ちの数を「p T1 待ち」の行で出す。エミュレータの例
// board/examples/acrtc_waits.rs と同じ形（突き合わせは test_build.py）。続けて、バイトの読出し（BR）と
// バイトの書込み（BW）を 1 回ずつ（DTACK が来なければ待ちは −1）。  +out=<出力>
`timescale 1ns/1ps
`default_nettype none

module acrtc_cpu_tb;
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg cpu_rise = 1'b0, tick = 1'b0, sel = 1'b0, asn = 1'b1, udsn = 1'b1, ldsn = 1'b1, rw = 1'b1;
    reg [11:0] phase = 0;
    wire t1, wr, rd, dtackn;

    acrtc_cpu u (
        .clk(clk), .cpu_rise(cpu_rise), .tick(tick), .phase(phase), .sel(sel), .asn(asn), .udsn(udsn),
        .ldsn(ldsn), .rw(rw), .block(1'b0), .cq_set(), .t1(t1), .wr(wr), .rd(rd), .dtackn(dtackn)
    );

    integer p, c, w, t1at, fd, ph, nwr, nrd;
    reg [8*512-1:0] outfile;

    // S4 の縁（CPU の立上りの許可の周期 c0 の終わり）で位相が p になるように始め、DTACK を見る立下り（c0＋3＋6j）
    // ごとに数える
    task access(input integer p0, input r, input u_n, input l_n);
        begin
            ph = (p0 >= 315) ? p0 - 315 : p0 - 315 + 2816;
            @(negedge clk);
            sel = 1'b1; asn = 1'b0; rw = r; udsn = u_n; ldsn = l_n; cpu_rise = 1'b1;
            phase = ph; tick = ph >= 2501;
            w = -1; t1at = -1; nwr = 0; nrd = 0;
            for (c = 0; c < 400 && w < 0; c = c + 1) begin
                #1;                              // 入力を変えた後の組合せの値を見る
                if (t1) t1at = u.next_edge;
                if (wr) nwr = nwr + 1;
                if (rd) nrd = nrd + 1;
                if (c >= 3 && (c - 3) % 6 == 0 && !dtackn) w = (c - 3) / 6;
                @(negedge clk);
                cpu_rise = 1'b0;
                ph = (ph + 315 >= 2816) ? ph + 315 - 2816 : ph + 315;
                phase = ph; tick = ph >= 2501;
            end
            // 後の 2 周期の wr・rd も数える
            repeat (3) begin
                if (wr) nwr = nwr + 1;
                if (rd) nrd = nrd + 1;
                @(negedge clk);
            end
            sel = 1'b0; asn = 1'b1; udsn = 1'b1; ldsn = 1'b1; rw = 1'b1;
            repeat (2) @(negedge clk);
        end
    endtask

    initial begin
        if (!$value$plusargs("out=%s", outfile)) outfile = "acrtc_cpu_tb.out";
        fd = $fopen(outfile, "w");
        for (p = 0; p < 2816; p = p + 1) begin
            access(p, 1'b1, 1'b0, 1'b0);
            if (nrd != 1 || nwr != 0) $display("rd=%0d wr=%0d at p=%0d", nrd, nwr, p);
            $fdisplay(fd, "%0d %0d %0d", p, t1at, w);
        end
        access(0, 1'b1, 1'b0, 1'b1);
        $fdisplay(fd, "BR %0d %0d", t1at, w);
        access(0, 1'b0, 1'b0, 1'b1);
        $fdisplay(fd, "BW %0d %0d %0d", t1at, w, nwr);
        $fclose(fd);
        $finish;
    end
endmodule

`default_nettype wire
