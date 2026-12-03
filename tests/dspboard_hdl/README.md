# DSP 子基板の HDL の模型

最終試作機の DSP 子基板のつなぎの回路（`docs/spec/dspboard.md`）を、部品ごとの Verilog（Verilog-2005）でつないだ独立の模型（DR-176）。エミュレータ（`emulator/crates/board/src/dsp.rs`、`console.rs` の DSP bridge とプログラムの窓、`ports.rs` の port 3・4）が出す記録で動かして、出てきたものを突き合わせる。今は検証のためのもので、FPGA の HDL（`hardware/`）ではない。ライセンスはルートの `LICENSE`（MIT）。

| ファイル | 中身 |
|---|---|
| `dspboard_pal.v` | DSP 子基板の PAL の module（DBC、DBQ、DRD、DIA、DIB、DSY、DRS）。`tools/dspboard/pal/dspboard.pal` から生成する（`py tools/dspboard/dspboard_logic.py --verilog`。手で直さない。古くないかは `--check` と `tools/dspboard` の試験） |
| `dspboard.v` | つなぎ方。module `dboard`（dspboard.md §08 の部品表の全部：PAL 7 個、74S04、74S138×2、74LS175、74S03、74S08、74LS244×5、74LS374×6、74LS74×3、74S260、74LS157×3、HM6168H×4、74LS245×2。Fabric の部品の 67401×8 と 74LS21×2・74LS244×2 も載せる）。TTL とメモリは `../hostbus_hdl/ttl.v`（遅れは 0 なので、74LS74・74LS157 は同じ働きの 74S の module で代わりにする） |
| `tb_dsp.v` | 記録を読み、68000、Data Fabric（TIM、STB1 の SI3・SO4・OE4N、FD、IL）、TMS32010、TRIGGER 3 の代わりをして回し、出てきたものを比べる試験台。決めごとは頭の注 |
| `run.py` | 記録を作り、組み、回す。シミュレータの探し方は `../hostbus_hdl/run.py` を使う。`test_dspboard_hdl.py` はその試験（シミュレータがなければ飛ばす。PAL の式をわざと変えると食い違うことも確かめる） |

## 回し方

```
py tests/dspboard_hdl/run.py               # 記録 2 本（乱数の筋書き。どれも約 8 ms）
py tests/dspboard_hdl/run.py --quick       # 記録の長さを 4 分の 1 にする
py tests/dspboard_hdl/run.py --yosys       # Yosys でも読む（PAL の検査、つなぎ方のピンの検査）
py tests/dspboard_hdl/run.py --seed 7      # 68000 のストローブの遅れの乱数を変える
```

- 要るもの：cargo と、Icarus Verilog（`iverilog`・`vvp`）。PATH になければ、Windows では WSL の中のもの（`wsl -d <名前>`。名前は環境変数 `FC85_WSL_DISTRO`、既定は `Ubuntu`）。Yosys は任意。
- 記録は `emulator/target/dspboard-hdl/` に書く（試験 `dsp_trace` を環境変数 `FC85_DSP_TRACE` を付けて回す。形式は `emulator/crates/board/tests/dsp_trace.rs` の頭の注）。リポジトリには入れない。筋書きごとに、bridge とプログラムの窓のバスサイクルと RESET 命令（`.dcpu`）、Fabric の port 3・4 のアクセス（`.dfab`）、DSP の命令サイクルごとのピンとバスの動き（`.ddsp`）、音声クロックの拍（`.dtrg`）、終わりの状態と port 4 に残った語（`.dend`）、終わりのプログラム RAM（`.dprog`）。
- 筋書きは、68000 の代わりに PRGBUS を待ってプログラムの窓から DSP のプログラムと表を書き、RESET を解く。DSP は port 3 の語を IN 0 で読んで変え、OUT 1 で port 4 に出し、拍を数えて TBLW で表に書き、BIO を見て TBLR で表を読み、割込みで受けたコマンドに OUT 2 で答える。68000 は Fabric のチャネル 0（port 0 → 3）と 1（port 4 → 0）を動かしながら、bridge とプログラムの窓を乱数で叩き、合間に DSP の RESET（PRGBUS を待つもの、待たずにすぐ解く短いもの）、RESET 命令、UNDERRUN・OVERRUN のコマンドを混ぜる。BIOSEL・IRQ_EN と拍の間隔（8 MHz の 6〜45 クロック）は乱数。
- 試験台は食い違いを 10 件まで出し（10 件を越えたらそこで終える）、最後に `RESULT PASS` か `RESULT FAIL` を出す。
- かかる時間（WSL の Icarus、並べて回す）：全部で 10 秒ほど（1 本は DSP の命令サイクル 4 万、68000 のサイクル 1 千 5 百）。`test_dspboard_hdl.py` は `--quick` と PAL を変えた 13 通りで 15 秒ほど（cargo の組立てを除く）。

