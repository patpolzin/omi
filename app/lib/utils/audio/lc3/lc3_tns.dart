// Ported from liblc3 1.1.3 (https://github.com/google/liblc3), src/tns.c.
// Copyright 2022 Google LLC. Licensed under the Apache License, Version 2.0.
// Decoding side only, for 16 kHz, 10 ms frames.

import 'dart:typed_data';

import 'package:omi/utils/audio/lc3/lc3_bits.dart';
import 'package:omi/utils/audio/lc3/lc3_tables.dart';

/// Temporal noise shaping data (`struct lc3_tns_data`).
///
/// The reference carries up to 2 filters; the second one only exists from the super wideband, so a 16 kHz frame
/// always has `nfilters` = 1. Its `lpc_weighting` only selects the model the order is read with.
class Lc3TnsData {
  Lc3TnsData({required this.rcOrder, required this.rc});

  /// Order of the filter, from 0, when the filter is off, to 8.
  final int rcOrder;

  /// Quantized reflection coefficients, from -8 to 8, [rcOrder] of them.
  final List<int> rc;
}

/// Reflection coefficients `sin(i * Pi / 17)`, rounded to Q15 values (`q_inv` of `unquantize_rc`).
const List<double> _qInv = [
  0x0000 / 32768, 0x1785 / 32768, 0x2e3d / 32768, 0x4362 / 32768, 0x563c / 32768, //
  0x6625 / 32768, 0x7295 / 32768, 0x7b1d / 32768, 0x7f74 / 32768,
];

/// Ports `resolve_lpc_weighting`: true when the LPC weighting is enabled for a frame of [nbytes].
bool _resolveLpcWeighting(int nbytes) => nbytes * 8 < 120 * (1 + lc3Dt);

/// Ports `unquantize_rc`: returns the 8 reflection coefficients, those above the order being 0.
Float64List _unquantizeRc(List<int> rcQ, int order) {
  final rc = Float64List(8);

  for (var i = 0; i < order; i++) {
    final rcM = _qInv[rcQ[i].abs()];
    rc[i] = rcQ[i] < 0 ? -rcM : rcM;
  }

  return rc;
}

/// Ports `inverse_filtering`: applies the lattice filter of coefficients [rc] over the coefficients [x] of
/// bandwidth [bw].
void _inverseFiltering(int bw, Float64List rc, Float64List x) {
  const i0 = 3 * (1 + lc3Dt);
  final ie = lc3NeOfBandwidth[bw];

  final s = Float64List(8);

  for (var i = i0; i < ie; i++) {
    var xi = x[i];

    xi -= s[7] * rc[7];
    for (var k = 6; k >= 0; k--) {
      xi -= s[k] * rc[k];
      s[k + 1] = s[k] + rc[k] * xi;
    }
    s[0] = xi;
    x[i] = xi;
  }
}

/// Ports `lc3_tns_synthesize`: undoes the temporal noise shaping of the spectral coefficients [x].
void lc3TnsSynthesize(int bw, Lc3TnsData data, Float64List x) {
  if (data.rcOrder == 0) return;

  _inverseFiltering(bw, _unquantizeRc(data.rc, data.rcOrder), x);
}

/// Ports `lc3_tns_get_data`: reads the filter of a frame of [nbytes].
///
/// The reference only fails on an order above 4 in frames of 5 ms or less, never for 10 ms frames.
Lc3TnsData lc3TnsGetData(Lc3Bits bits, int nbytes) {
  final lpcWeighting = _resolveLpcWeighting(nbytes) ? 1 : 0;
  final rc = List<int>.filled(8, 0);

  var rcOrder = bits.getBit();
  if (rcOrder != 0) {
    // The order models give no range to the symbols above 7, the order cannot exceed 8.
    rcOrder += bits.getSymbol(lc3TnsOrderModels, lpcWeighting);

    for (var i = 0; i < rcOrder; i++) {
      rc[i] = bits.getSymbol(lc3TnsCoeffsModels, i) - 8;
    }
  }

  return Lc3TnsData(rcOrder: rcOrder, rc: rc);
}
