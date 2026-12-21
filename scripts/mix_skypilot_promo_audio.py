#!/usr/bin/env python3
"""Mix the timed SkyPilot promo voiceover with a quiet, warm, tape-era synth bed."""
from __future__ import annotations

import math
import subprocess
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parent.parent
VO = ROOT / "assets/promo-audio/vo"
OUT = ROOT / "assets/promo-audio/skypilot-promo-final.wav"
SR = 48000
TOTAL = 91.3
N = int(round(TOTAL * SR))
rng = np.random.default_rng(1986)

# The same absolute timeline used by scripts/make_skypilot_promo.py.
VOICE_PLACEMENT = [
    ("s0", 1.10),
    ("s1", 5.90),
    ("s2", 18.35),
    ("s3a", 29.05), ("s3b", 34.80), ("s3c", 40.17),
    ("s4", 49.10),
    ("s5a", 64.85), ("s5b", 70.86), ("s5c", 81.55),
    ("s6", 86.00),
]


def load_clip(name: str) -> np.ndarray:
    raw = subprocess.check_output([
        "ffmpeg", "-v", "error", "-i", str(VO / f"{name}.aiff"),
        "-f", "f32le", "-ac", "1", "-ar", str(SR), "-",
    ])
    x = np.frombuffer(raw, dtype=np.float32).astype(np.float64).copy()
    peak = max(float(np.max(np.abs(x))), 1e-6)
    x *= 0.93 / peak
    n = min(int(0.012 * SR), len(x) // 4)
    x[:n] *= np.linspace(0, 1, n)
    x[-n:] *= np.linspace(1, 0, n)
    return x


def midi(note: int) -> float:
    return 440.0 * 2 ** ((note - 69) / 12)


def env_ar(n: int, attack: float, release: float) -> np.ndarray:
    e = np.ones(n, dtype=np.float64)
    a = min(n // 2, int(attack * SR))
    r = min(n - a, int(release * SR))
    if a:
        e[:a] = np.linspace(0, 1, a) ** 1.4
    if r:
        e[-r:] = np.linspace(1, 0, r) ** 1.5
    return e


def add_pan(buf: np.ndarray, start: int, mono: np.ndarray, pan: float = 0.5, gain: float = 1.0) -> None:
    """Add mono signal to a stereo float buffer, clipping at the timeline bounds."""
    if start >= len(buf):
        return
    mono = mono[: max(0, len(buf) - start)]
    if len(mono) == 0:
        return
    buf[start:start + len(mono), 0] += mono * gain * math.cos(pan * math.pi / 2)
    buf[start:start + len(mono), 1] += mono * gain * math.sin(pan * math.pi / 2)


# Voice ---------------------------------------------------------------
voice = np.zeros(N, dtype=np.float64)
for name, when in VOICE_PLACEMENT:
    clip = load_clip(name)
    s = int(round(when * SR))
    n = min(len(clip), N - s)
    voice[s:s + n] += clip[:n]

# Quiet warm music bed ----------------------------------------------
music = np.zeros((N, 2), dtype=np.float64)
beat = 60.0 / 84.0
bar = beat * 4
chord_len = bar * 2  # two bars per harmony

# Dm9 / Gm7 / C9 / Fmaj7 voicings; root note and airy chord tones.
chords = [
    (38, [50, 53, 57, 60, 64]),
    (43, [55, 58, 62, 65, 69]),
    (36, [48, 52, 55, 58, 62]),
    (41, [53, 57, 60, 64, 67]),
]

for ci in range(16):
    when = ci * chord_len
    root, notes = chords[ci % 4]
    n = int(min(chord_len + 1.1, TOTAL - when) * SR)
    if n <= 0:
        break
    t = np.arange(n) / SR
    # Warm organ / electric-piano pad with slow attack and gentle vibrato.
    chord = np.zeros(n, dtype=np.float64)
    for ni in notes:
        f = midi(ni)
        chord += (np.sin(2 * np.pi * f * t + ni) +
                  0.25 * np.sin(2 * np.pi * 2 * f * t + 0.3) +
                  0.08 * np.sin(2 * np.pi * 3 * f * t + 1.1))
    chord *= (1 + 0.06 * np.sin(2 * np.pi * 0.17 * t + ci))
    chord *= env_ar(n, 1.2, 1.5) * 0.017
    add_pan(music, int(when * SR), chord, 0.5)

    # A sparse music-box arpeggio, one note on some beats.
    for k, idx in enumerate((4, 2, 3, 0, 4, 1, 2)):
        if (ci + k) % 5 == 0:
            continue
        tt = when + k * beat * 0.75 + 0.015 * math.sin(ci * 3 + k)
        if tt >= TOTAL - 2:
            continue
        nn = int(2.4 * SR)
        ta = np.arange(nn) / SR
        freq = midi(notes[idx] + 12)
        tone = (np.sin(2 * np.pi * freq * ta) + 0.22 * np.sin(2 * np.pi * 2 * freq * ta))
        tone *= np.exp(-ta * 2.7) * (1 - np.exp(-ta * 45)) * 0.058
        add_pan(music, int(tt * SR), tone, 0.28 + 0.44 * ((k + ci) % 3) / 2)

    # Soft upright-ish bass on beats 1 and 3.
    for b in (0, 2):
        tt = when + b * beat
        if tt >= TOTAL - 1:
            continue
        nn = int(beat * 1.7 * SR)
        ta = np.arange(nn) / SR
        f = midi(root)
        tone = (np.sin(2 * np.pi * f * ta) + 0.34 * np.sin(2 * np.pi * 2 * f * ta))
        tone *= np.exp(-ta * 2.2) * (1 - np.exp(-ta * 55)) * 0.17
        add_pan(music, int(tt * SR), tone, 0.5)

# Brushed percussion and light mechanical ticks; kept very far under the voice.
for bi in range(int(TOTAL / beat)):
    tt = bi * beat
    if tt < 5.55 or tt > 84.5:
        continue
    # kick / soft thump on 1 and 3
    if bi % 4 in (0, 2):
        nn = int(0.32 * SR)
        ta = np.arange(nn) / SR
        thump = np.sin(2 * np.pi * (56 + 44 * np.exp(-ta * 26)) * ta) * np.exp(-ta * 16) * 0.105
        add_pan(music, int(tt * SR), thump, 0.5)
    # brush / soft noise tick on 2 and 4 and quiet eighth-note ticks
    for off, gain in ((0.0, 0.035), (0.5, 0.012)):
        if bi % 4 in (1, 3) or off == 0.5:
            nn = int(0.12 * SR)
            ta = np.arange(nn) / SR
            noise = rng.normal(0, 1, nn)
            # cheap high-pass (difference) with a short organic envelope
            noise = np.diff(noise, prepend=0.0)
            noise *= (np.exp(-ta * 42) * (1 - np.exp(-ta * 280))) * gain
            add_pan(music, int((tt + off * beat) * SR), noise, 0.56 if bi % 4 == 1 else 0.44)

# Papery ticks at cuts and a very light vinyl crackle.
for cut in (5.6, 18.0, 28.8, 48.8, 64.6, 84.8):
    nn = int(0.085 * SR)
    ta = np.arange(nn) / SR
    click = rng.normal(0, 1, nn) * np.exp(-ta * 120) * 0.045
    click = np.diff(click, prepend=0.0)
    add_pan(music, int(cut * SR), click, 0.5)

crackle = np.zeros(N, dtype=np.float64)
for _ in range(620):
    p = int(rng.uniform(0, N - 500))
    ln = int(rng.uniform(8, 50))
    crackle[p:p + ln] += rng.normal(0, 0.025, ln) * np.exp(-np.arange(ln) / (ln / 3.1))
# Hard-ish pop here and there.
for _ in range(70):
    p = int(rng.uniform(0, N - 40))
    crackle[p:p + 8] += rng.normal(0, 0.07, 8)
for ch in range(2):
    music[:, ch] += crackle * (0.8 if ch == 0 else 0.55)
# A soft tape-like floor.
hiss = rng.normal(0, 0.004, (N, 2))
music += hiss

# Fade the score in/out, then duck it under the narration.
fade = np.ones(N)
a = int(1.6 * SR)
r = int(3.8 * SR)
fade[:a] = np.linspace(0, 1, a) ** 1.4
fade[-r:] = np.linspace(1, 0, r) ** 1.2
music *= fade[:, None]

voice_rms = np.sqrt(np.mean(voice[np.abs(voice) > 0.01] ** 2))
music_peak = np.max(np.abs(music))
music *= (voice_rms * 0.20) / max(music_peak, 1e-9)
# Smooth activity envelope from voice; gently pull the bed down under words.
active = (np.abs(voice) > 0.008).astype(np.float64)
win = int(0.28 * SR)
cs = np.concatenate(([0.0], np.cumsum(active)))
env = (cs[win:] - cs[:-win]) / win
env = np.concatenate((np.zeros(win // 2), env, np.zeros(win - win // 2)))[:N]
music *= (1.0 - 0.27 * env)[:, None]
mix = music + np.stack([voice, voice], axis=1)
# Normalise / avoid clipping. ffmpeg loudnorm is applied by the shell wrapper.
peak = np.max(np.abs(mix))
if peak > 0.94:
    mix *= 0.94 / peak
pcm = np.clip(mix * 32767, -32768, 32767).astype(np.int16)

import wave
OUT.parent.mkdir(parents=True, exist_ok=True)
with wave.open(str(OUT), "wb") as w:
    w.setnchannels(2)
    w.setsampwidth(2)
    w.setframerate(SR)
    w.writeframes(pcm.tobytes())
print(f"wrote {OUT}  {N / SR:.2f}s  voice_rms={voice_rms:.4f} peak={peak:.3f}")
