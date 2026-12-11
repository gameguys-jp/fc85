# A 基板の Staging RAM・文字 ROM の部の回路（最終試作機）

v0.2（2026-12-01）。DR-155〜DR-157。PAL の式は `tools/staging/pal/staging.pal`、確かめる道具は `tools/staging/staging_logic.py` と部品ごとの HDL の模型 `tests/hostbus_hdl`（CPU・メモリ部と合わせて組む）。

## 01　前提と範囲

- board.md §02 の「Staging RAM・文字 ROM」のブロック（Staging RAM 64 KiB、文字 ROM 32 KiB と、番地の切替・ラッチ・緩衝器・調停）の回路を、ピンまで決める。CPU の側の DTACK と、書込みに使う X のスロット（XWN）は [hostbus.md](hostbus.md) §05・§08 で決めた。
- 元にする決まり：仕様書 §05（アドレスマップ、Character ROM、AV staging RAM）・§06（port 0、port 9）、DR-024（Staging の時分割）、DR-031（文字 ROM の調停）、DR-046（port 0 のバイトレーン）、DR-152（Staging の書込みの待ち）。B 基板の側（STB0 の RQ0N・RQ9N、OP、PA、FD、U45–U47、IL）は [fabric.md](fabric.md) §07・§08。
- 書き方と時刻は hostbus.md §01 と同じ。16 MHz の縁 n を、スロット k＝n div 4 と位相 q＝n mod 4（q0 がスロットの頭）に分ける。k が偶数のスロットが S（Fabric。port 0 はここだけ）、奇数が X（CPU）（DR-024）。h_q は q の縁の後の 16 MHz の立下り（74S04 で反転した C16N の立上り）で、発振器のデューティを 45〜55 % とすると q の縁の 28.1〜38.9 ns 後（74S04 の遅れを含む）[V]。
- PCB v1 の合格の条件（pcb.md §03）の 1（ピンまで決まった回路）と 3（時間の予算）にあたる。2（HDL の模型とエミュレータの一致）は 07 で確かめた（DR-157）。

## 02　構成

| 部分 | 部品 | 役目 |
|---|---|---|
| Staging RAM | HM6264P-10×8 | 64 KiB。16 bit×32K 語を 4 バンクに分け、各バンクは上位バイト（D15–D8）と下位バイトの 2 個 |
| 番地の切替 | 74S158×4、74S04 | CPU の A15–A1 と Fabric の PA15–PA1 を SEL で選ぶ（03） |
| CPU の側 | 74S373×2、74LS245×2、74S32 | 読出しのラッチ、書込みの緩衝器、書込みの WE（03） |
| Fabric の側 | 74S373×2、74S244×2、74S74×2、74S11 | FD のラッチ、書込みの緩衝器、WE を半周期延ばす 74S74 と WE の合わせ（03） |
| Staging の制御 | STC（PAL16R8A） | 番地の切替、ラッチ、RAM の /OE、緩衝器、WE の窓（03） |
| 文字 ROM | MBM27256-20 | 32 KiB。上位バイトレーン（04） |
| 文字 ROM の番地と出力 | 74S157×4、74LS245、74LS373、74LS244 | CPU の A15–A1 と Fabric の PA14–PA0 を MS で選ぶ。ROM から FD の上位へ、CPU の読出しのラッチ、D7–D0 の $FF（04） |
| 調停 | CRA（PAL16R8A） | port 9 と CPU の取り合い、文字 ROM の DTACK、ROM と FD のラッチの FD への出力（04） |

- PAL は 2 個で、どちらも 16 MHz の縁（C16）ごとに動く。位相は CLK8 と BCT の F1・F0 から読み、カウンタを持たない（03）。
- つなぎの部品（PAL・TTL）は 26 個（Staging 18、文字 ROM 8）、メモリは 9 個。board.md §02 の見積り（約 10）の 2.5 倍になった。見積りは調停を数え、番地の切替・ラッチ・緩衝器を数えていなかった（DR-155、LOG-20）。D7–D0 の $FF の 74LS244 は DR-203 で足した。
- CPU の番地（A15–A1）は、CPU・メモリ部の 74S244 で緩衝した LA で受ける（hostbus.md §02。DR-203）。
- ADEC1（hostbus.md §04）が、CPU の読出しのラッチの /OE（SOEN：Staging∧AS∧読出し、CROEN：文字 ROM∧AS∧読出し）を出す。文字 ROM の DTACK は ADEC1 の W1N から外し、CRA が出す（05）。

