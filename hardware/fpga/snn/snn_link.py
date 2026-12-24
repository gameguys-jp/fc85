# SPDX-License-Identifier: CERN-OHL-P-2.0
"""SNN の 1 刻みを計算する板（common/snn_core.v。Tang Nano 20K の設計 snn_20k）の、PC の側。

    base = snn_np.load()                                # 曲の生成のソフトの numpy の模型（重みはそちらにある）
    model = BoardModel(base, SerialPort("COM7"))        # base の代わりに、そのまま作り手（Generator・GenreGen）に渡す

IntNet は板と同じ整数の計算（答え合わせと、板が答えないときの控え）。numpy が要る。
板は 1 刻みに 15〜25 ms ほどかかるので、作り手が 1 刻みを決め終えた時（events_to_input）に次の刻みを先に頼む。
つまみの値は、頼んだ時のものを使う（16 分音符 1 つ遅れて効く）。
"""
import time

import numpy as np

NX, N, NOUT = 139, 512, 93
NEV, NPOS = 93, 20                      # 入力の頭：前の刻みの音 93、小節の位置 16＋4
CBASE = 513536
SHIFT = {"l1_in": 5, "l1_rec": 6, "l2_in": 5, "l2_rec": 5, "out": 6}    # 重みの 1.0 ＝ 2^shift
REPLY = 1 + 128 + NOUT * 3 + 3 + 1


def sat(v, bits):
    return np.clip(v, -(1 << (bits - 1)), (1 << (bits - 1)) - 1)


def csum(words):
    s = 0
    for v in words.tolist():
        s = (((s << 1) | (s >> 31)) + v) & 0xFFFFFFFF
    return s


class IntNet:
    """8 bit の重みと整数の状態。base は l1・l2（w_in・w_rec・b・alpha・rho・beta）と w_out・b_out を持つもの。
    回路の大きさと違えば ValueError。範囲（1.0 ＝ 2^shift の 8 bit）を越えて丸めた重みは notes に書く。"""

    def __init__(self, base):
        self.notes = []
        for k, w, want in (("1 層の入力", base.l1.w_in, (NX, N)), ("1 層の再帰", base.l1.w_rec, (N, N)),
                           ("2 層の入力", base.l2.w_in, (N + NX, N)), ("2 層の再帰", base.l2.w_rec, (N, N)), ("出力", base.w_out, (2 * N, NOUT))):
            if np.shape(w) != want:
                raise ValueError(f"モデルの大きさが回路と違う：{k}が {np.shape(w)}、回路は {want}")
        for (n, k), w in zip(SHIFT.items(), (base.l1.w_in, base.l1.w_rec, base.l2.w_in, base.l2.w_rec, base.w_out)):
            over = int((np.abs(w) > 127.5 / 2 ** k).sum())
            if over:
                self.notes.append(f"{n} の重み {over} 個が範囲 ±{128 / 2 ** k:g} を越え、丸めた（最大 {np.abs(w).max():.2f}）")
        q = lambda w, k: np.clip(np.rint(np.asarray(w, float) * 2.0 ** SHIFT[k]), -128, 127)
        c = lambda w, s: np.rint(np.asarray(w, float) * 2.0 ** s).astype(np.int64)
        self.w = {"l1_in": q(base.l1.w_in, "l1_in"), "l1_rec": q(base.l1.w_rec, "l1_rec"),
                  "l2_in": q(base.l2.w_in, "l2_in"), "l2_rec": q(base.l2.w_rec, "l2_rec"), "out": q(base.w_out, "out")}
        self.c = [(c(l.b, 15), c(l.alpha, 16), c(l.rho, 16), c(l.beta, 14)) for l in (base.l1, base.l2)]
        self.b_out = np.asarray(base.b_out, np.float32)

    def image(self):
        """外の記憶の中身（16 bit の語）。"""
        out = np.zeros((2 * N, 96), np.int8)
        out[:, :NOUT] = self.w["out"]
        k = np.concatenate([np.stack(c, 1) for c in self.c]).astype("<u2")
        raw = b"".join(self.w[n].astype(np.int8).tobytes() for n in ("l1_in", "l1_rec", "l2_in", "l2_rec"))
        return np.frombuffer(raw + out.tobytes() + k.tobytes(), "<u2")

    @staticmethod
    def quant(x):
        return sat(np.rint(np.asarray(x, float) * 256).astype(np.int64), 12)

    def zero(self):
        z = np.zeros(N, np.int64)
        return (z, z, z), (z, z, z)

    def _layer(self, k, xq, st):
        v, a, s = st
        b, al, rh, be = self.c[k]
        w, n = self.w, f"l{k + 1}_"
        acc = ((xq.astype(float) @ w[n + "in"]).astype(np.int64) << (8 - SHIFT[n + "in"])) \
            + ((s.astype(float) @ w[n + "rec"]).astype(np.int64) << (16 - SHIFT[n + "rec"])) + (b << 1)
        tp = 2048 + ((be * a) >> 19)
        a = ((rh * a) >> 16) + np.where(s > 0, 65536 - rh, 0)
        v = sat(((al * v) >> 16) + (((65536 - al) * sat(acc >> 6, 18)) >> 15) - np.where(s > 0, tp, 0), 18)
        s = (v > 2048 + ((be * a) >> 19)).astype(np.int64)
        return s, (v, a, s)

    def step(self, xq, state):
        s1, st1 = self._layer(0, xq, state[0])
        s2, st2 = self._layer(1, np.concatenate([s1 << 8, xq]), state[1])
        s = np.concatenate([s1, s2])
        return s, (s.astype(float) @ self.w["out"]).astype(np.int64), (st1, st2)

    def logits(self, raw):
        return (raw / 2.0 ** SHIFT["out"] + self.b_out).astype(np.float32)


