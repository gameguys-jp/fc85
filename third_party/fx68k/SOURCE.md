# fx68k（外部のコード）

68000 のサイクル単位の FPGA の実装。FPGA 版（`hardware/fpga/`）の 68000 に使う。

- 出どころ：https://github.com/ijor/fx68k
- 取り込んだコミット：0602ee4627b10f301298f2673d826cdd6baa9327（2021-02-16）
- ライセンス：GPL-3.0 以降（`LICENSE`、各 .sv の冒頭の表示）。組み込んだビットストリームを配るときは GPL に従う（DR-045）
- 取り込んだファイル：`fx68k.sv`、`fx68kAlu.sv`、`uaddrPla.sv`、`microrom.mem`、`nanorom.mem`、`LICENSE`。説明の `README.md` と `fx68k.txt` は入れていない（内容は上の出どころにある）。改行は LF にそろえた（`.gitattributes`）

## 組むときの直し

ここのファイルは元のまま置き、`hardware/fpga/build.py` が組む前に写しを直す（`PATCHES`）。

1. `fx68k.sv` の `initial` の中の `regs68L[i] <= '0;`・`regs68H[i] <= '0;` を `=` にする。Yosys の slang の読込みは、初期化の中の非ブロッキングの代入を受け付けない。値は同じ（電源投入でレジスタを 0 にする）。
2. `fx68kAlu.sv` の行の解読（`always_comb` の `'he` の枝）の局所の変数 `stype` を、式に置き換える。ほかの枝で値が決まらないので、合成で組合せのループになる。
3. `fx68kAlu.sv` の `ccrTable` の `always_comb` の頭で、`ccrMask` に `CUNUSED`（決めない値）を入れる。`unique case` の枝に当たらない組合せで値が決まらないので、Gowin の合成はラッチにして、時間の解析が通らない（Yosys は決めない値として扱う。DR-250）。当たる組合せの値は変わらない。
