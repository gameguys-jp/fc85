"""DOC 子基板の HDL の模型（tests/docboard_hdl。DR-177）を、エミュレータの記録と突き合わせる。

    py tests/docboard_hdl/run.py                # 乱数の筋書き×2（どれも 64000 クロック）
    py tests/docboard_hdl/run.py --quick        # 長さを 4 分の 1 にする

1. エミュレータの試験 doc_trace を、環境変数 FC85_DOC_TRACE を付けて回し、E の周期ごとの DOC のサイクルと E High の窓の
   使い道、Fabric の port 2 のアクセス、68000 のブリッジのアクセス、終わりの波形 RAM を emulator/target/docboard-hdl/ に
   書く（リポジトリには入れない）。
2. Icarus Verilog で PAL（docboard_pal.v と ../fabric_hdl/fabric_pal.v）・../hostbus_hdl/ttl.v・docboard.v・試験台を組み、
   記録ごとに vvp で回す。
3. 全部が RESULT PASS なら 0、食い違いがあれば 1、シミュレータがなければ 2 を返す。

--pal で DRC の PAL の代わりのファイル、--fabric-pal で P2A・HACK の PAL の代わりのファイルを使い、--define で
docboard.v の回路の変え方（`define の名前）を選ぶ（わざと変えた模型が食い違うかの試験）。シミュレータの探し方は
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
OUT = EMU / 'target' / 'docboard-hdl'
TTL = HERE.parent / 'hostbus_hdl' / 'ttl.v'
PAL = HERE / 'docboard_pal.v'
FABRIC_PAL = HERE.parent / 'fabric_hdl' / 'fabric_pal.v'
SOURCES = ['docboard.v', 'tb_doc.v']
FILES = ('*.dcyc', '*.dfab', '*.dcpu', '*.dwave')
PLUS = '+cyc=@.dcyc +fab=@.dfab +cpu=@.dcpu +wave=@.dwave'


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
    """記録の試験を回して記録を書く（数秒）。"""
    for pat in FILES:
        for f in OUT.glob(pat):
            f.unlink()
    env = dict(os.environ, FC85_DOC_TRACE=str(OUT))
    if quick:
        env['FC85_DOC_QUICK'] = '1'
    else:
        env.pop('FC85_DOC_QUICK', None)
    cmd = ['cargo', 'test', '--release', '-p', 'fc85-board', '--test', 'doc_trace']
    print('記録：' + ' '.join(cmd), flush=True)
    r = subprocess.run(cmd, cwd=EMU, env=env, stdout=subprocess.DEVNULL)
    if r.returncode != 0:
        sys.exit('doc_trace が通らない')


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--quick', action='store_true', help='記録の長さを 4 分の 1 にする')
    ap.add_argument('--no-cargo', action='store_true', help='記録を作り直さない（前の記録を使う）')
    ap.add_argument('--pal', type=pathlib.Path, default=PAL, help='docboard_pal.v の代わりに使うファイル')
    ap.add_argument('--fabric-pal', type=pathlib.Path, default=FABRIC_PAL,
                    help='../fabric_hdl/fabric_pal.v の代わりに使うファイル')
    ap.add_argument('--define', action='append', default=[], help='docboard.v の回路の変え方（`define の名前）')
    ap.add_argument('--yosys', action='store_true', help='Yosys でも読む（PAL の検査と、つなぎ方の検査）')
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
    have = sorted(p.stem for p in OUT.glob('*.dcyc'))
    names = [n for n in a.names if n in have] if a.names else have
    if not names:
        print('記録がない')
        return 1
    pal = a.pal.resolve()
    fpal = a.fabric_pal.resolve()
    tag = 'mut' if pal != PAL or fpal != FABRIC_PAL or a.define else 'tb'
    for n in names:
        (OUT / f'{n}.{tag}.log').unlink(missing_ok=True)

    p = shlex.quote(sim.path(pal))
    fp = shlex.quote(sim.path(fpal))
    ttl = shlex.quote(sim.path(TTL))
    src = ' '.join(shlex.quote(sim.path(HERE / s)) for s in SOURCES)
    board = shlex.quote(sim.path(HERE / 'docboard.v'))
    defs = ' '.join('-D' + shlex.quote(d) for d in a.define)
    vvp = f'{tag}_doc.vvp'
    lines = [
        'set -e',
        f'cd {shlex.quote(sim.path(OUT))}',
        f'iverilog -g2005 -Wall {defs} -s tb_doc -o {vvp} {p} {fp} {ttl} {src}',
        'printf "%s\\n" ' + ' '.join(shlex.quote(n) for n in names)
        + f' | xargs -P {max(1, a.jobs)} -I @ sh -c'
        f' "vvp -n {vvp} {PLUS} > @.{tag}.log 2>&1 || true"',
    ]
    if a.yosys:
        lines += [
            'echo "yosys: PAL"',
            f'yosys -q -p "read_verilog {p}; hierarchy -check; proc; check -assert" 2>&1 | grep -v -e tri-state || true',
            'echo "yosys: docb"',
            f'yosys -q -p "read_verilog -DSYNTHESIS {p} {fp} {ttl} {board}; hierarchy -check -top docb" 2>&1'
            ' | grep -v -e tri-state -e "Replacing memory" -e "floating point parameter" || true',
        ]
    code, text = sim.run('\n'.join(lines) + '\n', name=f'{tag}_doc.sh')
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
    total = 0
    for n in names:
        log = OUT / f'{n}.{tag}.log'
        text = log.read_bytes().decode('utf-8', 'replace').replace('\0', '') if log.exists() else ''
        last = [ln for ln in text.splitlines() if ln.startswith('RESULT')]
        if last and last[-1].startswith('RESULT PASS'):
            kv = dict(x.split('=') for x in last[-1].split()[2:])
            total += int(kv.get('cycles', 0))
            body = [ln for ln in text.splitlines() if ln.startswith(('doc ', 'windows:', 'cpu ', 'fabric '))]
            print(f'{n}：{last[-1][len("RESULT PASS "):]}')
            for ln in body:
                print('  ' + ln)
            continue
        failed += 1
        print(f'{n}：')
        print('  ' + '\n  '.join(ln for ln in text.splitlines() if ln.strip()) if text else '  出力がない')
    print(f'突き合わせ：記録 {len(names)}、E の周期 {total}、食い違い {failed}')
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
