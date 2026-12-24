"""筐体の 3D の場面。case.py が Blender の中で動かす（単独では使わない）。寸法は case_dims.py、単位は mm。"""

import json
import math
import os
import sys

import bmesh
import bpy
from mathutils import Matrix, Vector

HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True
sys.path.insert(0, HERE)
from case_dims import *  # noqa: E402,F403

JOB = json.loads(sys.argv[sys.argv.index('--') + 1])
with open(os.path.join(JOB['out'], 'shapes.json'), encoding='utf-8') as fh:
    S = json.load(fh)
U = 0.01                                                # Blender の 1 = 100 mm
col = None


# ------------------------------------------------------------------ 材質

def rgb(h):
    c = [int(h[i:i + 2], 16) / 255 for i in (1, 3, 5)]
    return [(v / 12.92 if v <= .04045 else ((v + .055) / 1.055) ** 2.4) for v in c] + [1]


def mat(name, color, rough=.5, metal=0.0, bump=0.0, scale=9.0, edge=.35, emit=0.0):
    """edge：角の丸み（mm）。bump：塗装のざらつき。"""
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    n, ln = m.node_tree.nodes, m.node_tree.links
    p = n['Principled BSDF']
    for k, v in (('Base Color', rgb(color)), ('Roughness', rough), ('Metallic', metal)):
        p.inputs[k].default_value = v
    if emit:
        p.inputs['Emission Color'].default_value = rgb(color)
        p.inputs['Emission Strength'].default_value = emit
    last = None
    if edge:
        b = n.new('ShaderNodeBevel')
        b.samples = 6
        b.inputs['Radius'].default_value = edge * U
        last = b.outputs[0]
    if bump:
        tc, t, k = n.new('ShaderNodeTexCoord'), n.new('ShaderNodeTexNoise'), n.new('ShaderNodeBump')
        t.inputs['Scale'].default_value = scale / (10 * U)
        t.inputs['Detail'].default_value = 3
        k.inputs['Strength'].default_value = bump
        k.inputs['Distance'].default_value = .15 * U
        ln.new(tc.outputs['Object'], t.inputs['Vector'])
        ln.new(t.outputs[0], k.inputs['Height'])
        if last:
            ln.new(last, k.inputs['Normal'])
        last = k.outputs[0]
    if last:
        ln.new(last, p.inputs['Normal'])
    return m


def materials():
    return dict(
        body=mat('body', '#d8d5c6', .55, bump=.12, scale=11), black=mat('black', '#15151b', .5, bump=.06, scale=14),
        door=mat('door', '#2b2b33', .32, bump=.03, scale=14), rubber=mat('rubber', '#101012', .8), nickel=mat('nickel', '#c9c9c6', .28, 1),
        gold=mat('gold', '#d9a441', .3, 1, edge=0), screw=mat('screw', '#2a2a30', .35, .8), white=mat('white', '#e2e0d3', .4),
        yellow=mat('yellow', '#ffcc22', .4), rcared=mat('rcared', '#c13a2a', .4),
        red=mat('red', '#ff5533', .38), blue=mat('blue', '#1155bb', .42, bump=.03, scale=14), lamp=mat('lamp', '#ffb020', .4, emit=5, edge=0),
        ink=mat('p_ink', '#333344', .6, edge=0), paper=mat('p_paper', '#eeeedd', .6, edge=0),
        pblue=mat('p_blue', '#1155bb', .5, edge=0), pred=mat('p_red', '#ff5533', .5, edge=0), floor=mat('floor', '#c9c5bb', .7, edge=0))


# ------------------------------------------------------------------ 形

def obj(name, bm, m):
    me = bpy.data.meshes.new(name)
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    bm.to_mesh(me)
    bm.free()
    o = bpy.data.objects.new(name, me)
    me.materials.append(M[m])
    col.objects.link(o)
    return o


def rrect(x0, x1, y0, y1, r, n=8):
    r = max(min(r, (x1 - x0) / 2 - .01, (y1 - y0) / 2 - .01), .001)
    pts = []
    for cx, cy, a in ((x1 - r, y1 - r, 0), (x0 + r, y1 - r, 90), (x0 + r, y0 + r, 180), (x1 - r, y0 + r, 270)):
        for i in range(n + 1):
            t = math.radians(a + 90 * i / n)
            pts.append((cx + r * math.cos(t), cy + r * math.sin(t)))
    return pts


AXES = {'z': lambda a, b, c: (a, b, c), 'y': lambda a, b, c: (a, c, b), 'x': lambda a, b, c: (c, a, b)}


def skin(name, rings, m):
    bm = bmesh.new()
    vs = [[bm.verts.new(Vector(p) * U) for p in r] for r in rings]
    for a, b in zip(vs, vs[1:]):
        for i in range(len(a)):
            j = (i + 1) % len(a)
            bm.faces.new((a[i], a[j], b[j], b[i]))
    bm.faces.new(vs[0][::-1])
    bm.faces.new(vs[-1])
    return obj(name, bm, m)


def slab(name, x0, x1, y0, y1, z0, z1, m, rc=.8, rt=0.0, rb=0.0, axis='z', n=8):
    """axis の向きに見て角が rc で丸い板。rb・rt は手前と奥の縁の丸み。"""
    f, arc = AXES[axis], [math.radians(a) for a in range(0, 91, 15)]
    lay = [(rb * (1 - math.sin(a)), z0 + rb * (1 - math.cos(a))) for a in arc] if rb else [(0, z0)]
    lay += [(rt * (1 - math.cos(a)), z1 - rt * (1 - math.sin(a))) for a in arc] if rt else [(0, z1)]
    return skin(name, [[f(a, b, z) for a, b in rrect(x0 + d, x1 - d, y0 + d, y1 - d, max(rc - d, .02), n)] for d, z in lay], m)


def prism(name, pts, z0, z1, m, axis='y'):
    return skin(name, [[AXES[axis](a, b, z) for a, b in pts] for z in (z0, z1)], m)


def disc(name, cx, cy, r, z0, z1, m, axis='y', n=48):
    return prism(name, [(cx + r * math.cos(2 * math.pi * i / n), cy + r * math.sin(2 * math.pi * i / n)) for i in range(n)], z0, z1, m, axis)


def cut(o, tools):
    bm = bmesh.new()
    for t in tools:
        bm.from_mesh(t.data)
    bm.to_mesh(tools[0].data)
    bm.free()
    for t in tools[1:]:
        bpy.data.objects.remove(t)
    md = o.modifiers.new('cut', 'BOOLEAN')
    md.operation, md.object, md.solver = 'DIFFERENCE', tools[0], 'EXACT'
    bpy.context.view_layer.update()
    me = bpy.data.meshes.new_from_object(o.evaluated_get(bpy.context.evaluated_depsgraph_get()))
    o.modifiers.clear()
    o.data = me
    bpy.data.objects.remove(tools[0])
    return o


def printed(polys, x, z, k, m, face, off):
    """印刷。多角形は y が下向きで、(x, z) が左上。face は front・back・top、off はその面の位置。"""
    cu = bpy.data.curves.new('print', 'CURVE')
    cu.dimensions, cu.fill_mode, cu.extrude = '2D', 'BOTH', .03 * U
    for p in polys:
        for ring in p:
            sp = cu.splines.new('POLY')
            sp.points.add(len(ring) - 1)
            sp.use_cyclic_u = True
            for i, (a, b) in enumerate(ring):
                sp.points[i].co = (a * k * U, -b * k * U, 0, 1)
    o = bpy.data.objects.new('print', cu)
    cu.materials.append(M[m])
    col.objects.link(o)
    up = Matrix.Rotation(math.pi / 2, 4, 'X')
    o.matrix_world = {'front': lambda: Matrix.Translation(Vector((x, off - .02, z)) * U) @ up,
                      'back': lambda: Matrix.Translation(Vector((x, off + .02, z)) * U) @ Matrix.Rotation(math.pi, 4, 'Z') @ up,
                      'top': lambda: Matrix.Translation(Vector((x, z, off + .02)) * U)}[face]()


def label(t, x, z, h, m='ink', face='front', off=0.0, anchor=.5):
    s, k = S['t:' + t], h / 11.3
    printed(s['p'], x - anchor * s['w'] * k * (-1 if face == 'back' else 1), z + h, k, m, face, off)


# ------------------------------------------------------------------ 筐体

def screws(pts):
    for x, y in pts:
        s = disc('screw', x, y, 2.6, H - 1, H - .25, 'screw', 'z')
        cut(s, [slab('c', x - 1.7, x + 1.7, y - .3, y + .3, H - .8, H, 'black', .05), slab('c', x - .3, x + .3, y - 1.7, y + 1.7, H - .8, H, 'black', .05)])


def upper():
    o = slab('upper', 0, W, 0, D, G1, H, 'body', 5, 1.8, .6, n=10)
    cut(o, [slab('c', 1.5, W - 1.5, 1.5, D - 1.5, G1 + 1.5, H - 1.5, 'body', 4)])
    cut(o, [slab('c', 14, W - 14, 16, YB - 1.1, G1 - 1, G1 + 3, 'body', 1)])
    cut(o, [slab('s', *s, H - 8, H + 1, 'black', 2) for s in TOP_SLOTS])
    cut(o, [slab('b', *s, D - 5, D + 2, 'black', 2, axis='y') for s in BACK_SLOTS])
    x0, x1, y0, y1 = LID
    cut(o, [slab('l', *LID, H - 1.2, H + 1, 'black', 3)])
    d = slab('lid', x0 + .5, x1 - .5, y0 + .5, y1 - .5, H - 3, H - .02, 'body', 2.6, .25)
    pts = [(x, y) for x in (x0 + 7, x1 - 7) for y in (y0 + 7, y1 - 7)]
    cut(d, [disc('h', x, y, 2.9, H - .9, H + 1, 'black', 'z') for x, y in pts])
    screws(pts)


def lower():
    o = slab('lower', 0, W, 0, D, 0, G0, 'body', 5, .6, 1.8, n=10)
    cut(o, [slab('c', 1.5, W - 1.5, 1.5, D - 1.5, 1.5, G0 - 1.5, 'body', 4)])
    cut(o, [slab('c', 14, W - 14, 16, YB - 1.1, G0 - 3, G0 + 1, 'body', 1)])
    cut(o, [slab('bk', 8, W - 8, YB - 4.5, D + 5, BACK_Z, G0 + 1, 'body', .5)])        # A の端子はすきまより低い所から始まる
    slab('ledge', 8, W - 8, YB - 1, D - 1.4, BACK_Z - 1.5, BACK_Z, 'black', .3)
    for x in (38, W - 38):
        for y in (38, D - 38):
            slab('foot', x - 15, x + 15, y - 15, y + 15, -FOOT, .5, 'rubber', 15, 0, 1.2, n=12)


def pad_port(cx, yf, z=ZC):
    """コントローラの端子（仮の 15 ピン。本当の形は決まっていない）。"""
    def trap(w, h, s=1.6, r=1.6):
        p = [(cx - w / 2, z + h / 2), (cx - w / 2 + s, z - h / 2), (cx + w / 2 - s, z - h / 2), (cx + w / 2, z + h / 2)]
        q = []
        for i in range(4):
            a, b, c = Vector(p[i - 1]), Vector(p[i]), Vector(p[(i + 1) % 4])
            u, v = (a - b).normalized(), (c - b).normalized()
            for t in range(7):
                t /= 6
                q.append(tuple((b + u * r) * (1 - t) ** 2 + b * 2 * t * (1 - t) + (b + v * r) * t ** 2))
        return q
    cut(prism('shell', trap(25.4, 9), yf - 4.2, yf + 2, 'nickel'), [prism('i', trap(24.4, 8), yf - 5, yf + 3, 'black')])
    prism('insert', trap(24.4, 8), yf - .5, yf + 1, 'black')
    for row, n in ((1.4, 8), (-1.4, 7)):
        for i in range(n):
            disc('pin', cx + (i - (n - 1) / 2) * 2.76, z + row, .5, yf - 3.4, yf, 'gold', n=12)
    for s in (-1, 1):
        disc('post', cx + s * 16.6, z, 2.5, yf - 2.4, yf + 1, 'nickel', n=6)


def front(cart):
    f = slab('face', RS, W - RS, RF, RF + 1.5, G0 - 1, G1 + 1, 'black', .2)
    cut(f, [slab('c', *SLOT, G0 + .8, G1 - .8, RF - 1, RF + 3, 'black', 1, axis='y'), disc('h', RESET, ZC, 3.2, RF - 1, RF + .05, 'black')])
    if cart is None:
        x0, x1 = SLOT[0] + .5, SLOT[1] - .5
        slab('door', x0, x1, G0 + 1.3, G1 - 1.3, RF + .2, RF + 2, 'door', .8, axis='y')
        slab('edge', x0, x1, G0 + 1.3, G0 + 1.3 + EDGE, RF - 1, RF + 1, 'blue', .4, axis='y')
    else:
        slab('cart', 30, 130, cart, cart + 100, ZC - 9, ZC + 9, 'door', 2.5, .8, .8)
        slab('label', 36, 124, cart + 7, cart + 52, ZC + 8.9, ZC + 9.08, 'paper', 1.2)
        for part, m in (('h', 'pblue'), ('v', 'pred')):
            printed(S['mark'][part], 42, cart + 42, 1.2, m, 'top', ZC + 9.1)
        label('CARTRIDGE', 72, cart + 28, 3.2, 'ink', 'top', ZC + 9.1, 0)
    for x in PADS:
        pad_port(x, RF)
    slab('power', *POWER, ZC - 7, ZC + 7, RF - 3.2, RF + 1, 'red', 1.4, 0, .7, axis='y')
    slab('lamp', *LAMP, ZC - 7, ZC + 7, RF - .3, RF + 1, 'lamp', .7, axis='y')
    disc('reset', RESET, ZC, 2.6, RF - .1, RF + 1, 'door')
    x, z, w = LOGO
    k = w / S['logo']['w']
    for part, m in (('lt', 'ink'), ('h', 'pblue'), ('v', 'pred')):
        printed(S['logo'][part], x, z + 10 * k, k, m, 'front', 0)
    for t, x in (('RESET', RESET), ('CONTROL A', PADS[0]), ('CONTROL B', PADS[1]), ('POWER', sum(POWER) / 2)):
        label(t, x, G1 + 2.6, 1.9)


def sides():
    for x, out, fins in ((RS, -1, FINS_LEFT), (W - RS - 1.5, 1, FINS)):
        p = slab('side', x, x + 1.5, RF, YB, G0 - 1, G1 + 1, 'black', .2)
        cut(p, [slab('c', x - 1, x + 3, a + FIN, b, G0 + .5, G1 - .5, 'black', .3) for a, b in zip(fins, fins[1:]) if b - a < 6])
        a, b = (x - 3.2, x + 1) if out < 0 else (x + .5, x + 4.7)
        for y in fins:
            slab('fin', a, b, y, y + FIN, G0, G1, 'black', .3)
    slab('exp', RS - 1.2, RS + 1, *EXP_SIDE, G0 + 1.5, G1 - 1.5, 'door', .5)


def back():
    z1 = G1 + .5
    p = slab('backpanel', 8, W - 8, YB - 1.5, YB, BACK_Z, z1, 'black', .3)
    rca = [(VIDEO, 'yellow')] + [(x, c) for _, a, b in AUDIO for x, c in ((a, 'white'), (b, 'rcared'))]
    cut(p, [disc('h', x, DIN_Z, 9.2, YB - 9, YB + 1, 'black') for _, x in MIDI] + [disc('h', x, RCA_Z, 6.4, YB - 9, YB + 1, 'black') for x, _ in rca] +
        [disc('h', DC_IN, DIN_Z + 1, 8.6, YB - 9, YB + 1, 'black')])
    disc('dc', DC_IN, DIN_Z + 1, 8.4, YB - 3, YB + 3.5, 'nickel')
    disc('dc', DC_IN, DIN_Z + 1, 7, YB, YB + 3.7, 'black')
    for i in range(8):
        a = 2 * math.pi * i / 8
        disc('dcpin', DC_IN + 4.4 * math.cos(a), DIN_Z + 1 + 4.4 * math.sin(a), .8, YB + 3, YB + 4, 'gold', n=12)
    for x, m in rca:
        cut(disc('ring', x, RCA_Z, 4.9, YB - 2, YB + 1.2, m), [disc('h', x, RCA_Z, 4.2, YB - 3, YB + 2, 'black')])
    slab('explid', *EXP_BACK, BACK_Z + 5, z1 - 5, YB, YB + 1, 'black', 1.5, .2, axis='y')
    for x in (EXP_BACK[0] + 5, EXP_BACK[1] - 5):
        for z in (BACK_Z + 9, z1 - 9):
            disc('s', x, z, 2.4, YB + .5, YB + 1.6, 'screw')
    names = [*MIDI, ('VIDEO OUT', VIDEO), ('DC IN', DC_IN)] + [(t, (a + b) / 2) for t, a, b in AUDIO]
    for t, x in names:                                  # 上の箱のひさしに隠れないように、名前は端子の下
        label(t, x, BACK_Z + 1.6, 2.0, 'paper', 'back', YB)
    for _, a, b in AUDIO:
        for t, x in (('L', a), ('R', b)):
            label(t, x, RCA_Z - 9.2, 1.8, 'paper', 'back', YB)
    label('EXPANSION', sum(EXP_BACK) / 2, (BACK_Z + z1) / 2 - 1.2, 2.2, 'paper', 'back', YB + 1)


def boards():
    before = set(bpy.data.objects)
    bpy.ops.import_scene.gltf(filepath=JOB['glb'])
    e = bpy.data.objects.new('boards', None)
    col.objects.link(e)
    for o in set(bpy.data.objects) - before - {e}:
        if o.parent is None:
            o.parent = e
    e.scale = (1000 * U,) * 3
    e.location = Vector(BOARD) * U


# ------------------------------------------------------------------ 光とカメラ

VIEW = {                                                # 位置、見る点、焦点距離、大きさ
    'hero': ((-330, -900, 400), (207, 95, 30), 70, (1920, 1080)), 'front': ((215, -2600, 60), (215, 0, 43), 200, (1920, 620)),
    'right': ((520, -300, 120), (362, 20, 42), 62, (1920, 1080)), 'cart': ((-60, -330, 190), (110, 30, 42), 62, (1920, 1080)),
    'back': ((760, 1190, 420), (222, 215, 30), 70, (1920, 1080)), 'open': ((-420, -1040, 620), (212, 110, 85), 66, (1920, 1280)),
}


def light(loc, to, size, power, c):
    d = bpy.data.lights.new('a', 'AREA')
    d.shape, d.size, d.size_y, d.energy, d.color = 'RECTANGLE', size[0] * U, size[1] * U, power, c
    o = bpy.data.objects.new('a', d)
    col.objects.link(o)
    o.location = Vector(loc) * U
    o.rotation_euler = (Vector(to) * U - o.location).to_track_quat('-Z', 'Y').to_euler()


def studio(scn, behind):
    y = (lambda v: D - v) if behind else (lambda v: v)
    prof = [(-900, -FOOT), (700, -FOOT)] + [(700 + 500 * math.sin(math.radians(a)), 493 - 500 * math.cos(math.radians(a))) for a in range(5, 91, 5)]
    prof.append((1200, 2600))
    bm = bmesh.new()
    r = [[bm.verts.new(Vector((x, y(a), b)) * U) for a, b in prof] for x in (-3000, 3400)]
    for i in range(len(prof) - 1):
        bm.faces.new((r[0][i], r[1][i], r[1][i + 1], r[0][i + 1]))
    for p in obj('floor', bm, 'floor').data.polygons:
        p.use_smooth = True
    light((215, y(200), 900), (215, 155, 0), (1100, 700), 210, (1, .985, .96))
    light((-700, y(-700), 520), (150, 60, 40), (600, 500), 190, (1, .97, .93))
    light((1250, y(-300), 420), (300, 100, 40), (250, 800), 90, (.93, .96, 1))
    w = bpy.data.worlds.new('w')
    scn.world = w
    w.use_nodes = True
    w.node_tree.nodes['Background'].inputs[0].default_value = (.8, .82, .85, 1)
    w.node_tree.nodes['Background'].inputs[1].default_value = .22


def shoot(scn, view):
    pos, to, lens, size = VIEW[view]
    cam = bpy.data.objects.new('cam', bpy.data.cameras.new('cam'))
    col.objects.link(cam)
    scn.camera = cam
    cam.data.sensor_width, cam.data.clip_end, cam.data.lens = 36, 200, lens
    cam.location = Vector(pos) * U
    cam.rotation_euler = (Vector(to) * U - cam.location).to_track_quat('-Z', 'Y').to_euler()
    scn.render.engine = 'CYCLES'
    pr = bpy.context.preferences.addons['cycles'].preferences
    for kind in ('OPTIX', 'CUDA', 'HIP', 'METAL', 'ONEAPI'):
        try:
            pr.compute_device_type = kind
        except TypeError:
            continue
        pr.get_devices()
        if any(d.type == kind for d in pr.devices):
            for d in pr.devices:
                d.use = d.type == kind
            scn.cycles.device = 'GPU'
            break
    draft = JOB['draft']
    scn.cycles.samples, scn.cycles.max_bounces = 48 if draft else 384, 8
    scn.cycles.use_denoising, scn.cycles.denoiser = True, 'OPENIMAGEDENOISE'
    scn.view_settings.view_transform, scn.view_settings.look, scn.view_settings.exposure = 'AgX', 'AgX - Medium High Contrast', 1.35
    scn.render.resolution_x, scn.render.resolution_y = (v // 2 if draft else v for v in size)
    scn.render.filepath = os.path.join(JOB['out'], f'case-{view}.png')
    bpy.ops.render.render(write_still=True)
    print('wrote', scn.render.filepath, flush=True)


for view in JOB['views']:
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    col, M = scene.collection, materials()
    upper()
    raised = set(bpy.data.objects)                      # 'open' で持ち上げるもの
    lower()
    before = set(bpy.data.objects)
    front(-60.0 if view == 'cart' else None)
    raised |= {o for o in set(bpy.data.objects) - before if o.type == 'CURVE' and o.matrix_world.translation.z > G1 * U}
    sides()
    back()
    if JOB['glb']:
        boards()
    if view == 'open':
        for o in raised:
            o.location.z += 120 * U
    studio(scene, view == 'back')
    shoot(scene, view)
