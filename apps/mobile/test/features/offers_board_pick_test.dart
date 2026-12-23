import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/features/customer/offers_board.dart';

Offer _offer(String id, String thread, String name, UserMode author) => Offer(
  id: id,
  requestId: 'r1',
  providerId: 'p-$id',
  providerName: name,
  providerRating: 4.5,
  providerTrustLevel: TrustLevel.verified,
  amount: const Money(1300000, 'NGN'),
  status: OfferStatus.pending,
  round: author == UserMode.customer ? 2 : 1,
  createdAt: DateTime(2026, 12, 10),
  authorSide: author,
  threadId: thread,
);

JobRequest _request({String? picked}) => JobRequest(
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
  pickedThreadId: picked,
);

AppBootstrap _boot({required bool askSuskii}) => AppBootstrap(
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
  featureFlags: <String, bool>{'concierge.text': askSuskii},
  voiceLanguages: const <String, bool>{},
  minSupportedAppVersion: '0.1.0',
  unreadNotifications: 0,
  serverTime: DateTime.utc(2026, 12, 22),
);

Future<void> _pump(
  WidgetTester tester, {
  String? picked,
  bool askSuskii = true,
  String firstName = 'Ada Stores',
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        bootstrapProvider.overrideWith(
          (ref) async => _boot(askSuskii: askSuskii),
        ),
        offersProvider('r1').overrideWith(
          (ref) => Stream<List<Offer>>.value(<Offer>[
            _offer('a', 't-a', firstName, UserMode.customer),
            _offer('b', 't-b', 'Bola Errands', UserMode.provider),
          ]),
        ),
        rankedOffersProvider('r1').overrideWith((ref) async => <RankedOffer>[]),
        requestDetailProvider('r1').overrideWith(
          (ref) => Stream<JobRequest>.value(_request(picked: picked)),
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
  await tester.pump();
  await tester.pump();
}

void main() {
  testWidgets('a picked bid holds the others and offers Choose another', (
    tester,
  ) async {
    await _pump(tester, picked: 't-a');
    expect(find.byKey(const ValueKey<String>('offers.picked')), findsOneWidget);
    expect(find.textContaining('Ada Stores'), findsWidgets);
    expect(
      find.byKey(const ValueKey<String>('offers.chooseAnother')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('offers.onHold.b')),
      findsOneWidget,
    );
  });

  // 2026-12-23, on staging: "You're negotiating with ."
  testWidgets('a picked bid without a name is from this provider', (
    tester,
  ) async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    await _pump(tester, picked: 't-a', firstName: '');
    expect(
      find.text(l10n.offersPickedBanner(l10n.offersUnnamedInText)),
      findsOneWidget,
    );
  });

  testWidgets('with nothing picked every bid is open', (tester) async {
    await _pump(tester);
    expect(find.byKey(const ValueKey<String>('offers.picked')), findsNothing);
    expect(find.byKey(const ValueKey<String>('offers.onHold.b')), findsNothing);
  });

  // C8, D3: while it is switched off the server refuses every conversation.
  testWidgets('Ask Suskii is offered only while it is on', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    await _pump(tester);
    expect(find.text(l10n.offersAskConcierge), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await _pump(tester, askSuskii: false);
    expect(find.textContaining('Bola Errands'), findsWidgets);
    expect(find.text(l10n.offersAskConcierge), findsNothing);
  });
}
