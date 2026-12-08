; SAMPLE 12：仕様書 §11 の Composite feedback。本体の VIDEO OUT を映像入力基板（拡張）の VIDEO IN に
; ケーブルで戻し、取り込んだ絵を画面の中の矩形に描き戻す。描き戻した絵がまた取り込まれるので、絵の中に絵が
; 続く。m68kasm で組む（build.py）。説明は README.md。エミュレータでは fc85 --video-in loop で基板をつなぐ
; （DR-209）。
;
; 映像入力基板は、輝度だけを 128×96、8 bit で取り込む（仕様書 §10）。PACK では 2 つの標本の上位 4 bit を
; 1 byte にする（先の標本が下位ニブル。ACRTC の語は下位のニブルから左に出る）。port 8 は 8 bit なので、
; Fabric で 2 回に分け、偶数番地の byte を VRAM の語の下位 byte、奇数番地を上位 byte に運ぶ。
;
; 方向キー  描き戻す矩形を動かす（横 4 画素、縦 2 ライン）
; A         PACK（16 階調、128×96）と 8 bit（1 標本を 2 画素：下位 4 bit と上位 4 bit。256×96）
; B         取り込む間隔（1・2・4・8 フィールドに 1 回）
; C         描き戻しを置換と EOR で切り替える
; START     動く四角（種）を出す・消す
;
; パレットは 16 階調の灰色にする（入力は輝度だけ）。番地とビットの名前は fc85.inc、BIOS の約束は bios.inc。

        INCLUDE "fc85.inc"
        INCLUDE "bios.inc"

; ------------------------------------------------------------------ 定数

SCREEN_W        EQU     256
SCREEN_H        EQU     192
INSET_W         EQU     128             ; PACK の矩形（画素）
INSET_H         EQU     96
WIDE_W          EQU     256             ; 8 bit の矩形の幅
BOX             EQU     16              ; 種の四角
Y_TOP           EQU     8               ; 種が動く範囲（題の行の下から状態の行の上まで）
Y_STATUS        EQU     184
FAB_TIMEOUT     EQU     60000           ; STATUS を読む回数の上限

COL_BG          EQU     0
COL_DIM         EQU     9
COL_TEXT        EQU     15

; ------------------------------------------------------------------ Main RAM

        RSSET   APP_RAM
v_frame         RS.W    1               ; +0
v_errors        RS.W    1               ; +2 Fabric の誤りと時間切れの数
v_caps          RS.W    1               ; +4 描き戻した枚数
v_lost          RS.W    1               ; +6 基板が捨てた枚数（LOST を見た数）
v_has           RS.W    1               ; 映像入力基板がある
v_signal        RS.W    1               ; 前に見た STATUS の SIGNAL
v_ix            RS.W    1               ; 描き戻す矩形の左上
v_iy            RS.W    1
v_pack          RS.W    1
v_rate          RS.W    1               ; 0〜3（1・2・4・8 フィールド）
v_eor           RS.W    1
v_seed          RS.W    1
v_bx            RS.W    1               ; 種の四角
v_by            RS.W    1
v_dx            RS.W    1
v_dy            RS.W    1
v_drawn         RS.W    1               ; 四角を v_ox・v_oy に描いてある
v_ox            RS.W    1
v_oy            RS.W    1
v_dirty         RS.W    1               ; 状態の行を描き直す
v_fab_st        RS.W    1               ; 最後に誤りか時間切れにした Fabric の STATUS
v_vars_end      RS.B    0
        ASSERT  v_vars_end<=$110000

; ------------------------------------------------------------------ 見出し（bios-abi.md §04）

        ORG     CART
cart_header:
        DC.L    CART_MAGIC
        DC.W    CART_HDR_VERSION
        DC.W    0
        DC.L    start
        DC.L    rom_end-CART
        DC.B    "SAMPLE 12       "      ; 題名（16 字、空白で埋める）
        ASSERT  *=CART+cart_header_size

; ------------------------------------------------------------------ 入口

start:
        LEA     INITIAL_SSP,SP
        LEA     APP_RAM,A0
        MOVE.W  #(v_vars_end-APP_RAM+3)/4-1,D0
