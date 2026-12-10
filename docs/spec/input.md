# A 基板の入出力の部の回路（最終試作機）

v0.2（2026-12-02）。DR-164〜DR-166。PAL の式は `tools/input/pal/input.pal`、確かめる道具は `tools/input/input_logic.py` と部品ごとの HDL の模型 `tests/hostbus_hdl`（CPU・メモリ部、Staging RAM・文字 ROM の部と合わせて組む）。

## 01　前提と範囲

- board.md §02 の「入出力」のブロックの回路を、ピンまで決める。入力の窓（PORT_A・PORT_B、AXIS0〜7、INPUT_IRQ_STATUS・INPUT_IRQ_ENABLE）、ACIA（MIDI）、入力の割込み（レベル 1）、B 基板へのホストバスの緩衝器の許可と向き、拡張の窓。映像の窓の書込みの DTACK もここで出す（04、05。video.md §08）。
- 元にする決まり：仕様書 §05（アドレスマップ）・§09（入力の論理仕様、MIDI、拡張）、DR-028（ACIA、割込みのレベル）、DR-052（バスの時間切れ）、DR-053（入力の割込みのレジスタ）、DR-055（PORT のビット）、DR-095（/CART、拡張の IRQ）、DR-122（8 bit の装置の幅）。窓の選択（74LS138 の出力 6 と 7）、DTACK・VPA の集め、割込みの 74LS148 は [hostbus.md](hostbus.md) §04〜§06。
- 書き方は hostbus.md §01 と同じ（PALASM。`/X` はピン X が Low になる条件、`:=` は登録出力。信号の名前の N は Low が有効）。時刻は CPU のクロック CLK8 の立上り（縁）で数える。68000 のバスサイクルの S0 の縁を e0 とすると、S2＝e0＋1、S4＝e0＋2、S6＝e0＋3（待ちがなければ）。
- 入力の部の大半は、A と B の間に差す入力基板に載せる（03。DR-165）。
- PCB v1 の合格の条件（pcb.md §03）の 1（ピンまで決まった回路）と 3（時間の予算）にあたる。エミュレータは同じ規則に合わせた（DR-164）。2（HDL の模型とエミュレータの一致）も確かめた（DR-166。10）。

## 02　構成

| 部分 | 部品 | 役目 | 基板 |
|---|---|---|---|
| 窓の解読と答え | DEC（PAL20L8A）、74LS244 | 入力の窓の選択、DTACK・VPA、読出しの許可、書込みの印 WSN、上位 8 bit の 0（04） | 入力 |
| 割込み | IRQ（PAL20R8A）、IRD（PAL20L8A）、74S257、74S74、74S03、74LS74 | 保留・許可・W1C、書込みの DTACK（WQF）、レベル 1、EXTRIG の同期化、STATUS・ENABLE の読出し（05） | 入力 |
| パッド | 74LS377×2、74S374×2、74LS688×2、74S258×2、引上げ 16 | 2 段の同期化、変化の検出、PORT の読出し（05） | 入力 |
| AXIS | SEQ（PAL16R8A）、ADC0809、74LS393、74LS670×4、引上げ | 8 チャネルの掃引、結果の 2 ポートのレジスタ（06） | 入力 |
| MIDI | HD6850、PC900、7407 の残り | ACIA、MIDI IN のフォトカプラ、MIDI OUT の駆動（07） | 入力（ACIA）、A（端子の側） |
| B 基板へのホストバスと拡張 | BUF（PAL16L8A）、74LS245×2、74LS244×3、74LS244 | 緩衝器の許可と向き、拡張の窓（08） | A |

- 入力の部の部品は 32 個（入力基板に 24、A に 8。A の 8 のうち 74LS245×2・74LS244×3 は hostbus.md §02 の「B 基板へのホストバス」で、許可と向きをここで決めた）。board.md §02 の見積り（HD6850、フォトカプラ、A/D、TTL 約 14 の約 17）より 15 個多い。見積りになかった PAL（解読、割込み、掃引、緩衝器の許可）と、パッドの 2 段の同期化と変化の検出、AXIS を CPU が待たずに読むための 2 ポートのレジスタの分。DR-214 で、縁で替わる値を速く出すための 74S257 と 74S74 を足した（09）。
- PAL は 5 個。IRQ と SEQ は CPU の立上り（CLK8）ごとに動き、DEC・IRD・BUF は組合せ。

## 03　入力基板

- 約 190×100 mm、2 層 [P][V]。A の前の右寄り（前面のコントローラの端子の後ろ。board.md §04）で、A と B の間（約 35 mm）に、2.54 mm ピッチの 2 列のピンヘッダとソケットで A に差す。コントローラ A・B の端子は入力基板の前の縁に付ける（端子の形とピンは保留。仕様書 §09）。外して動かす構成は仕様にしない（DR-165）。
- 高さ：A の上のソケットとピンで約 13 mm、基板 1.6 mm、ソケット込みの DIP 約 9 mm で、上の端は A の上 約 24 mm。B の下面のリードの出（約 2 mm）まで約 9 mm 空く [V]。入力基板の下の A には、ソケット込みで約 9 mm 以下の部品だけを置く（DSP 子基板と同じ。board.md §05）。
- ヘッダの約 54 本（2×30 ピン級）：D15–D0（16）、A6–A1（6。B 基板へと同じ 74LS244 で緩衝した BA6–BA1。08）、Z2（74S260。A11–A7 が 0）、INPN・VWINN（74LS138 の出力 6・7）、AS（緩衝した BASN）・R/W・UDS・LDS、CLK8、RESET（74LS14 の残り。hostbus.md §03）、E・VMA、IODTKN・IOVPAN（開放コレクタの線）、レベル 1 とレベル 5 の割込みの線、CARTPN、MIDI の送受信 2、EXTRIG で信号 41。+5 V 約 4、GND 約 9 [P][V]。回路図で入力基板の下面の 2×30 のソケット 1 本（J1）に決めた [P]（DR-181）：信号 41 本、+5 V 6 本、GND 13 本。CLK8・E の隣、番地と D の間、D と開放コレクタの線の間、MIDI の 2 本の隣に GND を置く。
- コントローラの端子は、形とピンが決まるまで、回路図では 2×8 のピンヘッダ（J2 が A、J3 が B）で代える [P]：1–8 がボタン、9–12 がアナログ 0〜3、13 が可変抵抗の +5 V、14–16 が GND（DR-181）。
- 基板の面積：PAL 4、TTL 16、ADC0809、HD6850 で両面 約 156 cm²、引上げ・コンデンサ・ヘッダ・端子で約 30 cm² [P]。

## 04　入力の窓の解読と答え

```
; DEC (PAL20L8A)
/ZRN = /INPN*Z2*/A6*/A5*/ASN*RW*/A4 + /INPN*Z2*/A6*/A5*/ASN*RW*/A2
IF (/INPN*Z2*/A6*/A5*/ASN*RW*/UDSN*/LDSN) /IODTKN = /A4 + /A2
IF (/INPN*Z2*/A6*/A5*/ASN*A4*/A3*A2) /IOVPAN = RW*/UDSN + /RW
/WSN = /INPN*Z2*/A6*/A5*/ASN*/RW*/UDSN*/LDSN*/A4 + /INPN*Z2*/A6*/A5*/ASN*/RW*/UDSN*/LDSN*/A2
+ /VWINN*Z2*/A6*A5*/A4*/A3*/ASN*/RW*/UDSN*/LDSN
/PRDN = /INPN*Z2*/A6*/A5*/ASN*RW*/A4*/A3*/A2
/AX0N = /INPN*Z2*/A6*/A5*/ASN*RW*/A4*/A3*A2 + /INPN*Z2*/A6*/A5*/ASN*RW*A4*/A3*/A2
/AX1N = /INPN*Z2*/A6*/A5*/ASN*RW*/A4*A3
/ACS = INPN + /Z2 + A6 + A5 + /A4 + A3 + /A2
```

| 番地 | 名前 | 読出し | 書込み |
|---|---|---|---|
| 260000・260002 | PORT_A・PORT_B | 0 ウェイト。下位 8 bit が 74S258（2 段目の 74LS377 の反転。押すと 1）、上位 8 bit が 0 | 1 ウェイトで捨てる |
| 260004–260012 | AXIS0〜7 | 0 ウェイト。下位 8 bit が 74LS670、上位 8 bit が 0 | 1 ウェイトで捨てる |
| 260014・260016 | MIDI_CTRL・MIDI_STATUS、MIDI_DATA | VPA。UDS があるときだけ（D15–D8 が ACIA、語の下位 8 bit は引上げで $FF） | VPA。幅によらない |
| 260018 | INPUT_IRQ_STATUS | 0 ウェイト（IRD） | 1 ウェイト。D0・D1・D3 が 1 のビットを消す |
| 26001A | INPUT_IRQ_ENABLE | 0 ウェイト（IRD） | 1 ウェイト。D0・D1・D3 を取る |
| 26001C・26001E、260020–2600FF | — | バスエラー | バスエラー |

- INPN は 74LS138 の入力の窓（hostbus.md §04 の出力 6）。Z2 は ACRTC の窓の 74S260 の NOR（A11–A7。video.md §04）を分けてもらう。窓の中は A6・A5＝0 の 32 byte（A7 は Z2 に入る）。
- 語の読出し（UDS・LDS が両方 L）だけ DTACK を返す。IODTKN は 3 ステートで、窓の読出しの間だけ出し、正しい番地で L、ACIA と 0x1C・0x1E では H（VPA のサイクルで DTACK を出さない）。バイトの読出しと、外れた番地はバスエラー。
- 語の書込みは WSN（入力の窓の 0x00–0x12・0x18・0x1A と、映像の窓の 0x20–0x26。VWINN は 74LS138 の出力 7）を IRQ が CPU の立上りで取って 1 ウェイトの DTACK にする（05）。DS↓ から組合せで DTACK を出すと、DS↓（S4＋tCHSL 0〜60 ns）と S4 の後の立下り（tASI）の間の時間で 0 か 1 ウェイトに揺れる。バイトの書込みは DTACK がなく、バスエラー。
- ACIA（0x14・0x16）は VPA。読出しは UDS のときだけ（奇数番地のバイトはバスエラー）。書込みは幅を見ない（書込みの UDS↓ は S4＋tCHSL なので、UDS で絞ると 68000 が VPA を見る立下りが揺れ、E との同期の待ちが決まらない）。68000 は奇数番地のバイトの書込みでも同じバイトを D15–D8 と D7–D0 に出すので、0x15・0x17 への MOVE.B も ACIA に入る（DR-164。前は DR-122 でバスエラーとした）。ACS は ACIA の CS0（07）。
- 読出し：ZRN は上位 8 bit の 0 を出す 74LS244（入力を接地）の許可で、IRD の許可（と IRD が作る 74S257 の許可 SENN）にも使う。PRDN は PORT の 74S258×2 の /G（A1 で PORT_A と PORT_B を選ぶ）。AX0N・AX1N は 74LS670 の組 0（語 0〜3）・組 1（語 4〜7）の /GR で、読出しの番地 RA・RB は A1・A2。AXISn（0x04＋2n）は 74LS670 の語 (n＋2) mod 8 で、ADC0809 の IN((n＋2) mod 8) の結果が入る（06）。端子の配線でそろえる（コントローラ A のアナログ 0〜3 が AXIS0〜3、B が AXIS4〜7 [P]）。
- 確かめたこと：DEC の入力の全部（8,192 通り）で、意図した論理（上の表）と同じ（`input_logic.py` の dec）。

## 05　割込み（INPUT_IRQ）とパッドの同期化

```
; IRQ (PAL20R8A, CLK8)
/FA := /RSTN + /EQAN*/FA + /EQAN*/WSN*A4*A3*/WQ*/A1*D0
/FB := /RSTN + /EQBN*/FB + /EQBN*/WSN*A4*A3*/WQ*/A1*D1
/FE := /RSTN + /X1*/FE + X2*/FE + /X1*/WSN*A4*A3*/WQ*/A1*D3 + X2*/WSN*A4*A3*/WQ*/A1*D3
/EA := /RSTN + /WSN*A4*A3*/WQ*A1*/D0 + WSN*/EA + /A4*/EA + /A3*/EA + WQ*/EA + /A1*/EA
/EB := /RSTN + /WSN*A4*A3*/WQ*A1*/D1 + WSN*/EB + /A4*/EB + /A3*/EB + WQ*/EB + /A1*/EB
/EE := /RSTN + /WSN*A4*A3*/WQ*A1*/D3 + WSN*/EE + /A4*/EE + /A3*/EE + WQ*/EE + /A1*/EE
/WQ := WSN
/IRQ := /FA*/FB*/FE + /FA*/FB*/EE + /FA*/EB*/FE + /FA*/EB*/EE
+ /EA*/FB*/FE + /EA*/FB*/EE + /EA*/EB*/FE + /EA*/EB*/EE

; IRD (PAL20L8A)。D0・D1・D3 は 74S257（U23）。/G ＝ SENN、S ＝ A1、A ＝ FA・FB・FE、B ＝ EA・EB・EE
/SENN = /ZRN*A4*A3
IF (/ZRN*A4*A3) /D2 = /A1*IRQ5N + A1
IF (/ZRN*A4*A3) /D4 = /A1*CARTPN + A1
IF (/ZRN*A4*A3) /D5 = A4
IF (/ZRN*A4*A3) /D6 = A4
IF (/ZRN*A4*A3) /D7 = A4
```

- パッド：各ポートの 8 本（引上げ 4.7 kΩ。押すと L）を、1 段目の 74LS377 で CPU の立上りごとに取り、2 段目の 74S374（出力はいつも出す。DR-214 の前は 74LS377）でもう 1 縁遅らせる。PORT の読出しは 2 段目（74S258 で反転して、押すと 1）。74LS688 が 1 段目と 2 段目を比べ、違えば EQAN・EQBN（P＝Q̄）が H になる。その縁で 2 段目が新しい値を取るので、保留（FA・FB）は PORT の新しい値が見える縁で立つ。1 段目の準安定は、74LS688 を通っても次の縁まで解ける時間が残る（09 の pad_eq）。ボタンの変化から PORT と保留まで最大 2 縁（250 ns）。チャタリングは消さない（エミュレータと同じ。ソフトが扱う）[P]。
- EXTRIG：拡張の端子から 74LS74 の 2 段（X1、X2）で取り、X1 が 1 で X2 が 0 の縁（立上り）で FE を立てる。EXTRIG の High と Low はそれぞれ 2 周期（250 ns）以上 [P]。EXTRIG は B 基板の Data Fabric の TRIGGER 4 にも入る（仕様書 §06）。
- 書込み：WQ は WSN を 1 縁遅らせたもの。W（WSN が L で WQ がまだ L の縁）は語の書込みの最初の縁（S4 の 1 クロック後の縁）だけで、そこで A4・A3 が 1 なら A1 で STATUS（W1C）か ENABLE を書く。同じ縁の保留の立ち上げは消去より勝つ。DTACK には、同じ縁で WSN を取る 74S74（U24）の /Q の写し WQF を使う（PAL の tCO 15 ns の代わりに 74S74 の 9 ns。DR-214）。WQF を 74S03 で AS と合わせて IODTKN に出し（ゲート A で ASN を反転して AS、ゲート B で WQF と AS の NAND。開放コレクタ）、68000 はその縁の後の立下りで DTACK を見る（1 ウェイト）。AS↑ で 74S03 が離し、DTACK はすぐ戻る。WSN が次の S0 の縁まで残っても（AS↑ は S7 の立下りの 70 ns 後まで）、W は WQ で 1 回に限られる。データは DS↓ の tDOSL（30 ns [V]）前に決まるので、WSN を S4 の縁で早めに取っても書込みは正しく、0 ウェイトになるだけ [V]（12）。
- IRQ は (FA∧EA)∨(FB∧EB)∨(FE∧EE) の 1 縁遅れで、74S03 のゲート C でレベル 1 の開放コレクタの線（引上げ。拡張の端子の IRQ も同じ線 [P]）に出す。エミュレータより最大 1 縁遅い。
- RSTN（RESET。74LS14 の残りで配る。hostbus.md §03）で、保留も許可も WQ も 0。RESET 命令は 124 クロックなので、その間の変化は保留に残らない。
- IRD：INPUT_IRQ_STATUS（A1＝0）は D0 FA、D1 FB、D2 MIDI（ACIA の IRQ̄ のレベル 5 の線 IRQ5N が L）、D3 FE、D4 カートリッジ（CARTPN が L。DR-095）、INPUT_IRQ_ENABLE（A1＝1）は D0 EA、D1 EB、D3 EE。ほかは 0。上位 8 bit は 74LS244 の 0。縁で替わる D0・D1・D3 は、IRD の SENN を /G にした 74S257（U23）が A1 で選んで出し、IRD は D2・D4–D7 だけを出す（PAL の 25 ns を通さない。DR-214）。
- 確かめたこと（`input_logic.py` の irq、seed 1）：CPU の立上りごとに IRQ・74LS377×4・74LS688×2・74LS74 を回し、68000 のバスサイクル（入力の窓の語・バイトの読み書き、ACIA、映像の窓の書込み、ほかのアクセス、内部の動作、AS の戻りが次の S0 の縁をまたぐもの）、パッドの変化（縁の直前の変化は 1 段目が古い値か新しい値かを乱数で取る）、EXTRIG、RESET を混ぜた 6 通り×20,000 縁（STATUS・ENABLE の書込み 1,811、保留を立てた縁 14,390）で、参照の算法（エミュレータの規則：見える PORT が替わった縁で保留を立て、書込みは 1 回で、立てるほうが勝つ。IRQ は 1 縁後）と縁ごとに同じ。WQF は縁ごとに WQ と同じで、WQF の DTACK は正しい語の書込みの S4 の 1 クロック後の立下りにだけ出る。EXTRIG の立上りを全部数える。IRD と 74S257 を合わせた読出しは入力の全部（4,096 通り）で意図した論理と同じ。

## 06　AXIS の掃引

```
; SEQ (PAL16R8A, CLK8)
/S2 := /RSTN + /S2*/S1 + /S1*/S0 + /S2*S0 + /S2*ES
/S1 := /RSTN + S2*/S1 + S2*S0 + /S1*/S0
/S0 := /RSTN + S2*/S1 + /S2*S1 + S2*/S0*/ES + S1*/S0*/ES + S2*/S0*/ASN + S1*/S0*/ASN
/ES := /EOC
/STRT := /RSTN + S2 + S1*/S0
/WE0N := RSTN*S2*S1*/S0*ES*ASN*/Q2
/WE1N := RSTN*S2*S1*/S0*ES*ASN*Q2
/INC := /RSTN + /S2 + /S1 + /S0
```

| 段（S2 S1 S0） | すること | 次 |
|---|---|---|
| SET2（000） | 番地の落着き | ST1 |
| ST1（001）、ST2（011） | START・ALE を H（STRT は WLO の最初の周期まで、3 周期 375 ns） | ST2、WLO |
| WLO（010） | EOC の L を待つ（変換が始まった印） | ES が L で WHI |
| WHI（110） | EOC の H（変換の終わり）と、AS の H を待つ | ES が H で AS が H なら WEL |
| WEL（111） | 74LS670 の /GW を 1 周期 L（WE0N か WE1N。Q2 で組を選ぶ） | INCH |
| INCH（101） | INC を H | SET1 |
| SET1（100） | INC↓ で 74LS393 の後半がチャネル Q2–Q0 を進める | SET2 |

- ADC0809（National、1982 年の Linear Databook p.8-60〜8-62 [D]）：クロックは 74LS393 の前半の QD（CLK8÷16＝500 kHz。ACIA と共用）。変換は 640 kHz で 90〜116 µs（57.6〜74.2 クロック）なので、500 kHz で 115〜148 µs。START の立上りから EOC↓ まで 8 クロック＋2 µs 以内。結果は EOC↑ の 1 クロック前に出る。制御の入力（START、ALE、ADD A〜C、CLOCK）は CMOS で VCC−1.5 V が要るので、4.7 kΩ で引き上げる。OE は +5 V に固定し、出力は 74LS670 だけに出す。REF(+) は +5 V、REF(−) は GND（コントローラの可変抵抗と同じ電源の比で読む）[P]。
- 番地 ADD C〜A はチャネル Q2–Q0、74LS670 の書込みの番地 WB・WA は Q1・Q0。チャネル q の結果は組 q÷4 の語 q mod 4 に入る。START と ALE は同じ線（STRT）で、ALE↑ で番地を取る。
- SEQ は AS が H の縁でだけ /GW を出す。AXIS の読出しは 0 ウェイトで、AS は S4・S6 の縁で L なので、74LS670 の出力は読出しの間に替わらない（S2 の縁で書いても、出力は S6 の後の立下りの前に落ち着く。09 の r_axis_we）。CPU は AXIS を待たずに読む。
- 1 チャネルは約 120〜175 µs（AS の待ちはバスエラーのサイクルで最大 67 クロック）で、8 チャネルを約 1.0〜1.4 ms で回る。可変抵抗を動かしてから AXIS に見えるまで、最大で掃引の 1 周 [P]。
- 確かめたこと（`input_logic.py` の seq）：SEQ・74LS393・ADC0809（EOC↓ と変換の時間は上の範囲の乱数、EOC が縁の直前に替われば ES はどちらも取りうる）・74LS670×4 を回し、CPU の AXIS の読出しを混ぜた 2 通り×40,000 縁（変換 74）で、語 q に IN(q) の結果が入る、START の幅 3 縁、ALE の 2 縁前に番地が替わり終わる、/GW は 1 縁で AS が L の縁には出ない、/GW↑ の後で番地が替わる。同じ語の書込みの間隔は最大 9,102 縁（1.14 ms）。RSTN でどの段からも SET2 に戻り、/GW・INC・STRT を下げる。

## 07　MIDI と ACIA

- HD6850（入力基板）：CS0 は DEC の ACS（入力の窓の 0x14〜0x17）、CS1 は +5 V、CS2̅ は 68000 の VMA̅、RS は A1、R/W は R/W、E は 68000 の E、D7–D0 は D15–D8。Tx CLK・Rx CLK は 74LS393 の QD（500 kHz。÷16 で 31,250 bit/s）。DCD̅・CTS̅ は GND。IRQ̅（開放ドレイン）はレベル 5 の線（引上げ）で、IRD が INPUT_IRQ_STATUS の bit 2 に読む [P]（台帳 MC6850.md §2）。
- MIDI OUT：Tx Data をヘッダで A に戻し、7407 の残りのゲート（hostbus.md §03。RESET・HALT で 2 個を使う）で、220 Ω×2 を通して DIN の 4・5 番に電流のループを出す [P]。
- MIDI IN：DIN の 4・5 番から 220 Ω とフォトカプラ PC900（シャープ。逆向きの 1N914 で守る）、出力を引き上げて Rx Data へ [P]（PC900 の 1985 年の資料は [V]）。
- VPA のサイクルの待ちはエミュレータの vpa_waits と同じ（hostbus.md §05）。

