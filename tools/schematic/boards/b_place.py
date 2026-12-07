"""B 基板の配置（pcb.md §05 の 7。place.py が読む）。

盤は 400×270 mm、4 層（board.md §02）。局所の座標は盤の左上が原点で、上の縁が筐体の後ろ、下の縁が前。

子基板 4 枚の場所（B の上の約 25 mm。board.md §02）：
- Temporal（210×128）は後ろの左、音声（130×100）は後ろの右、DSP（240×140）は前の左、DOC（150×140）は前の右。
  Temporal の左上の穴は B の左後ろの隅の穴と、音声の右上の穴は B の右後ろの隅の穴と共にする（重ねのスペーサ）。
- 子基板のヘッダ（J6・J7 が DSP、J8 が Temporal、J9 が DOC、J10 が音声）は、子基板の定義のソケットの位置から写す。
  ソケットは子基板の下面に返すとき、1 番を元の 1 番の 2.54 mm 下に置き、奇数の列が下、偶数の列が上になる向きにする
  （B のピンヘッダの回転 90 と同じ並び。ピン n どうしが重なる）[V]。
- 子基板の下の B の部品は高さ約 9 mm まで（bports.md §02）。電解コンデンサ・ジャンパ・発振子・電源の端子は、
  子基板の外（Temporal と音声の間の隙間）に置く。

IC は回路図のシートごとに Packer で詰める（11.43 mm の列、パスコンは IC の下）：
- ホストバスの口と、番地とデータの変換・転送の順序は、真ん中のヘッダの列をまたぐネットが少なくなるように
  DSP 子基板の下と Temporal 子基板の下へ分け直す（DR-193）。
- ポートと子基板・B の窓 → DOC 子基板の下。ADPCM と FIFO → 音声子基板の下（あふれは DOC の下と隙間）。
- MSM5205・HA17408・HD14050B は隙間に、J10 の近く。
A とのケーブル J1–J4（50 芯）は B の下面に返す前提で、中ほどの横の列に置く。A の同じ位置にも置く [V]。
"""
from placegrid import Packer, adjacency, chain, decaps, hole_box, improve, layout_of, partition

W, H = 400.0, 270.0
OX, OY = 25.4, 25.4

SUB = {'temporal': (0.0, 0.0), 'audio': (270.0, 0.0), 'dsp': (0.0, 130.0), 'doc': (250.0, 130.0)}
MATE = {'J6': ('dsp', 'J1'), 'J7': ('dsp', 'J2'), 'J8': ('temporal', 'J1'), 'J9': ('doc', 'J1'), 'J10': ('audio', 'J1')}
# 下面に返した A とのケーブル（IDC_2x25）。返したあと回転 270 で置くと、1 番は元の位置で、番号は元と同じ +x へ進み、
# 偶数の列が 2.54 mm 下に来る（ケーブルなので列の段差は構わない）
BACK = {'J1': (12.7, 110.49, 270), 'J2': (86.36, 110.49, 270), 'J3': (160.02, 110.49, 270), 'J4': (299.72, 110.49, 270)}


def _holes():
    hs = {'H1': (4.445, 4.445), 'H2': (395.555, 4.445), 'H3': (4.445, 265.555), 'H4': (395.555, 265.555)}
    k = 5
    for name, (ox, oy) in SUB.items():
        for hx, hy in layout_of(name).HOLES.values():
            p = (round(ox + hx, 4), round(oy + hy, 4))
            if p not in hs.values():
                hs[f'H{k}'] = p
                k += 1
    return hs


HOLES = _holes()

HOST = ['U1', 'U2', 'U3', 'U4', 'U9', 'U10', 'U11', 'U12', 'U13', 'U39', 'U7', 'U8', 'U5', 'U6', 'U101', 'U102',
        'U103', 'U152', 'U136', 'U104', 'U105', 'U14', 'U15', 'U16', 'U17', 'U18', 'U19', 'U20', 'U21', 'U22', 'U23',
        'U24', 'U25', 'U26', 'U27', 'U28', 'U29', 'U30', 'U31', 'U32', 'U33', 'U34', 'U35', 'U36', 'U38', 'U40', 'U41',
        'U42', 'U43', 'U44', 'U62', 'U63', 'U64', 'U65', 'U66', 'U67', 'U68', 'U69', 'U70', 'U71', 'U72']
XFORM = [f'U{i}' for i in range(106, 136)] + ['U156', 'U157', 'U158', 'U159', 'U160']
SEQ = [f'U{i}' for i in range(137, 152)] + ['U153', 'U154', 'U155']
PORTS = ['U45', 'U46', 'U47', 'U56', 'U57', 'U161', 'U48', 'U49', 'U50', 'U58', 'U162', 'U163', 'U164', 'U165', 'U166']
WIN = ['U201', 'U202', 'U203', 'U204', 'U205', 'U206']
ADPCM = ['U207', 'U208', 'U209', 'U210', 'U211', 'U212', 'U213', 'U55', 'U214', 'U215', 'U216', 'U217', 'U218', 'U219',
         'U220', 'U221', 'U222', 'U223', 'U224', 'U225', 'U226', 'U227', 'U228', 'U229', 'U230', 'U231', 'U232', 'U233',
         'U234', 'U235', 'U236', 'U237', 'U238']
ANALOG = ['U239', 'U240', 'U241', 'U242']