.clr    CLR.L   (A0)+
        DBRA    D0,.clr
        LEA     ACRTC_AR,A6             ; A6 はいつも ACRTC（AR は r00 のまま使う）
        MOVE.W  #(SCREEN_W-INSET_W)/2,v_ix
        MOVE.W  #(SCREEN_H-INSET_H)/2,v_iy
        MOVE.W  #1,v_pack
        MOVE.W  #2,v_rate
        MOVE.W  #1,v_seed
        MOVE.W  #24,v_bx
        MOVE.W  #32,v_by
        MOVE.W  #2,v_dx
        MOVE.W  #1,v_dy
        LEA     pal_grey(PC),A0
        JSR     BIOS_SET_PAL
        LEA     FABRIC_CH0,A1
        BSR     fab_prep
        BSR     clear_screen
        MOVE.W  bios_modules,D0
        BTST    #FABRIC_MOD_VIDEO_IN_B,D0
        BEQ.S   main_loop
        MOVE.W  #1,v_has
        MOVE.W  #CAP_ST_DONE|CAP_ST_LOST,CAPTURE_STATUS
        BSR     apply_ctrl

main_loop:
        JSR     BIOS_WAIT_VBL
        ADDQ.W  #1,v_frame
        BSR     input
        TST.W   v_has
        BEQ.S   .seed
        BSR     grab
.seed   BSR     seed
        BSR     status
        BRA.S   main_loop

; ------------------------------------------------------------------ 入力

input:
        JSR     BIOS_READ_PAD           ; D0.W＝PORT_A、D1.W＝新しく押したビット
        MOVE.W  D0,D6
        MOVE.W  D1,D7
        BTST    #PAD_A_B,D7
        BEQ.S   .b
        EORI.W  #1,v_pack
        BNE.S   .a1
        MOVE.W  #0,v_ix                 ; 8 bit は幅が画面いっぱい
.a1     BSR     clear_screen
        BSR     .ctrl
.b      BTST    #PAD_B_B,D7
        BEQ.S   .c
        MOVE.W  v_rate,D0
        ADDQ.W  #1,D0
        ANDI.W  #3,D0
        MOVE.W  D0,v_rate
        BSR     .ctrl
.c      BTST    #PAD_C_B,D7
        BEQ.S   .s
        EORI.W  #1,v_eor
        MOVE.W  #1,v_dirty
.s      BTST    #PAD_START_B,D7
        BEQ.S   .move
        EORI.W  #1,v_seed
        BSR     erase_box               ; D5・D7 を壊す
        MOVE.W  #1,v_dirty
.move   MOVE.W  v_ix,D4
        MOVE.W  v_iy,D5
        MOVE.W  #SCREEN_W-INSET_W,D2     ; 左上の x の上限
        TST.W   v_pack
        BNE.S   .lft
        MOVEQ   #0,D2
.lft    BTST    #PAD_LEFT_B,D6
        BEQ.S   .r
        SUBQ.W  #4,D4
.r      BTST    #PAD_RIGHT_B,D6
        BEQ.S   .u
        ADDQ.W  #4,D4
.u      BTST    #PAD_UP_B,D6
        BEQ.S   .d
        SUBQ.W  #2,D5
.d      BTST    #PAD_DOWN_B,D6
        BEQ.S   .x0
        ADDQ.W  #2,D5
.x0     TST.W   D4
        BGE.S   .x1
        MOVEQ   #0,D4
.x1     CMP.W   D2,D4
        BLE.S   .y0
        MOVE.W  D2,D4
.y0     TST.W   D5
        BGE.S   .y1
        MOVEQ   #0,D5
.y1     CMPI.W  #SCREEN_H-INSET_H,D5
        BLE.S   .set
        MOVE.W  #SCREEN_H-INSET_H,D5
.set    MOVE.W  D4,v_ix
        MOVE.W  D5,v_iy
.ret    RTS
.ctrl   MOVE.W  #1,v_dirty
        TST.W   v_has
        BEQ.S   .ret
        BRA     apply_ctrl

; CAPTURE_CTRL を v_rate・v_pack から書く（取り込みは止めない）。D0 を壊す。
apply_ctrl:
        MOVE.W  v_rate,D0
        ADD.W   D0,D0                   ; CAP_RATE は bit 1–2
        ORI.W   #CAP_RUN,D0
        TST.W   v_pack
        BEQ.S   .wr
        ORI.W   #CAP_PACK,D0
.wr     MOVE.W  D0,CAPTURE_CTRL
        RTS

; ------------------------------------------------------------------ 取り込んだ絵

