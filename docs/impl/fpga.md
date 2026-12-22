# FPGA 版

**v0.1**  
2026年12月16日

> 状態：作業中の版（構想と段階）。機械仕様は [仕様書](../spec/hardware.md) が正で、回路の振る舞いの基準はエミュレータと部品ごとの HDL の模型（`tests/*_hdl/`）。決定記録は [DR-230](../decisions.md)〜DR-240。HDL と制約は `hardware/fpga/`（CERN-OHL-P v2、`hardware/LICENSE`。DR-045）、GPL の外部のコアは `third_party/`。

## 01　位置づけ

- 全部を 1 つの FPGA に入れる版は、実基板（[pcb.md](pcb.md)）とは別の路線で、Tang Mega 138K Dock に載せる（pcb.md §09、OI-109）[P]。
- 138K が届くまで、手元の Tang Nano 20K（GW2AR-18）で、HDMI に出して動くことを確かめる [P]（DR-230）。20K には全部は入らない見込み（§03）なので、20K は HDL を実物で確かめる台とし、書いた HDL は 138K でそのまま使う。
- 映像の出力は HDMI（DVI の信号）にする。コンポジットの絵とテレビの模型、アナログの音の経路、アナログのベンドは、この段では扱わない（§04）。

## 02　道具と組み方

