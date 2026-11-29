; protocol.inc：SAMPLE 11 の 68000 と DSP の約束。dspasm（wave.dsp）が INCLUDE し、build.py が C の見出し
; build/protocol.h に写す（main.c が使う）。値はすべてこのサンプルの [P]（エージェントが決めた。要見直し）。
; 説明は README.md §05。
;
; メールボックス（68000 → DSP）の語：上位バイトがコマンド、下位バイトが引数。DSP は 1 つのコマンドに必ず 1 回
; 応答（OUT 2 → bridge の RESPONSE）を返す。68000 は応答を読んでから次のコマンドを書く。

CMD_MODE        EQU     $01             ; 引数＝作り方（MODE_*）。応答＝新しい作り方
CMD_PARAM       EQU     $02             ; 引数＝掃引の値 p（0〜255）。応答＝p
CMD_READ        EQU     $03             ; 引数＝番号（RD_*）。応答＝その値
RESP_ERROR      EQU     $FFFF           ; 知らないコマンド、範囲の外の引数

MODE_FILTER     EQU     0               ; のこぎり波を 2 極の共振の低域通過に通す。p は遮断
MODE_PWM        EQU     1               ; 矩形波。p は幅
MODE_FOLD       EQU     2               ; 三角波に利得を掛けて折り返す。p は利得
MODE_COUNT      EQU     3

RD_COUNT_HI     EQU     0               ; 作った標本の数（上位 16 bit）
RD_COUNT_LO     EQU     1               ; 　　　　　　　（下位 16 bit）
RD_MODE         EQU     2               ; 今の作り方
RD_PARAM        EQU     3               ; 今の p
RD_MAGIC        EQU     4               ; DSP_MAGIC（プログラムが動いている印）
RD_COUNT        EQU     5

DSP_MAGIC       EQU     $3211

TABLE_LEN       EQU     256             ; 1 周期の標本の数（波形 RAM の 1 頁）
TAB_F           EQU     $0400           ; p → FILTER の係数 F の表（プログラム RAM。256 語）
TAB_PW          EQU     $0500           ; p → PWM の幅
TAB_GAIN        EQU     $0600           ; p → FOLD の利得
