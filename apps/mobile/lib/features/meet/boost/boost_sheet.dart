import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/error_l10n.dart';
import '../../../app/meet_providers.dart';
import '../common/meet_common.dart';
import '../common/meet_perks.dart';

/// The boost lengths the sheet offers, in minutes. 45 is the best value.
const List<int> kMeetBoostMinutes = <int>[30, 45, 60];

/// The `boosts` offering's package for [minutes]: its identifier or product
/// names the length (`meet_boost_45`, `$rc_custom_45min`), else the order.
/// The store products are `meet_boost_30`, `meet_boost_45` and
/// `meet_boost_60` (ADR-0047); the server, not this match, decides how many
/// minutes a purchase is worth.
StorePackage? meetBoostPackage(List<StorePackage> packages, int minutes) {
  for (final p in packages) {
    if (p.id.contains('$minutes') || p.productId.contains('$minutes')) {
      return p;
    }
  }
  final i = kMeetBoostMinutes.indexOf(minutes);
  return packages.length == kMeetBoostMinutes.length && i >= 0
      ? packages[i]
      : null;
}

/// The Profile boost sheet. Closes by itself after about six seconds unless
/// the person touches it, and always has an X.
Future<void> showMeetBoostSheet(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const MeetFrame(child: MeetBoostSheet()),
    );

class MeetBoostSheet extends ConsumerStatefulWidget {
  const MeetBoostSheet({super.key});

  /// How long the sheet stays without a touch.
  static const Duration autoDismiss = Duration(seconds: 6);

  @override
  ConsumerState<MeetBoostSheet> createState() => _MeetBoostSheetState();
}

