# A 基板の映像の部の HDL の模型

最終試作機の A 基板の映像の部（`docs/spec/video.md`）のうち、VRAM の側（§03：VTM、番地のラッチ、HM4864A-12×16、描画の読出しの緩衝器）と出力の段（§05〜§08：表示のラッチ、画素のシフトレジスタと横のズーム、パレット、カーソル・点滅、ブランキング、RGB、同期、ラスタの番号と映像の割込み、パレットの書込みと写し、映像の窓）を、部品ごとの Verilog（Verilog-2005）でつないだ独立の模型。エミュレータ（`emulator/crates/board/src/video.rs` と `emulator/crates/chips/src/hd63484.rs`）の ACRTC のメモリサイクルと 2CLK ごとの出力段の状態、映像の窓のバスサイクルの記録と突き合わせる（DR-167）。ACRTC のブリッジ（§04。ABR・ADC と緩衝器、CPU の ACRTC のアクセスと port 1 の DMA）は、まだ入れていない。今は検証のためのもので、FPGA の HDL（`hardware/`）ではない。ライセンスはルートの `LICENSE`（MIT）。

| ファイル | 中身 |
|---|---|
| `video_pal.v` | 映像の部の PAL の module（VTM、ABR、ADC、VLD、FAD、VIQ、VSY、VPC、VDC、VPR、VRD）。`tools/video/pal/video.pal` から生成する（`py tools/video/video_logic.py --verilog`。手で直さない。古くないかは `--check` と `tools/video` の試験）。ABR・ADC はまだ使わない |
| `video.v` | VRAM の側と出力の段のつなぎ方（module `video`）。部品は video.md §02・§11 の表のとおり。TTL とメモリは `../hostbus_hdl/ttl.v` |
| `tb_video.v` | 記録を読み、ACRTC と 68000 の代わりをして回し、出てきたものを比べる試験台。決めごとは頭の注 |
| `run.py` | 記録を作り、組み、回す。シミュレータの探し方は `../hostbus_hdl/run.py` を使う。`test_video_hdl.py` はその試験（シミュレータがなければ飛ばす。PAL の式をわざと変えると食い違うことも確かめる） |

## 回し方

```
py tests/video_hdl/run.py            # 記録 4（起動、ゲーム、乱数の画面 2 通り。どれも 3 フレーム）
py tests/video_hdl/run.py --quick    # 記録の長さを 4 分の 1 にする
py tests/video_hdl/run.py --yosys    # Yosys でも読む（PAL の検査、つなぎ方のピンの検査）
py tests/video_hdl/run.py --seed 7   # 68000 のストローブの遅れの乱数を変える
py tests/video_hdl/run.py --as-late  # AS の戻りを次の S0 の縁より遅らせるものも混ぜる（パレットの書込みの待ちが食い違いうる）
```

- 要るもの：cargo と、Icarus Verilog（`iverilog`・`vvp`）。PATH になければ、Windows では WSL の中のもの（`wsl -d <名前>`。名前は環境変数 `FC85_WSL_DISTRO`、既定は `Ubuntu`）。Yosys は任意。
- 記録は `emulator/target/video-hdl/` に書く（試験 `video_trace` を環境変数 `FC85_VIDEO_TRACE` を付けて回す。形式は `video_trace.rs` の頭の注）。筋書きごとに、ACRTC のメモリサイクルと 2CLK ごとの色・状態（`.vid`）、映像の窓のバスサイクル（`.cpu`）、初めと終わりの VRAM（`.vram0.hex`・`.vram.hex`）。リポジトリには入れない。起動とゲームの記録は、Boot ROM とサンプルを組んでいなければ作らない。
- 乱数の画面は、VRAM を乱数で埋め、案B の画面にウィンドウを足して動かし、表示の設定（横のズーム、HSD、カーソル、点滅、単一・インタリーブのアクセスと ACP、DSK・CSK、ウィンドウの表示とブランク）、描画（CLR と SCLR）、映像の窓のアクセス（パレットの語とバイトの書込み、DIRECT、VIDEO_IRQ・LINE_CMP・LINE の書込み、VIDEO_IRQ・LINE の読出し、バスエラーになるアクセス）を混ぜる。
- 試験台は食い違いを 10 件まで出し（10 件を越えたらそこで終える）、最後に `RESULT PASS` か `RESULT FAIL` を出す。
- かかる時間（WSL の Icarus、4 本を並べて回す）：全部で 1 分半ほど（3 フレームの記録 1 本はメモリサイクル 13 万、画素 25 万）、`--quick` で 1 分ほど（どちらも cargo と組立てを含む）。

