"""Data Fabric の PAL の式の試験。`py -m unittest discover -s tools/fabric`。

- 式（pal/*.pal）がピンと項に収まり、仕様の定義と同じ値を出す。順序と状態の式（seq.pal）は、
  チャネルの段階とトリガの状態と AOP をここで確かめ、全体はエミュレータの試験 fabric_lockstep で確かめる。
- 生成した Rust（emulator/crates/board/src/fabric_pal.rs）が、今の式から作り直したものと同じ。
- docs/spec/fabric.md の式のコードブロックが pal/*.pal と同じ。
"""
import unittest

import fabric_logic as fl
import palasm


class FabricLogicTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.pals = fl.load_pals()

    def test_equations_follow_the_spec(self):
        self.assertEqual(fl.check_all(self.pals), 61056)

    def test_generated_rust_is_current(self):
        want = fl.rust_source(self.pals)
        have = fl.RUST_OUT.read_bytes().decode('utf-8')
        self.assertEqual(have, want, f'作り直す：{fl.REGEN}')

    def test_generated_verilog_is_current(self):
        want = fl.verilog_source(self.pals)
        have = fl.VERILOG_OUT.read_bytes().decode('utf-8')
        self.assertEqual(have, want, f'作り直す：{fl.REGEN_V}')

    def test_verilog_modules_have_the_pins(self):
        # 組合せの出力の 1 つと、登録出力・3 ステートの出力の形を確かめる（値は tests/fabric_hdl の突き合わせ）。
        p = palasm.parse('; X (PAL16R4A)  試し\n'
                         'PIN CK A B C D E F G H GND GND Q1 Q2 R1 R2 R3 R4 Q3 Q4 VCC\n'
                         '/R1 := A*/B + R2\n/R2 := C\n/R3 := D\n/R4 := E\n'
                         '/Q1 = R1*F\nIF (G) /Q2 = /H\n')[0]
        v = palasm.verilog_module(p)
        self.assertIn('module pal_x #(', v)
        self.assertIn("parameter INIT_R1 = 1'b1,", v)
        self.assertIn('input  wire clk,', v)
        self.assertIn('output wire R1,', v)
        self.assertIn("R1_q <= ~(1'b0\n" + ' ' * 16 + '| (A & ~B)\n' + ' ' * 16 + '| (R2)\n', v)
        self.assertIn("assign Q2 = (G) ? Q2_v : 1'bz;", v)
        self.assertIn('    assign Q1 = ~(1\'b0\n        | (R1 & F)\n    );', v)
        self.assertIn('input  wire Q3,', v)   # 式のない I/O のピンは入力（使わない入力も口にする）
        rom = palasm.verilog_rom('prom_t', '試し', list(range(256)))
        self.assertIn("8'hFF: v = 8'hFF;", rom)

    def test_fabric_md_shows_the_burned_equations(self):
        self.assertEqual(fl.stale(), [])

    def test_fit_checks_reject_what_does_not_fit(self):
        base = '; X (PAL16L8A)\nPIN A B C D E F G H I GND J O1 NC NC NC NC NC NC O2 VCC\n'
        # 積が 8 個
        eq = '/O1 = ' + ' + '.join(['A*B'] * 7 + ['C']) + '\n/O2 = A\n'
        with self.assertRaises(palasm.PalError):
            palasm.parse(base + eq)
        # 帰還のない出力（ピン 12）を入力に使う
        with self.assertRaises(palasm.PalError):
            palasm.parse(base + '/O1 = A\n/O2 = O1\n')
        # 登録出力の式を組合せの PAL に書く
        with self.assertRaises(palasm.PalError):
            palasm.parse(base + '/O1 := A\n/O2 = A\n')
        # 収まるもの
        palasm.parse(base + '/O1 = A*/B + C\n/O2 = D\n')


if __name__ == '__main__':
    unittest.main()
