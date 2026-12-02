// A 基板の映像の部の PAL の式（生成したファイル。手で直さない）。
//
// 元は tools/video/pal/video.pal（PALASM の式。docs/spec/video.md）。作り直すには、リポジトリの根で
// `py tools/video/video_logic.py --verilog` を実行する。今の式と同じかは `py -m unittest discover -s tools/video` で確かめる。
//
// 1 つの PAL を 1 つの module にし、口はピン（名前は式のまま、ピンの値）。出力は反転する（`/X := 積和` のピン X
// は積和の否定）。ピン 1 のクロックは、その縁（clk）と許可（ce）に直した（VTM は 21.47727 MHz、VLD・VIQ・VSY は
// DCK、ABR・VPC・VPR は 16 MHz。ce は 1）。登録出力の電源投入時の値は INIT_<名前>（既定 1）。つなぎ方は
// tests/video_hdl/video.v。

`timescale 1ns / 1ps
`default_nettype none

// VTM（TIBPAL16R8-15C）  VRAM の時刻。映像系の 21.47727 MHz（C21）の立上りごと。P1・P0 は 4 分周の数（P1 が ACRTC の 2CLK。立下りがメモリサイクルの頭と中ほど）、P2 はメモリサイクルの後半の印で、前半・後半とも 3 つ目の立上りで ACRTC の MCYC（前半 L）を取り直し、4 つ目で反転する。位相 φ＝4·P2＋2·P1＋P0（頭の立上りが 0）。RAS（RASN）は φ3〜7、読出しの CAS（CASN）は φ5〜0、書込みは φ6〜0（WE は φ3〜7。早い書込み）、HSYNC が L（リフレッシュと属性のサイクル）では CAS を出さない。描画の読出し（DRAW L、MRD H）では DRAM の Dout から MAD への緩衝器（BUFN。74S244）を φ6〜0 で出し、CAS と一緒に戻す（ACRTC の読出しの保持 tMRDH のため。日立の応用資料も緩衝器を CAS で開く）。番地のラッチ（74S373×2）の出力は、行（MAD7–0）を P2 が L の間、列（MAD15–8）を COEN（P2 の反転）が L の間に出す（docs/spec/video.md §03）
module vid_vtm #(
    parameter INIT_P0 = 1'b1,
    parameter INIT_P1 = 1'b1,
    parameter INIT_P2 = 1'b1,
    parameter INIT_RASN = 1'b1,
    parameter INIT_CASN = 1'b1,
    parameter INIT_WEN = 1'b1,
    parameter INIT_BUFN = 1'b1,
    parameter INIT_COEN = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の C21 はこの縁と ce に直した）
    input  wire ce,     // この縁で C21 が立ち上がる
    input  wire MCYC,   // ピン 2、入力
    input  wire MRD,    // ピン 3、入力
    input  wire DRAW,   // ピン 4、入力
    input  wire HSYNC,  // ピン 5、入力
    output wire P0,     // ピン 12、登録出力
    output wire P1,     // ピン 13、登録出力
    output wire P2,     // ピン 14、登録出力
    output wire RASN,   // ピン 15、登録出力
    output wire CASN,   // ピン 16、登録出力
    output wire WEN,    // ピン 17、登録出力
    output wire BUFN,   // ピン 18、登録出力
    output wire COEN    // ピン 19、登録出力
);
    reg P0_q = INIT_P0;
    reg P1_q = INIT_P1;
    reg P2_q = INIT_P2;
    reg RASN_q = INIT_RASN;
    reg CASN_q = INIT_CASN;
    reg WEN_q = INIT_WEN;
    reg BUFN_q = INIT_BUFN;
    reg COEN_q = INIT_COEN;
    always @(posedge clk)
        if (ce) begin
            P0_q <= ~(1'b0
                | (P0)
            );
            P1_q <= ~(1'b0
                | (P1 & P0)
                | (~P1 & ~P0)
            );
            P2_q <= ~(1'b0
                | (~P1 & ~P2)
                | (P1 & ~P0 & ~MCYC)
                | (P1 & P0 & P2)
            );
            RASN_q <= ~(1'b0
                | (~P2 & P1)
                | (P2 & ~P1)
                | (P2 & ~P0)
            );
            CASN_q <= ~(1'b0
                | (P2 & ~P1 & ~P0 & MRD & HSYNC)
                | (P2 & ~P1 & P0 & ~MRD & HSYNC)
                | (~CASN & P2 & ~P1 & P0)
                | (~CASN & P2 & P1)
            );
            WEN_q <= ~(1'b0
                | (~P2 & P1 & ~MRD)
                | (P2 & ~P1 & ~MRD)
                | (P2 & ~P0 & ~MRD)
            );
            BUFN_q <= ~(1'b0
                | (P2 & ~P1 & P0 & MRD & ~DRAW & HSYNC)
                | (~BUFN & P2 & P1)
            );
            COEN_q <= ~(1'b0
                | (~P1 & P2)
                | (P1 & ~P0 & MCYC)
                | (P1 & P0 & ~P2)
            );
        end
    assign P0 = P0_q;
    assign P1 = P1_q;
    assign P2 = P2_q;
    assign RASN = RASN_q;
    assign CASN = CASN_q;
    assign WEN = WEN_q;
    assign BUFN = BUFN_q;
    assign COEN = COEN_q;
endmodule

