# PAL の速度の品と AC 特性（1983〜1986年の資料）
調査 v0.1 ／ 調査日 2026-11-26

凡例：`[D 資料ID 頁]` 出典あり。`[D: 計算]` 出典の値からの計算。`[V]` 未確認。「推定」は本書の推論。資料IDは末尾の表を参照。頁は印刷の頁で、PDF の頁を（PDF n）と添える。

資料の区分：**A** 1984年以前、**B** 1985年中、**C** 1986年以降（後年資料）。年代の根拠は A・B だけ。C は値の確認と傾向の参考にだけ使う。

この台帳は事実だけを書く。本機での使い方（どの PAL をどの品にするか、時間の予算）は [fabric.md](../spec/fabric.md) §03 と §09。

---

## 1　要旨

| 問い | 答え | 出典 |
|---|---|---|
| 20 ピンの B 品（tPD 15 ns）は 1985年にあったか | あった。TI の TIBPAL16xx-15C は 1984年2月の版を 1985年1月に改めたデータシートが 1985年の本に予告の印なしで載る。National は 1985年の設計の手引きの表に B を予告の印なしで載せる（B-2 には予告の印）。MMI は 1985年の本では ADVANCE INFORMATION | [D TITTL85V4 p.3-37, p.3-46]、[D NSPLDG85 p.42 表 4.2.4]、[D MMI85 p.15-7] |
| 24 ピンの B 品（PAL20xxB）は 1985年にあったか | 1985年の資料には見つからない。最初は MMI の 1986年の手引きと TI の 1986年6月のデータシート | [D MMIPAL86 PDF99]、[D TITTL86V4 p.3-69] |
| 24 ピンの半電力の A-2 品は 1985年にあったか | TI の 1985年の本に PRODUCT PREVIEW（典型値だけ）として載るだけ。MMI と National の 1985年の資料にはない。MMI の最初は 1986年 | [D TITTL85V4 p.3-17]、[D NSPLDG85 表 4.2.5]、[D MMIPAL86 p.2-75] |
| 24 ピンの A 品（PAL20L8A・20R8A・20R6A・20R4A） | 1983年から量産品 | [D MMIPAL83 p.3-13]、[D MMI85 p.5-31] |
| 20 ピンの A 品と A-2 品 | 1983年から量産品 | [D MMIPAL83 p.3-12, p.3-17]、[D MMI85 p.5-30, p.5-33] |

## 2　AC 特性（商用の温度範囲、最大値）

単位は ns。fMAX は最小で MHz、ICC は最大で mA。OE は「ピン 11（24 ピンは 13）からの許可・禁止；積の項からの許可・禁止」。負荷は MMI が R1 200 Ω・R2 390 Ω・50 pF、TI が RL 500 Ω・50 pF。

| 品 | tPD | tCO | tSU | tH | tW（H/L） | fMAX | OE | ICC | 出典と区分 |
|---|---:|---:|---:|---:|---|---:|---|---:|---|
| MMI 16L8・16R8・16R6・16R4（標準） | 35 | 25 | 35 | 0 | 25 | 16 | 25/25；35/35 | 180 | [D MMIPAL83 p.3-10]（A）。MMI85 p.5-28 も同じ |
| MMI 16xxA | 25 | 15 | 25（注文で 20） | 0 | 15 | 28.5 | 20/20；25/25 | 180 | [D MMIPAL83 p.3-12]（A）。MMI85 p.5-30 も同じ |
| MMI 16xxA-2 | 35 | 25 | 35 | 0 | 25 | 16 | 25/25；35/35 | 90 | [D MMIPAL83 p.3-17]（A）。MMI85 p.5-33 も同じ |
| MMI 16xxA-4 | 55 | 35 | 60 | 0 | 30 | 11 | 30；50 | 50 | [D MMIPAL83 p.3-18]、[D MMI85 p.5-34] |
| MMI 20L8A・20R8A・20R6A・20R4A | 25 | 15 | 25 | 0 | 15 | 28.5 | 20/20；25/25 | 210 | [D MMIPAL83 p.3-13]（A）、[D MMI85 p.5-31]（B） |
| MMI 16xxB（1985年の予告） | 15 | 12 | — | — | — | 40 | — | 180 | [D MMI85 p.15-7]（B、ADVANCE INFORMATION） |
| National 16xxB | 15 | 12 | 15 | 0 | — | 40 | 15/15；20/15 | 180 | [D NSPLDG85 p.42 表 4.2.4]（B）。同じ本のデータシート（p.282–283）は tSU 35・tW 25 で、表と食い違う [V] |
| National 16xxB-2 | 25 | 15 | 25 | — | — | — | — | 90 | [D NSPLDG85 p.42]（B、Preliminary information） |
| AMD AmPAL16xxA | 25 | 15 | 20 | 0 | 15 | 28.5 | 20/20；25/25 | 180（16R8A）、155（16L8A） | [D AMDBMLI85 p.12-7, p.12-8]（B） |
| TI PAL16xxA | 25 | 15 | 20 | 0 | 12/16 | 35 | 22/15；25/25 | 180 | 1985年1月に改めたデータシート [D TITTL85V4 p.3-3]（B）。値は 1986年の同じデータシート [D TITTL86V4 PDF57] |
| TI PAL16xxA-2 | 35 | 25 | 28 | 0 | 25/25 | 18 | 25/20；35/30 | 90 | 同上。値は [D TITTL86V4 PDF58] |
| TI PAL20xxA | 25 | 15 | 25 | 0 | 15/15 | 30 | 20/20；25/25 | 210 | [D TITTL85V4 p.3-17]（B、PRODUCT PREVIEW）。値は [D TITTL86V4 PDF71] |
| TI TIBPAL16xx-15C | 15 | 12 | 15 | 0 | 8/9 | 50 | 12/10；15/15 | 180 | [D TITTL85V4 p.3-37, p.3-46]（B、予告の印なし）。値は [D TITTL86V4 p.3-40] |
| TI TIBPAL16xx-25C（低電力） | 25 | 15 | 20 | 0 | 10/15 | 30 | 20/20；25/25 | 100 | [D TITTL85V4 p.3-47]（B、PRODUCT PREVIEW） |
| MMI 20xxA-2 | 35 | 25 | 35 | 0 | 25 | 16 | 25；35 | 105 | [D MMIPAL86 p.2-75]（C） |
| MMI 20xxB | 15 | 12 | 15 | 0 | 12/10 | 37（帰還あり） | 15/12；18/15 | 210 | [D MMIPAL86 PDF99]（C） |
| TI TIBPAL20xx-15C | 15 | 12 | 15 | 0 | 10/12 | 45 | 15/12；18/15 | 180 | [D TITTL86V4 p.3-69, p.3-70]（C、1986年6月） |

- TITTL85V4 の表は走査が崩れて読めない。TI の値は、同じデータシートの 1986年の版から取った。1985年の版と照合できたのは TIBPAL16-15C の ICC 180 mA だけ [V]。
- 「最初」は、調べた本の中での最初。業界誌の発表日は調べていない。

## 3　本機の部品表に関係する付記

| 部品 | 事実 | 出典 |
|---|---|---|
| 74LS534 | TI の 1985年の TTL の本（第 2 巻）、1984年の第 1 巻の索引（ALS534 と AS534 だけ）、Motorola の 1983年の本（ALS534 と、F534 の Advance Information）、National の 1984年の本に見つからない | [D TITTL85V2]、[D TITTL84V1]、[D MOTSTTL83 PDF628]、[D NSLOG84V1] |
| 日立の HD74LS | 1985年以前の日立の TTL の本は、bitsavers・archive.org に見つからない [V] | — |
| 74LS 系の AC 特性 | 74LS374 CLK→Q 28、tSU 20。74LS377 CLK→Q 27、/EN の準備 25。74LS173 tPZL 27。74LS157 選択 27。74LS151 選択→Y 43。74LS74 CLK→Q 25/40。74LS175 CLK→Q 25。74LS393 A→QD 60。いずれも VCC 5 V、25 °C の最大値 | [D TITTL85V2 p.3-1024, 3-1036, 3-688, 3-594, 3-567, 3-302, 3-693, 3-1061] |
| 74S189、74S283、63S281A | 74S189 tAA 35、tWP 25、tDSW 25（0〜70 °C）。74S283 A・B→C4 12、C0→C4 11、C0→Σ 18。63S281A tAA 28。A ファイルは DR-215 で同じ並びの 74S189A（DM74S189A）にした：tAA 25、/CS からの読出し 17、tWP 20、tDSW 20、tASW 0、ICC 最大 100 mA、IIL 0.25 mA。AMD の Am27S03A（25 ns）も 74S189 の置き換えと書かれる | [D NS83IBL p.22-4, 22-5, 22-6, 22-7]、[D AMDMEM84 p.3-23]、[D TITTL85V2 p.3-921]、[D MMI85 p.3-18] |
| 74S02、74S30、74S32、74S157（2026-11-27 追記） | 74S02 5.5（tPLH・tPHL）。74S30 6（tPLH）・7（tPHL）。74S32 7（tPLH）。74S157 データ→Y 7.5、選択→Y 15。ICC の典型・最大（ICCH と ICCL の平均）は 74S02 22・37、74S30 4・8、74S32 28・50、74S157 50・78 mA。いずれも VCC 5 V、25 °C | [D TITTL85V2 p.3-22, 3-146, 3-155, 3-595] |
| 74LS670（2026-11-27 追記） | 読出しの番地→Q 45、読出しの許可→出力の禁止 35 | [D TITTL85V2 p.3-1273] |
| 74LS670 の書込み（2026-12-01 追記） | 書込みの許可（/GW）→Q 45（tPLH）・50（tPHL）、データ→Q 45・40（VCC 5 V、25 °C の最大値）。/GW の幅 25 以上、データの tSU 10・tH 15、書込みの番地の tSU 15・tH 5（0〜70 °C）。語はラッチで、/GW が Low の間は入力に従う。1985年の本の同じ頁と照合していない [V] | [D SDLS193 p.4, p.5]（C） |
| 74ALS534（2026-11-27 追記） | 74ALS534A：tSU 10、tH 0（0〜70 °C）。CLK→Q 16、tPZL 18 は、走査の表の列の読み方が確かでない [V]。1984年の第 1 巻の索引に載る。日立の HD74ALS は 1984年の早見表で 16 品種と数えるだけで、品種の一覧がない（[review-digital.md](review-digital.md) §4.2）。74ALS534 がその中にあるかは [V] | [D TITTL84V1 p.3-131] |
| 登録の出力の帰還（2026-11-27 追記） | 登録の PAL の出力を同じ PAL の組合せの出力に使うと、遅れは tCO＋tPD（A 品で 15＋25＝40）。資料は帰還の遅れを別に書かない（推定） | — |
| AmPAL22V10（2026-12-01 追記） | 1983年の AMD の手引きが「この本で紹介する」新しい世代の品。データシートは Advanced Information で、開発中の品と断る。24 ピン、入力 12・出力 10、出力ごとの積項は 8・10・12・14・16・16・14・12・10・8。標準品と高速品があり、高速品は典型 15 ns とする。表の値は典型だけ（tPD 18、tCO 10、tS 18）で、最大は空欄。ICC は典型 120、最大 180 mA。1985年の AMD の Bipolar Microprocessor Logic and Interface は PAL の章に 16 系（16L8・16R8・16R6・16R4・16H8・16LD8・16HD8 と A 品）と 18R4 を載せ、22V10 は Am7990 のデータシートの「Am22V10 で 2 つのフリップフロップを省ける」という 1 文だけ。MMI85 と NSPLDG85 には 22V10 がない。MMIPAL86 は 32VX10 を「22V10 の上位互換」と書くだけ | [D AMDPAL83 p.iii, p.vii, p.2-35, p.2-39, p.2-40]（A）、[D AMDBMLI85 p.11-32]（B）、[D MMIPAL86 PDF126]（C） |
| 74S04、74S11、74S74、74S158、74S244、74S373、74LS245、74LS373（2026-12-01 追記） | 74S04 4.5（tPLH）・5（tPHL）。74S11 7・7.5。74S74 CLK→Q 9、tSU 3、tH 2。74S158 データ→Y 6、選択→Y 12。74S244 データ→Y 9、tPZL 15・tPZH 12、tPLZ 15・tPHZ 9。74S373 D→Q 12、LE→Q 18、tPZL 18、tPLZ 12、tSU 0、tH 10。74LS245 データ 12、許可 40、禁止 25。74LS373 D→Q 18、許可 30、tSU 5、tH 20。遅れは VCC 5 V、25 °C の最大値、tSU・tH は最小値 | [D TITTL85V2 p.3-35, 3-69, 3-303, 3-595, 3-821, 3-826〜3-828, 3-1021〜3-1028] |
| 74LS377、74LS194A、74LS169A、74LS163A、74LS374、74LS157、74S74、74S00、Am27LS03（2026-12-02 追記） | 74LS377 tSU 20、/G の tSU 25、tH 5。74LS194A CLK→Q 26、tSU 20、S0・S1 の tSU 30。74LS169A CLK→Q 23、CLK→RCO 35、/LOAD の tSU 25。74LS163A CLK→Q 27、CLK→RCO 35、ENT→RCO 14、tSU 20。74LS374 tPZL 28。74LS157 データ→Y 18。74S74 PRE→Q 6。74S00 5。Am27LS03 は 16 語×4 bit の 3 ステート出力で、74LS189 と同じ足（1984年の AMD の本の選択の表に Am27LS02・03 として載る）。C 品は番地→出力 55、WE↑→出力 30、データの tSU 45・tH 0、WE の幅 45、番地の tSU・tH 0。WE が Low の間は出力が浮き、書込みの後は入力の反転が出る（書込みの後のひげなし） | [D TITTL81 p.7-185, 7-198, 7-199, 7-231, 7-232, 7-321, 7-474, 7-483]、[D AMDMEM84 p.3-23, p.3-27] |
| IDT72401〜72404（2026-12-01 追記） | CMOS の 64×4・64×5 の FIFO。IDT72401・72402 は MMI 67401・67402 と足も動作も同じとする。最大のシフトの速さは 72401・72402 が 15 MHz、72403・72404 が 25 MHz。資料は 1986年 7月付けの 2 頁で、注文の表は「Consult Factory」 | [D IDTCMOS86 p.4-75, p.4-76, PDF418]（C） |
| v1 の部品表の TTL（2026-12-07 追記） | 部品表の点検（[pcb.md](../impl/pcb.md) §05 の 9）で、v1 の 7 枚の TTL の型番ごとに、TI の 1985年の第 2 巻で、型番が見出しに出るデータシートの最初の頁を確かめた。型番と頁は `tools/schematic/era.toml`。7407、74LS 系 33 種、74S 系 22 種の 56 種が載る（文字の読み取りで 0 が O になる頁がある。74LS00 は「LSOO」）。74S189 は載らない（上の National の 1983年の本）。74ALS534・74ALS74 は 1984年の第 1 巻の製品の案内に載る。74HCT04 は National の 1984年の本の MM74HCT04（PRELIMINARY）。74LS534 はやはりない | [D TITTL85V2]、[D TITTL84V1 p.3-28, p.3-131]、[D NSLOG84V1 p.4-7] |

## 資料

調査日はすべて 2026-11-26。bitsavers の基点は `http://bitsavers.org/components/`。

| ID | 区分 | 資料と使った頁 | 年 | URL |
|---|---|---|---|---|
| MMIPAL83 | A | MMI PAL Handbook, 3rd ed.；3-3、3-7、3-10、3-12、3-13、3-15〜3-18 | 1983 | …/mmi/_dataBooks/1983_MMI_PAL_Handbook_3ed.pdf |
| MMI85 | B | MMI LSI Databook, 6th ed.；3-17〜3-19、5-20、5-28〜5-34、7-17〜7-19、15-2、15-7 | 1985 | …/mmi/_dataBooks/1985_MMI_LSI_Databook_6ed.pdf |
| MMIPAL86 | C | MMI PAL/PLE Handbook, 5th ed.；2-26〜2-28、2-75、PDF99 | 1986 | …/mmi/_dataBooks/1986_MMI_PAL_PLE_Handbook_5ed.pdf |
| TITTL84V1 | A | TI The TTL Data Book Vol. 1；索引、3-131（2026-11-27）、3-28（2026-12-07） | 1984 | …/ti/_dataBooks/1984_TI_The_TTL_Data_Book_Vol_1.pdf |
| TITTL85V2 | B | TI The TTL Data Book Vol. 2；上の表の頁、v1 の TTL のデータシートの最初の頁（`tools/schematic/era.toml`。2026-12-07） | 1985 | …/ti/_dataBooks/1985_TI_The_TTL_Data_Book_Vol_2.pdf |
| TITTL85V4 | B | TI The TTL Data Book Vol. 4（SDZD001）；索引、3-3、3-17、3-35、3-37、3-46、3-47 | 1985 | https://archive.org/details/texas-instruments-the-ttl-data-book-volume-4-bipolar-programmable-logic-and-memory-1985 |
| TITTL86V4 | C | TI The TTL Data Book Vol. 4（SDZD001B）；PDF57–58、71–72、85–86、114–117 | 1986 | …/ti/_dataBooks/1986_TI_The_TTL_Data_Book_Vol_4.pdf |
| NS83IBL | A | National Interface/Bipolar LSI/Bipolar Memory/Programmable Logic Data Book；22-4、22-5、22-7 | 1983 | …/national/_dataBooks/1983_National_Interface-Bipolar_LSI-Bipolar_Memory_Programmable_Logic_Data_Book.pdf |
| NSPLDG85 | B | National Programmable Logic Design Guide；42–43、282–283 | 1985 | …/national/_dataBooks/1985_National_Programmable_Logic_Design_Guide.pdf |
| NSLOG84V1 | A | National Logic Databook Vol. 1；74LS534 がないことの確認、4-7（MM74HCT04。2026-12-07） | 1984 | …/national/_dataBooks/1984_National_Logic_Databook_Volume_1.pdf |
| AMDBMLI85 | B | AMD Bipolar Microprocessor Logic and Interface；12-7、12-8、11-32（2026-12-01） | 1985 | …/amd/_dataBooks/1985_AMD_Bipolar_Microprocessor_Logic_and_Interface.pdf |
| MOTSTTL83 | A | Motorola Schottky TTL Data；索引、PDF628 | 1983 | …/motorola/_dataBooks/1983_Motorola_Schottky_TTL_Data.pdf |
| AMDPAL83 | A | AMD Programmable Array Logic Handbook；iii、vii、2-35〜2-40（2026-12-01） | 1983 | …/amd/programmable_logic/1983_AMD_Programmable_Array_Logic_Handbook.pdf |
| SDLS193 | C | TI SN54LS670・SN74LS670 のデータシート（1974年 3月、1988年 3月の改版）；4、5（2026-12-01） | 1988 | https://www.ti.com/lit/ds/symlink/sn74ls670.pdf |
| IDTCMOS86 | C | IDT High-Speed CMOS Data Book（1986年 8月刷り）；4-75、4-76、PDF418（2026-12-01） | 1986 | …/idt/_dataBooks/1986_IDT_High-Performance_CMOS_Data_Book.pdf |
| TITTL81 | A | TI The TTL Data Book for Design Engineers, 2nd ed.；7-185、7-198、7-199、7-231、7-232、7-321、7-474、7-483（2026-12-02。hostbus.md は PDF の頁で指す） | 1981 | …/ti/_dataBooks/1981_TI_The_TTL_Data_Book_For_Design_Engineers_2ed.pdf |
| AMDMEM84 | A | AMD Bipolar/MOS Memories Data Book；3-23、3-27（2026-12-02） | 1984 | …/amd/_dataBooks/1984_AMD_Bipolar_MOS_Memories_Data_Book.pdf |
