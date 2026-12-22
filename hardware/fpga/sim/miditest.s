; FPGA の模擬の試験のカートリッジ（sim.py --midi）。ACIA（MIDI）の送受信を、MIDI OUT を MIDI IN に戻した線
; （1 台）か、2 台を互いにつないだ線（--twin）で回す。毎フレーム：
;   1. 割込みを止めて（SR のマスク 5）、TDRE を見ながら 3 byte を送り、RDRF を見ながら 3 byte を受ける。状態を
;      読んだ回数と、その間の INPUT_IRQ_STATUS の MIDI のビットを数える（縁とアクセスの前後が回数に出る）。
;   2. 割込みを許し、2 byte を送り、BIOS の受信の割込みがリングに入れるのを、数えながら待つ（割込みの時刻）。
;   3. 割込みを止め、送信の割込みを許した CR で、状態の IRQ のビットを見ながら 2 byte を送る（1 つ目は奇数番地の
;      バイトの書込み）。戻ってきたものは読まずに置き、オーバーランを待つ。CR を戻して割込みを許す（BIOS が
;      状態→データで読む）。
;   4. 数えた値と受けた値の和を画面に出す（食い違いは画面の CRC に出る）。
; 値はすべて試験のためのもので、機械の仕様ではない。

        INCLUDE "fc85.inc"
        INCLUDE "bios.inc"

COL_BG          EQU     0
COL_TEXT        EQU     15
LIMIT           EQU     3000            ; 待つ回数の上限

        RSSET   APP_RAM
v_round         RS.W    1
v_tpoll         RS.W    1               ; TDRE を待って状態を読んだ回数
v_rpoll         RS.W    1               ; RDRF を待って状態を読んだ回数
v_ibit          RS.W    1               ; その間に INPUT_IRQ_STATUS の MIDI のビットを見た回数（×4）
v_rsum          RS.W    1               ; 受けた byte（順に効く和）
v_wait          RS.W    1               ; 割込みで受けるのを待った回数
v_qpoll         RS.W    1               ; 状態の IRQ のビットを待った回数
v_stsum         RS.W    1               ; 読んだ状態の和
v_tmo           RS.W    1               ; 時間切れ
v_vars_end      RS.B    0

        ORG     CART
cart_header:
        DC.L    CART_MAGIC
        DC.W    CART_HDR_VERSION
        DC.W    0
        DC.L    start
        DC.L    rom_end-CART
        DC.B    "FPGA MIDITEST   "
        ASSERT  *=CART+cart_header_size

start:
        LEA     INITIAL_SSP,SP
        LEA     v_round,A0
        MOVEQ   #(v_vars_end-v_round)/2-1,D0
.clr    CLR.W   (A0)+
        DBRA    D0,.clr
        MOVEQ   #COL_BG,D0
        JSR     BIOS_CLS

main_loop:
        JSR     BIOS_WAIT_VBL
        ; 1. 割込みを止めて、見ながら送り、見ながら受ける
        MOVE.W  #$2500,SR
        MOVE.W  v_round,D1
        MOVEQ   #3-1,D6
.send1  BSR     tx_poll
        ADDI.B  #$35,D1
        DBRA    D6,.send1
        MOVEQ   #3-1,D6
.recv1  BSR     rx_poll
        DBRA    D6,.recv1
        ; 2. 割込みを許し、2 byte を送り、BIOS がリングに入れるのを待つ
        MOVE.W  bios_midi_head,D5
        MOVE.W  #$2000,SR
        MOVE.W  v_round,D1
        EORI.B  #$A5,D1
        BSR     tx_poll
        NOT.B   D1
        BSR     tx_poll
        MOVE.W  #LIMIT,D7
.wait2  ADDQ.W  #1,v_wait
        MOVE.W  bios_midi_head,D0
        SUB.W   D5,D0
        ANDI.W  #63,D0
        CMPI.W  #2,D0
        BHS.S   .got2
        DBRA    D7,.wait2
        ADDQ.W  #1,v_tmo
