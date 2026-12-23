import 'dart:async';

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
import 'package:suskii_mobile/features/provider/provider_jobs_page.dart';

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
  final grey = find.byType(SSkeletonListTile);
  final notTheirs = find.text(l10n.jobNotAmongYours);

  /// The answer to a provider who may not read the request, whatever is why.
  Override unreadable() => requestDetailProvider.overrideWith(
    (ref, _) =>
        Stream<JobRequest>.error(const AppError(ErrorCodes.requestNotFound)),
  );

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

  // B15: the customer may block whoever they chose, and pay them after that.
  testWidgets('blocked after the yes, the errand is still theirs to do', (
    tester,
  ) async {
    final app = await accepted(tester);
    app.database.blocks.add(('user-chidi', 'user-ada'));
    await goTo(tester, app, AppRoutes.providerJobs);
    await reveal(tester, find.text(l10n.jobAcceptedCustomerPays));
    await goTo(tester, app, AppRoutes.providerOffers);
    expect(find.text(words), findsOneWidget);
    await tapOn(tester, find.text(l10n.offerOpenJob));
    expect(grey, findsNothing);
    expect(find.text(l10n.jobAcceptedCustomerPays), findsOneWidget);

    await becomes(tester, app, JobStatus.assigned);
    await reveal(tester, find.text(address));
    await app.dispose(tester);
  });

  testWidgets('a link to an errand they have no part in leads back', (
    tester,
  ) async {
    final app = await accepted(tester, textScale: 2);
    // From an old alert, over a list that was read and will say the same.
    await goTo(tester, app, AppRoutes.providerOffers);
    unawaited(
      app.container
          .read(routerProvider)
          .push(AppRoutes.providerJobExecutionPath('req-gone')),
    );
    await settle(tester);
    expect(grey, findsNothing);
    expect(notTheirs, findsOneWidget);
    expect(find.text(l10n.jobNotAmongYoursWhy), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Another errand of theirs waits for its payment, so the list is read
    // again every 15 seconds. The words stay while it is.
    app.behavior.latency = const Duration(milliseconds: 300);
    for (var i = 0; i < 80; i++) {
      await tester.pump(const Duration(milliseconds: 250));
      expect(notTheirs, findsOneWidget);
    }

    await tapOn(tester, find.widgetWithText(SButton, l10n.myJobsTitle));
    expect(find.byType(ProviderJobsPage), findsOneWidget);
    await app.dispose(tester);
  });

  for (final status in <JobStatus>[JobStatus.negotiating, JobStatus.closed]) {
    testWidgets('an offer on it is no job while it is ${status.name}', (
      tester,
    ) async {
      final app = await accepted(tester, overrides: <Override>[unreadable()]);
      app.database.requests[id] = app.database.requests[id]!.copyWith(
        status: status,
        providerId: status == JobStatus.closed ? 'provider-musa' : null,
      );
      await goTo(tester, app, AppRoutes.providerJobExecutionPath(id));
      expect(grey, findsNothing);
      expect(notTheirs, findsOneWidget);
      await app.dispose(tester);
    });
  }

  testWidgets('just paid for, it is waited for', (tester) async {
    final app = await accepted(tester, overrides: <Override>[unreadable()]);
    app.database.requests[id] = app.database.requests[id]!.copyWith(
      status: JobStatus.assigned,
    );
    await goTo(tester, app, AppRoutes.providerJobExecutionPath(id));
    expect(notTheirs, findsNothing);
    expect(grey, findsWidgets);
    await app.dispose(tester);
  });

  // The offer on a handed over job is the business's, so the worker's own list
  // says nothing of it.
  testWidgets('a worker is told nothing wrong while their job loads', (
    tester,
  ) async {
    final read = StreamController<JobRequest>();
    addTearDown(read.close);
    final app = await accepted(
      tester,
      overrides: <Override>[
        requestDetailProvider.overrideWith((ref, _) => read.stream),
      ],
    );
    app.database.offers.clear();
    await goTo(tester, app, AppRoutes.providerJobExecutionPath(id));
    expect(notTheirs, findsNothing);
    expect(grey, findsWidgets);

    read.add(
      app.database.requests[id]!.copyWith(
        status: JobStatus.assigned,
        providerId: 'provider-musa',
        workerId: 'user-ada',
      ),
    );
    await settle(tester);
    await reveal(tester, find.text(address));
    await app.dispose(tester);
  });

  testWidgets('My offers from before the yes are not believed', (tester) async {
    final app = await accepted(tester);
    final agreed = app.database.requests[id]!;
    app.database.requests[id] = agreed.copyWith(
      status: JobStatus.negotiating,
      providerId: null,
    );
    await goTo(tester, app, AppRoutes.providerOffers);

    // The customer says yes, and the alert about it is tapped before the page
    // behind it has looked again.
    app.database.requests[id] = agreed;
    app.behavior.latency = const Duration(milliseconds: 300);
    unawaited(
      app.container
          .read(routerProvider)
          .push(AppRoutes.providerJobExecutionPath(id)),
    );
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 25));
      expect(notTheirs, findsNothing);
    }
    await settle(tester);
    expect(find.text(l10n.jobAcceptedCustomerPays), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('offers that cannot be read are asked for again', (tester) async {
    var down = true;
    final app = await accepted(
      tester,
      overrides: <Override>[
        unreadable(),
        myOfferRequestsProvider.overrideWith(
          (ref) async => down
              ? throw const AppError(ErrorCodes.unknown)
              : const <String, OfferRequest>{},
        ),
      ],
    );
    await goTo(tester, app, AppRoutes.providerJobExecutionPath(id));
    await settle(tester, timeout: const Duration(minutes: 1));
    expect(grey, findsNothing);
    expect(notTheirs, findsNothing);

    down = false;
    await tapOn(tester, find.text(l10n.actionRetry));
    expect(notTheirs, findsOneWidget);
    await app.dispose(tester);
  });
}
