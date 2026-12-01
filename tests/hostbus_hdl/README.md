# A 基板の CPU・メモリ部の HDL の模型

最終試作機の A 基板の CPU・メモリ部（`docs/spec/hostbus.md`：解読、DTACK・VPA・BERR、割込み、Main RAM とリフレッシュ、Staging RAM の CPU の側）を、部品ごとの Verilog（Verilog-2005）でつないだ独立の模型。エミュレータ（`emulator/crates/board/src/console.rs` の `System`）の 68000 のバスサイクルの記録と突き合わせる（DR-153）。今は検証のためのもので、FPGA の HDL（`hardware/`）ではない。ライセンスはルートの `LICENSE`（MIT）。

| ファイル | 中身 |
|---|---|
| `hostbus_pal.v` | PAL の module（ADEC0、ADEC1、BCT、DRC、RFS）。`tools/hostbus/pal/hostbus.pal` から生成する（`py tools/hostbus/hostbus_logic.py --verilog`。手で直さない。古くないかは `--check` と `tools/hostbus` の試験） |
| `ttl.v` | TTL・HM4864・遅延線の動作の模型（型番ごとに 1 つ） |
| `hostbus.v` | つなぎ方（module `hostbus`）。部品は hostbus.md §11 の表のとおり（B 基板への緩衝器を除く） |
| `tb_hostbus.v` | 記録を読み、68000 と窓の向こうのブロックの代わりをして回し、答えを比べる試験台。決めごとは頭の注 |
| `run.py` | 記録を作り、組み、回す。`test_hostbus_hdl.py` はその試験（シミュレータがなければ飛ばす。PAL の式をわざと変えると食い違うことも確かめる） |

## 回し方

```
py tests/hostbus_hdl/run.py            # 記録 6（起動、ゲーム、乱数のサイクル 4 通り）
py tests/hostbus_hdl/run.py --quick    # 記録の長さを 4 分の 1 にする
py tests/hostbus_hdl/run.py --yosys    # Yosys でも読む（PAL の検査、つなぎ方のピンの検査）
py tests/hostbus_hdl/run.py --seed 7   # 68000 のストローブの遅れの乱数を変える
```

- 要るもの：cargo と、Icarus Verilog（`iverilog`・`vvp`）。PATH になければ、Windows では WSL の中のもの（`wsl -d <名前>`。名前は環境変数 `FC85_WSL_DISTRO`、既定は `Ubuntu`）。Yosys は任意。
- 記録は `emulator/target/hostbus-hdl/` に書く（試験 `hostbus_trace` を環境変数 `FC85_HOSTBUS_TRACE` を付けて回す。形式は `hostbus_trace.rs` の頭の注）。リポジトリには入れない。起動とゲームの記録は、Boot ROM とサンプルを組んでいなければ作らない。
- 試験台は食い違いを 10 件まで、サイクルの番号、S0 のクロック、番地とともに出し、最後に `RESULT PASS` か `RESULT FAIL` を出す。

## 模型の決めごと

- 遅れは、回路がそれに頼るところ（74S74 の CLK→Q 9 ns、遅延線の 30 ns・70 ns）だけを入れ、ほかの部品は 0 にした。時間の予算は hostbus.md §09 で別に確かめる。
- 68000 は、記録の S0 のクロックを 16 MHz の縁に置き（縁 0 は RESN が上がった後の最初の縁）、ストローブを台帳の範囲（tCHSL・tCLSH）の乱数の遅れで動かす。AS の戻りが 62.5 ns を越えて次の縁に Low に見えるものも混ぜる。
- 窓の向こうのブロック（ACRTC・DOC のブリッジ、入力、Fabric、DSP など）は、記録の答え（D の待ち、ブリッジの時間切れ、ACIA の VPA）を、その窓の選択が Low のときだけ返す。解読が外れれば答えないので、サイクルの終わりで食い違う。
- HSYNC は記録の始まりの時刻で上げる。16 MHz の縁と同じ時刻なら、その縁には取り込まない（hostbus.md §07）。
- HM4864 の電源投入の中身は 0（エミュレータと同じ）。番地の確かめは 1 個（D0）だけで、tRAS・tRP・tRAH・tASC と 128 行の 2 ms を見る。

## 突き合わせで分かったこと

- 見張りのカウンタを 74LS393×2 の非同期のカウンタで組むと、bit 7 までの繰り上がりと PAL の tSU が 16 MHz の縁をまたぎ、満了の見える縁が部品の遅れで決まらない（模型を組む前に見つかった）。74LS163×3 の同期のカウンタにして、満了を 1154 周期に決めた（DR-154）。
