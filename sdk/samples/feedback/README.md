# SAMPLE 12　Composite feedback

仕様書 §11 の実験パッチ「Composite feedback」（映像出力 → 信号回路 → 入力）を、映像入力基板（拡張、port 8）で動かすカートリッジ。本体の VIDEO OUT をケーブルで VIDEO IN に戻し、取り込んだ絵を画面の中の矩形に描き戻す。描き戻した絵がまた取り込まれるので、絵の中に絵が続く。基板の動きは DR-209。

```
py sdk/samples/feedback/build.py
cd emulator
cargo run --release -p fc85-host -- --cart ../sdk/samples/feedback/build/feedback.bin --video-in loop
```

`--video-in loop` が映像入力基板を挿し、ケーブルをつなぐ。ケーブルの間に機器を置いたときの利得と直流は `--video-loop-gain G`（既定 1）と `--video-loop-offset IRE`（既定 0）。利得を 1 より上げると明るい所が広がり、下げると写しの奥ほど暗くなる。基板がないと「NO VIDEO IN BOARD」、ケーブルがないと「NO SIGNAL」を出す。

## 01　操作

| キー | 働き |
|---|---|
| 方向 | 描き戻す矩形を動かす（横 4 画素、縦 2 ライン） |
| A | PACK（16 階調、128×96）と 8 bit（1 標本を 2 画素。256×96）を切り替える |
| B | 取り込む間隔（1・2・4・8 フィールドに 1 回。既定は 4 の 15 Hz） |
| C | 描き戻しを置換（PUT）と EOR で切り替える |
| START | 動く四角（種）を出す・消す |

下の行は、描き戻した枚数（CAP）、基板が捨てた枚数（LOST）、形、間隔、描き方。

## 02　データの道

1. 映像入力基板は、V 同期の後の 43 ライン目から 1 ライン置きに 96 ライン、H 同期の後の 32 標本目から 128 標本を、約 1.2 MHz の LPF を通して 8 bit で取り込む。本体の表示の範囲（256×192）がちょうど 128×96 になる。入力は輝度だけなので、パレットは 16 階調の灰色にする。
2. 1 枚を終えると、基板は Capture RAM の面を入れ替え、STATUS の DONE を立てる。カートリッジは DONE を見て、port 8 → Data Fabric → port 1（ACRTC の DMA、CCR の DDM を立てる）で VRAM の矩形に運び、DONE を W1C で落として面を返す。
3. port 8 は 8 bit なので、2 回に分ける。1 回目は偶数番地の byte を語の下位 byte へ（DWT。EOR のときは DMOD の EOR）、2 回目は奇数番地の byte を上位 byte へ（DMOD の OR か EOR）。PACK では 1 byte に 2 標本の上位 4 bit が入り、先の標本が下位ニブルなので（ACRTC の語は下位のニブルから左に出る）、VRAM で標本の順に並ぶ。
4. 8 bit の形では、1 標本の下位 4 bit と上位 4 bit が 2 つの画素になる。上位は明るさ、下位は細かい揺れで、縦の縞の混じった横いっぱいの絵になる。

## 03　確かめ方

`py -m unittest discover -s sdk/samples/feedback` が見出しと変数の番地を確かめる。動きはエミュレータの試験 `the_feedback_cartridge_draws_the_loop_back_into_the_picture`（emulator/crates/board/tests/console_boot.rs）で、種を消した後、画面の上の帯が矩形に半分の大きさで写ること、Fabric の誤りと LOST がないことを見る。
