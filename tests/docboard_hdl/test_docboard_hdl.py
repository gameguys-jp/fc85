"""DOC 子基板の HDL の模型の突き合わせの試験（DR-177）。`py -m unittest discover -s tests/docboard_hdl`。

- ファイルがそろっていて、docboard_pal.v が今の式と同じこと。
- iverilog・vvp と cargo があれば、run.py --quick を回して、エミュレータの記録と全部合うこと。続けて、DRC の式、
  P2A の式、つなぎ方（docboard.v の `define）をわざと変えた模型が食い違うこと。なければ飛ばす。
  - DRC の式の変更は tools/docboard/test_docboard.py と同じ 7 つ、つなぎ方は docboard_logic.py の MUTATIONS と同じ 5 つ。
    つなぎ方のうち MUT_MUX_NO_DELAY は、遅れ 0 の模型では行の番地の保持（tRAH）の確かめで見える。
"""
import shutil
import sys
import unittest

import run

sys.path.insert(0, str(run.ROOT / 'tools' / 'docboard'))
sys.path.insert(0, str(run.ROOT / 'tools' / 'fabric'))
import docboard_logic as dl  # noqa: E402
import palasm  # noqa: E402

# DRC の式の 1 か所の変更（test_docboard.py と同じ）
DRC_MUTATIONS = [
    ('/BLK := /E + /S1N', '/BLK := /S1N'),
    ('/WEN := E*/S1N*RDHN', '/WEN := E*/S1N'),
    ('/PRD := /E + S1N + RDHN', '/PRD := /E + S1N + /RDHN'),
    ('/BWCN := E*/BCN*/RW', '/BWCN := E*/BCN'),
    ('/BRD := /E + BCN + /RW', '/BRD := /E + BCN'),
    ('/PDON = E*/WEN', '/PDON = /WEN'),
    ('/BWEN = E*/BWCN', '/BWEN = /BWCN'),
]

# P2A の式（tools/fabric/pal/access.pal）の 1 か所の変更と、それが何をこわすか
P2A_MUTATIONS = [
    ('/P2RN := WPHN*/P2RN + /WPHN*ABQN*/PNDN', '/P2RN := WPHN*/P2RN + /WPHN*/PNDN',
     '打ち切っても預かった答えを出す（U50 が新しい値を取る）'),
    ('/LDQN := /L2N*ABQN*S1N*S0N*PNDN*P2RN + ', '/LDQN := ', '空きのときに番地を取り込まない'),
]


def mutated_drc(old, new):
    """DRC の式の 1 か所を変えた Verilog を記録のフォルダに書き、そのパスを返す。"""
    text = dl.PAL_FILE.read_text(encoding='utf-8')
    assert text.count(old) == 1, old
    p = run.OUT / 'docboard_pal_mut.v'
    p.write_bytes(dl.verilog_source(dl.load(text.replace(old, new))).encode('utf-8'))
    return p


def mutated_p2a(old, new):
    """P2A の式の 1 か所を変えた P2A と、今の HACK の module だけの Verilog を書き、そのパスを返す。"""
    pal_dir = run.ROOT / 'tools' / 'fabric' / 'pal'
    text = (pal_dir / 'access.pal').read_text(encoding='utf-8')
    assert text.count(old) == 1, old
    p2a = [x for x in palasm.parse(text.replace(old, new), 'access.pal') if x.name == 'P2A']
    hack = [x for x in palasm.load(pal_dir / 'host.pal') if x.name == 'HACK']
    assert len(p2a) == 1 and len(hack) == 1
    src = ['`timescale 1ns / 1ns', '`default_nettype none', '', palasm.verilog_module(p2a[0]), '',
           palasm.verilog_module(hack[0]), '', '`default_nettype wire']
    p = run.OUT / 'fabric_pal_mut.v'
    p.write_bytes(('\n'.join(src) + '\n').encode('utf-8'))
    return p


class DocboardHdlTest(unittest.TestCase):
    def test_sources_exist(self):
        for s in run.SOURCES + ['docboard_pal.v']:
            self.assertTrue((run.HERE / s).exists(), s)
        self.assertTrue(run.TTL.exists())
        self.assertTrue(run.FABRIC_PAL.exists())
        self.assertEqual(dl.stale(), [])

    def test_matches_the_emulator(self):
        if run.find_sim() is None:
            self.skipTest('iverilog・vvp がない')
        if shutil.which('cargo') is None:
            self.skipTest('cargo がない')
        self.assertEqual(run.main(['--quick']), 0)
        # 式やつなぎ方を変えると食い違う（記録は上で作ったものを使う）
        for old, new in DRC_MUTATIONS:
            with self.subTest(old):
                self.assertEqual(run.main(['--no-cargo', '--pal', str(mutated_drc(old, new))]), 1)
        for old, new, what in P2A_MUTATIONS:
            with self.subTest(what):
                self.assertEqual(run.main(['--no-cargo', '--fabric-pal', str(mutated_p2a(old, new))]), 1)
        for m in dl.MUTATIONS:
            with self.subTest(m):
                self.assertEqual(run.main(['--no-cargo', '--define', 'MUT_' + m.upper()]), 1)


if __name__ == '__main__':
    unittest.main()
