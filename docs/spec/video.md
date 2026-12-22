# A 基板の映像の部の回路（最終試作機）

v0.5（2026-12-02）。DR-158、DR-159、DR-161、DR-162、DR-164、DR-167、DR-168、DR-260。v0.5 で、ACRTC のブリッジ（04）も部品ごとの Verilog の模型にし、エミュレータのブリッジの記録と突き合わせた（10）。v0.4 で、VRAM の側と出力の段を部品ごとの Verilog の模型（`tests/video_hdl`）にし、エミュレータの記録と突き合わせた（10）。v0.3 で、映像の窓の書込みの DTACK（PAL_CTRL・VIDEO_IRQ・LINE・LINE_CMP）を VDC から入力の部の WQ（[input.md](input.md) §05）に移し、VDC の DTACK を読出しの IODTKN とパレットの書込みの PDTKN に分けた（08、09）。v0.1（2026-12-01）は ACRTC の 2 つのバス（VRAM の制御と、CPU・Fabric とのブリッジ）だけだった。v0.2 で、表示の読出しから先（表示のラッチ、画素、パレット、カーソル・点滅、ブランキング、RGB、同期、ラスタの番号と映像の割込み、パレットと割込みの CPU の窓）を足した（05〜08）。v0.1 の §05〜§08 は §09〜§12 になった。PAL の式は `tools/video/pal/video.pal`、確かめる道具は `tools/video/video_logic.py`（03・04）と `tools/video/output_logic.py`（05〜08）。

## 01　前提と範囲

- board.md §02 の「映像」のブロックの回路を、ピンまで決める。HD63484-8（ACRTC）の VRAM の側（HM4864A-12×16 の RAS・CAS・WE、番地の切替、描画の読出しの緩衝器）、ホストの側（68000 と Fabric の port 1 の取り合い、CS・DACK・R/W・RS、データの緩衝器とラッチ、DTACK）、出力の段（表示のラッチ、画素のシフトレジスタと横のズーム、パレット、カーソル・点滅、ブランキング、RGB、BA7230LS への同期）、ラスタの番号と映像の割込み、映像の窓（パレット、PAL_CTRL、VIDEO_IRQ、LINE、LINE_CMP）。
- 元にする決まり：仕様書 §05（ACRTC の窓、VRAM 128 KiB、映像の窓 270000–27003F）・§06（port 1）・§07（映像）、DR-016（CS の登録と同期化の FF）、DR-022（DMA の手順）、DR-027（パレットの 2 面と DIRECT）、DR-052（バスの時間切れ）、DR-053（映像の割込みとレジスタの規則）、DR-069（出力の段）、DR-079（ブリッジの窓の時間切れ）、DR-091（P1A の答えの数え方）。ACRTC の時刻は台帳 [HD63484.md](../parts/HD63484.md) と [host-acrtc-interface.md](../parts/host-acrtc-interface.md) §2・§3。B 基板の側（P1A の DACKN、OP の向き OPW、FD、U45–U47、IL）は [fabric.md](fabric.md) §03（スロットの中の時刻）・§06（P1A の式）・§08（ポートの側）。窓の選択（74LS138 の出力 0 と 7）は [hostbus.md](hostbus.md) §04。RGB エンコーダは台帳 [BA7230LS.md](../parts/BA7230LS.md)。
- 書き方は hostbus.md §01 と同じ。ブリッジとパレットの書込みは 16 MHz の縁 n で数え、スロット k＝n div 4、位相 q＝n mod 4（q0 がスロットの頭）。68000 の立上りは偶数の縁で、S0 の縁を e0 とすると S2＝e0＋2、S4＝e0＋4。VRAM の側は映像系の 21.47727 MHz の立上り（間隔 τ＝46.56 ns）で数え、ACRTC のメモリサイクル（2CLK の 2 周期、8τ＝372.5 ns）の中の位相を φ0〜φ7 と書く（φ0 はサイクルの頭の 2CLK↓）。出力の段はドットの時刻 DCK（φ3 と φ7 で立ち上がる）で動き、メモリサイクル m の前半のドットを 2m、後半を 2m＋1、ドット n の DCK の立上りを E(n) と書く（E(2m) は φ3、E(2m＋1) は φ7）。
- PCB v1 の合格の条件（pcb.md §03）の 1（ピンまで決まった回路）と 3（時間の予算）にあたる。2（HDL の模型とエミュレータの一致）は、VRAM の側と出力の段（03、05〜08。DR-167）とブリッジ（04。DR-168）で済んだ。エミュレータは同じ規則に合わせた（DR-159、DR-162。10）。

## 02　構成

| 部分 | 部品 | 役目 |
|---|---|---|
| VRAM | HM4864A-12×16 | 64K 語×16 bit。1 bit が 1 個 |
| VRAM の時刻 | VTM（TIBPAL16R8-15C） | 21.47727 MHz を 4 分周した 2CLK、RAS・CAS・WE、描画の読出しの緩衝器、番地の切替（03） |
| 番地 | 74S373×2 | ACRTC の MAD15–0 を RAS↓ で取り、行（MAD7–0）と列（MAD15–8）を交互に DRAM の A7–A0 に出す（03） |
| 描画の読出し | 74S244×2 | DRAM の Dout から MAD へ（03） |
| ブリッジの調停 | ABR（PAL16R8A）、74S74、74S32 | CPU の CS（CQ）、R/W・RS の切替（FS・FSD）、ACRTC の DACK（FO）、ラッチと緩衝器の許可（04） |
| 窓の解読と答え | ADC（PAL16L8A）、74S260 | 窓の中の番地と幅（SEL）、CPU のデータの緩衝器の許可、DTACK と BRG（04） |
| R/W・RS の切替 | 74S157 | CPU と Fabric の R/W・RS を FS で選ぶ（04） |
| CPU のデータ | 74LS245×2 | CPU の D15–D0 と ACRTC の D15–D0（ACD）の間（04） |
| Fabric のデータ | 74LS373×2、74LS244×2 | DMA の読出しのラッチ（ACD から FD へ）、書込みの緩衝器（FD から ACD へ）（04） |
| 同期化 | 74LS175×2 | DREQ・DTACK の 2 段、DONE の 1 段（DR-016） |
| 表示の読出し | VLD（PAL20R8A）、74S74、74LS377×2 | ドットの時刻 DCK、AS の印 AV、表示の語のラッチ、シフトレジスタへの読込みの時刻（05） |
| 画素 | 74LS194×4、74LS169、74S00、74LS175 | シフトレジスタ、横のズーム、カーソルとブランキングの遅れ、HBlank（05、07） |
| 属性 | 74LS377 | HSYNC の最後のメモリサイクルの HZ・HSD・BLINK1（05） |
| パレット | Am27LS03×6、FAD（PAL16L8A）、74LS157、74LS163 | 16 語×12 bit の裏と表、表の番地、写しの番地（05、08） |
| RGB | 74LS374×2、抵抗 | 画素のレジスタと 4 bit×3 の DAC（05） |
| 同期 | VSY（PAL16R8A） | BA7230LS の SYNC・BFP・PCP（06） |
| ラスタの番号と割込み | VIQ（PAL16R8A）、74LS163×2、74LS377、74LS688、VPR（PAL20R6A） | LINE、VBlank、LINE_CMP と一致、割込みの許可と保留（07） |
| パレットの書込み | VPC（PAL16R8A）、74S74 の残り | 写しと CPU の書込みの調停（08） |
| 映像の窓 | VDC（PAL20L8A）、VRD（PAL16L8A）、74LS244×2 | 解読と DTACK、LINE・VIDEO_IRQ の読出し（08） |

- つなぎの部品は 54 個（VRAM の側 5、ブリッジ 14、出力の段 35）。出力の段は、board.md §02 の見積り（表示のラッチ 約 11、パレット 74LS189×6＋制御 約 4、割込み 約 2、合わせて 約 23）より 12 個多い。見積りにない PAL（同期、パレットの調停、窓の解読と読出し）と、LINE・LINE_CMP のカウンタと比較器、読出しの緩衝器の分。A の面積は board.md §02 と OI-113（DR-161）。
- PAL は 11 個。VTM と DCK は 21.47727 MHz、VLD・VIQ・VSY は DCK、ABR・VPC・VPR は 16 MHz の縁（C16）ごとに動き、ADC・FAD・VDC・VRD は組合せ。ABR と VPC の位相は CLK8 と BCT の F0 から読み、カウンタを持たない（staging.md §03 と同じ）。
- DRAM の Din は MAD に直につなぐ（書込みのデータは ACRTC が MAD に出す）。Dout は 74S244 と、表示のラッチ（05）へ。
- 映像系のクロックの領域は 2 つ：DCK（表示と同期、ラスタの番号）と C16（パレットの書込み、割込みのレジスタ、CPU の窓）。替わり目は、HSYNC を C16 で取る HS1（08）、VBE・HB・EQN を C16 で見る VPR（07）。

## 03　VRAM の制御

```
; VTM (TIBPAL16R8-15C, 21.47727 MHz)
/P0 := P0
/P1 := P1*P0 + /P1*/P0
/P2 := /P1*/P2 + P1*/P0*/MCYC + P1*P0*P2
/RASN := /P2*P1 + P2*/P1 + P2*/P0
/CASN := P2*/P1*/P0*MRD*HSYNC + P2*/P1*P0*/MRD*HSYNC + /CASN*P2*/P1*P0 + /CASN*P2*P1
/WEN := /P2*P1*/MRD + P2*/P1*/MRD + P2*/P0*/MRD
/BUFN := P2*/P1*P0*MRD*/DRAW*HSYNC + /BUFN*P2*P1
/COEN := /P1*P2 + P1*/P0*MCYC + P1*P0*/P2
```

### 位相

- P1・P0 は 4 分周の数で、P1 が ACRTC の 2CLK（φ0 と φ4 で下がり、φ2 と φ6 で上がる）。P2 はメモリサイクルの後半の印で、位相は φ＝4·P2＋2·P1＋P0。
- P2 は、前半・後半とも 3 つ目の立上り（φ3・φ7 にする立上り）で ACRTC の MCYC（前半 L）を取り直し、4 つ目で反転する。電源投入のどの値からも 3 立上り以内に ACRTC のサイクルにそろう（10）。2CLK は VTM が作るので、ACRTC と VTM の位相は 4 分周の数のずれだけで、P2 で直る。
- 21.47727 MHz の周期 46.6 ns に、PAL の A 品（tSU 25＋tCO 15）では余裕が 6.6 ns しかないので、TI の TIBPAL16R8-15C（tSU 15、tCO 12。1985年の本 [D TITTL85V4 p.3-37] に予告の印なしで載り、値は 1986年の版 [D TITTL86V4 p.3-40]。[PAL.md](../parts/PAL.md)）にした [P]。

### 信号

