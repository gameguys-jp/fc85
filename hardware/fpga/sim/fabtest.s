; FPGA の模擬の試験のカートリッジ（sim.py --fabtest。DR-246）。Data Fabric の A 基板のポート（port 0 の 8 bit の
; 偶数・奇数番地の読み書き、port 9 の文字 ROM）と、文字 ROM の調停（68000 の文字 ROM の読出しと port 9 の
; 取り合い）を回す。毎フレーム 1 回ずつ：
;   0. チャネル 0 だけで port 9 → port 0（R9 R9 W の並び）。その間 68000 は文字 ROM を読み続ける。port 9 の間の
;      1 スロットで 68000 がラッチを閉じ、その次のスロットで Fabric が ROM を取る（74LS373 が値を保つ）。
;   1. チャネル 0 で port 9 → port 0、チャネル 1 で port 7 → port 0 を同時に動かし、その間も文字 ROM を読む。
;   2. チャネル 0 で port 0 → port 6（8 bit の読出し。偶数と奇数の番地から）。
;   3. Staging RAM の和と、68000 が読んだ文字 ROM の和を画面に出す（値の食い違いは画面の CRC に出る）。
; 番地はフレームごとにずらす。値はすべて試験のためのもので、機械の仕様ではない。

        INCLUDE "fc85.inc"
        INCLUDE "bios.inc"

COUNT           EQU     96              ; 1 回の転送の byte 数
DST9            EQU     $1000           ; port 9 → port 0 の先（Staging の byte 番地）
DST9A           EQU     $1800           ; チャネル 0 だけの port 9 → port 0 の先
DST7            EQU     $2001           ; port 7 → port 0 の先（奇数から）
COL_BG          EQU     0
COL_TEXT        EQU     15

        RSSET   APP_RAM
v_round         RS.W    1
v_errors        RS.W    1
v_sum           RS.W    1
v_crom          RS.W    1               ; 68000 が読んだ文字 ROM の byte の和（下位 byte）
v_vars_end      RS.B    0

        ORG     CART
cart_header:
        DC.L    CART_MAGIC
        DC.W    CART_HDR_VERSION
        DC.W    0
        DC.L    start
        DC.L    rom_end-CART
        DC.B    "FPGA FABTEST    "
        ASSERT  *=CART+cart_header_size

start:
        LEA     INITIAL_SSP,SP
        CLR.W   v_round
        CLR.W   v_errors
        CLR.W   v_crom
        MOVEQ   #COL_BG,D0
        JSR     BIOS_CLS

main_loop:
        JSR     BIOS_WAIT_VBL
        ; 0. port 9 → port 0 をチャネル 0 だけで（port 9 の間の 1 スロットで 68000 が文字 ROM を読み、ラッチを
        ;    閉じた後に Fabric が ROM を取る）
        LEA     FABRIC_CH0,A0
        MOVE.W  #PORT_CHAR_ROM,D0
        MOVE.W  v_round,D1
        MULU    #$0207,D1
        ANDI.W  #$7FFF,D1
        MOVE.W  #PORT_STAGING,D2
        MOVE.W  v_round,D3
        ADDI.W  #DST9A,D3
        BSR     xfer
        BSR     wait_done
        ; 1. port 9 → port 0（チャネル 0）と port 7 → port 0（チャネル 1）
        LEA     FABRIC_CH0,A0
        MOVE.W  #PORT_CHAR_ROM,D0
        MOVE.W  v_round,D1
        MULU    #$0135,D1
        ANDI.W  #$7FFF,D1               ; 文字 ROM の byte 番地
        MOVE.W  #PORT_STAGING,D2
        MOVE.W  v_round,D3
        ADDI.W  #DST9,D3                ; 偶数と奇数が替わる
        BSR     xfer
        LEA     FABRIC_CH1,A0
        MOVE.W  #PORT_TEMPORAL_R,D0
        MOVEQ   #0,D1
        MOVE.W  #PORT_STAGING,D2
        MOVE.W  v_round,D3
        ADD.W   D3,D3
        ADDI.W  #DST7,D3
        BSR     xfer
        LEA     FABRIC_CH0,A0
        BSR     wait_done
        LEA     FABRIC_CH1,A0
        BSR     wait_done
        ; 2. port 0 → port 6（8 bit の読出し）
        LEA     FABRIC_CH0,A0
        MOVE.W  #PORT_STAGING,D0
        MOVE.W  v_round,D1
        ADDI.W  #DST9,D1
        MOVE.W  #PORT_TEMPORAL_W,D2
        MOVEQ   #0,D3
        BSR     xfer
        BSR     wait_done
        ; 3. Staging の和（DST9 から DST7＋2×COUNT の手前まで、語で）
        LEA     STAGING+DST9,A1
        MOVE.W  #(DST7-DST9+2*COUNT)/2-1,D1
        MOVEQ   #0,D0
.sum    ADD.W   (A1)+,D0
        DBRA    D1,.sum
        MOVE.W  D0,v_sum
        MOVE.W  #COL_TEXT,D2
        MOVEQ   #COL_BG,D3
        MOVEQ   #0,D4
        MOVE.W  v_round,D4
        MOVEQ   #4,D5
        MOVEQ   #8,D0
        MOVEQ   #8,D1
        JSR     BIOS_PUT_HEX
        MOVE.W  v_sum,D4
        MOVEQ   #48,D0
        JSR     BIOS_PUT_HEX
        MOVE.W  v_errors,D4
        MOVE.W  #88,D0
        JSR     BIOS_PUT_HEX
        MOVE.W  v_crom,D4
        MOVE.W  #128,D0
        JSR     BIOS_PUT_HEX
        ADDQ.W  #1,v_round
        BRA     main_loop

; A0＝チャネル、D0.W＝SRC、D1.W＝SRC_ADDR、D2.W＝DST、D3.W＝DST_ADDR。8 bit で COUNT byte、すぐ始める。
xfer:
        MOVE.W  #FAB_STOP,FAB_CTRL(A0)
        MOVE.W  #FAB_ST_W1C,FAB_STATUS(A0)
        MOVE.W  D0,FAB_SRC(A0)
        MOVE.W  D2,FAB_DST(A0)
        MOVE.W  D1,FAB_SRC_ADDR_L(A0)
        MOVE.W  D3,FAB_DST_ADDR_L(A0)
        MOVE.W  #COUNT,FAB_COUNT(A0)
        MOVE.W  #1,FAB_SRC_STEP(A0)
        MOVE.W  #1,FAB_DST_STEP(A0)
        MOVE.W  #FMT_8_8,FAB_FORMAT(A0)
        MOVE.W  #$FFFF,FAB_MASK(A0)
        MOVE.W  #0,FAB_XOR(A0)
        MOVE.W  #0,FAB_SHIFT(A0)
        MOVE.W  #TRG_NOW,FAB_TRIGGER(A0)
        MOVE.W  #FAB_START,FAB_CTRL(A0)
        RTS

; A0＝チャネル。DONE か ERROR まで、文字 ROM を読みながら待つ（ERROR と時間切れは v_errors に数える）。
wait_done:
        LEA     CHAR_ROM,A1
        MOVE.W  #2000,D1
.poll   MOVE.B  (A1),D2                 ; 文字 ROM の読出し（調停で port 9 と取り合う）。読んだ値は和にして出す
        ADD.B   D2,v_crom+1
        ADDQ.L  #2,A1
        MOVE.W  FAB_STATUS(A0),D0
        BTST    #3,D0                   ; ERROR
        BNE.S   .err
        BTST    #1,D0                   ; DONE
        BNE.S   .done
        DBRA    D1,.poll
.err    ADDQ.W  #1,v_errors
.done   MOVE.W  #FAB_STOP,FAB_CTRL(A0)
        MOVE.W  #FAB_ST_W1C,FAB_STATUS(A0)
        RTS

rom_end:
