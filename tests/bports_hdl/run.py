"""B 基板の HDL の模型（tests/bports_hdl）を、エミュレータの記録と突き合わせる。Temporal RAM の部（Temporal の窓の解読と
答え、Temporal 子基板。DR-173）と、ADPCM・本体 DAC・音声クロックの部（ADPCM の窓。DR-174）。

    py tests/bports_hdl/run.py                  # 全部（部ごとに乱数の筋書き×2、どれも 3 フレーム）
    py tests/bports_hdl/run.py --quick          # 長さを 4 分の 1 にする
    py tests/bports_hdl/run.py --part audio     # 1 つの部だけ（temporal か audio）
    py tests/bports_hdl/run.py --part fpga      # 音声の部の記録で FPGA の HDL（hardware/fpga/common。DR-243）
    py tests/bports_hdl/run.py --part temporal_fpga   # Temporal の部の記録で FPGA の HDL（DR-244）

1. エミュレータの試験（Temporal は bports_trace、音声は audio_trace）を、環境変数 FC85_BPORTS_TRACE を付けて回し、
   窓の 68000 のバスサイクルと PORT_RESET・AUDIO_N・RESET 命令、Fabric のアクセス、VBLANK・V̄C̄K̄ の変化、状態を
   emulator/target/bports-hdl/ に書く（リポジトリには入れない）。
2. Icarus Verilog で PAL（bports_pal.v）・../hostbus_hdl/ttl.v・temporal.v（・audio.v）・試験台を組み、記録ごとに vvp で
   回す。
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
OUT = EMU / 'target' / 'bports-hdl'
TTL = HERE.parent / 'hostbus_hdl' / 'ttl.v'
PAL = HERE / 'bports_pal.v'

# 部ごとの記録の試験、試験台、記録の拡張子、vvp の引数、Yosys で組む最上位
PARTS = {
    'temporal': {
        'test': 'bports_trace',
        'top': 'tb_temporal',
        'sources': ['temporal.v', 'tb_temporal.v'],
        'key': 'bfab',
        'files': ('*.bcpu', '*.bfab', '*.bvbl', '*.hex'),
        'plus': '+cpu=@.bcpu +fab=@.bfab +vbl=@.bvbl +ram0=@.tram0.hex +ram=@.tram.hex',
        'yosys': [('temporal.v', 'bwin'), ('temporal.v', 'tboard')],
    },
    'audio': {
        'test': 'audio_trace',
        'top': 'tb_audio',
        'sources': ['temporal.v', 'audio.v', 'tb_audio.v'],
        'key': 'afab',
        'files': ('*.acpu', '*.afab', '*.avck', '*.ast'),
        'plus': '+cpu=@.acpu +fab=@.afab +vck=@.avck +st=@.ast',
        'yosys': [('audio.v', 'aboard')],
    },
    # FPGA の HDL（hardware/fpga/common）を音声の部と同じ記録で回す（DR-243）。外部のクロックの記録（_ext）は回せない。
    'fpga': {
        'test': 'audio_trace',
        'top': 'tb_audio_fpga',
        'sources': ['../../hardware/fpga/common/fifo64.v', '../../hardware/fpga/common/msm5205.v',
                    '../../hardware/fpga/common/adpcm_dac.v', '../../hardware/fpga/common/audio_clk.v',
                    'tb_audio_fpga.v'],
        'key': 'afab',
        'files': ('*.acpu', '*.afab', '*.avck', '*.ast'),
        'plus': '+cpu=@.acpu +fab=@.afab +vck=@.avck +st=@.ast',
        'yosys': [],
        'pal': False,
        'skip': '_ext',
    },
    # FPGA の Temporal 子基板と窓（hardware/fpga/common/temporal_fpga.v）を Temporal の部と同じ記録で回す（DR-244）。
    'temporal_fpga': {
        'test': 'bports_trace',
        'top': 'tb_temporal_fpga',
        'sources': ['../../hardware/fpga/common/temporal_fpga.v', 'tb_temporal_fpga.v'],
        'key': 'bfab',
        'files': ('*.bcpu', '*.bfab', '*.bvbl', '*.hex'),
        'plus': '+cpu=@.bcpu +fab=@.bfab +vbl=@.bvbl +ram0=@.tram0.hex +ram=@.tram.hex',
        'yosys': [],
        'pal': False,
    },
}
SOURCES = sorted({s for p in PARTS.values() for s in p['sources']})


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


def make_traces(part, quick):
    """記録の試験を回して記録を書く（数秒）。"""
    for pat in PARTS[part]['files']:
        for f in OUT.glob(pat):
            f.unlink()
    env = dict(os.environ, FC85_BPORTS_TRACE=str(OUT))
    if quick:
        env['FC85_BPORTS_QUICK'] = '1'
    else:
        env.pop('FC85_BPORTS_QUICK', None)
    cmd = ['cargo', 'test', '--release', '-p', 'fc85-board', '--test', PARTS[part]['test']]
    print('記録：' + ' '.join(cmd), flush=True)
    r = subprocess.run(cmd, cwd=EMU, env=env, stdout=subprocess.DEVNULL)
    if r.returncode != 0:
        sys.exit(f'{PARTS[part]["test"]} が通らない')


def run_part(sim, part, a):
    """1 つの部を組んで回す。(記録の数, Fabric のアクセスの数, 食い違い) を返す。記録がなければ None。"""
    cfg = PARTS[part]
    if not a.no_cargo and cfg['test'] not in a.made:
        make_traces(part, a.quick)
        a.made.add(cfg['test'])
    have = sorted(p.stem for p in OUT.glob(f'*.{cfg["key"]}'))
    if cfg.get('skip'):
        have = [n for n in have if not n.endswith(cfg['skip'])]
    names = [n for n in a.names if n in have] if a.names else have
    if not names:
        return None
    pal = a.pal.resolve()
    tag = 'mut' if pal != PAL else 'tb'
    if not cfg.get('pal', True):
        if tag == 'mut':
            return 0, 0, 0                # PAL の式を変えても FPGA の HDL は変わらない
        tag = 'fpga'
    for n in names:
        (OUT / f'{n}.{tag}.log').unlink(missing_ok=True)

    p = shlex.quote(sim.path(pal))
    ttl = shlex.quote(sim.path(TTL))
    src = ' '.join(shlex.quote(sim.path((HERE / s).resolve())) for s in cfg['sources'])
    lib = f'{p} {ttl} ' if cfg.get('pal', True) else ''
    vvp = f'{tag}_{part}.vvp'
    lines = [
        'set -e',
        f'cd {shlex.quote(sim.path(OUT))}',
        f'iverilog -g2005 -Wall -s {cfg["top"]} -o {vvp} {lib}{src}',
        'printf "%s\\n" ' + ' '.join(shlex.quote(n) for n in names)
        + f' | xargs -P {max(1, a.jobs)} -I @ sh -c'
        f' "vvp -n {vvp} {cfg["plus"]} +seed={a.seed} > @.{tag}.log 2>&1 || true"',
    ]
    if a.yosys:
        lines += [
            'echo "yosys: PAL"',
            f'yosys -q -p "read_verilog {p}; hierarchy -check; proc; check -assert" 2>&1 || true',
        ]
        for file, top in cfg['yosys']:
            f = shlex.quote(sim.path(HERE / file))
            lines += [
                f'echo "yosys: {top}"',
                f'yosys -q -p "read_verilog -DSYNTHESIS {p} {ttl} {f}; hierarchy -check -top {top}" 2>&1'
                ' | grep -v -e tri-state -e "Replacing memory" -e "floating point parameter" || true',
            ]
    code, text = sim.run('\n'.join(lines) + '\n', name=f'{tag}_{part}.sh')
    warn = [ln for ln in text.splitlines() if ln.strip() and 'timescale' not in ln]
    if code != 0:
        print('\n'.join(warn))
        print(f'{part}：組立てか実行に失敗した')
        return len(names), 0, len(names)
    if warn:
        print('\n'.join(warn))

    failed = 0
    if a.yosys and 'ERROR' in text:
        failed += 1
    total = 0
    for n in names:
        log = OUT / f'{n}.{tag}.log'
        text = log.read_bytes().decode('utf-8', 'replace').replace('\0', '') if log.exists() else ''
        last = [ln for ln in text.splitlines() if ln.startswith('RESULT')]
        if last and last[-1].startswith('RESULT PASS'):
            kv = dict(x.split('=') for x in last[-1].split()[2:])
            total += int(kv.get('fabric', 0))
            print(f'{n}：{last[-1][len("RESULT PASS "):]}')
            continue
        failed += 1
        print(f'{n}：')
        print('  ' + '\n  '.join(ln for ln in text.splitlines() if ln.strip()) if text else '  出力がない')
    return len(names), total, failed


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--quick', action='store_true', help='記録の長さを 4 分の 1 にする')
    ap.add_argument('--no-cargo', action='store_true', help='記録を作り直さない（前の記録を使う）')
    ap.add_argument('--part', choices=['all', *PARTS], default='all', help='回す部（既定は全部）')
    ap.add_argument('--pal', type=pathlib.Path, default=PAL, help='bports_pal.v の代わりに使うファイル')
    ap.add_argument('--yosys', action='store_true', help='Yosys でも読む（PAL の検査と、つなぎ方の検査）')
    ap.add_argument('--seed', type=int, default=1, help='68000 のストローブの遅れなどの乱数の種')
    ap.add_argument('--jobs', type=int, default=os.cpu_count() or 2, help='同時に回す vvp の数')
    ap.add_argument('names', nargs='*', help='回す記録の名前（既定は全部）')
    a = ap.parse_args(argv)
    a.made = set()

    OUT.mkdir(parents=True, exist_ok=True)
    sim = find_sim()
    if sim is None:
        print('iverilog・vvp が見つからない（PATH にも WSL にもない）')
        return 2
    parts = list(PARTS) if a.part == 'all' else [a.part]
    count = total = failed = 0
    for part in parts:
        r = run_part(sim, part, a)
        if r is None:
            if not a.names:
                print(f'{part}：記録がない')
                failed += 1
            continue
        count, total, failed = count + r[0], total + r[1], failed + r[2]
    if count == 0:
        print('記録がない')
        return 1
    print(f'突き合わせ：記録 {count}、Fabric のアクセス {total}、食い違い {failed}')
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
