# DSP 子基板のつなぎの回路（最終試作機）

v0.2（2026-12-03）。DR-171、DR-176。PAL の式は `tools/dspboard/pal/dspboard.pal`、確かめる道具は `tools/dspboard/dspboard_logic.py`。

## 01　前提と範囲

- board.md §03 の DSP 子基板（DR-099）のうち、TMS32010 のまわりのつなぎの回路を、ピンまで決める。68000 から見た DSP bridge（0x220000）とプログラムの窓（0x280000）の解読と答え（03）、DSP の側のポート・プログラム RAM・RS と PRGBUS・拍のラッチ・BIO・INT（04）、2 つの時計の間の受け渡し（05）。port 3・4 の 67401×8 と U51–U54 は Data Fabric の部品（fabric.md §09）で、この子基板に載る。ここではそのピンにつなぐだけにする。
- 元にする決まり：仕様書 §05（アドレスマップ）・§06（port 3・4）、DR-017（ポートのアダプタ、空・満杯）、DR-029（RESET と PRGBUS、TBLW、BIOSEL）、DR-035（外部クロックのジャンパ）、DR-049（拍のラッチ）、DR-053（窓のレジスタ）、DR-083（プログラム RAM の速さ）、DR-099（DSP 子基板）、台帳 [TMS32010.md](../parts/TMS32010.md) §2・§3、67401 は [review-digital.md](../parts/review-digital.md) 付録 A.1。窓の選択（A 基板の 74LS138 の出力 2、ADEC0 の PRGSN）と DTACK の集め（IODTKN、74S11）は [hostbus.md](hostbus.md) §04、B 基板へのホストバスの緩衝器は [input.md](input.md) §08、B 基板の 74S260（Z1・Z2）と窓の答えの形は [bports.md](bports.md) §03。
- 書き方は bports.md §01 と同じ（PALASM。`/X` はピン X が Low になる条件、`:=` は登録出力。信号の名前の N は Low が有効。68000 の側の時刻は 16 MHz の縁で数え、q0〜q3、S0 の縁 e0、S0 を含むスロット K）。DSP の側の時刻は、命令サイクルの頭の CLKOUT↓ から数える。tc は CLKOUT の周期（20 MHz の CLKIN で 200 ns）で、CLKOUT↑ はサイクルの中ほど（tc/2±10 とみる [V]）。
- DSP の時計は 16 MHz と非同期（DR-003）。確かめ方を分ける：68000 の側の答えと、DSP の側の CLKOUT ごとの論理は、エミュレータの規則と同じかを確かめる。2 つの時計をまたぐ道は、安全なこと（DSP の動く間に 68000 が RAM とデータバスを乱さない、RS の幅）と遅れの上限を確かめる（05）。
- PCB v1 の合格の条件（pcb.md §03）の 1（ピンまで決まった回路）と 3（時間の予算）にあたる。エミュレータは同じ規則に合わせた（DR-171。07）。2（HDL の模型とエミュレータの一致）は DR-176（07）。

## 02　構成

| 部分 | 部品 | 役目 |
|---|---|---|
| 窓の解読 | DBC（PAL16L8A） | bridge の 4 語と、PRGBUS の間のプログラムの窓の正しい番地（VSELN）、読出しの許可（03） |
| 窓の答え | DBQ（PAL20R8A）、74S03、74S04、74S138 | DTACK（1 か 2 ウェイト）、書込みと読出しのストローブ 5 本、PRGBUS の同期化（03） |
| CTRL と読出し | 74LS175、DRD（PAL20L8A）、74LS244 | RESET・BIOSEL・IRQ_EN、CTRL・STATUS の下位 8 bit、上位 8 bit の 0（03） |
| メールボックスと応答 | 74LS374×4、74LS74（COMMAND・RESPONSE） | 68000 から DSP への語と着信、DSP から 68000 への語と応答の割込み（03・04） |
| プログラム RAM | HM6168H-55×4、74LS157×3、74LS245×2、DIA（TIBPAL16L8-15C。DR-205）、74S08、74S260 | 番地の切替（DSP か 68000）、/CS・/WE、68000 とのデータの緩衝器、印の消去（03・04） |
| TMS32010 の出力の緩衝 | 74S244×2 | TMS32010 の出力（IOL 2 mA [V]）を 74S の入力から分ける（DR-205）：A11–A0 を 74S260 と OUT の 74S138 の選択へ、CLKOUT を 74S04（CLKOUTN）へ。3 個余る（04） |
| RS と PRGBUS | DRS（PAL16R6A） | CTRL.RESET を CLKOUT で取り、RS の Low を 5 サイクル以上、8 つ目で PRGBUS（04） |
| DSP のポート | DIB（PAL16L8A）、74S138、74LS244×4、74LS374×2 | IN 0（port 3 の 67401）、IN 2（状態）、IN 3（メールボックス）、OUT 1（port 4 の 67401）、OUT 2（応答）（04） |
| 拍・BIO・INT・印 | DSY（PAL20R8A）、74LS74×2（PS1・UNDERRUN・OVERRUN。1 個余る） | 拍のラッチ、BIO、INT、OUT 1 の SI、UNDERRUN・OVERRUN（04） |

- 部品は 35 個（PAL 7、TTL 28。DR-205 の 74S244×2 を含む）。ほかに TMS32010、HM6168H-55×4、20 MHz の発振器とクロックのジャンパ、引上げ（1 kΩ）2 本。port 3・4 の 67401×8 と U51–U54 は Data Fabric の部品表（fabric.md §09）に数える。
- board.md §02 の見積り（分離回路・BIO・ブリッジ TTL・PAL 約 18）より 15 個多い。見積りになかったのは、68000 の DTACK とストローブの答え（DBQ、74S138）、読出しの緩衝器（DRD、74LS244×1）、OUT 1 のデータを 67401 に渡すラッチと SI の保留（74LS374×2、PS1）、RS の最小の幅と PRGBUS の数（DRS）、IN 2 の状態の緩衝器（74LS244×2）。
- PAL は 7 個。DBQ は 16 MHz の縁ごと、DRS は CLKOUT↓（74S244 の後で 74S04 で反転した CLKOUTN の立上り。DR-205）ごと、DSY は CLKOUT↑ ごとに動き、DBC・DRD・DIA・DIB は組合せ。
- 4 層で約 +84 cm²（1 個あたり約 5.6 cm²。DR-169 と同じ）になり、約 180×140 mm（約 252 cm²）の DSP 子基板には収まらない（DR-099 の中身 約 232 cm² に足して約 316 cm²）。子基板を左へ広げて約 240×140 mm（約 336 cm²、約 94%）にする [P][V]。B の上面の前側で DOC 子基板（120 mm）と並べて約 360 mm で、B の幅（400 mm）に入る。右端のジャンパは上面の点検蓋の下のまま。配置と大きさは pcb.md §05 の 7 で確かめる（OI-113、OI-093）。
- B と DSP 子基板のヘッダ（50 ピン級×2。board.md §03）は、ホストバスの側が約 42 本になる [P][V]：D15–D0、A12–A1、Y2N・PRGSN、Z1・Z2（B の 74S260）、AS・R/W・UDS・LDS、C16・PH1・PH0、IODTKN、IRQ2N、RESN、RSTN（68000 の RESET。DR-176 で足した。03）。PRGBUS は子基板の中で使い、B へは出さない。CPU のクロックの代わりに C16 と位相を渡す。ホストバスの側が約 43 本、全体で約 88 本。
- ピンの並び（DR-179 [P]。子基板の下面の 2×25 のソケット 2 本。正は `tools/schematic/boards/dsp.toml`）：J1 はホストバスの側で、3 が C16（向かいの 4 と 1・2 は GND）、5–18 が PH1・PH0・AS・R/W・UDS・LDS・Y2N・PRGSN・Z1・Z2・IODTKN・IRQ2N・RESN・RSTN、21–32 が A1–A12、35–50 が D0–D15、19・20・33 が GND、34 が +5 V。J2 は Fabric の側と電源で、7–16 が SI3・SO4・OE4N・RST3N・RST4N・TRG3・IR3・OR4（SI3・SO4 の隣は GND）、19–34 が FD0–FD15、+5 V 12 本、GND 14 本。信号は 67 本、電源と GND は 33 本。
- DSP のクロックは 20 MHz の発振器（金属ケースの DIP-14）から 3 ピンのジャンパ（1–2）を通して CLKIN に入れ、1.0 kΩ で引き上げる（CLKIN の VIH 2.8 V。台帳 TMS32010.md §2）。ジャンパを外すと 2 番に外のクロックを入れ、3 番をその GND にする（DR-035）。X1 は開放、MC/MP̄ は L [V]。

