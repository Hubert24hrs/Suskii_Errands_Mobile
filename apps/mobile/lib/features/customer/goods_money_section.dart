import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/providers.dart';
import '../../app/router.dart';
import '../shared/goods_money.dart';

/// The customer's side of a shopping errand's goods money (OD-04): the
/// provider's receipt with its photo, approving it (or letting the server
/// approve it after its window), and a top-up when the goods cost more than
/// was prepaid, which is never charged without the customer saying yes.
class GoodsMoneySection extends ConsumerStatefulWidget {
  const GoodsMoneySection({
    required this.jobId,
    required this.status,
    super.key,
  });

  final String jobId;
  final JobStatus status;

  @override
  ConsumerState<GoodsMoneySection> createState() => _GoodsMoneySectionState();
}

class _GoodsMoneySectionState extends ConsumerState<GoodsMoneySection> {
  bool _busy = false;

  // One key per intent, kept until it succeeds: a retry replays rather than
  // approving, paying or declining twice.
  String? _approveKey;
  String? _acceptTopUpKey;
  String? _declineTopUpKey;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on Object catch (error) {
      if (mounted) {
        final l10n = AppLocalizations.of(context);
        showSToast(context, localizedError(l10n, error), isError: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _approve(Money spent) async {
    final l10n = AppLocalizations.of(context);
    final locale = Localizations.localeOf(context).languageCode;
    final confirmed = await showSConfirmDialog(
      context: context,
      title: l10n.goodsApproveConfirmTitle,
      message: l10n.goodsApproveConfirmBody(spent.format(locale: locale)),
      confirmLabel: l10n.goodsApprove,
      cancelLabel: l10n.actionCancel,
    );
    if (!confirmed || !mounted) return;
    await _run(() async {
      _approveKey ??= newIdempotencyKey();
      await ref
          .read(itemFloatRepositoryProvider)
          .approveReceipt(widget.jobId, idempotencyKey: _approveKey!);
      _approveKey = null;
      if (mounted) showSToast(context, l10n.goodsApprovedToast);
    });
  }

  /// Saying yes creates the payment; the payment page takes it from there,
  /// as it does for the job itself.
  Future<void> _acceptTopUp(FloatTopUp topUp) => _run(() async {
    _acceptTopUpKey ??= newIdempotencyKey();
    await ref
        .read(itemFloatRepositoryProvider)
        .respondToTopUp(
          topUpId: topUp.id,
          approve: true,
          idempotencyKey: _acceptTopUpKey!,
        );
    _acceptTopUpKey = null;
    if (mounted) _openPayment();
  });

  Future<void> _declineTopUp(Money float, FloatTopUp topUp) async {
    final l10n = AppLocalizations.of(context);
    final locale = Localizations.localeOf(context).languageCode;
    final confirmed = await showSConfirmDialog(
      context: context,
      title: l10n.goodsTopUpDeclineConfirmTitle,
      message: l10n.goodsTopUpDeclineConfirmBody(float.format(locale: locale)),
      confirmLabel: l10n.goodsTopUpDecline,
      cancelLabel: l10n.actionCancel,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await _run(() async {
      _declineTopUpKey ??= newIdempotencyKey();
      await ref
          .read(itemFloatRepositoryProvider)
          .respondToTopUp(
            topUpId: topUp.id,
            approve: false,
            idempotencyKey: _declineTopUpKey!,
          );
      _declineTopUpKey = null;
      if (mounted) showSToast(context, l10n.goodsTopUpDeclinedToast);
    });
  }

  void _openPayment() =>
      unawaited(context.push(AppRoutes.customerRequestPayPath(widget.jobId)));

  @override
  Widget build(BuildContext context) {
    final goods = ref.watch(itemFloatProvider(widget.jobId)).value;
    if (goods == null) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).languageCode;
    final note = theme.textTheme.bodySmall;
    final spent = goods.spent;
    final receiptPath = goods.receiptPath;
    final reimbursed = goods.reimbursed;
    final topUp = goods.topUp;
    // Past its answer-by time the server refuses an answer
    // (respond_float_top_up) and the hourly sweep is about to expire it, so
    // it reads as expired already, on the server's clock.
    final lapsed =
        topUp != null &&
        topUp.status == FloatTopUpStatus.requested &&
        !topUp.respondBy.isAfter(ref.watch(serverClockProvider).now());
    final outcome = topUp == null
        ? null
        : lapsed
        ? l10n.goodsTopUpExpired
        : goodsTopUpOutcome(l10n, topUp);

    return Card(
      key: const Key('goods-money-section'),
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(l10n.goodsTitle, style: theme.textTheme.titleSmall),
            const SizedBox(height: SSpacing.xs),
            GoodsRow(
              label: l10n.detailItemFloatLabel,
              value: goods.float.format(locale: locale),
            ),
            if (spent != null) ...<Widget>[
              GoodsRow(
                label: l10n.goodsSpentLabel,
                value: spent.format(locale: locale),
              ),
              const SizedBox(height: SSpacing.xs),
              if (receiptPath != null)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: GoodsReceiptPhoto(path: receiptPath),
                )
              else
                Text(l10n.goodsNoReceiptPhoto, style: note),
            ] else if (topUp == null) ...<Widget>[
              Text(l10n.goodsCustomerIntro, style: note),
              const SizedBox(height: SSpacing.xs),
              Text(l10n.goodsWaitingReceipt, style: note),
            ],
            if (topUp != null &&
                topUp.status == FloatTopUpStatus.requested &&
                !lapsed) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              Text(
                l10n.goodsTopUpAskCustomer(
                  topUp.spent.format(locale: locale),
                  topUp.float.format(locale: locale),
                  topUp.amount.format(locale: locale),
                ),
                style: theme.textTheme.bodyMedium,
              ),
              if (topUp.receiptPath != null &&
                  topUp.receiptPath != receiptPath) ...<Widget>[
                const SizedBox(height: SSpacing.xs),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: GoodsReceiptPhoto(path: topUp.receiptPath!),
                ),
              ],
              const SizedBox(height: SSpacing.xs),
              Text(
                l10n.goodsTopUpRespondBy(
                  goodsDateTime(context, topUp.respondBy),
                ),
                style: note,
              ),
              const SizedBox(height: SSpacing.sm),
              SButton(
                key: const Key('goods-top-up-accept'),
                label: l10n.goodsTopUpApprovePay,
                icon: Icons.payments_outlined,
                loading: _busy,
                onPressed: _busy ? null : () => _acceptTopUp(topUp),
              ),
              const SizedBox(height: SSpacing.sm),
              SButton(
                key: const Key('goods-top-up-decline'),
                label: l10n.goodsTopUpDecline,
                variant: SButtonVariant.secondary,
                onPressed: _busy
                    ? null
                    : () => _declineTopUp(goods.float, topUp),
              ),
            ],
            if (topUp != null &&
                topUp.status == FloatTopUpStatus.approved) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              Text(l10n.goodsTopUpApprovedCustomer, style: note),
              const SizedBox(height: SSpacing.sm),
              SButton(
                key: const Key('goods-top-up-pay'),
                label: l10n.goodsTopUpPay,
                icon: Icons.payments_outlined,
                onPressed: _openPayment,
              ),
            ],
            if (outcome != null) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              Text(outcome, style: note),
            ],
            if (goods.isReleased && reimbursed != null) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              Text(
                l10n.goodsReleasedCustomer(reimbursed.format(locale: locale)),
                style: note,
              ),
            ] else if (goods.awaitingApproval && spent != null) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              SButton(
                key: const Key('goods-approve'),
                label: l10n.goodsApprove,
                icon: Icons.task_alt_outlined,
                loading: _busy,
                onPressed: _busy ? null : () => _approve(spent),
              ),
              const SizedBox(height: SSpacing.xs),
              Text(goodsAutoApproveNote(context, ref, goods), style: note),
            ],
          ],
        ),
      ),
    );
  }
}
