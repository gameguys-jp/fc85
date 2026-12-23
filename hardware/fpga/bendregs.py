# SPDX-License-Identifier: CERN-OHL-P-2.0
"""ベンド点の命令（エミュレータの board/src/bend.rs の Bends::command と同じ書き方）を、板の中のベンドの register
（common/bend_regs.v。DR-271）の値に直す。模擬（sim.py --script）が使う。PC の DLL も同じ値を書く。

板の中で要る命令だけを扱う：mode、char、clock doc・adpcm、docbus、docca、adpcm、sig、fifo dsp_in empty=…、factory。
"""
UNITS = 15_120_000_000          # 時刻の単位（1/15.12 GHz）の 1 秒
DOC_HALF_MIN = 5040             # DOC の E の半周期の下限（CLK で 12 MHz。es5503.v の順序が入る 16 周期）
DOC_HALF_MAX = (1 << 24) - 1
ADP_MIN, ADP_MAX = 5040, (1 << 20) - 1      # MSM5205 の発振の周期（3 MHz〜14.4 kHz）
GND, VCC, OPEN = 8, 9, 10       # 4 bit の線の表し方（文字 ROM の番地の 5 bit は 16・17・18）


class BendError(ValueError):
    pass


def _wire(src, find):
    s = src.strip().upper()
    return {"0": GND, "1": VCC, "Z": OPEN}.get(s) if s in ("0", "1", "Z") else find(s)


def _items(spec):
    for item in (x.strip() for x in spec.split(",")):
        if not item:
            continue
        if item.lower() == "normal":
            yield None, None
            continue
        if "=" not in item:
            raise BendError(f"「ピン=つなぎ先」の形でない: {item}")
        yield item.split("=", 1)


def _num(s, prefix):
    if s[:1] != prefix or not s[1:].isdigit():
        raise BendError(f"ピンの名前でない: {s}")
    return int(s[1:])


def _pack(lines, w=4):
    return sum(v << (w * k) for k, v in enumerate(lines))


class Bends:
    """設定と、register の値。"""

    def __init__(self):
        self.bend = False
        self.factory()

    def factory(self):
        self.doc = 1890                         # CLK の周期（8 MHz）
        self.adp = 39375                        # 384 kHz
        self.one = False
        self.empty = None                       # fifo dsp_in empty=（None は外す）
        self.ca = list(range(4))
        self.pins = list(range(5))              # D0〜D3、RESET
        self.a = list(range(8))
        self.ad = list(range(8))
        self.char_a = list(range(15))           # 4 bit の GND・VCC・OPEN は 16・17・18 で持つ
        self.char_d = list(range(8))

    def command(self, line):
        head, _, rest = line.strip().partition(" ")
        head, rest = head.lower(), rest.strip()
        if head == "mode":
            v = rest.lower()
            if v not in ("normal", "bend", "toggle"):
                raise BendError(f"mode は normal・bend・toggle: {line}")
            self.bend = not self.bend if v == "toggle" else v == "bend"
        elif head == "factory":
            self.factory()
        elif head == "sig":
            if rest.lower() not in ("both", "one"):
                raise BendError(f"sig は both・one: {line}")
            self.one = rest.lower() == "one"
        elif head == "clock":
            f = rest.split()
            if len(f) < 2 or f[0].lower() not in ("doc", "adpcm"):
                raise BendError(f"板の中のクロックは doc・adpcm: {line}")
            off = f[1].lower() == "off"
            hz = 0.0 if off else float(f[1])
            if not off and not hz > 0:
                raise BendError(f"周波数でない: {f[1]}")
            if f[0].lower() == "doc":
                self.doc = 1890 if off else max(1, int(UNITS / hz + 0.5))
            else:
                self.adp = 39375 if off else max(1, int(UNITS / hz + 0.5))
        elif head == "fifo":
            f = rest.lower().split()
            if not f or f[0] != "dsp_in":
                raise BendError(f"板の中の FIFO は dsp_in: {line}")
            for item in f[1:]:
                if item in ("open", "empty=open"):
                    self.empty = None
                elif item in ("empty=0", "empty=1"):
                    self.empty = int(item[-1])
                else:
                    raise BendError(f"板の中では empty だけ: {item}")
        elif head == "docca":
            for pin, src in _items(rest):
                if pin is None:
                    self.ca = list(range(4))
                else:
                    self.ca[self._ca(pin)] = _wire(src, self._ca)
        elif head == "adpcm":
            for pin, src in _items(rest):
                if pin is None:
                    self.pins = list(range(5))
                else:
                    self.pins[self._adp(pin)] = _wire(src, self._adp)
        elif head == "docbus":
            for pin, src in _items(rest):
                if pin is None:
                    self.a, self.ad = list(range(8)), list(range(8))
                    continue
                ad, k = self._doc(pin)

                def find(s, ad=ad):
                    ad2, m = self._doc(s)
                    if ad2 != ad:
                        raise BendError(f"ほかのバスの線にはつなげない: {s}")
                    return m
                (self.ad if ad else self.a)[k] = _wire(src, find)
        elif head == "char":
            for pin, src in _items(rest):
                if pin is None:
                    self.char_a, self.char_d = list(range(15)), list(range(8))
                    continue
                kind, k = self._char(pin)

                def find(s, kind=kind):
                    kind2, m = self._char(s)
                    if kind2 != kind:
                        raise BendError(f"つなげない線: {s}")
                    return m
                v = _wire(src, find)
                if kind == "A":
                    self.char_a[k] = v + 8 if src.strip().upper() in ("0", "1", "Z") else v
                else:
                    self.char_d[k] = v
        else:
            raise BendError(f"板の中のベンドでない: {line}")

    @staticmethod
    def _ca(s):
        s = s.strip().upper()
        if s not in ("CA0", "CA1", "CA2", "CA3"):
            raise BendError(f"ピンの名前でない（CA0〜CA3）: {s}")
        return int(s[2])

    @staticmethod
    def _adp(s):
        s = s.strip().upper()
        if s not in ("D0", "D1", "D2", "D3", "RESET"):
            raise BendError(f"ピンの名前でない（D0〜D3・RESET）: {s}")
        return 4 if s == "RESET" else int(s[1])

    @staticmethod
    def _doc(s):
        s = s.strip().upper()
        n = _num(s, s[:1]) if s[:1] in ("A", "D") else 99
        if n >= (16 if s[:1] == "A" else 8):
            raise BendError(f"DOC のピンの名前でない（A0〜A15・D0〜D7）: {s}")
        return (s[0] == "D" or n >= 8), n % 8

    @staticmethod
    def _char(s):
        s = s.strip().upper()
        n = _num(s, s[:1]) if s[:1] in ("A", "D") else 99
        if n >= (15 if s[:1] == "A" else 8):
            raise BendError(f"ピンの名前でない（A0〜A14・D0〜D7）: {s}")
        return s[0], n

    def regs(self):
        """register の値の表（番地 0〜10）。通常モードなら工場出荷の値。"""
        b = self
        if not b.bend:
            b = Bends()
        ch = _pack(b.char_a, 5)
        return {
            0: min(max(4 * b.doc, DOC_HALF_MIN), DOC_HALF_MAX),
            1: min(max(b.adp, ADP_MIN), ADP_MAX),
            2: int(b.one) | (2 if b.empty == 0 else 4 if b.empty == 1 else 0),
            3: _pack(b.ca), 4: _pack(b.pins), 5: _pack(b.a), 6: _pack(b.ad),
            7: ch & 0x3FFFFFFF, 8: ch >> 30 & 0x3FFFFFFF, 9: ch >> 60, 10: _pack(b.char_d),
        }
