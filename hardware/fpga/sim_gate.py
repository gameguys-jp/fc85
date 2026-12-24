#!/usr/bin/env python3
# SPDX-License-Identifier: CERN-OHL-P-2.0
"""Gowin が合成した後の回路表（.vg）を Verilator で模擬し、PC に着いたフレームをエミュレータと突き合わせる
（設計 fc85_twin_pcie_138k。合成の道具の誤りを、板に載せる前に見つける。LOG-125）。

  py hardware/fpga/sim_gate.py [フレーム数] --vg <build のフォルダか .vg> [--emu --doc --cart <像> --cart-b <像>]

カートリッジ（--cart・--cart-b）は、PC の側の模型が DDR3 に入れてから 2 台を放す（DR-263）。--doc は、放すときに DOC 子基板を挿す（DR-264）。
--flip <n> は n 番目の LUT の真理値を 1 bit 変える（この模擬が誤りを
見つけられるかを確かめる）。--dir <名前> は作業のフォルダを build/gate-<名前> にする。

回路表は bit ごとに平らにして、LUT・FF・桁上がりを Verilog の式に戻す。暗号化された IP（DDR3 と PCI Express）は、
sim/ddr3_model.v と sim/pcie_host.sv に替える。HDMI の側（画素の時計で動く所）は止めておく。掛け算の部品
（MULTALU27X18・MULT12X12）は、環境変数 GOWIN_HOME の道具に付く模型（IDE/simlib）を使う。道具は sim.py と同じ。
"""
import argparse
import collections
import concurrent.futures
import glob
import os
import re
import subprocess
import sys

import build
import sim

TOP = "fc85_twin_pcie_138k"
STUBS = {"DDR3_Memory_Interface_Top": "ddr", "SerDes_Top": "pcie"}
TOKEN = re.compile(r"\\\S+|[A-Za-z_][\w$]*|\d+'[sS]?[bBhHdD][0-9a-fA-FxXzZ_]+|\d+|\"[^\"]*\"|[()\[\]{}.,;:=#]")
C0, C1 = 0, 1       # 定数の線の番号
MULTS = {"MULTALU27X18": 48, "MULT12X12": 24}     # 掛け算の部品と、出力の幅


class Module:
    def __init__(self, name):
        self.name, self.ports, self.insts, self.params = name, collections.OrderedDict(), [], {}


def parse(text):
    """回路表の、暗号化されていないモジュールを読む。"""
    mods = {}
    text = re.sub(r"`pragma protect begin_protected.*?`pragma protect end_protected", "", text, flags=re.S)
    text = re.sub(r"/\*.*?\*/|//[^\n]*", "", text, flags=re.S)
    for m in re.finditer(r"^module\s+(\\\S+|\w+)\s*\((.*?)^endmodule", text, re.S | re.M):
        mod = Module(m.group(1))
        t = TOKEN.findall(m.group(2))
        i = t.index(";") + 1            # ポートの名前の並びは飛ばす（向きの行にもある）
        n = len(t)

        def expr(i):
            """式を読む。bit の列（上の bit から）と次の位置を返す。"""
            out = []
            if t[i] == ")":
                return None, i
            if t[i] == "{":
                i += 1
                while t[i] != "}":
                    if t[i] == ",":
                        i += 1
                        continue
                    e, i = expr(i)
                    out += e
                return out, i + 1
            if "'" in t[i]:
                w, v = t[i].split("'")
                v = v.lstrip("sS")
                v = int(v[1:].replace("_", ""), {"b": 2, "h": 16, "d": 10}[v[0].lower()])
                return [("#", v >> k & 1) for k in reversed(range(int(w)))], i + 1
            name = t[i]
            i += 1
            if t[i] == "[":
                if t[i + 2] == ":":
                    a, b = int(t[i + 1]), int(t[i + 3])
                    return [(name, k) for k in range(a, b - 1, -1)], i + 5
                return [(name, int(t[i + 1]))], i + 3
            return [(name, None)], i

        while i < n:
            k = t[i]
            if k in ("input", "output", "inout", "wire"):
                i += 1
                rng = None
                if t[i] == "[":
                    rng = (int(t[i + 1]), int(t[i + 3]))
                    i += 5
                while t[i] != ";":
                    if t[i] != "," and k != "wire":
                        mod.ports[t[i]] = (k, rng)
                    i += 1
                i += 1
            elif k == "defparam":
                j = i + 1
                while t[j] != ".":
                    j += 1
                mod.params.setdefault(t[j - 1], {})[t[j + 1]] = t[j + 3]
                i = j + 5
            else:
                name = t[i + 1]
                pins = {}
                i += 3
                while t[i] != ";":
                    if t[i] == ".":
                        pin = t[i + 1]
                        e, i = expr(i + 3)
                        pins[pin] = e
                    i += 1
                mod.insts.append((k, name, pins))
                i += 1
        mods[mod.name] = mod
    return mods


