import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

const Key _plan = ValueKey<String>('account.delete.plan');

/// What deleting an account says (S13, B20), and to somebody with a paid Meet
/// plan that the store goes on charging for it (M5).
void main() {
  late AppLocalizations l10n;

  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  Future<TestApp> signedIn(
    WidgetTester tester, {
    required bool plan,
    bool deleting = false,
  }) async {
    final app = await TestApp.pump(tester);
    final me = app.behavior.currentUserId;
    if (plan) {
      app.database.meet.heldTiers[me] = <String, DateTime>{
        'gold': clock.now().toUtc().add(const Duration(days: 20)),
      };
    }
    if (deleting) {
      app.database.deletionScheduled[me] = clock.now().toUtc().add(
        const Duration(days: 30),
      );
    }
    await signInThroughUi(tester);
    return app;
  }

  Future<void> askToDelete(WidgetTester tester, TestApp app) async {
    app.container.read(routerProvider).go(AppRoutes.customerSettings);
    await settle(tester);
    final delete = find.text(l10n.settingsDeleteAccount);
    await tester.scrollUntilVisible(delete, 300);
    await settle(tester);
    await tester.tap(delete);
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
  }

  testWidgets('the dialog says what stops a deletion: the button, not signing '
      'in', (tester) async {
    final app = await signedIn(tester, plan: false);
    await askToDelete(tester, app);
    // The very button the sign in then offers.
    expect(find.textContaining(l10n.deletionPendingKeep), findsOneWidget);
    expect(find.textContaining('cancels it'), findsNothing);
    // Nobody without a plan is told about one.
    expect(find.byKey(_plan), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('somebody whose Meet plan renews is told that it goes on, in '
      'the dialog and after signing back in', (tester) async {
    final app = await signedIn(tester, plan: true);
    await askToDelete(tester, app);
    expect(
      tester.widget<Text>(find.byKey(_plan)).data,
      l10n.settingsDeletePlan(l10n.meetVipStorePlay),
    );
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text(l10n.settingsDeleteAccount),
      ),
    );
    await settle(tester, timeout: const Duration(seconds: 5));
    await signInThroughUi(tester);
    expect(
      app.container.read(routerProvider).state.matchedLocation,
      AppRoutes.deletionPending,
    );
    expect(find.byKey(_plan), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('and nobody else is, there either', (tester) async {
    final app = await signedIn(tester, plan: false, deleting: true);
    expect(find.text(l10n.deletionPendingTitle), findsOneWidget);
    expect(find.byKey(_plan), findsNothing);
    await app.dispose(tester);
  });

  // It was offered once for as long as the app ran, so whoever changed their
  // mind and signed in again, as the dialog says to, found their home instead.
  testWidgets('the choice is offered again at every sign in, whoever it is', (
    tester,
  ) async {
    final app = await signedIn(tester, plan: false, deleting: true);
    String at() => app.container.read(routerProvider).state.matchedLocation;
    Future<void> goOnDeleting() async {
      expect(at(), AppRoutes.deletionPending);
      await tester.tap(find.text(l10n.deletionPendingContinue));
      await settle(tester);
      expect(at(), AppRoutes.auth);
    }

    await goOnDeleting();
    // Somebody else on this phone, whose account is due to go as well.
    app.behavior.currentUserId = 'user-chidi';
    app.database.deletionScheduled['user-chidi'] = clock.now().toUtc().add(
      const Duration(days: 9),
    );
    await signInThroughUi(tester);
    await goOnDeleting();

    app.behavior.currentUserId = 'user-ada';
    await signInThroughUi(tester);
    expect(at(), AppRoutes.deletionPending);
    await tester.tap(find.text(l10n.deletionPendingKeep));
    await settle(tester);
    expect(at(), AppRoutes.customerHome);
    expect(app.database.deletionScheduled['user-ada'], isNull);
    await app.dispose(tester);
  });

  testWidgets('both work on a small phone at the largest text', (tester) async {
    // Once signed in: that page has its own test.
    Future<void> shrink() async {
      tester.view.physicalSize = const Size(320, 640);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      await settle(tester);
    }

    final asking = await signedIn(tester, plan: true);
    await shrink();
    await askToDelete(tester, asking);
    expect(tester.takeException(), isNull);
    await asking.dispose(tester);

    final deleting = await signedIn(tester, plan: true, deleting: true);
    await shrink();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text(l10n.deletionPendingKeep));
    await settle(tester);
    expect(
      deleting.container.read(routerProvider).state.matchedLocation,
      AppRoutes.customerHome,
    );
    await deleting.dispose(tester);
  });
}
