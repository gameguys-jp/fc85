"""power.py と plane.py の試験（盤のファイルがなければ飛ばす。plane.py は numpy と scipy がなければ飛ばす）。"""
import pathlib
import sys
import unittest

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import power  # noqa: E402

BOARDS = {'a', 'b', 'audio', 'doc', 'dsp', 'input', 'temporal'}


class PowerTest(unittest.TestCase):
    def setUp(self):
        if set(power.board_files()) != BOARDS:
            self.skipTest('7 枚の盤がない')
        self.table = power.load_table()

    def test_every_part_on_the_boards_has_a_current(self):
        own, kinds, conns = power.survey(self.table)     # 表にない型番は SystemExit
        self.assertEqual(set(own), BOARDS)
        self.assertGreater(sum(sum(k.values()) for k in kinds.values()), 450)

    def test_daughter_boards_draw_through_their_headers(self):
        own, kinds, conns = power.survey(self.table)
        roots, parent = power.tree(conns)
        self.assertEqual(sorted(roots), ['a', 'b'])
        self.assertEqual(parent['dsp'][0], 'b')
        self.assertEqual(sorted(parent['dsp'][1]), ['J6', 'J7'])
        self.assertEqual(parent['temporal'], ('b', ['J8']))
        self.assertEqual(parent['doc'], ('b', ['J9']))
        self.assertEqual(parent['audio'], ('b', ['J10']))
        self.assertEqual(parent['input'], ('a', ['J6']))

    def test_the_plane_carries_all_the_current_to_the_inlet(self):
        try:
            import plane
        except ImportError:
            self.skipTest('numpy か scipy がない')
        r = plane.solve('a', '+5V', ['J5'], 0.5, False)
        self.assertAlmostEqual(r['pin_i'].sum(), r['total'], places=6)
        self.assertEqual(r['skipped'], [])
        # 接触の抵抗で、入口の 3 本のピンの電流はほぼ均される
        self.assertLess(r['pin_i'].max() - r['pin_i'].min(), 0.1 * r['pin_i'].mean())


if __name__ == '__main__':
    unittest.main()
