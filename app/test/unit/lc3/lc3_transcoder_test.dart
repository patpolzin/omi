import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/utils/audio/audio_transcoder.dart';
import 'package:omi/utils/audio/lc3/lc3_decoder.dart';

const _frameBytes = 30;
const _bytesPerFrameOut = 320; // 160 samples of 16 bits

Uint8List _read(String name) => File('test/fixtures/lc3/$name').readAsBytesSync();

List<Uint8List> _chunks(Uint8List stream, int chunkBytes) => [
      for (var i = 0; i < stream.length; i += chunkBytes)
        Uint8List.sublistView(stream, i, i + chunkBytes > stream.length ? stream.length : i + chunkBytes),
    ];

/// What the decoder alone makes of [stream], as little-endian bytes.
Uint8List _decoded(Uint8List stream) {
  final decoder = Lc3Decoder();
  final out = BytesBuilder();
  for (final frame in _chunks(stream, _frameBytes)) {
    final pcm = decoder.decode(frame);
    final bytes = ByteData(pcm.length * 2);
    for (var i = 0; i < pcm.length; i++) {
      bytes.setInt16(i * 2, pcm[i], Endian.little);
    }
    out.add(bytes.buffer.asUint8List());
  }
  return out.takeBytes();
}

void main() {
  final stream = _read('voiced.lc3');
  final frames = stream.length ~/ _frameBytes;

  test('raw PCM output is the decoder output, frame by frame', () {
    final pcm = Lc3ToRawPcmTranscoder().transcodeFrames(_chunks(stream, _frameBytes));
    expect(pcm.length, frames * _bytesPerFrameOut);
    expect(pcm, _decoded(stream));
  });

  test('WAV output wraps the same samples in a 16 kHz mono header', () {
    final wav = Lc3ToWavTranscoder().transcodeFrames(_chunks(stream, _frameBytes));
    final header = ByteData.sublistView(wav, 0, 44);

    expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
    expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
    expect(header.getUint16(22, Endian.little), 1, reason: 'channels');
    expect(header.getUint32(24, Endian.little), 16000, reason: 'sample rate');
    expect(header.getUint16(34, Endian.little), 16, reason: 'bits per sample');
    expect(header.getUint32(40, Endian.little), frames * _bytesPerFrameOut, reason: 'data size');
    expect(wav.sublist(44), _decoded(stream));
  });

  test('a packet of three frames, as the pendant sends them, decodes like single frames', () {
    final pcm = Lc3ToRawPcmTranscoder().transcodeFrames(_chunks(stream, 3 * _frameBytes));
    expect(pcm, _decoded(stream));
  });

  test('transcode takes a buffer of whole frames', () {
    expect(Lc3ToRawPcmTranscoder().transcode(stream), _decoded(stream));
  });

  test('the decoder state carries from one call to the next', () {
    final transcoder = Lc3ToRawPcmTranscoder();
    final chunks = _chunks(stream, _frameBytes);
    final half = chunks.length ~/ 2;

    final out = BytesBuilder()
      ..add(transcoder.transcodeFrames(chunks.sublist(0, half)))
      ..add(transcoder.transcodeFrames(chunks.sublist(half)));

    expect(out.takeBytes(), _decoded(stream));
  });

  test('an empty chunk and a chunk cut short each cost one concealed frame, so time is kept', () {
    final transcoder = Lc3ToRawPcmTranscoder();
    final chunks = _chunks(stream, _frameBytes);

    final pcm =
        transcoder.transcodeFrames([chunks[0], Uint8List(0), chunks[2], Uint8List.sublistView(chunks[3], 0, 7)]);

    expect(pcm.length, 4 * _bytesPerFrameOut);
  });

  test('rejects a frame size LC3 does not allow', () {
    expect(() => Lc3ToWavTranscoder(frameBytes: 19), throwsArgumentError);
    expect(() => Lc3ToRawPcmTranscoder(frameBytes: 401), throwsArgumentError);
  });

  test('source time counts 10 ms a frame', () {
    final transcoder = Lc3ToWavTranscoder();
    expect(transcoder.sourceSeconds(Uint8List(_frameBytes)), closeTo(0.01, 1e-9));
    expect(transcoder.sourceSeconds(Uint8List(3 * _frameBytes)), closeTo(0.03, 1e-9));
    expect(Lc3ToRawPcmTranscoder().sourceSeconds(Uint8List(0)), closeTo(0.01, 1e-9), reason: 'a lost frame');
  });

  test('the factory decodes the Friend pendant codec rather than passing it off as PCM', () {
    expect(
      AudioTranscoderFactory.createToWav(sourceCodec: BleAudioCodec.lc3FS1030, sampleRate: 16000),
      isA<Lc3ToWavTranscoder>(),
    );
    expect(
      AudioTranscoderFactory.createToRawPcm(sourceCodec: BleAudioCodec.lc3FS1030, sampleRate: 16000),
      isA<Lc3ToRawPcmTranscoder>(),
    );
  });
}
