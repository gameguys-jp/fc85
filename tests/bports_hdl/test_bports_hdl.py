"""B 基板の HDL の模型の突き合わせの試験（Temporal RAM の部は DR-173、ADPCM・本体 DAC・音声クロックの部は DR-174）。
`py -m unittest discover -s tests/bports_hdl`。

- ファイルがそろっていて、bports_pal.v が今の式と同じこと。
- iverilog・vvp と cargo があれば、run.py --quick を回して、エミュレータの記録と全部合うこと（2 分ほど。FPGA の
  ADPCM・本体 DAC の HDL も音声の記録で、Temporal 子基板の HDL も Temporal の記録で回す。DR-243、DR-244）。続けて、PAL の式をわざと変えた模型が食い違うこと。なければ
  飛ばす。
  - Temporal：EQS を L で有効に戻す、WQ を落とさない、Temporal の解読を R/W で切らない、消去で判定を取り消さない、
    W1C の bit を取り違える、CPU の CLEAR を保たない、VBlank の立上りを見ない、HOLD の bit を取り違える、RESET で SYNC
    を消さない。PORT_RESET を覚えない（CPW）変更は、筋書きが PORT_RESET の前後で port 6・7 を使わないので、ここでは
    見えない（tools/bports の試験が縁ごとに見る）。
  - 音声：RESET の間も取り込む、UNDERRUN の W1C を 0 で消す、下位からのニブルの bit を取り違える、HIRQ の bit を
    取り違える、「置換しない」を見ない、本体 DAC の UNDERRUN を BD0 で消す、BTG の片方の向きで取り込まない、分周器が
    N＋1 で読み込む。PORT_RESET の bit 5 で SEC を消さない変更と、RESET で DIRECT を消さない変更は、筋書きが ADPCM の
    RESET の間と DIRECT でない間にしか出さないので、ここでは見えない。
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
        # ADPCM・本体 DAC・音声クロックの部（DR-174）
        for old, new in [
            ('/FD := /PH1 + PH0 + /VS2 + VS3 + ARES', '/FD := /PH1 + PH0 + /VS2 + VS3'),
            ('/UNDA*ORQ + /ASTN*BD8', '/UNDA*ORQ + /ASTN*/BD8'),
            ('/N3 := FD*/SEC*REPL*/LOWF + FD*/SEC*/REPL*LOWF*/D3', '/N3 := FD*/SEC*REPL*/LOWF + FD*/SEC*/REPL*LOWF*/D2'),
            ('/HIRQ := /RSTN + /ACTN*/BD5', '/HIRQ := /RSTN + /ACTN*/BD4'),
            ('/REPL = ORQ + NOREP', '/REPL = ORQ'),
            ('RESN*/UNDDN*/BD8', 'RESN*/UNDDN*/BD0'),
            ('/LDDN := /WPHN*BS2*/BS3*/DIRECT*ORQD + /WPHN*/BS2*BS3*/DIRECT*ORQD + ',
             '/LDDN := /WPHN*BS2*/BS3*/DIRECT*ORQD + '),
            ('/LOADN = /Q11*/Q10*/Q9*/Q8*/Q7*/Q6*/Q5*/Q4*/Q3*/Q2*/Q1*Q0 + /RESN',
             '/LOADN = /Q11*/Q10*/Q9*/Q8*/Q7*/Q6*/Q5*/Q4*/Q3*/Q2*/Q1*/Q0 + /RESN'),
        ]:
            with self.subTest(old):
                pal = mutated_pal(old, new)
                self.assertEqual(run.main(['--no-cargo', '--part', 'audio', '--pal', str(pal), 'random_audio']), 1)


if __name__ == '__main__':
    unittest.main()
