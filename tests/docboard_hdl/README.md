# DOC 子基板の HDL の模型

最終試作機の DOC 子基板の回路（`docs/spec/docboard.md`）を、B 基板の DOC の側（E の同期化、P2A、HACK のブリッジの部分、U48–U50、U58、ブリッジの緩衝器とラッチ）と合わせて、部品ごとの Verilog（Verilog-2005）でつないだ独立の模型（DR-177）。エミュレータ（`emulator/crates/board/src/doc.rs`）が出す記録で動かして、出てきたものを突き合わせる。今は検証のためのもので、FPGA の HDL（`hardware/`）ではない。ライセンスはルートの `LICENSE`（MIT）。

| ファイル | 中身 |
|---|---|
| `docboard_pal.v` | DOC 子基板の PAL の module（DRC）。`tools/docboard/pal/docboard.pal` から生成する（`py tools/docboard/docboard_logic.py --verilog`。手で直さない。古くないかは `--check` と `tools/docboard` の試験） |
| `docboard.v` | つなぎ方。module `docb`（docboard.md §08 の部品表のデジタルの部品の全部：DRC、74HCT04、74ALS00、74S32、74S244（DR-204。波形 RAM の CAS̄ は /2G ＝ BLK で切り、tri1 の線で引き上げる）、74LS373、74LS153×4、遅延線、74LS244×2、HM4864A-15×8。B 基板の 74ALS74、P2A、HACK、U48–U50、U58、ブリッジの 74LS244・74LS245・74LS374 も載せる。B の側のうち HACK を除く部品は module `docb_b` に分け、B 基板の最上位の模型 `../bboard_hdl` も使う。DR-184）。P2A と HACK は `../fabric_hdl/fabric_pal.v`、TTL とメモリは `../hostbus_hdl/ttl.v`（遅れは 0 なので、74HCT04・74ALS00・74LS153・74ALS74 は同じ働きの 74S の module で、74S244 は 74LS244 の module で代わりにする。波形 RAM の出力だけ tCAC の 75 ns を付ける） |
| `tb_doc.v` | 記録を読み、ES5503、Data Fabric（TIM、L2・OPLD・NX の向き・打切り、OP の番地とデータ）、68000 の代わりをして回し、出てきたものを比べる試験台。決めごとは頭の注 |
| `run.py` | 記録を作り、組み、回す。シミュレータの探し方は `../hostbus_hdl/run.py` を使う。`test_docboard_hdl.py` はその試験（シミュレータがなければ飛ばす。式やつなぎ方をわざと変えると食い違うことも確かめる） |

## 回し方

```
py tests/docboard_hdl/run.py               # 記録 2 本（乱数の筋書き。どれも 68000 の 6 万 4 千クロック、約 8 ms）
py tests/docboard_hdl/run.py --quick       # 記録の長さを 4 分の 1 にする
py tests/docboard_hdl/run.py --yosys       # Yosys でも読む（PAL の検査、つなぎ方のピンの検査）
py tests/docboard_hdl/run.py --define MUT_SWAP_ROWS   # つなぎ方をわざと変える（docboard.v の頭の注）
```

- 要るもの：cargo と、Icarus Verilog（`iverilog`・`vvp`）。PATH になければ、Windows では WSL の中のもの（`wsl -d <名前>`。名前は環境変数 `FC85_WSL_DISTRO`、既定は `Ubuntu`）。Yosys は任意。
- 記録は `emulator/target/docboard-hdl/` に書く（試験 `doc_trace` を環境変数 `FC85_DOC_TRACE` を付けて回す。形式は `emulator/crates/board/tests/doc_trace.rs` の頭の注）。リポジトリには入れない。筋書きごとに、E の周期ごとの DOC のサイクルと E High の窓の使い道（`.dcyc`）、Fabric の port 2 のアクセスの始まり・答え・打切り（`.dfab`）、68000 のブリッジのアクセス（`.dcpu`）、終わりの波形 RAM（`.dwave`）。
- 筋書きは、DOC の E の位相を決め（1 本は E の縁が 16 MHz の縁と重なるもの、もう 1 本は縁の 20 ns 後）、68000 の代わりにオシレータの数（8〜28）とレジスタを書いて走らせる。そのあと Fabric のチャネル 0（Staging RAM → 波形 RAM）と 1（波形 RAM → Staging RAM）を乱数の番地と長さで動かし、合間に DOC のレジスタを乱数で読み書きし、ときどきチャネルを STOP で打ち切る。
- 試験台は食い違いを 10 件まで出し（10 件を越えたらそこで終える）、最後に `RESULT PASS` か `RESULT FAIL` を出す。
- かかる時間（WSL の Icarus、並べて回す）：全部で 8 秒ほど（1 本は E の周期 8 千、68000 のサイクル 1 千 5 百、port 2 のアクセス 2 千 5 百）。`test_docboard_hdl.py` は `--quick` と、式とつなぎ方を変えた 14 通りで 25 秒ほど（cargo の組立てを除く）。

## 模型の決めごと

- 遅れは 0（波形 RAM の tCAC を除く）。時間の予算は docboard.md §06 で別に確かめる。
- 時刻：16 MHz の縁 n は 3000＋62.5n ns。E の縁は記録の時刻の 0.1 ns 後（E の縁が 16 MHz の縁と重なる位相では、エミュレータの FF は前の値を取る）。
- ES5503 のピンは docboard.md §01 の置き方：E Low は E↓＋30 で番地、＋125 で RAS̄↓、＋155 で AD を離し、＋250 で CAS̄↓（オシレータの読出しだけ。リフレッシュは RAS̄ だけ [P]）、E High は毎回 RAS̄↓ と CAS̄↓ を出し、CS̄ が Low の読出しではレジスタの値を AD に出す。止まっている DOC は RAS̄・CAS̄ を出さない。
- 電源投入では E が High。同期化の 1 段目と P2A の SYN2N はそれに落ち着いた値から、DRC は `docboard_logic.py` の DRC_INIT から、U48–U50 は 0 から始める。
- U58 の /OE（FD に出す）は fabric.md に書いていないので、OP が port 2 の読出しを持つ間に出すとした [P]。U50 は読出しの答えのスロットにも P2R で FD を取る。
- 窓のない E High の行（U49）：エミュレータは P2A のラッチの縁で、回路は次の縁で取るので、その間の E High では前の値でもよい（数を「row near」に出す）。
- 比べること：DOC が読む波形の値（E↑ の 100 ns 前と 1 ns 前）、E High の窓の振り分け（S1N・BCN・CS̄）と行、波形 RAM の CAS̄・WE̅・列と P2A の書込みの値、68000 の窓のレジスタの番号・R/W̄・値、P2A の読出しで U58 が取った値、P2RN（どのスロットも q0＋10 ns）、DTACK の縁、68000 が読んだ値、A・AD のバスの x、行の番地の保持（RAS̄↓ と同じ時刻の変化も）、U58 とブリッジのラッチのクロックの数、波形 RAM の時間（hm4864 の CHECK）、終わりの波形 RAM の全部。

## 見えないこと

- バスの受け渡しの重なり（E の縁の AD・A の出し手の入れ替わり）と、部品の遅れの積み上げは扱わない（docboard.md §06 の時間の表と `tools/docboard` の縁ごとの模型が見る）。
- 同期化の FF の準安定、外部クロック（DR-035）で E を短くしたとき、DOC の割込みと出力段は扱わない。
