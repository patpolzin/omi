import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/backend/schema/conversation.dart';
import 'package:omi/env/on_device_first.dart';
import 'package:omi/models/custom_stt_config.dart';
import 'package:omi/models/stt_provider.dart';
import 'package:omi/models/transcription_allowance.dart';
import 'package:omi/services/capture/local_stt_custody.dart';
import 'package:omi/services/capture/stt_mode_resolver.dart';
import 'package:omi/services/experiments/on_device_overflow_gate.dart';
import 'package:omi/services/freemium_transcription_service.dart';
import 'package:omi/services/on_device/on_device_engine.dart';
import 'package:omi/services/on_device/on_device_provenance.dart';
import 'package:omi/services/on_device/on_device_runner.dart';
import 'package:omi/services/on_device/on_device_settings.dart';
import 'package:omi/services/on_device/on_device_transcription_controller.dart';
import 'package:omi/services/on_device/on_device_tuning.dart';
import 'package:omi/services/wals/local_wal_sync.dart';
import 'package:omi/services/wals/wal.dart';
import 'package:omi/services/wals/wal_interfaces.dart';
import 'package:omi/utils/analytics/analytics_manager.dart';

import '../support/on_device_fakes.dart';
import '../support/refactor_flag_adapter.dart';

class _Listener implements IWalSyncListener {
  @override
  void onWalUpdated() {}
  @override
  void onWalSynced(Wal wal, {ServerConversation? conversation}) {}
}

const _customProvider = CustomSttConfig(
  provider: SttProvider.deepgramLive,
  apiKey: 'user-key',
  url: 'wss://api.deepgram.com/v1/listen',
);

CustomSttConfig _onDeviceConfig() => const CustomSttConfig(
      provider: SttProvider.onDeviceWhisper,
      language: 'en',
      identity: SttModeResolver.freemiumOnDeviceId,
      sendRawAudioToOmi: false,
    );

TranscriptionAllowanceSnapshot _allowance(String mode) =>
    TranscriptionAllowanceSnapshot(mode: mode, reason: 'plan', remainingSeconds: 3600);

/// A resolver on a build where the plan would otherwise pick [allowance].
SttModeResolver _resolver({
  bool onDeviceFirst = true,
  bool flag = false,
  TranscriptionAllowanceSnapshot? allowance,
  FreemiumReadiness readiness = FreemiumReadiness.ready,
  void Function()? onAllowanceRead,
  void Function()? onReadinessRead,
}) {
  return SttModeResolver(
    onDeviceFirstReader: () => onDeviceFirst,
    flagReader: () => flag,
    allowanceReader: () {
      onAllowanceRead?.call();
      return allowance;
    },
    readinessReader: ({String? language}) async {
      onReadinessRead?.call();
      return readiness;
    },
    onDeviceConfigBuilder: _onDeviceConfig,
  );
}

const _now = 1800000000;

Wal _phoneOnly({
  String? recordingSessionId,
  String? conversationId,
  bool kept = false,
  int endedSecondsAgo = 3600,
  String? filePath,
}) {
  return Wal(
    timerStart: _now - endedSecondsAgo - 30,
    codec: BleAudioCodec.pcm16,
    seconds: 30,
    status: WalStatus.miss,
    storage: WalStorage.disk,
    filePath: filePath,
    onDeviceOnly: true,
    capturedOnDeviceOnly: true,
    recordingSessionId: recordingSessionId,
    conversationId: conversationId,
    keptForTranscriptRecovery: kept,
  );
}

