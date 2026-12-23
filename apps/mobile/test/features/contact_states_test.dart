import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/drive.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// C18: Message, Call and the PIN card were on screen from the agreed price
/// on, and every tap was refused until the provider was on the job.
void main() {
  Future<TestApp> start(WidgetTester tester) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      // The whole page at once: what is missing is missing, not further down.
      size: const Size(390, 4000),
    );
    await signInThroughUi(tester);
    return app;
  }

  Future<void> become(
    WidgetTester tester,
    TestApp app,
    String jobId,
    JobStatus status, {
    DateTime? finishedAt,
  }) async {
    final job = app.database.requests[jobId]!.copyWith(
      status: status,
      finishedAt: finishedAt,
    );
    app.database.requests[jobId] = job;
    app.database.jobEvents.add(job);
    await settle(tester);
  }

  void shows(Finder finder, {required bool when, required JobStatus status}) =>
      expect(finder, when ? findsOneWidget : findsNothing, reason: '$status');

  final chat = find.widgetWithText(SButton, l10n.detailChat);
  final call = find.widgetWithText(SButton, l10n.detailCall);
  final sos = find.byTooltip(l10n.sosButton);
  Finder pin(HandoverPinKind kind) =>
      find.byKey(ValueKey<String>('handover-pin-${kind.name}'));

  testWidgets('the customer sees what the server would answer', (tester) async {
    final app = await start(tester);
    final now = DateTime.now().toUtc();
    await goTo(tester, app, AppRoutes.customerRequestDetailPath('req-2'));

    for (final (status, finishedAt, contact, pickup, delivery, help)
        in <(JobStatus, DateTime?, bool, bool, bool, bool)>[
          (JobStatus.agreed, null, false, false, false, true),
          (JobStatus.paymentPending, null, false, false, false, true),
          (JobStatus.paidHeld, null, false, false, false, true),
          (JobStatus.assigned, null, true, true, true, true),
          (JobStatus.arrived, null, true, true, true, true),
          // The pickup PIN has started the work: only the other one is left.
          (JobStatus.inProgress, null, true, false, true, true),
          (JobStatus.completedByProvider, null, true, false, false, true),
          (JobStatus.disputed, null, true, false, false, true),
          (JobStatus.confirmed, now, true, false, false, false),
          (
            JobStatus.settled,
            now.subtract(const Duration(hours: 25)),
            false,
            false,
            false,
            false,
          ),
        ]) {
      await become(tester, app, 'req-2', status, finishedAt: finishedAt);
      shows(chat, when: contact, status: status);
      shows(call, when: contact, status: status);
      shows(pin(HandoverPinKind.pickup), when: pickup, status: status);
      shows(pin(HandoverPinKind.delivery), when: delivery, status: status);
      shows(sos, when: help, status: status);
    }
    await app.dispose(tester);
  });

  testWidgets('so does the provider', (tester) async {
    final app = await start(tester);
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    await goTo(tester, app, AppRoutes.providerJobExecutionPath('req-p1'));
    for (final (status, contact) in <(JobStatus, bool)>[
      (JobStatus.paidHeld, false),
      (JobStatus.assigned, true),
      (JobStatus.completedByProvider, true),
      (JobStatus.disputed, true),
    ]) {
      await become(tester, app, 'req-p1', status);
      shows(chat, when: contact, status: status);
      shows(call, when: contact, status: status);
    }
    await app.dispose(tester);
  });

  testWidgets('Messages lists a job once there is a conversation', (
    tester,
  ) async {
    final app = await start(tester);
    // req-6 has a provider and a price, and is not paid for yet.
    final waiting = find.text(app.database.requests['req-6']!.description);
    await goTo(tester, app, AppRoutes.customerMessages);
    expect(
      find.text(app.database.requests['req-2']!.description),
      findsOneWidget,
    );
    expect(waiting, findsNothing);

    await become(tester, app, 'req-6', JobStatus.assigned);
    app.container.invalidate(activeJobsProvider);
    await settle(tester);
    expect(waiting, findsOneWidget);
    await app.dispose(tester);
  });
}