def step_msg(xq):
    p = np.asarray(xq).astype("<i2").tobytes()
    return b"S" + p + bytes([-sum(p) & 255])


def parse_reply(r):
    """(スパイク 1,024、出力の和 93、板の計算の周期)。壊れていれば None。"""
    if len(r) != REPLY or r[:1] != b"S" or sum(r) & 255:
        return None
    s = np.unpackbits(np.frombuffer(r[1:129], np.uint8), bitorder="little").astype(np.int64)
    raw = np.array([int.from_bytes(r[i:i + 3], "little", signed=True) for i in range(129, 129 + 3 * NOUT, 3)])
    return s, raw, int.from_bytes(r[-4:-1], "little") * 256


class SerialPort:
    """Windows のシリアルポート（標準の API だけ）。"""

    def __init__(self, name, baud=1000000):
        import ctypes
        from ctypes import wintypes as w
        self.ct, self.k = ctypes, ctypes.WinDLL("kernel32", use_last_error=True)
        self.k.CreateFileW.restype = w.HANDLE
        self.h = w.HANDLE(self.k.CreateFileW("\\\\.\\" + name, 0xC0000000, 0, None, 3, 0, None))
        if self.h.value == w.HANDLE(-1).value:
            raise OSError(f"{name} を開けない（エラー {ctypes.get_last_error()}）")

        class DCB(ctypes.Structure):
            _fields_ = [("len", w.DWORD), ("baud", w.DWORD), ("flags", w.DWORD), ("r", w.WORD), ("xon", w.WORD), ("xoff", w.WORD),
                        ("size", w.BYTE), ("parity", w.BYTE), ("stop", w.BYTE), ("ch", ctypes.c_char * 5), ("r1", w.WORD)]
        d = DCB(len=ctypes.sizeof(DCB))
        self.k.GetCommState(self.h, ctypes.byref(d))
        d.baud, d.flags, d.size, d.parity, d.stop = baud, 1, 8, 0, 0
        if not self.k.SetCommState(self.h, ctypes.byref(d)):
            raise OSError(f"{name} を {baud} bit/s にできない")
        self.k.SetupComm(self.h, 65536, 65536)
        self.k.SetCommTimeouts(self.h, ctypes.byref((w.DWORD * 5)(0xFFFFFFFF, 0xFFFFFFFF, 20, 0, 2000)))    # 届いた分だけ返す
        self.clear()

    def clear(self):
        self.k.PurgeComm(self.h, 0x000C)

    def write(self, b):
        n = self.ct.c_ulong()
        if not self.k.WriteFile(self.h, b, len(b), self.ct.byref(n), None) or n.value != len(b):
            raise OSError("シリアルポートに書けない")

    def read(self, n, timeout):
        got, end, buf, k = b"", time.perf_counter() + timeout, self.ct.create_string_buffer(4096), self.ct.c_ulong()
        while len(got) < n:
            if not self.k.ReadFile(self.h, buf, min(4096, n - len(got)), self.ct.byref(k), None):
                raise OSError("シリアルポートから読めない")
            got += buf.raw[:k.value]
            if not k.value and time.perf_counter() > end:
                break
        return got

    def close(self):
        self.k.CloseHandle(self.h)


