import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/backend/schema/conversation.dart';
import 'package:omi/models/custom_stt_config.dart';
import 'package:omi/models/stt_provider.dart';
import 'package:omi/services/on_device/on_device_engine.dart';
import 'package:omi/services/on_device/on_device_runner.dart';
import 'package:omi/services/on_device/on_device_settings.dart';
import 'package:omi/services/on_device/on_device_transcription_controller.dart';
import 'package:omi/services/sockets/pure_socket.dart';
import 'package:omi/services/sockets/transcription_service.dart';
import 'package:omi/services/wals/local_wal_sync.dart';
import 'package:omi/services/wals/wal.dart';
import 'package:omi/services/wals/wal_interfaces.dart';
import 'package:omi/utils/audio/aac/adts.dart';
import 'package:omi/utils/audio/wav_bytes.dart';

import '../../support/on_device_fakes.dart';

/// One ADTS frame: a 7-byte header (no CRC) and [payload] bytes of zeros.
Uint8List adtsFrame({int sampleRateIndex = 8, int payload = 100, int blocks = 0}) {
  final length = 7 + payload;
  final frame = Uint8List(length);
  frame[0] = 0xFF;
  frame[1] = 0xF1;
  frame[2] = (1 << 6) | (sampleRateIndex << 2);
  frame[3] = (1 << 6) | (length >> 11);
  frame[4] = (length >> 3) & 0xFF;
  frame[5] = ((length & 7) << 5) | 0x1F;
  frame[6] = 0xFC | blocks;
  return frame;
}

Uint8List wavOf(double seconds) {
  final samples = (seconds * 16000).round();
  return Uint8List.fromList(WavBytesUtil.getWavHeader(samples * 2, 16000) + Uint8List(samples * 2));
}

class _Listener implements IWalSyncListener {
  @override
  void onWalUpdated() {}
  @override
  void onWalSynced(Wal wal, {ServerConversation? conversation}) {}
}

class _SocketListener implements IPureSocketListener {
  final errors = <Object>[];
  @override
  void onConnected() {}
  @override
  void onClosed([int? code]) {}
  @override
  void onError(Object err, StackTrace trace) => errors.add(err);
  @override
  void onMessage(dynamic message) {}
}

class _RecordingProvider implements ISttProvider {
  final received = <Uint8List>[];
  @override
  Future<SttTranscriptionResult?> transcribe(Uint8List audioData, {double audioOffsetSeconds = 0}) async {
    received.add(audioData);
    return null;
  }

  @override
  void dispose() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ADTS header', () {
    test('reads the sample rate, length and duration of a frame', () {
      final frame = AdtsFrame.parse(adtsFrame(payload: 93))!;

      expect(frame.sampleRate, 16000);
      expect(frame.length, 100);
      expect(frame.samples, 1024);
      expect(frame.seconds, closeTo(0.064, 1e-9));
    });

    test('counts every raw data block in the frame', () {
      expect(AdtsFrame.parse(adtsFrame(sampleRateIndex: 3, blocks: 1))!.samples, 2048);
      expect(AdtsFrame.parse(adtsFrame(sampleRateIndex: 3))!.sampleRate, 48000);
    });