// ABR（PAL16R8A）  ACRTC のブリッジの調停。16 MHz の縁（C16）ごと。CPU の要求（AS・SEL。SEL は ADC が窓と番地と幅から作る）は偶数の縁（CLK8 が L の縁）でだけ見る。CQ（CQN）は CPU の CS の登録で、AS が戻るまで保つ。CS のピンは、CQN を C16N の立上り（半周期後）で 74S74 に取り直し、74S32 で ASN と OR したもの（CPU の書込みの R/W のセットアップ 50 ns のため）。WQ（WQN）は CQ と同じ縁で取る書込みの印（CPU の D の 74LS245 を CQ の戻りまで開き、ACRTC が CS の立上りで取る値を保つ）。Fabric の DACK（B 基板の P1A の DACKN が DKFN で届く）は、R/W と RS の切替（FS。74S157 の選択）を出してから 2 縁後に ACRTC の DACK（FON）にし、DKFN が戻ったのを見た縁で戻す。FS は FO の戻りの 1 縁後に、FSD（FS の 1 縁遅れ）はさらに 1 縁後に戻り、CQ は FS も FSD も戻ってから立てる（どちらも R/W のセットアップ 50 ns のため）。同じ縁に両方が来れば CPU が先。Fabric の読出しの値は、ACRTC の D から 74LS373×2 のラッチ（RL が H の間は通す）で取り、同期化した DTACK（DTS）を見た縁で閉じ、ラッチの出力（RHN）を FO の縁から、FO の戻りの 3 縁後より後の最初の q0 の縁（IL が取り込む SCLK）まで FD に出す。Fabric の書込みは FD から 74LS244×2（FWN）で、FO の縁から FO の戻りの 1 縁後まで（docs/spec/video.md §04）
module vid_abr #(
    parameter INIT_CQN = 1'b1,
    parameter INIT_FSN = 1'b1,
    parameter INIT_FSDN = 1'b1,
    parameter INIT_FON = 1'b1,
    parameter INIT_RL = 1'b1,
    parameter INIT_RHN = 1'b1,
    parameter INIT_FWN = 1'b1,
    parameter INIT_WQN = 1'b1
) (
    input  wire clk,   // 16 MHz（ピン 1 の C16 はこの縁と ce に直した）
    input  wire ce,    // この縁で C16 が立ち上がる
    input  wire CLK8,  // ピン 2、入力
    input  wire F0,    // ピン 3、入力
    input  wire ASN,   // ピン 4、入力
    input  wire SELN,  // ピン 5、入力
    input  wire DKFN,  // ピン 6、入力
    input  wire OPW,   // ピン 7、入力
    input  wire DTS,   // ピン 8、入力
    input  wire RW,    // ピン 9、入力
    output wire CQN,   // ピン 12、登録出力
    output wire FSN,   // ピン 13、登録出力
    output wire FSDN,  // ピン 14、登録出力
    output wire FON,   // ピン 15、登録出力
    output wire RL,    // ピン 16、登録出力
    output wire RHN,   // ピン 17、登録出力
    output wire FWN,   // ピン 18、登録出力
    output wire WQN    // ピン 19、登録出力
);
    reg CQN_q = INIT_CQN;
    reg FSN_q = INIT_FSN;
    reg FSDN_q = INIT_FSDN;
    reg FON_q = INIT_FON;
    reg RL_q = INIT_RL;
    reg RHN_q = INIT_RHN;
    reg FWN_q = INIT_FWN;
    reg WQN_q = INIT_WQN;
    always @(posedge clk)
        if (ce) begin
            CQN_q <= ~(1'b0
                | (~CLK8 & ~ASN & ~SELN & ~CQN)
                | (~CLK8 & ~ASN & ~SELN & FSN & FSDN)
                | (CLK8 & ~CQN)
            );
            FSN_q <= ~(1'b0
                | (~DKFN & CQN & CLK8)
                | (~DKFN & CQN & ASN)
                | (~DKFN & CQN & SELN)
                | (~DKFN & CQN & ~FSDN)
                | (~FSN & ~DKFN)
                | (~FSN & ~FON)
            );
            FSDN_q <= ~(1'b0
                | (~FSN)
            );
            FON_q <= ~(1'b0
                | (~DKFN & ~FSN & ~FSDN)
            );
            RL_q <= ~(1'b0
                | (~FON & ~OPW & DTS)
                | (~RL & ~RHN)
            );
            RHN_q <= ~(1'b0
                | (~DKFN & ~FSN & ~FSDN & ~OPW)
                | (~RHN & CLK8)
                | (~RHN & ~F0)
                | (~RHN & ~FSN)
                | (~RHN & ~FSDN)
            );
            FWN_q <= ~(1'b0
                | (~DKFN & ~FSN & ~FSDN & OPW)
                | (~FSN & ~FON & OPW)
            );
            WQN_q <= ~(1'b0
                | (~CLK8 & ~ASN & ~SELN & ~RW & ~CQN)
                | (~CLK8 & ~ASN & ~SELN & ~RW & FSN & FSDN)
                | (CLK8 & ~WQN)
            );
        end
    assign CQN = CQN_q;
    assign FSN = FSN_q;
    assign FSDN = FSDN_q;
    assign FON = FON_q;
    assign RL = RL_q;
    assign RHN = RHN_q;
    assign FWN = FWN_q;
    assign WQN = WQN_q;
endmodule

