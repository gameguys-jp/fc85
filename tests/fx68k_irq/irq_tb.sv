// SPDX-License-Identifier: MIT
// fx68k が割込みを受け付ける時点を調べる試験台（run.py。OI-146）。
// CPU クロック 1 つを 4 周期とし、立上り（enPhi1）と立下り（enPhi2）を交互に出す。時刻は半クロック単位で、
// リセットを放した後の最初の立上りが 0（立上りは偶数、立下りは奇数）。
//   +irq=<半クロック>：その縁が済んだ後に IPL をレベル 1 にする（次の縁から見える）
//   +irq2=<半クロック>：その縁が済んだ後に IPL をレベル 2 にする（入れ子の割込み。応答を 2 つ待つ）
//   +hex=<ファイル>：メモリの中身（既定は prog.hex）
// メモリは 64 KiB。0x2000 から上は書ける。待ちは 0。割込みの応答はオートベクタ（VPA）。
// バスサイクルを AS が上がるごとに C <AS が下がった縁> <番地> <RW> <FC> <データ> で出し、最後の割込みの応答の
// 後の 4 つで終える。
`timescale 1ns/1ps
module irq_tb;
    reg clk = 0;
    always #5 clk = ~clk;
    reg [1:0] ph = 0;
    always @(posedge clk) ph <= ph + 1;
    wire en1 = ph == 2'd0, en2 = ph == 2'd2;
    reg rst = 1;
    integer cyc = 0, h = 0, irq_at, irq2_at, want = 1;
    reg started = 0;
    initial if (!$value$plusargs("irq=%d", irq_at)) irq_at = 1 << 30;
    initial if ($value$plusargs("irq2=%d", irq2_at)) want = 2; else irq2_at = 1 << 30;
    always @(posedge clk) begin
        cyc <= cyc + 1;
        if (cyc == 400 && en1) rst <= 0;
        // h はこの周期の頭で、直前に済んだ縁の時刻
        if (!rst && en1 && !started) begin started <= 1; h <= 0; end
        else if (started && (en1 || en2)) h <= h + 1;
    end
    reg [2:0] ipln = 3'b111;
    always @(posedge clk) if (started && !(en1 || en2)) begin
        if (h == irq_at) ipln <= 3'b110;
        if (h == irq2_at) ipln <= 3'b101;
    end

    wire rwn, asn, ldsn, udsn, fc0, fc1, fc2;
    wire [15:0] dout;
    wire [23:1] a;
    reg [15:0] mem [0:32767];
    reg [1023:0] hex;
    initial if ($value$plusargs("hex=%s", hex)) $readmemh(hex, mem); else $readmemh("prog.hex", mem);
    wire [2:0] fc = {fc2, fc1, fc0};
    wire iack = fc == 3'd7;
    fx68k cpu (
        .clk(clk), .HALTn(1'b1), .extReset(rst), .pwrUp(rst), .enPhi1(en1), .enPhi2(en2),
        .eRWn(rwn), .ASn(asn), .LDSn(ldsn), .UDSn(udsn), .E(), .VMAn(),
        .FC0(fc0), .FC1(fc1), .FC2(fc2), .BGn(), .oRESETn(), .oHALTEDn(),
        .DTACKn(asn | iack), .VPAn(asn | !iack), .BERRn(1'b1), .BRn(1'b1), .BGACKn(1'b1),
        .IPL0n(ipln[0]), .IPL1n(ipln[1]), .IPL2n(ipln[2]),
        .iEdb(mem[a[15:1]]), .oEdb(dout), .eab(a)
    );
    reg as_d = 1;
    integer t_as = 0, n_after = -1, iacks = 0;
    reg [23:1] la;
    reg lrw;
    reg [2:0] lfc;
    reg [15:0] ld;
    reg [1:0] ds;
    always @(posedge clk) begin
        as_d <= asn;
        if (as_d && !asn) begin t_as = h; la = a; lrw = rwn; lfc = fc; ds = 0; end
        if (!asn && !rwn) begin ld = dout; ds = ds | {!udsn, !ldsn}; end
        if (!as_d && asn) begin
            if (!lrw && la[15:13] != 0 && lfc != 3'd7) begin
                if (ds[1]) mem[la[15:1]][15:8] = ld[15:8];
                if (ds[0]) mem[la[15:1]][7:0] = ld[7:0];
            end
            $display("C %0d %06x %0d %0d %04x", t_as, {la, 1'b0}, lrw, lfc, lrw ? mem[la[15:1]] : ld);
            if (lfc == 3'd7) begin n_after = 0; iacks = iacks + 1; end
            else if (n_after >= 0) n_after = n_after + 1;
            if (iacks >= want && n_after >= 4) $finish;
        end
        if (started && h > 60000) $finish;
    end
endmodule