| 信号 | 位相（L の間） | 条件 |
|---|---|---|
| RAS（RASN） | φ3〜φ7 | いつも |
| CAS（CASN）の読出し | φ5〜φ0 | HSYNC が H（MRD H） |
| CAS の書込み | φ6〜φ0 | HSYNC が H（MRD L） |
| WE（WEN） | φ3〜φ7 | MRD が L（早い書込み） |
| 描画の読出しの緩衝器（BUFN） | φ6〜φ0 | DRAW L、MRD H、HSYNC H |
| 行の番地の出力（ROEN ＝ P2） | φ0〜φ3 | いつも |
| 列の番地の出力（COEN） | φ4〜φ7 | いつも |

- ACRTC の出力（MCYC、MRD、DRAW、HSYNC）は 2CLK↓ の後に変わる（tMCYCD 40、tMRDD・tDRWD・tHSD 70 ns）。VTM はそれを、変わらない立上りでだけ見る（MCYC は φ3・φ7 にする立上り、MRD・DRAW・HSYNC は φ3〜φ7 の立上り）。
- HSYNC が L の間（リフレッシュと属性のサイクル）は CAS を出さず、RAS だけのリフレッシュになる。リフレッシュの番地は MAD7–0 に出るとした [V]（emulator.md §03）。
- 番地のラッチ（74S373×2）は LE＝RASN で、φ0〜φ2 は ACRTC の MAD を通し、RAS↓（φ3）で閉じる。行のラッチの出力は ROEN（P2）が L の前半、列は COEN が L の後半に出し、どちらも DRAM の A7–A0 につなぐ。ACRTC の語の番地の bit 0〜7 が行、bit 8〜15 が列（emulator.md §03 と同じ）。
- 描画の読出しの緩衝器（74S244×2）は、ACRTC が MAD から番地を離した後（中ほどの 2CLK↓＋tMAAZ）の φ6 で出し、CAS と一緒に φ1 で戻す。ACRTC は φ0 の 2CLK↓ で取り込み、保持 tMRDH 10 ns は余裕 24.6 ns で取れる。日立の応用資料（Fig 5-8）も緩衝器を DRAW・MRD・CAS で開く。戻りが ACRTC の次のサイクルの番地の出始めと重なりうる点は 12 [V]。
- 表示の読出し（DRAW H）では緩衝器を出さず、Dout は表示のラッチ（05）だけが取る。横のズームで同じ番地を繰り返すサイクルでも、VTM は RAS・CAS を出す（VTM は AS を見ない）。

## 04　ACRTC のブリッジ

```
; ABR (PAL16R8A, 16 MHz)
/CQN := /CLK8*/ASN*/SELN*/CQN + /CLK8*/ASN*/SELN*FSN*FSDN + CLK8*/CQN
/FSN := /DKFN*CQN*CLK8 + /DKFN*CQN*ASN + /DKFN*CQN*SELN + /DKFN*CQN*/FSDN + /FSN*/DKFN + /FSN*/FON
/FSDN := /FSN
/FON := /DKFN*/FSN*/FSDN
/RL := /FON*/OPW*DTS + /RL*/RHN
/RHN := /DKFN*/FSN*/FSDN*/OPW + /RHN*CLK8 + /RHN*/F0 + /RHN*/FSN + /RHN*/FSDN
/FWN := /DKFN*/FSN*/FSDN*OPW + /FSN*/FON*OPW
/WQN := /CLK8*/ASN*/SELN*/RW*/CQN + /CLK8*/ASN*/SELN*/RW*FSN*FSDN + CLK8*/WQN

; ADC (PAL16L8A)
/SELN = /WINN*Z1*Z2*/RW + /WINN*Z1*Z2*/UDSN*/LDSN
/CBN = /CQN*/ASN + /CQN*/WQN
IF (/CQN*/ASN*/ACDTN*/UDSN*/LDSN) /IODTKN = /CQN
IF (/CQN*/ASN*/UDSN*/LDSN) /BRGN = /CQN
```

### 窓の解読（ADC）

- WINN は 74LS138 の ACRTC の窓（A12＝0 の 4 KiB。hostbus.md §04）、Z1・Z2 は 74S260 の 5 入力の NOR で、A11–A2 がどれも L のとき H。A1 は RS（0 が AR・SR、1 がデータ）。
- SEL は、読出しは語（UDS・LDS が両方 L）のときだけ、書込みは幅によらない。68000 の書込みの UDS・LDS は S4 の後に下がるので、S4 の縁では幅が分からない。バイトの書込みは 68000 が同じバイトを両方のレーンに出すので、ACRTC には語の書込みとして届く。
- DTACK（IODTKN）とブリッジの待ちの印（BRGN。DR-079）は、CQ の間に AS が L で語のアクセスのときだけ、開放コレクタの代わりに 3 ステートで L を出す。バイトのアクセスは DTACK も BRG も出ず、バスエラーで終わる（下の「バイトのアクセス」）。

### CPU のアクセス

- CQ（CQN）は CPU の CS の登録。偶数の縁（CLK8 が L）で AS・SEL を見て、FS も FSD も出ていなければ立てる。奇数の縁では保ち、AS か SEL が戻ったのを見た偶数の縁で戻す。取り合いがなければ S4 の縁で立つ。
- CS のピンは、CQN を C16N（staging.md §02 の 74S04）の立上り（半周期後）で 74S74 に取り直し、74ALS32 で ASN と OR したもの。半周期遅らせるのは、68000 の R/W（S2＋t_div＋tCHRL）から 74S157 を通って ACRTC に届くまでに、CS↓ の 50 ns 前（tRWS）を取るため（余裕 16.6 ns。遅らせなければ −11.5 ns）。CS↑ は AS↑ から 74ALS32 の後。OR は前は 74S32 で、入力の電流（L で 2 mA）が 68000 の AS と ACRTC の DTACK に重かったので、74ALS32（0.2 mA）にした。遅れの最大は資料になく 14 ns とした [V]（DR-203）。
- WQ（WQN）は CQ と同じ縁で取る書込みの印で、CQ が戻るまで保つ。CPU と ACRTC の間の 74LS245×2 は、向き（DIR）が WQN（H で ACRTC から CPU へ。AS の後に R/W が戻っても向きを変えない）、許可（CBN）が CQ の間で、読出しは AS が戻るまで、書込みは CQ が戻るまで（ACRTC が CS↑ で取る値を保つ）。
- ACRTC は、CS↓ の 40 ns 後以降の最初の 2CLK の立上り（T1）で CS を認識し、次の立上り（T3）の後に DTACK を出す（tDTKZL）。ADC を通って 68000 に届き、68000 はその後の最初の立下りで認識する。中央の遅れの条件で、取り合いがなければ 3〜4 ウェイト（2CLK の位相が一様なら半分ずつ）、1 アクセス 7〜8 クロック。DR-016 の CS の登録（S4 の立上り＋20 ns）の 2〜4 ウェイトより、CS が半周期と ADC の分だけ遅い。

### Fabric の DMA

- P1A（B 基板）は port 1 のアクセスが OP に入る q0 の縁で DACKN を出す（fabric.md §06）。ABR はそれを DKFN で次の縁（q1）で見て、CQ が立っていなければ（その縁で立てる CQ も含む。同じ縁なら CPU が先）切替（FS）を Fabric にする。74S157 が R/W を OP の向き（OPW）に替え、2 縁後（q3）に ACRTC の DACK（FO）を出す。FSD は FS の 1 縁遅れで、2 縁あけるのは R/W・RS の DACK↓ の前 50 ns（tDRWS）を取るため（余裕 45 ns）。
- ACRTC の DTACK は、74ALS32 で FO と OR して（DTF）同期化の 1 段目に入れる。FO の間に ACRTC が出した DTACK だけが Fabric に届き、CPU のアクセスの DTACK は届かない。2 段目の出力（DTS）を P1A と ABR が見る。
- P1A が DTS を見た縁を d とすると、P1A は d で DACKN を戻し、ABR は d＋1 で FO（DACK）を、d＋2 で FS を、d＋3 で FSD を戻す。CQ は d＋4 以後の偶数の縁から立てられる。FO の縁から d までは 6〜11 縁（ACRTC の DMA のサイクルと同期化。10）。
- 読出し（OPW L）：ACRTC の D を 74LS373×2 のラッチ（RL が H の間は通す）で取り、d の縁で閉じる。ACRTC は DACK↑（d＋1）の後もデータを保つ（tDRDH）ので、閉じた値は正しい。ラッチの出力（RHN）は FO の縁から、d＋4 以後の最初の q0 の縁（IL が取り込む SCLK）まで FD に出す。IL の保持は staging.md §04 と同じく FD の線の容量と U45 に頼る [V]。
- 書込み（OPW H）：FD から 74LS244×2（FWN）で、FO の縁から d＋2 まで ACD に出す（DACK↑ の後の tDWDH を取る）。FD の書込みの語は OP の q0 から 122 ns 後に決まり（fabric.md §03）、DACK↑ までに 585 ns ある。
- ACD の出し手（ACRTC、CPU の 74LS245、Fabric の 74LS244）は同時に出ない。替わり目には 1 縁以上あける（09 の b_gap）。

### 待ちの上限

- CPU：S4 の縁の 1 縁前に FS が立つと、DMA の 1 語（FO から d まで最大 11 縁）と FS・FSD の戻りを待つ。S4 から CQ まで最大 16 縁（8 クロック）で、待ちは最大 12（3〜4＋8）。
- Fabric：DKF を見られる縁の直前に CQ が立つと、ACRTC の答えと 68000 の終わり（CQ から 14 縁、AS の戻りが遅れれば 16 縁）を待つ。FS まで最大 17 縁。port 1 の時間切れ（16 スロット＝64 縁。DR-046 (9)）より十分短い。
- どちらも `video_logic.py` が乱数の並びで上限に届くことを確かめた（10）。

### バイトのアクセス

- バイトの読出しは SEL にならず、ACRTC に届かない。時間切れのバスエラー（DR-052）で終わる。
- バイトの書込みは SEL になり、CQ が立って ACRTC は同じバイトを並べた語を受ける（AR か、AR の指すレジスタか FIFO に入る）。DTACK も BRG も出ないので、65.5 クロックの立下りでバスエラーになり、サイクルは 67 クロックで終わる。その間 CQ が立ったままで、Fabric の port 1 のアクセスは FS を出せずに待ち、16 スロットを超えれば時間切れで ERROR になる（DR-046 (9)）。仕様書 §05 の「16-bit レジスタへのバイトのアクセスはバスエラー」に反するソフトの誤りで、本機ではそれ以上の手当てをしない [P]。

## 05　表示の読出しと画素

```
; VLD (PAL20R8A, DCK)
/VQN := /P2*AV*DRAW*MRD*HSYNC + P2*/VQN
/W1N := P2*/VQN
/W2N := /W1N
/W3N := /W2N
/S0N := HSD1*HSD0*P2*/VQN + HSD1*/HSD0*/W1N + /HSD1*HSD0*/W2N + /HSD1*/HSD0*/W3N
/C1N := /CUD1N + /CUD2N
/B1N := /DISP1N + /DISP2N
/B3N := B2

; FAD (PAL16L8A)
/FA0 = /FSN*/BA0 + FSN*/Q0*/C2 + FSN*Q0*C2
/FA1 = /FSN*/BA1 + FSN*/Q1*/C2 + FSN*Q1*C2
/FA2 = /FSN*/BA2 + FSN*/Q2*/C2 + FSN*Q2*C2
/FA3 = /FSN*/BA3 + FSN*BLINK1 + FSN*/Q3*/C2 + FSN*Q3*C2
```

