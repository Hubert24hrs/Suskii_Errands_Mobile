import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/external_links.dart';
import '../../app/labels.dart';
import '../../app/providers.dart';
import '../../app/router.dart';
import '../shared/map_link.dart';
import '../shared/request_photos.dart';
import 'provider_offer_card.dart';

/// Request-detail + offer-composer sheet opened from the provider feed
/// (M8.6). Shows the request summary, then the provider's negotiation on it
/// as it stands ([ProviderOfferCard]), and the composer only while the server
/// would take an offer. One idempotency key per intent, kept across retries.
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
  static const Set<JobStatus> _takesOffers = <JobStatus>{
    JobStatus.published,
    JobStatus.offersReceived,
    JobStatus.negotiating,
  };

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
          // The errand may be taken, or the offer made and only the answer
          // lost: either shows in these.
          ref
            ..invalidate(myOffersProvider)
            ..invalidate(myOfferRequestsProvider);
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

  /// The newest row of the provider's thread on this request, whoever wrote
  /// it and whatever became of it. Answered (`countered`) rows are history.
  Offer? _latest(List<Offer> offers) {
    Offer? latest;
    for (final offer in currentOffers(offers)) {
      if (offer.requestId != widget.job.id) continue;
      if (latest == null ||
          offer.round > latest.round ||
          (offer.round == latest.round &&
              offer.createdAt.isAfter(latest.createdAt))) {
        latest = offer;
      }
    }
    return latest;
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
    final offer = _latest(myOffers.value ?? const <Offer>[]);
    // Asked for once there is an offer, not for every errand looked at.
    final errands = offer == null
        ? const AsyncValue<Map<String, OfferRequest>>.loading()
        : ref.watch(myOfferRequestsProvider);
    // An answer moves the errand on too, and the next offer is a new one even
    // where the answer to the last one was lost.
    ref.listen<String?>(
      myOffersProvider.select((o) {
        if (!o.hasValue) return null;
        final latest = _latest(o.requireValue);
        return '${latest?.id} ${latest?.status.name}';
      }),
      (before, _) {
        if (before == null) return;
        ref.invalidate(myOfferRequestsProvider);
        setState(() {
          _offerKey = null;
          _error = null;
        });
      },
    );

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
            RequestPhotos(paths: job.mediaPaths),
            _place(l10n, l10n.detailPickupLabel, job.pickup),
            if (job.pickup.point != null)
              Padding(
                padding: const EdgeInsets.only(bottom: SSpacing.sm),
                child: Text(
                  l10n.feedAreaNote,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            if (job.destination case final PlaceRef destination)
              destination.point == null && destination.label.isEmpty
                  ? _row(l10n.detailDestinationLabel, l10n.feedIncludesDropOff)
                  : _place(l10n, l10n.detailDestinationLabel, destination),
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
            if (job.itemFloat case final Money goods
                when goods.minorUnits > 0) ...<Widget>[
              const SizedBox(height: SSpacing.xs),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(SSpacing.md),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        Icons.shopping_bag_outlined,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: SSpacing.md),
                      Expanded(
                        child: Text(
                          l10n.feedGoodsMoney(goods.format(locale: locale)),
                          style: theme.textTheme.bodyMedium,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: SSpacing.lg),
            if (offer != null) ...<Widget>[
              // One key for the whole negotiation: a counter typed while the
              // other side moves on is still sent, and refused with a reason.
              ProviderOfferCard(
                key: const ValueKey<String>('feed.offer'),
                offer: offer,
                errandStatus: errands.value?[job.id]?.status,
                onAccepted: Navigator.of(context).pop,
              ),
              ?_afterAnswer(l10n, theme, offer.status, errands),
            ] else if (!myOffers.hasValue && !myOffers.hasError)
              // Not the composer yet: there may be a negotiation to answer.
              const SSkeletonCard()
            else
              _composer(l10n, theme),
          ],
        ),
      ),
    );
  }

  /// What follows an answered offer: the form for another one, or why there is
  /// none. `create_offer` refuses once an offer was declined, by either side,
  /// and once the errand is off the market.
  Widget? _afterAnswer(
    AppLocalizations l10n,
    ThemeData theme,
    OfferStatus status,
    AsyncValue<Map<String, OfferRequest>> errands,
  ) {
    final errand = errands.value?[widget.job.id]?.status;
    final Widget next;
    switch (status) {
      case OfferStatus.pending || OfferStatus.countered || OfferStatus.accepted:
        return null;
      case OfferStatus.declined:
        next = Text(
          l10n.offerDeclinedForGood,
          style: theme.textTheme.bodyLarge,
        );
      case OfferStatus.withdrawn || OfferStatus.expired:
        if (errand == null && errands.isLoading) {
          next = const SSkeletonCard();
        } else if (_takesOffers.contains(errand) ||
            // Not known: the server says so if it is closed.
            (errand == null && errands.hasError)) {
          next = _composer(l10n, theme);
        } else {
          next = Text(l10n.offerErrandClosed, style: theme.textTheme.bodyLarge);
        }
    }
    return Padding(
      padding: const EdgeInsets.only(top: SSpacing.lg),
      child: next,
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

  /// One end of the errand as far as the server tells before the payment: a
  /// point rounded to about a kilometre, and usually no name.
  Widget _place(AppLocalizations l10n, String label, PlaceRef place) {
    final at = place.point;
    return _line(
      label,
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (place.label.isNotEmpty)
            Text(place.label, style: Theme.of(context).textTheme.bodyMedium),
          if (at != null)
            MapLink(
              label: l10n.feedSeeArea,
              url: mapPlaceUrl(at),
              place: label,
            ),
        ],
      ),
      // The link brings its own height of a finger.
      alignment: at == null
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
    );
  }

  Widget _row(String label, String value) =>
      _line(label, Text(value, style: Theme.of(context).textTheme.bodyMedium));

  Widget _line(
    String label,
    Widget value, {
    CrossAxisAlignment alignment = CrossAxisAlignment.start,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: SSpacing.sm),
    child: Row(
      crossAxisAlignment: alignment,
      children: <Widget>[
        SizedBox(
          width: 120,
          child: Text(label, style: Theme.of(context).textTheme.bodySmall),
        ),
        Expanded(child: value),
      ],
    ),
  );
}
