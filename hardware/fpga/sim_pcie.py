# SPDX-License-Identifier: MIT
"""PCI Express で送る部分（common/pcie_tap.v、common/pcie_app.v）を、PC の側の模型と合わせて Verilator で模擬する
（DR-262）。決まった式の画面と音を、PC の記憶に着いた値と 1 語ずつ突き合わせる。PC からの指図（common/pcie_ctl.v。
DDR3 の行の読み書き、パッド、MIDI。DR-263）も、DDR3 の口を使う 2 台の代わりを動かしたまま確かめる。

使い方：py hardware/fpga/sim_pcie.py [--dir 名前]
要るものは sim.py と同じ（OSS CAD Suite の Verilator、PATH の make・g++）。突き合わせに落ちたら 1 を返す。
2 台の fc85 の画面を同じ模型に送るのは、sim.py --twin --pcie。"""
import argparse
import concurrent.futures
import os
import subprocess
import sys

import build
import sim

SOURCES = ["hardware/fpga/common/afifo.v", "hardware/fpga/common/pcie_tap.v", "hardware/fpga/common/pcie_app.v",
           "hardware/fpga/common/pcie_ctl.v", "hardware/fpga/common/pcie_twin.v", "hardware/fpga/common/uart_tx.v",
           "hardware/fpga/common/uart_rx.v", "hardware/fpga/tang138k/xm_ddr3.v", "hardware/fpga/sim/ddr3_model.v",
           "hardware/fpga/sim/pcie_host.sv", "hardware/fpga/sim/pcie_sim.sv"]


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--dir", help="作業のフォルダを build/sim-<名前> にする（並べて走らせるとき）")
    a = ap.parse_args(argv)
    sys.stdout.reconfigure(encoding="utf-8")
    work = os.path.join(build.BUILD, "sim-" + (a.dir or "pcie"))
    src, obj = os.path.join(work, "src"), os.path.join(work, "obj")
    names = build.stage(SOURCES, src)
    args = [build.tool("verilator_bin"), "--binary", "--timing", "-j", "0", "--top-module", "pcie_sim",
            "-Wno-fatal", "-Wno-lint", "-Wno-style", "-Wno-TIMESCALEMOD", "-Wno-MULTIDRIVEN",
            "--Mdir", obj, "-O3", "-CFLAGS", "-O2", "-MAKEFLAGS", "PYTHON3=" + sys.executable.replace("\\", "/")] + names
    r = subprocess.run(args, capture_output=True, encoding="utf-8", errors="replace", env=sim.verilator_env(), cwd=src)
    if r.returncode != 0:
        print((r.stdout + r.stderr)[-4000:], file=sys.stderr)
        return 1
    exe = os.path.join(obj, "Vpcie_sim" + (".exe" if os.name == "nt" else ""))

    def run(part):
        r = subprocess.run([exe, f"+part={part}"], capture_output=True, encoding="utf-8", errors="replace",
                           env=sim.verilator_env(), cwd=src)
        lines = [ln for ln in r.stdout.splitlines() if ln.startswith(("  ", "NG", "RESULT"))]
        return "RESULT PASS" in lines, "\n".join(ln for ln in lines if ln != "RESULT PASS") or (r.stdout + r.stderr)[-3000:]

    with concurrent.futures.ThreadPoolExecutor() as pool:
        got = list(pool.map(run, (1, 2, 3, 4)))
    for _, text in got:
        print(text)
    ok = all(p for p, _ in got)
    print("RESULT " + ("PASS" if ok else "FAIL"))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
