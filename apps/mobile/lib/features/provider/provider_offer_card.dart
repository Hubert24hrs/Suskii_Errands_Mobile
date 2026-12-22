import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/labels.dart';
import '../../app/providers.dart';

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
  const ProviderOfferCard({required this.offer, this.onAccepted, super.key});

  final Offer offer;

  /// Called once the customer's counter is accepted. The bargaining is over
  /// then, so a sheet about it closes instead of offering a new price.
  final VoidCallback? onAccepted;

  @override
  ConsumerState<ProviderOfferCard> createState() => _ProviderOfferCardState();
}

class _ProviderOfferCardState extends ConsumerState<ProviderOfferCard> {
  /// One idempotency key per (action, offer) intent, kept across retries.
  final Map<String, String> _actionKeys = <String, String>{};
  bool _busy = false;
  String? _error;

  String _keyFor(String intent) =>
      _actionKeys.putIfAbsent('$intent:${widget.offer.id}', newIdempotencyKey);

  Future<void> _run(
    String intent,
    Future<void> Function(String key) f, {
    VoidCallback? onDone,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await f(_keyFor(intent));
      _actionKeys.remove('$intent:${widget.offer.id}');
      ref.invalidate(myOffersProvider);
      if (mounted) onDone?.call();
    } on Object catch (error) {
      if (mounted) {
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

  Future<void> _openCounter() async {
    final l10n = AppLocalizations.of(context);
    final currency = widget.offer.amount.currencyCode;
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
      'counter:${amount.minorUnits}:$message',
      (String key) => ref
          .read(offerRepositoryProvider)
          .counterOffer(
            offerId: widget.offer.id,
            amount: amount,
            idempotencyKey: key,
            message: message.isEmpty ? null : message,
          ),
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
    return Card(
      key: ValueKey<String>('provider.offer.${offer.id}'),
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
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
              Row(
                children: <Widget>[
                  Expanded(
                    child: SButton(
                      label: l10n.offerAcceptCounter,
                      loading: _busy,
                      onPressed: _busy ? null : _accept,
                    ),
                  ),
                  const SizedBox(width: SSpacing.sm),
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
