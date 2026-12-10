// Ported from liblc3 1.1.3 (https://github.com/google/liblc3), src/sns.c, and `lc3_exp2f` of src/fastmath.h.
// Copyright 2022 Google LLC. Licensed under the Apache License, Version 2.0.
// Decoding side only, for 16 kHz, 10 ms frames.

import 'dart:math';
import 'dart:typed_data';

import 'package:omi/utils/audio/lc3/lc3_bits.dart';
import 'package:omi/utils/audio/lc3/lc3_tables.dart';

/// Spectral noise shaping data (`struct lc3_sns_data`).
class Lc3SnsData {
  /// Indices of the low and high frequency codebooks.
  int lfcb = 0, hfcb = 0;

  /// Shape, from 0 to 3, and gain indices of the pulses vector.
  int shape = 0, gain = 0;

  /// Enumeration of the pulses: index and leading sign of the set A, then of the set B, which shape 0 only has.
  int idxA = 0, idxB = 0;
  bool lsA = false, lsB = false;
}

/// DCT-16 matrix, `M[n][k] = 2f cos(Pi k (2n + 1) / 2N)` with `N = 16`, `f = sqrt(1/4N)` for `k = 0` and
/// `sqrt(1/2N)` otherwise (`dct16_m`). The row `n` starts at `16 * n`.
///
/// It is computed from the formula sns.c documents; the literals of sns.c are these values, rounded.
final Float64List _dct16M = () {
  final m = Float64List(16 * 16);
  for (var n = 0; n < 16; n++) {
    for (var k = 0; k < 16; k++) {
      m[16 * n + k] = 2 * sqrt(1 / (k == 0 ? 64 : 32)) * cos(pi * k * (2 * n + 1) / 32);
    }
  }
  return m;
}();

/// Ports `dct16_inverse`.
void _dct16Inverse(Float64List x, Float64List y) {
  for (var i = 0; i < 16; i++) {
    y[i] = 0;
    for (var j = 0; j < 16; j++) {
      y[i] += x[j] * _dct16M[16 * i + j];
    }
  }
}

/// Ports `normalize`: scales the pulses [c] to a vector [cn] of unit energy.
void _normalize(List<int> c, Float64List cn) {
  var c2Sum = 0;
  for (var i = 0; i < 16; i++) {
    c2Sum += c[i] * c[i];
  }

  final cNorm = 1 / sqrt(c2Sum);

  for (var i = 0; i < 16; i++) {
    cn[i] = c[i] * cNorm;
  }
}

/// Ports `unquantize`: rebuilds the 16 scale factors [scf] from the codebooks and the normalized pulses [c].
void _unquantize(int lfcbIdx, int hfcbIdx, Float64List c, int shape, int gain, Float64List scf) {
  final g = lc3SnsVqGains[shape][gain];

  _dct16Inverse(c, scf);

  for (var i = 0; i < 8; i++) {
    scf[i] = lc3SnsLfcb[8 * lfcbIdx + i] + g * scf[i];
  }

  for (var i = 8; i < 16; i++) {
    scf[i] = lc3SnsHfcb[8 * hfcbIdx + i - 8] + g * scf[i];
  }
}

/// Ports `deenum_mvpq`: writes to [c], from the position [p], the [n] values of the vector of [npulses] pulses
/// that the index [idx] and the leading sign [ls] enumerate.
void _deenumMvpq(int idx, bool ls, int npulses, List<int> c, int p, int n) {
  var i = n - 1;

  // Scan for coefficients.

  for (; i >= 0 && idx != 0; i--) {
    var ci = 0;

    while (idx < lc3SnsMpvqOffsets[11 * i + npulses - ci]) {
      ci++;
    }
    idx -= lc3SnsMpvqOffsets[11 * i + npulses - ci];

    c[p++] = ls ? -ci : ci;
    npulses -= ci;
    if (ci > 0) {
      ls = (idx & 1) != 0;
      idx >>= 1;
    }
  }

  // Set last significant.

  final ci = npulses;

  if (i-- >= 0) c[p++] = ls ? -ci : ci;

  while (i-- >= 0) {
    c[p++] = 0;
  }
}

/// Ports `deenumerate`: returns the 16 pulses of the [shape] that the sets A and B enumerate.
List<int> _deenumerate(int shape, int idxA, bool lsA, int idxB, bool lsB) {
  final c = List<int>.filled(16, 0);
  final npulsesA = const [10, 10, 8, 6][shape];

  _deenumMvpq(idxA, lsA, npulsesA, c, 0, shape < 2 ? 10 : 16);

  // The shape 1 leaves the 6 last values at 0.
  if (shape == 0) _deenumMvpq(idxB, lsB, 1, c, 10, 6);

  return c;
}

final Float32List _exp2Float = Float32List(1);
final Int32List _exp2Bits = Int32List.view(_exp2Float.buffer);

