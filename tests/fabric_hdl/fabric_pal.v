// Data Fabric の PAL の式と PROM の中身（生成したファイル。手で直さない）。
//
// 元は tools/fabric/pal/*.pal（PALASM の式。docs/spec/fabric.md の式と同じ）と、
// tools/fabric/fabric_logic.py の PROM の中身。作り直すには、リポジトリの根で
// `py tools/fabric/fabric_logic.py --verilog` を実行する。今の式と同じかは `py -m unittest discover -s tools/fabric` で確かめる。
//
// 1 つの PAL を 1 つの module にし、口はピン（名前は式のまま、ピンの値）。出力は反転する（`/X = 積和` のピン X
// は積和の否定）。登録出力の PAL のピン 1 のクロックは、16 MHz の縁（clk）と、その縁でピン 1 が立ち上がる
// 許可（ce）に直した。登録出力の電源投入時の値は INIT_<名前>（既定 1）。つなぎ方は tests/fabric_hdl/fabric.v。

`timescale 1ns / 1ns
`default_nettype none

// ROT0（PAL20L8A）  入力 D0–D7、D13–D15、T0、T1。細かい段：0〜3 だけ左へ回す
module pal_rot0 (
    input  wire D0,   // ピン 1、入力
    input  wire D1,   // ピン 2、入力
    input  wire D2,   // ピン 3、入力
    input  wire D3,   // ピン 4、入力
    input  wire D4,   // ピン 5、入力
    input  wire D5,   // ピン 6、入力
    input  wire D6,   // ピン 7、入力
    input  wire D7,   // ピン 8、入力
    input  wire D13,  // ピン 9、入力
    input  wire D14,  // ピン 10、入力
    input  wire D15,  // ピン 11、入力
    input  wire T0,   // ピン 13、入力
    input  wire T1,   // ピン 14、入力
    output wire F0,   // ピン 15、組合せの出力
    output wire F1,   // ピン 16、組合せの出力
    output wire F2,   // ピン 17、組合せの出力
    output wire F3,   // ピン 18、組合せの出力
    output wire F4,   // ピン 19、組合せの出力
    output wire F5,   // ピン 20、組合せの出力
    output wire F6,   // ピン 21、組合せの出力
    output wire F7    // ピン 22、組合せの出力
);
    assign F0 = ~(1'b0
        | (~T1 & ~T0 & ~D0)
        | (~T1 & T0 & ~D15)
        | (T1 & ~T0 & ~D14)
        | (T1 & T0 & ~D13)
    );
    assign F1 = ~(1'b0
        | (~T1 & ~T0 & ~D1)
        | (~T1 & T0 & ~D0)
        | (T1 & ~T0 & ~D15)
        | (T1 & T0 & ~D14)
    );
    assign F2 = ~(1'b0
        | (~T1 & ~T0 & ~D2)
        | (~T1 & T0 & ~D1)
        | (T1 & ~T0 & ~D0)
        | (T1 & T0 & ~D15)
    );
    assign F3 = ~(1'b0
        | (~T1 & ~T0 & ~D3)
        | (~T1 & T0 & ~D2)
        | (T1 & ~T0 & ~D1)
        | (T1 & T0 & ~D0)
    );
    assign F4 = ~(1'b0
        | (~T1 & ~T0 & ~D4)
        | (~T1 & T0 & ~D3)
        | (T1 & ~T0 & ~D2)
        | (T1 & T0 & ~D1)
    );
    assign F5 = ~(1'b0
        | (~T1 & ~T0 & ~D5)
        | (~T1 & T0 & ~D4)
        | (T1 & ~T0 & ~D3)
        | (T1 & T0 & ~D2)
    );
    assign F6 = ~(1'b0
        | (~T1 & ~T0 & ~D6)
        | (~T1 & T0 & ~D5)
        | (T1 & ~T0 & ~D4)
        | (T1 & T0 & ~D3)
    );
    assign F7 = ~(1'b0
        | (~T1 & ~T0 & ~D7)
        | (~T1 & T0 & ~D6)
        | (T1 & ~T0 & ~D5)
        | (T1 & T0 & ~D4)
    );
endmodule

// ROT1（PAL20L8A）  入力 D5–D15、T0、T1
module pal_rot1 (
    input  wire D5,   // ピン 1、入力
    input  wire D6,   // ピン 2、入力
    input  wire D7,   // ピン 3、入力
    input  wire D8,   // ピン 4、入力
    input  wire D9,   // ピン 5、入力
    input  wire D10,  // ピン 6、入力
    input  wire D11,  // ピン 7、入力
    input  wire D12,  // ピン 8、入力
    input  wire D13,  // ピン 9、入力
    input  wire D14,  // ピン 10、入力
    input  wire D15,  // ピン 11、入力
    input  wire T0,   // ピン 13、入力
    input  wire T1,   // ピン 14、入力
    output wire F8,   // ピン 15、組合せの出力
    output wire F9,   // ピン 16、組合せの出力
    output wire F10,  // ピン 17、組合せの出力
    output wire F11,  // ピン 18、組合せの出力
    output wire F12,  // ピン 19、組合せの出力
    output wire F13,  // ピン 20、組合せの出力
    output wire F14,  // ピン 21、組合せの出力
    output wire F15   // ピン 22、組合せの出力
);
    assign F8 = ~(1'b0
        | (~T1 & ~T0 & ~D8)
        | (~T1 & T0 & ~D7)
        | (T1 & ~T0 & ~D6)
        | (T1 & T0 & ~D5)
    );
    assign F9 = ~(1'b0
        | (~T1 & ~T0 & ~D9)
        | (~T1 & T0 & ~D8)
        | (T1 & ~T0 & ~D7)
        | (T1 & T0 & ~D6)
    );
    assign F10 = ~(1'b0
        | (~T1 & ~T0 & ~D10)
        | (~T1 & T0 & ~D9)
        | (T1 & ~T0 & ~D8)
        | (T1 & T0 & ~D7)
    );
    assign F11 = ~(1'b0
        | (~T1 & ~T0 & ~D11)
        | (~T1 & T0 & ~D10)
        | (T1 & ~T0 & ~D9)
        | (T1 & T0 & ~D8)
    );
    assign F12 = ~(1'b0
        | (~T1 & ~T0 & ~D12)
        | (~T1 & T0 & ~D11)
        | (T1 & ~T0 & ~D10)
        | (T1 & T0 & ~D9)
    );
    assign F13 = ~(1'b0
        | (~T1 & ~T0 & ~D13)
        | (~T1 & T0 & ~D12)
        | (T1 & ~T0 & ~D11)
        | (T1 & T0 & ~D10)
    );
    assign F14 = ~(1'b0
        | (~T1 & ~T0 & ~D14)
        | (~T1 & T0 & ~D13)
        | (T1 & ~T0 & ~D12)
        | (T1 & T0 & ~D11)
    );
    assign F15 = ~(1'b0
        | (~T1 & ~T0 & ~D15)
        | (~T1 & T0 & ~D14)
        | (T1 & ~T0 & ~D13)
        | (T1 & T0 & ~D12)
    );
endmodule

// ROT2（PAL20L8A）  入力 F0、F1、F4、F5、F8、F9、F12、F13、T2、T3。粗い段：4 の倍数だけ回す
module pal_rot2 (
    input  wire F0,   // ピン 1、入力
    input  wire F1,   // ピン 2、入力
    input  wire F4,   // ピン 3、入力
    input  wire F5,   // ピン 4、入力
    input  wire F8,   // ピン 5、入力
    input  wire F9,   // ピン 6、入力
    input  wire F12,  // ピン 7、入力
    input  wire F13,  // ピン 8、入力
    input  wire T2,   // ピン 9、入力
    input  wire T3,   // ピン 10、入力
    output wire R0,   // ピン 15、組合せの出力
    output wire R1,   // ピン 16、組合せの出力
    output wire R4,   // ピン 17、組合せの出力
    output wire R5,   // ピン 18、組合せの出力
    output wire R8,   // ピン 19、組合せの出力
    output wire R9,   // ピン 20、組合せの出力
    output wire R12,  // ピン 21、組合せの出力
    output wire R13   // ピン 22、組合せの出力
);
    assign R0 = ~(1'b0
        | (~T3 & ~T2 & ~F0)
        | (~T3 & T2 & ~F12)
        | (T3 & ~T2 & ~F8)
        | (T3 & T2 & ~F4)
    );
    assign R1 = ~(1'b0
        | (~T3 & ~T2 & ~F1)
        | (~T3 & T2 & ~F13)
        | (T3 & ~T2 & ~F9)
        | (T3 & T2 & ~F5)
    );
    assign R4 = ~(1'b0
        | (~T3 & ~T2 & ~F4)
        | (~T3 & T2 & ~F0)
        | (T3 & ~T2 & ~F12)
        | (T3 & T2 & ~F8)
    );
    assign R5 = ~(1'b0
        | (~T3 & ~T2 & ~F5)
        | (~T3 & T2 & ~F1)
        | (T3 & ~T2 & ~F13)
        | (T3 & T2 & ~F9)
    );
    assign R8 = ~(1'b0
        | (~T3 & ~T2 & ~F8)
        | (~T3 & T2 & ~F4)
        | (T3 & ~T2 & ~F0)
        | (T3 & T2 & ~F12)
    );
    assign R9 = ~(1'b0
        | (~T3 & ~T2 & ~F9)
        | (~T3 & T2 & ~F5)
        | (T3 & ~T2 & ~F1)
        | (T3 & T2 & ~F13)
    );
    assign R12 = ~(1'b0
        | (~T3 & ~T2 & ~F12)
        | (~T3 & T2 & ~F8)
        | (T3 & ~T2 & ~F4)
        | (T3 & T2 & ~F0)
    );
    assign R13 = ~(1'b0
        | (~T3 & ~T2 & ~F13)
        | (~T3 & T2 & ~F9)
        | (T3 & ~T2 & ~F5)
        | (T3 & T2 & ~F1)
    );
endmodule

// ROT3（PAL20L8A）  入力 F2、F3、F6、F7、F10、F11、F14、F15、T2、T3
module pal_rot3 (
    input  wire F2,   // ピン 1、入力
    input  wire F3,   // ピン 2、入力
    input  wire F6,   // ピン 3、入力
    input  wire F7,   // ピン 4、入力
    input  wire F10,  // ピン 5、入力
    input  wire F11,  // ピン 6、入力
    input  wire F14,  // ピン 7、入力
    input  wire F15,  // ピン 8、入力
    input  wire T2,   // ピン 9、入力
    input  wire T3,   // ピン 10、入力
    output wire R2,   // ピン 15、組合せの出力
    output wire R3,   // ピン 16、組合せの出力
    output wire R6,   // ピン 17、組合せの出力
    output wire R7,   // ピン 18、組合せの出力
    output wire R10,  // ピン 19、組合せの出力
    output wire R11,  // ピン 20、組合せの出力
    output wire R14,  // ピン 21、組合せの出力
    output wire R15   // ピン 22、組合せの出力
);
    assign R2 = ~(1'b0
        | (~T3 & ~T2 & ~F2)
        | (~T3 & T2 & ~F14)
        | (T3 & ~T2 & ~F10)
        | (T3 & T2 & ~F6)
    );
    assign R3 = ~(1'b0
        | (~T3 & ~T2 & ~F3)
        | (~T3 & T2 & ~F15)
        | (T3 & ~T2 & ~F11)
        | (T3 & T2 & ~F7)
    );
    assign R6 = ~(1'b0
        | (~T3 & ~T2 & ~F6)
        | (~T3 & T2 & ~F2)
        | (T3 & ~T2 & ~F14)
        | (T3 & T2 & ~F10)
    );
    assign R7 = ~(1'b0
        | (~T3 & ~T2 & ~F7)
        | (~T3 & T2 & ~F3)
        | (T3 & ~T2 & ~F15)
        | (T3 & T2 & ~F11)
    );
    assign R10 = ~(1'b0
        | (~T3 & ~T2 & ~F10)
        | (~T3 & T2 & ~F6)
        | (T3 & ~T2 & ~F2)
        | (T3 & T2 & ~F14)
    );
    assign R11 = ~(1'b0
        | (~T3 & ~T2 & ~F11)
        | (~T3 & T2 & ~F7)
        | (T3 & ~T2 & ~F3)
        | (T3 & T2 & ~F15)
    );
    assign R14 = ~(1'b0
        | (~T3 & ~T2 & ~F14)
        | (~T3 & T2 & ~F10)
        | (T3 & ~T2 & ~F6)
        | (T3 & T2 & ~F2)
    );
    assign R15 = ~(1'b0
        | (~T3 & ~T2 & ~F15)
        | (~T3 & T2 & ~F11)
        | (T3 & ~T2 & ~F7)
        | (T3 & T2 & ~F3)
    );
endmodule

// ANX0（PAL20L8A）  入力 R・M（MSK）・K（MASK）・X（XOR）の 4 bit 分と WEN。Q = (R*M*K) ⊕ X
module pal_anx0 (
    input  wire R0,   // ピン 1、入力
    input  wire R1,   // ピン 2、入力
    input  wire R2,   // ピン 3、入力
    input  wire R3,   // ピン 4、入力
    input  wire M0,   // ピン 5、入力
    input  wire M1,   // ピン 6、入力
    input  wire M2,   // ピン 7、入力
    input  wire M3,   // ピン 8、入力
    input  wire K0,   // ピン 9、入力
    input  wire K1,   // ピン 10、入力
    input  wire K2,   // ピン 11、入力
    input  wire K3,   // ピン 13、入力
    input  wire X0,   // ピン 14、入力
    output wire Q0,   // ピン 15、組合せの出力
    output wire Q1,   // ピン 16、組合せの出力
    input  wire X1,   // ピン 17、入力
    input  wire X2,   // ピン 18、入力
    input  wire X3,   // ピン 19、入力
    input  wire WEN,  // ピン 20、入力
    output wire Q2,   // ピン 21、組合せの出力
    output wire Q3    // ピン 22、組合せの出力
);
    wire Q0_v = ~(1'b0
        | (R0 & M0 & K0 & X0)
        | (~R0 & ~X0)
        | (~M0 & ~X0)
        | (~K0 & ~X0)
    );
    assign Q0 = (WEN) ? Q0_v : 1'bz;
    wire Q1_v = ~(1'b0
        | (R1 & M1 & K1 & X1)
        | (~R1 & ~X1)
        | (~M1 & ~X1)
        | (~K1 & ~X1)
    );
    assign Q1 = (WEN) ? Q1_v : 1'bz;
    wire Q2_v = ~(1'b0
        | (R2 & M2 & K2 & X2)
        | (~R2 & ~X2)
        | (~M2 & ~X2)
        | (~K2 & ~X2)
    );
    assign Q2 = (WEN) ? Q2_v : 1'bz;
    wire Q3_v = ~(1'b0
        | (R3 & M3 & K3 & X3)
        | (~R3 & ~X3)
        | (~M3 & ~X3)
        | (~K3 & ~X3)
    );
    assign Q3 = (WEN) ? Q3_v : 1'bz;
endmodule

// ANX1（PAL20L8A）  bit 4–7
module pal_anx1 (
    input  wire R4,   // ピン 1、入力
    input  wire R5,   // ピン 2、入力
    input  wire R6,   // ピン 3、入力
    input  wire R7,   // ピン 4、入力
    input  wire M4,   // ピン 5、入力
    input  wire M5,   // ピン 6、入力
    input  wire M6,   // ピン 7、入力
    input  wire M7,   // ピン 8、入力
    input  wire K4,   // ピン 9、入力
    input  wire K5,   // ピン 10、入力
    input  wire K6,   // ピン 11、入力
    input  wire K7,   // ピン 13、入力
    input  wire X4,   // ピン 14、入力
    output wire Q4,   // ピン 15、組合せの出力
    output wire Q5,   // ピン 16、組合せの出力
    input  wire X5,   // ピン 17、入力
    input  wire X6,   // ピン 18、入力
    input  wire X7,   // ピン 19、入力
    input  wire WEN,  // ピン 20、入力
    output wire Q6,   // ピン 21、組合せの出力
    output wire Q7    // ピン 22、組合せの出力
);
    wire Q4_v = ~(1'b0
        | (R4 & M4 & K4 & X4)
        | (~R4 & ~X4)
        | (~M4 & ~X4)
        | (~K4 & ~X4)
    );
    assign Q4 = (WEN) ? Q4_v : 1'bz;
    wire Q5_v = ~(1'b0
        | (R5 & M5 & K5 & X5)
        | (~R5 & ~X5)
        | (~M5 & ~X5)
        | (~K5 & ~X5)
    );
    assign Q5 = (WEN) ? Q5_v : 1'bz;
    wire Q6_v = ~(1'b0
        | (R6 & M6 & K6 & X6)
        | (~R6 & ~X6)
        | (~M6 & ~X6)
        | (~K6 & ~X6)
    );
    assign Q6 = (WEN) ? Q6_v : 1'bz;
    wire Q7_v = ~(1'b0
        | (R7 & M7 & K7 & X7)
        | (~R7 & ~X7)
        | (~M7 & ~X7)
        | (~K7 & ~X7)
    );
    assign Q7 = (WEN) ? Q7_v : 1'bz;