- 道具は OSS CAD Suite（Yosys と slang の読込み、nextpnr-himbaechel、Apicula の gowin_pack、openFPGALoader、Icarus Verilog）[P]。Gowin の道具は控え。
- 138K は Gowin EDA（教育版 1.9.11.03 の `gw_sh`）で組む。Apicula は GW5AST-138C に PLL を置けない。道具の場所は環境変数 `GOWIN_HOME`、作業のフォルダは `build/<設計>/gowin`。書くのは同じく openFPGALoader で、SRAM だけ（DR-249）。
- 組むのは `py hardware/fpga/build.py <設計>`。`--load` で SRAM に書き（電源を切ると消える）、`--flash` で内蔵の flash に書く。`--synth` は合成だけで、使う量を見る。道具の場所は環境変数 `OSS_CAD_SUITE`（その `bin` を使う）か PATH。Gowin で組むときは、`--dir <名前>` で作業のフォルダを `build/<設計>-<名前>` に分ければ並べて組める。`--gowin-option "<設定>"` は Gowin の `set_option` を足す（配置の設定を変えて試すとき。LOG-119）。
- 設計ごとの目標の周波数（`DESIGNS` の `freq`、MHz）を配置配線に渡し、届かないクロックがあれば書き込まずに止める（渡さないと nextpnr は 12 MHz で測る。LOG-90）。
- 外部のコードはリポジトリには元のまま置き、組むときに写しを直す（`build.py` の `PATCHES`。理由は `third_party/<名前>/SOURCE.md`）。SystemVerilog の外部のコードは slang で、自作の .v は Yosys の読込みで読む（Gowin の部品を黒箱で置けるのは後者だけ）。
- Gowin で組むときは、写しの `fabric_pal.v` の PROM を、定数の表を番地で引く形に書き換える（`build.py` の `flat_proms`）。Gowin は全番地の `case` で書いた PROM を、警告なしに板の上で違う値にした（DR-251）。
- Gowin の IP（DDR3）は、組むときに Gowin のインストール先（`GOWIN_HOME`）の暗号化されたソースを写し、リポジトリの設定（`tang138k/ddr3_ip/`。IP の中に include される）を置いて、設計といっしょに合成する（`DESIGNS` の `gowin_ip`）。Gowin のソースも生成した回路表もリポジトリに入れない [P]（DR-252）。
- 138K の板の制約（`tang138k/tang138k.cst`）はクロックと UART だけ。HDMI（`hdmi.cst`）と DDR3（`ddr3.cst`・`ddr3.sdc`）のピンは設計ごとに足す（`DESIGNS` の `cst`・`sdc`。`build.py` がつないで 1 つにする）。Gowin は top にない名前が制約にあると誤りにする（LOG-112）。
- Windows では、板の書込み器（USB では「USB Debugger」、FT2232 と同じ 0403:6010）の Interface 0 のドライバを Zadig で WinUSB に替えておく（openFPGALoader が libusb で開くため）。Interface 1 は USB シリアルのまま使う。Gowin EDA を入れると FTDI のドライバに戻ることがある（LOG-109）。
- 試験は `py -m unittest discover -s hardware/fpga`（外部のコードの直しが当たること。Icarus があれば自作の部品の試験台も回す）。
- 確かめ方：画面を PC から見られないので、設計ごとに 1 秒ごとの状態を板の USB シリアル（115200 bit/s、8N1）に 1 行で送らせる（`common/status_uart.v`。値は 16 進）。
- 板なしの確かめ方：`py hardware/fpga/sim.py <フレーム数>` が `fc85_hdmi` の 1 台の部品（`common/fc85_unit.v`。PLL・画面の緩衝・HDMI・状態の行を足した `common/fc85_core.v` を 20K と 138K の top が包む。DR-254、DR-255）を Verilator で模擬し（48 MHz、SDRAM の模型 `sim/sdram_chip.v`。Gowin の部品と HDMI の側は `sim/sim_stubs.v`）、フレームごとに板と同じ値を 1 行で出す。`--emu` でエミュレータの例 `frame_crc` と CRC を、`--bus` で 68000 のバスサイクルをエミュレータの試験 `hostbus_trace` の記録と時刻・待ちまで突き合わせる（DR-234）。`--bus` は、Data Fabric が port 0・9 にアクセスしたスロットと値も同じ記録と比べる（DR-246）。`--dsplog` は、DSP のポートの読み書きと本体 DAC の値を順に書き出す（DR-260）。道具は OSS CAD Suite の Verilator と、PATH の make・g++。1 フレームに 1 秒ほど（組むのは初回に 30 秒ほど）。`--twin` は 138K の 2 台（`common/fc85_twin.v`）を、DDR3 のつなぎ（`tang138k/xm_ddr3.v`）と DDR3 の IP の利用者の側の模型（`sim/ddr3_model.v`）で模擬し、台ごとの CRC をエミュレータと比べる（DR-255）。`--emu` は、本体 DAC が出した値の列も比べる（`common/dac_crc.v` の、256 拍のブロックごとの検査値。エミュレータの例の FC85_DAC_OUT。DR-258）。`--dir <名前>` で作業のフォルダを分ければ、いくつかの模擬を並べて走らせられる。
- カートリッジ：`--cart <ROM>`（`build.py` も `sim.py` も）で、ROM をブロック RAM に入れて $400000 からの窓に置く。`sim.py` はエミュレータの側にも同じ ROM を差して突き合わせる（DR-237）。`sim.py --fabtest` は試験のカートリッジ `sim/fabtest.s`（Fabric の port 0 の 8 bit、port 9 の文字 ROM、文字 ROM の調停）を組んで差す（DR-246）。`sim.py --midi` は試験のカートリッジ `sim/miditest.s`（ACIA の送受信、割込み、オーバーラン）を組んで差し、1 台なら MIDI OUT を MIDI IN に戻す（`--twin` なら 2 台を互いにつないだ線）。模擬の ACIA が受けた byte を同じ時刻にエミュレータの MIDI IN の線に置いて突き合わせ、送り終えた byte の値と時刻も比べる（DR-256。`--twin` ではいつも）。2 台の版では、`--cart-b <ROM>`（`build.py` も `sim.py` も）で 2 台目に別の ROM を差す。なければ 2 台とも `--cart` の ROM（DR-258）。

## 03　大きさ（Tang Nano 20K）

GW2AR-18：LUT4 20,736、FF 15,552、ブロック RAM 46 個（828 Kbit、データで約 92 KiB）、乗算器 48、PLL 2、パッケージの中の SDRAM 8 MiB（32 bit）。

