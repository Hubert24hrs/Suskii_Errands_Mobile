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
import 'provider_offer_card.dart';

/// Request-detail + offer-composer sheet opened from the provider feed
/// (M8.6). Shows the request summary and either the composer or, when the
/// provider already has a live negotiation on this request, its current row
/// with the actions the turn allows ([ProviderOfferCard]). One idempotency key per intent, kept across retries.
Future<void> showFeedRequestSheet(BuildContext context, JobRequest job) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (BuildContext sheetContext) => Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
      ),
      child: FeedRequestSheet(job: job),
    ),
  );
}

class FeedRequestSheet extends ConsumerStatefulWidget {
  const FeedRequestSheet({required this.job, super.key});

  final JobRequest job;

  @override
  ConsumerState<FeedRequestSheet> createState() => _FeedRequestSheetState();
}

class _FeedRequestSheetState extends ConsumerState<FeedRequestSheet> {
  final TextEditingController _amountController = TextEditingController();
  final TextEditingController _messageController = TextEditingController();
  int? _amountMinor;
  String? _offerKey;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _amountController.dispose();
    _messageController.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on Object catch (error) {
      if (mounted) {
        final message = localizedError(AppLocalizations.of(context), error);
        if (error is AppError && error.code == ErrorCodes.providerNotVerified) {
          // The sheet gives way to the steps, so the reason goes on the page.
          Navigator.of(context).pop();
          showSToast(context, message, isError: true);
          unawaited(context.push(AppRoutes.providerOnboarding));
        } else {
          setState(() => _error = message);
        }
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submit() {
    final minor = _amountMinor;
    if (minor == null || minor <= 0) return Future<void>.value();
    _offerKey ??= newIdempotencyKey();
    final key = _offerKey!;
    final message = _messageController.text.trim();
    return _run(() async {
      await ref
          .read(providerRepositoryProvider)
          .submitOffer(
            requestId: widget.job.id,
            amount: Money(minor, _currency()),
            idempotencyKey: key,
            message: message.isEmpty ? null : message,
          );
      ref.invalidate(myOffersProvider);
      _offerKey = null;
    });
  }

  String _currency() =>
      widget.job.preferredPrice?.currencyCode ??
      ref.read(bootstrapProvider).value?.countryPack.currencyCode ??
      'NGN';

  /// The live row of the provider's thread on this request, whoever wrote
  /// it: their own offer waiting on the customer, or the customer's counter
  /// waiting on them. Answered (`countered`) rows are history.
  Offer? _liveOffer(List<Offer> offers) {
    Offer? live;
    for (final offer in currentOffers(offers)) {
      if (offer.requestId == widget.job.id &&
          offer.status == OfferStatus.pending &&
          (live == null || offer.round > live.round)) {
        live = offer;
      }
    }
    return live;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).languageCode;
    final job = widget.job;

    final categories =
        ref.watch(categoriesProvider).value ?? const <ServiceCategory>[];
    final serviceLabel = serviceNameById(l10n, categories, job.categoryId);

    final myOffers = ref.watch(myOffersProvider);
    final liveOffer = _liveOffer(myOffers.value ?? const <Offer>[]);

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          SSpacing.lg,
          0,
          SSpacing.lg,
          SSpacing.lg,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(serviceLabel, style: theme.textTheme.titleMedium),
                ),
                Text(
                  localDate(context, job.createdAt),
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
            const SizedBox(height: SSpacing.sm),
            Text(job.description, style: theme.textTheme.bodyMedium),
            const SizedBox(height: SSpacing.md),
            _row(l10n.detailPickupLabel, job.pickup.label),
            if (job.pickup.landmarkNote != null)
              _row(l10n.createLandmarkLabel, job.pickup.landmarkNote!),
            if (job.destination != null)
              _row(l10n.detailDestinationLabel, job.destination!.label),
            if (job.scheduledAt != null)
              _row(
                l10n.detailScheduledLabel,
                localDateTime(context, job.scheduledAt!),
              ),
            if (job.preferredPrice != null)
              _row(
                l10n.detailPriceLabel,
                job.preferredPrice!.format(locale: locale),
              ),
            const SizedBox(height: SSpacing.lg),
            if (liveOffer != null)
              ProviderOfferCard(
                key: ValueKey<String>(liveOffer.id),
                offer: liveOffer,
                onAccepted: Navigator.of(context).pop,
              )
            else if (!myOffers.hasValue && !myOffers.hasError)
              // Not the composer yet: there may be a negotiation to answer.
              const SSkeletonCard()
            else
              _composer(l10n, theme),
          ],
        ),
      ),
    );
  }

  Widget _composer(AppLocalizations l10n, ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(l10n.offerComposerTitle, style: theme.textTheme.titleMedium),
        const SizedBox(height: SSpacing.sm),
        SMoneyField(
          label: l10n.offerComposerAmountLabel,
          currencyCode: _currency(),
          controller: _amountController,
          onChangedMinorUnits: (int? value) {
            setState(() {
              _amountMinor = value;
              _offerKey = null;
              _error = null;
            });
          },
        ),
        const SizedBox(height: SSpacing.sm),
        STextField(
          label: l10n.offersCounterMessageLabel,
          controller: _messageController,
          onChanged: (_) => setState(() {
            _offerKey = null;
            _error = null;
          }),
        ),
        const SizedBox(height: SSpacing.md),
        SInlineError(message: _error),
        SButton(
          label: l10n.offerComposerSend,
          loading: _busy,
          onPressed: _busy || _amountMinor == null ? null : _submit,
        ),
      ],
    );
  }

  Widget _row(String label, String value) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: SSpacing.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 120,
            child: Text(label, style: theme.textTheme.bodySmall),
          ),
          Expanded(child: Text(value, style: theme.textTheme.bodyMedium)),
        ],
      ),
    );
  }
}
