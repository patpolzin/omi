import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:omi/env/no_paywall.dart';
import 'package:omi/pages/paywall/paywall_router.dart';
import 'package:omi/providers/usage_provider.dart';

void main() {
  tearDown(() => NoPaywall.debugOverride = false);

  test('a no-paywall build hides every subscription surface', () {
    NoPaywall.debugOverride = true;
    expect(UsageProvider().showSubscriptionUI, isFalse);
  });

  testWidgets('the paywall router shows nothing and tells the opener not to fall back', (tester) async {
    NoPaywall.debugOverride = true;
    late BuildContext captured;
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => UsageProvider(),
        child: MaterialApp(
          home: Builder(builder: (context) {
            captured = context;
            return const Text('home');
          }),
        ),
      ),
    );

    final handled = await PaywallRouter.openVariant(captured, source: 'onboarding');
    await tester.pumpAndSettle();

    expect(handled, isTrue);
    expect(find.text('home'), findsOneWidget);
  });

  test('builds sell nothing by default', () {
    NoPaywall.debugOverride = null;
    expect(NoPaywall.enabled, isTrue);
  });
}
