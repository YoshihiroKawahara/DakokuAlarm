"""アラーム音を合成して Sources/Sounds に書き出す。  使い方: python3 Tools/make_sounds.py

設計の方針
- iPhone のスピーカーは 500 Hz 以下がほとんど出ないので、基音を 500 Hz〜1.6 kHz、倍音を 2〜4 kHz に置く。
- 立ち上がりと終わりに数 ms のフェードを付け、クリックノイズを出さない。
- 最初は小さく、数フレーズかけて大きく・密にする（気づかなければ強くなる）。
- 全部の音の聞こえの大きさをそろえる。アラームは iPhone 側の音量で大きく鳴るので、音源は控えめ（いちばん大きい所で -20 dBFS）にする。
- 末尾は無音で終わるので、繰り返し再生されても継ぎ目が出ない。
"""
import os
import wave
import numpy as np

SR = 44100
OUT = os.path.join(os.path.dirname(__file__), "..", "Sources", "Sounds")


def db(x):
    return 10 ** (x / 20)


def fade(y, attack, release=0.012):
    a, r = int(SR * attack), int(SR * release)
    y = y.copy()
    y[:a] *= np.sin(np.linspace(0, np.pi / 2, a)) ** 2
    y[-r:] *= np.cos(np.linspace(0, np.pi / 2, r)) ** 2
    return y


def modal(f, dur, partials, attack=0.003):
    """打楽器系。partials は (周波数比, 振幅, 減衰時定数[s])。"""
    t = np.arange(int(SR * dur)) / SR
    y = sum(a * np.sin(2 * np.pi * f * r * t) * np.exp(-t / d) for r, a, d in partials if f * r < SR / 2.2)
    return fade(y, attack)


def fm_bell(f, dur, ratio=1.4, index=1.8, decay=0.9):
    """FM 合成のベル。変調の深さを先に減衰させ、打った瞬間だけ明るくする。"""
    t = np.arange(int(SR * dur)) / SR
    mod = index * np.exp(-t / (decay * 0.4)) * np.sin(2 * np.pi * f * ratio * t)
    y = np.sin(2 * np.pi * f * t + mod) * np.exp(-t / decay)
    y += 0.3 * np.sin(2 * np.pi * f * 2.0 * t) * np.exp(-t / (decay * 0.5))
    return fade(y, 0.002)


def tone(f, dur, harmonics):
    t = np.arange(int(SR * dur)) / SR
    y = sum(a * np.sin(2 * np.pi * f * h * t) for h, a in harmonics)
    return fade(y, 0.004, 0.006)


def place(buf, y, at, gain=1.0):
    i = int(at * SR)
    n = min(len(y), len(buf) - i)
    if n > 0:
        buf[i:i + n] += gain * y[:n]


def reverb(x, mix):
    """くし形フィルタ4本の簡単な残響。小さく混ぜて硬さを取る。"""
    wet = np.zeros_like(x)
    for delay, fb in ((1557, 0.74), (1617, 0.72), (1491, 0.70), (1277, 0.68)):
        y = x.copy()
        for s in range(delay, len(y), delay):
            e = min(s + delay, len(y))
            y[s:e] += fb * y[s - delay:s - delay + (e - s)]
        wet += y / 4
    return (1 - mix) * x + mix * wet


def master(x, target_db=-20.0, ceiling_db=-1.0, tail=0.6):
    """聞こえの大きさ（400 ms の RMS の最大値）をそろえ、ピークを抑え、末尾を無音にする。"""
    win = int(0.4 * SR)
    power = np.convolve(x ** 2, np.ones(win) / win, mode="valid")
    x = x * db(target_db) / np.sqrt(power.max())
    c = db(ceiling_db)
    x = np.tanh(x / c) * c                       # ピークだけを丸めるソフトリミッター
    n = int(0.05 * SR)
    x[-n:] *= np.linspace(1, 0, n)
    return np.concatenate([x, np.zeros(int(tail * SR))])


