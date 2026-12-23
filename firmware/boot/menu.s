; 内蔵の画面（bios.s から INCLUDE）。カートリッジがないときに動く。決めたことは docs/design/look.md。
;
;   起動      横線（画の走査線）が入り、丸で向きを変え、縦線（音の量）になって出ていく。ボタンで飛ばせる
;   つなぐ    左の入口と右の出口を十字キーで選ぶ。START ではじめる、C でしらべる
;   はじめる  選んだ入口で 16 本の棒を動かす。A・B・C で音、START でもどる
;   しらべる  IC とメモリを 1 つずつ調べて、結果を出す。A でもういちど、B でもどる

ROW_AUDIO       EQU     2               ; つなぐの左の列：カートリッジ、ビデオ、オーディオ、MIDI、パッド
ROW_MIDI        EQU     3
ROWS            EQU     5
COLS            EQU     3
MENU_KEYS       EQU     PAD_A|PAD_B|PAD_C|PAD_START

BOOT_FRAMES     EQU     3               ; 起動の 1 段のフレーム数
BOOT_HOLD       EQU     120             ; 名前を出しておくフレーム数

CHECKS          EQU     7               ; しらべる：調べるものの数（LOOK_TESTS と同じ）

PLAY_CY         EQU     84              ; はじめる：棒の真ん中の y
PLAY_BARS       EQU     16
PLAY_MIN        EQU     3
PLAY_RANGE      EQU     73              ; 量 256 に対する高さ
PLAY_FALL       EQU     10              ; 1 フレームに下げる量（MIDI の棒と、量の山）

        RSSET   snd_vars_end
m_row           RS.W    1
m_col           RS.W    1
m_peak          RS.W    1               ; はじめる：量の山（0〜255）
m_phase         RS.W    1
m_midi_st       RS.W    1               ; MIDI：いまの状態の byte
m_midi_d1       RS.W    1               ; 1 つ目のデータ。まだなければ −1
m_level         RS.W    PLAY_BARS       ; 棒ごとの量（0〜255）
m_height        RS.W    PLAY_BARS       ; 描いてある棒の高さの半分
m_words         RS.W    1               ; play_list の語の数
m_result        RS.W    CHECKS          ; しらべる：結果（1 OK、2 NG、3 ナシ）
d_vars_end      RS.B    0
        ASSERT  d_vars_end<=BIOS_VARS_END
        ASSERT  CHECKS=LOOK_TESTS

play_list       EQU     $100800         ; はじめる：棒の命令の列（最大 208 語）。カートリッジがないのでアプリの範囲を使う

menu:
        MOVE.W  #ROW_AUDIO,m_row
        BSR     snd_init
        BSR     menu_boot
        BRA     menu_home

; 次の VBlank まで待って、音を進め、パッドを読む。D0＝今の値、D1＝新しく押したビット。
menu_frame:
        BSR     bios_wait_vbl
        BSR     snd_update
        BRA     bios_read_pad

; ------------------------------------------------------------------ 起動

menu_boot:
        LEA     look_palette,A0
        BSR     bios_set_pal
        LEA     look_boot,A2
        MOVEQ   #1,D7                   ; 段
.step   MOVEA.L A2,A0
        BSR     look_rects
        MOVEA.L A0,A2
        LEA     boot_notes(PC),A0       ; 線が入る、丸、縦線、名前で 1 音ずつ
        MOVEQ   #4-1,D0
.note   CMP.B   0(A0,D0.W),D7
        BNE.S   .no
        BSR     snd_note
.no     DBRA    D0,.note
        MOVEQ   #BOOT_FRAMES-1,D6
.wait   BSR     menu_frame
        ANDI.W  #MENU_KEYS,D1
        BNE.S   .ret
        DBRA    D6,.wait
        ADDQ.W  #1,D7
        CMP.W   #LOOK_BOOT_STEPS,D7
        BLS.S   .step
        LEA     look_boot_text,A0
        BSR     look_texts
        MOVEQ   #BOOT_HOLD-1,D6
.hold   BSR     menu_frame
        ANDI.W  #MENU_KEYS,D1
        BNE.S   .ret
        DBRA    D6,.hold
.ret    RTS

boot_notes:
        DC.B    1,14,21,37

; ------------------------------------------------------------------ つなぐ

menu_home:
        LEA     look_palette,A0
        BSR     bios_set_pal
        MOVEQ   #LOOK_PAPER,D0
        BSR     bios_cls
        LEA     look_home,A0
        BSR     look_rects
        LEA     look_home_text,A0
        BSR     look_texts
        LEA     look_in_on,A1
        MOVE.W  m_row,D0
        BSR     home_part
        LEA     look_out_on,A1
        MOVE.W  m_col,D0
        BSR     home_part
        BSR     home_panel
.loop   BSR     menu_frame
        BTST    #PAD_START_B,D1
        BEQ.S   .c
        BSR     home_what
        BEQ.S   .c                      ; まだ つながりません
        BRA     menu_play
.c      BTST    #PAD_C_B,D1
        BNE     menu_check
        MOVE.W  m_row,D2
        MOVE.W  m_col,D3
        BTST    #PAD_UP_B,D1
        BEQ.S   .down
        SUBQ.W  #1,D2
        BPL.S   .down
        MOVEQ   #ROWS-1,D2
.down   BTST    #PAD_DOWN_B,D1
        BEQ.S   .left
        ADDQ.W  #1,D2
        CMP.W   #ROWS,D2
        BLO.S   .left
        MOVEQ   #0,D2
.left   BTST    #PAD_LEFT_B,D1
        BEQ.S   .right
        SUBQ.W  #1,D3
        BPL.S   .right
        MOVEQ   #COLS-1,D3
.right  BTST    #PAD_RIGHT_B,D1
        BEQ.S   .row
        ADDQ.W  #1,D3
        CMP.W   #COLS,D3
        BLO.S   .row
        MOVEQ   #0,D3
.row    MOVEQ   #0,D4                   ; 変わったか
        MOVE.W  m_row,D0
        CMP.W   D0,D2
        BEQ.S   .col
        LEA     look_in_off,A1
        BSR.S   home_part
        MOVE.W  D2,m_row
        MOVE.W  D2,D0
        LEA     look_in_on,A1
        BSR.S   home_part
        MOVEQ   #1,D4
.col    MOVE.W  m_col,D0
        CMP.W   D0,D3
        BEQ.S   .show
        LEA     look_out_off,A1
        BSR.S   home_part
        MOVE.W  D3,m_col
        MOVE.W  D3,D0
        LEA     look_out_on,A1
        BSR.S   home_part
        MOVEQ   #1,D4
.show   TST.W   D4
        BEQ     .loop
        BSR.S   home_panel
        MOVE.W  m_row,D0                ; 行で高さの違う短い音
        EOR.W   #3,D0
        BSR     snd_note
        MOVE.W  #96,snd_env
        BRA     .loop

; 表 (A1) の D0 番目の、矩形の列と字の列を描く。
home_part:
        MOVE.W  D0,-(SP)
        LSL.W   #3,D0
        MOVEA.L 0(A1,D0.W),A0
        BSR     look_rects
        MOVEA.L 4(A1,D0.W),A0
        BSR     look_texts
        MOVE.W  (SP)+,D0
        RTS

; 右の欄：入口の名前、出口の名前、できること。
home_panel:
        MOVE.W  m_row,D0
        MULU    #LOOK_NAME_SIZE,D0
        LEA     look_name_in,A0
        ADDA.W  D0,A0
        BSR     look_text
        MOVE.W  m_col,D0
        MULU    #LOOK_NAME_SIZE,D0
        LEA     look_name_out,A0
        ADDA.W  D0,A0
        BSR     look_text
        BSR.S   home_what
        MULU    #LOOK_WHAT_SIZE,D0
        LEA     look_what,A0
        ADDA.W  D0,A0
        BSR     look_text
        BSR     look_text
        BRA     look_text