## 03　68000 の側

### 解読（DBC）

- 入力：A 基板の 74LS138 の出力 2（Y2N、DSP bridge）、ADEC0 の PRGSN（プログラムの窓 0x280000〜0x281FFF）、B 基板の 74S260 の Z1・Z2、A4・A2・A1、R/W、PG（DBQ が同期化した PRGBUS）、AS（ASN）。
- 正しい番地（VSELN が L）：bridge の 0x00 CTRL、0x02 STATUS、0x04 MAILBOX、0x06 RESPONSE と、PG が 1 のときのプログラムの窓。bridge のほかの番地（0x08〜0x1E）と、PG が 0 のプログラムの窓は何も返さず、時間切れでバスエラー（DR-029、DR-052）。語のアクセスかどうかは DBQ が UDS・LDS で見る（バイトのアクセスもバスエラー）。
- 読出しの許可：RLN（0x00〜0x04 の読出し。DRD と上位 8 bit の 74LS244）、RRN（0x06 の読出し。応答の 74LS374×2 の /OE）。PSEN はプログラムの窓（DIA、DBQ の SC）。
- どの出力も ASN で切る（bports.md §03 と同じ理由）。

### 答え（DBQ）

- ASQ・WQ は B 基板の BWQ と同じ式。待ちは S0 が q2 なら 1、q0 なら 2。WQ は 74S03 で AS（74S04 で ASN を反転）と NAND して、開放コレクタの IODTKN に出す。
- 書込みと読出しのストローブ：SPN は認めた q0 の縁から 1 周期 L で、74S138 の /G2A。SC2–SC0 は 74S138 の C・B・A（0 WCN：CTRL の書込み、1 WSN：STATUS の書込み、2 WMN：MAILBOX の書込み、3 RRCN：RESPONSE の読出し、4 WPRN：プログラムの窓の書込み）。SC は毎縁 PSEN・A2・A1 から取り直し、SPN の 1 つ前の縁で決まっている。0x06 の書込みと、ほかの読出しは DTACK だけ。受ける側は SPN の立上り（q1(K+2)）で取る。
- PG1・PG：DSP の側の PRGBUS（DRS の PRGN）を C16 の縁で 2 段に取ったもの。

### 書込みと読出しの行き先

- CTRL（WCN↑）：74LS175。D0 は BD0 を 74S04 で反転し、RESET は Q̄0（/CLR は 68000 の RESET の RSTN なので、電源投入時と RESET 命令で RESET＝1、BIOSEL＝0、IRQ_EN＝0。エミュレータの RESET 命令と同じ。初めは RESN にしていて、DR-176 の HDL の模型で RESET 命令の後が違うと分かった）。BIOSEL は Q2・Q1（BD2・BD1）、IRQ_EN は Q3（BD3）。
- STATUS（WSN）：W1C。BD5 で UNDERRUN、BD6 で OVERRUN の 74LS74 を /CLR で消す（DIA の UCLN・OCLN）。
- MAILBOX（WMN↑）：74LS374×2 が BD15–BD0 を取り、COMMAND の 74LS74（D＝1）を立てる。
- RESPONSE の読出し（RRCN）：応答の 74LS374×2（/OE＝RRN）の値を返し、ストローブで RESPONSE を消す（74S08 で RRCN と RESN の AND を /CLR に）。IRQ2N は 74S03 で IRQ_EN と RESPONSE の NAND（開放コレクタ）で、A 基板の割込みのレベル 2。
- CTRL・STATUS の読出し：DRD が下位 8 bit を出し（0x00：bit 0 RESET、2–1 BIOSEL、3 IRQ_EN。0x02：bit 0 PRGBUS（PG）、1 入力の語あり（U53 の OR3）、2 出力に空き（U54 の IR4）、3 COMMAND、4 RESPONSE、5 UNDERRUN、6 OVERRUN。0x04：0）、74LS244 が上位 8 bit に 0 を出す。DSP の時計の印は 68000 から見て非同期で、読む時点の値（05）。
- 式は `tools/dspboard/pal/dspboard.pal` の DBC・DBQ・DRD。

### プログラムの窓

- 番地：74LS157×3 で、PRGN が L（PRGBUS）なら 68000 の A12–A1、H なら DSP の A11–A0 を HM6168H-55×4 に渡す。
- データ：74LS245×2 で 68000 の BD15–BD0 と DSP のデータバス（RAM と DSP のポートの緩衝器）をつなぐ。/G は DIA の BGN（PSEN と PRGBUS）、DIR は R/W。
- /CS と /WE：HM6168H には /OE がなく、/CS が L で /WE が H なら出力するので、68000 の書込みでは /CS をストローブ（WPRN）の間だけ下げる（ストローブの前から下げると、RAM と 74LS245 がぶつかる）。読出しでは PSEN の間。RAM の /CS は 74S08 で DIA の RCS2N と DSP の MEN の AND、/WE は 74S08 で DSP の WE と DIA の XWN の AND（RS の間、DSP の MEN・WE は H）。DSP の WE と MEN のピンには、この 74S08 の門だけをつなぐ（TMS32010 の IOL 2 mA [V] は 74S の入力 1 つで尽きる。DR-205）。
- BGN と XWN は DSP の側の PRGN で直接切る。68000 が STATUS の PRGBUS を見ずに触れても、DSP の動く間の RAM とデータバスは乱れない。CTRL.RESET を 0 に書いてから PG が下がるまで（05）の窓のアクセスは、読むと値が決まらず、書いても RAM に届かない [P]。ソフトの規約で、RESET を 0 に書いたら窓を触らない。