## 03　Staging RAM

```
; STC (PAL16R8A, 16 MHz)
/SEL := /CLK8*F0*F1 + /SEL*CLK8 + /SEL*/F0
/LE2 := CLK8 + F0
/ROEN := /CLK8*/F0*/F1*/RQ0N*/OPW + CLK8*/F0*F1*XWN + CLK8*F0*/ROEN + /CLK8*/F0*F1*/ROEN
/CWBN := CLK8*/F0*F1*/XWN + CLK8*F0*/CWBN + /CLK8*/F0*F1*/CWBN
/CWEN := CLK8*/F0*F1*/XWN + /CLK8*/F0*F1*/CWEN
/FWBN := /CLK8*/F0*/F1*/RQ0N*OPW + CLK8*F0*/FWBN
/FWUN := /CLK8*/F0*/F1*/RQ0N*OPW*OPWORD + /CLK8*/F0*/F1*/RQ0N*OPW*/PA0
/FWLN := /CLK8*/F0*/F1*/RQ0N*OPW*OPWORD + /CLK8*/F0*/F1*/RQ0N*OPW*PA0
```

### 位相

- 縁の前の CLK8・F1・F0 から位相を読む。q0＝/CLK8·F0、q1＝CLK8·/F0、q2＝/CLK8·/F0、q3＝CLK8·F0。BCT は CPU の立上り（偶数の縁）で F を進めるので、q0 の縁ではまだ前の枠の値で、S の q0 は F1＝1、S の q1〜q3 は F1＝0（X は逆）。
- BCT の出力（偶数の縁＋t_div＋tCO）は次の縁で見る（余裕 13.5 ns。06）。リセットの後、BCT の枠と Fabric の TIM はそろって始まる（hostbus.md §03）。STC と CRA は RESN を見ず、電源投入のどの値からも 1 枠で落ち着く（07）。

### 番地とバンク

- SEL（74S158 の選択。High で CPU）：X の q0 の縁で上げ、S の q0 の縁で下げる。S の間は Fabric の PA15–PA1、X の間は CPU の A15–A1。
- 74S158 は反転の出力で、RAM の番地の線には反転したまま入れる。CPU と Fabric は同じ 74S158 を通るので、語の置き場所が入れ替わるだけで、どちらから見ても同じ語になる [P]。
- 15 本のうち 13 本（A13–A1、PA13–PA1）を RAM の A12–A0、上の 2 本をバンクにする。バンクの 2 本は 74S04 で正の線も作り、反転と正の線で各バンクの /CS1 と CS2 を直接選ぶ（HM6264 は選択の端子が 2 本あるので、解読の部品が要らない）。74S04 のもう 1 個は C16N（74S74 の時計）で、3 個が余る。74S158 の 16 本目は使わない。

### CPU の読み書き（X のスロット）

- 読出し：RAM の /OE（ROEN）を X の q1 の縁から次の S の q0 の縁まで出す（XWN が High のとき）。CPU の読出しのラッチ（74S373×2）は LE2（q2 の縁から q3 の縁まで High）で、X の q3 で閉じ、次の S の q2 まで保つ。/OE は ADEC1 の SOEN。68000 がデータを取る立下りは、at mod 4 ＝ 0・2・3 では X の q3 の縁、1 では次の S の q1 の縁で、どちらもラッチが X の値を出している間（hostbus.md §08 の待ち 0、0、2、1）。
- 書込み：BCT の XWN（X の頭で AS を見た書込み。hostbus.md §08）を q1 の縁で見て、書込みの緩衝器（74LS245×2。CPU の D15–D0 から SD へ）を X の q1 から次の S の q0 まで（CWBN）、WE の窓（CWEN）を q1 から q3 まで出す。上位・下位の WE は CWEN と UDS・LDS の OR（74S32）で、74S11 で Fabric の WE と合わせる。この X では RAM の /OE を出さない。
- WE は q3 の縁で戻り、番地（SEL）は次の S の q0 で変わる（tWR の余裕 28.5 ns）。
- CPU が RAM に触れる X は、S0 の CPU クロック at の位置（at mod 4）で決まる。読出しは 68000 がデータを取るときにラッチが出している X で、at÷4×2 から 1、1、3、3 スロット先。書込みは S2 の縁の後に AS を最初に見る X の頭で、1、3、3、3 スロット先。その前の S のスロットの Fabric の書込みは CPU に見え、後の S の読出しは CPU の書込みを見る（DR-157）[P]。

