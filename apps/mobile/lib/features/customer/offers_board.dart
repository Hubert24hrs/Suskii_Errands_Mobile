import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/feature_switches.dart';
import '../../app/labels.dart';
import '../../app/providers.dart';
import '../../app/router.dart';
import '../shared/verified_badge.dart';

/// Live offers board for one request: realtime offer stream, TTL countdowns
/// rendered against server time, accept/decline/counter with one idempotency
/// key per user intent.
class OffersBoard extends ConsumerStatefulWidget {
  const OffersBoard({required this.requestId, super.key});

  final String requestId;

  @override
  ConsumerState<OffersBoard> createState() => _OffersBoardState();
}

class _OffersBoardState extends ConsumerState<OffersBoard> {
  /// Closest first by default (ADR-0022); "best match" is the server's score.
  bool _closestFirst = true;

  /// One key per intent, kept across retries of the same tap.
  final Map<String, String> _actionKeys = <String, String>{};
  final Set<String> _busy = <String>{};

  String _keyFor(String action, String offerId) =>
      _actionKeys.putIfAbsent('$action:$offerId', newIdempotencyKey);

  void _clearKey(String action, String offerId) =>
      _actionKeys.remove('$action:$offerId');

  Future<void> _run(
    String action,
    String offerId,
    Future<void> Function() f,
  ) async {
    if (_busy.contains(offerId)) return;
    setState(() => _busy.add(offerId));
    try {
      await f();
      _clearKey(action, offerId);
    } on Object catch (error) {
      if (mounted) {
        showSToast(
          context,
          localizedError(AppLocalizations.of(context), error),
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busy.remove(offerId));
    }
  }

  Future<void> _accept(Offer offer) => _run('accept', offer.id, () async {
    await ref
        .read(offerRepositoryProvider)
        .acceptOffer(offer.id, idempotencyKey: _keyFor('accept', offer.id));
    if (mounted) {
      showSToast(context, AppLocalizations.of(context).offersAcceptedNote);
    }
  });

  /// Drops the picked bid and goes back to every bid (`release_pick`).
  Future<void> _chooseAnother() => _run('release', widget.requestId, () async {
    await ref
        .read(offerRepositoryProvider)
        .releasePick(
          widget.requestId,
          idempotencyKey: _keyFor('release', widget.requestId),
        );
  });

  Future<void> _decline(Offer offer) => _run('decline', offer.id, () async {
    await ref
        .read(offerRepositoryProvider)
        .declineOffer(offer.id, idempotencyKey: _keyFor('decline', offer.id));
  });

  Future<void> _openCounter(Offer offer) async {
    final l10n = AppLocalizations.of(context);
    final currency = offer.amount.currencyCode;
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
    // A customer's counter is normally below the provider's price; above it is
    // almost always a slip of the keyboard (a stray digit turned NGN 16,000
    // into NGN 160,006,164 on staging, 2026-12-09). Ask before sending.
    if (amount.minorUnits > offer.amount.minorUnits &&
        !await _confirmAboveAsk(amount, offer.amount)) {
      return;
    }
    // Another price or message is another counter, with its own key.
    final intent = 'counter:${amount.minorUnits}:$message';
    await _run(intent, offer.id, () async {
      await ref
          .read(offerRepositoryProvider)
          .counterOffer(
            offerId: offer.id,
            amount: amount,
            idempotencyKey: _keyFor(intent, offer.id),
            message: message.isEmpty ? null : message,
          );
    });
  }

  Future<bool> _confirmAboveAsk(Money amount, Money ask) async {
    if (!mounted) return false;
    final l10n = AppLocalizations.of(context);
    final locale = Localizations.localeOf(context).toLanguageTag();
    final send = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(l10n.offersCounterAboveAskTitle),
        content: Text(
          l10n.offersCounterAboveAskBody(
            amount.format(locale: locale),
            ask.format(locale: locale),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.actionCancel),
          ),
          TextButton(
            key: const ValueKey<String>('offers.counter.sendAnyway'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.offersCounterSendAnyway),
          ),
        ],
      ),
    );
    return send ?? false;
  }

  /// What the provider has done so far, and nothing where there is nothing
  /// to go by: without ratings the server sends the platform's average, and
  /// without jobs 100% completed. An offer the customer countered is not
  /// ranked, and still has a provider with a record.
  List<String> _record(
    AppLocalizations l10n,
    Offer offer,
    RankedOffer? ranking,
  ) {
    final jobs = offer.providerJobsCompleted;
    final ratings = ranking?.ratingCount ?? offer.providerRatingCount ?? 0;
    final average = ranking?.ratingAvg ?? offer.providerRating;
    return <String>[
      if (ratings > 0)
        l10n.offersRatingWithCount(average.toStringAsFixed(1), ratings),
      if (jobs == 0) l10n.offersNoJobsYet,
      if (jobs != null && jobs > 0) ...<String>[
        l10n.offersJobsDone(jobs),
        if (ranking != null)
          l10n.offersCompletionRate((ranking.completionRate * 100).round()),
      ],
      // The server counts this offer among those it compared.
      if (ranking != null && ranking.factors.offersCompared > 1)
        l10n.offersCompared(ranking.factors.offersCompared - 1),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final offers = ref.watch(offersProvider(widget.requestId));
    final ranked = ref.watch(rankedOffersProvider(widget.requestId));
    final clock = ref.watch(serverClockProvider);
    // Countering a bid picks it: every other bid is on hold until the two
    // agree or the pick is released (2026-12-10).
    final pickedThreadId = ref
        .watch(requestDetailProvider(widget.requestId))
        .value
        ?.pickedThreadId;
    return offers.when(
      loading: () => const Column(
        children: <Widget>[SSkeletonListTile(), SSkeletonListTile()],
      ),
      error: (Object error, _) => SErrorState(
        title: l10n.stateErrorGeneric,
        message: localizedError(l10n, error),
        retryLabel: l10n.actionRetry,
        onRetry: () => ref.invalidate(offersProvider(widget.requestId)),
      ),
      data: (List<Offer> all) {
        // One card per negotiation: an answered (`countered`) row has a newer
        // row in its thread, which is the one to act on.
        final data = currentOffers(all);
        if (data.isEmpty) {
          return SEmptyState(
            icon: Icons.handshake_outlined,
            title: l10n.offersEmpty,
          );
        }
        final rankedList = ranked.value ?? const <RankedOffer>[];
        final rankedById = <String, RankedOffer>{
          for (final RankedOffer r in rankedList) r.offerId: r,
        };
        final offersById = <String, Offer>{for (final Offer o in data) o.id: o};
        // Live offers in the chosen order — closest first, or the server's
        // score — then anything the ranking does not cover (terminal offers)
        // in stream order. Closest first is a stable sort of the score order,
        // so equally near offers keep the server's ranking.
        final byChoice = _closestFirst
            ? (List<RankedOffer>.of(rankedList)..sort(
                (a, b) => (a.distanceKm ?? double.infinity).compareTo(
                  b.distanceKm ?? double.infinity,
                ),
              ))
            : rankedList;
        final ordered = <Offer>[
          for (final RankedOffer r in byChoice)
            if (offersById[r.offerId] case final Offer o) o,
          for (final Offer o in data)
            if (!rankedById.containsKey(o.id)) o,
        ];
        final picked = pickedThreadId == null
            ? null
            : data.where((Offer o) => o.threadId == pickedThreadId).firstOrNull;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (picked != null)
              Padding(
                padding: const EdgeInsets.only(bottom: SSpacing.sm),
                child: Card(
                  key: const ValueKey<String>('offers.picked'),
                  child: Padding(
                    padding: const EdgeInsets.all(SSpacing.md),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Text(
                          l10n.offersPickedBanner(
                            picked.providerName.trim().isEmpty
                                ? l10n.offersUnnamedInText
                                : picked.providerName,
                          ),
                        ),
                        const SizedBox(height: SSpacing.sm),
                        SButton(
                          key: const ValueKey<String>('offers.chooseAnother'),
                          label: l10n.offersChooseAnother,
                          variant: SButtonVariant.secondary,
                          onPressed: _busy.contains(widget.requestId)
                              ? null
                              : _chooseAnother,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (ranked.hasError)
              Padding(
                padding: const EdgeInsets.only(
                  left: SSpacing.md,
                  right: SSpacing.md,
                  bottom: SSpacing.sm,
                ),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        localizedError(l10n, ranked.error!),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    TextButton(
                      onPressed: () => ref.invalidate(
                        rankedOffersProvider(widget.requestId),
                      ),
                      child: Text(l10n.actionRetry),
                    ),
                  ],
                ),
              )
            else if (rankedList.isNotEmpty) ...<Widget>[
              Padding(
                padding: const EdgeInsets.only(bottom: SSpacing.sm),
                child: SegmentedButton<bool>(
                  key: const ValueKey<String>('offers.sort'),
                  segments: <ButtonSegment<bool>>[
                    ButtonSegment<bool>(
                      value: true,
                      label: Text(l10n.offersSortClosest),
                      icon: const Icon(Icons.near_me_outlined),
                    ),
                    ButtonSegment<bool>(
                      value: false,
                      label: Text(l10n.offersSortBest),
                      icon: const Icon(Icons.auto_awesome_outlined),
                    ),
                  ],
                  selected: <bool>{_closestFirst},
                  onSelectionChanged: (Set<bool> v) =>
                      setState(() => _closestFirst = v.first),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(
                  left: SSpacing.md,
                  bottom: SSpacing.sm,
                ),
                child: Text(
                  _closestFirst
                      ? l10n.offersClosestHint
                      : l10n.offersRankedHint,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
            for (final Offer offer in ordered) ...<Widget>[
              SOfferCard(
                offer: offer,
                unnamedLabel: l10n.offersUnnamed,
                acceptLabel: l10n.offersAccept,
                counterLabel: l10n.offersCounter,
                declineLabel: l10n.offersDecline,
                etaLabel: offer.etaMinutes == null
                    ? ''
                    : l10n.offersEta(offer.etaMinutes!),
                // Nothing on the server raises the first level yet, so "New"
                // would stand beside somebody with a hundred jobs.
                trustLabel: switch (offer.providerTrustLevel) {
                  TrustLevel.new_ => null,
                  // The badge says the same word.
                  TrustLevel.verified when offer.providerVerified => null,
                  final level => trustLevelLabel(l10n, level),
                },
                badge: offer.providerVerified ? const VerifiedBadge() : null,
                clockOffset: clock.offset,
                onAccept: _actionable(offer, pickedThreadId)
                    ? () => _accept(offer)
                    : null,
                onCounter: _actionable(offer, pickedThreadId)
                    ? () => _openCounter(offer)
                    : null,
                onDecline: _actionable(offer, pickedThreadId)
                    ? () => _decline(offer)
                    : null,
              ),
              Padding(
                padding: const EdgeInsets.only(
                  left: SSpacing.md,
                  right: SSpacing.md,
                  bottom: SSpacing.xs,
                ),
                child: Wrap(
                  spacing: SSpacing.sm,
                  runSpacing: SSpacing.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    if (rankedById[offer.id]?.factors.cheapest ?? false)
                      Chip(
                        label: Text(l10n.offersFactorBestPrice),
                        visualDensity: VisualDensity.compact,
                      ),
                    for (final fact in _record(
                      l10n,
                      offer,
                      rankedById[offer.id],
                    ))
                      Text(fact, style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(
                  left: SSpacing.md,
                  bottom: SSpacing.sm,
                ),
                // Wraps rather than overflowing at large text sizes; the
                // countdown lives on the card itself.
                child: Wrap(
                  spacing: SSpacing.sm,
                  runSpacing: SSpacing.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Chip(
                      label: Text(offerStatusLabel(l10n, offer.status)),
                      visualDensity: VisualDensity.compact,
                    ),
                    Text(
                      l10n.offersRound(offer.round),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    if (_onHold(offer, pickedThreadId))
                      Text(
                        l10n.offersOnHold,
                        key: ValueKey<String>('offers.onHold.${offer.id}'),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    if (offer.isOwnPendingFor(UserMode.customer))
                      Text(
                        l10n.offerWaitingForProvider,
                        key: ValueKey<String>('offers.waiting.${offer.id}'),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    if (rankedById[offer.id]?.distanceKm case final double km)
                      Text(
                        l10n.offersDistance(km.toStringAsFixed(1)),
                        key: ValueKey<String>('offers.distance.${offer.id}'),
                        style: Theme.of(context).textTheme.bodySmall,
                      )
                    else if (offer.distanceMeters != null)
                      Text(
                        l10n.offersDistance(
                          (offer.distanceMeters! / 1000).toStringAsFixed(1),
                        ),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                  ],
                ),
              ),
            ],
            if (ref.watch(bootstrapProvider).value?.askSuskiiOn ?? false)
              SButton(
                label: l10n.offersAskConcierge,
                variant: SButtonVariant.ghost,
                onPressed: () => context.push(AppRoutes.customerConcierge),
              ),
          ],
        );
      },
    );
  }

  /// Only a pending row the provider wrote is the customer's to answer; the
  /// customer's own counter waits on the provider (ERR_OFFER_NOT_YOUR_TURN).
  /// While a bid is picked, the others wait (ERR_PICK_ACTIVE).
  bool _actionable(Offer offer, String? pickedThreadId) =>
      !_busy.contains(offer.id) &&
      offer.awaitsAnswerFrom(UserMode.customer) &&
      !_onHold(offer, pickedThreadId);

  bool _onHold(Offer offer, String? pickedThreadId) =>
      pickedThreadId != null &&
      offer.threadId != null &&
      offer.threadId != pickedThreadId &&
      offer.status == OfferStatus.pending;
}