## 04　DSP の側

### RS と PRGBUS（DRS）

- RS1：CTRL.RESET（74LS175 の Q̄0）を CLKOUT↓ ごとに取る。RS（RSN）、PRGBUS（PRGN）、数（C2–C0）は、前の CLKOUT↓ の RS1 と自分の値で決まる。
- RS1＝1 の次の CLKOUT↓ で RS を L にし、その CLKOUT↓ を 1 つ目と数えて 8 つ目で PRGBUS を出す（台帳 §2.1 の 2。数は 7 で止める）。RS1＝0 になると、次の CLKOUT↓ で PRGBUS を下げ、その次で RS を H にする。RS の L は、RESET を 1 CLKOUT だけ 1 にしても 5 サイクル以上（tw(R)。台帳 §3.5）。
- 電源投入時のレジスタの 64 通りのどれからも、RESET＝1 なら 9 CLKOUT 以内に RS が L で PRGBUS、RESET＝0 なら 7 CLKOUT 以内に RS が H になる。PRGBUS が出ている間は、いつも RS が L。
- RS は CLKOUT↓ の後に変わり、DSP は次の CLKOUT↑ の前の tsu で取る（s_rs）。

### プログラム RAM

- /CS（RCS2N と MEN の AND）：フェッチ（MEN が L）と、TBLW の WE が L の間の 8〜4095 番地（74S260 の ZA・ZB で A11–A3 が 0 でない）。DSP は OUT・TBLW でデータバスを WE↓ より前の tc/4−5 から出す（台帳 §3.2 の td9）ので、番地だけで選ぶと、WE↓ まで RAM の出力とぶつかる。WE で選ぶので、TBLW の書込みは /CS↓（WE↓＋DIA＋74S08）から /WE↑ までになる（t_cw）。DIA の WE は、RAM の /WE の 74S08 の出力（RAMWEN ＝ WE ∧ XWN）から取る（DR-205）。XWN が L になるのは PRGN が L の間だけで、そのとき RCS2N の WE の項は PRGN で切れているので、論理は DSP の WE と同じ。74S08 の 7.5 ns が /CS↓ の道に足されるので、DIA を TIBPAL16L8-15C（tPD 15）にして t_cw を保つ。74S260 の入力の A11–A3 は 74S244 の後（t_dec）。RAM の番地の 74LS157 は DSP のピンのまま（番地の道 f_addr と、/WE↑ の後の番地の変わり t_wr を延ばさない）。
- TBLW で 0〜7 番地に書くと、/CS が出ず RAM は変わらない。74S138 が OUT と同じストローブを出す（DR-029 (2)）。
- IN・OUT の間は A11–A3 が 0 なので RAM は選ばれない。RS の間も選ばれない（MEN・WE が H）。

### ポート（DIB と 74S138）

- IN（DEN が L）：A11–A3 はいつも 0 なので、PA（A2–A0）だけで選ぶ。R0N は IN 0（port 3 の 67401×4 の Q を 74LS244×2 で通す）、SO3 は同じ間の正のパルスで 67401×4 の SO と UNDERRUN の FF のクロック、R2N は IN 2（状態の 74LS244×2）、R3N は IN 3（メールボックスの 74LS374×2 の /OE）。IN 3 は COMMAND も消す（CMCN。電源投入でも消す）。
- OUT と TBLW（WE が L）：A11–A3 が 0（ZA・ZB）の番地をポートとし、DIB の WSELN を 74S138 の /G2B、WE を /G2A、A2–A0 を C・B・A にする。Y1 の W1N は OUT 1（データの 74LS374×2 と PS1 のクロック）、Y2 の W2N は OUT 2（応答の 74LS374×2 と RESPONSE の FF のクロック）。WE↑ から PAL を通らずに戻るので、データの保持（tv）に間に合う（o_hold）。/G2A の WE は RAMWEN（74S08 の後）、C・B・A は 74S244 の後の A2–A0（DR-205。WSELN は RS の間 H で、PRGN が L の間は RS も L なので、XWN では開かない）。DIB と DSY の A2–A0 は DSP のピンのまま。
- IN 1・4〜7 は何も駆動しないので、データバスに残っている前の値を読む [P][V]。OUT 0・3〜7 は捨てる。RS の間はどのストローブも出さない。

### OUT 1 から port 4 へ（PS1 と SI4）

- W1N↑ で 74LS374×2 が語を取って 67401×4 の D に出し続け、PS1（74LS74、D＝1）が立つ。DSY が次の CLKOUT↑ で PS1 を取って SI4 を 1 サイクル H にし（67401×4 の SI）、SI4 を 74S04 で反転して 74S08 で RESN と AND した線で PS1 を消す。
- OVERRUN の FF は SI4↑ で取り、D は 74S03 で IR4 と OVERRUN の Q̄ の NAND（満杯なら立ち、立ったら保つ）。
- 語は次の OUT 1 の W1N↑（2 サイクル以上後）まで変わらず、それは SI4↓ の後（o_si_h）。67401 は SI↑ で D を取る（tIDS 0、tIDH 45。MMI85 p.7-19、図 1。2026-12-03 に確かめた）ので、SI4↑ の前後とも語は保たれている。
- 語が FIFO に入るのは OUT 1 から約 1.5 サイクル後。満杯かどうかは SI4↑ のときの IR で決まる（エミュレータは OUT 1 のとき。07）。

### IN 0 と port 3（SO3）

- SO3 は IN 0 の DEN が L の間 H。67401 は SO↑ で語を渡して OR を下げ、SO↓ で次の語を出して OR を上げる（tORH 60）。74LS244×2 が DEN の L の間 Q を通し、DSP はサイクルの終わりに取る（DEN↑ で取り去ってよい。台帳 §3.2 の注5）。
- UNDERRUN の FF は SO3↑ で取り、D は 74S03 で OR3 と UNDERRUN の Q̄ の NAND。空の IN 0 は 67401 の Q に残る値を読む（ふつうは前の語。読む間に Fabric が書いた語が出てくることもある [V]）。

### 拍のラッチ・BIO・INT（DSY）