endmodule

// ANX2（PAL20L8A）  bit 8–11
module pal_anx2 (
    input  wire R8,   // ピン 1、入力
    input  wire R9,   // ピン 2、入力
    input  wire R10,  // ピン 3、入力
    input  wire R11,  // ピン 4、入力
    input  wire M8,   // ピン 5、入力
    input  wire M9,   // ピン 6、入力
    input  wire M10,  // ピン 7、入力
    input  wire M11,  // ピン 8、入力
    input  wire K8,   // ピン 9、入力
    input  wire K9,   // ピン 10、入力
    input  wire K10,  // ピン 11、入力
    input  wire K11,  // ピン 13、入力
    input  wire X8,   // ピン 14、入力
    output wire Q8,   // ピン 15、組合せの出力
    output wire Q9,   // ピン 16、組合せの出力
    input  wire X9,   // ピン 17、入力
    input  wire X10,  // ピン 18、入力
    input  wire X11,  // ピン 19、入力
    input  wire WEN,  // ピン 20、入力
    output wire Q10,  // ピン 21、組合せの出力
    output wire Q11   // ピン 22、組合せの出力
);
    wire Q8_v = ~(1'b0
        | (R8 & M8 & K8 & X8)
        | (~R8 & ~X8)
        | (~M8 & ~X8)
        | (~K8 & ~X8)
    );
    assign Q8 = (WEN) ? Q8_v : 1'bz;
    wire Q9_v = ~(1'b0
        | (R9 & M9 & K9 & X9)
        | (~R9 & ~X9)
        | (~M9 & ~X9)
        | (~K9 & ~X9)
    );
    assign Q9 = (WEN) ? Q9_v : 1'bz;
    wire Q10_v = ~(1'b0
        | (R10 & M10 & K10 & X10)
        | (~R10 & ~X10)
        | (~M10 & ~X10)
        | (~K10 & ~X10)
    );
    assign Q10 = (WEN) ? Q10_v : 1'bz;
    wire Q11_v = ~(1'b0
        | (R11 & M11 & K11 & X11)
        | (~R11 & ~X11)
        | (~M11 & ~X11)
        | (~K11 & ~X11)
    );
    assign Q11 = (WEN) ? Q11_v : 1'bz;
endmodule

// ANX3（PAL20L8A）  bit 12–15
module pal_anx3 (
    input  wire R12,  // ピン 1、入力
    input  wire R13,  // ピン 2、入力
    input  wire R14,  // ピン 3、入力
    input  wire R15,  // ピン 4、入力
    input  wire M12,  // ピン 5、入力
    input  wire M13,  // ピン 6、入力
    input  wire M14,  // ピン 7、入力
    input  wire M15,  // ピン 8、入力
    input  wire K12,  // ピン 9、入力
    input  wire K13,  // ピン 10、入力
    input  wire K14,  // ピン 11、入力
    input  wire K15,  // ピン 13、入力
    input  wire X12,  // ピン 14、入力
    output wire Q12,  // ピン 15、組合せの出力
    output wire Q13,  // ピン 16、組合せの出力
    input  wire X13,  // ピン 17、入力
    input  wire X14,  // ピン 18、入力
    input  wire X15,  // ピン 19、入力
    input  wire WEN,  // ピン 20、入力
    output wire Q14,  // ピン 21、組合せの出力
    output wire Q15   // ピン 22、組合せの出力
);
    wire Q12_v = ~(1'b0
        | (R12 & M12 & K12 & X12)
        | (~R12 & ~X12)
        | (~M12 & ~X12)
        | (~K12 & ~X12)
    );
    assign Q12 = (WEN) ? Q12_v : 1'bz;
    wire Q13_v = ~(1'b0
        | (R13 & M13 & K13 & X13)
        | (~R13 & ~X13)
        | (~M13 & ~X13)
        | (~K13 & ~X13)
    );
    assign Q13 = (WEN) ? Q13_v : 1'bz;
    wire Q14_v = ~(1'b0
        | (R14 & M14 & K14 & X14)
        | (~R14 & ~X14)
        | (~M14 & ~X14)
        | (~K14 & ~X14)
    );
    assign Q14 = (WEN) ? Q14_v : 1'bz;
    wire Q15_v = ~(1'b0
        | (R15 & M15 & K15 & X15)
        | (~R15 & ~X15)
        | (~M15 & ~X15)
        | (~K15 & ~X15)
    );
    assign Q15 = (WEN) ? Q15_v : 1'bz;
endmodule

// AFC0（PAL20R6A）  SCLK で A ファイルの番地を登録する（SEQ と同じ入力：ELG の AC2–AC0、CST の CK1・CK0、次の ACH ＝ DBCH）。語の bit 3–1（AA3N–AA1N、負の論理のまま 74S189 へ）、語の bit 0 の読みの側（AR0N）と書きの側（AW0N。74S157 の U64 が PH1 で、読み（q0〜q1）と書き（q2〜q3）を選んで AA0N にする）、書込みのある操作（AWN。TIM の AWQN へ）。CIN は加算器の桁上げの入力
module pal_afc0 #(
    parameter INIT_AA3N = 1'b1,
    parameter INIT_AA2N = 1'b1,
    parameter INIT_AA1N = 1'b1,
    parameter INIT_AR0N = 1'b1,
    parameter INIT_AW0N = 1'b1,
    parameter INIT_AWN = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の SCLK はこの縁と ce に直した）
    input  wire ce,     // この縁で SCLK が立ち上がる
    input  wire AC2N,   // ピン 2、入力
    input  wire AC1N,   // ピン 3、入力
    input  wire AC0N,   // ピン 4、入力
    input  wire CK1N,   // ピン 5、入力
    input  wire CK0N,   // ピン 6、入力
    input  wire DBCHN,  // ピン 7、入力
    input  wire HCH,    // ピン 8、入力
    input  wire HA3,    // ピン 9、入力
    input  wire HA2,    // ピン 10、入力
    input  wire HRW,    // ピン 11、入力
    output wire AA3N,   // ピン 16、登録出力
    output wire AA2N,   // ピン 17、登録出力
    output wire AA1N,   // ピン 18、登録出力
    output wire AR0N,   // ピン 19、登録出力
    output wire AW0N,   // ピン 20、登録出力
    output wire AWN,    // ピン 21、登録出力
    output wire CIN     // ピン 22、組合せの出力
);
    assign CIN = ~(1'b0
        | (~AR0N)
        | (~AA2N)
    );
    reg AA3N_q = INIT_AA3N;
    reg AA2N_q = INIT_AA2N;
    reg AA1N_q = INIT_AA1N;
    reg AR0N_q = INIT_AR0N;
    reg AW0N_q = INIT_AW0N;
    reg AWN_q = INIT_AWN;
    always @(posedge clk)
        if (ce) begin
            AA3N_q <= ~(1'b0
                | (~AC2N & ~DBCHN)
                | (~AC1N & ~DBCHN)
                | (AC2N & AC1N & HCH)
            );
            AA2N_q <= ~(1'b0
                | (~AC2N & ~CK1N)
                | (~AC2N & AC0N)
                | (AC2N & AC1N & HA3 & HA2)
            );
            AA1N_q <= ~(1'b0
                | (~AC1N & ~AC0N)
                | (~AC2N & ~AC0N & ~CK0N)
                | (AC2N & AC1N & ~HA2)
            );
            AR0N_q <= ~(1'b0
                | (AC0N)
                | (AC2N)
            );
            AW0N_q <= ~(1'b0
                | (~AC2N)
                | (~AC1N)
            );
            AWN_q <= ~(1'b0
                | (~AC2N)
                | (~AC1N)
                | (~AC0N & ~HRW)
            );
        end
    assign AA3N = AA3N_q;
    assign AA2N = AA2N_q;
    assign AA1N = AA1N_q;
    assign AR0N = AR0N_q;
    assign AW0N = AW0N_q;
    assign AWN = AWN_q;
endmodule

// AFC1（PAL16R8A）  SCLK で B ファイルの読出し（BEN、番地 BA1・BA0）、A ファイルへのデータ（SLOE：和のラッチ、HWOE：CPU の書込み）、PS・PD・U7–U8 の取込み（PSC、PDC、HRC）を登録する。入力は AFC0 と同じ
module pal_afc1 #(
    parameter INIT_BENN = 1'b1,
    parameter INIT_BA1 = 1'b1,
    parameter INIT_BA0 = 1'b1,
    parameter INIT_SLOEN = 1'b1,
    parameter INIT_HWOEN = 1'b1,
    parameter INIT_PSCN = 1'b1,
    parameter INIT_PDCN = 1'b1,
    parameter INIT_HRCN = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の SCLK はこの縁と ce に直した）
    input  wire ce,     // この縁で SCLK が立ち上がる
    input  wire AC2N,   // ピン 2、入力
    input  wire AC1N,   // ピン 3、入力
    input  wire AC0N,   // ピン 4、入力
    input  wire DBCHN,  // ピン 5、入力
    input  wire HRW,    // ピン 6、入力
    output wire BENN,   // ピン 12、登録出力
    output wire BA1,    // ピン 13、登録出力
    output wire BA0,    // ピン 14、登録出力
    output wire SLOEN,  // ピン 15、登録出力
    output wire HWOEN,  // ピン 16、登録出力
    output wire PSCN,   // ピン 17、登録出力
    output wire PDCN,   // ピン 18、登録出力
    output wire HRCN    // ピン 19、登録出力
);
    reg BENN_q = INIT_BENN;
    reg BA1_q = INIT_BA1;
    reg BA0_q = INIT_BA0;
    reg SLOEN_q = INIT_SLOEN;
    reg HWOEN_q = INIT_HWOEN;
    reg PSCN_q = INIT_PSCN;
    reg PDCN_q = INIT_PDCN;
    reg HRCN_q = INIT_HRCN;
    always @(posedge clk)
        if (ce) begin
            BENN_q <= ~(1'b0
                | (AC2N & ~AC1N)
            );
            BA1_q <= ~(1'b0
                | (DBCHN)
            );
            BA0_q <= ~(1'b0
                | (AC0N)
            );
            SLOEN_q <= ~(1'b0
                | (~AC2N)
                | (~AC1N)
            );
            HWOEN_q <= ~(1'b0
                | (AC2N & AC1N & ~AC0N & ~HRW)
            );
            PSCN_q <= ~(1'b0
                | (AC2N & ~AC1N & AC0N)
            );
            PDCN_q <= ~(1'b0
                | (AC2N & ~AC1N & ~AC0N)
            );
            HRCN_q <= ~(1'b0
                | (AC2N & AC1N & ~AC0N & HRW)
            );
        end
    assign BENN = BENN_q;
    assign BA1 = BA1_q;
    assign BA0 = BA0_q;
    assign SLOEN = SLOEN_q;
    assign HWOEN = HWOEN_q;
    assign PSCN = PSCN_q;
    assign PDCN = PDCN_q;
    assign HRCN = HRCN_q;
endmodule

// RDY（PAL20R4A）  MCLK で取り込む。入力 S3–S0、D3–D0（判断バス）、RDY1、RDY2、OR4、OR10、IR3、IR5、XRDY。READY は両方の準備（今の値）
module pal_rdy #(
    parameter INIT_SRDY = 1'b1,
    parameter INIT_DRDY = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の MCLK はこの縁と ce に直した）
    input  wire ce,     // この縁で MCLK が立ち上がる
    input  wire S0,     // ピン 2、入力
    input  wire S1,     // ピン 3、入力
    input  wire S2,     // ピン 4、入力
    input  wire S3,     // ピン 5、入力
    input  wire D0,     // ピン 6、入力
    input  wire D1,     // ピン 7、入力
    input  wire D2,     // ピン 8、入力
    input  wire D3,     // ピン 9、入力
    input  wire RDY1,   // ピン 10、入力
    input  wire RDY2,   // ピン 11、入力
    input  wire OR4,    // ピン 14、入力
    input  wire OR10,   // ピン 15、入力
    input  wire IR3,    // ピン 16、入力
    output wire SRDY,   // ピン 17、登録出力
    output wire DRDY,   // ピン 18、登録出力
    input  wire IR5,    // ピン 21、入力
    output wire READY,  // ピン 22、組合せの出力
    input  wire XRDY    // ピン 23、入力
);
    assign READY = ~(1'b0
        | (~SRDY)
        | (~DRDY)
    );
    reg SRDY_q = INIT_SRDY;
    reg DRDY_q = INIT_DRDY;
    always @(posedge clk)
        if (ce) begin
            SRDY_q <= ~(1'b0
                | (~S3 & ~S2 & ~S1 & S0 & ~RDY1)
                | (~S3 & ~S2 & S1 & ~S0 & ~RDY2)
                | (~S3 & S2 & ~S1 & ~S0 & ~OR4)
                | (S3 & ~S2 & S1 & ~S0 & ~OR10)
                | (S3 & ~S2 & S1 & S0 & ~XRDY)
                | (S3 & S2 & ~XRDY)
            );
            DRDY_q <= ~(1'b0
                | (~D3 & ~D2 & ~D1 & D0 & ~RDY1)
                | (~D3 & ~D2 & D1 & ~D0 & ~RDY2)
                | (~D3 & ~D2 & D1 & D0 & ~IR3)
                | (~D3 & D2 & ~D1 & D0 & ~IR5)
                | (D3 & ~D2 & D1 & D0 & ~XRDY)
                | (D3 & D2 & ~XRDY)
            );
        end
    assign SRDY = SRDY_q;
    assign DRDY = DRDY_q;
endmodule

// CST（PAL20L8A）  候補の状態。CHS の段階と、START・STOP の要求の FF から、判断バスのチャネル（DBCH）ともう一方の状態を出す。出力は負の論理
module pal_cst (
    input  wire P2N0,    // ピン 1、入力
    input  wire P1N0,    // ピン 2、入力
    input  wire P0N0,    // ピン 3、入力
    input  wire P2N1,    // ピン 4、入力
    input  wire P1N1,    // ピン 5、入力
    input  wire P0N1,    // ピン 6、入力
    input  wire STRQ0,   // ピン 7、入力
    input  wire STRQ1,   // ピン 8、入力
    input  wire STPQ0,   // ピン 9、入力
    input  wire STPQ1,   // ピン 10、入力
    input  wire DBCHN,   // ピン 11、入力
    input  wire ARMXN0,  // ピン 13、入力
    input  wire ARMXN1,  // ピン 14、入力
    output wire CRUNN,   // ピン 15、組合せの出力
    output wire CRAN,    // ピン 16、組合せの出力
    output wire CRLDN,   // ピン 17、組合せの出力
    output wire CARMN,   // ピン 18、組合せの出力
    output wire CK1N,    // ピン 19、組合せの出力
    output wire CK0N,    // ピン 20、組合せの出力
    output wire ORLDN,   // ピン 21、組合せの出力
    output wire ORUNN    // ピン 22、組合せの出力
);
    assign CRUNN = ~(1'b0
        | (DBCHN & ~P1N0 & ~P0N0 & ~STPQ0)
        | (~DBCHN & ~P1N1 & ~P0N1 & ~STPQ1)
    );
    assign CRAN = ~(1'b0
        | (DBCHN & ~P2N0 & ~P1N0 & ~P0N0 & ~STPQ0)
        | (~DBCHN & ~P2N1 & ~P1N1 & ~P0N1 & ~STPQ1)
    );
    assign CRLDN = ~(1'b0
        | (DBCHN & ~P2N0 & P1N0 & ~STPQ0)
        | (DBCHN & ~P2N0 & P0N0 & ~STPQ0)
        | (DBCHN & STRQ0 & ~STPQ0)
        | (~DBCHN & ~P2N1 & P1N1 & ~STPQ1)
        | (~DBCHN & ~P2N1 & P0N1 & ~STPQ1)
        | (~DBCHN & STRQ1 & ~STPQ1)
    );
    assign CARMN = ~(1'b0
        | (DBCHN & ~ARMXN0)
        | (~DBCHN & ~ARMXN1)
    );
    assign CK1N = ~(1'b0
        | (DBCHN & ~P1N0)
        | (~DBCHN & ~P1N1)
    );
    assign CK0N = ~(1'b0
        | (DBCHN & ~P0N0)
        | (~DBCHN & ~P0N1)
    );
    assign ORLDN = ~(1'b0
        | (~DBCHN & ~P2N0 & P1N0 & ~STPQ0)
        | (~DBCHN & ~P2N0 & P0N0 & ~STPQ0)
        | (~DBCHN & STRQ0 & ~STPQ0)
        | (DBCHN & ~P2N1 & P1N1 & ~STPQ1)
        | (DBCHN & ~P2N1 & P0N1 & ~STPQ1)
        | (DBCHN & STRQ1 & ~STPQ1)
    );
    assign ORUNN = ~(1'b0
        | (~DBCHN & ~P1N0 & ~P0N0 & ~STPQ0)
        | (DBCHN & ~P1N1 & ~P0N1 & ~STPQ1)
    );