// ADC（PAL16L8A）  ACRTC の窓の解読と CPU への答え。組合せ。WINN は 74LS138 の ACRTC の窓（hostbus.md §04）、Z1・Z2 は 74S260 の 5 入力の NOR（A6–A2、A11–A7 がどれも L で H）。SEL（SELN）は、窓の中の AR・SR（A1＝0）とデータ（A1＝1）の番地で、読出しは語（UDS・LDS が両方 L）のとき、書込みは幅によらず（UDS・LDS は S4 の後に下がるので、S4 の縁では幅が分からない。バイトの書込みは 68000 が同じバイトを両方のレーンに出すので、ACRTC には語の書込みとして届く）。CPU の D と ACRTC の D の間の 74LS245×2 の許可（CBN）は、CQ の間で、読出しは AS が戻るまで、書込みは CQ が戻るまで（WQ）。向き（DIR）は WQN（H で ACRTC から CPU へ。AS の後に R/W が戻っても向きを変えない）。DTACK（IODTKN）とブリッジの待ちの印（BRGN。DR-079）は、CQ の間に AS が L で語のアクセスのときだけ、開放コレクタの代わりに 3 ステートで L を出す
module vid_adc (
    input  wire WINN,    // ピン 1、入力
    input  wire Z1,      // ピン 2、入力
    input  wire Z2,      // ピン 3、入力
    input  wire RW,      // ピン 4、入力
    input  wire UDSN,    // ピン 5、入力
    input  wire LDSN,    // ピン 6、入力
    input  wire ASN,     // ピン 7、入力
    input  wire CQN,     // ピン 8、入力
    input  wire ACDTN,   // ピン 9、入力
    input  wire WQN,     // ピン 11、入力
    output wire SELN,    // ピン 12、組合せの出力
    output wire CBN,     // ピン 13、組合せの出力
    output wire IODTKN,  // ピン 14、組合せの出力
    output wire BRGN     // ピン 15、組合せの出力
);
    assign SELN = ~(1'b0
        | (~WINN & Z1 & Z2 & ~RW)
        | (~WINN & Z1 & Z2 & ~UDSN & ~LDSN)
    );
    assign CBN = ~(1'b0
        | (~CQN & ~ASN)
        | (~CQN & ~WQN)
    );
    wire IODTKN_v = ~(1'b0
        | (~CQN)
    );
    assign IODTKN = (~CQN & ~ASN & ~ACDTN & ~UDSN & ~LDSN) ? IODTKN_v : 1'bz;
    wire BRGN_v = ~(1'b0
        | (~CQN)
    );
    assign BRGN = (~CQN & ~ASN & ~UDSN & ~LDSN) ? BRGN_v : 1'bz;
endmodule

// VLD（PAL20R8A）  表示の読出しの段取り。ドットの時刻 DCK（VTM の P1 を 21.47727 MHz の立上りで 74S74 に取り直したもの。φ3 と φ7 で立ち上がる 2CLK の周期）ごと。VQ（VQN）はメモリサイクルの前半の縁（P2 が L）で、そのサイクルが表示の読出し（AS があり〔AV。74S74 を AS で立て COEN↑ で消す〕、DRAW H、MRD H、HSYNC H）かを取り、後半の縁では保つ。74LS377×2（表示のラッチ）の /G で、COEN↑（次のサイクルの φ0）で DRAM の Dout を取る。横のズームの繰り返しのダミーサイクルは AS がないので取らない。W1〜W3 は VQ の後半の縁からの遅れ、S0（S0N）は 74LS194×4 に語を入れる印で、属性の HSD に応じて VQ の縁の 5−HSD 縁後に入れる（S0 の 1 縁後）。C1・B1 は CUD1・CUD2 と DISP1・DISP2 の OR を取り、74LS175 で 1 縁遅らせて（C2・B2）画素とそろえる。B3（B3N）は B2 の 1 縁遅れで、画素のレジスタ（74LS374×2）の /OE。表示の外では RGB を出さない（docs/spec/video.md §05）
module vid_vld #(
    parameter INIT_VQN = 1'b1,
    parameter INIT_W1N = 1'b1,
    parameter INIT_W2N = 1'b1,
    parameter INIT_W3N = 1'b1,
    parameter INIT_S0N = 1'b1,
    parameter INIT_C1N = 1'b1,
    parameter INIT_B1N = 1'b1,
    parameter INIT_B3N = 1'b1
) (
    input  wire clk,     // 16 MHz（ピン 1 の DCK はこの縁と ce に直した）
    input  wire ce,      // この縁で DCK が立ち上がる
    input  wire AV,      // ピン 2、入力
    input  wire DRAW,    // ピン 3、入力
    input  wire MRD,     // ピン 4、入力
    input  wire HSYNC,   // ピン 5、入力
    input  wire P2,      // ピン 6、入力
    input  wire HSD1,    // ピン 7、入力
    input  wire HSD0,    // ピン 8、入力
    input  wire CUD1N,   // ピン 9、入力
    input  wire CUD2N,   // ピン 10、入力
    input  wire DISP1N,  // ピン 11、入力
    input  wire DISP2N,  // ピン 14、入力
    output wire VQN,     // ピン 15、登録出力
    output wire W1N,     // ピン 16、登録出力
    output wire W2N,     // ピン 17、登録出力
    output wire W3N,     // ピン 18、登録出力
    output wire S0N,     // ピン 19、登録出力
    output wire C1N,     // ピン 20、登録出力
    output wire B1N,     // ピン 21、登録出力
    output wire B3N,     // ピン 22、登録出力
    input  wire B2       // ピン 23、入力
);
    reg VQN_q = INIT_VQN;
    reg W1N_q = INIT_W1N;
    reg W2N_q = INIT_W2N;
    reg W3N_q = INIT_W3N;
    reg S0N_q = INIT_S0N;
    reg C1N_q = INIT_C1N;
    reg B1N_q = INIT_B1N;
    reg B3N_q = INIT_B3N;
    always @(posedge clk)
        if (ce) begin
            VQN_q <= ~(1'b0
                | (~P2 & AV & DRAW & MRD & HSYNC)
                | (P2 & ~VQN)
            );
            W1N_q <= ~(1'b0
                | (P2 & ~VQN)
            );
            W2N_q <= ~(1'b0
                | (~W1N)
            );
            W3N_q <= ~(1'b0
                | (~W2N)
            );
            S0N_q <= ~(1'b0
                | (HSD1 & HSD0 & P2 & ~VQN)
                | (HSD1 & ~HSD0 & ~W1N)
                | (~HSD1 & HSD0 & ~W2N)
                | (~HSD1 & ~HSD0 & ~W3N)
            );
            C1N_q <= ~(1'b0
                | (~CUD1N)
                | (~CUD2N)
            );
            B1N_q <= ~(1'b0
                | (~DISP1N)
                | (~DISP2N)
            );
            B3N_q <= ~(1'b0
                | (B2)
            );
        end
    assign VQN = VQN_q;
    assign W1N = W1N_q;
    assign W2N = W2N_q;
    assign W3N = W3N_q;
    assign S0N = S0N_q;
    assign C1N = C1N_q;
    assign B1N = B1N_q;
    assign B3N = B3N_q;