### Fabric の読み書き（S のスロット）

- 要求：B 基板の STB0 の RQ0N（port 0）と、OP の向き（OPW）・幅（OPWORD）、PA の bit 0（PA0）。RQ0N は q0 から 82 ns 後に決まるので（fabric.md §07）、q2 の縁でだけ見る（余裕 18 ns）。PA は q0 から 70 ns 後に決まる。
- 読出し：q2 の縁で RAM の /OE を出し、X の q0 で戻す。FD のラッチ（74S373×2）は、LE2 を 74S74 で C16N の立上りに取り直した FDLE（h2 から h3 まで High）で、h3 で閉じる。ラッチの出力は CRA の FDOEN（q2 の縁から次の q0 の縁まで。04）で FD に出し、B 基板の U45–U47 を通って IL（74LS377）が X の頭の SCLK で取り込む（余裕 16 ns）。RAM の /OE と SEL は同じ X の q0 で替わるので、ラッチがなければ IL の保持が取れない。
- 書込み：q2 の縁で書込みの緩衝器（74S244×2。FD から SD へ）を X の q0 まで出し（FWBN）、バイトレーンの WE（FWUN・FWLN）を q2 から q3 まで出す。語は両方、8 bit は PA0 で偶数が上位、奇数が下位（big-endian。DR-046）。
- 要求が q2 でしか分からず、番地は X の q0 で CPU に替わるので、q2 から q3 の WE は約 40 ns で tWP（60）に足りない。WE を 74S74 で h3 まで延ばす（取り直した値と元の値を 74S11 で AND。3 つ目の入力は CPU の WE）。Low の間は q2＋tCO から h3＋74S74 の遅れまでで、tWP に 8.1 ns の余裕。HM6264-12（tWP 70）では 1.9 ns 足りないので、HM6264P-10 にした（DR-155）。

### SD の線の出し手

| 出し手 | 許可 | 期間 |
|---|---|---|
| RAM（Fabric の読出し） | ROEN | S の q2 から X の q0 |
| 74S244（Fabric の書込み） | FWBN | S の q2 から X の q0 |
| RAM（CPU。書込みの X を除く） | ROEN | X の q1 から次の S の q0 |
| 74LS245（CPU の書込み） | CWBN | X の q1 から次の S の q0 |

- 替わり目は X の q0〜q1 と S の q0〜q2 で、2 つが同時に出ない。X の q1 で CPU の書込みの緩衝器が出るとき、Fabric の読出しの RAM は X の q0 で /OE が戻ってから tOHZ（35 ns）以内に離れる（余裕 12.5 ns）。
- WE の間は RAM の /OE を出さない（CPU の書込みの X、Fabric の書込みの S）。

## 04　文字 ROM と調停

```
; CRA (PAL16R8A, 16 MHz)
/MS := /CLK8*/F0*RQ9N + CLK8*/F0*K0 + /MS*CLK8 + /MS*F0 + /MS*RQ9N
/K1N := /MS*/K1N*/CLK8*/ASN*/CROMN*F0 + /MS*/K1N*/CLK8*/ASN*/CROMN*RQ9N
+ /MS*K0*/CLK8*/ASN*/CROMN*F0 + /MS*K0*/CLK8*/ASN*/CROMN*RQ9N
+ /MS*/K1N*CLK8*AQ + /MS*K0*CLK8*AQ
/K0 := /MS*K1N*K0*/CLK8*/ASN*/CROMN*F0 + /MS*K1N*K0*/CLK8*/ASN*/CROMN*RQ9N + /MS*K1N*K0*CLK8*AQ
+ MS*CLK8*/F0*K0 + MS*/CLK8*/F0*RQ9N + /MS*/CLK8*/F0*/RQ9N
+ MS*/K0*CLK8 + MS*/K0*F0
/AQ := /CLK8*ASN + /CLK8*CROMN + CLK8*/AQ
/CLE := /MS*/K1N*K0*/CLK8*/ASN*/CROMN*F0 + /MS*/K1N*K0*/CLK8*/ASN*/CROMN*RQ9N
+ /MS*/K1N*K0*CLK8*AQ + /CLE*CLK8 + /CLE*/ASN*/CROMN
/DTKN := /MS*/K1N*K0*/CLK8*/ASN*/CROMN*F0 + /MS*/K1N*K0*/CLK8*/ASN*/CROMN*RQ9N
+ /CLE*/CLK8*/ASN*/CROMN + /DTKN*CLK8
/RBOEN := /CLK8*/F0*/RQ9N + /RBOEN*CLK8
/FDOEN := /CLK8*/F0*/RQ0N*/OPW + /FDOEN*CLK8
```

