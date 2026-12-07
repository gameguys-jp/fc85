"""v1 の 7 枚の部品表を作り、§03 の 8（すべての部品に 1985年の型番と、シンボルとフットプリントがある）を確かめる（pcb.md §05 の 9）。

    py tools/schematic/bom.py              # 点検の結果（出典のない型番の一覧）
    py tools/schematic/bom.py --table      # 型番ごとの表（盤ごとの数、シンボル、フットプリント、出典）

部品は結線表（emulator/target/schematic/<基板>.json。`py tools/schematic/netlist.py <基板>` が書く）から読む。
1985年の出典は era.toml（型番 → 1984年以前か 1985年の資料と頁、書いてある文書）。半導体と発振子・遅延線
（番号が U・Q・D・DL・X・Y の部品）は era.toml に行が要る。src が空の行は「出典なし [V]」として数える。
受動部品とコネクタは型番の出典を求めない（汎用の品）。
シンボルかフットプリントのない部品、era.toml に行のない型番があれば、終わりの値を 1 にする。
"""
import argparse
import collections
import json
import pathlib
import re
import sys
import tomllib

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
NETS = ROOT / 'emulator' / 'target' / 'schematic'
ACTIVE = re.compile(r'^(U|Q|D|DL|X|Y)\d')


def boards():
    return sorted(p.stem for p in (HERE / 'boards').glob('*.toml'))


def load_era():
    with open(HERE / 'era.toml', 'rb') as f:
        return tomllib.load(f)


def survey():
    """型番 → {'part', 'symbol', 'footprint', 'boards': Counter, 'active'}。部品の番号はシンボルなどの欠けの報告に使う。"""
    kinds = {}
    bad = []
    for b in boards():
        path = NETS / f'{b}.json'
        if not path.exists():
            raise SystemExit(f'{path.relative_to(ROOT)} がない（py tools/schematic/netlist.py {b}）')
        for ref, p in json.loads(path.read_text(encoding='utf-8'))['parts'].items():
            if not p.get('symbol') or not p.get('footprint'):
                bad.append(f'{b}:{ref}')
            k = kinds.setdefault(p['value'], {'part': p['part'], 'symbol': p.get('symbol'),
                                              'footprint': p.get('footprint'), 'boards': collections.Counter(),
                                              'active': False})
            k['boards'][b] += 1
            k['active'] |= bool(ACTIVE.match(ref))
    return kinds, bad


def era_of(era, value, part):
    """era.toml の行。型番で引き、なければ部品の名前（OSC_DIP14 など）で引く。"""
    return era.get(value) or era.get(part)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--table', action='store_true', help='型番ごとの表を出す')
    a = ap.parse_args(argv)
    era = load_era()
    kinds, bad = survey()
    n = sum(sum(k['boards'].values()) for k in kinds.values())
    act = {v: k for v, k in kinds.items() if k['active']}
    missing = sorted(v for v, k in act.items() if era_of(era, v, k['part']) is None)
    nosrc = sorted(v for v, k in act.items() if v not in missing and not era_of(era, v, k['part']).get('src'))
    if a.table:
        print('型番\t部品\t' + '\t'.join(boards()) + '\t計\tシンボル\tフットプリント\t出典')
        for v in sorted(kinds, key=lambda v: (not kinds[v]['active'], kinds[v]['part'], v)):
            k = kinds[v]
            e = era_of(era, v, k['part']) or {}
            src = '；'.join(e.get('src', [])) or ('[V] ' + e.get('note', '') if k['active'] else '（汎用）')
            print('\t'.join([v, k['part']] + [str(k['boards'][b] or '') for b in boards()] +
                            [str(sum(k['boards'].values())), k['symbol'] or '—', k['footprint'] or '—', src]))
    na = sum(sum(k['boards'].values()) for k in act.values())
    print(f'v1 の {len(boards())} 枚：部品 {n}、型番 {len(kinds)} 種。出典を求める型番 {len(act)} 種（{na} 個）、'
          f'うち 1985年以前の出典あり {len(act) - len(missing) - len(nosrc)} 種、出典なし [V] {len(nosrc)} 種')
    for v in nosrc:
        k = kinds[v]
        e = era_of(era, v, k['part'])
        where = '・'.join(f'{b} {c}' for b, c in sorted(k['boards'].items()))
        print(f'  [V] {v}（{where}）：{e.get("note", "")}')
    if missing:
        print('era.toml に行のない型番：' + '、'.join(missing))
    used = {v for v in act} | {k['part'] for k in act.values()}
    stale = sorted(set(era) - used)
    if stale:
        print('era.toml の使われていない行：' + '、'.join(stale))
    if bad:
        print('シンボルかフットプリントのない部品：' + '、'.join(bad))
    else:
        print('シンボルとフットプリント：全部品にある')
    return 1 if missing or bad else 0


if __name__ == '__main__':
    sys.exit(main())
