"""映像の部の HDL の模型の突き合わせの試験（DR-167、DR-168）。`py -m unittest discover -s tests/video_hdl`。

- ファイルがそろっていて、video_pal.v が今の式と同じこと。
- iverilog・vvp と cargo があれば、run.py --quick を回して、エミュレータの記録と全部合うこと（2〜3 分）。続けて、
  PAL の式をわざと変えた模型が食い違うこと。VRAM の側と出力段（描画の読出しの緩衝器を 1 立上りで戻す、HSD の
  1 と 2 の取込みを入れ替える、BLINK1 を見ない、DIRECT の書込みで DK を立てない、LINE_CMP の一致を逆に見る、
  VBlank を逆に取る）と、ブリッジ（DACK を FSD を待たずに出す、ラッチを閉じたまま保たない、CQ を FSD の間にも
  立てる、書込みの緩衝器を AS↑ で閉じる、バイトの読出しも選ぶ）。なければ飛ばす。
"""
import shutil
import sys
import unittest

import run

sys.path.insert(0, str(run.ROOT / 'tools' / 'video'))
import video_logic as vl  # noqa: E402


def mutated_pal(old, new):
    """式の 1 か所を変えた PAL から Verilog を作り、記録のフォルダに書いてそのパスを返す。"""
    text = vl.PAL_FILE.read_text(encoding='utf-8')
    assert old in text, old
    pals = {p.name: p for p in vl.palasm.parse(text.replace(old, new))}
    p = run.OUT / 'video_pal_mut.v'
    p.write_bytes(vl.verilog_source(pals).encode('utf-8'))
    return p


class VideoHdlTest(unittest.TestCase):
    def test_sources_exist(self):
        for s in run.SOURCES + run.BRIDGE_SOURCES + ['video_pal.v']:
            self.assertTrue((run.HERE / s).exists(), s)
        self.assertTrue(run.TTL.exists())
        self.assertEqual(vl.stale(), [])

    def test_matches_the_emulator(self):
        if run.find_sim() is None:
            self.skipTest('iverilog・vvp がない')
        if shutil.which('cargo') is None:
            self.skipTest('cargo がない')
        self.assertEqual(run.main(['--quick']), 0)
        # 式を変えると食い違う（記録は上で作ったものを使う）
        for old, new in [
            ('/BUFN := P2*/P1*P0*MRD*/DRAW*HSYNC + /BUFN*P2*P1', '/BUFN := P2*/P1*P0*MRD*/DRAW*HSYNC'),
            ('HSD1*/HSD0*/W1N + /HSD1*HSD0*/W2N', 'HSD1*/HSD0*/W2N + /HSD1*HSD0*/W1N'),
            ('/FA3 = /FSN*/BA3 + FSN*BLINK1 + ', '/FA3 = /FSN*/BA3 + '),
            ('/DKN := /WBN*/DIRECT + TK*/CP + ', '/DKN := /WBN*/DIRECT + '),
            ('RSTN*HB*/HBQ*EN1*/EQN', 'RSTN*HB*/HBQ*EN1*EQN'),
            ('/VB := HSQ*/HSYNC*/DLN', '/VB := HSQ*/HSYNC*DLN'),
        ]:
            with self.subTest(old):
                pal = mutated_pal(old, new)
                self.assertEqual(run.main(['--no-cargo', '--part', 'video', '--pal', str(pal), 'random_display2']), 1)
        # ブリッジ
        for old, new in [
            ('/FON := /DKFN*/FSN*/FSDN', '/FON := /DKFN*/FSN'),
            ('/RL := /FON*/OPW*DTS + /RL*/RHN', '/RL := /FON*/OPW*DTS'),
            ('/CLK8*/ASN*/SELN*FSN*FSDN + CLK8*/CQN', '/CLK8*/ASN*/SELN*FSN + CLK8*/CQN'),
            ('/CBN = /CQN*/ASN + /CQN*/WQN', '/CBN = /CQN*/ASN'),
            ('/WINN*Z1*Z2*/UDSN*/LDSN', '/WINN*Z1*Z2*/UDSN'),
        ]:
            with self.subTest(old):
                pal = mutated_pal(old, new)
                self.assertEqual(run.main(['--no-cargo', '--part', 'bridge', '--pal', str(pal), 'random_bridge2']), 1)


if __name__ == '__main__':
    unittest.main()
