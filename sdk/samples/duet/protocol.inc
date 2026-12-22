; protocol.inc：SAMPLE 13 の 68000 と DSP の約束。dspasm（synth.dsp）が INCLUDE し、build.py が C の見出し
; build/protocol.h に写す（main.c が使う）。値はすべてこのサンプルの [P]（エージェントが決めた。要見直し）。
;
; メールボックス（68000 → DSP）の語：bit 15–12 がコマンド、11–8 が声、7–0 が引数。DSP は 1 つのコマンドに必ず
; 1 回、応答（OUT 2 → bridge の RESPONSE）を返す。68000 は応答を読んでから次のコマンドを書く。

CMD_NOTE        EQU     1               ; 声の音程。引数＝ノート（0〜127）。応答＝引数
CMD_VOL         EQU     2               ; 声の音量。引数＝0〜127。応答＝引数
CMD_WAVE        EQU     3               ; 声の波形。引数＝WAVE_*。応答＝引数
CMD_MAGIC       EQU     4               ; 応答＝DSP_MAGIC（プログラムが動いている印）
RESP_ERROR      EQU     $FFFF           ; 知らないコマンド、範囲の外の声と引数

VOICES          EQU     6
WAVE_SOFT       EQU     0               ; 基音と弱い 2・3 倍音
WAVE_BRIGHT     EQU     1               ; のこぎり波（8 倍音まで）
WAVE_HOLLOW     EQU     2               ; 矩形波（奇数の倍音、7 倍音まで）
WAVES           EQU     3

DSP_MAGIC       EQU     $3213
VOL_SCALE       EQU     85              ; 音量 127 で、1 声が全体の 1/6

TAB_NOTE        EQU     $0100           ; ノート → 1 標本の位相の増し分（128 語）
TAB_WAVE        EQU     $0200           ; 波形（256 語ずつ。符号付き 16 bit）
