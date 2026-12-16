; FPGA の模擬の試験のカートリッジ（sim.py --fabtest。DR-246）。Data Fabric の A 基板のポート（port 0 の 8 bit の
; 偶数・奇数番地の読み書き、port 9 の文字 ROM）と、文字 ROM の調停（68000 の文字 ROM の読出しと port 9 の
; 取り合い）を回す。毎フレーム 1 回ずつ：
;   0. チャネル 0 だけで port 9 → port 0（R9 R9 W の並び）。その間 68000 は文字 ROM を読み続ける。port 9 の間の
;      1 スロットで 68000 がラッチを閉じ、その次のスロットで Fabric が ROM を取る（74LS373 が値を保つ）。
;   1. チャネル 0 で port 9 → port 0、チャネル 1 で port 7 → port 0 を同時に動かし、その間も文字 ROM を読む。
;   2. チャネル 0 で port 0 → port 6（8 bit の読出し。偶数と奇数の番地から）。
;   3. Staging RAM の和と、68000 が読んだ文字 ROM の和を画面に出す（値の食い違いは画面の CRC に出る）。
;   4. port 1（ACRTC の DMA。DR-248）：画面の 8〜15 行の 16 語（3 で書いた文字）を DRD で Staging RAM へ
;      （port 1 → port 0）、Staging RAM から 96 行目からの 8 行へ DWT か DMOD の EOR で（port 0 → port 1）。
;      奇数の回はサイクルスチール（DRC）、2・3 の余りの回は DMOD。Fabric を先に始めて、命令を書いてからの
;      DREQ を待たせる。待つ間は ACRTC の SR を読む（68000 と DMA がブリッジで取り合う）。
; 番地はフレームごとにずらす。値はすべて試験のためのもので、機械の仕様ではない。

        INCLUDE "fc85.inc"
        INCLUDE "bios.inc"

COUNT           EQU     96              ; 1 回の転送の byte 数
DST9            EQU     $1000           ; port 9 → port 0 の先（Staging の byte 番地）
DST9A           EQU     $1800           ; チャネル 0 だけの port 9 → port 0 の先
DST7            EQU     $2001           ; port 7 → port 0 の先（奇数から）
DSTA            EQU     $3000           ; port 1 → port 0 の先
MW              EQU     $40             ; 基本画面の 1 行の語の数
RECT_W          EQU     16              ; port 1 の矩形（語×行）
RECT_H          EQU     8
COL_BG          EQU     0
COL_TEXT        EQU     15

        RSSET   APP_RAM
v_round         RS.W    1
v_errors        RS.W    1
v_sum           RS.W    1
v_crom          RS.W    1               ; 68000 が読んだ文字 ROM の byte の和（下位 byte）
v_acsr          RS.W    1               ; port 1 の DMA の間に 68000 が読んだ ACRTC の SR の和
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
        CLR.W   v_acsr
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
        MOVE.W  v_acsr,D4
        MOVE.W  #168,D0
        JSR     BIOS_PUT_HEX
        ; 4. port 1：DRD で 8〜15 行を Staging へ、Staging から 96 行目へ DWT か DMOD
        LEA     ACRTC_AR,A6
        MOVE.W  #ACRTC_CCR_DDM|ACRTC_CCR_GBM4,D0
        BTST    #0,v_round+1
        BEQ.S   .burst
        ORI.W   #ACRTC_CCR_DRC,D0
.burst  BSR     set_ccr
        MOVE.L  #8*MW,D0
        BSR     set_rwp
        ; Fabric を先に始めてから命令を書く（Fabric が RDY1 を待ち、DREQ の同期化の時刻で始まる）
        LEA     FABRIC_CH0,A0
        MOVE.W  #PORT_ACRTC,D0
        MOVEQ   #0,D1
        MOVE.W  #PORT_STAGING,D2
        MOVE.W  #DSTA,D3
        MOVEQ   #0,D4
        MOVEQ   #2,D5
        BSR     xfer16
        MOVE.W  #ACRTC_DRD,D5
        BSR     ac_put
        MOVEQ   #RECT_W-1,D5
        BSR     ac_put
        MOVE.W  #-(RECT_H-1),D5
        BSR     ac_put
        BSR     wait_ac
        MOVE.L  #96*MW,D0
        MOVE.W  v_round,D1
        ANDI.W  #7,D1
        ADD.W   D1,D0
        BSR     set_rwp
        LEA     FABRIC_CH0,A0
        MOVE.W  #PORT_STAGING,D0
        MOVE.W  #DSTA,D1
        MOVE.W  #PORT_ACRTC,D2
        MOVEQ   #0,D3
        MOVEQ   #2,D4
        MOVEQ   #0,D5
        BSR     xfer16
        MOVE.W  #ACRTC_DWT,D5
        BTST    #1,v_round+1
        BEQ.S   .dwt
        MOVE.W  #ACRTC_DMOD|ACRTC_OPM_EOR,D5