; 終えた 1 枚があれば描き戻して面を返す。LOST と SIGNAL を数える・覚える。
grab:
        MOVE.W  CAPTURE_STATUS,D0
        MOVE.W  D0,D1
        ANDI.W  #CAP_ST_SIGNAL,D1
        CMP.W   v_signal,D1
        BEQ.S   .lost
        MOVE.W  D1,v_signal
        MOVE.W  #1,v_dirty
.lost   BTST    #1,D0                   ; LOST
        BEQ.S   .done
        ADDQ.W  #1,v_lost
        MOVE.W  #CAP_ST_LOST,CAPTURE_STATUS
        MOVE.W  #1,v_dirty
.done   BTST    #0,D0                   ; DONE
        BEQ.S   .ret
        BSR.S   blit
        ADDQ.W  #1,v_caps
        MOVE.W  #CAP_ST_DONE,CAPTURE_STATUS     ; 面を返す
.ret    RTS

; port 8 の面を矩形 (v_ix, v_iy) に描き戻す。1 回目は偶数番地の byte を語の下位へ（置換か EOR）、
; 2 回目は奇数番地の byte を上位へ（OR か EOR）。語は Fabric が port 1 で運ぶので、その間だけ CCR の DDM を
; 立てる。D0〜D7 を壊す。
blit:
        BSR     ddm_on
        MOVE.W  v_iy,D0
        EXT.L   D0
        LSL.L   #6,D0                   ; 1 ラインが 64 語
        MOVE.W  v_ix,D1
        LSR.W   #2,D1
        ADD.W   D1,D0                   ; 語番地
        MOVE.L  D0,-(SP)
        MOVE.W  #ACRTC_DWT,D2
        TST.W   v_eor
        BEQ.S   .p1
        MOVE.W  #ACRTC_DMOD|ACRTC_OPM_EOR,D2
.p1     MOVEQ   #0,D3
        MOVEQ   #0,D4
        BSR.S   .pass
        MOVE.L  (SP)+,D0
        MOVE.W  #ACRTC_DMOD|ACRTC_OPM_OR,D2
        TST.W   v_eor
        BEQ.S   .p2
        MOVE.W  #ACRTC_DMOD|ACRTC_OPM_EOR,D2
.p2     MOVEQ   #1,D3
        MOVEQ   #8,D4
        BSR.S   .pass
        BRA     ddm_off
; D0.L＝語番地、D2＝コマンド、D3＝port 8 の最初の番地、D4＝SHIFT（0 で下位 byte、8 で上位 byte）
.pass   BSR     set_rwp
        MOVE.W  D2,D5
        BSR     ac_put
        MOVEQ   #INSET_W/4-1,D5         ; PACK：32 語×96 ライン
        MOVE.W  #INSET_W/4*INSET_H,D6
        TST.W   v_pack
        BNE.S   .wd
        MOVEQ   #WIDE_W/4-1,D5          ; 8 bit：64 語×96 ライン
        MOVE.W  #WIDE_W/4*INSET_H,D6
.wd     BSR     ac_put
        MOVE.W  #-(INSET_H-1),D5
        BSR     ac_put
        LEA     FABRIC_CH0,A1
        MOVE.W  #PORT_CAPTURE,FAB_SRC(A1)
        MOVE.W  #PORT_ACRTC,FAB_DST(A1)
        MOVE.W  D3,FAB_SRC_ADDR_L(A1)
        MOVE.W  #0,FAB_DST_ADDR_L(A1)
        MOVE.W  D6,FAB_COUNT(A1)
        MOVE.W  #2,FAB_SRC_STEP(A1)
        MOVE.W  #0,FAB_DST_STEP(A1)
        MOVE.W  #FMT_8_16,FAB_FORMAT(A1)
        MOVE.W  #$FFFF,FAB_MASK(A1)
        MOVE.W  #0,FAB_XOR(A1)
        MOVE.W  D4,FAB_SHIFT(A1)
        MOVEQ   #TRG_NOW,D0
        BRA     fab_go_wait

; ------------------------------------------------------------------ 種の四角

seed:
        TST.W   v_seed
        BNE.S   .on
        RTS
.on     BSR     erase_box
        MOVE.W  v_bx,D0
        ADD.W   v_dx,D0
        BGE.S   .x1
        NEG.W   v_dx
        MOVEQ   #0,D0
.x1     CMPI.W  #SCREEN_W-BOX,D0
        BLE.S   .y0
        NEG.W   v_dx
        MOVE.W  #SCREEN_W-BOX,D0