endmodule

// FAD（PAL16L8A）  表のパレットの番地。組合せ。FS（FSN。VPC）が出ていれば CPU・写しの番地 BA（74LS157 の出力）、出ていなければ画素の番号（74LS194×4 の QA。Q3–Q0）を、カーソル（C2）なら反転し、属性の BLINK1 なら bit 3 を 0 にしたもの（DR-069）。番地の bit の並びは読みも書きも同じ式を通るので、どの番地に入るかは問わない（docs/spec/video.md §05）
module vid_fad (
    input  wire Q0,      // ピン 1、入力
    input  wire Q1,      // ピン 2、入力
    input  wire Q2,      // ピン 3、入力
    input  wire Q3,      // ピン 4、入力
    input  wire C2,      // ピン 5、入力
    input  wire BLINK1,  // ピン 6、入力
    input  wire BA0,     // ピン 7、入力
    input  wire BA1,     // ピン 8、入力
    input  wire BA2,     // ピン 9、入力
    input  wire BA3,     // ピン 11、入力
    output wire FA0,     // ピン 12、組合せの出力
    input  wire FSN,     // ピン 13、入力
    output wire FA3,     // ピン 17、組合せの出力
    output wire FA2,     // ピン 18、組合せの出力
    output wire FA1      // ピン 19、組合せの出力
);
    assign FA0 = ~(1'b0
        | (~FSN & ~BA0)
        | (FSN & ~Q0 & ~C2)
        | (FSN & Q0 & C2)
    );
    assign FA1 = ~(1'b0
        | (~FSN & ~BA1)
        | (FSN & ~Q1 & ~C2)
        | (FSN & Q1 & C2)
    );
    assign FA2 = ~(1'b0
        | (~FSN & ~BA2)
        | (FSN & ~Q2 & ~C2)
        | (FSN & Q2 & C2)
    );
    assign FA3 = ~(1'b0
        | (~FSN & ~BA3)
        | (FSN & BLINK1)
        | (FSN & ~Q3 & ~C2)
        | (FSN & Q3 & C2)
    );
endmodule

// VIQ（PAL16R8A）  ラスタの番号と縦の帰線。DCK ごと。HSQ は前の縁の HSYNC で、HSYNC が H から L になった縁（ラスタの頭）に HSP を 1 縁出す（LINE の 74LS163×2 の ENP・ENT）。VSQ はラスタの頭ごとの VSYNC で、VSYNC が L になって最初のラスタの頭に CLRN を 1 縁出す（74LS163 の同期の /CLR と L8）。L8 は LINE の bit 8（下の 8 bit の RCO で反転）。DL（DLN）はそのラスタに DISP1 があったかで、ラスタの頭で VB（縦の帰線のレベル。前のラスタに DISP1 がなかった）に移し、VB が立つラスタの頭に VBE（VBEN）を 1 縁出す（docs/spec/video.md §07）
module vid_viq #(
    parameter INIT_HSQ = 1'b1,
    parameter INIT_HSP = 1'b1,
    parameter INIT_VSQ = 1'b1,
    parameter INIT_CLRN = 1'b1,
    parameter INIT_L8 = 1'b1,
    parameter INIT_DLN = 1'b1,
    parameter INIT_VB = 1'b1,
    parameter INIT_VBEN = 1'b1
) (
    input  wire clk,     // 16 MHz（ピン 1 の DCK はこの縁と ce に直した）
    input  wire ce,      // この縁で DCK が立ち上がる
    input  wire HSYNC,   // ピン 2、入力
    input  wire VSYNC,   // ピン 3、入力
    input  wire DISP1N,  // ピン 4、入力
    input  wire LRCO,    // ピン 5、入力
    output wire HSQ,     // ピン 12、登録出力
    output wire HSP,     // ピン 13、登録出力
    output wire VSQ,     // ピン 14、登録出力
    output wire CLRN,    // ピン 15、登録出力
    output wire L8,      // ピン 16、登録出力
    output wire DLN,     // ピン 17、登録出力
    output wire VB,      // ピン 18、登録出力
    output wire VBEN     // ピン 19、登録出力
);
    reg HSQ_q = INIT_HSQ;
    reg HSP_q = INIT_HSP;
    reg VSQ_q = INIT_VSQ;
    reg CLRN_q = INIT_CLRN;
    reg L8_q = INIT_L8;
    reg DLN_q = INIT_DLN;
    reg VB_q = INIT_VB;
    reg VBEN_q = INIT_VBEN;
    always @(posedge clk)
        if (ce) begin
            HSQ_q <= ~(1'b0
                | (~HSYNC)
            );
            HSP_q <= ~(1'b0
                | (~HSQ)
                | (HSYNC)
            );
            VSQ_q <= ~(1'b0
                | (HSQ & ~HSYNC & ~VSYNC)
                | (~VSQ & HSYNC)
                | (~VSQ & ~HSQ)
            );
            CLRN_q <= ~(1'b0
                | (HSQ & ~HSYNC & ~VSYNC & VSQ)
            );
            L8_q <= ~(1'b0
                | (~CLRN)
                | (L8 & LRCO)
                | (~L8 & ~LRCO)
            );
            DLN_q <= ~(1'b0
                | (~DISP1N)
                | (~DLN & HSYNC)
                | (~DLN & ~HSQ)
            );
            VB_q <= ~(1'b0
                | (HSQ & ~HSYNC & ~DLN)
                | (HSYNC & ~VB)
                | (~HSQ & ~VB)
            );
            VBEN_q <= ~(1'b0
                | (HSQ & ~HSYNC & DLN & ~VB)
            );
        end
    assign HSQ = HSQ_q;
    assign HSP = HSP_q;
    assign VSQ = VSQ_q;
    assign CLRN = CLRN_q;
    assign L8 = L8_q;
    assign DLN = DLN_q;
    assign VB = VB_q;
    assign VBEN = VBEN_q;
