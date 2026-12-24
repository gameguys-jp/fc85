#!/usr/bin/env python3
"""ロゴ、書体、本体の正面図と四面図のファイルを作る。

    py tools/design/assets.py                  docs/design/ の SVG と TTF を作り直す
    py tools/design/assets.py --screens <dir>  check_screens.py --png が残した画面から、文書に載せる絵を作る

字と印は lettering.py の骨組み（直線と円弧）だけから作る。依存：shapely、fontTools、Pillow。
決めたことは docs/design/look.md と enclosure.md。筐体の 3D の絵は case.py。
"""

import argparse
import pathlib
import sys

from shapely.affinity import scale, translate
from shapely.geometry import box

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import case_dims as c  # noqa: E402
from lettering import DAKU, G, HANDAKU, SMALL, mark, path, shape, text, wordmark  # noqa: E402
from look import BOOT_STEPS  # noqa: E402

DOCS = HERE.parent.parent / 'docs' / 'design'
IMG, FONTS = DOCS / 'img', DOCS / 'fonts'
PAPER, INK, BLUE, RED = '#eeeedd', '#333344', '#1155bb', '#ff5533'
THIN, BOLD = 1.3, 1.9                                   # 線の太さ（字の高さ 10 に対して）


# ------------------------------------------------------------------ 書体

def font(name, style, s, gap=2.0):
    """骨組みに太さ s を付けて、TrueType にする。英小文字の枠には大文字を置く。"""
    from fontTools.fontBuilder import FontBuilder
    from fontTools.pens.ttGlyphPen import TTGlyphPen
    k = 720 / (10 + s)
    order, cmap, glyphs, metrics = ['.notdef'], {}, {}, {}

    def put(gn, p, adv, dx=0.0):
        pen = TTGlyphPen(None)
        for poly in getattr(p, 'geoms', [p]):
            if poly.geom_type != 'Polygon' or poly.is_empty:
                continue
            for i, ring in enumerate([poly.exterior, *poly.interiors]):
                c = list(ring.simplify(0.01).coords)[:-1]
                if ring.is_ccw != (i == 0):             # y を反転するので、これで外の輪が時計回りになる
                    c = c[::-1]
                q = [(round((x + dx) * k), round((10 + s / 2 - y) * k)) for x, y in c]
                pen.moveTo(q[0])
                for a in q[1:]:
                    pen.lineTo(a)
                pen.closePath()
        glyphs[gn] = pen.glyph()
        metrics[gn] = round(adv * k)
    put('.notdef', box(0.5, 0, 6, 10).difference(box(1.5, 1, 5, 9)), 7)
    for ch in [' ', *G, *DAKU, *HANDAKU, *SMALL]:
        p, w = shape(ch, s)
        gn = f'uni{ord(ch):04X}'
        order.append(gn)
        cmap[ord(ch)] = gn
        put(gn, p, w + s + gap, s / 2 + gap / 2)
        if 'A' <= ch <= 'Z':
            cmap[ord(ch.lower())] = gn
    fb = FontBuilder(1000, isTTF=True)
    fb.font.recalcTimestamp = False                     # 同じ入力から同じファイルを作る（日付は 1985-01-01）
    fb.updateHead(created=2556230400, modified=2556230400)
    fb.setupGlyphOrder(order)
    fb.setupCharacterMap(cmap)
    fb.setupGlyf(glyphs)
    g = fb.font['glyf']
    fb.setupHorizontalMetrics({n: (a, getattr(g[n], 'xMin', 0) or 0) for n, a in metrics.items()})
    fb.setupHorizontalHeader(ascent=880, descent=-200)
    fb.setupNameTable(dict(familyName=name, styleName=style))
    fb.setupOS2(sTypoAscender=880, sTypoDescender=-200, usWinAscent=900, usWinDescent=220, sCapHeight=720,
                usWeightClass=700 if style == 'Bold' else 400)
    fb.setupPost()
    FONTS.mkdir(exist_ok=True)
    fb.save(FONTS / f'{name.replace(" ", "")}-{style}.ttf')


# ------------------------------------------------------------------ ロゴ

def svg(w, h, body, label, pad=1.0, bg=None):
    x0, y0, ww, hh = -pad, -pad, w + 2 * pad, h + 2 * pad
    back = f'<rect x="{x0:.2f}" y="{y0:.2f}" width="{ww:.2f}" height="{hh:.2f}" fill="{bg}"/>' if bg else ''
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{x0:.2f} {y0:.2f} {ww:.2f} {hh:.2f}" width="{ww * 10:.0f}" '
            f'role="img" aria-label="{label}">{back}{body}</svg>\n')


def pt(p, fill):
    return f'<path fill="{fill}" fill-rule="evenodd" d="{path(p)}"/>'


