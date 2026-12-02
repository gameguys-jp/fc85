# B 基板のポートのつなぎの回路（最終試作機）

v0.1（2026-12-02）。DR-169。PAL の式は `tools/bports/pal/bports.pal`、確かめる道具は `tools/bports/bports_logic.py`。

## 01　前提と範囲

- board.md §02 の「Temporal RAM」と「ADPCM・本体 DAC・音声クロック」のブロックのうち、デジタルのつなぎの回路を、ピンまで決める。この版は、68000 から見た 2 つの窓（ADPCM の窓 0x230000、Temporal の窓 0x240000）の解読と答え（03）と、Temporal RAM（04）。ADPCM・本体 DAC・音声クロックの回路は次の段（DR-170 の予定）で足す。
- 元にする決まり：仕様書 §05（アドレスマップ）・§07（Temporal RAM）、DR-031（Temporal RAM の部品）、DR-053（窓のレジスタ）、DR-067（印、HOLD、W1C、繰返し）。Fabric の側は [fabric.md](fabric.md)（TIM の位相、port 6・7 の STB1、PRST、U56 と IL）、窓の選択（74LS138 の出力 3 と 4）と DTACK の集め（IODTKN、74S11）は [hostbus.md](hostbus.md) §04、B 基板へのホストバスの緩衝器は [input.md](input.md) §08。
- 書き方は hostbus.md §01 と同じ（PALASM。`/X` はピン X が Low になる条件、`:=` は登録出力。信号の名前の N は Low が有効）。時刻は 16 MHz の縁（C16）で数え、スロットの縁を q0〜q3 とする（fabric.md §03。q0 と q2 が CLK8 の立上り）。TIM の位相 PH1・PH0 を PAL が縁で見る値は、q0 の縁で 3、q1 で 0、q2 で 1、q3 で 2（q0 の縁では WPHN が L）。68000 の S0 の縁を e0（＝2·at）、S0 を含むスロットを K とする。
- PCB v1 の合格の条件（pcb.md §03）の 1（ピンまで決まった回路）と 3（時間の予算）にあたる。エミュレータは同じ規則に合わせた（DR-169。07）。2（HDL の模型とエミュレータの一致）は後の段。

## 02　構成

| 部分 | 部品 | 役目 | 基板 |
|---|---|---|---|
| 窓の解読 | BDC（PAL16L8A）、74S260 | 2 つの窓の正しい番地（VSELN）、読出しの許可（03） | B |
| 窓の答え | BWQ（PAL20R8A）、74S03、74S138 | DTACK（1 か 2 ウェイト）、書込みのストローブ 8 本（03） | B |
| 読出しの上位 8 bit | RMX（PAL16L8A） | 2 つの窓の状態の bit（03） | B |
| Temporal RAM | HM6264P-10×8、74LS163A×8、74S157×4、74S138、74S74、74S00 | 64 KiB、W・R のカウンタ、番地の切替、/CS（04） | Temporal 子基板 |
| 一致と印 | TA（PAL20R8A）、74LS688×2 | 進め、一致の判定、OVERRUN・UNDERRUN（04） | Temporal 子基板 |
| CTRL と消去 | TB（PAL20R8A）、74LS244 | SYNC・RSYNC・HOLD、ポインタの消去（PORT_RESET、CLEAR、VBlank）、CTRL の下位 8 bit の読出し（04） | Temporal 子基板 |
| 読出しの写し | 74LS374×6、74LS283×4、74LS240×2 | W・R・DIST（W−R）を SCLK で取る（04） | Temporal 子基板 |