### 文字 ROM の線

- 文字 ROM（MBM27256-20、200 ns）の /CE・/OE は接地し、出力は ROM だけの線（74LS245 と 74LS373 の入力）に出したままにする [P]。番地は 74S157×4（反転しない）で、MS が High なら Fabric の PA14–PA0、Low なら CPU の A15–A1。
- Fabric の読出し（port 9）は 2 スロットで、2 スロット目が SD（fabric.md §07）。RQ9 のあるスロットの q2 の縁で RBOEN を出し、ROM の値を 74LS245 で FD の上位（D15–D8）に次の q0 まで出す。IL が取り込むのは 2 スロット目の後の SCLK（余裕 38 ns）。
- CPU の読出し：74LS373（LE＝CLE。High で通す）を通して D15–D8 に出す。/OE は ADEC1 の CROEN。D7–D0 は 74LS244（入力を +5 V につなぎ、/G は CROEN）が $FF を出す（エミュレータと同じ）[P]。前は引上げの抵抗（4.7 kΩ）だけで $FF にしていたが、Boot ROM の IOL に重く、軽い抵抗では線の容量（約 240 pF）を読出しの間に上げられないので、緩衝器にした（DR-203。D7–D0 には直流の助けの 22 kΩ が残る。hostbus.md §02）。書込みは DTACK を返して捨てる（DR-052 (2)）。

### 調停の規則

- CPU の要求（AS∧CROM）は偶数の縁でだけ見る（AS は CPU の立上りから t_div＋tCHSL で変わる。hostbus.md §02）。AQ は偶数の縁の値を次の奇数の縁まで持つ。
- MS（Fabric が ROM の番地を持つ）：q2 の縁で RQ9 なら立てる。2 スロット目の q2 の縁で RQ9 が続けば印（SEC。MS の間は K0 をこれに使う）を立て、その次の q1 の縁で下ろす。q0 ではなく q1 なのは、IL が q0 の縁で FD を取り込む間、ROM の番地を変えないため。2 スロット目の q2 で RQ9 がなければ（STOP か PORT_RESET で切れた読出し）、その縁で下ろす。
- K（K1・K0。K1N は反転）：CPU に戻してからの縁の数。MS を下ろした縁で 0 にし、CPU の要求がなければ 1 で止まる。要求のある縁ごとに 1 増え、3 の次の要求のある縁でラッチを閉じる（CLE を Low）。ただし q2 の縁で RQ9 なら Fabric が先で、MS を立てて K を 0 にする（閉じない）。
- 4 つの縁を数えるのは、MS を下ろしてから ROM の値が 74LS373 に届くまでに 235 ns かかるため（06）。取り合いがなければ、要求が見える縁（e0＋4）で K は 1 なので、e0＋6 で閉じる。
- DTKN：閉じた縁が偶数ならその縁で、奇数なら次の偶数の縁で出す（68000 はその次の立下りで認識する）。閉じた後、AS が戻ってからの偶数の縁で CLE と DTKN を戻す。
- RBOEN・FDOEN：q2 の縁で RQ9（RBOEN）、RQ0∧読出し（FDOEN。03）を見て出し、次の q0 の縁で戻す。IL は q0 の縁で取り込み、その保持は FD の線の容量と U45 の替わりの遅れに頼る [V]（09）。FDOEN は STC の出力が埋まっているので CRA に置いた。

