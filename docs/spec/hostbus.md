# A 基板の CPU・メモリ部の回路（最終試作機）

v0.4（2026-12-01）。DR-151〜DR-155、DR-157。PAL の式は `tools/hostbus/pal/hostbus.pal`、確かめる道具は `tools/hostbus/hostbus_logic.py` と部品ごとの HDL の模型 `tests/hostbus_hdl`。

## 01　前提と範囲

- board.md §02 の「CPU・メモリ」のブロック（HD68000、Boot ROM、Main RAM と、解読・DRAM の制御・割込み・バスエラーのつなぎ）の回路を、ピンまで決める。Staging RAM の CPU の側（DTACK と、書込みに使う X のスロット）もここで決める。Staging RAM の番地の切替、読出しのラッチ、Fabric の側、文字 ROM と port 9 の調停は「Staging RAM・文字 ROM」のブロック（[staging.md](staging.md)。DR-155）で書く。
- 元にする決まり：仕様書 §05（アドレスマップ、待ち、バスエラー）、DR-024（Staging の時分割）、DR-026（ROM の待ち、Main RAM のリフレッシュ）、DR-028（割込み）、DR-052（バスの時間切れ、解読）、DR-079（ブリッジの時間切れ）、DR-081（リフレッシュの見張り）。
- 書き方は fabric.md §01 と同じ（PALASM。`/X` はピン X が Low になる条件、`:=` は登録出力）。信号の名前の N は Low が有効。
- 時刻：16 MHz の縁を e（62.5 ns ごと）で数える。68000 のクロック（CLK8）は 16 MHz の 2 分周で、立上りは偶数の縁、立下りは奇数の縁の t_div 後（t_div ≤ 9 ns。03）。バスサイクルの S0 の CPU クロックを at とし（e＝2at）、DTACK を認識する立下りを at＋2.5＋w（w は待ちの数）とする（fabric.md §07 と同じ）。
- PCB v1 の合格の条件（pcb.md §03）の 1（ピンまで決まった回路）と 3（時間の予算）にあたる。2（HDL の模型とエミュレータの一致）は 10 で確かめた（DR-153）。

## 02　構成

| 部分 | 部品 | 役目 |
|---|---|---|
| クロック・リセット | 74S74×2、74LS14、7407 | CLK8、入力基板への CLK8I、リセットの同期化（03） |
| 解読 | ADEC0（PAL20L8A）、ADEC1（PAL16L8A）、74LS138 | 領域と窓の選択（04） |
| サイクルの終わり | BCT（PAL16R8A）、74LS393、74LS30、74S11 | DTACK・VPA・BERR、Staging の X（05、08） |
| 割込み | 74LS148 | IPL（06） |
| Main RAM | MB8264A-10×16、DRC（PAL16R6A）、RFS（PAL16R8A）、74S153×4、74LS393、74LS163×3、遅延線、74S32 | CPU の RAS・CAS、リフレッシュ、見張り（07） |
| B 基板へのホストバス | 74LS245×2、74LS244×3 | 緩衝器。許可は入出力のブロックで決める [P] |
| 基板の中の緩衝 | 74S244×3 | 番地 A16–A1（LA）、R/W（WEB）・AS（ASVB）・HSYNC（HSB）・16 MHz（C16）を分けて配る（DR-203） |

- 68000 の出力（番地の IOL 3.2 mA、ストローブとデータの 5.3 mA、IOH 400 µA。台帳に値がなく [V]。`tools/schematic/io.toml`）と 16 MHz の発振器に載る負荷を、基板の点検（pcb.md §05 の 9）で数えて分けた（DR-202、DR-203）。A1–A16 は 74S244×2（LA）で基板の中の番地を受ける（Main RAM の 74S153、Staging・文字 ROM、映像とブリッジ、パレット）。B 基板・入力基板・拡張の端子へは入出力の部の 74LS244（BA・BASN）。デコードの PAL と入力の部の窓は 68000 の番地を直に見る。3 個目の 74S244（MB）は、Main RAM の WE（WEB）、ACRTC の AS（ASVB）、HSYNC（HSB）、16 MHz（C16OSC → C16）。
- データバスの引上げ：D15–D8 は 10 kΩ（RN4。ACIA の IOH 205 µA を、ほかの部品の漏れから助ける）、D7–D0 は 22 kΩ（RN7。68000 の IOH を助け、Boot ROM の IOL 2.1 mA に重くない値。前の 4.7 kΩ は ROM に重かった）。どちらも直流の助けだけで、文字 ROM を読むときの D7–D0 の $FF は 74LS244 が出す（staging.md §05）。値は部品の漏れの最大で数えた [V]（DR-203）。
- PAL は 5 個。BCT は CPU の立上り（CLK8）、DRC と RFS は 16 MHz で動く。DRC・RFS は CLK8 を入力に取り（基板では U97 で緩衝した CLK8B。03）、CLK8 が Low の縁（偶数の縁）を CPU の立上りとして使う。AS は偶数の縁でだけ見る（AS は立上りから t_div＋tCHSL（≤ 69 ns）で変わるので、次の奇数の縁では決まらない）。
- つなぎの部品（PAL・TTL・遅延線）は 24 個で、board.md §02 の見積り（TTL・PAL 約 26）に収まる。B 基板へのホストバスの緩衝器 5 個を足すと 29 個 [P]（DR-151。見張りを 74LS163×3 にして 1 個増えた。DR-154）。基板の中の緩衝の 74S244×3 で 32 個（DR-203）。

## 03　クロックとリセット

- 74S74 の 1 段目で 16 MHz を 2 分周し、Q を 68000 の CLK（CLK8）、/Q（/CLK8）を時間切れのカウンタに出す。CLK→Q は最大 9 ns [D TITTL81 PDF p.210]。分周は止めない（68000 はリセットの間もクロックが要る [V]）。2 段目は HSYNC の同期化の 1 段目（HS1。07。D は 74S244 で緩衝した HSB）。
- CLK8 の負荷を分ける（OI-134）：容量で遅れが増すと t_div が OI-092 の 15 ns を超える（全部を 1 本で駆動すると約 250 pF で 17.7 ns [P]）。基板では、U1A の CLK8 は 68000・BCT・3 個目の 74S244（MB）の 5 個目だけを駆動する。MB の 5 個目は CLK8 を緩衝して CLK8B にし、C16 で数える PAL（DRC・RFS・Staging の STC・CRA、ブリッジの ABR、映像の VPC。どれも CLK8 をデータとして取る）と B 基板（Fabric、音声の子基板）へ配る。U1B は D を /CLK8 にして U1A と同じに替わる CLK8I を作り、入力基板へ送る。DRC の HS1 は映像の HS1（U84 の 2 個目。video.md §08）を分け合う。HDL の模型は変えず、boards/a.toml の override で基板の結線を作る（ゼロ遅れの模型では同じ動き）。CLK8B は CLK8 より 74S244 の分（最大 9 ns）遅れ、データとして取る側は次の縁まで 19.5 ns の余裕がある（09）。CLK8I は配線の容量の分だけ CPU の CLK より遅れ、入力基板の行に効く（input.md §09）。
- 16 MHz：発振器の出力（C16OSC）を 74S244（U97）の 4 本で受けて配る（発振器の出力は TTL の数本向けで、直には載らない [V]。DR-203）。1 本目の C16 は A の西の列（ホストバスと Staging の 74S74・PAL・カウンタ 10 本）の数珠つなぎで、U10 のそばに 100 Ω＋100 pF の RC の終端。4 本目の C16AE は A の東の映像（ACRTC のブリッジ、VPC・VPR・CMP、74LS163、C16N を作る 74S04 の 8 本）で、終端なし（DR-222）。2 本目の C16T はケーブルの J2.43 から B の西（Fabric の TIM・HACK・P1A ほか）と Temporal・DSP 子基板、3 本目の C16E は J2.47 から B の東（B の窓、音声、DOC のブリッジ）へ（DR-219。1 本で 46 個に配ると、最も遠い受け手まで約 1.2 m で縁が段になる。LOG-78）。1 縁ごとに打ち合う VPC と 74LS163（CP・TK・CRCO）は同じ C16AE に置く（LOG-84）。発振器が駆動するのは 74S の入力 4 本。74S244 の遅れ（最大 9 ns）は 4 本に同じくかかる。同じ包みの出力どうしの差は資料にない [V]。クロックの入力に縁が届く時間（線の道と負荷つきの目安。`tools/schematic/lines.py`）は、1 本のときの 0.5〜10.3 ns が 0.5〜6.2 ns になった（A 0.5〜5.5（DR-222 の後は最大 5.3）、B 2.4〜5.6、Temporal 4.4〜6.2、DSP 6.0 ns）[P]。時間の予算（`tools/schematic/loadtime.py`）は C16 を基準の縁として数え、この差は前の 1 本のときと同じく数えていない（OI-126）。
- 電源投入のリセット：RC を 74LS14 で整え、7407（開放コレクタ）で 68000 の RESET と HALT を下げる（引上げ付き）。1 段目の出力を 74LS14 の 3 つの門で受け、2 個目の 74S74 の 2 つの /CLR に 1 つずつと、7407 の 2 つに分ける（74S74 の /CLR は 1 つ 6 mA で、74LS14 の 1 つの門の IOL 8 mA に 2 つは載らない。DR-203）。RESET 命令の RESET 端子は 74LS14 の残りで周辺に配る（DR-052 (3)）。7407 は 1981年の TI の本にあり、74LS07 は見当たらなかった [D TITTL81 PDF p.81]。
- 基板の論理のリセット（RESN）：電源投入のリセットを、2 個目の 74S74 の 2 段で /CLK8 の立上り（CPU の立下り、奇数の縁）に同期させてから解く。RESN は奇数の縁から 18 ns 以内に変わり、次の偶数の縁で PAL の tSU（25）を 19.5 ns の余裕で満たす（74LS74 では CLK→Q が最大 25 ns で、余裕が 3.5 ns になる）。解除の後の最初の 16 MHz の縁が CPU の立上りになり、Fabric の TIM（q3・X から q0 へ）と BCT の枠の位相（3 から 0 へ）がそろう [P]。RESN は TIM、BCT、DRC、RFS に配る。RESET 命令では変えない（Fabric と同じ。DR-052 (3)）。エミュレータは at＝0 を枠の頭とする。

## 04　番地の解読

ADEC0（PAL20L8A）は A23–A13、AS、FC1、FC0 から次を出す。

| 出力 | 条件 | AS で切るか |
|---|---|---|
| ROMN | 0x00（Boot ROM） | 切らない |
| CROMN | 0x01（文字 ROM） | 切らない |
| RAMN | 0x10〜0x11（Main RAM） | 切らない |
| STGN | 0x12（Staging RAM） | 切らない |
| CARTN | 0x40〜0x4F（カートリッジ） | 切らない |
| IOAN | 0x20〜0x27 で A15–A13＝0（I/O の窓） | 切る |
| PRGSN | 0x28 で A15–A13＝0（DSP のプログラムの窓） | 切る |
| IACKN | FC1・FC0＝1（割込みの応答。68000 は FC＝011 を出さない） | 切る |

- メモリの選択は番地だけで出し、AS を待たない（Boot ROM の /CE と DRC・BCT の入力を早くする）。周辺の窓は AS で切り、周辺が途中の番地で選ばれないようにする [P]。
- 74LS138：C・B・A＝A18・A17・A16、G1＝VCC、/G2A＝IOAN、/G2B＝A12。出力 0〜7 が ACRTC、DOC、DSP bridge、ADPCM bridge、Temporal、Data Fabric、入力、映像の窓（仕様書 §05）。窓の中の番地（A11 以下）とアクセスの幅は各ブロックが解読し、合えば DTACK（開放コレクタの IODTKN）か VPA（IOVPAN）を返す。合わなければ何も返さず、時間切れでバスエラーになる（DR-052 (2)）。
- ADEC1（PAL16L8A）：1 ウェイトの領域（W1N：Boot ROM、差してあるカートリッジ。CARTPN はカートリッジが接地するピン）、Boot ROM の /OE（ROEN：ROM∧AS∧読出し）、カートリッジの読出し（CRDN）、Staging RAM と文字 ROM の CPU の読出しのラッチの /OE（SOEN、CROEN：選択∧AS∧読出し）。文字 ROM の DTACK は port 9 との調停器 CRA が出す（staging.md §04・§05。DR-155）。
- Boot ROM とカートリッジへの書込みは DTACK を返して捨てる（W1N は R/W を見ない。DR-052 (2)）。カートリッジがなければ W1N が出ず、バスエラーになる。
- 確かめたこと：A23–A12、AS、FC の全部（ADEC1 は R/W と CARTPN も）で、選択が仕様書 §05 の領域と一致し、2 つ以上が同時に出ないこと。IACK の番地（A23–A4＝1）では応答の選択だけが出ること（`hostbus_logic.py`）。

## 05　バスサイクルの終わり（DTACK・VPA・BERR）

BCT（PAL16R8A、CLK8）の登録出力は CPU の立上りで変わり、68000 はその半クロック後の立下りで DTACK・BERR を認識する。

```
; BCT (PAL16R8A)
/F1 := F1*F0*RESN + /F1*/F0*RESN
/F0 := F0*RESN
/ASQN := /ASN
/DTKN := /ASN*/ASQN*/W1N
+ /ASN*/STGN*/F1*F0
+ /ASN*/STGN*RW*F1*/F0
+ /ASN*/C63N*/BRGN
+ /ASN*/DTKN
/BERRN := /ASN*/C63N*BRGN + /ASN*/BERRN
/XWN := /ASN*/STGN*/RW*/F1*F0 + /XWN*F1*/F0
```

- F1・F0 は枠（500 ns ＝ CPU の 4 クロック）の中の位置で、立上り R の前の値は (R−1) mod 4。0・1 が S のスロット、2・3 が X のスロット（DR-024）。RESN で 3 に戻す。
- ASQN は前の立上りの AS。1 ウェイトの領域は、AS を 2 つ続けて見た立上り（at＋3）で DTACK を出す。
- DTACK の集め：74S11 の 3 入力の AND で、SDTKN（BCT の DTKN と文字 ROM の調停器 CRA の DTKN を、Staging RAM・文字 ROM の部の 74S11 で合わせたもの。staging.md §05）、DRC の RASCN（Main RAM。07）、各ブロックの IODTKN（開放コレクタ、引上げ）をまとめる。VPA は 74S11 で IACKN と IOVPAN（ACIA の窓など）をまとめる。
- バスの時間切れ（DR-052）：74LS393 を AS が High の間クリアし、/CLK8 で CPU の立上りを数える（AS↓ の後の最初は at＋2）。74LS30 が 63 を解読し（C63N）、BCT が次の立上り（at＋65。64 個目）で BERR を登録する。68000 は at＋65.5 の立下りで認識し、サイクルは 67 クロックで終わる。74LS393 の繰り上がりは 7 bit で最大約 120 ns かかり（A→QD 60 ns×2 [D TITTL81 PDF p.752]）、bit 6 で直接 BERR を出すと 65.5 クロックの立下り（42.5 ns 後）に間に合わない。62 から 63 へは QA だけが変わる（20 ns）。
- ブリッジの時間切れ（DR-079）：ACRTC と DOC のブリッジが受けて待っているアクセス（BRGN。各ブロックの開放コレクタの線）なら、同じ立上りで BERR ではなく DTACK を出す。窓の番地だけでは決めない（窓の中の外れた番地とバイトのアクセスはバスエラー。エミュレータと同じ）。
- IACK のサイクルは常に VPA（オートベクタ）で、時間切れの対象でもある（DR-028 (3)）。

| アクセス | 待ち w（at mod 4 ＝ 0、1、2、3） | DTACK の出どころ |
|---|---|---|
| Boot ROM、カートリッジ | 1 | BCT（W1N） |
| 文字 ROM | 1（port 9 と取り合えば最大 7、STOP で切れた読出しを挟んで 11） | CRA（staging.md §04。DR-155） |
| Main RAM | 0（リフレッシュと重なれば最大 13。07） | DRC（RASCN） |
| Staging RAM の読出し | 0、0、2、1 | BCT（X の頭か中ほど。08） |
| Staging RAM の書込み | 0、3、2、1 | BCT（X の頭だけ。08。DR-152） |
| 窓のない番地、窓の中の外れた番地 | BERR（65.5 クロックで認識） | BCT（C63N） |
| ACRTC・DOC のブリッジの時間切れ | 63 | BCT（C63N∧BRGN） |
| IACK | 3＋d（E の位相。vpa_waits） | 74S11（IACKN） |

- 確かめたこと：上の表の各行を、at mod 4 の 4 通りと読み書きで、BCT・74LS393・74LS30 の模型で回して一致した（`hostbus_logic.py` の cycles）。

## 06　割込み

- 74LS148 で 7 本の要求を IPL2–IPL0 にする（EI は接地）。レベルは DR-028 (4)：6＝映像、5＝ACIA、4＝DOC、3＝Data Fabric と ADPCM bridge、2＝DSP bridge、1＝入力、7＝予約（引上げ）。各レベルの線は開放コレクタの OR（引上げ付き）で、レベル 3 は 2 つの出どころをまとめる [P]。レベル 1 は拡張の端子の IRQ も同じ線（DR-164、input.md §05）。
- 応答はすべてオートベクタ（IACKN → VPA。05）。

## 07　Main RAM

### 部品と番地

- 富士通 MB8264A-10（64K×1、100 ns）×16 [D FUJ84 PDF p.42–44]。4164-15 から HM4864A-12（VRAM と同じ品）に変え（DR-151）、さらにこれに変えた（DR-216）：RAS を CPU の立上りで出す同期の回路では、150 ns 品の余裕が t_div だけになる。120 ns 品でも、データバスの重さ（D3 で約 240 pF。入力基板の分を含む）で DRAM の出力が遅れ、CAS からの読出しの余裕が負になった（09）。ピンの並びは HM4864A と同じ JEDEC の並びで、1 番は空き。日立の 1985年の本の 64K の DRAM は -12 が最速 [D MEM8505 p.191]。
- 行は A9–A16、列は A1–A8（emulator.md §03。74S244 で緩衝した LA。02）。上位バイト（D15–D8）の 8 個は CASU、下位の 8 個は CASL。WE は R/W（74S244 で緩衝した WEB。16 個の WE は 1 本の 74S32 の門には重い。DR-203。前は 74S32）で、早い書込み（CAS より前に WE）にする。データは CPU のローカルのデータバスに直接つなぐ（DIN と DOUT を結ぶ）。
- 番地の切替は 74S153×4（2 系統の 4 入力の選択器）：S1＝RFBN、S0＝遅延線の 30 ns の口。RFBN が Low（リフレッシュ）ならリフレッシュの行、High なら S0 が High で行、Low で列。3 ステートの受け渡しがないので、リフレッシュとの切替で出力がぶつからない（DR-151）。

### CPU のアクセス

```
; DRC (PAL16R6A, 16 MHz)
/HS2 := /HS1
/RFQN := HS1*/HS2*RESN + WD7*WD10*WCLN*RESN
+ /RFQN*CLK8*RESN + /RFQN*/RASCN*RESN + /RFQN*/RFBN*RESN
/RASCN := /CLK8*/ASN*/RAMN*RFBN*RFQN + /RASCN*CLK8 + /RASCN*R2N
/R1N := /CLK8*/RASCN*R1N*R2N + /R1N*CLK8
/R2N := /CLK8*/RASCN*/R1N + /R2N*CLK8
/WCLN := HS1*/HS2 + WD7*WD10*WCLN + /RESN
```

- DRC は偶数の縁で AS∧RAM を見て、リフレッシュの要求（RFQN）も一続き（RFBN）もなければ CPU の RAS（RASCN）を始める。早くて S4 の立上り（at＋2）で、そのとき待ちは 0。RASCN はそのまま Main RAM の DTACK になる。
- RASCN は始めた縁から 6 周期（3 クロック）で戻す（R1N・R2N で数える）。AS の戻りは S7 の立下りから t_div＋tCLSH（≤ 79 ns）で、その次の偶数の縁で見えるかが決まらないので、AS を見て戻すと RAS の長さとリフレッシュの始まりが 1 クロックぶれる。3 クロックの後の縁では AS は必ず High で、続く CPU のサイクルの AS はまだ下がっていない。
- 遅延線（TTL の入出力、10 ns 刻みの多タップ [P][V]）に RASCN を入れ、30 ns の口で 74S153 を列に切り替え、70 ns の口（CASD）を 74S32 で UDS・LDS と OR して CASU・CASL にする。読出しでは UDS・LDS の戻りで CAS が上がり、DRAM はデータバスを離す。
- RAS（16 個に共通）は 74S11 で RASCN と RRASN（リフレッシュ）の AND（どちらかが Low で Low）。

### リフレッシュ

```
; RFS (PAL16R8A, 16 MHz)
/RFBN := /CLK8*/RFQN*RASCN*RFBN*RESN
+ /RFBN*/B4 + /RFBN*B3 + /RFBN*/B2 + /RFBN*/B1 + /RFBN*/B0
（B4–B0 は 0〜23 を数える 2 進のカウンタ。RRASN・RCKN の式は hostbus.pal）
```

- 要求：HSYNC を 74S74（HS1。基板では映像の U84 の 2 個目を分け合う。03）と DRC（HS2）で 2 段に同期させ、HS1∧¬HS2 の縁で RFQN を立てる。HSYNC の始まりの時刻 hs の後の最初の縁を e1 とすると、要求の縁は h＝e1＋1 で、h＋1 から見える。hs と縁が同じ時刻なら、その縁は取り込まない [P][V]。
- 見張り（DR-081、DR-154）：74LS163×3 の 12 bit の同期のカウンタで 16 MHz の立上り（DRC・RFS と同じ縁）を数え、bit 7 と bit 10（1152）を DRC が見る。桁上げは先見で、U10 の RCO を U11・U12 の ENP に、U11 の RCO を U12 の ENT に入れる。DRC は要求の縁（HSYNC か満了）で WCLN を 1 周期だけ Low にし、次の縁でカウンタを 0 にする（74LS163 の CLR は同期）。WCLN が Low の間は満了を見ない（0 になる前の満了の見え残りで、要求を 2 回立てない）。要求の縁 h の次の要求は h＋1154（72.125 µs）で、リセットの後の最初の要求は縁 1153 [P]。前は 74LS393×2 の非同期のカウンタで、bit 7 までの繰り上がり（最大約 120 ns）と PAL の tSU が 16 MHz の縁をまたぎ、満了の見える縁が部品の遅れで 1 つ前後した（基板ごとに変わる）。
- 一続き：要求があり、偶数の縁で RASCN が High（CPU の RAS が前の 2 周期休んでいる）なら、RFS が一続きを始める。CPU が同じ縁で Main RAM を使いたくても、要求が先（CPU の RAS は要求が下りるまで始めない）。CPU の Main RAM のサイクルが続いても、リフレッシュが飢えない。
- 一続きは 24 周期（B＝0〜23）。段 5r＋1〜5r＋3（r＝0〜4）で RAS を下げ（187.5 ns ≥ tRAS 100）、段 5r＋4〜5r＋5 で上げる（125 ns ≥ tRP 90）[D FUJ84 PDF p.43]。最初の RAS は始めの 1 周期後で、その間に 74S153 がリフレッシュの行に切り替わる。段 5r＋2 で RCKN を下げ、行のカウンタ（74LS393）を進める。番地の変化は次の行の RAS まで 4 周期ある。行のカウンタの bit 0–6 で 128 行を一巡する。
- CPU の待ち：一続きを始めた縁を b とすると、CPU の RAS は b から b＋24 の偶数の縁では始められず、b＋26 から始められる（最後の RAS の後の休みは 2 周期）。S4 の縁 d＝2(at＋2) が [b, b＋24] にあれば、待ちは (b＋26−d)／2（最大 13）。DR-026 の「最大約 13 クロック」と同じ。要求が見えていて一続きがまだ始まっていなければ（CPU の RAS の休みで遅れたとき）、CPU は始まって終わるまで待つ。見張りの要求のすぐ後に HSYNC の要求が来ると一続きが 2 つ続き、待ちは最大 26 になる。
- 一続きの始まり b は、要求の縁 h の後の最初の偶数の縁で、CPU の RAS が [b−2, b) に出ていない縁。CPU の RAS を縁 c で始めていれば、b は c＋8 以降になる。続けて要求が来たら（一続きの間に見張りか HSYNC）、前の一続きの後の偶数の縁 b＋26 で次を始める。まだ始めていない要求に重なった要求は 1 つにまとまる。
- エミュレータは、この規則（要求の縁、偶数の縁、CPU の RAS の休み、一続きの長さ）で待ちを決める（DR-152）。前は HSYNC の時刻から 12.5 クロックをそのまま待たせていた（DR-026 の模型）。

## 08　Staging RAM の CPU の側

- 枠の後半の X のスロット（at mod 4 ＝ 2、3）で、RAM の番地は CPU の番地になる（DR-024）。読出しは X の間 RAM の出力をラッチに通し、X の終わりで保つ [P]。
- 読出し：BCT は、AS を見た立上りが X の頭（F＝1）か中ほど（F＝2）なら DTACK を出す。S0 が at mod 4 ＝ 1 のとき、X の頭（S0 の 1 クロック後）では AS がまだ High だが、番地は X の頭から 7.5 ns 後に確定していて、X の間にデータが出る（DR-024 の計算）。待ちは 0、0、2、1。
- 書込み：UDS・LDS は S4（at＋2）の立上りから tCHSL 後に下がる。S0 が at mod 4 ＝ 1 なら S4 は X の中ほどで、X の終わりまで約 65 ns しかなく、HM6264-12 の書込みの幅（tWP）が取れない [V]。そこで書込みは X の頭で AS を見たときだけ受け、その X の間を書込みに使う（XWN。Staging RAM の WE はこの X の間のストローブで出す）。at mod 4 ＝ 1 の書込みは次の X まで待ち、待ちは 3 になる（DR-152）。読出しは変わらない。
- 書込みの WE の幅：at mod 4 ＝ 0 は X の頭から 69 ns 後のストローブから、ストローブが戻るまで（約 110 ns）。2・3 は X の頭から、ストローブが戻るまで（187 ns）[P][V]。WE と読出しのラッチの細部は Staging RAM・文字 ROM のブロックで決めた：WE は STC の CWEN（X の q1 から q3）と UDS・LDS の OR で、X の q1 の縁から q3 の縁まで（staging.md §03。DR-155）。

## 09　時間の予算

S0 の縁（e＝2at）からの時刻。t_div ≤ 9 ns。68000 の値は台帳 host-acrtc-interface.md §3 と HD68000.md（tCLAV 70、tCHSL 0〜60、tCLSH 70、tDICL 15、tASI 20）。PAL の A 品は tPD 25、tCO 15、tSU 25（fabric.md §03 と同じ）。

| 経路 | 使える時間 | 遅れ | 余裕 |
|---|---|---|---|
| 番地 → ADEC0 → BCT（at＋2 の CLK8、tSU） | 250＋t_div | 62.5＋t_div＋70＋25＋25＝182.5＋t_div | 67.5 |
| 番地 → ADEC0 → DRC（at＋2 の 16 MHz の縁） | 250 | 62.5＋9＋70＋25＋25＝191.5 | 58.5 |
| AS → DRC（at＋2 の縁） | 250 | 125＋9＋60＋25＝219 | 31 |
| AS → BCT（at＋2 の CLK8） | 250＋t_div | 125＋t_div＋60＋25 | 40 |
| BCT の DTKN → 74S11（Staging・文字 ROM の部。DR-155）→ 74S11 → 68000（立下り、tASI） | 62.5 | 15＋7.5＋7.5＋20＝50 | 12.5 |
| DRC の RASCN → 74S11 → 68000 | 62.5＋t_div | 42.5 | 20＋t_div |
| Main RAM の読出し（RAS から。R は RAS を始めた偶数の縁） | 187.5＋t_div−15（tDICL） | 15＋7.5＋100（tRAC）＝122.5 | 50＋t_div |
| Main RAM の読出し（CAS から） | 172.5＋t_div | 15＋70（遅延線）＋7（74S32）＋50（tCAC）＝142 | 30.5＋t_div |
| Main RAM の行の保持（tRAH 10 [D FUJ84 PDF p.43]） | RAS↓ から行が変わるまで：30（遅延線）＋74S153 の最小（0 とする）−7.5（74S11）＝22.5 | — | 12.5 |
| Main RAM の列のセットアップ（tASC 0 [D FUJ84 PDF p.43]） | RASCN↓ から CAS↓ まで 70（遅延線。74S32 の最小は 0 とする） | RASCN↓ から 30（遅延線）＋18（74S153 の選択 → Y [D TITTL81 PDF p.427]）＝48 | 22 |
| Main RAM の行の番地（tASR 0）：番地 → 74S244（LA）→ 74S153 → DRAM（RAS↓ は at＋2 の縁より後。DR-203） | 250 | 62.5＋9＋70＋9（74S244 [D TITTL85V2 p.3-821]）＋9（74S153 のデータ → Y）＝159.5 | 90.5 |
| Main RAM の WE（早い書込み、tWCS 0）：R/W → 74S244（WEB）→ DRAM（CAS↓ は at＋2 の縁＋70（遅延線）より後。DR-203） | 320 | 125＋9＋70（tCHRL）＋9＝213 | 107 |
| HM4864A-15 なら（参考） | 172.5＋t_div | 15＋7.5＋150＝172.5 | t_div |
| HM4864A-12 なら（参考。DR-216 の前） | 172.5＋t_div | CAS から 15＋70＋7＋60（tCAC）＝152 | 20.5＋t_div |
| C63N（at＋64 の /CLK8）→ BCT（at＋65、tSU） | 125 | 20（QA）＋20（74LS30 [V]）＋25＝65 | 60 |
| BCT の BERRN → 68000（tASI） | 62.5 | 15＋20 | 27.5 |
| Boot ROM（1 ウェイト、tACC・tCE 300 [D MEM8505 p.10]） | 562.5＋t_div−15 | 62.5＋t_div＋70＋25＋300＝457.5＋t_div | 90 |
| IACK → VPA → 68000 | 312.5＋t_div−20 | 125＋t_div＋60＋25＋7.5＝217.5＋t_div | 75 |
| DRC・RFS の間（16 MHz） | 62.5 | 15＋25 | 22.5 |
| CLK8B（縁＋t_div＋74S244）→ DRC・RFS・STC・CRA・ABR・VPC の CLK8 の入力（次の縁、tSU。03） | 62.5 | 9＋9＋25＝43 | 19.5 |
| RCKN → 74LS393 → 74S153 → 次のリフレッシュの RAS | 250 | 15＋120＋9（74S153 のデータ → Y） | 106 |
| RFBN → 74S153 → 最初のリフレッシュの RAS（tASR 0） | 62.5（RRASN は次の縁から） | 15＋18 | 29.5 |
| 見張り：U10・U11 の RCO → U11・U12 の ENP・ENT（74LS163 [D TITTL81 PDF p.455–456]） | 62.5 | 35（CLK→RCO）＋20（ENP・ENT の tSU） | 7.5 |
| 見張り：WD7・WD10 → DRC | 62.5 | 27（CLK→Q）＋25 | 10.5 |
| 見張り：DRC の WCLN → 74LS163 の CLR | 62.5 | 15＋20（CLR の tSU） | 27.5 |
| DTACK の戻り（tSHDAH ≤ 245）：AS↑ から RASCN↑ | 245 | 最大 187.5＋22.5 | 35 |

- 余裕の薄いところは、行の保持（7.5 ns）、見張りの桁上げ（7.5 ns）と、BCT の AS の保持（tCHSL の最小は 0 ns で、t_div の後に AS が変わる。PAL の保持時間 0 ns に頼る）[V]。見張りの桁上げが間に合わなくても、満了の縁が 16 周期ずれるだけで、リフレッシュの間隔（2 ms に 128 行）には十分の余りがある。

## 10　エミュレータとの関係と確かめ方

- エミュレータ（console.rs の `access`）の待ちは、ROM・カートリッジの 1、Staging の読出しの 0・0・2・1、バスの時間切れ（65.5 クロックで認識）、ブリッジの時間切れ（63）、VPA で、この回路と同じ。Staging の書込みと Main RAM のリフレッシュは、DR-152 で回路に合わせた（05、07、08）。文字 ROM は port 9 との調停で決まる（staging.md §07。DR-156）。
- `py tools/hostbus/hostbus_logic.py`：解読の全部、各領域の待ち（at mod 4 と読み書き）、Main RAM（乱数の HSYNC の間隔と位相、見張りの満了、CPU の Main RAM・ROM のサイクルと空き、AS の戻りの遅れを乱数で選ぶ）で、待ちが参照の算法 `RamArbiter`（エミュレータと同じ規則）と一致すること、RAS の長さ・休み・5 行・行のカウンタを確かめる。規則や式をわざと変えると食い違いが出ることも確かめた（`test_hostbus.py`）。
- 部品ごとの Verilog の模型（`tests/hostbus_hdl`。DR-153）：PAL の 5 個は `hostbus.pal` から生成し（`hostbus_logic.py --verilog`）、TTL・HM4864・遅延線は型番ごとの module で、11 の部品表のとおりにつなぐ。エミュレータの試験 `hostbus_trace` が、68000 のバスサイクル（S0、番地、幅、向き、FC、待ち・BERR・VPA、データ）と HSYNC の始まりの時刻を記録し、試験台が 68000 の時間（ストローブの遅れは乱数。AS の戻りが次の S0 の縁をまたぐものも含む）とブロックの答えを出して回す。サイクルの終わりの縁、解読、Main RAM の読んだ値、Staging の XWN、DRAM の時間（tRAS・tRP・tRAH・tASC、128 行の 2 ms。DR-216 で tCRP と読出しの tRCH を足した）を比べる。`py tests/hostbus_hdl/run.py` で、起動・ゲーム・乱数のサイクル（見張りだけ、HSYNC、HSYNC を遅くして一続きが 2 つ続くもの、表示を止めたもの、Fabric と Staging RAM・文字 ROM を取り合うもの）の 7 つの記録が全部一致した（結果は DR-153、DR-157）。Staging RAM・文字 ROM の部（staging.md §07）も同じ模型につなぎ、文字 ROM の DTACK は本物の CRA が出して、その部の 74S11 で BCT の DTKN と合わせて SDTKN にする（DR-157）。ADEC1 の SOEN・CROEN も比べる（DR-155）。
- 入出力の部（input.md）も同じ模型につないだ（DR-166）。B 基板へのホストバスの緩衝器のうち、データの 74LS245×2 と許可の BUF はそこに入れ、試験台が B 基板の側で値を出し入れする。ADEC0 の IOAN は BUF のために模型の外に出した。

## 11　部品表

| 部品 | 数 | 役目 |
|---|---|---|
| HD68000-8 | 1 | CPU |
| HN27256G-30 | 2 | Boot ROM（DR-026） |
| MB8264A-10 | 16 | Main RAM（DR-151、DR-216） |
| PAL20L8A | 1 | ADEC0 |
| PAL16L8A | 1 | ADEC1 |
| PAL16R8A | 2 | BCT、RFS |
| PAL16R6A | 1 | DRC |
| 74S74 | 2 | CLK8、HS1（基板では入力基板への CLK8I。03）、RESN の同期化（2 段） |
| 74LS14 | 1 | 電源投入のリセット、RESET の配り |
| 7407 | 1 | RESET・HALT（開放コレクタ） |
| 74LS138 | 1 | 窓の選択 |
| 74LS393 | 2 | 時間切れ、行のカウンタ |
| 74LS163 | 3 | 見張り（DR-154） |
| 74LS30 | 1 | 63 の解読 |
| 74S11 | 1 | DTACK・VPA の集め、RAS |
| 74LS148 | 1 | IPL |
| 74S153 | 4 | DRAM の番地の切替 |
| 74S32 | 1 | CASU・CASL |
| 遅延線 | 1 | MUX（30 ns）、CAS（70 ns）[P][V] |
| 74LS245・74LS244 | 2・3 | B 基板へのホストバス [P] |
| 74S244 | 3 | 基板の中の緩衝：LA16–LA1、WEB・ASVB・HSB・C16（DR-203） |
| 集合抵抗 | 2 | D15–D8 の 10 kΩ（RN4）、D7–D0 の 22 kΩ（RN7）（DR-203） |

## 12　未確定の点

課題台帳は OI-111。

- [V] 68000 の tCHSL の最小（0 ns）と PAL の保持時間。BCT と DRC は AS を CPU の立上りで見る。
- [V] 遅延線の型番と誤差。行の保持の余裕は 12.5 ns（DR-216 の前は 7.5）。
- [V] 74LS30 の遅れ（20 ns とした）と、74S153・74S32・PAL の最小の遅れ（0 とした）。
- [V] HSYNC と 16 MHz の縁が同じ時刻のときの扱い（取り込まないとした）。
- 文字 ROM の port 9 との調停は Staging RAM・文字 ROM のブロックで決めた（staging.md §04。DR-155、DR-156）。
- [P] B 基板へのホストバスの緩衝器の許可と向き、IODTKN・IOVPAN・BRGN の引上げと戻りの速さ（OI-092）は入出力のブロックで決める。2026-12-02：[input.md](input.md) §08 で決めた（DR-164。BUF の BDEN・BDIR、引上げは 1 kΩ）。戻りの速さは [V]。
