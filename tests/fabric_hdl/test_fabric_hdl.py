"""HDL の模型の突き合わせの試験。`py -m unittest discover -s tests/fabric_hdl`。

- 記録の番地の変換（WSL のパス）。
- iverilog・vvp があれば（PATH か WSL）、run.py --quick を回して、fabric.rs との突き合わせが全部通ること
  （cargo で fabric_lockstep を組んで回すので、数十秒かかる）。なければ飛ばす。
"""
import shutil
import unittest

import run


class FabricHdlTest(unittest.TestCase):
    def test_wsl_path(self):
        self.assertEqual(run.wsl_path(r'C:\a b\c.v'), '/mnt/c/a b/c.v')
        self.assertEqual(run.wsl_path(r'F:\x'), '/mnt/f/x')

    def test_sources_exist(self):
        for s in run.SOURCES + run.SOURCES_FPGA + ['tb_fabric.v', 'tb_67401.v']:
            self.assertTrue((run.HERE / s).exists(), s)

    def test_matches_the_emulator(self):
        if run.find_sim() is None:
            self.skipTest('iverilog・vvp がない')
        if shutil.which('cargo') is None:
            self.skipTest('cargo がない')
        self.assertEqual(run.main(['--quick']), 0)

    def test_fpga_matches_the_emulator(self):
        """FPGA 版（hardware/fpga/common/fabric_fpga.v）も同じ記録で突き合わせる。"""
        if run.find_sim() is None:
            self.skipTest('iverilog・vvp がない')
        if shutil.which('cargo') is None:
            self.skipTest('cargo がない')
        self.assertEqual(run.main(['--fpga', '--quick']), 0)


if __name__ == '__main__':
    unittest.main()