class Flat:
    """平らにした回路。線は番号（0 と 1 は定数）。"""

    def __init__(self, mods):
        self.mods, self.n = mods, 2
        self.cells, self.stubs, self.names = [], [], {}
        self.walk(mods[TOP], {}, "")

    def new(self):
        self.n += 1
        return self.n - 1

    def walk(self, mod, env, path):
        for typ, _, pins in mod.insts:
            if typ in ("GND", "VCC"):
                env[next(iter(pins.values()))[0]] = C0 if typ == "GND" else C1

        def bit(b):
            if b[0] == "#":
                return b[1]
            g = env.get(b)
            if g is None:
                g = env[b] = self.new()
            return g

        for typ, name, pins in mod.insts:
            if typ in ("GND", "VCC", "GSR"):
                continue
            p = {k: [bit(b) for b in v] for k, v in pins.items() if v}
            if typ in STUBS:
                self.stubs.append((STUBS[typ], self.mods.get(typ), p))
            elif typ in self.mods:
                sub, e = self.mods[typ], {}
                for port, (_, rng) in sub.ports.items():
                    idx = [None] if rng is None else list(range(rng[0], rng[1] - 1, -1))
                    bits = p.get(port)
                    if bits is None:
                        continue
                    if len(bits) != len(idx):
                        raise build.BuildError(f"{path}{name}.{port} の幅が合わない（{len(bits)} と {len(idx)}）")
                    e.update(((port, i), g) for i, g in zip(idx, bits))
                self.walk(sub, e, path + name + ".")
            else:
                self.cells.append((typ, path + name, p, mod.params.get(name, {})))


def num(s, default=0):
    if s is None:
        return default
    if "'" in s:
        v = s.split("'")[1].lstrip("sS")
        return int(v[1:].replace("_", ""), {"b": 2, "h": 16, "d": 10}[v[0].lower()])
    return int(s) if s.isdigit() else s.strip('"')


def logic(tt, ins):
    """真理値 tt（bit i は、入力の j 番目が i の bit j のときの値）を式にする。ins は式の文字の列。(式, 重さ) を返す。"""
    k = len(ins)
    full = (1 << (1 << k)) - 1
    if tt == 0:
        return "1'b0", 0
    if tt == full:
        return "1'b1", 0
    best = None
    for j in range(k):
        f0 = f1 = 0
        for i in range(1 << (k - 1)):
            lo = i & ((1 << j) - 1)
            hi = (i >> j) << (j + 1)
            f0 |= (tt >> (hi | lo) & 1) << i
            f1 |= (tt >> (hi | lo | 1 << j) & 1) << i
        half = (1 << (1 << (k - 1))) - 1
        x, rest = ins[j], ins[:j] + ins[j + 1:]
        if f0 == f1:
            return logic(f0, rest)
        if f0 == 0 and f1 == half:
            c = (x, 1)
        elif f1 == 0 and f0 == half:
            c = (f"~{x}", 1)
        elif f0 == 0:
            e = logic(f1, rest)
            c = (f"({x}&{e[0]})", 1 + e[1])
        elif f1 == 0:
            e = logic(f0, rest)
            c = (f"(~{x}&{e[0]})", 1 + e[1])
        elif f0 == half:
            e = logic(f1, rest)
            c = (f"(~{x}|{e[0]})", 1 + e[1])
        elif f1 == half:
            e = logic(f0, rest)
            c = (f"({x}|{e[0]})", 1 + e[1])
        elif f1 == half ^ f0:
            e = logic(f0, rest)
            c = (f"({x}^{e[0]})", 1 + e[1])
        else:
            a, b = logic(f1, rest), logic(f0, rest)
            c = (f"({x}?{a[0]}:{b[0]})", 2 + a[1] + b[1])
        if best is None or c[1] < best[1]:
            best = c
    return best


