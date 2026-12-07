"""loopcheck（loopcheck.rs）の記録を読み、音の出ている区間と MIDI の出来事を時刻の順に並べる。

py emulator/crates/host/examples/loopcheck.py PREFIX [--thresh 0.02] [--ch M|L|R]

録った音（既定は L＋R。声ごとに L・R を分ける ROM があるので）を 1 ms ごとの山の値にし、閾値を超えた区間
（20 ms より短い切れ目はつなぐ）ごとに、始まりと終わりの時刻、零交差から求めた周波数、山の値を出す。時刻は道具を起動してからの秒で、録音の呼出しの時刻から
標本の時刻を戻す（呼出しの間隔、Windows では約 10 ms の誤差がある）。標準ライブラリだけを使う。
"""
import argparse
import array
import bisect
import wave


def load(prefix):
    rate, cbs, events = 0, [], []
    for line in open(prefix + '.txt', encoding='utf-8'):
        p = line.split()
        if not p:
            continue
        if p[0] == 'rate':
            rate = int(p[1])
        elif p[0] == 'cb':
            cbs.append((float(p[1]), int(p[2])))
        else:
            events.append((float(p[1]), p[0], ' '.join(p[2:])))
    pcm = None
    if rate:
        with wave.open(prefix + '.wav', 'rb') as w:
            pcm = array.array('h', w.readframes(w.getnframes()))
    return rate, cbs, events, pcm


def channel(pcm, ch):
    """1 チャネルの列：L、R、M（L＋R）。"""
    if ch == 'L':
        return pcm[0::2]
    if ch == 'R':
        return pcm[1::2]
    return array.array('i', (a + b for a, b in zip(pcm[0::2], pcm[1::2])))


def sample_time(cbs, rate, i):
    """標本 i の時刻：i を含む呼出しが返った時刻から、その呼出しの残りの標本の分だけ戻す。"""
    k = bisect.bisect_right([n for _, n in cbs], i)
    if k >= len(cbs):
        k = len(cbs) - 1
    t, n = cbs[k]
    return t - (n - 1 - i) / rate


def segments(x, rate, thresh):
    step = max(1, rate // 1000)
    frames = len(x)
    peaks = []
    for b in range(0, frames, step):
        part = x[b:min(frames, b + step)]
        peaks.append(max((abs(v) for v in part), default=0) / 32768)
    segs, cur, gap = [], None, 0
    for k, pk in enumerate(peaks):
        if pk > thresh:
            if cur is None:
                cur = [k, k, pk]
            cur[1], cur[2], gap = k, max(cur[2], pk), 0
        elif cur is not None:
            gap += 1
            if gap > 20:
                segs.append(cur)
                cur = None
    if cur is not None:
        segs.append(cur)
    out = []
    for a, b, pk in segs:
        if b - a < 10:
            continue
        s, e = a * step, (b + 1) * step
        # 周波数：真ん中の 100 ms（短ければ全部）の零交差
        m0 = s + max(0, (e - s) // 2 - rate // 20)
        m1 = min(e, m0 + rate // 10)
        y = x[m0:m1]
        zc = sum(1 for u, v in zip(y, y[1:]) if (u < 0) != (v < 0))
        hz = zc / 2 / ((m1 - m0) / rate) if m1 > m0 else 0
        out.append((s, e, hz, pk))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('prefix')
    ap.add_argument('--thresh', type=float, default=0.02)
    ap.add_argument('--ch', choices=['M', 'L', 'R'], default='M')
    a = ap.parse_args()
    rate, cbs, events, pcm = load(a.prefix)
    rows = [(t, f'{k} {v}') for t, k, v in events]
    if pcm is not None and cbs:
        for s, e, hz, pk in segments(channel(pcm, a.ch), rate, a.thresh):
            t0, t1 = sample_time(cbs, rate, s), sample_time(cbs, rate, e - 1)
            rows.append((t0, f'音 {t1 - t0:.3f} 秒 {hz:.1f} Hz 山 {pk:.3f}'))
        gaps = [b[0] - a_[0] for a_, b in zip(cbs, cbs[1:])]
        print(f'録音 {rate} Hz、{len(pcm) // 2} フレーム、呼出し {len(cbs)} 回（間隔の最大 {max(gaps, default=0) * 1000:.1f} ms）')
    for t, s in sorted(rows):
        print(f'{t:9.4f}  {s}')


if __name__ == '__main__':
    main()
