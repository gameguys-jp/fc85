// A 基板の Staging RAM・文字 ROM の部の PAL の式（生成したファイル。手で直さない）。
//
// 元は tools/staging/pal/staging.pal（PALASM の式。docs/spec/staging.md）。作り直すには、リポジトリの根で
// `py tools/staging/staging_logic.py --verilog` を実行する。今の式と同じかは `py -m unittest discover -s tools/staging` で確かめる。
//
// 1 つの PAL を 1 つの module にし、口はピン（名前は式のまま、ピンの値）。出力は反転する（`/X := 積和` のピン X
// は積和の否定）。ピン 1 のクロック（C16）は、16 MHz の縁（clk）と許可（ce。どちらの PAL も 1）に直した。
// 登録出力の電源投入時の値は INIT_<名前>（既定 1）。つなぎ方は tests/hostbus_hdl/staging.v。

`timescale 1ns / 1ps
`default_nettype none

// STC（PAL16R8A）  Staging RAM の制御。16 MHz の縁（C16）ごと。位相は CLK8 と BCT の F1・F0 から読む（q0：/CLK8*F0、q1：CLK8*/F0、q2：/CLK8*/F0、q3：CLK8*F0。S は q1〜q3 で F1＝0、q0 で F1＝1）。番地の切替（SEL：High で CPU の番地。X の q0 で上げ、S の q0 で下げる。74S158 の選択）、ラッチの許可（LE2：q2 の間だけ High。CPU の読出しのラッチは直接、FD のラッチは 74S74 で半周期遅らせて使う）、RAM の /OE（ROEN：Fabric の読出しは S の q2 から X の q0 まで、CPU は X の q1 から次の S の q0 まで。CPU の書込みの X では出さない）、CPU の書込みの緩衝器（CWBN：X の q1 から次の q0 まで）と WE の窓（CWEN：X の q1 から q3 まで。74S32 で UDS・LDS と合わせる）、Fabric の書込みの緩衝器（FWBN：S の q2 から X の q0 まで）とバイトレーンごとの WE（FWUN・FWLN：S の q2 から q3 まで。74S74 で h3 まで延ばす）。RQ0N・OPW・OPWORD は B 基板の STB0 と OP、PA0 は PA の bit 0、XWN は BCT（docs/spec/staging.md §03）
module stg_stc #(
    parameter INIT_SEL = 1'b1,
    parameter INIT_LE2 = 1'b1,
    parameter INIT_ROEN = 1'b1,
    parameter INIT_CWBN = 1'b1,
    parameter INIT_CWEN = 1'b1,
    parameter INIT_FWBN = 1'b1,
    parameter INIT_FWUN = 1'b1,
    parameter INIT_FWLN = 1'b1
) (
    input  wire clk,     // 16 MHz（ピン 1 の C16 はこの縁と ce に直した）
    input  wire ce,      // この縁で C16 が立ち上がる
    input  wire CLK8,    // ピン 2、入力
    input  wire F0,      // ピン 3、入力
    input  wire F1,      // ピン 4、入力
    input  wire XWN,     // ピン 5、入力
    input  wire RQ0N,    // ピン 6、入力
    input  wire OPW,     // ピン 7、入力
    input  wire OPWORD,  // ピン 8、入力
    input  wire PA0,     // ピン 9、入力
    output wire SEL,     // ピン 12、登録出力
    output wire LE2,     // ピン 13、登録出力
    output wire ROEN,    // ピン 14、登録出力
    output wire CWBN,    // ピン 15、登録出力
    output wire CWEN,    // ピン 16、登録出力
    output wire FWBN,    // ピン 17、登録出力
    output wire FWUN,    // ピン 18、登録出力
    output wire FWLN     // ピン 19、登録出力
);
    reg SEL_q = INIT_SEL;
    reg LE2_q = INIT_LE2;
    reg ROEN_q = INIT_ROEN;
    reg CWBN_q = INIT_CWBN;
    reg CWEN_q = INIT_CWEN;
    reg FWBN_q = INIT_FWBN;
    reg FWUN_q = INIT_FWUN;
    reg FWLN_q = INIT_FWLN;
    always @(posedge clk)
        if (ce) begin
            SEL_q <= ~(1'b0
                | (~CLK8 & F0 & F1)
                | (~SEL & CLK8)
                | (~SEL & ~F0)
            );
            LE2_q <= ~(1'b0
                | (CLK8)
                | (F0)
            );
            ROEN_q <= ~(1'b0
                | (~CLK8 & ~F0 & ~F1 & ~RQ0N & ~OPW)
                | (CLK8 & ~F0 & F1 & XWN)
                | (CLK8 & F0 & ~ROEN)
                | (~CLK8 & ~F0 & F1 & ~ROEN)
            );
            CWBN_q <= ~(1'b0
                | (CLK8 & ~F0 & F1 & ~XWN)
                | (CLK8 & F0 & ~CWBN)
                | (~CLK8 & ~F0 & F1 & ~CWBN)
            );
            CWEN_q <= ~(1'b0
                | (CLK8 & ~F0 & F1 & ~XWN)
                | (~CLK8 & ~F0 & F1 & ~CWEN)
            );
            FWBN_q <= ~(1'b0
                | (~CLK8 & ~F0 & ~F1 & ~RQ0N & OPW)
                | (CLK8 & F0 & ~FWBN)
            );
            FWUN_q <= ~(1'b0
                | (~CLK8 & ~F0 & ~F1 & ~RQ0N & OPW & OPWORD)
                | (~CLK8 & ~F0 & ~F1 & ~RQ0N & OPW & ~PA0)
            );
            FWLN_q <= ~(1'b0
                | (~CLK8 & ~F0 & ~F1 & ~RQ0N & OPW & OPWORD)
                | (~CLK8 & ~F0 & ~F1 & ~RQ0N & OPW & PA0)
            );
        end
    assign SEL = SEL_q;
    assign LE2 = LE2_q;
    assign ROEN = ROEN_q;
    assign CWBN = CWBN_q;
    assign CWEN = CWEN_q;
    assign FWBN = FWBN_q;
    assign FWUN = FWUN_q;
    assign FWLN = FWLN_q;
endmodule

// CRA（PAL16R8A）  文字 ROM の調停。16 MHz の縁ごと。Fabric の port 9 の読出し（RQ9N。q0＋82 ns まで揺れるので q2 の縁でだけ見る）が先：q2 で RQ9 なら ROM の番地を Fabric にし（MS。74S157 の選択）、2 スロット目の q2 で印（K0 を SEC に使う）を立て、その次の q1 で CPU に戻す（IL の保持のため q0 では戻さない）。1 スロットで止まった読出しは次の q2 で戻す。CPU の要求（AS・CROM）は偶数の縁でだけ見て、奇数の縁は AQ で持つ。K1・K0（K1N は反転）は CPU に戻してからの縁の数（要求がなければ 1 で止まる）で、3 の次の縁でラッチを閉じる（CLE：Low で保つ）。ただし Fabric が取る q2 の縁は閉じない。DTACK（DTKN）は閉じた後の偶数の縁で出し、AS が戻るまで保つ。ROM から FD への緩衝器（RBOEN）と Staging の FD のラッチの出力（FDOEN）は、q2 で RQ9・RQ0∧読出しを見て次の q0 まで出す（docs/spec/staging.md §04）
module stg_cra #(
    parameter INIT_MS = 1'b1,
    parameter INIT_K1N = 1'b1,
    parameter INIT_K0 = 1'b1,
    parameter INIT_AQ = 1'b1,
    parameter INIT_CLE = 1'b1,
    parameter INIT_DTKN = 1'b1,
    parameter INIT_RBOEN = 1'b1,
    parameter INIT_FDOEN = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の C16 はこの縁と ce に直した）
    input  wire ce,     // この縁で C16 が立ち上がる
    input  wire CLK8,   // ピン 2、入力
    input  wire F0,     // ピン 3、入力
    input  wire RQ9N,   // ピン 4、入力
    input  wire RQ0N,   // ピン 5、入力
    input  wire OPW,    // ピン 6、入力
    input  wire ASN,    // ピン 7、入力
    input  wire CROMN,  // ピン 8、入力
    output wire MS,     // ピン 12、登録出力
    output wire K1N,    // ピン 13、登録出力
    output wire K0,     // ピン 14、登録出力
    output wire AQ,     // ピン 15、登録出力
    output wire CLE,    // ピン 16、登録出力
    output wire DTKN,   // ピン 17、登録出力
    output wire RBOEN,  // ピン 18、登録出力
    output wire FDOEN   // ピン 19、登録出力
);
    reg MS_q = INIT_MS;
    reg K1N_q = INIT_K1N;
    reg K0_q = INIT_K0;
    reg AQ_q = INIT_AQ;
    reg CLE_q = INIT_CLE;
    reg DTKN_q = INIT_DTKN;
    reg RBOEN_q = INIT_RBOEN;
    reg FDOEN_q = INIT_FDOEN;
    always @(posedge clk)
        if (ce) begin
            MS_q <= ~(1'b0
                | (~CLK8 & ~F0 & RQ9N)
                | (CLK8 & ~F0 & K0)
                | (~MS & CLK8)
                | (~MS & F0)
                | (~MS & RQ9N)
            );
            K1N_q <= ~(1'b0
                | (~MS & ~K1N & ~CLK8 & ~ASN & ~CROMN & F0)
                | (~MS & ~K1N & ~CLK8 & ~ASN & ~CROMN & RQ9N)
                | (~MS & K0 & ~CLK8 & ~ASN & ~CROMN & F0)
                | (~MS & K0 & ~CLK8 & ~ASN & ~CROMN & RQ9N)
                | (~MS & ~K1N & CLK8 & AQ)
                | (~MS & K0 & CLK8 & AQ)
            );
            K0_q <= ~(1'b0
                | (~MS & K1N & K0 & ~CLK8 & ~ASN & ~CROMN & F0)
                | (~MS & K1N & K0 & ~CLK8 & ~ASN & ~CROMN & RQ9N)
                | (~MS & K1N & K0 & CLK8 & AQ)
                | (MS & CLK8 & ~F0 & K0)
                | (MS & ~CLK8 & ~F0 & RQ9N)
                | (~MS & ~CLK8 & ~F0 & ~RQ9N)
                | (MS & ~K0 & CLK8)
                | (MS & ~K0 & F0)
            );
            AQ_q <= ~(1'b0
                | (~CLK8 & ASN)
                | (~CLK8 & CROMN)
                | (CLK8 & ~AQ)
            );
            CLE_q <= ~(1'b0
                | (~MS & ~K1N & K0 & ~CLK8 & ~ASN & ~CROMN & F0)
                | (~MS & ~K1N & K0 & ~CLK8 & ~ASN & ~CROMN & RQ9N)
                | (~MS & ~K1N & K0 & CLK8 & AQ)
                | (~CLE & CLK8)
                | (~CLE & ~ASN & ~CROMN)
            );
            DTKN_q <= ~(1'b0
                | (~MS & ~K1N & K0 & ~CLK8 & ~ASN & ~CROMN & F0)
                | (~MS & ~K1N & K0 & ~CLK8 & ~ASN & ~CROMN & RQ9N)
                | (~CLE & ~CLK8 & ~ASN & ~CROMN)
                | (~DTKN & CLK8)
            );
            RBOEN_q <= ~(1'b0
                | (~CLK8 & ~F0 & ~RQ9N)
                | (~RBOEN & CLK8)
            );
            FDOEN_q <= ~(1'b0
                | (~CLK8 & ~F0 & ~RQ0N & ~OPW)
                | (~FDOEN & CLK8)
            );
        end
    assign MS = MS_q;
    assign K1N = K1N_q;
    assign K0 = K0_q;
    assign AQ = AQ_q;
    assign CLE = CLE_q;
    assign DTKN = DTKN_q;
    assign RBOEN = RBOEN_q;
    assign FDOEN = FDOEN_q;
endmodule

`default_nettype wire
