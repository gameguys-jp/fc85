"""盤を Freerouting で配線する（pcb.md §05 の 7）。

  py tools/schematic/route.py <基板> <作業のフォルダ> [--passes n] [--optimize]

1. 保存した盤の写しから DSN を書き出す（kicad_dsn.py を KiCad 同梱の Python で。盤は読むだけ）。
   内側の層の面（電源の層の zone）は DSN の plane になり、Freerouting は面につながるピンを結ばれたものとして扱う。
2. Freerouting の CLI で SES を作る。統計の送信は切る。
3. 盤に入れるのは ses.py（KiCad で盤を開いて）。

Konnect の export_specctra_dsn・route_specctra_dsn は使わない：前者は 2 層・表面の部品・丸と四角のパッドに限り
（DIP の 1 番ピンの角丸で断る）、後者は PATH の Java で jar を起動する（Freerouting 2.4 以降は Java 25 が要る）。

環境変数：KICAD_PYTHON（既定は C:/Program Files/KiCad/10.0/bin/python.exe）、FREEROUTING（freerouting-cli の実行ファイル）。
"""
import argparse
import os
import re
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
EDGE_INSET_UM = 350     # KiCad の縁の間隔 0.5 mm に収めるため、DSN の外形を内へ寄せる（Freerouting は外形から 0.2 mm 弱しか離さない）


def inset_boundary(dsn, d=EDGE_INSET_UM):
    """DSN の外形（軸に沿った長方形）を d µm 内へ寄せる。DSN は配線のための中間のファイル。"""
    t = dsn.read_text(encoding='utf-8')
    m = re.search(r'\(boundary\s*\(path pcb 0\s+([-\d.\s]+)\)', t)
    v = [float(x) for x in m.group(1).split()]
    xs, ys = v[0::2], v[1::2]
    if len(set(xs)) != 2 or len(set(ys)) != 2:
        print('外形が長方形でないので寄せない')
        return
    x0, x1, y0, y1 = min(xs), max(xs), min(ys), max(ys)
    nx = [x0 + d if x == x0 else x1 - d for x in xs]
    ny = [y0 + d if y == y0 else y1 - d for y in ys]
    pts = '  '.join(f'{x:g} {y:g}' for x, y in zip(nx, ny))
    dsn.write_text(t[:m.start(1)] + pts + t[m.end(1):], encoding='utf-8')


def strip_wiring(dsn):
    """DSN の (wiring …) を空にする（盤に描いた配線を、引き直しの前提にしない）。"""
    t = dsn.read_text(encoding='utf-8')
    i = t.find('(wiring')
    if i < 0:
        return
    d, q = 0, False
    for j in range(i, len(t)):
        if t[j] == '"':
            q = not q            # 網の名前（Net-(U1-Pad3) など）の中の括弧は数えない
        elif not q:
            d += {'(': 1, ')': -1}.get(t[j], 0)
            if d == 0:
                break
    dsn.write_text(t[:i] + '(wiring\n    )' + t[j + 1:], encoding='utf-8')


def add_wiring(dsn, ses_path):
    """SES（network_out）の線とビアを、DSN の (wiring …) に入れる。SES の座標は DSN の 10 倍の細かさ。"""
    sys.path.insert(0, str(HERE))
    import ses as S
    t = ses_path.read_text(encoding='utf-8')
    tree = S.sexp(t)
    q = lambda s: '"' + s.replace('"', '') + '"'
    f = lambda v: f'{float(v) / 10:g}'
    out = []
    for node in tree:
        if isinstance(node, list) and node and node[0] == 'routes':
            for sub in node:
                if isinstance(sub, list) and sub and sub[0] == 'network_out':
                    for net in sub[1:]:
                        name = net[1]
                        for it in net[2:]:
                            if it[0] == 'wire':
                                path = next(x for x in it if isinstance(x, list) and x[0] == 'path')
                                lay, w, pts = path[1], path[2], path[3:]
                                out.append(f'    (wire (path {lay} {f(w)} {" ".join(f(p) for p in pts)}) (net {q(name)}) (type route))')
                            elif it[0] == 'via':
                                out.append(f'    (via {q(it[1])} {f(it[2])} {f(it[3])} (net {q(name)}) (type route))')
    d = dsn.read_text(encoding='utf-8')
    d = d.replace('(wiring\n    )', '(wiring\n' + '\n'.join(out) + '\n    )', 1)
    dsn.write_text(d, encoding='utf-8')
    print('続きから：線とビア', len(out))


def layer_costs(dsn, specs):
    """DSN の structure に Freerouting の autoroute_settings を足し、層の線の費用（向きによらず）を決める。"""
    t = dsn.read_text(encoding='utf-8')
    rules = ''
    for s in specs:
        lay, cost = s.split('=')
        rules += (f'      (layer_rule {lay}\n        (active on)\n'
                  f'        (preferred_direction_trace_costs {float(cost)})\n'
                  f'        (against_preferred_direction_trace_costs {float(cost)})\n      )\n')
        print(lay, '線の費用', cost)
    k = t.index('(boundary')
    k = t.rindex('\n', 0, k) + 1
    dsn.write_text(t[:k] + '    (autoroute_settings\n' + rules + '    )\n' + t[k:], encoding='utf-8')


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('board')
    ap.add_argument('work')
    ap.add_argument('--passes', type=int, default=30)
    ap.add_argument('--optimize', action='store_true', help='配線のあとの最適化も回す（時間がかかる）')
    ap.add_argument('--tag', default='')
    ap.add_argument('--fresh', action='store_true', help='盤にある配線を DSN から外し、はじめから引く')
    ap.add_argument('--timeout', default='04:00:00', help='Freerouting の打切り（時:分:秒）')
    ap.add_argument('--resume', metavar='SES', help='前の SES の線とビアを DSN の配線に入れ、続きから引く（--fresh のあと）。'
                    '引きはがしの費用は 1 回目からやり直すので、--fr router.scoring.start_ripup_costs=<止まった回×100 ほど> を添える（LOG-69）')
    ap.add_argument('--signal', action='append', default=[], metavar='LAYER',
                    help='電源の層にも信号を通す（DSN の層の種類を signal にする。面は plane のまま残る）')
    ap.add_argument('--layer-cost', action='append', default=[], metavar='LAYER=COST',
                    help='その層の線の費用（DSN の autoroute_settings。既定は 1 前後。--signal の層を最後の手段にするなど）')
    ap.add_argument('--fr', action='append', default=[], metavar='KEY=VALUE',
                    help='Freerouting の設定を足す（例 router.scoring.via_costs=20、router.neck_width_um=200、'
                         'router.scoring.start_ripup_costs=1400）')
    ap.add_argument('--dsn', metavar='DSN', help='盤から書かず、この DSN を使う（place.py --dsn で配置の案を入れたもの。外形は寄せてある）')
    a = ap.parse_args()
    py = os.environ.get('KICAD_PYTHON', 'C:/Program Files/KiCad/10.0/bin/python.exe')
    fr = os.environ.get('FREEROUTING')
    if not fr:
        print('FREEROUTING に freerouting-cli の場所を入れる')
        return 1
    work = Path(a.work)
    work.mkdir(parents=True, exist_ok=True)
    pcb = ROOT / 'hardware' / 'pcb' / a.board / f'fc85_{a.board}.kicad_pcb'
    stem = f'{a.board}{a.tag}'
    dsn, ses, log = work / f'{stem}.dsn', work / f'{stem}.ses', work / f'{stem}.log'
    for f in (dsn, ses):
        if f.exists():
            f.unlink()
    if a.dsn:
        dsn.write_text(Path(a.dsn).read_text(encoding='utf-8'), encoding='utf-8')
    else:
        r = subprocess.run([py, str(HERE / 'kicad_dsn.py'), str(pcb), str(dsn)], capture_output=True,
                           encoding='utf-8', errors='replace', env={**os.environ, 'PYTHONIOENCODING': 'utf-8'})
        print(r.stdout.strip() or r.stderr.strip()[-500:])
        if r.returncode:
            return 1
        inset_boundary(dsn)
    if a.fresh or a.resume:
        strip_wiring(dsn)
    if a.resume:
        add_wiring(dsn, Path(a.resume))
    if a.signal:
        t = dsn.read_text(encoding='utf-8')
        for lay in a.signal:
            t, n = re.subn(rf'(\(layer {re.escape(lay)}\s*\(type )power\)', r'\1signal)', t)
            print(lay, '信号も通す' if n else 'の層が DSN にない')
        dsn.write_text(t, encoding='utf-8')
    if a.layer_cost:
        layer_costs(dsn, a.layer_cost)
    args = [fr, '-de', str(dsn), '-do', str(ses),
            f'--router.autorouter.max_passes={a.passes}',
            '--router.automatic_neckdown=false',     # ピンの手前で 0.15 mm に細くしない（最小の線幅 0.2 mm）
            f'--router.job_timeout={a.timeout}',
            '--gui.enabled=false',
            '--usage_and_diagnostic_data.disable_analytics=true',
            '--profile.allow_telemetry=false']
    if not a.optimize:
        args += ['--router.optimizer.enabled=false', '--router.optimizer.max_passes=0']
    args += [f'--{kv}' for kv in a.fr]
    t0 = time.time()
    with open(log, 'w', encoding='utf-8') as lf:
        p = subprocess.run(args, stdout=lf, stderr=subprocess.STDOUT)
    tail = [l for l in log.read_text(encoding='utf-8', errors='replace').splitlines()
            if 'pass #' in l or 'completed' in l or 'ERROR' in l or 'WARN' in l]
    for l in tail[-6:]:
        print(l[24:260])
    print(f'Freerouting 終了 {p.returncode}、{time.time() - t0:.0f} 秒、SES', 'あり' if ses.exists() else 'なし')
    return 0 if ses.exists() else 1


if __name__ == '__main__':
    sys.exit(main())