- 部品は 46 個（B に窓の解読と答え 6、Temporal 子基板に 40）。Temporal RAM の部は、board.md §02 の見積り（HM6264×8 とカウンタの TTL 約 5、計約 13）より 27 個多い。見積りになかったのは、68000 の読出しを Fabric のアクセスと競らせないための写し（74LS374×6）と DIST の減算（74LS283×4、74LS240×2）、一致の判定と印の PAL（TA）、消去と CTRL の PAL（TB）、番地の切替（74S157×4）と /CS の解読、CTRL の読出しの緩衝器。窓の解読と答えの 6 個は、「ADPCM・本体 DAC・音声クロック」の行のブリッジ（TTL 約 12）に含めて数え、DR-170 でその行と合わせて比べる。
- PAL は 5 個。BWQ・TA・TB は 16 MHz の縁ごとに動き、BDC・RMX は組合せ。
- Temporal RAM の部（40 個）は、B の上の Temporal 子基板に載せる [P][V]（DR-169）。B に載せると、4 層で約 +150 cm²（中央）になり、B は約 1,016 cm² から約 1,165 cm²（約 108%）になる。子基板は約 210×130 mm、4 層。B の上面の後ろ寄り、音声子基板の隣に差し、高さはほかの子基板と同じ（部品込みで約 25 mm。下の B の部品はソケット込みで約 9 mm 以下）。外して動かす構成は仕様にしない。B は Temporal RAM の見積り（4 層で約 110 cm²）が抜け、コネクタと取付けの穴（約 15 cm²）が加わって、中央で約 920 cm²（約 85%）になる。残りは DR-170 の ADPCM・本体 DAC・音声クロックの回路で使う。配置と大きさは pcb.md §05 の 7 で確かめる（OI-113）。
- B と Temporal 子基板は、2.54 mm ピッチの 2 列のピンヘッダとソケット（2×30 ピン級）でつなぐ [P][V]。約 58 本：Fabric の側 約 18 本（SRAM のデータ 8、T6WN・T7RN、OPP0、C16・WPHN・SCLK・PH0、RST6N・RST7N、VBLANK）、68000 の側 約 27 本（BD15–BD0、TW・TR・TCTRL のストローブ、RTWN・RTRN・RTDN・RTCN、RSTN・RESN、RMX への OVRN・UNDN）、+5 V 約 4 本、GND 約 9 本。

## 03　窓の解読と答え

### 解読（BDC）

- 入力：A 基板の 74LS138 の出力 3（Y3N、ADPCM の窓）と 4（Y4N、Temporal の窓）、74S260 の 2 つの NOR（Z1 ＝ A11–A7 がみな 0、Z2 ＝ A6・A5・A3 が 0）、A4・A2・A1、R/W、DOC 子基板の /PRES（DOC）、B 基板の AS（ASN）。
- 正しい番地（VSELN が L）：ADPCM の窓は 0x00 CTRL、0x02 STATUS と、DOC 子基板がなければ 0x10 DAC_CTRL、0x12 DAC_STATUS、0x14 DAC_DATA。Temporal の窓は 0x00 W、0x02 R、0x04 CTRL、0x06 DIST。ほかの番地（0x240020〜 の Capture RAM [O] を含む）は何も返さず、時間切れでバスエラーになる（DR-052）。語のアクセスかどうかは BWQ が UDS・LDS で見る（バイトのアクセスもバスエラー）。
- 読出しの許可：RTWN・RTRN・RTDN（W・R・DIST の 74LS374×2 ずつ）、RTCN（Temporal の CTRL。下位 8 bit の 74LS244 と RMX）、RAN（ADPCM の 0x00・0x02・0x10・0x12 の下位 8 bit。DR-170）、RDDN（DAC_DATA。DR-170）、RHN（上位 8 bit を RMX が出す読出し）。
- どの出力も ASN で切る [P]。Y3N・Y4N は AS が戻ってから ADEC0・74LS138・74LS244 の分（約 63 ns）遅れて戻るので、その間に次のサイクルの番地に変わると、解読がひげを出しうる。外れた番地の語のアクセス（バスエラーで終わる）の終わりでは BWQ の WQ が 0 なので、ひげが DS の残りと重なる縁で、余計な DTACK とストローブが出うる（検査の模型で見つけた。LOG-29）。68000 は AS・DS を戻してから番地を変える（AS・DS の戻りから番地の変化まで、M68 の tSHAI。値は台帳になく [V]）ので、B 基板の AS で切れば番地の変化は出力に出ない。

### 答え（BWQ）

- ASQ：AS を q2 の縁でだけ取り直す（q0 の縁では前の q2 の縁の値）。
- WQ：q0 の縁で、WQ が 0 で ASQ・VSEL・UDS・LDS がそろえば 1、WQ が 1 なら次の q0 の縁で 0。S0 が q2 なら S0 から 6 つ目の縁、q0 なら 8 つ目の縁で立つ。74S03 で AS と NAND して開放コレクタの IODTKN に出し、68000 は次の立下り（q1）で DTACK を見る。待ちは S0 が q2 なら 1、q0 なら 2。68000 が読出しのデータを取るのは、どちらも q3(K+2) の後の立下り。正しいアクセスでは、サイクルの終わりの q0 の縁で WQ が 1 なので、DS が残っていても 2 度目は立たない。
- 書込みのストローブ：WPN は、語の書込み（Temporal の 0x06 を除く）を認めた q0 の縁から 1 周期 L で、74S138 の /G2A。WC2–WC0 は 74S138 の C・B・A（0 ACTRL、1 ASTAT、2 TW、3 TR、4 DCTRL、5 DSTAT、6 DDATA、7 TCTRL）。WC は毎縁 Y3N と A4・A2・A1 から取り直し、WPN の 1 つ前の縁で決まっている（同じ縁で替わると 74S138 がひげを出す）。ストローブは q0＋26 から q1＋26 まで出て、受ける側は q1(K+2) の縁で取る。Temporal の 0x06（DIST）の書込みは DTACK だけ返す。
- 式は `tools/bports/pal/bports.pal` の BDC・BWQ・RMX。

### 読出しの値

- Temporal の窓：W・R・DIST は 74LS374 が SCLK（q0＋15）ごとに取った写し（04）。CTRL の下位 8 bit は 74LS244（bit 1 SYNC、2 RSYNC、3 HOLD、4 一致（TA の EQS）、ほかは 0）、上位 8 bit は RMX（bit 8 OVERRUN、9 UNDERRUN、ほかは 0）。
- ADPCM の窓：上位 8 bit は RMX（0x02 は bit 8 UNDERRUN、9 半分空き、10 V̄C̄K̄ のレベル。0x12 は bit 8 UNDERRUN。0x00・0x10 は 0）。下位 8 bit と DAC_DATA は DR-170 で足す（RMX の入力 UNDA・HALF・VCKS・UNDDN はその回路から来る）。

## 04　Temporal RAM

### 部品と信号

- HM6264P-10×8（8K×8。64 KiB）。番地の下位 13 bit は 74S157×4 で W と R を切り替えて全部の SRAM に、上位 3 bit は同じ 74S157 から 74S138 に入れて 8 個の /CS1 を選ぶ。CS2 は VCC。/WE は Fabric の port 6 の書込みの信号（T6WN）、/OE は port 7 の読出しの信号（T7RN）。データは Fabric の U56 を通って IL（74LS377）へ（fabric.md）。
- W・R は 74LS163A×4 ずつ（C16、同期の /CLR と /LOAD）。/LOAD は CPU のストローブ（TW・TR）、データは B 基板の BD、ENP は TA の IW・IR、ENT は前段の RCO。
- 74S74 の片方（SEL）：PH0 の立上り（q1＋15、q3＋15）で Fabric の OPP0（port 7 なら 1）を取り、74S157 の S（R の側）と、/Q を 74S00 で HOLD と NAND して 74S138 の G1 にする（HOLD の間は書込みの側の /CS を出さない）。もう片方（VB1）は SCLK で VBLANK を取る。
- 74LS688×2 で W と R の一致（片方の出力を他方の /G へ）を EQN に出す。
- 74LS374×6：SCLK で W、R、DIST を取る。DIST は 74LS240×2 で R を反転し、74LS283×4 で W＋¬R＋1。68000 の読出しは写しを読むので、Fabric のアクセスとぶつからない。

### 縁の順

スロット a の Fabric のアクセスは、次の順に進む。

| 縁 | すること |
|---|---|
| q1(a) | SEL を替える（q1＋25.5）。番地と /CS は q1＋52.5 までに決まる（どちらもヘッダを含む。06） |
| q2(a)〜q0(a+1) | 書込みは /WE（q2＋50 から q0(a+1)＋50）、読出しは IL が q0(a+1) で取る |
| q0(a+1) | TA が T6WN・T7RN を IW・IR に取る |
| q1(a+1) | 74LS163A が進む。TA は IW・IR を CW・CR に移す |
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

DR-170 で足す。

## 06　時間の予算