## 08　B 基板へのホストバスと拡張の窓

```
; BUF (PAL16L8A)
/BDEN = /IOAN*/A12*/A18*A17 + /IOAN*/A12*/A18*A16 + /IOAN*/A12*A18*/A17 + /PRGSN + /ASN*/A23*/A22*A21*A20
/EXPN = /ASN*/A23*/A22*A21*A20
/BDIR = RW
```

- BDEN は B 基板へのデータの 74LS245×2 の /G。B の窓（74LS138 の出力 1〜5 ＝ DOC、DSP bridge、ADPCM bridge、Temporal、Data Fabric）と、DSP のプログラムの窓（PRGSN）、拡張の窓の間だけ開く。BDIR は向き（R/W が L の書込みで H、A から B へ）。番地と制御の 74LS244×3 はいつも開く [P]。入力基板の AS と A6–A1 も、この 74LS244 の出力（BASN・BA6–BA1）から取る（68000 の AS と番地に載る負荷を減らす。遅れは 09 の r_axis_rs・w_release・w_wsn_off・seq_as に入れた。DR-203）。
- 拡張の窓は 300000–3FFFFF（1 MiB。仕様書 §05 の予約から）[P]（DR-164）。拡張の端子（左の側面）に、緩衝器を通した D15–D0（74LS245×2 を B と分け合う）、A12–A1・UDS・LDS・R/W・AS（74LS244×3）、A19–A13 と EXPN（拡張の 74LS244）、DTACK（IODTKN の線）、レベル 1 の IRQ、EXTRIG、RESET を出す。カードは EXPN の間に DTACK を返す。カードがなければ時間切れでバスエラー（エミュレータと同じ。エミュレータは拡張のカードを持たないので、registers.toml には窓を載せない）。
- 引上げ（OI-092）：IODTKN・IOVPAN・BRGN、レベル 1〜3 の割込みの線は 1 kΩ（A 基板）[P]。レベル 4（DOC の IRQ）は DOC 子基板の 4.7 kΩ だけ、レベル 5（ACIA の IRQ）は 10 kΩ（R32）、レベル 6・7 と ACRTC の DTACK・DONE は 4.7 kΩ（RN2）。レベル 4〜6 と ACRTC の線の出し手は MOS（IOL 1.6〜2.2 mA）で、1 kΩ では L が取れない（DR-203。前はレベル 1〜6 を 1 kΩ）。IODTKN を L にするのは開放コレクタ（74S03）と、許可の間だけ出す 3 ステートの PAL（DEC、VDC、ADC）で、同時に 2 つが出さない。戻りは開放コレクタが離してから 1 kΩ と線の容量で約 35 ns（09 の w_release、w_next）[V]。

## 09　時間の予算

時刻は、バスの側は S2 の立上り、レジスタの側は CPU の立上り（CLK8）から（ns）。CPU の半周期 62.5。68000 は hostbus.md §09 と同じ（tCHSL 0〜60、tCLAV 70、tCLSH 70、tDICL 15、tASI 20、tSHDAH 245、tVMLEH 200）に、書込みのデータ（S3 の立下り＋tCLDO 70。台帳になく [V]）。PAL の A 品は tPD 25、tCO 15、tSU 25（tCO の最小は 0）。ADEC0 25、74LS138 の /G2A→Y 38、74S11 7.5（hostbus.md §09）。TTL は TI の 1981・1985 年の本の最大値（74S03 7.5、74LS377 CLK→Q 27・tSU 20、74S258 データ 6・許可 21、74LS74 CLK→Q 40・tSU 20、74LS244 データ 18・許可 30、74LS670 読出しの番地→Q 45・許可 40・/GW→Q 50・/GW の幅 25、74LS393 A→QD 60、74LS688 P→P＝Q 30 [D TITTL85V2 p.3-1301]。DR-214 で足した 74S257 のデータ→Y 7.5・選択 15・許可 21 [D TITTL85V2 p.3-861]、74S374 の CLK→Q 17・tSU 5 [D TITTL85V2 p.3-1026, p.3-1027]、74S74 の CLK→Q 9・tSU 3 [D TITTL85V2 p.3-303]）。ADC0809 は tWS・tWALE 200、番地のセットアップ 50。MC6850（1 MHz 品）は tAS・tCS 80。引上げの立上りは 1 kΩ で 35、ADC の制御の 4.7 kΩ で 40 [P]。入力基板とのコネクタと配線の遅れは 3 [P]。`py tools/input/input_logic.py --budget` で同じ値を出す。

