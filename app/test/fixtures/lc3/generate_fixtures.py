"""Generate the LC3 golden fixtures with the reference implementation.

Run from the repository root:

    backend/.venv/bin/python app/test/fixtures/lc3/generate_fixtures.py

Needs `lc3py==1.1.3`, the Python binding that ships with liblc3. The signals are
deterministic (a fixed-seed linear congruential generator, no `random` state), so
a rerun on the same platform rewrites the same bytes.
"""

import ctypes
import math
import os
import struct

import lc3

SAMPLE_RATE = 16000
FRAME_US = 10000
FRAME_SAMPLES = 160
SECONDS = 2
NUM_SAMPLES = SAMPLE_RATE * SECONDS
FULL_SCALE = 32767
OUT_DIR = os.path.dirname(os.path.abspath(__file__))


class Lcg:
    """Numerical Recipes 32-bit linear congruential generator."""

    def __init__(self, seed):
        self.state = seed & 0xFFFFFFFF

    def uniform(self):
        """Next value in [-1, 1)."""
        self.state = (self.state * 1664525 + 1013904223) & 0xFFFFFFFF
        return self.state / 2147483648.0 - 1.0


def to_pcm(samples):
    """Round floats in [-1, 1] to s16le bytes."""
    values = [max(-32768, min(32767, round(s * FULL_SCALE))) for s in samples]
    return struct.pack(f'<{len(values)}h', *values)


def sweep():
    """Linear chirp from 100 Hz to 7 kHz at half scale."""
    f0, f1 = 100.0, 7000.0
    out = []
    for n in range(NUM_SAMPLES):
        t = n / SAMPLE_RATE
        phase = 2 * math.pi * (f0 * t + (f1 - f0) * t * t / (2 * SECONDS))
        out.append(0.5 * math.sin(phase))
    return out


def voiced():
    """Harmonic stack gliding 120-220 Hz, slow envelope, bursts of low-level noise."""
    rng = Lcg(0x4C433301)
    harmonics = 20
    burst_period = SAMPLE_RATE // 2
    burst_length = SAMPLE_RATE * 60 // 1000
    out = []
    phase = 0.0
    for n in range(NUM_SAMPLES):
        t = n / SAMPLE_RATE
        f0 = 170.0 - 50.0 * math.cos(2 * math.pi * 0.5 * t)
        phase += 2 * math.pi * f0 / SAMPLE_RATE
        stack = sum(math.sin(h * phase) / h for h in range(1, harmonics + 1))
        envelope = 0.6 + 0.4 * math.sin(2 * math.pi * 0.75 * t)
        sample = 0.25 * envelope * stack
        if n % burst_period < burst_length:
            sample += 0.02 * rng.uniform()
        out.append(sample)
    return out


def noise():
    """White noise at quarter scale."""
    rng = Lcg(0x4C433302)
    return [0.25 * rng.uniform() for _ in range(NUM_SAMPLES)]


def silence_then_tone():
    """Half a second of digital silence, then a 440 Hz tone at half scale."""
    onset = SAMPLE_RATE // 2
    out = [0.0] * onset
    for n in range(NUM_SAMPLES - onset):
        out.append(0.5 * math.sin(2 * math.pi * 440.0 * n / SAMPLE_RATE))
    return out


def encode(pcm, frame_bytes):
    """Encode s16le PCM into a list of LC3 frames of `frame_bytes` each."""
    encoder = lc3.Encoder(FRAME_US, SAMPLE_RATE)
    step = FRAME_SAMPLES * 2
    return [encoder.encode(pcm[i : i + step], frame_bytes, bit_depth=16) for i in range(0, len(pcm), step)]


def conceal(decoder):
    """Decode one lost frame.

    The plan's `decoder.decode(None, bit_depth=16)` raises TypeError in lc3py 1.1.3
    (it calls `bytearray(data)`), so this calls the binding's own `lc3_decode`
    with a NULL frame, which is how liblc3 is told a frame was lost.
    """
    pcm = (ctypes.c_int16 * FRAME_SAMPLES)()
    handle = decoder._Decoder__decoders[0]  # pylint: disable=protected-access
    status = decoder.lib.lc3_decode(handle, None, 0, 0, pcm, 1)
    if status != 1:
        raise RuntimeError(f'lc3_decode returned {status} for a lost frame, expected 1')
    return bytes(pcm)


def decode(frames, lost=lambda index: False):
    """Decode frames to s16le PCM with a fresh decoder; `lost(index)` drops a frame."""
    decoder = lc3.Decoder(FRAME_US, SAMPLE_RATE)
    out = bytearray()
    for index, frame in enumerate(frames):
        out += conceal(decoder) if lost(index) else decoder.decode(frame, bit_depth=16)
    return bytes(out)


def write(name, data):
    with open(os.path.join(OUT_DIR, name), 'wb') as handle:
        handle.write(data)
    print(f'{name}: {len(data)} bytes')


def main():
    signals = {
        'sweep': sweep(),
        'voiced': voiced(),
        'noise': noise(),
        'silence_then_tone': silence_then_tone(),
    }
    frames_30 = {}
    for name, samples in signals.items():
        frames_30[name] = encode(to_pcm(samples), 30)
        write(f'{name}.lc3', b''.join(frames_30[name]))
        write(f'{name}.ref.pcm', decode(frames_30[name]))

    frames_80 = encode(to_pcm(signals['voiced']), 80)
    write('voiced_80.lc3', b''.join(frames_80))
    write('voiced_80.ref.pcm', decode(frames_80))

    write('voiced_lossy.ref.pcm', decode(frames_30['voiced'], lost=lambda index: index % 10 == 9))


if __name__ == '__main__':
    main()