- DSY は CLKOUT↑ ごとに、TRIGGER 3 を TKS・TKP の 2 段に取り、TKS が 1 で TKP が 0 なら拍のラッチ TICK を立てる。R2D は IN 2 のサイクルを取ったもので、TICK はその次の CLKOUT↑ で消える（新しい拍が来ていなければ）。IN 2 の 74LS244 はそのサイクルの TICK を通すので、「読んでから消す」になる（DR-049）。RS の間は 0。
- BIO（BIOSEL）：0 入力の語あり（OR3）、1 出力に空き（IR4 で、PS1 の間は空きなし。SI を保留している語を数える）、2 着信（INTN が L）、3 拍（TICK か、立上りを取っているところ）。CLKOUT↑ の 1 段の FF で、DSP の BIO に出す [P]。BIOZ が BIO を見る時点は資料にない [V]（DR-032）。
- INT：INTN は COMMAND の間 L で、IN 3 のサイクルでは H（IN 3 で COMMAND を消すので、その後も H）。DSP は立下りで INTF を立てる。
- TRIGGER 3 は拍の縁から入力クロックの 2 周期 H（8 MHz で 250 ns。bports.md §05）。TKS が拍を取るには、H と L がどちらも tc より 20 ns ほど長いことが要る。8 MHz の入力と 20 MHz の DSP では N≧4（N≦3 は Bend の領域）。DSP のクロックをジャンパで遅くするか、音声クロックの入力を速くすると、回路は拍を落とすことがある。エミュレータは拍を全部取る [V]（07）。
- 式は DIA・DIB・DSY・DRS。

## 05　2 つの時計の間

| 道 | 回路 | 確かめたこと |
|---|---|---|
| CTRL.RESET → RS | 74LS175（WCN↑）→ DRS の RS1（CLKOUT↓）→ RSN | 書込みから RS↓ まで 2·tc＋54 ns 以内（tc 160〜400 ns で最悪 約 851 ns。DR-205 の CLKOUT の 74S244 の 9 ns の前は 2·tc＋45、約 835 ns）。RS の L は 5 サイクル以上 |
| PRGBUS → 68000 | DRS の PRGN（CLKOUT↓）→ DBQ の PG1・PG（C16 の 2 段） | RS↓ から PRGBUS まで 7·tc。PRGBUS から PG↑ まで約 140 ns 以内 |
| RESET を 0 に | RS1 → PRGBUS↓ → RS↑ | 書込みから PRGBUS↓ まで 2·tc＋54 ns 以内、PRGBUS↓ から RS↑ まで 1·tc、PG↓ は PRGBUS↓ から約 140 ns 以内 |
| 68000 → RAM | 74LS245 の /G、RAM の /WE | PRGN で直接切る（03）。DSP の動く間は届かない |
| MAILBOX・COMMAND | WMN↑ で 74LS374 と COMMAND。DSP は IN 3 で読んで消す | 規約：68000 は COMMAND＝0 のときだけ書く（IN 3 と書込みが重なると、DSP が書きかけの語を読みうる） |
| RESPONSE | W2N↑ で 74LS374 と RESPONSE。68000 は 0x06 で読んで消す | 規約：DSP は IN 2 の RESPONSE＝0 のときだけ OUT 2 を書く |
| 印の読出し | DRD（68000）、IN 2 の 74LS244（DSP） | どちらも読む時点の値で、変わる瞬間の bit はどちらにもなりうる。bit ごとに独立 |
| UNDERRUN・OVERRUN | DSP の側の縁で立ち、68000 の W1C（/CLR）で消える | /CLR の間は消えたまま。消すのと同時に立つ縁は落ちうる [V] |
| FIFO の印 → BIO | 67401 の OR・IR（Fabric の縁で変わる）→ U53・U54 → DSY（CLKOUT↑） | 1 段の FF の後、DSP が BIO を見るまで 1 サイクル近くある [P] |

- `check_cross` は、tc を 160〜400 ns、位相と書込みの時刻を乱数にして 300 回、上の遅れと順序を確かめる。RS1 の FF の取りの窓（約 10 ns）にかかる書込みは、どちらの CLKOUT↓ になるかを乱数で取る。
- エミュレータは、bridge の書込みをスロット K+1 の終わりで効かせる（07）。回路では WCN↑（q1(K+2)）の後の CLKOUT↓ で取るので、DSP の時計の位相によっては 1 CLKOUT 違う。DSP の時計は非同期で、実機でもその位相は決まらないので、この差は DSP の時計の位相が少しずれた実機と同じとみる [P]。

## 06　時間の予算

時刻は、68000 の側は S2 か S4 の縁から、DSP の側は命令サイクルの頭の CLKOUT↓ から（ns）。68000 と A・B 基板の部品は bports.md §06 と同じ（t_div 9、tCHSL 60、tCLDO 70、tASI 20、tDICL 15、tSHDAH 245、ADEC0 25、74LS138 の /G2A→Y 38、74LS244 18、74LS245 12、ずれ 3）。PAL の A 品は tPD 25、tCO 15、tSU 25。DIA は TIBPAL16L8-15C で tPD 15（DR-205）。B と DSP 子基板の間のヘッダと配線は片道 1.5 [P]。TTL は TI の 1985 年の本の最大値（74S03 7.5、74S04 5、74S08 7.5、74S11 7.5、74S138 12・許可 11、74S260 6、74S244 9（DR-205）、74LS157 14、74LS374 CLK→Q 28・tSU 20・/OE 28・切り 25、74LS74 CLK→Q 25・tSU 20・保持 5・/CLR 40、74LS244 許可 30・切り 25、74LS245 許可 40、74LS21 15 [D TITTL85V2]）。HM6168H-55 は tAA・tACS 55 [D MEM8505 p.112]。tWP・tCW 40、tDW 25、tDH 0、tLZ 5 は資料から拾っていない [V]。TMS32010 は台帳 §3.2・§3.3・§3.6（td1 50、MEN↓・DEN↓ tc/4−5〜tc/4+15、MEN↑・DEN↑・WE↑ −10〜15、WE↓ tc/2−5〜tc/2+15、td8 tc/4+65、tv tc/4−10、td10 tc/4+30（特性値）、tsu(D) 50、INT・BIO・RS の tsu 50）。67401 は商用の C67401 の値で、SO↓ → OR↑（tORH）60、SO↑ → OR↓（tORL）55、SI↑ → IR↓（tIRL）45、SI↓ → IR↑（tIRH）45 [D MMI85 p.7-19]（DR-175 の前は、tORH を軍用の欄の 70 とし、ほかは仮の値だった）。Fabric の STB1 は TIBPAL16L8-15C（tPD 15。DR-175）、Fabric の RDY は MCLK（q2＋tCO）で取る（fabric.md §03）。引上げの立上りは 1 kΩ で 35 [P]。`py tools/dspboard/dspboard_logic.py --budget` で同じ値を出す。[V] の行は表に出すが、誤りにはしない。

