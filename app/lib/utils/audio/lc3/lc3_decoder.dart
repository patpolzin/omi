// Ported from liblc3 1.1.3 (https://github.com/google/liblc3), src/lc3.c.
// Copyright 2022 Google LLC. Licensed under the Apache License, Version 2.0.
// Decoding side only, for 16 kHz, 10 ms frames.

import 'dart:typed_data';

import 'package:omi/utils/audio/lc3/lc3_bits.dart';
import 'package:omi/utils/audio/lc3/lc3_bwdet.dart';
import 'package:omi/utils/audio/lc3/lc3_ltpf.dart';
import 'package:omi/utils/audio/lc3/lc3_mdct.dart';
import 'package:omi/utils/audio/lc3/lc3_plc.dart';
import 'package:omi/utils/audio/lc3/lc3_sns.dart';
import 'package:omi/utils/audio/lc3/lc3_spec.dart';
import 'package:omi/utils/audio/lc3/lc3_tables.dart';
import 'package:omi/utils/audio/lc3/lc3_tns.dart';

/// What a frame carries besides its spectrum (`struct side_data`).
class _SideData {
  _SideData(this.bw, this.tns, this.sns, this.ltpf);

  final int bw;
  final Lc3TnsData tns;
  final Lc3SnsData sns;

  /// Null when the frame carries no pitch.
  final Lc3LtpfData? ltpf;
}

/// LC3 decoder for one mono stream of 16 kHz, 10 ms frames, the format of the Friend pendant.
///
/// Frames depend on the ones before them: feed every frame of a stream to the same decoder, in order, and pass
/// null for a frame that was lost so that the gap is concealed rather than skipped.
class Lc3Decoder {
  /// Throws [ArgumentError] for any other format than 16 kHz, 10 ms: the tables of this port hold no other.
  Lc3Decoder({int sampleRate = 16000, int frameDurationUs = 10000}) {
    if (sampleRate != 16000) {
      throw ArgumentError.value(sampleRate, 'sampleRate', 'only 16000 Hz is supported');
    }
    if (frameDurationUs != 10000) {
      throw ArgumentError.value(frameDurationUs, 'frameDurationUs', 'only 10000 us is supported');
    }
  }

  /// Ring of the last output samples, which the long term postfilter reads back: [lc3Nh] of history and the
  /// frame being decoded. `_frames` are its three frame-sized windows.
  final Float64List _xh = Float64List(lc3Nh + lc3Ns);
  late final List<Float64List> _frames = [
    for (var i = 0; i < _xh.length; i += lc3Ns) Float64List.sublistView(_xh, i, i + lc3Ns),
  ];

  /// Position in the ring of the frame being decoded (`xs_off`).
  int _xs = lc3Nh;

  /// Spectrum of the frame being decoded, then of the last received one after noise shaping, which conceals
  /// the frames lost after it, and the samples the inverse transform holds back for the next frame.
  final Float64List _xf = Float64List(lc3Ns);
  final Float64List _xg = Float64List(lc3Ns);
  final Float64List _xd = Float64List(lc3Nd);

  final Lc3LtpfSynthesis _ltpf = Lc3LtpfSynthesis();
  final Lc3Plc _plc = Lc3Plc();

  /// Samples a frame decodes to.
  int get frameSamples => lc3Ns;

  /// Ports `lc3_decode`: decodes one frame to [frameSamples] samples.
  ///
  /// A null [frame] is a lost one. It is concealed, and so is a frame that cannot be decoded: one of a size
  /// LC3 does not allow, or with invalid content. The reference refuses a frame of the wrong size without output;
  /// concealing it keeps the stream in time, which matters more to a recording than the distinction.
  Int16List decode(Uint8List? frame) {
    final usable = frame != null && frame.length >= lc3MinFrameBytes && frame.length <= lc3MaxFrameBytes;
    final side = usable ? _decode(frame) : null;

    // The reference conceals a lost frame with the size it was called with, 0 for the fixtures of this port.
    _synthesize(side, side != null ? frame!.length : 0);

    final pcm = _store();

    // `complete`: move on in the ring.
    _xs = _xs < lc3Nh ? _xs + lc3Ns : 0;

    return pcm;
  }

  /// Ports `decode`: reads the side data and the spectrum of [frame], or returns null when it is invalid.
  _SideData? _decode(Uint8List frame) {
    final nbytes = frame.length;
    final bits = Lc3Bits(frame);

    final bw = lc3BwdetGetBw(bits);

    final spec = lc3SpecGetSide(bits);
    if (spec == null) return null;

    final tns = lc3TnsGetData(bits, nbytes);

    final pitchPresent = bits.getBit() != 0;

    final sns = lc3SnsGetData(bits);
    if (sns == null) return null;

    final ltpf = pitchPresent ? lc3LtpfGetData(bits) : null;

    if (!lc3SpecDecode(bits, bw, nbytes, spec, _xf)) return null;

    return bits.isValid ? _SideData(bw, tns, sns, ltpf) : null;
  }

  /// Ports `synthesize`: turns the spectrum into the samples of the frame, in the ring. A null [side] conceals.
  void _synthesize(_SideData? side, int nbytes) {
    final xs = _frames[_xs ~/ lc3Ns];

    if (side != null) {
      _plc.suspend();

      lc3TnsSynthesize(side.bw, side.tns, _xf);
      lc3SnsSynthesize(side.sns, _xf, _xg);
      lc3MdctInverse(_xg, _xd, xs);
    } else {
      _plc.synthesize(_xg, _xf);
      lc3MdctInverse(_xf, _xd, xs);
    }

    _ltpf.synthesize(nbytes, side?.ltpf, _xh, _xs);
  }

  /// Ports `store_s16`: rounds the frame to 16 bits samples, half away from zero, saturating.
  Int16List _store() {
    final pcm = Int16List(lc3Ns);
    for (var i = 0; i < lc3Ns; i++) {
      // Clamp first: a corrupt frame that passes the bitstream checks can decode to values no integer holds.
      final x = _xh[_xs + i];
      final c = x.isNaN ? 0.0 : x.clamp(-32768.0, 32767.0);
      pcm[i] = c >= 0 ? (c + 0.5).truncate() : (c - 0.5).truncate();
    }
    return pcm;
  }
}