/// Ports `lc3_exp2f`: approximation of `2^x`, within about 4e-7, for [x] from -100 to 100.
///
/// The reference splits `x = k/8 + y` by adding `1.5 * 2^20` in single precision, which leaves `k` in the low bits
/// of the float, then adds the exponent in its bits. This needs the float layout, hence the typed data views.
double _exp2(double x) {
  // 2^(i/8) for i from 0 to 7.
  const e = [
    1.00000000e+00, 1.09050773e+00, 1.18920712e+00, 1.29683955e+00, 1.41421356e+00, 1.54221083e+00, //
    1.68179283e+00, 1.83400809e+00
  ];

  // Polynomial approximation in range 0 to 1/8.
  const p = [1.00448128e-02, 5.54563260e-02, 2.40228756e-01, 6.93147140e-01];

  // Split the operand, such as x = k/8 + y, with k an integer, and |y| < 0.5/8.

  _exp2Float[0] = x + 0x180000;
  final k = _exp2Bits[0];
  x -= _exp2Float[0] - 0x180000;

  // Compute 2^x, with |x| < 1: polynomial approximation in range -0.5/8 to 0.5/8, multiplied by the
  // precomputed value of 2^(i/8), i in [0:7].

  var y = p[0] * x;
  y = (y + p[1]) * x;
  y = (y + p[2]) * x;
  y = (y + p[3]) * x;
  _exp2Float[0] = (y + 1) * e[k & 7];

  // Add the exponent.

  _exp2Bits[0] += (k >> 3) << 23;

  return _exp2Float[0];
}

/// Ports `spectral_shaping` for the inverse shaping: scales the coefficients [x], by band, into [y].
void _spectralShaping(Float64List scfQ, Float64List x, Float64List y) {
  // Interpolate the scale factors over the 64 bands, which a 16 kHz frame all has.

  final scf = Float64List(lc3NumBands);
  var s0 = 0.0, s1 = -scfQ[0];

  scf[0] = scf[1] = s1;
  for (var i = 0; i < 15; i++) {
    s0 = s1;
    s1 = -scfQ[i + 1];
    scf[4 * i + 2] = s0 + 0.125 * (s1 - s0);
    scf[4 * i + 3] = s0 + 0.375 * (s1 - s0);
    scf[4 * i + 4] = s0 + 0.625 * (s1 - s0);
    scf[4 * i + 5] = s0 + 0.875 * (s1 - s0);
  }
  scf[62] = s1 + 0.125 * (s1 - s0);
  scf[63] = s1 + 0.375 * (s1 - s0);

  // Spectral shaping.

  for (var i = 0, ib = 0; ib < lc3NumBands; ib++) {
    final gSns = _exp2(-scf[ib]);

    for (; i < lc3BandLim[ib + 1]; i++) {
      y[i] = x[i] * gSns;
    }
  }
}

/// Ports `lc3_sns_synthesize`: undoes the spectral noise shaping of the coefficients [x] into [y].
void lc3SnsSynthesize(Lc3SnsData data, Float64List x, Float64List y) {
  final scf = Float64List(16), cn = Float64List(16);

  final c = _deenumerate(data.shape, data.idxA, data.lsA, data.idxB, data.lsB);

  _normalize(c, cn);

  _unquantize(data.lfcb, data.hfcb, cn, data.shape, data.gain, scf);

  _spectralShaping(scf, x, y);
}

/// Ports `lc3_sns_get_data`: reads the noise shaping data.
///
/// Returns null when the enumeration of the pulses is out of range, where the reference returns -1.
Lc3SnsData? lc3SnsGetData(Lc3Bits bits) {
  // Codebooks.

  final data = Lc3SnsData();
  data.lfcb = bits.getBits(5);
  data.hfcb = bits.getBits(5);

  // Shape, gain and vectors.

  final shapeMsb = bits.getBit();
  data.gain = bits.getBits(1 + shapeMsb);
  data.lsA = bits.getBit() != 0;

  var muxCode = bits.getBits(25 - shapeMsb);

  if (shapeMsb == 0) {
    const sizeA = 2390004;

    if (muxCode >= sizeA * 14) return null;

    data.idxA = muxCode % sizeA;
    muxCode = muxCode ~/ sizeA;

    data.shape = muxCode < 2 ? 1 : 0;

    if (data.shape == 0) {
      data.idxB = (muxCode - 2) ~/ 2;
      data.lsB = (muxCode - 2) % 2 != 0;
    } else {
      data.gain = (data.gain << 1) + (muxCode % 2);
    }
  } else {
    const sizeA = 15158272;

    if (muxCode >= sizeA + 1549824) return null;

    data.shape = 2 + (muxCode >= sizeA ? 1 : 0);
    if (data.shape == 2) {
      data.idxA = muxCode;
    } else {
      muxCode -= sizeA;
      data.idxA = muxCode ~/ 2;
      data.gain = (data.gain << 1) + (muxCode % 2);
    }
  }

  return data;
}
