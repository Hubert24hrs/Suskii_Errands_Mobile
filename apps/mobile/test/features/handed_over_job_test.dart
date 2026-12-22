import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/device_location.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/shared/job_card.dart';

import '../support/drive.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// A phone that counts who asks where it is all the time.
class _Watched implements DeviceLocation {
  int watches = 0;

  @override
  Future<bool> canAsk() async => false;

  @override
  Stream<LiveFix> watch({int distanceFilter = 20}) {
    watches++;
    return const Stream<LiveFix>.empty();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// V4: a business hands an accepted errand to one of its workers, who saw it
/// neither among their jobs nor in their history.
void main() {
  Future<TestApp> provider(WidgetTester tester, {DeviceLocation? phone}) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      size: const Size(390, 4000),
      overrides: <Override>[
        if (phone != null) deviceLocationProvider.overrideWithValue(phone),
      ],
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

  testWidgets('the worker finds it among their jobs and opens it', (
    tester,
  ) async {
    final app = await provider(tester);
    app.database.requests['req-org-1'] = app.database.requests['req-org-1']!
        .copyWith(status: JobStatus.assigned, workerId: 'user-ada');

    await goTo(tester, app, AppRoutes.providerJobs);
    await tapOn(
      tester,
      find.byWidgetPredicate((w) => w is JobCard && w.job.id == 'req-org-1'),
    );

    // The first step is theirs to take, and the money is not theirs.
    expect(find.text(l10n.jobActionStartJourney), findsOneWidget);
    expect(find.text(l10n.jobHandedToYouNote), findsOneWidget);
    expect(find.text(l10n.jobEarningsNet), findsNothing);
    await app.dispose(tester);
  });

  // The server reimburses the business (`release_item_float` credits the
  // job's provider), and the card promised the worker the money.
  testWidgets('the worker is told that the goods money goes to the business', (
    tester,
  ) async {
    const job = 'req-org-1';
    const float = Money(2000000, 'NGN');
    const spent = Money(1800000, 'NGN');
    const none = ItemFloat(jobId: job, float: float);
    final filed = none.copyWith(
      spent: spent,
      submittedAt: DateTime.now().toUtc(),
    );
    final app = await provider(tester);
    Future<void> shows(JobStatus status, ItemFloat goods, String words) async {
      app.database.requests[job] = app.database.requests[job]!.copyWith(
        status: status,
        workerId: 'user-ada',
        itemFloat: float,
      );
      app.database.itemFloats[job] = goods;
      app.database.jobEvents.add(app.database.requests[job]!);
      app.database.itemFloatEvents.add(job);
      await settle(tester);
      expect(find.text(words), findsOneWidget, reason: status.name);
      for (final promise in <String>[
        'You are reimbursed',
        'you are reimbursed',
        'you have not been reimbursed',
        'get that money back',
      ]) {
        expect(find.textContaining(promise), findsNothing, reason: words);
      }
    }

    await goTo(tester, app, AppRoutes.providerJobExecutionPath(job));
    await shows(JobStatus.confirmed, none, l10n.goodsWorkerIntroConfirmed);
    await shows(
      JobStatus.completedByProvider,
      filed,
      l10n.goodsWorkerAwaitingApproval,
    );
    await shows(
      JobStatus.completedByProvider,
      filed.copyWith(
        spent: float,
        topUp: FloatTopUp(
          id: 'top-up-1',
          jobId: job,
          float: float,
          spent: const Money(2500000, 'NGN'),
          amount: const Money(500000, 'NGN'),
          status: FloatTopUpStatus.declined,
          respondBy: DateTime.now().toUtc(),
          createdAt: DateTime.now().toUtc(),
        ),
      ),
      l10n.goodsWorkerTopUpUnpaid(
        float.format(),
        const Money(500000, 'NGN').format(),
      ),
    );
    await shows(
      JobStatus.confirmed,
      filed.copyWith(approvedAt: DateTime.now().toUtc(), reimbursed: spent),
      l10n.goodsWorkerReleased(spent.format()),
    );
    await shows(JobStatus.inProgress, none, l10n.goodsWorkerIntro);

    // Before they ask the customer for more, too.
    await tapOn(tester, find.byKey(const Key('goods-file-receipt')));
    await enterInto(tester, l10n.goodsSpentLabel, '25000');
    expect(
      find.text(l10n.goodsWorkerOverFloatNote(float.format())),
      findsOneWidget,
    );
    expect(find.textContaining('you are reimbursed'), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('somebody doing their own errand sees what they receive', (
    tester,
  ) async {
    final app = await provider(tester);
    app.database.requests['req-p1'] = app.database.requests['req-p1']!.copyWith(
      status: JobStatus.assigned,
      workerId: 'user-ada',
    );
    await goTo(tester, app, AppRoutes.providerJobExecutionPath('req-p1'));
    expect(find.text(l10n.jobEarningsNet), findsOneWidget);
    expect(find.text(l10n.jobHandedToYouNote), findsNothing);
    await app.dispose(tester);
  });

  // The customer's map follows the phone of whoever opens an errand that is
  // under way, so it has to be the person on the way.
  Future<int> watchesOf(WidgetTester tester, {String? workerId}) async {
    final phone = _Watched();
    final app = await provider(tester, phone: phone);
    final own = app.database.requests['req-p1']!;
    expect(own.providerId, 'user-ada');
    app.database.requests['req-p1'] = own.copyWith(
      status: JobStatus.enRoute,
      workerId: workerId,
    );
    await goTo(tester, app, AppRoutes.providerJobExecutionPath('req-p1'));
    await app.dispose(tester);
    return phone.watches;
  }

  testWidgets('somebody on the way is on the map of the customer', (
    tester,
  ) async {
    expect(await watchesOf(tester), 1);
  });

  testWidgets('a business owner who looks at the job of a worker is not', (
    tester,
  ) async {
    expect(await watchesOf(tester, workerId: 'user-chidi'), 0);
  });
}
