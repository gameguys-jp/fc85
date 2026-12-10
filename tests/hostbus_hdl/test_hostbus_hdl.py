"""HDL の模型の突き合わせの試験。`py -m unittest discover -s tests/hostbus_hdl`。

- 記録の番地の変換（WSL のパス）と、ファイルがそろっていること。
- iverilog・vvp と cargo があれば、run.py --quick を回して、エミュレータの記録と全部合うこと（数十秒〜数分）。
  続けて、PAL の式をわざと変えた模型（見張りの満了を bit 7 だけで見る、リフレッシュの始まりで CPU の RAS の
  休みを見ない、Fabric の書込みの緩衝器を q3 で戻す、文字 ROM から FD への緩衝器を 1 縁で戻す、入出力の部の
  書込みの DTACK を出さない、RESET で保留を消さない、DSP のプログラムの窓で B 基板への緩衝器を開かない、
  STATUS の bit 2 を逆にする）が食い違うこと。なければ飛ばす。
"""
import shutil
import sys
import unittest

import run

sys.path.insert(0, str(run.ROOT / 'tools' / 'hostbus'))
sys.path.insert(0, str(run.ROOT / 'tools' / 'staging'))
sys.path.insert(0, str(run.ROOT / 'tools' / 'input'))
import hostbus_logic as hb  # noqa: E402
import input_logic as inp  # noqa: E402
import staging_logic as stg  # noqa: E402


def mutated_pal(old, new, mod=hb, name='hostbus_pal_mut.v'):
    """式の 1 か所を変えた PAL から Verilog を作り、記録のフォルダに書いてそのパスを返す。"""
    text = mod.PAL_FILE.read_text(encoding='utf-8')
    assert old in text, old
    pals = {p.name: p for p in mod.palasm.parse(text.replace(old, new))}
    p = run.OUT / name
    p.write_bytes(mod.verilog_source(pals).encode('utf-8'))
    return p


class HostBusHdlTest(unittest.TestCase):
    def test_wsl_path(self):
        self.assertEqual(run.wsl_path(r'C:\a b\c.v'), '/mnt/c/a b/c.v')
        self.assertEqual(run.wsl_path(r'F:\x'), '/mnt/f/x')

    def test_sources_exist(self):
        for s in run.SOURCES + ['hostbus_pal.v', 'staging_pal.v', 'input_pal.v']:
            self.assertTrue((run.HERE / s).exists(), s)

    def test_matches_the_emulator(self):
        if run.find_sim() is None:
            self.skipTest('iverilog・vvp がない')
        if shutil.which('cargo') is None:
            self.skipTest('cargo がない')
        self.assertEqual(run.main(['--quick']), 0)
        # 式を変えると食い違う（記録は上で作ったものを使う）
        for old, new, names in [
            ('WD7*WD10*WCLN*RESN', 'WD7*WCLN*RESN', ['random_watchdog']),
            ('/RFBN := /CLK8*/RFQN*RASCN*RFBN*RESN', '/RFBN := /CLK8*/RFQN*RFBN*RESN', ['random_hsync']),
        ]:
            with self.subTest(old):
                pal = mutated_pal(old, new)
                self.assertEqual(run.main(['--no-cargo', '--pal', str(pal)] + names), 1)
        for old, new in [
            ('/FWBN := /CLK8*/F0*/F1*/RQ0N*OPW + CLK8*F0*/FWBN', '/FWBN := /CLK8*/F0*/F1*/RQ0N*OPW'),
            ('/RBOEN := /CLK8*/F0*/RQ9N + /RBOEN*CLK8', '/RBOEN := /CLK8*/F0*/RQ9N'),
        ]:
            with self.subTest(old):
                pal = mutated_pal(old, new, stg, 'staging_pal_mut.v')
                self.assertEqual(run.main(['--no-cargo', '--stg-pal', str(pal), 'random_fabric']), 1)
        for old, new in [
            # DR-214 の後、書込みの DTACK は 74S74 の WQF（PAL の外）なので、STATUS の 74S257 の許可を変える
            ('/SENN = /ZRN*A4*A3', '/SENN = /ZRN*A4'),
            ('/FA := /RSTN + /EQAN*/FA', '/FA := /EQAN*/FA'),
            (' + /PRGSN + /ASN*/A23', ' + /ASN*/A23'),
            ('/D2 = /A1*IRQ5N + A1', '/D2 = /A1*/IRQ5N + A1'),
        ]:
            with self.subTest(old):
                pal = mutated_pal(old, new, inp, 'input_pal_mut.v')
                self.assertEqual(run.main(['--no-cargo', '--inp-pal', str(pal), 'random_input']), 1)


if __name__ == '__main__':
    unittest.main()