| 記号 | 経路 | 使える時間 | 遅れ | 余裕 |
|---|---|---|---|---|
| r_dtack | 読出しの DTACK：AS（S2＋tCHSL）→ ADEC0 → 74LS138 → DEC（IODTKN）→ 74S11 → 68000（S4 の立下り、tASI） | 187.5 | 178.5 | 9.0 |
| r_vpa | ACIA の VPA：同じ道 → DEC（IOVPAN）→ 74S11 → 68000（S4 の立下り、tASI）。書込みも同じ | 187.5 | 178.5 | 9.0 |
| r_port | PORT：2 段目の 74S374（CLK8↑＋tCO）→ 74S258 → 68000（立下り、tDICL）。毎縁で替わりうる | 47.5 | 29.0 | 18.5 |
| r_port_en | PORT：PRDN（S2 から）→ 74S258 の /G → 68000（S6 の後の立下り、tDICL） | 297.5 | 175.0 | 122.5 |
| r_axis | AXIS：AX0N・AX1N（S2 から）→ 74LS670 の /GR → 68000（tDICL） | 297.5 | 194.0 | 103.5 |
| r_axis_rs | AXIS：A2・A1（S0 の立下り＋tCLAV ＝ S2−62.5＋70）→ 74LS244 → 74LS670 の RA・RB → 68000（tDICL） | 297.5 | 76.5 | 221.0 |
| r_axis_we | AXIS：SEQ が AS の H を見た縁（S2 の縁が最後）の /GW↓（tCO）→ 74LS670 の出力 → 68000（S6 の後の立下り、tDICL） | 297.5 | 71.0 | 226.5 |
| r_status | STATUS・ENABLE：IRQ の保留（CLK8↑＋tCO）→ 74S257（U23）→ 68000（立下り、tDICL） | 47.5 | 28.5 | 19.0 |
| r_status_en | STATUS・ENABLE の許可：ZRN（S2 から）→ IRD（SENN）→ 74S257 の /G → 68000（S6 の後の立下り、tDICL） | 297.5 | 200.0 | 97.5 |
| r_status_sel | STATUS・ENABLE の選択：A1（S0 の立下り＋tCLAV ＝ S2−62.5＋70）→ 74LS244 → 74S257 の S → 68000（tDICL） | 297.5 | 46.5 | 251.0 |
| r_zero | 上位 8 bit の 0：ZRN（S2 から）→ 74LS244 の /G → 68000（tDICL） | 297.5 | 184.0 | 113.5 |
| w_wsn | 書込みの WSN：UDS・LDS（S4＋tCHSL）→ DEC → IRQ・74S74（次の CPU の立上り、IRQ の tSU） | 100.0 | 88.0 | 12.0 |
| w_dtack | 書込みの DTACK：WQF（74S74、CLK8↑＋tCO）→ 74S03 → IODTKN → 74S11 → 68000（その立下り、tASI） | 42.5 | 30.0 | 12.5 |
| w_release | DTACK の戻り：AS↑ → 74LS244 → 74S03（AS）→ 74S03（IODTKN）→ 引上げ（tSHDAH） | 245.0 | 71.0 | 174.0 |
| w_next | 次のサイクル：前の書込みの WQF が S2 の縁（＋tCO）まで残り、新しい AS と 74S03 で重なると DTACK にひげが出うる。ひげの終わり（WQF↓ → 74S03 → 引上げ → 74S11）が S4 の立下り（tASI）より先 | 167.5 | 65.0 | 102.5 |
| w_wsn_off | WSN の戻り：AS↑（S7 の立下り＋tCLSH）→ 74LS244 → DEC → 次の S2 の縁（tSU）。WQ と W がその縁で落ちる | 162.5 | 116.0 | 46.5 |
| w_data | W1C・許可のデータ：D（S3 の立下り＋tCLDO 70）→ IRQ（S4 の 1 クロック後の立上り、tSU） | 162.5 | 73.0 | 89.5 |
| pad_eq | パッド：1 段目の 74LS377（tCO）→ 74LS688 → IRQ（次の縁、tSU）。残りが準安定の解ける時間 | 100.0 | 57.0 | 43.0 |
| pad_s2 | パッド：1 段目の 74LS377 → 2 段目の 74S374（tSU） | 120.0 | 27.0 | 93.0 |
| x_sync | EXTRIG：74LS74 の X1（tCO）→ IRQ・X2（次の縁、tSU） | 100.0 | 40.0 | 60.0 |
| irq_out | IRQ（tCO）→ 74S03 → レベル 1 の線 → 74LS148（CPU は命令の境で見る。遅れは 1 縁に収まる） | 125.0 | 25.5 | 99.5 |
| seq_es | EOC → ES（準安定の解ける時間の残り）→ S2–S0（次の縁、tSU） | 100.0 | 15.0 | 85.0 |
| seq_as | AS（CLK8↑＋tCHSL）→ 74LS244 → SEQ（次の縁、tSU） | 100.0 | 81.0 | 19.0 |
| seq_ale | INC↓（tCO）→ 74LS393（→ QC）→ 引上げ → ADC の ADD → ALE↑（2 縁後、ts） | 200.0 | 115.0 | 85.0 |
| seq_start | START・ALE の幅（3 縁。立上りは tCO の最大と引上げ、立下りは tCO の最小 0）≧ tWS・tWALE | 320.0 | 200.0 | 120.0 |
| seq_we | 74LS670 の /GW の幅（1 縁）≧ tw | 110.0 | 25.0 | 85.0 |
| acia_cs | ACIA の CS2̄ ＝ VMA̅：VMA↓ → E↑（tVMLEH）≧ tCS。CS0（ACS）と RS は AS の後すぐ | 200.0 | 80.0 | 120.0 |

- 余裕の薄いところは、読出しの DTACK と VPA（9.0）、書込みの WSN（12.0）、書込みの DTACK（12.5）。
- 表の値は資料の試験の負荷での遅れ。配線と入力の容量の分の遅れを足すと（`py tools/schematic/loadtime.py`。pcb.md §05 の 9）、D バス（約 230 pF）を駆動する分と、入力基板の CLK8（A の U1B の CLK8I。hostbus.md §03）が 68000 の CLK より遅れる分が加わる。DR-214 の前は、STATUS・ENABLE（1.5 ns。保留が S6 の縁で替わると、IRD を通って S7 の立下りに間に合うか）、PORT（8.5）、書込みの DTACK（6.5）の 3 行がこれで −6.4・−2.4・−1.5 ns になった（OI-139）[P]。そこで、縁で替わる値の道から遅い部品を外した。STATUS・ENABLE の D0・D1・D3 は IRD（PAL の 25 ns）の代わりに 74S257（7.5 ns）、PORT の 2 段目は 74LS377（27 ns）の代わりに 74S374（17 ns）、書込みの DTACK は IRQ の WQ（tCO 15 ns）の代わりに 74S74 の写し WQF（9 ns）。読出しの間は保留と 2 段目を替えない形は、IRQ に入力の空きがなく、保留の立つ縁も変わる（エミュレータを変える）ので採らなかった。引き直した盤で、負荷の分を足した余裕は +8.2・+7.4・+4.3 ns [P]。
- START・ALE は、はじめ 2 周期にしたが、引上げの立上り（40 ns）と tCO の差で 195 ns になり、tWS の 200 ns に足りなかった。3 周期にした（LOG-25）。

