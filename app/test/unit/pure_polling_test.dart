import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fake_async/fake_async.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/models/stt_result.dart';
import 'package:omi/services/sockets/pure_polling.dart';
import 'package:omi/services/sockets/pure_socket.dart';
import 'package:omi/utils/audio/audio_transcoder.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
  });

  test('a failed transcribe keeps the audio buffered and does not tear the socket down', () async {
    final provider = _FakeSttProvider();
    provider.enqueueError(Exception('connection refused'));
    provider.enqueueSuccess(SttTranscriptionResult(segments: [SttSegment(text: 'hi', start: 0, end: 1)]));

    final socket = PurePollingSocket(config: const AudioPollingConfig(minBufferSizeBytes: 1), sttProvider: provider);
    final listener = _FakeListener();
    socket.setListener(listener);

    expect(await socket.connect(), isTrue);

    socket.send(Uint8List.fromList([1, 2, 3]));
    await socket.flushNow();

    // The failed attempt must not be reported as a fatal socket error/close —
    // that used to tear down the whole composite (including the healthy
    // secondary/raw-audio socket) on every transient STT hiccup.
    expect(listener.errors, isEmpty);
    expect(listener.closes, isEmpty);
    expect(socket.status, PureSocketStatus.connected);
    expect(socket.isBuffering, isTrue);
    expect(socket.bufferingSince, isNotNull);

    // More audio arrives while still "offline".
    socket.send(Uint8List.fromList([4, 5, 6]));
    await socket.flushNow();

    // The retry call must have seen both the requeued and the newly
    // captured audio — nothing was dropped while offline.
    expect(provider.receivedCalls.last, [1, 2, 3, 4, 5, 6]);
    expect(listener.messages, hasLength(1));
    expect(socket.isBuffering, isFalse);
    expect(socket.bufferingSince, isNull);
  });

  test('a slow provider stays single-flight beyond the former polling timeout', () {
    fakeAsync((async) {
      final provider = _HangingSttProvider();
      final socket = PurePollingSocket(
        config: const AudioPollingConfig(minBufferSizeBytes: 1),
        sttProvider: provider,
      );
      final listener = _FakeListener();
      socket.setListener(listener);
      socket.connect();
      async.flushMicrotasks();
      socket.send(Uint8List.fromList([1, 2, 3]));
      socket.flushNow();
      async.elapse(const Duration(seconds: 65));
      expect(provider.calls, 1, reason: 'timer ticks cannot overlap an active provider operation');
      socket.send(Uint8List.fromList([4]));
      // A provider deadline reports failure only after it has stopped its work.
      provider.pending.completeError(TimeoutException('native work cancelled'));
      async.flushMicrotasks();
      expect(socket.isBuffering, isTrue);
      expect(socket.bufferedBytes, 4);
      provider.hang = false;
      socket.flushNow();
      async.flushMicrotasks();
      expect(provider.calls, 2);
      expect(provider.lastAudio, [1, 2, 3, 4]);
      expect(listener.messages, hasLength(1));
      expect(socket.isBuffering, isFalse);
      socket.stop();
      async.flushMicrotasks();
    });
  });

  test('a late provider result cannot publish into a stopped socket', () {
    fakeAsync((async) {
      final provider = _HangingSttProvider();
      final socket = PurePollingSocket(config: const AudioPollingConfig(minBufferSizeBytes: 1), sttProvider: provider);
      final listener = _FakeListener();
      socket.setListener(listener);
      socket.connect();
      async.flushMicrotasks();
      socket.send(Uint8List.fromList([1]));
      socket.flushNow();
      socket.stop();
      async.flushMicrotasks();
      provider.pending.complete(SttTranscriptionResult(segments: [SttSegment(text: 'late', start: 0, end: 1)]));
      async.flushMicrotasks();
      expect(listener.messages, isEmpty);
      expect(socket.bufferedBytes, 0);
      expect(socket.audioOffset, 0);
    });
  });

  test('keeps retrying on every subsequent flush while the endpoint stays down', () async {
    final provider = _FakeSttProvider()..alwaysThrow(Exception('still down'));

    final socket = PurePollingSocket(config: const AudioPollingConfig(minBufferSizeBytes: 1), sttProvider: provider);
    socket.setListener(_FakeListener());
    await socket.connect();

    socket.send(Uint8List.fromList([1]));
    await socket.flushNow();
    socket.send(Uint8List.fromList([2]));
    await socket.flushNow();
    socket.send(Uint8List.fromList([3]));
    await socket.flushNow();

    expect(provider.receivedCalls, [
      [1],
      [1, 2],
      [1, 2, 3],
    ]);
    expect(socket.bufferedBytes, 3);
  });

  test('trims the oldest buffered audio once past the configured cap', () async {
    final provider = _FakeSttProvider()..alwaysThrow(Exception('still down'));

    final socket = PurePollingSocket(
      config: const AudioPollingConfig(minBufferSizeBytes: 1, maxBufferBytes: 5),
      sttProvider: provider,
    );
    socket.setListener(_FakeListener());
    await socket.connect();

    for (final byte in [1, 2, 3, 4, 5, 6, 7]) {
      socket.send(Uint8List.fromList([byte]));
      await socket.flushNow();
    }

    expect(socket.bufferedBytes, lessThanOrEqualTo(5));
    // Newest audio survives; oldest was dropped.
    expect(provider.receivedCalls.last.last, 7);
  });

  group('the audio left when a session ends', () {
    // One second of 16 kHz PCM is 32000 bytes; the flush size here is far above what the tests send.
    PurePollingSocket socketFor(_FakeSttProvider provider, _FakeListener listener) {
      final socket = PurePollingSocket(
          config: AudioPollingConfig(minBufferSizeBytes: 320000, transcoder: PcmToWavTranscoder()),
          sttProvider: provider);
      return socket..setListener(listener);
    }

    test('is transcribed on disconnect although it is below the flush size', () async {
      final provider = _FakeSttProvider()
        ..enqueueSuccess(SttTranscriptionResult(segments: [SttSegment(text: 'last words', start: 0, end: 1.5)]));
      final listener = _FakeListener();
      final socket = socketFor(provider, listener);
      await socket.connect();

      socket.send(Uint8List(48000));
      await socket.flushNow();
      expect(provider.receivedCalls, isEmpty, reason: 'a timer tick still waits for a full buffer');

      await socket.disconnect();

      expect(provider.receivedCalls, hasLength(1));
      expect(listener.messages, hasLength(1));
    });

    test('is dropped when it is shorter than a second', () async {
      final provider = _FakeSttProvider();
      final socket = socketFor(provider, _FakeListener());
      await socket.connect();

      socket.send(Uint8List(8000));
      await socket.disconnect();

      expect(provider.receivedCalls, isEmpty);
    });
  });

  group('a buffer that cannot be decoded', () {
    test('is skipped, the clock moves past it and the socket stays up', () async {
      final provider = _FakeSttProvider()
        ..enqueueSuccess(SttTranscriptionResult(segments: [SttSegment(text: 'after', start: 2, end: 3)]));
      final listener = _FakeListener();
      final socket = PurePollingSocket(
          config: AudioPollingConfig(minBufferSizeBytes: 1, transcoder: _FlakyPcmTranscoder(failures: 1)),
          sttProvider: provider)
        ..setListener(listener);
      await socket.connect();

      socket.send(Uint8List(64000));
      await socket.flushNow();

      expect(listener.errors, isEmpty, reason: 'one bad buffer must not tear the session down');
      expect(socket.status, PureSocketStatus.connected);
      expect(socket.bufferedBytes, 0);
      expect(socket.audioOffset, 2, reason: 'later segments keep their place in the session');

      socket.send(Uint8List(32000));
      await socket.flushNow();

      expect(provider.receivedCalls, hasLength(1));
      expect(listener.messages, hasLength(1));
    });

    test('is reported once the decoder keeps failing', () async {
      final listener = _FakeListener();
      final socket = PurePollingSocket(
          config: AudioPollingConfig(minBufferSizeBytes: 1, transcoder: _FlakyPcmTranscoder(failures: 99)),
          sttProvider: _FakeSttProvider())
        ..setListener(listener);
      await socket.connect();

      for (var attempt = 0; attempt < PurePollingSocket.maxDecodeFailures; attempt++) {
        expect(listener.errors, isEmpty);
        socket.send(Uint8List(32000));
        await socket.flushNow();
      }

      expect(listener.errors, hasLength(1));
    });
  });
}