endmodule

// VSY（PAL16R8A）  BA7230LS への同期。DCK ごと。K3–K0 は HSYNC の終わりからのドットの数（15 で止まり、HSYNC が L なら 0）。BFP（BFPN）は数が 2〜14 の間、PCP（PCPN）は 6〜14 の間で、VSYNC が L のラスタでは出さない。CSYNC は HSYNC と VSYNC の一致（どちらかだけ L なら L）（docs/spec/video.md §06）
module vid_vsy #(
    parameter INIT_K0 = 1'b1,
    parameter INIT_K1 = 1'b1,
    parameter INIT_K2 = 1'b1,
    parameter INIT_K3 = 1'b1,
    parameter INIT_BFPN = 1'b1,
    parameter INIT_PCPN = 1'b1,
    parameter INIT_CSYNC = 1'b1
) (
    input  wire clk,    // 16 MHz（ピン 1 の DCK はこの縁と ce に直した）
    input  wire ce,     // この縁で DCK が立ち上がる
    input  wire HSYNC,  // ピン 2、入力
    input  wire VSYNC,  // ピン 3、入力
    output wire K0,     // ピン 12、登録出力
    output wire K1,     // ピン 13、登録出力
    output wire K2,     // ピン 14、登録出力
    output wire K3,     // ピン 15、登録出力
    output wire BFPN,   // ピン 16、登録出力
    output wire PCPN,   // ピン 17、登録出力
    output wire CSYNC   // ピン 18、登録出力
);
    reg K0_q = INIT_K0;
    reg K1_q = INIT_K1;
    reg K2_q = INIT_K2;
    reg K3_q = INIT_K3;
    reg BFPN_q = INIT_BFPN;
    reg PCPN_q = INIT_PCPN;
    reg CSYNC_q = INIT_CSYNC;
    always @(posedge clk)
        if (ce) begin
            K0_q <= ~(1'b0
                | (~HSYNC)
                | (K0 & ~K1)
                | (K0 & ~K2)
                | (K0 & ~K3)
            );
            K1_q <= ~(1'b0
                | (~HSYNC)
                | (~K1 & ~K0)
                | (K1 & K0 & ~K2)
                | (K1 & K0 & ~K3)
            );
            K2_q <= ~(1'b0
                | (~HSYNC)
                | (~K2 & ~K1)
                | (~K2 & ~K0)
                | (K2 & K1 & K0 & ~K3)
            );
            K3_q <= ~(1'b0
                | (~HSYNC)
                | (~K3 & ~K2)
                | (~K3 & ~K1)
                | (~K3 & ~K0)
            );
            BFPN_q <= ~(1'b0
                | (HSYNC & VSYNC & ~K3 & K0)
                | (HSYNC & VSYNC & ~K3 & K1)
                | (HSYNC & VSYNC & ~K3 & K2)
                | (HSYNC & VSYNC & K3 & ~K2)
                | (HSYNC & VSYNC & K3 & K2 & ~K1)
            );
            PCPN_q <= ~(1'b0
                | (HSYNC & VSYNC & ~K3 & K2 & K0)
                | (HSYNC & VSYNC & ~K3 & K2 & K1)
                | (HSYNC & VSYNC & K3 & ~K2)
                | (HSYNC & VSYNC & K3 & K2 & ~K1)
            );
            CSYNC_q <= ~(1'b0
                | (HSYNC & ~VSYNC)
                | (~HSYNC & VSYNC)
            );
        end
    assign K0 = K0_q;
    assign K1 = K1_q;
    assign K2 = K2_q;
    assign K3 = K3_q;
    assign BFPN = BFPN_q;
    assign PCPN = PCPN_q;
    assign CSYNC = CSYNC_q;
endmodule

// VPC（PAL16R8A）  パレットの書込みと写し。16 MHz の縁（C16）ごと。HS1 は HSYNC を C16 で 74S74 に取ったもの（ブリッジの 74S74 の残り）、HS2 はその 1 縁遅れで、HSYNC の立下りで ARM（ARMN）を立てる。写し（CP）は ARM の後の最初の q0 の縁で、CPU の書込みが進んでいなければ始め、FS（FSN）を出し、スロットごとに q2〜q3 で表の WE（WFN）を出す。番地は 74LS163（C16、/CLR＝CP、ENP＝CP、ENT＝TK）で、TK は WF の 1 縁遅れ。16 語目の終わり（CRCO）で戻す。CPU の書込み（偶数の縁で AS・PSEL・R/W が L）は、ARM から写しの終わりまでを除いて受け（g。写しは q0 の縁でしか始まらないので、ARM の間も q2 で受けると、写しの始まりが割り込んだ書込みの分だけ遅れ、上限が決めにくい）、g から 2 縁の間、裏の WE（WBN）を出す。ふつうは g＋1 で DK（DKN。VDC が DTACK にする）を立てる。DIRECT では g＋1〜g＋4 に FS、g＋3 に WF を出して書いた語を裏から表に移し、g＋5（TK）で DK を立てる。DK は奇数の縁でだけ立つので、68000 は 2 縁後の立下りで必ず DTACK を見る。AS の戻りを偶数の縁で見て DK を戻す（docs/spec/video.md §08）
module vid_vpc #(
    parameter INIT_HS2 = 1'b1,
    parameter INIT_ARMN = 1'b1,
    parameter INIT_CP = 1'b1,
    parameter INIT_WBN = 1'b1,
    parameter INIT_FSN = 1'b1,
    parameter INIT_WFN = 1'b1,
    parameter INIT_DKN = 1'b1,
    parameter INIT_TK = 1'b1
) (
    input  wire clk,     // 16 MHz（ピン 1 の C16 はこの縁と ce に直した）
    input  wire ce,      // この縁で C16 が立ち上がる
    input  wire ASN,     // ピン 2、入力
    input  wire PSELN,   // ピン 3、入力
    input  wire CLK8,    // ピン 4、入力
    input  wire F0,      // ピン 5、入力
    input  wire HS1,     // ピン 6、入力
    input  wire CRCO,    // ピン 7、入力
    input  wire DIRECT,  // ピン 8、入力
    input  wire RW,      // ピン 9、入力
    output wire HS2,     // ピン 12、登録出力
    output wire ARMN,    // ピン 13、登録出力
    output wire CP,      // ピン 14、登録出力
    output wire WBN,     // ピン 15、登録出力
    output wire FSN,     // ピン 16、登録出力
    output wire WFN,     // ピン 17、登録出力
    output wire DKN,     // ピン 18、登録出力
    output wire TK       // ピン 19、登録出力
);
    reg HS2_q = INIT_HS2;
    reg ARMN_q = INIT_ARMN;
    reg CP_q = INIT_CP;
    reg WBN_q = INIT_WBN;
    reg FSN_q = INIT_FSN;
    reg WFN_q = INIT_WFN;
    reg DKN_q = INIT_DKN;
    reg TK_q = INIT_TK;
    always @(posedge clk)
        if (ce) begin
            HS2_q <= ~(1'b0
                | (~HS1)
            );
            ARMN_q <= ~(1'b0
                | (HS2 & ~HS1)
                | (~ARMN & CLK8)
                | (~ARMN & ~F0)
                | (~ARMN & CP)
                | (~ARMN & ~WBN)
                | (~ARMN & ~FSN)
                | (~ARMN & ~DKN)
            );
            CP_q <= ~(1'b0
                | (~CP & CLK8)
                | (~CP & ~F0)
                | (~CP & ARMN)
                | (~CP & ~WBN)
                | (~CP & ~FSN)
                | (~CP & ~DKN)
                | (CRCO)
            );
            WBN_q <= ~(1'b0
                | (~CLK8 & ~ASN & ~PSELN & ~RW & ~CP & WBN & FSN & DKN & ARMN)
                | (~WBN & CLK8)
            );
            FSN_q <= ~(1'b0
                | (~CLK8 & F0 & ~ARMN & ~CP & WBN & FSN & DKN)
                | (CP & ~CRCO)
                | (~WBN & DIRECT & ~CP)
                | (~FSN & ~CP & DKN & ~TK)
            );
            WFN_q <= ~(1'b0
                | (CP & ~CLK8 & ~F0)
                | (~FSN & ~CP & WBN & WFN & DKN & ~TK)
            );
            DKN_q <= ~(1'b0
                | (~WBN & ~DIRECT)
                | (TK & ~CP)
                | (~DKN & CLK8)
                | (~DKN & ~ASN)
            );
            TK_q <= ~(1'b0
                | (WFN)
            );
        end
    assign HS2 = HS2_q;
    assign ARMN = ARMN_q;
    assign CP = CP_q;
    assign WBN = WBN_q;
    assign FSN = FSN_q;
    assign WFN = WFN_q;
    assign DKN = DKN_q;
    assign TK = TK_q;
endmodule

// VDC（PAL20L8A）  映像の窓（74LS138 の出力 7。hostbus.md §04）の解読と答え。組合せ。Z2 は ADC と同じ 74S260 の NOR（A11–A7）。窓の中は A6＝0 の 64 byte。PSEL（PSELN）はパレットの番地（幅にも R/W にもよらない。VPC が R/W と合わせて S4 の縁で見る。R/W は S2 の後に替わるので VDC を通さない）。DTACK は語のアクセスで、IODTKN は VIDEO_IRQ・LINE の読出し（3 ステートで、読出しの間だけ出す）、PDTKN はパレットの書込みの DK の後（同じ線。書込みの間だけ出す）。PAL_CTRL・VIDEO_IRQ・LINE・LINE_CMP の書込みの DTACK は、入力の部の DEC の WSN を IRQ が CPU の立上りで取った WQ を 74S03 で AS と合わせて出す（1 ウェイト。docs/spec/input.md §05）。パレット・PAL_CTRL・LINE_CMP の読出しと、ほかの番地は答えず、バスエラーになる。LRDN・IRDN は LINE と VIDEO_IRQ の読出しの 74LS244 の許可、RDN は VRD の許可、CMPCKN は LINE_CMP の 74LS377 の /G、RWSN は PAL_CTRL と VIDEO_IRQ の書込み（VPR が A1 で分ける）（docs/spec/video.md §08）
module vid_vdc (
    input  wire VWINN,   // ピン 1、入力
    input  wire Z2,      // ピン 2、入力
    input  wire A6,      // ピン 3、入力
    input  wire A5,      // ピン 4、入力
    input  wire A4,      // ピン 5、入力
    input  wire A3,      // ピン 6、入力
    input  wire A2,      // ピン 7、入力
    input  wire A1,      // ピン 8、入力
    input  wire ASN,     // ピン 9、入力
    input  wire RW,      // ピン 10、入力
    input  wire UDSN,    // ピン 11、入力
    input  wire LDSN,    // ピン 13、入力
    input  wire DKN,     // ピン 14、入力
    output wire IODTKN,  // ピン 15、組合せの出力
    output wire PSELN,   // ピン 16、組合せの出力
    output wire LRDN,    // ピン 17、組合せの出力
    output wire IRDN,    // ピン 18、組合せの出力
    output wire RDN,     // ピン 19、組合せの出力
    output wire CMPCKN,  // ピン 20、組合せの出力
    output wire RWSN,    // ピン 21、組合せの出力
    output wire PDTKN    // ピン 22、組合せの出力
);
    assign PSELN = ~(1'b0
        | (~VWINN & Z2 & ~A6 & ~A5)
    );
    wire IODTKN_v = ~(1'b0
        | (A5 & ~A4 & ~A3 & ~A2 & A1)
        | (A5 & ~A4 & ~A3 & A2 & ~A1)
    );
    assign IODTKN = (~VWINN & Z2 & ~A6 & ~ASN & RW & ~UDSN & ~LDSN) ? IODTKN_v : 1'bz;
    wire PDTKN_v = ~(1'b0
        | (~DKN)
    );
    assign PDTKN = (~VWINN & Z2 & ~A6 & ~A5 & ~ASN & ~RW & ~UDSN & ~LDSN) ? PDTKN_v : 1'bz;
    assign LRDN = ~(1'b0
        | (~VWINN & Z2 & ~A6 & A5 & ~A4 & ~A3 & A2 & ~A1 & RW & ~ASN & ~UDSN & ~LDSN)
    );
    assign IRDN = ~(1'b0
        | (~VWINN & Z2 & ~A6 & A5 & ~A4 & ~A3 & ~A2 & A1 & RW & ~ASN & ~UDSN & ~LDSN)
    );
    assign RDN = ~(1'b0
        | (~VWINN & Z2 & ~A6 & A5 & ~A4 & ~A3 & A2 & ~A1 & RW & ~ASN & ~UDSN & ~LDSN)
        | (~VWINN & Z2 & ~A6 & A5 & ~A4 & ~A3 & ~A2 & A1 & RW & ~ASN & ~UDSN & ~LDSN)
    );
    assign CMPCKN = ~(1'b0
        | (~VWINN & Z2 & ~A6 & A5 & ~A4 & ~A3 & A2 & A1 & ~RW & ~ASN & ~UDSN & ~LDSN)
    );
    assign RWSN = ~(1'b0
        | (~VWINN & Z2 & ~A6 & A5 & ~A4 & ~A3 & ~A2 & ~RW & ~ASN & ~UDSN & ~LDSN)
    );
endmodule

// VPR（PAL20R6A）  PAL_CTRL と VIDEO_IRQ。C16 ごと。RWSN の間、A1＝0（PAL_CTRL）なら D0 を DIRECT に、A1＝1（VIDEO_IRQ）なら D2–D0 を許可（EN2–EN0）に取る。保留の VBLP（VBLPN）は VBE と EN0 で、HBLP（HBLPN）は HBlank の立上り（74LS175 の HB と、その 1 縁遅れの HBQ）と EN1 で、EN2 なら LINE と LINE_CMP の一致（74LS688 の EQN）のときだけ立てる。VIDEO_IRQ の書込みで、D8・D9 を 1 にするか許可を 0 にすると消す。RSTN（RESET。74LS14）で全部を 0 にする。EN と DIRECT の最後の項は、書込みの終わり（RWSN が H に戻る）で取込みから保持に替わるときの出力のひげを消す重なりの項（論理は変えない）。割込みの要求（レベル 6。開放コレクタの OR）は、保留のあるときだけ L を出す 3 ステートの出力 2 本（docs/spec/video.md §07）
module vid_vpr #(
    parameter INIT_EN0 = 1'b1,
    parameter INIT_EN1 = 1'b1,
    parameter INIT_EN2 = 1'b1,
    parameter INIT_DIRECT = 1'b1,
    parameter INIT_VBLPN = 1'b1,
    parameter INIT_HBLPN = 1'b1
) (
    input  wire clk,     // 16 MHz（ピン 1 の C16 はこの縁と ce に直した）
    input  wire ce,      // この縁で C16 が立ち上がる
    input  wire RWSN,    // ピン 2、入力
    input  wire A1,      // ピン 3、入力
    input  wire D0,      // ピン 4、入力
    input  wire D1,      // ピン 5、入力
    input  wire D2,      // ピン 6、入力
    input  wire D8,      // ピン 7、入力
    input  wire D9,      // ピン 8、入力
    input  wire VBEN,    // ピン 9、入力
    input  wire HB,      // ピン 10、入力
    input  wire HBQ,     // ピン 11、入力
    input  wire EQN,     // ピン 14、入力
    output wire IRQ1N,   // ピン 15、組合せの出力
    output wire EN0,     // ピン 16、登録出力
    output wire EN1,     // ピン 17、登録出力
    output wire EN2,     // ピン 18、登録出力
    output wire DIRECT,  // ピン 19、登録出力
    output wire VBLPN,   // ピン 20、登録出力
    output wire HBLPN,   // ピン 21、登録出力
    output wire IRQ2N,   // ピン 22、組合せの出力
    input  wire RSTN     // ピン 23、入力
);
    wire IRQ1N_v = ~(1'b0
        | (~VBLPN)
    );
    assign IRQ1N = (~VBLPN) ? IRQ1N_v : 1'bz;
    wire IRQ2N_v = ~(1'b0
        | (~HBLPN)
    );
    assign IRQ2N = (~HBLPN) ? IRQ2N_v : 1'bz;
    reg EN0_q = INIT_EN0;
    reg EN1_q = INIT_EN1;
    reg EN2_q = INIT_EN2;
    reg DIRECT_q = INIT_DIRECT;
    reg VBLPN_q = INIT_VBLPN;
    reg HBLPN_q = INIT_HBLPN;
    always @(posedge clk)
        if (ce) begin
            EN0_q <= ~(1'b0
                | (~RSTN)
                | (~RWSN & A1 & ~D0)
                | (RWSN & ~EN0)
                | (~A1 & ~EN0)
                | (A1 & ~D0 & ~EN0)
            );
            EN1_q <= ~(1'b0
                | (~RSTN)
                | (~RWSN & A1 & ~D1)
                | (RWSN & ~EN1)
                | (~A1 & ~EN1)
                | (A1 & ~D1 & ~EN1)
            );
            EN2_q <= ~(1'b0
                | (~RSTN)
                | (~RWSN & A1 & ~D2)
                | (RWSN & ~EN2)
                | (~A1 & ~EN2)
                | (A1 & ~D2 & ~EN2)
            );
            DIRECT_q <= ~(1'b0
                | (~RSTN)
                | (~RWSN & ~A1 & ~D0)
                | (RWSN & ~DIRECT)
                | (A1 & ~DIRECT)
                | (~A1 & ~D0 & ~DIRECT)
            );
            VBLPN_q <= ~(1'b0
                | (RSTN & ~VBLPN & RWSN)
                | (RSTN & ~VBLPN & ~A1)
                | (RSTN & ~VBLPN & D0 & ~D8)
                | (RSTN & ~VBEN & EN0)
            );
            HBLPN_q <= ~(1'b0
                | (RSTN & ~HBLPN & RWSN)
                | (RSTN & ~HBLPN & ~A1)
                | (RSTN & ~HBLPN & D1 & ~D9)
                | (RSTN & HB & ~HBQ & EN1 & ~EN2)
                | (RSTN & HB & ~HBQ & EN1 & ~EQN)
            );
        end
    assign EN0 = EN0_q;
    assign EN1 = EN1_q;
    assign EN2 = EN2_q;
    assign DIRECT = DIRECT_q;
    assign VBLPN = VBLPN_q;
    assign HBLPN = HBLPN_q;
endmodule

// VRD（PAL16L8A）  LINE と VIDEO_IRQ の読出しの上位 8 bit。組合せ。RDN の間だけ D15–D8 に出す。LINE（IRDN が H）は D8 に L8、ほかは 0。VIDEO_IRQ は D15 に VB、D14 に HB、D9 に HBLP、D8 に VBLP、ほかは 0。下位 8 bit は 74LS244×2（LINE は L7–L0、VIDEO_IRQ は 0 と EN2–EN0）（docs/spec/video.md §08）
module vid_vrd (
    input  wire RDN,    // ピン 1、入力
    input  wire IRDN,   // ピン 2、入力
    input  wire L8,     // ピン 3、入力
    input  wire VB,     // ピン 4、入力
    input  wire HB,     // ピン 5、入力
    input  wire HBLPN,  // ピン 6、入力
    input  wire VBLPN,  // ピン 7、入力
    output wire D8,     // ピン 12、組合せの出力
    output wire D9,     // ピン 13、組合せの出力
    output wire D10,    // ピン 14、組合せの出力
    output wire D11,    // ピン 15、組合せの出力
    output wire D12,    // ピン 16、組合せの出力
    output wire D13,    // ピン 17、組合せの出力
    output wire D14,    // ピン 18、組合せの出力
    output wire D15     // ピン 19、組合せの出力
);
    wire D15_v = ~(1'b0
        | (IRDN)
        | (~VB)
    );
    assign D15 = (~RDN) ? D15_v : 1'bz;
    wire D14_v = ~(1'b0
        | (IRDN)
        | (~HB)
    );
    assign D14 = (~RDN) ? D14_v : 1'bz;
    wire D13_v = ~(1'b0
        | (~RDN)
    );
    assign D13 = (~RDN) ? D13_v : 1'bz;
    wire D12_v = ~(1'b0
        | (~RDN)
    );
    assign D12 = (~RDN) ? D12_v : 1'bz;
    wire D11_v = ~(1'b0
        | (~RDN)
    );
    assign D11 = (~RDN) ? D11_v : 1'bz;
    wire D10_v = ~(1'b0
        | (~RDN)
    );
    assign D10 = (~RDN) ? D10_v : 1'bz;
    wire D9_v = ~(1'b0
        | (IRDN)
        | (HBLPN)
    );
    assign D9 = (~RDN) ? D9_v : 1'bz;
    wire D8_v = ~(1'b0
        | (IRDN & ~L8)
        | (~IRDN & VBLPN)
    );
    assign D8 = (~RDN) ? D8_v : 1'bz;
endmodule

`default_nettype wire