.dwt    BSR     ac_put
        MOVEQ   #RECT_W-1,D5
        BSR     ac_put
        MOVE.W  #-(RECT_H-1),D5
        BSR     ac_put
        BSR     wait_ac
        MOVE.W  #ACRTC_CCR_GBM4,D0
        BSR     set_ccr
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

; A0＝チャネル、D0.W＝SRC、D1.W＝SRC_ADDR、D2.W＝DST、D3.W＝DST_ADDR、D4.W＝SRC_STEP、D5.W＝DST_STEP。16 bit で
; RECT_W×RECT_H 語、すぐ始める。
xfer16:
        MOVE.W  #FAB_STOP,FAB_CTRL(A0)
        MOVE.W  #FAB_ST_W1C,FAB_STATUS(A0)
        MOVE.W  D0,FAB_SRC(A0)
        MOVE.W  D2,FAB_DST(A0)
        MOVE.W  D1,FAB_SRC_ADDR_L(A0)
        MOVE.W  D3,FAB_DST_ADDR_L(A0)
        MOVE.W  #RECT_W*RECT_H,FAB_COUNT(A0)
        MOVE.W  D4,FAB_SRC_STEP(A0)
        MOVE.W  D5,FAB_DST_STEP(A0)
        MOVE.W  #FMT_16_16,FAB_FORMAT(A0)
        MOVE.W  #$FFFF,FAB_MASK(A0)
        MOVE.W  #0,FAB_XOR(A0)
        MOVE.W  #0,FAB_SHIFT(A0)
        MOVE.W  #TRG_NOW,FAB_TRIGGER(A0)
        MOVE.W  #FAB_START,FAB_CTRL(A0)
        RTS

; CCR を D0.W にする（ACRTC が仕事を終えてから。DDM は実行を始めたときの値で決まる）。A6＝ACRTC_AR。D7 を壊す。
set_ccr:
        BSR.S   acrtc_wait_idle
        MOVE.W  #ACRTC_CCR,(A6)
        MOVE.W  D0,2(A6)
        MOVE.W  #ACRTC_FIFO,(A6)
        RTS

; ACRTC が仕事を終えるまで待つ（FIFO が空で、コマンドが終わった）。上限あり。D7 を壊す。
acrtc_wait_idle:
        MOVE.L  D1,-(SP)
        MOVE.W  #$7FFF,D1
.wait   MOVE.W  (A6),D7
        ANDI.W  #ACRTC_SR_WFE|ACRTC_SR_CED,D7
        CMP.W   #ACRTC_SR_WFE|ACRTC_SR_CED,D7
        DBEQ    D1,.wait
        MOVE.L  (SP)+,D1
        RTS

; RWP を基本画面（DN＝1）の語番地 D0.L にする。D5・D7 を壊す。
set_rwp:
        MOVE.W  #ACRTC_WPR|ACRTC_P_RWPH,D5
        BSR.S   ac_put
        MOVE.L  D0,D5
        LSR.L   #8,D5
        LSR.L   #4,D5
        ANDI.W  #$00FF,D5
        ORI.W   #$4000,D5
        BSR.S   ac_put
        MOVE.W  #ACRTC_WPR|ACRTC_P_RWPL,D5
        BSR.S   ac_put
        MOVE.W  D0,D5
        LSL.W   #4,D5                   ; そのまま ac_put へ

; D5.W を FIFO に書く。SR の WFR を確かめてから（DR-033）。A6＝ACRTC_AR、AR は r00。D7 を壊す。
ac_put:
        MOVE.W  (A6),D7
        BTST    #ACRTC_SR_WFR_B,D7
        BEQ     ac_put
        MOVE.W  D5,2(A6)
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
        BNE.S   wait_err
        BTST    #1,D0                   ; DONE
        BNE.S   wait_end
        DBRA    D1,.poll
wait_err:
        ADDQ.W  #1,v_errors
wait_end:
        MOVE.W  #FAB_STOP,FAB_CTRL(A0)
        MOVE.W  #FAB_ST_W1C,FAB_STATUS(A0)
        RTS

; A0＝チャネル、A6＝ACRTC_AR。DONE か ERROR まで、ACRTC の SR を読みながら待つ（ブリッジの調停で、68000 の CQ と
; DMA の FS・FSD が取り合う。DR-248）。読んだ値は和にして v_acsr に足す。
wait_ac:
        MOVE.W  #2000,D1
.poll   MOVE.W  (A6),D2
        ADD.W   D2,v_acsr
        MOVE.W  FAB_STATUS(A0),D0
        BTST    #3,D0
        BNE.S   wait_err
        BTST    #1,D0
        BNE.S   wait_end
        DBRA    D1,.poll
        BRA.S   wait_err

rom_end:
