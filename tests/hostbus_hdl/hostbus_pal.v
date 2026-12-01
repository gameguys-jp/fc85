// A 基板の CPU・メモリ部の PAL の式（生成したファイル。手で直さない）。
//
// 元は tools/hostbus/pal/hostbus.pal（PALASM の式。docs/spec/hostbus.md）。作り直すには、リポジトリの根で
// `py tools/hostbus/hostbus_logic.py --verilog` を実行する。今の式と同じかは `py -m unittest discover -s tools/hostbus` で確かめる。
//
// 1 つの PAL を 1 つの module にし、口はピン（名前は式のまま、ピンの値）。出力は反転する（`/X = 積和` のピン X
// は積和の否定）。登録出力の PAL のピン 1 のクロックは、16 MHz の縁（clk）と、その縁でピン 1 が立ち上がる
// 許可（ce）に直した。登録出力の電源投入時の値は INIT_<名前>（既定 1）。つなぎ方は tests/hostbus_hdl/hostbus.v。

`timescale 1ns / 1ps
`default_nettype none

// ADEC0（PAL20L8A）  68000 の番地の解読（docs/spec/hostbus.md §04、DR-151）。番地だけで決まる領域の選択（ROMN：Boot ROM 0x00、CROMN：文字 ROM 0x01、RAMN：Main RAM 0x10–0x11、STGN：Staging RAM 0x12、CARTN：カートリッジ 0x40–0x4F）と、AS で切る選択（IOAN：I/O の窓 0x20–0x27 で A15–A13＝0。74LS138 の /G2A へ、PRGSN：DSP のプログラムの窓 0x28 で A15–A13＝0、IACKN：割込みの応答 FC1・FC0＝1）
module hb_adec0 (
    input  wire A23,    // ピン 1、入力
    input  wire A22,    // ピン 2、入力
    input  wire A21,    // ピン 3、入力
    input  wire A20,    // ピン 4、入力
    input  wire A19,    // ピン 5、入力
    input  wire A18,    // ピン 6、入力
    input  wire A17,    // ピン 7、入力
    input  wire A16,    // ピン 8、入力
    input  wire A15,    // ピン 9、入力
    input  wire A14,    // ピン 10、入力
    input  wire A13,    // ピン 11、入力
    input  wire ASN,    // ピン 13、入力
    input  wire FC1,    // ピン 14、入力
    output wire ROMN,   // ピン 15、組合せの出力
    output wire CROMN,  // ピン 16、組合せの出力
    output wire RAMN,   // ピン 17、組合せの出力
    output wire STGN,   // ピン 18、組合せの出力
    output wire CARTN,  // ピン 19、組合せの出力
    output wire IOAN,   // ピン 20、組合せの出力
    output wire PRGSN,  // ピン 21、組合せの出力
    output wire IACKN,  // ピン 22、組合せの出力
    input  wire FC0     // ピン 23、入力
);
    assign ROMN = ~(1'b0
        | (~A23 & ~A22 & ~A21 & ~A20 & ~A19 & ~A18 & ~A17 & ~A16)
    );
    assign CROMN = ~(1'b0
        | (~A23 & ~A22 & ~A21 & ~A20 & ~A19 & ~A18 & ~A17 & A16)
    );
    assign RAMN = ~(1'b0
        | (~A23 & ~A22 & ~A21 & A20 & ~A19 & ~A18 & ~A17)
    );
    assign STGN = ~(1'b0
        | (~A23 & ~A22 & ~A21 & A20 & ~A19 & ~A18 & A17 & ~A16)
    );
    assign CARTN = ~(1'b0
        | (~A23 & A22 & ~A21 & ~A20)
    );
    assign IOAN = ~(1'b0
        | (~ASN & ~A23 & ~A22 & A21 & ~A20 & ~A19 & ~A15 & ~A14 & ~A13)
    );
    assign PRGSN = ~(1'b0
        | (~ASN & ~A23 & ~A22 & A21 & ~A20 & A19 & ~A18 & ~A17 & ~A16 & ~A15 & ~A14 & ~A13)
    );
    assign IACKN = ~(1'b0
        | (~ASN & FC1 & FC0)
    );
endmodule

// ADEC1（PAL16L8A）  ADEC0 の選択から：1 ウェイトで DTACK を返す領域（W1N：Boot ROM、差してあるカートリッジ。CARTPN はカートリッジが接地するピン。文字 ROM の DTACK は調停器 CRA が出す。DR-155）、Boot ROM の /OE（ROEN）、カートリッジの読出し（CRDN）、Staging RAM と文字 ROM の CPU の読出しのラッチの /OE（SOEN、CROEN。docs/spec/staging.md）
module hb_adec1 (
    input  wire ROMN,    // ピン 1、入力
    input  wire CROMN,   // ピン 2、入力
    input  wire CARTN,   // ピン 3、入力
    input  wire CARTPN,  // ピン 4、入力
    input  wire ASN,     // ピン 5、入力
    input  wire RW,      // ピン 6、入力
    input  wire STGN,    // ピン 7、入力
    output wire W1N,     // ピン 12、組合せの出力
    output wire ROEN,    // ピン 13、組合せの出力
    output wire CRDN,    // ピン 14、組合せの出力
    output wire SOEN,    // ピン 15、組合せの出力
    output wire CROEN    // ピン 16、組合せの出力
);
    assign W1N = ~(1'b0
        | (~ROMN)
        | (~CARTN & ~CARTPN)
    );
    assign ROEN = ~(1'b0
        | (~ROMN & ~ASN & RW)
    );
    assign CRDN = ~(1'b0
        | (~CARTN & ~ASN & RW)
    );
    assign SOEN = ~(1'b0
        | (~STGN & ~ASN & RW)
    );
    assign CROEN = ~(1'b0
        | (~CROMN & ~ASN & RW)
    );
endmodule

// BCT（PAL16R8A）  CPU の立上り（CLK8）ごと。枠の位相（F1・F0：枠の中の CPU クロックの番号の 1 つ前。RESN で 3 に戻し、解除の後の最初の立上りが 0。0・1 が S、2・3 が X。DR-024）、前の立上りの AS（ASQN）、DTACK（DTKN：1 ウェイトの領域、Staging の X の頭（読み書き）と X の中ほど（読出し）、ブリッジが受けたアクセスの時間切れ。AS が戻るまで保つ）、バスエラー（BERRN：AS↓ の後の 64 個目の立上り。C63N は 74LS393 の 63 の解読。DR-052）、Staging の CPU の書込みの X（XWN：Staging の書込みの許可へ）。BRGN は ACRTC・DOC のブリッジがアクセスを受けて待っている印（開放コレクタの線。番地の窓だけでは決めない：窓の中の外れた番地やバイトのアクセスはバスエラー。DR-079）
module hb_bct #(
    parameter INIT_F1 = 1'b1,
    parameter INIT_F0 = 1'b1,
    parameter INIT_ASQN = 1'b1,
    parameter INIT_DTKN = 1'b1,
    parameter INIT_BERRN = 1'b1,
    parameter INIT_XWN = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の CLK8 はこの縁と ce に直した）
    input  wire ce,     // この縁で CLK8 が立ち上がる
    input  wire ASN,    // ピン 2、入力
    input  wire RW,     // ピン 3、入力
    input  wire W1N,    // ピン 4、入力
    input  wire STGN,   // ピン 5、入力
    input  wire C63N,   // ピン 6、入力
    input  wire BRGN,   // ピン 7、入力
    input  wire RESN,   // ピン 8、入力
    output wire F1,     // ピン 12、登録出力
    output wire F0,     // ピン 13、登録出力
    output wire ASQN,   // ピン 14、登録出力
    output wire DTKN,   // ピン 15、登録出力
    output wire BERRN,  // ピン 16、登録出力
    output wire XWN     // ピン 17、登録出力
);
    reg F1_q = INIT_F1;
    reg F0_q = INIT_F0;
    reg ASQN_q = INIT_ASQN;
    reg DTKN_q = INIT_DTKN;
    reg BERRN_q = INIT_BERRN;
    reg XWN_q = INIT_XWN;
    always @(posedge clk)
        if (ce) begin
            F1_q <= ~(1'b0
                | (F1 & F0 & RESN)
                | (~F1 & ~F0 & RESN)
            );
            F0_q <= ~(1'b0
                | (F0 & RESN)
            );
            ASQN_q <= ~(1'b0
                | (~ASN)
            );
            DTKN_q <= ~(1'b0
                | (~ASN & ~ASQN & ~W1N)
                | (~ASN & ~STGN & ~F1 & F0)
                | (~ASN & ~STGN & RW & F1 & ~F0)
                | (~ASN & ~C63N & ~BRGN)
                | (~ASN & ~DTKN)
            );
            BERRN_q <= ~(1'b0
                | (~ASN & ~C63N & BRGN)
                | (~ASN & ~BERRN)
            );
            XWN_q <= ~(1'b0
                | (~ASN & ~STGN & ~RW & ~F1 & F0)
                | (~XWN & F1 & ~F0)
            );
        end
    assign F1 = F1_q;
    assign F0 = F0_q;
    assign ASQN = ASQN_q;
    assign DTKN = DTKN_q;
    assign BERRN = BERRN_q;
    assign XWN = XWN_q;
endmodule

// DRC（PAL16R6A）  16 MHz の縁ごと（C16）。CLK8 が Low の縁が CPU の立上り（偶数の縁）。HSYNC の同期化の 2 段目（HS2。1 段目 HS1 は 74S74）、リフレッシュの要求（RFQN：HSYNC の始まりか見張りの満了で立て、リフレッシュを始めた偶数の縁で下ろす）、CPU の RAS（RASCN：偶数の縁で AS∧RAM を見て、要求もリフレッシュもなければ始め、3 クロック保つ。R1N・R2N はその段。Main RAM の DTACK にも使う）、見張りのカウンタ（74LS163×3、16 MHz の同期式）のクリア（WCLN：Low で次の縁に 0 にする。要求の縁で 1 周期だけ出し、その間は満了を見ない。クリアが効く次の縁まで満了が見え残るので、要求を 2 回立てない。DR-154）
module hb_drc #(
    parameter INIT_HS2 = 1'b1,
    parameter INIT_RFQN = 1'b1,
    parameter INIT_RASCN = 1'b1,
    parameter INIT_R1N = 1'b1,
    parameter INIT_R2N = 1'b1,
    parameter INIT_WCLN = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の C16 はこの縁と ce に直した）
    input  wire ce,     // この縁で C16 が立ち上がる
    input  wire HS1,    // ピン 2、入力
    input  wire WD7,    // ピン 3、入力
    input  wire WD10,   // ピン 4、入力
    input  wire ASN,    // ピン 5、入力
    input  wire RAMN,   // ピン 6、入力
    input  wire CLK8,   // ピン 7、入力
    input  wire RFBN,   // ピン 8、入力
    input  wire RESN,   // ピン 9、入力
    output wire HS2,    // ピン 13、登録出力
    output wire RFQN,   // ピン 14、登録出力
    output wire RASCN,  // ピン 15、登録出力
    output wire R1N,    // ピン 16、登録出力
    output wire R2N,    // ピン 17、登録出力
    output wire WCLN    // ピン 18、登録出力
);
    reg HS2_q = INIT_HS2;
    reg RFQN_q = INIT_RFQN;
    reg RASCN_q = INIT_RASCN;
    reg R1N_q = INIT_R1N;
    reg R2N_q = INIT_R2N;
    reg WCLN_q = INIT_WCLN;
    always @(posedge clk)
        if (ce) begin
            HS2_q <= ~(1'b0
                | (~HS1)
            );
            RFQN_q <= ~(1'b0
                | (HS1 & ~HS2 & RESN)
                | (WD7 & WD10 & WCLN & RESN)
                | (~RFQN & CLK8 & RESN)
                | (~RFQN & ~RASCN & RESN)
                | (~RFQN & ~RFBN & RESN)
            );
            RASCN_q <= ~(1'b0
                | (~CLK8 & ~ASN & ~RAMN & RFBN & RFQN)
                | (~RASCN & CLK8)
                | (~RASCN & R2N)
            );
            R1N_q <= ~(1'b0
                | (~CLK8 & ~RASCN & R1N & R2N)
                | (~R1N & CLK8)
            );
            R2N_q <= ~(1'b0
                | (~CLK8 & ~RASCN & ~R1N)
                | (~R2N & CLK8)
            );
            WCLN_q <= ~(1'b0
                | (HS1 & ~HS2)
                | (WD7 & WD10 & WCLN)
                | (~RESN)
            );
        end
    assign HS2 = HS2_q;
    assign RFQN = RFQN_q;
    assign RASCN = RASCN_q;
    assign R1N = R1N_q;
    assign R2N = R2N_q;
    assign WCLN = WCLN_q;
endmodule

// RFS（PAL16R8A）  16 MHz の縁ごと。リフレッシュの一続き：要求があり、CPU の RAS が 2 周期以上休んでいる偶数の縁で始め（RFBN。74S153 の S1 で DRAM の番地をリフレッシュの行にする）、24 周期の間、段の番号（B4–B0：0〜23）を数える。段 5r＋1〜5r＋3（r＝0〜4）で RAS を下げ（RRASN）、段 5r＋2 で行のカウンタ（74LS393）を進める（RCKN の立下り）
module hb_rfs #(
    parameter INIT_RFBN = 1'b1,
    parameter INIT_B4 = 1'b1,
    parameter INIT_B3 = 1'b1,
    parameter INIT_B2 = 1'b1,
    parameter INIT_B1 = 1'b1,
    parameter INIT_B0 = 1'b1,
    parameter INIT_RRASN = 1'b1,
    parameter INIT_RCKN = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の C16 はこの縁と ce に直した）
    input  wire ce,     // この縁で C16 が立ち上がる
    input  wire RFQN,   // ピン 2、入力
    input  wire RASCN,  // ピン 3、入力
    input  wire CLK8,   // ピン 4、入力
    input  wire RESN,   // ピン 5、入力
    output wire RFBN,   // ピン 12、登録出力
    output wire B4,     // ピン 13、登録出力
    output wire B3,     // ピン 14、登録出力
    output wire B2,     // ピン 15、登録出力
    output wire B1,     // ピン 16、登録出力
    output wire B0,     // ピン 17、登録出力
    output wire RRASN,  // ピン 18、登録出力
    output wire RCKN    // ピン 19、登録出力
);
    reg RFBN_q = INIT_RFBN;
    reg B4_q = INIT_B4;
    reg B3_q = INIT_B3;
    reg B2_q = INIT_B2;
    reg B1_q = INIT_B1;
    reg B0_q = INIT_B0;
    reg RRASN_q = INIT_RRASN;
    reg RCKN_q = INIT_RCKN;
    always @(posedge clk)
        if (ce) begin
            RFBN_q <= ~(1'b0
                | (~CLK8 & ~RFQN & RASCN & RFBN & RESN)
                | (~RFBN & ~B4)
                | (~RFBN & B3)
                | (~RFBN & ~B2)
                | (~RFBN & ~B1)
                | (~RFBN & ~B0)
            );
            B4_q <= ~(1'b0
                | (RFBN)
                | (~RFBN & B4 & B3 & B2 & B1 & B0)
                | (~RFBN & ~B4 & ~B3)
                | (~RFBN & ~B4 & ~B2)
                | (~RFBN & ~B4 & ~B1)
                | (~RFBN & ~B4 & ~B0)
            );
            B3_q <= ~(1'b0
                | (RFBN)
                | (~RFBN & B3 & B2 & B1 & B0)
                | (~RFBN & ~B3 & ~B2)
                | (~RFBN & ~B3 & ~B1)
                | (~RFBN & ~B3 & ~B0)
            );
            B2_q <= ~(1'b0
                | (RFBN)
                | (~RFBN & B2 & B1 & B0)
                | (~RFBN & ~B2 & ~B1)
                | (~RFBN & ~B2 & ~B0)
            );
            B1_q <= ~(1'b0
                | (RFBN)
                | (~RFBN & B1 & B0)
                | (~RFBN & ~B1 & ~B0)
            );
            B0_q <= ~(1'b0
                | (RFBN)
                | (~RFBN & B0)
            );
            RRASN_q <= ~(1'b0
                | (~RFBN & ~B3 & ~B2 & ~B1)
                | (~RFBN & B4 & ~B1)
                | (~RFBN & ~B4 & ~B2 & B1 & ~B0)
                | (~RFBN & ~B4 & ~B3 & B2 & B0)
                | (~RFBN & ~B3 & B2 & B1 & ~B0)
                | (~RFBN & ~B4 & B3 & ~B2 & B1)
                | (~RFBN & B3 & B2 & ~B1 & ~B0)
                | (~RFBN & B3 & B2 & B1 & B0)
            );
            RCKN_q <= ~(1'b0
                | (~RFBN & ~B4 & ~B3 & ~B2 & ~B1 & B0)
                | (~RFBN & ~B4 & ~B3 & B2 & B1 & ~B0)
                | (~RFBN & ~B4 & B3 & ~B2 & B1 & B0)
                | (~RFBN & B4 & ~B2 & ~B1 & ~B0)
                | (~RFBN & B4 & B2 & ~B1 & B0)
            );
        end
    assign RFBN = RFBN_q;
    assign B4 = B4_q;
    assign B3 = B3_q;
    assign B2 = B2_q;
    assign B1 = B1_q;
    assign B0 = B0_q;
    assign RRASN = RRASN_q;
    assign RCKN = RCKN_q;
endmodule

`default_nettype wire
