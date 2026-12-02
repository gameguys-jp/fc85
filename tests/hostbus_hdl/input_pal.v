// A 基板の入出力の部の PAL の式（生成したファイル。手で直さない）。
//
// 元は tools/input/pal/input.pal（PALASM の式。docs/spec/input.md）。作り直すには、リポジトリの根で
// `py tools/input/input_logic.py --verilog` を実行する。今の式と同じかは `py -m unittest discover -s tools/input` で確かめる。
//
// 1 つの PAL を 1 つの module にし、口はピン（名前は式のまま、ピンの値）。出力は反転する（`/X := 積和` のピン X
// は積和の否定）。ピン 1 のクロック（CLK8）は、16 MHz の縁（clk）と、その縁で CLK8 が立ち上がる許可（ce）に
// 直した。登録出力の電源投入時の値は INIT_<名前>（既定 1）。つなぎ方は tests/hostbus_hdl/input.v。

`timescale 1ns / 1ps
`default_nettype none

// DEC（PAL20L8A）  入力の窓（74LS138 の出力 6。hostbus.md §04）の解読と答え。組合せ。Z2 は ACRTC の窓の 74S260 の NOR（A11–A7。VDC と共用）で、窓の中は A6・A5＝0 の 32 byte。IODTKN は語の読出しの DTACK（0x00–0x12、0x18、0x1A。3 ステートで、窓の読出しの間だけ出す）、IOVPAN は ACIA（0x14、0x16）の VPA（読出しは UDS のときだけ、書込みは幅によらない）。ZRN は上位 8 bit の 0 の 74LS244 と IRD の許可、PRDN は PORT の 74S258×2、AX0N・AX1N は AXIS の 74LS670 の組 0・1 の /GR。WSN は語の書込み（入力の窓の 0x00–0x12・0x18・0x1A と、映像の窓の 0x20–0x26。映像の窓は 74LS138 の出力 7 の VWINN）で、IRQ が CPU の立上りで取り、1 ウェイトの DTACK にする。ACS は ACIA の CS0（番地だけ。CS2 は VMA）（docs/spec/input.md §04）
module inp_dec (
    input  wire INPN,    // ピン 1、入力
    input  wire VWINN,   // ピン 2、入力
    input  wire Z2,      // ピン 3、入力
    input  wire A6,      // ピン 4、入力
    input  wire A5,      // ピン 5、入力
    input  wire A4,      // ピン 6、入力
    input  wire A3,      // ピン 7、入力
    input  wire A2,      // ピン 8、入力
    input  wire A1,      // ピン 9、入力
    input  wire ASN,     // ピン 10、入力
    input  wire RW,      // ピン 11、入力
    input  wire UDSN,    // ピン 13、入力
    input  wire LDSN,    // ピン 14、入力
    output wire ZRN,     // ピン 15、組合せの出力
    output wire IODTKN,  // ピン 16、組合せの出力
    output wire IOVPAN,  // ピン 17、組合せの出力
    output wire WSN,     // ピン 18、組合せの出力
    output wire PRDN,    // ピン 19、組合せの出力
    output wire AX0N,    // ピン 20、組合せの出力
    output wire AX1N,    // ピン 21、組合せの出力
    output wire ACS      // ピン 22、組合せの出力
);
    assign ZRN = ~(1'b0
        | (~INPN & Z2 & ~A6 & ~A5 & ~ASN & RW & ~A4)
        | (~INPN & Z2 & ~A6 & ~A5 & ~ASN & RW & ~A2)
    );
    wire IODTKN_v = ~(1'b0
        | (~A4)
        | (~A2)
    );
    assign IODTKN = (~INPN & Z2 & ~A6 & ~A5 & ~ASN & RW & ~UDSN & ~LDSN) ? IODTKN_v : 1'bz;
    wire IOVPAN_v = ~(1'b0
        | (RW & ~UDSN)
        | (~RW)
    );
    assign IOVPAN = (~INPN & Z2 & ~A6 & ~A5 & ~ASN & A4 & ~A3 & A2) ? IOVPAN_v : 1'bz;
    assign WSN = ~(1'b0
        | (~INPN & Z2 & ~A6 & ~A5 & ~ASN & ~RW & ~UDSN & ~LDSN & ~A4)
        | (~INPN & Z2 & ~A6 & ~A5 & ~ASN & ~RW & ~UDSN & ~LDSN & ~A2)
        | (~VWINN & Z2 & ~A6 & A5 & ~A4 & ~A3 & ~ASN & ~RW & ~UDSN & ~LDSN)
    );
    assign PRDN = ~(1'b0
        | (~INPN & Z2 & ~A6 & ~A5 & ~ASN & RW & ~A4 & ~A3 & ~A2)
    );
    assign AX0N = ~(1'b0
        | (~INPN & Z2 & ~A6 & ~A5 & ~ASN & RW & ~A4 & ~A3 & A2)
        | (~INPN & Z2 & ~A6 & ~A5 & ~ASN & RW & A4 & ~A3 & ~A2)
    );
    assign AX1N = ~(1'b0
        | (~INPN & Z2 & ~A6 & ~A5 & ~ASN & RW & ~A4 & A3)
    );
    assign ACS = ~(1'b0
        | (INPN)
        | (~Z2)
        | (A6)
        | (A5)
        | (~A4)
        | (A3)
        | (~A2)
    );
