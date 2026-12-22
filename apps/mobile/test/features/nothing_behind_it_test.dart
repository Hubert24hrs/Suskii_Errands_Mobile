import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/drive.dart';
import '../support/harness.dart';

/// Finding 29: switches and lines with nothing behind them on the server.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  Future<TestApp> signedIn(WidgetTester tester) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
    );
    await signInThroughUi(tester);
    return app;
  }

  testWidgets('Settings has no switch for messages nobody sends', (
    tester,
  ) async {
    final app = await signedIn(tester);
    await goTo(tester, app, AppRoutes.customerSettings);
    expect(find.text(l10n.settingsPush), findsOneWidget);
    expect(find.text(l10n.settingsMarketing), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNWidgets(2));
    await app.dispose(tester);
  });

  testWidgets('quiet hours take both times or none', (tester) async {
    final app = await signedIn(tester);
    await goTo(tester, app, AppRoutes.customerSettings);

    NotificationPreferences saved() =>
        app.database.notificationPrefs['user-ada']!;
    Finder save() => find.widgetWithText(FilledButton, l10n.actionSave);
    bool canSave() => tester.widget<FilledButton>(save()).onPressed != null;
    Future<void> choose(int which, String hour) async {
      await tester.tap(find.byType(DropdownButton<int?>).at(which));
      await settle(tester);
      await tester.tap(find.text(hour).last);
      await settle(tester);
    }

    await tapOn(tester, find.text(l10n.settingsQuietHours));
    expect(canSave(), isTrue);
    await choose(0, '02:00');
    expect(canSave(), isFalse);
    expect(find.text(l10n.settingsQuietBoth), findsOneWidget);
    await choose(1, '06:00');
    expect(canSave(), isTrue);
    expect(find.text(l10n.settingsQuietBoth), findsNothing);
    await tester.tap(save());
    await settle(tester);
    expect(saved().quietStartMinutes, 2 * 60);
    expect(saved().quietEndMinutes, 6 * 60);

    await tapOn(tester, find.text(l10n.settingsQuietHours));
    await choose(1, l10n.settingsQuietOff);
    expect(canSave(), isFalse);
    await choose(0, l10n.settingsQuietOff);
    await tester.tap(save());
    await settle(tester);
    expect(saved().quietStartMinutes, isNull);
    expect(saved().quietEndMinutes, isNull);
    await app.dispose(tester);
  });

  // Finding 30, the same numbers without a job behind them as beside an offer.
  testWidgets('a provider nobody has rated is told no average', (tester) async {
    final app = await signedIn(tester);
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    app.behavior.currentUserId = 'user-tayo';
    await goTo(tester, app, AppRoutes.providerTools);
    await reveal(tester, find.text(l10n.toolsInsightsRating));
    // The rating, the share of five stars and the response time.
    expect(find.text(l10n.toolsInsightsNone), findsNWidgets(3));
    expect(find.text('0.0'), findsNothing);
    // The platform's average, which the server sends without a rating.
    expect(find.text('4.5'), findsNothing);
    expect(find.text(l10n.toolsInsightsSeconds(0)), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('Provider tools starts with the goal, not with a schedule', (
    tester,
  ) async {
    final app = await signedIn(tester);
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    await goTo(tester, app, AppRoutes.providerTools);
    expect(find.text(l10n.toolsGoalTitle), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('an older request that asked for an invoice promises none', (
    tester,
  ) async {
    final app = await signedIn(tester);
    app.database.requestBusinessDetails['req-2'] = const RequestBusinessDetails(
      organizationId: 'org-ada',
      organizationName: 'Ada Foods Ltd',
      poReference: 'PO-2041',
      invoiceRequired: true,
    );
    await goTo(tester, app, AppRoutes.customerRequestDetailPath('req-2'));
    await reveal(tester, find.text('PO-2041'));
    expect(find.textContaining('nvoice'), findsNothing);
    await app.dispose(tester);
  });
}