.y0     MOVE.W  v_by,D1
        ADD.W   v_dy,D1
        CMPI.W  #Y_TOP,D1
        BGE.S   .y1
        NEG.W   v_dy
        MOVEQ   #Y_TOP,D1
.y1     CMPI.W  #Y_STATUS-BOX,D1
        BLE.S   .draw
        NEG.W   v_dy
        MOVE.W  #Y_STATUS-BOX,D1
.draw   MOVE.W  D0,v_bx
        MOVE.W  D1,v_by
        MOVE.W  D0,v_ox
        MOVE.W  D1,v_oy
        MOVE.W  #1,v_drawn
        MOVE.W  v_frame,D0
        LSR.W   #2,D0
        ANDI.W  #7,D0
        ADDQ.W  #8,D0                   ; 明るさを 8〜15 で回す
        BSR     set_color
        BRA.S   box_at

; 前に描いた四角を背景の色で消す。D0〜D5・D7 を壊す。
erase_box:
        TST.W   v_drawn
        BNE.S   .go
        RTS
.go     MOVE.W  #0,v_drawn
        MOVEQ   #COL_BG,D0
        BSR     set_color
; 四角を v_ox・v_oy に今の色で描く。
box_at:
        MOVE.W  v_ox,D0
        MOVE.W  v_oy,D1
        MOVE.W  D0,D2
        ADDI.W  #BOX-1,D2
        MOVE.W  D1,D3
        ADDI.W  #BOX-1,D3
        MOVEQ   #0,D4
        BRA     rect

; ------------------------------------------------------------------ 字

clear_screen:
        MOVEQ   #COL_BG,D0
        JSR     BIOS_CLS
        MOVE.W  #0,v_drawn
        LEA     s_title(PC),A0
        MOVEQ   #8,D0
        MOVEQ   #0,D1
        MOVE.W  #COL_TEXT,D2
        MOVEQ   #COL_BG,D3
        JSR     BIOS_PUTS
        MOVE.W  #1,v_dirty
        RTS

; 状態の行（16 フレームごとか、変わったとき）。
status:
        MOVE.W  v_frame,D0
        ANDI.W  #15,D0
        BNE.S   .chk
        MOVE.W  #1,v_dirty
.chk    TST.W   v_dirty
        BEQ     .ret
        MOVE.W  #0,v_dirty
        MOVEQ   #COL_BG,D3              ; 以下、BIOS は出力のほかのレジスタを保つ
        MOVE.W  #COL_DIM,D2
        MOVE.W  #Y_STATUS,D1
        MOVEQ   #0,D0
        LEA     s_blank(PC),A0
        JSR     BIOS_PUTS
        TST.W   v_has
        BNE.S   .board
        MOVE.W  #COL_TEXT,D2
        LEA     s_noboard(PC),A0
        JMP     BIOS_PUTS
.board  LEA     s_cap(PC),A0
        JSR     BIOS_PUTS
        MOVE.W  #COL_TEXT,D2
        MOVEQ   #0,D4
        MOVE.W  v_caps,D4
        MOVEQ   #4,D5
        MOVEQ   #28,D0
        JSR     BIOS_PUT_HEX
        MOVE.W  #COL_DIM,D2
        LEA     s_lost(PC),A0
        MOVEQ   #68,D0
        JSR     BIOS_PUTS
        MOVE.W  #COL_TEXT,D2
        MOVE.W  v_lost,D4
        MOVEQ   #4,D5
        MOVEQ   #104,D0
        JSR     BIOS_PUT_HEX
        MOVE.W  #144,D0
        TST.W   v_signal
        BNE.S   .mode
        LEA     s_nosig(PC),A0
        JMP     BIOS_PUTS
.mode   LEA     s_pack(PC),A0
        TST.W   v_pack
        BNE.S   .m1
        LEA     s_8bit(PC),A0
.m1     JSR     BIOS_PUTS
        MOVEQ   #1,D4
        MOVE.W  v_rate,D5
        LSL.W   D5,D4
        MOVEQ   #1,D5
        MOVE.W  #192,D0
        JSR     BIOS_PUT_HEX
        LEA     s_put(PC),A0
        TST.W   v_eor
        BEQ.S   .m2
        LEA     s_eor(PC),A0
.m2     MOVE.W  #208,D0
        JSR     BIOS_PUTS
        TST.W   v_errors
        BEQ.S   .ret
        MOVEQ   #0,D4
        MOVE.W  v_errors,D4
        MOVEQ   #2,D5
        MOVE.W  #236,D0
        JMP     BIOS_PUT_HEX
