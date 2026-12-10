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

  /// Whether a pendant's live frames are held back from the speech socket for the background transcriber,
  /// as [keepLocal] asks. Only Omi hardware leaves that transcriber a copy on the phone ([phoneCopy]). On an
  /// on-device-first build the socket is the phone's own recognizer, so audio with no copy stays on it
  /// rather than being dropped.
  static bool holdsBack(bool keepLocal, bool phoneCopy) => keepLocal && (phoneCopy || !OnDeviceFirst.enabled);

  /// Whether the background transcriber may take a pending phone-only recording now.
  ///
  /// On an on-device-first build a recording made during a live session belongs to that session's
  /// speech route, which already transcribed it. The transcriber takes it only once the session
  /// judged it uncovered, or the session is over and [OnDeviceTuning.liveSessionGrace] has passed
  /// with no verdict. Overflow sends no audio to the live route, so nothing there is held back.
  static bool backgroundMayTranscribe(
    Wal wal, {
    required String? activeRecordingSessionId,
    required bool overflowActive,
    required int nowSeconds,
  }) {
    if (!OnDeviceFirst.enabled || overflowActive) return true;
    final session = wal.recordingSessionId;
    if (session == null || wal.keptForTranscriptRecovery) return true;
    if (session == activeRecordingSessionId) return false;
    return wal.timerStart + wal.seconds + OnDeviceTuning.liveSessionGrace.inSeconds <= nowSeconds;
  }
}
