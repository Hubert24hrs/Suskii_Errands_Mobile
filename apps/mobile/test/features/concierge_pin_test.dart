import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

/// Ask Suskii's card posts the pin it shows. A tap while a place was still
/// being looked for sent the errand from the spot before.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  Finder key(String name) => find.byKey(ValueKey<String>(name));
  bool canPost(WidgetTester tester) =>
      tester.widget<SButton>(key('concierge.publish')).onPressed != null;

  Future<void> ask(WidgetTester tester, String text) async {
    await tester.enterText(
      find.widgetWithText(TextField, l10n.conciergeHint),
      text,
    );
    await tester.tap(find.byTooltip(l10n.conciergeSend));
    await settle(tester, timeout: const Duration(seconds: 5));
  }

  testWidgets('Post request waits for the place that is being looked for', (
    tester,
  ) async {
    const home = '4 Allen Avenue, Ikeja';
    final app = await TestApp.pump(tester);
    app.database.homePlaces[app.behavior.currentUserId] = const HomePlace(
      id: 'home-1',
      label: home,
      point: GeoPoint(latitude: 6.5095, longitude: 3.3711),
    );
    await signInThroughUi(tester);
    app.container.read(routerProvider).go(AppRoutes.customerConcierge);
    await settle(tester);
    await ask(tester, 'Deliver a parcel for me');
    await ask(tester, 'Yaba market, by the bus stop');
    expect(canPost(tester), isTrue);
    expect(find.text(l10n.conciergePinAt(home)), findsOneWidget);

    app.behavior.latency = const Duration(seconds: 1);
    await tester.ensureVisible(key('map.search'));
    await tester.pump();
    await tester.enterText(key('map.search'), 'Bourdillon Road');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(canPost(tester), isFalse);
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(canPost(tester), isTrue);
    expect(
      find.text(l10n.conciergePinAt('3 Bourdillon Road, Ikoyi, Lagos')),
      findsOneWidget,
    );
    await app.dispose(tester);
  });
}
