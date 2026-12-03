# B 基板の HDL の模型

最終試作機の B 基板のポートのつなぎ（`docs/spec/bports.md`）のうち、Temporal RAM の部（§03 の 2 つの窓の解読と答えと、§04 の Temporal 子基板）を、部品ごとの Verilog（Verilog-2005）でつないだ独立の模型。エミュレータ（`emulator/crates/board/src/console.rs` の Temporal の窓と、`ports.rs` の `TemporalRam`）が出す、Temporal の窓の 68000 のバスサイクル、Data Fabric の port 6・7 のアクセス、VBLANK の変化の記録で動かし、出てきたものを突き合わせる（DR-173）。ADPCM・本体 DAC・音声クロックの部（§05）はまだつながない。今は検証のためのもので、FPGA の HDL（`hardware/`）ではない。ライセンスはルートの `LICENSE`（MIT）。

| ファイル | 中身 |
|---|---|
| `bports_pal.v` | B 基板の PAL の module（BDC、BWQ、TA、TB、RMX、APS、ANB、ACT、HLF、DSQ、ACK）。`tools/bports/pal/bports.pal` から生成する（`py tools/bports/bports_logic.py --verilog`。手で直さない。古くないかは `--check` と `tools/bports` の試験） |
| `temporal.v` | つなぎ方。module `bwin`（B 基板の BDC・BWQ・RMX、74S260、74S138、74S03）と module `tboard`（Temporal 子基板の TA・TB、HM6264P-10×8、74LS163A×8、74S157×4、74S138、74S74、74S00、74LS688×2、74LS374×6、74LS283×4、74LS240×2、74LS244）。TTL とメモリは `../hostbus_hdl/ttl.v` |
| `tb_temporal.v` | 記録を読み、68000、Data Fabric（TIM、OP、STB1、U56・IL、PRST）、VBLANK の代わりをして回し、出てきたものを比べる試験台。決めごとは頭の注 |
| `run.py` | 記録を作り、組み、回す。シミュレータの探し方は `../hostbus_hdl/run.py` を使う。`test_bports_hdl.py` はその試験（シミュレータがなければ飛ばす。PAL の式をわざと変えると食い違うことも確かめる） |

## 回し方

```
py tests/bports_hdl/run.py            # 記録 2（乱数の筋書き。どれも 3 フレーム）
py tests/bports_hdl/run.py --quick    # 記録の長さを 4 分の 1 にする
py tests/bports_hdl/run.py --yosys    # Yosys でも読む（PAL の検査、つなぎ方のピンの検査）
py tests/bports_hdl/run.py --seed 7   # 68000 のストローブの遅れ、OPP0、PRST の始まりの乱数を変える
```

- 要るもの：cargo と、Icarus Verilog（`iverilog`・`vvp`）。PATH になければ、Windows では WSL の中のもの（`wsl -d <名前>`。名前は環境変数 `FC85_WSL_DISTRO`、既定は `Ubuntu`）。Yosys は任意。
- 記録は `emulator/target/bports-hdl/` に書く（試験 `bports_trace` を環境変数 `FC85_BPORTS_TRACE` を付けて回す。形式は `bports_trace.rs` の頭の注）。筋書きごとに、Temporal の窓のバスサイクルと PORT_RESET・RESET 命令（`.bcpu`）、Fabric の port 6・7 のアクセスと終わりの状態（`.bfab`）、VBLANK の変化（`.bvbl`）、初めと終わりの Temporal RAM（`.tram0.hex`・`.tram.hex`）。リポジトリには入れない。
- 筋書きは、Temporal RAM と Staging RAM を乱数で埋め、案B の画面を動かし（VBLANK のため）、Fabric のチャネル 0・1 で port 0 → 6、7 → 0、7 → 6 を続けながら、68000 の代わりに Temporal の窓を乱数で叩く（W・R の書込みは今のポインタの近く、CTRL の CLEAR・SYNC・RSYNC・HOLD・W1C、W・R・CTRL・DIST の読出し、DIST の書込み、窓の中の外れた番地とバイトのアクセス）。合間に PORT_RESET と RESET 命令を混ぜる。
- 試験台は食い違いを 10 件まで出し（10 件を越えたらそこで終える）、最後に `RESULT PASS` か `RESULT FAIL` を出す。
- かかる時間（WSL の Icarus、並べて回す）：全部で 30 秒ほど（3 フレームの記録 1 本は Fabric のアクセス 8 万 8 千、68000 のサイクル 3 千 2 百）、`--quick` で 15 秒ほど（どちらも cargo と組立てを含む）。

## 模型の決めごと

- 遅れは 0。Fabric の TIM（PH1・PH0・WPHN・SCLK）は試験台が 16 MHz の縁の 1 ns 後に出すので、SCLK と PH0 で動く部品（74LS374、74S74）は、同じ縁で動く PAL とカウンタの後の値を見る。時間の予算は bports.md §06 で別に確かめる。
- Fabric の port 6・7 のアクセスは、fabric.md の STB1・IL の時刻で出す（書込みの T6WN は q2＋50 から q0＋50、読出しの T7RN は q0＋77 から次の q0＋77。IL は次の q0 で取る）。OP の bit 0（OPP0）は、アクセスのないスロットでは乱数にする。
- PORT_RESET の PRST は、書込みの信号の間（S4 の縁の 5〜135 ns 後から、q1(c+1) の 40 ns 後まで）Low にする。回路は q1(c)・q1(c+1) でも消すので（bports.md §09 の [V]）、筋書きは両方のチャネルが止まってから PORT_RESET を出す。そのため、TB が PORT_RESET を覚える CPW・CPR の役目（最後の消去を q1(c+2) にする）は、ここでは見えない（`tools/bports` の縁ごとの模型が見る）。
- VBLANK は記録の時刻（その HSYNC の始まり）に変える。エミュレータはスロットの終わりの縁の時刻までの変化をそのスロットのものとし、回路は SCLK で取るので、SCLK の縁（q0＋1 ns）の直前 1.5 ns の中の変化は SCLK の後にずらす（bports.md §09 の [P]）。
- ADPCM の窓（Y3N）は High のまま。RMX の ADPCM の側の入力は定数にした。
- HM6264 の電源投入の中身は、記録の初めの Temporal RAM を置く。

## 突き合わせで分かったこと

- 部品の表を Verilog に起こしたところで、2 つの抜けが分かった（DR-173）：
  - TA の EQSN（一致。L で有効）を、CTRL の bit 4 の 74LS244（反転しない）に入れていた。`tools/bports` の模型は値を反転して読んでいたので、通っていた。TA の式を EQS（H で有効）に直した（式の数は同じ）。
  - B 基板の 74S03 の 1 つ目（AS の反転）は開放コレクタなので、出力の引上げが要る。部品表に引上げ（R1）を足した。
- 直した後は、組んだ最初からエミュレータと合った。食い違ったのは筋書きの側だけだった：チャネルを始めた直後（START はまだ効いていない）に PORT_RESET を出し、その間に始まった port 6・7 のアクセスで、回路の早い消去（q1(c)・q1(c+1)）がエミュレータと違った。止まるのを待つ前に少し進めるようにした。
