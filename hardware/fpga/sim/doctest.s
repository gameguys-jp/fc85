; FPGA の模擬の試験のカートリッジ（sim.py --doctest。DR-264）。DOC 子基板の 3 つの口を同時に使う：
;   - 32 個のオシレータに、でたらめな周波数・音量・頁・大きさ・モードを毎フレーム書く。走査の数 N も替える。
;     割込みはワンショットだけに許し、レベル 4 の処理が DOC_IRQ を読んで和にし、IE を落とす。
;   - Fabric のチャネル 0 で port 0 → port 2（波形 RAM への書込み）、チャネル 1 で port 2 → port 0（読出し）を同時に
;     動かす。読む番地は書いた番地のすぐ後ろ。多くのオシレータが同じ 2 KB を読んでいる間に書き換える。
;   - その間、68000 は DOC のレジスタと A/D を読み続ける（68000 のブリッジと P2A が E High の窓を取り合う）。Main RAM も
;     飛び飛びに読む（外の記憶の版で、波形の行の読みと、キャッシュに外れた行の読みを重ねる。LOG-128）。
; 読んだ値の和を画面に出す（値の食い違いは画面の CRC に出る）。DOC の出力はサイクルごとに比べる（sim.py --doclog）。
; ROUNDS 回ごとに RESET 命令を実行し、Boot ROM の始めから起動し直す（DOC の RES）。
; 値はすべて試験のためのもので、機械の仕様ではない。

        INCLUDE "fc85.inc"
        INCLUDE "bios.inc"

ROUNDS          EQU     9
OSCS            EQU     14              ; 1 フレームに書き直すオシレータの数
COUNT           EQU     1000            ; 1 回の転送の byte 数
SRC_BUF         EQU     $0000           ; Staging の、書く値（4 KB）
DST_BUF         EQU     $2000           ; Staging の、読んだ値の先
COL_BG          EQU     0
COL_TEXT        EQU     15

        RSSET   APP_RAM
v_seed          RS.W    1
v_round         RS.W    1
v_errors        RS.W    1
v_sum           RS.W    1               ; port 2 から読んだ値の和
v_regs          RS.W    1               ; 68000 が読んだレジスタの和
v_irqs          RS.W    1               ; DOC_IRQ の値の和
v_nirq          RS.W    1               ; 割込みの数
v_vars_end      RS.B    0

        ORG     CART
cart_header:
        DC.L    CART_MAGIC
        DC.W    CART_HDR_VERSION
        DC.W    0
        DC.L    start
        DC.L    rom_end-CART
        DC.B    "FPGA DOCTEST    "
        ASSERT  *=CART+cart_header_size

start:
        LEA     INITIAL_SSP,SP
        MOVE.W  #$4D2B,v_seed
        CLR.W   v_round
        CLR.W   v_errors
        CLR.W   v_regs
        CLR.W   v_irqs
        CLR.W   v_nirq
        MOVE.L  #irq_doc,JUMP_TABLE+(VEC_AUTO1-1+IRQ_DOC)*6+2
        MOVEQ   #COL_BG,D0
        JSR     BIOS_CLS
        ; 書く値：でたらめな byte（0 は少し入る。オシレータは 0 を読むと止まる）
        LEA     STAGING+SRC_BUF,A2
        MOVE.W  #$1000/2-1,D6
.fill   BSR     rnd
        MOVE.W  D0,(A2)+
        DBRA    D6,.fill
        ; すべてのオシレータを止める（電源投入の値はでたらめ）
        LEA     DOC_CONTROL,A0
        MOVEQ   #31,D6
.halt   MOVE.B  #DOC_CTL_HALT,(A0)
        ADDQ.L  #DOC_OSC_STRIDE,A0
        DBRA    D6,.halt
        ; 波形 RAM の始めの 16 KB を書く（1 byte おきの歩進で、チャネル 0 と 1 が同時に）。ほかは電源投入の 0 のまま
        MOVE.W  #0,D3
        LEA     FABRIC_CH0,A0
        BSR     fill_ram
        MOVE.W  #1,D3
        LEA     FABRIC_CH1,A0
        BSR     fill_ram
        LEA     FABRIC_CH0,A0
        BSR     wait_done
        LEA     FABRIC_CH1,A0
        BSR     wait_done

