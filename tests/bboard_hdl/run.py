"""B 基板の最上位の模型（tests/bboard_hdl/bboard.v。DR-184）のつながりを確かめる。

    py tests/bboard_hdl/run.py

1. Icarus Verilog で、ブロックの模型（Fabric、DOC のブリッジの B の側、B の窓、ADPCM の部）と bboard.v を組む。
   口の幅の違いなどの警告があれば失敗にする（-Wall。時刻の単位の警告は数えない）。
2. Yosys で -DSYNTHESIS で読み、hierarchy -check で最上位まで組み、部品の型ごとの数を出す。
3. 動きは確かめない（試験台はない）。動きはブロックごとの模型（tests/fabric_hdl、docboard_hdl、bports_hdl）が受け持つ。

通れば 0、失敗なら 1、シミュレータがなければ 2。シミュレータの探し方は tests/hostbus_hdl/run.py と同じ。
"""
import importlib.util
import json
import pathlib
import re
import shlex
import sys
import collections

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / 'emulator' / 'target' / 'bboard-hdl'
TESTS = HERE.parent
SOURCES = [
    TESTS / 'fabric_hdl' / 'fabric_pal.v',
    TESTS / 'bports_hdl' / 'bports_pal.v',
    TESTS / 'docboard_hdl' / 'docboard_pal.v',
    TESTS / 'hostbus_hdl' / 'ttl.v',
    TESTS / 'fabric_hdl' / 'ttl.v',
    TESTS / 'fabric_hdl' / 'fabric.v',
    TESTS / 'docboard_hdl' / 'docboard.v',
    TESTS / 'bports_hdl' / 'temporal.v',
    TESTS / 'bports_hdl' / 'audio.v',
    HERE / 'bboard.v',
]
# 警告のうち数えないもの（ブロックの模型がもともと出すもの）
IGNORE = ('timescale', 'inherits timescale', 'implicit definition', 'Port declaration of', 'not driven')


def find_sim():
    spec = importlib.util.spec_from_file_location('hostbus_hdl_run', TESTS / 'hostbus_hdl' / 'run.py')
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    mod.OUT = OUT
    return mod.find_sim()


def main():
    sim = find_sim()
    if sim is None:
        print('iverilog・Yosys が見つからない（PATH にも WSL にもない）')
        return 2
    OUT.mkdir(parents=True, exist_ok=True)
    srcs = [s for s in SOURCES if s.exists()]
    files = ' '.join(shlex.quote(sim.path(s)) for s in srcs)
    stat = OUT / 'bboard.json'
    stat.unlink(missing_ok=True)
    script = '\n'.join([
        f'cd {shlex.quote(sim.path(OUT))}',
        'echo "== iverilog"',
        f'iverilog -g2005 -Wall -s bboard -o bboard.vvp {files} 2>&1 || echo "IVERILOG FAILED"',
        'echo "== yosys"',
        f'yosys -q -p "read_verilog -DSYNTHESIS {files}; hierarchy -check -top bboard; proc; '
        f'write_json {shlex.quote(sim.path(stat))}" 2>&1 | grep -v -e tri-state -e "Replacing memory" '
        f'-e "floating point" -e "Complex async" || true',
    ]) + '\n'
    code, text = sim.run(script, name='bboard.sh')
    bad = []
    for line in text.splitlines():
        if 'IVERILOG FAILED' in line or 'ERROR' in line or 'error' in line:
            bad.append(line)
        elif 'warning' in line.lower() and not any(k in line for k in IGNORE):
            bad.append(line)
    for line in bad[:40]:
        print('  ', line)
    if not stat.exists():
        print('Yosys の結果がない')
        return 1
    y = json.loads(stat.read_text(encoding='utf-8'))
    blocks = {'fabric': 'u_fab', 'docb_b': 'u_docb', 'bwin': 'u_win', 'aboard': 'u_aud', 'bboard': ''}
    count = collections.Counter()
    for mname, m in y['modules'].items():
        base = mname.split('\\')[1] if mname.startswith('$paramod') else mname
        if base not in blocks:
            continue
        for cname, c in m['cells'].items():
            t = c['type']
            if t.startswith('$') and not t.startswith('$paramod'):
                continue
            tb = t.split('\\')[1] if t.startswith('$paramod') else t
            if tb in blocks:
                continue
            count[tb] += 1
    total = sum(count.values())
    print(f'部品 {total}（' + '、'.join(f'{k} {v}' for k, v in sorted(count.items())) + '）')
    print('結果：' + ('通った' if not bad else f'警告・誤り {len(bad)}'))
    return 0 if not bad else 1


if __name__ == '__main__':
    sys.exit(main())