### ドットの時刻と表示のラッチ

- DCK は 74S74 の半分（D＝VTM の P1、CLK＝21.47727 MHz）で、P1 を 1τ 遅らせたもの。φ3 と φ7 で立ち上がり、周期は 2CLK と同じ 186.2 ns。出力の段の登録はどれも DCK の立上りで動く。
- AV は 74S74 のもう半分で、/PRE＝ACRTC の AS、CLK＝COEN、D＝GND。AS↓ で立ち、次のサイクルの φ0（COEN↑）で消える。ACRTC の AS↓ は前半の 2CLK↓ の後（tASD を 70 ns とした [V]）で、E(2m)（φ3）に間に合う（09 の o_as）。
- VQ（VQN）は、前半の縁 E(2m)（P2 が L）で、そのサイクルが表示の読出し（AV、DRAW H、MRD H、HSYNC H）かを取り、後半の縁 E(2m＋1) では保つ。
- 表示のラッチ（74LS377×2）は CLK＝COEN、/G＝VQN で、次のサイクルの φ0（COEN↑）で DRAM の Dout を取る。Dout は φ0 の 304.8 ns 後に決まり、次のサイクルの φ1（CAS↑）まで保たれる（09 の o_latch・o_latch_hold）。DRAW が L の描画のサイクル、リフレッシュと属性のサイクル（HSYNC L）、横のズームの繰り返しのサイクル（AS がない [V]。12）では取らず、前の語を保つ。
- 表示の読出しがない表示サイクル（ブランクのウィンドウの穴、単一アクセスで描画が取ったサイクル）では何も取らず、シフトレジスタにも入れない。

### シフトレジスタと横のズーム

- W1〜W3（W1N〜W3N）は VQ の後半の縁からの遅れ。S0（S0N）は 74LS194×4 に語を入れる印で、属性の HSD に応じて VQ の縁の 4−HSD 縁後（HSD＝3 なら VQ の後半の縁）に立つ。74LS194 はその次の縁で表示のラッチの値を取る。HSD を 1 増やすと 1 ドット早く入り、画面が左へ 1 画素ずれる（横のスムーズスクロール）。
- 74LS194×4 は 1 個が 1 bit の面：面 b の A〜D に語の bit b・b＋4・b＋8・b＋12（画素 0〜3 の bit b）をつなぎ、SL＝L の左シフトで QA から画素 0、1、2、3 の順に出す。4 画素の後は 0。
- 74LS169（下数え）は横のズームの数え：/LOAD で属性の HZ を取り、DCK ごとに 1 減らし、0 で /RCO を出す。74S00 で、74LS194 の S0＝S0N の反転、S1＝NAND(S0N, /RCO)、74LS169 の /LOAD＝S1 の反転にする。読込み（S1 S0＝11）とシフト（10）のたびに HZ を取り直すので、1 画素が HZ＋1 ドット続く。ほかの縁は保つ（00）。
- 横のズームのとき、ACRTC は同じ番地を HZ＋1 表示サイクル続けて出し、2 つ目からは AS を出さないとする [V]（台帳 HD63484.md §7 の 9）。表示のラッチもシフトレジスタも取らないので、語の 4 画素が HZ＋1 ドットずつ続く。
- 74LS175（DCK）は、C1・B1 を 1 縁遅らせた C2・B2（シフトレジスタの出力とそろえる）と、DISP1N を取った HB とその 1 縁遅れの HBQ（07）を持つ。

### パレットの読出しと RGB

- FAD は表のパレットの番地。FS（FSN。08）が出ていなければ、画素の番号（74LS194 の QA。Q3–Q0）を、カーソル（C2。CUD1 か CUD2）なら反転し、属性の BLINK1 なら bit 3 を 0 にする（8〜15 の色を 0〜7 に）。FS が出ていれば、CPU か写しの番地 BA（74LS157。08）にする。
- パレットは Am27LS03（16 語×4 bit、74LS189 と同じピンの 3 ステート出力。[PAL.md](../parts/PAL.md) の TTL の表）を、裏と表に 3 個ずつ。どちらも出力が入力の反転なので、裏は CPU の D11–D0 を取って反転を出し、表はそれを取って元の値を出す。表の出力は 1 kΩ で GND に引く。表の WE の間は出力が浮くので [D AMDMEM84 p.3-27]、そのドットは黒（0）になる（OI-069）。
- 画素のレジスタ（74LS374×2。12 bit）は DCK で表の出力を取り、/OE＝B3N。B3 は B2 の 1 縁遅れで、表示（DISP1 か DISP2）の外では出力を止め、RGB は 0 V（下の抵抗で引く）。RGB は E(t＋2) の後に出る。ドット t の画素は、どの経路でも 2 ドットそろって遅れる。
- DAC は 1 色に 4 本の抵抗（bit 3〜0 に 2.0 kΩ、3.9 kΩ、8.2 kΩ、16 kΩ）を BA7230LS の RGB の入力にまとめ、270 Ω で GND に引く [P]。74LS374 の High を 3.4 V とすると 15 で 0.69 V、1 段 約 46 mV（BA7230LS の RGB の入力 0〜0.7 Vp-p [D BA p.2]）。Low の出力の電圧（最大 0.5 V）が黒に乗る分と、抵抗と High の電圧のばらつきは [V]（12）。
- 表示の最後の画素は E(終わり＋2) の後に出るので、DISP の終わりから HSYNC の始まりまで 1 メモリサイクル以上あける（属性のラッチは HSYNC の間 MAD を取るので、早く HSYNC が来ると、まだ出ている画素の HZ・HSD・BLINK1 が変わる）。BIOS の画面は 11 サイクル（HD63484.md §3.4）[P]。

### 属性

- 属性のラッチ（74LS377）は CLK＝DCK、/G＝HSYNC。HSYNC が L の間はドットごとに MAD15–12（HZ）、MAD9–8（HSD の下位 2 bit）、MA18（BLINK1）を取り、HSYNC↑ の後は保つ。最後に取るのは HSYNC の最後のメモリサイクル（属性のサイクル）の後半の縁 E(2m＋1) で、ACRTC はそこで属性を出している（U85 p.55）。BLINK2・SPL・ATR はつながない（DR-069）。

## 06　同期

```
; VSY (PAL16R8A, DCK)
/K0 := /HSYNC + K0*/K1 + K0*/K2 + K0*/K3
/K1 := /HSYNC + /K1*/K0 + K1*K0*/K2 + K1*K0*/K3
/K2 := /HSYNC + /K2*/K1 + /K2*/K0 + K2*K1*K0*/K3
/K3 := /HSYNC + /K3*/K2 + /K3*/K1 + /K3*/K0
/BFPN := HSYNC*VSYNC*/K3*K0 + HSYNC*VSYNC*/K3*K1 + HSYNC*VSYNC*/K3*K2 + HSYNC*VSYNC*K3*/K2 + HSYNC*VSYNC*K3*K2*/K1
/PCPN := HSYNC*VSYNC*/K3*K2*K0 + HSYNC*VSYNC*/K3*K2*K1 + HSYNC*VSYNC*K3*/K2 + HSYNC*VSYNC*K3*K2*/K1
/CSYNC := HSYNC*/VSYNC + /HSYNC*VSYNC
```

- K3–K0 は HSYNC の終わり（HSYNC↑）からのドットの数で、15 で止まり、HSYNC が L なら 0。
- BFP（BFPN。BA7230LS の BFP IN）は数が 2〜14 の間（13 ドット＝2.42 µs）、PCP（PCPN。PCP IN）は 6〜14 の間（9 ドット＝1.68 µs）で、VSYNC が L のラスタでは出さない。BA7230LS の APC の試験の条件はバースト 2.8 µs [D BA p.3] で、13 ドットでの引込みは [V]（12）。
- CSYNC（SYNC IN）は HSYNC と VSYNC の一致：どちらか一方だけが L なら L。VSYNC の間は HSYNC の反転になる。
- どれも DCK の登録で、BA7230LS の TTL の入力に直につなぐ。

## 07　ラスタの番号と映像の割込み

```
; VIQ (PAL16R8A, DCK)
/HSQ := /HSYNC
/HSP := /HSQ + HSYNC
/VSQ := HSQ*/HSYNC*/VSYNC + /VSQ*HSYNC + /VSQ*/HSQ
/CLRN := HSQ*/HSYNC*/VSYNC*VSQ
/L8 := /CLRN + L8*LRCO + /L8*/LRCO
/DLN := /DISP1N + /DLN*HSYNC + /DLN*/HSQ
/VB := HSQ*/HSYNC*/DLN + HSYNC*/VB + /HSQ*/VB
/VBEN := HSQ*/HSYNC*DLN*/VB

; VPR (PAL20R6A, 16 MHz)
/EN0 := /RSTN + /RWSN*A1*/D0 + RWSN*/EN0 + /A1*/EN0 + A1*/D0*/EN0
/EN1 := /RSTN + /RWSN*A1*/D1 + RWSN*/EN1 + /A1*/EN1 + A1*/D1*/EN1
/EN2 := /RSTN + /RWSN*A1*/D2 + RWSN*/EN2 + /A1*/EN2 + A1*/D2*/EN2
/DIRECT := /RSTN + /RWSN*/A1*/D0 + RWSN*/DIRECT + A1*/DIRECT + /A1*/D0*/DIRECT
/VBLPN := RSTN*/VBLPN*RWSN + RSTN*/VBLPN*/A1 + RSTN*/VBLPN*D0*/D8 + RSTN*/VBEN*EN0
/HBLPN := RSTN*/HBLPN*RWSN + RSTN*/HBLPN*/A1 + RSTN*/HBLPN*D1*/D9 + RSTN*HB*/HBQ*EN1*/EN2 + RSTN*HB*/HBQ*EN1*/EQN
IF (/VBLPN) /IRQ1N = /VBLPN
IF (/HBLPN) /IRQ2N = /HBLPN
```

### LINE

- HSQ は前の縁の HSYNC。HSYNC が H から L になった縁（ラスタの頭。E(0)）に、HSP を 1 縁出す。LINE の下の 8 bit は 74LS163×2（DCK。ENP・ENT＝HSP、/CLR＝CLRN、上の 74LS163 の ENT は下の RCO）で、bit 8（L8）は VIQ の中にあり、下の 8 bit の RCO と HSP（LRCO）で反転する。
- VSQ はラスタの頭ごとの VSYNC で、VSYNC が L になって最初のラスタの頭に CLRN を 1 縁出し、LINE を 0 にする。
- LINE は E(1) の後にそのラスタの番号（VSYNC の始まりから。9 bit）になる。BIOS の画面（262 ラスタ）では 0〜261。

### VBlank と HBlank