| 部分 | LUT4 | 根拠 |
|---|---|---|
| つなぎの論理と Data Fabric | 約 1,930 | pcb.md §09（Yosys で測った。メモリと FIFO を除く） |
| 68000（fx68k） | 約 4,900 | 測った（2026-12-16。FF 約 1,430、ブロック RAM 3） |
| HD63484 | 約 4,000〜8,000 | 見積り。描画の部分は約 5,200（測った。2026-12-16。仮の描画の版との差）。表示の部分は約 1,850（LUT と ALU。Yosys で測った。2026-12-16。DR-237）。描画の CPY・SCPY・APLL は合成で LUT 約 1,000、ALU 約 190 で、組んだ全体の LUT4 は約 2,800 増える（2026-12-16。20K では外す。DR-238） |
| TMS32010・ES5503 | 約 3,000〜4,500 | 見積り（IKA32010、MiSTer の es5503.v）。TMS32010 は自前の HDL で LUT 約 2,500、ALU 374、ブロック RAM 1（測った。2026-12-16。DR-239）。DSP 子基板の全体（FIFO、プログラム RAM、つなぎ）は LUT 約 3,500、ブロック RAM 5、乗算器 1（2026-12-16。DR-240）。Data Fabric（`common/fabric_fpga.v`）だけでは LUT 約 880、FF 約 430、LUT の RAM 4（2026-12-16。DR-241） |
| MSM5205・ACIA・入力 | 約 1,000 | 見積り。ADPCM・本体 DAC（`common/adpcm_dac.v`。MSM5205、port 5・2 の FIFO、窓）は LUT 約 570、ALU 120、FF 約 170、LUT の RAM 24（測った。2026-12-16。DR-243） |
| SDRAM の調停・HDMI・読込み | 約 3,000 | 見積り |
| 計 | 約 18,000〜24,000 | 20K の 9〜12 割 |

- 論理はぎりぎりで、全部は入らない見込み [V]。
- メモリ：各 IC のローカルメモリは合わせて約 616 KiB（VRAM 128、Main RAM 128、Staging・波形・Temporal・Capture・Boot ROM 各 64、文字 ROM 32、DSP 8）。ブロック RAM に入るのは DSP のプログラムと文字 ROM くらいで、残りは SDRAM に時分割で載せることになる。実機では 7〜8 本のメモリのバスが同時に動くので、待ちの時刻を合わせるのがいちばんの工事 [V]。
- 138K（ブロック RAM 約 6 Mbit、データで約 680 KiB）なら、ローカルメモリが全部ブロック RAM に入り、実機と同じに独立したバスにできる。

## 04　段階

