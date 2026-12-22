import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/external_links.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/shared/job_card.dart';

import '../support/drive.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// The server accepts, and the phone is told "no connection", [after] a while.
class _LostAccept extends MockOfferRepository {
  _LostAccept(super.db, super.behavior, this.after);

  final Duration after;

  @override
  Future<Offer> acceptOffer(
    String offerId, {
    required String idempotencyKey,
  }) async {
    await super.acceptOffer(offerId, idempotencyKey: idempotencyKey);
    await Future<void>.delayed(after);
    throw const AppError(ErrorCodes.network);
  }
}

/// Says [refusal] to the next offer sent. A lost answer is one the server
/// took all the same.
class _Provider extends MockProviderRepository {
  _Provider(super.db, super.behavior);

  String? refusal;

  @override
  Future<Offer> submitOffer({
    required String requestId,
    required Money amount,
    required String idempotencyKey,
    String? message,
  }) async {
    final code = refusal;
    refusal = null;
    if (code != null && code != ErrorCodes.network) throw AppError(code);
    final offer = await super.submitOffer(
      requestId: requestId,
      amount: amount,
      idempotencyKey: idempotencyKey,
      message: message,
    );
    if (code != null) throw AppError(code);
    return offer;
  }
}

/// What a provider learns about an errand before they name a price, and what
/// becomes of the price they named.
void main() {
  /// Offered to the signed-in provider: from VI to Lekki, the drop-off by
  /// name only.
  const errand = 'req-feed-1';
  final area = find.text(l10n.feedSeeArea);

  /// Opens the errand from the feed; [change] is how it was posted.
  Future<(TestApp, List<String>)> open(
    WidgetTester tester, {
    JobRequest Function(JobRequest)? change,
    bool opens = true,
    List<Override> overrides = const <Override>[],
  }) async {
    final urls = <String>[];
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: <Override>[
        externalUrlProvider.overrideWithValue((url) async {
          urls.add(url);
          return opens;
        }),
        ...overrides,
      ],
    );
    final posted = app.database.requests[errand]!;
    app.database.requests[errand] = change?.call(posted) ?? posted;
    await signInThroughUi(tester);
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    await goTo(tester, app, AppRoutes.providerFeed);
    await tapOn(
      tester,
      find.ancestor(
        of: find.text(posted.description),
        matching: find.byType(JobCard),
      ),
    );
    return (app, urls);
  }

  // Finding 23: the pickup line was empty, so a provider named a price
  // without being told where the errand is.
  testWidgets('the area of the pickup opens on a map, and no more is said', (
    tester,
  ) async {
    final (app, urls) = await open(tester);
    expect(area, findsOneWidget);
    expect(find.text(l10n.feedAreaNote), findsOneWidget);
    // The names of the places come with the payment.
    expect(find.textContaining('Adeola'), findsNothing);
    expect(find.textContaining('Lekki Phase 1'), findsNothing);
    expect(find.text(l10n.feedIncludesDropOff), findsWidgets);

    await tapOn(tester, area);
    final exact = app.database.requests[errand]!.pickup.point!;
    String near(double degrees) =>
        ((degrees * 100).round() / 100).toStringAsFixed(6);
    expect(urls, <String>[
      'https://www.google.com/maps/search/?api=1&query='
          '${near(exact.latitude)},${near(exact.longitude)}',
    ]);
    expect(find.text(l10n.mapOpenFailed), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a drop-off with a point has its own map, and a phone that '
      'opens none says so', (tester) async {
    final (app, urls) = await open(
      tester,
      opens: false,
      change: (r) => r.copyWith(
        destination: const PlaceRef(
          label: 'Lekki Phase 1',
          point: GeoPoint(latitude: 6.4478, longitude: 3.4731),
        ),
      ),
    );
    expect(area, findsNWidgets(2));
    await reveal(tester, area.last);
    await tester.tap(area.last);
    await settle(tester);
    expect(urls.single, endsWith('query=6.450000,3.470000'));
    expect(find.text(l10n.mapOpenFailed), findsOneWidget);
    await app.dispose(tester);
  });

  // Finding 24: the goods money was first seen after the offer was accepted.
  for (final (minor, says) in <(int?, bool)>[
    (null, false),
    (0, false),
    (1250000, true),
  ]) {
    testWidgets('goods money of $minor is ${says ? '' : 'not '}said before '
        'the offer', (tester) async {
      final goods = minor == null ? null : Money(minor, 'NGN');
      final (app, _) = await open(
        tester,
        change: (r) => r.copyWith(itemFloat: goods),
      );
      expect(
        find.textContaining('Goods to buy'),
        says ? findsOneWidget : findsNothing,
      );
      if (goods != null && says) {
        expect(find.text(l10n.feedGoodsMoney(goods.format())), findsOneWidget);
      }
      await app.dispose(tester);
    });
  }

  // The sheet follows the negotiation now. Only a pending offer had a card:
  // an answered one left a blank form, and the server refused what it sent.
  group('an answer that comes while the sheet is open', () {
    final form = find.text(l10n.offerComposerTitle);
    final sheet = find.byType(BottomSheet);

    Future<void> send(WidgetTester tester, String amount) async {
      await enterInto(tester, l10n.offerComposerAmountLabel, amount);
      await tapOn(tester, find.text(l10n.offerComposerSend));
    }

    /// What the server holds after somebody else's step, told as it tells it.
    Future<void> becomes(
      WidgetTester tester,
      TestApp app,
      OfferStatus status, {
      JobRequest Function(JobRequest)? errandToo,
    }) async {
      final request = app.database.requests[errand]!;
      app.database.requests[errand] = errandToo?.call(request) ?? request;
      final offers = app.database.offers[errand]!;
      offers.last = offers.last.copyWith(status: status);
      app.database.offerEvents.add(offers.last);
      await settle(tester);
    }

    /// The customer answers the provider's offer with a price of their own.
    Future<void> counters(WidgetTester tester, TestApp app) async {
      final offers = app.database.offers[errand]!;
      final mine = offers.last;
      offers
        ..last = mine.copyWith(status: OfferStatus.countered)
        ..add(
          mine.copyWith(
            id: '${mine.id}-r2',
            authorSide: UserMode.customer,
            amount: const Money(220000, 'NGN'),
            round: 2,
          ),
        );
      app.database.offerEvents.add(offers.last);
      await settle(tester);
    }

    testWidgets('yes: it says what comes next, and opens the job', (
      tester,
    ) async {
      final (app, _) = await open(tester);
      await send(tester, '2500');
      expect(find.text(l10n.offerWaitingForCustomer), findsOneWidget);
      expect(form, findsNothing);

      await becomes(
        tester,
        app,
        OfferStatus.accepted,
        errandToo: (r) => r.copyWith(
          status: JobStatus.agreed,
          providerId: 'user-ada',
          agreedPrice: const Money(250000, 'NGN'),
        ),
      );
      expect(find.text(l10n.offersAcceptedStatus), findsOneWidget);
      expect(find.text(l10n.jobAcceptedCustomerPays), findsOneWidget);
      expect(form, findsNothing);
      // The sheet says what the errand is; the card does not say it again.
      expect(
        find.descendant(
          of: sheet,
          matching: find.text(app.database.requests[errand]!.description),
        ),
        findsOneWidget,
      );

      await tapOn(tester, find.text(l10n.offerOpenJob));
      expect(sheet, findsNothing);
      expect(find.text(l10n.detailAgreedPriceLabel), findsOneWidget);
      expect(find.text(l10n.jobAcceptedCustomerPays), findsOneWidget);
      await app.dispose(tester);
    });

    testWidgets('no: it says so, and offers nothing the server refuses', (
      tester,
    ) async {
      final (app, _) = await open(tester);
      await send(tester, '2500');
      await becomes(tester, app, OfferStatus.declined);
      expect(find.text(l10n.offersDeclinedStatus), findsOneWidget);
      expect(find.text(l10n.offerDeclinedForGood), findsOneWidget);
      expect(form, findsNothing);

      // The feed still lists the errand, and opening it says the same.
      Navigator.of(tester.element(sheet)).pop();
      await settle(tester);
      expect(sheet, findsNothing);
      await tapOn(
        tester,
        find.ancestor(
          of: find.text(app.database.requests[errand]!.description),
          matching: find.byType(JobCard),
        ),
      );
      expect(find.text(l10n.offerDeclinedForGood), findsOneWidget);
      expect(form, findsNothing);
      await app.dispose(tester);
    });

    testWidgets('somebody else: the errand is closed', (tester) async {
      final (app, _) = await open(tester);
      await send(tester, '2500');
      await becomes(
        tester,
        app,
        OfferStatus.expired,
        errandToo: (r) =>
            r.copyWith(status: JobStatus.agreed, providerId: 'provider-ngozi'),
      );
      expect(find.text(l10n.offerErrandClosed), findsOneWidget);
      expect(form, findsNothing);
      await app.dispose(tester);
    });

    testWidgets('none in time: another offer can be made', (tester) async {
      final (app, _) = await open(tester);
      await send(tester, '2500');
      await becomes(tester, app, OfferStatus.expired);
      expect(find.text(l10n.offersExpired), findsOneWidget);
      expect(form, findsOneWidget);

      await send(tester, '2300');
      expect(app.database.offers[errand], hasLength(2));
      expect(find.text(l10n.offerWaitingForCustomer), findsOneWidget);
      expect(form, findsNothing);
      await app.dispose(tester);
    });

    for (final (after, order) in <(Duration, String)>[
      (Duration.zero, 'with'),
      (const Duration(seconds: 1), 'after'),
    ]) {
      testWidgets('an accept whose answer is lost $order the news of it still '
          'reads accepted', (tester) async {
        final (app, _) = await open(
          tester,
          overrides: <Override>[
            offerRepositoryProvider.overrideWith(
              (ref) => _LostAccept(
                ref.watch(mockDatabaseProvider),
                ref.watch(mockBehaviorProvider),
                after,
              ),
            ),
          ],
        );
        await send(tester, '2500');
        await counters(tester, app);
        await tapOn(tester, find.text(l10n.offerAcceptCounter));
        await settle(tester);
        expect(find.text(l10n.offersAcceptedStatus), findsOneWidget);
        expect(find.text(l10n.jobAcceptedCustomerPays), findsOneWidget);
        expect(find.text(l10n.offerOpenJob), findsOneWidget);
        expect(find.text(l10n.errNetwork), findsNothing);
        expect(form, findsNothing);
        await app.dispose(tester);
      });
    }

    testWidgets('a counter typed until the other one lapsed is not lost in '
        'silence', (tester) async {
      final (app, _) = await open(tester);
      await send(tester, '2500');
      await counters(tester, app);
      await tapOn(tester, find.text(l10n.offersCounter));
      await enterInto(tester, l10n.offersCounterAmountLabel, '2400');
      await becomes(tester, app, OfferStatus.expired);
      await tapOn(tester, find.text(l10n.offersCounterSend));
      expect(app.database.offers[errand], hasLength(2));
      expect(find.text(l10n.errOfferExpired), findsOneWidget);
      expect(form, findsOneWidget);
      await app.dispose(tester);
    });

    testWidgets('an offer whose own answer was lost does not swallow the next '
        'one', (tester) async {
      late _Provider provider;
      final (app, _) = await open(
        tester,
        overrides: <Override>[
          providerRepositoryProvider.overrideWith(
            (ref) => provider = _Provider(
              ref.watch(mockDatabaseProvider),
              ref.watch(mockBehaviorProvider),
            ),
          ),
        ],
      );
      provider.refusal = ErrorCodes.network;
      await send(tester, '2500');
      // It was made all the same, and shows.
      expect(find.text(l10n.offerWaitingForCustomer), findsOneWidget);
      await becomes(tester, app, OfferStatus.expired);
      expect(find.text(l10n.errNetwork), findsNothing);

      await tapOn(tester, find.text(l10n.offerComposerSend));
      expect(app.database.offers[errand], hasLength(2));
      expect(find.text(l10n.offerWaitingForCustomer), findsOneWidget);
      await app.dispose(tester);
    });

    testWidgets('an errand taken since the offer lapsed is found closed by '
        'the refusal', (tester) async {
      late _Provider provider;
      final (app, _) = await open(
        tester,
        overrides: <Override>[
          providerRepositoryProvider.overrideWith(
            (ref) => provider = _Provider(
              ref.watch(mockDatabaseProvider),
              ref.watch(mockBehaviorProvider),
            ),
          ),
        ],
      );
      await send(tester, '2500');
      await becomes(tester, app, OfferStatus.expired);
      expect(form, findsOneWidget);
      // Nothing about their own offer changes when somebody else is picked.
      app.database.requests[errand] = app.database.requests[errand]!.copyWith(
        status: JobStatus.agreed,
        providerId: 'provider-ngozi',
      );
      provider.refusal = ErrorCodes.invalidState;
      await tapOn(tester, find.text(l10n.offerComposerSend));
      expect(find.text(l10n.offerErrandClosed), findsOneWidget);
      expect(form, findsNothing);
      await app.dispose(tester);
    });
  });

  test('coordinates are written out whole', () {
    expect(
      mapPlaceUrl(const GeoPoint(latitude: -0.0000004, longitude: 30.0619)),
      endsWith('query=-0.000000,30.061900'),
    );
  });
}