### 待ち

S0 の縁を e0（＝2at）、閉じた縁を c とすると、DTACK の縁は L＝c＋(c mod 2) で、待ちは w＝(L−e0−4)／2。

| 場合 | 待ち w |
|---|---|
| 取り合いなし | 1（どの位相でも。Boot ROM と同じ） |
| Fabric が R9 R9 W を続ける（最も混んだ並び） | 最大 7 |
| 待ちの間に、STOP で切れた読出し（R9 と空き）が 1 つ挟まる | 最大 11 |

- port 9 の読出しは要素が 1 つなので、2 スロットの読出しの後には書込みのスロットが要り、R9 R9 W が最も混んだ並びになる。CPU に戻すのは書込みのスロットの q1 で、閉じる機会は次のスロットの q1（その次の q2 で Fabric が取る）。要求がその機会の直後に見えると、次の機会まで 3 スロット待つ。
- 切れた読出しは閉じる機会を作らない。CPU が STOP か PORT_RESET を書いたときだけ起き、CPU は待っている間は書けないので、1 回の待ちに挟まるのは 1 つまで。
- DR-031 の「Fabric が使用中なら 3〜5 クロック」は、この調停で 1〜7（切れた読出しを挟んで 11）になった（DR-155）。

## 05　DTACK の集め

- BCT の DTKN（Boot ROM・カートリッジ・Staging RAM・時間切れ）と CRA の DTKN を、このブロックの 74S11 の 3 つ目のゲートで合わせて SDTKN とし、hostbus.md の U18（74S11）に入れる（どちらも Low が有効なので、AND で OR になる）。BCT の DTKN の経路は 74S11 が 2 段になり、余裕は 20 から 12.5 ns になる（hostbus.md §09）。CRA の DTKN も同じ 12.5 ns。
- ADEC1 の W1N から文字 ROM を外した（Boot ROM と、差してあるカートリッジだけ）。

## 06　時間の予算

時刻は、Staging はスロットの頭（CPU は X の頭）から、文字 ROM の CPU の経路は S0 の縁から（ns）。68000 と PAL の値は hostbus.md §09 と同じ（t_div ≤ 9、tCLAV 70、tCHSL 60、tDICL 15、tASI 20、PAL の A 品の tCO 15・tPD 25・tSU 25。tCO の最小は与えられていないので 0）。TTL は TI の 1985年の本の最大値（[parts/PAL.md](../parts/PAL.md) §3。74S158 のデータ 6・選択 12、74S157 7.5・15、74S373 D→Q 12・LE→Q 18・許可 18・tH 10、74S244 データ 9・許可 15、74S74 CLK→Q 9・tSU 3、74S04 5、74S11 7.5、74S32 7、74LS245 データ 12・許可 40、74LS373 tSU 5・tH 20）。CPU の番地は LA の 74S244（データ 9 [D TITTL85V2 p.3-821]）を通る（DR-203）。HM6264P-10 は tACS 100、tOE 50、tWP 60、tDW 40、tWR 5、tAW 80、tOHZ 35 [D MEM8403 PDF p.170]、MBM27256-20 は tACC 200 [D FUJ84 PDF p.234]。B 基板の値（RQ0N・RQ9N 82、PA 70、書込みのデータ 122、IL の tSU 20、U45 12）は fabric.md §07。h3 は q3 の縁の 28.1（デューティ 45 %）〜38.9 ns（55 %、74S04 4.5）後。`py tools/staging/staging_logic.py --budget` で同じ値を出す。

