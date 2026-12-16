#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Synthesize RetroPlay's original Cover Flow scroll tick sound.

Generates a short (22 ms), subtle (-14 dBFS peak), band-limited 25% pulse-wave
cursor blip (A5 -> D6 at 5.5 ms) with exponential decay and raised-cosine edges
so it starts and ends cleanly at zero without clicks.

Usage:
    python3 Scripts/generate-coverflow-tick.py [output_path]
"""

import math
import pathlib
import struct
import sys
import wave

SAMPLE_RATE = 48_000
DURATION_SECONDS = 0.022
DUTY_CYCLE = 0.25
BASE_FREQ_HZ = 880.0       # A5
STEP_FREQ_HZ = 1174.66     # D6 (ascending fourth)
STEP_TIME_SECONDS = 0.0055
DECAY_TAU_SECONDS = 0.0060
LOWPASS_CUTOFF_HZ = 5_000.0
FADE_IN_SECONDS = 0.0010
FADE_OUT_SECONDS = 0.0030
PEAK_DBFS = -14.0


def bandlimited_pulse(phase: float, freq: float, duty: float, cutoff: float) -> float:
    """Additive band-limited pulse wave with a smooth 2-pole low-pass roll-off."""
    value = 0.0
    max_harmonic = min(32, int((SAMPLE_RATE * 0.45) / max(freq, 1.0)))
    for k in range(1, max_harmonic + 1):
        fk = k * freq
        ratio = fk / cutoff
        lowpass = 1.0 / math.sqrt(1.0 + ratio ** 4)
        amplitude = (2.0 / (k * math.pi)) * math.sin(k * math.pi * duty) * lowpass
        value += amplitude * math.sin(2.0 * math.pi * k * phase)
    return value


def synthesize() -> list[float]:
    count = int(round(SAMPLE_RATE * DURATION_SECONDS))
    samples: list[float] = []
    phase = 0.0
    for i in range(count):
        t = i / SAMPLE_RATE
        freq = BASE_FREQ_HZ if t < STEP_TIME_SECONDS else STEP_FREQ_HZ
        phase += freq / SAMPLE_RATE
        envelope = math.exp(-t / DECAY_TAU_SECONDS)
        samples.append(bandlimited_pulse(phase, freq, DUTY_CYCLE, LOWPASS_CUTOFF_HZ) * envelope)

    # Remove DC bias before windowing the edges to exact zero.
    mean = sum(samples) / len(samples)
    samples = [s - mean for s in samples]

    fade_in = int(round(SAMPLE_RATE * FADE_IN_SECONDS))
    fade_out = int(round(SAMPLE_RATE * FADE_OUT_SECONDS))
    for i in range(min(fade_in, count)):
        samples[i] *= 0.5 * (1.0 - math.cos(math.pi * i / fade_in))
    for i in range(min(fade_out, count)):
        samples[count - 1 - i] *= 0.5 * (1.0 - math.cos(math.pi * i / fade_out))
    samples[0] = 0.0
    samples[-1] = 0.0

    peak = max(abs(s) for s in samples) or 1.0
    target_peak = 10.0 ** (PEAK_DBFS / 20.0)
    scale = target_peak / peak
    return [s * scale for s in samples]


def write_wav(path: pathlib.Path, samples: list[float]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(path), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(SAMPLE_RATE)
        pcm = bytearray()
        for s in samples:
            clamped = max(-1.0, min(1.0, s))
            pcm += struct.pack("<h", int(round(clamped * 32767.0)))
        wf.writeframes(bytes(pcm))


def main() -> None:
    repo_root = pathlib.Path(__file__).resolve().parent.parent
    default_out = repo_root / "AppHost" / "Supporting" / "CoverFlowTick.wav"
    out_path = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else default_out
    samples = synthesize()
    write_wav(out_path, samples)
    print(f"Wrote {out_path} ({len(samples)} frames, {out_path.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
