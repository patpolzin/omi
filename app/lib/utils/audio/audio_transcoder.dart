import 'dart:typed_data';

import 'package:audio_decoder/audio_decoder.dart';
import 'package:opus_dart/opus_dart.dart';

import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/utils/audio/aac/adts.dart';
import 'package:omi/utils/audio/lc3/lc3_decoder.dart';
import 'package:omi/utils/audio/lc3/lc3_tables.dart';
import 'package:omi/utils/audio/wav_bytes.dart';
import 'package:omi/utils/logger.dart';

abstract class IAudioTranscoder {
  Uint8List transcode(Uint8List audioData);
  Uint8List transcodeFrames(List<Uint8List> frames);
  String get outputFormat;
  String get mimeType;
  String get fileExtension;
}

class PassThroughTranscoder implements IAudioTranscoder {
  final String format;

  PassThroughTranscoder({this.format = 'wav'});

  @override
  Uint8List transcode(Uint8List data) => data;

  @override
  Uint8List transcodeFrames(List<Uint8List> frames) {
    final totalLength = frames.fold<int>(0, (sum, frame) => sum + frame.length);
    final result = Uint8List(totalLength);
    int offset = 0;
    for (final frame in frames) {
      result.setRange(offset, offset + frame.length, frame);
      offset += frame.length;
    }
    return result;
  }

  @override
  String get outputFormat => format;

  @override
  String get mimeType => 'audio/$format';

  @override
  String get fileExtension => format;
}

class PcmToWavTranscoder implements IAudioTranscoder {
  final int sampleRate;
  final int bitsPerSample;
  final int channels;

  PcmToWavTranscoder({this.sampleRate = 16000, this.bitsPerSample = 16, this.channels = 1});

  @override
  Uint8List transcode(Uint8List pcmData) {
    return WavBytes.fromPcm(pcmData, sampleRate: sampleRate, numChannels: channels).asBytes();
  }

  @override
  Uint8List transcodeFrames(List<Uint8List> frames) {
    final totalLength = frames.fold<int>(0, (sum, frame) => sum + frame.length);
    final pcmData = Uint8List(totalLength);
    int offset = 0;
    for (final frame in frames) {
      pcmData.setRange(offset, offset + frame.length, frame);
      offset += frame.length;
    }
    return transcode(pcmData);
  }

  @override
  String get outputFormat => 'wav';

  @override
  String get mimeType => 'audio/wav';

  @override
  String get fileExtension => 'wav';
}

class OpusToWavTranscoder implements IAudioTranscoder {
  final int sampleRate;
  final int channels;
  final SimpleOpusDecoder _decoder;

  OpusToWavTranscoder({this.sampleRate = 16000, this.channels = 1})
      : _decoder = SimpleOpusDecoder(sampleRate: sampleRate, channels: channels);

  @override
  Uint8List transcode(Uint8List opusData) {
    final pcmSamples = _decoder.decode(input: opusData);
    return WavBytesUtil.getUInt8ListBytes(pcmSamples.toList(), sampleRate);
  }

  @override
  Uint8List transcodeFrames(List<Uint8List> frames) {
    final List<int> allPcmSamples = [];
    for (final frame in frames) {
      try {
        final pcmSamples = _decoder.decode(input: frame);
        allPcmSamples.addAll(pcmSamples);
      } catch (e) {
        Logger.debug('[OpusToWav] Failed to decode frame: $e');
      }
    }
    return WavBytesUtil.getUInt8ListBytes(allPcmSamples, sampleRate);
  }

  @override
  String get outputFormat => 'wav';

  @override
  String get mimeType => 'audio/wav';

  @override
  String get fileExtension => 'wav';
}

/// Transcoder that outputs raw PCM bytes (no WAV header)
/// Used for streaming WebSocket APIs that expect raw audio
class RawPcmTranscoder implements IAudioTranscoder {
  final int sampleRate;
  final int channels;

  RawPcmTranscoder({this.sampleRate = 16000, this.channels = 1});

  @override
  Uint8List transcode(Uint8List pcmData) => pcmData;

  @override
  Uint8List transcodeFrames(List<Uint8List> frames) {
    final totalLength = frames.fold<int>(0, (sum, frame) => sum + frame.length);
    final result = Uint8List(totalLength);
    int offset = 0;
    for (final frame in frames) {
      result.setRange(offset, offset + frame.length, frame);
      offset += frame.length;
    }
    return result;
  }

  @override
  String get outputFormat => 'pcm';

  @override
  String get mimeType => 'audio/pcm';

  @override
  String get fileExtension => 'pcm';
}

