import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/labels.dart';
import '../../app/providers.dart';
import '../../app/router.dart';

/// The current row of one of the provider's negotiation threads, with the
/// actions the server allows on it. Shared by My offers and the feed sheet so
/// the turn rule lives in one place.
///
/// A counter is a new row (see [Offer.authorSide]): when the customer
/// counters, the provider's row becomes `countered` history and the
/// customer's row is the pending one. So the provider answers a
/// customer-authored pending row (accept, counter, decline, all on THAT
/// row's id) and can only withdraw a row they wrote themselves. Pass only
/// current rows ([currentOffers]); a `countered` row renders read-only.
class ProviderOfferCard extends ConsumerStatefulWidget {
  const ProviderOfferCard({
    required this.offer,
    this.about,
    this.errandStatus,
    this.onAccepted,
    super.key,
  });

  final Offer offer;

  /// The errand the offer is on, said first where the page does not say it.
  final OfferRequest? about;

  /// Where the errand stands, on a page that says the rest of it itself.
  final JobStatus? errandStatus;

  /// Called once the customer's counter is accepted, and before the job of an
  /// accepted offer opens. The bargaining is over then, so a sheet about it
  /// closes.
  final VoidCallback? onAccepted;

  @override
  ConsumerState<ProviderOfferCard> createState() => _ProviderOfferCardState();
}

class _ProviderOfferCardState extends ConsumerState<ProviderOfferCard> {
  /// One idempotency key per (action, offer) intent, kept across retries.
  final Map<String, String> _actionKeys = <String, String>{};
  bool _busy = false;
  String? _error;

  /// Where an offer stands says more than why the last tap on it failed: an
  /// accept whose answer was lost has gone through all the same.
  bool _movedOnFrom(Offer before) =>
      before.id != widget.offer.id || before.status != widget.offer.status;

