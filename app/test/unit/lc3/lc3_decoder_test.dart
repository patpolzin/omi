import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:omi/utils/audio/lc3/lc3_bits.dart';
import 'package:omi/utils/audio/lc3/lc3_bwdet.dart';
import 'package:omi/utils/audio/lc3/lc3_decoder.dart';
import 'package:omi/utils/audio/lc3/lc3_ltpf.dart';
import 'package:omi/utils/audio/lc3/lc3_sns.dart';
import 'package:omi/utils/audio/lc3/lc3_spec.dart';
import 'package:omi/utils/audio/lc3/lc3_tns.dart';

Uint8List _read(String name) => File('test/fixtures/lc3/$name').readAsBytesSync();

Int16List _decodeAll(Uint8List stream, int frameBytes, {bool Function(int frameIndex)? lost}) {
  final decoder = Lc3Decoder();
  final frames = stream.length ~/ frameBytes;
  final out = Int16List(frames * decoder.frameSamples);
  for (var i = 0; i < frames; i++) {
    final frame =
        (lost != null && lost(i)) ? null : Uint8List.sublistView(stream, i * frameBytes, (i + 1) * frameBytes);
    out.setRange(i * decoder.frameSamples, (i + 1) * decoder.frameSamples, decoder.decode(frame));
  }
  return out;
}

void _expectMatchesReference(Int16List actual, String refName) {
  final refBytes = _read(refName);
  final ref = refBytes.buffer.asInt16List(refBytes.offsetInBytes, refBytes.lengthInBytes ~/ 2);
  expect(actual.length, ref.length);
  var worst = 0;
  var overOne = 0;
  for (var i = 0; i < ref.length; i++) {
    final d = (actual[i] - ref[i]).abs();
    if (d > worst) worst = d;
    if (d > 1) overOne++;
  }
  expect(worst, lessThanOrEqualTo(2), reason: 'largest sample error vs reference');
  expect(overOne / ref.length, lessThan(0.01), reason: 'share of samples off by more than 1');
}

void main() {
  for (final name in ['sweep', 'voiced', 'noise', 'silence_then_tone']) {
    test('decodes $name like the reference', () {
      _expectMatchesReference(_decodeAll(_read('$name.lc3'), 30), '$name.ref.pcm');
    });
  }

  test('decodes 80-byte frames like the reference', () {
    _expectMatchesReference(_decodeAll(_read('voiced_80.lc3'), 80), 'voiced_80.ref.pcm');
  });

  test('conceals lost frames like the reference', () {
    final actual = _decodeAll(_read('voiced.lc3'), 30, lost: (i) => i % 10 == 9);
    _expectMatchesReference(actual, 'voiced_lossy.ref.pcm');
  });

  // The reference comparison only proves the tools a fixture uses. These keep the fixtures using them.
  test('the fixtures exercise the pitch postfilter and the temporal noise shaping', () {
    var postfiltered = 0;
    var shaped = 0;
    for (final name in ['sweep', 'voiced', 'noise', 'silence_then_tone']) {
      final stream = _read('$name.lc3');
      for (var i = 0; i + 30 <= stream.length; i += 30) {
        final bits = Lc3Bits(Uint8List.sublistView(stream, i, i + 30));
        lc3BwdetGetBw(bits);
        lc3SpecGetSide(bits);
        if (lc3TnsGetData(bits, 30).rcOrder > 0) shaped++;
        final pitchPresent = bits.getBit() != 0;
        lc3SnsGetData(bits);
        if (pitchPresent && lc3LtpfGetData(bits).active) postfiltered++;
      }
    }
    expect(postfiltered, greaterThan(20));
    expect(shaped, greaterThan(20));
  });

  test('rejects unsupported configurations', () {
    expect(() => Lc3Decoder(sampleRate: 48000), throwsArgumentError);
    expect(() => Lc3Decoder(frameDurationUs: 7500), throwsArgumentError);
  });

  test('a frame of the wrong size is concealed, not thrown', () {
    final decoder = Lc3Decoder();
    expect(decoder.decode(Uint8List(3)).length, 160);
  });
}