LIB = """
module DCE (input wire CLKIN, input wire CE, output wire CLKOUT);
    reg ce_r = 1'b1;
    always @(negedge CLKIN) ce_r <= CE;
    assign CLKOUT = CLKIN & ce_r;
endmodule

// ブロック RAM：ポート A は読み書き、B も読み書き。W は幅、D は語の数。書込みは byte ごとの許可（16・32 bit）
module gate_bram #(parameter integer W = 1, parameter integer D = 16384, parameter integer WT = 0, parameter F = "") (
    input wire ca, input wire ea, input wire wa, input wire ra, input wire [$clog2(D)-1:0] aa, input wire [3:0] ba,
    input wire [W-1:0] da, output reg [W-1:0] qa,
    input wire cb, input wire eb, input wire wb, input wire rb, input wire [$clog2(D)-1:0] ab, input wire [3:0] bb,
    input wire [W-1:0] db, output reg [W-1:0] qb
);
    reg [W-1:0] m [0:D-1];
    initial begin
        $readmemh(F, m);
        qa = 0;
        qb = 0;
    end
    genvar k;
    generate
        if (W < 16) begin : g_w
            always @(posedge ca) if (ea && wa) m[aa] <= da;
            always @(posedge cb) if (eb && wb) m[ab] <= db;
        end else for (k = 0; k < W / 8; k = k + 1) begin : g_b
            always @(posedge ca) if (ea && wa && ba[k]) m[aa][8 * k +: 8] <= da[8 * k +: 8];
            always @(posedge cb) if (eb && wb && bb[k]) m[ab][8 * k +: 8] <= db[8 * k +: 8];
        end
    endgenerate
    always @(posedge ca) begin
        if (ra) qa <= 0;
        else if (ea && !wa) qa <= m[aa];
        else if (ea && WT != 0) qa <= da;
    end
    always @(posedge cb) begin
        if (rb) qb <= 0;
        else if (eb && !wb) qb <= m[ab];
    end
endmodule

module gate_ddr (
    output wire clk_x1, output wire calib, output wire ready, output wire pass, input wire h_v, input wire h_w,
    input wire [28:0] addr, input wire [255:0] wr_data, input wire [31:0] wr_mask, output wire [255:0] rd_data,
    output wire rd_data_valid
);
    wire wr_rdy;
    assign pass = ready && (!h_w || wr_rdy);
    ddr3_model m (
        .clk_x1(clk_x1), .calib(calib), .cmd_ready(ready), .cmd(h_w ? 3'b000 : 3'b001), .cmd_en(h_v && pass),
        .addr(addr), .wr_data_rdy(wr_rdy), .wr_data(wr_data), .wr_data_en(h_v && h_w && pass),
        .wr_data_mask(wr_mask), .rd_data(rd_data), .rd_data_valid(rd_data_valid)
    );
endmodule

module gate_pcie (
    input wire clk, output wire refclk, output wire rx_sop, output wire [255:0] rx_data, output wire [7:0] rx_valid,
    output wire [5:0] rx_bardec, input wire rx_masknp, input wire tx_sop, input wire tx_eop,
    input wire [255:0] tx_data, input wire [7:0] tx_valid, output wire tx_wait
);
    reg rc = 1'b0;
    always #5 rc = ~rc;
    assign refclk = rc;
    pcie_host #(.BUSDEV(16'h0300)) host (
        .clk(clk), .rx_sop(rx_sop), .rx_data(rx_data), .rx_valid(rx_valid), .rx_bardec(rx_bardec),
        .rx_masknp(rx_masknp), .tx_sop(tx_sop), .tx_eop(tx_eop), .tx_data(tx_data), .tx_valid(tx_valid),
        .tx_wait(tx_wait)
    );
    integer frames_max;
    reg [1:0] done = 0;
    initial begin
        if (!$value$plusargs("frames=%d", frames_max)) frames_max = 10;
        repeat (100) @(posedge clk);
        host.wait_pct = 30;
        host.base = 64'h00000000_40000000;
        host.wr32(20'h10, 32'h40000000, 1'b0);
        host.wr32(20'h08, 32'd1, 1'b0);
        host.cart_start(100, $test$plusargs("doc") != 0);
    end
    function [31:0] r(input [19:0] at, input integer k);
        r = host.mem[at[19:2] + k[17:0]];
    endfunction
    task frame_in(input [19:0] at);
        reg [31:0] c, w, p, x9;
        reg [15:0] v;
        integer x, y, b;
        begin
            c = 32'hFFFFFFFF;
            for (y = 0; y < 192; y = y + 1) for (x = 0; x < 256; x = x + 1) begin
                w = host.mem[{at[19:16], y[7:0], 1'b0, x[7:3]}];
                w = w >> {x[2:0], 2'b00};
                p = host.mem[{at[19:16], y[7:0], 3'b100, w[3:1]}];
                v = w[0] ? p[31:16] : p[15:0];
                for (b = 15; b >= 0; b = b - 1)
                    c = (c[31] ^ v[b]) ? ({c[30:0], 1'b0} ^ 32'h04C11DB7) : {c[30:0], 1'b0};
            end
            w = r(at, 1);
            x9 = r(at, 9);
            $display("P%0d F %0d C %08x %08x", at[18], w[31:16], r(at, 2), c);
            p = r(at, 3);
            v = p[15:0];
            c = r(at, 4);
            $display("%s F %0d C %08x L %0d B %0d P %06x X %0d Y %0d Z 0 D %0d %08x", at[18] ? "B" : "A", w[31:16],
                     r(at, 2), p[31:16], v, c[23:0], r(at, 5), r(at, 6), x9[31:16], r(at, 10));
            $fflush;
            if (w[31:16] >= frames_max[15:0]) done[at[18]] = 1'b1;
            if (&done) $finish;
            if (w[31:16] >= frames_max[15:0] + 16'd3) begin
                $display("  もう 1 台が %0d フレームに着かないので、打ち切る", frames_max);
                $finish;
            end
        end
    endtask
    always @(host.ev) if (!host.ev_off[19] && host.ev_off[15:0] == 16'hC000 && host.started) frame_in(host.ev_off);
    final $display("  PCIE 書込み %0d、模型の誤り %0d", host.n_wr, host.errors);
endmodule
"""


