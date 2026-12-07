// DSP 子基板のつなぎの PAL の式（生成したファイル。手で直さない）。
//
// 元は tools/dspboard/pal/dspboard.pal（PALASM の式。docs/spec/dspboard.md）。作り直すには、リポジトリの根で
// `py tools/dspboard/dspboard_logic.py --verilog` を実行する。今の式と同じかは `py -m unittest discover -s tools/dspboard` で確かめる。
//
// 1 つの PAL を 1 つの module にし、口はピン（名前は式のまま、ピンの値）。出力は反転する（`/X := 積和` のピン X
// は積和の否定）。ピン 1 のクロックは、その縁（clk）と許可（ce）に直した（DBQ は 16 MHz、DSY は CLKOUT、DRS は
// CLKOUTN。ce は 1）。登録出力の電源投入時の値は INIT_<名前>（既定 1）。つなぎ方は tests/dspboard_hdl/dspboard.v。

`timescale 1ns / 1ps
`default_nettype none

// DBC（PAL16L8A）  DSP 子基板の 68000 の窓の解読。組合せ。Y2N は A 基板の 74LS138 の出力 2（DSP bridge 0x220000）、PRGSN は A 基板の DSP のプログラムの窓（0x280000〜0x281FFF）、Z1・Z2 は B 基板の 74S260（A11–A7 が 0、A6・A5・A3 が 0）。PG は DBQ が 16 MHz で同期化した PRGBUS。正しい番地（VSELN が L）は、bridge の 0x00 CTRL、0x02 STATUS、0x04 MAILBOX、0x06 RESPONSE と、PG が 1 のときのプログラムの窓（語かは DBQ が UDS・LDS で見る）。RLN は 0x00〜0x04 の読出し（DRD と上位 8 bit の 0 の 74LS244）、RRN は 0x06 の読出し（応答の 74LS374×2 の /OE）、PSEN はプログラムの窓（74LS245×2 の /G、プログラム RAM の /CS、DBQ のストローブの符号）。どの出力も B 基板の AS（ASN）で切る（docs/spec/dspboard.md §03）
module dsp_dbc (
    input  wire Y2N,    // ピン 1、入力
    input  wire PRGSN,  // ピン 2、入力
    input  wire Z1,     // ピン 3、入力
    input  wire Z2,     // ピン 4、入力
    input  wire A4,     // ピン 5、入力
    input  wire A2,     // ピン 6、入力
    input  wire A1,     // ピン 7、入力
    input  wire RW,     // ピン 8、入力
    input  wire PG,     // ピン 9、入力
    input  wire ASN,    // ピン 11、入力
    output wire VSELN,  // ピン 12、組合せの出力
    output wire RLN,    // ピン 13、組合せの出力
    output wire RRN,    // ピン 14、組合せの出力
    output wire PSEN    // ピン 15、組合せの出力
);
    assign VSELN = ~(1'b0
        | (~ASN & ~Y2N & Z1 & Z2 & ~A4)
        | (~ASN & ~PRGSN & PG)
    );
    assign RLN = ~(1'b0
        | (~ASN & ~Y2N & Z1 & Z2 & ~A4 & RW & ~A2)
        | (~ASN & ~Y2N & Z1 & Z2 & ~A4 & RW & ~A1)
    );
    assign RRN = ~(1'b0
        | (~ASN & ~Y2N & Z1 & Z2 & ~A4 & RW & A2 & A1)
    );
    assign PSEN = ~(1'b0
        | (~ASN & ~PRGSN & PG)
    );
endmodule