| 経路 | 使える時間 | 遅れ | 余裕 |
|---|---|---|---|
| CPU の読出し：SEL → 74S158 → 74S04 → RAM（tACS）、LE2 → 74S373 → 68000（tDICL） | 172.5 | 158 | 14.5 |
| CPU の読出しの番地（at mod 4 ＝ 1 では S1＋t_div＋tCLAV が X の頭の後）→ 74S244（LA）→ 74S158・74S04 → RAM（tACS）→ 74S373 → 68000（tDICL） | 172.5 | 148.5 | 24 |
| CPU の読出しのラッチの保持：LE2 の戻り＋tH ≦ RAM の変わり（次の S の q0） | 250 | 212.5 | 37.5 |
| CPU の書込み：CWBN → 74LS245 → SD（tDW）≦ WE の戻り（q3） | 147.5 | 117.5 | 30 |
| CPU の書込みの WE の幅：q1＋CWEN・UDS → 74S32 → 74S11 から q3 まで（tWP） | 127.5 | 92 | 35.5 |
| CPU の書込みの番地の保持：WE の戻り＋tWR ≦ SEL（次の S の q0） | 250 | 221.5 | 28.5 |
| Fabric の書込み：FD（122）・FWBN → 74S244 → SD（tDW）≦ WE の戻り（h3） | 175.6 | 155 | 20.6 |
| Fabric の書込みの WE の幅：FWUN → 74S11 から h3 の 74S74 まで（tWP） | 155.6 | 147.5 | 8.1 |
| Fabric の書込みの番地の保持：h3 → 74S74 → 74S11 の WE の戻り＋tWR ≦ SEL（X の q0） | 250 | 247.4 | 2.6 |
| Fabric の書込みの番地（PA → 74S158 → 74S04）から WE の戻りまで（tAW・tCW） | 135.6 | 81 | 54.6 |
| Fabric の書込みのデータの保持：WE の戻り ≦ FWBN の戻り（X の q0） | 250 | 242.4 | 7.6 |
| Fabric の読出し：PA・/OE → RAM → FD のラッチ（FDLE の閉じ、h3＋74S74） | 215.6 | 190 | 25.6 |
| FD のラッチの保持：FDLE の閉じ＋tH ≦ RAM の /OE の戻り（X の q0） | 250 | 245.4 | 4.6 |
| Fabric の読出し：74S373 → FD → U45 → IL（次の SCLK、tSU） | 230 | 214 | 16 |
| SD の出し手の替わり：Fabric の読出しの /OE の戻り（X の q0、tOHZ）→ CPU の書込みの 74LS245 | 62.5 | 50 | 12.5 |
| FWUN・FWLN・LE2（q＋tCO）→ 74S74（C16N の立上り、tSU） | 25.1 | 15 | 10.1 |
| Fabric の RQ0N・RQ9N（q0＋82）→ STC・CRA（q2、tSU） | 100 | 82 | 18 |
| BCT の F1・F0・XWN（偶数の縁＋t_div＋tCO）→ STC・CRA（次の縁、tSU） | 37.5 | 24 | 13.5 |
| AS（S2 の縁＋t_div＋tCHSL）→ CRA（S4 の縁、tSU） | 100 | 69 | 31 |
| Fabric の読出し：MS → 74S157 → ROM、2 スロット目の RBOEN → 74LS245 → U45 → IL | 480 | 442 | 38 |
| CPU（取り合いなし）：番地 → 74S244（LA）→ 74S157 → ROM → 74LS373（e0＋6 で閉じる、tSU） | 375 | 363 | 12 |
| CPU（Fabric の後）：MS の戻り（q1）→ 74S157 → ROM → 74LS373（4 縁の後で閉じる、tSU） | 250 | 235 | 15 |
| 74LS373 の保持：CLE の閉じ＋tH ≦ MS の次の変わり（1 縁の後） | 62.5 | 35 | 27.5 |
| CRA・BCT の DTKN → 74S11（このブロック）→ 74S11（U18）→ 68000（立下り、tASI） | 62.5 | 50 | 12.5 |