def logo(ink, left, right, bg):
    lt, h, v, w, _ = wordmark(BOLD)
    r = BOLD / 2 + 0.3
    return svg(w, 10 + 2 * r, f'<g transform="translate(0 {r:.2f})">{pt(lt, ink)}{pt(h, left)}{pt(v, right)}</g>',
               'MEDIOTRON', 4, bg)


def logo_kana(ink, bg):
    p, w = text('メディオトロン', 1.7, 1.5)
    return svg(w, 11.7, f'<g transform="translate(0 0.85)">{pt(p, ink)}</g>', 'メディオトロン', 4, bg)


def symbol(left, right, bg):
    h, v = mark(10, 10, 10)
    return svg(20, 20, pt(h, left) + pt(v, right), '丸のマーク', 4, bg)


# ------------------------------------------------------------------ 本体の正面と四面図（mm。寸法は case_dims.py）

BODY, DARK, DOOR, METAL, LAMP_ON = '#d8d5c6', '#15151b', '#2b2b33', '#c9c9c6', '#ffcc66'


def rect(x0, x1, y0, y1, fill, r=0.0, more=''):
    return f'<rect x="{x0:.2f}" y="{y0:.2f}" width="{x1 - x0:.2f}" height="{y1 - y0:.2f}" rx="{r}" fill="{fill}"{more}/>'


def dot(x, y, r, fill, more=''):
    return f'<circle cx="{x:.2f}" cy="{y:.2f}" r="{r}" fill="{fill}"{more}/>'


def lab(tx, x, y, size, col, anchor=0.5):
    """本体に印刷する字。y は字の上端。"""
    p, w = text(tx, THIN, 2.4)
    k = size / (10 + THIN)
    return pt(translate(scale(p, k, k, origin=(0, 0)), x - anchor * w * k, y), col)


def front():
    """正面の絵の部品。上の縁が y=0。"""
    z = lambda v: c.H - v
    g0, g1, zc = z(c.G0), z(c.G1), z(c.ZC)
    x0, x1 = c.SLOT[0] + .5, c.SLOT[1] - .5
    o = [rect(x, x + 30, c.H - 1, c.H + c.FOOT, '#101012', 1) for x in (23, c.W - 53)]
    o += [rect(c.RS, c.W - c.RS, g1 - 1, g0 + 1, DARK), rect(0, c.W, 0, g1, BODY, 2), rect(0, c.W, g0, c.H, BODY, 2),
          rect(x0, x1, g1 + 1.3, g0 - 1.3, DOOR, .8), rect(x0, x1, g0 - 1.3 - c.EDGE, g0 - 1.3, BLUE, .4), dot(c.RESET, zc, 2.6, DOOR)]
    for x in c.PADS:
        o += [dot(x + s * 16.6, zc, 2.5, METAL) for s in (-1, 1)]
        o.append(f'<path d="M{x - 12.7:.2f} {zc - 4.5:.2f}h25.4l-1.6 9h-22.2z" fill="{METAL}" stroke="{METAL}" stroke-width="1" stroke-linejoin="round"/>'
                 f'<path d="M{x - 11.8:.2f} {zc - 3.7:.2f}h23.6l-1.4 7.4h-20.8z" fill="{DARK}"/>')
        o += [dot(x + (i - (n - 1) / 2) * 2.76, zc - d, .55, '#d9a441') for d, n in ((1.4, 8), (-1.4, 7)) for i in range(n)]
    o += [rect(*c.LAMP, zc - 7, zc + 7, LAMP_ON, .7), rect(*c.POWER, zc - 7, zc + 7, RED, 1.4)]
    lt, h, v, w, _ = wordmark(BOLD)
    x, base, width = c.LOGO
    k = width / w
    o += [pt(translate(scale(p, k, k, origin=(0, 0)), x, z(base) - 10 * k), col) for p, col in ((lt, INK), (h, BLUE), (v, RED))]
    o += [lab(t, x, g1 - 4.5, 1.9, INK) for t, x in (('RESET', c.RESET), ('CONTROL A', c.PADS[0]), ('CONTROL B', c.PADS[1]), ('POWER', sum(c.POWER) / 2))]
    return o


def panel():
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {c.W:.0f} {c.H + c.FOOT:.0f}" width="1290" role="img" '
            f'aria-label="本体の正面図">{"".join(front())}</svg>\n')


def outline():
    """四面図（第三角法）。上面図の下に正面図、その左に左側面図、下に背面図。"""
    tx, px, top, fy, by = 380, 40, 50, 400, 560          # 上面・正面・背面図の左端、側面図の左端、それぞれの上端
    line = ' stroke="#222" stroke-width="1"'
    o = [f'<rect width="860" height="720" fill="#fff"/>']

    def say(x, y, s, size=8, anchor='middle', col='#222', bold=False):
        o.append(f'<text x="{x:.1f}" y="{y:.1f}" font-size="{size}" text-anchor="{anchor}" fill="{col}"{" font-weight=" + chr(34) + "bold" + chr(34) if bold else ""}>{s}</text>')

    def group(x, y, parts):
        o.append(f'<g transform="translate({x} {y})">{"".join(parts)}</g>')
    y = lambda v: c.D - v
    lx0, lx1, ly0, ly1 = c.LID
    group(tx, top, [rect(0, c.W, 0, c.D, '#eceadf', 5, line), rect(lx0, lx1, y(ly1), y(ly0), '#f5f3ea', 3, ' stroke="#222" stroke-width=".7"')] +
          [rect(a, b, y(e), y(d), DARK, 2) for a, b, d, e in c.TOP_SLOTS] +
          [dot(a, y(b), 2.6, '#777') for a in (lx0 + 7, lx1 - 7) for b in (ly0 + 7, ly1 - 7)] +
          [rect(30, 130, y(c.RF + 104), y(c.RF + 4), 'none', 2, ' stroke="#555" stroke-width=".7" stroke-dasharray="4,2"')])
    say(tx + (lx0 + lx1) / 2, top + y((ly0 + ly1) / 2) + 3, '点検蓋 180×135')
    say(tx + 105, top + y(139), '通風口（排気。Data Fabric の上）')
    say(tx + 80, top + y(62), 'カートリッジ', 7.5, col='#555')
    say(tx + 80, top + y(52), '（差した状態）', 7.5, col='#555')
    group(tx, fy, [rect(-.5, c.W + .5, -.5, c.H + .5, 'none', 2, line)] + front())
    z = lambda v: c.H - v
    s = lambda v: c.D - v                                 # 左から見ると、後ろが左、前が右
    group(px, fy, [rect(s(b), s(a), c.H - 1, c.H + c.FOOT, '#101012', 1) for a, b in ((23, 53), (c.D - 53, c.D - 23))] +
          [rect(s(c.YB), s(c.RF), z(c.G1) - 1, z(c.G0) + 1, DARK), rect(0, c.D, 0, z(c.G1), '#eceadf', 2, line), rect(0, c.D, z(c.G0), c.H, '#eceadf', 2, line)] +
          [rect(s(f + c.FIN), s(f), z(c.G1), z(c.G0), '#55555f') for f in c.FINS_LEFT] +
          [rect(s(c.EXP_SIDE[1]), s(c.EXP_SIDE[0]), z(c.G1) + 1.5, z(c.G0) - 1.5, DOOR, .5)])
    say(px + s(sum(c.EXP_SIDE) / 2), fy + z(c.G0) + 10, '拡張の蓋', 7)
    say(px + s(210), fy + z(c.G0) + 10, 'ひだの間が吸気口', 7)
    m = lambda v: c.W - v                                 # 後ろから見ると左右が逆
    ports = [rect(-.5, c.W + .5, -.5, c.H + .5, 'none', 2, line)] + [rect(x, x + 30, c.H - 1, c.H + c.FOOT, '#101012', 1) for x in (23, c.W - 53)]
    ports += [rect(0, c.W, z(c.G1) - 2, c.H, BODY, 2), rect(8, c.W - 8, z(c.G1) - 1, z(c.BACK_Z), DARK), rect(0, c.W, 0, z(c.G1), BODY, 2)]
    ports += [rect(m(b), m(a), z(e), z(d), DARK, 2) for a, b, d, e in c.BACK_SLOTS]
    ports.append(rect(m(c.EXP_BACK[1]), m(c.EXP_BACK[0]), z(c.G1) + 4.5, z(c.BACK_Z) - 5, DOOR, 1.5))
    for x, r, col in [(x, 9, '#3a3a42') for _, x in c.MIDI] + [(c.DC_IN, 8.4, METAL)]:
        ports.append(dot(m(x), z(c.DIN_Z), r, col))
    for x, col in [(c.VIDEO, '#ffcc22')] + [(x, k) for _, a, b in c.AUDIO for x, k in ((a, '#e2e0d3'), (b, '#c13a2a'))]:
        ports += [dot(m(x), z(c.RCA_Z), 4.9, col), dot(m(x), z(c.RCA_Z), 2.2, DARK)]
    names = [*c.MIDI, ('VIDEO OUT', c.VIDEO), ('DC IN', c.DC_IN)] + [(t, (a + b) / 2) for t, a, b in c.AUDIO]
    ports += [lab(t, m(x), z(c.BACK_Z) - 3.8, 2.0, PAPER) for t, x in names] + [lab('EXPANSION', m(sum(c.EXP_BACK) / 2), z(29.5), 2.2, PAPER)]
    group(tx, by, ports)
    for x, yy, t in ((tx + c.W / 2, top - 8, '上面図'), (tx + c.W / 2, fy + 116, '正面図'), (px + c.D / 2, fy + 116, '左側面図'),
                     (tx + c.W / 2, by + 116, '背面図（後ろから見る。左右が正面図と逆になる）')):
        say(x, yy, t, 9, bold=True)
    for x, a, b, t in ((tx + c.W + 12, top, top + c.D, '310'), (tx + c.W + 12, fy, fy + c.H, '95')):
        o.append(f'<path d="M{x} {a}V{b}" stroke="#444" stroke-width=".6"/>')
        say(x + 4, (a + b) / 2 + 3, t, 8, 'start')
    o.append(f'<path d="M{tx} {fy - 14}H{tx + c.W}" stroke="#444" stroke-width=".6"/>')
    say(tx + c.W / 2, fy - 18, '430')
    v = c.vents()
    say(20, 50, '主な寸法（mm）', 9, 'start', bold=True)
    for i, t in enumerate(('幅 430 × 奥行き 310 × 高さ 95（足 7 を除く。確定）', '上の箱 48、すきま 22、下の箱 25', 'すきまの奥まり：前 12、左右 8、後ろ 18.5',
                           '点検蓋 180×135、差込み口 110×22', '基板 400×270 を 2 枚重ね（spec/board.md）',
                           f'排気：上面 {v["top"]:.0f} ＋ 背面 {v["back"]:.0f} cm²', f'吸気：右 {v["right"]:.0f} ＋ 左 {v["left"]:.0f} cm² と、底面（約 {v["under"]:.0f} cm² まで）',
                           '量産計画：幅と奥行きは同じ、高さ 約 60')):
        say(28, 70 + 17 * i, t, 8.5, 'start')
    say(20, 706, '外寸と面ごとの配置は [確定]、ほかの寸法は [仮]。コントローラの端子の形は仮のもの。', 8.5, 'start', '#444')
    return ('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 860 720" width="860" role="img" aria-label="筐体の四面図" '
            f'font-family="\'Noto Sans JP\', \'Hiragino Sans\', \'Yu Gothic\', \'Meiryo\', sans-serif">{"".join(o)}</svg>\n')