時刻は、窓の側は S2 か S4 の縁から、Temporal の側はスロットの縁から（ns）。68000 は hostbus.md §09 と同じ（t_div 9、tCHSL 60、tCLDO 70、tASI 20、tDICL 15、tSHDAH 245）。PAL の A 品は tPD 25、tCO 15、tSU 25（tCO の最小は 0）。Fabric の STB1（PAL16L8A-2）は 35、OPP は 42（fabric.md §03）。ADEC0 25、74LS138 の /G2A→Y 38、A と B の間の 74LS244 18・74LS245 12、コネクタと配線 3 [P]。TTL は TI の 1985 年の本の最大値（74S00 5 [D TITTL85V2 p.3-9]、74S260 6 [p.3-869]、74S03 7.5、74S11 7.5、74S74 9、74S138 12・許可 11、74S157 データ 7.5・選択 15、74LS163A CLK→Q 27・tSU 20、74LS688 P→P＝Q 30・G 20、74LS374 CLK→Q 28・tSU 20・/OE 28、74LS283 A→C4 17・C0→C4 22・C0→Σ 24 [p.3-920]、74LS240 18 [p.3-819]）。HM6264P-10 は tAA・tACS 100、tOE 50、tWP 60、tWR 5、tAW 80 [D MEM8403 p.170]。引上げの立上りは 1 kΩ で 35 [P]。B と Temporal 子基板の間のヘッダと配線は片道 1.5 [P] とし、渡る回数だけ足した（受ける側のクロックも同じく遅れる分は差し引かない）。`py tools/bports/bports_logic.py --budget` で同じ値を出す。

| 記号 | 経路 | 使える時間 | 遅れ | 余裕 |
|---|---|---|---|---|
| w_asq | AS（S2＋t_div＋tCHSL）→ 74LS244 → BWQ の ASQ（S2 から 2 つ目の縁、tSU） | 125.0 | 115.0 | 10.0 |
| w_vsel | VSEL：AS → ADEC0 → 74LS138 → 74LS244 → BDC → BWQ（S2 から 4 つ目の縁、tSU） | 250.0 | 203.0 | 47.0 |
| w_wc | WC：AS → … → Y3N → BWQ（WPN の 1 つ前の縁 ＝ S2 から 3 つ目、tSU） | 187.5 | 178.0 | 9.5 |
| w_ds | 書込みの UDS・LDS（S4＋t_div＋tCHSL）→ 74LS244 → BWQ（S4 から 2 つ目の縁、tSU） | 125.0 | 115.0 | 10.0 |
| w_dtack | DTACK：WQ（q0＋tCO）→ 74S03 → IODTKN → 74S11 → 68000（q1 の立下り。t_div は 0 とする、tASI） | 42.5 | 33.0 | 9.5 |
| w_release | DTACK の戻り：AS↑ → 74S03（AS の反転）→ 74S03 → 引上げ（tSHDAH） | 245.0 | 53.0 | 192.0 |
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
| t_rd_sel | port 7：SEL（PH0↑ ＝ q1＋tCO）→ ヘッダ → 74S74 → 74S157 の S → 74S138 → HM6264P-10（tACS）→ ヘッダ → U56 → IL（q0、tSU） | 187.5 | 186.0 | 1.5 |
| t_rd_inc | port 7：C16 → ヘッダ → R の進め（q1＋tCO）→ 74S157 → 74S138 → HM6264P-10（tACS）→ ヘッダ → U56 → IL（q0、tSU） | 187.5 | 181.5 | 6.0 |
| t_rd_oe | port 7：T7RN（q0＋OPP＋STB）→ ヘッダ → HM6264P-10（tOE）→ ヘッダ → U56 → IL（次の q0、tSU） | 250.0 | 162.0 | 88.0 |
| t_wr_cs | port 6：SEL（q1＋tCO＋ヘッダ＋74S74）・W（q1＋ヘッダ＋tCO）→ 74S157 → 74S138 → CS が /WE↓（q2、最小）より前 | 62.5 | 52.5 | 10.0 |
| t_wr_aw | port 6：番地の決まり（上の行）から /WE↑（次の q0、最小 0）まで tAW | 187.5 | 132.5 | 55.0 |
| t_wr_wp | port 6：/WE の幅（q2＋TIM＋STB の最大 〜 次の q0＋0）≧ tWP | 125.0 | 110.0 | 15.0 |
| t_wr_rec | port 6：/WE↑（次の q0＋TIM＋STB の最大＋ヘッダ）から番地の変化（q1、最小 0）まで tWR | 62.5 | 56.5 | 6.0 |
| t_hold | HOLD（q1＋tCO）→ 74S00 → 74S138 の G1 → CS が /WE↓（q2）より前 | 62.5 | 31.0 | 31.5 |

