# PCI Express の Windows のドライバ（試験用）

138K の板を PCI Express で Windows の PC につなぎ、FPGA から PC へ送る速さと中身を確かめるための、小さな KMDF のドライバと試験のプログラムです（DR-261、LOG-124）。製品に入れる形ではありません。

- ライセンスは MIT（このフォルダのファイルの頭の SPDX）。自作で、Gowin の Linux のドライバ（GPL）のコードは使っていません。
- 相手は、Gowin の PCI Express の IP に付く DMA の例（ID は 22C2:1100）です。例のソースと組んだ像は、リポジトリに入れていません。

## 組み方

- Visual Studio 2022 の C++ と、Windows SDK 10.0.26100、NuGet の `Microsoft.Windows.WDK.x64`（展開したフォルダの中の `c` を `-wdk` か環境変数 `FC85_WDK` で渡す）。
- `build.ps1 -wdk <c のフォルダ>`：`build\pkg` に `fc85pci.sys`・`.inf`・`fc85pci_test.exe` を作る。
- `sign.ps1 -wdk <c のフォルダ>`：自分で作った試験の証明書（この PC の利用者の証明書の置き場に作る。秘密鍵は取り出せない）で署名し、`.cat` を作る。公開の証明書は `build\fc85_test.cer`。

## 入れ方と、守りが弱くなる所

入れる PC で、管理者として次をします。

1. 試験の署名を許す（`bcdedit /set testsigning on` の後に再起動）。Secure Boot を切ってある必要がある。
2. `fc85_test.cer` を、信頼されたルートと信頼された発行元に入れる。
3. `pnputil /add-driver fc85pci.inf /install`。

**この間、その PC は、試験の証明書で署名したカーネルのドライバを何でも受け入れます。** 入れたことのある証明書の秘密鍵を持つ人は、その PC にドライバを入れられます。ドライバの口は管理者とシステムだけが開けますが、FPGA は PC の記憶のどこにでも書けます（DMA の保護が効いていない PC の場合）。

戻すには、`pnputil /delete-driver <oem の番号>.inf /uninstall`、2 つの置き場から証明書を消す、`bcdedit /set testsigning off` と再起動。

## 試験のプログラム

管理者で動かします。`<bar>` は 0。

| 命令 | 内容 |
|---|---|
| `info` | リンクの速さと幅、BAR の大きさ |
| `config` | 設定の空間の頭 256 byte |
| `dump <bar> <n>` | BAR の頭 n 語 |
| `ram <bar>` | 256 語を書いて読み返し、元に戻す |
| `time <bar> <回数>` | レジスタの読出し 1 回の時間 |
| `wdma <bar> <n>` | FPGA に n 語を PC の緩衝へ書かせて見る |
| `loop <bar> <n>` | FPGA が PC の緩衝を n 語読み、反転して 2 MB 先に書く。中身を確かめる |
| `bench <bar> <n> <ms>` | n 語ずつ、ms の間書かせて速さを測る（中身を確かめるのは最後の塊だけ） |