## 模型の決めごと

- 遅れは、回路がそれに頼るところ（74S74 の CLK→Q。DCK・AV・HS1 を 3 ns）だけを入れ、ほかの部品は 0 にした。DCK で動く部品が、同じ 21.47727 MHz の縁で変わる VTM の出力を落ち着いた値で見るため。時間の予算は video.md §09 で別に確かめる。
- ACRTC はエミュレータのメモリサイクルの記録からピンを出す。メモリサイクルの頭 φ0 の 30 ns 後に MCYC・AS・DRAW・MRD、60 ns 後に番地（前の描画の読出しの 74S244 が φ1 で戻った後。重なりは video.md §12 の [V]）、φ4 の 30 ns 後に MCYC・AS を戻し、描画のデータを出すか MAD を離す。HSYNC・VSYNC・DISP・CUD は、エミュレータが変える 2CLK の立上りの 1 ps 後に出す（HS1 の取り方を、エミュレータの `hsync_request` と同じにするため）。
- ACRTC の表示が止まっている間（STR＝0）は、HSYNC と VSYNC を Low とし [P]、メモリサイクルの位相（MCYC）を表示の動き始めに合わせる（実の ACRTC は MCYC を止めない。エミュレータは止まっている間の位相を持たない）。
- エミュレータの描画のサイクルは、空いた 2CLK が 2 つ続くところで行うので、表示のサイクルと半分ずれうる。記録では、済んだ 2CLK を前半とする組（どれも空いている）に置く。描画の読出しの値は記録にないので、影の VRAM（初めの VRAM に描画の書込みを足したもの）と比べる。
- 画素は、ドット d の色を、ドット d＋2 の 2CLK の立上り＋2τ の後の RGB と比べる。エミュレータは画素をその 2CLK の時刻の縁の後のパレットで見るので [P]、表のパレットの番地か WE が切り替わっている間（DIRECT の書込みと写し）にかかる画素は比べない。
- 2CLK ごとの LINE・VBlank・HBlank は、次の立上りの 1 ns 前に比べる。VBL・HBL の保留は、エミュレータのその 2CLK の値か 1 つ前の値と同じであればよい。エミュレータは VIDEO_IRQ・LINE_CMP の書込みを S0 のころ（スロットに丸めた時刻）に効かせ、回路は DS の間の 16 MHz の縁で取るので、その前後と RESET の間は比べない。乱数の画面は、HBlank か VBlank の立上りの近くではそれらを書かない。
- VIDEO_IRQ・LINE の読出しは、エミュレータが S0 のころに読み、回路は S7 で取るので、S0 の 300 ns 前から後に変わったビットは違ってよい。
- レジスタ（0x20–0x27）の書込みの DTACK は入出力の部の WQ（`../hostbus_hdl/input.v`）なので、試験台が 1 ウェイトで出す。窓の選択（74LS138 の出力 7）は AS と番地から作る。
- HM4864 と Am27LS03 の電源投入の中身は、エミュレータに合わせる（VRAM は記録の初めの VRAM、パレットは色 0。Am27LS03 は反転して持つので、裏は 0、表は F）。HM4864 の番地の確かめは 1 個（D0）だけで、tRAS・tRP・tRAH・tASC と 128 行の 2 ms を見る。
- 同期（CSYNC・BFP・PCP）は、DCK ごとに video.md §06 の規則（HSYNC の終わりからのドットの数）と比べる。
- 試験台の task のうち、いくつもの流れから呼ぶもの（`wait_until`、`fail`）は automatic にする。Icarus は task の呼出しを別の流れにするので、静的な引数だと、同じ時刻に呼んだ別の流れの値で上書きされる（`../hostbus_hdl/tb_hostbus.v` も同じに直した）。

## 突き合わせで分かったこと

- 回路の側の食い違いは、まだない（DR-167）。食い違ったのは記録と試験台の側だけだった：
  - エミュレータは表示が止まっている間のメモリサイクルの位相を持たないので、表示の動き始めで半周期ずれ、試験台の VTM が 1 サイクルの間、短い RAS（46.6 ns）を出した。止まっている間の位相を動き始めに合わせて記録するようにした。
  - バスエラーで終わるバイトのパレットの書込みを、記録に 1 バイトのまま書いていた（68000 は両方のレーンに出す）。
  - 試験台の `wait_until` が静的な task で、同じ時刻に別の流れが呼ぶと、早く目覚めた。