endmodule

// IRQ（PAL20R8A）  INPUT_IRQ_STATUS と INPUT_IRQ_ENABLE。CPU の立上り（CLK8）ごと。WQ は WSN を 1 縁遅らせたもの（書込みの DTACK。74S03 で AS と合わせて IODTKN に出す）。W（WSN が L で WQ がまだ L の縁 ＝ 書込みの最初の縁）だけで書く。A4・A3 が 1 なら 0x18（A1＝0、STATUS。D0・D1・D3 が 1 のビットを消す）か 0x1A（A1＝1、ENABLE。D0・D1・D3 を取る）。保留の FA・FB は 74LS688 の EQAN・EQBN（2 段目の 74LS377 と 1 段目が違う）で、FE は EXTRIG の立上り（74LS74 の X1 が 1、X2 が 0）で立て、同じ縁の消去より立てるほうが勝つ。RSTN（RESET。74LS14）で全部を 0 にする。IRQ は 3 つの組の OR を 1 縁遅らせたもの（74S03 でレベル 1 の開放コレクタの線に出す）（docs/spec/input.md §05）
module inp_irq #(
    parameter INIT_FA = 1'b1,
    parameter INIT_FB = 1'b1,
    parameter INIT_FE = 1'b1,
    parameter INIT_EA = 1'b1,
    parameter INIT_EB = 1'b1,
    parameter INIT_EE = 1'b1,
    parameter INIT_WQ = 1'b1,
    parameter INIT_IRQ = 1'b1
) (
    input  wire clk,   // 16 MHz（ピン 1 の CLK8 はこの縁と ce に直した）
    input  wire ce,    // この縁で CLK8 が立ち上がる
    input  wire WSN,   // ピン 2、入力
    input  wire A4,    // ピン 3、入力
    input  wire A3,    // ピン 4、入力
    input  wire A1,    // ピン 5、入力
    input  wire D0,    // ピン 6、入力
    input  wire D1,    // ピン 7、入力
    input  wire D3,    // ピン 8、入力
    input  wire EQAN,  // ピン 9、入力
    input  wire EQBN,  // ピン 10、入力
    input  wire X1,    // ピン 11、入力
    input  wire X2,    // ピン 14、入力
    output wire IRQ,   // ピン 15、登録出力
    output wire WQ,    // ピン 16、登録出力
    output wire EE,    // ピン 17、登録出力
    output wire EB,    // ピン 18、登録出力
    output wire EA,    // ピン 19、登録出力
    output wire FE,    // ピン 20、登録出力
    output wire FB,    // ピン 21、登録出力
    output wire FA,    // ピン 22、登録出力
    input  wire RSTN   // ピン 23、入力
);
    reg FA_q = INIT_FA;
    reg FB_q = INIT_FB;
    reg FE_q = INIT_FE;
    reg EA_q = INIT_EA;
    reg EB_q = INIT_EB;
    reg EE_q = INIT_EE;
    reg WQ_q = INIT_WQ;
    reg IRQ_q = INIT_IRQ;
    always @(posedge clk)
        if (ce) begin
            FA_q <= ~(1'b0
                | (~RSTN)
                | (~EQAN & ~FA)
                | (~EQAN & ~WSN & A4 & A3 & ~WQ & ~A1 & D0)
            );
            FB_q <= ~(1'b0
                | (~RSTN)
                | (~EQBN & ~FB)
                | (~EQBN & ~WSN & A4 & A3 & ~WQ & ~A1 & D1)
            );
            FE_q <= ~(1'b0
                | (~RSTN)
                | (~X1 & ~FE)
                | (X2 & ~FE)
                | (~X1 & ~WSN & A4 & A3 & ~WQ & ~A1 & D3)
                | (X2 & ~WSN & A4 & A3 & ~WQ & ~A1 & D3)
            );
            EA_q <= ~(1'b0
                | (~RSTN)
                | (~WSN & A4 & A3 & ~WQ & A1 & ~D0)
                | (WSN & ~EA)
                | (~A4 & ~EA)
                | (~A3 & ~EA)
                | (WQ & ~EA)
                | (~A1 & ~EA)
            );
            EB_q <= ~(1'b0
                | (~RSTN)
                | (~WSN & A4 & A3 & ~WQ & A1 & ~D1)
                | (WSN & ~EB)
                | (~A4 & ~EB)
                | (~A3 & ~EB)
                | (WQ & ~EB)
                | (~A1 & ~EB)
            );
            EE_q <= ~(1'b0
                | (~RSTN)
                | (~WSN & A4 & A3 & ~WQ & A1 & ~D3)
                | (WSN & ~EE)
                | (~A4 & ~EE)
                | (~A3 & ~EE)
                | (WQ & ~EE)
                | (~A1 & ~EE)
            );
            WQ_q <= ~(1'b0
                | (WSN)
            );
            IRQ_q <= ~(1'b0
                | (~FA & ~FB & ~FE)
                | (~FA & ~FB & ~EE)
                | (~FA & ~EB & ~FE)
                | (~FA & ~EB & ~EE)
                | (~EA & ~FB & ~FE)
                | (~EA & ~FB & ~EE)
                | (~EA & ~EB & ~FE)
                | (~EA & ~EB & ~EE)
            );
        end
    assign FA = FA_q;
    assign FB = FB_q;
    assign FE = FE_q;
    assign EA = EA_q;
    assign EB = EB_q;
    assign EE = EE_q;
    assign WQ = WQ_q;
    assign IRQ = IRQ_q;
endmodule

// IRD（PAL20L8A）  INPUT_IRQ_STATUS（A1＝0）と INPUT_IRQ_ENABLE（A1＝1）の読出しの下位 8 bit。組合せ。ZRN の間で A4・A3 が 1（0x18・0x1A）のときだけ D7–D0 に出す。STATUS は D0 FA、D1 FB、D2 MIDI（ACIA の IRQ̄ のレベル 5 の線 IRQ5N が L）、D3 FE、D4 カートリッジ（CARTPN が L）、ENABLE は D0 EA、D1 EB、D3 EE。ほかは 0（A4 は出す間いつも 1）（docs/spec/input.md §05）
module inp_ird (
    input  wire ZRN,     // ピン 1、入力
    input  wire A4,      // ピン 2、入力
    input  wire A3,      // ピン 3、入力
    input  wire A1,      // ピン 4、入力
    input  wire FA,      // ピン 5、入力
    input  wire FB,      // ピン 6、入力
    input  wire FE,      // ピン 7、入力
    input  wire EA,      // ピン 8、入力
    input  wire EB,      // ピン 9、入力
    input  wire EE,      // ピン 10、入力
    input  wire IRQ5N,   // ピン 11、入力
    input  wire CARTPN,  // ピン 13、入力
    output wire D7,      // ピン 15、組合せの出力
    output wire D6,      // ピン 16、組合せの出力
    output wire D5,      // ピン 17、組合せの出力
    output wire D4,      // ピン 18、組合せの出力
    output wire D3,      // ピン 19、組合せの出力
    output wire D2,      // ピン 20、組合せの出力
    output wire D1,      // ピン 21、組合せの出力
    output wire D0       // ピン 22、組合せの出力
);
    wire D0_v = ~(1'b0
        | (~A1 & ~FA)
        | (A1 & ~EA)
    );
    assign D0 = (~ZRN & A4 & A3) ? D0_v : 1'bz;
    wire D1_v = ~(1'b0
        | (~A1 & ~FB)
        | (A1 & ~EB)
    );
    assign D1 = (~ZRN & A4 & A3) ? D1_v : 1'bz;
    wire D2_v = ~(1'b0
        | (~A1 & IRQ5N)
        | (A1)
    );
    assign D2 = (~ZRN & A4 & A3) ? D2_v : 1'bz;
    wire D3_v = ~(1'b0
        | (~A1 & ~FE)
        | (A1 & ~EE)
    );
    assign D3 = (~ZRN & A4 & A3) ? D3_v : 1'bz;
    wire D4_v = ~(1'b0
        | (~A1 & CARTPN)
        | (A1)
    );
    assign D4 = (~ZRN & A4 & A3) ? D4_v : 1'bz;
    wire D5_v = ~(1'b0
        | (A4)
    );
    assign D5 = (~ZRN & A4 & A3) ? D5_v : 1'bz;
    wire D6_v = ~(1'b0
        | (A4)
    );
    assign D6 = (~ZRN & A4 & A3) ? D6_v : 1'bz;
    wire D7_v = ~(1'b0
        | (A4)
    );
    assign D7 = (~ZRN & A4 & A3) ? D7_v : 1'bz;
