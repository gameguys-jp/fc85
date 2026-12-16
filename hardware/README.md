# hardware

本機の実物の設計データ（回路図、基板、FPGA の HDL と制約、機構）を置く。

- ライセンス：CERN Open Hardware Licence Version 2 – Permissive（SPDX：CERN-OHL-P-2.0）。本文はこのフォルダの [LICENSE](LICENSE)（CERN が公開している原文のまま）。リポジトリのほかの部分（ソフトウェアと文書）は MIT（ルートの `LICENSE`）。DR-045。
- 著作権表示：Copyright (c) 2026 gameguys-jp。自作のファイルには `SPDX-License-Identifier: CERN-OHL-P-2.0` を書ける所に書く。
- `pcb/`：実物の基板。基板ごとにフォルダを分ける（`a`、`b`、`dsp`、`doc`）。v1（実チップ版、最終試作機の写し）の目的・合格の条件・手順は [docs/impl/pcb.md](../docs/impl/pcb.md)（DR-146、DR-147）。
- `fpga/`：FPGA 版の HDL と制約。組むのは `py hardware/fpga/build.py <設計> [--load|--flash]`。目的と段階は [docs/impl/fpga.md](../docs/impl/fpga.md)（DR-230）。GPL の外部のコア（fx68k など）は `../third_party/` に元のライセンスのまま置く。
- KiCad 10 で描く。KiCad のファイル（`*.kicad_sch`、`*.kicad_pcb`、`*.kicad_pro`、ライブラリ）は KiCad か、KiCad の API を通す道具で変え、文字列として手で直さない。
