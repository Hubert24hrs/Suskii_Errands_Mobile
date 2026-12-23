import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/features/customer/offers_board.dart';

/// Finding 30: everybody started with "0.0 (0 ratings)" and "100% of jobs
/// completed", which says a lot about somebody nobody has tried yet.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  // Every provider's level is the first one: nothing raises it yet.
  Offer offer(
    String id, {
    double rating = 0,
    int? ratings,
    int? jobs,
    String? name,
  }) => Offer(
    id: id,
    requestId: 'r1',
    providerId: 'p-$id',
    providerName: name ?? 'Provider $id',
    providerRating: rating,
    providerTrustLevel: TrustLevel.new_,
    amount: const Money(1300000, 'NGN'),
    status: OfferStatus.pending,
    round: 1,
    createdAt: DateTime(2026, 12, 10),
    threadId: 't-$id',
    providerRatingCount: ratings,
    providerJobsCompleted: jobs,
  );

  RankedOffer ranking(
    String id, {
    double rating = 0,
    int ratings = 0,
    double completion = 1,
    int compared = 1,
  }) => RankedOffer(
    offerId: id,
    providerId: 'p-$id',
    displayName: 'Provider $id',
    amount: const Money(1300000, 'NGN'),
    score: 0.5,
    ratingAvg: rating,
    ratingCount: ratings,
    completionRate: completion,
    factors: RankedOfferFactors(
      cheapest: false,
      newProvider: ratings == 0,
      offersCompared: compared,
    ),
  );

  Future<void> pump(WidgetTester tester, Offer one, RankedOffer? ranked) async {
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
          offersProvider('r1')
              .overrideWith((ref) => Stream<List<Offer>>.value(<Offer>[one])),
          rankedOffersProvider('r1')
              .overrideWith((ref) async => <RankedOffer>[?ranked]),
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
                status: JobStatus.negotiating,
                createdAt: DateTime(2026, 12, 10),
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
  }

  testWidgets('a provider without jobs or ratings is said to be new', (
    tester,
  ) async {
    // The platform's average, which the server sends without a rating.
    await pump(
      tester,
      offer('a', rating: 4.5, ratings: 0, jobs: 0),
      ranking('a', rating: 4.5),
    );
    expect(find.text(l10n.offersNoJobsYet), findsOneWidget);
    expect(find.byIcon(Icons.star_rounded), findsNothing);
    expect(find.textContaining('4.5'), findsNothing);
    expect(find.textContaining('rating'), findsNothing);
    expect(find.textContaining('%'), findsNothing);
    // One offer is compared with nothing.
    expect(find.textContaining('Compared with'), findsNothing);
  });

  testWidgets('one with a record shows it', (tester) async {
    await pump(
      tester,
      offer('a', rating: 4.7, ratings: 1, jobs: 12),
      ranking('a', rating: 4.7, ratings: 1, completion: 0.95, compared: 3),
    );
    expect(find.text('12 jobs done'), findsOneWidget);
    expect(find.text('4.7 (1 rating)'), findsOneWidget);
    expect(find.text(l10n.offersCompletionRate(95)), findsOneWidget);
    expect(find.byIcon(Icons.star_rounded), findsOneWidget);
    // Three on the table, this one among them.
    expect(find.text('Compared with 2 other offers'), findsOneWidget);
    expect(find.text(l10n.offersNoJobsYet), findsNothing);
    expect(find.text(l10n.trustLevelNew), findsNothing);
  });

  testWidgets('an offer the customer countered keeps its record', (
    tester,
  ) async {
    await pump(tester, offer('a', rating: 4.7, ratings: 9, jobs: 1), null);
    expect(find.text('4.7 (9 ratings)'), findsOneWidget);
    expect(find.text('1 job done'), findsOneWidget);
    expect(find.textContaining('%'), findsNothing);
  });

  testWidgets('one without a name is not a card with nobody on it', (
    tester,
  ) async {
    await pump(tester, offer('a', name: ' '), null);
    expect(find.text(l10n.offersUnnamed), findsOneWidget);
  });

  testWidgets('and nothing is claimed when their card cannot be read', (
    tester,
  ) async {
    await pump(tester, offer('a'), ranking('a'));
    expect(find.text(l10n.offersNoJobsYet), findsNothing);
    expect(find.textContaining('done'), findsNothing);
    expect(find.textContaining('%'), findsNothing);
    expect(find.textContaining('New'), findsNothing);
  });
}