- 余裕の薄いところは、Fabric の書込みの番地の保持（2.6 ns）、FD のラッチの保持（4.6）、Fabric の書込みのデータの保持（7.6）、WE の幅（8.1）で、どれも半周期の縁 h3 の位置（16 MHz のデューティと 74S04・74S74 の遅れ）で決まる [V]。
- 負荷の容量の遅れ（`tools/schematic/loadtime.py`）を足すと、Fabric の書込みの番地の保持は −1.0 ns になる（WELN 87 pF で 3.6 ns。U65 から RAM まで約 21 cm で、線の最短でも約 37 cm）。番地の変わりは STC の tCO と 74S158 の最小の遅れを 0 とみたもので、資料に最小はない。番地の線（RA。最大 81 pF）の遅れの増しも番地の変わりを遅らせるが、決まりで数えない。v1 は回路を変えず、作った基板で WE↑ と RAM の番地のピンの変わりを測る [V]（DR-217）。足りなければ、U65 を RAM の近くに置き直す（+1.3 ns ほど）か、WE を延ばす 74S74 を負の縁の JK（74S112 など）にして 74S04 を外す（74S04 の 4.5 ns ほど。J・K の準備の余裕は減り、足の並びも変わる [V]）[O]。
- 文字 ROM は 200 ns の品が要る。250 ns の品では、MS を戻してから閉じるまでに 5 縁かかり、R9 R9 W の並びでは次の q2 で Fabric に取られて閉じられない（CPU が待ち続ける）。取り合いなしでも 2 ウェイトになる。日立の 27256 は 300 ns で、-25 は 1985年に開発中だった（[review-digital.md](../parts/review-digital.md) §5.5）ので、富士通の MBM27256-20 にした（DR-155）。

## 07　エミュレータとの関係と確かめ方

- エミュレータ（console.rs）は、Fabric が port 9 にアクセスしたスロットを 64 スロット分覚え（`rq9_last`・`rq9_bits`。状態に入る）、文字 ROM のアクセスの待ちを `System::char_rom_waits` で決める（DR-156）。S0 の前で要求のない最後のスロットの終わり（MS＝0、K＝1）から、04 の規則を縁ごとに回す。要求は 2 スロットより長く続かないので（R9 R9 W）、64 スロットで足りる。前は取り合いを数えず 1 ウェイトだった。
- CPU の Staging RAM の読み書きは、RAM に触れる X のスロット（03。`System::staging_slot`）の前まで Fabric を進めてから効かせる（DR-157）。前は S0 のスロットの前までで、間の S のスロットの Fabric の読み書きとの順序が回路と逆になることがあった。先に進めるのはバスサイクルの終わりより前のスロットまでなので、割込みの見え方は変わらない。
- `py tools/staging/staging_logic.py`：
  - STC：Fabric の操作（なし、ほかのポート、port 0 の読出し、語・偶数・奇数の書込み）と CPU の読み書きを乱数で並べた 3,000 枠（24,000 縁）で、出力が 03 のとおり。SD の出し手が同時に出ない、間を置かずに替わらない、WE の間に RAM が出さない、延ばした WE の間に緩衝器が出ている。
  - CRA：Fabric の port 9 の並び（R9 R9 W の続き、切れた読出し、空き）と CPU のバスサイクル（文字 ROM の読み書き、ほかの領域、AS の戻りの遅れ）を乱数で混ぜた 30 通り（文字 ROM のサイクル 826）で、PAL の式が参照の算法（`CraRef`）と縁ごとに同じ。1 サイクルに閉じる縁がちょうど 1 つ、ROM の値がラッチの閉じに間に合う（最小の余裕 15 ns）、2 スロットの読出しの間 MS が保たれ、MS が上がるのは RQ9 のある q2 の縁だけ。エミュレータの算法（`emulator_waits`。console.rs と同じ）の待ちが回路の待ちと全部一致。最悪の待ち（7、11）は、並びと位相を全部試して出した（`worst_wait`）。
  - 両方：Fabric の入力は q2 の縁でだけ、AS と CROM は偶数の縁でだけ効く（ほかの縁で値を変えても、届いた状態の全部で次の状態が変わらない）。電源投入の 256 通りの値（CRA は 4 つの位相から）から 1 枠で落ち着く。
  - 時間の予算（06）の 24 の経路に負の余裕がない。
  - 式をわざと変えると（MS を q0 で下ろす、Fabric の書込みの緩衝器を q3 で戻す）食い違いが出る（`test_staging.py`）。
