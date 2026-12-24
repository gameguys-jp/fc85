"""筐体（最終試作機）の寸法。3D の絵（case.py）と、正面の絵・四面図（assets.py）はここから作る。

単位は mm。x は正面から見て右、y は前面から後ろ、z は底から上。決めたことは docs/design/enclosure.md。
"""

W, D, H = 430.0, 310.0, 95.0                            # 外寸（DR-047）
FOOT = 7.0
BOARD = (15.0, 290.0, 15.2)                             # 組み立てた基板の左の縁、後ろの縁、A の下面

G0, G1 = 25.0, 47.0                                     # すきまの下と上。下の箱は 0..G0、上の箱は G1..H
RF, RS, YB = 12.0, 8.0, 291.5                           # すきまの面：前面からの奥まり、側面からの奥まり、背面の板の外の面

ZC = 36.0                                               # カートリッジとコントローラの端子の高さ（A と入力基板の端子）
SLOT = (25.0, 135.0)                                    # カートリッジの差込み口
EDGE = 2.4                                              # ふたの下の縁（青）の太さ
PADS = (323.0, 373.8)                                   # コントローラ A・B（入力基板の J2・J3）
RESET = 290.0
LAMP = (396.2, 397.8)                                   # 表示灯（縦の線）
POWER = (401.5, 415.5)                                  # 電源（朱）
LOGO = (25.0, 68.7, 50.0)                               # 左端、下端の高さ、幅

LID = (235.0, 415.0, 25.0, 160.0)                       # 上面の点検蓋
TOP_SLOTS = [(18.0, 192.0, 153 + 7.5 * i, 157 + 7.5 * i) for i in range(18)]      # 上面の通風口（x0, x1, y0, y1）
BACK_SLOTS = [(25.0 + 8 * i, 29.0 + 8 * i, 56.0, 86.0) for i in range(48)]        # 背面の通風口（x0, x1, z0, z1）
EXP_SIDE = (50.0, 120.0)                                # 左側面の拡張の蓋
FIN = 1.6                                               # 側面のひだの厚さ。ひだの間が吸気口
FINS = [34 + 5.4 * i for i in range(46)]                # 右側面のひだの前の縁（y）
FINS_LEFT = [y for y in FINS if y + 5.4 < EXP_SIDE[0] - 2 or y > EXP_SIDE[1] + 2]

BACK_Z = 9.0                                            # 背面の板の下の縁
EXP_BACK = (92.0, 206.0)                                # 背面の拡張用の蓋
RCA_Z, DIN_Z = BOARD[2] + 9.1, BOARD[2] + 11.9          # RCA と DIN の中心
MIDI = (('MIDI IN', 25.4 + BOARD[0]), ('MIDI OUT', 50.8 + BOARD[0]))              # 端子の並びは A の配置（DR-188）
VIDEO = 209.55 + BOARD[0]
AUDIO = (('AUDIO IN', 299.7 + BOARD[0], 315.0 + BOARD[0]), ('AUDIO OUT', 330.2 + BOARD[0], 345.4 + BOARD[0]))      # L、R
DC_IN = 408.0


def vents():
    """通風口の開口（cm²）：排気（上面、背面）と、吸気（右側面、左側面、底面の下を通れる上限）。"""
    gaps = lambda f: sum(b - a - FIN for a, b in zip(f, f[1:]) if b - a < 6) * (G1 - G0)
    return dict(top=sum((b - a) * (d - c) for a, b, c, d in TOP_SLOTS) / 100, back=sum((b - a) * (d - c) for a, b, c, d in BACK_SLOTS) / 100,
                right=gaps(FINS) / 100, left=gaps(FINS_LEFT) / 100, under=2 * (W + D) * FOOT / 100)


if __name__ == '__main__':
    v = vents()
    print('排気 %.0f cm²（上面 %.0f、背面 %.0f）' % (v['top'] + v['back'], v['top'], v['back']))
    print('吸気 右側面 %.0f、左側面 %.0f、底面は足の高さで %.0f cm² まで' % (v['right'], v['left'], v['under']))