; 選んだ組でできることの番号を D0 に返す（0 はまだつながらない。Z も同じ）。オーディオは DOC の A/D を使う
; ので、子基板がなければつながらない。
home_what:
        MOVE.W  m_row,D0
        CMP.W   #ROW_AUDIO,D0
        BNE.S   .look
        CMP.W   #1,snd_mode
        BEQ.S   .look
        MOVEQ   #0,D0
        RTS
.look   MULU    #COLS,D0
        ADD.W   m_col,D0
        LEA     look_what_index,A0
        MOVE.B  0(A0,D0.W),D0
        ANDI.W  #$00FF,D0
        RTS

; ------------------------------------------------------------------ はじめる

menu_play:
        LEA     look_play_palette,A0
        BSR     bios_set_pal
        MOVEQ   #0,D0
        BSR     bios_cls
        LEA     look_play,A0
        BSR     look_rects
        LEA     look_play_text,A0
        BSR     look_texts
        MOVE.W  m_row,D0
        MULU    #LOOK_PLAY_SIZE,D0
        LEA     look_play_name,A0
        ADDA.W  D0,A0
        BSR     look_text
        LEA     m_level,A0              ; m_level と、続く m_height を 0 に
        MOVEQ   #PLAY_BARS-1,D0
.clr    CLR.L   (A0)+
        DBRA    D0,.clr
        CLR.W   m_peak
        CLR.W   m_midi_st
        MOVE.W  #-1,m_midi_d1
        MOVE.W  bios_midi_head,bios_midi_tail   ; 前に届いた分は捨てる
        BSR     play_bars
play_loop:
        BSR     bios_wait_vbl
play_send:
        LEA     play_list,A0            ; 作っておいた棒の命令の列を、VBlank の間に送る
        MOVE.W  m_words,D1
        BSR     bios_acrtc_send
        BSR     snd_update
        BSR     bios_read_pad
        BTST    #PAD_START_B,D1
        BNE     menu_home
        MOVE.W  D1,D2
        MOVEQ   #0,D0                   ; A・B・C：C5、E5、G5
.key    MOVE.W  D0,D3
        ADDQ.W  #PAD_A_B,D3
        BTST    D3,D2
        BEQ.S   .next
        BSR     snd_note
.next   ADDQ.W  #1,D0
        CMP.W   #3,D0
        BLO.S   .key
        CMP.W   #ROW_MIDI,m_row
        BNE.S   .wave
        BSR.S   play_midi
        BRA.S   .bars
.wave   BSR     play_wave
.bars   BSR     play_bars
        BRA.S   play_loop

; MIDI：受信のリングを読み、ノートオンの音の高さの棒を立てる。ほかの棒は下げる。
play_midi:
        LEA     m_level,A1
        MOVEQ   #PLAY_BARS-1,D0
.fall   SUBI.W  #PLAY_FALL,(A1)
        BPL.S   .pos
        CLR.W   (A1)
.pos    ADDQ.L  #2,A1
        DBRA    D0,.fall
.read   MOVE.W  bios_midi_tail,D0
        CMP.W   bios_midi_head,D0
        BEQ     .ret
        LEA     bios_midi_buf,A0
        MOVEQ   #0,D1
        MOVE.B  0(A0,D0.W),D1
        ADDQ.W  #1,D0
        ANDI.W  #63,D0
        MOVE.W  D0,bios_midi_tail
        CMP.W   #$F8,D1
        BHS.S   .read                   ; リアルタイム：状態を変えない
        CMP.W   #$80,D1
        BLO.S   .data
        MOVE.W  D1,m_midi_st
        MOVE.W  #-1,m_midi_d1
        BRA.S   .read
.data   MOVE.W  m_midi_st,D0
        ANDI.W  #$00F0,D0
        CMP.W   #$0090,D0
        BNE.S   .read
        MOVE.W  m_midi_d1,D0
        BPL.S   .on
        MOVE.W  D1,m_midi_d1
        BRA.S   .read
.on     MOVE.W  #-1,m_midi_d1
        ADD.W   D1,D1                   ; ベロシティ（0〜127）→ 量
        BEQ.S   .read                   ; 0 はノートオフ
        SUBI.W  #36,D0                  ; C2 から 4 半音ごとに 1 本
        BPL.S   .low
        MOVEQ   #0,D0
