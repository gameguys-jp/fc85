# B 基板の HDL の模型

最終試作機の B 基板のポートのつなぎ（`docs/spec/bports.md`）を、部品ごとの Verilog（Verilog-2005）でつないだ独立の模型。2 つの部に分け、それぞれエミュレータの記録で動かして、出てきたものを突き合わせる。今は検証のためのもので、FPGA の HDL（`hardware/`）ではない。ライセンスはルートの `LICENSE`（MIT）。

- Temporal RAM の部（DR-173）：§03 の 2 つの窓の解読と答えと、§04 の Temporal 子基板。エミュレータ（`emulator/crates/board/src/console.rs` の Temporal の窓と、`ports.rs` の `TemporalRam`）が出す、Temporal の窓の 68000 のバスサイクル、Data Fabric の port 6・7 のアクセス、VBLANK の変化の記録で動かす。
- ADPCM・本体 DAC・音声クロックの部（DR-174）：§05。窓の解読と答えは同じ `bwin`。エミュレータ（`adpcm.rs`、`audio.rs`、`ports.rs`）が出す、ADPCM の窓の 68000 のバスサイクル、PORT_RESET・AUDIO_N・RESET 命令、Fabric の port 5・2 の書込み、MSM5205 の V̄C̄K̄ の縁の記録で動かし、スロットごとの状態と拍を比べる。

| ファイル | 中身 |
|---|---|
| `bports_pal.v` | B 基板の PAL の module（BDC、BWQ、TA、TB、RMX、APS、ANB、ACT、HLF、DSQ、ACK）。`tools/bports/pal/bports.pal` から生成する（`py tools/bports/bports_logic.py --verilog`。手で直さない。古くないかは `--check` と `tools/bports` の試験） |
| `temporal.v` | つなぎ方。module `bwin`（B 基板の BDC・BWQ・RMX、74S260、74S138、74S03）と module `tboard`（Temporal 子基板の TA・TB、HM6264P-10×8、74LS163A×8、74S157×4、74S138、74S74、74S00、74LS688×2、74LS374×6、74LS283×4、74LS240×2、74LS244）。TTL とメモリは `../hostbus_hdl/ttl.v` |
| `audio.v` | つなぎ方。module `aboard`（B 基板の APS・ANB・ACT・HLF・DSQ・ACK、74S175、67401×6、74S169×4、74LS21、74LS298×4、74LS244×2、74LS253×4、74LS169×3、74LS273、74LS175） |
| `tb_temporal.v`・`tb_audio.v` | 記録を読み、68000、Data Fabric（TIM、OP、STB1、U56・IL、PRST、AUDIO_N の書込みの信号）、VBLANK・V̄C̄K̄・音声クロックの入力の代わりをして回し、出てきたものを比べる試験台。決めごとは頭の注 |
| `tb_audio_fpga.v` | 音声の部の記録で、FPGA の HDL（`hardware/fpga/common/adpcm_dac.v`・`msm5205.v`・`fifo64.v`・`audio_clk.v`）を 48 MHz の周期で回して比べる試験台（DR-243）。部品の模型ではなく、FPGA に入れるものそのもの。MSM5205 も FPGA の HDL が動かし、V̄C̄K̄ の縁を記録と比べる。外部のクロックの記録（`_ext`）は回せない |
| `tb_temporal_fpga.v` | Temporal の部の記録で、FPGA の HDL（`hardware/fpga/common/temporal_fpga.v`）を 48 MHz の周期で回して比べる試験台（DR-244）。68000 の待ちと読む値、Fabric の port 7 の読む値、スロットごとのポインタと旗、終わりの Temporal RAM を比べる。VBLANK は、FPGA の映像の出力段と同じ遅れ（2CLK の縁から 2 周期）で変える |
| `run.py` | 記録を作り、組み、回す。シミュレータの探し方は `../hostbus_hdl/run.py` を使う。`test_bports_hdl.py` はその試験（シミュレータがなければ飛ばす。PAL の式をわざと変えると食い違うことも確かめる） |

## 回し方

```
py tests/bports_hdl/run.py                 # 両方の部、記録 2 本ずつ（乱数の筋書き。どれも 3 フレーム）
py tests/bports_hdl/run.py --part audio    # 1 つの部だけ（temporal か audio。fpga は音声の部の記録で、temporal_fpga は
                                           # Temporal の部の記録で FPGA の HDL）
py tests/bports_hdl/run.py --quick         # 記録の長さを 4 分の 1 にする
py tests/bports_hdl/run.py --yosys         # Yosys でも読む（PAL の検査、つなぎ方のピンの検査）
py tests/bports_hdl/run.py --seed 7        # 68000 のストローブの遅れ、OPP0、PRST・WAUDN の始まりの乱数を変える
```

