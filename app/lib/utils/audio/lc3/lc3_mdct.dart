// Ported from liblc3 1.1.3 (https://github.com/google/liblc3), src/mdct.c.
// Copyright 2022 Google LLC. Licensed under the Apache License, Version 2.0.
// Inverse transform only, for 16 kHz, 10 ms frames.

import 'dart:typed_data';

import 'package:omi/utils/audio/lc3/lc3_tables.dart';

// Arrays of complex values (`struct lc3_complex`) are stored interleaved: real part at `2 * i`, imaginary part at
// `2 * i + 1`.

/// Ports `fft_5`: FFT on 5 points of [n] interleaved transforms, from [x] to [y].
void _fft5(Float64List x, Float64List y, int n) {
  const cos1 = 0.3090169944; // cos(-2Pi 1/5)
  const cos2 = -0.8090169944; // cos(-2Pi 2/5)

  const sin1 = -0.9510565163; // sin(-2Pi 1/5)
  const sin2 = -0.5877852523; // sin(-2Pi 2/5)

  for (var i = 0; i < n; i++) {
    final x0 = 2 * i, x1 = x0 + 2 * n, x2 = x1 + 2 * n, x3 = x2 + 2 * n, x4 = x3 + 2 * n;
    final y0 = 10 * i;

    final s14Re = x[x1] + x[x4], s14Im = x[x1 + 1] + x[x4 + 1];
    final d14Re = x[x1] - x[x4], d14Im = x[x1 + 1] - x[x4 + 1];

    final s23Re = x[x2] + x[x3], s23Im = x[x2 + 1] + x[x3 + 1];
    final d23Re = x[x2] - x[x3], d23Im = x[x2 + 1] - x[x3 + 1];

    y[y0] = x[x0] + s14Re + s23Re;

    y[y0 + 1] = x[x0 + 1] + s14Im + s23Im;

    y[y0 + 2] = x[x0] + s14Re * cos1 - d14Im * sin1 + s23Re * cos2 - d23Im * sin2;

    y[y0 + 3] = x[x0 + 1] + s14Im * cos1 + d14Re * sin1 + s23Im * cos2 + d23Re * sin2;

    y[y0 + 4] = x[x0] + s14Re * cos2 - d14Im * sin2 + s23Re * cos1 + d23Im * sin1;

    y[y0 + 5] = x[x0 + 1] + s14Im * cos2 + d14Re * sin2 + s23Im * cos1 - d23Re * sin1;

    y[y0 + 6] = x[x0] + s14Re * cos2 + d14Im * sin2 + s23Re * cos1 - d23Im * sin1;

    y[y0 + 7] = x[x0 + 1] + s14Im * cos2 - d14Re * sin2 + s23Im * cos1 + d23Re * sin1;

    y[y0 + 8] = x[x0] + s14Re * cos1 + d14Im * sin1 + s23Re * cos2 + d23Im * sin2;

    y[y0 + 9] = x[x0 + 1] + s14Im * cos1 - d14Re * sin1 + s23Im * cos2 - d23Re * sin2;
  }
}

/// Ports `fft_bf2`: radix-2 butterflies of [n] interleaved transforms, from [x] to [y]. The twiddles [w] set
/// the size of the transforms, twice their count.
void _fftBf2(Float64List w, Float64List x, Float64List y, int n) {
  final n2 = w.length ~/ 2;

  var x0 = 0, x1 = 2 * n * n2;
  var y0 = 0, y1 = 2 * n2;

  for (var i = 0; i < n; i++, y0 += 4 * n2, y1 += 4 * n2) {
    for (var j = 0; j < 2 * n2; j += 2, x0 += 2, x1 += 2) {
      final wRe = w[j], wIm = w[j + 1];

      y[y0 + j] = x[x0] + x[x1] * wRe - x[x1 + 1] * wIm;
      y[y0 + j + 1] = x[x0 + 1] + x[x1 + 1] * wRe + x[x1] * wIm;

      y[y1 + j] = x[x0] - x[x1] * wRe + x[x1 + 1] * wIm;
      y[y1 + j + 1] = x[x0 + 1] - x[x1 + 1] * wRe - x[x1] * wIm;
    }
  }
}

/// Ports `fft` for the 80 points of a 16 kHz frame: one stage on 5 points, then 4 radix-2 stages.
///
/// [x] can be the same buffer as the scratch [y0]. Returns the one of [y0] or [y1] that holds the result.
Float64List _fft(Float64List x, int n, Float64List y0, Float64List y1) {
  final y = [y1, y0];
  var is_ = 0;

  _fft5(x, y[is_], n ~/= 5);

  for (var i2 = 0; n > 1; i2++, is_ ^= 1) {
    _fftBf2(lc3FftTwiddlesBf2[i2], y[is_], y[is_ ^ 1], n >>= 1);
  }

  return y[is_];
}

/// Ports `imdct_pre_fft`: pre-rotates the coefficients [x] into the complex values [y], before the FFT.
///
/// [x] and [y] can be the same buffer. The real and imaginary parts of [y] are swapped, to operate on FFT
/// instead of IFFT.
void _imdctPreFft(Float64List x, Float64List y) {
  const n4 = lc3Ns ~/ 2;

  var x0 = 0, x1 = 2 * n4;
  var w0 = 0, w1 = 2 * n4;
  var y0 = 0, y1 = 2 * n4;

  while (x0 < x1) {
    final u0 = x[x0++], u1 = x[--x1];
    final v0 = x[x0++], v1 = x[--x1];

    w1 -= 2;
    final uwRe = lc3MdctRot[w0], uwIm = lc3MdctRot[w0 + 1];
    final vwRe = lc3MdctRot[w1], vwIm = lc3MdctRot[w1 + 1];
    w0 += 2;

    y[y0] = -u0 * uwRe - u1 * uwIm;
    y[y0 + 1] = -u1 * uwRe + u0 * uwIm;
    y0 += 2;

    y1 -= 2;
    y[y1] = -v1 * vwRe - v0 * vwIm;
    y[y1 + 1] = -v0 * vwRe + v1 * vwIm;
  }
}

/// Ports `imdct_post_fft`: post-rotates the complex values [x] of the FFT into the coefficients [y].
///
/// [x] and [y] can be the same buffer. The real and imaginary parts of [x] are swapped, to operate on FFT
/// instead of IFFT.
void _imdctPostFft(Float64List x, Float64List y) {
  const n4 = lc3Ns ~/ 2;

  var w0 = 0, w1 = 2 * n4;
  var x0 = 0, x1 = 2 * n4;
  var y0 = 0, y1 = 2 * n4;

  while (x0 < x1) {
    x1 -= 2;
    w1 -= 2;
    final uzRe = x[x0], uzIm = x[x0 + 1], vzRe = x[x1], vzIm = x[x1 + 1];
    final uwRe = lc3MdctRot[w0], uwIm = lc3MdctRot[w0 + 1];
    final vwRe = lc3MdctRot[w1], vwIm = lc3MdctRot[w1 + 1];
    x0 += 2;
    w0 += 2;

    y[y0++] = uzRe * uwIm - uzIm * uwRe;
    y[--y1] = uzRe * uwRe + uzIm * uwIm;

    y[--y1] = vzRe * vwIm - vzIm * vwRe;
    y[y0++] = vzRe * vwRe + vzIm * vwIm;
  }
}

/// Ports `imdct_window`: windows the middle half [x] of the IMDCT coefficients, and overlaps it with the delayed
/// samples [d], which gives the samples [y] and the delayed samples of the next frame.
void _imdctWindow(Float64List x, Float64List d, Float64List y) {
  // The full MDCT coefficients are given by symmetry:
  //   T[   0 ..  n/4-1] = -half[n/4-1 .. 0    ]
  //   T[ n/4 ..  n/2-1] =  half[0     .. n/4-1]
  //   T[ n/2 .. 3n/4-1] =  half[n/4   .. n/2-1]
  //   T[3n/4 ..    n-1] =  half[n/2-1 .. n/4  ]

  const n4 = lc3Ns >> 1, nd = lc3Nd;
  var w2 = 0, w0 = 3 * n4, w1 = w0;

  var xi = 0, x0 = nd - n4, x1 = x0;
  var y0 = nd - n4, y1 = y0, y2 = nd, y3 = 0;

  while (y0 > 0) {
    y[--y0] = d[--x0] - x[xi] * lc3MdctWin[w1++];
    y[y1++] = d[x1++] + x[xi++] * lc3MdctWin[--w0];

    y[--y0] = d[--x0] - x[xi] * lc3MdctWin[w1++];
    y[y1++] = d[x1++] + x[xi++] * lc3MdctWin[--w0];
  }

  while (y1 < nd) {
    y[y1++] = d[x1++] + x[xi++] * lc3MdctWin[--w0];
    y[y1++] = d[x1++] + x[xi++] * lc3MdctWin[--w0];
  }

  while (y1 < 2 * n4) {
    y[y1++] = x[xi] * lc3MdctWin[--w0];
    d[--y2] = x[xi++] * lc3MdctWin[w2++];

    y[y1++] = x[xi] * lc3MdctWin[--w0];
    d[--y2] = x[xi++] * lc3MdctWin[w2++];
  }

  while (y2 > y3) {
    d[y3++] = x[xi] * lc3MdctWin[--w0];
    d[--y2] = x[xi++] * lc3MdctWin[w2++];

    d[y3++] = x[xi] * lc3MdctWin[--w0];
    d[--y2] = x[xi++] * lc3MdctWin[w2++];
  }
}

/// Ports `lc3_mdct_inverse`: transforms the [lc3Ns] spectral coefficients [x] into the samples [y], overlapping
/// with the [lc3Nd] delayed samples [d], which are updated for the next frame.
///
/// [x] and [y] can be the same buffer.
void lc3MdctInverse(Float64List x, Float64List d, Float64List y) {
  final buffer = Float64List(lc3Ns);

  _imdctPreFft(x, y);
  final z = _fft(y, lc3Ns ~/ 2, y, buffer);
  _imdctPostFft(z, buffer);

  _imdctWindow(buffer, d, y);
}