| 記号 | 経路 | 使える時間 | 遅れ | 余裕 |
|---|---|---|---|---|
| w_asq | AS → 74LS244 → ヘッダ → DBQ の ASQ（S2 から 2 つ目の縁、tSU） | 125.0 | 116.5 | 8.5 |
| w_vsel | VSEL：AS → ADEC0 → 74LS138 → 74LS244 → ヘッダ → DBC → DBQ（S2 から 4 つ目の縁、tSU） | 250.0 | 204.5 | 45.5 |
| w_psen | PSEN：AS → ADEC0（PRGSN）→ 74LS244 → ヘッダ → DBC → DBQ の SC（SPN の 1 つ前の縁 ＝ S2 から 3 つ目、tSU） | 187.5 | 166.5 | 21.0 |
| w_ds | 書込みの UDS・LDS（S4）→ 74LS244 → ヘッダ → DBQ（S4 から 2 つ目の縁、tSU） | 125.0 | 116.5 | 8.5 |
| w_dtack | DTACK：WQ（q0＋tCO）→ 74S03 → IODTKN → ヘッダ → 74S11 → 68000（q1 の立下り、tASI） | 42.5 | 34.5 | 8.0 |
| w_release | DTACK の戻り：AS↑ → ヘッダ → 74S04 → 74S03 → 引上げ（tSHDAH） | 245.0 | 52.0 | 193.0 |
| w_data | 書込みのデータ：D（S3 の立下り＋t_div＋tCLDO）→ 74LS245 → ヘッダ → 74LS175・74LS374・74LS74（ストローブの立上り ≧ q1、tSU） | 250.0 | 115.5 | 134.5 |
| r_oe | CPU の読出し：Y2N → DBC（RLN・RRN）→ DRD・74LS374 の /OE・74LS244 の /G → ヘッダ → 74LS245 → 68000（S2 から 7 縁、tDICL） | 422.5 | 226.0 | 196.5 |
| r_prog_cs | プログラム RAM の読出し：PRGSN → DBC（PSEN）→ DIA（RCS2N）→ 74S08 → HM6168H（tACS）→ 74LS245 → ヘッダ → 74LS245 → 68000（S2 から 7 縁、tDICL） | 422.5 | 247.5 | 175.0 |
| r_prog_g | プログラム RAM の読出し：PRGSN → DBC → DIA（BGN）→ 74LS245 の /G → ヘッダ → 74LS245 → 68000 | 422.5 | 213.0 | 209.5 |
| r_prog_a | プログラム RAM の読出し：番地（AS より前）→ 74LS244 → ヘッダ → 74LS157 → HM6168H（tAA）→ 74LS245 → ヘッダ → 74LS245 → 68000 | 422.5 | 189.0 | 233.5 |
| p_as | プログラム RAM の書込み：番地（AS より前）→ 74LS244 → ヘッダ → 74LS157 が、/CS・/WE↓（ストローブ ＝ S2 から 4 縁＋最小 0。どちらも WPRN から DIA と 74S08 を通る）より前 | 250.0 | 105.5 | 144.5 |
| p_dw | プログラム RAM の書込み：D（S3 の立下り＋t_div＋tCLDO）→ 74LS245 → ヘッダ → 74LS245 → /WE↑（q1 ＋ 0、tDW） | 250.0 | 132.5 | 117.5 |
| p_wp | プログラム RAM の書込み：/WE の幅（SPN の 1 周期 − 74S138・DIA・74S08 の立上りと立下りの差 10 とみる） ≧ tWP [V] | 52.5 | 40.0 | 12.5 |
| f_addr | フェッチ：番地（td1）→ 74LS157 → HM6168H（tAA）→ DSP（tsu(D)） | 200.0 | 169.0 | 31.0 |
| f_cs | フェッチ：MEN↓ → 74S08 → HM6168H（tACS）→ DSP（tsu(D)） | 200.0 | 177.5 | 22.5 |
| i_en | IN：DEN↓ → DIB → 74LS244・74LS374 の許可 → DSP（tsu(D)） | 200.0 | 170.0 | 30.0 |
| i_tick | IN 2：拍のラッチ（CLKOUT↑＋tCO）→ 74LS244 → DSP（tsu(D)） | 200.0 | 193.0 | 7.0 |
| i_release | IN の後のバスの明け渡し：DEN↑ → DIB → 74LS244・74LS374 の切り（最大）が、次のフェッチの MEN↓（最小 tc/4−5。特性値）→ HM6168H の tLZ より前 [V] | 250.0 | 265.0 | -15.0 |
| o_release | OUT・TBLW の後のバスの明け渡し：DSP がデータバスを離す（td10、特性値）のが、次のフェッチの MEN↓（最小）→ 74S08 → HM6168H の tLZ より前（台帳 §3.2 の「バス衝突の目安」） [V] | 250.0 | 280.0 | -30.0 |
| o_sel | OUT・TBLW：番地（td1）→ 74S244 → 74S260 → DIB の WSELN が WE↓（最小）より前 | 95.0 | 90.0 | 5.0 |
| o_dec | OUT：番地（td1）→ 74S244 → 74S138 の C・B・A が、/G2A（WE↓ の最小＋74S08 の最小 0）より前 | 95.0 | 71.0 | 24.0 |
| o_su | OUT 1・2：データ（td8）→ 74LS374（W1N・W2N↑ ＝ WE↑ の最小＋0、tSU） | 190.0 | 135.0 | 55.0 |
| o_hold | OUT 1・2：WE↑（最大）→ 74S08（RAMWEN）→ 74S138 → 74LS374 の CLK が、データの保持（CLKOUT↓＋tv）より前 | 240.0 | 233.5 | 6.5 |
| o_ps1 | OUT 1：W1N↑（WE↑ の最大＋74S08＋74S138）→ 74LS74 の PS1 → DSY（次の CLKOUT↑ の最小、tSU） | 290.0 | 283.5 | 6.5 |
| o_si_su | OUT 1：74LS374 の Q（W1N↑＋CLK→Q）が SI4↑（次の CLKOUT↑ の最小）より前 | 290.0 | 261.5 | 28.5 |
| o_si_h | OUT 1：SI4↓（2 つ後の CLKOUT↑＋tCO）が次の OUT 1 の W1N↑（2 サイクル後の WE↑ の最小）より前 | 590.0 | 525.0 | 65.0 |
| o_clr | OUT 1：SI4↑ → 74S04 → 74S08 → PS1 の /CLR → Q が、次の CLKOUT↑（tSU）より前 | 180.0 | 92.5 | 87.5 |
| t_dec | TBLW：番地（td1）→ 74S244 → 74S260 → DIA の入力が WE↓（最小）より前（DIA は WE と番地の AND なので、ひげを出さない） | 95.0 | 65.0 | 30.0 |
| t_cw | TBLW の書込みの幅：/CS↓（WE↓ の最大＋74S08（RAMWEN）＋DIA（-15）＋74S08）から /WE↑（WE↑ の最小＋0）まで ≧ tCW [V] | 45.0 | 40.0 | 5.0 |
| t_dw | TBLW：データ（td8）→ HM6168H（/WE↑ ＝ WE↑ の最小＋0、tDW） | 190.0 | 140.0 | 50.0 |
| t_dh | TBLW：/WE↑（WE↑ の最大＋74S08）→ HM6168H の保持が、データの保持（CLKOUT↓＋tv）より前 | 240.0 | 222.5 | 17.5 |
| t_wr | TBLW：番地の変わり（WE↑ の後。注4）は 74LS157 を通り、/WE↑ は 74S08 を通る。74LS157 の遅れ（資料に最小がないので典型 9）が 74S08 の最大より大きいこと（tWR 0） [V] | 9.0 | 7.5 | 1.5 |
| s_bio | BIO・INT：CLKOUT↑（最大）＋tCO → DSP（次の CLKOUT↓、tsu） | 200.0 | 175.0 | 25.0 |
| s_rs | RS：CLKOUT↓ → 74S244 → 74S04 → DRS（tCO）→ DSP（次の CLKOUT↑、tsu(R)） | 90.0 | 79.0 | 11.0 |
| s_or | IN 0 の後の古い「語あり」：SO3↑（DEN↓ の最大＋DIB）→ 67401 の OR↓ → 74LS21 が、次の CLKOUT↑（最小、tSU）より前 | 290.0 | 185.0 | 105.0 |
| s_und | 続けての IN 0：SO3↓（DEN↑ の最大＋DIB）→ 67401 の OR↑（tORH）→ 74LS21 → 74S03 → 引上げ → UNDERRUN の FF（次の SO3↑ ＝ 2 サイクル後の DEN↓ の最小、tSU） | 445.0 | 377.5 | 67.5 |
| s_ovr | 続けての OUT 1：SI4↓ → 67401 の IR↑ → 74LS21 → 74S03 → 引上げ → OVERRUN の FF（次の SI4↑、tSU） | 380.0 | 137.5 | 242.5 |
| s_ir | OUT 1 の後の古い「空きあり」：SI4↑ → 67401 の IR↓ → 74LS21 が、その次の CLKOUT↑（最小、tSU）より前（それまでは PS1 で隠す） | 180.0 | 100.0 | 80.0 |
| p_ir3 | Fabric の Shift In の終わり：SI3↓（q0＋tCO＋STB）→ ヘッダ → 67401 の IR↑（tIRH）→ U53（74LS21）→ ヘッダ → Fabric の RDY（次の MCLK ＝ q2＋tCO、tSU） | 125.0 | 103.0 | 22.0 |
| p_or4 | Fabric の Shift Out の終わり：SO4↓（q0＋tCO＋STB）→ ヘッダ → 67401 の OR↑（tORH）→ U54（74LS21）→ ヘッダ → Fabric の RDY（次の MCLK、tSU） | 125.0 | 118.0 | 7.0 |