.ret    RTS

; ------------------------------------------------------------------ ACRTC と Data Fabric

; A1＝チャネル。止めて、印を消す。
fab_prep:
        MOVE.W  #FAB_STOP,FAB_CTRL(A1)
        MOVE.W  #FAB_ST_W1C,FAB_STATUS(A1)
        RTS

; TRIGGER を D0 にして始め、DONE か ERROR を待って止める。誤りと時間切れは v_errors に数える。D0・D1 を壊す。
fab_go_wait:
        MOVE.W  D0,FAB_TRIGGER(A1)
        MOVE.W  #FAB_START,FAB_CTRL(A1)
        MOVE.L  #FAB_TIMEOUT,D1
.wait   MOVE.W  FAB_STATUS(A1),D0
        BTST    #3,D0                   ; ERROR
        BNE.S   .bad
        BTST    #1,D0                   ; DONE
        BNE     fab_prep
        SUBQ.L  #1,D1
        BNE.S   .wait
.bad    ADDQ.W  #1,v_errors
        MOVE.W  D0,v_fab_st
        MOVE.W  #1,v_dirty
        BRA     fab_prep

; CCR の DDM を立てる・下ろす。ACRTC が仕事を終えてから書く（DDM は実行を始めたときの値で決まる）。
; D0・D7 を壊す。
ddm_on:
        MOVE.W  #ACRTC_CCR_DDM|ACRTC_CCR_GBM4,D0
        BRA.S   set_ccr
ddm_off:
        MOVE.W  #ACRTC_CCR_GBM4,D0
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
        BSR     ac_put
        MOVE.L  D0,D5
        LSR.L   #8,D5
        LSR.L   #4,D5
        ANDI.W  #$00FF,D5
        ORI.W   #$4000,D5
        BSR     ac_put
        MOVE.W  #ACRTC_WPR|ACRTC_P_RWPL,D5
        BSR     ac_put
        MOVE.W  D0,D5
        LSL.W   #4,D5
        BRA     ac_put

; 描く色（CL0 と CL1）を D0.W（0〜15）にする。D0・D5・D7 を壊す。
set_color:
        ANDI.W  #15,D0
        MULU    #$1111,D0
        MOVE.W  #ACRTC_WPR|ACRTC_P_CL0,D5
        BSR     ac_put
        MOVE.W  D0,D5
        BSR     ac_put
        MOVE.W  #ACRTC_WPR|ACRTC_P_CL1,D5
        BSR     ac_put
        MOVE.W  D0,D5
        BRA     ac_put

; (D0,D1)〜(D2,D3)（画面の座標、両端を含む）を塗る。D4＝OPM。y は符号を変えて渡す（bios-abi.md §06）。
; D5・D7 を壊す。
rect:
        MOVE.W  #ACRTC_AMOVE,D5
        BSR     ac_put
        MOVE.W  D0,D5
        BSR     ac_put
        MOVE.W  D1,D5
        NEG.W   D5
        BSR     ac_put
        MOVE.W  #ACRTC_AFRCT,D5
        OR.W    D4,D5
        BSR     ac_put
        MOVE.W  D2,D5
        BSR     ac_put
        MOVE.W  D3,D5
        NEG.W   D5
        BRA     ac_put

; D5.W を FIFO に書く。SR の WFR を確かめてから（DR-033）。A6＝ACRTC_AR、AR は r00。D7 を壊す。
ac_put:
        MOVE.W  (A6),D7
        BTST    #ACRTC_SR_WFR_B,D7
        BEQ     ac_put
        MOVE.W  D5,2(A6)
        RTS

; ------------------------------------------------------------------ 表

pal_grey:       DC.W    $0000,$0111,$0222,$0333,$0444,$0555,$0666,$0777
                DC.W    $0888,$0999,$0AAA,$0BBB,$0CCC,$0DDD,$0EEE,$0FFF

s_title:        DC.B    "SAMPLE 12  COMPOSITE FEEDBACK",0
s_blank:        DC.B    "                                ",0
s_noboard:      DC.B    "NO VIDEO IN BOARD",0
s_cap:          DC.B    "CAP",0
s_lost:         DC.B    "LOST",0
s_nosig:        DC.B    "NO SIGNAL",0
s_pack:         DC.B    "PACK R",0
s_8bit:         DC.B    "8BIT R",0
s_put:          DC.B    "PUT",0
s_eor:          DC.B    "EOR",0
        EVEN

rom_end:
