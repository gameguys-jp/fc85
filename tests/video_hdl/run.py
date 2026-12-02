"""A 基板の映像の部（VRAM の側、出力の段、映像の窓、ACRTC のブリッジ）の HDL の模型（tests/video_hdl）を、
エミュレータの記録と突き合わせる（DR-167、DR-168）。

    py tests/video_hdl/run.py            # 全部（起動・ゲーム・乱数の画面×2・乱数のブリッジ×2、どれも 3 フレーム）
    py tests/video_hdl/run.py --quick    # 長さを 4 分の 1 にする
    py tests/video_hdl/run.py --part bridge   # ブリッジだけ（video はそれ以外だけ）

1. エミュレータの試験 video_trace を、環境変数 FC85_VIDEO_TRACE を付けて回し、ACRTC のメモリサイクルと出力段の
   2CLK ごとの記録、映像の窓のバスサイクル、初めと終わりの VRAM、ブリッジの出来事と ACRTC の窓のバスサイクルを
   emulator/target/video-hdl/ に書く（リポジトリには入れない）。
2. Icarus Verilog で PAL（video_pal.v）・../hostbus_hdl/ttl.v・video.v・tb_video.v と、PAL・ttl.v・bridge.v・
   tb_bridge.v を組み、記録ごとに vvp で回す。
3. 全部が RESULT PASS なら 0、食い違いがあれば 1、シミュレータがなければ 2 を返す。

--pal で PAL の代わりのファイルを使う（式をわざと変えた模型が食い違うかの試験）。シミュレータの探し方は
tests/hostbus_hdl/run.py と同じ（PATH か、Windows では WSL の中。名前は環境変数 FC85_WSL_DISTRO）。標準ライブラリだけを
使う。
"""
import argparse
import importlib.util
import os
import pathlib
import shlex
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
EMU = ROOT / 'emulator'
OUT = EMU / 'target' / 'video-hdl'
TTL = HERE.parent / 'hostbus_hdl' / 'ttl.v'
SOURCES = ['video.v', 'tb_video.v']
BRIDGE_SOURCES = ['bridge.v', 'tb_bridge.v']
PAL = HERE / 'video_pal.v'


def _hostbus_run():
    """tests/hostbus_hdl/run.py（シミュレータの探し方と回し方）を読み込む。"""
    spec = importlib.util.spec_from_file_location('hostbus_hdl_run', HERE.parent / 'hostbus_hdl' / 'run.py')
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def find_sim():
    """iverilog と vvp のあるところ。なければ None。記録と台本は OUT に置く。"""
    hb = _hostbus_run()
    hb.OUT = OUT
    return hb.find_sim()


def make_traces(quick):
    """video_trace を回して記録を書く（数秒）。"""
    for pat in ('*.vid', '*.cpu', '*.hex', '*.brg', '*.acpu'):
        for f in OUT.glob(pat):
            f.unlink()
    env = dict(os.environ, FC85_VIDEO_TRACE=str(OUT))
    if quick:
        env['FC85_VIDEO_QUICK'] = '1'
    else:
        env.pop('FC85_VIDEO_QUICK', None)
    cmd = ['cargo', 'test', '--release', '-p', 'fc85-board', '--test', 'video_trace']
    print('記録：' + ' '.join(cmd), flush=True)
    r = subprocess.run(cmd, cwd=EMU, env=env, stdout=subprocess.DEVNULL)
    if r.returncode != 0:
        sys.exit('video_trace が通らない')


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--quick', action='store_true', help='記録の長さを 4 分の 1 にする')
    ap.add_argument('--no-cargo', action='store_true', help='記録を作り直さない（前の記録を使う）')
    ap.add_argument('--pal', type=pathlib.Path, default=PAL, help='video_pal.v の代わりに使うファイル')
    ap.add_argument('--yosys', action='store_true', help='Yosys でも読む（PAL の検査と、つなぎ方の検査）')
    ap.add_argument('--seed', type=int, default=1, help='68000 のストローブの遅れの乱数の種')
    ap.add_argument('--as-late', action='store_true',
                    help='AS を S7 の立下りの 79 ns 後まで遅らせて戻す（次の S0 の縁にまだ Low に見える。'
                         'エミュレータは S0 の縁で見るとしたので、写しの始まりがずれて待ちが違いうる）')
    ap.add_argument('--part', choices=('all', 'video', 'bridge'), default='all',
                    help='回す試験台（video：VRAM の側と出力段、bridge：ACRTC のブリッジ）')
    ap.add_argument('--jobs', type=int, default=os.cpu_count() or 2, help='同時に回す vvp の数')
    ap.add_argument('names', nargs='*', help='回す記録の名前（既定は全部）')
    a = ap.parse_args(argv)

    OUT.mkdir(parents=True, exist_ok=True)
    sim = find_sim()
    if sim is None:
        print('iverilog・vvp が見つからない（PATH にも WSL にもない）')
        return 2
    if not a.no_cargo:
        make_traces(a.quick)
    vnames = bnames = []
    if a.part in ('all', 'video'):
        vnames = a.names or sorted(p.stem for p in OUT.glob('*.vid'))
    if a.part in ('all', 'bridge'):
        bnames = [n for n in (a.names or sorted(p.stem for p in OUT.glob('*.brg'))) if (OUT / f'{n}.brg').exists()]
    if not vnames and not bnames:
        print('記録がない')
        return 1
    pal = a.pal.resolve()
    tag = 'mut' if pal != PAL else 'tb'
    for n in vnames:
        (OUT / f'{n}.{tag}.log').unlink(missing_ok=True)
    for n in bnames:
        (OUT / f'{n}.brg.{tag}.log').unlink(missing_ok=True)

    p = shlex.quote(sim.path(pal))
    ttl = shlex.quote(sim.path(TTL))
    jobs = max(1, a.jobs)
    lines = ['set -e', f'cd {shlex.quote(sim.path(OUT))}']
    if vnames:
        src = ' '.join(shlex.quote(sim.path(HERE / s)) for s in SOURCES)
        plus = '+vid=@.vid +cpu=@.cpu +vram0=@.vram0.hex +vram=@.vram.hex' + (' +as_late' if a.as_late else '')
        lines += [
            f'iverilog -g2005 -Wall -s tb_video -o {tag}.vvp {p} {ttl} {src}',
            'printf "%s\\n" ' + ' '.join(shlex.quote(n) for n in vnames)
            + f' | xargs -P {jobs} -I @ sh -c'
            f' "vvp -n {tag}.vvp {plus} +seed={a.seed} > @.{tag}.log 2>&1 || true"',
        ]
    if bnames:
        src = ' '.join(shlex.quote(sim.path(HERE / s)) for s in BRIDGE_SOURCES)
        lines += [
            f'iverilog -g2005 -Wall -s tb_bridge -o {tag}_brg.vvp {p} {ttl} {src}',
            'printf "%s\\n" ' + ' '.join(shlex.quote(n) for n in bnames)
            + f' | xargs -P {jobs} -I @ sh -c'
            f' "vvp -n {tag}_brg.vvp +brg=@.brg +acpu=@.acpu +seed={a.seed} > @.brg.{tag}.log 2>&1 || true"',
        ]
    if a.yosys:
        lines += [
            'echo "yosys: PAL"',
            f'yosys -q -p "read_verilog {p}; hierarchy -check; proc; check -assert" 2>&1 || true',
        ]
        for top, files in (('video', ['video.v']), ('vbridge', ['bridge.v'])):
            f = ' '.join(shlex.quote(sim.path(HERE / x)) for x in files)
            lines += [
                f'echo "yosys: {top}"',
                f'yosys -q -p "read_verilog -DSYNTHESIS {p} {ttl} {f}; hierarchy -check -top {top}" 2>&1'
                ' | grep -v -e tri-state -e "Replacing memory" -e "floating point parameter" || true',
            ]
    code, text = sim.run('\n'.join(lines) + '\n', name=f'{tag}.sh')
    warn = [ln for ln in text.splitlines() if ln.strip() and 'timescale' not in ln]
    if code != 0:
        print('\n'.join(warn))
        print('組立てか実行に失敗した')
        return 1
    if warn:
        print('\n'.join(warn))

    failed = 0
    if a.yosys and 'ERROR' in text:
        failed += 1
    sums = {'video': 0, 'bridge': 0}
    for part, n, log in ([('video', n, OUT / f'{n}.{tag}.log') for n in vnames]
                         + [('bridge', n, OUT / f'{n}.brg.{tag}.log') for n in bnames]):
        text = log.read_bytes().decode('utf-8', 'replace').replace('\0', '') if log.exists() else ''
        last = [ln for ln in text.splitlines() if ln.startswith('RESULT')]
        label = n if part == 'video' else f'{n}（ブリッジ）'
        if last and last[-1].startswith('RESULT PASS'):
            kv = dict(x.split('=') for x in last[-1].split()[2:])
            sums[part] += int(kv.get('cycles' if part == 'video' else 'edges', 0))
            print(f'{label}：{last[-1][len("RESULT PASS "):]}')
            continue
        failed += 1
        print(f'{label}：')
        print('  ' + '\n  '.join(ln for ln in text.splitlines() if ln.strip()) if text else '  出力がない')
    print(f'突き合わせ：記録 {len(vnames)}＋{len(bnames)}、メモリサイクル {sums["video"]}、'
          f'ブリッジの縁 {sums["bridge"]}、食い違い {failed}')
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
