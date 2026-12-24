# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## 前提

- ユーザーとの会話は日本語で行う。
- fc85は、Fictional Machinesの第一世代（1985年）架空コンソールの実装プロジェクト。エミュレータ（`emulator/`、Rust）は段階 3（本体で自作の ROM とカートリッジが動く）まで来た（DR-040）。BIOS とサンプルは `firmware/` と `sdk/`。
- このリポジトリの外（親ディレクトリ）に関連文書がある。
  - `../fictional-machines/Fictional_Machines.md`：全体の基本構想・分類体系（最上位文書。分類記号の定義はここ。公開版は https://github.com/gameguys-jp/fictional-machines ）
  - `../Fictional_Console_Hardware_v0.1.md`：旧版（1989〜93年想定）。第二世代の資産。**fc85へICやクロックを移植しない**。2つの仕様はIC構成もアドレスマップも異なる（例：Data Fabricは旧版がDMA 4ch、1985年版は初期2ch実装＋4ch分の窓を予約）

## リポジトリ

- GitHub の公開リポジトリ `gameguys-jp/fc85`。
- オーナーの環境では、コミットの作成者は gameguys-jp（noreply アドレス）で、このリポジトリのローカル設定に入っている。push には、ローカル設定にある資格情報ヘルパーを使う。gh のキーリングから gameguys-jp のトークンを取り出すので、gh の有効なアカウントは切り替えない。
- 共同作業者は、自分の GitHub アカウント（リポジトリの collaborator）でも、gameguys-jp のアカウントでも作業してよい。自分のアカウントなら、作成者の名前が公開の履歴に残る。gameguys-jp で作業するときは、作成者を gameguys-jp の noreply アドレスにする（個人のアドレスを履歴に出さない）。
- 公開されるので、ローカルの絶対パス、ユーザー名、メールアドレスなどの個人情報を書かない。リポジトリ外の作業用一時フォルダは `<scratchpad>` と書く。
- 資料のPDFはリポジトリに入れない。台帳には書誌とURLを書く。
- ライセンスはハイブリッド（DR-044、DR-045）。ソフトと文書は MIT（ルートの `LICENSE`）。ハードウェアの設計データ（`hardware/` の PCB、FPGA の HDL と制約、機構）は CERN-OHL-P v2 で、`hardware/` を作るときに `hardware/LICENSE` を置く。外部のコードは `third_party/` に元のライセンスのまま置く。GPL のコア（fx68k、MiSTer の es5503.v、jt5205 など）を組み込んだ成果物を配るときは GPL に従う。組み合わせの条件の確認は OI-014。

## 共同作業

複数の人が、それぞれエージェント（Claude Code など）を使ってこのリポジトリで作業する。一般のルールは `../fictional-machines/Documentation_Rules.md` §11。このリポジトリでは次のとおり。

- **始める前と push の前に `git pull --rebase`。** 作業は小さく区切り、こまめに push する。push した履歴は書き換えない（force push をしない）。master は GitHub の ruleset（`protect-master`）で force push と削除を禁じている。
- **DR・OI の番号**は、push の直前に取り込んだ最新の次の番号にする。rebase で番号がぶつかったら、まだ push していない側が自分の番号を振り直し、参照（仕様書、台帳、`CLAUDE.md`、コミットメッセージ）も直す。push 済みの番号は変えない。
- **衝突しやすいファイル**：`docs/decisions.md` と `docs/open-issues.md` と `docs/design-log.md`（末尾に追記し、既存の行を並べ替えない）、`CLAUDE.md`、`README.md`、仕様書 `docs/spec/hardware.md`、外形（`docs/spec/board.md`、`docs/design/enclosure.md`）、字形（`docs/design/glyphs-v0.1.tsv`）、`docs/impl/emulator.md`。これらで節の組み替え、表の作り直し、全体の置換をするときは、ブランチを切ってプルリクエストにし、相手に知らせる。
- **自分の変更と関係のない行を整形しない**（表の幅、句読点、改行）。コードの整形は `cargo fmt --all` だけ。
- **改行は LF**（`.gitattributes`）。
- **公開前の走査**：pre-commit フック `tools/hooks/pre-commit` が、コミットに追加する行のローカルの絶対パス、メールアドレス、トークンを調べる。クローンしたら一度 `git config core.hooksPath tools/hooks` を実行する。自分の名前やユーザー名など個人を特定する文字列は、リポジトリに入れず `.git/info/private-patterns`（1 行に 1 つの正規表現）に書く。フックが止めたときに `--no-verify` を使うかは人が決める。
- **未確定項目は人が決める。** 氏名・社名・製品名・ロゴ・UI・意匠、外寸の確定などを、エージェントは確定させない。案は DR の案にとどめる。
- **どの IC・どの段階を作業しているか**は `docs/impl/emulator.md` §02 の表で分かるようにする。同じ IC や仕様書の同じ節を同時に触りそうなら、先に知らせる。

