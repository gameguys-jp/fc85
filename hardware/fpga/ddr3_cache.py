"""2 台目の fc85 の記憶を DDR3 に置くときの、キャッシュと、1 台を止めて待つ時間の見積り（DR-253、OI-153）。

エミュレータの 68000 のバスサイクルと Data Fabric のスロットの記録（emulator/crates/board/tests/hostbus_trace.rs）
を読み、DDR3 に置く記憶への読出しをキャッシュに通して、外れたときに 1 台を止める時間を数える。リポジトリの根で：

  記録を取る（PowerShell の例。BIOS で起動して 60 フレーム。カートリッジは絶対の道で、なければ BIOS のデモ）
    $env:FC85_HOSTBUS_TRACE = '<フォルダ>'; $env:FC85_HOSTBUS_BIOS_FRAMES = '60'
    $env:FC85_HOSTBUS_BIOS_CART = '<ROM の絶対の道>'
    cargo test --release --manifest-path emulator/Cargo.toml -p fc85-board --test hostbus_trace
  見積る（Python の標準ライブラリだけ）
    py hardware/fpga/ddr3_cache.py <フォルダ>/bios.trace [...]

模型：
- DDR3 に置くのは Main RAM（$100000-$11FFFF）と Staging RAM（68000 の $120000-$12FFFF と Fabric の port 0）。
  カートリッジ（$400000-）も置いたときの値も出す。ROM（Boot・文字）、VRAM、窓は FPGA の中に残すので数えない。
- 1 台に 1 つのキャッシュ（行は DDR3 の 1 バースト＝32 B、組ごとに LRU）。書込みは DDR3 にそのまま流し
  （止めない）、キャッシュにあれば直す（書込みでは行を取り込まない）。
- 読出しが外れたら、DDR3 から行を読み、次の行も読む（先読み。同じ時に届くとみなす）。
- 外れたら、その 1 台の時計を全部止めて待つ。止める時間は 2 つの形で数える。
  すぐ止める：外れた時点で止め、待ち L に時計をまたぐ分 OV を足した時間だけ止める（DR-253 の形）。
  重ねる：値を取るまでの余裕 A を使い、L＋OV が A を超えた分だけ止める。A は、68000 は番地が出てから値を
  取るまでの 375 ns に待ちのクロック数×125 ns を足したもの、Fabric はスロットの中の 200 ns。
- L は板で測った平均（330 ns）と最長（580 ns）で数える（LOG-113、LOG-114）。
- 止めた分は取り戻さない（1 台が実時間より遅れる）。1 フレーム（約 16.69 ms）に止めた時間の最大も出す。
"""
import os
import sys
from collections import OrderedDict

OV = 40                     # ns。DDR3 の IP の時計（100 MHz）への受け渡しと戻し
L_TYP, L_WORST = 330, 580   # ns
FRAME = 1e9 / 59.92         # ns
BASE = {"M": 0, "S": 0x1000, "C": 0x2000}   # 行の番号を 1 つの空間に並べる（番地の下位で組を選ぶ）
ROWS = [(0, 1, False), (4, 2, True), (16, 2, False), (16, 2, True), (32, 2, True)]


def load(path):
    """(時刻 ns, Fabric か, 記憶, 行の番号, 読出しか, 余裕 ns) の列を時刻の順にし、終わりの時刻と返す。"""
    acc = []
    t_end = 0
    with open(path, encoding="ascii") as f:
        for ln in f:
            if ln[0] != "C":
                continue
            p = ln.split()
            t = int(p[1]) * 125
            t_end = t
            if p[6] != "D":
                continue
            addr = int(p[2], 16)
            if 0x100000 <= addr < 0x120000:
                reg, off = "M", addr - 0x100000
            elif 0x120000 <= addr < 0x130000:
                reg, off = "S", addr - 0x120000
            elif addr >= 0x400000:
                reg, off = "C", addr - 0x400000
            else:
                continue
            acc.append((t, False, reg, BASE[reg] + (off >> 5), p[5] == "1", 375 + 125 * int(p[7])))
    fab = path[:-len(".trace")] + ".fab"
    if os.path.isfile(fab):
        with open(fab, encoding="ascii") as f:
            for ln in f:
                p = ln.split()
                if len(p) < 5 or p[0] != "F" or p[2] != "0":
                    continue
                acc.append((int(p[1]) * 250, True, "S", BASE["S"] + (int(p[4], 16) >> 5), p[3] == "1", 200))
    acc.sort(key=lambda a: a[0])
    return acc, t_end


def sim(acc, size_kib, ways, pf, regions):
    """外れの数、止める時間の和（すぐ止める形の平均・最長の待ち、重ねる形の最長の待ち）、1 フレームの最大（ns）。"""
    sets = max(1, size_kib * 1024 // 32 // ways)
    cache = [OrderedDict() for _ in range(sets)]
    miss = now_t = now_w = ovl_w = 0
    frame = {}

    def has(line):
        s = cache[line % sets]
        if line in s:
            s.move_to_end(line)
            return True
        return False

    def fill(line):
        s = cache[line % sets]
        s[line] = True
        if len(s) > ways:
            s.popitem(last=False)

    for t, _fab, reg, line, rd, avail in acc:
        if reg not in regions:
            continue
        if not rd:
            if size_kib:
                has(line)
            continue
        if size_kib and has(line):
            continue
        miss += 1
        now_t += L_TYP + OV
        now_w += L_WORST + OV
        ovl_w += max(0, L_WORST + OV - avail)
        k = int(t // FRAME)
        frame[k] = frame.get(k, 0) + L_WORST + OV
        if size_kib:
            fill(line)
            if pf and not has(line + 1):
                fill(line + 1)
    return miss, now_t, now_w, ovl_w, max(frame.values(), default=0)


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    for path in sys.argv[1:]:
        acc, t_end = load(path)
        sec = t_end / 1e9
        cnt = {}
        for _t, fab, reg, _l, rd, _a in acc:
            k = ("Fabric の" if fab else "") + {"M": "Main", "S": "Staging", "C": "カートリッジ"}[reg] + \
                ("読" if rd else "書")
            cnt[k] = cnt.get(k, 0) + 1
        print(f"== {path}：{sec:.3f} 秒。1 秒あたり " +
              "、".join(f"{k} {v / sec / 1e6:.3f}M" for k, v in sorted(cnt.items())))
        print("  止める時間の割合：すぐ止める（平均の待ち／最長の待ち）、重ねる（最長の待ち）。1 フレームの最大は"
              "すぐ止める・最長の待ち")
        for regions, label in (("MS", "Main・Staging"), ("MSC", "＋カートリッジ")):
            for size, ways, pf in ROWS:
                miss, now_t, now_w, ovl_w, fmax = sim(acc, size, ways, pf, regions)
                cache = f"{size:2} KiB {ways} 組{'・先読み' if pf else '　　　　'}" if size else "なし　　　　　　　"
                print(f"  {label:　<7} {cache}：外れ {miss / sec / 1e3:7.1f}k/秒  "
                      f"すぐ {100 * now_t / t_end:6.3f}%／{100 * now_w / t_end:6.3f}%  "
                      f"重ねる {100 * ovl_w / t_end:6.3f}%  1 フレーム {fmax / 1e3:8.1f} µs")
        sys.stdout.flush()


if __name__ == "__main__":
    main()
