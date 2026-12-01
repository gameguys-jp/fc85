# A 基板の CPU・メモリ部と Staging RAM・文字 ROM の部の HDL の模型

最終試作機の A 基板の CPU・メモリ部（`docs/spec/hostbus.md`：解読、DTACK・VPA・BERR、割込み、Main RAM とリフレッシュ、Staging RAM の CPU の側）と Staging RAM・文字 ROM の部（`docs/spec/staging.md`：番地の切替、ラッチ、緩衝器、port 9 との調停）を、部品ごとの Verilog（Verilog-2005）でつないだ独立の模型。エミュレータ（`emulator/crates/board/src/console.rs` の `System`）の 68000 のバスサイクルと Data Fabric の port 0・9 のアクセスの記録と突き合わせる（DR-153、DR-157）。今は検証のためのもので、FPGA の HDL（`hardware/`）ではない。ライセンスはルートの `LICENSE`（MIT）。

| ファイル | 中身 |
|---|---|
| `hostbus_pal.v` | CPU・メモリ部の PAL の module（ADEC0、ADEC1、BCT、DRC、RFS）。`tools/hostbus/pal/hostbus.pal` から生成する（`py tools/hostbus/hostbus_logic.py --verilog`。手で直さない。古くないかは `--check` と `tools/hostbus` の試験） |
| `staging_pal.v` | Staging・文字 ROM の部の PAL の module（STC、CRA）。`tools/staging/pal/staging.pal` から生成する（`py tools/staging/staging_logic.py --verilog`。古くないかは `--check` と `tools/staging` の試験） |
| `ttl.v` | TTL・HM4864・HM6264・MBM27256・遅延線の動作の模型（型番ごとに 1 つ） |
| `hostbus.v` | CPU・メモリ部のつなぎ方（module `hostbus`）。部品は hostbus.md §11 の表のとおり（B 基板への緩衝器を除く） |
| `staging.v` | Staging・文字 ROM の部のつなぎ方（module `staging`）。部品は staging.md §08 の表のとおり |
| `tb_hostbus.v` | 記録を読み、68000、窓の向こうのブロック、B 基板の Fabric の代わりをして回し、答えを比べる試験台。決めごとは頭の注 |
| `run.py` | 記録を作り、組み、回す。`test_hostbus_hdl.py` はその試験（シミュレータがなければ飛ばす。PAL の式をわざと変えると食い違うことも確かめる） |

## 回し方

```
py tests/hostbus_hdl/run.py            # 記録 7（起動、ゲーム、乱数のサイクル 4 通り、Fabric と取り合う乱数のサイクル）
py tests/hostbus_hdl/run.py --quick    # 記録の長さを 4 分の 1 にする
py tests/hostbus_hdl/run.py --yosys    # Yosys でも読む（PAL の検査、つなぎ方のピンの検査）
py tests/hostbus_hdl/run.py --seed 7   # 68000 のストローブと Fabric の信号の遅れの乱数を変える
```

- 要るもの：cargo と、Icarus Verilog（`iverilog`・`vvp`）。PATH になければ、Windows では WSL の中のもの（`wsl -d <名前>`。名前は環境変数 `FC85_WSL_DISTRO`、既定は `Ubuntu`）。Yosys は任意。
- 記録は `emulator/target/hostbus-hdl/` に書く（試験 `hostbus_trace` を環境変数 `FC85_HOSTBUS_TRACE` を付けて回す。形式は `hostbus_trace.rs` の頭の注）。筋書きごとに、バスサイクル（`.trace`）、Fabric の port 0・9 のスロット（`.fab`）、文字 ROM の中身（`.crom.hex`）、終わりの Staging RAM の中身（`.stg.hex`）。リポジトリには入れない。起動とゲームの記録は、Boot ROM とサンプルを組んでいなければ作らない。
- 試験台は食い違いを 10 件まで、サイクルの番号、S0 のクロック、番地（Fabric はスロットとポート）とともに出し、最後に `RESULT PASS` か `RESULT FAIL` を出す。

## 模型の決めごと

- 遅れは、回路がそれに頼るところ（74S74 の CLK→Q 9 ns、遅延線の 30 ns・70 ns）だけを入れ、ほかの部品は 0 にした。時間の予算は hostbus.md §09 と staging.md §06 で別に確かめる。
- 68000 は、記録の S0 のクロックを 16 MHz の縁に置き（縁 0 は RESN が上がった後の最初の縁）、ストローブを台帳の範囲（tCHSL・tCLSH）の乱数の遅れで動かす。AS の戻りが 62.5 ns を越えて次の縁に Low に見えるものも混ぜる。
- 窓の向こうのブロック（ACRTC・DOC のブリッジ、入力、Fabric のレジスタ、DSP など）は、記録の答え（D の待ち、ブリッジの時間切れ、ACIA の VPA）を、その窓の選択が Low のときだけ返す。解読が外れれば答えないので、サイクルの終わりで食い違う。
- B 基板の Fabric（STB0 の RQ0N・RQ9N、OP の向き・幅、PA、U45–U47 の A 基板の側の FD）は、記録のスロットごとに、fabric.md §07 の遅い側の時刻（PA 70 ns、要求 82 ns、書込みのデータ 134 ns）までの乱数の時刻で出す。要求と PA は、前のアクセスの後に揺らしてから出す。読んだ値は、IL が取り込むスロットの頭の 1 ns 前に比べる。
- HSYNC は記録の始まりの時刻で上げる。16 MHz の縁と同じ時刻なら、その縁には取り込まない（hostbus.md §07）。
- HM4864・HM6264 の電源投入の中身は 0（エミュレータと同じ）。HM4864 の番地の確かめは 1 個（D0）だけで、tRAS・tRP・tRAH・tASC と 128 行の 2 ms を見る。HM6264 は書込みの間の番地の変わりと /OE を見る。staging は SD・FD の線の出し手が重ならないかを見る。
- Staging RAM の番地は 74S158 で反転したまま RAM に入る。終わりの中身は、語の番地の反転した位置を読んで比べる（`staging.peek`）。

## 突き合わせで分かったこと

- 見張りのカウンタを 74LS393×2 の非同期のカウンタで組むと、bit 7 までの繰り上がりと PAL の tSU が 16 MHz の縁をまたぎ、満了の見える縁が部品の遅れで決まらない（模型を組む前に見つかった）。74LS163×3 の同期のカウンタにして、満了を 1154 周期に決めた（DR-154）。
- エミュレータは CPU の Staging RAM のアクセスを S0 のスロットで効かせていたので、同じ番地を Fabric が前後の S のスロットで読み書きすると順序が回路と逆になった（CPU の書込みが、その後の X で RAM に入る前に、間の S の Fabric の書込みに上書きされる）。CPU が RAM に触れる X のスロットの前まで Fabric を進めるようにした（DR-157）。
