// SPDX-License-Identifier: CERN-OHL-P-2.0
// Data Fabric（docs/spec/fabric.md）の FPGA 版。部品ごとの模型 tests/fabric_hdl/fabric.v を、48 MHz の同期の論理に
// 写した。PAL と PROM は模型と同じ生成物（tests/fabric_hdl/fabric_pal.v。`py tools/fabric/fabric_logic.py --verilog`）
// を、48 MHz と許可で回す。TTL は同じ働きの論理にした。範囲は模型と同じで、ポートの向こうは外に置く。
//
// 模型との違い：
// - クロック：16 MHz の縁の許可（en16）に、TIM の SCLK・LCLK の許可を重ねる（模型の非合成の道と同じ）。
// - CPU のストローブの戻りで取る部品（設定のレジスタ U14–U31、PORT_RESET）は、48 MHz で書込みの信号の立上りを見て、
//   1 周期前の内部の書込みバス（ID）と A6 を取る。ストローブは 16 MHz の縁の直後に変わるので、次の 16 MHz の縁の
//   前に変わる（模型と同じ）。
// - B ファイル（74LS670）：WBFN が下がってから 16 MHz の縁を 2 つ過ぎた後の周期から、Low の間、周期ごとに書く。
//   模型の /GW の 21 ns の遅れと同じく、取込みのスロット c の LCLK から新しい値が入り、c−1 は古い値（DR-150）。
// - A ファイル（74S189）：AWQN が Low の周期の終わりの 16 MHz の縁（模型の /AWE の立上り）で書く。書く間の出力の
//   切離しは、その間に A バスを取る部品がないので置かない。
// - 3 状態のバスは選択の論理に、引上げは 1 にした。FD は、ANX が出す（fd_wen）か、外のポートの値（fd_in）。
// - エミュレータに合わせた点 [V]（OI-147）：RDY の PAL と、トリガの同期化の 1 段目（U36）は、スロットの最後の周期
//   （次の周期の終わりが q0 の縁）の終わりで取る。エミュレータ（fabric.rs の sample_rdy、sync_trigger）は、ポートの
//   準備の線とトリガのレベルを、スロットの終わりまで進めた値で見る（回路は q2 の縁）。どちらの出力も、スロットの
//   終わりの縁より前には読まれない。RDY の PAL の S・D は、回路と同じ q2 の縁の値を使う。
// - PORT_RESET は、ストローブの戻りの後の最初の q0 の縁で消す 1 周期のパルス（port_rst）も出す（エミュレータの
//   port_reset と同じ時点。回路の rstn はストローブの間 Low）。
`default_nettype none

module fabric_fpga (
    input  wire        clk,        // 48 MHz
    input  wire        en16,       // この周期の終わりの縁で 16 MHz が立ち上がる
    input  wire        en16p,      // 次の周期の終わりの縁で 16 MHz が立ち上がる
    input  wire        resn,       // 電源投入のリセット（TIM、PRST）
    // CPU のインタフェース（A 基板から）
    input  wire [11:1] cpu_a,
    input  wire        cpu_rw,
    input  wire        cpu_fcsn,
    input  wire        cpu_udsn,
    input  wire        cpu_ldsn,
    input  wire [15:0] cpu_d,
    output wire [15:0] cpu_q,      // U3–U4 の出力（cpu_rden の間だけ意味がある）
    output wire        cpu_rden,
    output wire        dtackn,     // HACK の DTK（基板では U69 で開放コレクタにして IODTKN へ）
    output wire        irq3n,
    // ポートの側
    input  wire [15:0] fd_in,      // ポートが FD に出している値
    output wire [15:0] fd_out,     // ANX の出力（fd_wen の間）
    output wire        fd_wen,
    output wire [15:0] fd,         // FD の値
    output wire [15:0] pa,
    input  wire        docpresn,
    output wire        doc,
    input  wire [15:8] presn,
    input  wire        rdy1,
    input  wire        rdy2,
    input  wire        ir3,
    input  wire        or4,
    input  wire        ir5,
    input  wire        or10,
    input  wire        xrdy,
    input  wire [5:1]  trig,
    input  wire [2:1]  vtrig,      // トリガ 1・2（VBlank・HBlank）の別の口：次のスロットの q1 の縁で取る（下の注）
    input  wire        p1rn,
    input  wire        p2rn,
    input  wire        p1mn,
    output wire        abqn,
    output wire [15:0] id,
    output wire        waudn,
    output wire [15:0] rstn,       // PORT_RESET（回路の線。ストローブの間 Low）
    output wire [15:0] port_rst,   // PORT_RESET（エミュレータの時点の 1 周期のパルス。bit n が port n）
    output wire        slot_end,   // この周期の終わりの縁が q0（SCLK）
    output wire        sclk,
    output wire        lclk,
    output wire        wphn,
    output wire        ph1,
    output wire        ph0,
    output wire        opldn,
    output wire        opvd,
    output wire        nxlg,
    output wire        nxp0,
    output wire        nxw,
    output wire [3:0]  opp,
    output wire        rq0n,
    output wire        rq9n,
    output wire        abhn,
    output wire        abln,
    output wire        absn,
    output wire        t67n,
    output wire        xsn,
    output wire        opw,
    output wire        sid,
    output wire        si3,
    output wire        si5,
    output wire        so4,
    output wire        oe4n,
    output wire        t6wn,
    output wire        t7rn,
    output wire        oe2n,
    input  wire        syn1,
    input  wire        syn2n,
    input  wire        dcsn,
    output wire        bwn,
    output wire        bcn,
    output wire        b374oen,
    output wire        brgn,
    output wire        opword
);
    // ------------------------------------------------------------------ 時刻（TIM）と許可
    wire PH1, PH0, SX, SCLK, MCLK, LCLK, WPHN, AWQN, AWN;
    pal_tim u_tim (.clk(clk), .ce(en16), .RESN(resn), .AWN(AWN), .PH1(PH1), .PH0(PH0), .SX(SX),
                   .SCLK(SCLK), .MCLK(MCLK), .LCLK(LCLK), .WPHN(WPHN), .AWQN(AWQN));
    assign sclk = SCLK;
    assign lclk = LCLK;
    assign wphn = WPHN;
    assign ph1 = PH1;
    assign ph0 = PH0;
    wire sclk_ce = en16 & ~WPHN;           // この縁で SCLK が立つ（q0 の縁）
    wire lclk_ce = en16 & ~PH1 & PH0;      // この縁で MCLK・LCLK が立つ（q2 の縁）
    wire last_ce = en16p & ~WPHN;          // スロットの最後の周期
    assign slot_end = sclk_ce;

    // ------------------------------------------------------------------ CPU の窓（HDEC0–1、HACK、U1–U6）
    assign id = cpu_d;
    wire VLDN, AREQN, CHN, GLN, RAFN, RMODN, RDENN;
    pal_hdec0 u_hdec0 (.FCSN(cpu_fcsn), .UDSN(cpu_udsn), .LDSN(cpu_ldsn), .RW(cpu_rw),
                       .A11(cpu_a[11]), .A10(cpu_a[10]), .A9(cpu_a[9]), .A8(cpu_a[8]), .A7(cpu_a[7]),
                       .A6(cpu_a[6]), .A5(cpu_a[5]), .A4(cpu_a[4]), .A3(cpu_a[3]), .A2(cpu_a[2]), .A1(cpu_a[1]),
                       .VLDN(VLDN), .AREQN(AREQN), .CHN(CHN), .GLN(GLN), .RAFN(RAFN), .RMODN(RMODN),
                       .RDENN(RDENN));
    wire W1XN, WSRCN, WDSTN, WBFN, WPRSTN, RDST0N, RDST1N;
    pal_hdec1 u_hdec1 (.CHN(CHN), .GLN(GLN), .RW(cpu_rw), .A6(cpu_a[6]), .A4(cpu_a[4]), .A3(cpu_a[3]),
                       .A2(cpu_a[2]), .A1(cpu_a[1]), .W1XN(W1XN), .WSRCN(WSRCN), .WDSTN(WDSTN), .WBFN(WBFN),
                       .WPRSTN(WPRSTN), .WAUDN(waudn), .RST0N(RDST0N), .RST1N(RDST1N));
    wire YN, CAPN, HREQN, DTKN, BWN, BCN, BDTN;
    pal_hack u_hack (.clk(clk), .ce(en16), .AREQN(AREQN), .VLDN(VLDN), .SCLK(SCLK), .SYN1(syn1),
                     .SYN2N(syn2n), .DCSN(dcsn), .YN(YN), .CAPN(CAPN), .HREQN(HREQN), .DTKN(DTKN), .BWN(BWN),
                     .BCN(BCN), .BDTN(BDTN));
    assign dtackn = DTKN;
    assign bwn = BWN;
    assign bcn = BCN;
    // U5–U6（74LS138）：チャネルごとの 0x10〜0x1E の書込みの信号（Y1 FORMAT、Y2 MASK、Y3 XOR、Y4 SHIFT、Y5 TRIGGER、
    // Y6 CTRL、Y7 STATUS）
    wire [7:0] u5_yn = (~W1XN & ~cpu_a[6]) ? ~(8'd1 << cpu_a[3:1]) : 8'hFF;
    wire [7:0] u6_yn = (~W1XN & cpu_a[6]) ? ~(8'd1 << cpu_a[3:1]) : 8'hFF;

    // ------------------------------------------------------------------ 設定のレジスタ（U14–U31）
    // 書込みの信号の立上り（ストローブの戻り）で、1 周期前の ID・A6 を取る
    reg [15:0] id_d = 16'd0;
    reg        a6_d = 1'b0, wsrcn_d = 1'b1, wdstn_d = 1'b1;
    reg  [7:0] u5_d = 8'hFF, u6_d = 8'hFF;
    always @(posedge clk) begin
        id_d <= id;
        a6_d <= cpu_a[6];
        wsrcn_d <= WSRCN;
        wdstn_d <= WDSTN;
        u5_d <= u5_yn;
        u6_d <= u6_yn;
    end
    wire up_src = WSRCN & ~wsrcn_d;
    wire up_dst = WDSTN & ~wdstn_d;
    wire [7:0] up5 = u5_yn & ~u5_d;
    wire [7:0] up6 = u6_yn & ~u6_d;
    reg  [3:0] src0 = 4'd0, src1 = 4'd0, dst0 = 4'd0, dst1 = 4'd0;
    reg  [2:0] fmt0 = 3'd0, fmt1 = 3'd0;
    reg  [7:0] sh0 = 8'd0, sh1 = 8'd0;
    reg [15:0] mask0 = 16'hFFFF, mask1 = 16'hFFFF, xor0 = 16'd0, xor1 = 16'd0;
    reg  [5:0] trg0 = 6'd0, trg1 = 6'd0;
    always @(posedge clk) begin
        // U14–U17（74LS173。U14・U16 は A6＝0、U15・U17 は A6＝1 で取る）
        if (up_src) begin
            if (a6_d) src1 <= id_d[3:0]; else src0 <= id_d[3:0];
        end
        if (up_dst) begin
            if (a6_d) dst1 <= id_d[3:0]; else dst0 <= id_d[3:0];
        end
        // U18–U19（FORMAT）、U20–U21（SHIFT）、U22–U25（MASK）、U26–U29（XOR）、U30–U31（TRIGGER）
        if (up5[1]) fmt0 <= id_d[2:0];
        if (up6[1]) fmt1 <= id_d[2:0];
        if (up5[4]) sh0 <= id_d[7:0];
        if (up6[4]) sh1 <= id_d[7:0];
        if (up5[2]) mask0 <= id_d;
        if (up6[2]) mask1 <= id_d;
        if (up5[3]) xor0 <= id_d;
        if (up6[3]) xor1 <= id_d;
        if (up5[5]) trg0 <= id_d[5:0];
        if (up6[5]) trg1 <= id_d[5:0];
    end
    wire DBCHN;
    wire DBCH = ~DBCHN;                       // U40
    wire [3:0] db_src = DBCH ? src1 : src0;   // 判断バス（DBCH のチャネル）
    wire [3:0] db_dst = DBCH ? dst1 : dst0;
    wire [2:0] db_fmt = DBCH ? fmt1 : fmt0;
    wire [15:0] op;
    wire op_ch = op[1];
    wire [7:0] k_shift8 = op_ch ? sh1 : sh0;  // 変換の設定（OP の CH のチャネル）
    wire [15:0] k_mask = op_ch ? mask1 : mask0;
    wire [15:0] k_xor = op_ch ? xor1 : xor0;
    wire [4:0] k_shift = k_shift8[4:0];

    // ------------------------------------------------------------------ B ファイル（74LS670×4）
    reg gw1 = 1'b1, gw2 = 1'b1;
    always @(posedge clk)
        if (en16) begin
            gw1 <= WBFN;
            gw2 <= gw1;
        end
    wire bf_we = ~(gw2 | WBFN);
    reg [15:0] bf0 = 16'd0, bf1 = 16'd0, bf2 = 16'd0, bf3 = 16'd0;
    always @(posedge clk)
        if (bf_we)
            case ({cpu_a[6], cpu_a[4]})
                2'd0: bf0 <= id;
                2'd1: bf1 <= id;
                2'd2: bf2 <= id;
                default: bf3 <= id;
            endcase
    wire BENN, BA1, BA0, SLOEN, HWOEN, PSCN, PDCN, HRCN;
    reg [15:0] bf_q;
    always @*
        case ({BA1, BA0})
            2'd0: bf_q = bf0;
            2'd1: bf_q = bf1;
            2'd2: bf_q = bf2;
            default: bf_q = bf3;
        endcase
    wire [15:0] bbus = BENN ? 16'hFFFF : bf_q;

    // ------------------------------------------------------------------ PORT_RESET（PRST）
    wire RST2N, RST3N, RST4N, RST5N, RST6N, RST7N, RST10N;
    pal_prst u_prst (.WPRSTN(WPRSTN), .D2(id[2]), .D3(id[3]), .D4(id[4]), .D5(id[5]), .D6(id[6]), .D7(id[7]),
                     .D10(id[10]), .RESN(resn), .RST2N(RST2N), .RST3N(RST3N), .RST4N(RST4N), .RST5N(RST5N),
                     .RST6N(RST6N), .RST7N(RST7N), .RST10N(RST10N));
    assign rstn = {5'b11111, RST10N, 2'b11, RST7N, RST6N, RST5N, RST4N, RST3N, RST2N, 2'b11};
    reg [15:0] rstn_d = 16'hFFFF, prst_mask = 16'd0;
    reg wprstn_d = 1'b1, prst_pend = 1'b0;
    always @(posedge clk) begin
        rstn_d <= rstn;
        wprstn_d <= WPRSTN;
        if (WPRSTN && !wprstn_d) begin
            prst_pend <= 1'b1;
            prst_mask <= ~rstn_d;
        end else if (sclk_ce) prst_pend <= 1'b0;
    end
    assign port_rst = (sclk_ce && prst_pend) ? prst_mask : 16'd0;

    // ------------------------------------------------------------------ 順序と状態
    wire AC2N, AC1N, AC0N, GRN, GWN, KEEPN, STVN, STLN;
    wire CRUNN, CRAN, CRLDN, CARMN, CK1N, CK0N, ORLDN, ORUNN;
    wire ACHN, AOP2N, AOP1N, AOP0N, ACCRN, ACCWN;
    wire INFN, Q1N, Q0N, EPCN, ELASTN, TLN, TCHN, TLASTN;
    wire P2N0, P1N0, P0N0, OKN0, DONEN0, ERRN0, NBSYXN0, NRUN0N0;
    wire P2N1, P1N1, P0N1, OKN1, DONEN1, ERRN1, NBSYXN1, NRUN0N1;
    wire SYN2N0, RISEN0, ARMN0, PENDN0, MISSN0, STALN0, ARMXN0, WAITN0;
    wire SYN2N1, RISEN1, ARMN1, PENDN1, MISSN1, STALN1, ARMXN1, WAITN1;
    wire STRQ0, STPQ0, WDQ0, WEQ0, WMQ0, STRQ1, STPQ1, WDQ1, WEQ1, WMQ1;
    wire ERN0, ERN1, KILN0, KILN1, KEN, KTN, BLKN0, BLKN1;
    wire RLDN0, RLDN1, CNTN0, CNTN1, STEN0, STEN1, SVN0, SVN1;
    wire SRDY, DRDY, READY;
    wire GOKS, ADDRS, SOKD, ADDRD;
    wire OPLDN, OPVD, CD, SDN, LAN, ABTN;
    wire DNR, DNW, ERRKN, ODN, TOR, DNRQN;
    wire CY;
    wire DOCN = docpresn;
    assign doc = ~docpresn;                    // U40

    // つなぎの門（DR-182。fabric.v の末尾と同じ）
    wire usel, oks, lg, hold, nxv;
    wire [3:0] nxport = usel ? db_dst : db_src;            // U32
    wire [7:0] atr;
    prom_atr u_atr (.A({db_fmt, usel, nxport}), .E1N(1'b0), .E2N(1'b0), .Q(atr));
    // U33（74LS151）：port 8〜15 の /PRES（port 9 は常にある。port 0〜7 は /G で「ある」）。W は /Y
    wire [7:0] u33_d = {presn[15:10], 1'b0, presn[8]};
    wire u33_w = ~(nxport[3] & u33_d[nxport[2:0]]);
    wire busyn0 = P2N0 & P1N0;                             // U41
    wire busyn1 = P2N1 & P1N1;
    wire BUSY0 = ~busyn0;                                  // U63
    wire BUSY1 = ~busyn1;
    wire [2:0] op_fmt = op[9:7];
    wire f4a = ~(op_fmt[1] | op_fmt[0]);                   // U43
    wire f4 = op_fmt[2] & f4a;                             // U41
    wire imm0 = ~(trg0[0] | trg0[1] | trg0[2]);            // U43
    wire imm1 = ~(trg1[0] | trg1[1] | trg1[2]);
    wire h0 = ~(SX | CRUNN | db_src[0]);                   // U42
    wire h1 = ~(db_src[1] | db_src[2] | db_src[3]);
    assign hold = h0 & h1;                                 // U41
    wire lg_x = nxport[1] ^ nxport[0];                     // U44
    wire lg_or = nxport[0] | doc;                          // U68
    wire lg_n = ~(lg_x & lg_or);                           // U70
    assign lg = ~(nxport[3] | nxport[2] | lg_n);           // U42
    assign usel = ~(INFN & (CRLDN | CK0N));                // U68・U70
    assign nxv = ~(GRN & GWN);                             // U70
    wire oks_a = ~(doc & atr[3] & u33_w);                  // U71
    wire oks_b = ~(DOCN & atr[4] & u33_w);
    assign oks = ~(oks_a & oks_b);                         // U70
    wire irqs0 = ~(DONEN0 & ERRN0);                        // U63
    wire irqs1 = ~(DONEN1 & ERRN1);
    assign irq3n = ~((trg0[5] & irqs0) | (trg1[5] & irqs1));   // U69（開放コレクタ）
    wire DCS = ~dcsn;                                      // U62
    assign brgn = ~(DCS & doc);                            // U69
    assign b374oen = ~(DCS & cpu_rw);                      // U71
    assign abqn = ABTN | WPHN;                             // U68

    // NX（74LS374×2、SCLK）：bit 0 有効、1 CH、5–2 ポート、6 向き、9–7 FORMAT、10 W16、11 LG、12 FLAG、13 TWO、
    // 14 STVN、15 STLN
    wire [15:0] nx_d = {STLN, STVN, atr[7], atr[2], lg, atr[5], db_fmt, usel, nxport, DBCH, nxv};
    reg  [15:0] nx = 16'hC000;
    always @(posedge clk) if (sclk_ce) nx <= nx_d;
    // OP（74LS377×2、SCLK、/G ＝ OPLDN）
    reg  [15:0] op_r = 16'd0;
    always @(posedge clk) if (sclk_ce && !OPLDN) op_r <= {2'b00, nx[13:8], nx[7:1], OPVD};
    assign op = op_r;
    wire op_v = op[0];
    wire [3:0] op_port = op[5:2];
    wire op_w = op[6];
    wire op_w16 = op[10];
    wire op_lg = op[11];
    wire op_flag = op[12];
    wire op_two = op[13];
    assign opldn = OPLDN;
    assign opvd = OPVD;
    assign nxlg = nx[11];
    assign nxp0 = nx[2];
    assign nxw = nx[6];
    assign opp = op_port;
    assign opw = op_w;
    assign opword = op_w16;

    pal_cst u_cst (.P2N0(P2N0), .P1N0(P1N0), .P0N0(P0N0), .P2N1(P2N1), .P1N1(P1N1), .P0N1(P0N1),
                   .STRQ0(STRQ0), .STRQ1(STRQ1), .STPQ0(STPQ0), .STPQ1(STPQ1), .DBCHN(DBCHN),
                   .ARMXN0(ARMXN0), .ARMXN1(ARMXN1), .CRUNN(CRUNN), .CRAN(CRAN), .CRLDN(CRLDN), .CARMN(CARMN),
                   .CK1N(CK1N), .CK0N(CK0N), .ORLDN(ORLDN), .ORUNN(ORUNN));
    pal_dpa u_dpa (.S0(db_src[0]), .S1(db_src[1]), .S2(db_src[2]), .S3(db_src[3]), .D0(db_dst[0]), .D1(db_dst[1]),
                   .D2(db_dst[2]), .D3(db_dst[3]), .X(SX), .OPV(op_v), .GOKS(GOKS), .OPFL(op_flag), .OPVD(OPVD),
                   .NXFL(nx[12]), .ADDRS(ADDRS), .SOKD(SOKD), .ADDRD(ADDRD));
    // RDY：S・D は q2 の縁の値、準備の線はスロットの最後の周期の値（上の注）。READY（組合せ）は今の S・D
    reg [3:0] rq_s = 4'd0, rq_d = 4'd0;
    always @(posedge clk)
        if (lclk_ce) begin
            rq_s <= db_src;
            rq_d <= db_dst;
        end
    wire [3:0] ry_s = last_ce ? rq_s : db_src;
    wire [3:0] ry_d = last_ce ? rq_d : db_dst;
    pal_rdy u_rdy (.clk(clk), .ce(last_ce), .S0(ry_s[0]), .S1(ry_s[1]), .S2(ry_s[2]), .S3(ry_s[3]),
                   .D0(ry_d[0]), .D1(ry_d[1]), .D2(ry_d[2]), .D3(ry_d[3]), .RDY1(rdy1), .RDY2(rdy2),
                   .OR4(or4), .OR10(or10), .IR3(ir3), .SRDY(SRDY), .DRDY(DRDY), .IR5(ir5), .READY(READY),
                   .XRDY(xrdy));
    pal_elg u_elg (.INFN(INFN), .Q1N(Q1N), .EPCN(EPCN), .CRUNN(CRUNN), .CRAN(CRAN), .CRLDN(CRLDN), .CARMN(CARMN),
                   .READY(READY), .GOKS(GOKS), .ADDRS(ADDRS), .SOKD(SOKD), .CD(CD), .HREQN(HREQN), .GRN(GRN),
                   .AC2N(AC2N), .AC1N(AC1N), .AC0N(AC0N), .GWN(GWN), .KEEPN(KEEPN), .STVN(STVN), .STLN(STLN),
                   .ADDRD(ADDRD));
    pal_seq u_seq (.clk(clk), .ce(sclk_ce), .AC2N(AC2N), .AC1N(AC1N), .AC0N(AC0N), .GRN(GRN), .GWN(GWN),
                   .KEEPN(KEEPN), .CK1N(CK1N), .CK0N(CK0N), .CRLDN(CRLDN), .ORLDN(ORLDN), .ORUNN(ORUNN),
                   .DBCHN(DBCHN), .ACHN(ACHN), .AOP2N(AOP2N), .AOP1N(AOP1N), .AOP0N(AOP0N), .ACCRN(ACCRN),
                   .ACCWN(ACCWN), .HOLD(hold));
    pal_opa u_opa (.clk(clk), .ce(sclk_ce), .NXV(nx[0]), .NXCH(nx[1]), .NXTW(nx[13]), .NXLG(nx[11]), .OPV(op_v),
                   .OPCH(op_ch), .OPTW(op_two), .OPLG(op_lg), .ODN(ODN), .STPQ0(STPQ0), .STPQ1(STPQ1),
                   .OPLDN(OPLDN), .OPVD(OPVD), .SDN(SDN), .LAN(LAN), .CD(CD), .ABTN(ABTN), .TOR(TOR));

    // U38（74LS163、LCLK、/CLR ＝ LA）：延びたアクセスの間の LCLK を数え、16 スロット目に TOUT
    wire LA = ~LAN;
    reg [3:0] u38 = 4'd0;
    always @(posedge clk) if (lclk_ce) u38 <= LA ? u38 + 4'd1 : 4'd0;
    wire TOUT = u38 == 4'hF;
    pal_opb u_opb (.clk(clk), .ce(lclk_ce), .SDN(SDN), .LAN(LAN), .OPW(op_w), .P1RN(p1rn), .P2RN(p2rn),
                   .P1MN(p1mn), .TOUT(TOUT), .INFN(INFN), .Q1N(Q1N), .EPCN(EPCN), .ELASTN(ELASTN), .TLN(TLN),
                   .DNR(DNR), .ODN(ODN), .TOR(TOR), .DNRQN(DNRQN), .DNW(DNW), .ERRKN(ERRKN), .TLASTN(TLASTN));
    pal_els u_els (.clk(clk), .ce(lclk_ce), .ACCRN(ACCRN), .ACCWN(ACCWN), .AOP2N(AOP2N), .AOP1N(AOP1N), .CY(CY),
                   .DNR(DNR), .DNW(DNW), .ACHN(ACHN), .KEN(KEN), .KTN(KTN), .INFN(INFN), .Q1N(Q1N), .Q0N(Q0N),
                   .EPCN(EPCN), .ELASTN(ELASTN), .TLN(TLN), .TCHN(TCHN), .TLASTN(TLASTN));
    pal_evt u_evt (.STPQ0(STPQ0), .STPQ1(STPQ1), .ERRKN(ERRKN), .OPCH(op_ch), .TLN(TLN), .TCHN(TCHN),
                   .TLASTN(TLASTN), .DNW(DNW), .INFN(INFN), .Q1N(Q1N), .Q0N(Q0N), .AOP2N(AOP2N), .CY(CY),
                   .ERN0(ERN0), .KILN0(KILN0), .KILN1(KILN1), .KEN(KEN), .KTN(KTN), .BLKN0(BLKN0),
                   .BLKN1(BLKN1), .ERN1(ERN1), .ACHN(ACHN));
    pal_adc u_adc (.AOP2N(AOP2N), .AOP1N(AOP1N), .AOP0N(AOP0N), .ACHN(ACHN), .ACCRN(ACCRN), .STVN(nx[14]),
                   .EACH0(trg0[3]), .EACH1(trg1[3]), .IMM0(imm0), .IMM1(imm1), .RLDN0(RLDN0), .RLDN1(RLDN1),
                   .CNTN0(CNTN0), .CNTN1(CNTN1), .STEN0(STEN0), .STEN1(STEN1), .SVN0(SVN0), .SVN1(SVN1));
    pal_chs u_chs0 (.clk(clk), .ce(lclk_ce), .RLDN(RLDN0), .CNTN(CNTN0), .CY(CY), .OKS(oks), .BLKN(BLKN0),
                    .KILN(KILN0), .ERN(ERN0), .STRQ(STRQ0), .LOOP(trg0[4]), .WDQ(WDQ0), .WEQ(WEQ0),
                    .NBSYXN(NBSYXN0), .P2N(P2N0), .P1N(P1N0), .P0N(P0N0), .OKN(OKN0), .DONEN(DONEN0), .ERRN(ERRN0),
                    .NRUN0N(NRUN0N0));
    pal_chs u_chs1 (.clk(clk), .ce(lclk_ce), .RLDN(RLDN1), .CNTN(CNTN1), .CY(CY), .OKS(oks), .BLKN(BLKN1),
                    .KILN(KILN1), .ERN(ERN1), .STRQ(STRQ1), .LOOP(trg1[4]), .WDQ(WDQ1), .WEQ(WEQ1),
                    .NBSYXN(NBSYXN1), .P2N(P2N1), .P1N(P1N1), .P0N(P0N1), .OKN(OKN1), .DONEN(DONEN1), .ERRN(ERRN1),
                    .NRUN0N(NRUN0N1));

    // トリガ：発生源の選択（U34–U35、74LS151。入力 0、6、7 は Low）と同期化の 1 段目（U36。上の注）。
    // vtrig（video_out.v の VBlank・HBlank。2CLK の縁 t から ⌈t/315⌉＋2 の縁で変わる）は、スロットの終わりより前の
    // 2CLK の縁までのレベルになるよう、次のスロットの q1 の縁で取って足す（DR-244）。U36 の出力を見るのは q2 の縁
    // （LCLK）の PAL だけなので、取る縁を q1 に遅らせても、見る値は変わらない
    wire [7:0] trig_d = {2'b00, trig, 1'b0};
    wire u34_y = trig_d[trg0[2:0]];
    wire u35_y = trig_d[trg1[2:0]];
    reg [1:0] s1a = 2'b00, s1q = 2'b00;
    reg [2:0] tsel0 = 3'd0, tsel1 = 3'd0;
    wire [7:0] vtrig_d = {5'd0, vtrig, 1'b0};
    wire q1_ce = en16 & ~PH1 & ~PH0;       // この縁が q1
    always @(posedge clk) begin
        if (last_ce) begin
            s1a <= {u35_y, u34_y};
            tsel0 <= trg0[2:0];
            tsel1 <= trg1[2:0];
        end
        if (q1_ce) s1q <= {s1a[1] | vtrig_d[tsel1], s1a[0] | vtrig_d[tsel0]};
    end
    pal_sts u_sts0 (.clk(clk), .ce(lclk_ce), .S1Q(s1q[0]), .NBSYXN(NBSYXN0), .NRUN0N(NRUN0N0), .STRQ(STRQ0),
                    .STEN(STEN0), .WMQ(WMQ0), .IMM(imm0), .SVN(SVN0), .STLN(nx[15]), .P1N(P1N0), .P0N(P0N0),
                    .ARMXN(ARMXN0), .SYN2N(SYN2N0), .RISEN(RISEN0), .ARMN(ARMN0), .PENDN(PENDN0),
                    .MISSN(MISSN0), .STALN(STALN0), .WAITN(WAITN0), .BLKN(BLKN0));
    pal_sts u_sts1 (.clk(clk), .ce(lclk_ce), .S1Q(s1q[1]), .NBSYXN(NBSYXN1), .NRUN0N(NRUN0N1), .STRQ(STRQ1),
                    .STEN(STEN1), .WMQ(WMQ1), .IMM(imm1), .SVN(SVN1), .STLN(nx[15]), .P1N(P1N1), .P0N(P0N1),
                    .ARMXN(ARMXN1), .SYN2N(SYN2N1), .RISEN(RISEN1), .ARMN(ARMN1), .PENDN(PENDN1),
                    .MISSN(MISSN1), .STALN(STALN1), .WAITN(WAITN1), .BLKN(BLKN1));
    pal_req u_req0 (.clk(clk), .ce(lclk_ce), .CAPN(CAPN), .CTRLN(u5_yn[6]), .STATN(u5_yn[7]), .D0(id[0]),
                    .D1(id[1]), .D3(id[3]), .D4(id[4]), .BUSY(BUSY0), .STRQ(STRQ0), .STPQ(STPQ0), .WDQ(WDQ0),
                    .WEQ(WEQ0), .WMQ(WMQ0));
    pal_req u_req1 (.clk(clk), .ce(lclk_ce), .CAPN(CAPN), .CTRLN(u6_yn[6]), .STATN(u6_yn[7]), .D0(id[0]),
                    .D1(id[1]), .D3(id[3]), .D4(id[4]), .BUSY(BUSY1), .STRQ(STRQ1), .STPQ(STPQ1), .WDQ(WDQ1),
                    .WEQ(WEQ1), .WMQ(WMQ1));

    // ------------------------------------------------------------------ 番地と COUNT（fabric.md §05）
    wire AA3N, AA2N, AA1N, AR0N, AW0N, CIN;
    pal_afc0 u_afc0 (.clk(clk), .ce(sclk_ce), .AC2N(AC2N), .AC1N(AC1N), .AC0N(AC0N), .CK1N(CK1N), .CK0N(CK0N),
                     .DBCHN(DBCHN), .HCH(cpu_a[6]), .HA3(cpu_a[3]), .HA2(cpu_a[2]), .HRW(cpu_rw), .AA3N(AA3N),
                     .AA2N(AA2N), .AA1N(AA1N), .AR0N(AR0N), .AW0N(AW0N), .AWN(AWN), .CIN(CIN));
    pal_afc1 u_afc1 (.clk(clk), .ce(sclk_ce), .AC2N(AC2N), .AC1N(AC1N), .AC0N(AC0N), .DBCHN(DBCHN), .HRW(cpu_rw),
                     .BENN(BENN), .BA1(BA1), .BA0(BA0), .SLOEN(SLOEN), .HWOEN(HWOEN), .PSCN(PSCN), .PDCN(PDCN),
                     .HRCN(HRCN));
    // U64（74S10）：語の bit 0。q3 は書き（AW0N）、q0〜q2 は読み（AR0N）
    wire u64_0 = ~(AR0N & WPHN);
    wire u64_1 = ~(AW0N & PH1 & PH0);
    wire [3:0] aan = {AA3N, AA2N, AA1N, ~(u64_0 & u64_1)};
    // A ファイル（74S189×4）：反転して出すので、反転した値を書く。中身は 0（反転して F）
    reg [15:0] af [0:15];
    integer i;
    initial for (i = 0; i < 16; i = i + 1) af[i] = 16'hFFFF;
    wire [15:0] adin;
    always @(posedge clk) if (en16 && !AWQN) af[aan] <= adin;
    wire [15:0] abus = ~af[aan];
    // 加算器（74S283×4）と和のラッチ（74ALS534×2、LCLK、反転の出力）、U12–U13（CPU の書込み → A ファイル）
    wire [15:0] sum = abus + bbus + {15'd0, CIN};
    reg [15:0] sl = 16'd0;
    always @(posedge clk) if (lclk_ce) sl <= sum;
    assign adin = !SLOEN ? ~sl : !HWOEN ? ~id : 16'hFFFF;
    assign CY = |abus;                                     // U65–U67

    // PS・PD・U7–U8（LCLK ∧ PSC・PDC・HRC。U72）
    reg [15:0] ps = 16'd0, pd = 16'd0, u78 = 16'd0;
    always @(posedge clk) begin
        if (lclk_ce && !PSCN) ps <= abus;
        if (lclk_ce && !PDCN) pd <= abus;
        if (lclk_ce && !HRCN) u78 <= abus;
    end
    assign pa = op_w ? pd : ps;

    // ------------------------------------------------------------------ 読出しの経路（RD は反転のバスで、引上げ）
    wire [5:0] status0n = {WAITN0, MISSN0, ERRN0, STALN0, DONEN0, busyn0};
    wire [5:0] status1n = {WAITN1, MISSN1, ERRN1, STALN1, DONEN1, busyn1};
    reg [15:0] rd;
    always @* begin
        rd = 16'hFFFF;
        if (!RAFN) rd = ~u78;                                  // U7–U8
        if (!RDST0N) rd[7:0] = {2'b11, status0n};              // U9
        if (!RDST1N) rd[7:0] = {2'b11, status1n};              // U10
        if (!RMODN) begin                                      // U11
            rd[15:10] = presn[15:10];
            rd[8] = presn[8];
            rd[2] = DOCN;
        end
    end
    assign cpu_q = ~rd;                                        // U3–U4
    assign cpu_rden = ~RDENN;

    // ------------------------------------------------------------------ 変換部（fabric.md §04）と STB
    wire RQ0N, RQ9N, ABHN, ABLN, ABSN, T67N, XSN, WEN;
    assign fd = WEN ? fd_out : fd_in;
    reg [15:0] il = 16'd0;
    always @(posedge clk) if (sclk_ce && !DNRQN) il <= fd;
    wire T3 = k_shift[3] ^ f4;                                 // U44
    wire [3:0] t = {T3, k_shift[2:0]};
    wire [15:0] fr, rr, msk;
    pal_rot0 u_rot0 (.D0(il[0]), .D1(il[1]), .D2(il[2]), .D3(il[3]), .D4(il[4]), .D5(il[5]), .D6(il[6]),
                     .D7(il[7]), .D13(il[13]), .D14(il[14]), .D15(il[15]), .T0(t[0]), .T1(t[1]), .F0(fr[0]),
                     .F1(fr[1]), .F2(fr[2]), .F3(fr[3]), .F4(fr[4]), .F5(fr[5]), .F6(fr[6]), .F7(fr[7]));
    pal_rot1 u_rot1 (.D5(il[5]), .D6(il[6]), .D7(il[7]), .D8(il[8]), .D9(il[9]), .D10(il[10]), .D11(il[11]),
                     .D12(il[12]), .D13(il[13]), .D14(il[14]), .D15(il[15]), .T0(t[0]), .T1(t[1]), .F8(fr[8]),
                     .F9(fr[9]), .F10(fr[10]), .F11(fr[11]), .F12(fr[12]), .F13(fr[13]), .F14(fr[14]), .F15(fr[15]));
    pal_rot2 u_rot2 (.F0(fr[0]), .F1(fr[1]), .F4(fr[4]), .F5(fr[5]), .F8(fr[8]), .F9(fr[9]), .F12(fr[12]),
                     .F13(fr[13]), .T2(t[2]), .T3(t[3]), .R0(rr[0]), .R1(rr[1]), .R4(rr[4]), .R5(rr[5]), .R8(rr[8]),
                     .R9(rr[9]), .R12(rr[12]), .R13(rr[13]));
    pal_rot3 u_rot3 (.F2(fr[2]), .F3(fr[3]), .F6(fr[6]), .F7(fr[7]), .F10(fr[10]), .F11(fr[11]), .F14(fr[14]),
                     .F15(fr[15]), .T2(t[2]), .T3(t[3]), .R2(rr[2]), .R3(rr[3]), .R6(rr[6]), .R7(rr[7]),
                     .R10(rr[10]), .R11(rr[11]), .R14(rr[14]), .R15(rr[15]));
    prom_msk0 u_msk0 (.A({op_fmt, k_shift}), .E1N(1'b0), .E2N(1'b0), .Q(msk[7:0]));
    prom_msk1 u_msk1 (.A({op_fmt, k_shift}), .E1N(1'b0), .E2N(1'b0), .Q(msk[15:8]));

    pal_stb0 u_stb0 (.OPV(op_v), .OPW(op_w), .OPP0(op_port[0]), .OPP1(op_port[1]), .OPP2(op_port[2]),
                     .OPP3(op_port[3]), .OPWORD(op_w16), .PA0(pa[0]), .RQ0N(RQ0N), .RQ9N(RQ9N), .ABHN(ABHN),
                     .ABLN(ABLN), .ABSN(ABSN), .T67N(T67N), .XSN(XSN), .WEN(WEN));
    wire SID, SI3, SI5, SO4, OE4N, T6WN, T7RN, OE2N;
    pal_stb1 u_stb1 (.OPV(op_v), .OPP0(op_port[0]), .OPP1(op_port[1]), .OPP2(op_port[2]), .OPP3(op_port[3]),
                     .DOC(doc), .PH1(PH1), .WPHN(WPHN), .OPW(op_w), .SID(SID), .SI3(SI3), .SI5(SI5), .SO4(SO4),
                     .OE4N(OE4N), .T6WN(T6WN), .T7RN(T7RN), .OE2N(OE2N));
    assign {rq0n, rq9n, abhn, abln, absn, t67n, xsn} = {RQ0N, RQ9N, ABHN, ABLN, ABSN, T67N, XSN};
    assign {sid, si3, si5, so4, oe4n, t6wn, t7rn, oe2n} = {SID, SI3, SI5, SO4, OE4N, T6WN, T7RN, OE2N};

    // ANX（出力の許可は外で選ぶので、PAL の WEN は 1 にして値だけを取る）
    pal_anx0 u_anx0 (.R0(rr[0]), .R1(rr[1]), .R2(rr[2]), .R3(rr[3]), .M0(msk[0]), .M1(msk[1]), .M2(msk[2]),
                     .M3(msk[3]), .K0(k_mask[0]), .K1(k_mask[1]), .K2(k_mask[2]), .K3(k_mask[3]), .X0(k_xor[0]),
                     .X1(k_xor[1]), .X2(k_xor[2]), .X3(k_xor[3]), .WEN(1'b1), .Q0(fd_out[0]), .Q1(fd_out[1]),
                     .Q2(fd_out[2]), .Q3(fd_out[3]));
    pal_anx1 u_anx1 (.R4(rr[4]), .R5(rr[5]), .R6(rr[6]), .R7(rr[7]), .M4(msk[4]), .M5(msk[5]), .M6(msk[6]),
                     .M7(msk[7]), .K4(k_mask[4]), .K5(k_mask[5]), .K6(k_mask[6]), .K7(k_mask[7]), .X4(k_xor[4]),
                     .X5(k_xor[5]), .X6(k_xor[6]), .X7(k_xor[7]), .WEN(1'b1), .Q4(fd_out[4]), .Q5(fd_out[5]),
                     .Q6(fd_out[6]), .Q7(fd_out[7]));
    pal_anx2 u_anx2 (.R8(rr[8]), .R9(rr[9]), .R10(rr[10]), .R11(rr[11]), .M8(msk[8]), .M9(msk[9]), .M10(msk[10]),
                     .M11(msk[11]), .K8(k_mask[8]), .K9(k_mask[9]), .K10(k_mask[10]), .K11(k_mask[11]),
                     .X8(k_xor[8]), .X9(k_xor[9]), .X10(k_xor[10]), .X11(k_xor[11]), .WEN(1'b1), .Q8(fd_out[8]),
                     .Q9(fd_out[9]), .Q10(fd_out[10]), .Q11(fd_out[11]));
    pal_anx3 u_anx3 (.R12(rr[12]), .R13(rr[13]), .R14(rr[14]), .R15(rr[15]), .M12(msk[12]), .M13(msk[13]),
                     .M14(msk[14]), .M15(msk[15]), .K12(k_mask[12]), .K13(k_mask[13]), .K14(k_mask[14]),
                     .K15(k_mask[15]), .X12(k_xor[12]), .X13(k_xor[13]), .X14(k_xor[14]), .X15(k_xor[15]),
                     .WEN(1'b1), .Q12(fd_out[12]), .Q13(fd_out[13]), .Q14(fd_out[14]), .Q15(fd_out[15]));
    assign fd_wen = WEN;
endmodule

`default_nettype wire
