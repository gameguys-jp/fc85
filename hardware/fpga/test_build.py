# SPDX-License-Identifier: CERN-OHL-P-2.0
"""FPGA の組み方の試験：外部のコードの直しが当たること、自作の部品の試験台（Icarus があれば）。

  py -m unittest discover -s hardware/fpga
"""
import os
import subprocess
import tempfile
import unittest

import build


def iverilog():
    """Icarus の (iverilog, vvp) の道。なければ None。"""
    try:
        return build.tool("iverilog"), build.tool("vvp")
    except build.BuildError:
        return None


class Patches(unittest.TestCase):
    def test_every_patch_applies_once(self):
        files = sorted({p[0] for p in build.PATCHES})
        with tempfile.TemporaryDirectory() as d:
            build.stage(files, d)
            for rel in files:
                with open(os.path.join(d, os.path.basename(rel)), encoding="utf-8") as f:
                    text = f.read()
                for file, old, new in build.PATCHES:
                    if file == rel:
                        self.assertNotIn(old, text)
                        self.assertIn(new, text)

    def test_designs_name_existing_files(self):
        for name, d in build.DESIGNS.items():
            for rel in d["sources"] + d.get("data", []):
                self.assertTrue(os.path.isfile(os.path.join(build.ROOT, rel)), f"{name}: {rel}")


class Benches(unittest.TestCase):
    def test_tmds_encoder(self):
        t = iverilog()
        if t is None:
            self.skipTest("Icarus Verilog がない")
        e = build.env()
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "tb")
            subprocess.run([t[0], "-g2012", "-o", out, "common/tmds_encoder.v", "common/tmds_encoder_tb.v"],
                           cwd=build.HERE, env=e, check=True)
            r = subprocess.run([t[1], "-n", out], cwd=build.HERE, env=e, capture_output=True, text=True, check=True)
        self.assertIn("errors=0", r.stdout)


if __name__ == "__main__":
    unittest.main()
