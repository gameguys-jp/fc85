; 内蔵の画面を描く部品（bios.s から INCLUDE）。絵のデータは look_data.s（tools/design/look.py の生成物）。

LOOK_PAPER      EQU     1               ; 紙の色（つなぐ・しらべるの地）
LOOK_CRIMSON    EQU     13              ; 赤（とまったときの地）

; (A0) の矩形の列を描く。A0 は列の次の byte を指して戻る。ほかは保つ。1 つの矩形は AMOVE と AFRCT の 6 語で、
; FIFO が空なら続けて書く（fifo_emit。A4＝ACRTC_DATA、D7＝続けて書いてよい語の数）。色は CL0 だけを替える
; （パターン RAM は 0。BIOS の初期値）。
look_rects:
        MOVEM.L D0-D1/D5-D7/A4,-(SP)
        MOVE.W  #ACRTC_FIFO,ACRTC_AR
        LEA     ACRTC_DATA,A4
        MOVEQ   #0,D7
.group  MOVEQ   #0,D1
        MOVE.B  (A0)+,D1                ; 色。$FF で終わり
        BMI.S   .done
        MULU    #$1111,D1
        MOVE.W  #ACRTC_WPR|ACRTC_P_CL0,D0
        BSR     fifo_emit
        MOVE.W  D1,D0
        BSR     fifo_emit
        MOVEQ   #0,D5
        MOVE.B  (A0)+,D5
        SUBQ.W  #1,D5
.rect   MOVE.W  #ACRTC_AMOVE,D0
        BSR.S   .corner
        MOVE.W  #ACRTC_AFRCT|ACRTC_OPM_REP,D0
        BSR.S   .corner
        DBRA    D5,.rect
        BRA.S   .group
.done   MOVEM.L (SP)+,D0-D1/D5-D7/A4
        RTS
.corner BSR     fifo_emit               ; 命令、x、−y
        MOVEQ   #0,D0
        MOVE.B  (A0)+,D0
        BSR     fifo_emit
        MOVEQ   #0,D0
        MOVE.B  (A0)+,D0
        NEG.W   D0
        BRA     fifo_emit

; (A0) の字の列を描く。A0 は列の次の語を指して戻る。ほかは保つ。
look_texts:
        TST.W   (A0)
        BMI.S   .done
        BSR.S   look_text
        BRA.S   look_texts
.done   ADDQ.L  #2,A0
        RTS

; (A0) の字の 1 項目（x、y、前景、背景、符号の列、0）を描く。A0 は次の項目を指して戻る。ほかは保つ。
look_text:
        MOVEM.L D0-D3,-(SP)
        MOVE.W  (A0)+,D0
        MOVE.W  (A0)+,D1
        MOVE.W  (A0)+,D2
        MOVE.W  (A0)+,D3
        BSR     bios_puts_kuten
.skip   TST.W   (A0)+
        BNE.S   .skip
        MOVEM.L (SP)+,D0-D3
        RTS

; とまったときの画面。割込みを止めたまま、BIOS の変数に残した値を出す。
look_fault_screen:
        LEA     look_palette,A0
        BSR     bios_set_pal
        MOVEQ   #LOOK_CRIMSON,D0
        BSR     bios_cls
        LEA     look_fault,A0
        BSR     look_rects
        LEA     look_fault_text,A0
        BSR     look_texts
        MOVEQ   #LOOK_PAPER,D2
        MOVEQ   #LOOK_CRIMSON,D3
        MOVEQ   #0,D4
        MOVE.W  bios_exc_vector,D4
        MOVEQ   #2,D5
        MOVE.W  #LOOK_VECTOR_X,D0
        MOVE.W  #LOOK_VECTOR_Y,D1
        BSR     bios_put_hex
        MOVE.L  bios_exc_pc,D4
        MOVEQ   #8,D5
        MOVE.W  #LOOK_PC_X,D0
        MOVE.W  #LOOK_PC_Y,D1
        BSR     bios_put_hex
        MOVEQ   #0,D4
        MOVE.W  bios_exc_sr,D4
        MOVEQ   #4,D5
        MOVE.W  #LOOK_SR_X,D0
        MOVE.W  #LOOK_SR_Y,D1
        BSR     bios_put_hex
        MOVE.L  bios_exc_addr,D4
        MOVEQ   #8,D5
        MOVE.W  #LOOK_ADDR_X,D0
        MOVE.W  #LOOK_ADDR_Y,D1
        BRA     bios_put_hex
