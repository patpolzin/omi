// Ported from liblc3 1.1.3 (https://github.com/google/liblc3), src/ltpf.c.
// Copyright 2022 Google LLC. Licensed under the Apache License, Version 2.0.
// Decoding side only, for 16 kHz, 10 ms frames.

import 'dart:math';
import 'dart:typed_data';

import 'package:omi/utils/audio/lc3/lc3_bits.dart';
import 'package:omi/utils/audio/lc3/lc3_tables.dart';

/// Width of the synthesis filter, `max(4, lc3_ns_4m[sr] >> 4)` in the reference.
const int _w = 4;

/// Long term postfilter data of a frame (`struct lc3_ltpf_data`).
class Lc3LtpfData {
  Lc3LtpfData({required this.active, required this.pitchIndex});

  final bool active;
  final int pitchIndex;
}

/// Ports `lc3_ltpf_get_data`.
Lc3LtpfData lc3LtpfGetData(Lc3Bits bits) {
  final active = bits.getBit() != 0;
  final pitchIndex = bits.getBits(9);

  return Lc3LtpfData(active: active, pitchIndex: pitchIndex);
}

/// Long term postfilter synthesis state, carried from frame to frame (`struct lc3_ltpf_synthesis`).
class Lc3LtpfSynthesis {
  bool _active = false;
  int _pitch = 0;

  /// Coefficients of the last frame, denominator then numerator.
  final Float64List _c = Float64List(2 * _w);

  /// Last samples of the last frame, before filtering.
  final Float64List _x = Float64List(_w - 1);

  /// Ports `lc3_ltpf_synthesize`: filters in place the [lc3Ns] samples at [x] of the ring buffer [xh], which
  /// holds the previous filtered samples. [data] is null when the frame carries no pitch, or is concealed.
  void synthesize(int nbytes, Lc3LtpfData? data, Float64List xh, int x) {
    const nh = lc3Ns + lc3Nh;

    // Filter parameters.

    final pIdx = data != null ? data.pitchIndex : 0;
    var pitch = pIdx >= 440
        ? ((pIdx - 283) << 2)
        : pIdx >= 380
            ? (((pIdx >> 1) - 63) << 2) + ((pIdx & 1) << 1)
            : (((pIdx >> 2) + 32) << 2) + (pIdx & 3);

    pitch = (pitch * lc3Ns + 64) ~/ 128;

    final nbits = nbytes * 8;
    final gIdx = max(nbits ~/ 80, 3 + lc3Sr) - (3 + lc3Sr);
    final active = data != null && data.active && gIdx < 4;

    final c = Float64List(2 * _w);

    for (var i = 0; i < _w; i++) {
      final g = active ? 0.4 - 0.05 * gIdx : 0.0;
      c[i] = g * lc3LtpfCden[4 * (pitch & 3) + (_w - 1) - i];
      c[_w + i] = 0.85 * g * lc3LtpfCnum[4 * min<int>(gIdx, 3) + (_w - 1) - i];
    }

    // Transition handling.

    const ns = lc3Ns;
    const nt = ns ~/ (1 + lc3Dt);
    final x0 = Float64List.fromList(_x), x1 = Float64List(_w - 1);

    _x.setRange(0, _w - 1, xh, x + ns - (_w - 1));

    if (active) x1.setRange(0, _w - 1, xh, x + nt - (_w - 1));

    if (!_active && active) {
      _synthesize(xh, nh, pitch ~/ 4, x0, 0, x, nt, c, 1);
    } else if (_active && !active) {
      _synthesize(xh, nh, _pitch ~/ 4, x0, 0, x, nt, _c, -1);
    } else if (_active && active && _pitch == pitch) {
      _synthesize(xh, nh, pitch ~/ 4, x0, 0, x, nt, c, 0);
    } else if (_active && active) {
      _synthesize(xh, nh, _pitch ~/ 4, x0, 0, x, nt, _c, -1);
      _synthesize(xh, nh, pitch ~/ 4, xh, (x <= 0 ? x + nh : x) - (_w - 1), x, nt, c, 1);
    }

    // Remainder.

    if (active && ns > nt) _synthesize(xh, nh, pitch ~/ 4, x1, 0, x + nt, ns - nt, c, 0);

    // Update state.

    _active = active;
    _pitch = pitch;
    _c.setAll(0, c);
  }
}

/// Ports `synthesize_template`, for the filter width of 16 kHz: filters in place the [n] samples at [x] of the
/// ring buffer [xh] of [nh] samples.
///
/// [lag] is the pitch lag in the ring buffer. The `w - 1` input samples preceding [x] are read from [x0] at
/// [x0Off]. [c] holds the coefficients, denominator then numerator. [fade] is -1 to fade the filter out, 1 to
/// fade it in, 0 otherwise.
void _synthesize(Float64List xh, int nh, int lag, Float64List x0, int x0Off, int x, int n, Float64List c, int fade) {
  var g = fade <= 0 ? 1.0 : 0.0;
  final gIncr = fade.sign / n;
  final u = Float64List(_w);

  // Load previous samples.

  lag += _w >> 1;

  var y = x < lag ? x + (nh - lag) : x - lag;
  final yEnd = nh - 1;

  for (var j = 0; j < _w - 1; j++) {
    final yi = xh[y], xi = x0[x0Off++];
    y = y < yEnd ? y + 1 : 0;

    for (var k = 0; k <= j; k++) {
      u[j - k] -= yi * c[k];
    }

    for (var k = 0; k <= j; k++) {
      u[j - k] += xi * c[_w + k];
    }
  }

  // Process by filter length.

  for (var i = 0; i < n; i += _w) {
    for (var j = 0; j < _w; j++, g += gIncr) {
      final yi = xh[y], xi = xh[x];
      y = y < yEnd ? y + 1 : 0;

      for (var k = 0; k < _w; k++) {
        u[(j + (_w - 1) - k) % _w] -= yi * c[k];
      }

      for (var k = 0; k < _w; k++) {
        u[(j + (_w - 1) - k) % _w] += xi * c[_w + k];
      }

      xh[x++] = xi - g * u[j];
      u[j] = 0;
    }
  }
}