/// Transcoder that decodes Opus to raw PCM bytes (no WAV header)
/// Used for streaming WebSocket APIs that expect raw audio
class OpusToRawPcmTranscoder implements IAudioTranscoder {
  final int sampleRate;
  final int channels;
  final SimpleOpusDecoder _decoder;

  OpusToRawPcmTranscoder({this.sampleRate = 16000, this.channels = 1})
      : _decoder = SimpleOpusDecoder(sampleRate: sampleRate, channels: channels);

  @override
  Uint8List transcode(Uint8List opusData) {
    final pcmSamples = _decoder.decode(input: opusData);
    // Convert Int16List to Uint8List (little-endian)
    final bytes = Uint8List(pcmSamples.length * 2);
    final byteData = ByteData.view(bytes.buffer);
    for (int i = 0; i < pcmSamples.length; i++) {
      byteData.setInt16(i * 2, pcmSamples[i], Endian.little);
    }
    return bytes;
  }

  @override
  Uint8List transcodeFrames(List<Uint8List> frames) {
    final List<int> allPcmSamples = [];
    for (final frame in frames) {
      try {
        final pcmSamples = _decoder.decode(input: frame);
        allPcmSamples.addAll(pcmSamples);
      } catch (e) {
        Logger.debug('[OpusToRawPcm] Failed to decode frame: $e');
      }
    }
    // Convert to bytes (little-endian 16-bit)
    final bytes = Uint8List(allPcmSamples.length * 2);
    final byteData = ByteData.view(bytes.buffer);
    for (int i = 0; i < allPcmSamples.length; i++) {
      byteData.setInt16(i * 2, allPcmSamples[i], Endian.little);
    }
    return bytes;
  }

  @override
  String get outputFormat => 'pcm';

  @override
  String get mimeType => 'audio/pcm';

  @override
  String get fileExtension => 'pcm';
}

class OpusFramesToWavTranscoder implements IAudioTranscoder {
  final int sampleRate;
  final int channels;
  final int frameSizeBytes;
  final SimpleOpusDecoder _decoder;

  OpusFramesToWavTranscoder({this.sampleRate = 16000, this.channels = 1, this.frameSizeBytes = 80})
      : _decoder = SimpleOpusDecoder(sampleRate: sampleRate, channels: channels);

  @override
  Uint8List transcode(Uint8List opusFramesData) {
    final List<int> allPcmSamples = [];

    int offset = 0;
    while (offset + frameSizeBytes <= opusFramesData.length) {
      final frame = opusFramesData.sublist(offset, offset + frameSizeBytes);
      try {
        final pcmSamples = _decoder.decode(input: Uint8List.fromList(frame));
        allPcmSamples.addAll(pcmSamples);
      } catch (e) {
        Logger.debug('[OpusFramesToWav] Failed to decode frame at offset $offset: $e');
      }
      offset += frameSizeBytes;
    }

    if (offset < opusFramesData.length) {
      final remainingFrame = opusFramesData.sublist(offset);
      try {
        final pcmSamples = _decoder.decode(input: Uint8List.fromList(remainingFrame));
        allPcmSamples.addAll(pcmSamples);
      } catch (e) {
        Logger.debug('[OpusFramesToWav] Failed to decode remaining frame: $e');
      }
    }

    return WavBytesUtil.getUInt8ListBytes(allPcmSamples, sampleRate);
  }

  @override
  Uint8List transcodeFrames(List<Uint8List> frames) {
    final List<int> allPcmSamples = [];
    for (final frame in frames) {
      try {
        final pcmSamples = _decoder.decode(input: frame);
        allPcmSamples.addAll(pcmSamples);
      } catch (e) {
        Logger.debug('[OpusFramesToWav] Failed to decode frame: $e');
      }
    }
    return WavBytesUtil.getUInt8ListBytes(allPcmSamples, sampleRate);
  }

  @override
  String get outputFormat => 'wav';

  @override
  String get mimeType => 'audio/wav';

  @override
  String get fileExtension => 'wav';
}

/// Decodes the LC3 frames of the Friend pendant to 16 bits PCM, on the phone.
///
/// LC3 frames depend on the ones before them, so one transcoder serves one stream, in order. A chunk holds one
/// frame or several whole ones (the pendant sends three to a packet). An empty chunk stands for a lost frame, and
/// a chunk cut short ends with one: both are concealed rather than dropped, which keeps the audio in time.
abstract class Lc3Transcoder implements IAudioTranscoder {
  final int sampleRate;
  final int frameDurationUs;
  final int frameBytes;
  final Lc3Decoder _decoder;

  Lc3Transcoder({this.sampleRate = 16000, this.frameDurationUs = 10000, this.frameBytes = 30})
      : _decoder = Lc3Decoder(sampleRate: sampleRate, frameDurationUs: frameDurationUs) {
    if (frameBytes < lc3MinFrameBytes || frameBytes > lc3MaxFrameBytes) {
      throw ArgumentError.value(
          frameBytes, 'frameBytes', 'LC3 frames hold $lc3MinFrameBytes to $lc3MaxFrameBytes bytes');
    }
  }

  /// Frames a chunk decodes to, counting the concealed one of an empty or cut short chunk.
  int framesIn(Uint8List chunk) => chunk.isEmpty ? 1 : (chunk.length + frameBytes - 1) ~/ frameBytes;

  /// Little-endian PCM of [chunks].
  Uint8List decodeToPcm(List<Uint8List> chunks) {
    final frames = chunks.fold<int>(0, (sum, chunk) => sum + framesIn(chunk));
    final bytesPerFrame = _decoder.frameSamples * 2;
    final pcm = ByteData(frames * bytesPerFrame);

    var offset = 0;
    void put(Uint8List? frame) {
      final samples = _decoder.decode(frame);
      for (var i = 0; i < samples.length; i++, offset += 2) {
        pcm.setInt16(offset, samples[i], Endian.little);
      }
    }

    for (final chunk in chunks) {
      if (chunk.isEmpty) put(null);
      for (var start = 0; start < chunk.length; start += frameBytes) {
        final end = start + frameBytes;
        put(end <= chunk.length ? Uint8List.sublistView(chunk, start, end) : null);
      }
    }

    return pcm.buffer.asUint8List();
  }
}

class Lc3ToWavTranscoder extends Lc3Transcoder {
  Lc3ToWavTranscoder({super.sampleRate, super.frameDurationUs, super.frameBytes});

  @override
  Uint8List transcode(Uint8List lc3Data) => transcodeFrames([lc3Data]);

  @override
  Uint8List transcodeFrames(List<Uint8List> frames) {
    return WavBytes.fromPcm(decodeToPcm(frames), sampleRate: sampleRate, numChannels: 1).asBytes();
  }

  @override
  String get outputFormat => 'wav';

  @override
  String get mimeType => 'audio/wav';

  @override
  String get fileExtension => 'wav';
}

/// LC3 to raw PCM bytes (no WAV header), for the streaming APIs that expect raw audio.
class Lc3ToRawPcmTranscoder extends Lc3Transcoder {
  Lc3ToRawPcmTranscoder({super.sampleRate, super.frameDurationUs, super.frameBytes});

  @override
  Uint8List transcode(Uint8List lc3Data) => decodeToPcm([lc3Data]);

  @override
  Uint8List transcodeFrames(List<Uint8List> frames) => decodeToPcm(frames);

  @override
  String get outputFormat => 'pcm';

  @override
  String get mimeType => 'audio/pcm';

  @override
  String get fileExtension => 'pcm';
}

/// Decodes one ADTS stream to a WAV file.
typedef AacDecoder = Future<Uint8List> Function(Uint8List adts);

/// Decodes the AAC of the Bee pendant to WAV with the platform's decoder (MediaCodec, AVFoundation).
///
/// The platform decodes asynchronously, so [transcode] and [transcodeFrames] refuse: a caller that can wait
/// uses [AudioFrameDecoding.decodeFrames]. Each chunk is one whole ADTS frame, as the pendant sends them; a
/// chunk that is not one is dropped, as the Opus transcoders drop a packet they cannot decode.
class AacToWavTranscoder implements IAudioTranscoder {
  final int sampleRate;
  final AacDecoder _decoder;

  AacToWavTranscoder({this.sampleRate = 16000, AacDecoder? decoder})
      : _decoder = decoder ??
            ((adts) => AudioDecoder.convertToWavBytes(adts, formatHint: 'aac', sampleRate: sampleRate, channels: 1));

  /// WAV of [frames], decoded as one stream.
  Future<Uint8List> decodeAdts(List<Uint8List> frames) async {
    final stream = BytesBuilder(copy: false);
    for (final frame in frames) {
      if (AdtsFrame.parse(frame) != null) stream.add(frame);
    }
    if (stream.isEmpty) throw const FormatException('No ADTS frame to decode');
    return _decoder(stream.takeBytes());
  }

  @override
  Uint8List transcode(Uint8List audioData) => throw UnsupportedError('AAC decodes on the platform: use decodeFrames');

  @override
  Uint8List transcodeFrames(List<Uint8List> frames) => transcode(Uint8List(0));