main_loop:
        JSR     BIOS_WAIT_VBL
        MOVEQ   #OSCS-1,D6
.osc    BSR     set_osc
        DBRA    D6,.osc
        BSR     rnd
        ANDI.W  #$003E,D0
        BTST    #0,v_round+1            ; 奇数の回は少ない数（1〜4）で、続けて訪れる
        BEQ.S   .many
        ANDI.W  #$0006,D0
.many   MOVE.B  D0,DOC_OSC_ENABLE
        ; チャネル 0：port 0 → port 2
        BSR     rnd
        ANDI.W  #$0BFF,D0
        MOVE.W  D0,D1                   ; Staging の番地
        BSR     rnd
        ANDI.W  #$07FF,D0
        MOVE.W  D0,D3                   ; 波形 RAM の番地
        MOVE.W  D3,D7
        MOVE.W  v_round,D0
        ANDI.W  #3,D0
        ADD.W   D0,D0
        LEA     steps(PC),A1
        MOVE.W  0(A1,D0.W),D5           ; 書く番地の歩進
        LEA     FABRIC_CH0,A0
        MOVE.W  #PORT_STAGING,D0
        MOVE.W  #PORT_DOC,D2
        MOVEQ   #1,D4
        BSR     xfer
        ; チャネル 1：port 2 → port 0。番地は書く番地と同じ
        LEA     FABRIC_CH1,A0
        MOVE.W  #PORT_DOC,D0
        MOVE.W  D7,D1
        MOVE.W  #PORT_STAGING,D2
        MOVE.W  #DST_BUF,D3
        MOVE.W  D5,D4
        MOVEQ   #1,D5
        BSR     xfer
        LEA     FABRIC_CH0,A0
        BSR     wait_done
        LEA     FABRIC_CH1,A0
        BSR     wait_done
        ; 読んだ値の和
        LEA     STAGING+DST_BUF,A1
        MOVE.W  #COUNT/2-1,D1
        MOVEQ   #0,D0
.sum    ADD.W   D0,D0
        ADD.W   (A1)+,D0
        DBRA    D1,.sum
        MOVE.W  D0,v_sum
        ; 画面に出す
        LEA     v_round,A3
        MOVEQ   #5,D6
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
        CMPI.W  #ROUNDS,v_round
        BNE     main_loop
        ; RESET 命令（DOC の RES が下がる）のあと、起動し直す
        MOVE.W  #$2700,SR
        RESET
        MOVEA.L $000000,SP
        MOVEA.L $000004,A0
        JMP     (A0)

steps:  DC.W    1,3,-1,33

; でたらめな語を D0.W に返す。
rnd:
        MOVE.W  v_seed,D0
        MULU    #$6255,D0
        ADDI.W  #$3619,D0
        MOVE.W  D0,v_seed
        ROR.W   #8,D0
        RTS

; でたらめなオシレータ 1 つに、でたらめな値を書く。D0〜D2/A0 を壊す。
set_osc:
        BSR.S   rnd
        ANDI.W  #$003E,D0
        LEA     DOC,A0
        ADDA.W  D0,A0
        BSR.S   rnd
        MOVE.B  D0,DOC_FREQ_LO-DOC(A0)
        BSR.S   rnd
        MOVE.B  D0,DOC_FREQ_HI-DOC(A0)
        BSR.S   rnd
        MOVE.B  D0,DOC_VOLUME-DOC(A0)
        BSR.S   rnd
        ANDI.W  #$013F,D0               ; 書いた 16 KB の頁
        BTST    #8,D0                   ; 半分は、書き換えている 2 KB の頁
        BEQ.S   .page
        ANDI.W  #$0007,D0
.page   MOVE.B  D0,DOC_POINTER-DOC(A0)
        BSR.S   rnd
        ANDI.W  #$003F,D0               ; 下の 64 KB
        MOVE.B  D0,DOC_SIZE-DOC(A0)
        BSR.S   rnd
        MOVE.W  D0,D1
        ANDI.W  #$00F7,D1
        BTST    #9,D0                   ; 多くは動かす
        BEQ.S   .keep
        BCLR    #0,D1
.keep   MOVE.W  D1,D2
        ANDI.W  #$0006,D2
        CMPI.W  #DOC_CTL_ONESHOT,D2
        BNE.S   .noie
        ORI.W   #DOC_CTL_IE,D1
