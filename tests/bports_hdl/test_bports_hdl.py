"""B 基板の Temporal RAM の部の HDL の模型の突き合わせの試験（DR-173）。`py -m unittest discover -s tests/bports_hdl`。

- ファイルがそろっていて、bports_pal.v が今の式と同じこと。
- iverilog・vvp と cargo があれば、run.py --quick を回して、エミュレータの記録と全部合うこと（1 分ほど）。続けて、
  PAL の式をわざと変えた模型が食い違うこと（EQS を L で有効に戻す、WQ を落とさない、Temporal の解読を R/W で切らない、
  消去で判定を取り消さない、W1C の bit を取り違える、CPU の CLEAR を保たない、VBlank の立上りを見ない、HOLD の bit を
  取り違える、RESET で SYNC を消さない）。なければ飛ばす。PORT_RESET を覚えない（CPW）変更は、筋書きが PORT_RESET の
  前後で port 6・7 を使わないので、ここでは見えない（tools/bports の試験が縁ごとに見る）。
"""
import shutil
import sys
import unittest

import run

sys.path.insert(0, str(run.ROOT / 'tools' / 'bports'))
import bports_logic as bl  # noqa: E402


def mutated_pal(old, new):
    """式の 1 か所を変えた PAL から Verilog を作り、記録のフォルダに書いてそのパスを返す。"""
    text = bl.PAL_FILE.read_text(encoding='utf-8')
    assert text.count(old) == 1, old
    pals = {p.name: p for p in bl.palasm.parse(text.replace(old, new))}
    p = run.OUT / 'bports_pal_mut.v'
    p.write_bytes(bl.verilog_source(pals).encode('utf-8'))
    return p


class BportsHdlTest(unittest.TestCase):
    def test_sources_exist(self):
        for s in run.SOURCES + ['bports_pal.v']:
            self.assertTrue((run.HERE / s).exists(), s)
        self.assertTrue(run.TTL.exists())
        self.assertEqual(bl.stale(), [])

    def test_matches_the_emulator(self):
        if run.find_sim() is None:
            self.skipTest('iverilog・vvp がない')
        if shutil.which('cargo') is None:
            self.skipTest('cargo がない')
        self.assertEqual(run.main(['--quick']), 0)
        # 式を変えると食い違う（記録は上で作ったものを使う）
        for old, new in [
            ('/EQS := /WPHN*EQN', '/EQS := /WPHN*/EQN'),
            ('/WQ := WQ*PH1*PH0 + ', '/WQ := '),
            ('/RTCN = /ASN*/Y4N*Z1*Z2*/A4*RW*A2*/A1', '/RTCN = /ASN*/Y4N*Z1*Z2*/A4*A2*/A1'),
            ('/CWN := IW*CLRWN*CLRRN*TCN + IW*CLRWN*CLRRN*/BD0', '/CWN := IW*TCN + IW*/BD0'),
            ('RESN*/OVRN*/BD0*/BD8', 'RESN*/OVRN*/BD0*/BD9'),
            ('/PCLRN := /TCN*BD0 + WPHN*/PCLRN', '/PCLRN := /TCN*BD0'),
            ('/VB2N := /WPHN*VB1 + WPHN*/VB2N', '/VB2N := VB1'),
            ('/HOLD := /RSTN + /TCN*/BD3', '/HOLD := /RSTN + /TCN*/BD2'),
            ('/SYNC := /RSTN + /TCN*/BD1', '/SYNC := /TCN*/BD1'),
        ]:
            with self.subTest(old):
                pal = mutated_pal(old, new)
                self.assertEqual(run.main(['--no-cargo', '--pal', str(pal), 'random_temporal']), 1)


if __name__ == '__main__':
    unittest.main()