class BoardModel:
    """snn_np.Model の代わり。板が答えなければ、同じ計算を PC で続ける（failed に訳を残す）。"""

    KEEP = 64                           # 控えに移るとき、状態を作り直すのに使う刻みの数

    def __init__(self, base, port, log=print, timeout=0.25):
        self.base, self.port, self.log, self.timeout = base, port, log, timeout
        self.failed, self.local, self.pend, self.past, self.knobs, self.ms = None, None, None, [], None, []
        try:
            self.net = IntNet(base)
        except ValueError as e:             # 回路に合わないモデル：元の模型をそのまま使う
            self.net, self.failed = None, str(e)
            log(f"SNN の板を使わず、PC で続ける：{e}")
            return
        for s in self.net.notes:
            log(s)
        try:
            port.clear()
            port.write(b"I")
            if port.read(1, 1.0) != b"N":
                raise OSError("板が答えない（像が違うか、ポートが違う）")
            self._load()
        except OSError as e:
            self._fail(e)

    def __getattr__(self, k):
        return getattr(self.__dict__["base"], k)

    def _sum(self, a, n):
        self.port.write(b"C" + a.to_bytes(3, "little") + n.to_bytes(3, "little"))
        r = self.port.read(5, 2.0)
        return int.from_bytes(r[1:], "little") if len(r) == 5 and r[:1] == b"K" else None

    def _load(self):
        img = self.net.image()
        want = csum(img)
        if self._sum(0, len(img)) == want:
            return
        t = time.perf_counter()
        for a in range(0, len(img), 1024):
            part = img[a:a + 1024]
            self.port.write(b"W" + a.to_bytes(3, "little") + len(part).to_bytes(2, "little") + part.tobytes())
            if self.port.read(5, 2.0) != b"K" + csum(part).to_bytes(4, "little"):
                raise OSError(f"重みを送る途中で食い違った（語 {a}）")
        if self._sum(0, len(img)) != want:
            raise OSError("送った重みを読み返すと違う")
        self.log(f"SNN の板へ重みを送った（{time.perf_counter() - t:.1f} 秒）")

    def _fail(self, why):
        self.failed = str(why)
        self.log(f"SNN の板を使わず、PC で続ける：{why}")
        st = self.net.zero()
        for x in self.past[-self.KEEP:]:
            st = self.net.step(x, st)[2]
        self.local, self.pend = st, None

    def init_state(self):
        if self.net is None:
            return self.base.init_state()
        if self.local is None:
            try:
                if self.pend is not None:         # 板は計算の間、便りを聞かない
                    self._answer()
                self.port.clear()
                self.port.write(b"Z")
                if self.port.read(1, 1.0) != b"K":
                    raise OSError("状態を 0 に戻せない")
                self.past = []
                return "board"
            except OSError as e:
                self._fail(e)
        self.past, self.pend, self.local = [], None, self.net.zero()
        return "local"

    def _ask(self, xq):
        self.port.write(step_msg(xq))
        self.pend = xq

    def _answer(self):
        xq, self.pend = self.pend, None
        r = parse_reply(self.port.read(REPLY, self.timeout))
        if r is None:
            raise OSError("1 刻みの答えが来ない")
        self.past = self.past[1 - self.KEEP:] + [xq]
        return r

    def step(self, x, state=None):
        """つまみのほか（前の音と小節の位置）が先に頼んだものと同じなら、その答えを使う。"""
        if self.net is None:
            return self.base.step(x, state)
        t = time.perf_counter()
        xq = self.net.quant(x)
        self.knobs = xq[NEV + NPOS:].copy()
        r = None
        if self.local is None:
            try:
                if self.pend is not None:
                    same = np.array_equal(self.pend[:NEV + NPOS], xq[:NEV + NPOS])
                    r = self._answer()
                    r = r if same else None
                if r is None:
                    self._ask(xq)
                    r = self._answer()
            except OSError as e:
                self._fail(e)
                r = None
        if r is None:
            s, raw, self.local = self.net.step(xq, self.local)
            self.past = self.past[1 - self.KEEP:] + [xq]
        else:
            s, raw, _ = r
        self.last = xq
        self.ms.append((time.perf_counter() - t) * 1e3)
        s = s.astype(np.float32)
        return self.net.logits(raw), (s[:N], s[N:]), "local" if self.local is not None else "board"

    def events_to_input(self, *a):
        ev = self.base.events_to_input(*a)
        if self.net is not None and self.local is None and self.knobs is not None and self.pend is None:
            p = self.last[NEV:NEV + NPOS]
            i, j = int(np.argmax(p[:16])) + 1, int(np.argmax(p[16:]))
            pos = np.zeros(NPOS, np.int64)
            pos[i % 16] = pos[16 + (j + i // 16) % 4] = 256
            try:
                self._ask(np.concatenate([self.net.quant(ev), pos, self.knobs]))
            except OSError as e:
                self._fail(e)
        return ev