- 余裕の薄いところは、port 7 の読出しの SEL の道（1.5 ns。子基板のヘッダを 2 度渡る前は 4.5）、書込みの番地の保持（6.0）、R の進めの道（6.0）、WC（9.5）、DTACK（9.5）。port 7 の読出しは HM6264P-12（tACS 120）では間に合わない（−18.5）ので、Temporal RAM を HM6264P-10 にした（DR-155 の Staging RAM と同じ品。LOG-29）。
- SEL の道が足りなくなったら、W と R の上位 3 bit を別の 74S138 で解読し、74S157×2 で /CS を選ぶ（SEL から /CS が 74S157 の 1 段になる）。部品は 2 個増え（74S138、74S157×2、74S00 が要らなくなる）、SEL の道は約 12 ns 速くなる [O]。

## 07　エミュレータとの関係と確かめ方

- エミュレータ（console.rs、ports.rs）は 03・04 の規則に合わせた（DR-169）：
  - ADPCM の窓と Temporal の窓の正しい語のアクセスは、S0 が q2（at が奇数）なら 1 ウェイト、q0 なら 2（前は 0）。
  - Temporal の窓の書込みは、スロット K+1 の終わりまで進めてから q1(K+2) の縁のものとして効かせる。読出しは、スロット K の終わりまで進め、K+1 の頭で効く PORT_RESET（`Fabric::port_reset_due`）を足して見る。
  - `TemporalRam` はアクセスのスロットで進めと判定をまとめてするので、最後のアクセスと判定の前の印（`last`）を覚え、次のスロットの q1 の縁の出来事（消去、W・R・CTRL の書込み）で取り消すかやり直す。VBlank の消去は立ち上がったスロットの 2 つ後の頭で、SYNC・RSYNC はそのときの値で決める。CPU の CLEAR のポインタの消去は 1 スロット後。待っている消去がある間は、スロットをまとめて進めない。
  - ADPCM の窓の値を読む時点と書込みが効く時点は、まだ S0 の前のスロットの終わり（DR-170 で回路に合わせる）。
- 回路とエミュレータの違い：PORT_RESET の書込みの間の、q1(c+2) より前の消去（04）。VBlank の立上りが SCLK の前か後か（04）。
- 結果：全体の指紋（`fingerprint`、240 フレーム×3）は 5270094602bfd11c から 1fff9a1320ffed7c になった（2 つの窓の待ち）。
- `py tools/bports/bports_logic.py`（seed 1）：
  - BDC（入力の 1,024 通りのうち、74LS138 の出力 3 と 4 が同時に L の 256 通りを除く 768 通り）・RMX（1,024 通り）は、意図した論理と同じ。BWQ の WC は窓と番地の全部で 74S138 の符号。
  - 窓の答え：68000 のバスサイクル 2,757（正しい語のアクセス 1,874、外れた番地、バイト、ほかの番地。S0 の位相を混ぜ、AS・DS・解読の遅れが縁の tSU と保持にかかる縁では入力を乱数で取る。DOC 子基板のありとなし）で、DTACK を見る立下り（1 か 2 ウェイト）、正しくないアクセスに DTACK を出さないこと、語の書込みだけが 1 周期のストローブを出し、符号がその縁と 1 つ前の縁で正しいこと。
  - Temporal RAM：TA・TB と 74LS163A・74LS688・74S74・SRAM・74LS374 を縁ごとに回し（電源投入時のカウンタと PAL のレジスタはでたらめ）、Fabric の port 6・7（各約 7,100）、CPU の W・R・CTRL の書込み 2,821 と読出し 3,029、VBlank の立上り（消去 99）、PORT_RESET 78、RESET 命令 51 を乱数で混ぜて、04 の規則（`TemporalRef`）とスロットごとに W・R・印・SYNC・RSYNC・HOLD、port 7 で読んだ値、CPU の読出しの値、最後の SRAM の中身が同じ。ポインタが q1 のほかの縁で変わらず、SRAM のアクセスの間の SEL が正しく、PORT_RESET の最後の消去が q1(c+2) にあること。
  - 時間の予算（06）の 24 の経路に負の余裕がない。