- 余裕の薄いところは、TBLW の番地の保持 t_wr（1.5 ns [V]）、OUT・TBLW のポートの選択 o_sel（5.0）、TBLW の書込みの幅 t_cw（5.0 ns。tCW を 40 とみた [V]）、OUT の保持 o_hold・o_ps1（6.5）、拍のラッチの読出し i_tick（7.0）、DTACK（8.0）、ASQ・DS（8.5）。CLKIN を 20.5 MHz（DR-035 の上限）にすると、DSP の側の行は tc の差（約 5 ns）だけ減る。
- DR-205 で、番地の 74S244 が o_sel（14 → 5）と t_dec（39 → 30）に、RAMWEN の 74S08 が o_hold・o_ps1（14 → 6.5）に、CLKOUT の 74S244 が s_rs（20 → 11）に足された。t_cw は RAMWEN の 74S08 が足され、DIA を 15 ns の品にした分と合わせて 2.5 から 5.0 になった。o_dec（OUT の 74S138 の選択が /G2A より前）を足した。
- t_cw が足りなければ、TBLW の選択を PAL を通さずに作る（74S04 で WE を反転し、74S00 で ZA・ZB の NAND と合わせ、74S08 で MEN と AND する）。74S00 が 1 個増え、/CS↓ は約 7.5 ns 早くなる [O]。ただし WE のピンに 74S の入力が増えるので、反転は 74S244 の後か RAMWEN から取る（DR-205）。
- i_release と o_release は、TMS32010 のバスの明け渡しの特性値（試験していない値）の最悪で負になる。TMS32010 に /OE のない RAM をつなぐかぎり残る重なりで、台帳 §3.2 の「バス衝突の目安」と同じ。実回路で確かめる [V]（OI-119）。

## 07　エミュレータとの関係と確かめ方

- エミュレータ（dsp.rs、console.rs）は 03・04 の規則に合わせた（DR-171）：
  - RS・PRGBUS・数は DRS と同じ式で、前の CLKOUT で取った CTRL.RESET（`rs1`。電源投入時は 1）から決める。CTRL を書いてから RS が下がるまで 1 CLKOUT 増え、RS の L は 5 サイクル以上になった。
  - 拍のラッチは、時刻 t の CLKOUT の頭で t − tc/2 までの拍を取る（DSY の TKS・TKP。前は t まで）。RS が L の間は 0（前は CTRL.RESET の間）。
  - IN 2 の bit 15–7 は 0（前は bit 15–8 が入力 FIFO の語数。DR-053 (1) の一部を置き換えた。67401 は数を出さず、Fabric の Shift In と DSP の Shift Out は時計が違うので、外のカウンタを DSP の時計で正しく読めない）。SDK の dsp.inc から DSP_IS_COUNT_SH を除いた（使っているサンプルはない）。
  - IN 1・4〜7 は、データバスに残っている前の値（前は 0）。
  - bridge とプログラムの窓の正しい語のアクセスは、S0 が q2 なら 1 ウェイト、q0 なら 2（前は 0。B 基板の窓と同じ `bports_waits`）。DSP をスロット K+1 の終わりまで進めてから効かせ、読出しもその時点の値。
- 回路とエミュレータの違い [V]：
  - TRIGGER 3 の H か L が tc より短いと、回路は拍を落とすことがある（04）。エミュレータは全部取る。
  - OUT 1 の語が FIFO に入るのは回路では約 1.5 サイクル後で、満杯の判定も SI4↑ のとき。エミュレータは OUT 1 のサイクルで入れて判定する。
  - OUT 1 と IN 0 の直後、67401 の IR・OR が SI・SO のパルスの間に下がるので、BIO と IN 2 が少しの間「空きなし」「語なし」を返しうる。エミュレータはすぐ正しい値を返す。
  - 空の IN 0 で、読む間に Fabric が書いた語が出てくることがある。エミュレータは前の語。
  - CTRL を書いた後の RS1 の CLKOUT（05）。STATUS・RESPONSE の読出しの時点（回路は 68000 がデータを取る直前の値）。
  - IN・OUT・TBLW の後のバスの重なり（06 の i_release、o_release）と TBLW の書込みの幅（t_cw）は、エミュレータは扱わない。
  - BIOZ が BIO を見る時点（DR-032）。エミュレータの BIO は CLKOUT の頭の値で、回路の CLKOUT↑ の FF を、そのサイクルの終わりに見るのにあたる。
  - 68000 が RESET を 0 に書いてから PG が下がるまでの窓のアクセス（03）。規約で禁じる。
