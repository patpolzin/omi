// Ported from liblc3 1.1.3 (https://github.com/google/liblc3), src/plc.c.
// Copyright 2022 Google LLC. Licensed under the Apache License, Version 2.0.
// For 16 kHz, 10 ms frames only.

import 'dart:typed_data';

import 'package:omi/utils/audio/lc3/lc3_tables.dart';

/// Packet loss concealment state, carried from frame to frame (`struct lc3_plc_state`).
///
/// A lost frame replays the spectrum of the last received one with random signs, fading out as losses repeat.
class Lc3Plc {
  // `lc3_plc_reset` seeds the sign generator once; the seed then runs on across losses.
  int _seed = 24607;

  // Count of consecutive concealed frames, plus one, and the level they have faded to.
  int _count = 1;
  double _alpha = 1.0;

  /// Ports `lc3_plc_suspend`: a frame was received, so the next loss conceals at full level again.
  void suspend() {
    _count = 1;
    _alpha = 1.0;
  }

  /// Ports `lc3_plc_synthesize`: writes into [y] the [lc3Ne] coefficients that stand in for a lost frame, from
  /// the spectrum [x] of the last received one.
  void synthesize(Float64List x, Float64List y) {
    _alpha *= _count < 4
        ? 1.0
        : _count < 8
            ? 0.9
            : 0.85;

    var seed = _seed;
    for (var i = 0; i < lc3Ne; i++) {
      seed = (16831 + seed * 12821) & 0xffff;
      y[i] = _alpha * ((seed & 0x8000) != 0 ? -x[i] : x[i]);
    }

    _seed = seed;
    _count++;
  }
}
