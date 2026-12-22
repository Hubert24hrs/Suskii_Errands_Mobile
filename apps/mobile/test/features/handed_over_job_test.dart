import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/shared/job_card.dart';

import '../support/drive.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// V4: a business hands an accepted errand to one of its workers, who saw it
/// neither among their jobs nor in their history.
void main() {
  Future<TestApp> provider(WidgetTester tester) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      size: const Size(390, 4000),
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
}
