import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/env/on_device_first.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/settings/transcription_settings_page.dart';
import 'package:omi/providers/capture_provider.dart';
import 'package:omi/providers/usage_provider.dart';
import 'package:omi/ui/ui.dart';

class _Capture extends ChangeNotifier implements CaptureProvider {
  @override
  bool get havingRecordingDevice => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Usage extends ChangeNotifier implements UsageProvider {
  @override
  bool get showSubscriptionUI => true;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The page must not describe Omi's cloud speech service as the source on a build that never sends it
/// live audio.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const processedOnPhone = 'Audio is processed locally. Works offline, more private, but uses more battery.';
  const cloudPitch =
      "cutstone record's live transcription is built for real-time conversations and labels who said what.";
  final premiumMinutes = find.textContaining('300 premium minutes', findRichText: true);

  Future<void> pumpPage(WidgetTester tester, {required bool onDeviceFirst, String model = 'soniox'}) async {
    OnDeviceFirst.debugOverride = onDeviceFirst;
    addTearDown(() => OnDeviceFirst.debugOverride = false);
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    SharedPreferencesUtil().transcriptionModel = model;

    final capture = _Capture();
    addTearDown(capture.dispose);
    final usage = _Usage();
    addTearDown(usage.dispose);
    tester.view.physicalSize = const Size(1179, 2556);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<CaptureProvider>.value(value: capture),
        ChangeNotifierProvider<UsageProvider>.value(value: usage),
      ],
      child: MaterialApp(
        theme: buildOmiTheme(),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: const TranscriptionSettingsPage(),
      ),
    ));
    await tester.pump();
  }

  List<TranscriptionMode?> offeredModes(WidgetTester tester) {
    final dropdown = tester.widget<DropdownButton<TranscriptionMode>>(find.byType(DropdownButton<TranscriptionMode>));
    return [for (final item in dropdown.items!) item.value];
  }

  testWidgets('the default source is described as on the phone, without the cloud pitch', (tester) async {
    await pumpPage(tester, onDeviceFirst: true);

    expect(find.text(processedOnPhone), findsOneWidget);
    expect(premiumMinutes, findsNothing);
    expect(find.text(cloudPitch), findsNothing);
    expect(offeredModes(tester), isNot(contains(TranscriptionMode.omiParakeet)),
        reason: 'the hosted engine choice changes nothing when live speech never reaches Omi');
  });

  testWidgets('a hosted engine chosen earlier stays selectable and is described as on the phone', (tester) async {
    await pumpPage(tester, onDeviceFirst: true, model: 'parakeet');

    expect(offeredModes(tester), contains(TranscriptionMode.omiParakeet));
    expect(find.text(processedOnPhone), findsOneWidget);
  });

  testWidgets('a cloud-first build keeps the cloud description and every source', (tester) async {
    await pumpPage(tester, onDeviceFirst: false);

    expect(premiumMinutes, findsOneWidget);
    expect(find.text(cloudPitch), findsOneWidget);
    expect(find.text(processedOnPhone), findsNothing);
    expect(offeredModes(tester), TranscriptionMode.values);
  });
}