class _MeetBoostSheetState extends ConsumerState<MeetBoostSheet> {
  Timer? _timer;
  int _minutes = 45;
  bool _busy = false;
  bool _buying = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(MeetBoostSheet.autoDismiss, () {
      if (mounted) Navigator.of(context).maybePop();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _touched() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _useFree() async {
    _touched();
    setState(() => _busy = true);
    final l10n = AppLocalizations.of(context);
    final result = await runMeetAction<MeetBoostResult>(
      context,
      ref,
      MeetIntents.boost,
      (key) =>
          ref.read(meetExploreRepositoryProvider).boost(idempotencyKey: key),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (result == null) return;
    ref
      ..invalidate(meetBoostStatusProvider)
      ..invalidate(meetFeaturedProvider);
    final until = MaterialLocalizations.of(context)
        .formatTimeOfDay(TimeOfDay.fromDateTime(result.endsAt.toLocal()));
    showMeetMessage(context, l10n.meetBoostStarted(until));
    Navigator.of(context).maybePop();
  }

  /// Buys [package] through the store, then asks the server to credit it.
  /// Nothing is granted here: the boost shows once `meet_boost_status` says
  /// so, from the server's own check with RevenueCat or from the webhook.
  Future<void> _buy(StorePackage package) async {
    _touched();
    if (_busy) return;
    setState(() => _busy = _buying = true);
    final l10n = AppLocalizations.of(context);
    String? message;
    var done = false;
    try {
      // Never buy as an anonymous store customer: the purchase would not
      // reach this account.
      await ref.read(meetBillingIdentityProvider).ensure();
      final outcome = await ref
          .read(subscriptionStoreProvider)
          .purchase(package.id);
      switch (outcome) {
        case StorePurchaseCancelled():
          message = null;
        case StorePurchasePending():
          message = l10n.meetBoostPending;
        case StorePurchaseFailed(:final code):
          message = _storeError(l10n, code);
        case StorePurchased(:final transactionId):
          var synced = MeetBoostSyncOutcome.pending;
          if (transactionId != null) {
            try {
              synced = await ref
                  .read(meetSubscriptionRepositoryProvider)
                  .syncBoostPurchase(transactionId: transactionId);
            } on AppError {
              // Rate limited or the server cannot reach RevenueCat: the
              // webhook still credits it, so the purchase is not lost.
            }
          }
          ref
            ..invalidate(meetBoostStatusProvider)
            ..invalidate(meetFeaturedProvider);
          DateTime? until;
          try {
            until = (await ref.read(meetBoostStatusProvider.future))
                .activeUntil;
          } on Object {
            // Paid and synced; the sheet's own read will show the state.
          }
          switch (synced) {
            case MeetBoostSyncOutcome.credited when until != null:
              if (!mounted) return;
              message = l10n.meetBoostStarted(
                MaterialLocalizations.of(context)
                    .formatTimeOfDay(TimeOfDay.fromDateTime(until.toLocal())),
              );
              done = true;
            case MeetBoostSyncOutcome.credited || MeetBoostSyncOutcome.pending:
              message = l10n.meetBoostConfirming;
              done = true;
            case MeetBoostSyncOutcome.notCredited:
              message = l10n.meetBoostNotCredited;
            case MeetBoostSyncOutcome.refunded:
              message = l10n.meetBoostRefunded;
          }
      }
    } on Object catch (error) {
      message = localizedError(l10n, error);
    } finally {
      if (mounted) setState(() => _busy = _buying = false);
    }
    if (!mounted) return;
    if (message != null) showMeetMessage(context, message);
    if (done) Navigator.of(context).maybePop();
  }

  static String _storeError(AppLocalizations l10n, String code) =>
      switch (code) {
        StoreErrorCodes.network => l10n.errNetwork,
        StoreErrorCodes.notAllowed => l10n.meetVipErrNotAllowed,
        StoreErrorCodes.unavailable => l10n.meetVipUnavailable,
        _ => l10n.meetVipErrFailed,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final m = context.meetColors;
    final now = clock.now();
    final status = ref.watch(meetBoostStatusProvider).value;
    final store = ref.watch(subscriptionStoreProvider);
    final packages = store.isAvailable
        ? ref.watch(meetOfferingProvider('boosts')).value ??
              const <StorePackage>[]
        : const <StorePackage>[];
    final me = ref.watch(meetMyProfileProvider).value;
    final photo = <MeetOwnPhoto>[
      for (final p in me?.photos ?? const <MeetOwnPhoto>[])
        if (p.status == MeetPhotoStatus.approved) p,
    ]..sort((a, b) => a.position.compareTo(b.position));
    final active = status?.activeAt(now) ?? false;
    final free = status?.freeAvailableAt(now) ?? false;
    final selected = meetBoostPackage(packages, _minutes);
    // On sale only when the server credits paid boosts and the store has
    // packages; otherwise "Coming soon", as before ADR-0047.
    final soon = packages.isEmpty || !(status?.paidEnabled ?? false);

    return Listener(
      onPointerDown: (_) => _touched(),
      child: Container(
        key: const ValueKey<String>('meet.boost.sheet'),
        decoration: BoxDecoration(
          color: m.surface,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(SRadius.xl),
          ),
        ),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              SSpacing.gutter,
              SSpacing.md,
              SSpacing.gutter,
              SSpacing.lg,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Align(
                  alignment: Alignment.centerRight,
                  child: IconButton(
                    key: const ValueKey<String>('meet.boost.close'),
                    tooltip: MaterialLocalizations.of(context)
                        .closeButtonTooltip,
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ),
                Stack(
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    Container(
                      width: 92,
                      height: 92,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: m.love, width: 3),
                      ),
                      padding: const EdgeInsets.all(3),
                      child: SNetworkPhoto(
                        path: photo.firstOrNull?.thumbPath,
                        borderRadius: SRadius.borderPill,
                      ),
                    ),
                    Positioned(
                      right: -4,
                      bottom: -4,
                      child: Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: LinearGradient(colors: m.loveGradient),
                          border: Border.all(color: m.surface, width: 2),
                        ),
                        child: Icon(
                          Icons.rocket_launch_rounded,
                          size: 18,
                          color: m.onLove,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: SSpacing.md),
                Text(
                  l10n.meetBoostEyebrow,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: m.loveText,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.2,
                  ),
                ),
                const SizedBox(height: SSpacing.xs),
                Text(
                  l10n.meetBoostTitle,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: SSpacing.xs),
                Text(
                  l10n.meetBoostBody,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (active) ...<Widget>[
                  const SizedBox(height: SSpacing.md),
                  Text(
                    l10n.meetBoostActiveUntil(
                      MaterialLocalizations.of(context).formatTimeOfDay(
                        TimeOfDay.fromDateTime(status!.activeUntil!.toLocal()),
                      ),
                    ),
                    key: const ValueKey<String>('meet.boost.active'),
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: m.loveText,
                    ),
                  ),
                ],
                if (free) ...<Widget>[
                  const SizedBox(height: SSpacing.lg),
                  SButton(
                    key: const ValueKey<String>('meet.boost.free'),
                    label: l10n.meetBoostUseFree,
                    icon: Icons.rocket_launch_rounded,
                    loading: _busy && !_buying,
                    onPressed: _busy ? null : _useFree,
                  ),
                ],
                const SizedBox(height: SSpacing.lg),
                Row(
                  children: <Widget>[
                    for (final min in kMeetBoostMinutes)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: _Tile(
                            minutes: min,
                            price: soon
                                ? null
                                : meetBoostPackage(packages, min)?.priceString,
                            best: min == 45,
                            selected: _minutes == min,
                            enabled: !soon,
                            onTap: () => setState(() => _minutes = min),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: SSpacing.lg),
                // A store consumable the server credits (ADR-0047). The price
                // is only ever the store's own localised string.
                SButton(
                  key: const ValueKey<String>('meet.boost.buy'),
                  label: soon || selected == null
                      ? l10n.meetBoostComingSoon
                      : l10n.meetBoostFor(_minutes, selected.priceString),
                  variant: free
                      ? SButtonVariant.secondary
                      : SButtonVariant.primary,
                  loading: _buying,
                  onPressed: soon || selected == null || _busy
                      ? null
                      : () => _buy(selected),
                ),
                const SizedBox(height: SSpacing.sm),
                Text(
                  soon ? l10n.meetBoostSoonNote : l10n.meetBoostOneTime,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (!(status?.hasPerk ?? false) &&
                    ref.watch(meetPlansOnProvider)) ...<Widget>[
                  const SizedBox(height: SSpacing.xs),
                  TextButton(
                    key: const ValueKey<String>('meet.boost.seeGold'),
                    onPressed: () {
                      Navigator.of(context).maybePop();
                      unawaited(openMeetPaywall(context));
                    },
                    child: Text(l10n.meetBoostGoldNote),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({
    required this.minutes,
    required this.price,
    required this.best,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final int minutes;
  final String? price;
  final bool best;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final m = context.meetColors;
    final on = selected && enabled;
    return Semantics(
      button: true,
      selected: on,
      enabled: enabled,
      child: InkWell(
        key: ValueKey<String>('meet.boost.tile.$minutes'),
        borderRadius: SRadius.borderMd,
        onTap: enabled ? onTap : null,
        child: Opacity(
          opacity: enabled ? 1 : 0.5,
          child: Column(
            children: <Widget>[
              SizedBox(
                height: 22,
                child: best
                    ? Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: SSpacing.sm,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(colors: m.loveGradient),
                          borderRadius: SRadius.borderPill,
                        ),
                        child: Text(
                          l10n.meetBoostBestValue,
                          style: TextStyle(
                            color: m.onLove,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      )
                    : null,
              ),
              const SizedBox(height: SSpacing.xs),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: SSpacing.md),
                decoration: BoxDecoration(
                  borderRadius: SRadius.borderMd,
                  color: on
                      ? m.love.withValues(alpha: 0.16)
                      : theme.colorScheme.surfaceContainerHighest,
                  border: Border.all(
                    color: on ? m.love : theme.colorScheme.outlineVariant,
                    width: on ? 2 : 1,
                  ),
                ),
                child: Column(
                  children: <Widget>[
                    Text(
                      '$minutes',
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      l10n.meetBoostMinutes,
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: SSpacing.xs),
                    Text(
                      price ?? l10n.meetBoostSoonShort,
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
