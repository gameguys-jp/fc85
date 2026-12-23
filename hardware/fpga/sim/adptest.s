; FPGA の模擬の試験のカートリッジ（sim.py --adptest。DR-271）。MSM5205 と文字 ROM を使い続ける：
;   - Fabric のチャネル 0 で port 0（でたらめな byte）→ port 5。MSM5205 は 8 kHz で鳴り続ける。終わったら続けて始める。
;   - チャネル 1 で port 9（文字 ROM）→ port 0。読んだ値の和を画面に出す。
;   - 68000 は BIOS で JIS X 0201 と区点の文字列を描く（文字 ROM のいろいろな番地を読む）。
; ベンド（clock adpcm、adpcm、char）は sim.py --script で入れる。MSM5205 の値の列は --adplog で比べる。
; 値はすべて試験のためのもので、機械の仕様ではない。

        INCLUDE "fc85.inc"
        INCLUDE "bios.inc"

COUNT           EQU     1500            ; ADPCM の 1 回の転送の byte 数
CHARS           EQU     1000            ; 文字 ROM の 1 回の転送の byte 数
SRC_BUF         EQU     $0000           ; Staging の、鳴らす値（4 KB）
DST_BUF         EQU     $2000           ; Staging の、文字 ROM から読んだ値の先
COL_BG          EQU     0
COL_TEXT        EQU     15

        RSSET   APP_RAM
v_seed          RS.W    1
v_round         RS.W    1
v_sum           RS.W    1               ; 文字 ROM から読んだ値の和
v_status        RS.W    1               ; ADPCM_STATUS の和

        ORG     CART
cart_header:
        DC.L    CART_MAGIC
        DC.W    CART_HDR_VERSION
        DC.W    0
        DC.L    start
        DC.L    rom_end-CART
        DC.B    "FPGA ADPTEST    "
        ASSERT  *=CART+cart_header_size

start:
        LEA     INITIAL_SSP,SP
        MOVE.W  #$4D2B,v_seed
        CLR.W   v_round
        CLR.W   v_sum
        CLR.W   v_status
        MOVEQ   #COL_BG,D0
        JSR     BIOS_CLS
        LEA     STAGING+SRC_BUF,A2
        MOVE.W  #$1000/2-1,D6
.fill   BSR     rnd
        MOVE.W  D0,(A2)+
        DBRA    D6,.fill
        LEA     FABRIC_CH0,A0
        BSR     adpcm
        MOVE.W  #ADPCM_CTL_8K,ADPCM_CTRL

main_loop:
        JSR     BIOS_WAIT_VBL
        LEA     FABRIC_CH0,A0
        MOVE.W  FAB_STATUS(A0),D0
        BTST    #0,D0                   ; BUSY
        BNE.S   .on
        BSR     adpcm
.on     MOVE.W  ADPCM_STATUS,D0
        ADD.W   D0,v_status
        MOVE.W  #ADPCM_ST_UNDERRUN,ADPCM_STATUS
        ; 文字 ROM → Staging
        LEA     FABRIC_CH1,A0
        BSR     rnd
        ANDI.W  #$7BFF,D0
        MOVE.W  D0,D1
        MOVE.W  #PORT_CHAR_ROM,D0
        MOVE.W  #PORT_STAGING,D2
        MOVE.W  #DST_BUF,D3
        MOVE.W  #CHARS,D6
        BSR     xfer
        ; 文字列（始まりを 1 字ずつずらす）
        MOVE.W  v_round,D0
        ANDI.W  #15,D0
        LEA     ank(PC),A0
        ADDA.W  D0,A0
        MOVEQ   #8,D0
        MOVEQ   #32,D1
        MOVE.W  #COL_TEXT,D2
        MOVEQ   #COL_BG,D3
        JSR     BIOS_PUTS
        MOVE.W  v_round,D0
        ANDI.W  #7,D0
        ADD.W   D0,D0
        LEA     kuten(PC),A0
        ADDA.W  D0,A0
        MOVEQ   #8,D0
        MOVEQ   #56,D1
        MOVE.W  #COL_TEXT,D2
        MOVEQ   #COL_BG,D3
        JSR     BIOS_PUTS_KUTEN
        ; 読んだ値の和
        LEA     FABRIC_CH1,A0
        MOVE.W  #6000,D1
.poll   MOVE.W  FAB_STATUS(A0),D0
        ANDI.W  #FAB_ST_DONE,D0
        BNE.S   .end
        DBRA    D1,.poll
.end    LEA     STAGING+DST_BUF,A1
        MOVE.W  #CHARS/2-1,D1
        MOVE.W  v_sum,D0
.sum    ADD.W   D0,D0
        ADD.W   (A1)+,D0
        DBRA    D1,.sum
        MOVE.W  D0,v_sum
        LEA     v_round,A3
        MOVEQ   #2,D6
        MOVEQ   #8,D7
.show   MOVEQ   #0,D4
        MOVE.W  (A3)+,D4
        MOVEQ   #4,D5
        MOVE.W  D7,D0
        MOVEQ   #8,D1
        MOVE.W  #COL_TEXT,D2
        MOVEQ   #COL_BG,D3
        MOVEM.L D6-D7/A3,-(SP)
        JSR     BIOS_PUT_HEX
        MOVEM.L (SP)+,D6-D7/A3
        ADDI.W  #40,D7
        DBRA    D6,.show
        ADDQ.W  #1,v_round
        BRA     main_loop

; でたらめな語を D0.W に返す。
rnd:
        MOVE.W  v_seed,D0
        MULU    #$6255,D0
        ADDI.W  #$3619,D0
        MOVE.W  D0,v_seed
        ROR.W   #8,D0
        RTS

; Staging のでたらめな byte を ADPCM へ。A0＝チャネル。
adpcm:
        MOVE.W  #PORT_STAGING,D0
        MOVE.W  #SRC_BUF,D1
        MOVE.W  #PORT_ADPCM,D2
        MOVEQ   #0,D3
        MOVE.W  #COUNT,D6

; A0＝チャネル、D0.W＝SRC、D1.W＝SRC_ADDR、D2.W＝DST、D3.W＝DST_ADDR、D6.W＝COUNT。8 bit で 1 つずつ、すぐ始める。
xfer:
        MOVE.W  #FAB_STOP,FAB_CTRL(A0)
        MOVE.W  #FAB_ST_W1C,FAB_STATUS(A0)
        MOVE.W  D0,FAB_SRC(A0)
        MOVE.W  D2,FAB_DST(A0)
        MOVE.W  D1,FAB_SRC_ADDR_L(A0)
        MOVE.W  D3,FAB_DST_ADDR_L(A0)
        MOVE.W  D6,FAB_COUNT(A0)
        MOVE.W  #1,FAB_SRC_STEP(A0)
        MOVE.W  #1,FAB_DST_STEP(A0)
        MOVE.W  #FMT_8_8,FAB_FORMAT(A0)
        MOVE.W  #$FFFF,FAB_MASK(A0)
        MOVE.W  #0,FAB_XOR(A0)
        MOVE.W  #0,FAB_SHIFT(A0)
        MOVE.W  #TRG_NOW,FAB_TRIGGER(A0)
        MOVE.W  #FAB_START,FAB_CTRL(A0)
        RTS

ank:    DC.B    "ABCDEFGHIJKLMNOPQRSTUVWX0123456789abcdefghijkl",0
        EVEN
kuten:  DC.W    $0402,$0504,$1601,$1720,$2033,$2510,$3012,$4001,$0410,$0520,$1933,$2811,$3544,$0302,0

rom_end:
