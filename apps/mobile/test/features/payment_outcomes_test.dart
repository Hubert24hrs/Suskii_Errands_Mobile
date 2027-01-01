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

  // 2026-12-25: whoever chose a bank transfer and then could not make it
  // waited half an hour for another way to pay. The gateway's page can offer
  // others, but none that is worth a promise beside a card.
  testWidgets('an open payment says how to pay another way, unless by card', (
    tester,
  ) async {
    final app = await start(tester);
    app.behavior.paymentConfirmDelay = const Duration(minutes: 1);
    await goTo(tester, app, AppRoutes.customerRequestPayPath('req-6'));
    await tapOn(tester, find.text(l10n.payMethodBankTransfer));
    await tapOn(
      tester,
      find.byWidgetPredicate(
        (Widget w) => w is SButton && w.label.startsWith(l10n.payNow('')),
      ),
    );
    await reveal(tester, find.text(l10n.payChangeMethodHint));

    final open = app.database.payments[app.database.paymentByJob['req-6']]!;
    expect(open.method, PaymentMethod.bankTransfer);
    for (final (PaymentMethod method, Matcher hint)
        in <(PaymentMethod, Matcher)>[
          (PaymentMethod.card, findsNothing),
          (PaymentMethod.ussd, findsOneWidget),
          (PaymentMethod.card, findsNothing),
          (PaymentMethod.mobileMoney, findsOneWidget),
        ]) {
      final other = open.copyWith(method: method);
      app.database.payments[open.id] = other;
      app.database.paymentEvents.add(other);
      await settle(tester);
      expect(find.text(l10n.payOpenCheckout), findsOneWidget);
      expect(find.text(l10n.payChangeMethodHint), hint, reason: method.name);
    }
    // The mock's own confirmation, so that its timer does not outlive the test.
    await tester.pump(const Duration(minutes: 1));
    await settle(tester);
    await app.dispose(tester);
  });

  // The gateway's page offers several ways to pay, so a card can be declined
  // while a transfer from the same page is on its way (ADR-0068).
  testWidgets('a declined payment says so, and when not to pay again', (
    tester,
  ) async {
    final app = await start(tester);
    app.behavior.failNextPayment = true;
    await pay(tester, app);

    expect(find.text(l10n.payFailedTitle), findsOneWidget);
    expect(find.text(l10n.payDeclinedReason), findsOneWidget);
    expect(find.text(l10n.payExpiredTitle), findsNothing);
    expect(find.text(l10n.payExpiredCheckBank), findsOneWidget);

    await tapOn(tester, find.widgetWithText(SButton, l10n.supportTitle));
    expect(find.byType(SupportPage), findsOneWidget);
    await app.dispose(tester);
  });

  // 2027-01-01: the server sends money back whole that arrives for a provider
  // who may not work any more, and takes no new payment for them.
  testWidgets('money for a provider who may not work is said to go back', (
    tester,
  ) async {
    final app = await start(tester);
    app.behavior.paymentConfirmDelay = const Duration(minutes: 1);
    await goTo(tester, app, AppRoutes.customerRequestPayPath('req-6'));
    await tapOn(
      tester,
      find.byWidgetPredicate(
        (Widget w) => w is SButton && w.label.startsWith(l10n.payNow('')),
      ),
    );
    app.behavior.providerMayNotWork = true;
    await tester.pump(const Duration(minutes: 1));
    await settle(tester);

    expect(find.text(l10n.payGoesBackTitle), findsOneWidget);
    expect(find.text(l10n.payGoesBackBody), findsOneWidget);
    expect(find.text(l10n.refundTimes), findsOneWidget);
    expect(find.text(l10n.payProviderGone), findsOneWidget);
    for (final not in <String>[
      l10n.payFailedTitle,
      l10n.payDeclinedReason,
      l10n.payExpiredTitle,
      l10n.payExpiredCheckBank,
    ]) {
      expect(find.text(not), findsNothing, reason: not);
    }
    await app.dispose(tester);
  });

  testWidgets('a provider who may not work cannot be paid for', (tester) async {
    final app = await start(tester);
    app.behavior.providerMayNotWork = true;
    await goTo(tester, app, AppRoutes.customerRequestPayPath('req-6'));

    expect(find.text(l10n.errOfferNotActive), findsOneWidget);
    expect(find.text(l10n.payProviderGone), findsOneWidget);
    expect(find.text(l10n.payGoesBackTitle), findsNothing);
    final pay = tester.widgetList<SButton>(
      find.byWidgetPredicate(
        (Widget w) => w is SButton && w.label.startsWith(l10n.payNow('')),
      ),
    );
    expect(pay.every((SButton b) => b.onPressed == null), isTrue);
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