- 結果：全体の指紋（`fingerprint`、240 フレーム×3）は c036e2b014fd3e62 から bdd6af7c4f20e6b6 になった（同じ組立て。2 つの窓の待ち、RS1、拍の取込みの時点）。Python の試験（SDK とサンプル）は全部通る。
- `py tools/dspboard/dspboard_logic.py`（seed 1）：
  - DBC（入力の 1,024 通りのうち、74LS138 の出力 2 と PRGSN が同時に L の 256 通りを除く 768 通り）・DRD（16,384 通り）・DIA（2,048 通り）は、意図した論理と同じ。DBQ の SC は PSEN・A2・A1 の全部で 74S138 の符号。
  - DSP のポート：DIB と 74S138 を、DEN・WE・ZA・ZB・A2–A0・RS・電源投入の入力の全部（DEN と WE が同時に L を除く 384 通り）で回し、dsp.rs の port_value・port_write と同じストローブ。
  - DSY：入力 12 本とレジスタ 5 本の 131,072 通りで、次の値が意図と同じ。
  - 窓の答え：68000 のバスサイクル 2,704（正しい語のアクセス 1,621、プログラムの窓の PRGBUS のあり・なし、外れた番地、バイト、ほかの番地。S0 の位相を混ぜ、縁の tSU と保持にかかる入力は乱数）で、DTACK を見る立下り、正しくないアクセスに DTACK を出さないこと、書込み・0x06 の読出し・プログラムの窓の書込みだけが 1 周期のストローブを出し、符号がその前後の縁で正しいこと。
  - RS と PRGBUS：DRS を CLKOUT ごとに 600 回ずつ 40 本（RESET は乱数）、エミュレータの規則（`EmuReset`）と縁ごとに同じ。電源投入の 64 通りと RESET の幅 1〜12 CLKOUT で、04 の決まり。
  - 拍のラッチ：DSY を CLKOUT↑ ごとに 3,000 回ずつ 4 本回し、非同期の TRIGGER 3（H と L は tc＋30 ns 以上）の拍 1,956、IN 2 の読出し 1,758、RS を混ぜて、TICK と BIO（BIOSEL＝3）がエミュレータの規則（`EmuTick`）と同じ。H が tc より短い TRIGGER 3 では、回路は 467 拍のうち 233 拍だけ取った（差として数えるだけ）。
  - 時計をまたぐ道：05 の表（300 回、最悪は RESET から RS↓ が 787 ns、PRGBUS から PG↑ が 140 ns）。
  - seed 2〜6 も誤り 0。時間の予算（06）の 41 の経路（DR-205 で o_dec を足した）のうち、[V] でない行に負の余裕がない。
- 式をわざと変えると（プログラムの窓を PRGBUS で切らない、STATUS の bit を取り違える、TBLW で RAM を番地だけで選ぶ、68000 の書込みの間ずっと RAM を選ぶ、74LS245 を PRGBUS で切らない、RS の間もポートのストローブを出す、IN 3 の間も INT を出す、SI の保留を BIO で隠さない、拍のラッチを IN 2 の縁ですぐ消す・消さない、WQ を落とさない、応答の読出しにストローブを出さない、SC の符号を取り違える、RS を 5 サイクルより短くする、PRGBUS を早く出す、74LS157 を遅くする）食い違いが出る（`test_dspboard.py` の 28 件のうち 16 件）。
- エミュレータの試験：tests/dsp.rs の `prgbus_follows_reset_and_gates_the_program_window`（RS1 の分の 1 CLKOUT）、`status_port_and_mailbox`（bit 15–7 は 0）、`a_short_reset_holds_rs_for_five_cycles`、`in_from_an_undriven_port_reads_the_bus`（emulator.md §04）。
- 部品ごとの HDL の模型（DR-176）：02〜04 の回路と Fabric の port 3・4 の部品を、部品ごとの Verilog（`tests/dspboard_hdl/dspboard.v`。PAL は `dspboard_logic.py --verilog` で作る `dspboard_pal.v`、TTL・メモリ・67401 は `tests/hostbus_hdl/ttl.v`）でつなぎ、エミュレータの試験 `dsp_trace` の記録（bridge とプログラムの窓の 68000 のバスサイクルと RESET 命令、Fabric の port 3・4 のアクセス、DSP の命令サイクルごとのピンとバスの動き、音声クロックの拍、終わりの状態とプログラム RAM）で回して突き合わせる（`py tests/dspboard_hdl/run.py`。手順は `tests/dspboard_hdl/README.md`）[P]。TMS32010 は試験台が台帳 §3.2 の時刻でピンを動かす。エミュレータには、試験のときだけ命令サイクルごとの記録を取る口（`DspPort::trace`）を足した。
  - 2 つの時計の位相：試験台の DSP の時計は、エミュレータの命令サイクルの頭から 87.5 ns 遅らせる。CTRL の書込みから RS1 まで（05）は、この位相で縁まで同じになる（命令サイクルの頭と書込みの時刻の差が 50 ns の倍数なので、62.5〜112.5 ns でそろう）。MAILBOX から INT は 162.5〜212.5 ns でないとそろわず、1 つの位相ですべての道はそろわない。そこで INT・BIO・IN 2 と STATUS の印は、エミュレータの値が前後 4 サイクルの間に変わった bit と、OUT 1・IN 0 の直後（上の [V] の差）を違ってよいものとして数だけを数えた。2 つの時計をまたぐ道で縁まで同じなのは RS1 だけで、ほかは数サイクルの中で同じ。
  - 部品の表を Verilog に起こし、RESET 命令を筋書きに入れたところで、CTRL の 74LS175 の /CLR が RESN（電源投入だけ）だと、RESET 命令の後の CTRL がエミュレータ（既定に戻す）と違うと分かり、/CLR を RSTN にした（03。ヘッダに RSTN を足した。02）。
  - 直した後、乱数の筋書き 2 本（約 8 ms ずつ）で、68000 のサイクル 3,002（読出し 2,135、書込み 774、バスエラー 93。ほかに RESET 命令 7）、DSP の命令サイクル 81,656（フェッチ 66,712、IN 3,748、OUT 2,458、TBLW 1,619）、Fabric の port 3 の書込み 909・port 4 の読出し 2,189、拍 11,120 の全部で、DTACK の待ち、68000 と DSP が読んだ値、RS・PRGBUS、BIO・INT、拍のラッチ、Fabric が port 4 から読んだ語、終わりの CTRL・印・プログラム RAM がエミュレータと同じ（印の窓の中の違いは STATUS 163、IN 2 13、BIO 2,747、INT 100）。port 4 の語は回路で約 1.5 サイクル遅れて入るので、Fabric の読出しは 823 回で 1〜2 スロット遅れた。Yosys でも PAL とつなぎ方を読める。
  - PAL の式をわざと変えると（プログラムの窓を PRGBUS で切らない、STATUS の bit を取り違える、TBLW で RAM を番地だけで選ぶ、68000 の書込みの間ずっと RAM を選ぶ、IN 0 の番地を取り違える、BIOSEL 0 で出力を見る、拍のラッチをすぐ消す・消さない、WQ を落とさない、応答の読出しにストローブを出さない、SC の符号を取り違える、RS を 5 サイクルより短くする、PRGBUS を早く出す）、どれも食い違う（`tests/dspboard_hdl/test_dspboard_hdl.py`）。74LS245 を PRGBUS で切らない、IN 3 の間も INT を出す、BIO で SI の保留を隠さない、RS の間もポートのストローブを出す、は筋書きと印の窓のため見えない（`dspboard_logic.py` の縁ごとの模型が見る）。初めは TBLW で RAM を番地だけで選ぶ変更などが見えず、試験台が浮いたデータバス（z）を誤りにせず、OUT・TBLW のデータを WE↓ の後に出していたためと分かって直した。

