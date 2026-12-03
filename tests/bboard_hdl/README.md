# B 基板の最上位の HDL の模型

B 基板（`docs/spec/fabric.md` §08・§09、`docs/spec/bports.md`）の上のブロックの模型をつないだ最上位（DR-184）。回路図の結線表（`tools/schematic/boards/b.toml`）は、この模型を Yosys で平らにして作る。今は検証のためのもので、FPGA の HDL（`hardware/`）ではない。ライセンスはルートの `LICENSE`（MIT）。

| ファイル | 中身 |
|---|---|
| `bboard.v` | module `bboard`。Data Fabric（`../fabric_hdl/fabric.v`）、DOC のブリッジの B の側（`../docboard_hdl/docboard.v` の `docb_b`）、B の窓（`../bports_hdl/temporal.v` の `bwin`）、ADPCM の部（`../bports_hdl/audio.v` の `aboard`）と、FD と A のバスの間の 74LS245（U45–U47）、P1A、Temporal と拡張の口の 74LS245（U56・U57）をつなぐ。口は基板の縁ごと（A 基板とのケーブル、子基板のヘッダ、模型にない部品） |
| `run.py` | Icarus Verilog と Yosys で組めることだけを確かめる |

## 回し方

```
py tests/bboard_hdl/run.py      # 部品の型ごとの数を出し、「結果：通った」で終わる
```

- 要るもの：Icarus Verilog（`iverilog`）と Yosys。PATH になければ、Windows では WSL の中のもの（探し方は `../hostbus_hdl/run.py`）。
- 動きは確かめない（試験台はない）。動きはブロックごとの模型（`../fabric_hdl`、`../docboard_hdl`、`../bports_hdl`）がエミュレータの記録と突き合わせて受け持つ。この模型が確かめるのは、ブロックの口の幅と向き、つないだ線の名前、部品の数（168）。
- MSM5205、HA17408、HD14050B、発振子、ジャンパ、引上げ、ヘッダ、パスコンは模型にない。`tools/schematic/boards/b.toml` に書く。

## 決めごと

- 開放コレクタの線（IODTKN、BRGN、IRQ2N–IRQ4N）の引上げは A 基板（DR-184）。
- DOC 子基板の有無は、ヘッダの /PRES（子基板の側で GND、B 基板で引上げ）を Fabric の U40 で反転して DOC にする。
- 拡張の口（port 8、10〜15）の /PRES と XRDY は、モジュールがないとき B 基板の引上げで「ない」「準備ができている」になる。
