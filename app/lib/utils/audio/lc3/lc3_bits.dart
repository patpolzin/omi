// Ported from liblc3 1.1.3 (https://github.com/google/liblc3), src/bits.c and src/bits.h.
// Copyright 2022 Google LLC. Licensed under the Apache License, Version 2.0.
// Read side only.

import 'dart:math';
import 'dart:typed_data';

import 'package:omi/utils/audio/lc3/lc3_tables.dart';

/// Frame bitstream reader (`struct lc3_bits` in `LC3_BITS_MODE_READ`).
///
/// A frame is read from its two ends: the arithmetic coder consumes bytes forward from the start, the plain bits
/// are taken backward from the end, least significant bit first.
class Lc3Bits {
  /// Ports `lc3_setup_bits`: loads the arithmetic coder with the 3 first bytes, the accumulator with the 4 last.
  Lc3Bits(this._buffer) : _pBw = _buffer.length {
    _acLow = _acGet() << 16;
    _acLow |= _acGet() << 8;
    _acLow |= _acGet();

    _accuLoad();
  }

  /// Width of the plain bits accumulator (`LC3_ACCU_BITS`) and of the arithmetic coder (`LC3_AC_BITS`).
  static const int _accuBits = 32;
  static const int _acBits = 24;

  final Uint8List _buffer;

  // `struct lc3_bits_buffer`: next byte of the forward reader, last byte taken by the backward one.
  int _pFw = 0;
  int _pBw;

  // `struct lc3_bits_ac`.
  int _acLow = 0;
  int _acRange = 0xffffff;
  bool _acError = false;

  // `struct lc3_bits_accu`: `_accuN` bits of `_accuV` are consumed, `_accuNover` bits were read past the frame start.
  int _accuV = 0;
  int _accuN = _accuBits;
  int _accuNover = 0;

  /// Ports `lc3_get_bits_left`: bits not yet consumed by either reader.
  int get bitsLeft => max(_getBitsLeft(), 0);

  /// Ports `lc3_check_bits`: false when a reader crossed into the bits of the other one, or the arithmetic coder
  /// met a value outside of its range. The reference returns -1 in these cases.
  bool get isValid => _getBitsLeft() >= 0 && !_acError;

  /// Ports `lc3_get_bit`.
  int getBit() => getBits(1);

  /// Ports `lc3_get_bits`: reads [n] plain bits, from 1 to 32.
  int getBits(int n) {
    if (_accuN + n <= _accuBits) {
      final v = (_accuV >> _accuN) & ((1 << n) - 1);
      _accuN += n;
      return v;
    }
    return _getBitsGeneric(n);
  }

  /// Ports `lc3_get_symbol`: decodes a symbol, from 0 to 16, with the model [model] of the table [models].
  int getSymbol(Uint16List models, int model) {
    final symbols = 2 * lc3AcModelSymbols * model;
    final range = (_acRange >> 10) & 0xffff;

    _acError = _acError || _acLow >= (range << 10);
    if (_acError) _acLow = 0;

    var s = 16;
    if (_acLow < range * models[symbols + 2 * s]) {
      s >>= 1;
      s -= _acLow < range * models[symbols + 2 * s] ? 4 : -4;
      s -= _acLow < range * models[symbols + 2 * s] ? 2 : -2;
      s -= _acLow < range * models[symbols + 2 * s] ? 1 : -1;
      s -= _acLow < range * models[symbols + 2 * s] ? 1 : 0;
    }

    _acLow -= range * models[symbols + 2 * s];
    _acRange = range * models[symbols + 2 * s + 1];

    // lc3_ac_read_renorm()
    for (; _acRange < 0x10000; _acRange <<= 8) {
      _acLow = ((_acLow << 8) | _acGet()) & 0xffffff;
    }

    return s;
  }

  /// Ports `get_bits_left`: negative when more bits were read than the frame holds.
  int _getBitsLeft() {
    final end = _pBw + _accuBits ~/ 8;
    final start = _pFw - _acBits ~/ 8;

    // ac_get_pending_bits(), where reading keeps no cached byte nor carry.
    final acPending = 26 - _acRange.bitLength;

    return 8 * (end - start) - (_accuN + _accuNover + acPending);
  }

  /// Ports `ac_get`: next byte of the arithmetic coder, 0 past the end of the frame.
  int _acGet() => _pFw < _buffer.length ? _buffer[_pFw++] : 0;

  /// Ports `accu_load`: refills the accumulator with as many whole bytes as it has room for.
  void _accuLoad() {
    var nbytes = min(_accuN >> 3, _pBw);

    _accuN -= 8 * nbytes;

    for (; nbytes > 0; nbytes--) {
      _accuV = (_accuV >> 8) | (_buffer[--_pBw] << (_accuBits - 8));
    }

    if (_accuN >= 8) {
      // The frame is exhausted: the missing bits read as 0 and are counted as an overrun. Where the reference
      // would shift by the full 32 bits, which C leaves undefined, this yields 0; the frame is rejected anyway.
      _accuNover = min(_accuNover + _accuN, _accuBits);
      _accuV >>= _accuN;
      _accuN = 0;
    }
  }

  /// Ports `lc3_get_bits_generic`: reads [n] bits spanning a refill of the accumulator.
  int _getBitsGeneric(int n) {
    _accuLoad();

    final n1 = min(_accuBits - _accuN, n);
    var v = (_accuV >> _accuN) & ((1 << n1) - 1);
    _accuN += n1;

    final n2 = n - n1;
    if (n2 > 0) {
      _accuLoad();

      v |= ((_accuV >> _accuN) & ((1 << n2) - 1)) << n1;
      _accuN += n2;
    }

    return v;
  }
}