.noie   MOVE.B  D1,DOC_CONTROL-DOC(A0)
        RTS

; A0＝チャネル、D3.W＝波形 RAM の始めの番地。Staging の 4 KB を繰り返し、2 つおきに 8 KB 書く。
fill_ram:
        MOVE.W  #PORT_STAGING,D0
        MOVE.W  D3,D1
        MOVE.W  #PORT_DOC,D2
        MOVEQ   #1,D4
        MOVEQ   #2,D5
        BSR.S   xfer
        MOVE.W  #FAB_STOP,FAB_CTRL(A0)
        MOVE.W  #$2000,FAB_COUNT(A0)
        MOVE.W  #FAB_ST_W1C,FAB_STATUS(A0)
        MOVE.W  #FAB_START,FAB_CTRL(A0)
        RTS

; A0＝チャネル、D0.W＝SRC、D1.W＝SRC_ADDR、D2.W＝DST、D3.W＝DST_ADDR、D4.W＝SRC_STEP、D5.W＝DST_STEP。8 bit で
; COUNT byte、すぐ始める。
xfer:
        MOVE.W  #FAB_STOP,FAB_CTRL(A0)
        MOVE.W  #FAB_ST_W1C,FAB_STATUS(A0)
        MOVE.W  D0,FAB_SRC(A0)
        MOVE.W  D2,FAB_DST(A0)
        MOVE.W  D1,FAB_SRC_ADDR_L(A0)
        MOVE.W  D3,FAB_DST_ADDR_L(A0)
        MOVE.W  #COUNT,FAB_COUNT(A0)
        MOVE.W  D4,FAB_SRC_STEP(A0)
        MOVE.W  D5,FAB_DST_STEP(A0)
        MOVE.W  #FMT_8_8,FAB_FORMAT(A0)
        MOVE.W  #$FFFF,FAB_MASK(A0)
        MOVE.W  #0,FAB_XOR(A0)
        MOVE.W  #0,FAB_SHIFT(A0)
        MOVE.W  #TRG_NOW,FAB_TRIGGER(A0)
        MOVE.W  #FAB_START,FAB_CTRL(A0)
        RTS

; A0＝チャネル。DONE か ERROR まで、DOC のレジスタと A/D を読みながら待つ（ERROR と時間切れは v_errors に数える）。
wait_done:
        MOVE.W  #6000,D1
        MOVEQ   #0,D2
.poll   LEA     DOC_DATA,A1
        MOVEQ   #0,D0
        MOVE.B  0(A1,D2.W),D0           ; 番号が D2/2 のオシレータの DATA（$40 からは POINTER、CONTROL、SIZE）
        ADD.W   D0,v_regs
        ADDQ.W  #2,D2
        ANDI.W  #$00FE,D2
        MOVE.B  DOC_ADC,D0
        ADD.W   D0,v_regs
        MOVE.W  D1,D0
        MULU    #$4E2A,D0               ; 1 回ごとに約 20 KB 先
        ANDI.L  #$0001FFFE,D0
        LEA     MAIN_RAM,A1
        MOVE.W  0(A1,D0.L),D0
        ADD.W   D0,v_regs
        MOVE.W  FAB_STATUS(A0),D0
        BTST    #3,D0                   ; ERROR
        BNE.S   .err
        BTST    #1,D0                   ; DONE
        BNE.S   .end
        DBRA    D1,.poll
.err    ADDQ.W  #1,v_errors
.end    MOVE.W  #FAB_STOP,FAB_CTRL(A0)
        MOVE.W  #FAB_ST_W1C,FAB_STATUS(A0)
        RTS

; レベル 4：要求を 1 つ取り、値を和にする。続けて要求を出すものがあるので、そのオシレータの IE を落とす。
irq_doc:
        MOVEM.L D0-D1/A0,-(SP)
        MOVEQ   #0,D0
        MOVE.B  DOC_IRQ,D0
        ADD.W   D0,v_irqs
        ADDQ.W  #1,v_nirq
        ANDI.W  #$003E,D0
        LEA     DOC_CONTROL,A0
        MOVE.B  0(A0,D0.W),D1
        ANDI.B  #$FF-DOC_CTL_IE,D1
        MOVE.B  D1,0(A0,D0.W)
        MOVEM.L (SP)+,D0-D1/A0
        RTE

rom_end: