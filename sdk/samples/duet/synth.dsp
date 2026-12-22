; synth.dsp：SAMPLE 13 の DSP（TMS32010）のプログラム。dspasm で組む（build.py）。説明は README.md。
;
; 6 声の波形の読出しのシンセ。声ごとに 16 bit の位相を持ち、1 標本ごとに増し分を足して、上位 8 bit で 256 語の
; 波形の表を引き、音量を掛けて足す。足した値の上位 8 bit を符号なしにして、L・R の両方に置き、出力 FIFO（Data
; Fabric の port 4）へ書く。Fabric がそれを本体 DAC の FIFO（port 2）へ運び、DAC は音声クロックの拍ごとに 1 語を
; 取る。音量の包絡は 68000 が 1 フレームに 1 回書く。
;
; 歩調：BIO＝出力 FIFO に空き（68000 が CTRL の BIOSEL＝1 にする）。空きがあれば 1 標本を作る。満杯の間は待ち、
; その間もメールボックスを見る（DR-029 (3)）。
;
; 68000 との約束は protocol.inc、本機の I/O は dsp.inc、表は build.py が作る tables.inc。

        INCLUDE "dsp.inc"
        INCLUDE "protocol.inc"

; ------------------------------------------------------------------ データ RAM（ページ 0。DP＝0 のまま）

        RSSET   0
VOICE0  RS      4*VOICES                ; 声ごとに 4 語：位相、増し分、音量、波形の表の中央の番地
STAT    RS      1                       ; IN 2 で読んだ状態
CMD     RS      1                       ; メールボックスの語
OPC     RS      1                       ; コマンド
ARG     RS      1                       ; 引数
TMP     RS      1
W       RS      1                       ; 表から引いた値
MIX     RS      1                       ; 声の和（Q15）
OUTW    RS      1
KONST   RS      0                       ; ここから定数（KTAB を写す）
ONE     RS      1
K_0F    RS      1
K_FF    RS      1
K_80    RS      1
K_CMD   RS      1
K_NOTE  RS      1
K_WAVE  RS      1
K_MAGIC RS      1
KEND    RS      0
        ASSERT  KEND<=128               ; ページ 0 に収める

; ------------------------------------------------------------------ ベクタ

        ORG     DSP_VEC_RESET
        B       init
        ORG     DSP_VEC_INT
intr    RET                             ; INT は使わない（EINT しないので来ない）

; 定数の表（init が TBLR でデータ RAM の KONST〜に写す）
KTAB    DATA    1
        DATA    $000F
        DATA    $00FF
        DATA    $0080
        DATA    DSP_IS_COMMAND
        DATA    TAB_NOTE
        DATA    TAB_WAVE+128            ; 位相の上位 8 bit を符号付きで足すので、表の中央
        DATA    DSP_MAGIC
KTAB_END
        ASSERT  KTAB_END-KTAB=KEND-KONST

; ------------------------------------------------------------------ 初期化（台帳 §4.4）

init    DINT
        SOVM                            ; 加減算のあふれは飽和
        LDPK    0
        LARP    AR0
        LARK    AR0,DSP_DATA_WORDS-1    ; データ RAM を 0 にする（声は音量 0、増し分 0）
        ZAC
.clear  SACL    *
        BANZ    .clear
        LACK    1
        SACL    ONE
        LARK    AR0,KONST
        LARK    AR1,KEND-KONST-1
        LACK    KTAB
.konst  LARP    AR0
        TBLR    *+,AR1                  ; data[AR0++] ← prog[ACC]、次は AR1
        ADD     ONE
        BANZ    .konst
        LARP    AR0

; ------------------------------------------------------------------ 待つ

idle    IN      STAT,DSP_PA_STATUS
        LAC     STAT
        AND     K_CMD
        BNZ     command                 ; メールボックスに着信
        BIOZ    sample                  ; BIO：出力 FIFO に空き
        B       idle

; ------------------------------------------------------------------ 1 標本

sample  ZAC
        SACL    MIX
        LARK    AR0,VOICE0
        LARK    AR1,VOICES-1
vloop   LARP    AR0
        LAC     *+                      ; 位相
        ADD     *-                      ; 増し分
        SACL    *                       ; 下位 16 bit だけを残す（1 周期で回る）
        LAC     *+,8
        SACH    TMP                     ; 位相の上位 8 bit（−128〜127）
        MAR     *+
        LT      *+                      ; 音量
        LAC     TMP
        ADD     *+                      ; 表の中央の番地。AR0 は次の声へ
        TBLR    W
        MPY     W
        ZALH    MIX
        APAC
        SACH    MIX                     ; 和 ＋ (値 × 音量) >> 16
        LARP    AR1
        BANZ    vloop
vend    LARP    AR0
        LAC     MIX,8
        SACH    TMP                     ; 和 >> 8（符号付き）
        LAC     TMP
        ADD     K_80
        SACL    TMP                     ; 0〜255
        LAC     TMP,8
        ADD     TMP
        SACL    OUTW                    ; L と R に同じ値
        OUT     OUTW,DSP_PA_OUTPUT      ; 空きは BIO で確かめてある
        B       idle

; ------------------------------------------------------------------ コマンド（protocol.inc）

command IN      CMD,DSP_PA_MAILBOX      ; 読むと COMMAND が下がる
        LAC     CMD
        AND     K_FF
        SACL    ARG
        LAC     CMD,8
        SACH    TMP
        LAC     TMP
        AND     K_0F
        SACL    TMP                     ; 声
        LACK    VOICES-1
        SUB     TMP
        BLZ     error
        LAC     TMP,2
        SACL    TMP
        LAR     AR0,TMP                 ; その声の 4 語（VOICE0 は 0 番地）
        ASSERT  VOICE0=0
        LAC     CMD,4
        SACH    OPC
        LAC     OPC
        AND     K_0F
        SUB     ONE
        BZ      cmd_note
        SUB     ONE
        BZ      cmd_vol
        SUB     ONE
        BZ      cmd_wave
        SUB     ONE
        BNZ     error
        LAC     K_MAGIC
        B       reply
error   ZAC
        SUB     ONE                     ; RESP_ERROR
reply   SACL    TMP
        OUT     TMP,DSP_PA_RESPONSE
        B       idle

cmd_note
        LAC     ARG
        SUB     K_80
        BGEZ    error
        LAC     K_NOTE
        ADD     ARG
        TBLR    TMP
        MAR     *+
        LAC     TMP
        SACL    *                       ; 増し分（位相はそのまま続ける）
        B       done

cmd_vol LAC     ARG
        SUB     K_80
        BGEZ    error
        LT      ARG
        MPYK    VOL_SCALE
        PAC
        MAR     *+
        MAR     *+
        SACL    *
        B       done

cmd_wave
        LACK    WAVES-1
        SUB     ARG
        BLZ     error
        LAC     ARG,8
        ADD     K_WAVE
        MAR     *+
        MAR     *+
        MAR     *+
        SACL    *
done    LAC     ARG
        B       reply

code_end
        ASSERT  code_end<=TAB_NOTE      ; 表と重ならない

        INCLUDE "tables.inc"            ; build.py が作る：TAB_NOTE と TAB_WAVE
        END