## 文書の構成

文書は `../fictional-machines/Documentation_Rules.md`（公開版は https://github.com/gameguys-jp/fictional-machines ）の文書管理ルールに従う。Claude Code では skill `fictional-machines:project-docs` で同じルールと雛形を使える。

| 場所 | 内容 |
|---|---|
| `docs/spec/hardware.md` | 仕様書（以下「仕様書」）。機械が何であるか。正となる仕様 |
| `docs/spec/board.md` | 基板の分け方と外形の見積り（最終試作機と量産計画）。筐体の設計の条件。配置図は `docs/spec/img/` |
| `docs/spec/fabric.md` | Data Fabric（最終試作機）の回路と部品表。PAL の式は `tools/fabric/pal/*.pal`、PROM の中身は `tools/fabric/fabric_logic.py`（DR-084。下の「エミュレータの実装方針」） |
| `docs/spec/hostbus.md` | A 基板の CPU・メモリ部の回路（解読、DTACK・BERR、割込み、Main RAM とリフレッシュ）。PAL の式は `tools/hostbus/pal/hostbus.pal`、確かめるのは `py tools/hostbus/hostbus_logic.py`（DR-151）と部品ごとの HDL の模型 `py tests/hostbus_hdl/run.py`（DR-153）。エミュレータの待ちはこの回路に合わせる（DR-152） |
| `docs/spec/staging.md` | A 基板の Staging RAM・文字 ROM の部の回路（番地の切替、ラッチ、緩衝器、port 9 との調停）。PAL の式は `tools/staging/pal/staging.pal`、確かめるのは `py tools/staging/staging_logic.py`（DR-155）と、CPU・メモリ部と合わせた HDL の模型 `py tests/hostbus_hdl/run.py`（DR-157）。エミュレータの文字 ROM の待ちと Staging RAM の読み書きの順序はこの回路に合わせる（DR-156、DR-157） |
| `docs/spec/video.md` | A 基板の映像の部の回路：ACRTC の 2 つのバス（VRAM の制御と、CPU・Fabric とのブリッジ）と出力段（表示のラッチ、画素、パレット、同期、映像の割込み、映像の窓）。PAL の式は `tools/video/pal/video.pal`、確かめるのは `py tools/video/video_logic.py`（バス。DR-158）と `py tools/video/output_logic.py`（出力段。DR-161）と、部品ごとの HDL の模型 `py tests/video_hdl/run.py`（VRAM の側と出力段は DR-167、ブリッジは DR-168。`--part` で片方だけ。PAL の Verilog は `video_logic.py --verilog` で作り、`--check` で古くないかを見る）。エミュレータの ACRTC の待ちと port 1 の DACK（DR-159）、表示のラッチ・パレットの写しと書込みの待ち・VBlank・HBlank・LINE（DR-162）はこの回路に合わせる |
| `docs/spec/input.md` | A 基板の入出力の部の回路（入力の窓、入力の割込み、パッド、AXIS の掃引、ACIA、B 基板へのホストバスの緩衝器の許可、拡張の窓、映像の窓の書込みの DTACK）。大半は A と B の間の入力基板に載せる（DR-165）。PAL の式は `tools/input/pal/input.pal`、確かめるのは `py tools/input/input_logic.py`（DR-164）と、CPU・メモリ部と合わせた HDL の模型 `py tests/hostbus_hdl/run.py`（DR-166）。エミュレータの入力の窓の待ち、ACIA の奇数番地の書込み、RESET で消す保留はこの回路に合わせる |
| `docs/spec/bports.md` | B 基板の 2 つの窓（ADPCM・Temporal）の解読と答え、Temporal RAM（B の上の Temporal 子基板）、ADPCM・本体 DAC・音声クロックの回路。PAL の式は `tools/bports/pal/bports.pal`、確かめるのは `py tools/bports/bports_logic.py`（DR-169、DR-170）と、部品ごとの HDL の模型 `py tests/bports_hdl/run.py`（窓と Temporal 子基板は DR-173、ADPCM・本体 DAC・音声クロックは DR-174。`--part` で片方だけ。PAL の Verilog は `bports_logic.py --verilog` で作り、`--check` で古くないかを見る）。エミュレータの 2 つの窓の待ち、Temporal RAM の進め・判定・消去の時点（試験 `tests/temporal.rs`）、ADPCM・本体 DAC の取込みの時点と語数のカウンタ（`tests/audio.rs`）はこの回路に合わせる |
| `docs/spec/dspboard.md` | DSP 子基板のつなぎの回路（DSP bridge とプログラムの窓の答え、RS と PRGBUS、DSP のポート、拍のラッチ・BIO・INT、2 つの時計の間の受け渡し）。PAL の式は `tools/dspboard/pal/dspboard.pal`、確かめるのは `py tools/dspboard/dspboard_logic.py`（DR-171）と、部品ごとの HDL の模型 `py tests/dspboard_hdl/run.py`（DR-176。PAL の Verilog は `dspboard_logic.py --verilog` で作り、`--check` で古くないかを見る）。エミュレータの RS・PRGBUS の段、拍の取込みの時点、IN 2 の上位、2 つの窓の待ち（`tests/dsp.rs`）、RESET 命令で CTRL を戻すことはこの回路に合わせる |
| `docs/spec/docboard.md` | DOC 子基板の回路（E High の窓の振り分け、波形 RAM の番地の切替と CAS̄ を止める門、U58 とブリッジのクロック、出力段、B とのヘッダ）。PAL の式は `tools/docboard/pal/docboard.pal`、確かめるのは `py tools/docboard/docboard_logic.py`（DR-172）と、B の DOC の側と合わせた部品ごとの HDL の模型 `py tests/docboard_hdl/run.py`（DR-177。PAL の Verilog は `docboard_logic.py --verilog` で作り、`--check` で古くないかを見る）。エミュレータの 68000 のブリッジの待ち（`tests/doc_bridge.rs`）、窓のない E High の U49 の行、波形 RAM の tCAC の道（`tests/access_time.rs`）、打ち切った P2A の書込みが書く U50 の値はこの回路に合わせる |
| `docs/spec/registers.toml` | 68000 から見た番地とレジスタの正（DR-100。下の「フォルダ構成」） |
| `docs/story/` | 開発史・メーカーの出自・音源の差し替えなど。なぜそうなったか |
| `docs/parts/` | 実在部品の台帳と供給調査。事実だけを書き、本機での使い方は仕様書に書く |
| `docs/decisions.md` | 決定記録（DR-xxx）。理由と却下した案 |
| `docs/open-issues.md` | 課題台帳（OI-xxx） |
| `docs/design-log.md` | 設計の経緯（LOG-xx）。ハードウェアの試行錯誤を、DR をまたいだ流れとして残す。あとで開発史などに拾うための記録で、作中の事実ではない |
| `docs/sources.md` | 部品以外の史実（JIS 改正、キャプテンシステム、Commodore など）の出典台帳 |
| `docs/design/` | 製品デザイン。ロゴ・本体の書体・内蔵の画面・正面の絵（`look.md`。DR-269、DR-270。Boot ROM の絵のデータは `py tools/design/look.py` の生成物、画面との突き合わせは `py tools/design/check_screens.py`）、文字 ROM の字形（`main.md`、字形データ `glyphs-v0.1.tsv`）、筐体の外観（`enclosure.md`。構成・外寸・形は確定。DR-038、DR-047、DR-286。寸法は `tools/design/case_dims.py`、3D の絵は `py tools/design/case.py`） |
| `docs/impl/` | 実装ごとの文書。`emulator.md`：構成、仕様との差、テストと判定基準。`pcb.md`：実物の基板の構想（v1 は実チップ版で最終試作機の写し。物理の模型として、作れる形まで設計して確かめる。v2 は FPGA を組み合わせた版。DR-146、DR-147） |

