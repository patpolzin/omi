# LC3 decoder

A Dart port of the decoder of [liblc3](https://github.com/google/liblc3) 1.1.3, so the phone can turn the Friend
pendant's audio into PCM without a native library.

It decodes one format only: 16 kHz mono, 10 ms frames, the pendant's. The tables hold no other, and
`Lc3Decoder` throws `ArgumentError` for one. There is no encoder.

## Use

`Lc3ToWavTranscoder` and `Lc3ToRawPcmTranscoder` in `utils/audio/audio_transcoder.dart` wrap the decoder, and
`AudioTranscoderFactory` returns them for `BleAudioCodec.lc3FS1030`.

Frames depend on the ones before them. Give every frame of a stream to the same decoder, in order, and pass
`null` (an empty chunk, for the transcoders) for a frame that was lost: the decoder conceals it and the audio
stays in time.

## Tests

`test/unit/lc3/` compares the decoder with the reference decoder's output, held in `test/fixtures/lc3/`. The
fixtures' README tells how to regenerate them.

## Licence

liblc3 is Copyright 2022 Google LLC, under the Apache License 2.0; `LICENSE` in this directory is its text. Each
file names the reference source it ports. The port changes the reference in three ways: it is rewritten in Dart,
it computes in double precision where the reference uses single, and it drops every samplerate and frame duration
but one.
