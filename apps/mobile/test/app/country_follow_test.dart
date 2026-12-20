import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../support/harness.dart';

const MethodChannel _region = MethodChannel('suskii/device_region');
const Key _switch = ValueKey<String>('country.follow.switch');

void main() {
  late AppLocalizations l10n;

  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  // The phone is on a Rwandan network; the demo account is Nigerian and has
  // errands under way, so the server refuses the move.
  void phoneInRwanda(WidgetTester tester) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _region,
      (call) async => <String, String>{'network': 'rw'},
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _region,
        null,
      ),
    );
  }

  testWidgets('a refused country switch says why, and is not offered again on '
      'every return to the app', (tester) async {
    phoneInRwanda(tester);
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
    );
    await signInThroughUi(tester);
    await settle(tester);

    expect(find.byKey(_switch), findsOneWidget);
    await tester.tap(find.byKey(_switch));
    await settle(tester);
    expect(find.text(l10n.errCountryChangeBlocked), findsOneWidget);
    expect(find.byKey(_switch), findsNothing);

    // Back to the app: before, the same question came straight back, and it
    // would for as long as the errand ran or the person stayed in a business.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    expect(find.byKey(_switch), findsNothing);
    await app.dispose(tester);
  });
}
