"""CPLD の試し（docs/impl/pcb.md §09、DR-208）。ブロックを Yosys で合成して Microchip の fitter で ATF15xx に入れ、
fitter の後の模型（.vo）を、そのブロックの HDL の模型の試験台とエミュレータの記録で回す。

    py tools/cpld/fit.py bwin            # 合成、fit、突き合わせ
    py tools/cpld/fit.py bwin --no-sim   # 合成と fit だけ

要るもの（リポジトリの外。どれもメーカーの支えはない）：
- Yosys と Icarus Verilog（OSS CAD Suite）。PATH にあるか、展開したフォルダを環境変数 FC85_OSS_CAD に。
- atf15xx_yosys（github.com/hoglet67/atf15xx_yosys）の写しを環境変数 FC85_ATF15XX に。cells.lib と techmap.v を
  使う（利用許諾の表示がないので、このリポジトリには写さない）。その vendor/ に Microchip の fitter（fit1508.exe・
  atmel.std・aprim.lib）を置く。ProChip Designer 5.0.1 のインストーラーから取り出し（Inno Setup なので innoextract で
  走らせずに取り出せる）、SHA-1 を atf15xx_yosys の README の値（下の SHA1）で確かめる。
- 突き合わせの記録は tests/bports_hdl/run.py が emulator/target/bports-hdl/ に作ったもの。

出力は build/cpld/<ブロック>/（合成の記録、EDIF、fit の報告 .fit、JED、.vo）。atf15xx_yosys の流れからの手当て（LOG-66）：
1. fitter は atmel.std を作業のフォルダから探す。写しておかないと "Checking Extra wiring failed" で止まる。
2. cells.lib の TRI の許可の口 EN を、fitter（aprim.lib）と iopadmap の口と同じ ENA にした写しを使う。EDIF の TRI に
   EN と ENA の両方が出ると、fitter は INTERNAL ERROR で止まる。
3. 部品の module の中の 3 状態は、出力のピンの TRI に写らない。ブロックの形（blocks/*_cpld.v）で口にかける。
.vo の門（ANDn・ORn・BUF・INV・XOR2・PRIM_DFFE）は、遅れ 0 の定義をここで書く。Icarus は specify の遅れを使わない
ので、突き合わせは遅れ 0（HDL の模型と同じ）。標準ライブラリだけを使う。
"""
import argparse
import hashlib
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]

# atf15xx_yosys の README にある vendor/ の SHA-1
SHA1 = {
    'aprim.lib': '4ea7f7c5696990d84b587f4145ae0625ae9116eb',
    'atmel.std': '7e7010a44455e01e1db6a1f18f320823dcfb5d61',
    'fit1502.exe': 'fbcd61cd5348b05000ccad3d0e08cf8a8fb94538',
    'fit1504.exe': 'e99b14f68fa5de131aa388503535c51ecdf31295',
    'fit1508.exe': '5f1ef6d220466dff8ac031acbce4e7a55dfed153',
}

# ブロック：合成の最上位と元のファイル、石、突き合わせ（置き換える module、.vo をその口につなぐ形、試験台と記録）
BLOCKS = {
    'bwin': {
        'top': 'bwin_cpld',
        'sources': ['tests/hostbus_hdl/ttl.v', 'tests/bports_hdl/bports_pal.v', 'tools/cpld/blocks/bwin_cpld.v'],
        'device': 'ATF1508AS', 'package': 'PLCC84', 'speed': 15,
        'sim': {
            'tb': 'tb_temporal',
            'replace': ('tests/bports_hdl/temporal.v', 'bwin'),
            'adapter': 'tools/cpld/blocks/bwin_postfit.v',
            'others': ['tests/bports_hdl/bports_pal.v', 'tests/hostbus_hdl/ttl.v', 'tests/bports_hdl/tb_temporal.v'],
            'traces': 'emulator/target/bports-hdl', 'key': 'bfab',
            'plus': ['+cpu={}.bcpu', '+fab={}.bfab', '+vbl={}.bvbl', '+ram0={}.tram0.hex', '+ram={}.tram.hex',
                     '+seed=1'],
        },
    },
}


def fix_lib(text):
    """cells.lib の TRI の許可の口 EN を ENA にする（手当て 2）。"""
    m = re.search(r'cell\(TRI\)\s*\{.*?\n    \}\n', text, re.S)
    if not m or 'pin(EN)' not in m.group(0):
        raise ValueError('cells.lib に EN の口の TRI がない')
    return text[:m.start()] + m.group(0).replace('pin(EN)', 'pin(ENA)') + text[m.end():]


def yosys_script(sources, top, lib, techmap, edif):
    """atf15xx_yosys の run_yosys と同じ段に、平らにしてから 3 状態を拾う段と、定数の後の掃除を足したもの。"""
    p = lambda f: Path(f).as_posix()
    lines = [f'read_liberty -lib {p(lib)}']
    lines += [f'read_verilog -DSYNTHESIS {p(s)}' for s in sources]
    lines += [f'hierarchy -top {top}', 'proc', 'flatten', 'opt', 'tribuf',
              f'synth -flatten -noabc -top {top}',
              f'techmap -map {p(techmap)} -D skip_DFFE_XX_', 'simplemap',
              f'dfflibmap -liberty {p(lib)}', f'abc -liberty {p(lib)}', 'opt_clean -purge',
              'iopadmap -bits -inpad INBUF Q:A -outpad BUF A:Q -toutpad TRI ENA:A:Q -tinoutpad bibuf EN:Q:A:PAD',
              'clean', 'hierarchy', 'stat', 'splitnets -format _',
              'rename -wire -suffix _reg t:*DFF*', 'rename -wire -suffix _comb', 'delete t:$scopeinfo',
              f'write_edif -lsbidx {p(edif)}']
    return '\n'.join(lines) + '\n'


def parse_fit(text):
    """fit の報告から、入ったかと、使った量（使った数, 全部）を拾う。"""
    r = {'fits': bool(re.search(r'^\$Device \S+ fits', text, re.M))}
    for key, pat in (('mc', r'Total Macro cells used\s+(\d+)/(\d+)'), ('io', r'Total I/O pins used\s+(\d+)/(\d+)'),
                     ('ff', r'Total Flip-Flop used\s+(\d+)/(\d+)'),
                     ('din', r'Total dedicated input used:\s*(\d+)/(\d+)')):
        m = re.search(pat, text)
        if m:
            r[key] = (int(m.group(1)), int(m.group(2)))
    m = re.search(r'^Total Pts\s+(\d+)', text, re.M)
    if m:
        r['pt'] = int(m.group(1))
    return r


def prims(vo):
    """.vo が使う門の、遅れ 0 の定義。"""
    ns = {'AND': set(), 'OR': set()}
    for kind, n in re.findall(r'^\s*(AND|OR)(\d+)\s+\w+\s*\(', vo, re.M):
        ns[kind].add(int(n))
    out = ['// ATF15xx の .vo の門（遅れ 0）。tools/cpld/fit.py が書く。', '`timescale 1ns / 1ps',
           'module BUF (Q, A); parameter TPD = 0; output Q; input A; assign Q = A; endmodule',
           'module INV (Q, A); parameter TPD = 0; output Q; input A; assign Q = ~A; endmodule',
           'module XOR2 (Q, A, B); parameter TPD = 0; output Q; input A, B; assign Q = A ^ B; endmodule']
    for kind, op in (('AND', '&'), ('OR', '|')):
        for n in sorted(ns[kind]):
            ins = [f'I{i}' for i in range(n)]
            out.append(f'module {kind}{n} (Q, {", ".join(ins)}); parameter TPD = 0; output Q; '
                       f'input {", ".join(ins)}; assign Q = {f" {op} ".join(ins)}; endmodule')
    # CLK の立上りで CE が H なら D を取る。AR（H で 0）と AS（H で 1）は非同期。.vo は名前なしで置くので UDP にする。
    out.append('''primitive PRIM_DFFE (Q, D, CLK, AR, AS, CE);
    output Q; reg Q;
    input D, CLK, AR, AS, CE;
    table
    //  D  CLK   AR  AS  CE : Q : Q+
        ?   ?    1   ?   ?  : ? : 0;
        ?   ?    0   1   ?  : ? : 1;
        0  (01)  0   0   1  : ? : 0;
        1  (01)  0   0   1  : ? : 1;
        0  (01)  0   0   x  : 0 : 0;
        1  (01)  0   0   x  : 1 : 1;
        ?  (01)  0   0   0  : ? : -;
        0  (0x)  0   0   1  : 0 : 0;
        1  (0x)  0   0   1  : 1 : 1;
        0  (x1)  0   0   1  : 0 : 0;
        1  (x1)  0   0   1  : 1 : 1;
        ?  (?0)  0   0   ?  : ? : -;
        ?  (1x)  0   0   ?  : ? : -;
        *   ?    0   0   ?  : ? : -;
        ?   ?    0   0   *  : ? : -;
        ?   ?  (?0)  0   ?  : ? : -;
        ?   ?    0 (?0)  ?  : ? : -;
    endtable
endprimitive''')
    return '\n'.join(out) + '\n'


def rename_module(src, name, new):
    """Verilog の module の名前を変える（突き合わせで、元の module を .vo の形に置き換えるため）。"""
    out, n = re.subn(rf'^(\s*module\s+){re.escape(name)}\b', rf'\g<1>{new}', src, flags=re.M)
    if n != 1:
        raise ValueError(f'module {name} が 1 つでない（{n}）')
    return out


def check_vendor(vendor):
    """fitter のファイルがそろい、SHA-1 が合うか。合わないものの名前を返す。"""
    bad = []
    for name, h in SHA1.items():
        f = vendor / name
        if not f.exists() or hashlib.sha1(f.read_bytes()).hexdigest() != h:
            bad.append(name)
    return bad


def find_tool(name):
    """OSS CAD Suite の道具の場所と、回すときの環境（Windows では lib を PATH に足す）。"""
    env = dict(os.environ)
    oss = os.environ.get('FC85_OSS_CAD')
    if oss:
        b = Path(oss) / 'bin'
        exe = b / (name + ('.exe' if os.name == 'nt' else ''))
        if exe.exists():
            env['PATH'] = os.pathsep.join([str(b), str(Path(oss) / 'lib'), env.get('PATH', '')])
            return str(exe), env
    w = shutil.which(name)
    return (w, env) if w else (None, env)


def fit(name, work):
    """合成して fit する。fit の報告の値を返す。"""
    blk = BLOCKS[name]
    atf = Path(os.environ.get('FC85_ATF15XX', ''))
    vendor = atf / 'vendor'
    if not (atf / 'cells.lib').exists():
        sys.exit('FC85_ATF15XX に atf15xx_yosys の写しの場所を入れる')
    bad = check_vendor(vendor)
    if bad:
        sys.exit(f'vendor/ の fitter のファイルがないか、SHA-1 が合わない：{", ".join(bad)}')
    yosys, env = find_tool('yosys')
    if not yosys:
        sys.exit('yosys がない（PATH か FC85_OSS_CAD）')
    if work.exists():
        shutil.rmtree(work)
    work.mkdir(parents=True)

    lib = work / 'cells.lib'
    lib.write_text(fix_lib((atf / 'cells.lib').read_text(encoding='ascii')), encoding='ascii')
    edif = work / f'{blk["top"]}.edif'
    ys = work / 'synth.ys'
    ys.write_text(yosys_script([ROOT / s for s in blk['sources']], blk['top'], lib, atf / 'techmap.v', edif),
                  encoding='utf-8')
    r = subprocess.run([yosys, '-q', '-l', str(work / 'yosys.log'), '-s', str(ys)], capture_output=True,
                       text=True, errors='replace', env=env)
    if r.returncode or not edif.exists():
        print((r.stdout + r.stderr)[-2000:])
        sys.exit('合成に失敗した')

    shutil.copy(vendor / 'atmel.std', work / 'atmel.std')          # 手当て 1
    dev = blk['device']
    cmd = [str(vendor / f'fit{dev[3:7]}.exe'), '-i', edif.name, '-ifmt', 'edif', '-o', f'{blk["top"]}.jed',
           '-lib', str(vendor / 'aprim.lib'), '-tech', dev, '-device', blk['package'], '-tpd', str(blk['speed']),
           '-tdi_pullup', 'on', '-tms_pullup', 'on', '-strategy', 'Verilog_sim', 'Verilog']
    if os.name != 'nt':
        cmd = ['wine', *cmd]
    r = subprocess.run(cmd, cwd=work, capture_output=True, text=True, errors='replace')
    (work / 'fitter.log').write_text(r.stdout + r.stderr, encoding='utf-8')
    rep = work / f'{blk["top"]}.fit'
    res = parse_fit(rep.read_text(encoding='latin-1') if rep.exists() else '')
    if not res['fits']:
        print((r.stdout + r.stderr)[-1500:])
    return res


def simulate(name, work):
    """.vo を元の module の代わりに置き、試験台を記録ごとに回す。(記録の数, 食い違った記録の数) を返す。"""
    sim = BLOCKS[name]['sim']
    top = BLOCKS[name]['top']
    iverilog, env = find_tool('iverilog')
    vvp, _ = find_tool('vvp')
    if not iverilog or not vvp:
        print('iverilog・vvp がない（PATH か FC85_OSS_CAD）。突き合わせを飛ばす')
        return 0, 0
    traces = ROOT / sim['traces']
    names = sorted(p.stem for p in traces.glob(f'*.{sim["key"]}'))
    if not names:
        print(f'記録がない（{sim["traces"]}。tests/bports_hdl/run.py で作る）')
        return 0, 0
    vo = work / f'{top}.vo'
    (work / 'prims.v').write_text(prims(vo.read_text(encoding='latin-1')), encoding='utf-8')
    file, module = sim['replace']
    (work / 'model.v').write_text(rename_module((ROOT / file).read_text(encoding='utf-8'), module, f'{module}_rtl'),
                                  encoding='utf-8')
    files = [work / 'prims.v', vo, ROOT / sim['adapter'], *[ROOT / f for f in sim['others'][:-1]],
             work / 'model.v', ROOT / sim['others'][-1]]
    out = work / 'postfit.vvp'
    r = subprocess.run([iverilog, '-g2005', '-s', sim['tb'], '-o', str(out), *map(str, files)],
                       capture_output=True, text=True, errors='replace', env=env)
    if r.returncode:
        print((r.stdout + r.stderr)[-2000:])
        return len(names), len(names)
    failed = 0
    for n in names:
        r = subprocess.run([vvp, '-n', str(out), *[p.format(n) for p in sim['plus']]], cwd=traces,
                           capture_output=True, text=True, errors='replace', env=env)
        res = [ln for ln in r.stdout.splitlines() if ln.startswith('RESULT')]
        print(f'{n}：{res[-1] if res else "結果がない"}')
        if not res or not res[-1].startswith('RESULT PASS'):
            failed += 1
            print('  ' + '\n  '.join([ln for ln in r.stdout.splitlines() if ln.strip()][-10:]))
    return len(names), failed


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('block', choices=sorted(BLOCKS))
    ap.add_argument('--no-sim', action='store_true', help='fitter の後の模型の突き合わせをしない')
    a = ap.parse_args(argv)
    work = ROOT / 'build' / 'cpld' / a.block
    res = fit(a.block, work)
    blk = BLOCKS[a.block]
    if not res['fits']:
        print(f'{blk["device"]}（{blk["package"]}）に入らない。報告は {work}')
        return 1
    use = lambda k: f'{res[k][0]}/{res[k][1]}（{100 * res[k][0] // res[k][1]}%）' if k in res else '?'
    print(f'{blk["device"]}（{blk["package"]}）に入った：マクロセル {use("mc")}、入出力のピン {use("io")}、'
          f'専用の入力 {use("din")}、FF {res.get("ff", ("?",))[0]}、積項 {res.get("pt", "?")}')
    if 'io' in res and res['io'][0] > 0.8 * res['io'][1]:
        print('入出力のピンの余裕が 2 割を切る（pcb.md §09 の目安は 2〜3 割残す）')
    if a.no_sim:
        return 0
    count, failed = simulate(a.block, work)
    if count:
        print(f'突き合わせ：記録 {count}、食い違い {failed}')
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