# ------------------------------------------------------------------ 文書に載せる画面

SCREENS = {'home-20': 'look-home', 'play-4-23': 'look-play', 'play-3-17': 'look-play-midi', 'check': 'look-check',
           'fault': 'look-fault'}


def tv_shape(im, k=3):
    """テレビの画素の形（横が縦の 8/7 倍）にして k 倍。"""
    from PIL import Image
    w, h = im.size
    return im.resize((w * 8, h * k), Image.NEAREST).resize((round(w * 8 / 7 * k), h * k), Image.BOX).quantize(64, dither=0)


def screens(src):
    from PIL import Image
    for a, b in SCREENS.items():
        tv_shape(Image.open(src / f'{a}.png').convert('RGB')).save(IMG / f'{b}.png', optimize=True)
    steps = {int(p.stem[5:]): p for p in src.glob('boot-[0-9][0-9].png')}
    order = sorted(steps)
    ims = [tv_shape(Image.open(steps[k]).convert('RGB'), 2) for k in order]
    ms = [50 * (b - a) for a, b in zip(order, order[1:] + [BOOT_STEPS + 40])]
    ims[0].save(IMG / 'look-boot.gif', save_all=True, append_images=ims[1:], duration=ms, loop=0, optimize=True)
    tv_shape(Image.open(steps[BOOT_STEPS]).convert('RGB')).save(IMG / 'look-boot.png', optimize=True)


def main():
    ap = argparse.ArgumentParser(description='ロゴ、書体、本体の正面図と四面図のファイルを作る')
    ap.add_argument('--screens', metavar='DIR', help='check_screens.py --png の出力先')
    a = ap.parse_args()
    if a.screens:
        screens(pathlib.Path(a.screens))
        return
    font('Mediotron Sans', 'Regular', THIN)
    font('Mediotron Sans', 'Bold', BOLD)
    for name, s in (('logo', logo(INK, BLUE, RED, PAPER)), ('logo-dark', logo(PAPER, PAPER, PAPER, '#111122')),
                    ('logo-kana', logo_kana(INK, PAPER)), ('logo-symbol', symbol(BLUE, RED, PAPER)), ('front-panel', panel()),
                    ('enclosure', outline())):
        (IMG / f'{name}.svg').write_text(s, encoding='utf-8', newline='\n')


if __name__ == '__main__':
    main()