- エミュレータの試験（tests/console.rs）：取り合いがなければ 1、R9 R9 W の並びで最大 7、切れた読出しを挟んで 11（Python と同じ並び）。Fabric が文字 ROM から Temporal RAM へ転送する間の CPU の文字 ROM の読出し 300 回で、待ちが記録したスロットからの算法と同じで、7 を超えない。
- 部品ごとの Verilog の模型（`tests/hostbus_hdl` の `staging.v`。DR-157）：STC・CRA は `staging.pal` から生成し（`staging_logic.py --verilog`）、08 の部品を型番ごとの module でつなぎ、CPU・メモリ部の模型（hostbus.md §10）と合わせて回す。エミュレータの試験 `hostbus_trace` が、68000 のバスサイクルに加えて、Fabric の port 0・9 のアクセスのスロット（ポート、向き、番地、幅、終わり、値）、文字 ROM の中身、終わりの Staging RAM の中身を記録し、試験台が B 基板の側（STB0 の RQ0N・RQ9N、OP の向き・幅、PA、U45–U47 の A 基板の側の FD）を fabric.md §07 の遅い側の時刻までの乱数の時刻で出す。CPU の Staging RAM と文字 ROM の読んだ値、文字 ROM の待ち（本物の CRA）、Fabric の読んだ値（IL が取り込む SCLK の前）、終わりの Staging RAM の中身、SD・FD の線の出し手の重なり、HM6264 の書込みの間の番地と /OE を比べる。Fabric の 2 チャネルが Staging RAM の狭い範囲と文字 ROM の間で転送を続け、CPU が同じ範囲を読み書きする筋書き（random_fabric）を含む 7 つの記録が全部一致した（結果は DR-157）。式をわざと変えると（Fabric の書込みの緩衝器を q3 で戻す、文字 ROM から FD への緩衝器を 1 縁で戻す）食い違う（`test_hostbus_hdl.py`）。
- 模型は遅れを 74S74 の CLK→Q（9 ns）のほかは 0 にしたので、半周期の縁 h3 と q0 の縁の保持（09 の [V]）は確かめない。それは 06 の時間の予算で見る。

## 08　部品表

| 部品 | 数 | 役目 |
|---|---|---|
| HM6264P-10 | 8 | Staging RAM（DR-155） |
| MBM27256-20 | 1 | 文字 ROM（DR-155） |
| PAL16R8A | 2 | STC、CRA |
| 74S158 | 4 | Staging RAM の番地の切替 |
| 74S157 | 4 | 文字 ROM の番地の切替 |
| 74S373 | 4 | CPU の読出しのラッチ（2）、FD のラッチ（2） |
| 74LS245 | 3 | CPU の書込みの緩衝器（2）、文字 ROM から FD へ（1） |
| 74S244 | 2 | Fabric の書込みの緩衝器 |
| 74LS373 | 1 | 文字 ROM の CPU の読出しのラッチ |
| 74LS244 | 1 | 文字 ROM を読むときの D7–D0 の $FF（DR-203） |
| 74S74 | 2 | WE の延長（2）、FDLE（1）。1 個余る |
| 74S04 | 1 | バンクの正の線（2）、C16N（1） |
| 74S32 | 1 | CPU の WE（2） |
| 74S11 | 1 | WE の合わせ（2）、DTACK の合わせ（1） |
| 抵抗アレイ | 0 | D7–D0 の引上げは CPU・メモリ部の RN7（22 kΩ、直流の助け。hostbus.md §02。DR-203） |

## 09　未確定の点

課題台帳は OI-112（A 基板の面積は OI-113）。

- [V] 16 MHz の発振器のデューティ（45〜55 % とした）と 74S04 の最小の遅れ（0 とした）。半周期の縁 h3 で、Fabric の書込みの WE の幅、番地とデータの保持、FD のラッチの保持が決まる（余裕 2.6〜8.1 ns）。
- [V] PAL の tCO の最小（0 とした）。
- [V] RBOEN・FDOEN を q0 の縁で戻すので、IL（74LS377）の保持は FD の線の容量と U45 の替わりの遅れに頼る。B 基板の配線と合わせて確かめる。
- [V] 文字 ROM を読むときの D7–D0 の $FF（74LS244。DR-203）。エミュレータに合わせた値で、実機の 27256 の空きの読み方とは別。
- [V] MBM27256-20 の入手。1984年の富士通の本にある [D FUJ84 PDF p.234]。
- [P] バンクの選択の /CS1・CS2 の割当て（03 の正と反転の線のどれをどのバンクに使うか）は HDL の模型（`tests/hostbus_hdl/staging.v` の頭の注）で決めた形で、回路図で配線の都合に合わせて変えてよい。
