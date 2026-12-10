# B 基板のポートのつなぎの回路（最終試作機）

v0.2（2026-12-03）。DR-169、DR-170。PAL の式は `tools/bports/pal/bports.pal`、確かめる道具は `tools/bports/bports_logic.py`。

## 01　前提と範囲

- board.md §02 の「Temporal RAM」と「ADPCM・本体 DAC・音声クロック」のブロックのうち、デジタルのつなぎの回路を、ピンまで決める。68000 から見た 2 つの窓（ADPCM の窓 0x230000、Temporal の窓 0x240000）の解読と答え（03）、Temporal RAM（04。DR-169）、ADPCM・本体 DAC・音声クロック（05。DR-170）。MSM5205 の DA OUT と HA17408 から先のアナログの段（I/V 変換、LPF）は、仕様書 §10 と board.md のまま（DR-184 で、B の上の音声子基板に置き、B からは DAC の電流と DA OUT を 2×10 のヘッダで渡すとした。OI-125）。
- 元にする決まり：仕様書 §05（アドレスマップ）・§06（port 2・5）・§07（Temporal RAM）、DR-017（ポートのアダプタ、空・満杯、半分空き）、DR-018（音声クロック、TRIGGER 3・5）、DR-019（本体 DAC）、DR-031（Temporal RAM の部品）、DR-035（外部クロックのジャンパ）、DR-053（窓のレジスタ）、DR-067（印、HOLD、W1C、繰返し）、DR-096（STATUS の V̄C̄K̄）、台帳 [MSM5205.md](../parts/MSM5205.md)、67401 は [review-digital.md](../parts/review-digital.md) 付録 A.1。Fabric の側は [fabric.md](fabric.md)（TIM の位相、port 6・7 の STB1、PRST、U56 と IL）、窓の選択（74LS138 の出力 3 と 4）と DTACK の集め（IODTKN、74S11）は [hostbus.md](hostbus.md) §04、B 基板へのホストバスの緩衝器は [input.md](input.md) §08。
- 書き方は hostbus.md §01 と同じ（PALASM。`/X` はピン X が Low になる条件、`:=` は登録出力。信号の名前の N は Low が有効）。時刻は 16 MHz の縁（C16）で数え、スロットの縁を q0〜q3 とする（fabric.md §03。q0 と q2 が CLK8 の立上り）。TIM の位相 PH1・PH0 を PAL が縁で見る値は、q0 の縁で 3、q1 で 0、q2 で 1、q3 で 2（q0 の縁では WPHN が L）。68000 の S0 の縁を e0（＝2·at）、S0 を含むスロットを K とする。
- PCB v1 の合格の条件（pcb.md §03）の 1（ピンまで決まった回路）と 3（時間の予算）にあたる。エミュレータは同じ規則に合わせた（DR-169、DR-170。07）。2（HDL の模型とエミュレータの一致）は、03・04 が DR-173、05 が DR-174（07）。

## 02　構成

| 部分 | 部品 | 役目 | 基板 |
|---|---|---|---|
| 窓の解読 | BDC（PAL16L8A）、74S260 | 2 つの窓の正しい番地（VSELN）、読出しの許可（03） | B |
| 窓の答え | BWQ（PAL20R8A）、74S03、74S138 | DTACK（1 か 2 ウェイト）、書込みのストローブ 8 本（03） | B |
| 読出しの上位 8 bit | RMX（PAL16L8A） | 2 つの窓の状態の bit（03） | B |
| Temporal RAM | HM6264P-10×8、74LS163A×7、74S163、74S157×6、74S138×2、74S74 | 64 KiB、W・R のカウンタ、番地の切替、/CS（04） | Temporal 子基板 |
| 一致と印 | TA（PAL20R8A）、74LS688×2 | 進め、一致の判定、OVERRUN・UNDERRUN（04） | Temporal 子基板 |
| CTRL と消去 | TB（PAL20R8A）、74LS244 | SYNC・RSYNC・HOLD、ポインタの消去（PORT_RESET、CLEAR、VBlank）、CTRL の下位 8 bit の読出し（04） | Temporal 子基板 |
| 読出しの写し | 74LS374×6、74LS283×4、74LS240×2 | W・R・DIST（W−R）を SCLK で取る（04） | Temporal 子基板 |
| ADPCM | APS（PAL20R8A）、ANB（PAL20R8A）、ACT（PAL16R6A）、HLF（PAL16L8A）、74S175、HD14050B、74S169×2 | V̄C̄K̄ の同期化、取込みの順序、MSM5205 のニブル、CTRL、byte 数のカウンタ、半分空き（05） | B |
| 本体 DAC | DSQ（PAL20R8A）、74LS298×4、74S169×2、74LS244×2 | 拍の同期化（74S175 の残り 2 段）、取込み、DIRECT、語数のカウンタ、DAC_DATA の読出し（05） | B |
| 音声クロック | ACK（PAL20R4A）、74LS169×3、74LS273、74LS175 | AUDIO_N の値、N で割る分周器、TRIGGER 3、BTG（05） | B |
| ADPCM の窓の下位 8 bit | 74LS253×4 | CTRL、byte 数、DAC_CTRL、DAC の語数の読出し（05） | B |

- 部品は 75 個（B に 33：窓の解読と答え 6、ADPCM・本体 DAC・音声クロック 27。Temporal 子基板に 42。DR-213 の /CS の解読で 2 個増えた）。ほかに MSM5205、HA17408×2、4.7 kΩ の引上げ 7 本（05）。port 2・5 の 67401（6 個）と port 2 の U55 は Data Fabric の部品表（fabric.md §09）に数える。Temporal RAM の部は、board.md §02 の見積り（HM6264×8 とカウンタの TTL 約 5、計約 13）より 29 個多い。見積りになかったのは、68000 の読出しを Fabric のアクセスと競らせないための写し（74LS374×6）と DIST の減算（74LS283×4、74LS240×2）、一致の判定と印の PAL（TA）、消去と CTRL の PAL（TB）、番地の切替（74S157×4）と /CS の解読、CTRL の読出しの緩衝器。窓の解読と答えの 6 個は、「ADPCM・本体 DAC・音声クロック」の行のブリッジ（TTL 約 12）に含めて数え、DR-170 でその行と合わせて比べる。
- 「ADPCM・本体 DAC・音声クロック」の部は、見積り（ブリッジ・分周器・DAC の制御 TTL 約 12）より 21 個多い 33 個（窓の 6 を含む）になった（DR-170）。見積りになかったのは、窓の下位 8 bit の読出し（74LS253×4）と DAC_DATA の読出し（74LS244×2）、STATUS の数と半分空きのための外の語数のカウンタ（74S169×4。67401 は数を出さない）、V̄C̄K̄ と拍の同期化（74S175、HD14050B）、CPU の書いた語も通す DAC の入口のラッチ（74LS298×4）、AUDIO_N の値の 12 bit（74LS273、74LS175）、取込みの順序とニブルと CTRL の PAL。
- PAL は 11 個。BWQ・TA・TB・APS・ANB・ACT・DSQ は 16 MHz の縁ごとに、ACK は音声クロックの入力（ACLK）の縁ごとに動き、BDC・RMX・HLF は組合せ。
- Temporal RAM の部（40 個）は、B の上の Temporal 子基板に載せる [P][V]（DR-169）。B に載せると、4 層で約 +150 cm²（中央）になり、B は約 1,016 cm² から約 1,165 cm²（約 108%）になる。子基板は約 210×130 mm、4 層。B の上面の後ろ寄り、音声子基板の隣に差し、高さはほかの子基板と同じ（部品込みで約 25 mm。下の B の部品はソケット込みで約 9 mm 以下）。外して動かす構成は仕様にしない。B は Temporal RAM の見積り（4 層で約 110 cm²）が抜け、コネクタと取付けの穴（約 15 cm²）が加わって、中央で約 920 cm²（約 85%）になる。残りは DR-170 の ADPCM・本体 DAC・音声クロックの回路で使う。配置と大きさは pcb.md §05 の 7 で確かめる（OI-113）。
- DR-170 で見積りより 21 個増え（4 層で約 +117 cm²。DR-169 と同じく 1 個あたり約 5.6 cm²）、B は中央で約 1,037 cm²（約 96%）になる [P][V]。残りは約 43 cm²（約 7 個分）。B に載る残りのブロック（クロック・リセット・電源の分配）は見積りのまま。DSP と DOC の回路は子基板に載る（OI-113）。
- B と Temporal 子基板は、2.54 mm ピッチの 2 列のピンヘッダとソケット（2×30 ピン級）でつなぐ [P][V]。約 58 本：Fabric の側 約 18 本（SRAM のデータ 8、T6WN・T7RN、OPP0、C16・WPHN・SCLK・PH0、RST6N・RST7N、VBLANK）、68000 の側 約 27 本（BD15–BD0、TW・TR・TCTRL のストローブ、RTWN・RTRN・RTDN・RTCN、RSTN・RESN、RMX への OVRN・UNDN）、+5 V 約 4 本、GND 約 9 本。回路図で 2×30 のソケット 1 本（J1）に決めた [P]（DR-180）：信号 45 本、+5 V 5 本、GND 10 本。C16・SCLK の隣、Fabric の側と 68000 の側の間、BD の両端に GND を置く。

## 03　窓の解読と答え

### 解読（BDC）

- 入力：A 基板の 74LS138 の出力 3（Y3N、ADPCM の窓）と 4（Y4N、Temporal の窓）、74S260 の 2 つの NOR（Z1 ＝ A11–A7 がみな 0、Z2 ＝ A6・A5・A3 が 0）、A4・A2・A1、R/W、DOC 子基板の /PRES（DOC）、B 基板の AS（ASN）。
- 正しい番地（VSELN が L）：ADPCM の窓は 0x00 CTRL、0x02 STATUS と、DOC 子基板がなければ 0x10 DAC_CTRL、0x12 DAC_STATUS、0x14 DAC_DATA。Temporal の窓は 0x00 W、0x02 R、0x04 CTRL、0x06 DIST。ほかの番地（0x240020〜 の Capture RAM [O] を含む）は何も返さず、時間切れでバスエラーになる（DR-052）。語のアクセスかどうかは BWQ が UDS・LDS で見る（バイトのアクセスもバスエラー）。
- 読出しの許可：RTWN・RTRN・RTDN（W・R・DIST の 74LS374×2 ずつ）、RTCN（Temporal の CTRL。下位 8 bit の 74LS244 と RMX）、RAN（ADPCM の 0x00・0x02・0x10・0x12 の下位 8 bit。DR-170）、RDDN（DAC_DATA。DR-170）、RHN（上位 8 bit を RMX が出す読出し）。
- どの出力も ASN で切る [P]。Y3N・Y4N は AS が戻ってから ADEC0・74LS138・74LS244 の分（約 63 ns）遅れて戻るので、その間に次のサイクルの番地に変わると、解読がひげを出しうる。外れた番地の語のアクセス（バスエラーで終わる）の終わりでは BWQ の WQ が 0 なので、ひげが DS の残りと重なる縁で、余計な DTACK とストローブが出うる（検査の模型で見つけた。LOG-29）。68000 は AS・DS を戻してから番地を変える（AS・DS の戻りから番地の変化まで、M68 の tSHAI。値は台帳になく [V]）ので、B 基板の AS で切れば番地の変化は出力に出ない。

### 答え（BWQ）

- ASQ：AS を q2 の縁でだけ取り直す（q0 の縁では前の q2 の縁の値）。
- WQ：q0 の縁で、WQ が 0 で ASQ・VSEL・UDS・LDS がそろえば 1、WQ が 1 なら次の q0 の縁で 0。S0 が q2 なら S0 から 6 つ目の縁、q0 なら 8 つ目の縁で立つ。74S03 で AS と NAND して開放コレクタの IODTKN に出し（AS の反転も同じ 74S03 の 1 つで、開放コレクタなので出力を R1 で引き上げる [P]。DR-173）、68000 は次の立下り（q1）で DTACK を見る。待ちは S0 が q2 なら 1、q0 なら 2。68000 が読出しのデータを取るのは、どちらも q3(K+2) の後の立下り。正しいアクセスでは、サイクルの終わりの q0 の縁で WQ が 1 なので、DS が残っていても 2 度目は立たない。
- 書込みのストローブ：WPN は、語の書込み（Temporal の 0x06 を除く）を認めた q0 の縁から 1 周期 L で、74S138 の /G2A。WC2–WC0 は 74S138 の C・B・A（0 ACTRL、1 ASTAT、2 TW、3 TR、4 DCTRL、5 DSTAT、6 DDATA、7 TCTRL）。WC は毎縁 Y3N と A4・A2・A1 から取り直し、WPN の 1 つ前の縁で決まっている（同じ縁で替わると 74S138 がひげを出す）。ストローブは q0＋26 から q1＋26 まで出て、受ける側は q1(K+2) の縁で取る。Temporal の 0x06（DIST）の書込みは DTACK だけ返す。
- 式は `tools/bports/pal/bports.pal` の BDC・BWQ・RMX。

### 読出しの値

- Temporal の窓：W・R・DIST は 74LS374 が SCLK（q0＋15）ごとに取った写し（04）。CTRL の下位 8 bit は 74LS244（bit 1 SYNC、2 RSYNC、3 HOLD、4 一致（TA の EQS。74LS244 は反転しないので、EQS は H で有効 [P]。DR-173）、ほかは 0）、上位 8 bit は RMX（bit 8 OVERRUN、9 UNDERRUN、ほかは 0）。
- ADPCM の窓：上位 8 bit は RMX（0x02 は bit 8 UNDERRUN、9 半分空き、10 V̄C̄K̄ のレベル。0x12 は bit 8 UNDERRUN。0x00・0x10 は 0）。RMX の入力 UNDA・HALF・VCKS（74S175 の VS2）・UNDDN は 05 の回路から来る。下位 8 bit は 74LS253×4、DAC_DATA の 16 bit は 74LS244×2（05）。

## 04　Temporal RAM

### 部品と信号

- HM6264P-10×8（8K×8。64 KiB）。番地の下位 13 bit は 74S157×4（4 つ目は bit 12 だけ）で W と R を切り替えて全部の SRAM に入れる。上位 3 bit は W と R を別の 74S138 で解読し、74S157×2 で 8 個の /CS1 を選ぶ（SEL から /CS が 74S157 の 1 段。DR-213）。W の側の 74S138 は /G2A が HOLD で、HOLD の間は書込みの側の /CS を出さない。CS2 は VCC。/WE は Fabric の port 6 の書込みの信号（T6WN）、/OE は port 7 の読出しの信号（T7RN）。データは Fabric の U56 を通って IL（74LS377）へ（fabric.md）。
- W・R は 4 bit のカウンタ×4 ずつ（C16、同期の /CLR と /LOAD）。R の上位 4 bit は 74S163、ほかは 74LS163A（DR-213）。/LOAD は CPU のストローブ（TW・TR）、データは B 基板の BD、ENP は TA の IW・IR、ENT は前段の RCO。
- 74S74 の片方（SEL）：PH0 の立上り（q1＋15、q3＋15）で Fabric の OPP0（port 7 なら 1）を取り、Q を番地の 74S157 の S（1 で R の側）に、/Q を /CS の 74S157 の S（0 で R の側）にする（74S74 の IOL 20 mA に、S の 4 mA を 4 個と 2 個に分ける）。もう片方（VB1）は SCLK で VBLANK を取る。
- 74LS688×2 で W と R の一致（片方の出力を他方の /G へ）を EQN に出す。
- 74LS374×6：SCLK で W、R、DIST を取る。DIST は 74LS240×2 で R を反転し、74LS283×4 で W＋¬R＋1。68000 の読出しは写しを読むので、Fabric のアクセスとぶつからない。

### 縁の順

スロット a の Fabric のアクセスは、次の順に進む。

| 縁 | すること |
|---|---|
| q1(a) | SEL を替える（q1＋25.5）。番地と /CS は q1＋48 までに決まる（どちらもヘッダを含む。06） |
| q2(a)〜q0(a+1) | 書込みは /WE（q2＋30 から q0(a+1)＋30。STB1 は B 品。DR-175）、読出しは IL が q0(a+1) で取る |
| q0(a+1) | TA が T6WN・T7RN を IW・IR に取る |
| q1(a+1) | カウンタが進む。TA は IW・IR を CW・CR に移す |
| q0(a+2) | 一致の判定：CW と一致で OVERRUN、CR と一致で UNDERRUN を立てる。EQS（CTRL の bit 4）も q0 の縁ごとに取る |

- q1 の縁の重なり：ポインタの消去 ＞ CPU の W・R の書込み ＞ 進め。消去か CPU の CLEAR がある q1 の縁では、その前のアクセスの判定をしない（CW・CR を立てない）。
- 判定を q3 ではなく次の q0 の縁にしたのは、68000 が CTRL の印を取る q3 の後の立下りから、印が替わる時刻を離すため（q3 の縁で替えると、tCO の最小と t_div の差で取る値が決まらない）。
- CPU の書込み（ストローブは q1(m)、m＝K＋2）：W・R は同じ縁の進めより勝ち、その前のアクセスの判定（q0(m+1)）は新しい値で行う。CTRL の CLEAR は印を消し、前のアクセスの判定を取り消し、ポインタの消去を TA の PCLR で 1 スロット後の q1(m+1) にする（同じ縁で /CLR と /LOAD を同時に効かせないため）。W1C は q1(m) で印を消すが、前のアクセスの判定は q0(m+1) でまた立てうる。SYNC・RSYNC・HOLD は q1(m) で替わり、HOLD はアクセス m から効く。
- VBlank：74S74 が SCLK で VBLANK を取り（VB1）、TB が q0 の縁ごとに前の値（VB2）を持つ。立上りを見た q0 の縁で消去を出し、q1 で消える。SYNC なら W と R、RSYNC なら R だけ。VBlank がスロット j で立ち上がると（スロットの終わりのレベルで見る）、消去は q1(j+2)。スロット j の SCLK より前の立上りは回路では q1(j+1) だが、VBLANK は C16 と非同期なので、どちらになるかは決まらない [P]。
- PORT_RESET（Fabric の 0x100。PRST の RST6N・RST7N）：PRST は書込みの信号の間 L（DS から。fabric.md「CPU のバスサイクル」）。TB の CPW・CPR が q1〜q3 の縁で L を覚え、次の q0 の縁で消去を出す。書込みの信号は q1(c+1) の後から q0(c+2) の 1.5 ns 前までに戻るので、最後の消去は必ず q1(c+2)。その前の q1(c)・q1(c+1) でも消えうる。c+2 より前の消去は、PORT_RESET の書込みの間に Fabric が port 6・7 を使うときだけ見える [P][V]。
- 電源投入：PRST は RESN の間も RST6N・RST7N を L にするので、カウンタの電源投入時の値は消える。TA の OVR・UND は RESN で消す。SYNC・RSYNC・HOLD は 68000 の RESET（RSTN）で消す（RESET 命令でも消え、ポインタは消えない）。
- 68000 の読出し（取るのは q3(K+2)）：W・R・DIST は q1(K+1) の後の値（アクセス K の進めと、q1(K+1) の消去を含む）、印は q0(K+2) の判定の後、EQS は q0(K+2) の一致。
- 式は `tools/bports/pal/bports.pal` の TA・TB。

## 05　ADPCM・本体 DAC・音声クロック

### 部品と信号

ADPCM（port 5）：

- FIFO は 67401×2（64×8。fabric.md §08）。SI は Fabric の port 5 の書込みの信号（SI5。STB1 が q3＋30 から次の q0＋30 まで H。67401 は SI↑ で FD を取り、SI↓ の後に語を送る。DR-175）、SO は APS の SO5、MR は PRST の RST5N。2 個の IR・OR の AND は HLF で作る（IR5 は Fabric の RDY へ、OR5 は APS へ）。Q（D7–D0）は ANB へ。
- V̄C̄K̄ は HD14050B（CMOS の緩衝器）で受け、74S175 と Fabric の TRIGGER 5 の選択器（74LS151。fabric.md §06）に出す [P]。MSM5205 の CMOS の出力で 74S の入力を直に駆動しないため。
- 74S175（C は PH0。PH0↑ ＝ q1＋15・q3＋15）：VS1 ← V̄C̄K̄、VS2 ← VS1、BS1 ← BTG、BS2 ← BS1 の 2 段の同期化。/CLR は VCC。
- APS（PAL20R8A）：VS3（q3 の縁で VS2 を取り直す）、FD（V̄C̄K̄ の立上り）、SEC（byte の 2 つ目のニブル）、SO5、UNDA（UNDERRUN）、CEN5N・UD5（byte 数のカウンタの許可と向き）、ORQ（OR5 を q2 の縁で取ったもの）。
- ANB（PAL20R8A）：MSM5205 の D3–D0（N3–N0）と、byte のもう片方のニブル（O3–O0）。N3–N0 は 4.7 kΩ で引き上げる（MSM5205 の CMOS の入力に H を確かに渡すため [P]）。
- ACT（PAL16R6A）：CTRL の ARES（MSM5205 の RESET）、AS1・AS2（S1・S2）、LOWF、NOREP、HIRQ と、組合せの REPL（ORQ が 0 で NOREP が 0 のとき置換）。RESET・S1・S2 も 4.7 kΩ で引き上げ、4B は H に固定する。
- 74S169×2（C16）：byte 数のカウンタ。ENP と下の段の ENT は CEN5N、下の段の RCO を上の段の ENT へ、U/D は UD5、/LOAD は RST5N（D は GND。PRST が L の間は 16 MHz の縁ごとに 0 を読み込む）。下位 7 bit（Q6–Q0）を HLF と 74LS253 へ出す（Q7 は使わない）。
- HLF（PAL16L8A）：HALF（Q6–Q0 が 32 以下。RMX の BD9）、IR5・OR5、IRQ3N（HIRQ と HALF のときだけ L を出し、ほかは出力を切る。A 基板のレベル 3 の線に Data Fabric の割込みと並べる。hostbus.md §05）。

本体 DAC（port 2。DOC 子基板がないとき）：

- FIFO は 67401×4（64×16）。OR の AND は U55（74LS21。fabric.md §08）。SI は Fabric の port 2 の書込みの信号（SID。SI5 と同じ時刻）、SO は DSQ の SO2、MR は PRST の RST2N。
- 74LS298×4（16 bit）：入力の 1 語目は 67401 の Q、2 語目は B 基板のデータ BD15–BD0。WS は DIRECT、CLK は LDDN（立下りで取る）。Q は HA17408×2（上位 byte が L、下位 byte が R）と、74LS244×2（/G は BDC の RDDN）を通して BD へ。
- DSQ（PAL20R8A）：BS3（q0 の縁で BS2 を取り直す）、ORQD（OR2 を q0 のほかの縁で取ったもの）、LDDN、SO2、UNDDN（L で UNDERRUN）、DIRECT（DAC_CTRL の bit 0）、CEN2N・UD2。
- 74S169×2（C16）：語数のカウンタ。port 5 と同じつなぎで、CEN2N・UD2・RST2N。

音声クロック（TRIGGER 3）：

- 入力 ACLK は CLK8（8 MHz）か、ジャンパで外部のクロック（DR-035）。
- N のレジスタ：74LS273（N7–N0）と 74LS175（N11–N8）。C は Fabric の WAUDN の立上り（HDEC1。AUDIO_N の書込みの信号の終わり。fabric.md）、D は Fabric の ID11–ID0、/CLR は RESN。
- 74LS169×3（ACLK）：12 bit の下向きのカウンタ（U/D は L）。下の段の ENP・ENT は L、下の段の RCO を中の段の ENP・ENT と上の段の ENP へ、中の段の RCO を上の段の ENT へ。/LOAD は ACK の LOADN、D は N のレジスタ。値は TI の SN74LS169B のもの（ほかの会社の 74LS169 は [V]）。
- ACK（PAL20R4A）：TERMN（数が 1）、LOADN（TERMN か RESN）、H1、TRG3、BTG。TRG3 は Fabric の TRIGGER 3 と DSP 子基板の拍（DR-049）へ、BTG は 74S175 の BS1 へ。DOC 子基板があれば BTG を返さない。

68000 の窓（03 の BWQ のストローブと BDC の許可）：

- 書込み：符号 0 ACTRL → ACT の ACTN（BD5–BD0）、1 ASTAT → APS の ASTN（BD8 の W1C）、4 DCTRL → DSQ の DCN（BD0）、5 DSTAT → DSQ の DSN（BD8 の W1C）、6 DDATA → DSQ の DDN。受ける側は q1(K+2) の縁で取る（03）。
- 読出しの下位 8 bit は 74LS253×4（S1・S0 は A4・A1、/G は RAN）。

| 番地 | bit 7 | bit 6 | bit 5–0 |
|---|---|---|---|
| 0x00 CTRL | 0 | 0 | HIRQ、NOREP、LOWF、AS2、AS1、ARES |
| 0x02 STATUS | 0 | byte 数の Q6 | byte 数の Q5–Q0 |
| 0x10 DAC_CTRL | 0 | 0 | bit 0 だけ DIRECT、ほかは 0 |
| 0x12 DAC_STATUS | 0 | 語数の Q6 | 語数の Q5–Q0 |

- 0x14 DAC_DATA は 74LS298 の Q を 74LS244×2 で読む。上位 8 bit は RMX（03）。

### 縁の順

V̄C̄K̄ の立上りが (τ3(j−1), τ3(j)]（τ3 ＝ q3＋15、74S175 が V̄C̄K̄ を取る時刻のうち APS が見るもの）にあると、次の順に進む。V̄C̄K̄ の縁の間は 384 kHz の 24 クロック以上あくので、スロットに 1 つまで。

| 縁 | すること |
|---|---|
| τ3(j) | 74S175 が立上りを VS1 に取る（その前の τ3(j−1) では L） |
| q1(j+1)＋15 | VS2 ← VS1 |
| q2(j+1) | APS が OR5 を ORQ に取る（Fabric のアクセス j までの Shift In を含む） |
| q3(j+1) | APS が VS2・/VS3・/ARES で FD を立てる。VS3 ← VS2 |
| q0(j+2) | 取込み。SEC を返す。1 つ目のニブル（SEC が 0）なら、ORQ が 1 のとき SO5 を出し（q1 まで）、ANB が 67401 の Q を LOWF に従って N と O に分ける。ORQ が 0 なら UNDA を立て、REPL なら 0x08、NOREP なら Q を分ける。2 つ目なら N ← O。FD は落ちる |
| q1(j+2) | SO5 が落ち、67401 が次の byte を出す（OR は tORH の後）。74S169 が数える |

- NOREP（置換しない、Bend）で空のときの Q は、67401 が前に出した byte（SO の間も前の語を保つ）。EMPTY のテストピンを H にしたとき（OR の線が 0）は、取り出さずに先頭の byte を使い続ける。L にしたとき（OR の線が 1）は空でも SO5 を出し、67401 は前の語のまま。
- byte 数のカウンタは、Fabric の Shift In（SI5 を q0 の縁で H と見る）で上げ、SO5 で下げ、両方なら数えない。67401 の中を見ないので、テストピンを固定して出る、満杯の Shift In（捨てる）と空の Shift Out も数える。空の Shift Out では 0 から 127 に回り、半分空きが下がる。
- ARES（CTRL の RESET）の間は FD が立たず、SEC は 0。解除の後は 1 つ目のニブルから始める。PORT_RESET の bit 5（RST5N）でも SEC は 0。
- FD は 2 スロットに 1 回までなので、SO5 の後の OR の戻り（a_or）は次の取込みの前の q2 に間に合う。ORQ を q3 ではなく q2 の縁で取るのは、ORQ から ACT の REPL を通って ANB に着く道（65 ns）を 2 周期に収めるため（06。q3 の縁で取ると 1 周期の 62.5 ns を超える。LOG-30）。

本体 DAC の拍：ACK の BTG は拍ごとに返る。BTG を 74S175 が σ ＝ q1＋15 と q3＋15 で取り、DSQ は q0 の縁で、前の q0 の縁で取った値と比べる。

| 縁 | すること |
|---|---|
| σ(h) ＝ q1(h)＋15 | 74S175 が BTG を BS1 に取る |
| q3(h)＋15 | BS2 ← BS1 |
| q1(h)〜q3(h) | DSQ が OR2 を ORQD に取り直す（q0 の縁で使うのは q3(h) の値。Fabric のアクセス h−1 までの Shift In を含む） |
| q0(h+1) | 取込み：BS2 と BS3 が違えば、DIRECT でなく ORQD が 1 なら LDDN（74LS298 が 67401 の Q を取る）と SO2、ORQD が 0 なら UNDDN。BS3 ← BS2 |
| q1(h+1) | LDDN・SO2 が戻り、67401 が次の語を出す。74S169 が数える |

- 取り込むのは、(σ(h−1), σ(h)] の拍の数が奇数のとき。8 MHz の入力では、拍（ACLK の立上り）は q0 と q2 の後なので、q2(h−1) と q0(h) の拍がこの区間に入る。N＝1 は 2 拍ずつ打ち消して取り込まない [P]（Bend の領域。N＝1 の音は出ない）、N＝2 は毎スロット、N＝3 は 3 スロットに 2 回。
- CPU の DAC_DATA の書込みは、DIRECT のときだけ q1(K+2) の縁で LDDN を q2 まで出し、74LS298 が BD を取る（WS が DIRECT）。DIRECT でなければ DTACK だけ返す。
- DIRECT の間は拍で FIFO を読まない（UNDERRUN も立てない）。

音声クロック：

- 74LS169×3 は ACLK の立上りごとに 1 下げ、数が 1 の間（TERMN が L）に来る立上りで N のレジスタを読み込む。この立上りが拍で、周期は N クロック（N＝0 は 4096）。N のレジスタは拍で読むので、書いた N は次の拍から効く。
- TRG3 は拍の縁から 2 クロック H（H1 で 1 クロック延ばす）。N≦2 では H のまま。BTG は DOC 子基板がなければ拍ごとに返る。
- 電源投入（RESN）の間は N のレジスタが 0、LOADN が L（0 を読み込み続ける）、BTG が 0。RESN が戻ってから 4096 クロック目が最初の拍。

電源投入、RESET、PORT_RESET：

- RESN：PRST が L になり（04 と同じ）、67401 の MR と 74S169 の読込みで FIFO と数が 0。APS の UNDA、DSQ の UNDDN を消す。MSM5205 の D（ANB の N）と 74LS298 は、最初の取込みか DAC_DATA の書込みまで決まらない [P]。
- RSTN（68000 の RESET。電源投入と RESET 命令）：ACT を既定（ARES＝1、AS1＝1、ほかは 0）に、DSQ の DIRECT を 0 にする。UNDERRUN と FIFO は消さない。
- PORT_RESET：bit 5（RST5N）で port 5 の FIFO・byte 数・SEC、bit 2（RST2N）で port 2 の FIFO・語数を消す。PRST は書込みの信号の間 L（04）で、67401 の MR は非同期、74S169 は 16 MHz の縁ごとに 0 を読み込むので、最後の消去は q1(c+2) までに済む。それより前の、Fabric の Shift In と取込みとの重なりは 09。

68000 の窓の時点：書込みは q1(K+2) の縁で効く（03）。読出しは q3(K+2) の後の立下りで取り、74S169・ACT・DSQ は q1(K+2) の縁の後の値、VCKS（VS2）は τ3(K+1) の V̄C̄K̄、DAC_DATA は q1(K+2) までに取り込んだ語。

- 式は `tools/bports/pal/bports.pal` の APS・ANB・ACT・HLF・DSQ・ACK。

## 06　時間の予算

時刻は、窓の側は S2 か S4 の縁から、Temporal の側はスロットの縁から（ns）。68000 は hostbus.md §09 と同じ（t_div 9、tCHSL 60、tCLDO 70、tASI 20、tDICL 15、tSHDAH 245）。PAL の A 品は tPD 25、tCO 15、tSU 25（tCO の最小は 0）。Fabric の STB1（TIBPAL16L8-15C。DR-175）は 15、OPP は 42、W のアクセスの FD は OP から 110、Fabric の RDY は MCLK（q2＋tCO）で取る（fabric.md §03）。ADEC0 25、74LS138 の /G2A→Y 38、A と B の間の 74LS244 18・74LS245 12、コネクタと配線 3 [P]。TTL は TI の 1985 年の本の最大値（74S260 6 [D TITTL85V2 p.3-869]、74S03 7.5、74S11 7.5、74S74 9、74S138 12・許可 11、74S157 データ 7.5・選択 15、74LS163A CLK→Q 27・tSU 20、74S163 CLK→Q 15 [p.3-615]、74LS688 P→P＝Q 30・G 20、74LS374 CLK→Q 28・tSU 20・/OE 28、74LS283 A→C4 17・C0→C4 22・C0→Σ 24 [p.3-920]、74LS240 18 [p.3-819]）。HM6264P-10 は tAA・tACS 100、tOE 50、tWP 60、tWR 5、tAW 80 [D MEM8403 p.170]。引上げの立上りは 1 kΩ で 35 [P]。B と Temporal 子基板の間のヘッダと配線は片道 1.5 [P] とし、渡る回数だけ足した（受ける側のクロックも同じく遅れる分は差し引かない）。05 の部品も同じ本の最大値（74S175 CLK→Q 17・tSU 5、74S169 CLK→Q 15・ENT→RCO 25・U/D→RCO 22・tSU ENP/ENT 14・U/D 20、74LS169（SN74LS169B）CLK→Q 25・CLK→RCO 40・ENT→RCO 25・tSU ENP/ENT 30・LOAD 35、74LS253 データ→Y 25・/G→Y 28・S→Y 45、74LS298 CLK→Q 32・tSU データ 15・WS 25、74LS21 15、74LS32 22 [D TITTL85V2]）。67401 は商用の C67401 の値で、SO↓ → OR↑（tORH）60、SO↓ → 次の語（tODS）55、SI↓ → IR↑（tIRH）45、tIDS 0 [D MMI85 p.7-19]（DR-174 までは軍用の欄の tORH 70 を使っていた。review-digital.md 付録 A.1）。`py tools/bports/bports_logic.py --budget` で同じ値を出す。

| 記号 | 経路 | 使える時間 | 遅れ | 余裕 |
|---|---|---|---|---|
| w_asq | AS（S2＋t_div＋tCHSL）→ 74LS244 → BWQ の ASQ（S2 から 2 つ目の縁、tSU） | 125.0 | 115.0 | 10.0 |
| w_vsel | VSEL：AS → ADEC0 → 74LS138 → 74LS244 → BDC → BWQ（S2 から 4 つ目の縁、tSU） | 250.0 | 203.0 | 47.0 |
| w_wc | WC：AS → … → Y3N → BWQ（WPN の 1 つ前の縁 ＝ S2 から 3 つ目、tSU） | 187.5 | 178.0 | 9.5 |
| w_ds | 書込みの UDS・LDS（S4＋t_div＋tCHSL）→ 74LS244 → BWQ（S4 から 2 つ目の縁、tSU） | 125.0 | 115.0 | 10.0 |
| w_dtack | DTACK：WQ（q0＋tCO）→ 74S03 → IODTKN → 74S11 → 68000（q1 の立下り。t_div は 0 とする、tASI） | 42.5 | 33.0 | 9.5 |
| w_release | DTACK の戻り：AS↑ → 74S03（AS の反転）→ 74S03 → 引上げ（tSHDAH） | 245.0 | 53.0 | 192.0 |
| w_ash | AS の反転：AS↓（S2＋t_div＋tCHSL）→ 74LS244 → 74S03 → 引上げ（R1）。WQ の立上り（早くて S2 から 4 つ目の縁、tCO の最小 0）より前（DR-173） | 250.0 | 132.5 | 117.5 |
| w_next | WQ は次の q0 の縁で落ちる（＋tCO）→ 74S03。次のサイクルの AS（S2 の縁、tCHSL の最小 0）より前 | 125.0 | 22.5 | 102.5 |
| w_strobe | ストローブ：WPN（q0＋tCO）→ 74S138（/G2A → Y）→ ヘッダ → 74LS163A の /LOAD・TA・TB（q1、tSU） | 62.5 | 52.5 | 10.0 |
| w_data | 書込みのデータ：D（S3 の立下り＋t_div＋tCLDO）→ 74LS245 → ヘッダ → 74LS163A・TA・TB（ストローブの q1、tSU） | 250.0 | 120.5 | 129.5 |
| r_snap | CPU の読出し：SCLK → ヘッダ → 74LS374（q0＋tCO → Q）→ ヘッダ → 74LS245 → 68000（q3 の立下り、tDICL） | 172.5 | 61.0 | 111.5 |
| r_oe | CPU の読出し：Y4N → BDC（RTWN など）→ ヘッダ → 74LS374 の /OE・74LS244 の /G → ヘッダ → 74LS245 → 68000（S2 から 7 縁、tDICL） | 422.5 | 226.0 | 196.5 |
| r_flags | CTRL の印：C16 → ヘッダ → OVR・UND・EQS（q0＋tCO）→ ヘッダ → RMX、74LS244 → ヘッダ → 74LS245 → 68000（q3 の立下り、tDICL） | 172.5 | 58.0 | 114.5 |
| t_iw | IW・IR（q0＋tCO）→ 74LS163A の ENP（q1、tSU） | 62.5 | 35.0 | 27.5 |
| t_clr | CLRWN・CLRRN（q0＋tCO）→ 74LS163A の /CLR（q1、tSU）、TA（q1、tSU） | 62.5 | 40.0 | 22.5 |
| t_eq | ポインタ（q1＋tCO）→ 74LS688 → 74LS688 の /G → TA（次の q0 の縁、tSU） | 187.5 | 102.0 | 85.5 |
| t_dist | R（q1＋tCO）→ 74LS240 → 74LS283×4（A→C4、C0→C4×2、C0→Σ）→ 74LS374（SCLK↑、tCO の最小 0、tSU） | 187.5 | 150.0 | 37.5 |
| t_rd_sel | port 7：SEL（PH0↑ ＝ q1＋tCO）→ ヘッダ → 74S74 の /Q → 74S157 の S → /CS → HM6264P-10（tACS）→ ヘッダ → U56 → IL（q0、tSU） | 187.5 | 174.0 | 13.5 |
| t_rd_addr | port 7：SEL（PH0↑ ＝ q1＋tCO）→ ヘッダ → 74S74 → 74S157 の S → 番地 → HM6264P-10（tAA）→ ヘッダ → U56 → IL（q0、tSU） | 187.5 | 174.0 | 13.5 |
| t_rd_inc | port 7：C16 → ヘッダ → R の上位の進め（74S163。q1＋tCO）→ 74S138 → 74S157 → HM6264P-10（tACS）→ ヘッダ → U56 → IL（q0、tSU） | 187.5 | 169.5 | 18.0 |
| t_rd_inc_a | port 7：C16 → ヘッダ → R の下位の進め（74LS163A。q1＋tCO）→ 74S157 → 番地 → HM6264P-10（tAA）→ ヘッダ → U56 → IL（q0、tSU） | 187.5 | 169.5 | 18.0 |
| t_rd_oe | port 7：T7RN（q0＋OPP＋STB）→ ヘッダ → HM6264P-10（tOE）→ ヘッダ → U56 → IL（次の q0、tSU） | 250.0 | 142.0 | 108.0 |
| t_wr_cs | port 6：SEL（q1＋tCO＋ヘッダ＋74S74）→ 74S157 の S、W（q1＋ヘッダ＋tCO）→ 74S138 → 74S157 → CS が /WE↓（q2、最小）より前 | 62.5 | 48.0 | 14.5 |
| t_wr_aw | port 6：番地と /CS の決まり（上の行）から /WE↑（次の q0、最小 0）まで tAW | 187.5 | 128.0 | 59.5 |
| t_wr_wp | port 6：/WE の幅（q2＋TIM＋STB の最大 〜 次の q0＋0）≧ tWP | 125.0 | 90.0 | 35.0 |
| t_wr_rec | port 6：/WE↑（次の q0＋TIM＋STB の最大＋ヘッダ）から番地の変化（q1、最小 0）まで tWR | 62.5 | 36.5 | 26.0 |
| t_hold | HOLD（q1＋tCO）→ 74S138（W の側）の /G2A → 74S157 → CS が /WE↓（q2）より前 | 62.5 | 33.5 | 29.0 |
| s_vs2 | V̄C̄K̄・BTG の同期化：PH0↑（q1・q3＋tCO）→ 74S175 の VS2 → APS（2 つ後の縁、tSU） | 125.0 | 57.0 | 68.0 |
| s_bs2 | PH0↑（q3＋tCO）→ 74S175 の BS2 → DSQ（次の q0、tSU） | 62.5 | 57.0 | 5.5 |
| s_btg | BTG：CLK8（q0・q2＋t_div）→ A の 74S244（CLK8B）→ ケーブル → ACK（tCO）→ 74S175 の BS1（PH0↑ ≧ q1、tSU） | 62.5 | 41.0 | 21.5 |
| s_si | Fabric の Shift In（STB1：q3＋tCO＋STB）→ APS の SI5・DSQ の SID（次の q0、tSU） | 62.5 | 55.0 | 7.5 |
| p_ids | Fabric の書込み：FD（OP ＝ q0＋42 から ANX まで 110）が SI5・SID↑（q3＋tCO＋STB の最小 0）より前（tIDS 0） | 187.5 | 152.0 | 35.5 |
| p_ir5 | Fabric の Shift In の終わり：SI5↓（q0＋tCO＋STB）→ 67401 の IR↑（tIRH）→ HLF の IR5 → Fabric の RDY（次の MCLK ＝ q2＋tCO、tSU） | 125.0 | 110.0 | 15.0 |
| p_ir2 | SID↓（q0＋tCO＋STB）→ 67401 の IR↑（tIRH）→ U55（74LS21）→ Fabric の RDY2（次の MCLK、tSU）。DOC 子基板があると本体 DAC の FIFO は書かれず IR が 1 なので、DOC との OR（74LS32）は DR-182 で省いた | 125.0 | 100.0 | 25.0 |
| a_repl | ORQ（q2＋tCO）→ ACT の REPL → ANB（次の q0、tSU） | 125.0 | 65.0 | 60.0 |
| a_or | SO5↓（q1＋tCO）→ 67401 の OR（tORH）→ HLF → APS の ORQ（次の取込みの前の q2 ＝ 早くて次のスロットの q2、tSU） | 312.5 | 125.0 | 187.5 |
| d_or | SO2↓（q1＋tCO）→ 67401 の OR（tORH）→ U55（74LS21）→ DSQ の ORQD（q3、tSU）。毎スロットの取込みに要る | 125.0 | 115.0 | 10.0 |
| c_en | CEN5N・CEN2N（q0＋tCO）→ 74S169 の ENT → RCO → 上の 74S169 の ENT（q1、tSU） | 62.5 | 54.0 | 8.5 |
| c_ud | UD5・UD2（q0＋tCO）→ 74S169 の U/D → RCO → 上の 74S169 の ENT（q1、tSU） | 62.5 | 51.0 | 11.5 |
| r_cnt | CPU の読出し：74S169・ACT・DSQ（q1＋tCO）→ 74LS253 → 74LS245 → 68000（q3 の立下り、tDICL） | 110.0 | 55.0 | 55.0 |
| r_half | CPU の読出し：74S169（q1＋tCO）→ HLF の HALF → RMX → 74LS245 → 68000（q3 の立下り、tDICL） | 110.0 | 80.0 | 30.0 |
| r_vck | CPU の読出し：PH0↑（q1＋tCO）→ 74S175 の VS2 → RMX → 74LS245 → 68000（q3 の立下り、tDICL） | 110.0 | 72.0 | 38.0 |
| r_a_oe | CPU の読出し：Y3N → BDC（RAN・RDDN）→ 74LS253・74LS244 の許可 → 74LS245 → 68000（S2 から 7 縁、tDICL） | 422.5 | 223.0 | 199.5 |
| r_a_sel | CPU の読出し：番地 A4・A1（AS より前）→ 74LS244 → 74LS253 の S → 74LS245 → 68000（S2 から 7 縁、tDICL） | 422.5 | 150.0 | 272.5 |
| r_dac | CPU の DAC_DATA の読出し：取込み（LDDN↓ ＝ q0＋tCO）→ 74LS298 → 74LS244 → 74LS245 → 68000（q3 の立下り、tDICL） | 172.5 | 80.0 | 92.5 |
| d_word | SO2↓（q1＋tCO）→ 67401 の次の語（tODS）→ 74LS298（次の LDDN↓ ＝ q0＋0、tSU） | 187.5 | 85.0 | 102.5 |
| d_ws | DIRECT（q1＋tCO）→ 74LS298 の WS（次の LDDN↓ ＝ q0＋0、tSU） | 187.5 | 40.0 | 147.5 |
| d_cpu | CPU の DAC_DATA の書込み：D（S3 の立下り＋t_div＋tCLDO）→ 74LS245 → 74LS298（LDDN↓ ＝ q1＋0、tSU） | 250.0 | 109.0 | 141.0 |
| k_load | ACK（8 MHz）：74LS169（ACLK＋tCO）→ LOADN → 74LS169 の /LOAD（次の ACLK、tSU） | 125.0 | 85.0 | 40.0 |
| k_term | ACK（8 MHz）：74LS169 → TERMN → 帰還 → H1・TRG3・BTG（次の ACLK、tSU） | 125.0 | 75.0 | 50.0 |
| k_rco | ACK（8 MHz）：下の 74LS169 の RCO（ACLK＋CLK→RCO）→ 中の ENP・ENT、上の ENP（次の ACLK、tSU） | 125.0 | 70.0 | 55.0 |
| k_rco2 | ACK（8 MHz）：下の RCO（ACLK＋CLK→RCO）→ 中の ENT → RCO → 上の 74LS169 の ENT（次の ACLK、tSU） | 125.0 | 95.0 | 30.0 |

- 余裕の薄いところは、書込みの番地の保持（6.0）、WC（9.5）、DTACK（9.5）。port 7 の読出しは HM6264P-12（tACS 120）では間に合わない（−18.5）ので、Temporal RAM を HM6264P-10 にした（DR-155 の Staging RAM と同じ品。LOG-29）。
- port 7 の読出しは、前は SEL → 74S157 → 74S138 → /CS の道が 1.5 ns、R の進めの道が 6.0 ns で、負荷の容量の遅れを足すと −9.7・−3.9 ns だった（OI-139）。DR-213 で W と R の上位 3 bit を別の 74S138 で解読し、74S157×2 で /CS を選ぶ（SEL から /CS が 74S157 の 1 段。74S00 は要らなくなり、部品は 2 個増える）。R の上位 4 bit を 74S163 にする（CLK→Q 27 → 15）。/CS の道は番地の道（t_rd_addr、t_rd_inc_a）と同じ長さになった。容量の遅れを足した余裕は `tools/schematic/loadtime.py` で見る。
- 05 の余裕の薄いところは、BS2 の道（5.5）、SI を APS・DSQ が見る道（s_si、7.5）、カウンタの許可（8.5）、本体 DAC の d_or（10。DR-174 までは tORH を軍用の 70 で数えて 0）。Fabric の port 2 の書込みの後の IR（p_ir2）は 3 ns だったが、RDY2 の 74LS32（DOC ∨）を DR-182 で省いて 25 ns になった（DOC 子基板があると本体 DAC の FIFO は書かれず空で IR が 1 なので、IR をそのまま RDY2 にする）[P]。p_ir2 が足りなければ、Fabric は port 2 の準備を 1 スロット遅れて見る（書込みの速さが落ちるだけで、語は失わない）。d_or は続くスロットで取り込むとき（8 MHz の入力で N＝2・3。標本化が 2.7〜4 MHz の Bend の領域）だけ要り、N≧4 では 1 スロット余分にあく。足りなければ ORQD が 0 になり、その取込みは UNDERRUN で前の語を保つ。ORQ を q3 の縁で取ると a_repl が 1 周期になって 2.5 ns 足りないので、q2 の縁で取る（LOG-30）。
- ACK の道は ACLK の 1 周期に入る必要がある。いちばん長い k_rco2（95 ns）から、外部クロックの上限は約 10.5 MHz [P][V]（DR-035 のジャンパで、これより速いクロックでは分周が狂う）。

## 07　エミュレータとの関係と確かめ方

- エミュレータ（console.rs、ports.rs）は 03・04 の規則に合わせた（DR-169）：
  - ADPCM の窓と Temporal の窓の正しい語のアクセスは、S0 が q2（at が奇数）なら 1 ウェイト、q0 なら 2（前は 0）。
  - Temporal の窓の書込みは、スロット K+1 の終わりまで進めてから q1(K+2) の縁のものとして効かせる。読出しは、スロット K の終わりまで進め、K+1 の頭で効く PORT_RESET（`Fabric::port_reset_due`）を足して見る。
  - `TemporalRam` はアクセスのスロットで進めと判定をまとめてするので、最後のアクセスと判定の前の印（`last`）を覚え、次のスロットの q1 の縁の出来事（消去、W・R・CTRL の書込み）で取り消すかやり直す。VBlank の消去は立ち上がったスロットの 2 つ後の頭で、SYNC・RSYNC はそのときの値で決める。CPU の CLEAR のポインタの消去は 1 スロット後。待っている消去がある間は、スロットをまとめて進めない。
- 05 の規則にも合わせた（DR-170。adpcm.rs、audio.rs、fifo.rs、ports.rs、console.rs）：
  - エミュレータのスロット s の頭の取込み（`run_slot(s)` の中、Fabric のアクセス s の前）は、回路の q0(s+1) の縁にあたる。アクセス s の Shift In はその後、68000 の書込み（S0 のスロットを K として q1(K+2)）は `run_slot(K+2)` の前。
  - ADPCM：V̄C̄K̄ の立上りが (τ3(j−1), τ3(j)] にあれば、スロット j+1 の頭で置く（`adpcm::rise_head`、`TAU3`）。1 つ目のニブルで byte を取り出し、もう片方を ANB の O として覚える。置換しないときは `Fifo::peek`（Q）を使う。
  - 本体 DAC：音声クロックを σ(s)（`DAC_SIGMA`）で 2 つに分けて進め（`AudioClock::run_split`）、(σ(s−1), σ(s)] の拍の数が奇数ならスロット s の頭で取り込む。スロット s の σ の後の拍の偶奇は `dac_carry` で次のスロットに渡す（持ち越しがある間は、スロットをまとめて進めない）。
  - `Fifo` は外の語数のカウンタ（7 bit。`count`）を持ち、STATUS・DAC_STATUS の bit 6–0 と半分空きはこれを使う。カウンタが 0 から下へ回りうる（EMPTY のテストピンを L）間は、割込みが変わらない区間（`ipl_stable_until`）として扱わない。
  - ADPCM の窓の書込みはスロット K+1 の終わりまで進めてから効かせ、読出しはスロット K+1 の終わりの値。STATUS の bit 10 は τ3(K+1) の V̄C̄K̄（`vck_at_time`）。PORT_RESET の書込みの後の読出しは、スロット K+1 までに消去を含むので、Temporal の窓のような `port_reset_due` は足さない。
- 回路とエミュレータの違い：PORT_RESET の書込みの間の、q1(c+2) より前の消去（04）。VBlank の立上りが SCLK の前か後か（04）。ADPCM・本体 DAC では、74S175 の取りの窓（約 10 ns）にかかる V̄C̄K̄・BTG の縁（回路ではどちらのスロットになるか決まらない）、HD14050B の遅れ（エミュレータは V̄C̄K̄ のピンの時刻で決める）、67401 の通り抜けの時間（エミュレータは次のスロットから読める）、PORT_RESET の書込みの間の消去と Fabric の Shift In・取込みとの重なり（09）。
- 結果：全体の指紋（`fingerprint`、240 フレーム×3）は 5270094602bfd11c から 1fff9a1320ffed7c になった（2 つの窓の待ち）。DR-170 で c036e2b014fd3e62 になった（同じ組立て。画面は全部、音は bend のほかは同じ。状態は語数のカウンタと取込みの時点で変わる）。
- `py tools/bports/bports_logic.py`（seed 1）：
  - BDC（入力の 1,024 通りのうち、74LS138 の出力 3 と 4 が同時に L の 256 通りを除く 768 通り）・RMX（1,024 通り）は、意図した論理と同じ。BWQ の WC は窓と番地の全部で 74S138 の符号。
  - 窓の答え：68000 のバスサイクル 2,757（正しい語のアクセス 1,874、外れた番地、バイト、ほかの番地。S0 の位相を混ぜ、AS・DS・解読の遅れが縁の tSU と保持にかかる縁では入力を乱数で取る。DOC 子基板のありとなし）で、DTACK を見る立下り（1 か 2 ウェイト）、正しくないアクセスに DTACK を出さないこと、語の書込みだけが 1 周期のストローブを出し、符号がその縁と 1 つ前の縁で正しいこと。
  - Temporal RAM：TA・TB と 74LS163A・74LS688・74S74・SRAM・74LS374 を縁ごとに回し（電源投入時のカウンタと PAL のレジスタはでたらめ）、Fabric の port 6・7（各約 7,100）、CPU の W・R・CTRL の書込み 2,821 と読出し 3,029、VBlank の立上り（消去 99）、PORT_RESET 78、RESET 命令 51 を乱数で混ぜて、04 の規則（`TemporalRef`）とスロットごとに W・R・印・SYNC・RSYNC・HOLD、port 7 で読んだ値、CPU の読出しの値、最後の SRAM の中身が同じ。ポインタが q1 のほかの縁で変わらず、SRAM のアクセスの間の SEL が正しく、PORT_RESET の最後の消去が q1(c+2) にあること。
  - HLF（4,096 通り）は意図した論理と同じ。
  - ADPCM：APS・ANB・ACT・HLF・74S175・74S169×2・67401×2 を縁ごとに回し（電源投入時のレジスタとカウンタはでたらめ）、非同期の V̄C̄K̄、Fabric の port 5 の書込み 3,903、CPU の CTRL・STATUS の書込み 2,825 と読出し 2,242、RESET 命令 38、PORT_RESET 83、EMPTY のテストピン（つながない 2 本、L、H）を混ぜて、05 の規則（`AdpcmRef`）とスロットごとに FIFO の中身・Q・byte 数・UNDERRUN・SEC・CTRL・割込み・MSM5205 の D・もう片方のニブル、CPU の読出しの値が同じ（取込み 1,214、UNDERRUN の始まり 111、カウンタが 0 から回ったもの 3）。取りの窓にかからない V̄C̄K̄ の立上り 1,254 は、エミュレータの時刻の規則（`emu_vck_head`）のスロットで取り込む。
  - 本体 DAC：DSQ・74S175・74S169×2・74LS298×4・67401×4 を縁ごとに回し、拍（8 MHz で N＝1〜33 が 4 本、外部のクロックが 2 本）、Fabric の port 2 の書込み 6,322、CPU の DAC_CTRL・DAC_STATUS・DAC_DATA の書込み 3,439 と読出し 2,647、RESET 命令 46、PORT_RESET 129、テストピンを混ぜて、`DacRef` と FIFO の中身・Q・語数・UNDERRUN・DIRECT・DAC の語、CPU の読出しの値が同じ（取込み 5,762、うち空 2,706）。8 MHz の拍では、取り込むスロットがエミュレータの偶奇の規則（`emu_beat_head`）と全部同じ（取り込むスロット 4,949）。
  - 音声クロック：ACK・74LS169×3・N のレジスタを ACLK の縁 30,000 ずつ 3 本（1 本は DOC 子基板あり）回し、AUDIO_N の書込み 319 を混ぜて、拍 4,951 の TRIGGER 3・BTG がエミュレータの `AudioClock` と同じ。
  - seed 2〜4 も誤り 0。
  - 時間の予算（06）の 46 の経路に負の余裕がない（d_or は 0）。DR-173 で AS の反転の引上げ（w_ash）を足して 47。
- 式をわざと変えると（解読を AS で切らない、DOC 子基板があっても DAC_DATA を読む、CTRL の読出しを R/W で切らない、半分空きの bit を反転する、WC の符号を取り違える、WQ を落とさない、ASQ を見ない、UDS を見ない、DIST の書込みにストローブを出す、WQ を待たずにストローブを出す、消去で判定を取り消さない、書かずに OVERRUN を立てる、W1C の bit を取り違える、PCLR を保たない、PORT_RESET を覚えない、VBlank の立上りを見ない、SYNC で R を消さない、HOLD の bit を取り違える、RESET で SYNC を消さない、q0 の縁を待たずに進める、一致を L で有効にする（DR-173）。05 では、半分空きを 33 以下にする、RESET の間も FD を立てる、VS3・BS3 を毎縁取り直す、SEC を返さない、UNDERRUN を消さない、Shift Out を数えない（ADPCM と DAC）、ニブルの順を逆にする、置換しないのに置き換える、RESET 命令で ARES・DIRECT を戻さない、DIRECT でも FIFO の語を取る、DAC の W1C の bit を取り違える、ORQD を q0 の縁でだけ取る、数が 0 で読み込む、TRG3 を 1 クロックにする、DOC 子基板があっても BTG を返す）食い違いが出る。エミュレータの時刻の規則を 1 スロットずらしても食い違う（`test_bports.py` の 54 件のうち 41 件。DR-173 で 2 件足した）。
- 部品ごとの HDL の模型（DR-173）：03 の窓の解読と答えと 04 の Temporal 子基板を、部品ごとの Verilog（`tests/bports_hdl/temporal.v`。PAL は `bports_logic.py --verilog` で作る `bports_pal.v`、TTL とメモリは `tests/hostbus_hdl/ttl.v`）でつなぎ、エミュレータの試験 `bports_trace` の記録（Temporal の窓の 68000 のバスサイクル、PORT_RESET と RESET 命令、Fabric の port 6・7 のアクセス、VBLANK の変化、初めと終わりの Temporal RAM）で回して突き合わせる（`py tests/bports_hdl/run.py`。手順は `tests/bports_hdl/README.md`）。
  - 部品の表を Verilog に起こしたところで、TA の一致の向き（EQSN を反転しない 74LS244 に入れていた。`bports_logic.py` の模型は値を反転して読んでいたので通っていた）と、AS の反転の 74S03 の引上げの抜けが分かり、直した。
  - 直した後、乱数の筋書き 2 本（3 フレームずつ）で、68000 のサイクル 6,412（読出し 3,355、書込み 2,601、バスエラー 456。ほかに PORT_RESET 106、RESET 命令 12）、Fabric の port 6・7 のアクセス 175,514、VBlank の立上り 12 の全部で、DTACK の待ち、68000 と port 7 で読んだ値、終わりの W・R・印・SYNC・RSYNC・HOLD と SRAM の中身がエミュレータと同じ。Yosys でも PAL とつなぎ方を読める。
  - PAL の式をわざと変えると（EQS を L で有効に戻す、WQ を落とさない、CTRL の読出しを R/W で切らない、消去で判定を取り消さない、W1C の bit を取り違える、PCLR を保たない、VBlank の立上りを見ない、HOLD の bit を取り違える、RESET で SYNC を消さない）、どれも食い違う（`tests/bports_hdl/test_bports_hdl.py`）。
  - 筋書きは、PORT_RESET を両方のチャネルが止まってから出す（09 の早い消去を避ける）。そのため TB の CPW・CPR の役目はこの模型では見えず、`bports_logic.py` の縁ごとの模型が見る。VBLANK の変化が SCLK の直前 1.5 ns に入ったものは SCLK の後にずらす（09 の [P]。今の 2 本では 0 回、筋書きを直す前の 1 本で 1 回）。ADPCM・本体 DAC・音声クロック（05）は次の項（DR-174）。
- 05 の部品ごとの HDL の模型（DR-174）：ADPCM・本体 DAC・音声クロックを部品ごとの Verilog（`tests/bports_hdl/audio.v`。窓の解読と答えは `temporal.v` の bwin、67401 と 74LS273・74LS298・74LS253・74LS21 は `tests/hostbus_hdl/ttl.v`）でつなぎ、エミュレータの試験 `audio_trace` の記録（ADPCM の窓の 68000 のバスサイクル、PORT_RESET・AUDIO_N・RESET 命令、Fabric の port 5・2 の書込み、V̄C̄K̄ の縁、スロットごとの状態と拍）で回して突き合わせる（`py tests/bports_hdl/run.py --part audio`）[P]。
  - MSM5205 と HA17408 はつながず、MSM5205 の D3–D0（ANB の N）と 74LS298 の語を比べる。V̄C̄K̄ は記録の時刻のピンのレベル、ACLK はエミュレータと同じ時刻の縁。2 本目の筋書きは外部のクロック（MSM5205 の発振約 1.54 MHz、ACLK 約 6.87 MHz）。67401 は資料の順（SO の立上りで先頭の語を渡し、立下りで次を出す）で書いた（`tests/fabric_hdl` の 67401 は立上りで替える簡略）。DR-175 で、SI の H の間は語が入口に留まって IR が L になることも書き足し（資料の図 3）、Fabric の SI・SID を q3 の H のパルスにして回し直した（食い違い 0）。
  - 乱数の筋書き 2 本（3 フレームずつ）で、68000 のサイクル 6,274（読出し 3,265、書込み 2,199、バスエラー 810。ほかに PORT_RESET 86、AUDIO_N 444、RESET 命令 20）、Fabric の port 5 の書込み 815・port 2 の書込み 18,731、V̄C̄K̄ の縁 3,005、拍 170,400 の全部で、DTACK の待ち、68000 が読んだ値、スロット 378,311 ごとの byte 数・語数・Q・UNDERRUN・SEC・もう片方のニブル・D・CTRL・割込み・DIRECT・DAC の語、拍の累計と TRIGGER 3、終わりの N と FIFO の中身がエミュレータと同じ（ADPCM の UNDERRUN 401）。回路の誤りは出なかった。最初の食い違いは試験台と筋書きの側で、UNDA（H で UNDERRUN）を L で有効と読んだことと、RESET 命令が q1 で見る直前のスロットの CTRL を変えることだった。Yosys でもつなぎ方を読める。
  - PAL の式をわざと変えると（RESET の間も取り込む、UNDERRUN を 0 の書込みで消す、下位からのニブルの bit を取り違える、HIRQ の bit を取り違える、置換しないを見ない、本体 DAC の UNDERRUN を BD0 で消す、BTG の片方の向きで取り込まない、分周器が N＋1 で読み込む）、どれも食い違う。
  - 筋書きの約束：PORT_RESET は、port 5 は ADPCM の RESET の間、port 2 は DIRECT の間に、両方のチャネルが止まってから出し、書込みの信号の間のスロット（PORT_RESET・RESET 命令とバスサイクルの中で 22,611）は比べない（09）。RESET 命令は ADPCM の RESET の間で DIRECT でないときだけ。AUDIO_N の書込みの信号の終わり（WAUDN↑）は、許される範囲（q1(c+1) の後から q0(c+2) の前。fabric.md）のいちばん後、q0(c+2) の 1.5 ns 前に置く（エミュレータは c+2 の頭から効かせる。09）。V̄C̄K̄ と ACLK の縁が PH0↑ の 0.5 ns 以内に入ったものは、エミュレータの規則の側（PH0↑ ちょうどは前）へずらす（外部のクロックの 1 本で 2,746 回）。
- エミュレータの試験：tests/temporal.rs（`TemporalRam` をエミュレータの順に動かした値と、04 の規則を Rust で書いたものを、乱数の筋書き 20 本で突き合わせる。68000 の読出し、Fabric の読出しの値、最後の状態と SRAM）と、tests/console.rs の `bports_windows_wait_by_the_phase_of_s0`、`temporal_read_right_after_port_reset_sees_the_clear`。05 は tests/audio.rs の `adpcm_takes_a_byte_at_the_head_of_the_slot_after_tau3`、`main_dac_takes_a_word_when_the_beats_of_the_slot_are_odd`、`the_word_counter_counts_pulses_not_words`、`adpcm_no_replace_with_the_empty_pin_high_repeats_the_head_byte`、`adpcm_half_irq_follows_the_counter_when_the_empty_pin_is_low`（emulator.md §04）。

## 08　部品表

| 部品 | 数 | 役目 | 基板 |
|---|---|---|---|
| PAL16L8A | 2 | BDC、RMX | B |
| PAL20R8A | 1 | BWQ | B |
| 74S260 | 1 | Z1、Z2 | B |
| 74S138 | 1 | 書込みのストローブ | B |
| 74S03 | 1 | AS の反転、DTACK（2 個余る） | B |
| PAL20R8A | 2 | TA、TB | Temporal 子基板 |
| 74S138 | 2 | Temporal RAM の /CS（W と R の解読） | Temporal 子基板 |
| 74LS244 | 1 | Temporal の CTRL の下位 8 bit | Temporal 子基板 |
| HM6264P-10 | 8 | Temporal RAM | Temporal 子基板 |
| 74LS163A | 7 | W、R の下位 12 bit | Temporal 子基板 |
| 74S163 | 1 | R の上位 4 bit | Temporal 子基板 |
| 74S157 | 6 | 番地の切替（4。4 つ目は 3 個余る）、/CS の切替（2） | Temporal 子基板 |
| 74S74 | 1 | SEL、VB1 | Temporal 子基板 |
| 74LS688 | 2 | 一致 | Temporal 子基板 |
| 74LS374 | 6 | W・R・DIST の写し | Temporal 子基板 |
| 74LS283 | 4 | DIST | Temporal 子基板 |
| 74LS240 | 2 | DIST（R の反転） | Temporal 子基板 |
| PAL20R8A | 3 | APS、ANB、DSQ | B |
| PAL16R6A | 1 | ACT | B |
| PAL16L8A | 1 | HLF | B |
| PAL20R4A | 1 | ACK | B |
| 74S175 | 1 | V̄C̄K̄・BTG の同期化（VS1・VS2・BS1・BS2） | B |
| HD14050B | 1 | V̄C̄K̄ の緩衝（5 個余る） | B |
| 74S169 | 4 | port 5 の byte 数、port 2 の語数 | B |
| 74LS169 | 3 | 音声クロックの分周 | B |
| 74LS273 | 1 | AUDIO_N の N7–N0 | B |
| 74LS175 | 1 | AUDIO_N の N11–N8 | B |
| 74LS298 | 4 | 本体 DAC の入口のラッチ（FIFO か CPU の語） | B |
| 74LS244 | 2 | DAC_DATA の読出し | B |
| 74LS253 | 4 | ADPCM の窓の下位 8 bit の読出し | B |

- IODTKN の引上げ（1 kΩ）は A 基板（input.md §08）。
- R1（1 kΩ）：74S03 の AS の反転の出力の引上げ（開放コレクタ。DR-173）。B 基板。
- Temporal 子基板の回路図（DR-180）で足したもの：ヘッダ J1（2×30 のソケット）、+5 V の 22 µF×2、0.1 µF のパスコン×40。部品は 83。回路図は `hardware/pcb/temporal`、起こし方は pcb.md §05 の 6。
- 05 の 4.7 kΩ の引上げは 7 本（MSM5205 の D3–D0、RESET、S1、S2）。MSM5205、HA17408×2 と、その先のアナログの段は board.md の「ADPCM・本体 DAC・音声クロック」の行。B の回路図では 8 個入りの集合抵抗にし、8 本目で 4B/3̄B̄ を H に固定した（DR-184）。HD14050B の残りの 5 個は入力を GND にした。

## 09　未確定の点

課題台帳は OI-118。B 基板の面積は OI-113。

- [V] 68000 の AS・DS の戻りから番地の変化まで（tSHAI）。03 の AS で切る解読は、B 基板で AS の戻りが番地の変化より先に届くこと（74LS244 の遅れの差を含む）に頼る。
- [V] PORT_RESET の書込みの間の消去（q1(c)・q1(c+1)）。その間に Fabric が port 6・7 を使うと、エミュレータと違う番地を読み書きし、判定も違いうる。
- [P] VBlank の立上りがスロットの SCLK の前か後か（消去が q1(j+1) か q1(j+2) か）。
- [V] 読出しのデータの保持：印と EQS は q0(K+3) の縁で替わりうるので、DS↑ より前に替わりうる。68000 は S6 の後の立下りでデータを取るので害はないと見る（input.md §12 と同じ）。
- [V] tCO の最小と PAL の保持時間（0 ns）：IW・IR が T6WN・T7RN を q0 の縁で取るのは、TIM・STB1 の最小の遅れが PAL の保持時間より長いことに頼る（fabric.md と同じ）。
- [V] HDL の模型（07）は遅れを 0 とし、PORT_RESET の早い消去を含まない。05 の模型（DR-174）は、67401 の通り抜けと HD14050B の遅れを含まず、PH0↑ の 0.5 ns 以内の縁（準安定）と、AUDIO_N の書込みの信号の終わりを、エミュレータの規則の側に置いた。
- [V] Temporal 子基板の大きさ（約 210×130 mm）、位置、下の B の部品の高さ（02）。コネクタは 2×30 の 1 本に決めた（DR-180）。06 ではヘッダと配線を片道 1.5 ns とみた。port 7 の読出しの SEL の道は、DR-213 の解読で余裕が 13.5 ns になった（負荷の容量の遅れは loadtime.py で足す）。
- [V] 67401 の時間（05）：通り抜け（空の FIFO で SI↓ から OR↑ まで。商用の C67401 で最大 3 µs、A 品 1.6 µs [D MMI85 p.7-17〜7-19]）を、模型とエミュレータは次のスロットから読めるとした。空に近い FIFO に書いた直後の取込みは、実機では UNDERRUN になりうる。2026-12-03：d_word・d_or は資料の値（tODS・tORH）で閉じた（DR-175）。MR の幅（tMRW 35）は PRST の L の幅で足りるが、MR↑ から SI↑ まで（tMRS 35）は PORT_RESET の書込みの間の Fabric の Shift In との重なり（下）に含めて確かめていない。
- [V] Fabric の書込みのデータの保持（DR-175）：SI5・SID↑（最大 q3＋30）から tIDH 45 の q0(a+1)＋12.5 まで FD が変わらないことは、次の SCLK の後の TIM・74LS377・ROT・ANX の最小の遅れに頼る（資料に最小がない）。
- [V] 同期化と準安定（05）：V̄C̄K̄（384 kHz）と外部の ACLK は 16 MHz と非同期で、74S175 の取りの窓にかかる縁がどちらのスロットになるかは決まらない（エミュレータは時刻で決める）。2 段目までの 125 ns で落ち着くとみた。ORQ・ORQD が取る OR も、通り抜けで非同期に上がりうる。HD14050B の遅れ（エミュレータは V̄C̄K̄ のピンの時刻で規則を当てる）と、MSM5205 の V̄C̄K̄ の出力で HD14050B を駆動する条件も [V]。
- [V] PORT_RESET の書込みの間（05）：67401 の MR と 74S169 の読込みは PRST が L の間ずっと効くので、回路は q1(c+2) より前から消えはじめる。その間の Fabric の Shift In と取込みは、エミュレータ（スロット c+2 の前に消す）と違いうる。検査は、ADPCM は RESET、本体 DAC は DIRECT の間で、Fabric が書かないときに限った。
- [V] AUDIO_N の書込み（05）：N のレジスタは WAUDN↑ で取り、ACLK と非同期。拍の縁の tSU にかかると、N の一部の bit だけが新しい値になり、1 周期だけ長さが違いうる。外部クロックの上限（約 10.5 MHz。06）。
- [P] 電源投入時の MSM5205 の D と 74LS298 の値（05）：最初の取込みか DAC_DATA の書込みまで決まらない。エミュレータは 0（emulator.md §03）。
- [P] 8 MHz の入力で N＝1 の本体 DAC は取り込まない（05）。音声クロックの拍（TRIGGER 3 は H のまま）とともに、仕様書の範囲の外（Bend）。