endmodule

// ELG（PAL20L8A）  このスロットの頭の判断：A ファイルの操作の種類（AC2–AC0）、新しい要素（GR）、書込み（GW）、要素が残るか（KEEP）、STALL の評価（STV、STL）。出力は負の論理
module pal_elg (
    input  wire INFN,   // ピン 1、入力
    input  wire Q1N,    // ピン 2、入力
    input  wire EPCN,   // ピン 3、入力
    input  wire CRUNN,  // ピン 4、入力
    input  wire CRAN,   // ピン 5、入力
    input  wire CRLDN,  // ピン 6、入力
    input  wire CARMN,  // ピン 7、入力
    input  wire READY,  // ピン 8、入力
    input  wire GOKS,   // ピン 9、入力
    input  wire ADDRS,  // ピン 10、入力
    input  wire SOKD,   // ピン 11、入力
    input  wire CD,     // ピン 13、入力
    input  wire HREQN,  // ピン 14、入力
    output wire GRN,    // ピン 15、組合せの出力
    output wire AC2N,   // ピン 16、組合せの出力
    output wire AC1N,   // ピン 17、組合せの出力
    output wire AC0N,   // ピン 18、組合せの出力
    output wire GWN,    // ピン 19、組合せの出力
    output wire KEEPN,  // ピン 20、組合せの出力
    output wire STVN,   // ピン 21、組合せの出力
    output wire STLN,   // ピン 22、組合せの出力
    input  wire ADDRD   // ピン 23、入力
);
    assign GRN = ~(1'b0
        | (INFN & CD & ~CRAN & ~CARMN & READY & GOKS & HREQN)
    );
    assign AC2N = ~(1'b0
        | (INFN & CD & ~CRAN & ~CARMN & READY & GOKS & HREQN & ~ADDRS)
        | (~INFN & ~CRUNN & Q1N & CD & SOKD & ~ADDRD & ~EPCN & HREQN)
        | (~INFN & ~CRUNN & ~Q1N & HREQN)
        | (~CRLDN & CD & HREQN)
    );
    assign AC1N = ~(1'b0
        | (INFN & CD & ~CRAN & ~CARMN & READY & GOKS & HREQN & ADDRS)
        | (~INFN & ~CRUNN & Q1N & CD & SOKD & ADDRD & HREQN)
    );
    assign AC0N = ~(1'b0
        | (~HREQN)
        | (~INFN & ~CRUNN & Q1N & CD & SOKD & ADDRD)
        | (CD & ~CRLDN)
    );
    assign GWN = ~(1'b0
        | (~INFN & ~CRUNN & Q1N & CD & SOKD & ~ADDRD & EPCN)
        | (~INFN & ~CRUNN & Q1N & CD & SOKD & HREQN)
    );
    assign KEEPN = ~(1'b0
        | (INFN & CD & ~CRAN & ~CARMN & READY & GOKS & HREQN)
        | (~INFN & ~CRUNN & ~Q1N & ~HREQN)
        | (~INFN & ~CRUNN & Q1N & ~CD)
        | (~INFN & ~CRUNN & Q1N & ~SOKD)
        | (~INFN & ~CRUNN & Q1N & ADDRD & ~HREQN)
        | (~INFN & ~CRUNN & Q1N & ~EPCN & ~HREQN)
        | (~INFN & ~CRUNN & Q1N & ~EPCN & ADDRD & HREQN)
    );
    assign STVN = ~(1'b0
        | (INFN & CD & ~CRAN)
    );
    assign STLN = ~(1'b0
        | (~CARMN & ~READY)
    );
endmodule

// SEQ（PAL20R8A）  SCLK で判断を登録する：次の候補（DBCH）、判断のチャネル（ACH）、A ファイルの操作（AOP2–AOP0）、決めたアクセス（ACCR、ACCW）。出力は負の論理
module pal_seq #(
    parameter INIT_DBCHN = 1'b1,
    parameter INIT_ACHN = 1'b1,
    parameter INIT_AOP2N = 1'b1,
    parameter INIT_AOP1N = 1'b1,
    parameter INIT_AOP0N = 1'b1,
    parameter INIT_ACCRN = 1'b1,
    parameter INIT_ACCWN = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の SCLK はこの縁と ce に直した）
    input  wire ce,     // この縁で SCLK が立ち上がる
    input  wire AC2N,   // ピン 2、入力
    input  wire AC1N,   // ピン 3、入力
    input  wire AC0N,   // ピン 4、入力
    input  wire GRN,    // ピン 5、入力
    input  wire GWN,    // ピン 6、入力
    input  wire KEEPN,  // ピン 7、入力
    input  wire CK1N,   // ピン 8、入力
    input  wire CK0N,   // ピン 9、入力
    input  wire CRLDN,  // ピン 10、入力
    input  wire ORLDN,  // ピン 11、入力
    input  wire ORUNN,  // ピン 14、入力
    output wire DBCHN,  // ピン 15、登録出力
    output wire ACHN,   // ピン 16、登録出力
    output wire AOP2N,  // ピン 17、登録出力
    output wire AOP1N,  // ピン 18、登録出力
    output wire AOP0N,  // ピン 19、登録出力
    output wire ACCRN,  // ピン 20、登録出力
    output wire ACCWN,  // ピン 21、登録出力
    input  wire HOLD    // ピン 23、入力
);
    reg DBCHN_q = INIT_DBCHN;
    reg ACHN_q = INIT_ACHN;
    reg AOP2N_q = INIT_AOP2N;
    reg AOP1N_q = INIT_AOP1N;
    reg AOP0N_q = INIT_AOP0N;
    reg ACCRN_q = INIT_ACCRN;
    reg ACCWN_q = INIT_ACCWN;
    always @(posedge clk)
        if (ce) begin
            DBCHN_q <= ~(1'b0
                | (~DBCHN & ~KEEPN)
                | (~DBCHN & ~CRLDN)
                | (~DBCHN & ORLDN & HOLD)
                | (~DBCHN & ORLDN & ORUNN)
                | (DBCHN & KEEPN & CRLDN & ~ORLDN)
                | (DBCHN & KEEPN & CRLDN & ~HOLD & ~ORUNN)
            );
            ACHN_q <= ~(1'b0
                | (~DBCHN)
            );
            AOP2N_q <= ~(1'b0
                | (~AC2N)
            );
            AOP1N_q <= ~(1'b0
                | (~AC1N)
                | (~AC2N & AC1N & ~AC0N & ~CK0N)
                | (~AC2N & AC1N & ~AC0N & ~CK1N)
            );
            AOP0N_q <= ~(1'b0
                | (~AC0N & AC2N)
                | (~AC0N & ~AC1N)
                | (~AC0N & CK0N)
            );
            ACCRN_q <= ~(1'b0
                | (~GRN)
            );
            ACCWN_q <= ~(1'b0
                | (~GWN)
            );
        end
    assign DBCHN = DBCHN_q;
    assign ACHN = ACHN_q;
    assign AOP2N = AOP2N_q;
    assign AOP1N = AOP1N_q;
    assign AOP0N = AOP0N_q;
    assign ACCRN = ACCRN_q;
    assign ACCWN = ACCWN_q;
endmodule

// ELS（PAL20R8A）  LCLK で要素の状態を登録する：動いている要素（INF、段階 Q1・Q0、COUNT の更新の待ち EPC、最後 ELAST）と、書込みの残り（TL、TCH、TLAST）。出力は負の論理
module pal_els #(
    parameter INIT_INFN = 1'b1,
    parameter INIT_Q1N = 1'b1,
    parameter INIT_Q0N = 1'b1,
    parameter INIT_EPCN = 1'b1,
    parameter INIT_ELASTN = 1'b1,
    parameter INIT_TLN = 1'b1,
    parameter INIT_TCHN = 1'b1,
    parameter INIT_TLASTN = 1'b1
) (
    input  wire clk,     // 16 MHz（ピン 1 の LCLK はこの縁と ce に直した）
    input  wire ce,      // この縁で LCLK が立ち上がる
    input  wire ACCRN,   // ピン 2、入力
    input  wire ACCWN,   // ピン 3、入力
    input  wire AOP2N,   // ピン 4、入力
    input  wire AOP1N,   // ピン 5、入力
    input  wire CY,      // ピン 6、入力
    input  wire DNR,     // ピン 7、入力
    input  wire DNW,     // ピン 8、入力
    input  wire ACHN,    // ピン 9、入力
    input  wire KEN,     // ピン 10、入力
    input  wire KTN,     // ピン 11、入力
    output wire INFN,    // ピン 15、登録出力
    output wire Q1N,     // ピン 16、登録出力
    output wire Q0N,     // ピン 17、登録出力
    output wire EPCN,    // ピン 18、登録出力
    output wire ELASTN,  // ピン 19、登録出力
    output wire TLN,     // ピン 20、登録出力
    output wire TCHN,    // ピン 21、登録出力
    output wire TLASTN   // ピン 22、登録出力
);
    reg INFN_q = INIT_INFN;
    reg Q1N_q = INIT_Q1N;
    reg Q0N_q = INIT_Q0N;
    reg EPCN_q = INIT_EPCN;
    reg ELASTN_q = INIT_ELASTN;
    reg TLN_q = INIT_TLN;
    reg TCHN_q = INIT_TCHN;
    reg TLASTN_q = INIT_TLASTN;
    always @(posedge clk)
        if (ce) begin
            INFN_q <= ~(1'b0
                | (KEN & ~ACCRN)
                | (KEN & ~INFN & ACCWN & Q1N)
                | (KEN & ~INFN & ACCWN & AOP2N)
                | (KEN & ~ACCWN & ~EPCN & ~AOP1N)
            );
            Q1N_q <= ~(1'b0
                | (~ACCWN & ~EPCN & ~AOP1N)
                | (~INFN & ~Q1N & AOP2N)
            );
            Q0N_q <= ~(1'b0
                | (~INFN & Q1N & ACCWN & ~Q0N)
                | (~INFN & Q1N & ACCWN & DNR)
                | (~INFN & ~Q1N & AOP2N & ~Q0N)
                | (~INFN & ~Q1N & AOP2N & DNW)
            );
            EPCN_q <= ~(1'b0
                | (~ACCRN & ~AOP1N)
                | (ACCRN & ~EPCN)
            );
            ELASTN_q <= ~(1'b0
                | (~ACCRN & AOP1N & ~CY)
                | (ACCRN & ~ELASTN)
            );
            TLN_q <= ~(1'b0
                | (~TLN & ~DNW & KTN)
                | (KEN & ~ACCWN & EPCN)
                | (KEN & ~ACCWN & AOP1N)
                | (KEN & ~INFN & ~Q1N & ~AOP2N & Q0N & ~DNW)
            );
            TCHN_q <= ~(1'b0
                | (~ACCWN & ~ACHN)
                | (~INFN & ~Q1N & ~AOP2N & ~ACHN)
                | (ACCWN & INFN & ~TCHN)
                | (ACCWN & Q1N & ~TCHN)
                | (ACCWN & AOP2N & ~TCHN)
            );
            TLASTN_q <= ~(1'b0
                | (~ACCWN & ~EPCN & AOP1N & ~CY)
                | (~ACCWN & EPCN & ~ELASTN)
                | (~INFN & ~Q1N & ~AOP2N & ~CY)
                | (ACCWN & INFN & ~TLASTN)
                | (ACCWN & Q1N & ~TLASTN)
                | (ACCWN & AOP2N & ~TLASTN)
            );
        end
    assign INFN = INFN_q;
    assign Q1N = Q1N_q;
    assign Q0N = Q0N_q;
    assign EPCN = EPCN_q;
    assign ELASTN = ELASTN_q;
    assign TLN = TLN_q;
    assign TCHN = TCHN_q;
    assign TLASTN = TLASTN_q;
endmodule

// EVT（PAL20L8A）  このスロットのチャネルの出来事：止める（KIL）、ERROR で止める（ER）、ブロックの終わり（BLK）、要素と書込みの残りのチャネルが止まる（KE、KT）。出力は負の論理
module pal_evt (
    input  wire STPQ0,   // ピン 1、入力
    input  wire STPQ1,   // ピン 2、入力
    input  wire ERRKN,   // ピン 3、入力
    input  wire OPCH,    // ピン 4、入力
    input  wire TLN,     // ピン 5、入力
    input  wire TCHN,    // ピン 6、入力
    input  wire TLASTN,  // ピン 7、入力
    input  wire DNW,     // ピン 8、入力
    input  wire INFN,    // ピン 9、入力
    input  wire Q1N,     // ピン 10、入力
    input  wire Q0N,     // ピン 11、入力
    input  wire AOP2N,   // ピン 13、入力
    input  wire CY,      // ピン 14、入力
    output wire ERN0,    // ピン 15、組合せの出力
    output wire KILN0,   // ピン 16、組合せの出力
    output wire KILN1,   // ピン 17、組合せの出力
    output wire KEN,     // ピン 18、組合せの出力
    output wire KTN,     // ピン 19、組合せの出力
    output wire BLKN0,   // ピン 20、組合せの出力
    output wire BLKN1,   // ピン 21、組合せの出力
    output wire ERN1,    // ピン 22、組合せの出力
    input  wire ACHN     // ピン 23、入力
);
    assign ERN0 = ~(1'b0
        | (~ERRKN & ~OPCH)
    );
    assign KILN0 = ~(1'b0
        | (STPQ0)
        | (~ERRKN & ~OPCH)
    );
    assign KILN1 = ~(1'b0
        | (STPQ1)
        | (~ERRKN & OPCH)
    );
    assign ERN1 = ~(1'b0
        | (~ERRKN & OPCH)
    );
    assign KEN = ~(1'b0
        | (ACHN & ~KILN0)
        | (~ACHN & ~KILN1)
    );
    assign KTN = ~(1'b0
        | (TCHN & ~KILN0)
        | (~TCHN & ~KILN1)
    );
    assign BLKN0 = ~(1'b0
        | (KILN0 & ~TLN & DNW & ~TLASTN & TCHN)
        | (KILN0 & ~INFN & ~Q1N & ~AOP2N & ~CY & ~Q0N & ACHN)
        | (KILN0 & ~INFN & ~Q1N & ~AOP2N & ~CY & DNW & ACHN)
    );
    assign BLKN1 = ~(1'b0
        | (KILN1 & ~TLN & DNW & ~TLASTN & ~TCHN)
        | (KILN1 & ~INFN & ~Q1N & ~AOP2N & ~CY & ~Q0N & ~ACHN)
        | (KILN1 & ~INFN & ~Q1N & ~AOP2N & ~CY & DNW & ~ACHN)
    );
endmodule

// ADC（PAL16L8A-2）  AOP と ACH をチャネルごとの信号に直す：再設定（RLD）、COUNT の更新（CNT）、EACH の要素の始め（STE）、STALL の評価（SV）。出力は負の論理
module pal_adc (
    input  wire AOP2N,  // ピン 1、入力
    input  wire AOP1N,  // ピン 2、入力
    input  wire AOP0N,  // ピン 3、入力
    input  wire ACHN,   // ピン 4、入力
    input  wire ACCRN,  // ピン 5、入力
    input  wire STVN,   // ピン 6、入力
    input  wire EACH0,  // ピン 7、入力
    input  wire EACH1,  // ピン 8、入力
    input  wire IMM0,   // ピン 9、入力
    input  wire IMM1,   // ピン 11、入力
    output wire RLDN0,  // ピン 12、組合せの出力
    output wire RLDN1,  // ピン 13、組合せの出力
    output wire CNTN0,  // ピン 14、組合せの出力
    output wire CNTN1,  // ピン 15、組合せの出力
    output wire STEN0,  // ピン 16、組合せの出力
    output wire STEN1,  // ピン 17、組合せの出力
    output wire SVN0,   // ピン 18、組合せの出力
    output wire SVN1    // ピン 19、組合せの出力
);
    assign RLDN0 = ~(1'b0
        | (~AOP2N & ~AOP1N & ACHN)
        | (~AOP2N & ~AOP0N & ACHN)
    );
    assign RLDN1 = ~(1'b0
        | (~AOP2N & ~AOP1N & ~ACHN)
        | (~AOP2N & ~AOP0N & ~ACHN)
    );
    assign CNTN0 = ~(1'b0
        | (~AOP2N & AOP1N & AOP0N & ACHN)
    );
    assign CNTN1 = ~(1'b0
        | (~AOP2N & AOP1N & AOP0N & ~ACHN)
    );
    assign STEN0 = ~(1'b0
        | (~ACCRN & ACHN & EACH0 & ~IMM0)
    );
    assign STEN1 = ~(1'b0
        | (~ACCRN & ~ACHN & EACH1 & ~IMM1)
    );
    assign SVN0 = ~(1'b0
        | (~STVN & ACHN)
    );
    assign SVN1 = ~(1'b0
        | (~STVN & ~ACHN)
    );
