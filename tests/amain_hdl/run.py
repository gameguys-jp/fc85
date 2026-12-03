"""A 基板の最上位の模型（tests/amain_hdl/amain.v。DR-185）のつながりを確かめる。

    py tests/amain_hdl/run.py

1. Icarus Verilog で、ブロックの模型（CPU・メモリ部、Staging、入出力の A の分、映像の部、ACRTC のブリッジ）と
   amain.v を組む。口の幅の違いなどの警告があれば失敗にする（-Wall。時刻の単位の警告は数えない）。
2. Yosys で -DSYNTHESIS で読み、hierarchy -check で最上位まで組み、部品の型ごとの数を出す。
3. 動きは確かめない（試験台はない）。動きはブロックごとの模型（tests/hostbus_hdl、video_hdl）が受け持つ。

通れば 0、失敗なら 1、シミュレータがなければ 2。シミュレータの探し方は tests/hostbus_hdl/run.py と同じ。
"""
import collections
import importlib.util
import json
import pathlib
import shlex
import sys

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / 'emulator' / 'target' / 'amain-hdl'
TESTS = HERE.parent
H = TESTS / 'hostbus_hdl'
V = TESTS / 'video_hdl'
SOURCES = [
    H / 'ttl.v', H / 'hostbus_pal.v', H / 'staging_pal.v', H / 'input_pal.v', V / 'video_pal.v',
    H / 'hostbus.v', H / 'staging.v', H / 'input.v', V / 'video.v', V / 'bridge.v',
    HERE / 'amain.v',
]
# 警告のうち数えないもの（ブロックの模型がもともと出すもの）
IGNORE = ('timescale', 'inherits timescale', 'implicit definition', 'Port declaration of', 'not driven')
BLOCKS = {'hostbus': 'u_hb', 'staging': 'u_stg', 'inp_a': 'u_ia', 'video': 'u_vid', 'vbridge': 'u_vb', 'amain': ''}


def find_sim():
    spec = importlib.util.spec_from_file_location('hostbus_hdl_run', H / 'run.py')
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
    files = ' '.join(shlex.quote(sim.path(s)) for s in SOURCES)
    stat = OUT / 'amain.json'
    stat.unlink(missing_ok=True)
    script = '\n'.join([
        f'cd {shlex.quote(sim.path(OUT))}',
        'echo "== iverilog"',
        f'iverilog -g2005 -Wall -s amain -o amain.vvp {files} 2>&1 || echo "IVERILOG FAILED"',
        'echo "== yosys"',
        f'yosys -q -p "read_verilog -DSYNTHESIS {files}; hierarchy -check -top amain; proc; '
        f'write_json {shlex.quote(sim.path(stat))}" 2>&1 | grep -v -e tri-state -e "Replacing memory" '
        f'-e "floating point" -e "Complex async" || true',
    ]) + '\n'
    code, text = sim.run(script, name='amain.sh')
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
    count = collections.Counter()
    for mname, m in y['modules'].items():
        base = mname.split('\\')[1] if mname.startswith('$paramod') else mname
        if base not in BLOCKS:
            continue
        for cname, c in m['cells'].items():
            t = c['type']
            if t.startswith('$') and not t.startswith('$paramod'):
                continue
            tb = t.split('\\')[1] if t.startswith('$paramod') else t
            if tb in BLOCKS:
                continue
            count[tb] += 1
    total = sum(count.values())
    print(f'部品 {total}（' + '、'.join(f'{k} {v}' for k, v in sorted(count.items())) + '）')
    print('結果：' + ('通った' if not bad else f'警告・誤り {len(bad)}'))
    return 0 if not bad else 1


if __name__ == '__main__':
    sys.exit(main())
