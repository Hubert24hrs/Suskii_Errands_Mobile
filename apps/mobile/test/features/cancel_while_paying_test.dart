import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/router.dart';

import '../support/drive.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// C11: Cancel was offered while a payment was open, and the server's refusal
/// read as if the job could never be cancelled again.
void main() {
  Future<TestApp> start(WidgetTester tester) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
    );
    await signInThroughUi(tester);
    return app;
  }

  testWidgets('the job says when it can be cancelled again', (tester) async {
    final app = await start(tester);
    // req-6 has a payment open.
    await goTo(tester, app, AppRoutes.customerRequestDetailPath('req-6'));
    await reveal(tester, find.text(l10n.payOpenNoCancel));
    expect(find.text(l10n.detailCancel), findsNothing);

    // Nobody paid: the window closed and the job went back.
    final agreed = app.database.requests['req-6']!.copyWith(
      status: JobStatus.agreed,
    );
    app.database.requests['req-6'] = agreed;
    app.database.jobEvents.add(agreed);
    await settle(tester);
    await reveal(tester, find.text(l10n.detailCancel));
    expect(find.text(l10n.payOpenNoCancel), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('so does the payment page, for the job and not for a top-up', (
    tester,
  ) async {
    final app = await start(tester);
    app.behavior.paymentConfirmDelay = const Duration(minutes: 1);
    await goTo(tester, app, AppRoutes.customerRequestPayPath('req-6'));
    expect(find.text(l10n.payOpenNoCancel), findsNothing);
    await tapOn(
      tester,
      find.byWidgetPredicate(
        (Widget w) => w is SButton && w.label.startsWith(l10n.payNow('')),
      ),
    );
    await reveal(tester, find.text(l10n.payOpenNoCancel));

    // Paying for more goods has nothing to do with cancelling the job.
    final open = app.database.payments[app.database.paymentByJob['req-6']]!;
    final topUp = open.copyWith(kind: PaymentKind.floatTopUp);
    app.database.payments[open.id] = topUp;
    app.database.paymentEvents.add(topUp);
    await settle(tester);
    expect(find.text(l10n.payTopUpBody), findsOneWidget);
    expect(find.text(l10n.payOpenNoCancel), findsNothing);
    // The mock's own confirmation, so that its timer does not outlive the test.
    await tester.pump(const Duration(minutes: 1));
    await settle(tester);
    await app.dispose(tester);
  });
}
