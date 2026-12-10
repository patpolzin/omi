import 'dart:typed_data';

/// The header of one ADTS frame, the framing the Bee pendant sends AAC in (ISO/IEC 13818-7, section 6.2).
///
/// Only the fields a clock needs are read; the audio itself is decoded by the platform.
class AdtsFrame {
  const AdtsFrame._(this.sampleRate, this.samples, this.length);

  static const _sampleRates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350];

  /// Samples per second of the encoded audio.
  final int sampleRate;

  /// Samples the frame decodes to: 1024 for each raw data block.
  final int samples;

  /// Bytes in the frame, header included.
  final int length;

  double get seconds => samples / sampleRate;

  /// The frame length the header at the start of [bytes] states, or null when no header starts there:
  /// the sync word, the layer bits and the sampling index must hold, and no frame is shorter than its
  /// own header.
  static int? frameLength(List<int> bytes) {
    if (bytes.length < 7 || bytes[0] != 0xFF || bytes[1] & 0xF6 != 0xF0) return null;
    if ((bytes[2] >> 2) & 0x0F >= _sampleRates.length) return null;
    final length = ((bytes[3] & 0x03) << 11) | (bytes[4] << 3) | (bytes[5] >> 5);
    return length < 7 ? null : length;
  }

  /// The header of [bytes], or null unless they are exactly one frame.
  static AdtsFrame? parse(Uint8List bytes) {
    if (frameLength(bytes) != bytes.length) return null;
    return AdtsFrame._(_sampleRates[(bytes[2] >> 2) & 0x0F], 1024 * ((bytes[6] & 0x03) + 1), bytes.length);
  }
}
