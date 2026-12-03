// B 基板の ADPCM・本体 DAC・音声クロックの部（docs/spec/bports.md §05、DR-170）を部品ごとにつないだもの（DR-174）。
// PAL は bports_pal.v（tools/bports/bports_logic.py --verilog）、TTL・67401 は ../hostbus_hdl/ttl.v。窓の解読と答え（BDC・BWQ・
// RMX）は temporal.v の bwin を使う。
//
// - クロック：PAL の APS・ANB・ACT・DSQ と 74S169 は C16、74S175 は Fabric の TIM の PH0、ACK と 74LS169 は音声クロックの
//   入力 ACLK（8 MHz か外部）。
// - HD14050B（V̄C̄K̄ の緩衝）は遅れのない線にした。MSM5205 と HA17408 はつながず、D3–D0（ANB の N）と 74LS298 の Q を
//   見せる。
// - 電源投入時の値が決まらないもの（ANB の N・O、74LS298）は、エミュレータと同じ 0 から始める（bports.md §05 の [P]）。
//   ほかの PAL のレジスタと 74S175・74S169 は既定（1 か 0）で、RESN・RSTN の間に決まる。

`timescale 1ns / 1ps
`default_nettype none

module aboard (
    input  wire        c16,
    input  wire        aclk,      // 音声クロックの入力（ジャンパの先）
    input  wire        ph1,
    input  wire        ph0,
    input  wire        wphn,
    input  wire        vck,       // MSM5205 の V̄C̄K̄ のピン（HD14050B の入力）
    input  wire        si5,       // Fabric の port 5 の書込みの信号（STB1。q3 の間 H。DR-175）
    input  wire        sid,       // port 2 の書込みの信号
    input  wire [15:0] fd,        // Fabric の FD（port 5 は下位 8 bit）
    input  wire        resn,
    input  wire        rstn,
    input  wire        rst5n,     // PRST の port 5
    input  wire        rst2n,     // PRST の port 2
    input  wire        waudn,     // AUDIO_N の書込みの信号（HDEC1。立上りで取る）
    input  wire [11:0] id,        // Fabric の内部のデータ（AUDIO_N の値）
    input  wire        doc,       // DOC 子基板の /PRES の反転（あれば 1）
    input  wire        actn,      // 74S138 のストローブ：0 ACTRL
    input  wire        astn,      // 1 ASTAT
    input  wire        dcn,       // 4 DCTRL
    input  wire        dsn,       // 5 DSTAT
    input  wire        ddn,       // 6 DDATA
    input  wire        ran,       // BDC：下位 8 bit の読出し（74LS253）
    input  wire        rddn,      // BDC：DAC_DATA の読出し（74LS244）
    input  wire        a4,
    input  wire        a1,
    output wire        unda,      // RMX へ
    output wire        half,
    output wire        vcks,
    output wire        unddn,
    output wire        irq3n,     // A 基板のレベル 3 の線（出さないときは z）
    output wire        trg3,      // Fabric の TRIGGER 3 と DSP 子基板の拍
    output wire        ir5,       // port 5 の FIFO の空き（HLF。Fabric の RDY へ。DR-184）
    output wire        ir2,       // port 2 の FIFO の空き（U55。Fabric の RDY2 へ。DR-184）
    // 模型の外の MSM5205 と HA17408×2 へ（B 基板の最上位でつなぐ。DR-184）
    output wire [3:0]  adn,       // MSM5205 の D3–D0（ANB の N3–N0）
    output wire        ares,      // MSM5205 の RESET（ACT）
    output wire        as1,       // MSM5205 の S1・S2（ACT）
    output wire        as2,
    output wire [15:0] dac,       // 74LS298 の Q（上位 byte が L、下位 byte が R の HA17408）
    inout  wire [15:0] bd
);
    // ---------------------------------------------------------------- 74S175（PH0）：V̄C̄K̄・BTG の同期化
    wire vs1, vs2, bs1, bs2, btg;
    wire [3:0] nc_175;
    ttl_74ls175 u175 (.clk(ph0), .clrn(1'b1), .d({bs1, btg, vs1, vck}), .q({bs2, bs1, vs2, vs1}), .qn(nc_175));
    assign vcks = vs2;

    // ---------------------------------------------------------------- ADPCM（port 5）
    wire vs3, fdc, sec, so5, cen5n, ud5, orq;
    wire lowf, norep, hirq, repl;
    wire or5, or5a, or5b, ir5a, ir5b;
    wire [7:0] q5;
    wire [7:0] cnt5;
    bp_aps aps (.clk(c16), .ce(1'b1), .PH1(ph1), .PH0(ph0), .VS2(vs2), .ARES(ares), .RST5N(rst5n), .OR5(or5),
                .SI5(si5), .ASTN(astn), .BD8(bd[8]), .RESN(resn), .VS3(vs3), .FD(fdc), .SEC(sec), .SO5(so5),
                .UNDA(unda), .CEN5N(cen5n), .UD5(ud5), .ORQ(orq));
    bp_act act (.clk(c16), .ce(1'b1), .ACTN(actn), .RSTN(rstn), .BD0(bd[0]), .BD1(bd[1]), .BD2(bd[2]), .BD3(bd[3]),
                .BD4(bd[4]), .BD5(bd[5]), .ORQ(orq), .ARES(ares), .AS1(as1), .AS2(as2), .LOWF(lowf), .NOREP(norep),
                .HIRQ(hirq), .REPL(repl));
    wire [3:0] o;
    bp_anb #(.INIT_N3(1'b0), .INIT_N2(1'b0), .INIT_N1(1'b0), .INIT_N0(1'b0),
             .INIT_O3(1'b0), .INIT_O2(1'b0), .INIT_O1(1'b0), .INIT_O0(1'b0))
        anb (.clk(c16), .ce(1'b1), .D7(q5[7]), .D6(q5[6]), .D5(q5[5]), .D4(q5[4]), .D3(q5[3]), .D2(q5[2]),
             .D1(q5[1]), .D0(q5[0]), .FD(fdc), .SEC(sec), .LOWF(lowf), .REPL(repl), .N3(adn[3]), .N2(adn[2]),
             .N1(adn[1]), .N0(adn[0]), .O3(o[3]), .O2(o[2]), .O1(o[1]), .O0(o[0]));
    mmi_67401 f5h (.mrn(rst5n), .si(si5), .so(so5), .d(fd[7:4]), .q(q5[7:4]), .ir(ir5a), .or_(or5a));
    mmi_67401 f5l (.mrn(rst5n), .si(si5), .so(so5), .d(fd[3:0]), .q(q5[3:0]), .ir(ir5b), .or_(or5b));
    bp_hlf hlf (.Q0(cnt5[0]), .Q1(cnt5[1]), .Q2(cnt5[2]), .Q3(cnt5[3]), .Q4(cnt5[4]), .Q5(cnt5[5]), .Q6(cnt5[6]),
                .IR5A(ir5a), .IR5B(ir5b), .OR5A(or5a), .OR5B(or5b), .HIRQ(hirq), .IRQ3N(irq3n), .HALF(half),
                .IR5(ir5), .OR5(or5));
    // byte 数のカウンタ（74S169×2。/LOAD は RST5N、D は GND）
    wire r5n, nc_r5;
    ttl_74ls169 c5l (.clk(c16), .loadn(rst5n), .ud(ud5), .enpn(cen5n), .entn(cen5n), .d(4'h0), .q(cnt5[3:0]),
                     .rcon(r5n));
    ttl_74ls169 c5h (.clk(c16), .loadn(rst5n), .ud(ud5), .enpn(cen5n), .entn(r5n), .d(4'h0), .q(cnt5[7:4]),
                     .rcon(nc_r5));

    // ---------------------------------------------------------------- 本体 DAC（port 2）
    wire bs3, orqd, lddn, so2, direct, cen2n, ud2;
    wire or2;
    wire [3:0] or2x, ir2x;
    wire [15:0] q2;
    wire [7:0] cnt2;
    bp_dsq dsq (.clk(c16), .ce(1'b1), .WPHN(wphn), .BS2(bs2), .OR2(or2), .SID(sid), .DCN(dcn), .DSN(dsn),
                .DDN(ddn), .BD0(bd[0]), .BD8(bd[8]), .RSTN(rstn), .RESN(resn), .BS3(bs3), .ORQD(orqd),
                .LDDN(lddn), .SO2(so2), .UNDDN(unddn), .DIRECT(direct), .CEN2N(cen2n), .UD2(ud2));
    genvar i;
    generate
        for (i = 0; i < 4; i = i + 1) begin : fifo2
            mmi_67401 chip (.mrn(rst2n), .si(sid), .so(so2), .d(fd[4 * i + 3:4 * i]), .q(q2[4 * i + 3:4 * i]),
                            .ir(ir2x[i]), .or_(or2x[i]));
            // 74LS298：1 語目は 67401 の Q、2 語目は BD。WS は DIRECT、CLK は LDDN
            ttl_74ls298 dl (.clk(lddn), .ws(direct), .a(q2[4 * i + 3:4 * i]), .b(bd[4 * i + 3:4 * i]),
                            .q(dac[4 * i + 3:4 * i]));
        end
    endgenerate
    ttl_74ls21 u55 (.a(or2x), .b(ir2x), .y1(or2), .y2(ir2));
    wire r2n, nc_r2;
    ttl_74ls169 c2l (.clk(c16), .loadn(rst2n), .ud(ud2), .enpn(cen2n), .entn(cen2n), .d(4'h0), .q(cnt2[3:0]),
                     .rcon(r2n));
    ttl_74ls169 c2h (.clk(c16), .loadn(rst2n), .ud(ud2), .enpn(cen2n), .entn(r2n), .d(4'h0), .q(cnt2[7:4]),
                     .rcon(nc_r2));
    // DAC_DATA の読出し（74LS244×2）
    ttl_74ls244 udl (.gn({rddn, rddn}), .a(dac[7:0]), .y(bd[7:0]));
    ttl_74ls244 udh (.gn({rddn, rddn}), .a(dac[15:8]), .y(bd[15:8]));

    // ---------------------------------------------------------------- 下位 8 bit の読出し（74LS253×4。S1・S0 は A4・A1）
    // {S1,S0}：0 CTRL、1 STATUS、2 DAC_CTRL、3 DAC_STATUS
    wire [7:0] actrl = {2'b00, hirq, norep, lowf, as2, as1, ares};
    wire [7:0] astat = {1'b0, cnt5[6:0]};
    wire [7:0] dctrl = {7'b0, direct};
    wire [7:0] dstat = {1'b0, cnt2[6:0]};
    generate
        for (i = 0; i < 4; i = i + 1) begin : rd
            ttl_74ls253 mux (.s1(a4), .s0(a1), .gn({ran, ran}),
                             .c1({dstat[2 * i], dctrl[2 * i], astat[2 * i], actrl[2 * i]}),
                             .c2({dstat[2 * i + 1], dctrl[2 * i + 1], astat[2 * i + 1], actrl[2 * i + 1]}),
                             .y(bd[2 * i + 1:2 * i]));
        end
    endgenerate

    // ---------------------------------------------------------------- 音声クロック（ACK、74LS169×3、N のレジスタ）
    wire termn, loadn, h1;
    wire [11:0] acnt, nreg;
    wire [3:0] nc_n;
    ttl_74ls273 nlo (.clk(waudn), .clrn(resn), .d(id[7:0]), .q(nreg[7:0]));
    ttl_74ls175 nhi (.clk(waudn), .clrn(resn), .d(id[11:8]), .q(nreg[11:8]), .qn(nc_n));
    wire k0n, k1n, nc_k2;
    ttl_74ls169 k0 (.clk(aclk), .loadn(loadn), .ud(1'b0), .enpn(1'b0), .entn(1'b0), .d(nreg[3:0]), .q(acnt[3:0]),
                    .rcon(k0n));
    ttl_74ls169 k1 (.clk(aclk), .loadn(loadn), .ud(1'b0), .enpn(k0n), .entn(k0n), .d(nreg[7:4]), .q(acnt[7:4]),
                    .rcon(k1n));
    ttl_74ls169 k2 (.clk(aclk), .loadn(loadn), .ud(1'b0), .enpn(k0n), .entn(k1n), .d(nreg[11:8]),
                    .q(acnt[11:8]), .rcon(nc_k2));
    bp_ack ack (.clk(aclk), .ce(1'b1), .Q0(acnt[0]), .Q1(acnt[1]), .Q2(acnt[2]), .Q3(acnt[3]), .Q4(acnt[4]),
                .Q5(acnt[5]), .Q6(acnt[6]), .Q7(acnt[7]), .Q8(acnt[8]), .Q9(acnt[9]), .Q10(acnt[10]),
                .Q11(acnt[11]), .RESN(resn), .DOC(doc), .TERMN(termn), .LOADN(loadn), .H1(h1), .TRG3(trg3),
                .BTG(btg));

`ifndef SYNTHESIS
    // 試験台が読む口：FIFO の語の数と i 番目の語（67401 の中）
    function integer f5_len(input integer dummy);
        f5_len = f5l.count;
    endfunction
    function [7:0] f5_item(input integer k);
        f5_item = {f5h.mem[(f5h.rp + k) % 64], f5l.mem[(f5l.rp + k) % 64]};
    endfunction
    function integer f2_len(input integer dummy);
        f2_len = fifo2[0].chip.count;
    endfunction
    function [15:0] f2_item(input integer k);
        f2_item = {fifo2[3].chip.mem[(fifo2[3].chip.rp + k) % 64], fifo2[2].chip.mem[(fifo2[2].chip.rp + k) % 64],
                   fifo2[1].chip.mem[(fifo2[1].chip.rp + k) % 64], fifo2[0].chip.mem[(fifo2[0].chip.rp + k) % 64]};
    endfunction
`endif
endmodule

`default_nettype wire
