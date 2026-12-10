import 'package:flutter/foundation.dart';

/// Build switch: speech is transcribed on this phone and raw audio never goes to Omi's speech
/// service. On unless the build passes `--dart-define=OMI_ON_DEVICE_FIRST=false`.
///
/// A speech provider the user configured themselves is still honored.
abstract final class OnDeviceFirst {
  static const _define = bool.fromEnvironment('OMI_ON_DEVICE_FIRST', defaultValue: true);

  @visibleForTesting
  static bool? debugOverride;

  static bool get enabled => debugOverride ?? _define;
}
