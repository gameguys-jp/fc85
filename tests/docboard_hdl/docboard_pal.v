// DOC 子基板の PAL の式（生成したファイル。手で直さない）。
//
// 元は tools/docboard/pal/docboard.pal（PALASM の式。docs/spec/docboard.md）。作り直すには、リポジトリの根で
// `py tools/docboard/docboard_logic.py --verilog` を実行する。今の式と同じかは `py -m unittest discover -s tools/docboard` で確かめる。
//
// 1 つの PAL を 1 つの module にし、口はピン（名前は式のまま、ピンの値）。出力は反転する（`/X := 積和` のピン X
// は積和の否定）。ピン 1 のクロック（DRC は RAS：DOC の RAS̄ の反転）は、その縁（clk）と許可（ce）に直した（ce は
// 1）。登録出力の電源投入時の値は INIT_<名前>（既定 1）。つなぎ方は tests/docboard_hdl/docboard.v。

`timescale 1ns / 1ps
`default_nettype none

// DRC（PAL16R6A）  DOC 子基板の波形 RAM の窓の段。クロックは RAS（DOC の RAS̄ を 74HCT04 で反転したもの）で、DOC の RAS̄ の立下りごとに、そのサイクルが E High の窓のどれかを登録する。E と B 基板の S1N（P2A が窓を取った）・BCN（68000 のブリッジが窓を取った）・RDHN（P2A の預かりが書込み）・RW（68000 の R/W）は、E High の RAS̄↓ では、E は 125 ns、ほかは 480 ns 以上前から変わらない。E Low の RAS̄↓ では S1N・BCN が変わりうるが、どの式も E で切るので値は決まる。BLK は E High で P2A の窓でないサイクル（74S32 で DOC の CAS̄ と OR して波形 RAM の CAS̄ を止める）、WEN は P2A の書込みのサイクル（波形 RAM の WE̅。早い書込み）、PRD は P2A の読出しのサイクル（74LS00 で遅延線の 300 ns の口と NAND して U58 のクロック）、BWCN は 68000 の書込みのサイクル、BRD は 68000 の読出しのサイクル（74LS00 で E と NAND してブリッジの読出しのラッチのクロック）。PDON は U50 の 74LS244（AD のバスへ）、BWEN は B 基板のブリッジの 74LS245 の /G で、そのサイクルの E High の間（RAS̄↓ の後から E の立下りまで）だけ L（docs/spec/docboard.md §03）
module doc_drc #(
    parameter INIT_BLK = 1'b1,
    parameter INIT_WEN = 1'b1,
    parameter INIT_PRD = 1'b1,
    parameter INIT_BWCN = 1'b1,
    parameter INIT_BRD = 1'b1
) (
    input  wire clk,   // 16 MHz（ピン 1 の RAS はこの縁と ce に直した）
    input  wire ce,    // この縁で RAS が立ち上がる
    input  wire E,     // ピン 2、入力
    input  wire S1N,   // ピン 3、入力
    input  wire BCN,   // ピン 4、入力
    input  wire RDHN,  // ピン 5、入力
    input  wire RW,    // ピン 6、入力
    output wire PDON,  // ピン 12、組合せの出力
    output wire BLK,   // ピン 13、登録出力
    output wire WEN,   // ピン 14、登録出力
    output wire PRD,   // ピン 15、登録出力
    output wire BWCN,  // ピン 16、登録出力
    output wire BRD,   // ピン 17、登録出力
    output wire BWEN   // ピン 19、組合せの出力
);
    assign PDON = ~(1'b0
        | (E & ~WEN)
    );
    assign BWEN = ~(1'b0
        | (E & ~BWCN)
    );
    reg BLK_q = INIT_BLK;
    reg WEN_q = INIT_WEN;
    reg PRD_q = INIT_PRD;
    reg BWCN_q = INIT_BWCN;
    reg BRD_q = INIT_BRD;
    always @(posedge clk)
        if (ce) begin
            BLK_q <= ~(1'b0
                | (~E)
                | (~S1N)
            );
            WEN_q <= ~(1'b0
                | (E & ~S1N & RDHN)
            );
            PRD_q <= ~(1'b0
                | (~E)
                | (S1N)
                | (RDHN)
            );
            BWCN_q <= ~(1'b0
                | (E & ~BCN & ~RW)
            );
            BRD_q <= ~(1'b0
                | (~E)
                | (BCN)
                | (~RW)
            );
        end
    assign BLK = BLK_q;
    assign WEN = WEN_q;
    assign PRD = PRD_q;
    assign BWCN = BWCN_q;
    assign BRD = BRD_q;
endmodule

`default_nettype wire