- 要るもの：cargo と、Icarus Verilog（`iverilog`・`vvp`）。PATH になければ、Windows では WSL の中のもの（`wsl -d <名前>`。名前は環境変数 `FC85_WSL_DISTRO`、既定は `Ubuntu`）。Yosys は任意。
- 記録は `emulator/target/bports-hdl/` に書く（試験 `bports_trace`・`audio_trace` を環境変数 `FC85_BPORTS_TRACE` を付けて回す。形式はそれぞれの頭の注）。リポジトリには入れない。
  - Temporal：筋書きごとに、Temporal の窓のバスサイクルと PORT_RESET・RESET 命令（`.bcpu`）、Fabric の port 6・7 のアクセスと終わりの状態（`.bfab`）、VBLANK の変化（`.bvbl`）、初めと終わりの Temporal RAM（`.tram0.hex`・`.tram.hex`）。
  - 音声：ADPCM の窓のバスサイクルと PORT_RESET・AUDIO_N・RESET 命令（`.acpu`）、Fabric の port 5・2 の書込み（`.afab`）、MSM5205 の発振と音声クロックの入力の周期と V̄C̄K̄ の縁（`.avck`）、スロットごとの状態と拍、終わりの N と FIFO の中身（`.ast`）。
- 筋書き（Temporal）は、Temporal RAM と Staging RAM を乱数で埋め、案B の画面を動かし（VBLANK のため）、Fabric のチャネル 0・1 で port 0 → 6、7 → 0、7 → 6 を続けながら、68000 の代わりに Temporal の窓を乱数で叩く（W・R の書込みは今のポインタの近く、CTRL の CLEAR・SYNC・RSYNC・HOLD・W1C、W・R・CTRL・DIST の読出し、DIST の書込み、窓の中の外れた番地とバイトのアクセス）。合間に PORT_RESET と RESET 命令を混ぜる。
- 筋書き（音声）は、Staging RAM を乱数で埋め、Fabric のチャネル 0 で port 0 → 5（ときどき少しずつ。FIFO が空になって UNDERRUN と置換が出るように）、チャネル 1 で port 0 → 2（FORMAT 2 と XOR で上位 byte も変える）を動かしながら、68000 の代わりに ADPCM の窓（CTRL・STATUS・DAC_CTRL・DAC_STATUS・DAC_DATA の読み書き、外れた番地とバイト）と AUDIO_N を乱数で叩く。合間に PORT_RESET と RESET 命令を混ぜる。2 本目は MSM5205 の XT と音声クロックの入力を外部のクロック（約 1.54 MHz と約 6.87 MHz）にする。
- 試験台は食い違いを 10 件まで出し（10 件を越えたらそこで終える）、最後に `RESULT PASS` か `RESULT FAIL` を出す。
- かかる時間（WSL の Icarus、並べて回す）：Temporal は全部で 30 秒ほど（3 フレームの記録 1 本は Fabric のアクセス 8 万 8 千、68000 のサイクル 3 千 2 百）、音声は 70 秒ほど（1 本はスロット 19 万、拍 8 万 5 千）。`--quick` はその半分ほど（どちらも cargo と組立てを含む）。

## 模型の決めごと

