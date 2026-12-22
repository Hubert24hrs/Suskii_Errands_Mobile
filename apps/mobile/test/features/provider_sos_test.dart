import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/customer/sos_sheet.dart';

import '../support/drive.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// The server took an SOS from either side of an errand all along; only the
/// customer had the button (the owner's decision of 2026-12-15).
void main() {
  const job = 'req-3';

  Future<TestApp> onJob(WidgetTester tester, JobStatus status) async {
    final app = await TestApp.pump(tester);
    await signInThroughUi(tester);
    app.database.requests[job] = app.database.requests[job]!.copyWith(
      providerId: app.behavior.currentUserId,
      status: status,
    );
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    await goTo(tester, app, AppRoutes.providerJobExecutionPath(job));
    return app;
  }

  testWidgets('the provider sends an SOS from the job page', (tester) async {
    final app = await onJob(tester, JobStatus.inProgress);
    await tester.tap(find.byTooltip(l10n.sosButton));
    await settle(tester);
    expect(find.byType(SosSheet), findsOneWidget);
    expect(find.text(l10n.sosCallFirst), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('sos.send')));
    // The send waits five seconds at most for a position; this phone has none.
    await settle(tester, timeout: const Duration(seconds: 6));
    expect(find.text(l10n.sosActiveTitle), findsOneWidget);
    final alert = app.database.sosAlerts.values.singleWhere(
      (SosAlert a) => a.jobId == job,
    );
    expect(alert.triggeredBy, app.behavior.currentUserId);
    await app.dispose(tester);
  });

  for (final (JobStatus status, Matcher there) in <(JobStatus, Matcher)>[
    (JobStatus.assigned, findsOneWidget),
    (JobStatus.completedByProvider, findsOneWidget),
    (JobStatus.confirmed, findsNothing),
    (JobStatus.cancelled, findsNothing),
  ]) {
    testWidgets('the button on a job that is ${status.name}', (tester) async {
      final app = await onJob(tester, status);
      expect(find.byTooltip(l10n.sosButton), there);
      await app.dispose(tester);
    });
  }
}
