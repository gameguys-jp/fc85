"""DSP 子基板の HDL の模型の突き合わせの試験（DR-176）。`py -m unittest discover -s tests/dspboard_hdl`。

- ファイルがそろっていて、dspboard_pal.v が今の式と同じこと。
- iverilog・vvp と cargo があれば、run.py --quick を回して、エミュレータの記録と全部合うこと（15 秒ほど）。続けて、
  PAL の式をわざと変えた模型が食い違うこと。なければ飛ばす。
  - ここで見えない変更：74LS245 を PRGBUS で切らない（PSEN が PG を含むので、違うのは RESET を 0 に書いてから PG が
    下がるまでで、規約で禁じる窓）、IN 3 の間も INT を出す（INT の変わり目は「近」で比べない）、BIO で SI の保留を
    隠さない（OUT 1 の後の BIO は「近」）、RS の間もポートのストローブを出す（RS の間の DSP は WE も DEN も出さない）。
    どれも tools/dspboard の試験が縁ごとに見る。
"""
import shutil
import sys
import unittest

import run

sys.path.insert(0, str(run.ROOT / 'tools' / 'dspboard'))
import dspboard_logic as dl  # noqa: E402

# 式の 1 か所の変更と、それが何をこわすか
MUTATIONS = [
    ('/VSELN = /ASN*/Y2N*Z1*Z2*/A4 + /ASN*/PRGSN*PG', '/VSELN = /ASN*/Y2N*Z1*Z2*/A4 + /ASN*/PRGSN',
     'プログラムの窓を PRGBUS で切らない'),
    ('A1*/OR3', 'A1*/IR4', 'STATUS の bit を取り違える'),
    ('/RCS2N = PRGN*/ZA*/WE + PRGN*/ZB*/WE', '/RCS2N = PRGN*/ZA + PRGN*/ZB', 'TBLW で RAM を番地だけで選ぶ'),
    ('/PRGN*/PSEN*RW', '/PRGN*/PSEN', '68000 の書込みの間ずっと RAM を選ぶ'),
    ('/R0N = /DEN*/A2*/A1*/A0*RSN', '/R0N = /DEN*/A2*/A1*A0*RSN', 'IN 0 の番地を取り違える'),
    ('/BIO := /BS1*/BS0*OR3', '/BIO := /BS1*/BS0*IR4', 'BIOSEL 0 で入力でなく出力を見る'),
    ('/TICK := /RSN + /TICK*/TKS + /TICK*TKP + R2D*/TKS + R2D*TKP',
     '/TICK := /RSN + /TICK*/TKS + /TICK*TKP + R2D*/TKS + R2D*TKP + /DEN*/A2*A1*/A0', '拍のラッチを IN 2 の縁ですぐ消す'),
    ('/TICK := /RSN + /TICK*/TKS + /TICK*TKP + R2D*/TKS + R2D*TKP', '/TICK := /RSN + /TICK*/TKS + /TICK*TKP',
     '拍のラッチを消さない'),
    ('/WQ := WQ*PH1*PH0 + ', '/WQ := ', 'WQ を落とさない'),
    (' + PH1*PH0*ASQ*/VSELN*/UDSN*/LDSN*/WQ*RW*PSEN*A2*A1', '', '応答の読出しにストローブを出さない'),
    ('/SC2 := PSEN', '/SC2 := /PSEN', 'SC の符号を取り違える'),
    ('/RSN := RS1 + /RSN*/PRGN + /RSN*/C2', '/RSN := RS1 + /RSN*/PRGN', 'RS を 5 サイクルより短くする'),
    ('/PRGN := RS1*/RSN*C2*C1', '/PRGN := RS1*/RSN*C2', 'PRGBUS を早く出す'),
]


def mutated_pal(old, new):
    """式の 1 か所を変えた PAL から Verilog を作り、記録のフォルダに書いてそのパスを返す。"""
    text = dl.PAL_FILE.read_text(encoding='utf-8')
    assert text.count(old) == 1, old
    p = run.OUT / 'dspboard_pal_mut.v'
    p.write_bytes(dl.verilog_source(dl.load(text.replace(old, new))).encode('utf-8'))
    return p


class DspboardHdlTest(unittest.TestCase):
    def test_sources_exist(self):
        for s in run.SOURCES + ['dspboard_pal.v']:
            self.assertTrue((run.HERE / s).exists(), s)
        self.assertTrue(run.TTL.exists())
        self.assertEqual(dl.stale(), [])

    def test_matches_the_emulator(self):
        if run.find_sim() is None:
            self.skipTest('iverilog・vvp がない')
        if shutil.which('cargo') is None:
            self.skipTest('cargo がない')
        self.assertEqual(run.main(['--quick']), 0)
        # 式を変えると食い違う（記録は上で作ったものを使う）
        for old, new, what in MUTATIONS:
            with self.subTest(what):
                pal = mutated_pal(old, new)
                self.assertEqual(run.main(['--no-cargo', '--pal', str(pal), 'random_dsp']), 1)


if __name__ == '__main__':
    unittest.main()
