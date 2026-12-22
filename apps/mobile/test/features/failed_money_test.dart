import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/shared/transaction_tile.dart';

import '../support/drive.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// V11, B18: a withdrawal that failed, or that staff refused, read exactly
/// like one that was paid.
void main() {
  WalletTransaction payout(
    int minor,
    WalletTransactionStatus status, {
    String description = 'txnWithdrawal',
    String? reason,
  }) => WalletTransaction(
    id: 'withdrawal:$minor',
    kind: WalletTransactionKind.payout,
    status: status,
    amount: Money(-minor, 'NGN'),
    descriptionKey: description,
    rejectionReasonKey: reason,
    createdAt: DateTime.now().toUtc(),
  );

  const failed = WalletTransactionStatus.failed;

  Finder line(int minor) => find.byWidgetPredicate(
    (Widget w) =>
        w is TransactionTile && w.transaction.amount == Money(-minor, 'NGN'),
  );

  for (final (name, mode, route) in <(String, UserMode, String)>[
    ('Wallet', UserMode.customer, AppRoutes.customerWallet),
    ('Earnings', UserMode.provider, AppRoutes.providerEarnings),
  ]) {
    testWidgets(
      '$name says which payments failed, why, and where the money is',
      (tester) async {
        final app = await TestApp.pump(
          tester,
          prefs: const <String, Object>{'welcome_seen': true},
        );
        await signInThroughUi(tester);
        if (mode == UserMode.provider) {
          await app.run(
            tester,
            () => app.container
                .read(modeControllerProvider.notifier)
                .switchMode(mode),
          );
        }
        app.database.walletTransactions['user-ada'] = <WalletTransaction>[
          payout(100000, WalletTransactionStatus.completed),
          payout(200000, WalletTransactionStatus.pending),
          payout(300000, failed),
          payout(400000, failed, reason: 'withdrawal_name_mismatch'),
          payout(500000, failed, reason: 'withdrawal_account_invalid'),
          payout(600000, failed, reason: 'withdrawal_suspected_fraud'),
          payout(700000, failed, reason: 'withdrawal_something_new'),
          payout(800000, failed, description: 'txnSomethingNew'),
        ];
        await goTo(tester, app, route);

        Future<void> says(int minor, String? status, String? why) async {
          await reveal(tester, line(minor));
          Finder here(String text) =>
              find.descendant(of: line(minor), matching: find.text(text));
          for (final label in <String>[
            l10n.txnStatusPending,
            l10n.txnStatusFailed,
          ]) {
            expect(
              here(label),
              label == status ? findsOneWidget : findsNothing,
              reason: '$minor: $label',
            );
          }
          // Money that did not leave is not shown as a minus.
          final sign = status == l10n.txnStatusFailed ? 1 : -1;
          expect(here(Money(sign * minor, 'NGN').format()), findsOneWidget);
          if (why == null) {
            expect(
              find.descendant(
                of: line(minor),
                matching: find.textContaining(l10n.txnMoneyBack),
              ),
              findsNothing,
            );
          } else {
            expect(here('$why ${l10n.txnMoneyBack}'), findsOneWidget);
          }
        }

        final failedWord = l10n.txnStatusFailed;
        await says(100000, null, null);
        await says(200000, l10n.txnStatusPending, null);
        await says(300000, failedWord, l10n.txnPayoutFailed);
        await says(400000, failedWord, l10n.withdrawalNameMismatch);
        await says(500000, failedWord, l10n.withdrawalAccountInvalid);
        await says(600000, failedWord, l10n.withdrawalRejectedOther);
        await says(700000, failedWord, l10n.withdrawalRejectedOther);
        await says(800000, failedWord, l10n.txnPayoutFailed);
        expect(
          find.descendant(
            of: line(800000),
            matching: find.text(l10n.txnPayout),
          ),
          findsOneWidget,
          reason: 'a new description key still gets words',
        );
        await app.dispose(tester);
      },
    );
  }

  // Beside the amount, large text broke "Pending" in two and squeezed the
  // reason into a column of single words.
  testWidgets('large text keeps its words whole and the reason readable', (
    tester,
  ) async {
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      textScale: 2,
    );
    await signInThroughUi(tester);
    app.database.walletTransactions['user-ada'] = <WalletTransaction>[
      payout(200000, WalletTransactionStatus.pending),
      payout(400000, failed, reason: 'withdrawal_name_mismatch'),
    ];
    await goTo(tester, app, AppRoutes.customerWallet);

    Finder on(int minor, Finder text) =>
        find.descendant(of: line(minor), matching: text);
    for (final (minor, word) in <(int, String)>[
      (200000, l10n.txnWithdrawal),
      (200000, l10n.txnStatusPending),
      (400000, l10n.txnStatusFailed),
    ]) {
      await reveal(tester, on(minor, find.text(word)));
      final boxes = tester
          .renderObject<RenderParagraph>(on(minor, find.text(word)))
          .getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: word.length),
          );
      expect(boxes, hasLength(1), reason: word);
    }
    final why = on(400000, find.textContaining(l10n.txnMoneyBack));
    await reveal(tester, why);
    expect(tester.getSize(why).width, greaterThan(kPhoneSize.width * .75));
    await app.dispose(tester);
  });
}