| 段 | 内容 | 確かめ方 | 状態 |
|---|---|---|---|
| 1 | HDMI の試験の絵（`hdmi_test`）：720×480p（27 MHz、59.94 Hz）の中に 256×192 を縦横 2 倍で置く | 状態の行（PLL の引込み、画素クロック、フレームの数、画素の和） | 済み（2026-12-16。画素クロック 27,000,000 Hz、毎秒 60 フレーム。2026-12-17 にモニタに映ることも確かめた）。138K は `hdmi_test_138k` を 1280×720p（74.17 MHz）で出し、キャプチャ機に映った（2026-12-21。画素クロック 74,166,667 Hz、毎秒 60 フレーム。480p はキャプチャ機が信号を見つけなかった。DR-249、LOG-109） |
| 2 | 68000（fx68k）、Boot ROM、Main RAM、解読と DTACK・BERR、ACIA（MIDI OUT を USB シリアルへ） | BIOS をエミュレータと同じ順に進むか、バスの記録を突き合わせる | 途中（`cpu_test`。DR-231）。CPU・メモリ部は実機の PAL の式の生成物をそのまま回し、Boot ROM・文字 ROM はブロック RAM、Main RAM・Staging RAM は中の SDRAM（`common/sdram.v`。`sdram_test` で 8 MiB を 476 周して食い違い 0。LOG-88）。周辺は仮の答え（`common/io_stub.v`）。BIOS がデモのループまで進む（2026-12-16。バスエラー 0、映像の割込み毎秒 60 回、パレットの書込み 16）。板ごとの模擬で、最初の 45,844 のバスサイクルが時刻と待ちまでエミュレータと一致（`sim.py --bus`。DR-234。その先は OI-146）。エミュレータの割込みの時点を fx68k と回路に合わせ（DR-235）、300 フレームの 2,140,214 のバスサイクルが一致。RTE の読む順と IACK の DS もエミュレータを fx68k に合わせ、DS まで一致（DR-236）。映像の割込みは C16 で取らず、48 MHz の 3 段の遅れが C16 の 1 周期と同じになって合っている |
| 3 | HD63484 の HDL と映像の出力段：fc85 の絵を HDMI に出す | エミュレータの hd63484.rs と、命令ごとに VRAM と表示を突き合わせる | 途中（`fc85_hdmi`。DR-232）。描画は試験台 `common/acrtc_tb.v` でエミュレータの例 `acrtc_writes` と tick・番地・値まで一致（`test_build.py`）。表示は 1 ラインの先読みで、映像の出力段（`common/video_out.v`）はフレームごとの画面の CRC（`common/frame_crc.v`）を状態の行に出す。48 MHz に間に合う（最高 77.7 MHz、LUT4 14,777、ブロック RAM 42/46。DR-234 の後）。68000 からのアクセスの待ちは DR-158 の式（`common/acrtc_cpu.v`。2CLK の位相ごとにエミュレータの例 `acrtc_waits` と一致。DR-233）。映像の窓（パレット）の待ちと写しは DR-162 の式。板ごとの模擬で 300 フレームの CRC がエミュレータと全部一致（`sim.py --emu`。DR-234）。表示は上・基本・下画面、ウィンドウ、ズーム、カーソル、点滅、属性まで（DR-237。GAI≠0 とブロックカーソルは未）。カートリッジを載せ、SAMPLE 4 の 300 フレームの CRC とバスサイクルも模擬でエミュレータと一致（DR-237。LUT4 15,130、ブロック RAM 44/46、最高 65.2 MHz）。描画に SAMPLE 6 の CPY・SCPY・APLL を足し、描かない点の時間をエミュレータごとそろえた。SAMPLE 6 は DSP の窓に触れる 128,373 番目のバスサイクルまで模擬で一致（DR-238）。20K の組立てでは CPY・SCPY・APLL を外す（LUT4 15,059、ブロック RAM 43/46、最高 62.5 MHz）。CPY・SCPY の元の語の読出しが行の頭で間に合わずに止まることがあったが、SDRAM ではなく描画の作りが原因で、直した（DR-242）。板の上では、BIOS の内蔵デモが HDMI に映って動くことを目で確かめた（2026-12-17）。CRC の突き合わせは未（書込みの直後に USB シリアルの橋が止まる。OI-145、LOG-108）。138K は全部入りの `fc85_138k`（Main RAM はブロック RAM）を 720p に縦横 3 倍で出し、BIOS の内蔵デモがキャプチャ機に映った。状態の行のフレームの CRC は、起動から 16,400〜16,520 フレームの 121 フレームでエミュレータと全部一致（2026-12-21。バスエラー 0、遅れ 0。48 MHz に対して最高 51.0 MHz、Logic 29,820/138,240、ブロック RAM 244/340。DR-250、LOG-110） |
| 4 | Data Fabric、DSP、DOC、ADPCM、音（HDMI の音か I2S） | エミュレータと突き合わせる | 途中（20K に入らない分は 138K に回す）。TMS32010 のコア（`common/tms32010.v`）が、乱数の命令の列でエミュレータとマシンサイクルごとに一致（`test_build.py`。DR-239）。DSP 子基板（`common/dsp_port.v`）と音声クロック（`common/audio_clk.v`）を模擬に入れ、SAMPLE 6 がバスサイクル 137,752 まで時刻・待ちが一致（DR-240。20K の組立てには入れない）。Data Fabric（`common/fabric_fpga.v`）は部品ごとの模型の同期の写しで、試験台 `tests/fabric_hdl` の記録 74（519,305 スロット）でエミュレータと一致（`run.py --fpga`）。Staging RAM をブロック RAM（`common/staging_fpga.v`）に置き、port 0・3・4 をつないで、SAMPLE 6 は 8 フレームの CRC が全部一致、バスサイクル 158,059 まで一致（DR-241。20K の組立てには入れない）。VRAM をブロック RAM に置く口（`common/vram_bram.v`。138K 向け）を足し、描画の読出しが行の頭で間に合わないのを直して、SAMPLE 6 は 30 フレームの CRC とバスサイクル 716,150 が全部一致（DR-242。模擬の既定は 138K 向けの口で、`sim.py --t20k` で 20K の組立てと同じ口）。ADPCM・本体 DAC（`common/adpcm_dac.v`・`msm5205.v`）は、B 基板の音声の記録を 48 MHz の周期で流す試験台でエミュレータと一致（`tests/bports_hdl/run.py --part fpga`。188,623 スロット）し、Fabric の port 2・5 につないで模擬に入れた。SAMPLE 5（ADPCM の太鼓）は 30 フレームの CRC とバスサイクル 742,609 が一致（DR-243。20K の組立てには入れない）。Temporal 子基板（`common/temporal_fpga.v`。Temporal RAM はブロック RAM）は、Temporal の記録を流す試験台でエミュレータと一致（`tests/bports_hdl/run.py --part temporal_fpga`。Fabric のアクセス 175,514）し、Fabric の port 6・7 と、映像の出力段の VBlank・HBlank（Temporal の同期と Fabric のトリガ 1・2。次のスロットの q1 で取る）につないだ（DR-244。20K の組立てには入れない）。port 9（文字 ROM。番地の切替と 74LS373）をつなぎ、DR-241 で抜けていた port 0 の 8 bit の入替え（U47）を直した。SAMPLE 5 と試験のカートリッジは、CRC、バスサイクル、Fabric の port 0・9 のスロットと値が全部一致（DR-246）。20K の組立ては、DR-242 の描画の直しを置かずに配置と配線が通る（LUT4 15,116/20,736、ACRTC の 48 MHz に対して 62.9 MHz。DR-245）。ACRTC のデータの DMA（DWT・DMOD・DRD と DMA のピン）を足し、DMA の相手をする試験台でエミュレータと tick ごとに一致（`common/acrtc_dma_tb.v`、`test_build.py`。DR-247）。port 1 のブリッジ（`common/acrtc_bridge.v`：ABR、同期化、読出しのラッチ。同期化は取る側が縁で見る値を線の時刻から求め、判定点の一致はエミュレータと同じ擬似乱数）と B 基板の P1A をつなぎ、試験のカートリッジの DRD・DWT・DMOD（68000 が SR を読んで DMA と取り合う）で、CRC、バスサイクル、port 1 のスロットと値が全部一致（DR-248）。20K の組立ては ACRTC の DMA も置かない（DR-247 の後は配置が通らなかった。LUT4 15,121/20,736、ACRTC の 48 MHz に対して 69.0 MHz。DR-248）。DOC、port 10 は未。138K は音を HDMI に載せ（`common/hdmi_island.v`。混ぜ方はエミュレータの `mix` と同じ）、SAMPLE 11 の音はキャプチャで左右ともエミュレータと合う（2026-12-21。DR-250・DR-251）。SAMPLE 11 の画面は模擬でもフレーム 15 からエミュレータと合わない（OI-151） |