- 式をわざと変えると（解読を AS で切らない、DOC 子基板があっても DAC_DATA を読む、CTRL の読出しを R/W で切らない、半分空きの bit を反転する、WC の符号を取り違える、WQ を落とさない、ASQ を見ない、UDS を見ない、DIST の書込みにストローブを出す、WQ を待たずにストローブを出す、消去で判定を取り消さない、書かずに OVERRUN を立てる、W1C の bit を取り違える、PCLR を保たない、PORT_RESET を覚えない、VBlank の立上りを見ない、SYNC で R を消さない、HOLD の bit を取り違える、RESET で SYNC を消さない、q0 の縁を待たずに進める）食い違いが出る（`test_bports.py` の 27 件のうち 20 件）。
- エミュレータの試験：tests/temporal.rs（`TemporalRam` をエミュレータの順に動かした値と、04 の規則を Rust で書いたものを、乱数の筋書き 20 本で突き合わせる。68000 の読出し、Fabric の読出しの値、最後の状態と SRAM）と、tests/console.rs の `bports_windows_wait_by_the_phase_of_s0`、`temporal_read_right_after_port_reset_sees_the_clear`。

## 08　部品表

| 部品 | 数 | 役目 | 基板 |
|---|---|---|---|
| PAL16L8A | 2 | BDC、RMX | B |
| PAL20R8A | 1 | BWQ | B |
| 74S260 | 1 | Z1、Z2 | B |
| 74S138 | 1 | 書込みのストローブ | B |
| 74S03 | 1 | AS の反転、DTACK（2 個余る） | B |
| PAL20R8A | 2 | TA、TB | Temporal 子基板 |
| 74S138 | 1 | Temporal RAM の /CS | Temporal 子基板 |
| 74LS244 | 1 | Temporal の CTRL の下位 8 bit | Temporal 子基板 |
| HM6264P-10 | 8 | Temporal RAM | Temporal 子基板 |
| 74LS163A | 8 | W・R | Temporal 子基板 |
| 74S157 | 4 | 番地の切替 | Temporal 子基板 |
| 74S74 | 1 | SEL、VB1 | Temporal 子基板 |
| 74S00 | 1 | HOLD（3 個余る） | Temporal 子基板 |
| 74LS688 | 2 | 一致 | Temporal 子基板 |
| 74LS374 | 6 | W・R・DIST の写し | Temporal 子基板 |
| 74LS283 | 4 | DIST | Temporal 子基板 |
| 74LS240 | 2 | DIST（R の反転） | Temporal 子基板 |

- IODTKN の引上げ（1 kΩ）は A 基板（input.md §08）。

## 09　未確定の点

課題台帳は OI-118。B 基板の面積は OI-113。

- [V] 68000 の AS・DS の戻りから番地の変化まで（tSHAI）。03 の AS で切る解読は、B 基板で AS の戻りが番地の変化より先に届くこと（74LS244 の遅れの差を含む）に頼る。
- [V] PORT_RESET の書込みの間の消去（q1(c)・q1(c+1)）。その間に Fabric が port 6・7 を使うと、エミュレータと違う番地を読み書きし、判定も違いうる。
- [P] VBlank の立上りがスロットの SCLK の前か後か（消去が q1(j+1) か q1(j+2) か）。
- [V] 読出しのデータの保持：印と EQS は q0(K+3) の縁で替わりうるので、DS↑ より前に替わりうる。68000 は S6 の後の立下りでデータを取るので害はないと見る（input.md §12 と同じ）。
- [V] tCO の最小と PAL の保持時間（0 ns）：IW・IR が T6WN・T7RN を q0 の縁で取るのは、TIM・STB1 の最小の遅れが PAL の保持時間より長いことに頼る（fabric.md と同じ）。
- [V] Temporal 子基板の大きさ（約 210×130 mm）、位置、コネクタの本数、下の B の部品の高さ（02）。06 ではヘッダと配線を片道 1.5 ns とみた。port 7 の読出しの SEL の道の余裕（1.5 ns）はこれに頼るので、配置で TIM・U56 とヘッダの距離を確かめ、足りなければ 06 の [O] の解読にする。
