"""筐体の寸法の試験。`python -m unittest discover -s tools/design`（リポジトリの根で）。

絵の突き合わせは shapely がなければ飛ばす。3D の絵は Blender が要るので、ここでは描かない。
"""

import importlib.util
import os
import pathlib
import re
import sys
import unittest

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import case_dims as c  # noqa: E402

READY = all(importlib.util.find_spec(m) for m in ('numpy', 'shapely'))


class Dims(unittest.TestCase):
    def test_openings(self):
        # 排気と吸気は、どちらも約 150〜200 cm²（DR-221、enclosure.md §01）
        v = c.vents()
        self.assertTrue(150 <= v['top'] + v['back'] <= 200, v)
        self.assertTrue(150 <= v['right'] + v['left'] + v['under'] <= 200, v)

    def test_front_fits_the_gap(self):
        self.assertTrue(c.G0 < c.ZC - 7 and c.ZC + 7 < c.G1)
        spans = [c.SLOT, (c.RESET - 3.2, c.RESET + 3.2), *((x - 19.1, x + 19.1) for x in c.PADS), c.LAMP, c.POWER, (c.W - c.RS, c.W)]
        for a, b in zip(spans, spans[1:]):
            self.assertLess(a[1], b[0])

    def test_top_is_balanced(self):
        # 通風口と点検蓋は、上面の中心をはさんで向かい合う（1 列の間隔の分まで）
        x0, x1 = c.TOP_SLOTS[0][0], c.TOP_SLOTS[0][1]
        y0, y1 = c.TOP_SLOTS[0][2], c.TOP_SLOTS[-1][3]
        for a, b in ((x0, c.W - c.LID[1]), (x1, c.W - c.LID[0]), (y0, c.D - c.LID[3]), (y1, c.D - c.LID[2])):
            self.assertAlmostEqual(a, b, delta=7.5)

    def test_midi_ports_follow_the_board(self):
        src = (HERE.parent / 'schematic' / 'boards' / 'a_place.py').read_text(encoding='utf-8')
        for ref, (_, x) in zip(('J9', 'J10'), c.MIDI):
            self.assertAlmostEqual(float(re.search(rf"pk\.put\('{ref}', ([\d.]+)", src)[1]) + c.BOARD[0], x)


@unittest.skipUnless(READY, 'numpy と shapely がない')
class Drawings(unittest.TestCase):
    def test_drawings_are_current(self):
        import assets
        for name, s in (('front-panel', assets.panel()), ('enclosure', assets.outline())):
            self.assertEqual((assets.IMG / f'{name}.svg').read_text(encoding='utf-8'), s, 'py tools/design/assets.py で作り直す')


if __name__ == '__main__':
    unittest.main()
