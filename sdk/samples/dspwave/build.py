#!/usr/bin/env python3
"""DSP が DOC の波形を作り続けるサンプル SAMPLE 11 を組む（DR-135）。

    py sdk/samples/dspwave/build.py     → sdk/samples/dspwave/build/dspwave.bin（$400000 から）と dspwave.lst

1. model.py の表と定数から、DSP のプログラムが INCLUDE する build/tables.inc・build/consts.inc を書く。
2. protocol.inc（68000 と DSP の約束）を C の見出し build/protocol.h に写す。
3. wave.dsp を dspasm で C の配列 build/wave_dsp.h（wave_dsp[]、wave_dsp_WORDS）にし、リスト build/wave.lst を
   書く（test_build.py がサイクル数を数える）。
4. main.c を、SDK の実行時ライブラリと一緒に 68000 の GCC で組む（sdk/tools/m68kgcc.py、sdk/docs/c.md）。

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
             "#ifndef SAMPLE11_PROTOCOL_H", "#define SAMPLE11_PROTOCOL_H", ""]
    for name, v, note in protocol():
        text = f"0x{v:04X}U" if v > 9 else f"{v}U"
        lines.append(f"#define {name:<15} {text}" + (f"  /* {note} */" if note else ""))
    return "\n".join(lines + ["", "#endif", ""])


def tables_inc():
    consts = dict((n, v) for n, v, _ in protocol())
    lines = ["; tables.inc：build.py が model.py の表から作る。手で直さない"]
    for name, table in (("TAB_F", model.TAB_F), ("TAB_PW", model.TAB_PW), ("TAB_GAIN", model.TAB_GAIN)):
        assert len(table) == 256 and all(0 <= v <= 0x7FFF for v in table), name
        assert consts[name] % 256 == 0
        lines.append(f"        ORG     {name}")
        for i in range(0, 256, 16):
            lines.append("        DATA    " + ",".join(str(v) for v in table[i:i + 16]))
    return "\n".join(lines) + "\n"


def consts_inc():
    return ("; consts.inc：build.py が model.py の定数から作る。手で直さない\n"
            f"PULSE           EQU     {model.PULSE}\n"
            f"QDAMP           EQU     {model.QD}\n")


def dsp_program(build_dir):
    """DSP のプログラムを組み、C の見出しとリストを書く。dspasm の戻り値を返す。"""
    write(os.path.join(build_dir, "tables.inc"), tables_inc())
    write(os.path.join(build_dir, "consts.inc"), consts_inc())
    write(os.path.join(build_dir, "protocol.h"), protocol_h())
    return dspasm.main([os.path.join(HERE, "wave.dsp"), "-o", os.path.join(build_dir, "wave_dsp.h"),
                        "--c-array", "wave_dsp", "-l", os.path.join(build_dir, "wave.lst"),
                        "-I", HERE, "-I", build_dir, "-I", os.path.join(ROOT, "sdk", "include")])


def main(argv=None):
    ap = argparse.ArgumentParser(description="DSP が DOC の波形を作り続けるサンプルのカートリッジを組む")
    ap.add_argument("-o", "--output", default=os.path.join(BUILD, "dspwave.bin"))
    args = ap.parse_args(argv)
    out = os.path.abspath(args.output)
    os.makedirs(os.path.dirname(out), exist_ok=True)
    os.makedirs(BUILD, exist_ok=True)
    if dsp_program(BUILD) != 0:
        return 1
    tc = m68kgcc.find_toolchain()
    if tc is None:
        print("68000 の GCC がない（sdk/docs/c.md §02）ので組まない", file=sys.stderr)
        return NO_TOOLCHAIN
    try:
        size = m68kgcc.build([os.path.join(HERE, "main.c")], out, ROOT, include_dirs=[HERE, BUILD], toolchain=tc)
    except m68kgcc.ToolchainError as e:
        print(f"エラー: {e}", file=sys.stderr)
        return 1
    print(f"{shown(out)}: {size} バイト")
    return 0


if __name__ == "__main__":
    sys.exit(main())