- fc85 の 1 ラインは約 63.69 µs で、480p の 2 ライン（約 63.56 µs）にほぼ等しい。fc85 の 1 ラインを 2 回ずつ出す（線を倍にする）と、小さな線の緩衝だけで HDMI に出せる。フレームの頻度の差（59.92 Hz と 59.94 Hz）は、段 3 で、画素クロックを fc85 の 2CLK から作るか、フレームを 1 枚ためるかで扱う [O]。
- 21.47727 MHz は 27 MHz の 35/44 倍にちょうど等しい（どちらも NTSC の色副搬送波から決まる）。
- 138K では HDMI を 720p で出す（DR-249）。fc85 の画面は縦横 3 倍（768×576）で置ける。480p の線を倍にする作りは使えないので、線の緩衝とフレームの頻度の差の扱いは、138K の段 3 で決める [O]。
- 138K の段 3 では、20K と同じ画面の緩衝（`common/video_fb.v`）を 720p の画素クロックで読む。フレームの頻度の差（59.92 Hz と 59.94 Hz）は、20K と同じく、約 50 秒に 1 回、同じフレームを 2 回出して吸収する [P]（DR-250）。音は HDMI に載せる（`common/hdmi_island.v`）。
- 138K のコア基板の DDR3（1 GiB、32 bit、DDR3-800）は、2 台目のローカルメモリの置き場の候補 [P]。`ddr3_test_138k` が Gowin の DDR3 の IP（1:4、利用者の側は 100 MHz で 256 bit）で、全体に番地を埋め込んだ値を書いて読み返すのを繰り返す。28 周で食い違い 0（2026-12-21）。1 GiB を書くのに 0.376 秒、読むのに 0.367 秒（約 2.9 GB/s）。較正は 0.70 秒（DR-252、LOG-112）。状態の行は D（較正など）、N（周）、E（食い違ったバースト）、M（食い違った DQ の線）、A（最初の番地）、W・R（周ごとのサイクル数）、T（較正までのサイクル数）、L・Q・O（1 回ずつの待ち時間）。
- DDR3 の 1 回ずつの待ち時間（出そうとしてから値が届くまで。リフレッシュに重なった回も含む）：ばらばらの番地を読むと最小 260 ns・平均 320 ns・最悪 550 ns、書いた直後に同じ番地を読むと最小 320 ns・平均 360 ns・最悪 670 ns。480 ns を超えたのは 0.78 %（21 周、137 万回。2026-12-21）。68000 の 0 待ちの読出し（番地が出てから値を取るまで約 375 ns）には平均でもほぼ間に合わないので、DDR3 に出す記憶の時刻の守り方を決める（OI-153、LOG-113）[V]。
- 2 台を入れるときは、2 台とも Main RAM と Staging RAM を DDR3 に置き、1 台ごとに 16 KiB・2 組・先読みのキャッシュを置いて、読出しが外れたらその 1 台の時計を全部止めて待つ [P]。止めた分は取り戻さず（1 台が実時間より少し遅れる）、映像はフレームの重ね、音は止めない側の 48 kHz で吸う。エミュレータの記録で見積ると、止める時間は最長の待ちでも 0.015 % 以下（`ddr3_cache.py`。DR-253）。
- 1 台を DDR3 に載せた版は `fc85_ddr3_138k`（top は `tang138k/fc85_ddr3_138k.v`）。キャッシュは記憶ごと（Main RAM 16 KiB、Staging RAM 8 KiB。`common/xmem.v`・`xcache.v`）、DDR3 のつなぎは `tang138k/xm_ddr3.v`（DR-254）。模擬は `py hardware/fpga/sim.py <フレーム> --xm`（外の記憶を乱数の待ちの模型 `sim/xm_model.v` に置く）。状態の行の後ろに X（入れた行）、Y（止めた周期）、Z（DDR3 のつなぎの状態）、V（xmem.v の観察）。板では BIOS の 720 フレームの CRC がエミュレータと全部一致した（2026-12-21。48 MHz の側の最高 50.0 MHz、Logic 40,311、ブロック RAM 191/340。LOG-115）[P]。
- Dock の SDRAM の口（16 bit 幅の SDR SDRAM の子基板。ピンは `tang138k/sdram.cst`）は、`sdram_test_138k`（`tang138k/sdram16_test.v`。状態の行の欄はファイルの頭）で確かめる。挿した子基板は 32 MiB（列 9 bit、行 13 bit、4 バンク）で、50 MHz・CL 2 なら READ から 2.5 周期の立下りで値を取れ、32 MiB の書込みと読み返しを 26 回して食い違い 0（2026-12-21。LOG-116）。DDR3 より待ちがずっと短いので、2 台目の記憶の置き場の候補になる [O]。今は外してある（書込み器が見えなくなったときに外した。原因かは分からない [V]。LOG-123）。
- 2 台の版は `fc85_twin_138k`（top は `tang138k/fc85_twin_138k.v`、2 台は `common/fc85_twin.v`）。2 台とも Main RAM と Staging RAM を DDR3 に置き、DDR3 のつなぎ（`xm_ddr3.v` の N＝2）を分け合う。Boot ROM と文字 ROM は 2 台で 1 つ（`common/rom_share.v`。Gowin で組むときは 2 口のブロック RAM を直に置く形に書き換える）。画面は 720p に縦横 2 倍で左右に並べ（左が 1 台目）、音は足して端で止める。状態の行は 1 台目のフレームの終わりごとに、大文字が 1 台目、小文字が 2 台目、最後に Z。板では BIOS の 1,804 フレームで 2 台ともフレームの CRC がエミュレータと一致した（2026-12-22。48 MHz を 19.6 ns で制約して 48 MHz の側 49.8 MHz、Logic 78,116、ブロック RAM 328/340。DR-255、LOG-117）[P]。状態の行の D・d は、台ごとの、本体 DAC の値の列の、終わったブロック（256 拍）の数と、最後のブロックの検査値（DR-258）。
- 2 台で 1 つの曲を鳴らすには、SAMPLE 13（`sdk/samples/duet`）の 2 つの像を `--cart` と `--cart-b` で差す。1 台目が曲を進め、MIDI で 2 台目を鳴らす。模擬では 24 フレームの画面と音が 2 台ともエミュレータと一致し、組立ても通った（DDR3 の側 107.2 MHz、48 MHz の側 51.4 MHz、1 台の時計 49.4・50.2 MHz、Logic 78,926、ブロック RAM 336/340）。板では 1,802 フレーム（約 30 秒）で、2 台とも画面と音の検査値がエミュレータと一致し、1 台目が送った MIDI の数と和が、2 台目の受けた数と和と一致した（2026-12-22）[P]。耳ではまだ聴いていない [V]（DR-258、DR-260、LOG-119、LOG-122）。
- この版には、PCIe の例も CompositeSim も一緒には入らない（ブロック RAM の残りは 4 個。LOG-121）。コンポジットの効果は PC の GPU で掛ける [P]（DR-259）。PCIe は、例の緩衝を除いて PC へ送るだけの小さな回路にすれば入る見込み [V]。例だけを入れた板では、USB4 の拡張箱を通して第 2 世代・2 レーンでつながり、537 MB/s で 45 秒送れた（2026-12-22。2 台分の画面は約 12 MB/s）。Windows のドライバと試験のプログラムは `hardware/fpga/pcie_win`（DR-261、LOG-124）。
- PCIe でつながったまま FPGA を書き換えない。リンクが戻らなくなり、板の電源の入れ直しが要る（LOG-124）。PCIe を含む像は、時刻の条件を満たしているものだけを入れる。
- ACIA（MIDI）は `common/acia.v`（HD6850）。エミュレータと同じ時刻で動くように、送受信の部を 10 周期遅れた縁で進め、割込みは先読みする。2 台は互いにつなぐ（1 台目の OUT を 2 台目の IN に、2 台目の OUT を 1 台目の IN に）。状態の行の M・m は、台ごとの送った数と和、受けた数と和。板では試験のカートリッジ（`sim/miditest.s`）の 1,802 フレームで、2 台の送った数と和・受けた数と和がどの行でも一致した（2026-12-22）[P]。2 台の時計は別々に止まるので、相手の byte を受ける時刻は 1 縁ずれることがあり、2 台の画面は同じにならない。1 台の設計の MIDI の線は、板の端子に出していない [O]（DR-256、LOG-118）。
