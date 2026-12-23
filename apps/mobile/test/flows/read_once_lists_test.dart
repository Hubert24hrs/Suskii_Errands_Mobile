import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/shared/job_card.dart';

import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// As the server answers a worker, who may see the business and not hand out
/// its jobs (`org_assignable_jobs`).
class _ForAWorker extends MockOrganizationRepository {
  _ForAWorker(super.db, super.behavior);

  @override
  Future<List<JobRequest>> getAssignableJobs() async =>
      throw const AppError('ERR_ORG_ROLE_REQUIRED');
}

/// V2: lists were read once and kept until the app restarted or the person
/// pulled them down. A customer's counter lapses in minutes, and a "paid"
/// alert opened the old balance.
void main() {
  Future<TestApp> customer(
    WidgetTester tester, {
    List<Override> overrides = const <Override>[],
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: overrides,
    );
    await signInThroughUi(tester);
    return app;
  }

  Future<TestApp> provider(
    WidgetTester tester, {
    List<Override> overrides = const <Override>[],
  }) async {
    final app = await customer(tester, overrides: overrides);
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    return app;
  }

  Future<void> go(WidgetTester tester, TestApp app, String route) async {
    app.container.read(routerProvider).go(route);
    await settle(tester);
  }

  Future<void> tapTab(WidgetTester tester, String label) async {
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text(label),
      ),
    );
    await settle(tester);
  }

  Offer row(String id, int minor, OfferStatus status, int round) {
    final now = DateTime.now().toUtc();
    return Offer(
      id: id,
      requestId: 'req-feed-1',
      providerId: 'user-ada',
      providerName: 'Adaeze Obi',
      providerRating: 4.8,
      providerTrustLevel: TrustLevel.trusted,
      amount: Money(minor, 'NGN'),
      status: status,
      authorSide: round.isOdd ? UserMode.provider : UserMode.customer,
      round: round,
      createdAt: now.subtract(Duration(minutes: 10 - round)),
      expiresAt: now.add(const Duration(minutes: 10)),
    );
  }

  void providerOffers(TestApp app) => app.database.offers['req-feed-1'] =
      <Offer>[row('offer-f1', 250000, OfferStatus.pending, 1)];

  /// The customer answers from their own phone: the provider's row becomes
  /// history and theirs is the pending one.
  void customerCounters(TestApp app) {
    final counter = row('offer-f1-r2', 220000, OfferStatus.pending, 2);
    app.database.offers['req-feed-1'] = <Offer>[
      row('offer-f1', 250000, OfferStatus.countered, 1),
      counter,
    ];
    app.database.offerEvents.add(counter);
  }

  final countered = find.text(
    l10n.offerCustomerCounteredWith(const Money(220000, 'NGN').format()),
  );

  testWidgets('a counter-offer reaches My offers while it is open', (
    tester,
  ) async {
    final app = await provider(tester);
    providerOffers(app);
    await go(tester, app, AppRoutes.providerOffers);
    expect(find.text(l10n.offerWaitingForCustomer), findsOneWidget);

    customerCounters(app);
    await settle(tester);

    expect(countered, findsOneWidget);
    expect(find.text(l10n.offerWaitingForCustomer), findsNothing);
    expect(find.text(l10n.offerAcceptCounter), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('a counter-offer reaches the open request card on the feed', (
    tester,
  ) async {
    final app = await provider(tester);
    providerOffers(app);
    await go(tester, app, AppRoutes.providerFeed);
    final card = find.byWidgetPredicate(
      (w) => w is JobCard && w.job.id == 'req-feed-1',
    );
    await tester.scrollUntilVisible(
      card,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(card);
    await settle(tester);
    await tester.tap(card);
    await settle(tester);
    expect(find.text(l10n.offerWaitingForCustomer), findsOneWidget);

    customerCounters(app);
    await settle(tester);

    expect(countered, findsOneWidget);
    expect(find.text(l10n.offerAcceptCounter), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('My offers can be pulled down while it is empty', (tester) async {
    final app = await provider(tester);
    app.database.offers.clear();
    await go(tester, app, AppRoutes.providerOffers);
    expect(find.text(l10n.myOffersEmpty), findsOneWidget);
    expect(find.byType(RefreshIndicator), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('Earnings and Jobs are read again each time they are opened', (
    tester,
  ) async {
    final app = await provider(tester);
    await tapTab(tester, l10n.navEarnings);
    final chargeback = find.text(l10n.txnChargeback, skipOffstage: false);
    expect(chargeback, findsNothing);
    await tapTab(tester, l10n.navJobs);
    final finished = find.byWidgetPredicate(
      (w) => w is JobCard && w.job.id == 'req-p5',
      skipOffstage: false,
    );
    expect(finished, findsOneWidget);
    await tapTab(tester, l10n.navFeed);

    // Meanwhile money moves and a job leaves the history.
    app.database.walletTransactions['user-ada']!.add(
      WalletTransaction(
        id: 'txn-new',
        kind: WalletTransactionKind.payout,
        status: WalletTransactionStatus.completed,
        amount: const Money(-500000, 'NGN'),
        descriptionKey: 'txnChargeback',
        createdAt: DateTime.now().toUtc(),
      ),
    );
    app.database.wallets['user-ada'] = const WalletSummary(
      available: Money(123400, 'NGN'),
      pending: Money(0, 'NGN'),
    );
    app.database.requests.remove('req-p5');

    // An alert opens Earnings with `go`, without a tap on the tab.
    await go(tester, app, AppRoutes.providerEarnings);
    expect(chargeback, findsOneWidget);
    expect(find.text(const Money(123400, 'NGN').format()), findsOneWidget);
    await tapTab(tester, l10n.navJobs);
    expect(finished, findsNothing);
    await app.dispose(tester);
  });

  testWidgets('coming back to the app reads the open tab again', (
    tester,
  ) async {
    final app = await provider(tester);
    await tapTab(tester, l10n.navEarnings);
    final available = find.text(const Money(123400, 'NGN').format());
    expect(available, findsNothing);

    for (final state in <AppLifecycleState>[
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    app.database.wallets['user-ada'] = const WalletSummary(
      available: Money(123400, 'NGN'),
      pending: Money(0, 'NGN'),
    );
    for (final state in <AppLifecycleState>[
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settle(tester);

    expect(available, findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('the wallet shows the new balance when it is opened again', (
    tester,
  ) async {
    final app = await customer(tester);
    await go(tester, app, AppRoutes.customerWallet);
    final available = find.text(const Money(123400, 'NGN').format());
    expect(available, findsNothing);
    await go(tester, app, AppRoutes.customerHome);

    app.database.wallets['user-ada'] = const WalletSummary(
      available: Money(123400, 'NGN'),
      pending: Money(0, 'NGN'),
    );
    await go(tester, app, AppRoutes.customerWallet);

    expect(available, findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('Home shows what happened on the request page', (tester) async {
    final app = await customer(tester);
    JobStatus shown() => tester
        .widget<JobCard>(
          find.byWidgetPredicate(
            (w) => w is JobCard && w.job.id == 'req-6',
            skipOffstage: false,
          ),
        )
        .job
        .status;
    expect(shown(), JobStatus.paymentPending);
    unawaited(
      app.container
          .read(routerProvider)
          .push(AppRoutes.customerRequestDetailPath('req-6')),
    );
    await settle(tester);

    final paid = app.database.requests['req-6']!.copyWith(
      status: JobStatus.assigned,
    );
    app.database.requests['req-6'] = paid;
    app.database.jobEvents.add(paid);
    await settle(tester);
    app.container.read(routerProvider).pop();
    await settle(tester);

    expect(shown(), JobStatus.assigned);
    await app.dispose(tester);
  });

  testWidgets('Messages lists a new job when its tab is opened again', (
    tester,
  ) async {
    final app = await customer(tester);
    final offered = app.database.requests['req-1']!;
    await tapTab(tester, l10n.navMessages);
    expect(find.text(offered.description), findsNothing);
    await tapTab(tester, l10n.navHome);

    app.database.requests['req-1'] = offered.copyWith(
      status: JobStatus.assigned,
      providerId: 'provider-musa',
    );
    await tapTab(tester, l10n.navMessages);

    expect(find.text(offered.description), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('a new job to hand out shows when the business page reopens', (
    tester,
  ) async {
    final app = await provider(tester);
    final requests = app.database.requests;
    final waiting = requests.remove('req-org-1')!;
    // The fixture business, with the signed-in provider as its owner.
    final swift = app.database.organizations['org-swift']!;
    app.database.organizations['org-swift'] = swift.copyWith(
      ownerId: app.behavior.currentUserId,
    );
    app.database.orgMembers['org-swift'] = <OrgMember>[
      for (final m in app.database.orgMembers['org-swift']!)
        m.role == BusinessRole.owner
            ? m.copyWith(userId: app.behavior.currentUserId)
            : m,
    ];
    await go(tester, app, AppRoutes.providerOrg);
    final empty = find.text(l10n.orgDispatchEmpty, skipOffstage: false);
    await tester.scrollUntilVisible(
      empty,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(empty, findsOneWidget);
    expect(find.byType(RefreshIndicator), findsOneWidget);
    await go(tester, app, AppRoutes.providerFeed);

    requests['req-org-1'] = waiting;
    await go(tester, app, AppRoutes.providerOrg);

    await tester.scrollUntilVisible(
      find.text(waiting.description),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(empty, findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a worker can pull the business page down too', (tester) async {
    final app = await provider(
      tester,
      overrides: <Override>[
        organizationRepositoryProvider.overrideWith(
          (ref) => _ForAWorker(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
          ),
        ),
      ],
    );
    final swift = app.database.organizations['org-swift']!;
    final members = app.database.orgMembers['org-swift']!;
    final worker = members.indexWhere((m) => m.role == BusinessRole.worker);
    app.database.orgMembers['org-swift'] = <OrgMember>[...members]
      ..[worker] = members[worker].copyWith(userId: app.behavior.currentUserId);
    await go(tester, app, AppRoutes.providerOrg);
    expect(find.text(swift.name), findsOneWidget);

    app.database.organizations['org-swift'] = swift.copyWith(
      name: 'Swift and Sons',
    );
    await tester.fling(
      find.byType(RefreshIndicator),
      const Offset(0, 400),
      1000,
    );
    await settle(tester);

    expect(find.text('Swift and Sons'), findsOneWidget);
    await app.dispose(tester);
  });
}
