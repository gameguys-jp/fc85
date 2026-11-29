; wave.dsp：SAMPLE 11 の DSP（TMS32010）のプログラム。dspasm で組む（build.py）。説明は README.md。
;
; 1 標本ごとに、位相 IDX（0〜255）の値を 1 つ作り、出力 FIFO（Data Fabric の port 4）へ書く。256 標本で
; 波形の 1 周期になる。Data Fabric がそれを DOC の波形 RAM の 1 頁（256 byte）に輪のように書き続けるので、
; その頁を読む DOC のオシレータは、DSP が今作っている波形を、それぞれの音程で鳴らす。
;   FILTER  のこぎり波 S を 2 極の共振の低域通過（Chamberlin の状態変数の形）に通す。p は遮断
;   PWM     IDX が幅 PW より小さければ ＋A、そうでなければ −A。p は幅
;   FOLD    三角波に利得 G を掛け、±1 を超えた分を折り返す。p は利得
; 出力の語は u·257（u は 8 bit の符号なし。0 は DOC のオシレータを止める印なので 1 にする）。DOC の子基板が
; あれば Fabric が上位の byte を波形 RAM に、なければ本体 DAC が L・R に出す。
;
; 計算はモデル model.py とビットまで同じ（test_build.py が確かめる）。FILTER の状態（L・B・H）は、どの p でも
; 16 bit に収まる（test_build.py）。SOVM なので、加減算があふれれば飽和する（出力の 1.5 倍だけは飽和で切る）。
;
; 歩調：BIO＝出力 FIFO に空き（68000 が CTRL の BIOSEL＝1 にする）。空きがあれば 1 標本を作る。満杯の間は待ち、
; その間もメールボックスを見る。速さは出力を読む側（音声クロックの拍）が決める（DR-029 (3)）。
;
; 68000 との約束は protocol.inc、本機の I/O は dsp.inc、表と定数は build.py が作る consts.inc・tables.inc。

        INCLUDE "dsp.inc"
        INCLUDE "protocol.inc"
        INCLUDE "consts.inc"            ; build.py が作る：PULSE、QDAMP

        ASSERT  MODE_FILTER=0
        ASSERT  MODE_PWM=1
        ASSERT  TABLE_LEN=256

; ------------------------------------------------------------------ データ RAM（ページ 0。DP＝0 のまま）

        RSSET   0
STAT    RS      1                       ; IN 2 で読んだ状態
CMD     RS      1                       ; メールボックスの語
OPC     RS      1                       ; その上位バイト（コマンド）
ARG     RS      1                       ; 　　　下位バイト（引数）
TMP     RS      1
IDX     RS      1                       ; 位相（0〜255）
S       RS      1                       ; FILTER：入力（のこぎり波の 1/4）
L       RS      1                       ; FILTER：低域
B       RS      1                       ; FILTER：帯域
H       RS      1                       ; FILTER：高域
Y       RS      1                       ; 作った値（Q15）
OUTW    RS      1                       ; 出力の語
F       RS      1                       ; FILTER の係数（PARAM から表で）
PW      RS      1                       ; PWM の幅
GAIN    RS      1                       ; FOLD の利得（Q12）
; CMD_READ で返す並び（RD_* の順）
READS   RS      0
CNT_HI  RS      1                       ; 作った標本の数（32 bit）
CNT_LO  RS      1
MODE    RS      1
PARAM   RS      1
KONST   RS      0                       ; ここから定数（KTAB を写す）。最初が RD_MAGIC
MAGIC   RS      1
ONE     RS      1
K_FF    RS      1
K_80    RS      1
K_255   RS      1
K_CMD   RS      1
K_1000  RS      1                       ; 1.0（Q12）
K_2000  RS      1                       ; 2.0（Q12）
K_3FFF  RS      1                       ; 4.0 で割った余りを取る
K_PHI   RS      1                       ; PWM の ＋A
K_PLO   RS      1                       ; 　　　 −A
QD      RS      1                       ; FILTER の減衰 q（Q15）
K_TABF  RS      1
K_TABPW RS      1
K_TABG  RS      1
K_READS RS      1
K_NREAD RS      1
K_NMODE RS      1
KEND    RS      0
DATA_END RS     0
        ASSERT  CNT_HI=READS+RD_COUNT_HI
        ASSERT  CNT_LO=READS+RD_COUNT_LO
        ASSERT  MODE=READS+RD_MODE
        ASSERT  PARAM=READS+RD_PARAM
        ASSERT  MAGIC=READS+RD_MAGIC
        ASSERT  DATA_END<=128           ; ページ 0 に収める

; ------------------------------------------------------------------ ベクタ

        ORG     DSP_VEC_RESET
        B       init
        ORG     DSP_VEC_INT
intr    RET                             ; INT は使わない（EINT しないので来ない）

; 定数の表（init が TBLR でデータ RAM の KONST〜に写す）。LACK で番地を作るので 255 番地までに置く
KTAB    DATA    DSP_MAGIC
        DATA    1
        DATA    $00FF
        DATA    $0080
        DATA    255
        DATA    DSP_IS_COMMAND
        DATA    $1000
        DATA    $2000
        DATA    $3FFF
        DATA    PULSE
        DATA    $10000-PULSE
        DATA    QDAMP
        DATA    TAB_F
        DATA    TAB_PW
        DATA    TAB_GAIN
        DATA    READS
        DATA    RD_COUNT
        DATA    MODE_COUNT
KTAB_END
        ASSERT  KTAB_END-KTAB=KEND-KONST
        ASSERT  KTAB_END<=256

; ------------------------------------------------------------------ 初期化（台帳 §4.4）

init    DINT
        SOVM                            ; 加減算のあふれは飽和
        LDPK    0
        LARP    AR0
        LARK    AR0,DSP_DATA_WORDS-1    ; データ RAM を 143 番地から 0 番地まで 0 にする
        ZAC
.clear  SACL    *
        BANZ    .clear
        LACK    1
        SACL    ONE
        LARK    AR0,KONST               ; 定数を写す：AR0 が写し先、AR1 が数
        LARK    AR1,KEND-KONST-1
        LACK    KTAB
.konst  LARP    AR0
        TBLR    *+,AR1                  ; data[AR0++] ← prog[ACC]、次は AR1
        ADD     ONE
        BANZ    .konst                  ; AR1 が 0 になるまで
        LARP    AR0
        CALL    params                  ; MODE＝FILTER、PARAM＝0、IDX＝0、状態は 0

; ------------------------------------------------------------------ 待つ

idle    IN      STAT,DSP_PA_STATUS
        LAC     STAT
        AND     K_CMD
        BNZ     command                 ; メールボックスに着信
        BIOZ    sample                  ; BIO：出力 FIFO に空き
        B       idle

; ------------------------------------------------------------------ 1 標本

sample  LAC     MODE
        BZ      m_filter
        SUB     ONE
        BZ      m_pwm

; FOLD：tri＝|2·IDX−255|−128（−127〜127）、x＝tri·32·G（Q12）、f＝1−|((x＋1) mod 4)−2|、Y＝7f（Q15 の 7/8）
        LAC     IDX,1
        SUB     K_255
        ABS
        SUB     K_80
        SACL    TMP
        LAC     TMP,5
        SACL    TMP                     ; tri（Q12）
        LT      TMP
        MPY     GAIN
        PAC
        SACH    TMP,4                   ; x＝(tri·G) >> 12
        LAC     TMP
        ADD     K_1000
        AND     K_3FFF                  ; AND は累算器の上位を 0 にする
        SUB     K_2000
        ABS
        SACL    TMP                     ; |ph − 2|
        LAC     K_1000
        SUB     TMP
        SACL    TMP                     ; f（Q12、−1〜1）
        LAC     TMP,3
        SUB     TMP
        SACL    Y
        B       emit

; PWM
m_pwm   LAC     IDX
        SUB     PW
        BLZ     .high
        LAC     K_PLO
        B       .put
.high   LAC     K_PHI
.put    SACL    Y
        B       emit

; FILTER：S＝(IDX−128)·64（±0.25）。L＋＝F·B、H＝S−L−q·B、B＋＝F·H（T1 の 16×16 の積を Q30 で足す）
m_filter
        LAC     IDX,6
        SUB     K_80,6
        SACL    S
        LT      B
        MPY     F
        LAC     L,15
        APAC
        SACH    L,1                     ; L
        MPY     QD                      ; T はまだ前の B
        LAC     S,15
        SPAC
        SUB     L,15
        SACH    H,1                     ; H
        LT      H
        MPY     F
        LAC     B,15
        APAC
        SACH    B,1                     ; B
        ZAC
        ADD     L,15
        ADD     L,15
        ADD     L,15
        SACH    Y                       ; Y＝1.5L（はみ出せば飽和）

; 出す：u＝(Y >> 8)＋128（0 は 1 にする）、語＝u·257
emit    LAC     Y,8
        SACH    TMP                     ; Y >> 8（符号付き）
        LAC     TMP
        ADD     K_80
        BNZ     .nonzero
        LACK    1
.nonzero
        SACL    TMP
        LAC     TMP,8
        ADD     TMP
        SACL    OUTW
        OUT     OUTW,DSP_PA_OUTPUT      ; 空きは BIO で確かめてある
        LAC     IDX
        ADD     ONE
        AND     K_FF
        SACL    IDX
        ZALS    CNT_LO
        ADDH    CNT_HI
        ADD     ONE
        SACL    CNT_LO
        SACH    CNT_HI
        B       idle

; ------------------------------------------------------------------ p から係数を引く

params  LAC     K_TABF
        ADD     PARAM
        TBLR    F
        LAC     K_TABPW
        ADD     PARAM
        TBLR    PW
        LAC     K_TABG
        ADD     PARAM
        TBLR    GAIN
        RET

; ------------------------------------------------------------------ コマンド（protocol.inc）

command IN      CMD,DSP_PA_MAILBOX      ; 読むと COMMAND が下がる
        LAC     CMD,8
        SACH    OPC
        LAC     OPC
        AND     K_FF
        SACL    OPC
        LAC     CMD
        AND     K_FF
        SACL    ARG
        LAC     OPC
        SUB     ONE
        BZ      cmd_mode
        SUB     ONE
        BZ      cmd_param
        SUB     ONE
        BZ      cmd_read
error   ZAC
        SUB     ONE                     ; RESP_ERROR（$FFFF）
reply   SACL    TMP
        OUT     TMP,DSP_PA_RESPONSE
        B       idle

cmd_mode
        LAC     ARG
        SUB     K_NMODE
        BGEZ    error
        LAC     ARG
        SACL    MODE
        B       reply

cmd_param
        LAC     ARG
        SACL    PARAM
        CALL    params
        LAC     PARAM
        B       reply

cmd_read
        LAC     ARG
        SUB     K_NREAD
        BGEZ    error
        LAC     ARG
        ADD     K_READS
        SACL    TMP
        LAR     AR0,TMP
        LAC     *                       ; data[READS＋引数]（ARP は 0）
        B       reply

code_end
        ASSERT  code_end<=TAB_F         ; 表と重ならない

        INCLUDE "tables.inc"            ; build.py が作る：TAB_F・TAB_PW・TAB_GAIN の 256 語ずつ
        END