## 10　エミュレータとの関係と確かめ方

- エミュレータ（console.rs）は、04・05 の規則に合わせた（DR-164）：
  - 入力の窓の語の書込みは 1 ウェイト（前は 0）。映像の窓の書込みの 1 ウェイトは変わらない（DTACK の出どころが WQ に替わった）。
  - ACIA の奇数番地（0x15・0x17）のバイトの書込みを受ける（VPA）。読出しは前と同じく UDS だけ。
  - RESET 命令（`peripheral_reset`）で、入力の許可に加えて保留（STATUS の bit 0・1・3）も 0 にする。
- 回路とエミュレータの違い（emulator.md に書く）：
  - パッド：エミュレータは `set_ports` のときにすぐ見え、その時に保留を立てる。回路は 2 縁（250 ns）遅い。
  - AXIS：エミュレータは書いた値がすぐ見える。回路は掃引の 1 周（約 1.0〜1.4 ms）まで遅れ、値は ADC の量子化（1 LSB の誤差）を含む。
  - 割込み：回路は保留と許可の 1 縁後にレベル 1 を出す。エミュレータはすぐ。
  - EXTRIG：エミュレータに出どころがない。回路は立上りを 2 段で取る。
- 結果：全体の指紋（`fingerprint`、240 フレーム×3）は 8db65938bcb2beff から 5270094602bfd11c になった（入力の窓の書込みの待ち）。
- `py tools/input/input_logic.py`（seed 1）：DEC（8,192 通り）・IRD（4,096 通り）・BUF（4,096 通り）は入力の全部の組合せで意図した論理と同じ。SEQ のリセット（256×4 通り）。割込み（05）と掃引（06）の乱数の試験。時間の予算（09）の 25 の経路に負の余裕がない。
- 式をわざと変えると（ACIA に DTACK を出す、ACIA の奇数番地の読出しに VPA を出す、STATUS の MIDI のビットを反転する、拡張の窓を AS で切らない、W1C のデータのビットを取り違える、RESET で FE を消さない、許可を最初の縁より後にも書く、WQ を保つ、AS が L の縁で 74LS670 に書く、START を 2 周期にする、SEQ をリセットで戻さない）食い違いが出る（`test_input.py` の 19 件のうち 11 件）。
- エミュレータの試験：tests/console.rs の `input_window_follows_the_circuit`（窓の待ち、バイトのバスエラー、映像の窓の書込みの 1 ウェイト、ACIA の奇数番地の書込み、RESET）と、tests/regmap.rs（ACIA の奇数番地の書込みは通る）。
- 部品ごとの Verilog の模型（`tests/hostbus_hdl/input.v`。DR-166）：PAL の 5 個は `input.pal` から生成し（`input_logic.py --verilog`）、11 の部品表のうち ACIA・PC900・MIDI の 7407・番地と制御の 74LS244（いつも開く）・拡張の 74LS244 を除く部品をつなぎ、CPU・メモリ部と Staging RAM・文字 ROM の部の模型と合わせて回す。ACIA は入れず、その VPA と選択は DEC の出力で見る。ADC0809 の模型は理想の変換で、量子化の誤差は扱わない [V]。EOC の遅れと変換の時間は CLOCK の数の乱数にした。エミュレータの記録（`hostbus_trace`）に、パッドと AXIS の変化と RESET 命令の行を足し、入出力の部の乱数の筋書き（random_input）を足した。試験台は入力の窓と映像の窓のレジスタの語の書込みに答えず、回路が出す DTACK・VPA を 68000 の側で見る。
- 比べること：サイクルの終わり（入力の窓の読出しの 0 ウェイト、書込みの WQ の 1 ウェイト、ACIA の VPA、答えのない番地とバイトのバスエラー）、入力の窓の読んだ値（16 bit）、STATUS を読む時のレベル 1 の線（保留と許可の AND）、ACIA の読出しで D に誰も出さないこと、B 基板の側の 74LS245 を通った値（窓 1〜5 と DSP のプログラムの窓の読出し、書込み、拡張の窓の書込み）、解読の BDEN・BDIR・EXPN・ACS、開放コレクタの線の重なり、ADC0809 の START・ALE の幅と番地のセットアップ。上の違いのうち比べ方に入れたのは AXIS の遅れだけで、替えてから 14,000 クロック（1.75 ms）の間は前の値も認める。パッドの 2 縁と割込みの 1 縁は、次のバスサイクルがデータを取る縁より前に済む [P]。
- 結果（DR-166）：記録 8、バスサイクル 334,480 で食い違い 0。random_input は 15,796 サイクルで、入力の窓の読出し 3,470（STATUS を読む時にレベル 1 が出ていたもの 294、AXIS を前の値で認めたもの 277）、パッドの変化 512、AXIS の変化 155、RESET 命令 58、ADC の変換 471、B 基板の側の読出し 1,129・書込み 583。エミュレータは変えていない。PAL の式をわざと変えた模型（書込みの DTACK を出さない、RESET で FA を消さない、DSP のプログラムの窓で BDEN を開かない、STATUS の bit 2 を逆にする）は食い違う（`tests/hostbus_hdl/test_hostbus_hdl.py`）。DR-214 で 74S257・74S374・74S74 に替えた後も、記録 8、バスサイクル 334,475 で食い違い 0。書込みの DTACK は PAL の外の 74S74 になったので、わざと変える式は、書込みの DTACK の代わりに 74S257 の許可 SENN から A3 を落とすものにした。

## 11　部品表