- DL（DLN）はそのラスタに DISP1 が出たかで、ラスタの頭で VB に移す。VB（縦の帰線のレベル）は「前のラスタに DISP1 がなかった」で、ラスタの頭（HSYNC↓）で変わる。VB が立つラスタの頭に VBE（VBEN）を 1 縁出す。BIOS の画面（DISP1 はラスタ 43〜234）では、VB はラスタ 236 の頭で立ち、44 の頭で戻る。
- HB は 74LS175 が DCK で取った DISP1N（DISP1 が出ていない）で、HBQ はその 1 縁遅れ。HB·/HBQ が HBlank の立上り。DISP1 の終わり（DSK のずれを含む）で立ち、DISP1 のないラスタ（VBlank）では H のまま立ち上がらない。
- DISP1 を使うのは、本機の回路が DSP＝0（DISP1 が背景の表示期間）を前提にするから（DR-069 (4)）。

### 割込み

- VPR は C16 ごとに、PAL_CTRL と VIDEO_IRQ の書込み（RWSN が L の間。A1＝0 が PAL_CTRL、1 が VIDEO_IRQ）で DIRECT と EN2–EN0 を取る。RSTN（RESET。74LS14）で全部を 0 にする。
- VBL の保留（VBLPN）は VBE と EN0 で立てる。HBL の保留（HBLPN）は HB·/HBQ と EN1 で、EN2（LINE_CMP）なら LINE と LINE_CMP の一致（EQN）のときだけ立てる。VIDEO_IRQ の書込みで、D8・D9 に 1 を書くか、EN0・EN1 を 0 にすると消す（W1C。DR-053）。
- VBE・HB・HBQ・EQN は DCK の側の信号で、VPR は C16 で見る。どれも 1 ドット（186 ns）以上続くので、C16 の縁 2 つ以上で見える。準安定は [V]（12）。
- EN と DIRECT の最後の項は、書込みの終わり（RWSN が H に戻る）で取込みから保持に替わるときの和積のひげを消す重なりの項（論理は変えない。10 の確かめ）。
- 割込みの要求（レベル 6。hostbus.md §05 の開放コレクタの OR）は、保留のあるときだけ L を出す 3 ステートの出力 2 本（IRQ1N、IRQ2N）。

### LINE_CMP

- LINE_CMP は 74LS377（CLK＝C16、/G＝CMPCKN、D7–D0）の 8 bit。74LS688 が LINE の下の 8 bit と比べ、EQN を出す。256 以上のラスタは下の 8 bit が 0〜5 と同じになるが、BIOS の画面ではそこは VBlank の中なので、HBlank の割込みは来ない。

## 08　パレットの書込みと写し、映像の窓

```
; VPC (PAL16R8A, 16 MHz)
/HS2 := /HS1
/ARMN := HS2*/HS1 + /ARMN*CLK8 + /ARMN*/F0 + /ARMN*CP + /ARMN*/WBN + /ARMN*/FSN + /ARMN*/DKN
/CP := /CP*CLK8 + /CP*/F0 + /CP*ARMN + /CP*/WBN + /CP*/FSN + /CP*/DKN + CRCO
/WBN := /CLK8*/ASN*/PSELN*/RW*/CP*WBN*FSN*DKN*ARMN + /WBN*CLK8
/FSN := /CLK8*F0*/ARMN*/CP*WBN*FSN*DKN + CP*/CRCO + /WBN*DIRECT*/CP + /FSN*/CP*DKN*/TK
/WFN := CP*/CLK8*/F0 + /FSN*/CP*WBN*WFN*DKN*/TK
/DKN := /WBN*/DIRECT + TK*/CP + /DKN*CLK8 + /DKN*/ASN
/TK := WFN

; VDC (PAL20L8A)
/PSELN = /VWINN*Z2*/A6*/A5
IF (/VWINN*Z2*/A6*/ASN*RW*/UDSN*/LDSN) /IODTKN = A5*/A4*/A3*/A2*A1 + A5*/A4*/A3*A2*/A1
IF (/VWINN*Z2*/A6*/A5*/ASN*/RW*/UDSN*/LDSN) /PDTKN = /DKN
/LRDN = /VWINN*Z2*/A6*A5*/A4*/A3*A2*/A1*RW*/ASN*/UDSN*/LDSN
/IRDN = /VWINN*Z2*/A6*A5*/A4*/A3*/A2*A1*RW*/ASN*/UDSN*/LDSN
/RDN = /VWINN*Z2*/A6*A5*/A4*/A3*A2*/A1*RW*/ASN*/UDSN*/LDSN + /VWINN*Z2*/A6*A5*/A4*/A3*/A2*A1*RW*/ASN*/UDSN*/LDSN
/CMPCKN = /VWINN*Z2*/A6*A5*/A4*/A3*A2*A1*/RW*/ASN*/UDSN*/LDSN
/RWSN = /VWINN*Z2*/A6*A5*/A4*/A3*/A2*/RW*/ASN*/UDSN*/LDSN

; VRD (PAL16L8A)
IF (/RDN) /D15 = IRDN + /VB
IF (/RDN) /D14 = IRDN + /HB
IF (/RDN) /D13 = /RDN
IF (/RDN) /D12 = /RDN
IF (/RDN) /D11 = /RDN
IF (/RDN) /D10 = /RDN
IF (/RDN) /D9 = IRDN + HBLPN
IF (/RDN) /D8 = IRDN*/L8 + /IRDN*VBLPN
```

### 写し

- HS1 はブリッジの 74S74 の残りの半分（D＝HSYNC、CLK＝C16）、HS2 は VPC の中のその 1 縁遅れ。HSYNC↓ の後の最初の縁 e1 で HS1 が L になり、e1＋1 で ARM（ARMN）が立つ。
- 写し（CP）は、ARM の後の最初の q0 の縁 s で、CPU の書込みが進んでいなければ（WB・FS・DK がどれも出ていない）始め、ARM を消す。s から 64 縁（16 スロット、4.0 µs）、FS を出して表の番地を写しの番地 BA にする。写しの番地は 74LS163（C16。/CLR＝CP、ENP＝CP、ENT＝TK）で、74LS157 が CP で CPU の A4–A1 と選ぶ。スロット k の q2（s＋4k＋2）に表の WE（WFN）を 1 縁出し、裏の k の反転の出力を表の k に取る。TK は WF の 1 縁遅れで番地を進め、16 語目の後の RCO（CRCO）で CP を戻す（s＋64）。
- 写しは HSYNC↓ から最大 約 0.4 µs で始まり、4.4 µs で終わる。BIOS の HSYNC（4.84 µs）に収まる。ARM の前に受けた CPU の書込みがあれば、そのバスサイクルが終わるまで始まりが遅れる（最大 約 0.9 µs。HSYNC を少し越えても、表示の始まり（64 ドット＝11.9 µs）より前に終わる）。パレットへのバイトの書込み（ソフトの誤り）だけは 67 クロックのバスエラーまで遅らせ、写しが表示の頭にかかりうる。
- 写しの間の画素は、FS で番地が BA になり、WE の縁は黒になる。HSYNC の間（表示の外）なので見えない。

### CPU の書込み

- VPC は偶数の縁で AS・PSEL・R/W を見て、ARM が立ってから写しが終わるまで（e1＋2〜s＋64）を除いて書込みを受ける（g。取り合いがなければ S4 の縁）。ARM の間も q2 の縁で受けると、写しの始まりが割り込んだ書込みの分だけ遅れ、上限が決めにくいので受けない。R/W は VDC を通さずに VPC に入れる（S2 の後に替わるので。09 の p_rw）。
- g と g＋1 の 2 縁、裏の WE（WBN）を出し、CPU の D11–D0 を裏の A4–A1 の番地に書く。ふつうは g＋1 で DK（DKN）を立て、VDC が DTACK にする。68000 は g＋3 の立下りで DTACK を見る。
- DIRECT（PAL_CTRL bit 0）では、g＋1〜g＋4 に FS を出して表の番地を CPU の番地にし、g＋3 に表の WE を出して、裏に書いた語を表に移す。g＋5（TK）で DK を立て、68000 は g＋7 で DTACK を見る。書込みの間の画素は、g＋1・g＋2 が書いている番号の古い色、g＋3 が黒（表の出力が浮く）、g＋4 が新しい色になる（点状のノイズ。DR-027）。写しは DIRECT でも続く（裏と表は同じ値になる）。
- DK は奇数の縁でだけ立つので、68000 が DTACK を見る縁は部品の速さで変わらない。AS の戻りを偶数の縁で見て DK を戻し、戻すまで次の書込みも写しも始めない。
- 待ち（S0 の縁 e0、受けた縁 g）：ふつうは (g−e0)/2−1、DIRECT は (g−e0)/2＋1。取り合いがなければ 1 と 3。写しと重なると、続けて書いたときの最大は 35 と 37（ARM の直後の S4 から s＋66 まで）。DR-027 の「最大約 27 クロック」より長い。DTACK の時間切れ（DR-052）より十分短い。

### 映像の窓（VDC・VRD）

| 番地 | 名前 | 読出し | 書込み |
|---|---|---|---|
| 270000–27001E | PALETTE | 答えない（バスエラー） | 裏に入る（08 の待ち）。バイトは同じバイトを並べた語が入り、バスエラー |
| 270020 | PAL_CTRL | 答えない | bit 0 DIRECT（VPR） |
| 270022 | VIDEO_IRQ | bit 15 VB、14 HB、9 HBL、8 VBL、2–0 EN | bit 2–0 EN、bit 9–8 W1C |
| 270024 | LINE | bit 8–0 LINE | 捨てる（DTACK だけ） |
| 270026 | LINE_CMP | 答えない | bit 7–0 |
| 270028–27003F | — | バスエラー | バスエラー |

