#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""fx68k（ダイから起こした 68000 の HDL）が割込みを受け付ける時点を、命令ごとに調べる（OI-146）。

  py tests/fx68k_irq/run.py [--build] [--all] [--tsv]

命令の列を 50 ずつのブロックに分けて 1 度ずつ流し、IPL をレベル 1 にする時刻を動かして、どの命令の後で受け付けたか
を見る（受け付ける所は時刻について単調なので、粗い格子から二分探索で境目を探す）。命令ごとに、受け付ける最後の時刻
から決める所を求め、その命令のバスサイクルの列の中で、決める所の 1.5 クロック後に S0 が始まるバスサイクルを [ ] で
囲む（np はプログラムの読出し、nr・nw はデータの読み書き）。既定では、最後の np で決めない命令だけを出す。道具は
OSS CAD Suite の Verilator と、PATH の make・g++。組んだものは hardware/fpga/build/fx68k_irq（リポジトリには
入れない）。--tsv で、ブロックごとのメモリの中身と命令ごとの決める所を decide.tsv に書く（エミュレータの試験
crates/chips/tests/hd68000_irq.rs が読む）。決める所は、決める所の 1.5 クロック後に S0 が始まるとしたバス
サイクルの AS の時刻から、その命令の最後の np の AS を引いた半クロックの数（ふつうは 0）。ほかに、レベル 1 の
割込みの例外処理の中でレベル 2 を決める所（入れ子）も測る。
"""
import argparse
import concurrent.futures
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, "hardware", "fpga"))
import build  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
WORK = os.path.join(build.BUILD, "fx68k_irq")
SRC = os.path.join(WORK, "src")
OBJ = os.path.join(WORK, "obj")
EXE = os.path.join(OBJ, "Virq_tb" + (".exe" if os.name == "nt" else ""))

HALT = 0xF00        # 割込みの行き先（BRA.S *）
TRAPPED = 0xE00     # ほかの例外の行き先（BRA.S *。基準の走りでここに来たら列の誤り）
BLOCK = 50
NOP = 0x4E71

# 前置きの後のレジスタ：D0＝4（指標）、D1＝5、D2＝7（除数）、A0＝0（ROM を語で読む）、A1＝$7000（RAM を語で
# 読み書きする）、A2＝$7400、A3＝$7800（RAM をバイトで読み書きする）、A4＝0（ROM をバイトで読む）、SSP＝$8000。
PRELUDE = [[0x46FC, 0x2000], [0x7004], [0x7205], [0x7407], [0x91C8], [0x43F8, 0x7000], [0x45F8, 0x7400],
           [0x47F8, 0x7800], [0x99CC]]

# 命令の列：(語の列か、(自分の番地, 次の番地) から語の列を作る関数, 名前)
BASE = [
    ([NOP], "NOP"),
    ([0x2200], "MOVE.L D0,D1"),
    ([0x7201], "MOVEQ #1,D1"),
    ([0xD340], "ADDX.W D0,D1"),
    ([0xC300], "ABCD D0,D1"),
    ([0xC280], "AND.L D0,D1"),
    ([0xB181], "EOR.L D0,D1"),
    ([0x4681], "NOT.L D1"),
    ([0x4241], "CLR.W D1"),
    ([0x4AC1], "TAS D1"),
    ([0x48C1], "EXT.L D1"),
    ([0x4841], "SWAP D1"),
    ([0xC141], "EXG D0,D1"),
    ([0x7004], "MOVEQ #4,D0"),
    ([0xC2C0], "MULU D0,D1"),
    ([0xC3C0], "MULS D0,D1"),
    ([0x82C2], "DIVU D2,D1"),
    ([0x83C2], "DIVS D2,D1"),
    ([0x82FC, 0x0007], "DIVU #7,D1"),
    ([0xE349], "LSL.W #1,D1"),
    ([0xE189], "LSL.L #8,D1"),
    ([0xE0A1], "ASR.L D0,D1"),
    ([0x0801, 0x0003], "BTST #3,D1"),
    ([0x08C1, 0x0003], "BSET #3,D1"),
    ([0x50C1], "ST D1"),
    ([0x51CA, 0x0002], "DBF D2,next（分岐）"),
    ([0x50CA, 0x0002], "DBT D2,next"),
    ([0x7800], "MOVEQ #0,D4"),
    ([0x51CC, 0x0002], "DBF D4,next（尽きる）"),
    ([0x6002, NOP], "BRA.S +2"),
    ([0x4283], "CLR.L D3"),
    ([0x6602], "BNE.S（分岐しない）"),
    ([0x6702, NOP], "BEQ.S +2（分岐）"),
    ([0x6700, 0x0002], "BEQ.W next（分岐）"),
    ([0x6600, 0x0002], "BNE.W next（分岐しない）"),
    ([0x6000, 0x0002], "BRA.W next"),
    ([0x6102, NOP], "BSR.S +2"),
    ([0x588F], "ADDQ.L #4,A7"),
    ([0x6100, 0x0002], "BSR.W next"),
    ([0x588F], "ADDQ.L #4,A7"),
    (lambda pc, n: [0x4878, n + 2], "PEA next+2.W"),
    ([0x4E75], "RTS"),
    (lambda pc, n: [0x4878, n + 6], "PEA next+6.W"),
    ([0x3F3C, 0x0000], "MOVE.W #0,-(A7)"),
    ([0x4E77], "RTR"),
    (lambda pc, n: [0x4878, n + 6], "PEA next+6.W"),
    ([0x3F3C, 0x2000], "MOVE.W #$2000,-(A7)"),
    ([0x4E73], "RTE"),
    ([0x4E51, 0xFFFC], "LINK A1,#-4"),
    ([0x4E59], "UNLK A1"),
    ([0x43F8, 0x7000], "LEA $7000.W,A1"),
    ([0x48E7, 0xC000], "MOVEM.L D0-D1,-(A7)"),
    ([0x4CDF, 0x0003], "MOVEM.L (A7)+,D0-D1"),
    ([0x48A7, 0x8000], "MOVEM.W D0,-(A7)"),
    ([0x4C9F, 0x0001], "MOVEM.W (A7)+,D0"),
    ([0x7004], "MOVEQ #4,D0"),
    ([0x40C1], "MOVE SR,D1"),
    ([0x44C0], "MOVE D0,CCR"),
    ([0x46FC, 0x2000], "MOVE #$2000,SR"),
    ([0x027C, 0xFFFF], "ANDI #$FFFF,SR"),
    ([0x007C, 0x0000], "ORI #0,SR"),
    ([0x0A3C, 0x0000], "EORI #0,CCR"),
    ([0x4E61], "MOVE A1,USP"),
    ([0x4E6A], "MOVE USP,A2"),
    ([0x4E76], "TRAPV"),
    ([0x4801], "NBCD D1"),
    ([0x4881], "EXT.W D1"),
    ([0x0309, 0x0000], "MOVEP.W 0(A1),D1"),
    ([0x0349, 0x0000], "MOVEP.L 0(A1),D1"),
    ([0x0389, 0x0000], "MOVEP.W D1,0(A1)"),
    ([0x03C9, 0x0000], "MOVEP.L D1,0(A1)"),
    ([0x4E70], "RESET"),
    ([0x43F8, 0x7000], "LEA $7000.W,A1"),
    # 例外になる命令。3 つ目はベクタの番号で、その行き先を次の命令にする（例外の処理も 1 命令として測る）
    ([0x4E40], "TRAP #0", 32),
    ([0x44FC, 0x0002], "MOVE #2,CCR"),
    ([0x4E76], "TRAPV（例外）", 7),
    ([0x7205], "MOVEQ #5,D1"),
    ([0x4380], "CHK D0,D1（上限を超える）", 6),
    ([0x82FC, 0x0000], "DIVU #0,D1（0 除算）", 5),
    ([0x4AFC], "ILLEGAL", 4),
    ([0xA000], "line A", 10),
    ([0xF000], "line F", 11),
    ([0x027C, 0xDFFF], "ANDI #$DFFF,SR（ユーザーへ）"),
    ([0x46FC, 0x2000], "MOVE #$2000,SR（特権違反）", 8),
]

SZ = {"B": 0, "W": 1, "L": 2}
MOVE_SZ = {"B": 1, "W": 3, "L": 2}


def ea_src(reg, size, imm=True):
    """読む側の実効番地：(名前, モード, レジスタ, 拡張語)。reg は ROM を指す An（語は A0、バイトは A4）。"""
    a = f"A{reg}"
    out = [("D0", 0, 0, []), ("A2", 1, 2, []), (f"({a})", 2, reg, []), (f"({a})+", 3, reg, []),
           (f"-({a})", 4, reg, []), (f"4({a})", 5, reg, [4]), (f"4({a},D0.W)", 6, reg, [0x0004]),
           ("$10.W", 7, 0, [0x10]), ("$10.L", 7, 1, [0, 0x10]), ("4(PC)", 7, 2, [4]),
           ("4(PC,D0.W)", 7, 3, [0x0004])]
    if size == "B":
        out = [e for e in out if e[1] != 1]
    if imm:
        out.append(("#1", 7, 4, [0, 1] if size == "L" else [1]))
    return out


def ea_mem(reg):
    """書く側（メモリ）の実効番地。reg は RAM を指す An（語は A1、バイトは A3）。"""
    a = f"A{reg}"
    ab = 0x7800 if reg == 3 else 0x7000
    return [(f"({a})", 2, reg, []), (f"({a})+", 3, reg, []), (f"-({a})", 4, reg, []),
            (f"4({a})", 5, reg, [4]), (f"4({a},D0.W)", 6, reg, [0x0004]),
            (f"${ab:X}.W", 7, 0, [ab]), (f"${ab:X}.L", 7, 1, [0, ab])]


def ea_ctl():
    """制御の実効番地（LEA・PEA）。"""
    return [("(A0)", 2, 0, []), ("4(A0)", 5, 0, [4]), ("4(A0,D0.W)", 6, 0, [0x0004]), ("$10.W", 7, 0, [0x10]),
            ("$10.L", 7, 1, [0, 0x10]), ("4(PC)", 7, 2, [4]), ("4(PC,D0.W)", 7, 3, [0x0004])]


def generated():
    out = []
    # MOVE：読む側のすべて × 書く側のすべて
    for s in ("W", "L"):
        for sn, sm, sr, sx in ea_src(0, s):
            for dn, dm, dr, dx in [("D1", 0, 1, []), ("A2", 1, 2, [])] + ea_mem(1):
                op = (MOVE_SZ[s] << 12) | (dr << 9) | (dm << 6) | (sm << 3) | sr
                out.append(([op] + sx + dx, f"MOVE{'A' if dm == 1 else ''}.{s} {sn},{dn}"))
    for sn, sm, sr, sx in ea_src(4, "B"):
        for dn, dm, dr, dx in [("D1", 0, 1, [])] + ea_mem(3):
            op = (MOVE_SZ["B"] << 12) | (dr << 9) | (dm << 6) | (sm << 3) | sr
            out.append(([op] + sx + dx, f"MOVE.B {sn},{dn}"))
    # 2 項の演算：<ea>,Dn と Dn,<ea>
    for name, base in (("ADD", 0xD000), ("CMP", 0xB000), ("AND", 0xC000)):
        for s in ("W", "L"):
            for sn, sm, sr, sx in ea_src(0, s):
                if sm == 1 and name == "AND":
                    continue
                out.append(([base | (1 << 9) | (SZ[s] << 6) | (sm << 3) | sr] + sx, f"{name}.{s} {sn},D1"))
    for name, base in (("ADD", 0xD000), ("OR", 0x8000), ("EOR", 0xB000)):
        for s in ("B", "W", "L"):
            for dn, dm, dr, dx in ea_mem(3 if s == "B" else 1):
                op = base | (1 << 9) | (1 << 8) | (SZ[s] << 6) | (dm << 3) | dr
                out.append(([op] + dx, f"{name}.{s} D1,{dn}"))
    for name, base in (("ADDA", 0xD000), ("CMPA", 0xB000)):
        for s in ("W", "L"):
            for sn, sm, sr, sx in ea_src(0, s):
                op = base | (2 << 9) | ((3 if s == "W" else 7) << 6) | (sm << 3) | sr
                out.append(([op] + sx, f"{name}.{s} {sn},A2"))
    # 1 項の演算と、即値・クイックの演算（メモリ）
    for name, base in (("CLR", 0x4200), ("NEG", 0x4400), ("NOT", 0x4600), ("NEGX", 0x4000), ("TST", 0x4A00)):
        for s in ("B", "W", "L"):
            for dn, dm, dr, dx in ea_mem(3 if s == "B" else 1):
                out.append(([base | (SZ[s] << 6) | (dm << 3) | dr] + dx, f"{name}.{s} {dn}"))
    for name, base in (("ADDQ", 0x5200), ("SUBQ", 0x5300)):
        for s in ("B", "W", "L"):
            for dn, dm, dr, dx in ea_mem(3 if s == "B" else 1):
                out.append(([base | (SZ[s] << 6) | (dm << 3) | dr] + dx, f"{name}.{s} #1,{dn}"))
    for name, base in (("ADDI", 0x0600), ("CMPI", 0x0C00), ("ORI", 0x0000)):
        for s in ("B", "W", "L"):
            imm = [0, 1] if s == "L" else [1]
            for dn, dm, dr, dx in ea_mem(3 if s == "B" else 1):
                out.append(([base | (SZ[s] << 6) | (dm << 3) | dr] + imm + dx, f"{name}.{s} #1,{dn}"))
    # バイトの読み書き（Scc、TAS、NBCD、ビット操作）と、語の桁送り
    for name, base, ext in (("ST ", 0x50C0, []), ("SF ", 0x51C0, []), ("TAS ", 0x4AC0, []), ("NBCD ", 0x4800, []),
                            ("BSET D0,", 0x01C0, []), ("BCLR D0,", 0x0180, []), ("BCHG #1,", 0x0840, [1]),
                            ("BSET #1,", 0x08C0, [1])):
        for dn, dm, dr, dx in ea_mem(3):
            out.append(([base | (dm << 3) | dr] + ext + dx, f"{name}{dn}"))
    for name, base, ext in (("BTST D0,", 0x0100, []), ("BTST #1,", 0x0800, [1])):
        for sn, sm, sr, sx in ea_src(4, "B", imm=False):
            out.append(([base | (sm << 3) | sr] + ext + sx, f"{name}{sn}"))
    for name, base in (("ASL", 0xE1C0), ("LSR", 0xE2C0), ("ROL", 0xE7C0), ("ROXR", 0xE4C0)):
        for dn, dm, dr, dx in ea_mem(1):
            out.append(([base | (dm << 3) | dr] + dx, f"{name}.W {dn}"))
    # 乗算と、CCR・SR の読み書き
    for sn, sm, sr, sx in ea_src(0, "W"):
        if sm != 1:
            out.append(([0xC2C0 | (sm << 3) | sr] + sx, f"MULU {sn},D1"))
            out.append(([0x44C0 | (sm << 3) | sr] + sx, f"MOVE {sn},CCR"))
    for dn, dm, dr, dx in ea_mem(1):
        out.append(([0x40C0 | (dm << 3) | dr] + dx, f"MOVE SR,{dn}"))
    # LEA・PEA
    for sn, sm, sr, sx in ea_ctl():
        out.append(([0x45C0 | (sm << 3) | sr] + sx, f"LEA {sn},A2"))
        out.append(([0x4840 | (sm << 3) | sr] + sx, f"PEA {sn}"))
        out.append(([0x588F], "ADDQ.L #4,A7"))
    # MOVEM：書く側と読む側の、すべての形
    for s, sb in (("W", 0), ("L", 1)):
        for dn, dm, dr, dx in ea_mem(1):
            if dm == 3:
                continue
            mask = 0xC000 if dm == 4 else 0x0003
            out.append(([0x4880 | (sb << 6) | (dm << 3) | dr, mask] + dx, f"MOVEM.{s} D0-D1,{dn}"))
        loads = [e for e in ea_mem(1) if e[1] != 4] + [("4(PC)", 7, 2, [4]), ("4(PC,D0.W)", 7, 3, [0x0004])]
        for sn, sm, sr, sx in loads:
            out.append(([0x4C80 | (sb << 6) | (sm << 3) | sr, 0x0060] + sx, f"MOVEM.{s} {sn},D5-D6"))
        out.append(([0x4C80 | (sb << 6) | (3 << 3) | 1, 0x0001], f"MOVEM.{s} (A1)+,D0"))
        out.append(([0x7004], "MOVEQ #4,D0"))
        out.append(([0x4C80 | (sb << 6) | (3 << 3) | 1, 0x0000], f"MOVEM.{s} (A1)+,（なし）"))
    # 2 つの -(An) と (An)+ の形
    for s in ("B", "W", "L"):
        r = 3 if s == "B" else 1
        out.append(([0xD108 | (r << 9) | (SZ[s] << 6) | r], f"ADDX.{s} -(A{r}),-(A{r})"))
        out.append(([0x9108 | (r << 9) | (SZ[s] << 6) | r], f"SUBX.{s} -(A{r}),-(A{r})"))
        q = 4 if s == "B" else 0
        out.append(([0xB108 | (q << 9) | (SZ[s] << 6) | q], f"CMPM.{s} (A{q})+,(A{q})+"))
    out.append(([0xC10B | (3 << 9)], "ABCD -(A3),-(A3)"))
    out.append(([0x810B | (3 << 9)], "SBCD -(A3),-(A3)"))
    # JMP・JSR（行き先は次の行。LEA の n は次の命令＝JMP・JSR の番地）
    out += [
        (lambda pc, n: [0x45F8, n + 2], "LEA next+2.W,A2"),
        ([0x4ED2], "JMP (A2)"),
        (lambda pc, n: [0x45F8, n], "LEA next.W,A2"),
        ([0x4EEA, 0x0004], "JMP 4(A2)"),
        (lambda pc, n: [0x45F8, n - 4], "LEA next-4.W,A2"),
        ([0x4EF2, 0x0004], "JMP 4(A2,D0.W)"),
        (lambda pc, n: [0x4EF8, n], "JMP next.W"),
        (lambda pc, n: [0x4EF9, 0, n], "JMP next.L"),
        (lambda pc, n: [0x4EFA, n - pc - 2], "JMP next(PC)"),
        (lambda pc, n: [0x4EFB, (n - pc - 6) & 0xFF], "JMP next(PC,D0.W)"),
        (lambda pc, n: [0x45F8, n + 2], "LEA next+2.W,A2"),
        ([0x4E92], "JSR (A2)"),
        ([0x588F], "ADDQ.L #4,A7"),
        (lambda pc, n: [0x4EB8, n], "JSR next.W"),
        ([0x588F], "ADDQ.L #4,A7"),
        (lambda pc, n: [0x4EB9, 0, n], "JSR next.L"),
        ([0x588F], "ADDQ.L #4,A7"),
        (lambda pc, n: [0x4EBA, n - pc - 2], "JSR next(PC)"),
        ([0x588F], "ADDQ.L #4,A7"),
        (lambda pc, n: [0x4EBB, (n - pc - 6) & 0xFF], "JSR next(PC,D0.W)"),
        ([0x588F], "ADDQ.L #4,A7"),
    ]
    return out


# BASE と同じベクタを使う例外の命令（別のブロックに置く）
LATE = [
    ([0x72FF], "MOVEQ #-1,D1"),
    ([0x4380], "CHK D0,D1（負）", 6),
]


def blocks():
    insns = BASE + generated()
    out = [insns[i:i + BLOCK] for i in range(0, len(insns), BLOCK)]
    if len(out[-1]) + len(LATE) > BLOCK:
        out.append([])
    out[-1] = out[-1] + LATE
    return out


def program(k, insns, rows=None):
    """ブロック k の中身を書き、(番地, 名前) の列を返す（最後は番人の NOP と、止まる所）。`rows` には
    (番地, 語の列, 名前, 命令の番号か None) を足す（決まったベクタと、割込みと例外の 2 つの止まる所は含まない。
    命令が向け直したベクタは「（ベクタ）」の行）。"""
    mem = [0] * 32768
    rows = [] if rows is None else rows

    def put(addr, words):
        for i, w in enumerate(words):
            mem[addr // 2 + i] = w & 0xFFFF
    put(0, [0x0000, 0x8000, 0x0000, 0x0100])
    for v in range(2, 64):
        put(v * 4, [0x0000, HALT if 25 <= v <= 31 else TRAPPED])
    pc = 0x100
    for w in PRELUDE:
        put(pc, w)
        rows.append((pc, w, "（前置き）", None))
        pc += 2 * len(w)
    starts = []
    for i, (words, name, *vec) in enumerate(insns + [([NOP], "（番人）")]):
        if callable(words):
            words = words(pc, pc + 2 * len(words(0, 0)))
        starts.append((pc, name))
        put(pc, words)
        rows.append((pc, words, name, i if i < len(insns) else None))
        pc += 2 * len(words)
        if vec:
            # 例外の行き先を次の命令にする（ブロックの中で同じベクタを 2 度使わない）
            if any(r[2] == "（ベクタ）" and r[0] == vec[0] * 4 for r in rows):
                raise SystemExit(f"ブロック {k}：ベクタ {vec[0]} を 2 度使った")
            put(vec[0] * 4, [0, pc])
            rows.append((vec[0] * 4, [0, pc], "（ベクタ）", None))
    starts.append((pc, "（止まる）"))
    rows.append((pc, [0x60FE], "（止まる）", None))
    put(pc, [0x60FE])
    put(HALT, [0x60FE])
    put(TRAPPED, [0x60FE])
    os.makedirs(SRC, exist_ok=True)
    with open(os.path.join(SRC, f"prog{k}.hex"), "w") as f:
        f.writelines(f"{w:04x}\n" for w in mem)
    return starts


def compile_tb():
    os.makedirs(SRC, exist_ok=True)
    names = build.stage(build.FX68K, SRC)
    build.stage(build.FX68K_DATA, SRC)
    args = [build.tool("verilator_bin"), "--binary", "--timing", "-j", "0", "--top-module", "irq_tb",
            "-Wno-fatal", "-Wno-lint", "-Wno-style", "-Wno-TIMESCALEMOD", "--no-assert", "--Mdir", OBJ, "-O2",
            "-MAKEFLAGS", "PYTHON3=" + sys.executable.replace("\\", "/")] + names + [os.path.join(HERE, "irq_tb.sv")]
    e = build.env()
    if os.environ.get("OSS_CAD_SUITE"):
        e["VERILATOR_ROOT"] = os.path.join(os.environ["OSS_CAD_SUITE"], "share", "verilator")
    e.setdefault("PYTHON3", sys.executable)
    subprocess.run(args, cwd=SRC, env=e, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def run(k, irq=None):
    args = [EXE, f"+hex=prog{k}.hex"] + ([f"+irq={irq}"] if irq is not None else [])
    r = subprocess.run(args, cwd=SRC, capture_output=True, text=True)
    out = []
    for ln in r.stdout.splitlines():
        p = ln.split()
        if p and p[0] == "C":
            out.append((int(p[1]), int(p[2], 16), int(p[3]), int(p[4]), int(p[5], 16)))
    return out


def kind(c):
    if c[3] == 7:
        return "ia"
    if c[2] == 0:
        return "nw"
    return "np" if c[3] in (2, 6) else "nr"


class Block:
    def __init__(self, k, insns):
        self.k = k
        self.rows = []
        self.starts = program(k, insns, self.rows)
        self.index = {a: i for i, (a, _) in enumerate(self.starts)}
        self.cache = {}

    def f(self, t):
        """IPL を時刻 t の後に変えたとき、割込みの前に終えた命令の数と、それまでのバスサイクルの数。"""
        if t not in self.cache:
            cyc = run(self.k, t)
            ia = next(i for i, c in enumerate(cyc) if c[3] == 7)
            # 最初に積むのは PC の下位（IACK の前の最後の書込み）。その前までが命令のバスサイクル
            j = max(i for i in range(ia) if cyc[i][2] == 0 and cyc[i][1] >= 0x7000)
            pcl = cyc[j][4]
            b = self.index.get(pcl, -1 if pcl < self.starts[0][0] else len(self.starts) - 1)
            self.cache[t] = (b, j)
        return self.cache[t]


def bisect(blk, ta, tb, first, ends):
    """(ta, tb] の中で、f が v 以上になる最初の時刻 first[v] を探す。"""
    fa, fb = blk.f(ta)[0], blk.f(tb)[0]
    if fb == fa:
        return
    if tb - ta == 1:
        for v in range(fa + 1, fb + 1):
            first[v] = tb
        return
    m = (ta + tb) // 2
    b, j = blk.f(m)
    ends[b] = j
    bisect(blk, ta, m, first, ends)
    bisect(blk, m, tb, first, ends)


def analyze(blk, ex):
    base = run(blk.k)
    if any(c[1] == TRAPPED for c in base):
        bad = next(i for i, c in enumerate(base) if c[1] == TRAPPED)
        raise SystemExit(f"ブロック {blk.k}：例外に入った（{base[max(0, bad - 12):bad + 1]}）")
    fetch = [c for c in base if kind(c) == "np"]
    t0 = next(c[0] for c in fetch if c[1] == blk.starts[0][0])
    t1 = next(c[0] for c in fetch if c[1] == blk.starts[-1][0])
    grid = list(range(t0 - 64, t1 + 64, 32))
    res = list(ex.map(blk.f, grid))
    ends = {b: j for b, j in res}
    first = {}
    jobs = [ex.submit(bisect, blk, grid[i], grid[i + 1], first, ends)
            for i in range(len(grid) - 1) if res[i][0] != res[i + 1][0]]
    for j in jobs:
        j.result()
    rows = []
    for i in range(len(blk.starts) - 2):           # 番人と止まる所を除く
        name = blk.starts[i][1]
        if i + 2 not in first or i + 1 not in ends or i not in ends:
            rows.append((name, "?", "", None))
            continue
        tmax = first[i + 2] - 1
        seg = base[ends[i]:ends[i + 1]]
        dec = tmax + 6                 # 決める所の 1.5 クロック後に S0、その 1 クロック後に AS
        parts, hit = [], None
        for c in seg:
            s = kind(c)
            if c[0] == dec:
                s = f"[{s}]"
                hit = c
            parts.append(s)
        nps = [c for c in seg if kind(c) == "np"]
        off = dec - nps[-1][0] if nps else None
        if hit is None:
            where = f"頭でない（最後の np の {off} 半クロック後）" if nps else "?"
        elif nps and hit is nps[-1]:
            where = "最後の np"
        else:
            where = f"最後から {len(seg) - 1 - seg.index(hit)} 個目"
        rows.append((name, where, " ".join(parts), off))
    return rows


SLED = 0xF80        # 入れ子の測定で、レベル 1 の処理ルーチン（NOP の列）
NESTED_T1 = 150     # 入れ子の測定で、レベル 1 を上げる時刻（前置きの後の NOP の列の途中）


def nested_program():
    """入れ子の割込みを測るメモリ：前置きの最初（MOVE #$2000,SR）と NOP の列。ベクタ 25 は NOP の列、26 は HALT。"""
    mem = [0] * 32768

    def put(addr, words):
        for i, w in enumerate(words):
            mem[addr // 2 + i] = w & 0xFFFF
    put(0, [0x0000, 0x8000, 0x0000, 0x0100])
    for v in range(2, 64):
        put(v * 4, [0x0000, {25: SLED, 26: HALT}.get(v, TRAPPED)])
    put(0x100, PRELUDE[0] + [NOP] * 30 + [0x60FE])
    put(SLED, [NOP] * 16 + [0x60FE])
    put(HALT, [0x60FE])
    put(TRAPPED, [0x60FE])
    os.makedirs(SRC, exist_ok=True)
    with open(os.path.join(SRC, "nested.hex"), "w") as f:
        f.writelines(f"{w:04x}\n" for w in mem)


def nested():
    """入れ子の割込み：レベル 1 を受け付けた後、レベル 2 を上げる時刻を動かし、レベル 1 の処理ルーチンを 1 つも
    実行せずに受け付ける最後の時刻から決める所を求める。レベル 1 の例外処理の最後の np の AS からの半クロックを
    返す。"""
    nested_program()

    def go(*plus):
        r = subprocess.run([EXE, "+hex=nested.hex"] + list(plus), cwd=SRC, capture_output=True, text=True)
        return [(int(p[1]), int(p[2], 16), int(p[3]), int(p[4]), int(p[5], 16))
                for p in (ln.split() for ln in r.stdout.splitlines()) if p and p[0] == "C"]

    def runs(t2):
        """レベル 1 の処理ルーチンの NOP をいくつ実行してからレベル 2 を受け付けたか。"""
        cyc = go(f"+irq={NESTED_T1}", f"+irq2={t2}")
        ias = [i for i, c in enumerate(cyc) if c[3] == 7]
        j = max(i for i in range(ias[1]) if cyc[i][2] == 0 and cyc[i][1] >= 0x7000)
        return (cyc[j][4] - SLED) // 2

    base = go(f"+irq={NESTED_T1}", f"+irq2={1 << 20}")
    last = next(c[0] for c in base if c[1] == SLED + 2 and kind(c) == "np")
    # レベル 1 を決める前にレベル 2 を上げると、レベル 2 だけを受け付けるので、探すのは last の少し前から
    lo, hi = last - 40, last + 64
    if runs(lo) != 0 or runs(hi) == 0:
        raise SystemExit("入れ子の測定：レベル 2 を上げる時刻の範囲が合わない")
    while hi - lo > 1:
        m = (lo + hi) // 2
        if runs(m) == 0:
            lo = m
        else:
            hi = m
    return lo + 6 - last


def write_tsv(path, bl, offsets, nest):
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write("# fx68k で測った、割込みを決める所（tests/fx68k_irq/run.py --tsv で作る。OI-146）。\n"
                "# ブロックごとのメモリの中身（ベクタと止まる所 $E00・$F00 は run.py の program を見る）と、命令ごとの\n"
                "# 決める所（最後の np の AS からの半クロック。- は測らない行）。「（ベクタ）」の行は、例外になる命令の\n"
                "# 行き先を次の命令に向け直したベクタ。最後の「入れ子」の行は、レベル 1 の割込みの例外処理の中で\n"
                "# レベル 2 を決める所（例外処理の最後の np の AS からの半クロック。メモリは run.py の nested_program）。\n"
                "# ブロック\t番地\t語\t決める所\t名前\n")
        for blk in bl:
            for addr, words, name, i in blk.rows:
                off = "-" if i is None else offsets[(blk.k, i)]
                ws = " ".join(f"{w & 0xFFFF:04x}" for w in words)
                f.write(f"{blk.k}\t{addr:04x}\t{ws}\t{'?' if off is None else off}\t{name}\n")
        f.write(f"入れ子\t-\t-\t{nest}\tレベル 1 の例外処理の中でレベル 2\n")


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--build", action="store_true", help="試験台を組み直す")
    ap.add_argument("--all", action="store_true", help="最後の np で決める命令も出す")
    ap.add_argument("--tsv", action="store_true", help="結果を decide.tsv に書く")
    a = ap.parse_args(argv)
    bl = [Block(k, insns) for k, insns in enumerate(blocks())]
    if a.build or not os.path.exists(EXE):
        compile_tb()
    rows, offsets = [], {}
    with concurrent.futures.ThreadPoolExecutor(max_workers=os.cpu_count() or 4) as ex:
        for blk in bl:
            r = analyze(blk, ex)
            for i, row in enumerate(r):
                offsets[(blk.k, i)] = row[3]
            rows += r
    for name, where, seq, _ in rows:
        if a.all or where != "最後の np":
            print(f"{name:28} {where:24} {seq}")
    odd = [r for r in rows if r[1] != "最後の np"]
    print(f"命令 {len(rows)}、最後の np で決めないもの {len(odd)}")
    nest = nested()
    print(f"入れ子：レベル 1 の例外処理の最後の np の {nest} 半クロック後で、レベル 2 を決める")
    if a.tsv:
        write_tsv(os.path.join(HERE, "decide.tsv"), bl, offsets, nest)
    return 0


if __name__ == "__main__":
    sys.exit(main())
