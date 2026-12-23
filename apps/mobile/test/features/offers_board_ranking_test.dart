import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/features/customer/offers_board.dart';

/// Ranks the offers there are when it is asked, as `rank_offers` does.
class _Server implements OfferRepository {
  final List<Offer> _offers = <Offer>[];
  final Map<String, double> _km = <String, double>{};
  final StreamController<void> _changes = StreamController<void>.broadcast();

  /// Holds the next answers back until it completes.
  Completer<void>? slow;

  void put(String id, {required int minor, required double km}) {
    _offers.add(
      Offer(
        id: id,
        requestId: 'r1',
        providerId: 'p-$id',
        providerName: 'Provider $id',
        providerRating: 0,
        providerTrustLevel: TrustLevel.new_,
        amount: Money(minor, 'NGN'),
        status: OfferStatus.pending,
        round: 1,
        createdAt: DateTime(2026, 12, 22),
        threadId: 't-$id',
      ),
    );
    _km[id] = km;
    _changes.add(null);
  }

  @override
  Stream<List<Offer>> watchOffers(String requestId) =>
      Stream<List<Offer>>.multi((listener) {
        listener.add(List<Offer>.of(_offers));
        final changes = _changes.stream.listen(
          (_) => listener.add(List<Offer>.of(_offers)),
        );
        listener.onCancel = changes.cancel;
      });

  @override
  Future<List<RankedOffer>> getRankedOffers(String requestId) async {
    await slow?.future;
    final least = _offers.fold<int>(
      1 << 31,
      (least, o) => o.amount.minorUnits < least ? o.amount.minorUnits : least,
    );
    return <RankedOffer>[
      for (final o in _offers)
        RankedOffer(
          offerId: o.id,
          providerId: o.providerId,
          displayName: o.providerName,
          amount: o.amount,
          score: least / o.amount.minorUnits,
          ratingAvg: 0,
          ratingCount: 0,
          completionRate: 1,
          factors: RankedOfferFactors(
            cheapest: o.amount.minorUnits == least,
            newProvider: true,
            offersCompared: _offers.length,
          ),
          distanceKm: _km[o.id],
        ),
    ]..sort((a, b) => b.score.compareTo(a.score));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The page opens right after the errand is posted, before anybody has
/// offered. The ranking was read then, once, and stayed empty for good: no
/// switch, no distance, and the offers in the order they came.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  const order = ValueKey<String>('offers.sort');
  Finder distance(String id) =>
      find.byKey(ValueKey<String>('offers.distance.$id'));

  Future<_Server> opened(WidgetTester tester) async {
    final server = _Server();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          bootstrapProvider.overrideWith(
            (ref) async => AppBootstrap(
              countryPack: const CountryPack(
                countryCode: 'NG',
                status: CountryStatus.live,
                currencyCode: 'NGN',
                supportedLanguages: <String>['en'],
                defaultLanguage: 'en',
                launchCities: <String>[],
                emergencyNumbers: <EmergencyNumber>[],
                offerTtlSeconds: 600,
                maxNegotiationRounds: 5,
              ),
              featureFlags: const <String, bool>{},
              voiceLanguages: const <String, bool>{},
              minSupportedAppVersion: '0.1.0',
              unreadNotifications: 0,
              serverTime: DateTime.utc(2026, 12, 22),
            ),
          ),
          offerRepositoryProvider.overrideWithValue(server),
          requestDetailProvider('r1').overrideWith(
            (ref) => Stream<JobRequest>.value(
              JobRequest(
                id: 'r1',
                customerId: 'c1',
                categoryId: 'shopping',
                isCustomCategory: false,
                description: 'Water and paper',
                mediaPaths: const <String>[],
                pickup: const PlaceRef(label: 'Lekki'),
                urgency: Urgency.standard,
                status: JobStatus.published,
                createdAt: DateTime(2026, 12, 22),
              ),
            ),
          ),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(child: OffersBoard(requestId: 'r1')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(l10n.offersEmpty), findsOneWidget);
    return server;
  }

  double top(WidgetTester tester, String id) =>
      tester.getTopLeft(find.text('Provider $id')).dy;

  testWidgets('offers that come while the page is open are ranked', (
    tester,
  ) async {
    final server = await opened(tester);
    server.put('far', minor: 900000, km: 12);
    await tester.pumpAndSettle();
    server.put('near', minor: 250000, km: 1);
    await tester.pumpAndSettle();

    expect(find.byKey(order), findsOneWidget);
    expect(distance('far'), findsOneWidget);
    expect(distance('near'), findsOneWidget);
    expect(find.text(l10n.offersFactorBestPrice), findsOneWidget);
    expect(top(tester, 'near'), lessThan(top(tester, 'far')));
  });

  testWidgets('the last ranking stays while the next one is asked for', (
    tester,
  ) async {
    final server = await opened(tester);
    server
      ..put('far', minor: 900000, km: 12)
      ..put('near', minor: 250000, km: 1);
    await tester.pumpAndSettle();

    server
      ..slow = Completer<void>()
      ..put('nearest', minor: 1000000, km: 0.5);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Provider nearest'), findsOneWidget);
    expect(find.byKey(order), findsOneWidget);
    expect(top(tester, 'near'), lessThan(top(tester, 'far')));

    server.slow!.complete();
    await tester.pumpAndSettle();
    expect(distance('nearest'), findsOneWidget);
    expect(top(tester, 'nearest'), lessThan(top(tester, 'near')));
  });
}
