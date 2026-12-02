# A 基板の CPU・メモリ部、Staging RAM・文字 ROM の部、入出力の部の HDL の模型

最終試作機の A 基板の CPU・メモリ部（`docs/spec/hostbus.md`：解読、DTACK・VPA・BERR、割込み、Main RAM とリフレッシュ、Staging RAM の CPU の側）、Staging RAM・文字 ROM の部（`docs/spec/staging.md`：番地の切替、ラッチ、緩衝器、port 9 との調停）、入出力の部（`docs/spec/input.md`：入力の窓、入力の割込み、パッド、AXIS の掃引、ACIA の解読、B 基板へのホストバスの緩衝器と拡張の窓、映像の窓の書込みの DTACK）を、部品ごとの Verilog（Verilog-2005）でつないだ独立の模型。エミュレータ（`emulator/crates/board/src/console.rs` の `System`）の 68000 のバスサイクル、Data Fabric の port 0・9 のアクセス、パッドと AXIS の変化と RESET 命令の記録と突き合わせる（DR-153、DR-157、DR-166）。今は検証のためのもので、FPGA の HDL（`hardware/`）ではない。ライセンスはルートの `LICENSE`（MIT）。

| ファイル | 中身 |
|---|---|
| `hostbus_pal.v` | CPU・メモリ部の PAL の module（ADEC0、ADEC1、BCT、DRC、RFS）。`tools/hostbus/pal/hostbus.pal` から生成する（`py tools/hostbus/hostbus_logic.py --verilog`。手で直さない。古くないかは `--check` と `tools/hostbus` の試験） |
| `staging_pal.v` | Staging・文字 ROM の部の PAL の module（STC、CRA）。`tools/staging/pal/staging.pal` から生成する（`py tools/staging/staging_logic.py --verilog`。古くないかは `--check` と `tools/staging` の試験） |
| `input_pal.v` | 入出力の部の PAL の module（DEC、IRQ、IRD、SEQ、BUF）。`tools/input/pal/input.pal` から生成する（`py tools/input/input_logic.py --verilog`。古くないかは `--check` と `tools/input` の試験） |
| `ttl.v` | TTL・HM4864・HM6264・MBM27256・Am27LS03・遅延線・ADC0809 の動作の模型（型番ごとに 1 つ。映像の部の模型 `../video_hdl` も使う） |
| `hostbus.v` | CPU・メモリ部のつなぎ方（module `hostbus`）。部品は hostbus.md §11 の表のとおり（B 基板への緩衝器は入出力の部の側） |
| `staging.v` | Staging・文字 ROM の部のつなぎ方（module `staging`）。部品は staging.md §08 の表のとおり |
| `input.v` | 入出力の部のつなぎ方（module `inp`）。部品は input.md §11 の表のうち、ACIA・PC900・MIDI の 7407・いつも開く番地と制御の 74LS244 と拡張の 74LS244 を除くもの（BUF と B 基板へのデータの 74LS245×2 は入れる） |
| `tb_hostbus.v` | 記録を読み、68000、窓の向こうのブロック、B 基板の Fabric とレジスタ、パッドと AXIS の代わりをして回し、答えを比べる試験台。決めごとは頭の注 |
| `run.py` | 記録を作り、組み、回す。`test_hostbus_hdl.py` はその試験（シミュレータがなければ飛ばす。PAL の式をわざと変えると食い違うことも確かめる） |

## 回し方

```
py tests/hostbus_hdl/run.py            # 記録 8（起動、ゲーム、乱数のサイクル 4 通り、Fabric と取り合う乱数のサイクル、入出力の部の乱数のサイクル）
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
- 窓の向こうのブロック（ACRTC・DOC のブリッジ、Fabric のレジスタ、DSP など）は、記録の答え（D の待ち、ブリッジの時間切れ）を、その窓の選択が Low のときだけ返す。解読が外れれば答えないので、サイクルの終わりで食い違う。入力の窓（ACIA の VPA を含む）と、映像の窓のレジスタ（0x20–0x27）の語の書込みは、入出力の部の回路が答える。
- 入出力の部：パッドと AXIS の変化と RESET 命令は、記録の CPU クロックの縁の 20 ns 後に入れる。入力の窓の読んだ値は 16 bit を比べ、AXIS だけは、替えてから 14,000 クロック（1.75 ms）の間は前の値も認める（74LS670 は掃引の 1 周と変換の 1 回の後に替わる）。STATUS の bit 2（ACIA の IRQ）は記録の値からレベル 5 の線を決め、STATUS を読む時にはレベル 1 の線が保留と許可に合うかも見る。ACIA は入れていないので、その読出しでは D に誰も出していないことを見る。ADC0809 は理想の変換で、EOC の遅れと変換の時間は CLOCK の数の乱数（START・ALE の幅と番地のセットアップを errors に数える）。
- B 基板の側：窓 1〜5 と DSP のプログラムの窓の読出しは、記録の値を 74LS245 の向こうに出して 68000 の側で比べ、書込みと拡張の窓の書込みは向こうで比べる。解読では BDEN・BDIR・EXPN・ACS も比べ、開放コレクタの線（IODTKN・IOVPAN）が x にならないかも見る。
- B 基板の Fabric（STB0 の RQ0N・RQ9N、OP の向き・幅、PA、U45–U47 の A 基板の側の FD）は、記録のスロットごとに、fabric.md §07 の遅い側の時刻（PA 70 ns、要求 82 ns、書込みのデータ 134 ns）までの乱数の時刻で出す。要求と PA は、前のアクセスの後に揺らしてから出す。読んだ値は、IL が取り込むスロットの頭の 1 ns 前に比べる。
- HSYNC は記録の始まりの時刻で上げる。16 MHz の縁と同じ時刻なら、その縁には取り込まない（hostbus.md §07）。
- HM4864・HM6264 の電源投入の中身は 0（エミュレータと同じ）。HM4864 の番地の確かめは 1 個（D0）だけで、tRAS・tRP・tRAH・tASC と 128 行の 2 ms を見る。HM6264 は書込みの間の番地の変わりと /OE を見る。staging は SD・FD の線の出し手が重ならないかを見る。
- Staging RAM の番地は 74S158 で反転したまま RAM に入る。終わりの中身は、語の番地の反転した位置を読んで比べる（`staging.peek`）。

## 突き合わせで分かったこと

- 見張りのカウンタを 74LS393×2 の非同期のカウンタで組むと、bit 7 までの繰り上がりと PAL の tSU が 16 MHz の縁をまたぎ、満了の見える縁が部品の遅れで決まらない（模型を組む前に見つかった）。74LS163×3 の同期のカウンタにして、満了を 1154 周期に決めた（DR-154）。
- 入出力の部は、組んだ最初からエミュレータと合った（DR-166）。食い違ったのは試験台の側だけで、ACIA の読出しで D7–D0 に FF が見えたのは staging の引上げだった。記録の側では、ACIA の奇数番地のバイトの書込み（DR-164 で受けるようにした）を VPA のサイクルとして書くように直した。
- エミュレータは CPU の Staging RAM のアクセスを S0 のスロットで効かせていたので、同じ番地を Fabric が前後の S のスロットで読み書きすると順序が回路と逆になった（CPU の書込みが、その後の X で RAM に入る前に、間の S の Fabric の書込みに上書きされる）。CPU が RAM に触れる X のスロットの前まで Fabric を進めるようにした（DR-157）。
