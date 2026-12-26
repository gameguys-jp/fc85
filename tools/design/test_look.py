"""内蔵の画面のデータの試験。`python -m unittest discover -s tools/design`（リポジトリの根で）。

numpy と shapely がなければ飛ばす。エミュレータの画面との突き合わせは check_screens.py。
"""

import importlib.util
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
READY = all(importlib.util.find_spec(m) for m in ("numpy", "shapely"))


@unittest.skipUnless(READY, "numpy と shapely がない")
class LookData(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        import look
        cls.look = look

    def test_generated_file_is_current(self):
        text, most = self.look.generate()
        self.assertEqual(self.look.OUT.read_text(encoding="utf-8"), text, "py tools/design/look.py で作り直す")
        self.assertLessEqual(most, 128)                 # 1 フレームに収まる量（LOG-131）

    def test_rectangles_rebuild_the_picture(self):
        # 矩形の列を前の段に塗ると、次の段になる
        look = self.look
        prev = look.boot(0).a
        for i in range(1, look.BOOT_STEPS + 1):
            want, got = look.boot(i).a, prev.copy()
            for c, group in look.rects(prev, want):
                for x0, y0, x1, y1 in group:
                    got[y0:y1 + 1, x0:x1 + 1] = c
            self.assertTrue((got == want).all(), i)
            prev = want

    def test_company_name_is_mojibake(self):
        # 「株式会社〓〓〓〓」の JIS の 2 バイトの列（切替えの符号を除く）
        raw = "株式会社〓〓〓〓".encode("iso2022_jp")
        self.assertEqual(raw[3:-3].decode("ascii"), self.look.MOJI)

    def test_product_name_is_mojibake(self):
        # 「メディオトロン」を社名と同じ決まりで読む（DR-289）
        raw = "メディオトロン".encode("iso2022_jp")
        self.assertEqual(raw[3:-3].decode("ascii"), self.look.NAME)

    def test_screens_use_drawn_glyphs(self):
        for name, (screen, _) in self.look.pictures().items():
            for _, _, s, _ in screen.items:
                self.assertFalse([ch for ch in s if ch not in self.look.FONT], name)


if __name__ == "__main__":
    unittest.main()
