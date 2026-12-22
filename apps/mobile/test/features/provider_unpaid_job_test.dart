import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/labels.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/drive.dart';
import '../support/harness.dart';

/// V12: an accepted offer led to a page of grey bars that never loaded, since
/// a provider may read the request only after the payment.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  const id = 'req-feed-1';
  final price = const Money(250000, 'NGN').format();
  const words = 'Deliver a small package from VI to Lekki.';
  const address = 'Adeola Odeku St, VI';

  Future<TestApp> accepted(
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
    app.database.requests[id] = app.database.requests[id]!.copyWith(
      status: JobStatus.agreed,
      providerId: 'user-ada',
      agreedPrice: const Money(250000, 'NGN'),
    );
    app.database.offers
      ..clear()
      ..[id] = <Offer>[
        Offer(
          id: 'offer-f1',
          requestId: id,
          providerId: 'user-ada',
          providerName: 'Adaeze Obi',
          providerRating: 4.8,
          providerTrustLevel: TrustLevel.trusted,
          amount: const Money(250000, 'NGN'),
          status: OfferStatus.accepted,
          round: 1,
          createdAt: DateTime.now().toUtc(),
        ),
      ];
    return app;
  }

  /// The customer's side moves the errand on.
  Future<void> becomes(
    WidgetTester tester,
    TestApp app,
    JobStatus status,
  ) async {
    final moved = app.database.requests[id]!.copyWith(status: status);
    app.database.requests[id] = moved;
    app.database.jobEvents.add(moved);
    await settle(tester);
  }

  testWidgets('an accepted offer opens a page that says what comes next', (
    tester,
  ) async {
    final app = await accepted(tester, textScale: 2);
    await goTo(tester, app, AppRoutes.providerOffers);
    expect(find.text(l10n.jobAcceptedCustomerPays), findsOneWidget);
    await tapOn(tester, find.text(l10n.offerOpenJob));

    expect(find.byType(SSkeletonListTile), findsNothing);
    expect(find.text(l10n.jobAcceptedCustomerPays), findsOneWidget);
    expect(find.text(jobStatusLabel(l10n, JobStatus.agreed)), findsOneWidget);
    await reveal(tester, find.text(price));
    await reveal(tester, find.text(words));
    expect(find.text(address), findsNothing);
    expect(tester.takeException(), isNull);

    // The payment shows on the page that is already open.
    await becomes(tester, app, JobStatus.assigned);
    await reveal(tester, find.text(address));
    expect(find.text(l10n.jobAcceptedCustomerPays), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('it is among the jobs, with the same words', (tester) async {
    final app = await accepted(tester);
    await goTo(tester, app, AppRoutes.providerJobs);
    await reveal(tester, find.text(l10n.jobAcceptedCustomerPays));
    expect(find.text(words), findsOneWidget);
    expect(find.text(address), findsNothing);
    await tapOn(tester, find.text(words));
    expect(find.text(l10n.detailAgreedPriceLabel), findsOneWidget);
    expect(find.text(price), findsWidgets);
    await app.dispose(tester);
  });

  testWidgets('a customer who changed their mind leaves no grey bars', (
    tester,
  ) async {
    final app = await accepted(
      tester,
      overrides: <Override>[
        // Cancelled before the payment, the request never opens.
        requestDetailProvider.overrideWith(
          (ref, _) =>
              Stream<JobRequest>.fromFuture(Completer<JobRequest>().future),
        ),
      ],
    );
    app.database.requests[id] = app.database.requests[id]!.copyWith(
      status: JobStatus.cancelled,
    );
    await goTo(tester, app, AppRoutes.providerOffers);
    expect(find.text(l10n.jobErrandCancelled), findsOneWidget);
    expect(find.text(l10n.offerOpenJob), findsNothing);

    // From an alert about it, which stays in the list.
    await goTo(tester, app, AppRoutes.providerJobExecutionPath(id));
    expect(find.text(l10n.jobErrandCancelled), findsOneWidget);
    expect(find.byType(SSkeletonListTile), findsNothing);
    await app.dispose(tester);
  });
}