  @override
  String get outputFormat => 'wav';

  @override
  String get mimeType => 'audio/wav';

  @override
  String get fileExtension => 'wav';
}

class AudioTranscoderFactory {
  static IAudioTranscoder createToWav({required BleAudioCodec sourceCodec, required int sampleRate, int channels = 1}) {
    switch (sourceCodec) {
      case BleAudioCodec.pcm8:
        return PcmToWavTranscoder(sampleRate: 8000, channels: channels);
      case BleAudioCodec.pcm16:
        return PcmToWavTranscoder(sampleRate: sampleRate, channels: channels);
      case BleAudioCodec.opus:
      case BleAudioCodec.opusFS320:
        return OpusToWavTranscoder(sampleRate: sampleRate, channels: channels);
      case BleAudioCodec.lc3FS1030:
        return Lc3ToWavTranscoder(sampleRate: sampleRate);
      case BleAudioCodec.aac:
        return AacToWavTranscoder(sampleRate: sampleRate);
      default:
        return PcmToWavTranscoder(sampleRate: sampleRate, channels: channels);
    }
  }

  /// Creates transcoder that outputs raw PCM bytes (no WAV header)
  /// Used for streaming WebSocket APIs that expect raw audio
  static IAudioTranscoder createToRawPcm({
    required BleAudioCodec sourceCodec,
    required int sampleRate,
    int channels = 1,
  }) {
    switch (sourceCodec) {
      case BleAudioCodec.pcm8:
      case BleAudioCodec.pcm16:
        return RawPcmTranscoder(sampleRate: sampleRate, channels: channels);
      case BleAudioCodec.opus:
      case BleAudioCodec.opusFS320:
        return OpusToRawPcmTranscoder(sampleRate: sampleRate, channels: channels);
      case BleAudioCodec.lc3FS1030:
        return Lc3ToRawPcmTranscoder(sampleRate: sampleRate);
      default:
        return RawPcmTranscoder(sampleRate: sampleRate, channels: channels);
    }
  }
}

/// Decoding for a caller that can wait, which serves every codec: the platform decodes AAC, Dart the rest.
extension AudioFrameDecoding on IAudioTranscoder {
  Future<Uint8List> decodeFrames(List<Uint8List> frames) async {
    final transcoder = this;
    return transcoder is AacToWavTranscoder ? await transcoder.decodeAdts(frames) : transcodeFrames(frames);
  }
}

/// Source time, without decoding (which would mutate the Opus decoder).
/// Opus TOC duration follows RFC 6716 section 3.1; padding is not audio time.
extension AudioSourceClock on IAudioTranscoder {
  double sourceSeconds(Uint8List frame) {
    final transcoder = this;
    if (transcoder is PcmToWavTranscoder) {
      return frame.length / (transcoder.sampleRate * transcoder.channels * transcoder.bitsPerSample / 8);
    }
    if (transcoder is RawPcmTranscoder) return frame.length / (transcoder.sampleRate * transcoder.channels * 2);
    if (transcoder is OpusToWavTranscoder ||
        transcoder is OpusToRawPcmTranscoder ||
        transcoder is OpusFramesToWavTranscoder) {
      return opusPacketSeconds(frame);
    }
    if (transcoder is Lc3Transcoder) return transcoder.framesIn(frame) * transcoder.frameDurationUs / 1e6;
    if (transcoder is AacToWavTranscoder) return AdtsFrame.parse(frame)?.seconds ?? 0;
    // Pass-through WAV inputs include their own source clock.
    if (frame.length >= 44 && frame[0] == 82 && frame[8] == 87) {
      final bytes = ByteData.sublistView(frame);
      final bytesPerSecond = bytes.getUint32(28, Endian.little);
      if (bytesPerSecond > 0) return bytes.getUint32(40, Endian.little) / bytesPerSecond;
    }
    return 0; // Opaque formats have no duration contract.
  }
}

double opusPacketSeconds(Uint8List packet) {
  if (packet.isEmpty) return 0;
  final toc = packet[0];
  final frames = switch (toc & 3) {
    0 => 1,
    1 || 2 => 2,
    _ => packet.length > 1 ? packet[1] & 63 : 0,
  };
  final size = (toc >> 3) & 3;
  final milliseconds = toc & 128 != 0
      ? 2.5 * (1 << size)
      : toc & 96 == 96
          ? (toc & 8 != 0 ? 20.0 : 10.0)
          : (size == 3 ? 60.0 : 10.0 * (1 << size));
  final duration = frames * milliseconds / 1000;
  return duration <= 0.12 ? duration : 0;
}
