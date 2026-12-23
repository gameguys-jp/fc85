#!/usr/bin/env python3
"""ロゴ、書体、本体の正面図のファイルを作る。

    py tools/design/assets.py                  docs/design/ の SVG と TTF を作り直す
    py tools/design/assets.py --screens <dir>  check_screens.py --png が残した画面から、文書に載せる絵を作る

字と印は lettering.py の骨組み（直線と円弧）だけから作る。依存：shapely、fontTools、Pillow。
決めたことは docs/design/look.md。
"""

import argparse
import pathlib
import sys

from shapely.affinity import scale, translate
from shapely.geometry import Point, box
from shapely.ops import unary_union

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from lettering import DAKU, G, HANDAKU, SMALL, mark, path, shape, text, wordmark  # noqa: E402
from look import BOOT_STEPS, wave  # noqa: E402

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


# ------------------------------------------------------------------ 本体の正面（mm）

def panel():
    o = ['<rect x="0" y="0" width="430" height="95" rx="2.5" fill="#d9d8cc"/>',
         '<rect x="4" y="4" width="422" height="87" rx="1.2" fill="#2b2b36"/>']
    cx, cy, r = 215, 32, 20
    t = 0.2 * r
    disc = Point(cx, cy).buffer(r + 3, 64)
    left = unary_union([box(4, cy + k * 2 * t - t / 2, cx, cy + k * 2 * t + t / 2) for k in (-2, -1, 0, 1, 2)]).difference(disc)
    bars, n = [], 26
    for i in range(n):
        x = cx + (i + 3) * 2 * t
        if x + t > 424:
            break
        hh = r * wave(i, n)
        bars.append(box(x, cy - hh, x + t, cy + hh))
    h, v = mark(cx, cy, r)
    o += [pt(left, BLUE), pt(unary_union(bars), RED), pt(unary_union([h, v]), PAPER)]

    def lab(tx, x, y, size, col=PAPER, anchor=0.0):
        p, w = text(tx, THIN, 2.4)
        k = size / (10 + THIN)
        o.append(pt(translate(scale(p, k, k, origin=(0, 0)), x - anchor * w * k, y), col))
    o.append('<rect x="20" y="60" width="110" height="22" rx="1" fill="#17171f"/>'
             '<rect x="21.5" y="61.5" width="107" height="17.5" rx=".8" fill="#3b3b48"/>'
             '<rect x="21.5" y="61.5" width="107" height="1.2" fill="#55556a"/>'
             '<rect x="66" y="75.6" width="18" height="1.6" rx=".8" fill="#17171f"/>')
    lab('カートリッジ', 22, 85, 3.1)
    lt, h, v, w, _ = wordmark(BOLD)
    k = 96 / w
    o += [pt(translate(scale(p, k, k, origin=(0, 0)), cx - 48, 65), PAPER) for p in (lt, h, v)]
    lab('ホームスタジオ メディオトロン', cx, 80.5, 3.4, '#b9b9c4', 0.5)
    for x, name in ((300, 'A'), (344, 'B')):
        o.append(f'<rect x="{x}" y="62" width="36" height="13" rx="3" fill="#17171f"/>'
                 f'<path d="M{x + 5} 64.6h26l-2.4 7.8h-21.2z" fill="#d9d8cc"/><path d="M{x + 7} 66h22l-1.6 5h-18.8z" fill="#2b2b36"/>')
        o.append(''.join(f'<circle cx="{x + 10 + j * 2.3:.1f}" cy="67.4" r=".55" fill="#ffcc22"/>' for j in range(8)) +
                 ''.join(f'<circle cx="{x + 11.1 + j * 2.3:.1f}" cy="69.6" r=".55" fill="#ffcc22"/>' for j in range(7)))
        lab('コントローラ ' + name, x + 18, 79, 3.1, PAPER, 0.5)
    o.append('<rect x="392" y="60" width="13" height="16" rx="1.4" fill="#17171f"/>'
             '<rect x="393.4" y="61.4" width="10.2" height="7" rx=".8" fill="#ff5533"/>'
             '<rect x="393.4" y="68.4" width="10.2" height="6.2" rx=".8" fill="#c43a1e"/>'
             '<circle cx="414" cy="63.5" r="1.7" fill="#ffcc22"/><rect x="410" y="69.5" width="8" height="6" rx="1.2" fill="#d9d8cc"/>')
    lab('デンゲン', 398.5, 79, 2.7, PAPER, 0.5)
    lab('リセット', 414.5, 79, 2.7, PAPER, 0.5)
    o.append('<rect x="28" y="95" width="34" height="7" fill="#2b2b36"/><rect x="368" y="95" width="34" height="7" fill="#2b2b36"/>')
    return ('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 430 102" width="1290" role="img" '
            f'aria-label="本体の正面図">{"".join(o)}</svg>\n')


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
    ap = argparse.ArgumentParser(description='ロゴ、書体、本体の正面図のファイルを作る')
    ap.add_argument('--screens', metavar='DIR', help='check_screens.py --png の出力先')
    a = ap.parse_args()
    if a.screens:
        screens(pathlib.Path(a.screens))
        return
    font('Mediotron Sans', 'Regular', THIN)
    font('Mediotron Sans', 'Bold', BOLD)
    for name, s in (('logo', logo(INK, BLUE, RED, PAPER)), ('logo-dark', logo(PAPER, PAPER, PAPER, '#111122')),
                    ('logo-kana', logo_kana(INK, PAPER)), ('logo-symbol', symbol(BLUE, RED, PAPER)), ('front-panel', panel())):
        (IMG / f'{name}.svg').write_text(s, encoding='utf-8', newline='\n')


if __name__ == '__main__':
    main()
