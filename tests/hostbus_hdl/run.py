"""A 基板の CPU・メモリ部、Staging RAM・文字 ROM の部、入出力の部の HDL の模型（tests/hostbus_hdl）を、エミュレータの
バスサイクルの記録と突き合わせる。

    py tests/hostbus_hdl/run.py            # 全部（起動 4 フレーム、ゲーム 4 フレーム、乱数のサイクル 6 通り）
    py tests/hostbus_hdl/run.py --quick    # 長さを 4 分の 1 にする

1. エミュレータの試験 hostbus_trace を、環境変数 FC85_HOSTBUS_TRACE を付けて回し、68000 のバスサイクルと
   HSYNC の始まりの記録を emulator/target/hostbus-hdl/*.trace に書く（リポジトリには入れない）。
2. Icarus Verilog で PAL（hostbus_pal.v・staging_pal.v・input_pal.v）・ttl.v・hostbus.v・staging.v・input.v・
   tb_hostbus.v を組み、記録ごとに vvp で回す。
3. 全部が RESULT PASS なら 0、食い違いがあれば 1、シミュレータがなければ 2 を返す。

--pal・--stg-pal・--inp-pal で PAL の代わりのファイルを使う（式をわざと変えた模型が食い違うかの試験）。
シミュレータは PATH の iverilog・vvp か、Windows では WSL の中のもの（`wsl -d <名前>`。名前は環境変数
FC85_WSL_DISTRO、既定は Ubuntu）。標準ライブラリだけを使う。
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
OUT = EMU / 'target' / 'hostbus-hdl'
SOURCES = ['ttl.v', 'hostbus.v', 'staging.v', 'input.v', 'tb_hostbus.v']
PAL = HERE / 'hostbus_pal.v'
STG_PAL = HERE / 'staging_pal.v'
INP_PAL = HERE / 'input_pal.v'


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

    def run(self, script, name='run.sh'):
        """台本（sh）を書いて回す。返すのは（終了の値、標準出力）。"""
        f = OUT / name
        f.write_bytes(script.encode('utf-8'))
        cmd = (['wsl', '-d', self.wsl, '-e', 'sh', self.path(f)] if self.wsl else ['sh', str(f)])
        r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        return r.returncode, r.stdout.decode('utf-8', 'replace').replace('\0', '')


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


def make_traces(quick):
    """hostbus_trace を回して記録を書く（数秒）。"""
    for f in OUT.glob('*.trace'):
        f.unlink()
    env = dict(os.environ, FC85_HOSTBUS_TRACE=str(OUT))
    if quick:
        env['FC85_HOSTBUS_QUICK'] = '1'
    else:
        env.pop('FC85_HOSTBUS_QUICK', None)
    cmd = ['cargo', 'test', '--release', '-p', 'fc85-board', '--test', 'hostbus_trace']
    print('記録：' + ' '.join(cmd), flush=True)
    r = subprocess.run(cmd, cwd=EMU, env=env, stdout=subprocess.DEVNULL)
    if r.returncode != 0:
        sys.exit('hostbus_trace が通らない')


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--quick', action='store_true', help='記録の長さを 4 分の 1 にする')
    ap.add_argument('--no-cargo', action='store_true', help='記録を作り直さない（前の記録を使う）')
    ap.add_argument('--pal', type=pathlib.Path, default=PAL, help='hostbus_pal.v の代わりに使うファイル')
    ap.add_argument('--stg-pal', type=pathlib.Path, default=STG_PAL, help='staging_pal.v の代わりに使うファイル')
    ap.add_argument('--inp-pal', type=pathlib.Path, default=INP_PAL, help='input_pal.v の代わりに使うファイル')
    ap.add_argument('--yosys', action='store_true', help='Yosys でも読む（PAL の検査と、つなぎ方の検査）')
    ap.add_argument('--seed', type=int, default=1, help='68000 のストローブの遅れの乱数の種')
    ap.add_argument('--jobs', type=int, default=os.cpu_count() or 2, help='同時に回す vvp の数')
    ap.add_argument('names', nargs='*', help='回す記録の名前（既定は全部）')
    a = ap.parse_args(argv)

    sim = find_sim()
    if sim is None:
        print('iverilog・vvp が見つからない（PATH にも WSL にもない）')
        return 2
    OUT.mkdir(parents=True, exist_ok=True)
    if not a.no_cargo:
        make_traces(a.quick)
    names = a.names or sorted(p.stem for p in OUT.glob('*.trace'))
    if not names:
        print('記録がない')
        return 1
    pals = [a.pal.resolve(), a.stg_pal.resolve(), a.inp_pal.resolve()]
    tag = 'mut' if pals != [PAL, STG_PAL, INP_PAL] else 'tb'
    for n in names:
        (OUT / f'{n}.{tag}.log').unlink(missing_ok=True)

    src = ' '.join(shlex.quote(sim.path(p)) for p in pals + [HERE / s for s in SOURCES])
    plus = '+trace=@.trace +fab=@.fab +crom=@.crom.hex +stg=@.stg.hex'
    lines = [
        'set -e',
        f'cd {shlex.quote(sim.path(OUT))}',
        f'iverilog -g2005 -Wall -s tb_hostbus -o {tag}.vvp {src}',
        'printf "%s\\n" ' + ' '.join(shlex.quote(n) for n in names)
        + f' | xargs -P {max(1, a.jobs)} -I @ sh -c'
        f' "vvp -n {tag}.vvp {plus} +seed={a.seed} > @.{tag}.log 2>&1 || true"',
    ]
    if a.yosys:
        pal = shlex.quote(sim.path(a.pal.resolve()))
        spal = shlex.quote(sim.path(a.stg_pal.resolve()))
        ipal = shlex.quote(sim.path(a.inp_pal.resolve()))
        ttl = shlex.quote(sim.path(HERE / 'ttl.v'))
        lines += [
            'echo "yosys: PAL"',
            f'yosys -q -p "read_verilog {pal} {spal} {ipal}; hierarchy -check; proc; check -assert" 2>&1 || true',
        ]
        for top, p, f in [('hostbus', pal, 'hostbus.v'), ('staging', spal, 'staging.v'), ('inp', ipal, 'input.v')]:
            lines += [
                f'echo "yosys: {top}"',
                f'yosys -q -p "read_verilog -DSYNTHESIS {p} {ttl} {shlex.quote(sim.path(HERE / f))}; '
                f'hierarchy -check -top {top}" 2>&1'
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
    cycles = 0
    for n in names:
        log = OUT / f'{n}.{tag}.log'
        text = log.read_bytes().decode('utf-8', 'replace').replace('\0', '') if log.exists() else ''
        last = [ln for ln in text.splitlines() if ln.startswith('RESULT')]
        if last and last[-1].startswith('RESULT PASS'):
            kv = dict(x.split('=') for x in last[-1].split()[2:])
            cycles += int(kv.get('cycles', 0))
            print(f'{n}：{last[-1][len("RESULT PASS "):]}')
            continue
        failed += 1
        print(f'{n}：')
        print('  ' + '\n  '.join(ln for ln in text.splitlines() if ln.strip()) if text else '  出力がない')
    print(f'突き合わせ：記録 {len(names)}、バスサイクル {cycles}、食い違い {failed}')
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