endmodule

// SEQ（PAL16R8A）  AXIS の掃引。CPU の立上り（CLK8）ごと。ADC0809 の変換を 1 チャネルずつ回し、結果を 74LS670 に書く。段（S2–S0、グレイ符号）は SET2（000）→ ST1（001）→ ST2（011）→ WLO（010。EOC の L を待つ）→ WHI（110。EOC の H と、AS の H を待つ）→ WEL（111。74LS670 の /GW を L）→ INCH（101。INC を H）→ SET1（100。INC の立下りで 74LS393 の後半がチャネル Q2–Q0 を進める）→ SET2。STRT は ST1・ST2 と WLO の最初の 3 周期（375 ns。引上げの立上りを引いても tWS・tWALE の 200 ns を超える）で ADC の START と ALE。ES は EOC の同期化。/GW は Q2 で組 0（WE0N）か組 1（WE1N）。RSTN で SET2 に戻す（docs/spec/input.md §06）
module inp_seq #(
    parameter INIT_S2 = 1'b1,
    parameter INIT_S1 = 1'b1,
    parameter INIT_S0 = 1'b1,
    parameter INIT_ES = 1'b1,
    parameter INIT_STRT = 1'b1,
    parameter INIT_WE0N = 1'b1,
    parameter INIT_WE1N = 1'b1,
    parameter INIT_INC = 1'b1
) (
    input  wire clk,   // 16 MHz（ピン 1 の CLK8 はこの縁と ce に直した）
    input  wire ce,    // この縁で CLK8 が立ち上がる
    input  wire EOC,   // ピン 2、入力
    input  wire ASN,   // ピン 3、入力
    input  wire Q2,    // ピン 4、入力
    input  wire RSTN,  // ピン 5、入力
    output wire INC,   // ピン 12、登録出力
    output wire WE1N,  // ピン 13、登録出力
    output wire WE0N,  // ピン 14、登録出力
    output wire STRT,  // ピン 15、登録出力
    output wire ES,    // ピン 16、登録出力
    output wire S0,    // ピン 17、登録出力
    output wire S1,    // ピン 18、登録出力
    output wire S2     // ピン 19、登録出力
);
    reg S2_q = INIT_S2;
    reg S1_q = INIT_S1;
    reg S0_q = INIT_S0;
    reg ES_q = INIT_ES;
    reg STRT_q = INIT_STRT;
    reg WE0N_q = INIT_WE0N;
    reg WE1N_q = INIT_WE1N;
    reg INC_q = INIT_INC;
    always @(posedge clk)
        if (ce) begin
            S2_q <= ~(1'b0
                | (~RSTN)
                | (~S2 & ~S1)
                | (~S1 & ~S0)
                | (~S2 & S0)
                | (~S2 & ES)
            );
            S1_q <= ~(1'b0
                | (~RSTN)
                | (S2 & ~S1)
                | (S2 & S0)
                | (~S1 & ~S0)
            );
            S0_q <= ~(1'b0
                | (~RSTN)
                | (S2 & ~S1)
                | (~S2 & S1)
                | (S2 & ~S0 & ~ES)
                | (S1 & ~S0 & ~ES)
                | (S2 & ~S0 & ~ASN)
                | (S1 & ~S0 & ~ASN)
            );
            ES_q <= ~(1'b0
                | (~EOC)
            );
            STRT_q <= ~(1'b0
                | (~RSTN)
                | (S2)
                | (S1 & ~S0)
            );
            WE0N_q <= ~(1'b0
                | (RSTN & S2 & S1 & ~S0 & ES & ASN & ~Q2)
            );
            WE1N_q <= ~(1'b0
                | (RSTN & S2 & S1 & ~S0 & ES & ASN & Q2)
            );
            INC_q <= ~(1'b0
                | (~RSTN)
                | (~S2)
                | (~S1)
                | (~S0)
            );
        end
    assign S2 = S2_q;
    assign S1 = S1_q;
    assign S0 = S0_q;
    assign ES = ES_q;
    assign STRT = STRT_q;
    assign WE0N = WE0N_q;
    assign WE1N = WE1N_q;
    assign INC = INC_q;