- VWINN は 74LS138 の映像の窓（hostbus.md §04 の出力 7）。Z2 は ADC と同じ 74S260 の NOR（A11–A7）。窓の中は A6＝0 の 64 byte。
- PSEL（PSELN）はパレットの番地で、幅にも R/W にもよらない（VPC が R/W と合わせて S4 の縁で見る）。DTACK は語のアクセスだけで、VIDEO_IRQ・LINE の読出しは IODTKN ですぐ（0 ウェイト）、パレットの書込みは PDTKN で DK の後。2 本は同じ線で、許可が重ならない（IODTKN は読出し、PDTKN はパレットの番地の書込みの間だけ出す）。開放コレクタの代わりに 3 ステートで L を出す（04 の ADC と同じ）。PAL_CTRL・VIDEO_IRQ・LINE・LINE_CMP の書込みの DTACK は、入力の部の DEC の WSN（VWINN の 0x20–0x26 の語の書込み）を IRQ が CPU の立上りで取った WQ を、74S03 で AS と合わせて出す（1 ウェイト。[input.md](input.md) §05、DR-164）。v0.2 では VDC が書込みの UDS・LDS から組合せで DTACK を出していたので、DS↓ と S4 の縁の後の立下りの間の時間で 0 か 1 ウェイトに揺れうる。また、VDC が許可の間に H を出す 3 ステートの線を、WQ の開放コレクタと分け合えない。
- 書込み専用のレジスタ（パレット、PAL_CTRL、LINE_CMP）の読出しには答えず、バスエラーになる。DR-053 の「書込み専用のレジスタは読むと 0」には、0 を出す緩衝器と DTACK の項が要るので、映像の窓だけ例外にした [P]（DR-161。registers.toml の access `wo`）。
- 読出し：LRDN（LINE）と IRDN（VIDEO_IRQ）は下の 8 bit の 74LS244×2 の許可（LINE は L7–L0、VIDEO_IRQ は 5 bit の GND と EN2–EN0）、RDN は VRD の許可で、VRD が上の 8 bit を出す（LINE は D8 に L8、VIDEO_IRQ は D15 に VB、D14 に HB、D9 に HBLP、D8 に VBLP、ほかは 0）。
- 読む時点：LINE も VIDEO_IRQ も 74LS244 で素通しなので、68000 が S6 の終わり（S0＋437.5 ns）に取る値になる。LINE は、カウンタから CPU までの遅れを引いて、S0＋354 ns までに変わった値が見える。遅れの 83 ns は FPGA 版の境目に合わせた値で、部品の表からの計算はしていない [V]。エミュレータの VIDEO_IRQ の読出しは、S0 の時点の値を返す [V]（DR-260）。
- 書込み：CMPCKN は LINE_CMP の 74LS377 の /G、RWSN は PAL_CTRL と VIDEO_IRQ の書込み（VPR が A1 で分ける）。データの保持は、DS↑ の後に VDC の出力が戻るのがデータの替わり（tSHDO）より先であることに頼る（09 の p_cmp）。

## 09　時間の予算

時刻は、VRAM はメモリサイクルの頭の立上り（φ0）から、出力の段は φ0 か DCK の縁から、ブリッジとパレットの書込みは書いた縁から（ns）。VTM の TIBPAL16R8-15C は tCO 12・tSU 15（03）、PAL の A 品は tCO 15・tPD 25・tSU 25（tCO の最小は与えられていないので 0）。ACRTC（HD63484-8）のメモリ側は U85 p.315 No.49–65 と図 T-7〜T-9（AS↓ と DISP・CUD・VSYNC の遅れは台帳になく、ほかの出力と同じ 70 とした [V]）、ホスト側は host-acrtc-interface.md §2（tRWS・tRSS 50、tWDH 10、tDTKLH 60、tRDZ 60、tDRWS 50、tDRDAC 80、tDRDH 10、tDDTLH 60、tDWDS 40、tDWDH 10）。HM4864A-12 は tRAC 120、tCAC 60、tRP 90、tRAS 120、tCAS 60、tRCD 25、tRSH 60、tCSH 120、tCPN 30、tRC 220、tASR 0、tRAH 15、tASC 0、tCAH 20、tAR 80、tWCS 0、tWCH 40、tDS 0、tDH 40、tDHR 100 [D MEM8505 p.192]。Am27LS03 は tAA 55、WE↑→出力 30、tDS 45、tWP 45、番地のセットアップ・保持 0、データの保持 0 [D AMDMEM84 p.3-27]。68000 は hostbus.md §09 と同じ（t_div ≤ 9、tCLAV 70、tCHRL 70、tCLSH 70、tSHDO 30、tDICL 15）に、tCHSL 60、tASI 20、tCLDO 70（台帳になく [V]）。TTL は TI の 1985年の本の最大値（74S74 tSU 3・CLK→Q 9・PRE→Q 6、74S00 5、74S32 7、74S157 データ 7.5・選択 15、74S244 データ 9・許可 15、74S373 D→Q 12・許可 18・tH 10、74LS373 tSU 5・tH 20・LE→Q 30、74LS244 データ 18・許可 30・離れ 25、74LS245 データ 12・許可 40、74LS175 CLK→Q 25・tSU 20、74LS377 tSU 20・/G の tSU 25・tH 5、74LS194 CLK→Q 26・tSU 20・S の tSU 30、74LS169 CLK→Q 23・CLK→RCO 35・/LOAD の tSU 25、74LS163 CLK→Q 27・CLK→RCO 35・ENT→RCO 14・tSU 20、74LS374 CLK→Q 28・tSU 20・tPZL 28、74LS157 データ 18・選択 27）。74ALS32 は最大を 14 とした（TI の 1984年の案内は典型 5.5 だけ [D TITTL84V1 p.3-13]。[V]）。CPU の番地は LA の 74S244、ACRTC の AS は ASVB の 74S244、HS1 の D は HSB の 74S244 を通る（hostbus.md §02。DR-203）。B 基板の値（SCLK 15、OP の 74LS377 27、FD の書込みの語 122、IL の tSU 20、U45 12）は fabric.md §03。16 MHz のデューティは 45〜55 % [V]。`py tools/video/video_logic.py --budget`（v_・b_）と `py tools/video/output_logic.py --budget`（o_・p_）で同じ値を出す。

