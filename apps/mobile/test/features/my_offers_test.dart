import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/labels.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/drive.dart';
import '../support/harness.dart';

/// V12: a card said "₦2,500, Accepted, Round 2" and not for what.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  const errand = 'req-feed-1';

  Future<TestApp> provider(
    WidgetTester tester, {
    double textScale = 1,
    List<Override> overrides = const <Override>[],
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      textScale: textScale,
      overrides: overrides,
    );
    await signInThroughUi(tester);
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    return app;
  }

  Offer mine(OfferStatus status) {
    final now = DateTime.now().toUtc();
    return Offer(
      id: 'offer-f1',
      requestId: errand,
      providerId: 'user-ada',
      providerName: 'Adaeze Obi',
      providerRating: 4.8,
      providerTrustLevel: TrustLevel.trusted,
      amount: const Money(250000, 'NGN'),
      status: status,
      round: 1,
      createdAt: now,
      expiresAt: now.add(const Duration(minutes: 10)),
    );
  }

  testWidgets('an offer starts with the errand it is on', (tester) async {
    final app = await provider(tester, textScale: 2);
    final at = DateTime.now().toUtc().add(const Duration(days: 2));
    app.database.requests[errand] = app.database.requests[errand]!.copyWith(
      description: 'Buy two bags of rice\nThe shop closes at six',
      scheduledAt: at,
      itemFloat: const Money(9000000, 'NGN'),
    );
    app.database.offers
      ..clear()
      ..[errand] = <Offer>[mine(OfferStatus.pending)];
    await goTo(tester, app, AppRoutes.providerOffers);

    final context = tester.element(find.byType(ListView).last);
    final service = serviceNameById(
      l10n,
      app.container.read(categoriesProvider).requireValue,
      app.database.requests[errand]!.categoryId,
    );
    expect(find.text(service), findsOneWidget);
    expect(find.text('Buy two bags of rice'), findsOneWidget);
    expect(
      find.text(l10n.jobScheduledFor(localDateTime(context, at))),
      findsOneWidget,
    );
    expect(
      find.text(l10n.offerGoodsMoney(const Money(9000000, 'NGN').format())),
      findsOneWidget,
    );
    // The errand first, then the money.
    expect(
      tester.getTopLeft(find.text('Buy two bags of rice')).dy,
      lessThan(
        tester.getTopLeft(find.text(const Money(250000, 'NGN').format())).dy,
      ),
    );
    expect(tester.takeException(), isNull);
    await app.dispose(tester);
  });

  testWidgets('the offers show when their errands cannot be read', (
    tester,
  ) async {
    final app = await provider(
      tester,
      overrides: <Override>[
        myOfferRequestsProvider.overrideWith(
          (ref) async => throw const AppError(ErrorCodes.unknown),
        ),
      ],
    );
    app.database.offers
      ..clear()
      ..[errand] = <Offer>[mine(OfferStatus.pending)];
    await goTo(tester, app, AppRoutes.providerOffers);
    expect(find.text(const Money(250000, 'NGN').format()), findsOneWidget);
    expect(find.text(l10n.offerWithdraw), findsOneWidget);
    expect(find.byType(SErrorState), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a counter is sent although another customer answered while it '
      'was typed', (tester) async {
    const second = 'req-feed-2';
    final app = await provider(tester);
    final theirs = mine(OfferStatus.pending)
        .copyWith(authorSide: UserMode.customer, round: 2);
    app.database.offers
      ..clear()
      ..[errand] = <Offer>[theirs];
    await goTo(tester, app, AppRoutes.providerOffers);
    await tapOn(tester, find.text(l10n.offersCounter));
    await enterInto(tester, l10n.offersCounterAmountLabel, '2400');

    // The newest goes to the top, and the card under the form moves down.
    final other = theirs.copyWith(
      id: 'offer-f2',
      requestId: second,
      createdAt: theirs.createdAt.add(const Duration(minutes: 1)),
    );
    app.database.offers[second] = <Offer>[other];
    app.database.offerEvents.add(other);
    await settle(tester);
    expect(find.text(l10n.offersCounter), findsNWidgets(2));

    await tapOn(tester, find.text(l10n.offersCounterSend));
    expect(app.database.offers[errand], hasLength(2));
    expect(
      app.database.offers[errand]!.last.amount,
      const Money(240000, 'NGN'),
    );
    expect(app.database.offers[second], hasLength(1));
    await app.dispose(tester);
  });

  testWidgets('an offer that comes while the page is open is named too', (
    tester,
  ) async {
    final app = await provider(tester);
    app.database.offers.clear();
    await goTo(tester, app, AppRoutes.providerOffers);
    expect(find.text(l10n.myOffersEmpty), findsOneWidget);

    final offer = mine(OfferStatus.pending);
    app.database.offers[errand] = <Offer>[offer];
    app.database.offerEvents.add(offer);
    await settle(tester);
    expect(
      find.text(app.database.requests[errand]!.description.split('\n').first),
      findsOneWidget,
    );
    await app.dispose(tester);
  });
}