endmodule

// BUF（PAL16L8A）  B 基板へのホストバスの緩衝器と拡張の窓。組合せ。BDEN は 74LS245×2 の /G（B の窓：74LS138 の出力 1〜5 ＝ DOC、DSP bridge、ADPCM bridge、Temporal、Data Fabric と、DSP のプログラムの窓 PRGSN、拡張の窓）、BDIR は向き（H でホストから B へ。書込み）、EXPN は拡張の窓（0x300000–0x3FFFFF）の選択（docs/spec/input.md §08）
module inp_buf (
    input  wire IOAN,   // ピン 1、入力
    input  wire A18,    // ピン 2、入力
    input  wire A17,    // ピン 3、入力
    input  wire A16,    // ピン 4、入力
    input  wire A12,    // ピン 5、入力
    input  wire PRGSN,  // ピン 6、入力
    input  wire A23,    // ピン 7、入力
    input  wire A22,    // ピン 8、入力
    input  wire A21,    // ピン 9、入力
    input  wire A20,    // ピン 11、入力
    output wire BDEN,   // ピン 12、組合せの出力
    output wire EXPN,   // ピン 13、組合せの出力
    input  wire ASN,    // ピン 14、入力
    input  wire RW,     // ピン 15、入力
    output wire BDIR    // ピン 19、組合せの出力
);
    assign BDEN = ~(1'b0
        | (~IOAN & ~A12 & ~A18 & A17)
        | (~IOAN & ~A12 & ~A18 & A16)
        | (~IOAN & ~A12 & A18 & ~A17)
        | (~PRGSN)
        | (~ASN & ~A23 & ~A22 & A21 & A20)
    );
    assign EXPN = ~(1'b0
        | (~ASN & ~A23 & ~A22 & A21 & A20)
    );
    assign BDIR = ~(1'b0
        | (RW)
    );
endmodule

`default_nettype wire
