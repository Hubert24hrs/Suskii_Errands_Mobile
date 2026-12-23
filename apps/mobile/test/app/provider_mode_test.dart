import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/provider_standing.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// Provider mode has its own Profile tab, and it is the same page as the
/// customer's. The pages it opens belong to the account, so they open in
/// either mode: a provider was dropped back on the job feed instead, with no
/// way to reach support (B3, V1).
void main() {
  String path(TestApp app) =>
      app.container.read(routerProvider).state.matchedLocation;

  Future<void> go(WidgetTester tester, TestApp app, String location) async {
    app.container.read(routerProvider).go(location);
    await settle(tester);
  }

  Future<TestApp> provider(WidgetTester tester) async {
    final app = await TestApp.pump(tester);
    await signInThroughUi(tester);
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    await settle(tester);
    expect(path(app), AppRoutes.providerFeed);
    return app;
  }

  testWidgets("every row of a provider's Profile opens its own page", (
    tester,
  ) async {
    final app = await provider(tester);
    await go(tester, app, AppRoutes.providerProfile);
    for (final (String row, String page) in <(String, String)>[
      (l10n.providerStatusLabel, AppRoutes.providerKyc),
      (l10n.profileHomeAddress, AppRoutes.setupAddress),
      (l10n.profileWallet, AppRoutes.customerWallet),
      (l10n.profileReferrals, AppRoutes.customerReferrals),
      (l10n.profilePromos, AppRoutes.customerPromos),
      (l10n.profileDisputes, AppRoutes.disputes),
      (l10n.profileSupport, AppRoutes.customerSupport),
      (l10n.profileSettings, AppRoutes.customerSettings),
      (l10n.profileProviderTools, AppRoutes.providerTools),
      (l10n.profileBusinessConsole, AppRoutes.providerOrg),
    ]) {
      final tile = find.widgetWithText(ListTile, row);
      await tester.scrollUntilVisible(
        tile,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(tile);
      await settle(tester);
      await tester.tap(tile);
      await settle(tester);
      expect(path(app), page, reason: row);
      app.container.read(routerProvider).pop();
      await settle(tester);
      expect(path(app), AppRoutes.providerProfile, reason: 'back from $row');
      await tester.drag(find.byType(Scrollable).first, const Offset(0, 4000));
      await settle(tester);
    }
    await app.dispose(tester);
  });

  testWidgets('a reply from support opens the ticket in provider mode', (
    tester,
  ) async {
    final app = await provider(tester);
    final link = AppRoutes.customerSupportTicketPath(
      app.database.tickets.keys.first,
    );
    await go(tester, app, link);
    expect(path(app), link);
    await app.dispose(tester);
  });

  // The set-up form took every page of provider mode, and the customer's
  // pages led back to the feed: a paid job could not be reached any more.
  testWidgets('an ID that ran out locks nobody out of the jobs they have', (
    tester,
  ) async {
    final app = await provider(tester);
    final me = app.behavior.currentUserId;
    app.database.users[me] = app.database.users[me]!.copyWith(
      providerVerification: VerificationStatus.unverified,
    );
    await app.run(
      tester,
      () => app.container.read(providerStandingProvider).refresh(),
    );
    expect(
      app.container.read(authStateProvider).value?.user?.providerVerification,
      VerificationStatus.unverified,
    );
    for (final page in <String>[
      AppRoutes.providerFeed,
      AppRoutes.providerJobs,
      AppRoutes.providerEarnings,
      AppRoutes.providerProfile,
      AppRoutes.providerJobExecutionPath('req-3'),
    ]) {
      await go(tester, app, page);
      expect(path(app), page);
    }

    await go(tester, app, AppRoutes.providerFeed);
    await tester.tap(find.text(l10n.providerVerificationLapsed));
    await settle(tester);
    expect(path(app), AppRoutes.providerKyc);

    // The way back to customer mode works, and the form is what somebody who
    // is not verified gets when they ask for provider mode from there.
    await go(tester, app, AppRoutes.providerProfile);
    await tester.tap(find.text(l10n.modeSwitchToCustomer));
    await settle(tester);
    await go(tester, app, AppRoutes.providerFeed);
    expect(path(app), AppRoutes.providerOnboarding);
    await app.dispose(tester);
  });

  testWidgets("and the customer's own screens still lead to the feed", (
    tester,
  ) async {
    final app = await provider(tester);
    for (final screen in <String>[
      AppRoutes.customerHome,
      AppRoutes.customerRequests,
      AppRoutes.customerRequestsNew,
      AppRoutes.customerMessages,
      AppRoutes.customerProfile,
      AppRoutes.customerConcierge,
      '/customer/supporters',
    ]) {
      await go(tester, app, screen);
      expect(path(app), AppRoutes.providerFeed, reason: screen);
    }
    await app.dispose(tester);
  });
}