// DBQ（PAL20R8A）  DSP 子基板の DTACK と書込みのストローブ、PRGBUS の同期化。16 MHz の縁（C16）ごと。PH1・PH0 は TIM の位相（縁で見る値は q0 の縁で 3、q2 の縁で 1）。ASQ・WQ は B 基板の BWQ と同じ式：ASQ は AS を q2 の縁でだけ取り直したもの、WQ は正しい語のアクセスを q0 の縁で認めたもので、次の q0 の縁で落とす。74S03 で AS と NAND して IODTKN（開放コレクタ）に出す（待ちは S0 が q2 なら 1、q0 なら 2）。SPN は認めた q0 の縁から 1 周期 L で 74S138 の /G2A：bridge の 0x00・0x02・0x04 の書込み、0x06 の読出し（RESPONSE を下げる）、プログラムの窓の書込み。0x06 の書込みとほかの読出しは DTACK だけ。SC2–SC0 は 74S138 の C・B・A（0 CTRL、1 STATUS、2 MAILBOX、3 RESPONSE の読出し、4 プログラム RAM の /WE）で、毎縁 PSEN・A2・A1 から取り直す。PG1・PG は DSP の側の PRG（DRS の PRGN の反転）を 2 段で同期化したもの（docs/spec/dspboard.md §03）
module dsp_dbq #(
    parameter INIT_ASQ = 1'b1,
    parameter INIT_WQ = 1'b1,
    parameter INIT_SPN = 1'b1,
    parameter INIT_SC2 = 1'b1,
    parameter INIT_SC1 = 1'b1,
    parameter INIT_SC0 = 1'b1,
    parameter INIT_PG1 = 1'b1,
    parameter INIT_PG = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の C16 はこの縁と ce に直した）
    input  wire ce,     // この縁で C16 が立ち上がる
    input  wire PH1,    // ピン 2、入力
    input  wire PH0,    // ピン 3、入力
    input  wire ASN,    // ピン 4、入力
    input  wire VSELN,  // ピン 5、入力
    input  wire UDSN,   // ピン 6、入力
    input  wire LDSN,   // ピン 7、入力
    input  wire RW,     // ピン 8、入力
    input  wire A2,     // ピン 9、入力
    input  wire A1,     // ピン 10、入力
    input  wire PSEN,   // ピン 11、入力
    input  wire PRGN,   // ピン 14、入力
    output wire SC0,    // ピン 15、登録出力
    output wire SC1,    // ピン 16、登録出力
    output wire SC2,    // ピン 17、登録出力
    output wire SPN,    // ピン 18、登録出力
    output wire WQ,     // ピン 19、登録出力
    output wire ASQ,    // ピン 20、登録出力
    output wire PG1,    // ピン 21、登録出力
    output wire PG      // ピン 22、登録出力
);
    reg ASQ_q = INIT_ASQ;
    reg WQ_q = INIT_WQ;
    reg SPN_q = INIT_SPN;
    reg SC2_q = INIT_SC2;
    reg SC1_q = INIT_SC1;
    reg SC0_q = INIT_SC0;
    reg PG1_q = INIT_PG1;
    reg PG_q = INIT_PG;
    always @(posedge clk)
        if (ce) begin
            ASQ_q <= ~(1'b0
                | (~PH1 & PH0 & ASN)
                | (PH1 & ~ASQ)
                | (~PH0 & ~ASQ)
            );
            WQ_q <= ~(1'b0
                | (WQ & PH1 & PH0)
                | (~WQ & ~PH1)
                | (~WQ & ~PH0)
                | (~WQ & ~ASQ)
                | (~WQ & VSELN)
                | (~WQ & UDSN)
                | (~WQ & LDSN)
            );
            SPN_q <= ~(1'b0
                | (PH1 & PH0 & ASQ & ~VSELN & ~UDSN & ~LDSN & ~WQ & ~RW & ~A2)
                | (PH1 & PH0 & ASQ & ~VSELN & ~UDSN & ~LDSN & ~WQ & ~RW & ~A1)
                | (PH1 & PH0 & ASQ & ~VSELN & ~UDSN & ~LDSN & ~WQ & ~RW & ~PSEN)
                | (PH1 & PH0 & ASQ & ~VSELN & ~UDSN & ~LDSN & ~WQ & RW & PSEN & A2 & A1)
            );
            SC2_q <= ~(1'b0
                | (PSEN)
            );
            SC1_q <= ~(1'b0
                | (~PSEN)
                | (~A2)
            );
            SC0_q <= ~(1'b0
                | (~PSEN)
                | (~A1)
            );
            PG1_q <= ~(1'b0
                | (PRGN)
            );
            PG_q <= ~(1'b0
                | (~PG1)
            );
        end
    assign ASQ = ASQ_q;
    assign WQ = WQ_q;
    assign SPN = SPN_q;
    assign SC2 = SC2_q;
    assign SC1 = SC1_q;
    assign SC0 = SC0_q;
    assign PG1 = PG1_q;
    assign PG = PG_q;
endmodule

// DRD（PAL20L8A）  68000 が読む bridge の下位 8 bit（0x00 CTRL、0x02 STATUS、0x04 は 0）。組合せ。RLN（DBC）の間だけ BD7–BD0 に出す。CTRL は 74LS175 の RESET（Q̄0）、BIOSEL（BS1・BS0）、IRQ_EN（IE）。STATUS は bit 0 PG（同期化した PRGBUS）、1 OR3（入力の語あり。Fabric の port 3 の U53）、2 IR4（出力に空き。port 4 の U54）、3 CMD（COMMAND）、4 RSP（RESPONSE）、5 UND（UNDERRUN）、6 OVR（OVERRUN）。DSP の時計の印は 68000 から見て非同期で、読む時点の値。上位 8 bit は 74LS244 が 0 を出す（docs/spec/dspboard.md §03）
module dsp_drd (
    input  wire RLN,    // ピン 1、入力
    input  wire A2,     // ピン 2、入力
    input  wire A1,     // ピン 3、入力
    input  wire RESET,  // ピン 4、入力
    input  wire BS0,    // ピン 5、入力
    input  wire BS1,    // ピン 6、入力
    input  wire IE,     // ピン 7、入力
    input  wire PG,     // ピン 8、入力
    input  wire OR3,    // ピン 9、入力
    input  wire IR4,    // ピン 10、入力
    input  wire CMD,    // ピン 11、入力
    input  wire RSP,    // ピン 13、入力
    input  wire UND,    // ピン 14、入力
    output wire BD0,    // ピン 15、組合せの出力
    output wire BD1,    // ピン 16、組合せの出力
    output wire BD2,    // ピン 17、組合せの出力
    output wire BD3,    // ピン 18、組合せの出力
    output wire BD4,    // ピン 19、組合せの出力
    output wire BD5,    // ピン 20、組合せの出力
    output wire BD6,    // ピン 21、組合せの出力
    output wire BD7,    // ピン 22、組合せの出力
    input  wire OVR     // ピン 23、入力
);
    wire BD0_v = ~(1'b0
        | (A2)
        | (~A1 & ~RESET)
        | (A1 & ~PG)
    );
    assign BD0 = (~RLN) ? BD0_v : 1'bz;
    wire BD1_v = ~(1'b0
        | (A2)
        | (~A1 & ~BS0)
        | (A1 & ~OR3)
    );
    assign BD1 = (~RLN) ? BD1_v : 1'bz;
    wire BD2_v = ~(1'b0
        | (A2)
        | (~A1 & ~BS1)
        | (A1 & ~IR4)
    );
    assign BD2 = (~RLN) ? BD2_v : 1'bz;
    wire BD3_v = ~(1'b0
        | (A2)
        | (~A1 & ~IE)
        | (A1 & ~CMD)
    );
    assign BD3 = (~RLN) ? BD3_v : 1'bz;
    wire BD4_v = ~(1'b0
        | (A2)
        | (~A1)
        | (~RSP)
    );
    assign BD4 = (~RLN) ? BD4_v : 1'bz;
    wire BD5_v = ~(1'b0
        | (A2)
        | (~A1)
        | (~UND)
    );
    assign BD5 = (~RLN) ? BD5_v : 1'bz;
    wire BD6_v = ~(1'b0
        | (A2)
        | (~A1)
        | (~OVR)
    );
    assign BD6 = (~RLN) ? BD6_v : 1'bz;
    wire BD7_v = ~(1'b0
        | (A2)
        | (~A2)
    );
    assign BD7 = (~RLN) ? BD7_v : 1'bz;
endmodule

// DIA（TIBPAL16L8-15C）  プログラム RAM の /CS の残りと、印の消去（DR-205 で PAL16L8A から速い品に）。組合せ。RCS2N は 74S08 で MEN と AND して HM6168H×4 の /CS にする（MEN の L はフェッチ）。HM6168H には /OE がなく、/CS が L で /WE が H なら出力するので、書くときは /CS を /WE と同じときにだけ下げる：DSP の側（PRGN が H）では、TBLW の WE が L の間の、A11–A3 が 0 でない番地（74S260 の ZA・ZB。DSP は WE↓ より前の tc/4 からデータバスを出すので、番地だけで選ぶとそのときに RAM とぶつかる。RS の間は WE が H）。68000 の側（PRGN が L）では、プログラムの窓の読出し（PSEN と R/W）と、書込みのストローブ WPRN の間。BGN は 68000 とプログラム RAM の間の 74LS245×2 の /G、XWN は WPRN を RAM の /WE に通すもので、どちらも PRGBUS の間（PRGN が L）だけ通す（68000 が PG を見ずに触れても、DSP の動く間の RAM とデータバスを乱さない）。RAM の /WE は 74S08 で DSP の WE と XWN の AND。入力の WE はその 74S08 の出力（RAMWEN。DR-205。XWN が L なのは PRGN が L の間だけなので、WE の項には DSP の WE と同じ）。UCLN・OCLN は UNDERRUN・OVERRUN の /CLR（STATUS の書込みのストローブ WSN の BD5・BD6 か電源投入）。RESPONSE の /CLR は 74S08 で RRCN と RESN の AND（docs/spec/dspboard.md §04）
module dsp_dia (
    input  wire ZA,     // ピン 1、入力
    input  wire ZB,     // ピン 2、入力
    input  wire PRGN,   // ピン 3、入力
    input  wire WE,     // ピン 4、入力
    input  wire PSEN,   // ピン 5、入力
    input  wire RESN,   // ピン 6、入力
    input  wire RW,     // ピン 7、入力
    input  wire WSN,    // ピン 8、入力
    input  wire BD5,    // ピン 9、入力
    input  wire BD6,    // ピン 11、入力
    output wire RCS2N,  // ピン 12、組合せの出力
    input  wire WPRN,   // ピン 13、入力
    output wire UCLN,   // ピン 15、組合せの出力
    output wire OCLN,   // ピン 16、組合せの出力
    output wire BGN,    // ピン 17、組合せの出力
    output wire XWN     // ピン 18、組合せの出力
);
    assign RCS2N = ~(1'b0
        | (PRGN & ~ZA & ~WE)
        | (PRGN & ~ZB & ~WE)
        | (~PRGN & ~PSEN & RW)
        | (~PRGN & ~WPRN)
    );
    assign UCLN = ~(1'b0
        | (~WSN & BD5)
        | (~RESN)
    );
    assign OCLN = ~(1'b0
        | (~WSN & BD6)
        | (~RESN)
    );
    assign BGN = ~(1'b0
        | (~PSEN & ~PRGN)
    );
    assign XWN = ~(1'b0
        | (~WPRN & ~PRGN)
    );
endmodule

// DIB（PAL16L8A）  DSP のポートの信号。組合せ。IN の間（DEN が L）は A11–A3 がいつも 0 なので PA だけで選ぶ。RS の間（RSN が L）はどれも出さない。R0N は IN 0 の 74LS244×2 の /G、SO3 は Fabric の port 3 の 67401×4 の SO（正のパルス。立上りで UNDERRUN の FF も取る）、R2N は状態の 74LS244×2 の /G、R3N はメールボックスの 74LS374×2 の /OE、CMCN は COMMAND の /CLR（IN 3 か電源投入）。OUT と TBLW は WE で区別できないので、A11–A3 が 0（74S260 の ZA・ZB）の番地をポートとする。WSELN はその許可で、OUT の 74S138 の /G2B（/G2A は WE そのもの。Y1 の W1N が OUT 1 のデータの 74LS374×2 と SI の保留の 74LS74（PS1）のクロック、Y2 の W2N が応答の 74LS374×2 と RESPONSE の FF のクロック。WE↑ から PAL を通さずに戻るので、OUT のデータの保持に間に合う）（docs/spec/dspboard.md §04）
module dsp_dib (
    input  wire DEN,    // ピン 1、入力
    input  wire ZA,     // ピン 2、入力
    input  wire ZB,     // ピン 3、入力
    input  wire A2,     // ピン 4、入力
    input  wire A1,     // ピン 5、入力
    input  wire A0,     // ピン 6、入力
    input  wire RSN,    // ピン 7、入力
    input  wire RESN,   // ピン 8、入力
    output wire R0N,    // ピン 12、組合せの出力
    output wire SO3,    // ピン 13、組合せの出力
    output wire R2N,    // ピン 14、組合せの出力
    output wire R3N,    // ピン 15、組合せの出力
    output wire WSELN,  // ピン 16、組合せの出力
    output wire CMCN    // ピン 17、組合せの出力
);
    assign R0N = ~(1'b0
        | (~DEN & ~A2 & ~A1 & ~A0 & RSN)
    );
    assign SO3 = ~(1'b0
        | (DEN)
        | (A2)
        | (A1)
        | (A0)
        | (~RSN)
    );
    assign R2N = ~(1'b0
        | (~DEN & ~A2 & A1 & ~A0 & RSN)
    );
    assign R3N = ~(1'b0
        | (~DEN & ~A2 & A1 & A0 & RSN)
    );
    assign WSELN = ~(1'b0
        | (ZA & ZB & RSN)
    );
    assign CMCN = ~(1'b0
        | (~DEN & ~A2 & A1 & A0 & RSN)
        | (~RESN)
    );
endmodule

// DSY（PAL20R8A）  DSP の側の同期化。CLKOUT の立上り（命令サイクルの中ほど）ごと。SI4 は Fabric の port 4 の 67401×4 の SI：OUT 1 の WE↑ で 74LS374×2 にデータを取り、74LS74 の PS1 を立てておき、次の CLKOUT の立上りから 1 周期出す（DSP のデータは WE↓ より後に決まるので、67401 がどちらの縁で取っても前後に余裕を持たせる）。PS1 は SI4 の反転と RESN の AND（74S08）で消す。INTN は COMMAND（L で TMS32010 の INT。IN 3 を読んでいるサイクルでは出さない：74LS74 の /CLR からの戻りを待たずに INT を上げる）、TKS・TKP は TRIGGER 3（音声クロックの拍。B 基板の ACK の TRG3）の 2 段。TICK は拍のラッチ（DR-049）：TKS が立った次の縁で 1、IN 2 を読んだ次の縁で 0（R2D が IN 2 を覚える。読んだ値には消す前の値が出る）、RS の間は 0。BIO（L で TMS32010 の BIO）は CTRL の BIOSEL（BS1・BS0）で選んだ条件を 1 段で取ったもの：Fabric の port 3 の OR（U53）はそのまま（もう 1 段通すと、IN 0 の直後の古い「語あり」が残る）、port 4 の IR（U54）は SI の保留がない間だけ、COMMAND は INTN、拍は TICK の次の値（IN 2 の直後に古い拍が残らない）。出力はいつも出す（/OE は GND）。状態の読出し（IN 2）は 74LS244 を通す（docs/spec/dspboard.md §04）
module dsp_dsy #(
    parameter INIT_SI4 = 1'b1,
    parameter INIT_INTN = 1'b1,
    parameter INIT_TKS = 1'b1,
    parameter INIT_TKP = 1'b1,
    parameter INIT_TICK = 1'b1,
    parameter INIT_R2D = 1'b1,
    parameter INIT_BIO = 1'b1
) (
    input  wire clk,   // 16 MHz（ピン 1 の CLKOUT はこの縁と ce に直した）
    input  wire ce,    // この縁で CLKOUT が立ち上がる
    input  wire OR3,   // ピン 2、入力
    input  wire IR4,   // ピン 3、入力
    input  wire CMD,   // ピン 4、入力
    input  wire TRG3,  // ピン 5、入力
    input  wire RSN,   // ピン 6、入力
    input  wire BS1,   // ピン 7、入力
    input  wire BS0,   // ピン 8、入力
    input  wire DEN,   // ピン 9、入力
    input  wire A2,    // ピン 10、入力
    input  wire A1,    // ピン 11、入力
    input  wire A0,    // ピン 14、入力
    output wire BIO,   // ピン 15、登録出力
    output wire R2D,   // ピン 16、登録出力
    output wire TICK,  // ピン 17、登録出力
    output wire TKP,   // ピン 18、登録出力
    output wire TKS,   // ピン 19、登録出力
    output wire INTN,  // ピン 20、登録出力
    output wire SI4,   // ピン 21、登録出力
    input  wire PS1    // ピン 23、入力
);
    reg SI4_q = INIT_SI4;
    reg INTN_q = INIT_INTN;
    reg TKS_q = INIT_TKS;
    reg TKP_q = INIT_TKP;
    reg TICK_q = INIT_TICK;
    reg R2D_q = INIT_R2D;
    reg BIO_q = INIT_BIO;
    always @(posedge clk)
        if (ce) begin
            SI4_q <= ~(1'b0
                | (~PS1)
            );
            INTN_q <= ~(1'b0
                | (CMD & DEN)
                | (CMD & A2)
                | (CMD & ~A1)
                | (CMD & ~A0)
                | (CMD & ~RSN)
            );
            TKS_q <= ~(1'b0
                | (~TRG3)
            );
            TKP_q <= ~(1'b0
                | (~TKS)
            );
            TICK_q <= ~(1'b0
                | (~RSN)
                | (~TICK & ~TKS)
                | (~TICK & TKP)
                | (R2D & ~TKS)
                | (R2D & TKP)
            );
            R2D_q <= ~(1'b0
                | (DEN)
                | (A2)
                | (~A1)
                | (A0)
                | (~RSN)
            );
            BIO_q <= ~(1'b0
                | (~BS1 & ~BS0 & OR3)
                | (~BS1 & BS0 & IR4 & ~PS1)
                | (BS1 & ~BS0 & ~INTN)
                | (BS1 & BS0 & RSN & TKS & ~TKP)
                | (BS1 & BS0 & RSN & TICK & ~R2D)
            );
        end
    assign SI4 = SI4_q;
    assign INTN = INTN_q;
    assign TKS = TKS_q;
    assign TKP = TKP_q;
    assign TICK = TICK_q;
    assign R2D = R2D_q;
    assign BIO = BIO_q;
endmodule

// DRS（PAL16R6A）  DSP の RS と PRGBUS。CLKOUT の立下り（74LS04 で反転した CLKOUTN の立上り、命令サイクルの境）ごと。RS1 は CTRL の RESET（74LS175 の Q̄0）を取る同期化の 1 段目。RSN（L で TMS32010 の RS）・PRGN（L で PRGBUS）・C2–C0 はエミュレータの DspPort の pins と同じ規則：RS1 が 1 で RS が H なら RS を L にして数を 0 から始める。RS が L の間は数を 7 まで上げ、RS1 が 1 なら 6 から上げる縁で PRGBUS を出す（RS を L にした縁から 8 つ目）。RS1 が 0 なら、PRGBUS を出していれば下げ、数が 4 以上で PRGBUS がなければ RS を戻す（RS の Low は 5 サイクル以上。tw(R)）（docs/spec/dspboard.md §04）
module dsp_drs #(
    parameter INIT_RS1 = 1'b1,
    parameter INIT_RSN = 1'b1,
    parameter INIT_PRGN = 1'b1,
    parameter INIT_C2 = 1'b1,
    parameter INIT_C1 = 1'b1,
    parameter INIT_C0 = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の CLKOUTN はこの縁と ce に直した）
    input  wire ce,     // この縁で CLKOUTN が立ち上がる
    input  wire RESET,  // ピン 2、入力
    output wire RS1,    // ピン 13、登録出力
    output wire RSN,    // ピン 14、登録出力
    output wire PRGN,   // ピン 15、登録出力
    output wire C2,     // ピン 16、登録出力
    output wire C1,     // ピン 17、登録出力
    output wire C0      // ピン 18、登録出力
);
    reg RS1_q = INIT_RS1;
    reg RSN_q = INIT_RSN;
    reg PRGN_q = INIT_PRGN;
    reg C2_q = INIT_C2;
    reg C1_q = INIT_C1;
    reg C0_q = INIT_C0;
    always @(posedge clk)
        if (ce) begin
            RS1_q <= ~(1'b0
                | (~RESET)
            );
            RSN_q <= ~(1'b0
                | (RS1)
                | (~RSN & ~PRGN)
                | (~RSN & ~C2)
            );
            PRGN_q <= ~(1'b0
                | (RS1 & ~RSN & C2 & C1)
            );
            C2_q <= ~(1'b0
                | (RS1 & RSN)
                | (~RSN & ~C2 & ~C1)
                | (~RSN & ~C2 & ~C0)
                | (~RS1 & RSN & ~C2)
            );
            C1_q <= ~(1'b0
                | (RS1 & RSN)
                | (~RSN & ~C2 & C1 & C0)
                | (~RSN & ~C1 & ~C0)
                | (~RS1 & RSN & ~C1)
            );
            C0_q <= ~(1'b0
                | (RS1 & RSN)
                | (~RSN & C0 & ~C2)
                | (~RSN & C0 & ~C1)
                | (~RS1 & RSN & ~C0)
            );
        end
    assign RS1 = RS1_q;
    assign RSN = RSN_q;
    assign PRGN = PRGN_q;
    assign C2 = C2_q;
    assign C1 = C1_q;
    assign C0 = C0_q;
endmodule

`default_nettype wire
