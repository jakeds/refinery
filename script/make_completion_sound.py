#!/usr/bin/env python3
"""Generate Refinery's short recording and completion cues."""

import math
import random
import wave
from pathlib import Path


RATE = 44_100
DURATION = 0.62
COUNT = round(RATE * DURATION)
ASSETS = Path(__file__).resolve().parent.parent / "Assets"
randomizer = random.Random(20261001)


def write_sound(name: str, values: list[float], peak_level: float) -> None:
    peak = max(abs(value) for value in values)
    gain = peak_level / peak
    samples = bytearray()
    for value in values:
        integer = round(max(-1, min(1, value * gain)) * 32767)
        samples.extend(integer.to_bytes(2, byteorder="little", signed=True))
    output = ASSETS / name
    with wave.open(str(output), "wb") as sound:
        sound.setnchannels(1)
        sound.setsampwidth(2)
        sound.setframerate(RATE)
        sound.writeframes(samples)
    print(f"Wrote {output}")

# A single struck note with slightly inharmonic, faster-decaying overtones.
# The brief diffuse attack and quiet reflections keep the cue from sounding
# like two steady oscillator tones.
partials = (
    (622.25, 1.0, 0.215),
    (1248.0, 0.21, 0.105),
    (1774.0, 0.095, 0.065),
    (2541.0, 0.032, 0.035),
)
signal = []
smoothed_noise = 0.0
for sample in range(COUNT):
    time = sample / RATE
    attack = 1 - math.exp(-time / 0.0035)
    tone = sum(
        strength * math.exp(-time / decay) * math.sin(2 * math.pi * frequency * time)
        for frequency, strength, decay in partials
    )
    smoothed_noise = 0.83 * smoothed_noise + 0.17 * randomizer.uniform(-1, 1)
    strike = 0.045 * math.exp(-time / 0.012) * smoothed_noise
    ending = min(1.0, max(0.0, (DURATION - time) / 0.055))
    signal.append((tone * attack + strike) * ending)

for delay_ms, strength in ((21, 0.075), (47, 0.035)):
    offset = round(delay_ms * RATE / 1000)
    for sample in range(offset, COUNT):
        signal[sample] += strength * signal[sample - offset]

write_sound("CompletionDing.wav", signal, 0.205)

# A light rising cue confirms that capture is about to start. Its soft attack
# and upward pitch keep it distinct from the lower completion chime.
START_DURATION = 0.086
start_signal = []
for sample in range(round(RATE * START_DURATION)):
    time = sample / RATE
    phase = 2 * math.pi * (740 * time + 0.5 * (220 / START_DURATION) * time * time)
    attack = 1 - math.exp(-time / 0.005)
    decay = math.exp(-time / 0.029)
    tone = math.sin(phase) + 0.09 * math.sin(2.04 * phase + 0.2)
    ending = min(1.0, max(0.0, (START_DURATION - time) / 0.016))
    start_signal.append(tone * attack * decay * ending)
write_sound("RecordingStart.wav", start_signal, 0.145)
