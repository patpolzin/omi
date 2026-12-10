import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/env/on_device_first.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/models/subscription.dart';
import 'package:omi/pages/held_audio/held_audio_views.dart';
import 'package:omi/pages/on_device/on_device_settings_page.dart';
import 'package:omi/services/on_device/on_device_model.dart';
import 'package:omi/services/on_device/on_device_settings.dart';
import 'package:omi/services/on_device/on_device_transcription_controller.dart';

import '../support/on_device_fakes.dart';

final _l10n = lookupAppLocalizations(const Locale('en'));

OnDeviceTranscriptionController _phone() => OnDeviceTranscriptionController(
      model: FakeOnDeviceModel(const OnDeviceModelStatus(phase: OnDeviceModelPhase.installed)),
      power: FakePhonePowerSource(),
      manageNativeCustody: false,
    )..debugActivate(settings: const OnDeviceSettings(enabled: true));

Future<void> _pump(WidgetTester tester, Widget home) async {
  tester.view.physicalSize = const Size(1179, 2556);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: home,
  ));
  await tester.pump();
}

Widget _settings() => OnDeviceSettingsView(
      controller: _phone(),
      usage: null,
      plansSheetAvailable: false,
      showSaveUsage: true,
      pendingSeconds: 0,
      pendingBytes: 0,
      onGetMoreUsage: () {},
    );

Widget _entry() => Scaffold(body: OnDeviceSettingsEntry(controller: _phone()));

Widget _heldUsage() => Scaffold(
      body: SingleChildScrollView(
        child: HeldAudioUsageSection(
          controller: _phone(),
          gate: true,
          summary: const HeldAudioSummary(state: 'paused', seconds: 120, resetAt: 0, retainLive: false),
          paid: true,
          onUpgrade: () {},
        ),
      ),
    );

/// On an on-device-first build live speech is already transcribed on the phone, so the choices and
/// copy about moving it there once a cloud allowance runs out describe nothing.
void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    OnDeviceFirst.debugOverride = true;
    addTearDown(() => OnDeviceFirst.debugOverride = false);
  });

  testWidgets('the settings page offers no choice to move live speech to the phone', (tester) async {
    await _pump(tester, _settings());

    expect(find.byKey(const Key('on_device_settings_enabled')), findsOneWidget);
    expect(find.byKey(const Key('on_device_settings_save_hours')), findsNothing);
    expect(find.text(_l10n.onDeviceAfterLiveHours), findsNothing);
  });

  testWidgets('the settings entry does not describe a cloud limit', (tester) async {
    await _pump(tester, _entry());

    expect(find.byKey(const Key('on_device_settings_entry')), findsOneWidget);
    expect(find.text(_l10n.onDeviceEntrySubtitle), findsNothing);
  });

  testWidgets('waiting audio offers no choice to move live speech to the phone', (tester) async {
    await _pump(tester, _heldUsage());

    expect(find.byKey(const Key('held_audio_usage_waiting')), findsOneWidget);
    expect(find.byKey(const Key('held_audio_usage_toggle')), findsNothing);
  });

  testWidgets('a cloud-first build keeps the choice and its copy', (tester) async {
    OnDeviceFirst.debugOverride = false;

    await _pump(tester, _settings());
    expect(find.byKey(const Key('on_device_settings_save_hours')), findsOneWidget);
    expect(find.text(_l10n.onDeviceAfterLiveHours), findsOneWidget);

    await _pump(tester, _entry());
    expect(find.text(_l10n.onDeviceEntrySubtitle), findsOneWidget);

    await _pump(tester, _heldUsage());
    expect(find.byKey(const Key('held_audio_usage_toggle')), findsOneWidget);
  });
}