## 模型の決めごと

- 遅れは 0。時間の予算は dspboard.md §06 で別に確かめる。
- DSP の時計：記録の命令サイクルの頭 t を、回路では 87.5 ns 遅らせる。CTRL の書込みから RS1 までをエミュレータとそろえるため（dspboard.md §07）。t と書込みの時刻の差は 50 ns の倍数で、そろう遅れは 62.5〜112.5 ns。MAILBOX から INT まではそろう遅れが違う（162.5〜212.5 ns）ので、INT は記録の「近」の印で比べる。
- TMS32010 のピンは、台帳（`docs/parts/TMS32010.md` §3.2）の時刻の範囲の中の零遅延の並び。OUT・TBLW のデータは td9 の最小（頭の 45 ns 後）から出し、WE↓ の前にほかとぶつからないことを見る。フェッチと IN の値はサイクルの終わりの 5 ns 前に取り、x（出し手が重なる）と z（誰も出していない）も誤りにする。
- CLKOUT は最初の CLKOUT↑ まで x にする（0 から始めると、74S04 の出力が x から 1 になるのを DRS が縁として取る）。
- 記録の「近」の印は、エミュレータの値が前後 4 サイクル（68000 の STATUS は読んだ時点の前後 800 ns）の間に変わった bit と、OUT 1・IN 0 の直後に回路の 67401 の IR・OR と PS1 が下がりうる bit（dspboard.md §07 の差）。これらの bit は違ってよく、数だけを出す。拍のラッチ（IN 2 の bit 6）、RS・PRGBUS、プログラム RAM と IN 0・IN 3 の値は印なしで比べる。
- Fabric の port 3 の書込みは記録のスロットで出す。port 4 の読出しは、回路では OUT 1 の語が FIFO に入るのがエミュレータより約 1.5 サイクル遅れるので、記録のスロットかその後で、スロットの頭に OR4 が 1 の最初のスロットで出す（遅れたスロットの数を出す。今は多くて 2）。
- 67401 は `../hostbus_hdl/ttl.v` の `mmi_67401`（DR-175）。通り抜けの時間と、H のままの SI・SO が後から効くこと（資料の図 4・図 9）は扱わない。
- 終わりに、CTRL、COMMAND・RESPONSE・UNDERRUN・OVERRUN、port 3 の語の有無、port 4 に残った語、プログラム RAM の中身を比べる。

## 見えないこと

- 74LS245 を PRGBUS で切らない、IN 3 の間も INT を出す、BIO で SI の保留を隠さない、RS の間もポートのストローブを出す、の 4 つの式の誤りは、筋書きと「近」の印のため、ここでは見えない（`tools/dspboard` の縁ごとの模型が見る）。
- TRIGGER 3 の H か L が tc より短い拍、BIOZ が BIO を見る時点、RS1 と DSY の準安定、バスの重なり（i_release、o_release）は扱わない（dspboard.md §07・§09）。
