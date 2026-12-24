# SPDX-License-Identifier: CERN-OHL-P-2.0
"""SNN の回路（common/snn_core.v）を、板の全体（UART と SDRAM）ごと Verilator で模擬し、整数の計算 IntNet と突き合わせる。

    py -m unittest discover -s hardware/fpga/snn        # numpy、OSS CAD Suite（環境変数 OSS_CAD_SUITE）、PATH の make・g++
    SNN_NPZ=<snn_np.npz>                                # 乱数の重みの代わりに、学ばせた重みで
"""
import os
import subprocess
import sys
import types
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
FPGA = os.path.dirname(HERE)
sys.path[:0] = [HERE, FPGA]
try:
    import numpy as np
    import snn_link as L
except ImportError:
    np = None
import build  # noqa: E402
import sim  # noqa: E402

STEPS = 6


def base_of(path=None):
    if path:
        d = np.load(path)
        g = lambda k: d[k]
    else:                               # 学ばせた重みに近い広がりの乱数
        r = np.random.default_rng(1)
        s = {"l1_w_in": (0.45, (L.NX, L.N)), "l1_w_rec": (0.11, (L.N, L.N)), "l2_w_in": (0.22, (L.N + L.NX, L.N)),
             "l2_w_rec": (0.15, (L.N, L.N)), "out_w": (0.09, (2 * L.N, L.NOUT)), "l1_b": (0.06, L.N), "l2_b": (0.06, L.N), "out_b": (0.06, L.NOUT)}
        def g(k):
            if k in s:
                return r.normal(size=s[k][1]) * s[k][0]
            return {"alpha": r.uniform(0.4, 0.93, L.N), "rho": r.uniform(0.9, 0.996, L.N), "beta": r.choice([0, 1.6], L.N)}[k[3:]]
    layer = lambda n: types.SimpleNamespace(**{k: g(f"{n}_{k}") for k in ("w_in", "w_rec", "b", "alpha", "rho", "beta")})
    return types.SimpleNamespace(l1=layer("l1"), l2=layer("l2"), w_out=g("out_w"), b_out=g("out_b"))


def inputs(n):
    r = np.random.default_rng(2)
    out = []
    for t in range(n):
        x = np.zeros(L.NX)
        x[r.integers(0, L.NEV, 6)] = 1
        x[L.NEV + t % 16] = x[L.NEV + 16 + t // 16 % 4] = 1
        x[113:119], x[119:123], x[123:125] = r.random(6), r.normal(size=4) * (1 + 9 * (t == 2)), 0.5     # 3 刻み目は 12 bit を越える値
        out.append(L.IntNet.quant(x))
    return out


class Silent:
    """答えない板。"""
    def clear(self): pass
    def write(self, b): pass
    def read(self, n, timeout): return b""


class Board:
    """板の代役。本物と同じく、答えを返し終えるまでに届いた便りは聞かない。"""
    def __init__(self, net): self.net, self.mem, self.out, self.steps, self.deaf = net, np.zeros(1 << 20, np.uint16), b"", 0, 0
    def clear(self): pass
    def read(self, n, timeout): r, self.out = self.out[:n], self.out[n:]; return r

    def write(self, b):
        le = lambda p: int.from_bytes(p, "little")
        if self.out:
            self.deaf += 1
        elif b[:1] == b"I":
            self.out = b"N"
        elif b[:1] == b"Z":
            self.st, self.out = self.net.zero(), b"K"
        elif b[:1] == b"C":
            self.out = b"K" + L.csum(self.mem[le(b[1:4]):le(b[1:4]) + le(b[4:7])]).to_bytes(4, "little")
        elif b[:1] == b"W":
            w = np.frombuffer(b[6:], "<u2")
            self.mem[le(b[1:4]):le(b[1:4]) + len(w)] = w
            self.out = b"K" + L.csum(w).to_bytes(4, "little")
        elif b[:1] == b"S":
            s, raw, self.st = self.net.step(np.frombuffer(b[1:-1], "<i2").astype(np.int64), self.st)
            self.steps += 1
            r = b"S" + np.packbits(s.astype(np.uint8), bitorder="little").tobytes() \
                + b"".join(int(v).to_bytes(3, "little", signed=True) for v in raw) + bytes(3)
            self.out = r + bytes([-sum(r) & 255])


@unittest.skipIf(np is None, "numpy がない")
class Host(unittest.TestCase):
    def test_asks_ahead_and_survives_a_reset(self):
        base = base_of()
        base.events_to_input = lambda k: np.eye(L.NEV)[k % L.NEV]
        net = L.IntNet(base)
        b = Board(net)
        m = L.BoardModel(base, b, log=lambda s: None)
        def play(state, n):                                         # 作り手と同じ順：刻み → 次の入力を決める
            prev, got = np.zeros(L.NEV), []
            for t in range(n):
                pos = np.zeros(L.NPOS)
                pos[t % 16] = pos[16 + t // 16 % 4] = 1
                lg, s, state = m.step(np.concatenate([prev, pos, np.full(26, 0.5)]), state)
                got.append(np.concatenate(s))
                prev = m.events_to_input(int(lg.argmax()))
            return got
        first = play(m.init_state(), 70)
        self.assertEqual(b.steps, 71)                               # 1 刻みに 1 回だけ頼み、最後に 1 つ先
        again = play(m.init_state(), 70)                            # 先に頼んだ答えが残ったまま状態を 0 に戻す
        self.assertIsNone(m.failed)
        self.assertEqual(b.deaf, 0)
        self.assertTrue(np.array_equal(first, again))

    def test_other_models(self):
        base, log = base_of(), []
        base.l1.w_rec[3, 4] = 2.5
        m = L.BoardModel(base, Silent(), log=log.append)            # 範囲を越える重みは知らせ、答えない板では PC で続ける
        self.assertEqual(len(m.net.notes), 1)
        self.assertIsNotNone(m.failed)
        s = m.init_state()
        lg, spikes, s = m.step(np.zeros(L.NX), s)
        self.assertEqual((lg.shape, spikes[0].shape), ((L.NOUT,), (L.N,)))
        base.l1.w_rec = np.zeros((256, 256))                        # 大きさの違うモデル：元の模型に任せる
        base.init_state, base.step = lambda: "s", lambda x, s: ("元の模型", s)
        m = L.BoardModel(base, Silent(), log=log.append)
        self.assertIn("(256, 256)", m.failed)
        self.assertEqual(m.step(None, m.init_state()), ("元の模型", "s"))


@unittest.skipIf(np is None, "numpy がない")
class Circuit(unittest.TestCase):
    def test_board_matches_integer_model(self):
        try:
            tool = build.tool("verilator_bin")
        except Exception as e:
            self.skipTest(f"Verilator がない：{e}")
        work = os.path.join(FPGA, "build", "snn_sim")
        os.makedirs(work, exist_ok=True)
        net = L.IntNet(base_of(os.environ.get("SNN_NPZ")))
        img, xs = net.image(), inputs(STEPS)
        part = img[1000:1040]
        bad = img.copy()
        bad[1000:1040] ^= 0xFFFF                        # W で書き直す
        w = np.append(bad, np.zeros(len(bad) % 2, np.uint16)).reshape(-1, 2).astype(np.int64)
        with open(os.path.join(work, "mem.hex"), "w") as f:
            f.write("\n".join(f"{v:08x}" for v in (w[:, 0] | w[:, 1] << 16).tolist()))
        le = lambda v, n: int(v).to_bytes(n, "little")
        cmds = [(b"I", b"N"), (b"W" + le(1000, 3) + le(40, 2) + part.tobytes(), b"K" + le(L.csum(part), 4)),
                (b"C" + le(900, 3) + le(300, 3), b"K" + le(L.csum(img[900:1200]), 4)), (b"Z", b"K")]
        st, want = net.zero(), []
        for k, x in enumerate(xs):
            m = L.step_msg(x)
            if k == 1:
                cmds.append((m[:-1] + bytes([m[-1] ^ 1]), b"E"))        # 壊れた便り：断って、状態を進めない
            if k == 2:
                cmds.append((m[:100], b""))                             # 途中で切れた便り：捨てて、次を受ける
            s, raw, st = net.step(x, st)
            cmds.append((m, None))
            want.append((s, raw))
        data = b"".join(c for c, _ in cmds)
        with open(os.path.join(work, "in.hex"), "w") as f:
            f.write("\n".join(f"{v:02x}" for v in data))
        with open(os.path.join(work, "len.txt"), "w") as f:
            f.write(f"{len(data)}\n" + "\n".join(f"{len(c)} {L.REPLY if r is None else len(r)}" for c, r in cmds) + "\n")
        env = sim.verilator_env()
        srcs = [os.path.join(FPGA, p).replace("\\", "/") for p in (
            "sim/snn_sim.sv", "sim/sdram_chip.v", "sim/sim_stubs.v", "tang20k/snn_20k.v", "common/snn_core.v", "common/sdram.v",
            "common/uart_rx.v", "common/uart_tx.v")]
        r = subprocess.run([tool, "--binary", "--timing", "-j", "8", "--top-module", "snn_sim", "-Wno-fatal", "-Wno-lint", "-Wno-style",
                            "--Mdir", "obj", "-O3", "-CFLAGS", "-O2", "-MAKEFLAGS", "PYTHON3=" + sys.executable.replace("\\", "/")] + srcs,
                           capture_output=True, encoding="utf-8", errors="replace", env=env, cwd=work)
        self.assertEqual(r.returncode, 0, (r.stdout + r.stderr)[-2000:])
        exe = os.path.join(work, "obj", "Vsnn_sim" + (".exe" if os.name == "nt" else ""))
        for bit in (960, 945, 975):                     # PC の側の速さが ±1.6 % ずれても
            with self.subTest(bit=bit):
                r = subprocess.run([exe, f"+bit={bit}"], capture_output=True, encoding="utf-8", errors="replace", env=env, cwd=work, timeout=300)
                self.assertIn("DONE", r.stdout)
                with open(os.path.join(work, "out.hex")) as f:
                    o = bytes(int(v, 16) for v in f.read().split())
                p, k = 0, 0
                for c, reply in cmds:
                    if reply is not None:
                        self.assertEqual(o[p:p + len(reply)], reply, c[:1])
                        p += len(reply)
                        continue
                    got = L.parse_reply(o[p:p + L.REPLY])
                    self.assertIsNotNone(got, f"刻み {k}")
                    self.assertTrue(np.array_equal(got[0], want[k][0]) and np.array_equal(got[1], want[k][1]), f"刻み {k}")
                    if bit == 960:
                        print(f"刻み {k}：スパイク {int(got[0].sum())}、{got[2] / 48e3:.1f} ms")
                    p, k = p + L.REPLY, k + 1
                self.assertEqual(p, len(o))


if __name__ == "__main__":
    unittest.main()