UNDER_TEMPORAL = (0.5, 0.5, 209.5, 127.5)
UNDER_AUDIO = (270.5, 0.5, 399.5, 99.5)
UNDER_DSP = (0.5, 130.5, 239.5, 269.5)
UNDER_DOC = (250.5, 130.5, 399.5, 269.5)
GAP_BACK = (210.5, 0.5, 269.5, 103.0)

# 区画の分け直しで許す面積の差と、真ん中のヘッダの列の帯（x0, x1, y0, y1, 重み mm。LOG-56）
SPLIT_TOL = 0.05
WALL = (0.0, 250.0, 108.0, 128.0, 40.0)

# 図に描く子基板の場所
REGIONS = {'Temporal': (0, 0, 210, 128), '音声': (270, 0, 400, 100), 'DSP': (0, 130, 240, 270), 'DOC': (250, 130, 400, 270)}


def layout(court, pads=None, fp=None):
    pk = Packer(court, decaps('b'))
    for hx, hy in HOLES.values():
        pk.reserve(hole_box(hx, hy), '穴')

    # 子基板のヘッダ（子基板の下面のソケットの 1 番の 2.54 mm 下が、こちらの 1 番）
    for ref, (sub, sref) in MATE.items():
        ox, oy = SUB[sub]
        x, y, r = layout_of(sub).layout()[sref]
        assert r == 90, (sub, sref)
        pk.put(ref, ox + x, oy + y + 2.54, 90)

    # A とのケーブル（B の下面に返す）と電源の端子
    for ref, x in (('J1', 12.7), ('J2', 86.36), ('J3', 160.02), ('J4', 299.72)):
        pk.put(ref, x, 110.49, 90)
    pk.put('J5', 215.9, 10.16, 0)
    # 2 つ目の電源の入口：右の縁の、音声子基板と DOC 子基板の間（y 100〜130）。ピンは下へ並ぶ（DR-200）
    pk.put('J13', 391.16, 104.14, 270)

    # 隙間：電解コンデンサ、音声クロックのジャンパ、MSM5205 の発振子
    for k in range(10):
        pk.put(f'C{10 + k}', 215.9 + 10.16 * (k % 5), 22.86 + 8.89 * (k // 5))
    pk.put('JP1', 214.63, 41.91, 90)
    pk.put('J11', 224.79, 41.91, 90)
    pk.put('JP2', 234.95, 41.91, 90)
    pk.put('J12', 245.11, 41.91, 90)
    pk.put('Y1', 256.54, 41.91, 0)

    # 隙間の下：アナログの IC と、その抵抗・コンデンサ・AGND と GND のつなぎ
    left = pk.pack(ANALOG, (210.5, 47.0, 269.5, 103.0))
    assert not left, left
    for k in range(5):
        pk.put(f'R{1 + k}', 231.14 + 10.16 * k, 118.11)
    for k in range(4):
        pk.put(f'C{1 + k}', 231.14 + 6.35 * k, 124.46)
    pk.put('NT1', 262.89, 124.46)

    # DSP と DOC の間の隙間：集合抵抗
    pk.put('RN1', 243.84, 165.1, 90)
    pk.put('RN2', 247.65, 165.1, 90)
    pk.put('RN3', 243.84, 194.31, 90)

    # 混む所の列を広げ、あふれを DOC の下へ回す案も試したが、配線の残りは変わらなかった（LOG-53）。
    # 接続の 4 分の 3 は場所をまたぐので、局所の密度は効かない
    adj = adjacency('b')
    caps = decaps('b')

    def size(r):
        a = 0.0
        for c in [r] + caps.get(r, []):
            b = court(c)
            a += (b[2] - b[0] + 0.25) * (b[3] - b[1] + 0.25)
        return a

    # ホストバスの口と、番地・データの変換・転送の順序を、真ん中のヘッダの列（J1–J3 と J8）をまたぐネットが
    # 少なくなるように Temporal の下（1）と DSP の下（0）へ分け直す（DR-193、LOG-56）
    core = HOST + XFORM + SEQ
    side0 = {r: 0 for r in HOST}
    side0.update({r: 1 for r in XFORM + SEQ})
    side = partition('b', side0, {'J1': 1, 'J6': 0, 'J7': 0, 'J8': 0}, size, tol=SPLIT_TOL)
    rest = pk.pack(chain([r for r in core if side[r] == 0], adj), UNDER_DSP)
    up = pk.pack(chain([r for r in core if side[r] == 1], adj), UNDER_TEMPORAL)
    rest = pk.pack(rest + chain(PORTS + WIN, adj), UNDER_DOC)
    rest = pk.pack(up + rest + chain(ADPCM, adj), UNDER_AUDIO)
    rest = pk.pack(rest, UNDER_DOC)
    rest = pk.pack(rest, GAP_BACK)
    if rest:
        raise ValueError(f'入らない IC {len(rest)}：{rest}')
    # 列ごとに IC を縦へ広げ、IC の間を横の線の通り道にする（LOG-53）
    for area in (UNDER_DSP, UNDER_TEMPORAL, UNDER_DOC, UNDER_AUDIO):
        pk.spread(area)
    if not (pads and fp):
        return pk.P
    # 詰めたあと、同じ形の IC どうしを入れ替えて、組の中のバスが横に長く走らないようにする（LOG-53）。
    # ヘッダの列を縦にまたぐネットには重みを足す（LOG-56）
    return improve(pk.P, 'b', pads, HOST + XFORM + SEQ + PORTS + WIN + ADPCM, caps,
                   key=lambda r: (fp(r), tuple(fp(c) for c in caps.get(r, []))), walls=[WALL])
