# LC3 golden fixtures

Reference data for `test/unit/lc3/lc3_decoder_test.dart`. Every file here was produced by
`lc3py==1.1.3`, the Python binding that ships with the reference implementation
([google/liblc3](https://github.com/google/liblc3) 1.1.3), so the Dart decoder is checked against
the reference decoder's output and never against its own.

All audio is 16 kHz mono, 10 ms frames (160 samples), 2 seconds (200 frames).

| File | Contents |
|---|---|
| `sweep.lc3` / `sweep.ref.pcm` | Linear chirp, 100 Hz to 7 kHz, half scale. 30-byte frames. |
| `voiced.lc3` / `voiced.ref.pcm` | Harmonic stack gliding 120-220 Hz with a slow envelope and bursts of low-level noise. 30-byte frames. |
| `noise.lc3` / `noise.ref.pcm` | White noise, quarter scale. 30-byte frames. |
| `silence_then_tone.lc3` / `silence_then_tone.ref.pcm` | 0.5 s of digital silence, then a 440 Hz tone. 30-byte frames. |
| `voiced_80.lc3` / `voiced_80.ref.pcm` | The `voiced` signal at 80 bytes per frame (a second bitrate). |
| `voiced_lossy.ref.pcm` | `voiced.lc3` decoded with every frame whose index satisfies `i % 10 == 9` lost (packet-loss concealment). |

- `*.lc3`: the encoder's frames concatenated, with no header.
- `*.ref.pcm`: the reference decoder's output, signed 16-bit little-endian.

## Regenerating

From the repository root:

```bash
backend/.venv/bin/python app/test/fixtures/lc3/generate_fixtures.py
```

The signals come from a fixed-seed linear congruential generator and `math.sin`, so a rerun on the
same platform rewrites identical bytes. Another platform's `libm` or another liblc3 build may move a
few samples by one; regenerate all files together so each `.lc3` matches its `.ref.pcm`.

lc3py 1.1.3 cannot decode a lost frame through `Decoder.decode(None)`: it raises `TypeError`. The
generator instead calls the binding's `lc3_decode` with a NULL frame, which is how liblc3 itself is
told that a frame was lost.