| 部品 | 数 | 役目 | 基板 |
|---|---|---|---|
| PAL20L8A | 2 | DEC、IRD | 入力 |
| PAL20R8A | 1 | IRQ | 入力 |
| PAL16R8A | 1 | SEQ | 入力 |
| 74LS377 | 2 | パッドの 1 段目 | 入力 |
| 74S374 | 2 | パッドの 2 段目（DR-214） | 入力 |
| 74LS688 | 2 | パッドの変化の検出 | 入力 |
| 74S258 | 2 | PORT の読出し | 入力 |
| 74S257 | 1 | STATUS・ENABLE の D0・D1・D3（DR-214） | 入力 |
| 74S74 | 1 | 書込みの DTACK の WQF（1 個余る。DR-214） | 入力 |
| 74LS670 | 4 | AXIS | 入力 |
| 74LS244 | 1 | 上位 8 bit の 0 | 入力 |
| 74LS393 | 1 | 500 kHz（ADC・ACIA）、チャネル | 入力 |
| 74LS74 | 1 | EXTRIG の 2 段 | 入力 |
| 74S03 | 1 | AS、書込みの DTACK、レベル 1（1 個余る） | 入力 |
| ADC0809 | 1 | 8 チャネルの A/D | 入力 |
| HD6850 | 1 | ACIA | 入力 |
| PAL16L8A | 1 | BUF | A |
| 74LS244 | 1 | 拡張の A19–A13・EXPN | A |
| PC900 | 1 | MIDI IN | A |
| 74LS245・74LS244 | 2・3 | B 基板へのホストバス（hostbus.md §11） | A |
| 抵抗 | 約 30 | パッドの引上げ 16（4.7 kΩ の集合抵抗 2）、ADC の制御の引上げ 5（4.7 kΩ）、AS の引上げ 1（1 kΩ）、MIDI 3（220 Ω）と引上げ 1、割込みの線と IODTKN・IOVPAN・BRGN の引上げ（1 kΩ） | 入力・A |
| ヘッダ | 1 組 | 2×30 ピン級（A と入力基板） | 入力・A |

- 入力基板の回路図（DR-181）：番号は模型の u1–u21 のまま U1–U21、ACIA が U22。足したものは、ヘッダ J1（2×30 のソケット）、コントローラの端子の代わり J2・J3、パッドの引上げ RN1・RN2（4.7 kΩ×8 の集合抵抗）、ADC の制御の引上げ R1–R5（4.7 kΩ）、AS の引上げ R6（1 kΩ）、+5 V の 22 µF×2、0.1 µF のパスコン×22。部品は 57。回路図は `hardware/pcb/input`、起こし方は pcb.md §05 の 6。DR-214 で模型の usel（74S257）・uwq（74S74）を U23・U24 として足し、パスコンは C32・C33。部品は 61。
- A の側の回路図（DR-185）：BUF と B へのデータの 74LS245×2 は U75–U77（模型では `input.v` の module `inp_a` に分け、A の最上位の模型 `tests/amain_hdl` も使う）、番地と制御の 74LS244×3 と拡張の 74LS244 は U78–U81。入力基板とのヘッダは J6（入力基板の J1 を写す）。MIDI IN は DIN-5（J9）から 220 Ω で PC900（U206）、LED に逆向きの 1N914、出力を 1 kΩ で引上げ。MIDI OUT（J10）は 4 番を 220 Ω で +5 V、5 番を 220 Ω で 7407 の 3 個目。拡張の端子は形が決まるまで 2×40 の代わり（J8。OI-124）。

## 12　未確定の点

課題台帳は OI-117（入力基板と入力の回路）。A 基板の面積は OI-113。

- [V] WSN は DS↓（S4＋tCHSL）から DEC を通るので、IRQ が S4 の縁で取らないことは、tCHSL の最小（0 ns）、DEC の最小の遅れ、入力基板への CLK8 の遅れ、PAL の保持時間に頼る（hostbus.md §12 の BCT と同じ）。S4 の縁で取っても、データは DS↓ の tDOSL 前に決まるので書込みは正しく、0 ウェイトになる。ただし縁で取るかどうかが PAL の中のフリップフロップで分かれると、書込みが 0 回か 2 回になりうる。DR-214 の後は、同じ縁で WSN を取る 74S74（WQF。tH 2 ns）と IRQ の WQ が分かれても、DTACK と書込みの縁がずれる。tDOSL（30 ns）は台帳になく、M68 p.8-4 で確かめる。
- [V] 読出しのデータの保持：PORT・STATUS は CPU の立上りで替わりうるので、tCO の最小を 0 とすると、DS↑（次の S0 の縁から最大 7.5 ns）より前に替わりうる。68000 は S6 の後の立下りでデータを取るので害はないと見る。映像の LINE・VIDEO_IRQ も同じ。
- [V] STATUS・ENABLE の読出しの余裕（1.5 ns）。DR-214 で 19.0 ns にした。
- [V] ADC0809 のアナログの入力の保護とフィルタ（直列の抵抗、コンデンサ、ダイオード）、REF の作り方とノイズ、コントローラの可変抵抗の値。回路図の ADC0809 の足の並び（National の並び。台帳に足の番号がない。OI-123）。
- [V] パッドの入力の保護（直列の抵抗、静電気）とコントローラの端子の形（保留。仕様書 §09）。
- [V] 入力基板の大きさ・高さと、下の A の部品の高さ。B の下面の出っ張り。
- [V] PC900 の 1985 年の資料と、MIDI の電流のループの値（MIDI 1.0 の原典は未照合。台帳 MC6850.md §2）。
- [P] 拡張の窓の番地（300000–3FFFFF）と端子のピン、レベル 1 の共用（OI-091 の案 (b) に近いが、INPUT_IRQ_STATUS にビットは足さず、状態は拡張のカードの側に置く。BIOS の既定の処理は OI-091）。拡張のカードの DTACK の時刻は決めない（時間切れの前に返せばよい）。
