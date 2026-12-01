"""Data Fabric の HDL の模型（tests/fabric_hdl）を、エミュレータの動作の模型（fabric.rs）とスロットごとに突き合わせる。

    py tests/fabric_hdl/run.py            # 全部（筋書き、DOC 子基板、延びたアクセス 8、擬似乱数 64）
    py tests/fabric_hdl/run.py --quick    # 擬似乱数を 4 つにする
    py tests/fabric_hdl/run.py --real-bfile   # B ファイルを 74LS670 の実際の動作にする（下の注）

1. エミュレータの試験 fabric_lockstep を、環境変数 FC85_FABRIC_TRACE を付けて回し、動作の模型が見た入力と
   したことの記録を emulator/target/fabric-hdl/*.trace に書く（リポジトリには入れない）。
2. Icarus Verilog で fabric_pal.v・ttl.v・fabric.v・tb_fabric.v を組み、記録ごとに vvp で回す。試験台は最初の
   食い違いでスロットの番号と信号の名前を出して止まる。67401 の試験台（tb_67401.v）も回す。
3. 全部が RESULT PASS なら 0、食い違いがあれば 1、シミュレータがなければ 2 を返す。

シミュレータは PATH の iverilog・vvp か、Windows では WSL の中のもの（`wsl -d <名前>`。名前は環境変数
FC85_WSL_DISTRO、既定は Ubuntu）。標準ライブラリだけを使う。

注：74LS670 の語は書込みの信号（/GW）が Low の間に入力に従うが、fabric.md §03・§07 とエミュレータは「書込みの
信号の終わりで変わる」とする。既定では、B ファイルを書込みの信号の終わりで変える（FABRIC_BFILE_AT_END）。
--real-bfile は部品のとおりにする（動作中の STEP の書換えで食い違う）。
"""
import argparse
import os
import pathlib
import shlex
import shutil
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
EMU = ROOT / 'emulator'
OUT = EMU / 'target' / 'fabric-hdl'
SOURCES = ['fabric_pal.v', 'ttl.v', 'fabric.v']
QUICK = ['scenarios', 'doc_board'] + [f'long_{i}' for i in range(8)] + [f'random_{i}' for i in range(4)]


def wsl_path(p):
    """Windows の絶対パスを WSL の /mnt/<ドライブ>/... にする。"""
    p = pathlib.PureWindowsPath(p)
    drive = p.drive.rstrip(':').lower()
    return '/mnt/' + drive + '/' + '/'.join(p.parts[1:])


class Sim:
    """シェルの台本を、ここ（PATH に iverilog がある）か WSL の中で回す。"""

    def __init__(self, wsl=None):
        self.wsl = wsl

    def path(self, p):
        return wsl_path(p) if self.wsl else str(p)

    def run(self, script, timeout=None):
        """台本（sh）を書いて回す。返すのは（終了の値、標準出力）。"""
        f = OUT / 'run.sh'
        f.write_bytes(script.encode('utf-8'))
        cmd = (['wsl', '-d', self.wsl, '-e', 'sh', self.path(f)] if self.wsl else ['sh', str(f)])
        r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
        return r.returncode, r.stdout.decode('utf-8', 'replace')


def find_sim():
    """iverilog と vvp のあるところ。なければ None。"""
    if shutil.which('iverilog') and shutil.which('vvp'):
        return Sim()
    if os.name == 'nt' and shutil.which('wsl'):
        distro = os.environ.get('FC85_WSL_DISTRO', 'Ubuntu')
        try:
            r = subprocess.run(['wsl', '-d', distro, '-e', 'sh', '-c', 'command -v iverilog && command -v vvp'],
                               stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=60)
        except (OSError, subprocess.TimeoutExpired):
            return None
        if r.returncode == 0 and b'vvp' in r.stdout:
            return Sim(distro)
    return None


def make_traces():
    """fabric_lockstep を回して記録を書く（門の模型との突き合わせも通す。数秒）。"""
    for f in OUT.glob('*.trace'):
        f.unlink()
    env = dict(os.environ, FC85_FABRIC_TRACE=str(OUT))
    cmd = ['cargo', 'test', '--release', '-p', 'fc85-board', '--test', 'fabric_lockstep']
    print('記録：' + ' '.join(cmd), flush=True)
    r = subprocess.run(cmd, cwd=EMU, env=env, stdout=subprocess.DEVNULL)
    if r.returncode != 0:
        sys.exit('fabric_lockstep が通らない')


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--quick', action='store_true', help='擬似乱数の記録を 4 つにする')
    ap.add_argument('--no-cargo', action='store_true', help='記録を作り直さない（前の記録を使う）')
    ap.add_argument('--real-bfile', action='store_true', help='B ファイルを 74LS670 の実際の動作にする')
    ap.add_argument('--yosys', action='store_true',
                    help='Yosys でも読む（PAL の module の検査と、つなぎ方のピンの名前と数の検査）')
    ap.add_argument('--jobs', type=int, default=os.cpu_count() or 2, help='同時に回す vvp の数')
    ap.add_argument('names', nargs='*', help='回す記録の名前（既定は全部）')
    a = ap.parse_args(argv)

    sim = find_sim()
    if sim is None:
        print('iverilog・vvp が見つからない（PATH にも WSL にもない）')
        return 2
    OUT.mkdir(parents=True, exist_ok=True)
    if not a.no_cargo:
        make_traces()
    names = a.names or sorted(p.stem for p in OUT.glob('*.trace'))
    if a.quick and not a.names:
        names = [n for n in names if n in QUICK]
    if not names:
        print('記録がない')
        return 1
    for n in names:
        (OUT / f'{n}.log').unlink(missing_ok=True)

    src = ' '.join(shlex.quote(sim.path(HERE / s)) for s in SOURCES)
    out = sim.path(OUT)
    define = '' if a.real_bfile else '-DFABRIC_BFILE_AT_END'
    lines = [
        'set -e',
        f'cd {out}',
        f'iverilog -g2005 -Wall {define} -s tb_fabric -o tb_fabric.vvp {src} {shlex.quote(sim.path(HERE / "tb_fabric.v"))}',
        f'iverilog -g2005 -Wall -s tb_67401 -o tb_67401.vvp {shlex.quote(sim.path(HERE / "ttl.v"))} '
        f'{shlex.quote(sim.path(HERE / "tb_67401.v"))}',
        'vvp -n tb_67401.vvp > tb_67401.log 2>&1 || true',
        'printf "%s\\n" ' + ' '.join(shlex.quote(n) for n in names)
        + f' | xargs -P {max(1, a.jobs)} -I @ sh -c "vvp -n tb_fabric.vvp +trace=@.trace > @.log 2>&1 || true"',
    ]
    if a.yosys:
        # 3 ステートのバスは Yosys 0.9 の検査（check）では多重の駆動に見えるので、つなぎ方は hierarchy -check まで
        pal = shlex.quote(sim.path(HERE / 'fabric_pal.v'))
        lines += [
            'echo "yosys: PAL"',
            f'yosys -q -p "read_verilog {pal}; hierarchy -check; proc; check -assert" 2>&1 | grep -v tri-state || true',
            'echo "yosys: fabric"',
            f'yosys -q -p "read_verilog -DSYNTHESIS -DFABRIC_BFILE_AT_END {src}; hierarchy -check -top fabric" 2>&1'
            ' | grep -v -e tri-state -e "Replacing memory" || true',
        ]
    code, text = sim.run('\n'.join(lines) + '\n')
    warn = [l for l in text.splitlines() if l.strip() and 'timescale' not in l]
    if code != 0:
        print('\n'.join(warn))
        print('組立てか実行に失敗した')
        return 1
    if warn:
        print('\n'.join(warn))

    failed = 0
    if a.yosys and 'ERROR' in text:
        failed += 1
    slots = 0
    t67 = (OUT / 'tb_67401.log').read_text('utf-8', 'replace') if (OUT / 'tb_67401.log').exists() else ''
    if 'RESULT PASS' not in t67:
        failed += 1
        print('tb_67401：' + (t67.strip() or '出力がない'))
    for n in names:
        log = OUT / f'{n}.log'
        text = log.read_text('utf-8', 'replace') if log.exists() else ''
        last = [l for l in text.splitlines() if l.startswith('RESULT')]
        if last and last[-1].startswith('RESULT PASS'):
            kv = dict(x.split('=') for x in last[-1].split()[2:])
            slots += int(kv.get('slots', 0))
            continue
        failed += 1
        print(f'{n}：')
        print('  ' + '\n  '.join(l for l in text.splitlines() if l.strip()) if text else '  出力がない')
    mode = '74LS670 のとおり' if a.real_bfile else '書込みの信号の終わり（fabric.md）'
    print(f'突き合わせ：記録 {len(names)}、スロット {slots}、食い違い {failed}（B ファイル：{mode}）')
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