  @override
  void didUpdateWidget(ProviderOfferCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_movedOnFrom(oldWidget.offer)) _error = null;
  }

  Future<void> _run(
    String intent,
    Future<void> Function(String key) f, {
    VoidCallback? onDone,
  }) async {
    if (_busy) return;
    final asked = widget.offer;
    final slot = '$intent:${asked.id}';
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await f(_actionKeys.putIfAbsent(slot, newIdempotencyKey));
      _actionKeys.remove(slot);
      ref.invalidate(myOffersProvider);
      if (mounted) onDone?.call();
    } on Object catch (error) {
      if (mounted && !_movedOnFrom(asked)) {
        setState(
          () => _error = localizedError(AppLocalizations.of(context), error),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _withdraw() => _run(
    'withdraw',
    (String key) => ref
        .read(offerRepositoryProvider)
        .withdrawOffer(widget.offer.id, idempotencyKey: key),
  );

  /// Accepting the customer's counter agrees the job at the counter's amount;
  /// the toast says what happens next (the customer pays).
  Future<void> _accept() => _run(
    'accept',
    (String key) => ref
        .read(offerRepositoryProvider)
        .acceptOffer(widget.offer.id, idempotencyKey: key),
    onDone: () {
      widget.onAccepted?.call();
      showSToast(
        context,
        AppLocalizations.of(context).providerOfferAcceptedHeld,
      );
    },
  );

  Future<void> _decline() => _run(
    'decline',
    (String key) => ref
        .read(offerRepositoryProvider)
        .declineOffer(widget.offer.id, idempotencyKey: key),
  );

  void _openJob() {
    final router = GoRouter.of(context);
    final job = AppRoutes.providerJobExecutionPath(widget.offer.requestId);
    widget.onAccepted?.call();
    unawaited(router.push(job));
  }

  Future<void> _openCounter() async {
    final l10n = AppLocalizations.of(context);
    final answered = widget.offer;
    final currency = answered.amount.currencyCode;
    final amountController = TextEditingController();
    final messageController = TextEditingController();
    int? minor;
    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (BuildContext sheetContext) => Padding(
        padding: EdgeInsets.fromLTRB(
          SSpacing.lg,
          0,
          SSpacing.lg,
          MediaQuery.of(sheetContext).viewInsets.bottom + SSpacing.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              l10n.offersCounterTitle,
              style: Theme.of(sheetContext).textTheme.titleMedium,
            ),
            const SizedBox(height: SSpacing.md),
            SMoneyField(
              label: l10n.offersCounterAmountLabel,
              currencyCode: currency,
              controller: amountController,
              onChangedMinorUnits: (int? v) => minor = v,
            ),
            const SizedBox(height: SSpacing.md),
            STextField(
              label: l10n.offersCounterMessageLabel,
              controller: messageController,
            ),
            const SizedBox(height: SSpacing.lg),
            SButton(
              label: l10n.offersCounterSend,
              onPressed: () => Navigator.of(sheetContext).pop(true),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || minor == null || !mounted) return;
    final amount = Money(minor!, currency);
    final message = messageController.text.trim();
    await _run(
      'counter:${answered.id}:${amount.minorUnits}:$message',
      (String key) => ref
          .read(offerRepositoryProvider)
          .counterOffer(
            offerId: answered.id,
            amount: amount,
            idempotencyKey: key,
            message: message.isEmpty ? null : message,
          ),
    );
  }

  Widget _errand(AppLocalizations l10n, OfferRequest about) {
    final theme = Theme.of(context);
    final quiet = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final words = about.description?.trim().split('\n').first.trim() ?? '';
    final goods = about.itemFloat;
    Widget fact(IconData icon, String text) => Padding(
      padding: const EdgeInsets.only(top: SSpacing.xs),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 16, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: SSpacing.xs),
          Expanded(child: Text(text, style: quiet)),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          about.customCategoryLabel ??
              serviceNameById(
                l10n,
                ref.watch(categoriesProvider).value ??
                    const <ServiceCategory>[],
                about.categoryId,
              ),
          style: theme.textTheme.titleSmall,
        ),
        if (words.isNotEmpty)
          Text(
            words,
            style: theme.textTheme.bodyMedium,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        fact(
          Icons.schedule_rounded,
          about.scheduledAt == null
              ? '${l10n.detailUrgencyLabel}: '
                    '${urgencyLabel(l10n, about.urgency)}'
              : l10n.jobScheduledFor(
                  localDateTime(context, about.scheduledAt!),
                ),
        ),
        if (goods != null && goods.minorUnits > 0)
          fact(
            Icons.shopping_bag_outlined,
            l10n.offerGoodsMoney(
              goods.format(
                locale: Localizations.localeOf(context).languageCode,
              ),
            ),
          ),
        const Divider(height: SSpacing.xl),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).languageCode;
    final clock = ref.watch(serverClockProvider);
    final offer = widget.offer;
    final theirTurn = offer.awaitsAnswerFrom(UserMode.provider);
    final mine = offer.isOwnPendingFor(UserMode.provider);
    final accepted = offer.status == OfferStatus.accepted;
    final errand = widget.errandStatus ?? widget.about?.status;
    final cancelled = errand == JobStatus.cancelled;
    return Card(
      key: ValueKey<String>('provider.offer.${offer.id}'),
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (widget.about case final OfferRequest about)
              _errand(l10n, about),
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    offer.amount.format(locale: locale),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                Chip(
                  label: Text(offerStatusLabel(l10n, offer.status)),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
            if (theirTurn)
              Padding(
                padding: const EdgeInsets.only(top: SSpacing.xs),
                child: Text(
                  l10n.offerCustomerCounteredWith(
                    offer.amount.format(locale: locale),
                  ),
                  style: theme.textTheme.bodyMedium,
                ),
              )
            else if (mine)
              Padding(
                padding: const EdgeInsets.only(top: SSpacing.xs),
                child: Text(
                  l10n.offerWaitingForCustomer,
                  style: theme.textTheme.bodyMedium,
                ),
              )
            else if (accepted &&
                (cancelled || (errand?.awaitsPayment ?? false)))
              Padding(
                padding: const EdgeInsets.only(top: SSpacing.xs),
                child: Text(
                  cancelled
                      ? l10n.jobErrandCancelled
                      : l10n.jobAcceptedCustomerPays,
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            const SizedBox(height: SSpacing.xs),
            Text(
              l10n.offersRound(offer.round),
              style: theme.textTheme.bodySmall,
            ),
            if (offer.message != null)
              Padding(
                padding: const EdgeInsets.only(top: SSpacing.xs),
                child: Text(offer.message!, style: theme.textTheme.bodySmall),
              ),
            if (offer.expiresAt != null && offer.status == OfferStatus.pending)
              Padding(
                padding: const EdgeInsets.only(top: SSpacing.xs),
                child: Row(
                  children: <Widget>[
                    Text(
                      '${l10n.offersExpiresIn} ',
                      style: theme.textTheme.bodySmall,
                    ),
                    SCountdownTimer(
                      deadline: offer.expiresAt!,
                      clockOffset: clock.offset,
                    ),
                  ],
                ),
              ),
            if (_error != null) const SizedBox(height: SSpacing.sm),
            SInlineError(message: _error),
            if (accepted && !cancelled) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              SButton(
                label: l10n.offerOpenJob,
                variant: SButtonVariant.secondary,
                onPressed: _openJob,
              ),
            ],
            if (mine) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              SButton(
                label: l10n.offerWithdraw,
                variant: SButtonVariant.secondary,
                loading: _busy,
                onPressed: _busy ? null : _withdraw,
              ),
            ],
            if (theirTurn) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              SButton(
                label: l10n.offerAcceptCounter,
                loading: _busy,
                onPressed: _busy ? null : _accept,
              ),
              const SizedBox(height: SSpacing.sm),
              Row(
                children: <Widget>[
                  Expanded(
                    child: SButton(
                      label: l10n.offersCounter,
                      variant: SButtonVariant.secondary,
                      onPressed: _busy ? null : _openCounter,
                    ),
                  ),
                  const SizedBox(width: SSpacing.sm),
                  Expanded(
                    child: SButton(
                      label: l10n.offersDecline,
                      variant: SButtonVariant.ghost,
                      onPressed: _busy ? null : _decline,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
