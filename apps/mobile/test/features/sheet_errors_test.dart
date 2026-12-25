import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/features/customer/open_dispute_sheet.dart';
import 'package:suskii_mobile/features/customer/settings_page.dart';
import 'package:suskii_mobile/features/customer/support_page.dart';
import 'package:suskii_mobile/features/customer/wallet_page.dart';
import 'package:suskii_mobile/features/provider/feed_request_sheet.dart';
import 'package:suskii_mobile/features/provider/provider_tools_page.dart';
import 'package:suskii_mobile/features/shared/payout_accounts_page.dart';

import '../support/drive.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// B9: these sheets said "refused" in a toast on the page behind them, so the
/// button looked dead.
void main() {
  Future<TestApp> provider(
    WidgetTester tester, {
    Size size = kPhoneSize,
    double textScale = 1,
  }) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
    );
    await signInThroughUi(tester);
    await app.run(
      tester,
      () => app.container
          .read(modeControllerProvider.notifier)
          .switchMode(UserMode.provider),
    );
    tester.view.physicalSize = size;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    await settle(tester);
    return app;
  }

  Offer offer({required bool customersTurn}) {
    final now = DateTime.now().toUtc();
    return Offer(
      id: 'offer-f1',
      requestId: 'req-feed-1',
      providerId: 'user-ada',
      providerName: 'Adaeze Obi',
      providerRating: 4.8,
      providerTrustLevel: TrustLevel.trusted,
      amount: const Money(220000, 'NGN'),
      status: OfferStatus.pending,
      authorSide: customersTurn ? UserMode.provider : UserMode.customer,
      round: 2,
      createdAt: now,
      expiresAt: now.add(const Duration(minutes: 10)),
    );
  }

  BuildContext page(WidgetTester tester) =>
      tester.element(find.byType(Scaffold).last);

  final sheet = find.byType(BottomSheet);
  Finder onSheet(Finder what) => find.descendant(of: sheet, matching: what);

  /// How each sheet is opened, filled in, and which button sends it.
  final sheets =
      <
        String,
        ({
          void Function(BuildContext, TestApp) open,
          Map<String, String> fields,
          String submit,
        })
      >{
        'a new ticket': (
          open: (context, _) => showNewTicketSheet(context),
          fields: <String, String>{
            l10n.supportSubjectHint: 'Where is my parcel',
            l10n.supportBodyHint: 'It has not arrived.',
          },
          submit: l10n.supportCreateCta,
        ),
        'a dispute': (
          open: (context, _) => showOpenDisputeSheet(context, 'req-2'),
          fields: <String, String>{l10n.disputeDetailsHint: 'It broke.'},
          submit: l10n.disputeSubmitCta,
        ),
        'a withdrawal': (
          open: (context, _) => showWithdrawSheet(context, currencyCode: 'NGN'),
          fields: <String, String>{
            '${l10n.walletWithdrawAmount} (NGN)': '5000',
          },
          submit: l10n.walletWithdrawCta,
        ),
        'a payout account': (
          open: (context, _) => showModalBottomSheet<bool>(
            context: context,
            isScrollControlled: true,
            builder: (_) => const AddPayoutAccountSheet(countryCode: 'NG'),
          ),
          fields: <String, String>{
            l10n.payoutAccountNumberLabel: '0123456780',
            l10n.payoutHolderNameLabel: 'Adaeze Obi',
          },
          submit: l10n.payoutAddCta,
        ),
        'an offer': (
          open: (context, app) => showFeedRequestSheet(
            context,
            app.database.requests['req-feed-1']!,
          ),
          fields: <String, String>{l10n.offerComposerAmountLabel: '2200'},
          submit: l10n.offerComposerSend,
        ),
        'an answer to a counter': (
          open: (context, app) {
            app.database.offers['req-feed-1'] = <Offer>[
              offer(customersTurn: false),
            ];
            unawaited(
              showFeedRequestSheet(
                context,
                app.database.requests['req-feed-1']!,
              ),
            );
          },
          fields: <String, String>{},
          submit: l10n.offerAcceptCounter,
        ),
        'a trusted contact': (
          open: (context, _) => showAddContactSheet(context),
          fields: <String, String>{
            l10n.settingsContactName: 'Bisi',
            l10n.settingsContactPhone: '+2348000000001',
          },
          submit: l10n.settingsAddContact,
        ),
        'an earnings goal': (
          open: (context, _) => showGoalSheet(context),
          fields: <String, String>{l10n.toolsGoalAmount: '50000'},
          submit: l10n.toolsGoalSet,
        ),
      };

  Future<void> send(WidgetTester tester, String label) async {
    final button = onSheet(find.widgetWithText(SButton, label));
    await tester.ensureVisible(button);
    await settle(tester);
    await tester.tap(button);
    await settle(tester);
  }

  /// The bank is the person's own choice, so the payout sheet names none.
  Future<void> chooseBank(WidgetTester tester) async {
    final box = find.byKey(const Key('payout-institution'));
    if (box.evaluate().isEmpty) return;
    await tester.ensureVisible(box);
    await tester.tap(box);
    await settle(tester);
    await tester.tap(find.text('GTBank').last);
    await settle(tester);
  }

  testWidgets('a payout account waits for a bank the person chose', (
    tester,
  ) async {
    final app = await provider(tester);
    unawaited(
      showModalBottomSheet<bool>(
        context: page(tester),
        isScrollControlled: true,
        builder: (_) => const AddPayoutAccountSheet(countryCode: 'NG'),
      ),
    );
    await settle(tester);
    expect(onSheet(find.text(l10n.payoutChooseBank)), findsOneWidget);
    await enterInto(tester, l10n.payoutAccountNumberLabel, '0123456780');
    await enterInto(tester, l10n.payoutHolderNameLabel, 'Adaeze Obi');

    app.behavior.failNextCalls = 1;
    await send(tester, l10n.payoutAddCta);
    expect(app.behavior.failNextCalls, 1, reason: 'the server was not asked');
    // The hint inside the box and the reason under it.
    expect(onSheet(find.text(l10n.payoutChooseBank)), findsNWidgets(2));

    app.behavior.failNextCalls = 0;
    await chooseBank(tester);
    expect(onSheet(find.text(l10n.payoutChooseBank)), findsNothing);
    await send(tester, l10n.payoutAddCta);
    expect(find.text(l10n.payoutAdded), findsOneWidget);
    await app.dispose(tester);
  });

  for (final MapEntry(key: name, value: form) in sheets.entries) {
    testWidgets('$name that is refused says so on its sheet', (tester) async {
      final app = await provider(tester);
      form.open(page(tester), app);
      await settle(tester);
      await chooseBank(tester);
      for (final MapEntry(key: label, value: text) in form.fields.entries) {
        await enterInto(tester, label, text);
      }

      app.behavior.failNextCalls = 1;
      await send(tester, form.submit);

      expect(app.behavior.failNextCalls, 0, reason: 'the server was asked');
      final said = find.widgetWithText(SInlineError, l10n.errUnknown);
      expect(onSheet(said), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);

      // Asked again: the old answer is gone, and this time it goes through.
      if (form.submit != l10n.offerAcceptCounter) {
        await send(tester, form.submit);
        expect(find.text(l10n.errUnknown), findsNothing);
      }
      await app.dispose(tester);
    });

    testWidgets('$name still fits a small phone with large text', (
      tester,
    ) async {
      final app = await provider(
        tester,
        size: const Size(360, 640),
        textScale: 2,
      );
      form.open(page(tester), app);
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      await settle(tester);
      await chooseBank(tester);
      for (final MapEntry(key: label, value: text) in form.fields.entries) {
        await enterInto(tester, label, text);
      }
      app.behavior.failNextCalls = 1;
      await send(tester, form.submit);
      expect(onSheet(find.text(l10n.errUnknown)), findsOneWidget);
      await app.dispose(tester);
    });
  }

  testWidgets('accepting a counter closes the sheet about it', (tester) async {
    final app = await provider(tester);
    app.database.offers['req-feed-1'] = <Offer>[offer(customersTurn: false)];
    showFeedRequestSheet(
      page(tester),
      app.database.requests['req-feed-1']!,
    ).ignore();
    await settle(tester);

    await send(tester, l10n.offerAcceptCounter);

    expect(sheet, findsNothing);
    expect(find.text(l10n.offerComposerSend), findsNothing);
    expect(find.text(l10n.providerOfferAcceptedHeld), findsOneWidget);
    await app.dispose(tester);
  });
}