.got2   BSR     drain
        ; 3. 割込みを止め、送信の割込みを許した CR で、状態の IRQ のビットを見ながら送る
        MOVE.W  #$2500,SR
        MOVE.B  #ACIA_MIDI|$20,MIDI_CTRL       ; CR6:5＝01（送信の割込み）
        MOVE.B  MIDI_STATUS,D0
        ADD.B   D0,v_stsum+1
        MOVE.W  v_round,D1
        ROL.B   #3,D1
        MOVE.B  D1,MIDI_DATA+1                  ; 奇数番地のバイト（68000 は D15–D8 にも同じ値を出す）
        MOVE.B  MIDI_STATUS,D0
        ADD.B   D0,v_stsum+1
        ADDQ.B  #7,D1
        MOVE.B  D1,MIDI_DATA                    ; TDR が埋まり、IRQ のビットが落ちる
        MOVE.W  #LIMIT,D7
.irq3   ADDQ.W  #1,v_qpoll
        MOVE.B  MIDI_STATUS,D0
        BMI.S   .irq3b
        DBRA    D7,.irq3
        ADDQ.W  #1,v_tmo
.irq3b  ADD.B   D0,v_stsum+1
        MOVE.B  #ACIA_MIDI,MIDI_CTRL
        ; 戻ってくる 2 byte は読まずに置き、オーバーランを待つ
        MOVE.W  #LIMIT,D7
.ov3    MOVE.B  MIDI_STATUS,D0
        BTST    #5,D0
        DBNE    D7,.ov3
        BNE.S   .ov3b
        ADDQ.W  #1,v_tmo
.ov3b   ADD.B   D0,v_stsum+1
        MOVE.W  #$2000,SR                       ; BIOS の割込みが状態→データで読んで解除する
        NOP
        BSR     drain
        ; 4. 画面（3 列×3 行）
        MOVE.W  #COL_TEXT,D2
        MOVEQ   #COL_BG,D3
        MOVEQ   #4,D5
        LEA     v_round,A1
        LEA     pos,A2
        MOVEQ   #(v_vars_end-v_round)/2-1,D6
.show   MOVEQ   #0,D4
        MOVE.W  (A1)+,D4
        MOVE.W  (A2)+,D0
        MOVE.W  (A2)+,D1
        JSR     BIOS_PUT_HEX
        DBRA    D6,.show
        ADDQ.W  #1,v_round
        BRA     main_loop

pos:    DC.W    8,8, 48,8, 88,8
        DC.W    8,18, 48,18, 88,18
        DC.W    8,28, 48,28, 88,28

; D1.B を送る（TDRE を待つ。読んだ回数を v_tpoll に）。D0・D7 を壊す。
tx_poll:
        MOVE.W  #LIMIT,D7
.poll   ADDQ.W  #1,v_tpoll
        MOVE.B  MIDI_STATUS,D0
        BTST    #1,D0
        DBNE    D7,.poll
        BNE.S   .ok
        ADDQ.W  #1,v_tmo
.ok     MOVE.B  D1,MIDI_DATA
        RTS

; RDRF を待って RDR を読み、v_rsum に足す（読んだ回数を v_rpoll に、そのときの INPUT_IRQ_STATUS の MIDI の
; ビットを v_ibit に）。D0・D2・D7 を壊す。
rx_poll:
        MOVE.W  #LIMIT,D7
.poll   ADDQ.W  #1,v_rpoll
        MOVE.W  INPUT_IRQ_STATUS,D2
        ANDI.W  #INPUT_IRQ_MIDI,D2
        ADD.W   D2,v_ibit
        MOVE.B  MIDI_STATUS,D0
        BTST    #0,D0
        DBNE    D7,.poll
        BNE.S   .ok
        ADDQ.W  #1,v_tmo
        RTS
.ok     MOVE.B  MIDI_DATA,D0
        ADD.B   D0,v_rsum+1
        ROL.W   v_rsum
        RTS

; BIOS の受信のリングから全部取り出して v_rsum に足す。D0・D2・A0 を壊す。
drain:
        LEA     bios_midi_buf,A0
        MOVE.W  bios_midi_tail,D2
.next   CMP.W   bios_midi_head,D2
        BEQ.S   .done
        MOVE.B  0(A0,D2.W),D0
        ADD.B   D0,v_rsum+1
        ROL.W   v_rsum
        ADDQ.W  #1,D2
        ANDI.W  #63,D2
        BRA.S   .next
.done   MOVE.W  D2,bios_midi_tail
        RTS

rom_end:
