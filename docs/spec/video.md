# A 基板の映像の部の回路（最終試作機）

v0.1（2026-12-01）。DR-158、DR-159。いまは ACRTC の 2 つのバス（VRAM の制御と、CPU・Fabric とのブリッジ）だけを決めた。表示の読出しから先（表示のラッチ、パレット、カーソル・点滅、同期、映像の割込み）は次の版で足す。PAL の式は `tools/video/pal/video.pal`、確かめる道具は `tools/video/video_logic.py`。

## 01　前提と範囲

- board.md §02 の「映像」のブロックのうち、HD63484-8（ACRTC）の VRAM の側（HM4864A-12×16 の RAS・CAS・WE、番地の切替、描画の読出しの緩衝器）と、ホストの側（68000 と Fabric の port 1 の取り合い、CS・DACK・R/W・RS、データの緩衝器とラッチ、DTACK）の回路を、ピンまで決める。
- 元にする決まり：仕様書 §05（ACRTC の窓、VRAM 128 KiB）・§06（port 1）、DR-016（CS の登録と同期化の FF）、DR-022（DMA の手順）、DR-052（バスの時間切れ）、DR-079（ブリッジの窓の時間切れ）、DR-091（P1A の答えの数え方）。ACRTC の時刻は台帳 [HD63484.md](../parts/HD63484.md) と [host-acrtc-interface.md](../parts/host-acrtc-interface.md) §2・§3。B 基板の側（P1A の DACKN、OP の向き OPW、FD、U45–U47、IL）は [fabric.md](fabric.md) §03（スロットの中の時刻）・§06（P1A の式）・§08（ポートの側）。窓の選択（74LS138 の出力 0）は [hostbus.md](hostbus.md) §04。
- 書き方は hostbus.md §01 と同じ。ブリッジは 16 MHz の縁 n で数え、スロット k＝n div 4、位相 q＝n mod 4（q0 がスロットの頭）。68000 の立上りは偶数の縁で、S0 の縁を e0 とすると S2＝e0＋2、S4＝e0＋4。VRAM の側は映像系の 21.47727 MHz の立上り（間隔 τ＝46.56 ns）で数え、ACRTC のメモリサイクル（2CLK の 2 周期、8τ＝372.5 ns）の中の位相を φ0〜φ7 と書く（φ0 はサイクルの頭の 2CLK↓）。
- PCB v1 の合格の条件（pcb.md §03）の 1（ピンまで決まった回路）と 3（時間の予算）にあたる。2（HDL の模型とエミュレータの一致）はまだで、エミュレータは同じ規則に合わせた（DR-159。06）。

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

- つなぎの部品は 19 個（VRAM の側 5、ブリッジ 14）。board.md §02 の見積り（VRAM の制御と表示のラッチ 約 16）はブリッジを数えておらず、DR-016 は同期化の FF を Data Fabric の共通部に収まるとしていたが、ブリッジは A 基板にある（fabric.md §08 の表）。A の面積は board.md §02 と OI-113（DR-158）。
- PAL は 3 個。VTM は 21.47727 MHz、ABR は 16 MHz の縁（C16）ごとに動き、ADC は組合せ。ABR の位相は CLK8 と BCT の F0 から読み、カウンタを持たない（staging.md §03 と同じ）。
- DRAM の Din は MAD に直につなぐ（書込みのデータは ACRTC が MAD に出す）。Dout は 74S244 と、表示のラッチ（次の版）へ。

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
- P2 は、前半・後半とも 3 つ目の立上り（φ3・φ7 にする立上り）で ACRTC の MCYC（前半 L）を取り直し、4 つ目で反転する。電源投入のどの値からも 3 立上り以内に ACRTC のサイクルにそろう（06）。2CLK は VTM が作るので、ACRTC と VTM の位相は 4 分周の数のずれだけで、P2 で直る。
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
- 描画の読出しの緩衝器（74S244×2）は、ACRTC が MAD から番地を離した後（中ほどの 2CLK↓＋tMAAZ）の φ6 で出し、CAS と一緒に φ1 で戻す。ACRTC は φ0 の 2CLK↓ で取り込み、保持 tMRDH 10 ns は余裕 24.6 ns で取れる。日立の応用資料（Fig 5-8）も緩衝器を DRAW・MRD・CAS で開く。戻りが ACRTC の次のサイクルの番地の出始めと重なりうる点は 08 [V]。
- 表示の読出し（DRAW H）では緩衝器を出さず、Dout は表示のラッチだけが取る。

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
- CS のピンは、CQN を C16N（staging.md §02 の 74S04）の立上り（半周期後）で 74S74 に取り直し、74S32 で ASN と OR したもの。半周期遅らせるのは、68000 の R/W（S2＋t_div＋tCHRL）から 74S157 を通って ACRTC に届くまでに、CS↓ の 50 ns 前（tRWS）を取るため（余裕 16.6 ns。遅らせなければ −11.5 ns）。CS↑ は AS↑ から 74S32 の後。
- WQ（WQN）は CQ と同じ縁で取る書込みの印で、CQ が戻るまで保つ。CPU と ACRTC の間の 74LS245×2 は、向き（DIR）が WQN（H で ACRTC から CPU へ。AS の後に R/W が戻っても向きを変えない）、許可（CBN）が CQ の間で、読出しは AS が戻るまで、書込みは CQ が戻るまで（ACRTC が CS↑ で取る値を保つ）。
- ACRTC は、CS↓ の 40 ns 後以降の最初の 2CLK の立上り（T1）で CS を認識し、次の立上り（T3）の後に DTACK を出す（tDTKZL）。ADC を通って 68000 に届き、68000 はその後の最初の立下りで認識する。中央の遅れの条件で、取り合いがなければ 3〜4 ウェイト（2CLK の位相が一様なら半分ずつ）、1 アクセス 7〜8 クロック。DR-016 の CS の登録（S4 の立上り＋20 ns）の 2〜4 ウェイトより、CS が半周期と ADC の分だけ遅い。

### Fabric の DMA

- P1A（B 基板）は port 1 のアクセスが OP に入る q0 の縁で DACKN を出す（fabric.md §06）。ABR はそれを DKFN で次の縁（q1）で見て、CQ が立っていなければ（その縁で立てる CQ も含む。同じ縁なら CPU が先）切替（FS）を Fabric にする。74S157 が R/W を OP の向き（OPW）に替え、2 縁後（q3）に ACRTC の DACK（FO）を出す。FSD は FS の 1 縁遅れで、2 縁あけるのは R/W・RS の DACK↓ の前 50 ns（tDRWS）を取るため（余裕 45 ns）。
- ACRTC の DTACK は、74S32 で FO と OR して（DTF）同期化の 1 段目に入れる。FO の間に ACRTC が出した DTACK だけが Fabric に届き、CPU のアクセスの DTACK は届かない。2 段目の出力（DTS）を P1A と ABR が見る。
- P1A が DTS を見た縁を d とすると、P1A は d で DACKN を戻し、ABR は d＋1 で FO（DACK）を、d＋2 で FS を、d＋3 で FSD を戻す。CQ は d＋4 以後の偶数の縁から立てられる。FO の縁から d までは 6〜11 縁（ACRTC の DMA のサイクルと同期化。06）。
- 読出し（OPW L）：ACRTC の D を 74LS373×2 のラッチ（RL が H の間は通す）で取り、d の縁で閉じる。ACRTC は DACK↑（d＋1）の後もデータを保つ（tDRDH）ので、閉じた値は正しい。ラッチの出力（RHN）は FO の縁から、d＋4 以後の最初の q0 の縁（IL が取り込む SCLK）まで FD に出す。IL の保持は staging.md §04 と同じく FD の線の容量と U45 に頼る [V]。
- 書込み（OPW H）：FD から 74LS244×2（FWN）で、FO の縁から d＋2 まで ACD に出す（DACK↑ の後の tDWDH を取る）。FD の書込みの語は OP の q0 から 122 ns 後に決まり（fabric.md §03）、DACK↑ までに 585 ns ある。
- ACD の出し手（ACRTC、CPU の 74LS245、Fabric の 74LS244）は同時に出ない。替わり目には 1 縁以上あける（06 の b_gap）。

### 待ちの上限

- CPU：S4 の縁の 1 縁前に FS が立つと、DMA の 1 語（FO から d まで最大 11 縁）と FS・FSD の戻りを待つ。S4 から CQ まで最大 16 縁（8 クロック）で、待ちは最大 12（3〜4＋8）。
- Fabric：DKF を見られる縁の直前に CQ が立つと、ACRTC の答えと 68000 の終わり（CQ から 14 縁、AS の戻りが遅れれば 16 縁）を待つ。FS まで最大 17 縁。port 1 の時間切れ（16 スロット＝64 縁。DR-046 (9)）より十分短い。
- どちらも `video_logic.py` が乱数の並びで上限に届くことを確かめた（06）。

### バイトのアクセス

- バイトの読出しは SEL にならず、ACRTC に届かない。時間切れのバスエラー（DR-052）で終わる。
- バイトの書込みは SEL になり、CQ が立って ACRTC は同じバイトを並べた語を受ける（AR か、AR の指すレジスタか FIFO に入る）。DTACK も BRG も出ないので、65.5 クロックの立下りでバスエラーになり、サイクルは 67 クロックで終わる。その間 CQ が立ったままで、Fabric の port 1 のアクセスは FS を出せずに待ち、16 スロットを超えれば時間切れで ERROR になる（DR-046 (9)）。仕様書 §05 の「16-bit レジスタへのバイトのアクセスはバスエラー」に反するソフトの誤りで、本機ではそれ以上の手当てをしない [P]。

## 05　時間の予算

時刻は、VRAM はメモリサイクルの頭の立上り（φ0）から、ブリッジは書いた縁から（ns）。VTM の TIBPAL16R8-15C は tCO 12・tSU 15（03）、PAL の A 品は tCO 15・tPD 25・tSU 25（tCO の最小は与えられていないので 0）。ACRTC（HD63484-8）のメモリ側は U85 p.315 No.49–65 と図 T-7〜T-9、ホスト側は host-acrtc-interface.md §2（tRWS・tRSS 50、tWDH 10、tDTKLH 60、tRDZ 60、tDRWS 50、tDRDAC 80、tDRDH 10、tDDTLH 60、tDWDS 40、tDWDH 10）。HM4864A-12 は tRAC 120、tCAC 60、tRP 90、tRAS 120、tCAS 60、tRCD 25、tRSH 60、tCSH 120、tCPN 30、tRC 220、tASR 0、tRAH 15、tASC 0、tCAH 20、tAR 80、tWCS 0、tWCH 40、tDS 0、tDH 40、tDHR 100 [D MEM8505 p.192]。68000 は hostbus.md §09 と同じ（t_div ≤ 9、tCLAV 70、tCHRL 70、tCLSH 70、tSHDO 30、tDICL 15）。TTL は TI の 1985年の本の最大値（74S74 tSU 3、74S32 7、74S157 データ 7.5・選択 15、74S244 データ 9・許可 15、74S373 D→Q 12・許可 18・tH 10、74LS373 tSU 5・tH 20・LE→Q 30、74LS244 データ 18・許可 30・離れ 25、74LS245 データ 12・許可 40、74LS175 CLK→Q 25・tSU 20）。B 基板の値（SCLK 15、OP の 74LS377 27、FD の書込みの語 122、IL の tSU 20、U45 12）は fabric.md §03。16 MHz のデューティは 45〜55 % [V]。`py tools/video/video_logic.py --budget` で同じ値を出す。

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
| b_cs_rs | CPU の A1（S1＋t_div＋tCLAV）→ 74S157 → RS。CS↓（tRSS） | 228.1 | 149.0 | 79.1 |
| b_cs_sel | 切替（FS の戻り＋tCO）→ 74S157 の選択 → R/W・RS。2 縁後の CQ の CS↓（tRWS） | 103.1 | 30.0 | 73.1 |
| b_cs_half | CQN（縁＋tCO）→ 74S74（C16N の立上り、tSU） | 25.1 | 15.0 | 10.1 |
| b_cs_hold | CS↑（AS↑＋74S32）→ 切替が Fabric に替わる縁（S7 の立下りの 2 縁後、tRWH・tRSH） | 125.0 | 86.0 | 39.0 |
| b_cs_wdata | 書込みのデータの保持：CS↑（AS↑＋74S32）＋tWDH ≦ DS↑＋tSHDO（AS と DS は同時とする） | 30.0 | 17.0 | 13.0 |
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
| b_dtk_cpu | CPU の DTACK↑（CS↑＋tDTKLH）→ FO（S7 の立下りの 4 縁後。DTF を FO で門をする） | 250.0 | 146.0 | 104.0 |
| b_gap_cpu_r | ACD の出し手：CPU の読出しの ACRTC（CS↑＋tRDZ）→ FWN（S7 の立下りの 4 縁後） | 250.0 | 146.0 | 104.0 |
| b_gap_cpu_w | ACD の出し手：CPU の書込みの 74LS245（CQ の戻り＋ADC）→ FWN（3 縁後） | 187.5 | 80.0 | 107.5 |
| b_gap_dma | ACD の出し手：DMA の読出しの ACRTC（DACK↑＋tRDZ）・書込みの 74LS244（d＋2）→ CPU の 74LS245（d＋4） | 187.5 | 102.5 | 85.0 |

- 余裕の薄いところは、ブリッジの CS の半周期の 74S74（10.1 ns。16 MHz のデューティで決まる [V]）、DTS から ABR・P1A（12.5）、書込みのデータの保持（13.0。AS と DS が同時に戻るとした [V]）、VRAM の描画の書込みのデータ（11.1）と列の番地（16.6）。
- b_cs_rw は、CS の 74S74 がなければ −11.5 ns になる。DR-016 の「S4 の立上りで CS を登録する」は、R/W が 74S157 を通る分を数えていなかった（DR-158）。

## 06　エミュレータとの関係と確かめ方

- エミュレータ（acrtc.rs、console.rs）は、04 の規則に合わせた（DR-159）：
  - ABR の FS・FSD・FO を 16 MHz の縁ごとに進め（P1A の DACKN が出ている間と、その後に戻るまで）、ACRTC の DACK は FO の縁の 15 ns 後（ABR の tCO の最大）に出す。前は P1A の縁の 20 ns 後に出していたので、DACK は 3 縁遅くなった。
  - 同期化に入る DTACK は ACRTC の DTACK と FO の OR（74S32、7 ns）。前の語の DTACK の残りは見ない。
  - 68000 の ACRTC のアクセスは、S4 からの偶数の縁で、FS も FSD も出ていなければ CQ を立てる（`AcrtcBridge::cpu_begin`・`cpu_cq`）。CS は CQ の縁の半周期＋20 ns 後、T1 はその 40 ns 後以降の最初の 2CLK の立上りで、ACRTC のレジスタを T1 の立上りで読み書きする。DTACK は T1 の次の立上りの後の tDTKZL 35 ns、ADC 12.5 ns（中央の値）、68000 のセットアップ 20 ns の後の立下りで認識する。CQ は、AS の戻りを次の S0 の縁で見るとして、そこで戻す [P]（回路では AS↑ の遅れで S2 の縁になりうる。08）。
  - バイトの読出しは ACRTC に届かずバスエラー。バイトの書込みは同じバイトを並べた語を ACRTC に書き、バスエラーで終わる（その 67 クロックの間 CQ が立つ）。
  - VRAM の側（03）はサイクルの単位で、VTM の位相ごとには動かさない。VRAM のアクセス時間の模型（DR-083）の窓（読みの CAS↓ は中央＋40 ns など）は、工場出荷のクロックで 03 の位相と数 ns しか違わないが、クロックを上げたときの伸び方が違う [V]（08）。
- 結果：取り合いがなければ ACRTC のアクセスは 3〜4 ウェイト（前は 2〜4）。port 1 の 1 回のアクセスは 4〜5 スロット（前は 3〜4）、要素は Temporal RAM から 7〜8 スロット、Staging RAM から 8 スロットに 1 つ（前は 6〜7、6 か 8）。DMA の間の CPU のアクセスは最大 12 ウェイト、CPU のアクセスを待つ port 1 のアクセスは最大 8 スロット（tests/console.rs）。
- `py tools/video/video_logic.py`：
  - VTM：ACRTC の模型（2CLK↓ でメモリサイクルの前半・後半を進め、表示・描画の読出し・描画の書込み・リフレッシュを乱数で選ぶ。出力は変わりうる立上りでは乱数）とつないだ乱数の長い列と、電源投入の 256×2 通り（調べた立上りは合わせて 50,610）で、どれも 3 立上り以内にそろい、その後の RAS・CAS・WE・BUFN・番地の出力が 03 の表のとおり。
  - ADC：入力の全部の組合せ（1,024 通り）で、意図した論理と同じ。
  - ABR・ADC：68000 のバスサイクル（ACRTC の語の読み書き、バイトの読み書き、ほかの番地、内部の動作。AS の戻りの遅れを含む）と Fabric の port 1 のアクセス（ACRTC の DMA の答えの時刻は乱数）を混ぜた 24 通り × 6,000 縁（CPU のサイクル 2,686、DMA の語 4,208）で、PAL の式が参照の算法（`BridgeRef`。エミュレータの acrtc.rs と同じ規則）と縁ごとに同じ。CS と DACK が重ならない、切替から CS・DACK まで 2 縁以上、読出しのラッチを d で閉じて IL の q0 まで出す、書込みの緩衝器を d＋2 まで出す。待ちは CPU 16 縁（上限に届く）、Fabric 14 縁（上限 17）。バイトの書込みの CQ の後ろで待った DMA の語は 173（上限に入れない）。AS・SEL・R/W は偶数の縁でだけ効く。電源投入の 512 通りから落ち着く。
  - 時間の予算（05）の 47 の経路に負の余裕がない。
  - 式をわざと変えると（FSD を見ずに CQ・FO を立てる、FS を早く戻す、RH を q2 でも戻す、RL を保たない、書込みの緩衝器を DACK と一緒に戻す、WQ を保たない、バイトの読出しを選ぶ、表示の読出しで緩衝器を出す、リフレッシュで CAS を出す、P2 を MCYC で取り直さない）食い違いが出る（`test_video.py`、16 件）。
- エミュレータの試験：tests/acrtc_port.rs（DACK の 3 縁の遅れを入れた答えの手計算、アクセスの長さ、要素の間隔）、tests/console.rs（`acrtc_accesses_take_3_or_4_waits`、`acrtc_accesses_and_port1_dma_wait_for_each_other`、`byte_writes_reach_the_acrtc_as_words_and_end_in_a_bus_error`）、tests/video_clock.rs（映像のクロックを下げたときの時間切れの境）。

## 07　部品表

| 部品 | 数 | 役目 |
|---|---|---|
| HD63484-8 | 1 | ACRTC |
| HM4864A-12 | 16 | VRAM |
| TIBPAL16R8-15C | 1 | VTM |
| PAL16R8A | 1 | ABR |
| PAL16L8A | 1 | ADC |
| 74S373 | 2 | VRAM の番地のラッチ |
| 74S244 | 2 | 描画の読出しの緩衝器 |
| 74S157 | 1 | R/W・RS の切替（2 個余る） |
| 74S74 | 1 | CS の半周期の遅れ（1 個余る） |
| 74S32 | 1 | CS（CQ と AS）、DTF（ACRTC の DTACK と FO）。2 個余る |
| 74S260 | 1 | 窓の中の番地（A11–A2） |
| 74LS245 | 2 | CPU のデータ |
| 74LS373 | 2 | DMA の読出しのラッチ |
| 74LS244 | 2 | DMA の書込みの緩衝器 |
| 74LS175 | 2 | 同期化（DREQ 2、DTACK 2、DONE 1。3 個余る） |

- 74S74・74S32 の余りは、Staging の部の余り（74S74 1 個、74S32 2 個。staging.md §08）と合わせれば 2 個減らせる。基板の上の配置が離れるので、決めるのは配置のとき [O]（OI-113）。

## 08　未確定の点

課題台帳は OI-114（A 基板の面積は OI-113）。

- [V] 描画の読出しの緩衝器（74S244）を φ1 で戻すので、ACRTC が次のサイクルの番地を MAD に出し始める時刻と重なりうる。重なりは最大 約 74 ns（τ＋tCO＋74S244 の離れ）から ACRTC の出始めの時間を引いたもので、出始めの最小は資料にない。φ0 で戻すと tMRDH が取れない。
- [V] 16 MHz の発振器のデューティ（45〜55 % とした）。CS の 74S74 の余裕（10.1 ns）が決まる。
- [V] 68000 の AS と DS が同時に戻るとした（CPU の書込みのデータの保持、13.0 ns）。
- [V] AS の戻りを見る縁：AS↑ は S7 の立下りの 0〜79 ns 後で、ABR は S0 か S2 の縁で見る。どちらでも回路は正しく、CQ の長さ（Fabric の待ち）が 2 縁変わる。エミュレータは S0 とした [P]。
- [V] CPU の読出しのデータが DTACK より先に出る時間（tDTKDL）と、DMA の読出しの ACRTC の離れ（tRDZ を DACK↑ から数えた）は、台帳の値の読み方による。
- [V] IL の保持（RHN を q0 の縁で戻す）は、FD の線の容量と U45 の替わりの遅れに頼る（staging.md §09 と同じ）。
- [V] リフレッシュの番地が MAD7–0 に出ること（emulator.md §03）。
- [V] エミュレータの VRAM のアクセス時間の模型（DR-083）の窓を、03 の位相に合わせていない。
- [P] 74S157・74S74・74S32・74LS175 の余りの使い方と、ほかのブロックとの分け合い（07）は、配置で決める。
