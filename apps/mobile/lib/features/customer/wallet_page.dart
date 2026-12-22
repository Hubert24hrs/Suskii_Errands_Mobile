import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/idempotency_keys.dart';
import '../../app/providers.dart';
import '../../app/reload_cached.dart';
import '../../app/router.dart';
import '../../app/secure_screen.dart';
import '../shared/transaction_tile.dart';

/// Customer wallet (M5): server-computed balances, transaction history and a
/// withdrawal request. Withdrawals are server-decided (KYC + name-matched
/// payout account enforced there).
class WalletPage extends ConsumerStatefulWidget {
  const WalletPage({super.key});

  @override
  ConsumerState<WalletPage> createState() => _WalletPageState();
}

class _WalletPageState extends ConsumerState<WalletPage> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _reload();
    _lifecycle = AppLifecycleListener(onShow: _reload);
  }

  /// An alert about money opens this page, so it may not show the balance of
  /// the last visit.
  void _reload() => ref.reloadCached(<ProviderBase<Object?>>[
    walletSummaryProvider,
    walletTransactionsProvider,
  ]);

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).languageCode;
    final summary = ref.watch(walletSummaryProvider);
    final transactions = ref.watch(walletTransactionsProvider);

    Widget balanceTile(String label, Money amount) {
      return Expanded(
        child: Column(
          children: <Widget>[
            Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: SSpacing.xs),
            Text(
              amount.format(locale: locale),
              style: theme.textTheme.titleLarge,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: Text(l10n.walletTitle)),
      body: RefreshIndicator(
        onRefresh: () async {
          ref
            ..invalidate(walletSummaryProvider)
            ..invalidate(walletTransactionsProvider);
          await ref.read(walletSummaryProvider.future);
        },
        child: ListView(
          padding: const EdgeInsets.all(SSpacing.lg),
          children: <Widget>[
            summary.when(
              loading: () => const SSkeletonListTile(),
              error: (Object error, _) => SErrorState(
                title: l10n.stateErrorGeneric,
                message: localizedError(l10n, error),
                retryLabel: l10n.actionRetry,
                onRetry: () => ref.invalidate(walletSummaryProvider),
              ),
              data: (WalletSummary data) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(SSpacing.lg),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          balanceTile(l10n.walletAvailable, data.available),
                          balanceTile(l10n.walletPending, data.pending),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: SSpacing.md),
                  SButton(
                    label: l10n.walletWithdraw,
                    variant: SButtonVariant.secondary,
                    icon: Icons.payments_outlined,
                    onPressed: data.available.minorUnits > 0
                        ? () => showWithdrawSheet(
                            context,
                            currencyCode: data.available.currencyCode,
                          )
                        : null,
                  ),
                ],
              ),
            ),
            const SizedBox(height: SSpacing.xl),
            Text(l10n.walletTransactions, style: theme.textTheme.titleMedium),
            const SizedBox(height: SSpacing.sm),
            transactions.when(
              loading: () => const Column(
                children: <Widget>[SSkeletonListTile(), SSkeletonListTile()],
              ),
              error: (Object error, _) => SErrorState(
                title: l10n.stateErrorGeneric,
                message: localizedError(l10n, error),
                retryLabel: l10n.actionRetry,
                onRetry: () => ref.invalidate(walletTransactionsProvider),
              ),
              data: (List<WalletTransaction> data) {
                if (data.isEmpty) {
                  return SEmptyState(
                    icon: Icons.receipt_long_outlined,
                    title: l10n.walletEmptyTransactions,
                  );
                }
                return Column(
                  children: <Widget>[
                    for (final WalletTransaction txn in data)
                      TransactionTile(transaction: txn),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// Withdrawal sheet shared by the wallet and referrals pages. The amount is
/// entered in major units and converted to integer minor units before the
/// (server-decided) request is sent.
Future<void> showWithdrawSheet(
  BuildContext context, {
  required String currencyCode,
  Future<WalletTransaction> Function(Money amount, String idempotencyKey)?
  onSubmit,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    // Also opened from the provider dashboard, which is not itself a secure
    // screen (audit Y.16).
    builder: (BuildContext context) => SecureScreen(
      child: WithdrawSheet(currencyCode: currencyCode, onSubmit: onSubmit),
    ),
  );
}

class WithdrawSheet extends ConsumerStatefulWidget {
  const WithdrawSheet({required this.currencyCode, this.onSubmit, super.key});

  final String currencyCode;

  /// Defaults to the wallet withdrawal; the referrals page passes its own.
  final Future<WalletTransaction> Function(Money amount, String idempotencyKey)?
  onSubmit;

  @override
  ConsumerState<WithdrawSheet> createState() => _WithdrawSheetState();
}

class _WithdrawSheetState extends ConsumerState<WithdrawSheet> {
  final TextEditingController _amount = TextEditingController();
  bool _busy = false;
  String? _error;

  Money? get _parsed {
    final major = double.tryParse(_amount.text.trim());
    if (major == null || major <= 0) return null;
    return Money.fromMajorAmount(major, widget.currencyCode);
  }

  Future<void> _submit() async {
    final amount = _parsed;
    if (amount == null) return;
    // Kept apart from this sheet: pulled down while it sends, it must still
    // leave the page behind it right.
    final container = ProviderScope.containerOf(context, listen: false);
    // One key per amount asked for (M3.14), and not this sheet's own: closed
    // after a lost answer and opened again, it would send the money twice.
    final keys = ref.read(idempotencyKeysProvider);
    final intent =
        'withdraw:${widget.onSubmit == null ? 'wallet' : 'referral'}'
        ':${amount.minorUnits}:${amount.currencyCode}';
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final submit =
          widget.onSubmit ??
          (Money a, String key) => ref
              .read(walletRepositoryProvider)
              .requestWithdrawal(a, idempotencyKey: key);
      final sent = await submit(amount, keys.forIntent(intent));
      keys.done(intent);
      if (mounted) {
        final l10n = AppLocalizations.of(context);
        Navigator.of(context).pop();
        // Below the approval threshold it has already left (20261208120400).
        showSToast(
          context,
          sent.descriptionKey == 'txnWithdrawalAwaitingApproval'
              ? l10n.walletWithdrawDone
              : l10n.walletWithdrawSent,
        );
      }
    } on Object catch (error) {
      if (error is AppError && error.code == ErrorCodes.payoutAccountNotFound) {
        container.invalidate(payoutAccountsProvider);
      }
      // The first one went to another payout account. This says so once, and
      // the next try is a new withdrawal rather than the same refusal.
      if (error is AppError && error.code == ErrorCodes.idempotencyKeyReused) {
        keys.done(intent);
      }
      if (mounted) {
        setState(
          () => _error = localizedError(AppLocalizations.of(context), error),
        );
      }
    } finally {
      // After a failure too: it may have gone through with only the answer
      // lost, and then the page behind shows it.
      container
        ..invalidate(walletSummaryProvider)
        ..invalidate(walletTransactionsProvider)
        ..invalidate(referralSummaryProvider);
      if (mounted) setState(() => _busy = false);
    }
  }

  void _openPayoutAccounts() {
    final router = GoRouter.of(context);
    Navigator.of(context).pop();
    unawaited(router.push(AppRoutes.payoutAccounts));
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    // Payouts go to the default account, which the gateway must have
    // verified. Without one the server refuses; say so before the attempt.
    // A verified account that is not the default does not help: adding a
    // second account makes the new, unchecked one the default.
    final accounts = ref.watch(payoutAccountsProvider).value;
    final noAccount =
        accounts != null &&
        !accounts.any((PayoutAccount a) => a.isDefault && a.isUsable);
    final hasUsableAccount =
        accounts?.any((PayoutAccount a) => a.isUsable) ?? false;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: SSpacing.lg,
          right: SSpacing.lg,
          bottom: MediaQuery.of(context).viewInsets.bottom + SSpacing.lg,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(l10n.walletWithdrawTitle, style: theme.textTheme.titleLarge),
              const SizedBox(height: SSpacing.md),
              if (noAccount) ...<Widget>[
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(SSpacing.md),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          hasUsableAccount
                              ? l10n.walletDefaultAccountNotReady
                              : l10n.walletNoPayoutAccount,
                          style: theme.textTheme.bodyMedium,
                        ),
                        const SizedBox(height: SSpacing.sm),
                        SButton(
                          key: const Key('withdraw-payout-accounts'),
                          label: l10n.walletManagePayoutAccounts,
                          variant: SButtonVariant.secondary,
                          icon: Icons.account_balance_outlined,
                          onPressed: _openPayoutAccounts,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: SSpacing.md),
              ],
              STextField(
                label: '${l10n.walletWithdrawAmount} (${widget.currencyCode})',
                controller: _amount,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                onChanged: (_) => setState(() => _error = null),
              ),
              const SizedBox(height: SSpacing.lg),
              SInlineError(message: _error),
              SButton(
                label: l10n.walletWithdrawCta,
                loading: _busy,
                onPressed: _busy || _parsed == null ? null : _submit,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