/// PCM whose first [failures] buffers cannot be decoded.
class _FlakyPcmTranscoder extends PcmToWavTranscoder {
  _FlakyPcmTranscoder({required this.failures});
  int failures;

  @override
  Uint8List transcodeFrames(List<Uint8List> frames) {
    if (failures-- > 0) throw const FormatException('bad frame');
    return super.transcodeFrames(frames);
  }
}

/// Never completes while [hang] is true; answers with a fixed segment once it is false.
class _HangingSttProvider implements ISttProvider {
  final pending = Completer<SttTranscriptionResult?>();
  bool hang = true;
  int calls = 0;
  List<int>? lastAudio;

  @override
  Future<SttTranscriptionResult?> transcribe(Uint8List audioData, {double audioOffsetSeconds = 0}) {
    calls++;
    lastAudio = audioData.toList();
    if (hang) return pending.future;
    return Future.value(SttTranscriptionResult(segments: [SttSegment(text: 'hi', start: 0, end: 1)]));
  }

  @override
  void dispose() {}
}

class _FakeSttProvider implements ISttProvider {
  final List<List<int>> receivedCalls = [];
  final _behaviors = <Future<SttTranscriptionResult?> Function()>[];
  Future<SttTranscriptionResult?> Function()? _default;

  void enqueueError(Object error) => _behaviors.add(() => Future<SttTranscriptionResult?>.error(error));
  void enqueueSuccess(SttTranscriptionResult result) => _behaviors.add(() async => result);
  void alwaysThrow(Object error) => _default = () => Future<SttTranscriptionResult?>.error(error);

  @override
  Future<SttTranscriptionResult?> transcribe(Uint8List audioData, {double audioOffsetSeconds = 0}) {
    receivedCalls.add(audioData.toList());
    final behavior = _behaviors.isNotEmpty ? _behaviors.removeAt(0) : (_default ?? () async => null);
    return behavior();
  }

  @override
  void dispose() {}
}

class _FakeListener implements IPureSocketListener {
  final List<Object> errors = [];
  final List<int?> closes = [];
  final List<dynamic> messages = [];
  int connects = 0;

  @override
  void onConnected() => connects++;

  @override
  void onMessage(dynamic message) => messages.add(message);

  @override
  void onClosed([int? closeCode]) => closes.add(closeCode);

  @override
  void onError(Object err, StackTrace trace) => errors.add(err);
}
