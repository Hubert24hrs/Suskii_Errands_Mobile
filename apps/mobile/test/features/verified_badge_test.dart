import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/provider/provider_dashboard_header.dart';

import '../support/drive.dart';
import '../support/harness.dart';
import '../support/kyc.dart';

/// "Verified" beside a provider's name says that Suskii has checked their ID.
/// It stands where the server says so and nowhere else. The level of trust is
/// another thing, so the badge is found by what it is and not by its word.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  final badge = find.byType(SVerifiedBadge);

  Future<TestApp> signedIn(WidgetTester tester) async {
    final app = await TestApp.pump(tester);
    await signInThroughUi(tester);
    return app;
  }

  testWidgets('on an offer', (tester) async {
    final app = await signedIn(tester);
    await goTo(tester, app, AppRoutes.customerRequestDetailPath('req-1'));
    Finder card(String name) =>
        find.ancestor(of: find.text(name), matching: find.byType(SOfferCard));
    await reveal(tester, find.text('Musa Bello'));
    final mark = find.descendant(of: card('Musa Bello'), matching: badge);
    expect(mark, findsOneWidget);
    // Beside the name, and the only thing on the card that says so.
    expect(
      find.descendant(
        of: card('Musa Bello'),
        matching: find.text(l10n.verifiedBadge),
      ),
      findsOneWidget,
    );
    await tapOn(tester, mark);
    expect(find.text(l10n.verifiedBadgeMeaning), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);

    // Not a word where the server does not say it.
    await reveal(tester, find.text('Tunde Bakare'));
    expect(card('Tunde Bakare'), findsOneWidget);
    expect(
      find.descendant(of: card('Tunde Bakare'), matching: badge),
      findsNothing,
    );
    await app.dispose(tester);
  });

  group("on the customer's own errand", () {
    final row = find.byKey(const ValueKey<String>('detail.provider'));

    testWidgets('beside the name of who does it', (tester) async {
      final app = await signedIn(tester);
      await goTo(tester, app, AppRoutes.customerRequestDetailPath('req-2'));
      await reveal(tester, row);
      expect(find.text(l10n.detailProviderLabel), findsOneWidget);
      expect(
        find.descendant(of: row, matching: find.text('Musa Bello')),
        findsOneWidget,
      );
      expect(find.descendant(of: row, matching: badge), findsOneWidget);
      await app.dispose(tester);
    });

    testWidgets('and the name alone once an approval was taken back', (
      tester,
    ) async {
      final app = await signedIn(tester);
      final offers = app.database.offers;
      offers['req-2'] = <Offer>[
        for (final offer in offers['req-2']!)
          offer.copyWith(providerVerified: false),
      ];
      await goTo(tester, app, AppRoutes.customerRequestDetailPath('req-2'));
      await reveal(tester, row);
      expect(
        find.descendant(of: row, matching: find.text('Musa Bello')),
        findsOneWidget,
      );
      expect(badge, findsNothing);
      await app.dispose(tester);
    });

    testWidgets('and only on the page of the customer', (tester) async {
      final app = await signedIn(tester);
      app.database.requests['req-2'] = app.database.requests['req-2']!.copyWith(
        customerId: 'user-emeka',
      );
      await goTo(tester, app, AppRoutes.customerRequestDetailPath('req-2'));
      expect(find.text(l10n.detailDescriptionLabel), findsOneWidget);
      expect(row, findsNothing);
      await app.dispose(tester);
    });

    testWidgets('and no line at all while nobody has it', (tester) async {
      final app = await signedIn(tester);
      await goTo(tester, app, AppRoutes.customerRequestDetailPath('req-1'));
      expect(row, findsNothing);
      expect(find.text(l10n.detailProviderLabel), findsNothing);
      await app.dispose(tester);
    });
  });

  testWidgets("in the provider's own header, as long as it is true", (
    tester,
  ) async {
    final app = await signedIn(tester);
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    await goTo(tester, app, AppRoutes.providerFeed);
    final own = find.descendant(
      of: find.byType(ProviderDashboardHeader),
      matching: badge,
    );
    expect(own, findsOneWidget);

    // Taken back while the app goes on with the profile it was started with.
    final me = app.behavior.currentUserId;
    app.database.users[me] = app.database.users[me]!.copyWith(
      providerVerification: VerificationStatus.rejected,
    );
    app.container.invalidate(providerHomeProvider);
    await settle(tester);
    expect(find.byType(ProviderDashboardHeader), findsOneWidget);
    expect(own, findsNothing);
    await app.dispose(tester);
  });

  // The name gives way, not the word: a badge that is cut off says nothing.
  testWidgets('it stays readable at 320 points and twice the text', (
    tester,
  ) async {
    const size = Size(320, 640);
    final app = await signedIn(tester);
    onPhone(tester, size: size, textScale: 2);
    await goTo(tester, app, AppRoutes.customerRequestDetailPath('req-2'));
    await reveal(tester, badge);
    final at = tester.getRect(badge);
    expect(at.left, greaterThanOrEqualTo(0));
    expect(at.right, lessThanOrEqualTo(size.width));
    await app.dispose(tester);
  });
}
