"""v1 の 7 枚の盤を、部品の 3D の形込みで GLB に書き出す（盤ごとと、筐体の中に重ねた組立て）。盤は読むだけ。

  <KiCad の python> tools/schematic/glb.py            build/3d/ に書く（full と light に、7 枚と組立て）
  <KiCad の python> tools/schematic/glb.py --reuse    build/3d/work の KiCad の GLB を使い回す（盤を変えていないとき）

- 盤の写しに KiCad の標準の 3D の形（STEP）を付け、kicad-cli で GLB にする。形の選び方は mech.py と同じ
  （mech.toml の [[model]]。DIP の IC はソケットの形を足し、ソケットの分だけ浮かせる）。
  形のない部品（遅延線など）は、mech.py が読む外形と高さ（mech.toml の [[height]]）の箱にする。
  筐体の面に出す RCA と DIN のジャック（mech.toml の [edges]）は、その外形と高さを胴にして、口を縁の向きに付けた
  近い形にする（RCA は金属の筒、DIN は 5 ピンの口）。足の寸法は仮なので、形の寸法も目安 [V]。
- 同じ形の部品は 1 つの mesh を使い回し、部品ごとに材質ごとの primitive を 1 つにまとめる。
- full は盤の板が穴・レジスト・シルク込み。light は盤の板を外形の箱 1 つにする（ゲームエンジン向け。ファイルは約 5 分の 1）。
  どちらも銅の線とパッドは入れない。
- 単位は m、Y が上（glTF の決まり）。盤ごとの GLB は外形の左上で盤の下面が原点、+X が KiCad の x、+Z が KiCad の y の向き。
  組立ては A の外形の左上で A の下面が原点。盤の並べ方と高さは mech.py の重ね方と同じ。
- 盤の写しと KiCad の GLB は build/3d/work に残す。書き出しは 7 枚で約 7 分。build/ は git に入れない。
"""
import argparse
import hashlib
import json
import math
import pathlib
import re
import shutil
import struct
import subprocess
import sys

import numpy as np
import pcbnew

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import mech  # noqa: E402

OUT = mech.ROOT / 'build' / '3d'
SKIP = re.compile(r'^(MountingHole|NetTie):')
BOARD_MESH = ('_PCB', '_soldermask', '_silkscreen')
STANDIN = {'name': 'standin', 'pbrMetallicRoughness': {'baseColorFactor': [0.12, 0.12, 0.12, 1.0],
                                                       'metallicFactor': 0.0, 'roughnessFactor': 0.8}}
CT = {5126: np.float32, 5125: np.uint32, 5123: np.uint16, 5121: np.uint8}
NC = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4}


# ---------------------------------------------------------------- 盤の写しに形を付けて書き出す
def kicad_cli():
    for name in ('kicad-cli.exe', 'kicad-cli'):
        p = pathlib.Path(sys.executable).with_name(name)
        if p.exists():
            return str(p)
    return shutil.which('kicad-cli') or 'kicad-cli'


def step_of(f):
    p = pathlib.Path(re.sub(r'\$\{KICAD\d*_3DMODEL_DIR\}', lambda _: str(mech.MODDIR), f)).with_suffix('.step')
    return p if p.exists() else None


def find_model(fp, cfg):
    """(STEP の道, 元から付いていた形) を返す。元の形があれば位置・回転・倍率を引き継ぐ。"""
    for m in fp.Models():
        p = step_of(m.m_Filename)
        if p:
            return p, m
    for rule in cfg.get('model', []):
        hit = re.match(rule['pattern'], fp.GetFPIDAsString())
        if hit:
            p = mech.MODDIR / hit.expand(rule['file'])
            if p.exists():
                return p, None
    return None, None


def model3d(path, base=None, dz=0.0):
    m = pcbnew.FP_3DMODEL()
    m.m_Filename = str(path).replace('\\', '/')
    m.m_Show = True
    if base is not None:
        m.m_Scale = pcbnew.VECTOR3D(base.m_Scale.x, base.m_Scale.y, base.m_Scale.z)
        m.m_Rotation = pcbnew.VECTOR3D(base.m_Rotation.x, base.m_Rotation.y, base.m_Rotation.z)
        m.m_Offset = pcbnew.VECTOR3D(base.m_Offset.x, base.m_Offset.y, base.m_Offset.z + dz)
    else:
        m.m_Offset = pcbnew.VECTOR3D(0, 0, dz)
    return m


def attach(name, cfg, work):
    """盤の写しに 3D の形を付けて work に書き、形のない部品の番号を返す。"""
    bd = pcbnew.LoadBoard(str(mech.ROOT / 'hardware' / 'pcb' / name / f'fc85_{name}.kicad_pcb'))
    sr, sock = cfg['socket_rule'], cfg['stack']['socket']
    miss = []
    for fp in bd.GetFootprints():
        ref, fpid = fp.GetReference(), fp.GetFPIDAsString()
        if SKIP.match(fpid):
            continue
        p, base = find_model(fp, cfg)
        fp.Models().clear()
        if p is None:
            miss.append(ref)
            continue
        dz = 0.0
        if re.match(sr['ref'], ref) and re.search(sr['footprint'], fpid):
            s = p.with_name(p.stem + '_Socket.step')
            if s.exists():
                fp.Models().append(model3d(s, base))
            dz = sock
        fp.Models().append(model3d(p, base, dz))
    bd.Save(str(work / f'fc85_{name}.kicad_pcb'))
    return miss


def export(name, work):
    out = work / f'fc85_{name}.glb'
    out.unlink(missing_ok=True)
    subprocess.run([kicad_cli(), 'pcb', 'export', 'glb', '-o', str(out), '--subst-models', '--include-silkscreen',
                    '--include-soldermask', str(work / f'fc85_{name}.kicad_pcb')],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


# ---------------------------------------------------------------- GLB を読む・書く
def load(path):
    data = path.read_bytes()
    jlen = struct.unpack_from('<I', data, 12)[0]
    j = json.loads(data[20:20 + jlen])
    off = 20 + jlen
    blen = struct.unpack_from('<I', data, off)[0]
    return j, data[off + 8:off + 8 + blen]


def accessor(j, b, i, cache):
    if i not in cache:
        a = j['accessors'][i]
        bv = j['bufferViews'][a['bufferView']]
        dt, n = np.dtype(CT[a['componentType']]), NC[a['type']]
        start = bv.get('byteOffset', 0) + a.get('byteOffset', 0)
        stride = bv.get('byteStride') or dt.itemsize * n
        if stride == dt.itemsize * n:
            arr = np.frombuffer(b, dtype=dt, count=a['count'] * n, offset=start).reshape(a['count'], n)
        else:
            raw = np.frombuffer(b, dtype=np.uint8, count=stride * a['count'], offset=start).reshape(a['count'], stride)
            arr = raw[:, :dt.itemsize * n].copy().view(dt).reshape(a['count'], n)
        cache[i] = arr
    return cache[i]


class Out:
    def __init__(self):
        self.nodes, self.meshes, self.materials, self.acc, self.views = [], [], [], [], []
        self.bin = bytearray()
        self.mat_key, self.mesh_key = {}, {}

    def material(self, m):
        k = json.dumps({x: y for x, y in m.items() if x != 'name'}, sort_keys=True)
        if k not in self.mat_key:
            self.mat_key[k] = len(self.materials)
            self.materials.append(m)
        return self.mat_key[k]

    def _put(self, arr, ctype, typ, target, minmax=False):
        while len(self.bin) % 4:
            self.bin.append(0)
        data = arr.tobytes()
        self.views.append({'buffer': 0, 'byteOffset': len(self.bin), 'byteLength': len(data), 'target': target})
        self.bin += data
        a = {'bufferView': len(self.views) - 1, 'componentType': ctype, 'count': int(arr.shape[0]), 'type': typ}
        if minmax:
            a['min'] = [float(x) for x in arr.min(axis=0)]
            a['max'] = [float(x) for x in arr.max(axis=0)]
        self.acc.append(a)
        return len(self.acc) - 1

    def mesh(self, name, groups):
        """groups：[(材質, 位置 (n,3), 法線 (n,3), 番号 (m,))]。同じ中身の mesh は使い回す。"""
        h = hashlib.sha1()
        for mat, p, _, idx in groups:
            h.update(str(mat).encode())
            h.update(p.tobytes())
            h.update(idx.tobytes())
        k = h.hexdigest()
        if k not in self.mesh_key:
            prims = []
            for mat, p, nrm, idx in groups:
                pa = self._put(p.astype(np.float32), 5126, 'VEC3', 34962, True)
                na = self._put(nrm.astype(np.float32), 5126, 'VEC3', 34962)
                it, ct = (np.uint16, 5123) if p.shape[0] < 65536 else (np.uint32, 5125)
                ia = self._put(idx.astype(it), ct, 'SCALAR', 34963)
                prims.append({'attributes': {'POSITION': pa, 'NORMAL': na}, 'indices': ia, 'material': mat, 'mode': 4})
            self.meshes.append({'name': name, 'primitives': prims})
            self.mesh_key[k] = len(self.meshes) - 1
        return self.mesh_key[k]

    def node(self, d):
        self.nodes.append(d)
        return len(self.nodes) - 1

    def write(self, path, roots):
        while len(self.bin) % 4:
            self.bin.append(0)
        j = {'asset': {'version': '2.0', 'generator': 'fc85 tools/schematic/glb.py (from KiCad GLB export)'},
             'scene': 0, 'scenes': [{'nodes': roots}], 'nodes': self.nodes, 'meshes': self.meshes,
             'materials': self.materials, 'accessors': self.acc, 'bufferViews': self.views,
             'buffers': [{'byteLength': len(self.bin)}]}
        js = json.dumps(j, separators=(',', ':')).encode('utf-8')
        while len(js) % 4:
            js += b' '
        with open(path, 'wb') as f:
            f.write(struct.pack('<III', 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(self.bin)))
            f.write(struct.pack('<II', len(js), 0x4E4F534A))
            f.write(js)
            f.write(struct.pack('<II', len(self.bin), 0x004E4942))
            f.write(self.bin)


def box(x0, y0, z0, x1, y1, z1, skip=()):
    """箱の位置・法線・番号（面ごとに 4 点）。skip は省く面の法線。"""
    P, N, I = [], [], []
    faces = [((1, 0, 0), [(x1, y0, z0), (x1, y1, z0), (x1, y1, z1), (x1, y0, z1)]),
             ((-1, 0, 0), [(x0, y0, z1), (x0, y1, z1), (x0, y1, z0), (x0, y0, z0)]),
             ((0, 1, 0), [(x0, y1, z0), (x0, y1, z1), (x1, y1, z1), (x1, y1, z0)]),
             ((0, -1, 0), [(x0, y0, z1), (x0, y0, z0), (x1, y0, z0), (x1, y0, z1)]),
             ((0, 0, 1), [(x1, y0, z1), (x1, y1, z1), (x0, y1, z1), (x0, y0, z1)]),
             ((0, 0, -1), [(x0, y0, z0), (x0, y1, z0), (x1, y1, z0), (x1, y0, z0)])]
    for n, q in faces:
        if n in skip:
            continue
        b = len(P)
        P += q
        N += [n] * 4
        I += [b, b + 1, b + 2, b, b + 2, b + 3]
    return np.array(P, np.float32), np.array(N, np.float32), np.array(I, np.uint32)


# ---------------------------------------------------------------- 端子の近い形（z の向きが口。z = 0 が胴の前の面）
SEG = 32


def orient(P, N, I):
    """三角形の向きを、点の法線の側に表が向くようにそろえる。"""
    P, N = np.asarray(P, np.float32), np.asarray(N, np.float32)
    T = np.asarray(I, np.uint32).reshape(-1, 3).copy()
    fn = np.cross(P[T[:, 1]] - P[T[:, 0]], P[T[:, 2]] - P[T[:, 0]])
    flip = (fn * (N[T[:, 0]] + N[T[:, 1]] + N[T[:, 2]])).sum(1) < 0
    T[flip] = T[flip][:, [0, 2, 1]]
    return P, N, T.reshape(-1)


def _ring(cx, cy, r, z, angs):
    return [(cx + r * math.cos(a), cy + r * math.sin(a), z) for a in angs]


def _angs(n=SEG):
    return [2 * math.pi * i / n for i in range(n)]


def tube(cx, cy, r, z0, z1, inward=False):
    """z 向きの円筒の側面。inward は内側を表にする（穴の壁）。"""
    a = _angs()
    P = _ring(cx, cy, r, z0, a) + _ring(cx, cy, r, z1, a)
    s = -1 if inward else 1
    N = [(s * math.cos(t), s * math.sin(t), 0) for t in a] * 2
    n = len(a)
    I = []
    for i in range(n):
        j = (i + 1) % n
        I += [i, j, n + j, i, n + j, n + i]
    return orient(P, N, I)


def annulus(cx, cy, r0, r1, z, nz=1):
    """z 向きの輪の面（r0 = 0 なら円板）。"""
    a = _angs()
    n = len(a)
    if r0 <= 0:
        P = [(cx, cy, z)] + _ring(cx, cy, r1, z, a)
        I = [k for i in range(n) for k in (0, 1 + i, 1 + (i + 1) % n)]
    else:
        P = _ring(cx, cy, r0, z, a) + _ring(cx, cy, r1, z, a)
        I = [k for i in range(n) for k in (i, (i + 1) % n, n + (i + 1) % n, i, n + (i + 1) % n, n + i)]
    return orient(P, [(0, 0, nz)] * len(P), I)


def plate_hole(x0, x1, y0, y1, cx, cy, r, z, nz=1):
    """z 向きの長方形の板に、丸い穴をあけた面。"""
    a = set(round(t, 9) for t in _angs())
    for x, y in ((x0, y0), (x1, y0), (x1, y1), (x0, y1)):
        a.add(round(math.atan2(y - cy, x - cx) % (2 * math.pi), 9))
    a = sorted(a)
    out = []
    for t in a:
        dx, dy = math.cos(t), math.sin(t)
        k = min([v for v in ((x1 - cx) / dx if dx > 1e-12 else None, (x0 - cx) / dx if dx < -1e-12 else None,
                             (y1 - cy) / dy if dy > 1e-12 else None, (y0 - cy) / dy if dy < -1e-12 else None)
                 if v is not None])
        out.append((cx + k * dx, cy + k * dy, z))
    n = len(a)
    P = _ring(cx, cy, r, z, a) + out
    I = [k for i in range(n) for k in (i, (i + 1) % n, n + (i + 1) % n, i, n + (i + 1) % n, n + i)]
    return orient(P, [(0, 0, nz)] * len(P), I)


def _mat(name, rgb, metal, rough):
    return {'name': name, 'doubleSided': True,
            'pbrMetallicRoughness': {'baseColorFactor': [*rgb, 1.0], 'metallicFactor': metal, 'roughnessFactor': rough}}


PLASTIC = _mat('jack_plastic', (0.03, 0.03, 0.03), 0.0, 0.55)
METAL = _mat('jack_metal', (0.80, 0.80, 0.78), 1.0, 0.3)
INSUL = _mat('jack_insulator', (0.12, 0.12, 0.12), 0.0, 0.7)
HOLE = _mat('jack_hole', (0.005, 0.005, 0.005), 0.0, 0.9)


class Shape:
    """材質ごとに面を集め、mm から m にして Out.mesh の groups にする。"""
    def __init__(self):
        self.parts, self.mats = {}, {}

    def add(self, mat, pni):
        self.mats[mat['name']] = mat
        self.parts.setdefault(mat['name'], []).append(pni)

    def groups(self, out):
        g = []
        for name, lst in self.parts.items():
            off, P, N, I = 0, [], [], []
            for p, n, i in lst:
                P.append(p)
                N.append(n)
                I.append(i + off)
                off += len(p)
            g.append((out.material(self.mats[name]), (np.concatenate(P) / 1000).astype(np.float32),
                      np.concatenate(N), np.concatenate(I).astype(np.uint32)))
        return g


def rca(W, D, H):
    """直角の RCA ジャック。胴は外形（W×D）と高さ H、筒の外径 8.3 mm・長さ 9 mm、中心の穴 3.2 mm [V]。"""
    s, hc = Shape(), H / 2
    R, r_in, L, rec = 4.15, 3.6, 9.0, 0.6
    s.add(PLASTIC, box(-W / 2, 0, -D, W / 2, H, 0))
    s.add(METAL, tube(0, hc, R, 0, L))
    s.add(METAL, annulus(0, hc, r_in, R, L))
    s.add(METAL, tube(0, hc, r_in, L - rec, L, inward=True))
    s.add(INSUL, annulus(0, hc, 2.0, r_in, L - rec))
    s.add(METAL, annulus(0, hc, 1.6, 2.0, L - rec))
    s.add(HOLE, tube(0, hc, 1.6, L - 7.0, L - rec, inward=True))
    s.add(HOLE, annulus(0, hc, 0, 1.6, L - 7.0))
    return s


def din5(W, D, H):
    """直角の 5 ピン DIN（180 度、MIDI）のジャック。口の径 15.3 mm、奥行き 9 mm、
    差込みの島の径 10.6 mm、ピンは径 7 mm の円の上半分に 45 度おき [V]。"""
    s, hc = Shape(), H / 2
    R, depth, ri, top = 7.65, 9.0, 5.3, -2.5
    s.add(PLASTIC, box(-W / 2, 0, -D, W / 2, H, 0, skip=((0, 0, 1),)))
    s.add(PLASTIC, plate_hole(-W / 2, W / 2, 0, H, 0, hc, R, 0))
    s.add(METAL, tube(0, hc, R, -depth, 0, inward=True))
    s.add(HOLE, annulus(0, hc, ri, R, -depth))
    s.add(INSUL, tube(0, hc, ri, -depth, top))
    s.add(INSUL, annulus(0, hc, 0, ri, top))
    for deg in (0, 45, 90, 135, 180):
        t = math.radians(deg)
        s.add(HOLE, annulus(3.5 * math.cos(t), hc + 3.5 * math.sin(t), 0, 0.75, top + 0.02))
    return s


SHAPES = [(re.compile(r'^fc85:RCA_Jack$'), rca), (re.compile(r'^fc85:DIN-5_Jack$'), din5)]
TURN = {'front': 0, 'right': 90, 'back': 180, 'left': -90}   # 口（+z）を縁の外へ向ける Y 軸まわりの角度


def import_board(out, name, work, info, missing, light, edges):
    """KiCad の GLB を out に入れ、盤の外形の左上を原点にした節の番号を返す。edges は mech.toml の [edges.<盤>]。"""
    j, b = load(work / f'fc85_{name}.glb')
    cache = {}
    mat_map = [out.material(m) for m in j.get('materials', [])]
    mesh_map, mask_mat = {}, None
    for mi, m in enumerate(j['meshes']):
        if light and m.get('name', '').endswith(BOARD_MESH):
            if m['name'].endswith('_soldermask') and mask_mat is None:
                mask_mat = mat_map[m['primitives'][0]['material']]
            mesh_map[mi] = None
            continue
        groups = {}
        for p in m['primitives']:
            mat = mat_map[p['material']] if 'material' in p else out.material(STANDIN)
            pos = accessor(j, b, p['attributes']['POSITION'], cache)
            nrm = accessor(j, b, p['attributes']['NORMAL'], cache) if 'NORMAL' in p['attributes'] else np.zeros_like(pos)
            idx = accessor(j, b, p['indices'], cache).reshape(-1) if 'indices' in p else np.arange(pos.shape[0])
            g = groups.setdefault(mat, ([], [], [], [0]))
            g[0].append(pos)
            g[1].append(nrm)
            g[2].append(idx.astype(np.uint32) + g[3][0])
            g[3][0] += pos.shape[0]
        mesh_map[mi] = out.mesh(m.get('name', ''), [(k, np.concatenate(v[0]), np.concatenate(v[1]),
                                                     np.concatenate(v[2])) for k, v in sorted(groups.items())])
    # 外形の左上（KiCad の座標）：上面の部品の節の位置と、mech.py の位置（外形の左上から）の差
    parts = {p['ref']: p for p in info['parts']}
    ox = oy = None
    for c in j['nodes'][j['scenes'][0]['nodes'][0]].get('children', []):
        n = j['nodes'][c]
        p = parts.get(n.get('name'))
        if p and p['side'] == 'F' and 'translation' in n:
            ox = n['translation'][0] * 1000 - p['at'][0]
            oy = n['translation'][2] * 1000 - p['at'][1]
            break
    if ox is None:
        raise SystemExit(f'{name}: 盤の原点が決まらない')
    base = len(out.nodes)
    for n in j['nodes']:
        d = {k: v for k, v in n.items() if k not in ('mesh', 'children')}
        if 'mesh' in n and mesh_map[n['mesh']] is not None:
            d['mesh'] = mesh_map[n['mesh']]
        if 'children' in n:
            d['children'] = [c + base for c in n['children']]
        out.nodes.append(d)
    kids = [out.node({'name': f'{name}_kicad', 'translation': [-ox / 1000, 0.0, -oy / 1000],
                      'children': [r + base for r in j['scenes'][0]['nodes']]})]
    t = info['thick']
    if light:
        P, N, I = box(0.0, 0.0, 0.0, info['w'] / 1000, t / 1000, info['h'] / 1000)
        mat = mask_mat if mask_mat is not None else out.material(STANDIN)
        kids.append(out.node({'name': f'{name}_board', 'mesh': out.mesh(f'board_{name}', [(mat, P, N, I)])}))
    edge_of = {r: e for e, refs in edges.items() for r in refs}
    for ref in missing:
        p = parts[ref]
        x0, y0, x1, y1 = p['box']
        h = p['h'] or 5.0
        shape = next((f for pat, f in SHAPES if pat.match(p['fp'])), None)
        e = edge_of.get(ref)
        if shape and e in TURN and p['side'] == 'F':
            if e in ('back', 'front'):
                W, D, at = x1 - x0, y1 - y0, [(x0 + x1) / 2, t, y0 if e == 'back' else y1]
            else:
                W, D, at = y1 - y0, x1 - x0, [x0 if e == 'left' else x1, t, (y0 + y1) / 2]
            half = math.radians(TURN[e]) / 2
            m = out.mesh(f'{shape.__name__}_{W:.2f}x{D:.2f}x{h:.2f}', shape(W, D, h).groups(out))
            kids.append(out.node({'name': f'{ref}_{shape.__name__}', 'mesh': m, 'translation': [v / 1000 for v in at],
                                  'rotation': [0.0, math.sin(half), 0.0, math.cos(half)]}))
            continue
        y_lo, y_hi = (t, t + h) if p['side'] == 'F' else (-h, 0.0)
        P, N, I = box(x0 / 1000, y_lo / 1000, y0 / 1000, x1 / 1000, y_hi / 1000, y1 / 1000)
        m = out.mesh(f'standin_{name}_{ref}', [(out.material(STANDIN), P, N, I)])
        kids.append(out.node({'name': f'{ref}_standin', 'mesh': m}))
    return out.node({'name': f'fc85_{name}', 'children': kids})


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--reuse', action='store_true', help='build/3d/work の KiCad の GLB を使い回す')
    args = ap.parse_args(argv)
    cfg = mech.load_cfg()
    work = OUT / 'work'
    work.mkdir(parents=True, exist_ok=True)
    boards = mech.collect(mech.BOARDS, cfg)
    missing = {}
    for name in mech.BOARDS:
        missing[name] = attach(name, cfg, work)
        if not (args.reuse and (work / f'fc85_{name}.glb').exists()):
            export(name, work)
        print(f'{name}：形のない部品 {len(missing[name])}（近い形か箱にする）', ' '.join(missing[name]))
    asm, _ = mech.assembly(cfg)
    z = mech.levels(boards, asm, cfg)
    for light, sub in ((False, 'full'), (True, 'light')):
        d = OUT / sub
        d.mkdir(exist_ok=True)
        edges = cfg.get('edges', {})
        for name in mech.BOARDS:
            out = Out()
            out.write(d / f'fc85_{name}.glb', [import_board(out, name, work, boards[name], missing[name], light,
                                                            edges.get(name, {}))])
        out = Out()
        kids = []
        for name in mech.BOARDS:
            x, y = asm[name][1]                   # A の座標での左上
            bot = z[name][0] - z['a'][0]          # A の下面を 0 に
            r = import_board(out, name, work, boards[name], missing[name], light, edges.get(name, {}))
            kids.append(out.node({'name': f'place_{name}', 'translation': [x / 1000, bot / 1000, y / 1000],
                                  'children': [r]}))
        out.write(d / 'fc85_assembly.glb', [out.node({'name': 'fc85_v1_assembly', 'children': kids})])
        size = sum(f.stat().st_size for f in d.glob('*.glb')) / 1e6
        print(f'{sub}：7 枚と組立て、計 {size:.0f} MB')
    print('書いた所', OUT)


if __name__ == '__main__':
    main()
