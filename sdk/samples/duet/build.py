#!/usr/bin/env python3
"""2 台を MIDI でつないで鳴らすサンプル SAMPLE 13 を組む（DR-258）。

    py sdk/samples/duet/build.py    → sdk/samples/duet/build/duet-lead.bin と duet-follow.bin（$400000 から）

1. model.py の表から、DSP のプログラムが INCLUDE する build/tables.inc を書く。
2. protocol.inc（68000 と DSP の約束）を C の見出し build/protocol.h に写す。
3. synth.dsp を dspasm で C の配列 build/synth_dsp.h にし、リスト build/synth.lst を書く。
4. main.c を、DUET_LEAD＝1（曲を進めて送る側）と 0（受けて鳴らす側）で 2 回、68000 の GCC で組む。

1〜3 は GCC がなくても書く。GCC がなければ、そう言って 2 を返す。
"""

import argparse
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, "..", "..", ".."))
BUILD = os.path.join(HERE, "build")
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(ROOT, "sdk", "tools"))
sys.path.insert(0, os.path.join(ROOT, "sdk", "dspasm"))

import dspasm  # noqa: E402
import m68kgcc  # noqa: E402
import model  # noqa: E402

NO_TOOLCHAIN = 2
EQU = re.compile(r"^(\w+)\s+EQU\s+(\$[0-9A-Fa-f]+|\d+)\s*(?:;\s*(.*))?$")
IMAGES = (("duet-lead.bin", 1), ("duet-follow.bin", 0))


def shown(path):
    try:
        return os.path.relpath(path, ROOT)
    except ValueError:          # Windows で別のドライブ
        return os.path.basename(path)


def write(path, text):
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)


def protocol():
    """protocol.inc の EQU を (名前, 値, 注) の列にする。"""
    out = []
    with open(os.path.join(HERE, "protocol.inc"), encoding="utf-8") as f:
        for line in f:
            m = EQU.match(line.strip())
            if m:
                v = m.group(2)
                out.append((m.group(1), int(v[1:], 16) if v.startswith("$") else int(v), m.group(3) or ""))
    return out


def protocol_h():
    lines = ["/* protocol.h：build.py が protocol.inc から作る。手で直さない */",
             "#ifndef SAMPLE13_PROTOCOL_H", "#define SAMPLE13_PROTOCOL_H", ""]
    for name, v, note in protocol():
        text = f"0x{v:04X}U" if v > 9 else f"{v}U"
        lines.append(f"#define {name:<15} {text}" + (f"  /* {note} */" if note else ""))
    return "\n".join(lines + ["", "#endif", ""])


def tables_inc():
    consts = {n: v for n, v, _ in protocol()}
    assert consts["VOL_SCALE"] == model.VOL_SCALE and consts["WAVES"] == len(model.WAVES)
    lines = ["; tables.inc：build.py が model.py の表から作る。手で直さない"]
    blocks = [("TAB_NOTE", model.TAB_NOTE)] + [(f"TAB_WAVE+{256 * k}", w) for k, w in enumerate(model.WAVES)]
    for where, table in blocks:
        lines.append(f"        ORG     {where}")
        for i in range(0, len(table), 16):
            lines.append("        DATA    " + ",".join(str(v & 0xFFFF) for v in table[i:i + 16]))
    return "\n".join(lines) + "\n"


def dsp_program(build_dir):
    """DSP のプログラムを組み、C の見出しとリストを書く。dspasm の戻り値を返す。"""
    write(os.path.join(build_dir, "tables.inc"), tables_inc())
    write(os.path.join(build_dir, "protocol.h"), protocol_h())
    return dspasm.main([os.path.join(HERE, "synth.dsp"), "-o", os.path.join(build_dir, "synth_dsp.h"),
                        "--c-array", "synth_dsp", "-l", os.path.join(build_dir, "synth.lst"),
                        "-I", HERE, "-I", build_dir, "-I", os.path.join(ROOT, "sdk", "include")])


def main(argv=None):
    ap = argparse.ArgumentParser(description="2 台を MIDI でつないで鳴らすサンプルのカートリッジを 2 つ組む")
    ap.add_argument("-o", "--output", default=BUILD, help="像を書くフォルダ")
    ap.add_argument("--intro", type=int, default=60,
                    help="曲を始めるまでのフレーム（既定 60。FPGA の模擬で、短い間に MIDI を通すときに縮める）")
    args = ap.parse_args(argv)
    out = os.path.abspath(args.output)
    os.makedirs(out, exist_ok=True)
    os.makedirs(BUILD, exist_ok=True)
    if dsp_program(BUILD) != 0:
        return 1
    tc = m68kgcc.find_toolchain()
    if tc is None:
        print("68000 の GCC がない（sdk/docs/c.md §02）ので組まない", file=sys.stderr)
        return NO_TOOLCHAIN
    for name, lead in IMAGES:
        path = os.path.join(out, name)
        try:
            size = m68kgcc.build([os.path.join(HERE, "main.c")], path, ROOT, include_dirs=[HERE, BUILD],
                                 cflags=[f"-DDUET_LEAD={lead}", f"-DDUET_INTRO={args.intro}"], toolchain=tc)
        except m68kgcc.ToolchainError as e:
            print(f"エラー: {e}", file=sys.stderr)
            return 1
        print(f"{shown(path)}: {size} バイト")
    return 0


if __name__ == "__main__":
    sys.exit(main())