| 記号 | 経路 | 使える時間 | 遅れ | 余裕 |
|---|---|---|---|---|
| v_addr_su | ACRTC の番地（2CLK↓＋tMAD）→ 74S373（RAS↓ ＝ φ3 で閉じる、tSU） | 139.7 | 82.0 | 57.7 |
| v_addr_hold | 74S373 の保持：RAS↓＋tH ≦ ACRTC の番地の保持（中ほどの 2CLK↓＋tMAH2） | 196.2 | 161.7 | 34.6 |
| v_row | 行の番地（ACRTC の番地、前の読出しの 74S244 の戻り、ROEN）→ 74S373 → DRAM（RAS↓、tASR） | 139.7 | 94.0 | 45.7 |
| v_row_hold | 行の番地の保持（tRAH）：RAS↓ → ROEN の戻り（φ4） | 186.2 | 166.7 | 19.6 |
| v_col | 列の番地：COEN（φ4）→ 74S373 → DRAM（読出しの CAS↓ ＝ φ5、tASC） | 232.8 | 216.2 | 16.6 |
| v_col_hold | 列の番地の保持（tCAH・tAR）：書込みの CAS↓（φ6）・RAS↓ → COEN の戻り（φ0） | 372.5 | 311.4 | 61.1 |
| v_read | 描画の読出し：DRAM（tRAC・tCAC）→ 74S244（BUFN ＝ φ6）→ MAD → ACRTC（2CLK↓、tMRDS） | 332.5 | 313.8 | 18.7 |
| v_read_hold | 描画の読出しの保持：2CLK↓＋tMRDH ≦ BUFN・CAS の戻り（φ1） | 419.0 | 394.5 | 24.6 |
| v_buf_on | ACRTC の MAD のオフ（中ほどの 2CLK↓＋tMAAZ）→ BUFN（φ6） | 279.4 | 248.2 | 31.1 |
| v_write | 描画の書込み：ACRTC のデータ（中ほどの 2CLK↓＋tMWDD）→ DRAM（CAS↓ ＝ φ6、tDS） | 279.4 | 268.2 | 11.1 |
| v_write_hold | 書込みのデータの保持（tDH・tDHR）：CAS↓・RAS↓ → ACRTC（2CLK↓＋tMWDH） | 382.5 | 331.4 | 51.1 |
| v_wcs | WE↓（φ3）→ 書込みの CAS↓（φ6、tWCS） | 279.4 | 151.7 | 127.7 |
| v_wch | 書込みの CAS↓（φ6）→ WE↑（φ0、tWCH） | 372.5 | 331.4 | 41.1 |
| v_ctl | MRD・DRAW・HSYNC（2CLK↓＋70）→ VTM（φ3 にする立上り、tSU） | 124.7 | 82.0 | 42.7 |
| v_ctl_hold | MRD・DRAW・HSYNC の保持：最後に見る立上り（φ7）≦ 次の 2CLK↓＋tMRDH | 382.5 | 325.9 | 56.6 |
| v_mcyc | MCYC（2CLK↓＋tMCYCD）→ VTM（φ3・φ7 にする立上り、tSU） | 124.7 | 52.0 | 72.7 |
| v_rp | RAS の High（φ0〜2、tRP） | 127.7 | 90.0 | 37.7 |
| v_ras | RAS の Low（φ3〜7、tRAS） | 220.8 | 120.0 | 100.8 |
| v_cas | CAS の Low（書込み φ6〜0、tCAS） | 127.7 | 60.0 | 67.7 |
| v_rcd | RAS↓ → 読出しの CAS↓（tRCD の最小） | 81.1 | 25.0 | 56.1 |
| v_rsh | 書込みの CAS↓ → RAS↑（tRSH） | 81.1 | 60.0 | 21.1 |
| v_csh | RAS↓ → CAS↑（tCSH） | 267.4 | 120.0 | 147.4 |
| v_cpn | CAS の High（φ1〜4、tCPN） | 174.2 | 30.0 | 144.2 |
| v_rc | メモリサイクル（tRC） | 372.5 | 220.0 | 152.5 |
| b_cs_rw | CPU の R/W（S2＋t_div＋tCHRL）→ 74S157 → ACRTC。CS↓（S4 の縁の半周期後、tRWS） | 228.1 | 211.5 | 16.6 |
| b_cs_rs | CPU の A1（S1＋t_div＋tCLAV）→ 74S244（LA）→ 74S157 → RS。CS↓（tRSS） | 228.1 | 158.0 | 70.1 |
| b_cs_sel | 切替（FS の戻り＋tCO）→ 74S157 の選択 → R/W・RS。2 縁後の CQ の CS↓（tRWS） | 103.1 | 30.0 | 73.1 |
| b_cs_half | CQN（縁＋tCO）→ 74S74（C16N の立上り、tSU） | 25.1 | 15.0 | 10.1 |
| b_cs_hold | CS↑（AS↑＋74ALS32）→ 切替が Fabric に替わる縁（S7 の立下りの 2 縁後、tRWH・tRSH） | 125.0 | 93.0 | 32.0 |
| b_cs_wdata | 書込みのデータの保持：CS↑（AS↑＋74ALS32）＋tWDH ≦ DS↑＋tSHDO（AS と DS は同時とする） | 30.0 | 24.0 | 6.0 |
| b_cpu_read | ACRTC の読出しのデータ（DTACK より先、tDTKDL）→ 74LS245 → 68000（認めた立下りの 2 縁後、tDICL） | 110.0 | 12.0 | 98.0 |
| b_dkf | P1A の DACKN（q0＋tCO）→ ABR（q1、tSU） | 37.5 | 15.0 | 22.5 |
| b_dack_rw | 切替（FS＋tCO）→ 74S157 の選択 → R/W・RS。2 縁後の DACK↓（FO の縁、tDRWS） | 75.0 | 30.0 | 45.0 |
| b_dack_opw | OPW（q0 の SCLK＋74LS377）→ 74S157 → R/W。DACK↓（3 縁後以降、tDRWS） | 137.5 | 49.5 | 88.0 |
| b_dack_hold | DACK↑（d＋1 の縁＋tCO）→ 切替の戻り（d＋2 の縁、tDRWH） | 62.5 | 15.0 | 47.5 |
| b_dts_sync | 同期化の 1 段目 → 2 段目（74LS175。余りが準安定の解ける時間） | 42.5 | 25.0 | 17.5 |
| b_dts | 同期化の 2 段目（74LS175）→ ABR・P1A（tSU） | 37.5 | 25.0 | 12.5 |
| b_rd_latch | DMA の読出しのデータ（T2＋tDRDAC）→ 74LS373（DTACK（T3 以降）の 2 縁後以降に閉じる、tSU） | 213.1 | 80.0 | 133.1 |
| b_rd_hold | 74LS373 の保持：RL の閉じ（d＋tCO）＋tH ≦ ACRTC の保持（DACK↑ ＝ d＋1、tDRDH） | 72.5 | 35.0 | 37.5 |
| b_rd_out | 74LS373（d で閉じる）→ FD → U45 → IL（d＋4 以後の q0 の SCLK、tSU） | 230.0 | 57.0 | 173.0 |
| b_wr_data | Fabric の書込み：FD（OP の q0＋122）・FWN（3 縁後）→ 74LS244 → ACRTC（DACK↑ は q0 の 10 縁後以降、tDWDS） | 585.0 | 232.5 | 352.5 |
| b_wr_hold | 書込みのデータの保持：DACK↑（d＋1＋tCO）＋tDWDH ≦ FWN の戻り（d＋2） | 62.5 | 25.0 | 37.5 |
| b_dtk_dma | DMA の DTACK↑（DACK↑＋tDDTLH）→ CPU の CQ（d＋4。ADC が CQ で門をする） | 187.5 | 75.0 | 112.5 |
| b_dtk_cpu | CPU の DTACK↑（CS↑＋tDTKLH）→ FO（S7 の立下りの 4 縁後。DTF を FO で門をする） | 250.0 | 153.0 | 97.0 |
| b_gap_cpu_r | ACD の出し手：CPU の読出しの ACRTC（CS↑＋tRDZ）→ FWN（S7 の立下りの 4 縁後） | 250.0 | 153.0 | 97.0 |
| b_gap_cpu_w | ACD の出し手：CPU の書込みの 74LS245（CQ の戻り＋ADC）→ FWN（3 縁後） | 187.5 | 80.0 | 107.5 |
| b_gap_dma | ACD の出し手：DMA の読出しの ACRTC（DACK↑＋tRDZ）・書込みの 74LS244（d＋2）→ CPU の 74LS245（d＋4） | 187.5 | 102.5 | 85.0 |
| o_dck | P1（VTM、tCO）→ 74S74（21.47727 MHz の立上り、tSU）。DCK は φ3・φ7 で立ち上がる | 43.6 | 12.0 | 31.6 |
| o_as | AS↓（2CLK↓＋tASD）→ 74S244（ASVB。DR-203）→ 74S74 の PRE → AV → VLD（φ3 の DCK、tSU） | 114.7 | 97.0 | 17.7 |
| o_pins | DRAW・MRD・HSYNC・DISP・CUD（2CLK↓＋70）→ VLD・VIQ・VSY・74LS175（φ3 の DCK、tSU） | 114.7 | 82.0 | 32.7 |
| o_latch | 表示の読出し：DRAM（tRAC・tCAC）→ 74LS377（次の φ0 の COEN↑、tSU） | 352.5 | 304.8 | 47.7 |
| o_latch_hold | 74LS377 の保持：COEN↑＋tH ≦ Dout の保持（CAS↑ ＝ 次の φ1） | 419.0 | 389.5 | 29.6 |
| o_latch_en | VQ（φ3 の DCK＋74S74＋tCO）→ 74LS377 の /G（次の φ0 の COEN↑、tSU） | 347.5 | 163.7 | 183.8 |
| o_load | 74LS377（COEN↑＋tCO）→ 74LS194 の A〜D（HSD＝3 の読込み ＝ 次の φ3 の DCK、tSU） | 119.7 | 39.0 | 80.7 |
| o_load_hold | 74LS194 の保持：HSD＝0 の読込み（φ7 の DCK）≦ 次の読出しの COEN↑（φ0） | 46.6 | 9.0 | 37.6 |
| o_mode | S0N（DCK＋tCO）・74LS169 の /RCO → 74S00 → 74LS194 の S0・S1、74LS169 の /LOAD（次の DCK、tSU） | 156.2 | 45.0 | 111.2 |
| o_pixel | 画素：74LS194（DCK＋tCO）・74LS175 の C2 → FAD → 表のパレット（tAA）→ 74LS374（次の DCK、tSU） | 166.2 | 106.0 | 60.2 |
| o_attr | 属性（中ほどの 2CLK↓＋tMAD）→ 74LS377（φ7 の DCK、tSU） | 119.7 | 82.0 | 37.7 |
| o_attr_en | HSYNC↑（2CLK↓＋tHSD）→ 属性の 74LS377 の /G（次の φ3 の DCK、tSU） | 114.7 | 82.0 | 32.7 |
| o_blank | B3N（DCK＋tCO）→ 74LS374 の /OE（tPZL）。同じ縁の画素とともに 1 ドットの中で替わる | 186.2 | 43.0 | 143.2 |
| o_line | HSP（DCK＋tCO）・下の 74LS163（CLK→RCO）→ 上の 74LS163 の ENT→RCO → VIQ の LRCO（次の DCK、tSU） | 161.2 | 49.0 | 112.2 |
| o_line_en | HSP・CLRN（DCK＋tCO）→ 74LS163 の ENP・ENT・/CLR（次の DCK、tSU） | 166.2 | 15.0 | 151.2 |
| p_as | AS（S2＋t_div＋tCHSL）→ VPC（S4 の縁、tSU） | 100.0 | 69.0 | 31.0 |
| p_psel | 番地（S1＋t_div＋tCLAV）→ 74S244（LA）→ VDC の PSEL → VPC（S4 の縁、tSU） | 162.5 | 113.0 | 49.5 |
| p_rw | R/W（S2＋t_div＋tCHRL）→ VPC（S4 の縁、tSU） | 100.0 | 79.0 | 21.0 |
| p_hs1 | HS1（74S74、C16＋tCO。D は 74S244 で緩衝した HSYNC）→ VPC（次の縁、tSU）。残りが準安定の解ける時間 | 37.5 | 9.0 | 28.5 |
| p_wb_width | 裏の WE の幅（g＋tCO から g＋2＋tCO） | 110.0 | 45.0 | 65.0 |
| p_wf_width | 表の WE の幅（1 縁） | 47.5 | 45.0 | 2.5 |
| p_wb_data | CPU の書込みのデータ（S3 の立下り＋t_div＋tCLDO）→ 裏（WE↑ ＝ S4 の 2 縁後、tDS） | 142.5 | 79.0 | 63.5 |
| p_copy_data | 写し：74LS163（q0＋tCO）→ 74LS157 → 裏（tAA）→ 表（WE↑ ＝ q3、tDS） | 142.5 | 100.0 | 42.5 |
| p_copy_sel | 写しの始まり：CP（s＋tCO）→ 74LS157 の選択 → 裏（tAA）→ 表（WE↑ ＝ s＋3、tDS） | 142.5 | 97.0 | 45.5 |
| p_copy_addr | 写し：74LS163（q0＋tCO）→ 74LS157 → FAD → 表の番地（WE↓ ＝ q2、tAS 0） | 125.0 | 70.0 | 55.0 |
| p_direct_data | DIRECT：裏の WE↑（g＋2＋tCO）→ 裏の出力（tWR）→ 表（WE↑ ＝ g＋4、tDS） | 80.0 | 45.0 | 35.0 |
| p_direct_addr | DIRECT：FS（g＋1＋tCO）→ FAD → 表の番地（WE↓ ＝ g＋3、tAS 0） | 125.0 | 40.0 | 85.0 |
| p_addr_hold | 表の番地の保持：WE↑（縁＋tCO）≦ FS・番地の戻り（1 縁後） | 62.5 | 15.0 | 47.5 |
| p_crco | 74LS163 の RCO（数え：C16＋CLK→RCO、TK：C16＋tCO＋ENT→RCO）→ VPC の CRCO（次の縁、tSU） | 37.5 | 35.0 | 2.5 |
| p_tk | CP・TK（C16＋tCO）→ 74LS163 の /CLR・ENP・ENT（次の縁、tSU） | 42.5 | 15.0 | 27.5 |
| p_dtack | DK（奇数の縁＋tCO）→ VDC（PDTKN）→ DTACK → 68000（2 縁後の立下り、tASI） | 105.0 | 40.0 | 65.0 |
| p_rd_dtack | VIDEO_IRQ・LINE の読出し：AS（S2＋tCHSL）→ ADEC0 → 74LS138（VWINN）→ VDC（IODTKN）→ 74S11 → 68000（S4 の立下り、tASI）。書込みの DTACK は input.md §09 の w_dtack | 167.5 | 155.5 | 12.0 |
| p_cmp | LINE_CMP・VPR の書込みの終わり：CMPCKN・RWSN の戻り（DS↑＋VDC）が、データの替わり（DS↑＋tSHDO）より先 | 30.0 | 25.0 | 5.0 |

- 余裕の薄いところは、ブリッジの CS の半周期の 74S74（10.1 ns。16 MHz のデューティで決まる [V]）、DTS から ABR・P1A（12.5）、書込みのデータの保持（6.0。AS と DS が同時に戻るとした [V]。74ALS32 の最大 14 も [V]。DR-203 の前の 74S32 で 13.0）、VRAM の描画の書込みのデータ（11.1）と列の番地（16.6）、表のパレットの WE の幅（2.5。1 縁の幅で、16 MHz のデューティにもよる）、写しの番地の RCO（2.5）、LINE_CMP と VPR の書込みの終わり（5.0）、VIDEO_IRQ・LINE の読出しの DTACK（12.0。ADEC0 の 25 と 74LS138 の /G2A の 38 は hostbus.md §09 の値。68000 の縁から 68000 の縁までなので t_div は打ち消す。前は t_div を足していて 3.0 だった。入力の窓の r_dtack は 9.0）。
- b_cs_rw は、CS の 74S74 がなければ −11.5 ns になる。DR-016 の「S4 の立上りで CS を登録する」は、R/W が 74S157 を通る分を数えていなかった（DR-158）。p_rw も、R/W を VDC に通すと −4 ns になるので、VPC に直に入れた（DR-161）。

## 10　エミュレータとの関係と確かめ方

