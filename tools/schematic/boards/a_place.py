"""A 基板の配置（pcb.md §05 の 7。place.py が読む）。

盤は 400×270 mm、4 層（board.md §02）。局所の座標は盤の左上が原点で、上の縁が筐体の後ろ、下の縁が前。
端子の位置は board.md §04：
- 背面（上の縁）：左に MIDI IN・OUT（DIN 5 ピン）、中ほどに映像 OUT、右に Audio IN・LINE OUT（RCA）と電源の端子。
  音声子基板へのケーブル J16 は RCA の後ろ。
- 前面（下の縁）：左寄りにカートリッジ（J7。代わりの 2×30）、右寄りに入力基板（J6。入力基板の下面のソケットが差さる）。
  入力基板のヘッダの位置は、入力基板の定義のソケットから写す（B の子基板と同じ決まり。b_place.py）。
  前面の右端のリセットと表示灯へのケーブル J18・J19 は、入力基板の右の細い所。
- 左の側面：拡張（J8。代わりの 2×40）。
- B とのケーブル J1–J4 は、B と同じ位置の横の列（b_place.py）。
- 差したカートリッジは A と B の間に入るので、カートリッジの下（前の左）には部品を置かない [V]。
  入力基板の下は低い部品（ソケットの DIP、セラミックのコンデンサ、抵抗）だけ。

IC は回路図のシートごとに Packer で詰める（11.43 mm の列、パスコンは IC の下）。68000 と ACRTC（DIP-64）は寝かせて置く：
- 端子とケーブル → 左の中ほど（拡張と J1・J2 の近く）。PC900 と 4558 は端子のそば。
- CPU とクロック → 中ほどの左（68000）と、カートリッジと入力基板の間。
- Main RAM・Staging RAM と文字 ROM → 後ろの左。
- ACRTC とブリッジ・VRAM → 中ほどの右。表示とエンコーダ → 後ろの右（映像 OUT の近く）。あふれは入力基板の下。
"""
from placegrid import Packer, decaps, hole_box, improve, layout_of

W, H = 400.0, 270.0
OX, OY = 25.4, 25.4

INPUT = (195.0, 170.0)               # 入力基板の左上（190×100。前の縁を A の前の縁にそろえ、右端の 15 mm を空ける）
CART = (18.0, 172.0, 112.0, 270.0)   # カートリッジが入る所


def _holes():
    hs = {'H1': (4.445, 4.445), 'H2': (395.555, 4.445), 'H3': (4.445, 265.555), 'H4': (395.555, 265.555)}
    k = 5
    for hx, hy in layout_of('input').HOLES.values():
        hs[f'H{k}'] = (round(INPUT[0] + hx, 4), round(INPUT[1] + hy, 4))
        k += 1
    return hs


HOLES = _holes()
REGIONS = {'カートリッジ': CART, '入力基板': (INPUT[0], INPUT[1], INPUT[0] + 190, INPUT[1] + 100)}

TERM = ['U75', 'U76', 'U77', 'U78', 'U79', 'U80', 'U81']
CPU = ['U202', 'U203', 'U3', 'U4', 'U5', 'U6', 'U7', 'U1', 'U2', 'U8', 'U9', 'U10', 'U11', 'U12', 'U13', 'U18', 'U19',
       'U20', 'U21', 'U22']
MAIN = ['U23', 'U14', 'U15', 'U16', 'U17', 'DL1'] + [f'U{i}' for i in range(25, 41)]
STAGING = ['U41', 'U42', 'U61', 'U62', 'U63', 'U64', 'U65'] + [f'U{i}' for i in range(43, 61)] + \
          [f'U{i}' for i in range(66, 75)]
# 負荷を分ける緩衝器（DR-203）。相手のピンは 68000 の番地とデータの端に集まるので、68000 の右の端のすぐ下に、
# 相手の重心の x の順に並べる。16 MHz の発振器 X1 は U97（C16 の緩衝）の下（DR-211）
BUF = ['U96', 'U97', 'U95', 'U98']
ACRTC = ['U82', 'U83', 'U84', 'U85', 'U86', 'U87', 'U88', 'U89', 'U90', 'U91', 'U92', 'U93', 'U94']
VRAM = ['U101', 'U102', 'U103', 'U104', 'U105', 'U106', 'U107', 'U108', 'U109'] + [f'U{i}' for i in range(110, 126)]
DISP = [f'U{i}' for i in range(131, 164)] + ['X2']

BACK_L = (0.5, 14.5, 200.0, 104.0)
BACK_R = (200.0, 14.5, 399.5, 104.0)
FRONT_L = (8.0, 117.0, 200.0, 269.5)       # カートリッジの所は予約で避ける
FRONT_R = (200.0, 117.0, 384.5, 269.5)     # 入力基板の下を含む


def layout(court, pads=None, fp=None):
    pk = Packer(court, decaps('a'))
    for hx, hy in HOLES.values():
        pk.reserve(hole_box(hx, hy), '穴')
    pk.reserve(CART, 'カートリッジ')

    # 端子
    pk.put('J9', 25.4, 12.1, 180)        # MIDI IN
    pk.put('J10', 50.8, 12.1, 180)       # MIDI OUT
    pk.put('J11', 209.55, 11.25, 180)    # 映像 OUT
    for k, ref in enumerate(('J12', 'J13', 'J14', 'J15')):   # Audio IN L・R、LINE OUT L・R
        pk.put(ref, 299.72 + 15.24 * k, 11.25, 180)
    pk.put('J5', 361.95, 10.16, 0)       # 電源
    pk.put('J16', 299.72, 22.86, 90)     # 音声子基板へ
    pk.taken = [t for t in pk.taken if t[1] != 'カートリッジ']
    pk.put('J7', 25.4, 266.7, 90)        # カートリッジ（前の縁）
    pk.reserve(CART, 'カートリッジ')
    pk.put('J8', 3.81, 132.08, 0)        # 拡張（左の側面）
    x, y, r = layout_of('input').layout()['J1']
    pk.put('J6', INPUT[0] + x, INPUT[1] + y + 2.54, 90)
    for ref, x in (('J1', 12.7), ('J2', 86.36), ('J3', 160.02), ('J4', 299.72)):
        pk.put(ref, x, 110.49, 90)
    pk.put('J18', 392.71, 238.76, 0)     # リセットのスイッチへ
    pk.put('J19', 392.71, 248.92, 0)     # 表示灯へ

    def with_caps(refs):          # 流し込む IC のパスコンをすぐ後ろに
        return [x for r in refs for x in [r] + pk.caps.get(r, [])]

    # 端子のそばの小さい部品
    left = pk.flow(with_caps(['U206', 'R24', 'R25', 'R26', 'R27', 'D2']), (8.0, 15.0, 80.0, 40.0))
    left += pk.pack(['U207'], (320.0, 26.0, 356.0, 60.0))
    left += pk.flow(['R28', 'R29', 'R30', 'R31', 'C11', 'C12', 'C13', 'C14', 'C19', 'C20', 'NT1'], (290.0, 26.0, 356.0, 60.0))
    left += pk.flow(['C15', 'C16', 'C17', 'C18'], (356.0, 18.0, 399.5, 60.0))
    assert not left, left

    # 寝かせる DIP-64
    pk.put('U201', 114.3, 144.78, 90)    # 68000
    pk.put('U204', 205.74, 144.78, 90)   # ACRTC
    for ic, x0 in (('U201', 114.3), ('U204', 205.74)):
        for k, c in enumerate(pk.caps[ic]):
            pk.put(c, x0 + 10.16 + 20.32 * k, 148.59)

    # 表示とエンコーダのアナログの部品は映像 OUT のそばに先に置く
    disp = ['U205', 'U208', 'Q1', 'DL2', 'C21', 'C3', 'C10', 'C4', 'C5', 'C6', 'C7', 'C8', 'C9', 'C1', 'C2', 'RN5', 'RN6'] + \
           [f'R{i}' for i in range(1, 21)] + ['JP1', 'J17']
    rest = pk.flow(with_caps(disp), (172.0, 15.0, 290.0, 60.0))

    # 緩衝器を 68000 の右の端の下に（列は 11.43 mm、パスコンは IC の下）
    for ref, px in [(r, 153.67 + 11.43 * k) for k, r in enumerate(BUF)] + [('X1', 163.83)]:
        py, ic, spots, whole = pk._first_free(ref, px, 150.0, 269.5)
        pk.put(ref, px, py)
        for c, cx, cy, cb in spots:
            pk.put(c, cx, cy)
    left = pk.flow(['RN7', 'R32'], (150.0, 150.0, 200.0, 220.0))
    assert not left, left

    left = pk.pack(TERM + CPU, FRONT_L)
    left = pk.pack(left + MAIN + STAGING, BACK_L)
    left = pk.pack(left + DISP, BACK_R)
    left = pk.pack(left + ACRTC + VRAM, FRONT_R)
    for area in (FRONT_L, BACK_L, BACK_R):
        left = pk.pack(left, area)
    if left:
        print(f'入らない IC {len(left)}：{left}')
    # 列ごとに IC を縦へ広げ、IC の間を横の線の通り道にする（b_place.py と同じ。LOG-53）
    for area in (FRONT_L, BACK_L, BACK_R, FRONT_R):
        pk.spread(area)

    # CPU のまわりの部品（電源投入のリセット、引上げ）
    rest += ['C22', 'D1', 'R21', 'R22', 'R23', 'RN1', 'RN2', 'RN3', 'RN4']
    for area in (FRONT_L, FRONT_R, BACK_R, BACK_L):
        rest = pk.flow(rest, area)
    if rest:
        print(f'入らない部品 {len(rest)}：{rest}')
    if not (pads and fp):
        return pk.P
    # 詰めたあと、同じ形の IC どうしを入れ替えて、組の中のバスが横に長く走らないようにする（b_place.py と同じ。LOG-53）。
    # 端子のそばの IC、発振器、遅延線は動かさない
    caps = decaps('a')
    keep = {'X1', 'X2', 'DL1'}
    movable = [r for r in CPU + MAIN + STAGING + ACRTC + VRAM + DISP if r not in keep]
    return improve(pk.P, 'a', pads, movable, caps, key=lambda r: (fp(r), tuple(fp(c) for c in caps.get(r, []))))