def emit(flat, out, flip=None):
    """平らにした回路を out/gate.v に書く。数えた部品の表を返す。"""
    count = collections.Counter(c[0] for c in flat.cells)
    name = {C0: "1'b0", C1: "1'b1"}
    body, decl, files = [], [], [0]

    # ---------------------------------------------------------------- 線をならす：LUT・反転・選びを (出力, 真理値, 入力) に
    luts, alus, ffs, other = {}, [], [], []
    seen = 0
    for typ, path, p, q in flat.cells:
        if re.fullmatch(r"LUT[1-4]", typ):
            k = int(typ[3])
            tt = num(q.get("INIT"))
            if flip is not None and seen == flip:
                print(f"  変えた LUT：{path}（{typ}、真理値 {tt:x}）")
                tt ^= 1
            seen += 1
            luts[p["F"][0]] = (tt, [p[f"I{j}"][0] for j in range(k)])
        elif typ == "ROM16":                               # 4 bit の番地から 1 bit（AD は上の bit から並ぶ）
            luts[p["DO"][0]] = (num(q.get("INIT_0")), list(reversed(p["AD"])))
        elif typ == "INV":
            luts[p["O"][0]] = (1, [p["I"][0]])
        elif typ.startswith("MUX2"):
            luts[p["O"][0]] = (0xCA, [p["I0"][0], p["I1"][0], p["S0"][0]])
        elif typ in ("IBUF", "OBUF"):
            luts[p["O"][0]] = (2, [p["I"][0]])
        elif typ == "ALU":
            alus.append((num(q.get("ALU_MODE")), p, path))
        elif typ in ("DFFRE", "DFFSE", "DFFCE", "DFFPE"):
            ffs.append((typ, p, num(q.get("INIT"), 1 if typ in ("DFFSE", "DFFPE") else 0), path))
        else:
            other.append((typ, path, p, q))

    # 定数と、ただの写しを先に消す
    alias = {}

    def root(g):
        while g in alias:
            g = alias[g]
        return g

    def reduce(tt, ins):
        """定数・同じ線・効かない入力を外す。"""
        ins = [root(g) for g in ins]
        keep = []
        for g in ins:
            if g not in (C0, C1) and g not in keep:
                keep.append(g)
        r = 0
        for i in range(1 << len(keep)):
            v = {C0: 0, C1: 1}
            v.update((g, i >> j & 1) for j, g in enumerate(keep))
            r |= (tt >> sum(v[g] << j for j, g in enumerate(ins)) & 1) << i
        j = 0
        while j < len(keep):
            m = 1 << j
            if all((r >> i & 1) == (r >> (i | m) & 1) for i in range(1 << len(keep)) if not i & m):
                r = sum((r >> i & 1) << ((i & (m - 1)) | (i >> (j + 1) << j))
                        for i in range(1 << len(keep)) if not i & m)
                del keep[j]
            else:
                j += 1
        return r, keep

    changed = True
    while changed:
        changed = False
        for o, (tt, ins) in list(luts.items()):
            tt, ins = reduce(tt, ins)
            if not ins:
                alias[o] = C1 if tt & 1 else C0
            elif len(ins) == 1 and tt == 2:
                alias[o] = ins[0]
            else:
                luts[o] = (tt, ins)
                continue
            del luts[o]
            changed = True

    def s(g):
        g = root(g)
        return name.get(g) or name.setdefault(g, f"n{g}")

    def cat(gs):
        return "{" + ",".join(s(g) for g in gs) + "}"

    # ---------------------------------------------------------------- FF（時計・許可・戻しが同じものをまとめる）
    groups = collections.OrderedDict()
    for typ, p, init, path in ffs:
        rst = p.get({"DFFRE": "RESET", "DFFSE": "SET", "DFFCE": "CLEAR", "DFFPE": "PRESET"}[typ], [C0])[0]
        groups.setdefault((typ, root(p["CLK"][0]), root(p.get("CE", [C1])[0]), root(rst)), []).append(
            (p["Q"][0], p["D"][0], init))
    regs = []
    for g, (key, bits) in enumerate(groups.items()):
        for k in range(0, len(bits), 32):
            part = bits[k:k + 32]
            r = f"r{g}_{k // 32}"
            for i, (q, _, _) in enumerate(part):
                name[q] = f"{r}[{i}]"
            regs.append((r, key, part))

    # ---------------------------------------------------------------- 桁上がりの列を語の足し算に戻す
    loads = collections.Counter()
    for tt, ins in luts.values():
        loads.update(ins)
    for _, p, _ in alus:
        loads.update(root(g) for k in ("I0", "I1", "I3", "CIN") for g in p.get(k, []))
    for _, p, _, _ in ffs:
        loads.update(root(g) for k, v in p.items() if k != "Q" for g in v)
    for _, _, p, _ in other:
        loads.update(root(g) for v in p.values() for g in v)
    for _, _, p in flat.stubs:
        loads.update(root(g) for v in p.values() for g in v)
    byc = {root(p["CIN"][0]): (m, p) for m, p, _ in alus if root(p["CIN"][0]) > 1 and loads[root(p["CIN"][0])] == 1}

    def follows(m, p):
        """この ALU の桁上がりの、次の ALU（同じ働きで、ほかに読む所がないとき）。"""
        if "COUT" not in p:
            return None
        nx = byc.get(root(p["COUT"][0]))
        if nx and nx[0] == m and (m != 2 or root(nx[1]["I3"][0]) == root(p["I3"][0])):
            return nx
        return None

    inner = {id(f[1]) for m, p, _ in alus for f in [follows(m, p)] if f}
    chains = 0
    for m, p, path in alus:
        if id(p) in inner:
            continue
        ch = [p]
        nx = follows(m, p)
        while nx:
            ch.append(nx[1])
            nx = follows(m, nx[1])
        chains += 1
        w = f"w{chains}"
        n = len(ch)
        if m not in (0, 1, 2, 3):
            raise build.BuildError(f"知らない ALU の働き {m}（{path}）")
        a = [c["I0"][0] for c in reversed(ch)]
        b = [c["I1"][0] for c in reversed(ch)]
        ci = p["CIN"][0]
        if m == 3:
            if any(loads[root(c["SUM"][0])] for c in ch if "SUM" in c):
                raise build.BuildError(f"比べる ALU の和が使われている（{path}）")
            if "COUT" in ch[-1]:
                name[ch[-1]["COUT"][0]] = w
                body.append((w, 0, m, a, b, ci, C0))
            continue
        for i, c in enumerate(ch):
            if "SUM" in c:
                name[c["SUM"][0]] = f"{w}[{i}]"
        if "COUT" in ch[-1]:
            name[ch[-1]["COUT"][0]] = f"{w}[{n}]"
        body.append((w, n, m, a, b, ci, p.get("I3", [C0])[0]))

    # ---------------------------------------------------------------- 記憶と、ほかの部品
    def hexfile(words, width):
        f = f"gm_{files[0]}.hex"
        files[0] += 1
        with open(os.path.join(out, f), "w", encoding="ascii", newline="\n") as h:
            h.write("\n".join(f"{w:0{(width + 3) // 4}x}" for w in words) + "\n")
        return f

    def init_words(q, width, row=256):
        v = 0
        for k in range(64):
            v |= num(q.get(f"INIT_RAM_{k:02X}")) << (row * k)
        return [v >> (width * i) & ((1 << width) - 1) for i in range(row * 64 // width)]

    def wires(k, w):
        r = [flat.new() for _ in range(w)]
        name.update((g, f"{k}[{w - 1 - i}]") for i, g in enumerate(r))
        return r

    def bind(pins, k, w):
        """出力の線の下 w bit に名前を付け、宣言する。"""
        decl.append(f"wire [{w - 1}:0] {k};")
        if pins:
            for i, g in enumerate(reversed(pins)):
                if i < w:
                    name[g] = f"{k}[{i}]"

    pend = []
    for n, (typ, path, p, q) in enumerate(other):
        u = f"u{n}"
        if typ in ("SP", "pROM", "pROMX9", "SDPB", "DPB"):
            two = typ in ("SDPB", "DPB")
            wd = num(q.get("BIT_WIDTH_0" if two else "BIT_WIDTH"), 32)
            if two and num(q.get("BIT_WIDTH_1"), 32) != wd:
                raise build.BuildError(f"{path}：2 つのポートの幅が違う")
            for k in ("READ_MODE", "READ_MODE0", "READ_MODE1"):
                if num(q.get(k)) != 0:
                    raise build.BuildError(f"{path}：{k} が 0 でない")
            row = 288 if typ == "pROMX9" else 256
            base = wd * 8 // 9 if typ == "pROMX9" else wd
            sh = base.bit_length() - 1
            depth = row * 64 // wd
            f = hexfile(init_words(q, wd, row), wd)
            bind(p.get({"SDPB": None, "DPB": "DOA"}.get(typ, "DO")), u + "_a", wd)
            bind(p.get({"SDPB": "DO", "DPB": "DOB"}.get(typ)), u + "_b", wd)
            wm = num(q.get("WRITE_MODE0" if two else "WRITE_MODE"))
            if wm not in (0, 1) or num(q.get("WRITE_MODE1")) != 0:
                raise build.BuildError(f"{path}：知らない書込みの働き")
            pend.append((u, typ, p, q, wd, depth, sh, f, wm))
        elif typ.startswith("RAM16S"):
            dp = "SDP" in typ
            wd = int(typ[-1])
            decl.append(f"reg [{wd - 1}:0] {u} [0:15];")
            words = [sum((num(q.get(f"INIT_{j}")) >> i & 1) << j for j in range(wd)) for i in range(16)]
            decl.append("initial begin " + " ".join(f"{u}[{i}]={wd}'d{w};" for i, w in enumerate(words)) + " end")
            bind(p["DO"], u + "_q", wd)
            pend.append((u, "RAM16", p, dp, wd))
        elif typ == "DCE":
            pend.append((u, typ, p))
        elif typ in MULTS:
            bind(p["DOUT"], u + "_d", MULTS[typ])
            if "SOA" in p:
                bind(p["SOA"], u + "_s", 27)
            pend.append((u, typ, p, q))
        elif typ == "PLL":
            od = num(q.get("ODIV0_SEL"))
            if "LOCK" in p:
                name[p["LOCK"][0]] = "1'b1"
            o = p["CLKOUT0"][0]
            if od in (24, 25):          # 止めない時計（50 MHz か 48 MHz。模擬は 1 周期 20 ns で与える）
                alias[o] = p["CLKIN"][0]
            elif od == 8:               # TLP の時計
                decl.append("reg tclk = 1'b0; always #5 tclk = ~tclk;")
                name[o] = "tclk"
            for k in range(7):
                if f"CLKOUT{k}" in p and root(p[f"CLKOUT{k}"][0]) == p[f"CLKOUT{k}"][0]:
                    name.setdefault(p[f"CLKOUT{k}"][0], "1'b0")
        elif typ in ("CLKDIV", "OSER10", "ELVDS_OBUF"):
            for k in ("CLKOUT", "Q", "O", "OB"):
                if k in p:
                    name[p[k][0]] = "1'b0"
        else:
            raise build.BuildError(f"知らない部品 {typ}（{path}）")

    # ---------------------------------------------------------------- IP の代わり
    stub_text = []
    for kind, mod, p in flat.stubs:
        ports = mod.ports if mod else {k: (None, None) for k in p}

        def full(port, width, lo_default="1'b0", ports=ports, p=p):
            """上の bit から width 個の式。回路表のポートにない bit は既定の値。"""
            rng = ports[port][1]
            hi, lo = rng if rng else (0, 0)
            m = {hi - i: g for i, g in enumerate(p[port])}
            return "{" + ",".join(s(m[i]) if i in m else lo_default for i in reversed(range(width))) + "}"

        def outs(port, wire):
            rng = ports[port][1]
            hi = rng[0] if rng else 0
            for i, g in enumerate(p[port]):
                name[g] = f"{wire}[{hi - i}]" if rng else wire

        plain = {re.sub(r"_Z(_\d+)*$", "", k): k for k in ports}
        if kind == "ddr":
            decl.append("wire ddr_x1, ddr_cal, ddr_rdy, ddr_pass, ddr_rv; wire [255:0] ddr_rd;")
            for k, (d, _) in ports.items():
                if d != "output" or k.startswith("ddr_"):
                    continue
                w = ("ddr_x1" if k.startswith("clk_x1") else "1'b0" if k.startswith("pll_stop") else
                     {"calib": "ddr_cal", "rd_data_valid": "ddr_rv", "rd_data": "ddr_rd", "full": "!"}.get(k))
                if w == "!":            # cmd_ready の逆
                    luts[p[k][0]] = (1, [flat.new()])
                    name[luts[p[k][0]][1][0]] = "ddr_rdy"
                elif w is None:         # 頼みが通る（cmd_ready && (!h_w || wr_data_rdy)）
                    print(f"  DDR3 の IP の {k} は「頼みが通る」とみなす")
                    outs(k, "ddr_pass")
                else:
                    outs(k, w)
            # 書く値：合成が選び（xm_ddr3.v の wr_data の式）を IP の中に移すと、口は h_h・hp_d・h_d になる
            wide = "wr_data" in ports and ports["wr_data"][1][0] > 15

            def words(full, wide=wide, split="wr_data" not in ports):
                if split:
                    return f"({full('h_h', 1)} ? {full('hp_d', 256)} : {{16{full('h_d', 16)}}})"
                return full("wr_data", 256) if wide else "{16" + full("wr_data", 16) + "}"

            stub_text.append(lambda full=full, words=words: (
                "gate_ddr ddr (.clk_x1(ddr_x1), .calib(ddr_cal), .ready(ddr_rdy), .pass(ddr_pass), "
                f".h_v({full('h_v', 1)}), .h_w({full('h_w', 1)}), .addr({full('addr', 29)}), "
                f".wr_data({words(full)}), .wr_mask({full('wr_mask', 32)}), "
                ".rd_data(ddr_rd), .rd_data_valid(ddr_rv));"))
        else:
            decl.append("wire px_ref, px_sop, px_wait; wire [255:0] px_rx; wire [7:0] px_rv; wire [5:0] px_bd;")
            known = {"refclk": "px_ref", "rx_sop": "px_sop", "tx_wait": "px_wait", "linkup": "1'b1", "rx_data": "px_rx",
                     "rx_valid": "px_rv", "rx_bardec": "px_bd"}
            const = {"rx_err": 0, "credp": 0, "crednp": 0, "credcpl": 0, "busdev": 0x60, "ltssm": 0x10}
            for k, (d, rng) in ports.items():
                if d != "output":
                    continue
                if k in known:
                    outs(k, known[k])
                elif k in const:
                    hi = rng[0] if rng else 0
                    for i, g in enumerate(p[k]):
                        name[g] = f"1'b{const[k] >> (hi - i) & 1}"
                elif "drp_ready" in k:
                    name[p[k][0]] = "1'b1"
                else:
                    raise build.BuildError(f"PCI Express の IP の知らない出力 {k}")
            stub_text.append(lambda full=full, plain=plain: (
                "gate_pcie px (.clk(tclk), .refclk(px_ref), .rx_sop(px_sop), .rx_data(px_rx), .rx_valid(px_rv), "
                f".rx_bardec(px_bd), .rx_masknp({full(plain['rx_masknp'], 1)}), .tx_sop({full(plain['tx_sop'], 1)}), "
                f".tx_eop({full(plain['tx_eop'], 1)}), .tx_data({full(plain['tx_data'], 256)}), "
                f".tx_valid({full(plain['tx_valid'], 8)}), .tx_wait(px_wait));"))

    # ---------------------------------------------------------------- 書き出す
    for g in name:
        if g > 1 and g in alias:
            raise build.BuildError("名前の付いた線が写しになっている")
    drive = set(luts)
    text = ["`timescale 1ns/1ps", "module gate_top;", "reg clk50 = 1'b0; always #10 clk50 = ~clk50;"]
    top = flat.mods[TOP]
    clk = [c for c in flat.cells if c[0] == "IBUF"]
    for _, path, p, _ in clk:
        name[root(p["I"][0])] = "clk50" if path.startswith("clk") else "1'b1"
    del top
    text += decl
    for r, key, part in regs:
        text.append(f"reg [{len(part) - 1}:0] {r} = {len(part)}'b" + "".join(str(b[2]) for b in reversed(part)) + ";")
    text += [f"wire n{o};" for o in luts]
    text += [f"wire {w};" if m == 3 else f"wire [{n}:0] {w};" for w, n, m, *_ in body]
    for w, n, m, a, b, ci, i3 in body:
        aa, bb = cat(a), cat(b)
        if m == 3:                      # 桁上がりは「どこかの bit が違う」
            text.append(f"assign {w} = {s(ci)} | ({aa} != {bb});")
            continue
        bb = {0: bb, 1: f"~{bb}", 2: f"({s(i3)}?{bb}:~{bb})"}[m]
        text.append(f"assign {w} = {{1'b0,{aa}}} + {{1'b0,{bb}}} + {{{n}'b0,{s(ci)}}};")
    for o, (tt, ins) in luts.items():
        text.append(f"assign n{o} = {logic(tt, [s(g) for g in ins])[0]};")
    for r, (typ, ck, ce, rst), part in regs:
        d = "{" + ",".join(s(b[1]) for b in reversed(part)) + "}"
        one = typ in ("DFFSE", "DFFPE")
        k = len(part)
        rv = f"{{{k}{{1'b{int(one)}}}}}"
        edge = f" or posedge {s(rst)}" if typ in ("DFFCE", "DFFPE") and rst != C0 else ""
        st = f"{r} <= {d};"
        if ce != C1:
            st = f"if ({s(ce)}) {st}"
        if rst != C0:
            st = f"if ({s(rst)}) {r} <= {rv}; else {st}"
        if s(ck) != "1'b0":
            text.append(f"always @(posedge {s(ck)}{edge}) {st}")
    zero = "1'b0"
    for x in pend:
        u, typ, p = x[0], x[1], x[2]

        def pin(k, d=zero):
            return s(p[k][0]) if k in p else d

        if typ == "RAM16":
            dp, wd = x[3], x[4]
            text.append(f"always @(posedge {pin('CLK')}) if ({pin('WRE')}) {u}[{cat(p['WAD' if dp else 'AD'])}] <= {cat(p['DI'])};")
            text.append(f"assign {u}_q = {u}[{cat(p['RAD' if dp else 'AD'])}];")
        elif typ == "DCE":
            g = p["CLKOUT"][0]
            text.insert(3, f"wire n{g};")
            name[g] = f"n{g}"
            text.append(f"DCE {u} (.CLKIN({pin('CLKIN')}), .CE({pin('CE')}), .CLKOUT(n{g}));")
        elif typ in MULTS:
            q = x[3]
            ps = ", ".join(f".{k}({v})" for k, v in q.items())
            io = ", ".join(f".{k}({cat(v)})" for k, v in p.items() if k not in ("DOUT", "SOA", "CASO"))
            more = f", .CASO(), .SOA({u + '_s' if 'SOA' in p else ''})" if typ == "MULTALU27X18" else ""
            text.append(f"{typ} #({ps}) {u} ({io}, .DOUT({u}_d){more});")
        else:
            q, wd, depth, sh, f, wm = x[3:]

            def sel(pn, par):
                if pn not in p:
                    return "1'b1"
                return f"({cat(p[pn])} == 3'd{num(q.get(par))})"

            def addr(k):
                return "{" + ",".join(s(g) for g in p[k][:len(p[k]) - sh]) + "}" if k in p else "0"

            def low(k):
                return cat(p[k][-4:]) if k in p else "4'd0"

            def data(k):
                return cat(p[k][-wd:]) if k in p else f"{wd}'d0"

            if typ in ("SP", "pROM", "pROMX9"):
                a = (pin("CLK"), f"{pin('CE')} & {sel('BLKSEL', 'BLK_SEL')}", pin("WRE"), pin("RESET"), addr("AD"),
                     low("AD"), data("DI"))
                b = (zero, zero, zero, zero, "0", "4'd0", f"{wd}'d0")
            elif typ == "SDPB":
                a = (pin("CLKA"), f"{pin('CEA')} & {sel('BLKSELA', 'BLK_SEL_0')}", "1'b1", zero, addr("ADA"), low("ADA"),
                     data("DI"))
                b = (pin("CLKB"), f"{pin('CEB')} & {sel('BLKSELB', 'BLK_SEL_1')}", zero, pin("RESET"), addr("ADB"),
                     "4'd0", f"{wd}'d0")
            else:
                a = (pin("CLKA"), f"{pin('CEA')} & {sel('BLKSELA', 'BLK_SEL_0')}", pin("WREA"), pin("RESETA"),
                     addr("ADA"), low("ADA"), data("DIA"))
                b = (pin("CLKB"), f"{pin('CEB')} & {sel('BLKSELB', 'BLK_SEL_1')}", pin("WREB"), pin("RESETB"),
                     addr("ADB"), low("ADB"), data("DIB"))
            io = ", ".join(f".{k}{t}({v})" for t, side in (("a", a), ("b", b)) for k, v in zip("cewrabd", side))
            text.append(f'gate_bram #(.W({wd}), .D({depth}), .WT({wm}), .F("{f}")) {u} ({io}, .qa({u}_a), .qb({u}_b));')
    text += [fn() for fn in stub_text]
    text.append("endmodule")

    # 使われているのに、出す所のない線
    used = collections.Counter(re.findall(r"\bn(\d+)\b", "\n".join(text)))
    have = {str(o) for o in drive} | {str(p["CLKOUT"][0]) for t, _, p, _ in other if t == "DCE"} | {str(o) for o in luts}
    loose = [g for g in used if g not in have]
    if loose:
        g = int(loose[0])
        by = [f"{c[1]}.{k}" for c in flat.cells for k, v in c[2].items() if g in map(root, v)]
        by += [f"{x[0]}.{k}" for x in flat.stubs for k, v in x[2].items() if g in map(root, v)]
        raise build.BuildError(f"出す所のない線が {len(loose)} 本ある（例 n{g}：{'、'.join(by[:6])}）")
    with open(os.path.join(out, "gate.v"), "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(text) + "\n" + LIB)
    return count, len(luts), chains, len(regs)


def multalu(out):
    """Gowin の道具に付く掛け算の部品の模型を写す（リポジトリには入れない）。"""
    lib = os.path.join(build.gowin_home(), "IDE", "simlib", "gw5a", "prim_sim.v")
    with open(lib, encoding="utf-8", errors="replace") as f:
        t = f.read()
    found = [re.search(rf"^module {n}\b.*?^endmodule", t, re.S | re.M) for n in MULTS]
    if not all(found):
        raise build.BuildError(f"{lib} に {'・'.join(n for n, m in zip(MULTS, found) if not m)} がない")
    with open(os.path.join(out, "multalu.v"), "w", encoding="utf-8", newline="\n") as f:
        f.write("`timescale 1ns/1ps\n" + "\n".join(m.group(0).replace("GSR.GSRO", "1'b1") for m in found) + "\n")


def main(argv=None):
    ap = argparse.ArgumentParser(description="合成後の回路表を模擬する")
    ap.add_argument("frames", nargs="?", type=int, default=8)
    ap.add_argument("--vg", required=True, help="build.py の作業のフォルダか、.vg のファイル")
    ap.add_argument("--emu", action="store_true")
    ap.add_argument("--cart")
    ap.add_argument("--cart-b")
    ap.add_argument("--doc", action="store_true", help="2 台に DOC 子基板を挿す")
    ap.add_argument("--dir", default="0")
    ap.add_argument("--flip", type=int, help="この番号の LUT の真理値を 1 bit 変える")
    ap.add_argument("--threads", type=int, default=4)
    a = ap.parse_args(argv)
    vg = a.vg
    if os.path.isdir(vg):
        found = glob.glob(os.path.join(vg, "**", "*.vg"), recursive=True)
        if len(found) != 1:
            print(f"{vg} の .vg が {len(found)} 個ある", file=sys.stderr)
            return 1
        vg = found[0]
    out = os.path.join(build.BUILD, "gate-" + a.dir)
    os.makedirs(out, exist_ok=True)
    try:
        with open(vg, encoding="utf-8", errors="replace") as f:
            flat = Flat(parse(f.read()))
        count, nl, nc, nr = emit(flat, out, a.flip)
        print("  部品：" + "、".join(f"{k} {v}" for k, v in sorted(count.items())))
        print(f"  式 {nl}、足し算と比べ {nc}、FF の組 {nr}")
        multalu(out)
        for image, name in ((a.cart, "cart_a"), (a.cart_b or a.cart, "cart_b")):
            if image:
                sim.write_cart(image, os.path.join(out, name + ".hex"))
        names = build.stage(["hardware/fpga/sim/ddr3_model.v", "hardware/fpga/sim/pcie_host.sv"], out)
        obj = os.path.join(out, "obj")
        args = [build.tool("verilator_bin"), "--binary", "--timing", "-j", "0", "--top-module", "gate_top", "-Wno-fatal",
                "-Wno-lint", "-Wno-style", "-Wno-TIMESCALEMOD", "-Wno-MULTIDRIVEN", "--no-assert", "--threads",
                str(a.threads), "--Mdir", obj, "-O3", "-CFLAGS", "-O2", "-MAKEFLAGS",
                "PYTHON3=" + sys.executable.replace("\\", "/"), "gate.v", "multalu.v"] + names
        log = os.path.join(out, "verilator.log")
        with open(log, "w", encoding="utf-8", errors="replace") as f:
            r = subprocess.run(args, stdout=f, stderr=subprocess.STDOUT, env=sim.verilator_env(), cwd=out)
        if r.returncode != 0:
            with open(log, encoding="utf-8", errors="replace") as f:
                raise build.BuildError(f"Verilator が失敗した（{log}）：\n{f.read()[-3000:]}")
    except build.BuildError as e:
        print(e, file=sys.stderr)
        return 1
    exe = os.path.join(obj, "Vgate_top" + (".exe" if os.name == "nt" else ""))
    lines = []
    p = subprocess.Popen([exe, f"+frames={a.frames}"] + (["+cart_a", "+cart_b"] if a.cart else []) +
                         (["+doc"] if a.doc else []), cwd=out, env=sim.verilator_env(), stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT, encoding="utf-8", errors="replace")
    for ln in p.stdout:
        ln = ln.rstrip("\n")
        if ln.startswith(("A F ", "B F ", "P0 F ", "P1 F ", "NG ", "  ", "ddr3_model:", "%")):
            lines.append(ln)
            print(ln, flush=True)
    if p.wait() != 0:
        print(f"模擬が {p.returncode} で終わった", file=sys.stderr)
        return 1
    ok = not any(ln.startswith("NG ") for ln in lines)
    for k, name in enumerate(("1 台目", "2 台目")):
        got = [ln.split()[4:6] for ln in lines if ln.startswith(f"P{k} F ")]
        same = sum(x == y for x, y in got)
        ok = ok and got and same == len(got)
        print(f"{name}：PC に着いて CRC が合ったフレーム：{same}/{len(got)}")
    if a.emu:
        units = (("A F ", "1 台目", "dac_a", a.cart), ("B F ", "2 台目", "dac_b", a.cart_b or a.cart))

        def emulate(u):
            return sim.emu_crcs(a.frames + 60, u[3], dac_out=os.path.join(out, u[2] + ".txt"), doc=a.doc)

        with concurrent.futures.ThreadPoolExecutor() as pool:
            emus = list(pool.map(emulate, units))
        for (tag, name, dac, _), emu in zip(units, emus):
            mine = [ln for ln in lines if ln.startswith(tag)]
            got = [(int(ln.split()[2]), ln.split()[4]) for ln in mine]
            same = [n for n, c in got if 0 < n <= len(emu) and emu[n - 1] == c]
            print(f"{name}：エミュレータの CRC と一致したフレーム：{len(same)}/{len(got)}")
            s, n = sim.compare_dac(mine, os.path.join(out, dac + ".txt"), name, "DOC" if a.doc else "本体 DAC")
            ok = ok and len(same) == len(got) and s == n
    print("RESULT " + ("PASS" if ok else "FAIL"))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