.low    LSR.W   #2,D0
        CMP.W   #PLAY_BARS-1,D0
        BLS.S   .high
        MOVEQ   #PLAY_BARS-1,D0
.high   ADD.W   D0,D0
        LEA     m_level,A1
        MOVE.W  D1,0(A1,D0.W)
        BRA     .read
.ret    RTS

; オーディオとパッド：いまの量を丸の両わきに入れ、2 フレームごとに外へ送る。
play_wave:
        MOVE.W  m_peak,D2
        SUBI.W  #PLAY_FALL,D2
        BPL.S   .max
        MOVEQ   #0,D2
.max    MOVE.W  snd_env,D0              ; 自分の音
        CMP.W   D2,D0
        BLS.S   .in
        MOVE.W  D0,D2
.in     CMP.W   #ROW_AUDIO,m_row
        BNE.S   .put
        BSR.S   play_adc
        CMP.W   D2,D0
        BLS.S   .put
        MOVE.W  D0,D2
.put    MOVE.W  D2,m_peak
        LEA     m_level,A0
        EORI.W  #1,m_phase
        BNE.S   .set
        LEA     2*PLAY_BARS(A0),A1      ; 右の半分は右へ、左の半分は左へ
        MOVEQ   #PLAY_BARS/2-1-1,D0
.right  MOVE.W  -4(A1),-(A1)
        DBRA    D0,.right
        MOVEA.L A0,A1
        MOVEQ   #PLAY_BARS/2-1-1,D0
.left   MOVE.W  2(A1),(A1)+
        DBRA    D0,.left
.set    MOVE.W  D2,2*(PLAY_BARS/2-1)(A0)
        MOVE.W  D2,2*(PLAY_BARS/2)(A0)
        RTS

ADC_READS       EQU     64              ; 1 フレームに読む数（約 2.9 ms）

; Audio IN の振れの大きさを D0（0〜255）に返す。DOC の A/D を約 45 µs おきに読み、中央（128）からの
; いちばん大きい差の 2 倍。
play_adc:
        MOVEM.L D1-D3,-(SP)
        MOVEQ   #0,D0
        MOVEQ   #ADC_READS-1,D2
        MOVE.B  DOC_ADC,D1              ; 1 回目は前の変換の値なので捨てる
.next   MOVEQ   #30-1,D3
.wait   DBRA    D3,.wait
        MOVEQ   #0,D1
        MOVE.B  DOC_ADC,D1
        SUBI.W  #128,D1
        BPL.S   .abs
        NEG.W   D1
.abs    CMP.W   D0,D1
        BLS.S   .less
        MOVE.W  D1,D0
.less   DBRA    D2,.next
        ADD.W   D0,D0
        CMP.W   #6,D0                   ; 無音のときの A/D の揺れは 0 に
        BHI.S   .clip
        MOVEQ   #0,D0
.clip   CMP.W   #255,D0
        BLS.S   .ret
        MOVE.W  #255,D0
.ret    MOVEM.L (SP)+,D1-D3
        RTS

; 棒を、量に合わせた高さにする ACRTC の命令の列を play_list に作り、語の数を m_words に置く。前の高さから
; 変わった上下の分だけを XOR で塗る。
play_bars:
        LEA     play_list,A0
        LEA     play_colors(PC),A1
        LEA     m_level,A2
        LEA     m_height,A3
        MOVEQ   #0,D4                   ; いまの色
        MOVEQ   #0,D7                   ; 棒の番号
.bar    MOVE.W  (A2)+,D5
        MULU    #PLAY_RANGE,D5
        LSR.L   #8,D5
        ADDQ.W  #PLAY_MIN,D5            ; 新しい高さ
        MOVE.W  (A3),D6                 ; 描いてある高さ
        MOVE.W  D5,(A3)+
        CMP.W   D5,D6
        BEQ.S   .next
        BLO.S   .order
        EXG     D5,D6                   ; D6＜D5 にする
