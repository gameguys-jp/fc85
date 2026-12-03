// B 基板のポートのつなぎの PAL の式（生成したファイル。手で直さない）。
//
// 元は tools/bports/pal/bports.pal（PALASM の式。docs/spec/bports.md）。作り直すには、リポジトリの根で
// `py tools/bports/bports_logic.py --verilog` を実行する。今の式と同じかは `py -m unittest discover -s tools/bports` で確かめる。
//
// 1 つの PAL を 1 つの module にし、口はピン（名前は式のまま、ピンの値）。出力は反転する（`/X := 積和` のピン X
// は積和の否定）。ピン 1 のクロックは、その縁（clk）と許可（ce）に直した（ACK は ACLK、ほかは 16 MHz。ce は 1）。
// 登録出力の電源投入時の値は INIT_<名前>（既定 1）。つなぎ方は tests/bports_hdl/temporal.v。

`timescale 1ns / 1ps
`default_nettype none

// BDC（PAL16L8A）  B 基板の ADPCM の窓（0x230000。A 基板の 74LS138 の出力 3 の Y3N）と Temporal の窓（0x240000。出力 4 の Y4N）の解読。組合せ。Z1 は 74S260 の NOR（A11–A7）、Z2 は同じ 74S260 のもう片方の NOR（A6・A5・A3）。ADPCM は 0x00 CTRL、0x02 STATUS、DOC 子基板がなければ 0x10 DAC_CTRL、0x12 DAC_STATUS、0x14 DAC_DATA、Temporal は 0x00 W、0x02 R、0x04 CTRL、0x06 DIST。VSELN は窓の中の正しい番地（語かは BWQ が UDS・LDS で見る）。読出しの許可は RTWN・RTRN・RTDN（74LS374×2 ずつ）、RTCN（CTRL の下位の 74LS244）、RAN（ADPCM の 0x00・0x02・0x10・0x12 の下位の 74LS253×4）、RDDN（DAC_DATA の 74LS244×2）、RHN（上位 8 bit を RMX が出す読出し）。どの出力も B 基板の AS（ASN）で切る：Y3N・Y4N は AS が戻ってから 63 ns ほど遅れて戻るので、その間に次のサイクルの番地に変わると解読がひげを出し、外れた番地のバスエラーの終わりで BWQ がストローブを出しうる。AS で切れば、AS が戻った後の番地の変化は出力に出ない（docs/spec/bports.md §03）
module bp_bdc (
    input  wire Y3N,    // ピン 1、入力
    input  wire Y4N,    // ピン 2、入力
    input  wire Z1,     // ピン 3、入力
    input  wire Z2,     // ピン 4、入力
    input  wire A4,     // ピン 5、入力
    input  wire A2,     // ピン 6、入力
    input  wire A1,     // ピン 7、入力
    input  wire RW,     // ピン 8、入力
    input  wire DOC,    // ピン 9、入力
    input  wire ASN,    // ピン 11、入力
    output wire VSELN,  // ピン 12、組合せの出力
    output wire RTWN,   // ピン 13、組合せの出力
    output wire RTRN,   // ピン 14、組合せの出力
    output wire RTCN,   // ピン 15、組合せの出力
    output wire RTDN,   // ピン 16、組合せの出力
    output wire RAN,    // ピン 17、組合せの出力
    output wire RDDN,   // ピン 18、組合せの出力
    output wire RHN     // ピン 19、組合せの出力
);
    assign VSELN = ~(1'b0
        | (~ASN & ~Y3N & Z1 & Z2 & ~A4 & ~A2)
        | (~ASN & ~Y3N & Z1 & Z2 & A4 & ~A2 & ~DOC)
        | (~ASN & ~Y3N & Z1 & Z2 & A4 & ~A1 & ~DOC)
        | (~ASN & ~Y4N & Z1 & Z2 & ~A4)
    );
    assign RTWN = ~(1'b0
        | (~ASN & ~Y4N & Z1 & Z2 & ~A4 & RW & ~A2 & ~A1)
    );
    assign RTRN = ~(1'b0
        | (~ASN & ~Y4N & Z1 & Z2 & ~A4 & RW & ~A2 & A1)
    );
    assign RTCN = ~(1'b0
        | (~ASN & ~Y4N & Z1 & Z2 & ~A4 & RW & A2 & ~A1)
    );
    assign RTDN = ~(1'b0
        | (~ASN & ~Y4N & Z1 & Z2 & ~A4 & RW & A2 & A1)
    );
    assign RAN = ~(1'b0
        | (~ASN & ~Y3N & Z1 & Z2 & RW & ~A4 & ~A2)
        | (~ASN & ~Y3N & Z1 & Z2 & RW & A4 & ~A2 & ~DOC)
    );
    assign RDDN = ~(1'b0
        | (~ASN & ~Y3N & Z1 & Z2 & RW & A4 & A2 & ~A1 & ~DOC)
    );
    assign RHN = ~(1'b0
        | (~ASN & ~Y3N & Z1 & Z2 & RW & ~A4 & ~A2)
        | (~ASN & ~Y3N & Z1 & Z2 & RW & A4 & ~A2 & ~DOC)
        | (~ASN & ~Y4N & Z1 & Z2 & ~A4 & RW & A2 & ~A1)
    );
endmodule

// BWQ（PAL20R8A）  2 つの窓の DTACK と書込みのストローブ。16 MHz の縁（C16）ごと。PH1・PH0 は TIM の位相（縁で見る値は q0 の縁で 3、q2 の縁で 1）。ASQ は AS を q2 の縁でだけ取り直したもの（q0 の縁では前の q2 の縁の値）。WQ は窓の正しい語のアクセスを q0 の縁で認めたもの（ASQ と VSEL と UDS・LDS。S0 が q2 なら S0 から 6 つ目の縁、q0 なら 8 つ目の縁）で、次の q0 の縁で落とす。74S03 で AS と合わせて IODTKN（開放コレクタ）に出し、68000 は次の立下り（q1）で見る（待ちは 1 か 2。読出しはいつも q3 の立下りで取る）。WPN は語の書込みを認めた q0 の縁から 1 周期 L（Temporal の 0x06 は受けるだけで出さない）で、74S138 の /G2A。WC2–WC0 は 74S138 の C・B・A（0 ACTRL、1 ASTAT、2 TW、3 TR、4 DCTRL、5 DSTAT、6 DDATA、7 TCTRL）。ストローブは q0＋26 から q1＋26 まで出て、受ける側は q1 の縁で取る（docs/spec/bports.md §03）
module bp_bwq #(
    parameter INIT_ASQ = 1'b1,
    parameter INIT_WQ = 1'b1,
    parameter INIT_WPN = 1'b1,
    parameter INIT_WC2 = 1'b1,
    parameter INIT_WC1 = 1'b1,
    parameter INIT_WC0 = 1'b1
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
    input  wire A4,     // ピン 9、入力
    input  wire A2,     // ピン 10、入力
    input  wire A1,     // ピン 11、入力
    input  wire Y3N,    // ピン 14、入力
    output wire WC0,    // ピン 17、登録出力
    output wire WC1,    // ピン 18、登録出力
    output wire WC2,    // ピン 19、登録出力
    output wire WPN,    // ピン 20、登録出力
    output wire WQ,     // ピン 21、登録出力
    output wire ASQ     // ピン 22、登録出力
);
    reg ASQ_q = INIT_ASQ;
    reg WQ_q = INIT_WQ;
    reg WPN_q = INIT_WPN;
    reg WC2_q = INIT_WC2;
    reg WC1_q = INIT_WC1;
    reg WC0_q = INIT_WC0;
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
            WPN_q <= ~(1'b0
                | (PH1 & PH0 & ASQ & ~VSELN & ~UDSN & ~LDSN & ~RW & ~WQ & ~Y3N)
                | (PH1 & PH0 & ASQ & ~VSELN & ~UDSN & ~LDSN & ~RW & ~WQ & ~A2)
                | (PH1 & PH0 & ASQ & ~VSELN & ~UDSN & ~LDSN & ~RW & ~WQ & ~A1)
            );
            WC2_q <= ~(1'b0
                | (~Y3N & ~A4)
                | (Y3N & ~A2)
            );
            WC1_q <= ~(1'b0
                | (~Y3N & ~A2)
            );
            WC0_q <= ~(1'b0
                | (~A1 & ~Y3N)
                | (~A1 & ~A2)
            );
        end
    assign ASQ = ASQ_q;
    assign WQ = WQ_q;
    assign WPN = WPN_q;
    assign WC2 = WC2_q;
    assign WC1 = WC1_q;
    assign WC0 = WC0_q;
endmodule

// TA（PAL20R8A）  Temporal RAM のポインタの進めと一致の印。C16 の縁ごと。IW・IR は Fabric の port 6 の書込み（T6WN）と port 7 の読出し（T7RN）を q0 の縁（WPHN が L）で取ったもので、q1 の縁で 74LS163A×4 の ENP に効く。CW・CR（L で有効）は q1 の縁で IW・IR を受け、次の q0 の縁まで保つ。q1 の縁でポインタを消すとき（TB の CLRWN・CLRRN）と CPU の CLEAR（TCN と BD0）では受けない。OVR・UND（L で有効）は次の q0 の縁で CW・CR と 74LS688×2 の一致（EQN）から立て（68000 が CTRL を取る q3 の立下りから離すため）、CPU の CTRL の書込み（q1 の縁の TCN）の CLEAR（BD0）と W1C（BD8・BD9）で消す。電源投入（RESN）で消す。EQS（H で有効。CTRL の下位の 74LS244 は反転しないので。DR-173）は q0 の縁の一致（CTRL の bit 4 の読出し）。PCLR（L で有効）は CPU の CLEAR を次の q0 の縁まで保ち、TB がそこでポインタの消去を出す（docs/spec/bports.md §04）
module bp_ta #(
    parameter INIT_IW = 1'b1,
    parameter INIT_IR = 1'b1,
    parameter INIT_CWN = 1'b1,
    parameter INIT_CRN = 1'b1,
    parameter INIT_OVRN = 1'b1,
    parameter INIT_UNDN = 1'b1,
    parameter INIT_EQS = 1'b1,
    parameter INIT_PCLRN = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の C16 はこの縁と ce に直した）
    input  wire ce,     // この縁で C16 が立ち上がる
    input  wire WPHN,   // ピン 2、入力
    input  wire T6WN,   // ピン 4、入力
    input  wire T7RN,   // ピン 5、入力
    input  wire EQN,    // ピン 6、入力
    input  wire TCN,    // ピン 7、入力
    input  wire BD0,    // ピン 8、入力
    input  wire BD8,    // ピン 9、入力
    input  wire BD9,    // ピン 10、入力
    input  wire RESN,   // ピン 11、入力
    input  wire CLRWN,  // ピン 14、入力
    output wire PCLRN,  // ピン 15、登録出力
    output wire EQS,    // ピン 16、登録出力
    output wire UNDN,   // ピン 17、登録出力
    output wire OVRN,   // ピン 18、登録出力
    output wire CRN,    // ピン 19、登録出力
    output wire CWN,    // ピン 20、登録出力
    output wire IR,     // ピン 21、登録出力
    output wire IW,     // ピン 22、登録出力
    input  wire CLRRN   // ピン 23、入力
);
    reg IW_q = INIT_IW;
    reg IR_q = INIT_IR;
    reg CWN_q = INIT_CWN;
    reg CRN_q = INIT_CRN;
    reg OVRN_q = INIT_OVRN;
    reg UNDN_q = INIT_UNDN;
    reg EQS_q = INIT_EQS;
    reg PCLRN_q = INIT_PCLRN;
    always @(posedge clk)
        if (ce) begin
            IW_q <= ~(1'b0
                | (WPHN)
                | (T6WN)
            );
            IR_q <= ~(1'b0
                | (WPHN)
                | (T7RN)
            );
            CWN_q <= ~(1'b0
                | (IW & CLRWN & CLRRN & TCN)
                | (IW & CLRWN & CLRRN & ~BD0)
                | (~CWN & WPHN)
            );
            CRN_q <= ~(1'b0
                | (IR & CLRWN & CLRRN & TCN)
                | (IR & CLRWN & CLRRN & ~BD0)
                | (~CRN & WPHN)
            );
            OVRN_q <= ~(1'b0
                | (RESN & ~WPHN & ~CWN & ~EQN)
                | (RESN & ~OVRN & TCN)
                | (RESN & ~OVRN & ~BD0 & ~BD8)
            );
            UNDN_q <= ~(1'b0
                | (RESN & ~WPHN & ~CRN & ~EQN)
                | (RESN & ~UNDN & TCN)
                | (RESN & ~UNDN & ~BD0 & ~BD9)
            );
            EQS_q <= ~(1'b0
                | (~WPHN & EQN)
                | (WPHN & ~EQS)
            );
            PCLRN_q <= ~(1'b0
                | (~TCN & BD0)
                | (WPHN & ~PCLRN)
            );
        end
    assign IW = IW_q;
    assign IR = IR_q;
    assign CWN = CWN_q;
    assign CRN = CRN_q;
    assign OVRN = OVRN_q;
    assign UNDN = UNDN_q;
    assign EQS = EQS_q;
    assign PCLRN = PCLRN_q;
endmodule

// TB（PAL20R8A）  Temporal RAM の CTRL と、ポインタの消去。C16 の縁ごと。SYNC・RSYNC・HOLD は CPU の CTRL の書込み（q1 の縁の TCN）で BD1–BD3 を取り、68000 の RESET（RSTN）で消す。HOLD は 74S00 で SEL（書込みの側）と合わせて Temporal RAM の 74S138 の G1 を止める。CLRWN・CLRRN（L で有効）は q0 の縁で出して q1 の縁で 74LS163A の /CLR に効く：PORT_RESET（PRST の RST6N・RST7N。q0 の縁で L か、前の q1〜q3 の縁で L を CPW・CPR が覚えた）、CPU の CLEAR（TA の PCLRN）、VBlank の立上り（74S74 が SCLK で取った VB1 と、q0 の縁ごとの前の値 VB2。SYNC なら両方、RSYNC なら R だけ）。電源投入（RESN）の間は PRST が RST6N・RST7N を L にするので、カウンタの電源投入時の値も消える（68000 の RESET 命令では消さない）（docs/spec/bports.md §04）
module bp_tb #(
    parameter INIT_VB2N = 1'b1,
    parameter INIT_SYNC = 1'b1,
    parameter INIT_RSYNC = 1'b1,
    parameter INIT_HOLD = 1'b1,
    parameter INIT_CPWN = 1'b1,
    parameter INIT_CPRN = 1'b1,
    parameter INIT_CLRWN = 1'b1,
    parameter INIT_CLRRN = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の C16 はこの縁と ce に直した）
    input  wire ce,     // この縁で C16 が立ち上がる
    input  wire WPHN,   // ピン 2、入力
    input  wire TCN,    // ピン 3、入力
    input  wire BD1,    // ピン 4、入力
    input  wire BD2,    // ピン 5、入力
    input  wire BD3,    // ピン 6、入力
    input  wire RSTN,   // ピン 7、入力
    input  wire RST6N,  // ピン 8、入力
    input  wire RST7N,  // ピン 9、入力
    input  wire VB1,    // ピン 10、入力
    input  wire PCLRN,  // ピン 11、入力
    output wire CLRRN,  // ピン 15、登録出力
    output wire CLRWN,  // ピン 16、登録出力
    output wire CPRN,   // ピン 17、登録出力
    output wire CPWN,   // ピン 18、登録出力
    output wire HOLD,   // ピン 19、登録出力
    output wire RSYNC,  // ピン 20、登録出力
    output wire SYNC,   // ピン 21、登録出力
    output wire VB2N    // ピン 22、登録出力
);
    reg VB2N_q = INIT_VB2N;
    reg SYNC_q = INIT_SYNC;
    reg RSYNC_q = INIT_RSYNC;
    reg HOLD_q = INIT_HOLD;
    reg CPWN_q = INIT_CPWN;
    reg CPRN_q = INIT_CPRN;
    reg CLRWN_q = INIT_CLRWN;
    reg CLRRN_q = INIT_CLRRN;
    always @(posedge clk)
        if (ce) begin
            VB2N_q <= ~(1'b0
                | (~WPHN & VB1)
                | (WPHN & ~VB2N)
            );
            SYNC_q <= ~(1'b0
                | (~RSTN)
                | (~TCN & ~BD1)
                | (TCN & ~SYNC)
            );
            RSYNC_q <= ~(1'b0
                | (~RSTN)
                | (~TCN & ~BD2)
                | (TCN & ~RSYNC)
            );
            HOLD_q <= ~(1'b0
                | (~RSTN)
                | (~TCN & ~BD3)
                | (TCN & ~HOLD)
            );
            CPWN_q <= ~(1'b0
                | (WPHN & ~RST6N)
                | (WPHN & ~CPWN)
            );
            CPRN_q <= ~(1'b0
                | (WPHN & ~RST7N)
                | (WPHN & ~CPRN)
            );
            CLRWN_q <= ~(1'b0
                | (~WPHN & ~CPWN)
                | (~WPHN & ~RST6N)
                | (~WPHN & ~PCLRN)
                | (~WPHN & VB1 & VB2N & SYNC)
            );
            CLRRN_q <= ~(1'b0
                | (~WPHN & ~CPRN)
                | (~WPHN & ~RST7N)
                | (~WPHN & ~PCLRN)
                | (~WPHN & VB1 & VB2N & SYNC)
                | (~WPHN & VB1 & VB2N & RSYNC)
            );
        end
    assign VB2N = VB2N_q;
    assign SYNC = SYNC_q;
    assign RSYNC = RSYNC_q;
    assign HOLD = HOLD_q;
    assign CPWN = CPWN_q;
    assign CPRN = CPRN_q;
    assign CLRWN = CLRWN_q;
    assign CLRRN = CLRRN_q;
endmodule

// RMX（PAL16L8A）  読出しの上位 8 bit（BD15–BD8）。組合せ、3 ステート（BDC の RHN が L の間だけ出す）。Temporal の CTRL（RTCN が L）は BD8 OVERRUN、BD9 UNDERRUN。ADPCM の窓は A4・A1 で、0x02 STATUS は BD8 UNDERRUN（UNDA）、BD9 半分空き（HALF）、BD10 V̄C̄K̄ のレベル（VCKS。同期化したもの）、0x12 DAC_STATUS は BD8 UNDERRUN（UNDDN が L）、0x00・0x10 は 0。BD11–BD15 はいつも 0（docs/spec/bports.md §03）
module bp_rmx (
    input  wire RHN,    // ピン 1、入力
    input  wire RTCN,   // ピン 2、入力
    input  wire A4,     // ピン 3、入力
    input  wire A1,     // ピン 4、入力
    input  wire UNDA,   // ピン 5、入力
    input  wire HALF,   // ピン 6、入力
    input  wire VCKS,   // ピン 7、入力
    input  wire UNDDN,  // ピン 8、入力
    input  wire OVRN,   // ピン 9、入力
    input  wire UNDN,   // ピン 11、入力
    output wire BD8,    // ピン 12、組合せの出力
    output wire BD9,    // ピン 13、組合せの出力
    output wire BD10,   // ピン 14、組合せの出力
    output wire BD11,   // ピン 15、組合せの出力
    output wire BD12,   // ピン 16、組合せの出力
    output wire BD13,   // ピン 17、組合せの出力
    output wire BD14,   // ピン 18、組合せの出力
    output wire BD15    // ピン 19、組合せの出力
);
    wire BD8_v = ~(1'b0
        | (~RTCN & OVRN)
        | (RTCN & ~A1)
        | (RTCN & ~A4 & ~UNDA)
        | (RTCN & A4 & UNDDN)
    );
    assign BD8 = (~RHN) ? BD8_v : 1'bz;
    wire BD9_v = ~(1'b0
        | (~RTCN & UNDN)
        | (RTCN & A4)
        | (RTCN & ~A1)
        | (RTCN & ~HALF)
    );
    assign BD9 = (~RHN) ? BD9_v : 1'bz;
    wire BD10_v = ~(1'b0
        | (~RTCN)
        | (A4)
        | (~A1)
        | (~VCKS)
    );
    assign BD10 = (~RHN) ? BD10_v : 1'bz;
    wire BD11_v = ~(1'b0
        | (A4)
        | (~A4)
    );
    assign BD11 = (~RHN) ? BD11_v : 1'bz;
    wire BD12_v = ~(1'b0
        | (A4)
        | (~A4)
    );
    assign BD12 = (~RHN) ? BD12_v : 1'bz;
    wire BD13_v = ~(1'b0
        | (A4)
        | (~A4)
    );
    assign BD13 = (~RHN) ? BD13_v : 1'bz;
    wire BD14_v = ~(1'b0
        | (A4)
        | (~A4)
    );
    assign BD14 = (~RHN) ? BD14_v : 1'bz;
    wire BD15_v = ~(1'b0
        | (A4)
        | (~A4)
    );
    assign BD15 = (~RHN) ? BD15_v : 1'bz;
endmodule

// APS（PAL20R8A）  ADPCM の取込みの順序。C16 の縁ごと。PH1・PH0 は TIM の位相（縁で見る値は q0 の縁で 3、q1 で 0、q2 で 1、q3 で 2）。V̄C̄K̄ は HD14050B で緩衝し、74S175（PH0↑ ＝ q1・q3＋15 で取る）の 2 段で同期化した VS2 を、q3 の縁で VS3 に取り直す。FD（V̄C̄K̄ の立上り）は q3 の縁で VS2・/VS3 かつ RESET（ACT の ARES）でないときに立ち、次の q0 の縁で落ちる。q0 の縁（取込み）で SEC（byte の 2 つ目のニブル）を返し、1 つ目なら、ORQ（port 5 の FIFO の OR を q2 の縁で取ったもの。ORQ から ACT の REPL を通って ANB に着く道 65 ns を 2 周期に収めるため。FD は 2 スロットに 1 回までなので、SO の後の OR の戻りは次の取込みに間に合う）が 1 なら SO5（67401 の Shift Out。q0 から q1 まで H）を出し、0 なら UNDA（UNDERRUN）を立てる。UNDA は CPU の STATUS の書込み（ASTN：ストローブの符号 1。q1 の縁）の BD8 と電源投入（RESN）で消す。CEN5N・UD5 は FIFO の byte 数のカウンタ（74S169×2）の許可と向きで、q0 の縁で決めて q1 の縁で数える：上げは Fabric の Shift In（SI5 を q0 の縁で H と見る。SI5 は q3 の間 H。DR-175）、下げは SO5。両方なら数えない。SEC は PORT_RESET の bit 5（RST5N）と RESET で 0（docs/spec/bports.md §05）
module bp_aps #(
    parameter INIT_VS3 = 1'b1,
    parameter INIT_FD = 1'b1,
    parameter INIT_SEC = 1'b1,
    parameter INIT_SO5 = 1'b1,
    parameter INIT_UNDA = 1'b1,
    parameter INIT_CEN5N = 1'b1,
    parameter INIT_UD5 = 1'b1,
    parameter INIT_ORQ = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の C16 はこの縁と ce に直した）
    input  wire ce,     // この縁で C16 が立ち上がる
    input  wire PH1,    // ピン 2、入力
    input  wire PH0,    // ピン 3、入力
    input  wire VS2,    // ピン 4、入力
    input  wire ARES,   // ピン 5、入力
    input  wire RST5N,  // ピン 6、入力
    input  wire OR5,    // ピン 7、入力
    input  wire SI5,    // ピン 8、入力
    input  wire ASTN,   // ピン 9、入力
    input  wire BD8,    // ピン 10、入力
    input  wire RESN,   // ピン 11、入力
    output wire VS3,    // ピン 15、登録出力
    output wire FD,     // ピン 16、登録出力
    output wire SEC,    // ピン 17、登録出力
    output wire SO5,    // ピン 18、登録出力
    output wire UNDA,   // ピン 19、登録出力
    output wire CEN5N,  // ピン 20、登録出力
    output wire UD5,    // ピン 21、登録出力
    output wire ORQ     // ピン 22、登録出力
);
    reg VS3_q = INIT_VS3;
    reg FD_q = INIT_FD;
    reg SEC_q = INIT_SEC;
    reg SO5_q = INIT_SO5;
    reg UNDA_q = INIT_UNDA;
    reg CEN5N_q = INIT_CEN5N;
    reg UD5_q = INIT_UD5;
    reg ORQ_q = INIT_ORQ;
    always @(posedge clk)
        if (ce) begin
            VS3_q <= ~(1'b0
                | (PH1 & ~PH0 & ~VS2)
                | (~PH1 & ~VS3)
                | (PH0 & ~VS3)
            );
            FD_q <= ~(1'b0
                | (~PH1)
                | (PH0)
                | (~VS2)
                | (VS3)
                | (ARES)
            );
            SEC_q <= ~(1'b0
                | (~RST5N)
                | (ARES)
                | (FD & SEC)
                | (~FD & ~SEC)
            );
            SO5_q <= ~(1'b0
                | (~FD)
                | (SEC)
                | (~ORQ)
            );
            UNDA_q <= ~(1'b0
                | (~RESN)
                | (~UNDA & ~FD)
                | (~UNDA & SEC)
                | (~UNDA & ORQ)
                | (~ASTN & BD8)
            );
            CEN5N_q <= ~(1'b0
                | (PH1 & PH0 & SI5 & ~FD)
                | (PH1 & PH0 & SI5 & SEC)
                | (PH1 & PH0 & SI5 & ~ORQ)
                | (~SI5 & FD & ~SEC & ORQ)
            );
            UD5_q <= ~(1'b0
                | (~PH1)
                | (~PH0)
                | (~SI5)
            );
            ORQ_q <= ~(1'b0
                | (~PH1 & PH0 & ~OR5)
                | (PH1 & ~ORQ)
                | (~PH0 & ~ORQ)
            );
        end
    assign VS3 = VS3_q;
    assign FD = FD_q;
    assign SEC = SEC_q;
    assign SO5 = SO5_q;
    assign UNDA = UNDA_q;
    assign CEN5N = CEN5N_q;
    assign UD5 = UD5_q;
    assign ORQ = ORQ_q;
endmodule

// ANB（PAL20R8A）  MSM5205 の D3–D0（N3–N0。4.7 kΩ で引き上げる）と、byte のもう片方のニブル（O3–O0）。C16 の縁ごと。APS の FD の q0 の縁で、1 つ目のニブル（/SEC）なら、FIFO の出力 D7–D0（67401×2 の Q。SO の間は前の語を保つ）か置換の 0x08（REPL）を、LOWF（下位から）に従って N と O に分け、2 つ目（SEC）なら N に O を移す。ほかの縁では保つ（docs/spec/bports.md §05）
module bp_anb #(
    parameter INIT_N3 = 1'b1,
    parameter INIT_N2 = 1'b1,
    parameter INIT_N1 = 1'b1,
    parameter INIT_N0 = 1'b1,
    parameter INIT_O3 = 1'b1,
    parameter INIT_O2 = 1'b1,
    parameter INIT_O1 = 1'b1,
    parameter INIT_O0 = 1'b1
) (
    input  wire clk,   // 16 MHz（ピン 1 の C16 はこの縁と ce に直した）
    input  wire ce,    // この縁で C16 が立ち上がる
    input  wire D7,    // ピン 2、入力
    input  wire D6,    // ピン 3、入力
    input  wire D5,    // ピン 4、入力
    input  wire D4,    // ピン 5、入力
    input  wire D3,    // ピン 6、入力
    input  wire D2,    // ピン 7、入力
    input  wire D1,    // ピン 8、入力
    input  wire D0,    // ピン 9、入力
    input  wire FD,    // ピン 10、入力
    input  wire SEC,   // ピン 11、入力
    input  wire LOWF,  // ピン 14、入力
    output wire N3,    // ピン 15、登録出力
    output wire N2,    // ピン 16、登録出力
    output wire N1,    // ピン 17、登録出力
    output wire N0,    // ピン 18、登録出力
    output wire O3,    // ピン 19、登録出力
    output wire O2,    // ピン 20、登録出力
    output wire O1,    // ピン 21、登録出力
    output wire O0,    // ピン 22、登録出力
    input  wire REPL   // ピン 23、入力
);
    reg N3_q = INIT_N3;
    reg N2_q = INIT_N2;
    reg N1_q = INIT_N1;
    reg N0_q = INIT_N0;
    reg O3_q = INIT_O3;
    reg O2_q = INIT_O2;
    reg O1_q = INIT_O1;
    reg O0_q = INIT_O0;
    always @(posedge clk)
        if (ce) begin
            N3_q <= ~(1'b0
                | (FD & ~SEC & REPL & ~LOWF)
                | (FD & ~SEC & ~REPL & LOWF & ~D3)
                | (FD & ~SEC & ~REPL & ~LOWF & ~D7)
                | (FD & SEC & ~O3)
                | (~FD & ~N3)
            );
            N2_q <= ~(1'b0
                | (FD & ~SEC & REPL)
                | (FD & ~SEC & ~REPL & LOWF & ~D2)
                | (FD & ~SEC & ~REPL & ~LOWF & ~D6)
                | (FD & SEC & ~O2)
                | (~FD & ~N2)
            );
            N1_q <= ~(1'b0
                | (FD & ~SEC & REPL)
                | (FD & ~SEC & ~REPL & LOWF & ~D1)
                | (FD & ~SEC & ~REPL & ~LOWF & ~D5)
                | (FD & SEC & ~O1)
                | (~FD & ~N1)
            );
            N0_q <= ~(1'b0
                | (FD & ~SEC & REPL)
                | (FD & ~SEC & ~REPL & LOWF & ~D0)
                | (FD & ~SEC & ~REPL & ~LOWF & ~D4)
                | (FD & SEC & ~O0)
                | (~FD & ~N0)
            );
            O3_q <= ~(1'b0
                | (FD & ~SEC & REPL & LOWF)
                | (FD & ~SEC & ~REPL & LOWF & ~D7)
                | (FD & ~SEC & ~REPL & ~LOWF & ~D3)
                | (~FD & ~O3)
                | (SEC & ~O3)
            );
            O2_q <= ~(1'b0
                | (FD & ~SEC & REPL)
                | (FD & ~SEC & ~REPL & LOWF & ~D6)
                | (FD & ~SEC & ~REPL & ~LOWF & ~D2)
                | (~FD & ~O2)
                | (SEC & ~O2)
            );
            O1_q <= ~(1'b0
                | (FD & ~SEC & REPL)
                | (FD & ~SEC & ~REPL & LOWF & ~D5)
                | (FD & ~SEC & ~REPL & ~LOWF & ~D1)
                | (~FD & ~O1)
                | (SEC & ~O1)
            );
            O0_q <= ~(1'b0
                | (FD & ~SEC & REPL)
                | (FD & ~SEC & ~REPL & LOWF & ~D4)
                | (FD & ~SEC & ~REPL & ~LOWF & ~D0)
                | (~FD & ~O0)
                | (SEC & ~O0)
            );
        end
    assign N3 = N3_q;
    assign N2 = N2_q;
    assign N1 = N1_q;
    assign N0 = N0_q;
    assign O3 = O3_q;
    assign O2 = O2_q;
    assign O1 = O1_q;
    assign O0 = O0_q;
endmodule

// ACT（PAL16R6A）  ADPCM の CTRL。C16 の縁ごと。CPU の CTRL の書込み（ACTN：ストローブの符号 0。q1 の縁）で BD5–BD0 を取る：ARES（MSM5205 の RESET、bit 0）、AS1・AS2（S1・S2、bit 1・2）、LOWF（下位のニブルから、bit 3）、NOREP（置換しない、bit 4）、HIRQ（半分空きの割込み、bit 5）。68000 の RESET（RSTN。電源投入を含む）で既定（ARES＝1、AS1＝1、ほかは 0）に戻す。MSM5205 の RESET・S1・S2 は 4.7 kΩ で引き上げ、4B は H に固定する。読出しは 74LS253 の CTRL の入力。REPL（組合せ）は ORQ（APS）が 0 で NOREP が 0 のとき 1（置換する）（docs/spec/bports.md §05）
module bp_act #(
    parameter INIT_ARES = 1'b1,
    parameter INIT_AS1 = 1'b1,
    parameter INIT_AS2 = 1'b1,
    parameter INIT_LOWF = 1'b1,
    parameter INIT_NOREP = 1'b1,
    parameter INIT_HIRQ = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の C16 はこの縁と ce に直した）
    input  wire ce,     // この縁で C16 が立ち上がる
    input  wire ACTN,   // ピン 2、入力
    input  wire RSTN,   // ピン 3、入力
    input  wire BD0,    // ピン 4、入力
    input  wire BD1,    // ピン 5、入力
    input  wire BD2,    // ピン 6、入力
    input  wire BD3,    // ピン 7、入力
    input  wire BD4,    // ピン 8、入力
    input  wire BD5,    // ピン 9、入力
    input  wire ORQ,    // ピン 12、入力
    output wire ARES,   // ピン 13、登録出力
    output wire AS1,    // ピン 14、登録出力
    output wire AS2,    // ピン 15、登録出力
    output wire LOWF,   // ピン 16、登録出力
    output wire NOREP,  // ピン 17、登録出力
    output wire HIRQ,   // ピン 18、登録出力
    output wire REPL    // ピン 19、組合せの出力
);
    assign REPL = ~(1'b0
        | (ORQ)
        | (NOREP)
    );
    reg ARES_q = INIT_ARES;
    reg AS1_q = INIT_AS1;
    reg AS2_q = INIT_AS2;
    reg LOWF_q = INIT_LOWF;
    reg NOREP_q = INIT_NOREP;
    reg HIRQ_q = INIT_HIRQ;
    always @(posedge clk)
        if (ce) begin
            ARES_q <= ~(1'b0
                | (RSTN & ~ACTN & ~BD0)
                | (RSTN & ACTN & ~ARES)
            );
            AS1_q <= ~(1'b0
                | (RSTN & ~ACTN & ~BD1)
                | (RSTN & ACTN & ~AS1)
            );
            AS2_q <= ~(1'b0
                | (~RSTN)
                | (~ACTN & ~BD2)
                | (ACTN & ~AS2)
            );
            LOWF_q <= ~(1'b0
                | (~RSTN)
                | (~ACTN & ~BD3)
                | (ACTN & ~LOWF)
            );
            NOREP_q <= ~(1'b0
                | (~RSTN)
                | (~ACTN & ~BD4)
                | (ACTN & ~NOREP)
            );
            HIRQ_q <= ~(1'b0
                | (~RSTN)
                | (~ACTN & ~BD5)
                | (ACTN & ~HIRQ)
            );
        end
    assign ARES = ARES_q;
    assign AS1 = AS1_q;
    assign AS2 = AS2_q;
    assign LOWF = LOWF_q;
    assign NOREP = NOREP_q;
    assign HIRQ = HIRQ_q;
endmodule

// HLF（PAL16L8A）  組合せ。port 5 の FIFO（67401×2）の IR と OR の AND（IR5 は Fabric の RDY、OR5 は APS）、byte 数（74S169×2 の Q6–Q0）が 32 以下（HALF。RMX の BD9）、半分空きの割込み（IRQ3N：HIRQ と HALF のときだけ L を出し、ほかは出力を切る。開放コレクタの代わりで、A 基板のレベル 3 の線に Data Fabric の割込みと並べる。hostbus.md §05）（docs/spec/bports.md §05）
module bp_hlf (
    input  wire Q0,     // ピン 1、入力
    input  wire Q1,     // ピン 2、入力
    input  wire Q2,     // ピン 3、入力
    input  wire Q3,     // ピン 4、入力
    input  wire Q4,     // ピン 5、入力
    input  wire Q5,     // ピン 6、入力
    input  wire Q6,     // ピン 7、入力
    input  wire IR5A,   // ピン 8、入力
    input  wire IR5B,   // ピン 9、入力
    input  wire OR5A,   // ピン 11、入力
    output wire IRQ3N,  // ピン 12、組合せの出力
    input  wire OR5B,   // ピン 13、入力
    input  wire HIRQ,   // ピン 14、入力
    output wire HALF,   // ピン 15、組合せの出力
    output wire IR5,    // ピン 16、組合せの出力
    output wire OR5     // ピン 17、組合せの出力
);
    assign HALF = ~(1'b0
        | (Q6)
        | (Q5 & Q4)
        | (Q5 & Q3)
        | (Q5 & Q2)
        | (Q5 & Q1)
        | (Q5 & Q0)
    );
    assign IR5 = ~(1'b0
        | (~IR5A)
        | (~IR5B)
    );
    assign OR5 = ~(1'b0
        | (~OR5A)
        | (~OR5B)
    );
    wire IRQ3N_v = ~(1'b0
        | (HIRQ)
        | (~HIRQ)
    );
    assign IRQ3N = (HIRQ & HALF) ? IRQ3N_v : 1'bz;
endmodule

// DSQ（PAL20R8A）  本体 DAC の取込みの順序（DOC 子基板がないとき）。C16 の縁ごと。WPHN は q0 の縁で L。ACK の BTG（拍ごとに返る）を 74S175（PH0↑）の 2 段で同期化した BS2 を q0 の縁で BS3 に取り直し、BS2≠BS3 の q0 の縁を取込みにする。ORQD は port 2 の FIFO の OR（U55）を q0 のほかの縁で取ったもの（q0 の縁で使うのは q3 の縁の値）。取込みで DIRECT でなければ、ORQD が 1 なら LDDN（74LS298×4 の CLK。q0 から q1 まで L で、立下りで FIFO の出力を取る）と SO2（q0 から q1 まで H）を出し、0 なら UNDDN（L で UNDERRUN）を立てる。CPU の DAC_DATA の書込み（DDN：ストローブの符号 6。q1 の縁）は DIRECT のときだけ LDDN を q1 から q2 まで出す（74LS298 の WS は DIRECT で、CPU のデータ BD15–BD0 を選ぶ）。DIRECT は DAC_CTRL の書込み（DCN：符号 4）の BD0 で、68000 の RESET（RSTN）で 0。UNDDN は DAC_STATUS の書込み（DSN：符号 5）の BD8 と電源投入（RESN）で消す。CEN2N・UD2 は FIFO の語数のカウンタ（74S169×2）の許可と向き（q1 の縁で数える。上げは Fabric の Shift In（SID を q0 の縁で H と見る。SID は q3 の間 H。DR-175）、下げは SO2）（docs/spec/bports.md §05）
module bp_dsq #(
    parameter INIT_BS3 = 1'b1,
    parameter INIT_ORQD = 1'b1,
    parameter INIT_LDDN = 1'b1,
    parameter INIT_SO2 = 1'b1,
    parameter INIT_UNDDN = 1'b1,
    parameter INIT_DIRECT = 1'b1,
    parameter INIT_CEN2N = 1'b1,
    parameter INIT_UD2 = 1'b1
) (
    input  wire clk,     // 16 MHz（ピン 1 の C16 はこの縁と ce に直した）
    input  wire ce,      // この縁で C16 が立ち上がる
    input  wire WPHN,    // ピン 2、入力
    input  wire BS2,     // ピン 3、入力
    input  wire OR2,     // ピン 4、入力
    input  wire SID,     // ピン 5、入力
    input  wire DCN,     // ピン 6、入力
    input  wire DSN,     // ピン 7、入力
    input  wire DDN,     // ピン 8、入力
    input  wire BD0,     // ピン 9、入力
    input  wire BD8,     // ピン 10、入力
    input  wire RSTN,    // ピン 11、入力
    input  wire RESN,    // ピン 14、入力
    output wire BS3,     // ピン 15、登録出力
    output wire ORQD,    // ピン 16、登録出力
    output wire LDDN,    // ピン 17、登録出力
    output wire SO2,     // ピン 18、登録出力
    output wire UNDDN,   // ピン 19、登録出力
    output wire DIRECT,  // ピン 20、登録出力
    output wire CEN2N,   // ピン 21、登録出力
    output wire UD2      // ピン 22、登録出力
);
    reg BS3_q = INIT_BS3;
    reg ORQD_q = INIT_ORQD;
    reg LDDN_q = INIT_LDDN;
    reg SO2_q = INIT_SO2;
    reg UNDDN_q = INIT_UNDDN;
    reg DIRECT_q = INIT_DIRECT;
    reg CEN2N_q = INIT_CEN2N;
    reg UD2_q = INIT_UD2;
    always @(posedge clk)
        if (ce) begin
            BS3_q <= ~(1'b0
                | (~WPHN & ~BS2)
                | (WPHN & ~BS3)
            );
            ORQD_q <= ~(1'b0
                | (WPHN & ~OR2)
                | (~WPHN & ~ORQD)
            );
            LDDN_q <= ~(1'b0
                | (~WPHN & BS2 & ~BS3 & ~DIRECT & ORQD)
                | (~WPHN & ~BS2 & BS3 & ~DIRECT & ORQD)
                | (~DDN & DIRECT)
            );
            SO2_q <= ~(1'b0
                | (WPHN)
                | (BS2 & BS3)
                | (~BS2 & ~BS3)
                | (DIRECT)
                | (~ORQD)
            );
            UNDDN_q <= ~(1'b0
                | (RESN & ~UNDDN & DSN)
                | (RESN & ~UNDDN & ~BD8)
                | (RESN & ~WPHN & BS2 & ~BS3 & ~DIRECT & ~ORQD)
                | (RESN & ~WPHN & ~BS2 & BS3 & ~DIRECT & ~ORQD)
            );
            DIRECT_q <= ~(1'b0
                | (~RSTN)
                | (~DCN & ~BD0)
                | (DCN & ~DIRECT)
            );
            CEN2N_q <= ~(1'b0
                | (~WPHN & SID & BS2 & BS3)
                | (~WPHN & SID & ~BS2 & ~BS3)
                | (~WPHN & SID & DIRECT)
                | (~WPHN & SID & ~ORQD)
                | (~WPHN & ~SID & BS2 & ~BS3 & ~DIRECT & ORQD)
                | (~WPHN & ~SID & ~BS2 & BS3 & ~DIRECT & ORQD)
            );
            UD2_q <= ~(1'b0
                | (WPHN)
                | (~SID)
            );
        end
    assign BS3 = BS3_q;
    assign ORQD = ORQD_q;
    assign LDDN = LDDN_q;
    assign SO2 = SO2_q;
    assign UNDDN = UNDDN_q;
    assign DIRECT = DIRECT_q;
    assign CEN2N = CEN2N_q;
    assign UD2 = UD2_q;
endmodule

// ACK（PAL20R4A）  音声クロックの分周器。ACLK（8 MHz の CLK8 か、ジャンパで外部のクロック。DR-035）の縁ごと。74LS169×3（Q11–Q0）は N（AUDIO_N。74LS273＋74LS175 が WAUDN↑ で Fabric の ID11–ID0 を取り、RESN で 0）から下へ数え、数が 1（TERMN が L）の間に来る縁で N を読み込む（LOADN。RESN の間も読み込む）。周期は N クロック（N＝0 は 4096）。TRG3（TRIGGER 3。Fabric のトリガと DSP 子基板の拍）は読み込む縁から 2 クロック H（N≦2 では H のまま）。BTG は DOC 子基板がなければ読み込む縁ごとに返り、DSQ が取込みにする（docs/spec/bports.md §05）
module bp_ack #(
    parameter INIT_H1 = 1'b1,
    parameter INIT_TRG3 = 1'b1,
    parameter INIT_BTG = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の ACLK はこの縁と ce に直した）
    input  wire ce,     // この縁で ACLK が立ち上がる
    input  wire Q0,     // ピン 2、入力
    input  wire Q1,     // ピン 3、入力
    input  wire Q2,     // ピン 4、入力
    input  wire Q3,     // ピン 5、入力
    input  wire Q4,     // ピン 6、入力
    input  wire Q5,     // ピン 7、入力
    input  wire Q6,     // ピン 8、入力
    input  wire Q7,     // ピン 9、入力
    input  wire Q8,     // ピン 10、入力
    input  wire Q9,     // ピン 11、入力
    input  wire Q10,    // ピン 14、入力
    output wire TERMN,  // ピン 15、組合せの出力
    output wire LOADN,  // ピン 16、組合せの出力
    output wire H1,     // ピン 17、登録出力
    output wire TRG3,   // ピン 18、登録出力
    output wire BTG,    // ピン 19、登録出力
    input  wire RESN,   // ピン 21、入力
    input  wire DOC,    // ピン 22、入力
    input  wire Q11     // ピン 23、入力
);
    assign TERMN = ~(1'b0
        | (~Q11 & ~Q10 & ~Q9 & ~Q8 & ~Q7 & ~Q6 & ~Q5 & ~Q4 & ~Q3 & ~Q2 & ~Q1 & Q0)
    );
    assign LOADN = ~(1'b0
        | (~Q11 & ~Q10 & ~Q9 & ~Q8 & ~Q7 & ~Q6 & ~Q5 & ~Q4 & ~Q3 & ~Q2 & ~Q1 & Q0)
        | (~RESN)
    );
    reg H1_q = INIT_H1;
    reg TRG3_q = INIT_TRG3;
    reg BTG_q = INIT_BTG;
    always @(posedge clk)
        if (ce) begin
            H1_q <= ~(1'b0
                | (TERMN)
            );
            TRG3_q <= ~(1'b0
                | (TERMN & ~H1)
            );
            BTG_q <= ~(1'b0
                | (~RESN)
                | (~BTG & TERMN)
                | (~BTG & DOC)
                | (BTG & ~TERMN & ~DOC)
            );
        end
    assign H1 = H1_q;
    assign TRG3 = TRG3_q;
    assign BTG = BTG_q;
endmodule

`default_nettype wire
