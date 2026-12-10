import 'package:omi/env/on_device_first.dart';
import 'package:omi/services/on_device/on_device_tuning.dart';
import 'package:omi/services/wals/wal.dart';

/// Where audio may go when speech is transcribed on the phone.
abstract final class LocalSttCustody {
  static bool selectedLocalRoute = false;
  static bool get keepsPhoneAudio => selectedLocalRoute;

  /// Whether Omi's own speech service may receive raw audio when the user configured no provider.
  static bool get managedSpeechAllowed => !OnDeviceFirst.enabled;

  /// Admits a recording that came from outside the live session: pendant storage or a native
  /// batch file. On an on-device-first build it stays on the phone for the background transcriber.
  static void admitImported(Wal wal) {
    if (!OnDeviceFirst.enabled) return wal.repairLegacyImportedCustody();
    wal.onDeviceOnly = true;
    wal.capturedOnDeviceOnly = true;
  }

  /// Whether the saved transcript alone judges [wal] when its live session ends. A phone-only recording
  /// never reaches the server, so no server receipt can cover it. On an on-device-first build the live
  /// route transcribed it, and without a verdict the background transcriber would transcribe it again.
  static bool judgedByTranscript(Wal wal) => wal.onDeviceOnly && OnDeviceFirst.enabled;

  /// Whether the background transcriber may take a pending phone-only recording now.
  ///
  /// On an on-device-first build a recording made during a live session belongs to that session's
  /// speech route, which already transcribed it. The transcriber takes it only once the session
  /// judged it uncovered, or the session is over and [OnDeviceTuning.liveSessionGrace] has passed
  /// with no verdict.
  static bool backgroundMayTranscribe(Wal wal, {required String? activeRecordingSessionId, required int nowSeconds}) {
    if (!OnDeviceFirst.enabled) return true;
    final session = wal.recordingSessionId;
    if (session == null || wal.keptForTranscriptRecovery) return true;
    if (session == activeRecordingSessionId) return false;
    return wal.timerStart + wal.seconds + OnDeviceTuning.liveSessionGrace.inSeconds <= nowSeconds;
  }
}
