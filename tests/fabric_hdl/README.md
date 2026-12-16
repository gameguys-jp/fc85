# Data Fabric の HDL の模型

最終試作機の Data Fabric（`docs/spec/fabric.md`）を、部品ごとの Verilog（Verilog-2005）でつないだ独立の模型。エミュレータの動作の模型（`emulator/crates/board/src/fabric.rs`）とスロットごとに突き合わせる（仕様書 §12 の段階 5「HDL の独立の模型」）。今は検証のためのもので、FPGA の HDL（`hardware/`）ではない。ライセンスはルートの `LICENSE`（MIT）。

| ファイル | 中身 |
|---|---|
| `fabric_pal.v` | PAL と PROM の module。`tools/fabric/pal/*.pal` と `fabric_logic.py` から生成する（`py tools/fabric/fabric_logic.py --verilog`。手で直さない） |
| `ttl.v` | TTL・RAM・FIFO の動作の模型（型番ごとに 1 つ。67401 を含む）。`../hostbus_hdl/ttl.v` を土台にして後から読み、Fabric だけの部品と、土台と同じ型番で許可（ce）の口のある版（名前の末尾 `_ce`）を置く。B 基板の最上位で両方を 1 つの設計に読むため、同じ名前の module は持たない |
| `fabric.v` | つなぎ方（module `fabric`）。範囲は門の模型（`fabric_gate`）と同じ |
| `tb_fabric.v` | 記録を読んで入力を与え、出力を比べる試験台。記録の形式は頭の注 |
| `tb_67401.v` | 67401 だけの試験台 |
| `run.py` | 記録を作り、組み、回す。`test_fabric_hdl.py` はその試験（シミュレータがなければ飛ばす） |

## 回し方

```
py tests/fabric_hdl/run.py            # 記録 74（筋書き、DOC 子基板、延びたアクセス 8、擬似乱数 64）
py tests/fabric_hdl/run.py --quick    # 擬似乱数を 4 つにする
py tests/fabric_hdl/run.py --yosys    # Yosys でも読む（PAL の検査、つなぎ方のピンの検査）
py tests/fabric_hdl/run.py --fpga     # FPGA 版（hardware/fpga/common/fabric_fpga.v）を包み fpga_wrap.v で回す（DR-241）
```

- 要るもの：cargo と、Icarus Verilog（`iverilog`・`vvp`）。PATH になければ、Windows では WSL の中のもの（`wsl -d <名前>`。名前は環境変数 `FC85_WSL_DISTRO`、既定は `Ubuntu`）。Yosys は任意。
- 記録は `emulator/target/fabric-hdl/` に書く（試験 `fabric_lockstep` を環境変数 `FC85_FABRIC_TRACE` を付けて回す）。リポジトリには入れない。
- 試験台は最初の食い違いで、スロットの番号、信号の名前、HDL の値と記録の値を出して止まる。

## 模型の決めごと

- 時刻は 16 MHz の縁だけ。遅れは扱わない（時間の予算は fabric.md §03）。SCLK・MCLK・LCLK とそれをゲートしたクロックで動く部品は、16 MHz の立上りに「この縁でクロックが立つ」の許可を与えて動かす。CPU の書込みの信号で変わる部品は、その信号の立上りで動かす。ただし B ファイル（74LS670）は信号が Low の間に入力に従うので、その /GW（WBFN）の立下りだけを 21 ns 遅らせ、解読と通り抜けの遅れを表す（`fabric.v` の注、DR-150）。
- ポートの向こう（P1A・P2A、STB の先、FIFO、ACRTC、DOC）は試験台が受け持つ（門の模型と同じ境目）。P1A・P2A の答えの登録と預かりと打切り（ABQ）は、門の模型と同じ手順を試験台に書いた。67401 は `ttl.v` にあり、`tb_67401.v` で確かめる。
- 68000 は fabric.md §07 の縁で動かす。ストローブが早く見えるかは記録のとおり、戻りは F＋4 と F＋5 の縁の間に決めた（記録の「戻り」は使わない）。
- つなぎのゲート（BUSY、USEL、OKS、HOLD など）は、DR-182 で門の包み（U40–U44、U62–U63、U68、U69–U72）に割り当て、門の模型の部品でつないだ。`-DSYNTHESIS`（Yosys、回路図の道具）では、許可の代わりに実物のクロックの線（U39 の分配と、PS・PD・U7–U8 のゲートした LCLK の U72）をクロックのピンにつなぐ（`fabric.v` の `FCK_*`）。シミュレーションは今までどおり 16 MHz と許可で動く。
- IRQ は開放コレクタ（U69）の出力 `irq3n` で、引上げは試験台が持つ。
- 電源投入時の値は `fabric.v` の頭の注。

## 突き合わせで分かったこと

- B ファイル（74LS670）の語は、書込みの信号（/GW）が Low の間に入力に従う。fabric.md §03・§07 とエミュレータは「書込みの信号の終わりで変わる」としていたので、動作中に STEP を書き換えると、ストローブの間の SrcStep・DstStep の番地が食い違った（OI-110）。DR-150 で、fabric.md・エミュレータ・門の模型を部品に合わせた（取込みのスロット c の頭から新しい値）。
- STATUS の読出しの U9–U10 は、fabric.md §09 の 74LS240 では CPU が反転した値を読む。74LS244 にした（DR-148）。