bool _mayTranscribe(Wal wal, {String? active}) =>
    LocalSttCustody.backgroundMayTranscribe(wal, activeRecordingSessionId: active, nowSeconds: _now);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('omi-on-device-first-');
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => directory.path);
    OnDeviceFirst.debugOverride = true;
  });

  tearDown(() async {
    OnDeviceFirst.debugOverride = false;
    await directory.delete(recursive: true);
  });

  test('the suite runs with the switch off unless a test turns it on', () {
    expect(OnDeviceFirst.enabled, isTrue);
    OnDeviceFirst.debugOverride = false;
    expect(OnDeviceFirst.enabled, isFalse);
  });

  group('live capture', () {
    Future<SttModeDecision> decide(SttModeResolver resolver, {CustomSttConfig? persisted}) => resolver.decide(
          persistedCustomStt: persisted ?? CustomSttConfig.defaultConfig,
          codec: BleAudioCodec.opus,
        );

    test('a plan that allows the managed service still transcribes on the phone', () async {
      final decision = await decide(_resolver(allowance: _allowance(TranscriptionAllowanceSnapshot.modeManaged)));

      expect(decision.path, SttResolvedPath.onDevice);
      expect(decision.reason, 'on_device_first');
      expect(decision.opensManagedOmiSocket, isFalse);
      expect(decision.allowanceOnDevice, isTrue);
      expect(decision.customSttConfig?.sendRawAudioToOmi, isFalse);
    });

    test('an engine that is not ready blocks capture instead of using the managed service', () async {
      final decision = await decide(_resolver(
        allowance: _allowance(TranscriptionAllowanceSnapshot.modeManaged),
        readiness: FreemiumReadiness.requiresSetup,
      ));

      expect(decision.path, SttResolvedPath.blocked);
      expect(decision.reason, 'on_device_not_ready');
      expect(decision.allowanceOnDevice, isTrue, reason: 'the recording stays on the phone while blocked');
    });

    test('a plan that blocks transcription does not block the phone', () async {
      final decision = await decide(_resolver(allowance: _allowance(TranscriptionAllowanceSnapshot.modeBlocked)));

      expect(decision.path, SttResolvedPath.onDevice);
    });

    test('the plan is not consulted and readiness always is', () async {
      var allowanceReads = 0;
      var readinessReads = 0;
      await decide(_resolver(
        allowance: _allowance(TranscriptionAllowanceSnapshot.modeManaged),
        onAllowanceRead: () => allowanceReads++,
        onReadinessRead: () => readinessReads++,
      ));

      expect(allowanceReads, 0);
      expect(readinessReads, 1);
    });

    test('a provider the user configured is still honored', () async {
      final decision = await decide(_resolver(), persisted: _customProvider);

      expect(decision.path, SttResolvedPath.honorCustom);
      expect(decision.customSttConfig, _customProvider);
    });

    test('with the switch off the plan decides as before', () async {
      final decision = await decide(_resolver(
        onDeviceFirst: false,
        flag: true,
        allowance: _allowance(TranscriptionAllowanceSnapshot.modeManaged),
      ));

      expect(decision.path, SttResolvedPath.managed);
    });
  });

  group('raw audio custody', () {
    test('live audio is never held back for the background transcriber', () async {
      final controller = OnDeviceTranscriptionController(model: FakeOnDeviceModel(), power: FakePhonePowerSource())
        ..updateEntitlement(atCap: true, paid: true);
      await controller.ensureLoaded();
      await controller.updateSettings(controller.settings.copyWith(saveLiveHours: true));

      expect(controller.settings.enabled, isTrue);
      expect(controller.shouldKeepAudioLocal, isFalse, reason: 'the live route is already the phone');
      expect(SharedPreferencesUtil().getBool('onDeviceOverflowActive'), isFalse,
          reason: 'the native writers must not record a second copy');
      expect(SharedPreferencesUtil().getBool('onDeviceOverflowConfigured'), isTrue,
          reason: 'the background worker still transcribes stored recordings');

      OnDeviceFirst.debugOverride = false;
      expect(controller.shouldKeepAudioLocal, isTrue, reason: 'unchanged with the switch off');
    });

    test('the managed speech service may receive raw audio only with the switch off', () {
      expect(LocalSttCustody.managedSpeechAllowed, isFalse);
      OnDeviceFirst.debugOverride = false;
      expect(LocalSttCustody.managedSpeechAllowed, isTrue);
    });

    Wal imported({bool phoneOnly = false, bool? captured}) => Wal(
          timerStart: _now - 600,
          codec: BleAudioCodec.opus,
          seconds: 30,
          status: WalStatus.miss,
          storage: WalStorage.disk,
          originalStorage: WalStorage.sdcard,
          filePath: 'imported.bin',
          onDeviceOnly: phoneOnly,
          capturedOnDeviceOnly: captured,
        );

    test('an imported recording is admitted phone-only and stays so across a reload', () {
      final wal = imported();
      LocalSttCustody.admitImported(wal);

      expect(wal.onDeviceOnly, isTrue);
      expect(wal.capturedOnDeviceOnly, isTrue);
      expect(isAutoUploadEligible(wal), isFalse);

      final restored = Wal.fromJson(wal.toJson());
      expect(restored.onDeviceOnly, isTrue, reason: 'the legacy repair must not return it to upload');
      expect(isAutoUploadEligible(restored), isFalse);
    });

    test('with the switch off an imported recording keeps the legacy repair', () {
      OnDeviceFirst.debugOverride = false;
      final wal = imported(phoneOnly: true);
      LocalSttCustody.admitImported(wal);

      expect(wal.onDeviceOnly, isFalse);
      expect(wal.capturedOnDeviceOnly, isNull);
    });

    test('every recording admitted from outside the live session is kept off the upload drains', () async {
      await File('${directory.path}/imported.bin').writeAsBytes(Uint8List(64));
      final sync = LocalWalSyncImpl(_Listener(), persistWals: (_) async {});
      sync.testWals = [];
      final wal = imported();

      await sync.addExternalWal(wal, admittedGeneration: sync.sessionGeneration);

      expect(wal.onDeviceOnly, isTrue);
      expect(isAutoUploadEligible(wal), isFalse);
    });
  });

  group('background transcriber', () {
    test('runs without the remote flag', () async {
      expect(await OnDeviceOverflowGate.read(readFlag: (_) async => false), isTrue);
      OnDeviceFirst.debugOverride = false;
      expect(await OnDeviceOverflowGate.read(readFlag: (_) async => false), isFalse);
    });

    test('is enabled by default and an explicit choice is kept', () async {
      final store = OnDeviceSettingsStore();
      expect(store.load().enabled, isTrue);

      await store.save(store.load().copyWith(enabled: false));
      expect(store.load().enabled, isFalse);
    });

    test('is disabled by default with the switch off', () {
      OnDeviceFirst.debugOverride = false;
      expect(OnDeviceSettingsStore().load().enabled, isFalse);
    });

    test('always owns a recording that no live session made', () {
      expect(_mayTranscribe(_phoneOnly(), active: 'rec-1'), isTrue);
    });

    test('leaves the active live session its own recordings', () {
      expect(_mayTranscribe(_phoneOnly(recordingSessionId: 'rec-1'), active: 'rec-1'), isFalse);
    });

    test('takes a recording the session judged uncovered', () {
      final wal = _phoneOnly(recordingSessionId: 'rec-1', conversationId: 'c1', kept: true, endedSecondsAgo: 5);
      expect(_mayTranscribe(wal, active: 'rec-1'), isTrue);
    });

    test('waits out the grace period after a session ends without a verdict', () {
      final grace = OnDeviceTuning.liveSessionGrace.inSeconds;
      final recent = _phoneOnly(recordingSessionId: 'rec-1', endedSecondsAgo: grace - 1);
      final old = _phoneOnly(recordingSessionId: 'rec-1', endedSecondsAgo: grace);

      expect(_mayTranscribe(recent, active: 'rec-2'), isFalse);
      expect(_mayTranscribe(recent), isFalse);
      expect(_mayTranscribe(old, active: 'rec-2'), isTrue);
      expect(_mayTranscribe(old), isTrue);
    });

    test('with the switch off owns every pending recording as before', () {
      OnDeviceFirst.debugOverride = false;
      final wal = _phoneOnly(recordingSessionId: 'rec-1', endedSecondsAgo: 5);
      expect(_mayTranscribe(wal, active: 'rec-1'), isTrue);
    });

    test('transcribes an imported recording and not the live session one', () async {
      Future<void> audio(String name) async {
        final builder = BytesBuilder();
        for (var i = 0; i < 100; i++) {
          builder.add((ByteData(4)..setUint32(0, 320, Endian.little)).buffer.asUint8List());
          builder.add(Uint8List(320));
        }
        await File('${directory.path}/$name').writeAsBytes(builder.takeBytes());
      }

      await audio('imported.bin');
      await audio('live.bin');
      final imported = _phoneOnly(filePath: 'imported.bin');
      final live = _phoneOnly(recordingSessionId: 'rec-1', filePath: 'live.bin', endedSecondsAgo: 7200);
      final sync = LocalWalSyncImpl(_Listener(),
          persistWals: (_) async {}, now: () => DateTime.fromMillisecondsSinceEpoch(_now * 1000));
      sync.testWals = [imported, live];
      sync.setActiveRecordingSessionId('rec-1');
      final controller = OnDeviceTranscriptionController(model: FakeOnDeviceModel(), power: FakePhonePowerSource());
      controller.debugActivate(settings: const OnDeviceSettings(enabled: true, keepEverythingOnDevice: true));
      final rows = <ServerConversation>[];
      final runner = OnDeviceRunner(
          sync: sync,
          controller: controller,
          publish: rows.add,
          transcribeChunk: (bytes, language) async => const OnDeviceBatchResult(
              engine: 'synthetic', text: 'Spoken words.', words: [OnDeviceWord('Spoken words.', 0, 1)]));

      await runner.run(transcribeNow: true);

      expect(rows.map((row) => row.id), ['ondevice-${imported.id}']);
      expect(runner.pendingSeconds, imported.seconds, reason: 'the live recording is not queued work');
      expect(OnDeviceProvenance.fromConversation(rows.single)?.reason, OnDeviceReason.savingLiveHours);

      sync.setActiveRecordingSessionId(null);
      await runner.run(transcribeNow: true);

      expect(rows.map((row) => row.id), ['ondevice-${imported.id}', 'ondevice-${live.id}']);
      runner.dispose();
      controller.dispose();
    });
  });

  group('session verdict', () {
    tearDown(AnalyticsManager.resetForTesting);

    Future<(Wal, Wal)> judge({required bool receipts}) async {
      await setRefactorFlags({'custody_capture_committed_release': receipts});
      final sync = LocalWalSyncImpl(_Listener(), persistWals: (_) async {});
      final covered = _phoneOnly(recordingSessionId: 'rec-1', conversationId: 'c1');
      final missed = _phoneOnly(recordingSessionId: 'rec-1', conversationId: 'c1', endedSecondsAgo: 600);
      sync.testWals = [covered, missed];
      await sync.confirmSessionTranscription(covered.timerStart, 'c1',
          transcriptSpans: [(covered.timerStart, covered.timerStart + covered.seconds)]);
      return (covered, missed);
    }

    for (final receipts in [false, true]) {
      test('a recording the phone transcribed live is judged by its transcript (server receipts: $receipts)', () async {
        final (covered, missed) = await judge(receipts: receipts);

        expect(covered.status, WalStatus.synced, reason: 'no receipt can cover audio that never left the phone');
        expect(missed.status, WalStatus.miss);
        expect(missed.keptForTranscriptRecovery, isTrue, reason: 'the background transcriber takes it');
      });
    }

    test('with the switch off and receipts in use a phone-only recording is left to the background transcriber',
        () async {
      OnDeviceFirst.debugOverride = false;
      final (covered, missed) = await judge(receipts: true);

      expect(covered.status, WalStatus.miss);
      expect(covered.keptForTranscriptRecovery, isFalse);
      expect(missed.keptForTranscriptRecovery, isFalse);
    });
  });
}
