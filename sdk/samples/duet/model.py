"""SAMPLE 13 の DSP（synth.dsp）の表と、ビットまで同じ計算のモデル。build.py が表を tables.inc に書き、
test_build.py がモデルと式を比べる。値はこのサンプルの [P]。"""

import math

AUDIO_N = 512                   # 8 MHz ÷ 512 ＝ 15.625 kHz（main.c の AUDIO_N）
SR = 8e6 / AUDIO_N
VOL_SCALE = 85                  # protocol.inc と同じ
PEAK = 32000                    # 波形の表の山


def note_hz(n):
    return 440 * 2 ** ((n - 69) / 12)


TAB_NOTE = [round(note_hz(n) * 65536 / SR) & 0xFFFF for n in range(128)]


def _wave(harmonics):
    raw = [sum(a * math.sin(2 * math.pi * h * i / 256) for h, a in harmonics) for i in range(256)]
    top = max(abs(x) for x in raw)
    return [round(x / top * PEAK) for x in raw]


WAVES = [
    _wave([(1, 1.0), (2, 0.3), (3, 0.1)]),                  # SOFT
    _wave([(h, 1 / h) for h in range(1, 9)]),               # BRIGHT
    _wave([(h, 1 / h) for h in range(1, 8, 2)]),            # HOLLOW
]


def s16(x):
    x &= 0xFFFF
    return x - 0x10000 if x & 0x8000 else x


class Dsp:
    """synth.dsp の 1 標本。voices は [位相, 増し分, 音量（掛ける値）, 波形の番号] の列。"""

    def __init__(self, voices):
        self.voices = [[0, 0, 0, 0] for _ in range(voices)]

    def note(self, v, n):
        self.voices[v][1] = TAB_NOTE[n]

    def vol(self, v, x):
        self.voices[v][2] = x * VOL_SCALE

    def wave(self, v, w):
        self.voices[v][3] = w

    def sample(self):
        mix = 0
        for v in self.voices:
            v[0] = (v[0] + v[1]) & 0xFFFF
            w = WAVES[v[3]][((s16(v[0]) >> 8) + 128) & 0xFF]
            mix = ((mix << 16) + w * v[2]) >> 16
        return (mix >> 8) + 128