.order  MOVEQ   #0,D0
        MOVE.B  0(A1,D7.W),D0
        CMP.W   D0,D4
        BEQ.S   .same
        MOVE.W  D0,D4
        MOVE.W  #ACRTC_WPR|ACRTC_P_CL0,(A0)+    ; パターン RAM は 0 なので、CL0 だけで塗れる
        MULU    #$1111,D0
        MOVE.W  D0,(A0)+
.same   MOVE.W  D7,D0
        LSL.W   #4,D0
        ADDQ.W  #4,D0
        MOVE.W  D0,D2
        ADDQ.W  #7,D2
        MOVE.W  D5,D1                   ; 上：画面の y は CY−D5〜CY−D6−1（ACRTC には符号を変えて渡す）
        SUBI.W  #PLAY_CY,D1
        MOVE.W  D6,D3
        SUBI.W  #PLAY_CY-1,D3
        BSR.S   .rect
        MOVE.W  #-PLAY_CY,D1            ; 下：CY＋D6〜CY＋D5−1
        MOVE.W  D1,D3
        SUB.W   D6,D1
        SUB.W   D5,D3
        ADDQ.W  #1,D3
        BSR.S   .rect
.next   ADDQ.W  #1,D7
        CMP.W   #PLAY_BARS,D7
        BLO.S   .bar
        MOVE.L  A0,D0
        SUBI.L  #play_list,D0
        LSR.W   #1,D0
        MOVE.W  D0,m_words
        RTS
.rect   MOVE.W  #ACRTC_AMOVE,(A0)+
        MOVE.W  D0,(A0)+
        MOVE.W  D1,(A0)+
        MOVE.W  #ACRTC_AFRCT|ACRTC_OPM_EOR,(A0)+
        MOVE.W  D2,(A0)+
        MOVE.W  D3,(A0)+
        RTS

play_colors:
        DC.B    8,4,4,4,4,8,4,4,4,4,8,4,4,4,4,8

; ------------------------------------------------------------------ しらべる

menu_check:
        LEA     look_palette,A0
        BSR     bios_set_pal
        MOVEQ   #LOOK_PAPER,D0
        BSR     bios_cls
        LEA     look_check,A0
        BSR     look_rects
        LEA     look_check_text,A0
        BSR     look_texts
.again  MOVEQ   #0,D7
.test   MOVEQ   #0,D0                   ; 「...」
        BSR.S   check_result
        MOVEQ   #10-1,D6
.wait   BSR     menu_frame
        BTST    #PAD_B_B,D1             ; 途中でももどれる
        BNE     menu_home
        DBRA    D6,.wait
        MOVE.W  D7,D0
        ADD.W   D0,D0
        ADD.W   D0,D0
        LEA     check_tests(PC),A0
        MOVEA.L 0(A0,D0.W),A0
        MOVE.W  D7,-(SP)
        JSR     (A0)                    ; D0＝1 OK、2 NG、3 ナシ
        MOVE.W  (SP)+,D7
        LEA     m_result,A0
        MOVE.W  D7,D1
        ADD.W   D1,D1
        MOVE.W  D0,0(A0,D1.W)
        BSR.S   check_result
        ADDQ.W  #1,D7
        CMP.W   #CHECKS,D7
        BLO.S   .test
.loop   BSR     menu_frame
        BTST    #PAD_A_B,D1
        BNE.S   .again
        BTST    #PAD_B_B,D1
        BEQ.S   .loop
        BRA     menu_home

; D7 番目の行に、結果 D0 の札を描く。
check_result:
        LEA     look_result,A0
        MULU    #12,D0
        ADDA.W  D0,A0
        MOVE.W  (A0)+,D0                ; 札の色
        MOVE.W  D0,D5
        BSR     set_color
        MOVE.W  D7,D1
        MULU    #LOOK_CHECK_DY,D1
        ADDI.W  #LOOK_CHECK_Y-1,D1
        MOVE.W  #128,D0
        MOVE.W  #157,D2
        MOVE.W  D1,D3
        ADDI.W  #9,D3
        MOVEQ   #ACRTC_OPM_REP,D4
        BSR     draw_frect
        MOVE.W  (A0)+,D2                ; 字の色
        MOVE.W  D5,D3
        ADDQ.W  #1,D1
        MOVE.W  #132,D0
        BRA     bios_puts_kuten

check_tests:
        DC.L    test_cpu,test_acrtc,test_main,test_staging,test_char,test_doc,test_acia

test_ok:
        MOVEQ   #1,D0
        RTS
test_ng:
        MOVEQ   #2,D0
        RTS
test_none:
        MOVEQ   #3,D0
        RTS

; HD68000：掛け算・割り算・回転・10 進の足し算の答え。
test_cpu:
        MOVE.W  #1985,D0
        MULU    #1987,D0                ; 3,944,195
        ADDQ.L  #7,D0
        DIVU    #1987,D0                ; 商 1985、余り 7
        CMP.L   #(7<<16)|1985,D0
        BNE.S   test_ng
        MOVE.L  #$12345678,D0
        ROL.L   #8,D0
        SWAP    D0
        CMP.L   #$78123456,D0
        BNE.S   test_ng
        MOVEQ   #$45,D0
        MOVEQ   #$38,D1
        ANDI.W  #$FFEB,SR               ; X＝0、Z＝0
        ABCD    D1,D0
        CMP.B   #$83,D0
        BNE.S   test_ng
        BRA.S   test_ok

CHECK_VRAM      EQU     $7000           ; 画面（語番地 0〜$2FFF）の外

; HD63484：画面の外の VRAM の語に書いて、読み戻す。
test_acrtc:
        MOVE.W  bios_acrtc_aborts,D5
        MOVE.W  #$5AC3,D4
        BSR.S   .word
        BNE.S   test_ng
        NOT.W   D4
        BSR.S   .word
        BNE.S   test_ng
        CMP.W   bios_acrtc_aborts,D5
        BNE.S   test_ng
        BRA.S   test_ok
.word   MOVE.L  #CHECK_VRAM,D0
        BSR     acrtc_rwp
        MOVE.W  #ACRTC_WT,D0
        BSR     acrtc_put
        MOVE.W  D4,D0
        BSR     acrtc_put
        MOVE.L  #CHECK_VRAM,D0
        BSR     acrtc_rwp
        MOVE.W  #ACRTC_RD,D0
        BSR     acrtc_put
        MOVE.W  #2000,D1                ; 約 10 ms 待つ
.poll   MOVE.W  ACRTC_SR,D0
        BTST    #ACRTC_SR_RFR_B,D0
        DBNE    D1,.poll
        BEQ.S   .late
        MOVE.W  ACRTC_DATA,D0
        CMP.W   D4,D0                   ; Z＝1 なら合っている
        RTS
.late   MOVEQ   #1,D0                   ; Z＝0
        RTS

CHECK_MAIN      EQU     $100800         ; アプリの範囲。上の 4 KiB はスタックに残す
CHECK_MAIN_END  EQU     MAIN_RAM_END-$1000
CHECK_ST        EQU     STAGING+$400    ; 下の 1 KiB は音の波形
CHECK_ST_END    EQU     STAGING_END

; Main RAM：番地の値と、その反転を書いて読み戻す。
test_main:
        LEA     CHECK_MAIN,A0
        LEA     CHECK_MAIN_END,A1
        BSR.S   test_ram
        BNE     test_ng
        BRA     test_ok

; (A0)〜(A1) の長語を確かめる。Z＝1 なら合っている。D0・D1・A2 を壊す。
test_ram:
        MOVEQ   #0,D1
.pass   MOVEA.L A0,A2
.write  MOVE.L  A2,D0
        EOR.L   D1,D0
        MOVE.L  D0,(A2)+
        CMPA.L  A1,A2
        BLO.S   .write
        MOVEA.L A0,A2
.read   MOVE.L  A2,D0
        EOR.L   D1,D0
        CMP.L   (A2)+,D0
        BNE.S   .ret
        CMPA.L  A1,A2
        BLO.S   .read
        NOT.L   D1
        BNE.S   .pass                   ; 2 回目は反転
.ret    RTS

CHECK_WORDS     EQU     1024

; Staging RAM と Data Fabric：RAM を確かめてから、チャネル 0 で中を 1,024 語運び、読み比べる。
test_staging:
        LEA     CHECK_ST,A0
        LEA     CHECK_ST_END,A1
        BSR.S   test_ram
        BNE     test_ng
        LEA     FABRIC_CH0,A0
        MOVE.W  #FAB_STOP,FAB_CTRL(A0)
        MOVE.W  #FAB_ST_W1C,FAB_STATUS(A0)
        MOVE.W  #PORT_STAGING,FAB_SRC(A0)
        MOVE.W  #PORT_STAGING,FAB_DST(A0)
        MOVE.W  #$1000,FAB_SRC_ADDR_L(A0)
        MOVE.W  #$8000,FAB_DST_ADDR_L(A0)
        MOVE.W  #CHECK_WORDS,FAB_COUNT(A0)
        MOVE.W  #2,FAB_SRC_STEP(A0)
        MOVE.W  #2,FAB_DST_STEP(A0)
        MOVE.W  #FMT_16_16,FAB_FORMAT(A0)
        MOVE.W  #$FFFF,FAB_MASK(A0)
        MOVE.W  #$FFFF,FAB_XOR(A0)      ; 反転しながら運ぶ
        MOVE.W  #0,FAB_SHIFT(A0)
        MOVE.W  #TRG_NOW,FAB_TRIGGER(A0)
        MOVE.W  #FAB_START,FAB_CTRL(A0)
        MOVE.W  #5000,D1
.wait   MOVE.W  FAB_STATUS(A0),D0
        ANDI.W  #FAB_ST_DONE|FAB_ST_ERROR,D0
        DBNE    D1,.wait
        MOVE.W  #FAB_STOP,FAB_CTRL(A0)
        MOVE.W  #FAB_ST_W1C,FAB_STATUS(A0)
        MOVE.W  #0,FAB_XOR(A0)
        CMP.W   #FAB_ST_DONE,D0
        BNE     test_ng
        LEA     STAGING+$1000,A0
        LEA     STAGING+$8000,A1
        MOVE.W  #CHECK_WORDS-1,D1
.comp   MOVE.W  (A0)+,D0
        NOT.W   D0
        CMP.W   (A1)+,D0
        BNE     test_ng
        DBRA    D1,.comp
        BRA     test_ok

; 文字 ROM：数字の 0 の字形が、英数かなの枠と区点の枠の両方で同じか（仕様書 §08 の配置）。
test_char:
        MOVE.W  #$0030,D0
        BSR     bios_glyph
        MOVEA.L A0,A1
        MOVE.W  #$0310,D0
        BSR     bios_glyph
        MOVEQ   #8-1,D1
        MOVEQ   #0,D2
.row    MOVE.B  (A0),D0
        CMP.B   (A1),D0
        BNE     test_ng
        OR.B    D0,D2
        ADDQ.L  #2,A0
        ADDQ.L  #2,A1
        DBRA    D1,.row
        CMP.B   #$7C,D2                 ; 縦の線を合わせた形（空でも、市松でも、消した ROM でもない）
        BNE     test_ng
        BRA     test_ok

; ES5503：鳴らしていないオシレータ 15 の音量に書いて、読み戻す。子基板がなければナシ。
test_doc:
        CMP.W   #1,snd_mode
        BNE     test_none
        LEA     DOC_VOLUME+15*DOC_OSC_STRIDE,A0
        MOVEQ   #$5A,D0
        MOVE.B  D0,(A0)
        MOVE.B  (A0),D1
        CMP.B   D0,D1
        BNE     test_ng
        MOVE.B  #0,(A0)
        MOVE.B  (A0),D1
        BNE     test_ng
        BRA     test_ok

; HD6850：送信のレジスタが空いていて（何も送っていない）、受信の取りこぼしがない。
test_acia:
        MOVE.B  MIDI_STATUS,D0
        ANDI.B  #ACIA_ST_TDRE|ACIA_ST_OVRN,D0
        CMP.B   #ACIA_ST_TDRE,D0
        BNE     test_ng
        BRA     test_ok
        EVEN