endmodule

// CHS（PAL20R6A）  LCLK でチャネルの段階（P2–P0：止まっている 000、再設定 100・101・110、動作 111、最後と分かった動作 011）、START の検査（OK）、DONE、ERROR を登録する。CHS0・CHS1 は同じ式。NBSYX・NRUN0 は次の段階の、ブロックの終わり（BLK）を除いた部分：次が止まっていない ＝ NBSYX ∨ NRUN0∧¬BLK、次が動作 ＝ NRUN0∧¬BLK（STS で合わせる）
module pal_chs #(
    parameter INIT_P2N = 1'b1,
    parameter INIT_P1N = 1'b1,
    parameter INIT_P0N = 1'b1,
    parameter INIT_OKN = 1'b1,
    parameter INIT_DONEN = 1'b1,
    parameter INIT_ERRN = 1'b1
) (
    input  wire clk,     // 16 MHz（ピン 1 の LCLK はこの縁と ce に直した）
    input  wire ce,      // この縁で LCLK が立ち上がる
    input  wire RLDN,    // ピン 2、入力
    input  wire CNTN,    // ピン 3、入力
    input  wire CY,      // ピン 4、入力
    input  wire OKS,     // ピン 5、入力
    input  wire BLKN,    // ピン 6、入力
    input  wire KILN,    // ピン 7、入力
    input  wire ERN,     // ピン 8、入力
    input  wire STRQ,    // ピン 9、入力
    input  wire LOOP,    // ピン 10、入力
    input  wire WDQ,     // ピン 11、入力
    input  wire WEQ,     // ピン 14、入力
    output wire NBSYXN,  // ピン 15、組合せの出力
    output wire P2N,     // ピン 16、登録出力
    output wire P1N,     // ピン 17、登録出力
    output wire P0N,     // ピン 18、登録出力
    output wire OKN,     // ピン 19、登録出力
    output wire DONEN,   // ピン 20、登録出力
    output wire ERRN,    // ピン 21、登録出力
    output wire NRUN0N   // ピン 22、組合せの出力
);
    assign NBSYXN = ~(1'b0
        | (KILN & ~P2N & P1N)
        | (KILN & STRQ)
        | (KILN & ~RLDN & ~P2N & ~P1N & P0N & ~OKN & LOOP)
        | (KILN & RLDN & ~P2N & P0N)
        | (KILN & RLDN & ~P1N & ~P0N & LOOP)
    );
    assign NRUN0N = ~(1'b0
        | (KILN & ~RLDN & ~P2N & ~P1N & P0N & ~OKN & CY)
        | (KILN & RLDN & ~P1N & ~P0N)
    );
    reg P2N_q = INIT_P2N;
    reg P1N_q = INIT_P1N;
    reg P0N_q = INIT_P0N;
    reg OKN_q = INIT_OKN;
    reg DONEN_q = INIT_DONEN;
    reg ERRN_q = INIT_ERRN;
    always @(posedge clk)
        if (ce) begin
            P2N_q <= ~(1'b0
                | (KILN & ~P2N & P1N)
                | (KILN & STRQ)
                | (KILN & ~RLDN & ~P2N & ~P1N & P0N & ~OKN & CY)
                | (KILN & ~RLDN & ~P2N & ~P1N & P0N & ~OKN & LOOP)
                | (KILN & ~BLKN & LOOP)
                | (KILN & RLDN & ~P2N & P0N)
                | (KILN & RLDN & BLKN & ~P2N & CNTN)
                | (KILN & RLDN & BLKN & ~P2N & CY)
            );
            P1N_q <= ~(1'b0
                | (KILN & ~RLDN & ~P2N & P1N & ~P0N)
                | (KILN & ~RLDN & ~P2N & ~P1N & P0N & ~OKN & CY)
                | (KILN & RLDN & BLKN & ~P1N)
            );
            P0N_q <= ~(1'b0
                | (KILN & ~RLDN & ~P2N & P1N & P0N)
                | (KILN & ~RLDN & STRQ)
                | (KILN & ~RLDN & ~P2N & ~P1N & P0N & ~OKN & CY)
                | (KILN & RLDN & BLKN & ~P0N)
            );
            OKN_q <= ~(1'b0
                | (~RLDN & ~P2N & P1N & P0N & OKS)
                | (~RLDN & STRQ & OKS)
                | (~RLDN & ~P2N & P1N & ~P0N & ~OKN & OKS)
                | (RLDN & ~OKN)
                | (~P1N & ~OKN)
            );
            DONEN_q <= ~(1'b0
                | (~DONEN & ~WDQ)
                | (~RLDN & ~P2N & ~P1N & P0N & ~OKN & ~CY)
                | (~BLKN)
            );
            ERRN_q <= ~(1'b0
                | (~ERRN & ~WEQ)
                | (~RLDN & ~P2N & ~P1N & P0N & OKN)
                | (~ERN)
            );
        end
    assign P2N = P2N_q;
    assign P1N = P1N_q;
    assign P0N = P0N_q;
    assign OKN = OKN_q;
    assign DONEN = DONEN_q;
    assign ERRN = ERRN_q;
endmodule

// STS（PAL20R6A）  LCLK でトリガの同期化の 2 段目（SYN2）と立上り（RISE）、許可（ARM）、保留（PEND）、MISS、STALL を登録する。STS0・STS1 は同じ式。次が動作（NRUN0∧¬BLK）と次が止まっていない（NBSYX ∨ NRUN0∧¬BLK）は CHS の NBSYX・NRUN0 と EVT の BLK から（BLK から CHS を通さない）。ARMX・WAIT は今の値
module pal_sts #(
    parameter INIT_SYN2N = 1'b1,
    parameter INIT_RISEN = 1'b1,
    parameter INIT_ARMN = 1'b1,
    parameter INIT_PENDN = 1'b1,
    parameter INIT_MISSN = 1'b1,
    parameter INIT_STALN = 1'b1
) (
    input  wire clk,     // 16 MHz（ピン 1 の LCLK はこの縁と ce に直した）
    input  wire ce,      // この縁で LCLK が立ち上がる
    input  wire S1Q,     // ピン 2、入力
    input  wire NBSYXN,  // ピン 3、入力
    input  wire NRUN0N,  // ピン 4、入力
    input  wire STRQ,    // ピン 5、入力
    input  wire STEN,    // ピン 6、入力
    input  wire WMQ,     // ピン 7、入力
    input  wire IMM,     // ピン 8、入力
    input  wire SVN,     // ピン 9、入力
    input  wire STLN,    // ピン 10、入力
    input  wire P1N,     // ピン 11、入力
    input  wire P0N,     // ピン 14、入力
    output wire ARMXN,   // ピン 15、組合せの出力
    output wire SYN2N,   // ピン 16、登録出力
    output wire RISEN,   // ピン 17、登録出力
    output wire ARMN,    // ピン 18、登録出力
    output wire PENDN,   // ピン 19、登録出力
    output wire MISSN,   // ピン 20、登録出力
    output wire STALN,   // ピン 21、登録出力
    output wire WAITN,   // ピン 22、組合せの出力
    input  wire BLKN     // ピン 23、入力
);
    assign ARMXN = ~(1'b0
        | (IMM)
        | (~ARMN)
    );
    assign WAITN = ~(1'b0
        | (~P1N & ~P0N & ~IMM & ARMN)
    );
    reg SYN2N_q = INIT_SYN2N;
    reg RISEN_q = INIT_RISEN;
    reg ARMN_q = INIT_ARMN;
    reg PENDN_q = INIT_PENDN;
    reg MISSN_q = INIT_MISSN;
    reg STALN_q = INIT_STALN;
    always @(posedge clk)
        if (ce) begin
            SYN2N_q <= ~(1'b0
                | (S1Q)
            );
            RISEN_q <= ~(1'b0
                | (S1Q & SYN2N)
            );
            ARMN_q <= ~(1'b0
                | (~NRUN0N & BLKN & ~ARMN & STEN)
                | (~NRUN0N & BLKN & ~PENDN)
                | (~NRUN0N & BLKN & ~RISEN)
            );
            PENDN_q <= ~(1'b0
                | (~NRUN0N & BLKN & ~PENDN & ~ARMN & STEN)
                | (~NRUN0N & BLKN & ~RISEN & ~ARMN & STEN)
                | (NRUN0N & ~PENDN & ~STRQ)
                | (~BLKN & ~PENDN & ~STRQ)
                | (NRUN0N & ~RISEN & ~NBSYXN)
                | (~BLKN & ~RISEN & ~NBSYXN)
            );
            MISSN_q <= ~(1'b0
                | (~MISSN & ~WMQ)
                | (~RISEN & ~NBSYXN & ~PENDN & ~STRQ)
                | (~RISEN & ~NRUN0N & BLKN & ~PENDN & ~STRQ)
            );
            STALN_q <= ~(1'b0
                | (~NRUN0N & BLKN & ~SVN & ~STLN)
                | (~NRUN0N & BLKN & SVN & ~STALN)
            );
        end
    assign SYN2N = SYN2N_q;
    assign RISEN = RISEN_q;
    assign ARMN = ARMN_q;
    assign PENDN = PENDN_q;
    assign MISSN = MISSN_q;
    assign STALN = STALN_q;
endmodule

// TIM（PAL16R8A）  16 MHz の位相（PH1・PH0：q0〜q3 が 0〜3）、S・X（SX＝1 で今のスロットが S）、SCLK（q0 の縁で立つ）、MCLK・LCLK（q2 の縁で立つ。同じ信号を負荷で分ける）、WPHN（q3 の間 Low：次の 16 MHz の縁が q0）、A ファイルの書込みの相（AWQN：AW のとき q3 の間 Low。74S32 で C16 と OR して /AWE）。RESN で q3・X に戻す
module pal_tim #(
    parameter INIT_PH1 = 1'b1,
    parameter INIT_PH0 = 1'b1,
    parameter INIT_SX = 1'b1,
    parameter INIT_SCLK = 1'b1,
    parameter INIT_MCLK = 1'b1,
    parameter INIT_LCLK = 1'b1,
    parameter INIT_WPHN = 1'b1,
    parameter INIT_AWQN = 1'b1
) (
    input  wire clk,   // 16 MHz（ピン 1 の C16 はこの縁と ce に直した）
    input  wire ce,    // この縁で C16 が立ち上がる
    input  wire RESN,  // ピン 2、入力
    input  wire AWN,   // ピン 3、入力
    output wire PH1,   // ピン 12、登録出力
    output wire PH0,   // ピン 13、登録出力
    output wire SX,    // ピン 14、登録出力
    output wire SCLK,  // ピン 15、登録出力
    output wire MCLK,  // ピン 16、登録出力
    output wire LCLK,  // ピン 17、登録出力
    output wire WPHN,  // ピン 18、登録出力
    output wire AWQN   // ピン 19、登録出力
);
    reg PH1_q = INIT_PH1;
    reg PH0_q = INIT_PH0;
    reg SX_q = INIT_SX;
    reg SCLK_q = INIT_SCLK;
    reg MCLK_q = INIT_MCLK;
    reg LCLK_q = INIT_LCLK;
    reg WPHN_q = INIT_WPHN;
    reg AWQN_q = INIT_AWQN;
    always @(posedge clk)
        if (ce) begin
            PH1_q <= ~(1'b0
                | (RESN & ~PH1 & ~PH0)
                | (RESN & PH1 & PH0)
            );
            PH0_q <= ~(1'b0
                | (RESN & PH0)
            );
            SX_q <= ~(1'b0
                | (~RESN)
                | (PH1 & PH0 & SX)
                | (~PH1 & ~SX)
                | (~PH0 & ~SX)
            );
            SCLK_q <= ~(1'b0
                | (~RESN)
                | (~PH1)
                | (~PH0)
            );
            MCLK_q <= ~(1'b0
                | (~RESN)
                | (PH1)
                | (~PH0)
            );
            LCLK_q <= ~(1'b0
                | (~RESN)
                | (PH1)
                | (~PH0)
            );
            WPHN_q <= ~(1'b0
                | (~RESN)
                | (PH1 & ~PH0)
            );
            AWQN_q <= ~(1'b0
                | (RESN & PH1 & ~PH0 & ~AWN)
            );
        end
    assign PH1 = PH1_q;
    assign PH0 = PH0_q;
    assign SX = SX_q;
    assign SCLK = SCLK_q;
    assign MCLK = MCLK_q;
    assign LCLK = LCLK_q;
    assign WPHN = WPHN_q;
    assign AWQN = AWQN_q;
endmodule

// DPA（PAL16L8A）  判断バスの読出し元（S3–S0）と書込み先（D3–D0）の属性：新しい要素を始めてよい（GOKS：S のスロットの規則と FLAG の待ち）、番地を持つ（ADDRS、ADDRD）、書込み先の S の規則（SOKD）。X は今が X のスロット
module pal_dpa (
    input  wire S0,     // ピン 1、入力
    input  wire S1,     // ピン 2、入力
    input  wire S2,     // ピン 3、入力
    input  wire S3,     // ピン 4、入力
    input  wire D0,     // ピン 5、入力
    input  wire D1,     // ピン 6、入力
    input  wire D2,     // ピン 7、入力
    input  wire D3,     // ピン 8、入力
    input  wire X,      // ピン 9、入力
    input  wire OPV,    // ピン 11、入力
    output wire GOKS,   // ピン 12、組合せの出力
    input  wire OPFL,   // ピン 13、入力
    input  wire OPVD,   // ピン 14、入力
    input  wire NXFL,   // ピン 15、入力
    output wire ADDRS,  // ピン 17、組合せの出力
    output wire SOKD,   // ピン 18、組合せの出力
    output wire ADDRD   // ピン 19、組合せの出力
);
    assign GOKS = ~(1'b0
        | (~S3 & ~S2 & ~S1 & ~S0 & ~X)
        | (OPV & OPFL)
        | (OPVD & NXFL)
    );
    assign ADDRS = ~(1'b0
        | (S2)
        | (~S3 & S0)
        | (S3 & S1)
    );
    assign SOKD = ~(1'b0
        | (~D3 & ~D2 & ~D1 & ~D0 & ~X)
    );
    assign ADDRD = ~(1'b0
        | (D2)
        | (~D3 & D0)
        | (D3 & D1)
    );
endmodule

// OPA（PAL20R4A）  SCLK の前に OP が空くか（OPLD：OP の 74LS377 の許可）、NX のアクセスが STOP で消えないか（OPVD：OP の有効の入力）、判断してよいか（CD）、延びたアクセスの打切り（ABT）。SCLK で、このスロットで終わる 1 スロットのアクセス（SD）と延びたアクセス（LA）を登録する
module pal_opa #(
    parameter INIT_SDN = 1'b1,
    parameter INIT_LAN = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の SCLK はこの縁と ce に直した）
    input  wire ce,     // この縁で SCLK が立ち上がる
    input  wire NXV,    // ピン 2、入力
    input  wire NXCH,   // ピン 3、入力
    input  wire NXTW,   // ピン 4、入力
    input  wire NXLG,   // ピン 5、入力
    input  wire OPV,    // ピン 6、入力
    input  wire OPCH,   // ピン 7、入力
    input  wire OPTW,   // ピン 8、入力
    input  wire OPLG,   // ピン 9、入力
    input  wire ODN,    // ピン 10、入力
    input  wire STPQ0,  // ピン 11、入力
    input  wire STPQ1,  // ピン 14、入力
    output wire OPLDN,  // ピン 15、組合せの出力
    output wire OPVD,   // ピン 16、組合せの出力
    output wire SDN,    // ピン 17、登録出力
    output wire LAN,    // ピン 18、登録出力
    output wire CD,     // ピン 21、組合せの出力
    output wire ABTN,   // ピン 22、組合せの出力
    input  wire TOR     // ピン 23、入力
);
    assign OPLDN = ~(1'b0
        | (ODN)
        | (~OPV)
        | (~OPCH & STPQ0)
        | (OPCH & STPQ1)
    );
    assign OPVD = ~(1'b0
        | (~NXV)
        | (NXCH & STPQ1)
        | (~NXCH & STPQ0)
    );
    assign CD = ~(1'b0
        | (NXV & NXCH & NXTW & ~STPQ1)
        | (NXV & ~NXCH & NXTW & ~STPQ0)
        | (NXV & NXCH & NXLG & ~STPQ1)
        | (NXV & ~NXCH & NXLG & ~STPQ0)
        | (OPV & OPCH & ~OPTW & ~ODN & ~STPQ1)
        | (OPV & ~OPCH & ~OPTW & ~ODN & ~STPQ0)
    );
    assign ABTN = ~(1'b0
        | (TOR)
        | (OPV & OPCH & OPLG & ~ODN & STPQ1)
        | (OPV & ~OPCH & OPLG & ~ODN & STPQ0)
    );
    reg SDN_q = INIT_SDN;
    reg LAN_q = INIT_LAN;
    always @(posedge clk)
        if (ce) begin
            SDN_q <= ~(1'b0
                | (NXV & NXCH & ~NXTW & ~NXLG & ~STPQ1)
                | (NXV & ~NXCH & ~NXTW & ~NXLG & ~STPQ0)
                | (OPV & OPCH & OPTW & ~ODN & ~STPQ1)
                | (OPV & ~OPCH & OPTW & ~ODN & ~STPQ0)
            );
            LAN_q <= ~(1'b0
                | (NXV & NXCH & NXLG & ~STPQ1)
                | (NXV & ~NXCH & NXLG & ~STPQ0)
                | (OPV & OPCH & OPLG & ~ODN & ~STPQ1)
                | (OPV & ~OPCH & OPLG & ~ODN & ~STPQ0)
            );
        end
    assign SDN = SDN_q;
    assign LAN = LAN_q;
endmodule

// OPB（PAL20R4A）  LCLK の前の、このスロットのアクセスの結果：読出し・書込みの完了（DNR、DNW）、ERROR（ERRK：port 1 の DONE の食い違いか時間切れ）。LCLK で、OP のアクセスが終わった（ODN）、時間切れ（TOR）、読出しの完了（DNRQ：IL が次の SCLK で取り込む許可）を登録する。P1R・P2R・P1M は P1A・P2A の答え（q0 の縁で登録）と DONE の印、TOUT は U38
module pal_opb #(
    parameter INIT_ODN = 1'b1,
    parameter INIT_TOR = 1'b1,
    parameter INIT_DNRQN = 1'b1
) (
    input  wire clk,     // 16 MHz（ピン 1 の LCLK はこの縁と ce に直した）
    input  wire ce,      // この縁で LCLK が立ち上がる
    input  wire SDN,     // ピン 2、入力
    input  wire LAN,     // ピン 3、入力
    input  wire OPW,     // ピン 4、入力
    input  wire P1RN,    // ピン 5、入力
    input  wire P2RN,    // ピン 6、入力
    input  wire P1MN,    // ピン 7、入力
    input  wire TOUT,    // ピン 8、入力
    input  wire INFN,    // ピン 9、入力
    input  wire Q1N,     // ピン 10、入力
    input  wire EPCN,    // ピン 11、入力
    input  wire ELASTN,  // ピン 14、入力
    input  wire TLN,     // ピン 15、入力
    output wire DNR,     // ピン 16、組合せの出力
    output wire ODN,     // ピン 17、登録出力
    output wire TOR,     // ピン 18、登録出力
    output wire DNRQN,   // ピン 19、登録出力
    output wire DNW,     // ピン 21、組合せの出力
    output wire ERRKN,   // ピン 22、組合せの出力
    input  wire TLASTN   // ピン 23、入力
);
    assign DNR = ~(1'b0
        | (OPW)
        | (SDN & P1RN & P2RN)
        | (~P1MN & ~INFN & Q1N & EPCN & ELASTN)
        | (~P1RN & P1MN & ~INFN & Q1N & EPCN & ~ELASTN)
    );
    assign DNW = ~(1'b0
        | (~OPW)
        | (SDN & P1RN & P2RN)
        | (~P1MN & INFN & ~TLN & TLASTN)
        | (~P1RN & P1MN & INFN & ~TLN & ~TLASTN)
        | (~P1MN & Q1N & ~TLN & TLASTN)
        | (~P1RN & P1MN & Q1N & ~TLN & ~TLASTN)
    );
    assign ERRKN = ~(1'b0
        | (~LAN & P1RN & P2RN & TOUT)
        | (OPW & ~P1MN & INFN & ~TLN & TLASTN)
        | (OPW & ~P1RN & P1MN & INFN & ~TLN & ~TLASTN)
        | (OPW & ~P1MN & Q1N & ~TLN & TLASTN)
        | (OPW & ~P1RN & P1MN & Q1N & ~TLN & ~TLASTN)
        | (~OPW & ~P1MN & ~INFN & Q1N & EPCN & ELASTN)
        | (~OPW & ~P1RN & P1MN & ~INFN & Q1N & EPCN & ~ELASTN)
    );
    reg ODN_q = INIT_ODN;
    reg TOR_q = INIT_TOR;
    reg DNRQN_q = INIT_DNRQN;
    always @(posedge clk)
        if (ce) begin
            ODN_q <= ~(1'b0
                | (SDN & P1RN & P2RN & LAN)
                | (SDN & P1RN & P2RN & ~TOUT)
            );
            TOR_q <= ~(1'b0
                | (LAN)
                | (~P1RN)
                | (~P2RN)
                | (~TOUT)
            );
            DNRQN_q <= ~(1'b0
                | (DNR)
            );
        end
    assign ODN = ODN_q;
    assign TOR = TOR_q;
    assign DNRQN = DNRQN_q;
endmodule

// STB0（PAL16L8A-2）  A 基板のポート（0、1、9）の要求と緩衝器（U45 上位、U46 下位、U47 下位と上位の入替え）、Temporal RAM の緩衝器（U56）、拡張（U57、port 8・10〜15）、ANX の出力の許可（WEN）。OP から（OPWORD は OP の W16）
module pal_stb0 (
    input  wire OPV,     // ピン 1、入力
    input  wire OPW,     // ピン 2、入力
    input  wire OPP0,    // ピン 3、入力
    input  wire OPP1,    // ピン 4、入力
    input  wire OPP2,    // ピン 5、入力
    input  wire OPP3,    // ピン 6、入力
    input  wire OPWORD,  // ピン 7、入力
    input  wire PA0,     // ピン 8、入力
    output wire RQ0N,    // ピン 12、組合せの出力
    output wire RQ9N,    // ピン 13、組合せの出力
    output wire ABHN,    // ピン 14、組合せの出力
    output wire ABLN,    // ピン 15、組合せの出力
    output wire ABSN,    // ピン 16、組合せの出力
    output wire T67N,    // ピン 17、組合せの出力
    output wire XSN,     // ピン 18、組合せの出力
    output wire WEN      // ピン 19、組合せの出力
);
    assign RQ0N = ~(1'b0
        | (OPV & ~OPP3 & ~OPP2 & ~OPP1 & ~OPP0)
    );
    assign RQ9N = ~(1'b0
        | (OPV & OPP3 & ~OPP2 & ~OPP1 & OPP0)
    );
    assign ABHN = ~(1'b0
        | (OPV & OPWORD & ~OPP3 & ~OPP2 & ~OPP1)
    );
    assign ABLN = ~(1'b0
        | (OPV & OPWORD & ~OPP3 & ~OPP2 & ~OPP1)
        | (OPV & ~OPWORD & PA0 & ~OPP3 & ~OPP2 & ~OPP1 & ~OPP0)
    );
    assign ABSN = ~(1'b0
        | (OPV & ~OPWORD & ~PA0 & ~OPP3 & ~OPP2 & ~OPP1 & ~OPP0)
        | (OPV & ~OPWORD & OPP3 & ~OPP2 & ~OPP1 & OPP0)
    );
    assign T67N = ~(1'b0
        | (OPV & ~OPP3 & OPP2 & OPP1)
    );
    assign XSN = ~(1'b0
        | (OPV & OPP3 & ~OPP2 & ~OPP1 & ~OPP0)
        | (OPV & OPP3 & ~OPP2 & OPP1)
        | (OPV & OPP3 & OPP2)
    );
    assign WEN = ~(1'b0
        | (~OPV)
        | (~OPW)
    );
endmodule

// STB1（TIBPAL16L8-15C）  B 基板の FIFO と Temporal RAM のアクセスの信号：本体 DAC の FIFO（port 2、DOC 子基板がないとき）・port 3・5 の SI と port 4 の SO（q3 の間 H。67401 は SI↑ で D を取って SI↓ の後に送り、SO↑ で先頭の語を渡して SO↓ で次を出す。DR-175）、port 4 の出力の緩衝器（U51–U52）、Temporal RAM の書込み（port 6、q2〜q3）と読出し（port 7）、port 2 の読出しの値のラッチ（U58。DOC 子基板のとき）の /OE（OE2N。OP が port 2 の読出しの間。DR-183）
module pal_stb1 (
    input  wire OPV,   // ピン 1、入力
    input  wire OPP0,  // ピン 2、入力
    input  wire OPP1,  // ピン 3、入力
    input  wire OPP2,  // ピン 4、入力
    input  wire OPP3,  // ピン 5、入力
    input  wire DOC,   // ピン 6、入力
    input  wire PH1,   // ピン 7、入力
    input  wire WPHN,  // ピン 8、入力
    input  wire OPW,   // ピン 9、入力
    output wire SID,   // ピン 12、組合せの出力
    output wire SI3,   // ピン 13、組合せの出力
    output wire SI5,   // ピン 14、組合せの出力
    output wire SO4,   // ピン 15、組合せの出力
    output wire OE4N,  // ピン 16、組合せの出力
    output wire T6WN,  // ピン 17、組合せの出力
    output wire T7RN,  // ピン 18、組合せの出力
    output wire OE2N   // ピン 19、組合せの出力
);
    assign SID = ~(1'b0
        | (~OPV)
        | (OPP3)
        | (OPP2)
        | (~OPP1)
        | (OPP0)
        | (DOC)
        | (WPHN)
    );
    assign SI3 = ~(1'b0
        | (~OPV)
        | (OPP3)
        | (OPP2)
        | (~OPP1)
        | (~OPP0)
        | (WPHN)
    );
    assign SI5 = ~(1'b0
        | (~OPV)
        | (OPP3)
        | (~OPP2)
        | (OPP1)
        | (~OPP0)
        | (WPHN)
    );
    assign SO4 = ~(1'b0
        | (~OPV)
        | (OPP3)
        | (~OPP2)
        | (OPP1)
        | (OPP0)
        | (WPHN)
    );
    assign OE4N = ~(1'b0
        | (OPV & ~OPP3 & OPP2 & ~OPP1 & ~OPP0)
    );
    assign T6WN = ~(1'b0
        | (OPV & ~OPP3 & OPP2 & OPP1 & ~OPP0 & PH1)
    );
    assign T7RN = ~(1'b0
        | (OPV & ~OPP3 & OPP2 & OPP1 & OPP0)
    );
    assign OE2N = ~(1'b0
        | (OPV & ~OPP3 & ~OPP2 & OPP1 & ~OPP0 & ~OPW & DOC)
    );
endmodule

// P1A（PAL16R6A）  port 1（ACRTC）。16 MHz の縁ごと。NX の port 1 のアクセスが OP に入る q0 の縁（WPHN が Low）で DACK を出し（DACKN）、同期化した DTACK（DTS）で答え、そのときの DONE（DNF）を印にする（DNM）。答えは、q0 の縁ならそのスロットの答え（P1R、印 P1M）、q1〜q3 の縁なら預かり（PND）にして次の q0 の縁で P1R にする。打切り（ABQ ＝ ABT∧WPH。74S32）は q0 の縁だけで効き、DACK を戻し、預かった答えを捨てる。L2（port 2 の延びたアクセスが OP にある：DOC 子基板のとき。P2A へ）は、OP の写しとして、OP に入る q0 の縁で NX から取り込む（DR-091：OP の 74LS377 は SCLK の 27 ns 後で、P2A の q1 の縁に間に合わない）
module pal_p1a #(
    parameter INIT_DACKN = 1'b1,
    parameter INIT_PNDN = 1'b1,
    parameter INIT_DNMN = 1'b1,
    parameter INIT_P1RN = 1'b1,
    parameter INIT_P1MN = 1'b1,
    parameter INIT_L2N = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の C16 はこの縁と ce に直した）
    input  wire ce,     // この縁で C16 が立ち上がる
    input  wire WPHN,   // ピン 2、入力
    input  wire OPLDN,  // ピン 3、入力
    input  wire OPVD,   // ピン 4、入力
    input  wire NXLG,   // ピン 5、入力
    input  wire NXP0,   // ピン 6、入力
    input  wire DTS,    // ピン 7、入力
    input  wire DNF,    // ピン 8、入力
    input  wire ABQN,   // ピン 9、入力
    output wire DACKN,  // ピン 13、登録出力
    output wire PNDN,   // ピン 14、登録出力
    output wire DNMN,   // ピン 15、登録出力
    output wire P1RN,   // ピン 16、登録出力
    output wire P1MN,   // ピン 17、登録出力
    output wire L2N     // ピン 18、登録出力
);
    reg DACKN_q = INIT_DACKN;
    reg PNDN_q = INIT_PNDN;
    reg DNMN_q = INIT_DNMN;
    reg P1RN_q = INIT_P1RN;
    reg P1MN_q = INIT_P1MN;
    reg L2N_q = INIT_L2N;
    always @(posedge clk)
        if (ce) begin
            DACKN_q <= ~(1'b0
                | (~WPHN & ~OPLDN & OPVD & NXLG & NXP0)
                | (~DACKN & ~DTS & ABQN)
            );
            PNDN_q <= ~(1'b0
                | (WPHN & ~DACKN & DTS)
                | (WPHN & ~PNDN)
            );
            DNMN_q <= ~(1'b0
                | (~DACKN & DTS & ABQN & DNF)
                | (~DNMN & DACKN)
                | (~DNMN & ~DTS)
                | (~DNMN & ~ABQN)
            );
            P1RN_q <= ~(1'b0
                | (~WPHN & ABQN & ~DACKN & DTS)
                | (~WPHN & ABQN & ~PNDN)
                | (WPHN & ~P1RN)
            );
            P1MN_q <= ~(1'b0
                | (~WPHN & ABQN & ~DACKN & DTS & DNF)
                | (~WPHN & ABQN & ~PNDN & ~DNMN)
                | (WPHN & ~P1MN)
            );
            L2N_q <= ~(1'b0
                | (~WPHN & ~OPLDN & OPVD & NXLG & ~NXP0)
                | (WPHN & ~L2N)
                | (OPLDN & ~L2N)
            );
        end
    assign DACKN = DACKN_q;
    assign PNDN = PNDN_q;
    assign DNMN = DNMN_q;
    assign P1RN = P1RN_q;
    assign P1MN = P1MN_q;
    assign L2N = L2N_q;
endmodule

// P2A（PAL16R8A）  port 2（DOC 子基板）。16 MHz の縁ごと。DOC の E の同期化の 2 段目（SYN2。1 段目 SYN1 は外の 74ALS74。DR-088）、預かりの段（S1・S0：空き 00、窓を待つ 01、窓を取った 11、取った読出しを捨てる 10）、預かったものが読出し（RDH）。空きなら Fabric のアクセスをラッチし（LDQ：次の縁で U48–U49 が番地を取り込む）、E の立下りで窓を取り、次の立下りで空ける。答え（書込みのラッチ、読出しの窓の終わり）は、q0 の縁ならそのスロットの答え（P2R）、q1〜q3 の縁なら預かり（PND）にして次の q0 の縁で P2R にする。打切り（ABQ ＝ ABT∧WPH。74S32）は q0 の縁だけで効く。BWN は 68000 のブリッジが窓を待っていない（HACK）。port 2 のアクセスがあるか（L2）は P1A が、向き（WQ）は P2A が、OP に入る q0 の縁で NX から写す（DR-091。OPLDN は OPA の OP の空き）。組合せの出力を帰還しない
module pal_p2a #(
    parameter INIT_SYN2N = 1'b1,
    parameter INIT_S1N = 1'b1,
    parameter INIT_S0N = 1'b1,
    parameter INIT_RDHN = 1'b1,
    parameter INIT_PNDN = 1'b1,
    parameter INIT_P2RN = 1'b1,
    parameter INIT_LDQN = 1'b1,
    parameter INIT_WQN = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の C16 はこの縁と ce に直した）
    input  wire ce,     // この縁で C16 が立ち上がる
    input  wire SYN1,   // ピン 2、入力
    input  wire L2N,    // ピン 3、入力
    input  wire OPLDN,  // ピン 4、入力
    input  wire NXW,    // ピン 5、入力
    input  wire ABQN,   // ピン 6、入力
    input  wire WPHN,   // ピン 7、入力
    input  wire BWN,    // ピン 8、入力
    output wire SYN2N,  // ピン 12、登録出力
    output wire S1N,    // ピン 13、登録出力
    output wire S0N,    // ピン 14、登録出力
    output wire RDHN,   // ピン 15、登録出力
    output wire PNDN,   // ピン 16、登録出力
    output wire P2RN,   // ピン 17、登録出力
    output wire LDQN,   // ピン 18、登録出力
    output wire WQN     // ピン 19、登録出力
);
    reg SYN2N_q = INIT_SYN2N;
    reg S1N_q = INIT_S1N;
    reg S0N_q = INIT_S0N;
    reg RDHN_q = INIT_RDHN;
    reg PNDN_q = INIT_PNDN;
    reg P2RN_q = INIT_P2RN;
    reg LDQN_q = INIT_LDQN;
    reg WQN_q = INIT_WQN;
    always @(posedge clk)
        if (ce) begin
            SYN2N_q <= ~(1'b0
                | (SYN1)
            );
            S1N_q <= ~(1'b0
                | (~S1N & SYN2N)
                | (~S1N & SYN1)
                | (~SYN2N & ~SYN1 & BWN & S1N & ~S0N & RDHN)
                | (~SYN2N & ~SYN1 & BWN & S1N & ~S0N & ABQN)
                | (~SYN2N & ~SYN1 & BWN & ~L2N & ABQN & S0N & PNDN & P2RN)
                | (~L2N & ABQN & BWN & ~S1N & RDHN)
            );
            S0N_q <= ~(1'b0
                | (~S0N & S1N & RDHN)
                | (~S0N & SYN2N & ABQN)
                | (~S0N & SYN1 & ABQN)
                | (~S1N & SYN2N & RDHN)
                | (~S0N & SYN1 & RDHN)
                | (~L2N & ABQN & S1N & PNDN & P2RN)
                | (~L2N & ABQN & ~S0N & RDHN)
                | (~SYN2N & ~SYN1 & ~L2N & ABQN & ~S1N & S0N)
            );
            RDHN_q <= ~(1'b0
                | (WQN & S0N)
                | (WQN & ~RDHN)
                | (~SYN2N & ~SYN1 & WQN & ~S1N)
                | (~S1N & S0N & SYN1)
                | (~S1N & S0N & SYN2N)
            );
            PNDN_q <= ~(1'b0
                | (WPHN & ~PNDN)
                | (WPHN & ~SYN2N & ~SYN1 & ~S1N & ~S0N & ~RDHN)
                | (WPHN & ~SYN2N & ~SYN1 & ~L2N & ~WQN & ~S1N)
                | (WPHN & ~L2N & ~WQN & S1N & S0N & P2RN)
            );
            P2RN_q <= ~(1'b0
                | (WPHN & ~P2RN)
                | (~WPHN & ABQN & ~PNDN)
                | (~WPHN & ABQN & ~SYN2N & ~SYN1 & ~S1N & ~S0N & ~RDHN)
                | (~WPHN & ABQN & ~SYN2N & ~SYN1 & ~L2N & ~WQN & ~S1N)
                | (~WPHN & ABQN & ~L2N & ~WQN & S1N & S0N & P2RN)
            );
            LDQN_q <= ~(1'b0
                | (~L2N & ABQN & S1N & S0N & PNDN & P2RN)
                | (~SYN2N & ~SYN1 & ~L2N & ABQN & ~S1N & RDHN)
                | (~SYN2N & ~SYN1 & ~L2N & ABQN & ~S1N & S0N)
            );
            WQN_q <= ~(1'b0
                | (~WPHN & ~OPLDN & NXW)
                | (WPHN & ~WQN)
                | (OPLDN & ~WQN)
            );
        end
    assign SYN2N = SYN2N_q;
    assign S1N = S1N_q;
    assign S0N = S0N_q;
    assign RDHN = RDHN_q;
    assign PNDN = PNDN_q;
    assign P2RN = P2RN_q;
    assign LDQN = LDQN_q;
    assign WQN = WQN_q;
endmodule

// HDEC0（PAL20L8A）  CPU の窓（/FCS、16-bit のアクセス、A11–A1）の解読：DTACK をすぐ返すアクセス（VLD）、A ファイルのアクセス（AREQ：0x06・0x0A・0x0C）、チャネルのレジスタの範囲（CH）、全体のレジスタの範囲（GL：0x100〜0x104）、A ファイルの読出しの許可（RAF：U7–U8）、MODULES（RMOD：U11）、読出しの緩衝器（RDEN：U3–U4）
module pal_hdec0 (
    input  wire FCSN,   // ピン 1、入力
    input  wire UDSN,   // ピン 2、入力
    input  wire LDSN,   // ピン 3、入力
    input  wire RW,     // ピン 4、入力
    input  wire A11,    // ピン 5、入力
    input  wire A10,    // ピン 6、入力
    input  wire A9,     // ピン 7、入力
    input  wire A8,     // ピン 8、入力
    input  wire A7,     // ピン 9、入力
    input  wire A6,     // ピン 10、入力
    input  wire A5,     // ピン 11、入力
    input  wire A4,     // ピン 13、入力
    input  wire A3,     // ピン 14、入力
    output wire VLDN,   // ピン 15、組合せの出力
    output wire AREQN,  // ピン 16、組合せの出力
    output wire CHN,    // ピン 17、組合せの出力
    output wire GLN,    // ピン 18、組合せの出力
    output wire RAFN,   // ピン 19、組合せの出力
    output wire RMODN,  // ピン 20、組合せの出力
    input  wire A1,     // ピン 21、入力
    output wire RDENN,  // ピン 22、組合せの出力
    input  wire A2      // ピン 23、入力
);
    assign VLDN = ~(1'b0
        | (~FCSN & ~UDSN & ~LDSN & ~A11 & ~A10 & ~A9 & ~A8 & ~A7 & ~A5 & A4)
        | (~FCSN & ~UDSN & ~LDSN & ~A11 & ~A10 & ~A9 & ~A8 & ~A7 & ~A5 & ~A4 & ~A3 & ~A2)
        | (~FCSN & ~UDSN & ~LDSN & ~A11 & ~A10 & ~A9 & ~A8 & ~A7 & ~A5 & ~A4 & ~A3 & ~A1)
        | (~FCSN & ~UDSN & ~LDSN & ~A11 & ~A10 & ~A9 & ~A8 & ~A7 & ~A5 & ~A4 & ~A2 & ~A1)
        | (~FCSN & ~UDSN & ~LDSN & ~A11 & ~A10 & ~A9 & ~A8 & ~A7 & ~A5 & ~A4 & A3 & A2 & A1)
        | (~FCSN & ~UDSN & ~LDSN & ~A11 & ~A10 & ~A9 & A8 & ~A7 & ~A6 & ~A5 & ~A4 & ~A3 & ~A2)
        | (~FCSN & ~UDSN & ~LDSN & ~A11 & ~A10 & ~A9 & A8 & ~A7 & ~A6 & ~A5 & ~A4 & ~A3 & ~A1)
    );
    assign AREQN = ~(1'b0
        | (~FCSN & ~UDSN & ~LDSN & ~A11 & ~A10 & ~A9 & ~A8 & ~A7 & ~A5 & ~A4 & ~A3 & A2 & A1)
        | (~FCSN & ~UDSN & ~LDSN & ~A11 & ~A10 & ~A9 & ~A8 & ~A7 & ~A5 & ~A4 & A3 & ~A2 & A1)
        | (~FCSN & ~UDSN & ~LDSN & ~A11 & ~A10 & ~A9 & ~A8 & ~A7 & ~A5 & ~A4 & A3 & A2 & ~A1)
    );
    assign CHN = ~(1'b0
        | (~FCSN & ~UDSN & ~LDSN & ~A11 & ~A10 & ~A9 & ~A8 & ~A7 & ~A5)
    );
    assign GLN = ~(1'b0
        | (~FCSN & ~UDSN & ~LDSN & ~A11 & ~A10 & ~A9 & A8 & ~A7 & ~A6 & ~A5 & ~A4 & ~A3)
    );
    assign RDENN = ~(1'b0
        | (~FCSN & RW)
    );
    assign RAFN = ~(1'b0
        | (~AREQN & RW)
    );
    assign RMODN = ~(1'b0
        | (~GLN & RW & A2 & ~A1)
    );
endmodule

// HDEC1（PAL16L8A-2）  チャネル・全体のレジスタの範囲から、書込みの信号と STATUS の読出しの許可：オフセット 0x10〜0x1E の書込み（W1X：U5–U6 の 74LS138 の許可。チャネルは A6）、SRC・DST（WSRC、WDST）、B ファイル（WBF：0x0E・0x10）、PORT_RESET（WPRST）、AUDIO_N（WAUD）、STATUS（RST0・RST1：U9–U10）
module pal_hdec1 (
    input  wire CHN,     // ピン 1、入力
    input  wire GLN,     // ピン 2、入力
    input  wire RW,      // ピン 3、入力
    input  wire A6,      // ピン 4、入力
    input  wire A4,      // ピン 5、入力
    input  wire A3,      // ピン 6、入力
    input  wire A2,      // ピン 7、入力
    input  wire A1,      // ピン 8、入力
    output wire W1XN,    // ピン 12、組合せの出力
    output wire WSRCN,   // ピン 13、組合せの出力
    output wire WDSTN,   // ピン 14、組合せの出力
    output wire WBFN,    // ピン 15、組合せの出力
    output wire WPRSTN,  // ピン 16、組合せの出力
    output wire WAUDN,   // ピン 17、組合せの出力
    output wire RST0N,   // ピン 18、組合せの出力
    output wire RST1N    // ピン 19、組合せの出力
);
    assign W1XN = ~(1'b0
        | (~CHN & ~RW & A4)
    );
    assign WSRCN = ~(1'b0
        | (~CHN & ~RW & ~A4 & ~A3 & ~A2 & ~A1)
    );
    assign WDSTN = ~(1'b0
        | (~CHN & ~RW & ~A4 & ~A3 & ~A2 & A1)
    );
    assign WBFN = ~(1'b0
        | (~CHN & ~RW & ~A4 & A3 & A2 & A1)
        | (~CHN & ~RW & A4 & ~A3 & ~A2 & ~A1)
    );
    assign WPRSTN = ~(1'b0
        | (~GLN & ~RW & ~A2 & ~A1)
    );
    assign WAUDN = ~(1'b0
        | (~GLN & ~RW & ~A2 & A1)
    );
    assign RST0N = ~(1'b0
        | (~CHN & RW & ~A6 & A4 & A3 & A2 & A1)
    );
    assign RST1N = ~(1'b0
        | (~CHN & RW & A6 & A4 & A3 & A2 & A1)
    );
endmodule

// HACK（PAL16R8A）  68000 の DTACK と A ファイルの要求（16 MHz の縁ごと。DR-098）。Y は窓のアクセス（VLD ∨ AREQ）の同期化で、毎縁取り込む。q1 の縁（SCLK が High の間の縁）だけで、Y から次を決める：取込みの印（CAP：DTACK の前の Y。1 スロットの間 1 で、要求の PAL が LCLK で見る）、A ファイルの要求（HREQN：ELG へ。SEQ はそれを見た SCLK で必ず許可する（AOP＝001））、DTACK（DTKN）。DTACK は、A ファイルを使わないアクセスでは取込みの q1 の縁、A ファイルのアクセスでは許可のスロットの q1 の縁で出し、ストローブが戻るまで保つ。DOC の窓のブリッジ（DR-035、DR-050）：/DCS を取り込んで窓を待ち（BW）、その後の同期化した E の立下りで次の窓を取り（BC。P2A より先）、その窓の終わりの立下りで DTACK を出す（BDT。DTKN にも同じ縁で出す）。/DCS を取り込む縁では窓を取らない（P2A は BW しか見ないので、同じ縁で取ると 2 つが同じ窓を取る。DR-172）
module pal_hack #(
    parameter INIT_YN = 1'b1,
    parameter INIT_CAPN = 1'b1,
    parameter INIT_HREQN = 1'b1,
    parameter INIT_DTKN = 1'b1,
    parameter INIT_BWN = 1'b1,
    parameter INIT_BCN = 1'b1,
    parameter INIT_BDTN = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の C16 はこの縁と ce に直した）
    input  wire ce,     // この縁で C16 が立ち上がる
    input  wire AREQN,  // ピン 2、入力
    input  wire VLDN,   // ピン 3、入力
    input  wire SCLK,   // ピン 4、入力
    input  wire SYN1,   // ピン 5、入力
    input  wire SYN2N,  // ピン 6、入力
    input  wire DCSN,   // ピン 7、入力
    output wire YN,     // ピン 12、登録出力
    output wire CAPN,   // ピン 13、登録出力
    output wire HREQN,  // ピン 14、登録出力
    output wire DTKN,   // ピン 15、登録出力
    output wire BWN,    // ピン 16、登録出力
    output wire BCN,    // ピン 17、登録出力
    output wire BDTN    // ピン 18、登録出力
);
    reg YN_q = INIT_YN;
    reg CAPN_q = INIT_CAPN;
    reg HREQN_q = INIT_HREQN;
    reg DTKN_q = INIT_DTKN;
    reg BWN_q = INIT_BWN;
    reg BCN_q = INIT_BCN;
    reg BDTN_q = INIT_BDTN;
    always @(posedge clk)
        if (ce) begin
            YN_q <= ~(1'b0
                | (~VLDN)
                | (~AREQN)
            );
            CAPN_q <= ~(1'b0
                | (SCLK & ~YN & DTKN)
                | (~SCLK & ~CAPN)
            );
            HREQN_q <= ~(1'b0
                | (SCLK & ~YN & ~AREQN & HREQN & DTKN)
                | (~SCLK & ~HREQN)
            );
            DTKN_q <= ~(1'b0
                | (SCLK & ~YN & ~VLDN)
                | (SCLK & ~HREQN & ~AREQN)
                | (~DTKN & BDTN & ~VLDN)
                | (~DTKN & BDTN & ~AREQN)
                | (~BCN & ~SYN2N & ~SYN1 & ~DCSN)
                | (~BDTN & ~DCSN)
            );
            BWN_q <= ~(1'b0
                | (~DCSN & BWN & BCN & BDTN)
                | (~BWN & ~DCSN & SYN2N)
                | (~BWN & ~DCSN & SYN1)
            );
            BCN_q <= ~(1'b0
                | (~SYN2N & ~SYN1 & ~DCSN & ~BWN)
                | (~BCN & SYN2N)
                | (~BCN & SYN1)
            );
            BDTN_q <= ~(1'b0
                | (~BCN & ~SYN2N & ~SYN1 & ~DCSN)
                | (~BDTN & ~DCSN)
            );
        end
    assign YN = YN_q;
    assign CAPN = CAPN_q;
    assign HREQN = HREQN_q;
    assign DTKN = DTKN_q;
    assign BWN = BWN_q;
    assign BCN = BCN_q;
    assign BDTN = BDTN_q;
endmodule

// REQ（PAL16R6A-2）  CPU の要求の登録（DR-098）。チャネルごとに 1 個で、REQ0・REQ1 は同じ式。LCLK で、HACK の取込みの印（CAP）と、U5–U6 の CTRL（0x1C）・STATUS（0x1E）の書込みの解読（CTRLN、STATN）と ID のビットから、START・STOP の要求（STRQ、STPQ）と STATUS の W1C の要求（WDQ：DONE、WEQ：ERROR、WMQ：MISS）を 1 スロット出す。STOP が先。START はチャネルが止まっているとき（つなぎの BUSY ＝ P2 ∨ P1 が 0）だけ
module pal_req #(
    parameter INIT_STRQ = 1'b1,
    parameter INIT_STPQ = 1'b1,
    parameter INIT_WDQ = 1'b1,
    parameter INIT_WEQ = 1'b1,
    parameter INIT_WMQ = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の LCLK はこの縁と ce に直した）
    input  wire ce,     // この縁で LCLK が立ち上がる
    input  wire CAPN,   // ピン 2、入力
    input  wire CTRLN,  // ピン 3、入力
    input  wire STATN,  // ピン 4、入力
    input  wire D0,     // ピン 5、入力
    input  wire D1,     // ピン 6、入力
    input  wire D3,     // ピン 7、入力
    input  wire D4,     // ピン 8、入力
    input  wire BUSY,   // ピン 9、入力
    output wire STRQ,   // ピン 13、登録出力
    output wire STPQ,   // ピン 14、登録出力
    output wire WDQ,    // ピン 15、登録出力
    output wire WEQ,    // ピン 16、登録出力
    output wire WMQ     // ピン 17、登録出力
);
    reg STRQ_q = INIT_STRQ;
    reg STPQ_q = INIT_STPQ;
    reg WDQ_q = INIT_WDQ;
    reg WEQ_q = INIT_WEQ;
    reg WMQ_q = INIT_WMQ;
    always @(posedge clk)
        if (ce) begin
            STRQ_q <= ~(1'b0
                | (CAPN)
                | (CTRLN)
                | (~D0)
                | (D1)
                | (BUSY)
            );
            STPQ_q <= ~(1'b0
                | (CAPN)
                | (CTRLN)
                | (~D1)
            );
            WDQ_q <= ~(1'b0
                | (CAPN)
                | (STATN)
                | (~D1)
            );
            WEQ_q <= ~(1'b0
                | (CAPN)
                | (STATN)
                | (~D3)
            );
            WMQ_q <= ~(1'b0
                | (CAPN)
                | (STATN)
                | (~D4)
            );
        end
    assign STRQ = STRQ_q;
    assign STPQ = STPQ_q;
    assign WDQ = WDQ_q;
    assign WEQ = WEQ_q;
    assign WMQ = WMQ_q;
endmodule

// PRST（PAL16L8A-2）  PORT_RESET の書込み（WPRST）と ID のビットから、ポートごとの初期化の信号（2：本体 DAC の FIFO、3・4：DSP の FIFO、5：ADPCM の FIFO とアダプタ、6・7：Temporal RAM のポインタ、10：音声入力の FIFO）。電源投入の RESN でも出す
module pal_prst (
    input  wire WPRSTN,  // ピン 1、入力
    input  wire D2,      // ピン 2、入力
    input  wire D3,      // ピン 3、入力
    input  wire D4,      // ピン 4、入力
    input  wire D5,      // ピン 5、入力
    input  wire D6,      // ピン 6、入力
    input  wire D7,      // ピン 7、入力
    input  wire D10,     // ピン 8、入力
    input  wire RESN,    // ピン 9、入力
    output wire RST2N,   // ピン 12、組合せの出力
    output wire RST3N,   // ピン 13、組合せの出力
    output wire RST4N,   // ピン 14、組合せの出力
    output wire RST5N,   // ピン 15、組合せの出力
    output wire RST6N,   // ピン 16、組合せの出力
    output wire RST7N,   // ピン 17、組合せの出力
    output wire RST10N   // ピン 18、組合せの出力
);
    assign RST2N = ~(1'b0
        | (~WPRSTN & D2)
        | (~RESN)
    );
    assign RST3N = ~(1'b0
        | (~WPRSTN & D3)
        | (~RESN)
    );
    assign RST4N = ~(1'b0
        | (~WPRSTN & D4)
        | (~RESN)
    );
    assign RST5N = ~(1'b0
        | (~WPRSTN & D5)
        | (~RESN)
    );
    assign RST6N = ~(1'b0
        | (~WPRSTN & D6)
        | (~RESN)
    );
    assign RST7N = ~(1'b0
        | (~WPRSTN & D7)
        | (~RESN)
    );
    assign RST10N = ~(1'b0
        | (~WPRSTN & D10)
        | (~RESN)
    );
endmodule

// MSK0（63S281A）：出力の bit 0–7 の有効なビット。番地は SHIFT（bit 4–0）と FORMAT（bit 7–5）。
module prom_msk0 (
    input  wire [7:0] A,
    input  wire       E1N,
    input  wire       E2N,
    output wire [7:0] Q
);
    reg [7:0] v;
    always @*
        case (A)
            8'h00: v = 8'hFF;
            8'h01: v = 8'hFE;
            8'h02: v = 8'hFC;
            8'h03: v = 8'hF8;
            8'h04: v = 8'hF0;
            8'h05: v = 8'hE0;
            8'h06: v = 8'hC0;
            8'h07: v = 8'h80;
            8'h08: v = 8'h00;
            8'h09: v = 8'h00;
            8'h0A: v = 8'h00;
            8'h0B: v = 8'h00;
            8'h0C: v = 8'h00;
            8'h0D: v = 8'h00;
            8'h0E: v = 8'h00;
            8'h0F: v = 8'h00;
            8'h10: v = 8'h00;
            8'h11: v = 8'h00;
            8'h12: v = 8'h00;
            8'h13: v = 8'h00;
            8'h14: v = 8'h00;
            8'h15: v = 8'h00;
            8'h16: v = 8'h00;
            8'h17: v = 8'h00;
            8'h18: v = 8'h00;
            8'h19: v = 8'h01;
            8'h1A: v = 8'h03;
            8'h1B: v = 8'h07;
            8'h1C: v = 8'h0F;
            8'h1D: v = 8'h1F;
            8'h1E: v = 8'h3F;
            8'h1F: v = 8'h7F;
            8'h20: v = 8'hFF;
            8'h21: v = 8'hFE;
            8'h22: v = 8'hFC;
            8'h23: v = 8'hF8;
            8'h24: v = 8'hF0;
            8'h25: v = 8'hE0;
            8'h26: v = 8'hC0;
            8'h27: v = 8'h80;
            8'h28: v = 8'h00;
            8'h29: v = 8'h00;
            8'h2A: v = 8'h00;
            8'h2B: v = 8'h00;
            8'h2C: v = 8'h00;
            8'h2D: v = 8'h00;
            8'h2E: v = 8'h00;
            8'h2F: v = 8'h00;
            8'h30: v = 8'h00;
            8'h31: v = 8'h01;
            8'h32: v = 8'h03;
            8'h33: v = 8'h07;
            8'h34: v = 8'h0F;
            8'h35: v = 8'h1F;
            8'h36: v = 8'h3F;
            8'h37: v = 8'h7F;
            8'h38: v = 8'hFF;
            8'h39: v = 8'hFF;
            8'h3A: v = 8'hFF;
            8'h3B: v = 8'hFF;
            8'h3C: v = 8'hFF;
            8'h3D: v = 8'hFF;
            8'h3E: v = 8'hFF;
            8'h3F: v = 8'hFF;
            8'h40: v = 8'hFF;
            8'h41: v = 8'hFE;
            8'h42: v = 8'hFC;
            8'h43: v = 8'hF8;
            8'h44: v = 8'hF0;
            8'h45: v = 8'hE0;
            8'h46: v = 8'hC0;
            8'h47: v = 8'h80;
            8'h48: v = 8'h00;
            8'h49: v = 8'h00;
            8'h4A: v = 8'h00;
            8'h4B: v = 8'h00;
            8'h4C: v = 8'h00;
            8'h4D: v = 8'h00;
            8'h4E: v = 8'h00;
            8'h4F: v = 8'h00;
            8'h50: v = 8'h00;
            8'h51: v = 8'h00;
            8'h52: v = 8'h00;
            8'h53: v = 8'h00;
            8'h54: v = 8'h00;
            8'h55: v = 8'h00;
            8'h56: v = 8'h00;
            8'h57: v = 8'h00;
            8'h58: v = 8'h00;
            8'h59: v = 8'h01;
            8'h5A: v = 8'h03;
            8'h5B: v = 8'h07;
            8'h5C: v = 8'h0F;
            8'h5D: v = 8'h1F;
            8'h5E: v = 8'h3F;
            8'h5F: v = 8'h7F;
            8'h60: v = 8'hFF;
            8'h61: v = 8'hFE;
            8'h62: v = 8'hFC;
            8'h63: v = 8'hF8;
            8'h64: v = 8'hF0;
            8'h65: v = 8'hE0;
            8'h66: v = 8'hC0;
            8'h67: v = 8'h80;
            8'h68: v = 8'h00;
            8'h69: v = 8'h00;
            8'h6A: v = 8'h00;
            8'h6B: v = 8'h00;
            8'h6C: v = 8'h00;
            8'h6D: v = 8'h00;
            8'h6E: v = 8'h00;
            8'h6F: v = 8'h00;
            8'h70: v = 8'h00;
            8'h71: v = 8'h00;
            8'h72: v = 8'h00;
            8'h73: v = 8'h00;
            8'h74: v = 8'h00;
            8'h75: v = 8'h00;
            8'h76: v = 8'h00;
            8'h77: v = 8'h00;
            8'h78: v = 8'h00;
            8'h79: v = 8'h01;
            8'h7A: v = 8'h03;
            8'h7B: v = 8'h07;
            8'h7C: v = 8'h0F;
            8'h7D: v = 8'h1F;
            8'h7E: v = 8'h3F;
            8'h7F: v = 8'h7F;
            8'h80: v = 8'hFF;
            8'h81: v = 8'hFE;
            8'h82: v = 8'hFC;
            8'h83: v = 8'hF8;
            8'h84: v = 8'hF0;
            8'h85: v = 8'hE0;
            8'h86: v = 8'hC0;
            8'h87: v = 8'h80;
            8'h88: v = 8'h00;
            8'h89: v = 8'h00;
            8'h8A: v = 8'h00;
            8'h8B: v = 8'h00;
            8'h8C: v = 8'h00;
            8'h8D: v = 8'h00;
            8'h8E: v = 8'h00;
            8'h8F: v = 8'h00;
            8'h90: v = 8'h00;
            8'h91: v = 8'h00;
            8'h92: v = 8'h00;
            8'h93: v = 8'h00;
            8'h94: v = 8'h00;
            8'h95: v = 8'h00;
            8'h96: v = 8'h00;
            8'h97: v = 8'h00;
            8'h98: v = 8'h00;
            8'h99: v = 8'h01;
            8'h9A: v = 8'h03;
            8'h9B: v = 8'h07;
            8'h9C: v = 8'h0F;
            8'h9D: v = 8'h1F;
            8'h9E: v = 8'h3F;
            8'h9F: v = 8'h7F;
            8'hA0: v = 8'hFF;
            8'hA1: v = 8'hFF;
            8'hA2: v = 8'hFF;
            8'hA3: v = 8'hFF;
            8'hA4: v = 8'hFF;
            8'hA5: v = 8'hFF;
            8'hA6: v = 8'hFF;
            8'hA7: v = 8'hFF;
            8'hA8: v = 8'hFF;
            8'hA9: v = 8'hFF;
            8'hAA: v = 8'hFF;
            8'hAB: v = 8'hFF;
            8'hAC: v = 8'hFF;
            8'hAD: v = 8'hFF;
            8'hAE: v = 8'hFF;
            8'hAF: v = 8'hFF;
            8'hB0: v = 8'hFF;
            8'hB1: v = 8'hFF;
            8'hB2: v = 8'hFF;
            8'hB3: v = 8'hFF;
            8'hB4: v = 8'hFF;
            8'hB5: v = 8'hFF;
            8'hB6: v = 8'hFF;
            8'hB7: v = 8'hFF;
            8'hB8: v = 8'hFF;
            8'hB9: v = 8'hFF;
            8'hBA: v = 8'hFF;
            8'hBB: v = 8'hFF;
            8'hBC: v = 8'hFF;
            8'hBD: v = 8'hFF;
            8'hBE: v = 8'hFF;
            8'hBF: v = 8'hFF;
            8'hC0: v = 8'h00;
            8'hC1: v = 8'h00;
            8'hC2: v = 8'h00;
            8'hC3: v = 8'h00;
            8'hC4: v = 8'h00;
            8'hC5: v = 8'h00;
            8'hC6: v = 8'h00;
            8'hC7: v = 8'h00;
            8'hC8: v = 8'h00;
            8'hC9: v = 8'h00;
            8'hCA: v = 8'h00;
            8'hCB: v = 8'h00;
            8'hCC: v = 8'h00;
            8'hCD: v = 8'h00;
            8'hCE: v = 8'h00;
            8'hCF: v = 8'h00;
            8'hD0: v = 8'h00;
            8'hD1: v = 8'h00;
            8'hD2: v = 8'h00;
            8'hD3: v = 8'h00;
            8'hD4: v = 8'h00;
            8'hD5: v = 8'h00;
            8'hD6: v = 8'h00;
            8'hD7: v = 8'h00;
            8'hD8: v = 8'h00;
            8'hD9: v = 8'h00;
            8'hDA: v = 8'h00;
            8'hDB: v = 8'h00;
            8'hDC: v = 8'h00;
            8'hDD: v = 8'h00;
            8'hDE: v = 8'h00;
            8'hDF: v = 8'h00;
            8'hE0: v = 8'h00;
            8'hE1: v = 8'h00;
            8'hE2: v = 8'h00;
            8'hE3: v = 8'h00;
            8'hE4: v = 8'h00;
            8'hE5: v = 8'h00;
            8'hE6: v = 8'h00;
            8'hE7: v = 8'h00;
            8'hE8: v = 8'h00;
            8'hE9: v = 8'h00;
            8'hEA: v = 8'h00;
            8'hEB: v = 8'h00;
            8'hEC: v = 8'h00;
            8'hED: v = 8'h00;
            8'hEE: v = 8'h00;
            8'hEF: v = 8'h00;
            8'hF0: v = 8'h00;
            8'hF1: v = 8'h00;
            8'hF2: v = 8'h00;
            8'hF3: v = 8'h00;
            8'hF4: v = 8'h00;
            8'hF5: v = 8'h00;
            8'hF6: v = 8'h00;
            8'hF7: v = 8'h00;
            8'hF8: v = 8'h00;
            8'hF9: v = 8'h00;
            8'hFA: v = 8'h00;
            8'hFB: v = 8'h00;
            8'hFC: v = 8'h00;
            8'hFD: v = 8'h00;
            8'hFE: v = 8'h00;
            8'hFF: v = 8'h00;
        endcase
    assign Q = (~E1N & ~E2N) ? v : 8'bz;
endmodule

// MSK1（63S281A）：出力の bit 8–15 の有効なビット。番地は MSK0 と同じ。
module prom_msk1 (
    input  wire [7:0] A,
    input  wire       E1N,
    input  wire       E2N,
    output wire [7:0] Q
);
    reg [7:0] v;
    always @*
        case (A)
            8'h00: v = 8'h00;
            8'h01: v = 8'h00;
            8'h02: v = 8'h00;
            8'h03: v = 8'h00;
            8'h04: v = 8'h00;
            8'h05: v = 8'h00;
            8'h06: v = 8'h00;
            8'h07: v = 8'h00;
            8'h08: v = 8'h00;
            8'h09: v = 8'h00;
            8'h0A: v = 8'h00;
            8'h0B: v = 8'h00;
            8'h0C: v = 8'h00;
            8'h0D: v = 8'h00;
            8'h0E: v = 8'h00;
            8'h0F: v = 8'h00;
            8'h10: v = 8'h00;
            8'h11: v = 8'h00;
            8'h12: v = 8'h00;
            8'h13: v = 8'h00;
            8'h14: v = 8'h00;
            8'h15: v = 8'h00;
            8'h16: v = 8'h00;
            8'h17: v = 8'h00;
            8'h18: v = 8'h00;
            8'h19: v = 8'h00;
            8'h1A: v = 8'h00;
            8'h1B: v = 8'h00;
            8'h1C: v = 8'h00;
            8'h1D: v = 8'h00;
            8'h1E: v = 8'h00;
            8'h1F: v = 8'h00;
            8'h20: v = 8'hFF;
            8'h21: v = 8'hFF;
            8'h22: v = 8'hFF;
            8'h23: v = 8'hFF;
            8'h24: v = 8'hFF;
            8'h25: v = 8'hFF;
            8'h26: v = 8'hFF;
            8'h27: v = 8'hFF;
            8'h28: v = 8'hFF;
            8'h29: v = 8'hFE;
            8'h2A: v = 8'hFC;
            8'h2B: v = 8'hF8;
            8'h2C: v = 8'hF0;
            8'h2D: v = 8'hE0;
            8'h2E: v = 8'hC0;
            8'h2F: v = 8'h80;
            8'h30: v = 8'h00;
            8'h31: v = 8'h00;
            8'h32: v = 8'h00;
            8'h33: v = 8'h00;
            8'h34: v = 8'h00;
            8'h35: v = 8'h00;
            8'h36: v = 8'h00;
            8'h37: v = 8'h00;
            8'h38: v = 8'h00;
            8'h39: v = 8'h01;
            8'h3A: v = 8'h03;
            8'h3B: v = 8'h07;
            8'h3C: v = 8'h0F;
            8'h3D: v = 8'h1F;
            8'h3E: v = 8'h3F;
            8'h3F: v = 8'h7F;
            8'h40: v = 8'h00;
            8'h41: v = 8'h01;
            8'h42: v = 8'h03;
            8'h43: v = 8'h07;
            8'h44: v = 8'h0F;
            8'h45: v = 8'h1F;
            8'h46: v = 8'h3F;
            8'h47: v = 8'h7F;
            8'h48: v = 8'hFF;
            8'h49: v = 8'hFE;
            8'h4A: v = 8'hFC;
            8'h4B: v = 8'hF8;
            8'h4C: v = 8'hF0;
            8'h4D: v = 8'hE0;
            8'h4E: v = 8'hC0;
            8'h4F: v = 8'h80;
            8'h50: v = 8'h00;
            8'h51: v = 8'h00;
            8'h52: v = 8'h00;
            8'h53: v = 8'h00;
            8'h54: v = 8'h00;
            8'h55: v = 8'h00;
            8'h56: v = 8'h00;
            8'h57: v = 8'h00;
            8'h58: v = 8'h00;
            8'h59: v = 8'h00;
            8'h5A: v = 8'h00;
            8'h5B: v = 8'h00;
            8'h5C: v = 8'h00;
            8'h5D: v = 8'h00;
            8'h5E: v = 8'h00;
            8'h5F: v = 8'h00;
            8'h60: v = 8'h00;
            8'h61: v = 8'h00;
            8'h62: v = 8'h00;
            8'h63: v = 8'h00;
            8'h64: v = 8'h00;
            8'h65: v = 8'h00;
            8'h66: v = 8'h00;
            8'h67: v = 8'h00;
            8'h68: v = 8'h00;
            8'h69: v = 8'h00;
            8'h6A: v = 8'h00;
            8'h6B: v = 8'h00;
            8'h6C: v = 8'h00;
            8'h6D: v = 8'h00;
            8'h6E: v = 8'h00;
            8'h6F: v = 8'h00;
            8'h70: v = 8'h00;
            8'h71: v = 8'h00;
            8'h72: v = 8'h00;
            8'h73: v = 8'h00;
            8'h74: v = 8'h00;
            8'h75: v = 8'h00;
            8'h76: v = 8'h00;
            8'h77: v = 8'h00;
            8'h78: v = 8'h00;
            8'h79: v = 8'h00;
            8'h7A: v = 8'h00;
            8'h7B: v = 8'h00;
            8'h7C: v = 8'h00;
            8'h7D: v = 8'h00;
            8'h7E: v = 8'h00;
            8'h7F: v = 8'h00;
            8'h80: v = 8'h00;
            8'h81: v = 8'h00;
            8'h82: v = 8'h00;
            8'h83: v = 8'h00;
            8'h84: v = 8'h00;
            8'h85: v = 8'h00;
            8'h86: v = 8'h00;
            8'h87: v = 8'h00;
            8'h88: v = 8'h00;
            8'h89: v = 8'h00;
            8'h8A: v = 8'h00;
            8'h8B: v = 8'h00;
            8'h8C: v = 8'h00;
            8'h8D: v = 8'h00;
            8'h8E: v = 8'h00;
            8'h8F: v = 8'h00;
            8'h90: v = 8'h00;
            8'h91: v = 8'h00;
            8'h92: v = 8'h00;
            8'h93: v = 8'h00;
            8'h94: v = 8'h00;
            8'h95: v = 8'h00;
            8'h96: v = 8'h00;
            8'h97: v = 8'h00;
            8'h98: v = 8'h00;
            8'h99: v = 8'h00;
            8'h9A: v = 8'h00;
            8'h9B: v = 8'h00;
            8'h9C: v = 8'h00;
            8'h9D: v = 8'h00;
            8'h9E: v = 8'h00;
            8'h9F: v = 8'h00;
            8'hA0: v = 8'hFF;
            8'hA1: v = 8'hFF;
            8'hA2: v = 8'hFF;
            8'hA3: v = 8'hFF;
            8'hA4: v = 8'hFF;
            8'hA5: v = 8'hFF;
            8'hA6: v = 8'hFF;
            8'hA7: v = 8'hFF;
            8'hA8: v = 8'hFF;
            8'hA9: v = 8'hFF;
            8'hAA: v = 8'hFF;
            8'hAB: v = 8'hFF;
            8'hAC: v = 8'hFF;
            8'hAD: v = 8'hFF;
            8'hAE: v = 8'hFF;
            8'hAF: v = 8'hFF;
            8'hB0: v = 8'hFF;
            8'hB1: v = 8'hFF;
            8'hB2: v = 8'hFF;
            8'hB3: v = 8'hFF;
            8'hB4: v = 8'hFF;
            8'hB5: v = 8'hFF;
            8'hB6: v = 8'hFF;
            8'hB7: v = 8'hFF;
            8'hB8: v = 8'hFF;
            8'hB9: v = 8'hFF;
            8'hBA: v = 8'hFF;
            8'hBB: v = 8'hFF;
            8'hBC: v = 8'hFF;
            8'hBD: v = 8'hFF;
            8'hBE: v = 8'hFF;
            8'hBF: v = 8'hFF;
            8'hC0: v = 8'h00;
            8'hC1: v = 8'h00;
            8'hC2: v = 8'h00;
            8'hC3: v = 8'h00;
            8'hC4: v = 8'h00;
            8'hC5: v = 8'h00;
            8'hC6: v = 8'h00;
            8'hC7: v = 8'h00;
            8'hC8: v = 8'h00;
            8'hC9: v = 8'h00;
            8'hCA: v = 8'h00;
            8'hCB: v = 8'h00;
            8'hCC: v = 8'h00;
            8'hCD: v = 8'h00;
            8'hCE: v = 8'h00;
            8'hCF: v = 8'h00;
            8'hD0: v = 8'h00;
            8'hD1: v = 8'h00;
            8'hD2: v = 8'h00;
            8'hD3: v = 8'h00;
            8'hD4: v = 8'h00;
            8'hD5: v = 8'h00;
            8'hD6: v = 8'h00;
            8'hD7: v = 8'h00;
            8'hD8: v = 8'h00;
            8'hD9: v = 8'h00;
            8'hDA: v = 8'h00;
            8'hDB: v = 8'h00;
            8'hDC: v = 8'h00;
            8'hDD: v = 8'h00;
            8'hDE: v = 8'h00;
            8'hDF: v = 8'h00;
            8'hE0: v = 8'h00;
            8'hE1: v = 8'h00;
            8'hE2: v = 8'h00;
            8'hE3: v = 8'h00;
            8'hE4: v = 8'h00;
            8'hE5: v = 8'h00;
            8'hE6: v = 8'h00;
            8'hE7: v = 8'h00;
            8'hE8: v = 8'h00;
            8'hE9: v = 8'h00;
            8'hEA: v = 8'h00;
            8'hEB: v = 8'h00;
            8'hEC: v = 8'h00;
            8'hED: v = 8'h00;
            8'hEE: v = 8'h00;
            8'hEF: v = 8'h00;
            8'hF0: v = 8'h00;
            8'hF1: v = 8'h00;
            8'hF2: v = 8'h00;
            8'hF3: v = 8'h00;
            8'hF4: v = 8'h00;
            8'hF5: v = 8'h00;
            8'hF6: v = 8'h00;
            8'hF7: v = 8'h00;
            8'hF8: v = 8'h00;
            8'hF9: v = 8'h00;
            8'hFA: v = 8'h00;
            8'hFB: v = 8'h00;
            8'hFC: v = 8'h00;
            8'hFD: v = 8'h00;
            8'hFE: v = 8'h00;
            8'hFF: v = 8'h00;
        endcase
    assign Q = (~E1N & ~E2N) ? v : 8'bz;
endmodule

// ATR（63S281A）：ポートの属性。番地は bit 3–0 ポート、bit 4 向き（1 で書込み）、bit 7–5 FORMAT。出力は bit 0 SONLY、1 ADDR、2 FLAG、3 OKD、4 OKN、5 W16、6 F4、7 TWO。
module prom_atr (
    input  wire [7:0] A,
    input  wire       E1N,
    input  wire       E2N,
    output wire [7:0] Q
);
    reg [7:0] v;
    always @*
        case (A)
            8'h00: v = 8'h1B;
            8'h01: v = 8'h04;
            8'h02: v = 8'h0E;
            8'h03: v = 8'h04;
            8'h04: v = 8'h04;
            8'h05: v = 8'h04;
            8'h06: v = 8'h00;
            8'h07: v = 8'h18;
            8'h08: v = 8'h1A;
            8'h09: v = 8'h9A;
            8'h0A: v = 8'h1C;
            8'h0B: v = 8'h1C;
            8'h0C: v = 8'h1C;
            8'h0D: v = 8'h1C;
            8'h0E: v = 8'h1C;
            8'h0F: v = 8'h1C;
            8'h10: v = 8'h1B;
            8'h11: v = 8'h04;
            8'h12: v = 8'h0E;
            8'h13: v = 8'h04;
            8'h14: v = 8'h04;
            8'h15: v = 8'h1C;
            8'h16: v = 8'h18;
            8'h17: v = 8'h00;
            8'h18: v = 8'h02;
            8'h19: v = 8'h82;
            8'h1A: v = 8'h04;
            8'h1B: v = 8'h1C;
            8'h1C: v = 8'h1C;
            8'h1D: v = 8'h1C;
            8'h1E: v = 8'h1C;
            8'h1F: v = 8'h1C;
            8'h20: v = 8'h3B;
            8'h21: v = 8'h3C;
            8'h22: v = 8'h26;
            8'h23: v = 8'h24;
            8'h24: v = 8'h3C;
            8'h25: v = 8'h24;
            8'h26: v = 8'h20;
            8'h27: v = 8'h20;
            8'h28: v = 8'h22;
            8'h29: v = 8'hA2;
            8'h2A: v = 8'h24;
            8'h2B: v = 8'h3C;
            8'h2C: v = 8'h3C;
            8'h2D: v = 8'h3C;
            8'h2E: v = 8'h3C;
            8'h2F: v = 8'h3C;
            8'h30: v = 8'h3B;
            8'h31: v = 8'h3C;
            8'h32: v = 8'h36;
            8'h33: v = 8'h3C;
            8'h34: v = 8'h24;
            8'h35: v = 8'h24;
            8'h36: v = 8'h20;
            8'h37: v = 8'h20;
            8'h38: v = 8'h22;
            8'h39: v = 8'hA2;
            8'h3A: v = 8'h24;
            8'h3B: v = 8'h3C;
            8'h3C: v = 8'h3C;
            8'h3D: v = 8'h3C;
            8'h3E: v = 8'h3C;
            8'h3F: v = 8'h3C;
            8'h40: v = 8'h1B;
            8'h41: v = 8'h04;
            8'h42: v = 8'h0E;
            8'h43: v = 8'h04;
            8'h44: v = 8'h04;
            8'h45: v = 8'h04;
            8'h46: v = 8'h00;
            8'h47: v = 8'h18;
            8'h48: v = 8'h1A;
            8'h49: v = 8'h9A;
            8'h4A: v = 8'h1C;
            8'h4B: v = 8'h1C;
            8'h4C: v = 8'h1C;
            8'h4D: v = 8'h1C;
            8'h4E: v = 8'h1C;
            8'h4F: v = 8'h1C;
            8'h50: v = 8'h3B;
            8'h51: v = 8'h3C;
            8'h52: v = 8'h36;
            8'h53: v = 8'h3C;
            8'h54: v = 8'h24;
            8'h55: v = 8'h24;
            8'h56: v = 8'h20;
            8'h57: v = 8'h20;
            8'h58: v = 8'h22;
            8'h59: v = 8'hA2;
            8'h5A: v = 8'h24;
            8'h5B: v = 8'h3C;
            8'h5C: v = 8'h3C;
            8'h5D: v = 8'h3C;
            8'h5E: v = 8'h3C;
            8'h5F: v = 8'h3C;
            8'h60: v = 8'h3B;
            8'h61: v = 8'h3C;
            8'h62: v = 8'h26;
            8'h63: v = 8'h24;
            8'h64: v = 8'h3C;
            8'h65: v = 8'h24;
            8'h66: v = 8'h20;
            8'h67: v = 8'h20;
            8'h68: v = 8'h22;
            8'h69: v = 8'hA2;
            8'h6A: v = 8'h24;
            8'h6B: v = 8'h3C;
            8'h6C: v = 8'h3C;
            8'h6D: v = 8'h3C;
            8'h6E: v = 8'h3C;
            8'h6F: v = 8'h3C;
            8'h70: v = 8'h1B;
            8'h71: v = 8'h04;
            8'h72: v = 8'h0E;
            8'h73: v = 8'h04;
            8'h74: v = 8'h04;
            8'h75: v = 8'h1C;
            8'h76: v = 8'h18;
            8'h77: v = 8'h00;
            8'h78: v = 8'h02;
            8'h79: v = 8'h82;
            8'h7A: v = 8'h04;
            8'h7B: v = 8'h1C;
            8'h7C: v = 8'h1C;
            8'h7D: v = 8'h1C;
            8'h7E: v = 8'h1C;
            8'h7F: v = 8'h1C;
            8'h80: v = 8'h7B;
            8'h81: v = 8'h7C;
            8'h82: v = 8'h66;
            8'h83: v = 8'h64;
            8'h84: v = 8'h7C;
            8'h85: v = 8'h64;
            8'h86: v = 8'h60;
            8'h87: v = 8'h60;
            8'h88: v = 8'h62;
            8'h89: v = 8'hE2;
            8'h8A: v = 8'h64;
            8'h8B: v = 8'h7C;
            8'h8C: v = 8'h7C;
            8'h8D: v = 8'h7C;
            8'h8E: v = 8'h7C;
            8'h8F: v = 8'h7C;
            8'h90: v = 8'h5B;
            8'h91: v = 8'h44;
            8'h92: v = 8'h4E;
            8'h93: v = 8'h44;
            8'h94: v = 8'h44;
            8'h95: v = 8'h5C;
            8'h96: v = 8'h58;
            8'h97: v = 8'h40;
            8'h98: v = 8'h42;
            8'h99: v = 8'hC2;
            8'h9A: v = 8'h44;
            8'h9B: v = 8'h5C;
            8'h9C: v = 8'h5C;
            8'h9D: v = 8'h5C;
            8'h9E: v = 8'h5C;
            8'h9F: v = 8'h5C;
            8'hA0: v = 8'h3B;
            8'hA1: v = 8'h3C;
            8'hA2: v = 8'h26;
            8'hA3: v = 8'h24;
            8'hA4: v = 8'h3C;
            8'hA5: v = 8'h24;
            8'hA6: v = 8'h20;
            8'hA7: v = 8'h20;
            8'hA8: v = 8'h22;
            8'hA9: v = 8'hA2;
            8'hAA: v = 8'h24;
            8'hAB: v = 8'h3C;
            8'hAC: v = 8'h3C;
            8'hAD: v = 8'h3C;
            8'hAE: v = 8'h3C;
            8'hAF: v = 8'h3C;
            8'hB0: v = 8'h3B;
            8'hB1: v = 8'h3C;
            8'hB2: v = 8'h36;
            8'hB3: v = 8'h3C;
            8'hB4: v = 8'h24;
            8'hB5: v = 8'h24;
            8'hB6: v = 8'h20;
            8'hB7: v = 8'h20;
            8'hB8: v = 8'h22;
            8'hB9: v = 8'hA2;
            8'hBA: v = 8'h24;
            8'hBB: v = 8'h3C;
            8'hBC: v = 8'h3C;
            8'hBD: v = 8'h3C;
            8'hBE: v = 8'h3C;
            8'hBF: v = 8'h3C;
            8'hC0: v = 8'h03;
            8'hC1: v = 8'h04;
            8'hC2: v = 8'h06;
            8'hC3: v = 8'h04;
            8'hC4: v = 8'h04;
            8'hC5: v = 8'h04;
            8'hC6: v = 8'h00;
            8'hC7: v = 8'h00;
            8'hC8: v = 8'h02;
            8'hC9: v = 8'h82;
            8'hCA: v = 8'h04;
            8'hCB: v = 8'h04;
            8'hCC: v = 8'h04;
            8'hCD: v = 8'h04;
            8'hCE: v = 8'h04;
            8'hCF: v = 8'h04;
            8'hD0: v = 8'h03;
            8'hD1: v = 8'h04;
            8'hD2: v = 8'h06;
            8'hD3: v = 8'h04;
            8'hD4: v = 8'h04;
            8'hD5: v = 8'h04;
            8'hD6: v = 8'h00;
            8'hD7: v = 8'h00;
            8'hD8: v = 8'h02;
            8'hD9: v = 8'h82;
            8'hDA: v = 8'h04;
            8'hDB: v = 8'h04;
            8'hDC: v = 8'h04;
            8'hDD: v = 8'h04;
            8'hDE: v = 8'h04;
            8'hDF: v = 8'h04;
            8'hE0: v = 8'h03;
            8'hE1: v = 8'h04;
            8'hE2: v = 8'h06;
            8'hE3: v = 8'h04;
            8'hE4: v = 8'h04;
            8'hE5: v = 8'h04;
            8'hE6: v = 8'h00;
            8'hE7: v = 8'h00;
            8'hE8: v = 8'h02;
            8'hE9: v = 8'h82;
            8'hEA: v = 8'h04;
            8'hEB: v = 8'h04;
            8'hEC: v = 8'h04;
            8'hED: v = 8'h04;
            8'hEE: v = 8'h04;
            8'hEF: v = 8'h04;
            8'hF0: v = 8'h03;
            8'hF1: v = 8'h04;
            8'hF2: v = 8'h06;
            8'hF3: v = 8'h04;
            8'hF4: v = 8'h04;
            8'hF5: v = 8'h04;
            8'hF6: v = 8'h00;
            8'hF7: v = 8'h00;
            8'hF8: v = 8'h02;
            8'hF9: v = 8'h82;
            8'hFA: v = 8'h04;
            8'hFB: v = 8'h04;
            8'hFC: v = 8'h04;
            8'hFD: v = 8'h04;
            8'hFE: v = 8'h04;
            8'hFF: v = 8'h04;
        endcase
    assign Q = (~E1N & ~E2N) ? v : 8'bz;
endmodule

`default_nettype wire