- **台帳の行は短く**：OI への追記は 1〜2 文にとどめ、測った値や経緯は DR に書いて番号で指す。表の 1 行が長いと、検索で当たるたびに全部読まれる。

分類：F1／T2:1985（適合は未検証）、D5・D6・D7、Machine/System、L2〜L7、E3目標、M1先行、S2〜S4重視、V2→V3/V4、N3〜4。

## フォルダ構成

`../fictional-machines/Documentation_Rules.md` §10 に従い、フォルダは必要になってから作る。仕様書§12 の層構成との対応は次のとおり。

| フォルダ | 中身 |
|---|---|
| `emulator/` | §12 の core・chips・board・host と、その単体テスト |
| `firmware/` | Boot ROM（BIOS）、漢字 ROM の生成元。作中の機械に載る中身 |
| `sdk/` | §12 の SDK：アセンブラ、C の SDK、ROM builder、MMIO ヘッダ、BIOS ABI の文書、サンプル |
| `hardware/fpga/`・`hardware/pcb/` | 段階5以降。FPGA は `py hardware/fpga/build.py <設計> [--load]`（OSS CAD Suite。138K は Gowin EDA の gw_sh で、環境変数 GOWIN_HOME。docs/impl/fpga.md、DR-230、DR-249）。PCB は基板ごとに分ける。ライセンスは CERN-OHL-P v2（DR-045）。KiCad のファイル（.kicad_sch・.kicad_pcb・.kicad_pro・.kicad_sym・ライブラリの表）は Konnect の道具だけで変え、文字で直さない。回路図は手で描かず、`py tools/schematic/netlist.py <基板>` で HDL の模型と `tools/schematic/boards/<基板>.toml` から結線表を作り、`py tools/schematic/draw.py <基板>` で Konnect を通して空の回路図に描き、KiCad の結線表と照合して ERC をかける（`--check` は照合だけ。Konnect の場所は環境変数 KONNECT。DR-178）。自作のシンボルは `hardware/lib/fc85.kicad_sym`、フットプリントは `hardware/lib/fc85.pretty`（使う基板のプロジェクトの fp-lib-table に `${KIPRJMOD}` からの相対で登録する）。HDL の模型のない基板（音声子基板）は boards の定義だけで描く。PCB の配置も手で動かさず、`tools/schematic/boards/<基板>_place.py` の定義から `py tools/schematic/place.py <基板> [--apply]` で置く（重なりと外形を確かめてから。DR-187）。大きい盤は `placegrid.py` の Packer で詰め、子基板のヘッダは子基板の定義から写す（DR-188）。`--png <図>` で箱の図。層を足すことと表裏を返すことは、KiCad で盤を閉じているときしかできない（位置の変更は PCB エディタを開いてから。KiCad 本体だけが開いていると Konnect は断る）。下面に返した部品は定義の `BACK` の位置に置く。配線は `py tools/schematic/route.py <基板> <作業のフォルダ>`（KiCad 同梱の Python で DSN を書き出し、Freerouting の CLI で配線。環境変数 FREEROUTING）、盤に入れるのは `py tools/schematic/ses.py <基板> <ses>`（開いた盤に Konnect で 1 本ずつ描く）。そのあと面を塗り直して保存し、DRC（DR-189）。大きい盤は KiCad の Python で写しに取り込み（`kicad_preview.py import`）、kicad-cli で塗り直しと DRC を確かめてから、元の盤を写しで置き換える。置き換える前にユーザーに確かめる（DR-207） |
| `tests/` | §12 の独立参照モデル・ゴールデンデータ・テスト ROM。エミュレータと FPGA で共通に使う |
| `tools/`・`third_party/` | 補助スクリプト。外部のコード（MAME、fx68k など）は元のライセンスのまま置く |

- アドレスマップとレジスタ表は `docs/spec/registers.toml` に1か所置き、エミュレータ・SDK・ハードウェアはそこから生成する（DR-100）。`py tools/regmap/regmap.py` で `sdk/include/fc85.inc`・`fc85.h`、`emulator/crates/board/src/regmap.rs`、`docs/spec/registers.md` を作り、`--check` で生成物が古くないかを確かめる。生成物は手で直さない（直すのは registers.toml）。dsp.inc と bios.inc は手で書く。
- 実装ごとに `docs/impl/<名前>.md` を置く。

## 仕様書を書くときのルール

- 仕様書は確定版ではなく作業中の版。調査で整合しない点、時代考証やリアリティが薄い点が見つかったら随時更新する前提で扱う。発見した課題は `docs/open-issues.md` に記録し、決めたことは `docs/decisions.md` に DR として書いてから、根拠を付けて仕様書に反映する。ハードウェアに関わる試行錯誤（見積りの外れ、収まらない、間に合わない、不具合、構成や部品の変更）があったら、`docs/design-log.md` にも 1 項目足す（小さなことでもよい。あとから拾えることを優先する）。
- **部品の選び方**：①1985年の日本の中堅業務用電子機器メーカーにとって自然か（国内大手、とくに日立の品を優先。`docs/parts/baseline-1985.md`）、②現代の再現で入手できるか、の順で判断する。
- **リアリティと表現**：1985年の自然さを優先しても、本機の独自の映像・音響表現を失わせない。両者がぶつかるときは、通常モードを実機どおりにし、表現は Bend モード、切り替えのビット、拡張基板の候補 [O] として残す（例：DR-027 のパレットの直結モード、DR-030 の規約違反）。
- **記述ステータス**：`[D]` 原典に根拠のあるIC仕様（§14の参照番号を付ける）、`[P]` 本機独自の暫定設計値、`[O]` 代替・拡張候補、`[V]` 要検証。追記・変更する記述にも必ず付ける。
- **年代の整合性**：1985年以前の資料を年代の根拠とし、後年の資料（1986年のES5503資料、1994年のMSM5205データブック等）はIC復元にのみ使う。後年の機能を1985年機に持ち込まない。
- 現代部品（ADV7180／ADV7391／AD9280／CH446Q／RP2350／FPGA）は実装側の候補。1985年機の搭載ICとして書かない。
- 作中の製品名は「ホームスタジオ メディオトロン」（HOME STUDIO MEDIOTRON。ユーザーのいったんの確定、DR-268）。fc85 はプロジェクトの記号で、フォルダやプログラムの名前は変えない。社名は設定しない（出すときは文字化け。DR-269）。ロゴ・書体・内蔵の画面は `docs/design/look.md` に従い、変えるときはユーザーに確かめる。氏名は意図的に未確定にしている。勝手に確定させない。筐体の形と色は `docs/design/enclosure.md`（DR-286）に従い、変えるときはユーザーに確かめる。筐体は構成と最終試作機の外寸（430×310×95 mm、DR-047）を [確定] にし、ほかの寸法は見積り（[仮]）として扱う（DR-038、DR-039）。外寸は見積りが外れても変えず、基板の側で吸収する（spec/board.md §09）。
- 物語では実在の人物の名前を出さず、役割で書く。物語の中の事実には `[史実]`（台帳へリンク）か `[架空]` を付け、実在の記録と矛盾させない。メーカーを Mirage の輸入元・製造元にしない。

## アーキテクチャの要点

複数の節にまたがる骨格だけを示す。具体的な値は仕様書の該当節（§05アドレスマップ、§06 Data Fabricポート・レジスタ、§08漢字ROM配置、§09入力MMIO）を参照する。

- **ホスト**：日立 HD68000-8（8 MHz）、16-bitホストバス、big-endian。8-bit ICは上位バイトレーン、16-bitレジスタは偶数番地。未割当・不正幅アクセスは有限時間でバスエラー。
- **異種IC**：HD63484-8 ACRTC（描画、2CLK 5.369318 MHz、VRAM 128 KiB）、TMS32010 DSP（プログラムRAM）、ES5503 DOC（子基板、8 MHz、波形RAM 64 KiB。子基板がないときは本体のDACでDSP合成の音を出す、DR-019）、MSM5205 ADPCM、HD6850 ACIA（MIDI）、CD22101系アナログマトリクス、漢字ROM 32 KiB（JIS78基準、JIS83は差分ROMイメージ）。
- **クロック**：発振源は 16 MHz、21.47727 MHz、20 MHz、384 kHz の4つ（DR-003）。DOC・MSM5205・音声クロック・DSP・映像系には外部クロックのジャンパがあり、ピッチの改造ができる。16 MHz にはない（DR-035）。評価用のテストピンとソケットは仕様書 §11 の「ベンド点」（DR-034）。
- **各ICのローカルメモリは共有RAMではない**。CPUからVRAMへはACRTC経由、DSP内部RAMは直接アクセス不可。IC間のデータ移動は Data Fabric（独自DMA／FIFO、ポートID 0〜15）を通る。ポートごとに方向・幅・アクセス条件が異なる。
- **Data Fabricの不変条件**：ゼロ時間の循環接続は禁止（フィードバックはRAM／FIFO経由）。Data Fabricの側はFIFOのfull/emptyで待機し、データを生成しない。待てないIC（DSP、MSM5205）の側は、ICごとのポートアダプタが空・満杯のときの動作を決める（DR-017）。DMA異常がホスト全体の停止に波及しない。
- **通常モードとBendモードを分ける**。ベンディングは「実ICの外部ピンで可能」「専用グルーロジックで可能」「エミュレータ限定の内部介入」を区別し、仕様外の動作は近似と明記する（§11）。
- **映像**：256×192・4bpp、ノンインタレース 262 ライン・342 ドット、約 59.92 Hz（DR-002）。スプライト専用ハードはなく、描画／COPYと背景復元でゲームを構成する。

## エミュレータの実装方針（仕様書§12、DR-040）

- Rust（edition 2024）の cargo workspace。仕様書§12 の層ごとに crate を分ける：`fc85-core`（時刻・イベント・バス・信号線・IRQ・trace・snapshot）、`fc85-chips`、`fc85-board`（アドレスマップ・Data Fabric・ポートアダプタ・映像音響経路）、`fc85-host`（`crates/host`、実行ファイル `fc85`。minifb・cpal・gilrs。DR-055、DR-132。`cargo run --release -p fc85-host`）。
- ツールやエージェントからエミュレータを使うときは窓口 `fc85-api`（`crates/api`。JSON の手順、MCP サーバー `--mcp`、Web の GUI `--http`。DR-097、DR-101）で、手順は `sdk/docs/emulator-api.md`。ほかのソフトに組み込む口は、C の ABI（`crates/capi`）、WebAssembly（`emulator/embed/`。`py emulator/embed/build.py`。binaryen の wasm-opt を PATH か WASM_OPT で見つければ -O3 をかける。DR-107、DR-108。`index.html` は master への push ごとに GitHub Pages に出る。DR-144）、libretro（`crates/libretro`）（DR-104）。MIDI と Audio IN の入口を含め、詳しくは `docs/impl/emulator.md` §02 と emulator-api.md §08。
- コマンドは `emulator/` で実行する：`cargo test`（全部）、`cargo test -p fc85-chips --test <IC> <名前>`（1 件。例：`--test tms32010`。board 層は `cargo test -p fc85-board --test fabric <名前>`）、`cargo fmt --all`、`cargo clippy --all-targets -- -D warnings`。コミットの前に fmt・clippy・test を通す。速さのための変更は、リポジトリの根で `cargo run --release --manifest-path emulator/Cargo.toml -p fc85-api --example fingerprint -- 240 3` を前後で回し、全体のハッシュが同じことを確かめる（DR-105。ハッシュは ROM とサンプルの組立てで変わるので、同じ組立てで比べる。C のサンプルは含まないので、DR-134 の試験のように突き合わせを足す）。
- IC のコアは `crates/chips/src/<IC>.rs`、試験は `crates/chips/tests/<IC>.rs`。コアは IC のクロック 1 つを `tick` の 1 回とし（TMS32010 は命令サイクル＝CLKOUT の 1 周期、ES5503 は DOC サイクル＝E の 1 周期、HD63484 は 2CLK の 1 周期）、外部ピンの入出力だけを見せる。IC の外のメモリ（波形 RAM、VRAM）はトレイトの向こうに置く。状態は serde で保存・復元できるようにする。
- board 層の Data Fabric は `crates/board/src/fabric.rs`。`step_slot` の 1 回を 1 スロット（250 ns）とし、ポートの外側は `Ports` トレイトの向こうに置く。ポートの向こうの回路（ACRTC のつなぎ `acrtc.rs`、音声 `audio.rs`、ADPCM `adpcm.rs`、DSP `dsp.rs`、DOC 子基板と 68000 からのブリッジ `doc.rs`）は `Ports::run_slot` で毎スロット進め、トリガのレベルは `Ports::trigger_levels` で渡す（`run_frame`・`run_until` の間は、何もしていない DOC 子基板と RESET の間の DSP をまとめて進める。DR-134。DOC や DSP の状態を読む所・変える所を足したら、先に `FabricPorts` の `catch_up_doc`・`touch_doc`・`catch_up_dsp` を呼ぶ。同じ間は、STOP の間の変わりえない問い合わせを飛ばし、Fabric がアクセスを始めないスロットをまとめる。DR-136。割込みの要求やスロットごとに進める部品を足したら、`System::ipl_stable_until` と `idle_span` の条件も直す。68000 の ROM・Main RAM のアクセスと割込みの問い合わせでは基板を追いつかせない。DR-138。ROM・Main RAM の値や待ちが基板の状態で決まるようにしたら、`sync_rom`・`sync_ram` も直す。Fabric が DSP の FIFO の RDY を待つ間は、DSP を FIFO を変える命令の手前まで先に進めてまとめる。DR-139。DSP の FIFO を変える道を足したら `DspPort::may_touch_fifo` も直す。DOC 子基板の `run_idle` は、E の縁の後の同期化の 2 段の変わり方を 1 度進めて覚え、同じ位相の縁に写す。DR-140。`Span::clean` の道の `sync_step` が 2 段の出力のほかを変えるようにしたら、写し（`Settled`）も直す）。変換部・RDY・ATR は、PAL の式と PROM の中身から生成した `fabric_pal.rs`（`py tools/fabric/fabric_logic.py --rust`。手で直さない。DR-084）を通す。スロットの列（`SlotRecord`）は、fabric.md の PAL の式を書くときの基準になるので、変えるときは fabric.md と emulator.md §03 も直す。試験の側の `tests/fabric_gate/` は PAL の式から生成した関数をつないだ門の模型で、試験 `fabric_lockstep` が `fabric.rs` とスロットごとに突き合わせる（lib には入れない。DR-085）。部品ごとの Verilog の独立の模型は `tests/fabric_hdl/` で、`py tests/fabric_hdl/run.py` が `fabric_lockstep` の記録を Icarus Verilog（WSL の中のものでもよい）で回して突き合わせる（DR-148）。本体のバス（アドレスマップ、待ち、バスエラー、割込み、ACIA、入力）は `crates/board/src/console.rs` の `System`（`Bus` を実装）で、CPU と合わせた全体が `Console`。HD63484 の表示から先（パレット、画面の配列、映像の割込み）は `video.rs`。
- 試験の期待値は台帳（`docs/parts/`）の計算から取り、どの節の値かを書く。台帳で [V] の動作の扱いは `docs/impl/emulator.md` §03 に書く。
- 各クロック領域は整数または有理数の時刻で独立に管理する。core 層の `time` の単位（1/15.12 GHz）で、4 つの発振源の周期がすべて整数になる。ホスト出力の表示レートと音声レートは仕様書§12に従う（仮想機のフレームは約 59.92 Hz）。
- MAMEの既存実装（68000、HD63484、TMS32010、ES5503、MSM5205、ACIA）を参照してよい。コードは写さず、台帳に書き起こした式とタイミングから書く（V3 の独立性のため、DR-040）。
- ファームウェアと SDK は Python 3 の標準ライブラリだけ。`py firmware/charrom/build.py`（文字 ROM）、`py firmware/boot/build.py`（Boot ROM と、BIOS の約束を試すカートリッジ `build/abitest.bin`。DR-094）。ROM のイメージ（`build/`）はリポジトリに入れない。起動の試験（`console_boot.rs`）はこれを読み、なければ飛ばす。68000 と TMS32010 のアセンブラは `sdk/m68kasm`・`sdk/dspasm`（DR-062）。
- サンプル（`sdk/samples/`）：SAMPLE 1 `game`、2 `dsp`、3 `patches`、4 `video`、5 `bend`、6 `showcase`、7 `raster`、8 `echo`、9 `midi`、10 `sampler`、11 `dspwave`、12 `feedback`（`--video-in loop`）、13 `duet`（2 台を MIDI でつなぐ 2 つの像）。7〜11 と 13 は C で、GCC がなければ組まずに 2 を返す。組み方と動かし方は `README.md` の「動かし方」。
- 新しい ROM は `py sdk/tools/new_rom.py <フォルダ> [--title 題] [--lang c|asm]`（ひな形 `sdk/template/`）。C の ROM（既定）は外の GCC で組む（Ubuntu・WSL なら `gcc-m68k-linux-gnu`。DR-103）。C の手引きと周辺の見出し（`acrtc.h` など）は `sdk/docs/c.md`、ROM が守ること・頼ってよいことは `sdk/docs/guarantees.md`（出典の要約で、出典が正）、BIOS の約束は `sdk/docs/bios-abi.md`（DR-057。版 2 は DR-094・DR-095。保証しないことは §11）。Python から窓口を使う道具は `sdk/tools/fc85emu.py`（DR-102）。
- Python の試験は `py -m unittest discover -s <dir>` を、`sdk/m68kasm`・`sdk/dspasm`・`sdk/c`・`sdk/tools`・`sdk/template`・`sdk/samples/` の各サンプル・`firmware`・`tools/fabric`・`tools/hostbus`・`tools/staging`・`tools/video`・`tools/input`・`tools/bports`・`tools/dspboard`・`tools/docboard`・`tools/schematic`（KiCad のライブラリと Yosys がなければ飛ばす）・`tools/regmap`・`tools/design`・`emulator/embed`・`tests/fabric_hdl`・`tests/hostbus_hdl`・`tests/video_hdl`・`tests/bports_hdl`・`tests/dspboard_hdl`・`tests/docboard_hdl`（シミュレータがなければ飛ばす）で（`emulator/embed` は cargo で release を組み、Node と wasm32 の target があれば WebAssembly も突き合わせる）。
- 仮想機が停止するのは許容するが、PCアプリは停止させない。ホスト側の安全層（音声リミッタ、DC除去、表示保持）は仮想機の挙動を変えない別層にする。
- 開発段階：0 仕様・資料 → 1 Chip sandbox → 2 Data Fabric → 3 Console → 4 AV/HCI → 5 PCB/拡張。各段階の合格条件は仕様書§12の表を参照。
- 検証目標：正常系はビット列一致（V2）と独立実装との比較（V3）。
