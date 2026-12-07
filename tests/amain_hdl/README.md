# A 基板の最上位の HDL の模型

A 基板（`docs/spec/hostbus.md`、`staging.md`、`video.md`、`input.md` §08）の上のブロックの模型をつないだ最上位（DR-185）。回路図の結線表（`tools/schematic/boards/a.toml`）は、この模型を Yosys で平らにして作る。今は検証のためのもので、FPGA の HDL（`hardware/`）ではない。ライセンスはルートの `LICENSE`（MIT）。

| ファイル | 中身 |
|---|---|
| `amain.v` | module `amain`。CPU・メモリ部（`../hostbus_hdl/hostbus.v`）、Staging RAM・文字 ROM の部（`staging.v`）、入出力の部の A の分（`input.v` の `inp_a`：BUF と B へのデータの 74LS245×2）、映像の部（`../video_hdl/video.v`）、ACRTC のブリッジ（`bridge.v` の `vbridge`）と、B 基板・拡張の端子への番地と制御の 74LS244×4、色副搬送波の ÷6（74S175）をつなぐ。口は基板の縁ごと（模型にない部品、B 基板とのケーブル、入力基板のヘッダ、カートリッジと拡張の端子） |
| `run.py` | Icarus Verilog と Yosys で組めることだけを確かめる |

## 回し方

```
py tests/amain_hdl/run.py      # 部品の型ごとの数を出し、「結果：通った」で終わる
```

- 要るもの：Icarus Verilog（`iverilog`）と Yosys。PATH になければ、Windows では WSL の中のもの（探し方は `../hostbus_hdl/run.py`）。
- 動きは確かめない（試験台はない）。動きはブロックごとの模型（`../hostbus_hdl`、`../video_hdl`）がエミュレータの記録と突き合わせて受け持つ。この模型が確かめるのは、ブロックの口の幅と向き、つないだ線の名前、部品の数（158）。
- 68000、Boot ROM、ACRTC、発振器、電源投入の RC、引上げ、DAC の抵抗と BA7230LS のまわり、MIDI、音声の端子、ケーブルとヘッダ、パスコンは模型にない。`tools/schematic/boards/a.toml` に書く。

## 決めごと

- 番地と制御の 74LS244（いつも開く）：A8–A1、A12–A9・AS・UDS・LDS・R/W、RESN・PRSTN・PRGSN と B の窓の選択 5 本、拡張の A19–A13 と EXPN。B 基板と拡張の端子は同じ緩衝した線を見る。入力基板の AS と A6–A1 も同じ線（DR-203）。
- 基板の中の緩衝の 74S244×3（DR-203）：`u_la0`・`u_la1` が A16–A1 を LA に（Main RAM、Staging、映像、ブリッジへ）、`u_mb` が R/W・ACRTC の AS・HSYNC・16 MHz の発振器を WEB・ASVB・HSB・C16 に。解読の PAL と入出力の部は 68000 の番地を直に見る。
- 映像とブリッジは、74S260（Z1・Z2）と 74S74（ブリッジの CS と映像の HS1）を 1 個ずつ分け合う（video.md §11）。模型では両方にあるので、結線表でブリッジの 74S260 と映像の HS1 の 74S74 を載せず（`[hdl.shared]`）、使う側をつなぎ替える。
- 色副搬送波は 21.47727 MHz を 74S175 の 3 段のジョンソンカウンタで ÷6 にし（デューティ 50 %）、RESN で 000 にそろえる。