- 遅れは 0。Fabric の TIM（PH1・PH0・WPHN・SCLK）は試験台が出す（Temporal は 16 MHz の縁の 1 ns 後、音声はエミュレータの規則と同じ 15.01 ns 後）。時間の予算は bports.md §06 で別に確かめる。
- Fabric の port 6・7 のアクセスは、fabric.md の STB1・IL の時刻で出す（STB1 は B 品の TIBPAL16L8-15C。書込みの T6WN は q2＋30 から q0＋30、読出しの T7RN は q0＋57 から次の q0＋57。IL は次の q0 で取る）。OP の bit 0（OPP0）は、アクセスのないスロットでは乱数にする。port 5・2 の書込みも同じ STB1 の時刻（SI5・SID は q3＋30 から q0＋30 まで H、FD は q2＋20 から q0＋60。DR-175）。
- PORT_RESET の PRST は、書込みの信号の間（S4 の縁の 5〜135 ns 後から、q1(c+1) の 40 ns 後まで）Low にする。回路は q1(c)・q1(c+1) でも消すので（bports.md §09 の [V]）、筋書きは両方のチャネルが止まってから PORT_RESET を出す。そのため、TB が PORT_RESET を覚える CPW・CPR の役目（最後の消去を q1(c+2) にする）は、ここでは見えない（`tools/bports` の縁ごとの模型が見る）。音声の部では、port 5 は ADPCM の RESET の間、port 2 は DIRECT の間に出し、書込みの信号の間のスロットは比べない。
- VBLANK は記録の時刻（その HSYNC の始まり）に変える。エミュレータはスロットの終わりの縁の時刻までの変化をそのスロットのものとし、回路は SCLK で取るので、SCLK の縁（q0＋1 ns）の直前 1.5 ns の中の変化は SCLK の後にずらす（bports.md §09 の [P]）。
- Temporal の部では、ADPCM の窓（Y3N）は High のまま、RMX の ADPCM の側の入力は定数にした。音声の部では、Temporal の窓（Y4N）は High のまま、RMX の Temporal の側の入力は 1。
- HM6264 の電源投入の中身は、記録の初めの Temporal RAM を置く。
- 音声の部：
  - MSM5205 と HA17408 はつながない。V̄C̄K̄ は記録の時刻のピンのレベル（HD14050B は遅れのない線）、音声クロックの入力 ACLK はエミュレータと同じ時刻（core の k×周期）の縁。どちらも PH0↑（q1・q3＋15 ns）の 0.5 ns 以内に入った縁は、エミュレータの規則の側（PH0↑ ちょうどはその前に数える）へずらす（74S175 の準安定。bports.md §09 の [V]）。
  - 67401 は `../hostbus_hdl/ttl.v` の `mmi_67401`（資料の順：SI↑ で入口に取り、SI が H の間は留めて IR を L にし、SI↓ の後に送る。SO の立上りで先頭の語を渡し、立下りで次を出す）。`../fabric_hdl/ttl.v` の `ttl_67401`（簡略）とは別。通り抜けの時間と、H のままの SI・SO が後から効くこと（資料の図 4・図 9）は扱わない。
  - AUDIO_N の書込みの信号（WAUDN）は、S4 の縁の 5〜135 ns 後から、q0(c+2) の 1.5 ns 前まで Low にする（信号の終わりは q1(c+1) の後から q0(c+2) の前までのどこか。エミュレータは c＋2 の頭から効かせるので、いちばん後に置いた。その間に ACLK の縁があれば、その後にする）。
  - RESN と 68000 の RESET は 16 MHz の縁 −1 の後まで Low（ACLK の縁 k＝0 より前に解く）。ANB の N・O と 74LS298 は 0 から始める（bports.md §05 の [P]）。
  - スロット s の状態は q1(s+1) の 15 ns 後に比べる（エミュレータはスロット s の終わり）。SEC は RESET の間は比べない値（SEC かつ ARES でない）にする。拍は、ACLK の立上りで TERMN が L だったものを数え、スロットの終わりの累計と TRIGGER 3 を比べる。

## 突き合わせで分かったこと

- 部品の表を Verilog に起こしたところで、2 つの抜けが分かった（DR-173）：
  - TA の EQSN（一致。L で有効）を、CTRL の bit 4 の 74LS244（反転しない）に入れていた。`tools/bports` の模型は値を反転して読んでいたので、通っていた。TA の式を EQS（H で有効）に直した（式の数は同じ）。
  - B 基板の 74S03 の 1 つ目（AS の反転）は開放コレクタなので、出力の引上げが要る。部品表に引上げ（R1）を足した。
- 直した後は、組んだ最初からエミュレータと合った。食い違ったのは筋書きの側だけだった：チャネルを始めた直後（START はまだ効いていない）に PORT_RESET を出し、その間に始まった port 6・7 のアクセスで、回路の早い消去（q1(c)・q1(c+1)）がエミュレータと違った。止まるのを待つ前に少し進めるようにした。
- 音声の部（DR-174）は、回路を直さずに合った。食い違ったのは試験台と筋書きの側だった：UNDA（H で UNDERRUN）を L で有効と読んでいたことと、RESET 命令が S0 の縁から効くので、q1 で見る直前のスロットの CTRL がもう既定に戻っていたこと（そのスロットも比べないようにした）。
- FPGA の HDL（DR-243）は、最初から音声の記録と合った。時点の境をわざとずらした版は食い違いを出したが、STATUS の V̄C̄K̄（VS2）を取る縁だけは、ずらしても通った。筋書きに、V̄C̄K̄ の縁の近くで STATUS を読む場面がない（OI-148）。
- Temporal の FPGA の HDL（DR-244）は、最初の食い違いが試験台の側だった（VBLANK を効かせる縁の計算で、符号のない 64 bit の時刻と符号のある整数を混ぜ、全部の変化を最初に効かせていた）。直した後は 2 本の記録と全部合った。わざと変えた版 12 のうち 11 は食い違いを出した。CPU の W の書込みが消去に勝つ版だけは通った：筋書きに、W の書込みと消去（VBlank、CLEAR、PORT_RESET）が同じ q1 に重なる場面がない（OI-149）。