    test('rejects bytes that are not one whole frame', () {
      final good = adtsFrame();
      expect(AdtsFrame.parse(Uint8List(0)), isNull);
      expect(AdtsFrame.parse(good.sublist(0, 6)), isNull, reason: 'shorter than a header');
      expect(AdtsFrame.parse(Uint8List.fromList(good)..[0] = 0x00), isNull, reason: 'no sync word');
      expect(AdtsFrame.parse(adtsFrame(sampleRateIndex: 13)), isNull, reason: 'reserved sample rate');
      expect(AdtsFrame.parse(good.sublist(0, good.length - 1)), isNull, reason: 'header promises more bytes');
      expect(AdtsFrame.parse(Uint8List.fromList([...good, 0])), isNull, reason: 'trailing bytes');
    });
  });

  group('AAC transcoder', () {
    test('hands the platform decoder one ADTS stream and returns its WAV', () async {
      final streams = <Uint8List>[];
      final wav = wavOf(0.128);
      final transcoder = AacToWavTranscoder(decoder: (adts) async {
        streams.add(adts);
        return wav;
      });
      final first = adtsFrame(payload: 10);
      final second = adtsFrame(payload: 20);

      final out = await transcoder.decodeFrames([first, second]);

      expect(out, same(wav));
      expect(streams.single, [...first, ...second]);
    });

    test('drops a chunk that is not an ADTS frame and decodes the rest', () async {
      final streams = <Uint8List>[];
      final transcoder = AacToWavTranscoder(decoder: (adts) async {
        streams.add(adts);
        return wavOf(0.064);
      });
      final frame = adtsFrame();

      await transcoder.decodeFrames([Uint8List(40), frame, frame.sublist(0, 30)]);

      expect(streams.single, frame);
    });

    test('refuses a buffer with no ADTS frame before the platform sees it', () async {
      var calls = 0;
      final transcoder = AacToWavTranscoder(decoder: (adts) async {
        calls++;
        return wavOf(0);
      });

      await expectLater(transcoder.decodeFrames([Uint8List(40)]), throwsFormatException);
      expect(calls, 0);
    });

    test('cannot decode synchronously', () {
      final transcoder = AacToWavTranscoder(decoder: (adts) async => wavOf(0));
      expect(() => transcoder.transcodeFrames([adtsFrame()]), throwsUnsupportedError);
      expect(() => transcoder.transcode(adtsFrame()), throwsUnsupportedError);
    });

    test('reports source time from the frame header', () {
      final transcoder = AacToWavTranscoder(decoder: (adts) async => wavOf(0));
      expect(transcoder.sourceSeconds(adtsFrame()), closeTo(0.064, 1e-9));
      expect(transcoder.sourceSeconds(Uint8List(12)), 0);
    });

    test('asks the platform for 16 kHz mono WAV', () async {
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      MethodCall? seen;
      messenger.setMockMethodCallHandler(const MethodChannel('audio_decoder'), (call) async {
        seen = call;
        return wavOf(0.064);
      });
      addTearDown(() => messenger.setMockMethodCallHandler(const MethodChannel('audio_decoder'), null));
      final frame = adtsFrame();

      final out = await AacToWavTranscoder().decodeFrames([frame]);

      expect(out, wavOf(0.064));
      expect(seen!.method, 'convertToWavBytes');
      final args = seen!.arguments as Map;
      expect(args['inputData'], frame);
      expect(args['formatHint'], 'aac');
      expect(args['sampleRate'], 16000);
      expect(args['channels'], 1);
    });

    test('a decoder written for synchronous codecs still answers decodeFrames', () async {
      final pcm = Uint8List.fromList(List.filled(320, 1));
      final transcoder = PcmToWavTranscoder(sampleRate: 16000);
      expect(await transcoder.decodeFrames([pcm]), transcoder.transcodeFrames([pcm]));
    });

    test('the factory decodes Bee audio with it', () {
      expect(AudioTranscoderFactory.createToWav(sourceCodec: BleAudioCodec.aac, sampleRate: 16000),
          isA<AacToWavTranscoder>());
    });
  });

  group('codec admission for on-phone and custom speech', () {
    const live = CustomSttConfig(
        provider: SttProvider.deepgramLive, apiKey: 'user-key', url: 'wss://api.deepgram.com/v1/listen');
    const buffered = CustomSttConfig(provider: SttProvider.onDeviceWhisper, language: 'en', sendRawAudioToOmi: false);

    test('Friend pendant audio is decodable on every route', () {
      expect(TranscriptSocketServiceFactory.isCodecSupportedForCustomStt(BleAudioCodec.lc3FS1030), isTrue);
      expect(TranscriptSocketServiceFactory.isCodecSupportedForCustomStt(BleAudioCodec.lc3FS1030, live: true), isTrue);
    });

    test('Bee audio is decodable only where the decode can be awaited', () {
      expect(buffered.isLive, isFalse);
      expect(live.isLive, isTrue);
      expect(TranscriptSocketServiceFactory.isCodecSupportedForCustomStt(BleAudioCodec.aac), isTrue);
      expect(TranscriptSocketServiceFactory.isCodecSupportedForCustomStt(BleAudioCodec.aac, live: buffered.isLive),
          isTrue);
      expect(
          TranscriptSocketServiceFactory.isCodecSupportedForCustomStt(BleAudioCodec.aac, live: live.isLive), isFalse);
    });

    test('a codec with no phone decoder is still refused', () {
      expect(TranscriptSocketServiceFactory.isCodecSupportedForCustomStt(BleAudioCodec.mulaw16), isFalse);
      expect(
          TranscriptSocketServiceFactory.shouldBlockUnsupportedCodecFallback(BleAudioCodec.mulaw16, null,
              allowanceOnDevice: true),
          isTrue);
    });

    test('the on-phone route no longer blocks Bee or Friend audio', () {
      for (final codec in [BleAudioCodec.aac, BleAudioCodec.lc3FS1030]) {
        expect(TranscriptSocketServiceFactory.shouldBlockUnsupportedCodecFallback(codec, null, allowanceOnDevice: true),
            isFalse,
            reason: '$codec');
      }
      expect(TranscriptSocketServiceFactory.shouldBlockUnsupportedCodecFallback(BleAudioCodec.aac, live), isFalse,
          reason: 'a live provider that forwards raw audio falls back to Omi as before');
    });
  });

  group('routes that decode AAC', () {
    late Directory directory;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('omi-aac-');
      SharedPreferences.setMockInitialValues({});
      await SharedPreferencesUtil.init();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'), (_) async => directory.path);
    });

    tearDown(() => directory.delete(recursive: true));

    test('the buffered speech socket awaits the platform decode', () async {
      final wav = wavOf(0.128);
      final provider = _RecordingProvider();
      final socket = PurePollingSocket(
          config: AudioPollingConfig(minBufferSizeBytes: 1, transcoder: AacToWavTranscoder(decoder: (_) async => wav)),
          sttProvider: provider);
      final listener = _SocketListener();
      socket.setListener(listener);
      await socket.connect();

      socket.send(adtsFrame());
      socket.send(adtsFrame());
      await socket.flushNow();

      expect(listener.errors, isEmpty);
      expect(provider.received.single, same(wav));
      await socket.stop();
    });

    test('the background transcriber cuts Bee recordings by audio time, not frame count', () async {
      // 16 kHz ADTS frames last 64 ms: 1000 of them are 64 s, so three windows of at most 30 s.
      final builder = BytesBuilder();
      final frame = adtsFrame();
      for (var i = 0; i < 1000; i++) {
        builder.add((ByteData(4)..setUint32(0, frame.length, Endian.little)).buffer.asUint8List());
        builder.add(frame);
      }
      await File('${directory.path}/bee.bin').writeAsBytes(builder.takeBytes());
      final decodedFrames = <int>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('audio_decoder'), (call) async {
        final input = (call.arguments as Map)['inputData'] as Uint8List;
        decodedFrames.add(input.length ~/ frame.length);
        return wavOf(input.length ~/ frame.length * 0.064);
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('audio_decoder'), null));
      final wal = Wal(
          timerStart: 1700000000,
          codec: BleAudioCodec.aac,
          seconds: 64,
          status: WalStatus.miss,
          storage: WalStorage.disk,
          filePath: 'bee.bin',
          onDeviceOnly: true);
      final sync = LocalWalSyncImpl(_Listener(), persistWals: (_) async {});
      sync.testWals = [wal];
      final controller = OnDeviceTranscriptionController(model: FakeOnDeviceModel(), power: FakePhonePowerSource());
      controller.debugActivate(settings: const OnDeviceSettings(enabled: true, keepEverythingOnDevice: true));
      final rows = <ServerConversation>[];
      final runner = OnDeviceRunner(
          sync: sync,
          controller: controller,
          publish: rows.add,
          transcribeChunk: (bytes, language) async {
            final duration = (bytes.length - 44) / 32000;
            return OnDeviceBatchResult(
                engine: 'synthetic', text: 'Words.', words: [OnDeviceWord('Words.', 0, duration)]);
          });

      await runner.run(transcribeNow: true);

      expect(runner.lastError, isNull);
      expect(decodedFrames, [468, 468, 64]);
      expect(rows.single.transcriptSegments.map((s) => s.start), [0, closeTo(29.952, 1e-6), closeTo(59.904, 1e-6)]);
      runner.dispose();
      controller.dispose();
    });
  });
}
