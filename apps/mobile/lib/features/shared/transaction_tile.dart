import 'package:flutter/material.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/labels.dart';

/// One line of the wallet and earnings lists. A payment to the person that
/// failed or was refused says so, why, and that the money is back: it read
/// like money paid out (V11, B18).
class TransactionTile extends StatelessWidget {
  const TransactionTile({required this.transaction, super.key});

  final WalletTransaction transaction;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final locale = Localizations.localeOf(context).languageCode;
    final status = transactionStatusLabel(l10n, transaction.status);
    final amount = transaction.amount;
    // No money moved in the end, so it is not drawn as money out.
    final undone = switch (transaction.status) {
      WalletTransactionStatus.failed ||
      WalletTransactionStatus.reversed => true,
      WalletTransactionStatus.pending ||
      WalletTransactionStatus.completed => false,
    };
    final failedPayout =
        transaction.status == WalletTransactionStatus.failed &&
        transaction.kind == WalletTransactionKind.payout;
    final amountText = Text(
      (undone && amount.isNegative ? -amount : amount).format(locale: locale),
      style: undone
          ? theme.textTheme.titleSmall?.copyWith(
              color: scheme.onSurfaceVariant,
              decoration: TextDecoration.lineThrough,
            )
          : theme.textTheme.titleSmall,
    );
    // Beside the amount, large text has no room for whole words.
    final stacked = MediaQuery.textScalerOf(context).scale(1) > 1.3;

    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          ListTile(
            leading: Icon(
              undone
                  ? Icons.error_outline
                  : amount.isNegative
                  ? Icons.arrow_upward
                  : Icons.arrow_downward,
              color: undone
                  ? scheme.onSurfaceVariant
                  : amount.isNegative
                  ? scheme.error
                  : scheme.primary,
            ),
            title: Text(transactionLabel(l10n, transaction)),
            subtitle: Wrap(
              spacing: SSpacing.sm,
              children: <Widget>[
                Text(localDate(context, transaction.createdAt)),
                if (status != null)
                  Text(
                    status,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: undone ? scheme.error : scheme.onSurface,
                    ),
                  ),
                if (stacked) amountText,
              ],
            ),
            trailing: stacked ? null : amountText,
          ),
          if (failedPayout)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                SSpacing.lg,
                0,
                SSpacing.lg,
                SSpacing.md,
              ),
              child: Text(
                '${payoutFailureLabel(l10n, transaction.rejectionReasonKey)} '
                '${l10n.txnMoneyBack}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurface,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
