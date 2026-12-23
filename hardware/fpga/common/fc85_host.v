// SPDX-License-Identifier: CERN-OHL-P-2.0
// fc85 の A 基板の CPU・メモリ部（docs/spec/hostbus.md）の FPGA 版。
//
// - 68000 は fx68k（third_party/fx68k、GPL-3.0）。CPU のクロックの縁は、16 MHz の縁の許可（en16）ごとに
//   立上りと立下りを交互に置く（74S74 の 2 分周と同じ。CLK8 が Low の縁が立上り）。
// - 解読、サイクルの終わり（DTACK・VPA・BERR）、Main RAM の RAS とリフレッシュは、実機の PAL の式から生成した
//   module（tests/hostbus_hdl/hostbus_pal.v の ADEC0・ADEC1・BCT・DRC・RFS、staging_pal.v の CRA）をそのまま
//   置き、16 MHz の縁と許可で回す。TTL（74S74、74LS393＋74LS30 の時間切れ、74LS163×3 の見張り、74LS138、
//   74S11、74LS148）は同じ働きの同期の論理にした。待ちの時刻は実機の回路の式で決まる。
// - 記憶の中身は別に置く：Boot ROM と文字 ROM はブロック RAM、Main RAM と Staging RAM は SDRAM（mem_* の口）。
//   DRAM の RAS・CAS と遅延線、リフレッシュの行は中身に効かないので置かない。SDRAM の読出しは AS を見て
//   すぐ始め、9 周期で値を渡す（68000 がデータを取る S6 の終わりは、待ち 0 でも 15 周期後）。SDRAM 自身の
//   リフレッシュは mem_ref_ok の周期にだけ置かせ、読出しと重ならないようにする（DR-231、LOG-89）。
//   書込みは UDS・LDS を見て出し、終わりを待たない。
// - Boot ROM は 2^ROM_AW 語だけをブロック RAM に置き、その先は消した EPROM と同じ FFFF を読む。
// - カートリッジ：CART_AW が 0 なら差していない（CARTPN＝1）。1 以上なら差してあり（CARTPN＝0）、2^CART_AW 語を
//   ブロック RAM に置き、その先の窓は FFFF を読む（エミュレータの console.rs と同じ）。書込みは捨てる。
// - ACRTC のブリッジの時間切れの線（BRGN）は 1。DOC のもの（brgn）は fabric_fpga.v から（DR-264）。
// - STG_EXT が 1 なら、Staging RAM は外（staging_fpga.v。Data Fabric の port 0 と分ける）に置き、読出しは stg_q
//   （CPU の読出しのラッチ）を取る。SDRAM は使わない。文字 ROM の調停（CRA）には Data Fabric の RQ0N・RQ9N・OPW を
//   入れ、FD のラッチの /OE（FDOEN）を出す。port 9 には、MS の間 Fabric の PA で読んだ文字 ROM の値（crom_fq）と、
//   それを FD の上位の線に出す許可（RBOEN）を出す。STG_EXT が 0 なら、それらの入力は使わない。
// - ROM_EXT が 1 なら、Boot ROM と文字 ROM の中身を外に置く（2 台で 1 つを分ける。common/rom_share.v）。番地
//   （rom_xa・crom_xa）を出し、その縁で外の ROM が取った値（rom_xq・crom_xq）を次の周期に受ける。中に置くときと
//   同じ時刻になる。
// - CART_EXT が 1 なら、カートリッジを外の記憶（xmem.v の CART）に置き、cart_in が 1 の間だけ差してある（DR-263）。
//   番地と許可は register に受けて出す（外れの判定の道を短くする。68000 が値を取り込むまで 48 MHz で 15 周期ある
//   ので、1 周期遅くても間に合う）。
`default_nettype none

module fc85_host #(
    parameter integer ROM_AW = 13,
    parameter ROM_HEX = "boot_rom.hex",
    parameter CROM_HEX = "char_rom.hex",
    parameter integer CART_AW = 0,
    parameter CART_HEX = "cart_rom.hex",
    parameter integer STG_EXT = 0,
    parameter integer ROM_EXT = 0,
    parameter integer CART_EXT = 0
) (
    input  wire        clk,        // 48 MHz
    input  wire        por,        // 電源投入のリセット（High の間）
    input  wire        en16,       // この縁で 16 MHz が立ち上がる
    input  wire        hsync,      // 映像の HSYNC（High が同期）
    // 窓の向こう
    output wire [23:1] a,
    output wire        asn,
    output wire        udsn,
    output wire        ldsn,
    output wire        rw,
    output wire [15:0] dout,
    output wire [2:0]  fc,
    output wire [7:0]  win_n,      // 74LS138：ACRTC、DOC、DSP bridge、ADPCM、Temporal、Fabric、入力、映像
    output wire        prgsn,      // DSP のプログラムの窓（$280000〜$281FFF。io_rdata・iodtkn で答える）
    output wire        cpu_rise,   // この縁が CPU の立上り
    output wire        q0,         // この CPU の立上りは q0（時刻 0 から偶数のクロック）
    output wire        t0,         // この周期が時刻 0 の縁（リセットを解いた後の最初の CPU の立上り）
    output wire        run,        // 時刻 0 を過ぎた
    output wire        resn,
    output wire        prstn,      // RESET 命令（周辺へ）
    input  wire [15:0] io_rdata,
    input  wire        iodtkn,
    input  wire        brgn,       // DOC のブリッジが受けて待っている（時間切れを DTACK にする。DR-079）
    input  wire        iovpan,
    input  wire [7:1]  irqn,
    // SDRAM の口（sdram.v）
    output wire        mem_req,
    output wire        mem_ref_ok,
    output wire        mem_ok2,
    output reg         mem_we = 1'b0,
    output reg  [21:0] mem_addr = 0,
    output reg  [15:0] mem_wdata = 0,
    output reg  [1:0]  mem_wmask = 0,
    input  wire        mem_busy,
    input  wire        mem_ack,
    input  wire [15:0] mem_rdata,
    // Staging RAM と Data Fabric（STG_EXT＝1 のとき）
    output wire        bct_clk8,
    output wire        bct_f1,
    output wire        bct_f0,
    output wire        bct_xwn,
    output wire        stg_rd,     // CPU が Staging RAM を読んでいる（ADEC の STGN が Low で R/W が High。DR-254）
    input  wire [15:0] stg_q,
    input  wire        fab_rq0n,
    input  wire        fab_rq9n,
    input  wire        fab_opw,
    input  wire [14:0] fab_pa,     // Fabric の PA14–PA0（port 9 の文字 ROM の番地）
    output wire        cra_fdoen,
    output wire        cra_rboen,  // 文字 ROM の値を FD の上位の線に出す（74LS245。port 9）
    output wire [7:0]  crom_fq,    // 文字 ROM の出力（MS の間は Fabric の番地）
    // 文字 ROM のソケットの線のベンド（char。bend_regs.v。番地は A14〜A0、値は D7〜D0）
    input  wire [74:0]       ch_map,
    input  wire [31:0]       cd_map,
    input  wire [15:0]       lf,
    // 外の ROM（ROM_EXT＝1 のとき）
    output wire [ROM_AW-1:0] rom_xa,
    input  wire [15:0]       rom_xq,
    output wire [14:0]       crom_xa,
    input  wire [7:0]        crom_xq,
    // 外のカートリッジ（CART_EXT＝1 のとき）
    input  wire              cart_in,
    output wire [18:0]       cart_xa,
    output wire              cart_xneed,
    input  wire [15:0]       cart_xq,
    // 観察
    output wire        dtackn,
    output wire        berrn,
    output wire        vpan,
    output wire        iackn,
    output wire        haltedn
);
    // ---------------------------------------------------------------- クロックとリセット
    reg clk8 = 1'b0;
    always @(posedge clk) if (en16) clk8 <= ~clk8;
    assign cpu_rise = en16 & ~clk8;
    wire cpu_fall = en16 & clk8;

    wire porn = ~por;
    reg u2_q1 = 1'b0, resn_q = 1'b0;
    always @(posedge clk)
        if (!porn) begin
            u2_q1 <= 1'b0; resn_q <= 1'b0;
        end else if (cpu_fall) begin
            u2_q1 <= 1'b1; resn_q <= u2_q1;
        end
    assign resn = resn_q;

    // 時刻の起点：リセットを解いた後の最初の CPU の立上りを、エミュレータの時刻 0（縁 0。q0 で、2CLK の位相も 0）
    // とする。実機では 4 MHz の位相は分周器で決まり、2CLK は別の発振器なので位相は決まらない。エミュレータに
    // 合わせるための約束（OI-144）
    reg t0_run = 1'b0, qt = 1'b0;
    assign t0 = cpu_rise && resn_q && !t0_run;
    assign run = t0_run;
    always @(posedge clk) begin
        if (!resn_q) t0_run <= 1'b0;
        else if (t0) t0_run <= 1'b1;
        if (!t0_run && !t0) qt <= 1'b0;
        else if (cpu_rise) qt <= ~qt;
    end
    assign q0 = cpu_rise && !qt;

    reg hs1 = 1'b0;
    always @(posedge clk) if (en16) hs1 <= hsync;

    // ---------------------------------------------------------------- 68000
    wire [15:0] iedb;
    wire erwn, oresetn;
    wire [2:0] ipln;
    // 68000 の RESET は、実機と同じく U2 が出す RESET の線（resn）。
    // fx68k はリセットを解いてから最初のバスサイクルまでが、エミュレータの 68000（リセットの例外処理 40 クロック。
    // 台帳 §2.8）より 2 クロック短いので、fx68k にだけ 2 クロック遅らせて渡し、エミュレータにそろえる [P]（OI-144）
    reg cr1 = 1'b0, cr2 = 1'b0;
    always @(posedge clk)
        if (!resn_q) begin
            cr1 <= 1'b0; cr2 <= 1'b0;
        end else if (cpu_fall) begin
            cr1 <= 1'b1; cr2 <= cr1;
        end
    // E は RESET で止まらず回り続ける（台帳 §2.5）。fx68k の E のカウンタは pwrUp でだけ 0 にするので、最初の
    // リセットの解除の最初の立下りで一度だけ放す。E↑ はエミュレータと同じ 10k＋5.5 クロックの立下りになる [P]。
    // fx68k は pwrUp で E のカウンタとマイクロサイクルの位相（T1〜T4）を同時に 0 にするので、E と最初のフェッチの
    // 位相の組はエミュレータの組（E↑ 5.5、S0 14）と 1 クロックずれる。実機の 68000 では両方とも電源投入の後の
    // 定まらない位相から回るので、どちらの組もありうる。fx68k の T は BERR（を取った BeI）が立っている間 T4 で
    // 止まるので、放した後の 1 つ目の立下りまで BERR を見せて、T だけを 1 クロック遅らせる（RESET の間なので、ほかに
    // 効かない）
    reg pwr = 1'b1, bh = 1'b1;
    always @(posedge clk)
        if (por) begin
            pwr <= 1'b1; bh <= 1'b1;
        end else if (cpu_fall) begin
            if (resn_q) pwr <= 1'b0;
            if (!pwr) bh <= 1'b0;
        end
    // VPA の認識：fx68k は VPA を立上りで取り、その立下りで VMA を出すので、S4 の立上りで取ると E↑ の 2 クロック前の
    // 認識でも間に合い、最良で計 9 クロックになる。68000 は S4 の終わりの立下りで認識し、E↑ の 3 クロック前でないと
    // 次の E を待つ（計 10〜19 クロック。台帳 §2.5、M68 図6-2・6-3）。fx68k には、AS が Low の 2 つ目の立上り
    // （S4 の次）から VPA を見せて、実機の 10〜19 クロックにそろえる [P]。外すのは VPA と同時
    reg as_r = 1'b0;
    always @(posedge clk) if (cpu_rise) as_r <= !asn;
    fx68k cpu (
        .clk(clk), .HALTn(1'b1), .extReset(~cr2), .pwrUp(pwr), .enPhi1(cpu_rise), .enPhi2(cpu_fall),
        .eRWn(erwn), .ASn(asn), .LDSn(ldsn), .UDSn(udsn), .E(), .VMAn(),
        .FC0(fc[0]), .FC1(fc[1]), .FC2(fc[2]), .BGn(), .oRESETn(oresetn), .oHALTEDn(haltedn),
        .DTACKn(dtackn), .VPAn(vpan | !as_r), .BERRn(berrn & !bh), .BRn(1'b1), .BGACKn(1'b1),
        .IPL0n(ipln[0]), .IPL1n(ipln[1]), .IPL2n(ipln[2]),
        .iEdb(iedb), .oEdb(dout), .eab(a)
    );
    assign rw = erwn;
    assign prstn = oresetn & porn;

    // ---------------------------------------------------------------- 解読
    wire romn, cromn, ramn, stgn, cartn, ioan;
    wire w1n, roen, crdn, soen, croen;
    hb_adec0 u3 (
        .A23(a[23]), .A22(a[22]), .A21(a[21]), .A20(a[20]), .A19(a[19]), .A18(a[18]), .A17(a[17]),
        .A16(a[16]), .A15(a[15]), .A14(a[14]), .A13(a[13]), .ASN(asn), .FC1(fc[1]), .FC0(fc[0]),
        .ROMN(romn), .CROMN(cromn), .RAMN(ramn), .STGN(stgn), .CARTN(cartn), .IOAN(ioan), .PRGSN(prgsn),
        .IACKN(iackn));
    wire cartp = CART_EXT != 0 ? cart_in : CART_AW != 0;
    hb_adec1 u4 (
        .ROMN(romn), .CROMN(cromn), .CARTN(cartn), .CARTPN(!cartp), .ASN(asn), .RW(rw), .STGN(stgn),
        .W1N(w1n), .ROEN(roen), .CRDN(crdn), .SOEN(soen), .CROEN(croen));
    genvar k;
    generate
        for (k = 0; k < 8; k = k + 1) begin : dec138
            assign win_n[k] = ~(~ioan & ~a[12] & (a[18:16] == k));
        end
    endgenerate

    // ---------------------------------------------------------------- サイクルの終わり
    // 時間切れ：74LS393 は AS が High の間 0、CPU の立上りで数える。74LS30 が 63 を解読する
    reg [6:0] tmo = 0;
    always @(posedge clk) if (cpu_rise) tmo <= asn ? 7'd0 : tmo + 7'd1;
    wire c63n = ~(tmo[5:0] == 6'd63);
    wire f1, f0, asqn, bct_dtkn, xwn;
    hb_bct u6 (
        .clk(clk), .ce(cpu_rise), .ASN(asn), .RW(rw), .W1N(w1n), .STGN(stgn), .C63N(c63n), .BRGN(brgn),
        .RESN(resn), .F1(f1), .F0(f0), .ASQN(asqn), .DTKN(bct_dtkn), .BERRN(berrn), .XWN(xwn));
    // 文字 ROM の調停（STG_EXT＝0 なら Fabric の port 0・9 は動かない）
    wire cra_ms, cra_k1n, cra_k0, cra_aq, cra_cle, cra_dtkn;
    stg_cra u40 (
        .clk(clk), .ce(en16), .CLK8(clk8), .F0(f0), .RQ9N(STG_EXT != 0 ? fab_rq9n : 1'b1),
        .RQ0N(STG_EXT != 0 ? fab_rq0n : 1'b1), .OPW(STG_EXT != 0 ? fab_opw : 1'b1), .ASN(asn),
        .CROMN(cromn), .MS(cra_ms), .K1N(cra_k1n), .K0(cra_k0), .AQ(cra_aq), .CLE(cra_cle), .DTKN(cra_dtkn),
        .RBOEN(cra_rboen), .FDOEN(cra_fdoen));
    wire sdtkn = bct_dtkn & cra_dtkn;
    assign bct_clk8 = clk8;
    assign bct_f1 = f1;
    assign bct_f0 = f0;
    assign bct_xwn = xwn;
    assign stg_rd = !stgn && rw;

    // ---------------------------------------------------------------- Main RAM の制御とリフレッシュ
    wire hs2, rfqn, rascn, r1n, r2n, wcln;
    wire rfbn, b4, b3, b2, b1, b0, rrasn, rckn;
    reg [11:0] wd = 0;              // 74LS163×3
    always @(posedge clk) if (en16) wd <= wcln ? wd + 12'd1 : 12'd0;
    hb_drc u7 (
        .clk(clk), .ce(en16), .HS1(hs1), .WD7(wd[7]), .WD10(wd[10]), .ASN(asn), .RAMN(ramn), .CLK8(clk8),
        .RFBN(rfbn), .RESN(resn), .HS2(hs2), .RFQN(rfqn), .RASCN(rascn), .R1N(r1n), .R2N(r2n), .WCLN(wcln));
    hb_rfs u23 (
        .clk(clk), .ce(en16), .RFQN(rfqn), .RASCN(rascn), .CLK8(clk8), .RESN(resn),
        .RFBN(rfbn), .B4(b4), .B3(b3), .B2(b2), .B1(b1), .B0(b0), .RRASN(rrasn), .RCKN(rckn));

    // 74S11：DTACK、VPA。74LS148：割込み
    assign dtackn = sdtkn & rascn & iodtkn;
    assign vpan = iackn & iovpan;
    reg [2:0] lvl;
    integer i;
    always @* begin
        lvl = 3'd0;
        for (i = 1; i <= 7; i = i + 1) if (!irqn[i]) lvl = i[2:0];
    end
    assign ipln = ~lvl;

    // ---------------------------------------------------------------- 記憶の中身
    // Boot ROM（語）。2^ROM_AW 語より先は FFFF
    wire [15:0] rom_raw;
    reg rom_hi = 1'b0;
    always @(posedge clk) rom_hi <= |(a[15:1] >> ROM_AW);
    wire [15:0] rom_q = rom_hi ? 16'hFFFF : rom_raw;

    // 文字 ROM（バイト。上位レーン。下位レーンは 74LS244 が FF を出す）。番地は 74S157 で、MS が High なら Fabric の
    // PA14–PA0、Low なら CPU の A15–A1。CPU の側は 74LS373（CLE が High の間は通し、Low で閉じる）を通す
    // （staging.md §04）
    wire [7:0] crom_d;
    reg [7:0] crom_q = 8'hFF;       // 1 段受ける（ROM の選択から Staging RAM までが 1 周期では 48 MHz に届きにくい）
    reg [7:0] crom_l = 8'hFF;
    wire [14:0] crom_a0 = (STG_EXT != 0 && cra_ms) ? fab_pa : a[15:1];
    wire [14:0] crom_a;
    wire [7:0] crom_r;
    pin_map15 mca (.m(ch_map), .v(crom_a0), .z(lf[14:0]), .q(crom_a));
    pin_map mcd (.m(cd_map), .v(crom_r), .z(lf[7:0]), .q(crom_d));
    always @(posedge clk) begin
        crom_q <= crom_d;
        if (cra_cle) crom_l <= crom_q;
    end
    generate
        if (ROM_EXT != 0) begin : g_xrom
            assign rom_xa = a[ROM_AW:1];
            assign rom_raw = rom_xq;
            assign crom_xa = crom_a;
            assign crom_r = crom_xq;
        end else begin : g_rom
            reg [15:0] rom [0:(1 << ROM_AW) - 1];
            initial $readmemh(ROM_HEX, rom);
            reg [15:0] raw = 16'hFFFF;
            reg [7:0] crom [0:32767];
            initial $readmemh(CROM_HEX, crom);
            reg [7:0] cq = 8'hFF;
            always @(posedge clk) begin
                raw <= rom[a[ROM_AW:1]];
                cq <= crom[crom_a];
            end
            assign rom_raw = raw;
            assign crom_r = cq;
            assign rom_xa = {ROM_AW{1'b0}};
            assign crom_xa = 15'd0;
        end
    endgenerate
    wire [7:0] crom_cpu = cra_cle ? crom_q : crom_l;
    assign crom_fq = crom_q;

    // カートリッジ（語）。2^CART_AW 語より先は FFFF
    wire [15:0] cart_q;
    generate
        if (CART_EXT != 0) begin : xcart
            reg [18:0] xa = 0;
            reg xn = 1'b0;
            always @(posedge clk) begin
                xa <= a[19:1];
                xn <= !cartn && rw && cart_in;
            end
            assign cart_xa = xa;
            assign cart_xneed = xn;
            assign cart_q = cart_xq;
        end else if (CART_AW > 0) begin : cart
            reg [15:0] m [0:(1 << CART_AW) - 1];
            initial $readmemh(CART_HEX, m);
            reg [15:0] raw = 16'hFFFF;
            reg hi = 1'b0;
            always @(posedge clk) begin
                raw <= m[a[CART_AW:1]];
                hi <= |(a[19:1] >> CART_AW);
            end
            assign cart_q = hi ? 16'hFFFF : raw;
        end else begin : nocart
            assign cart_q = 16'hFFFF;
        end
        if (CART_EXT == 0) begin : g_noxcart
            assign cart_xa = 19'd0;
            assign cart_xneed = 1'b0;
        end
    endgenerate

    // Main RAM・Staging RAM（SDRAM。語の番地は A22–A1）。読出しは AS を見た周期、書込みは UDS・LDS を見た
    // 周期に頼みを作り、SDRAM が空いていればすぐ渡す。SDRAM のリフレッシュは、AS が High のまま CPU の
    // 立上りを過ぎた直後の 1 周期だけ許す（次に AS が下がるのは早くて 6 周期後で、リフレッシュはその前に済む）
    wire mem_sel = ~ramn | (~stgn & (STG_EXT == 0));
    reg rd_issued = 1'b0, wr_issued = 1'b0, want = 1'b0, rd_wait = 1'b0, rise_d = 1'b0, rise_d2 = 1'b0;
    reg [15:0] mem_q = 16'hFFFF;
    assign mem_req = want & ~mem_busy;
    always @(posedge clk) begin
        rise_d <= cpu_rise;
        rise_d2 <= rise_d;
    end
    assign mem_ref_ok = rise_d & asn;
    // ほかの使い手（mem_arb.v）が始めてよい周期：68000 の頼みが残っておらず、AS が High なら立上りの直後の
    // 2 周期（AS が下がるのは早くて次の立上りで、ほかの使い手の読出しの 10 周期の後に ACT を出しても、68000 が
    // 取り込む 15 周期目に間に合う）、AS が Low なら、このサイクルの SDRAM の頼みを出し終えたか、SDRAM を
    // 使わないサイクル（AS が戻ってから次に下がるまで 9 周期以上ある）
    assign mem_ok2 = ~want & ((asn & (rise_d | rise_d2)) | (~asn & (~mem_sel | rd_issued | wr_issued)));
    always @(posedge clk) begin
        if (mem_req) begin
            want <= 1'b0;
            rd_wait <= ~mem_we;
        end
        if (asn) begin
            rd_issued <= 1'b0;
            wr_issued <= 1'b0;
        end else if (mem_sel && rw && !rd_issued) begin
            rd_issued <= 1'b1;
            want <= 1'b1;
            mem_we <= 1'b0;
            mem_addr <= a[22:1];
        end else if (mem_sel && !rw && !(udsn && ldsn) && !wr_issued) begin
            wr_issued <= 1'b1;
            want <= 1'b1;
            mem_we <= 1'b1;
            mem_addr <= a[22:1];
            mem_wdata <= dout;
            mem_wmask <= {~udsn, ~ldsn};
        end
        if (mem_ack && rd_wait) begin
            mem_q <= mem_rdata;
            rd_wait <= 1'b0;
        end
    end

    // 68000 のデータの入力（だれも出さなければ引上げの FFFF）
    reg [15:0] idata = 16'hFFFF;
    always @(posedge clk)
        if (!romn) idata <= rom_q;
        else if (!cromn) idata <= {crom_cpu, 8'hFF};
        else if (!cartn && cartp) idata <= cart_q;
        else if (!stgn && STG_EXT != 0) idata <= stg_q;
        else if (mem_sel) idata <= (mem_ack && rd_wait) ? mem_rdata : mem_q;
        else if (!ioan || !prgsn) idata <= io_rdata;
        else idata <= 16'hFFFF;
    assign iedb = idata;
endmodule

`default_nettype wire
