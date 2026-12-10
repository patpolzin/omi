import 'package:flutter/foundation.dart';

/// Build switch: the app sells nothing. No paywall, trial offer, plans sheet or upgrade prompt
/// is ever shown, whatever the backend says. On unless the build passes
/// `--dart-define=OMI_NO_PAYWALL=false`.
abstract final class NoPaywall {
  static const _define = bool.fromEnvironment('OMI_NO_PAYWALL', defaultValue: true);

  @visibleForTesting
  static bool? debugOverride;

  static bool get enabled => debugOverride ?? _define;
}