- エミュレータ（acrtc.rs、console.rs）は、04 の規則に合わせた（DR-159）：
  - ABR の FS・FSD・FO を 16 MHz の縁ごとに進め（P1A の DACKN が出ている間と、その後に戻るまで）、ACRTC の DACK は FO の縁の 15 ns 後（ABR の tCO の最大）に出す。前は P1A の縁の 20 ns 後に出していたので、DACK は 3 縁遅くなった。
  - 同期化に入る DTACK は ACRTC の DTACK と FO の OR（74ALS32、14 ns [V]。DR-203）。前の語の DTACK の残りは見ない。
  - 68000 の ACRTC のアクセスは、S4 からの偶数の縁で、FS も FSD も出ていなければ CQ を立てる（`AcrtcBridge::cpu_begin`・`cpu_cq`）。CS は CQ の縁の半周期＋20 ns 後、T1 はその 40 ns 後以降の最初の 2CLK の立上りで、ACRTC のレジスタを T1 の立上りで読み書きする。DTACK は T1 の次の立上りの後の tDTKZL 35 ns、ADC 12.5 ns（中央の値）、68000 のセットアップ 20 ns の後の立下りで認識する。CQ は、AS の戻りを次の S0 の縁で見るとして、そこで戻す [P]（回路では AS↑ の遅れで S2 の縁になりうる。12）。
  - バイトの読出しは ACRTC に届かずバスエラー。バイトの書込みは同じバイトを並べた語を ACRTC に書き、バスエラーで終わる（その 67 クロックの間 CQ が立つ）。
  - VRAM の側（03）はサイクルの単位で、VTM の位相ごとには動かさない。VRAM のアクセス時間の模型（DR-083）の窓（読みの CAS↓ は中央＋40 ns など）は、工場出荷のクロックで 03 の位相と数 ns しか違わないが、クロックを上げたときの伸び方が違う [V]（12）。
- 結果：取り合いがなければ ACRTC のアクセスは 3〜4 ウェイト（前は 2〜4）。port 1 の 1 回のアクセスは 4〜5 スロット（前は 3〜4）、要素は Temporal RAM から 7〜8 スロット、Staging RAM から 8 スロットに 1 つ（前は 6〜7、6 か 8）。DMA の間の CPU のアクセスは最大 12 ウェイト、CPU のアクセスを待つ port 1 のアクセスは最大 8 スロット（tests/console.rs）。
- エミュレータ（hd63484.rs、video.rs、console.rs、acrtc.rs）は、05〜08 の規則に合わせた（DR-162）：
  - 表示のラッチ：読んだ 2CLK の次の 2CLK から語を持ち、4−HSD 後の 2CLK にその時のラッチの値をシフトレジスタに入れる。横のズームの繰り返しのサイクルは ACRTC の出力 `repeat`（AS のないダミーのサイクル）で、ラッチもシフトレジスタも取らないが、VRAM の行は開く（DR-083 の保持の模型）。語を読まない表示サイクルは何もしない（前は 0 の語を入れた）。74LS374 の 2 ドットの遅れは画面の全体で同じなので省く。
  - パレット：VPC の縁（時刻 0 が縁 0、4 の倍数が q0）で数える。HSYNC の始まり hs（ドット 0 の 2CLK の立上り）から A＝hs/P16＋2 で ARM（DR-152 の Main RAM のリフレッシュの要求と同じ取り方 [P]）、s は A の後の最初の q0 で、ARM の前に受けた CPU の書込みのバスサイクルが終わるまで待つ。表の k は s＋4k＋3 で新しくなる（前は HSYNC の始まりから 2CLK に 1 語）。画素は、その 2CLK の立上りの時刻の縁の後の状態で見る：FS の間は番地 BA の表の色、表の WE の縁は黒 [P]（回路では 74LS374 が取る E(t＋2) の前の表の読出しで、2 ドットほど遅い）。
  - CPU の書込み（console.rs）：VPC が受ける縁 g は、S4 から、ARM から写しの終わりまで（A＜g≦s＋64）を除いた最初の偶数の縁（`Video::palette_grant`。まだ来ていない HSYNC は `predicted_hsync_at` で見る）。待ちは (g−e0)/2−1、DIRECT は (g−e0)/2＋1（前は写しの間だけ待ち、DIRECT は 0）。裏には g＋1 で入る。DIRECT は g＋1〜g＋4 に表の番地を CPU の番地にし、g＋3 を黒、g＋4 で表に入れる（前は書込みのストローブの間、書いている色を出した）。DIRECT でも写しは続く（前は止めた）。バイトの書込みは同じバイトを並べた語を書いてバスエラー。パレット・PAL_CTRL・LINE_CMP の読出しはバスエラー（前は 0 か値を返した）。PAL_CTRL・VIDEO_IRQ・LINE・LINE_CMP の書込みは 1 ウェイト（前は 0）。
  - VBlank は前のラスタに DISP1 がなかったことで、ドット 0 で変わる（前は ACRTC の背景の縦の範囲の外で、ラスタ 235 から）。HBlank は DISP1 が出ていないこと（前は背景の横の範囲の外で、VBlank のラスタでも毎ライン立った）。LINE はドット 1 からそのラスタで 9 bit、LINE_CMP は 8 bit で LINE の下位 8 bit と比べる（前は 12 bit）。STR＝0 では HBlank が 1 になり、VBlank と LINE は保つ（前はどちらも 0）。割込みの安定の見積り（`ticks_to_blank_edge`）は DISP1 の終わりで切る。
- 結果：全体の指紋（`fingerprint`、240 フレーム×3）は ffca28b1b4f29f61 から 8db65938bcb2beff になった。パレットの書込みは 1 ウェイト、続けて書くと写しにかかる 1 回が 33〜35（DIRECT 3、35〜37）（tests/console.rs）。showcase の VBlank の始まり（VBL_LINE）は 236 にした。
- `py tools/video/video_logic.py`：
  - VTM：ACRTC の模型（2CLK↓ でメモリサイクルの前半・後半を進め、表示・描画の読出し・描画の書込み・リフレッシュを乱数で選ぶ。出力は変わりうる立上りでは乱数）とつないだ乱数の長い列と、電源投入の 256×2 通り（調べた立上りは合わせて 50,610）で、どれも 3 立上り以内にそろい、その後の RAS・CAS・WE・BUFN・番地の出力が 03 の表のとおり。
  - ADC：入力の全部の組合せ（1,024 通り）で、意図した論理と同じ。
  - ABR・ADC：68000 のバスサイクル（ACRTC の語の読み書き、バイトの読み書き、ほかの番地、内部の動作。AS の戻りの遅れを含む）と Fabric の port 1 のアクセス（ACRTC の DMA の答えの時刻は乱数）を混ぜた 24 通り × 6,000 縁（CPU のサイクル 2,686、DMA の語 4,208）で、PAL の式が参照の算法（`BridgeRef`。エミュレータの acrtc.rs と同じ規則）と縁ごとに同じ。CS と DACK が重ならない、切替から CS・DACK まで 2 縁以上、読出しのラッチを d で閉じて IL の q0 まで出す、書込みの緩衝器を d＋2 まで出す。待ちは CPU 16 縁（上限に届く）、Fabric 14 縁（上限 17）。バイトの書込みの CQ の後ろで待った DMA の語は 173（上限に入れない）。AS・SEL・R/W は偶数の縁でだけ効く。電源投入の 512 通りから落ち着く。
  - 時間の予算（09）の v_・b_ の 47 の経路に負の余裕がない。
  - 式をわざと変えると（FSD を見ずに CQ・FO を立てる、FS を早く戻す、RH を q2 でも戻す、RL を保たない、書込みの緩衝器を DACK と一緒に戻す、WQ を保たない、バイトの読出しを選ぶ、表示の読出しで緩衝器を出す、リフレッシュで CAS を出す、P2 を MCYC で取り直さない）食い違いが出る（`test_video.py`、16 件）。
- `py tools/video/output_logic.py`（seed 1）：
  - 画素：DCK ごとに VLD・74LS175・74LS194×4・74LS169・FAD・表のパレット・74LS374 を回し、ACRTC の模型（メモリサイクルごとに表示の読出し、AS のないダミー、描画の読み書き、リフレッシュ、属性を乱数で選び、DISP・CUD も乱数。HZ 0〜15、HSD 0〜3、BLINK1、単一アクセスでラッチが上書きされる並びを含む）とつないだ 16 通り（22,080 ドット、比べた 21,664、表示 12,602）で、RGB が参照の算法（`PixelRef`。エミュレータの video.rs と同じ規則）の 2 ドット後と同じ。
  - 同期と縦の帰線：VIQ・74LS163×2・VSY を、乱数の画面の割付け（HSYNC の幅、VSYNC のラスタ、DISP1 の範囲。1 通りは 262 ラスタで L8 を通す）で回した 12 通り（33,154 ドット）で、LINE、VB、VBE、CSYNC、BFP、PCP が規則どおり。
  - パレット：16 MHz の縁ごとに VPC・74LS163・74LS157・裏と表を回し、68000 のバスサイクル（パレットの語とバイトの書込み、読出し、ほかのアクセス、内部の動作、AS の戻りの遅れ、DIRECT の切替）と HSYNC を混ぜた 8 通り × 20,000 縁（語の書込み 3,578、写し 525）で、PAL の式が参照の算法（`PaletteRef`。エミュレータの video.rs・console.rs と同じ規則）と縁ごとに同じ。写しが 16 語を順に移す、書込みが写しとも ARM とも重ならない、DTACK の前に語が裏（DIRECT なら表も）に入る、待ちは最大 37。パレットの書込みだけを続けても写しが遅れすぎない。
  - VDC（8,192 通り）・VRD（128 通り）・FAD（2,048 通り）は入力の全部の組合せで、意図した論理と同じ。VPR は乱数の書込みと出来事の 6 通り（書込み 2,945）で、エミュレータの `write_irq` と同じ規則。書込みの終わりで EN・DIRECT の和積がひげを出さない。
  - 時間の予算（09）の o_・p_ の 33 の経路に負の余裕がない。
  - 式をわざと変えると（HSD＝0 の読込みを 1 縁早める、ブランキングを B1 で切る、点滅を落とす、VB を同じラスタの DISP1 で作る、VSYNC の間も BFP を出す、ARM の間も書込みを受ける、DTACK を偶数の縁で出す、DIRECT で表の WE を 2 度出す、VPR の重なりの項を落とす、PSEL を R/W で絞る）食い違いが出る（`test_output.py` の 18 件のうち 10 件）。