- DR-205（TMS32010 の出力の緩衝）の後：`dspboard_logic.py` の確かめは全部誤り 0（時計をまたぐ道の最悪は RESET から RS↓ が約 851 ns で、05 の上限の内）。HDL の模型は記録 2 本（DSP の命令サイクル 81,656）でエミュレータと食い違い 0。DIA と OUT の 74S138 の WE を RAMWEN にしても論理は同じ（03・04）で、緩衝は時間だけを変えるので、エミュレータは変えていない。

## 08　部品表

| 部品 | 数 | 役目 |
|---|---|---|
| PAL16L8A | 2 | DBC、DIB |
| TIBPAL16L8-15C | 1 | DIA（DR-205 で PAL16L8A から。t_cw のため） |
| PAL20R8A | 2 | DBQ、DSY |
| PAL20L8A | 1 | DRD |
| PAL16R6A | 1 | DRS |
| 74S138 | 2 | 68000 のストローブ、DSP の OUT |
| 74LS175 | 1 | CTRL（RESET、BIOSEL、IRQ_EN） |
| 74LS374 | 6 | メールボックス 2、応答 2、OUT 1 のデータ 2 |
| 74LS244 | 5 | 読出しの上位 8 bit の 0、IN 0 の 2、IN 2 の 2 |
| 74LS245 | 2 | 68000 とプログラム RAM のデータ |
| 74LS157 | 3 | プログラム RAM の番地の切替 |
| 74LS74 | 3 | COMMAND、RESPONSE、UNDERRUN、OVERRUN、PS1（1 個余る） |
| 74S03 | 1 | IODTKN、IRQ2N、UNDERRUN・OVERRUN の D |
| 74S04 | 1 | AS、CLKOUTN、SI4N、BD0 の反転（2 個余る） |
| 74S08 | 1 | RAM の /CS・/WE、PS1 の /CLR、RESPONSE の /CLR |
| 74S260 | 1 | ZA（A11–A7 が 0）、ZB（A6–A3 が 0） |
| 74S244 | 2 | TMS32010 の A11–A0 と CLKOUT の緩衝（DR-205。3 個余る） |

- HM6168H-55×4、TMS32010、20 MHz の発振器とジャンパは board.md の DSP の行。UNDERRUN・OVERRUN の D の引上げ（1 kΩ）2 本は子基板。
- 回路図（DR-179。`hardware/pcb/dsp/`、定義は `tools/schematic/boards/dsp.toml`）では、ほかに CLKIN の引上げ 1.0 kΩ、2×25 のソケット 2 本、電解 22 µF×2、パスコン 0.1 µF×53（DR-205 の 2 個を含む）。部品は Fabric の port 3・4 の分を含めて 114 個。IODTKN の引上げは A 基板（input.md §08）、IRQ2N はレベル 2 の線の引上げ（A 基板。hostbus.md §04）。

## 09　未確定の点

課題台帳は OI-119、OI-123。DSP 子基板の大きさは OI-113、OI-093。

- [V] HM6168H-55 の書込みの時間（tWP・tCW・tDW・tLZ）。TBLW の書込みの幅 t_cw の余裕 5.0 ns（DR-205 の後）は tCW を 40 とみた値で、足りなければ 06 の [O]。
- [V] TMS32010 の出力の電流（IOL 2 mA、IOH 0.3 mA）は台帳に直流の値がなく、仮の値（`tools/schematic/io.toml`）。DR-205 の後、点検（`tools/schematic/review.py`）で超えるものは 0。WE と MEN は 74S08 の入力 1 つでちょうど 1.00 倍。
- [V] TMS32010 のバスの明け渡し（特性値）の最悪で、IN・OUT・TBLW の次のフェッチと 15〜30 ns 重なる（06）。TBLW の番地の保持（t_wr）も、74LS157 の最小の遅れに頼る。負荷の容量の遅れ（`tools/schematic/loadtime.py`）を足すと −0.7 ns（RAMWEN 46 pF で 2.2 ns。入力だけで 35 pF あり、線を短くしても足りない）。74S244（番地の緩衝）の最小の遅れが 0.7 ns 以上あれば閉じる。v1 は回路を変えず、作った基板で WE↑ と RAM の番地のピンの変わりを測る（DR-217）。
- [V] 67401 の時間：2026-12-03 に資料の値（MMI85 p.7-19）で s_or・s_ir・s_ovr と port 3・4 の Fabric の側（p_ir3・p_or4）を閉じた（DR-175）。残るのは、H のままの SI・SO が空きや語が着いたときに効くこと（資料の図 4・図 9）：満杯の FIFO に OUT 1 したとき、SI4 の H の間に Fabric の Shift Out の空きが入口に着くと、その語は入る（OVERRUN の印は SI4↑ の IR で立つ）。空の FIFO の IN 0 で、SO3 の H の間に Fabric の書いた語が着くと、その語を読んで取り出す（UNDERRUN の印は SO3↑ の OR で立つ）。着くまでの時間は通り抜け（tPT、最大 3 µs、最小は資料にない）で決まり、エミュレータ（OUT 1・IN 0 のときの中身で決める）と違いうる。
- [V] RS1 の FF（74LS175 の Q を CLKOUT↓ で取る）と、FIFO の印を取る DSY の 1 段の準安定。次の段までの 1 サイクル近くで落ち着くとみた。
- [V] BIOZ が BIO を見る時点（DR-032）。拍の BIO と IN 2 の印の古さは、この時点で変わる。
- [V] TRIGGER 3 の幅と DSP のクロック（04）。DSP のクロックを遅くするか、音声クロックの入力を速くすると、回路は拍を落とすことがある。
- [V] DSP 子基板の大きさ（約 240×140 mm）、位置。ヘッダは 2×25 の 2 本に決めた（DR-179 [P]）。06 ではヘッダと配線を片道 1.5 ns とみた。
- [V] 67401、HM6168H-55、74S260 の足の並びを 1985 年の資料で確かめていない（DR-179。OI-123）。HM6168H の番地と I/O の並びは、書く側と読む側が同じ線を通るので、違っても働きは変わらない。
- [V] TMS32010 の MC/MP̄ を L に固定する扱い（台帳 TMS32010.md §2）。CLKIN の引上げ 1.0 kΩ（DR-179）。
- [P] RESET を 0 に書いてから PG が下がるまでの窓のアクセスと、MAILBOX・RESPONSE の競りは、ソフトの規約で避ける（03・05）。BIOS と SDK の文書に書く。
