#!/usr/bin/env python3
"""筐体（最終試作機）の 3D の絵を作る。

    py tools/design/case.py <出力先> [--views hero,front,right,cart,back,open] [--draft]
    py tools/design/case.py <出力先> --docs         描いたあと、文書に載せる docs/design/img/case-*.jpg も作り直す

寸法は case_dims.py、形と光は case_scene.py（Blender の中で動く）。ロゴと字は lettering.py から渡す。
Blender は PATH か環境変数 BLENDER。中の基板は build/3d/light/fc85_assembly.glb（docs/impl/pcb.md §05 の 8）で、なければ省く。
依存：shapely、Blender 5、--docs は Pillow。--draft は半分の大きさの下描き。
"""

import argparse
import json
import os
import pathlib
import shutil
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
VIEWS = ('hero', 'front', 'right', 'cart', 'back', 'open')
WORDS = ('RESET', 'CONTROL A', 'CONTROL B', 'POWER', 'CARTRIDGE', 'MIDI IN', 'MIDI OUT', 'VIDEO OUT', 'AUDIO IN', 'AUDIO OUT', 'L', 'R',
         'DC IN', 'EXPANSION')


def polys(p):
    out = []
    for g in getattr(p, 'geoms', [p]):
        if g.geom_type == 'Polygon' and not g.is_empty:
            out.append([[list(c) for c in r.simplify(0.02).coords][:-1] for r in [g.exterior, *g.interiors]])
    return out


def shapes():
    """ロゴ、丸、端子の名前の多角形。字の高さ 10 のときの大きさ。"""
    from lettering import mark, text, wordmark
    lt, h, v, w, _ = wordmark(1.9)
    a, b = mark(10, 10, 10)
    s = dict(logo=dict(w=w, lt=polys(lt), h=polys(h), v=polys(v)), mark=dict(w=20, h=polys(a), v=polys(b)))
    for t in WORDS:
        p, w = text(t, 1.3, 2.4)
        s['t:' + t] = dict(w=w, p=polys(p))
    return s


def main():
    ap = argparse.ArgumentParser(description='筐体の 3D の絵を作る')
    ap.add_argument('out', type=pathlib.Path)
    ap.add_argument('--views', default=','.join(VIEWS))
    ap.add_argument('--draft', action='store_true', help='半分の大きさの下描き')
    ap.add_argument('--docs', action='store_true', help='文書に載せる JPEG も作る')
    ap.add_argument('--threads', type=int, default=8)
    a = ap.parse_args()
    blender = os.environ.get('BLENDER') or shutil.which('blender')
    if not blender:
        sys.exit('Blender が見つからない。環境変数 BLENDER に実行ファイルを入れる')
    if bad := set(a.views.split(',')) - set(VIEWS):
        sys.exit(f'知らない絵：{", ".join(sorted(bad))}')
    a.out.mkdir(parents=True, exist_ok=True)
    out = a.out.resolve()
    (out / 'shapes.json').write_text(json.dumps(shapes()), encoding='utf-8')
    glb = HERE.parent.parent / 'build' / '3d' / 'light' / 'fc85_assembly.glb'
    if not glb.exists():
        print('基板の 3D がないので、中を省いて描く')
    job = dict(out=str(out), views=a.views.split(','), draft=a.draft, glb=str(glb) if glb.exists() else None)
    r = subprocess.run([blender, '-b', '--factory-startup', '--python-exit-code', '1', '-t', str(a.threads), '--python', str(HERE / 'case_scene.py'),
                        '--', json.dumps(job)], capture_output=True, encoding='utf-8', errors='replace')
    made = [ln for ln in r.stdout.splitlines() if ln.startswith('wrote ')]
    if r.returncode or len(made) != len(job['views']):
        sys.exit(r.stdout[-2000:] + r.stderr[-3000:])
    for ln in made:
        print(ln)
    if a.docs:
        from PIL import Image
        img = HERE.parent.parent / 'docs' / 'design' / 'img'
        for v in job['views']:
            im = Image.open(out / f'case-{v}.png').convert('RGB')
            im = im.resize((1440, round(im.height * 1440 / im.width)), Image.LANCZOS)
            im.save(img / f'case-{v}.jpg', quality=86, optimize=True)


if __name__ == '__main__':
    main()