- 部品ごとの HDL の模型（`py tests/video_hdl/run.py`。DR-167）：VTM・74LS373×2・HM4864A×16・74S244×2（03）と、05〜08 の部品（ブリッジの ABR・ADC と緩衝器を除く）を Verilog でつなぎ、エミュレータの記録（ACRTC のメモリサイクルとピン、2CLK ごとの色と LINE・VBlank・HBlank・保留、映像の窓のバスサイクル、初めと終わりの VRAM）で回した。起動、ゲーム、乱数の画面 2 通り（横のズーム、HSD、カーソル、点滅、単一・インタリーブのアクセス、ウィンドウ、CLR・SCLR の描画、パレットの語とバイトの書込み、DIRECT、VIDEO_IRQ・LINE_CMP・LINE の読み書き）の 3 フレームずつ（メモリサイクル 53.9 万、比べた画素 99.9 万、2CLK の状態 107.7 万、映像の窓のバスサイクル 7,889）で、画素、表示のラッチと描画の読出しの語、終わりの VRAM、状態と保留、同期、DTACK の待ちと読んだ値がエミュレータと同じで、DRAM の時間（tRAS・tRP・tRAH・tASC・リフレッシュ）も守る [V]。式をわざと変えると（描画の読出しの緩衝器を 1 立上りで戻す、HSD の 1 と 2 の取込みを入れ替える、点滅を落とす、DIRECT の書込みで DK を立てない、LINE_CMP の一致を逆に見る、VB を逆に取る）食い違う（`test_video_hdl.py`）。ただし、AS の戻りが次の S0 の縁より遅れると（12）、写しの始まりが 1 スロット遅れ、パレットの書込みの待ちが 2 増えることがある（`--as-late`。エミュレータは S0 の縁で見るとした [P]）。
- ブリッジの HDL の模型（`tests/video_hdl/bridge.v`。DR-168）：ABR・ADC・74S260・CS の 74S74 と 74S32・74S157・74LS245×2・74LS373×2・74LS244×2・74LS175×2 を Verilog でつなぎ、エミュレータのブリッジの記録（CQ と T1、CQ を戻す縁、ACRTC のレジスタの読み書き、DACK、P1A の DACKN と答えと DONE、ACRTC の DREQ・DTACK・DONE のピン、RDY1）と ACRTC の窓のバスサイクルで回した。起動、ゲーム、乱数の画面 2 通り、乱数のブリッジ 2 通り（port 1 の DMA の読み書きを続けながら、68000 が SR・AR・レジスタを読み書きし、バイトのアクセスと窓の中の外れた番地も混ぜる）の 3 フレームずつ（port 1 のアクセス 26,823、CQ 39,046、68000 のサイクル 40,839、16 MHz の縁 481 万）で、CQ・DACK の縁、FWN・RHN・RL の区間、RDY1、P1A の答えの縁と DONE、IL が取る語、DMA の書込みの語と R/W、T1 と CS（CS↓ の 40 ns 後以後の最初の 2CLK の立上り）、R/W・RS、CPU の書込みの語、DTACK の待ちと BRG と読んだ値がエミュレータと同じで、ACD・FD・D の出し手も重ならない [V]。同期化の 1 段目の入力が縁の ±0.2 ns で変わるところ（エミュレータの準安定の乱数）は比べない。式をわざと変えると（DACK を FSD を待たずに出す、ラッチを閉じたまま保たない、CQ を FSD の間にも立てる、書込みの緩衝器を AS↑ で閉じる、バイトの読出しも選ぶ）食い違う。
- エミュレータの試験：tests/acrtc_port.rs（DACK の 3 縁の遅れを入れた答えの手計算、アクセスの長さ、要素の間隔）、tests/console.rs（`acrtc_accesses_take_3_or_4_waits`、`acrtc_accesses_and_port1_dma_wait_for_each_other`、`byte_writes_reach_the_acrtc_as_words_and_end_in_a_bus_error`、`palette_writes_wait_for_the_copy_in_hsync`、`palette_byte_writes_land_as_words_and_write_only_registers_do_not_answer_reads`）、tests/video.rs（`palette_copy_moves_one_entry_per_slot`、`direct_writes_flash_the_old_colour_then_black_then_the_new`、`vblank_follows_the_previous_raster_and_hblank_follows_disp1`、`line_cmp_picks_one_raster_by_the_low_8_bits`）、tests/video_clock.rs（映像のクロックを下げたときの時間切れの境）、chips の tests/hd63484.rs（`zoom_repeats_addresses_and_rasters`）。

## 11　部品表

| 部品 | 数 | 役目 |
|---|---|---|
| HD63484-8 | 1 | ACRTC |
| HM4864A-12 | 16 | VRAM |
| TIBPAL16R8-15C | 1 | VTM |
| PAL16R8A | 4 | ABR、VIQ、VSY、VPC |
| PAL16L8A | 3 | ADC、FAD、VRD |
| PAL20R8A | 1 | VLD |
| PAL20L8A | 1 | VDC |
| PAL20R6A | 1 | VPR |
| 74S373 | 2 | VRAM の番地のラッチ |
| 74S244 | 2 | 描画の読出しの緩衝器 |
| 74S157 | 1 | R/W・RS の切替（2 個余る） |
| 74S74 | 2 | CS の半周期の遅れと HS1、DCK と AV |
| 74ALS32 | 1 | CS（CQ と AS）、DTF（ACRTC の DTACK と FO）。2 個余る（DR-203 で 74S32 から） |
| 74S260 | 1 | 窓の中の番地（Z1 は A6–A2、Z2 は A11–A7。Z2 は VDC も使う） |
| 74S00 | 1 | 74LS194 の S0・S1、74LS169 の /LOAD（1 個余る） |
| 74LS245 | 2 | CPU のデータ |
| 74LS373 | 2 | DMA の読出しのラッチ |
| 74LS244 | 4 | DMA の書込みの緩衝器 2、LINE と VIDEO_IRQ の読出しの下の 8 bit 2 |
| 74LS175 | 3 | 同期化（DREQ 2、DTACK 2、DONE 1。3 個余る）、C2・B2・HB・HBQ |
| 74LS377 | 4 | 表示のラッチ 2、属性 1（1 bit 余る）、LINE_CMP 1 |
| 74LS194 | 4 | 画素のシフトレジスタ |
| 74LS169 | 1 | 横のズーム |
| 74LS163 | 3 | LINE 2、写しの番地 1 |
| 74LS157 | 1 | パレットの番地（CPU か写し） |
| Am27LS03 | 6 | パレット（裏 3、表 3） |
| 74LS374 | 2 | 画素のレジスタ |
| 74LS688 | 1 | LINE と LINE_CMP の比較 |
| 抵抗 | 27 | DAC 12（2.0 kΩ、3.9 kΩ、8.2 kΩ、16 kΩ を 3 組）と引下げ 3（270 Ω）、表の出力の引下げ 12（1 kΩ）。PAL の空き入力などの引上げは配置で決める [P] |

- 74ALS32 の余り（2 個）は、Staging の部の余り（74S32 2 個。staging.md §08）と合わせれば 1 個減らせる（型番が違うので、合わせるなら遅いほうの値で数え直す）。74S74 の余りは v0.1 では 1 個あったが、HS1 に使った。74S00 の余りの 1 個も、ほかのブロックと分け合える。74LS175 は、ブリッジの 2 個が C16、出力の段の 1 個が DCK で時計が違うので、余りを分け合えない。基板の上の配置が離れるので、決めるのは配置のとき [O]（OI-113）。
- A の回路図（DR-185）：分け合う 74S74（ブリッジの CS と HS1）は U84、74S260 は U162。模型では両方にあるので、結線表で片方を載せない。番号は VRAM の側 U101–U125、出力の側 U131–U162、ブリッジ U82–U94、ACRTC U204、BA7230LS U205。色副搬送波の ÷6 は 74S175 の 3 段のジョンソンカウンタ（U163。デューティ 50 %）。BA7230LS のまわりの値は DR-185 (8)、確かめていない点は OI-127。
- Am27LS03 は 74LS189 と同じピンで、書込みの間の出力（浮く）を AMD の 1984 年の資料が書いているので選んだ [P]。日立の HD74LS189 など、ほかの会社の 74LS189 の書込みの間の出力は [V]（12）。

## 12　未確定の点

課題台帳は OI-114（VRAM とブリッジ）と OI-115（出力の段）。A 基板の面積は OI-113。

- [V] 描画の読出しの緩衝器（74S244）を φ1 で戻すので、ACRTC が次のサイクルの番地を MAD に出し始める時刻と重なりうる。重なりは最大 約 74 ns（τ＋tCO＋74S244 の離れ）から ACRTC の出始めの時間を引いたもので、出始めの最小は資料にない。φ0 で戻すと tMRDH が取れない。
- [V] 16 MHz の発振器のデューティ（45〜55 % とした）。CS の 74S74 の余裕（10.1 ns）と、表のパレットの WE の幅（2.5 ns）が決まる。
- [V] 68000 の AS と DS が同時に戻るとした（CPU の書込みのデータの保持、6.0 ns）。74ALS32 の遅れの最大（14 ns とした）も、この余裕に効く（DR-203）。
- [V] AS の戻りを見る縁：AS↑ は S7 の立下りの 0〜79 ns 後で、ABR・VPC は S0 か S2 の縁で見る。どちらでも回路は正しく、CQ の長さ（Fabric の待ち）と、写しの始まりが 2 縁変わる。エミュレータは S0 とした [P]。HDL の模型で S2 になると、写しの始まりが 1 スロット遅れ、そこで待つパレットの書込みの待ちが 2 増えた（10。DR-167）。
- [V] CPU の読出しのデータが DTACK より先に出る時間（tDTKDL）と、DMA の読出しの ACRTC の離れ（tRDZ を DACK↑ から数えた）は、台帳の値の読み方による。
- [V] IL の保持（RHN を q0 の縁で戻す）は、FD の線の容量と U45 の替わりの遅れに頼る（staging.md §09 と同じ）。
- [V] リフレッシュの番地が MAD7–0 に出ること（emulator.md §03）。
- [V] エミュレータの VRAM のアクセス時間の模型（DR-083）の窓を、03 の位相に合わせていない。
- [V] ACRTC が横のズームの繰り返しのサイクルに AS を出さないこと（台帳 HD63484.md §7 の 9）。出すなら、2 つ目からのサイクルも VQ になって語を読み込み直し、画素が 0 からやり直す。そのときは VQ を 74LS169 の数え（HZ の組の頭）で門をする [O]。
- [V] 台帳にない ACRTC の時間：AS↓ の遅れ（o_as の余裕 17.7 ns。ASVB の 74S244 を含む）、DISP・CUD・VSYNC の遅れ（o_pins）。どちらも 70 ns とした。68000 の tCLDO（書込みのデータ。p_wb_data）も 70 ns とした。
- [V] 余裕の薄い経路：表のパレットの WE の幅（p_wf_width 2.5 ns。Am27LS03 の tWP 45 ns）、写しの番地の RCO（p_crco 2.5 ns）、LINE_CMP と VPR の書込みの終わり（p_cmp 5.0 ns。VDC の戻りがデータの替わりより先であることに頼る）。
- [V] クロックの領域の替わり目の準安定：HS1（HSYNC を C16 で取る。p_hs1 の残り 28.5 ns）、VPR が C16 で見る VBE・HB・HBQ・EQN（どれも 1 ドット以上続くが、取った縁で準安定になりうる）。
- [V] DAC の精度：抵抗の比（E24 の 2.0：3.9：8.2：16）、74LS374 の High の電圧のばらつき（2.7〜3.4 V）と Low の電圧が黒に乗る分。BA7230LS の PCP のクランプで黒が合うかは実物で確かめる。
- [V] BFP の幅（13 ドット＝2.42 µs）で BA7230LS の APC が引き込むか（試験の条件は 2.8 µs）。
- [V] 日立の HD74LS189 など、Am27LS03 のほかの 74LS189 の書込みの間の出力。出力を出し続ける品なら、DIRECT の書込みの黒が出ず、写しの間の画素も違う。
- [P] 表示の終わりから HSYNC まで 1 メモリサイクル以上あける約束（05）。BIOS の画面は 11 サイクル。
- [P] 74S157・74S32・74S00・74LS175 の余りの使い方と、ほかのブロックとの分け合い（11）は、配置で決める。