def write(name, x):
    os.makedirs(OUT, exist_ok=True)
    with wave.open(os.path.join(OUT, name + ".wav"), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes((x * 32767).astype("<i2").tobytes())
    spec = np.abs(np.fft.rfft(x))
    freqs = np.fft.rfftfreq(len(x), 1 / SR)
    low = (spec[freqs < 500] ** 2).sum() / (spec ** 2).sum()
    print(f"{name:18s} {len(x)/SR:5.1f}s  peak {20*np.log10(np.abs(x).max()):6.1f} dBFS  "
          f"centroid {int((spec*freqs).sum()/spec.sum()):5d} Hz  <500Hz {low*100:4.1f}%  "
          f"end {abs(x[-1]):.4f}")


# だんだん強くする音量（dB）。フレーズごとに1つ使い、最後の値を保つ。
RAMP = [-18, -13, -9, -6, -3, 0]


def ramp(i):
    return db(RAMP[min(i, len(RAMP) - 1)])


def chime():
    """チャイム: マリンバ風の上昇3音。明るく、気づきやすい。"""
    bar = [(1, 1.0, 0.32), (4, 0.30, 0.10), (10, 0.08, 0.04)]
    buf = np.zeros(int(SR * 19))
    t, i = 0.2, 0
    while t < 17.5:
        for k, f in enumerate((783.99, 1046.50, 1318.51)):
            place(buf, modal(f, 1.2, bar), t + 0.15 * k, ramp(i))
        t += 1.9 if i < 3 else 1.3            # 後半は間隔を詰める
        i += 1
    return reverb(buf, 0.12)


def bell():
    """ベル: 2度打ちの金属的な鐘。遠くでも通る。"""
    buf = np.zeros(int(SR * 19))
    t, i = 0.2, 0
    while t < 17.0:
        place(buf, fm_bell(880.0, 1.8), t, ramp(i))
        place(buf, fm_bell(880.0, 1.8), t + 0.30, ramp(i) * 0.85)
        if i >= 3:
            place(buf, fm_bell(1174.66, 1.6), t + 0.60, ramp(i) * 0.8)   # 後半は3打目を足す
        t += 2.1 if i < 3 else 1.7
        i += 1
    return reverb(buf, 0.15)


def beep():
    """ビープ: 目覚まし時計型の4連。いちばん確実に気づく。"""
    pulse = tone(1000.0, 0.07, [(1, 1.0), (2, 0.5), (3, 0.35)])
    buf = np.zeros(int(SR * 17))
    t, i = 0.2, 0
    while t < 16.0:
        for k in range(4):
            place(buf, pulse, t + 0.13 * k, ramp(i))
        t += 1.3 if i < 4 else 0.9
        i += 1
    return buf


def soft():
    """やさしい: カリンバ風のゆっくりした5音。人のいる部屋でも角が立たない。"""
    tine = [(1, 1.0, 0.55), (2, 0.22, 0.28), (5.4, 0.10, 0.07)]
    scale = (523.25, 587.33, 783.99, 880.00, 1046.50)
    buf = np.zeros(int(SR * 21))
    t, i = 0.2, 0
    while t < 18.0:
        for k, f in enumerate(scale):
            place(buf, modal(f, 1.8, tine, attack=0.006), t + 0.30 * k, ramp(i))
            if i >= 3:
                place(buf, modal(f * 2, 1.2, tine, attack=0.006), t + 0.30 * k, ramp(i) * 0.35)  # 後半は1オクターブ上を重ねる
        t += 3.3
        i += 1
    return reverb(buf, 0.25)


# 学校のチャイム（ウェストミンスターの鐘）の4つの句。iPhone で鳴るように1オクターブ上げてある。
F5, G5, A5, C5 = 698.46, 783.99, 880.00, 523.25
SCHOOL = [(F5, A5, G5, C5), (F5, G5, A5, F5), (A5, F5, G5, C5), (C5, G5, A5, F5)]


def school(kind, retry=False):
    """学校のチャイム: 出勤は前半の2句（上がって終わる）、退勤は後半の2句（下がって始まり、落ち着いて終わる）。
    再通知は全音高く、速く、最初から大きめに鳴らす。"""
    bar = [(1, 1.0, 0.9), (2.76, 0.30, 0.35), (5.4, 0.10, 0.12)]
    phrases = SCHOOL[:2] if kind == "start" else SCHOOL[2:]
    pitch = 2 ** (2 / 12) if retry else 1.0
    beat = 0.42 if retry else 0.60
    buf = np.zeros(int(SR * (19 if retry else 24)))
    t, i = 0.2, 2 if retry else 0
    while t + beat * 5 < len(buf) / SR - 1.0:
        for k, f in enumerate(phrases[i % 2]):
            place(buf, modal(f * pitch, 2.2, bar), t + beat * k, ramp(i))
        t += beat * 5.4                        # 句の最後の音を長く響かせる
        if i % 2 == 1:
            t += beat * 1.5                    # 2句でひと区切り
        i += 1
    return reverb(buf, 0.2)


if __name__ == "__main__":
    for name, make in (("chime", chime), ("bell", bell), ("beep", beep), ("soft", soft)):
        write(name, master(make()))
    for kind in ("start", "end"):
        write(f"school_{kind}", master(school(kind)))
        write(f"school_{kind}_retry", master(school(kind, retry=True)))
