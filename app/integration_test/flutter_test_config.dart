import 'dart:async';

import 'package:omi/env/on_device_first.dart';

/// The suite describes the app with on-device-first off. A test of the switch turns it on for
/// itself and restores `false`.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  OnDeviceFirst.debugOverride = false;
  await testMain();
}
