import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/customer/support_page.dart';

import '../support/drive.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// C12: a payment nobody finished in time read "Your payment was declined".
/// A transfer may still be on its way, so somebody whose bank says the money
/// has gone must be told not to pay again.
void main() {
  Future<TestApp> start(WidgetTester tester) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
    );
    await signInThroughUi(tester);
    return app;
  }

  Future<void> pay(WidgetTester tester, TestApp app) async {
    await goTo(tester, app, AppRoutes.customerRequestPayPath('req-6'));
    await tapOn(
      tester,
      find.byWidgetPredicate(
        (Widget w) => w is SButton && w.label.startsWith(l10n.payNow('')),
      ),
    );
    await tester.pump(app.behavior.paymentConfirmDelay);
    await settle(tester);
  }

  testWidgets('a payment that ran out of time is not called declined', (
    tester,
  ) async {
    final app = await start(tester);
    app.behavior.expireNextPayment = true;
    await pay(tester, app);

    expect(find.text(l10n.payExpiredTitle), findsOneWidget);
    expect(find.text(l10n.errPaymentTtlExpired), findsOneWidget);
    expect(find.text(l10n.payExpiredCheckBank), findsOneWidget);
    expect(find.text(l10n.payFailedTitle), findsNothing);
    expect(find.text(l10n.payDeclinedReason), findsNothing);

    await tapOn(tester, find.widgetWithText(SButton, l10n.supportTitle));
    expect(find.byType(SupportPage), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('a declined payment still says so', (tester) async {
    final app = await start(tester);
    app.behavior.failNextPayment = true;
    await pay(tester, app);

    expect(find.text(l10n.payFailedTitle), findsOneWidget);
    expect(find.text(l10n.payDeclinedReason), findsOneWidget);
    expect(find.text(l10n.payExpiredCheckBank), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a goods top-up that ran out of time says so too', (
    tester,
  ) async {
    final app = await start(tester);
    app.database.payments['pay-top-up'] = Payment(
      id: 'pay-top-up',
      jobId: 'req-6',
      amount: const Money(150000, 'NGN'),
      method: PaymentMethod.bankTransfer,
      status: PaymentStatus.failed,
      failureReasonKey: paymentTtlExpiredKey,
      kind: PaymentKind.floatTopUp,
      createdAt: DateTime.now().toUtc(),
    );
    app.database.paymentByJob['req-6'] = 'pay-top-up';
    await goTo(tester, app, AppRoutes.customerRequestPayPath('req-6'));

    expect(find.text(l10n.payExpiredTitle), findsOneWidget);
    expect(find.text(l10n.payTopUpFailedBody), findsOneWidget);
    expect(find.text(l10n.payExpiredCheckBank), findsOneWidget);
    await app.dispose(tester);
  });
}
