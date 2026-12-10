// Ported from liblc3 1.1.3 (https://github.com/google/liblc3), src/spec.c.
// Copyright 2022 Google LLC. Licensed under the Apache License, Version 2.0.
// Decoding side only, for 16 kHz, 10 ms frames.

import 'dart:math';
import 'dart:typed_data';

import 'package:omi/utils/audio/lc3/lc3_bits.dart';
import 'package:omi/utils/audio/lc3/lc3_tables.dart';

/// Spectral quantization side data (`struct lc3_spec_side`).
class Lc3SpecSide {
  Lc3SpecSide({required this.gIdx, required this.nq, required this.lsbMode});

  /// Global gain index.
  final int gIdx;

  /// Count of coded coefficients.
  final int nq;

  /// True when the least significant bits of large coefficients are sent as plain bits.
  final bool lsbMode;
}

/// Unquantization gain table, `10 ^ (i / 28)` for `i = [0..27]` (`iq_table` of `unquantize_gain`).
const List<double> _iqTable = [
  // Rows of four, as in spec.c.
  1.00000000e+00, 1.08571112e+00, 1.17876863e+00, 1.27980221e+00,
  1.38949549e+00, 1.50859071e+00, 1.63789371e+00, 1.77827941e+00,
  1.93069773e+00, 2.09617999e+00, 2.27584593e+00, 2.47091123e+00,
  2.68269580e+00, 2.91263265e+00, 3.16227766e+00, 3.43332002e+00,
  3.72759372e+00, 4.04708995e+00, 4.39397056e+00, 4.77058270e+00,
  5.17947468e+00, 5.62341325e+00, 6.10540230e+00, 6.62870316e+00,
  7.19685673e+00, 7.81370738e+00, 8.48342898e+00, 9.21055318e+00,
];

/// Ports `resolve_gain_offset`: offset of the global gain index for a frame of [nbytes].
int _resolveGainOffset(int nbytes) {
  final gOff = (nbytes * 8) ~/ (10 * (1 + lc3Sr));
  return min(255, 105 + 5 * (1 + lc3Sr) + min(gOff, 115));
}

/// Ports `unquantize_gain`: `10 ^ (gInt / 28)`.
double _unquantizeGain(int gInt) {
  var g = 1.0;

  for (; gInt < 0; gInt += 28) {
    g *= 0.1;
  }
  for (; gInt >= 28; gInt -= 28) {
    g *= 10;
  }

  return g * _iqTable[gInt];
}

/// Ports `unquantize`: scales the [nq] quantized coefficients of [x] by the gain, which is returned, and clears
/// the other ones.
double _unquantize(int gInt, Float64List x, int nq) {
  final g = _unquantizeGain(gInt);

  for (var i = 0; i < nq; i++) {
    x[i] = x[i] * g;
  }
  x.fillRange(nq, lc3Ne, 0);

  return g;
}

/// Ports `resolve_modes`: true when a frame of [nbytes] is coded with the high-rate models.
bool _resolveHighRate(int nbytes) => nbytes > 20 * (1 + lc3Sr);

/// Ports `get_quantized`: reads the [nq] quantized coefficients into [x].
///
/// Returns the seed of the noise filling, or -1 on invalid bitstream data.
int _getQuantized(Lc3Bits bits, int nbytes, int nq, bool lsbMode, Float64List x) {
  const maxShl = 14;
  final highRate = _resolveHighRate(nbytes) ? 1 : 0;

  var nfSeed = 0;

  // The coder state is an 8 bits value in the reference: it remembers the 2 last pairs of coefficients.
  var state = 0;

  for (var i = 0, h = 0; h < 2; h++) {
    final lutCoeff = 1024 * (2 * highRate + h);

    for (; i < min(nq, (lc3Ne + 2) >> (1 - h)); i += 2) {
      final lut = lutCoeff + 4 * state;

      // LSB values: until the symbol read is not the escape value 16, read an LSB bit for each value.
      // The LSB mode discards the first LSB at this step.

      var u = 0, v = 0;
      var k = 0, shl = 0;

      var s = bits.getSymbol(lc3SpectrumModels, lc3SpectrumLookup[lut + k]);

      if (lsbMode && s >= 16) {
        s = bits.getSymbol(lc3SpectrumModels, lc3SpectrumLookup[lut + ++k]);
        shl++;
      }

      for (; s >= 16 && shl < maxShl; shl++) {
        u |= bits.getBit() << shl;
        v |= bits.getBit() << shl;

        k += k < 3 ? 1 : 0;
        s = bits.getSymbol(lc3SpectrumModels, lc3SpectrumLookup[lut + k]);
      }

      if (s >= 16) return -1;

      // MSB and sign values.

      final a = s % 4;
      final b = s ~/ 4;

      u |= a << shl;
      v |= b << shl;

      x[i] = (u != 0 && bits.getBit() != 0 ? -u : u).toDouble();
      x[i + 1] = (v != 0 && bits.getBit() != 0 ? -v : v).toDouble();

      nfSeed = (nfSeed + (u & 0x7fff) * i + (v & 0x7fff) * (i + 1)) & 0xffff;

      state = ((state << 4) + (k > 1 ? 12 + k : 1 + (a + b) * (k + 1))) & 0xff;
    }
  }

  return nfSeed;
}

/// Ports `get_residual`: refines the non-zero coefficients among the [n] first of [x], with up to [nbits] bits.
void _getResidual(Lc3Bits bits, int nbits, Float64List x, int n) {
  const xqOff1 = 5 / 16;
  const xqOff2 = 3 / 16;

  for (var i = 0; i < n && nbits > 0; i++) {
    if (x[i] == 0) continue;

    if (bits.getBit() == 0) {
      x[i] -= x[i] < 0 ? xqOff1 : xqOff2;
    } else {
      x[i] += x[i] > 0 ? xqOff1 : xqOff2;
    }

    nbits--;
  }
}

/// Ports `get_lsb`: reads, with up to [nbits] bits, the LSB that [_getQuantized] left out of the pairs of
/// coefficients holding a large value. Returns the updated seed of the noise filling.
int _getLsb(Lc3Bits bits, int nbits, Float64List x, int nq, int nfSeed) {
  for (var i = 0; i < nq && nbits > 0; i += 2) {
    final a = x[i].abs(), b = x[i + 1].abs();

    if (max(a, b) < 4) continue;

    if (nbits-- > 0 && bits.getBit() != 0) {
      if (a != 0) {
        x[i] += x[i] < 0 ? -1 : 1;
        nfSeed = (nfSeed + i) & 0xffff;
      } else if (nbits-- > 0) {
        x[i] = bits.getBit() != 0 ? -1 : 1;
        nfSeed = (nfSeed + i) & 0xffff;
      }
    }

    if (nbits-- > 0 && bits.getBit() != 0) {
      if (b != 0) {
        x[i + 1] += x[i + 1] < 0 ? -1 : 1;
        nfSeed = (nfSeed + i + 1) & 0xffff;
      } else if (nbits-- > 0) {
        x[i + 1] = bits.getBit() != 0 ? -1 : 1;
        nfSeed = (nfSeed + i + 1) & 0xffff;
      }
    }
  }

  return nfSeed;
}

/// Ports `fill_noise`: replaces the coefficients in the middle of runs of zeros by a pseudo-random noise of
/// level [nf], up to the bandwidth [bw].
void _fillNoise(int bw, int nf, int nfSeed, double g, Float64List x, int nq) {
  final bwStop = lc3NeOfBandwidth[bw];

  // Half width of the run of zeros, `1 + (dt >= LC3_DT_7M5) + (dt >= LC3_DT_10M)` in the reference.
  const w = 3;

  final s = g * (8 - nf) / 16;
  var z = 0;
  var i = 6 * (1 + lc3Dt) - w;

  for (; i < min(nq, bwStop); i++) {
    z = x[i] != 0 ? 0 : z + 1;
    if (z > 2 * w) {
      nfSeed = (13849 + nfSeed * 31821) & 0xffff;
      x[i - w] = (nfSeed & 0x8000) != 0 ? -s : s;
    }
  }

  for (; i < bwStop + w; i++) {
    if (++z > 2 * w) {
      nfSeed = (13849 + nfSeed * 31821) & 0xffff;
      x[i - w] = (nfSeed & 0x8000) != 0 ? -s : s;
    }
  }
}

/// Ports `get_nbits_nq`: number of bits coding the count of coded coefficients, which the reference computes as
/// `4 + (ne > 32) + (ne > 64) + (ne > 128) + (ne > 256) + (ne > 512)`.
int _getNbitsNq() => 7;

/// Ports `lc3_spec_get_side`: reads the spectral quantization side data.
///
/// Returns null when the frame claims more coefficients than a 16 kHz frame holds, where the reference returns -1.
Lc3SpecSide? lc3SpecGetSide(Lc3Bits bits) {
  final nq = (bits.getBits(_getNbitsNq()) + 1) << 1;
  final lsbMode = bits.getBit() != 0;
  final gIdx = bits.getBits(8);

  return nq > lc3Ne ? null : Lc3SpecSide(gIdx: gIdx, nq: nq, lsbMode: lsbMode);
}

/// Ports `lc3_spec_decode`: decodes into [x] the spectral coefficients of a frame of [nbytes] and bandwidth [bw],
/// unquantized and noise filled.
///
/// Returns false on invalid bitstream data, where the reference returns -1.
bool lc3SpecDecode(Lc3Bits bits, int bw, int nbytes, Lc3SpecSide side, Float64List x) {
  final lsbMode = side.lsbMode;
  final nq = side.nq;

  // get_noise_factor()
  final nf = bits.getBits(3);

  var nfSeed = _getQuantized(bits, nbytes, nq, lsbMode, x);
  if (nfSeed < 0) return false;

  final nbitsLeft = bits.bitsLeft;

  if (lsbMode) {
    nfSeed = _getLsb(bits, nbitsLeft, x, nq, nfSeed);
  } else {
    _getResidual(bits, nbitsLeft, x, nq);
  }

  final gInt = side.gIdx - _resolveGainOffset(nbytes);
  final g = _unquantize(gInt, x, nq);

  if (nq > 2 || x[0] != 0 || x[1] != 0 || side.gIdx > 0 || nf < 7) {
    _fillNoise(bw, nf, nfSeed, g, x, nq);
  }

  return true;
}
