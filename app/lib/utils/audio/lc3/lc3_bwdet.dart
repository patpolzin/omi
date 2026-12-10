// Ported from liblc3 1.1.3 (https://github.com/google/liblc3), src/bwdet.c.
// Copyright 2022 Google LLC. Licensed under the Apache License, Version 2.0.
// Decoding side only, for 16 kHz, 10 ms frames.

import 'package:omi/utils/audio/lc3/lc3_bits.dart';

/// Ports `lc3_bwdet_get_nbits`: number of bits coding the bandwidth, which the reference computes as
/// `(sr > 0) + (sr > 1) + (sr > 3)`.
int lc3BwdetGetNbits() => 1;

/// Ports `lc3_bwdet_get_bw`: reads the bandwidth of the frame, 0 for narrowband or 1 for wideband.
///
/// The reference rejects a bandwidth above the one of the samplerate. The single bit read at 16 kHz cannot code
/// one, so this never fails.
int lc3BwdetGetBw(Lc3Bits bits) => bits.getBits(lc3BwdetGetNbits());
