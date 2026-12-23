import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/error_l10n.dart';
import '../../../app/external_links.dart';
import '../../../app/meet_providers.dart';
import '../../../app/providers.dart';
import '../common/meet_common.dart';
import '../common/meet_explore_labels.dart';

/// Where the store manages a subscription: Play's page for the product in
/// this app, or Apple's subscriptions page.
String meetVipManageUrl({
  required TargetPlatform platform,
  required String packageName,
  String? productId,
}) {
  if (platform == TargetPlatform.iOS) {
    return 'https://apps.apple.com/account/subscriptions';
  }
  // RevenueCat names a Play product `subscription:base_plan`; Play's page
  // takes the subscription id.
  final sku = productId?.split(':').first;
  if (sku == null || sku.isEmpty) {
    return 'https://play.google.com/store/account/subscriptions';
  }
  return Uri.https('play.google.com', '/store/account/subscriptions', {
    'sku': sku,
    'package': packageName,
  }).toString();
}

/// Weekly, monthly, yearly: the order the tiles are shown in.
int _periodRank(String? period) => switch (period) {
  'P1W' => 0,
  'P1M' => 1,
  'P3M' => 2,
  'P6M' => 3,
  'P1Y' => 4,
  _ => 5,
};

/// The three-tab paywall: Premium, Gold and VIP (ADR-0036). Each tab is a
/// hero, the tier's perks, the store's packages with their intro offers,
/// and Continue. Prices are only ever the store's own strings. The server
/// decides the perks: after a purchase or a restore the app asks it to
/// sync, and shows what it says.
class MeetVipPage extends ConsumerStatefulWidget {
  const MeetVipPage({super.key, this.initialTier = MeetTier.gold});

  final MeetTier initialTier;

  @override
  ConsumerState<MeetVipPage> createState() => _MeetVipPageState();
}

class _MeetVipPageState extends ConsumerState<MeetVipPage> {
  late MeetTier _tier = widget.initialTier;
  final Map<MeetTier, String> _selected = <MeetTier, String>{};
  bool _busy = false;

  /// [buying] is the plan being bought, or null to restore what the store
  /// holds. The tabs go on working while the store answers, so what is said
  /// afterwards never goes by the open one.
  Future<void> _run(
    Future<StorePurchaseOutcome> Function() action, {
    MeetTier? buying,
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    final l10n = AppLocalizations.of(context);
    try {
      // Never buy as an anonymous store customer: the purchase would not
      // reach this account.
      await ref.read(meetBillingIdentityProvider).ensure();
      final outcome = await action();
      if (!mounted) return;
      final message = await _settle(l10n, outcome, buying);
      if (message != null && mounted) showMeetMessage(context, message);
    } on Object catch (error) {
      if (mounted) showMeetMessage(context, localizedError(l10n, error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _settle(
    AppLocalizations l10n,
    StorePurchaseOutcome outcome,
    MeetTier? buying,
  ) async {
    final plan = buying == null ? null : MeetExLabels.tier(l10n, buying);
    switch (outcome) {
      case StorePurchaseCancelled():
        return null;
      case StorePurchasePending() when plan != null:
        return l10n.meetVipPending(plan);
      case StorePurchasePending():
        return l10n.meetVipRestoreDelayed;
      case StorePurchaseFailed(:final code):
        return _storeError(l10n, code, plan);
      case StorePurchased(:final entitled):
        if (plan == null && !entitled) return l10n.meetVipNothingToRestore;
        final repo = ref.read(meetSubscriptionRepositoryProvider);
        MeetEntitlements? now;
        try {
          await repo.syncFromStore();
          now = await repo.getMyEntitlements();
        } on AppError {
          // Rate limited or not set up on the server: the webhook still
          // brings the server up to date, so the purchase is not lost.
          now = null;
        }
        ref
          ..invalidate(meetSubscriptionProvider)
          ..invalidate(meetEntitlementsProvider)
          ..invalidate(meetActivityCountsProvider)
          ..invalidate(meetBoostStatusProvider)
          ..invalidate(meetMemberPrefsProvider)
          // Screens the server refused before the purchase hold that refusal
          // until they are read again (found on the phone: the people map
          // still said "Get Gold" after Gold was bought).
          ..invalidate(meetAreaMapProvider)
          ..invalidate(meetLikesProvider)
          ..invalidate(meetLikesReceivedProvider)
          ..invalidate(meetVisitorsProvider)
          ..invalidate(meetNearbyProvider);
        if (buying == null || plan == null) {
          final restored = now?.topTier;
          return restored == null
              ? l10n.meetVipRestoreDelayed
              : l10n.meetVipRestored(MeetExLabels.tier(l10n, restored));
        }
        return now?.holds(buying) ?? false
            ? l10n.meetPaywallWelcome(plan)
            : l10n.meetVipSuccessDelayed(plan);
    }
  }

  /// Opens the store's page for the subscription behind this tab. The
  /// server's `product_id` is RevenueCat's own id and no store sku, so the
  /// store names the product; when it holds none, its subscription list.
  Future<void> _manage(SubscriptionStore store) async {
    String? productId;
    if (store.isAvailable) {
      try {
        productId = await store.heldProductId(_tier.wire);
      } on Object {
        // Without the product the store's own list still opens.
      }
    }
    if (!mounted) return;
    await openExternalUrl(
      meetVipManageUrl(
        platform: defaultTargetPlatform,
        packageName: ref.read(appPackageNameProvider),
        productId: productId,
      ),
    );
  }

  String _storeError(AppLocalizations l10n, String code, String? plan) =>
      switch (code) {
        StoreErrorCodes.network => l10n.errNetwork,
        StoreErrorCodes.notAllowed => l10n.meetVipErrNotAllowed,
        StoreErrorCodes.alreadyOwned when plan != null =>
          l10n.meetVipErrAlreadyOwned(plan),
        StoreErrorCodes.unavailable => l10n.meetVipUnavailable,
        _ => l10n.meetVipErrFailed,
      };

  String _per(AppLocalizations l10n, String? period, String price) =>
      switch (period) {
        'P1W' => l10n.meetVipPricePerWeek(price),
        'P1M' => l10n.meetVipPricePerMonth(price),
        'P1Y' => l10n.meetVipPricePerYear(price),
        _ => price,
      };

  List<String> _perks(AppLocalizations l10n, MeetTier tier) => switch (tier) {
    MeetTier.premium => <String>[
      l10n.meetPerkMoreLikes,
      l10n.meetPerkMoreChats,
      l10n.meetPerkVisitors,
      l10n.meetPerkRequests,
    ],
    MeetTier.gold => <String>[
      l10n.meetPerkIncludesPremium,
      l10n.meetPerkUnlimited,
      l10n.meetPerkSeeLikes,
      l10n.meetPerkRewind,
      l10n.meetPerkTabs,
      l10n.meetPerkMap,
      l10n.meetPerkWeeklyBoost,
    ],
    MeetTier.vip => <String>[
      l10n.meetPerkVipBadge,
      l10n.meetPerkShownMore,
      l10n.meetPerkThemes,
      l10n.meetPerkReadReceipts,
    ],
  };

  (String, String, IconData) _hero(AppLocalizations l10n, MeetTier tier) =>
      switch (tier) {
        MeetTier.premium => (
          l10n.meetPaywallPremiumHeadline,
          l10n.meetPaywallPremiumBody,
          Icons.forum_rounded,
        ),
        MeetTier.gold => (
          l10n.meetPaywallGoldHeadline,
          l10n.meetPaywallGoldBody,
          Icons.favorite_rounded,
        ),
        MeetTier.vip => (
          l10n.meetPaywallVipHeadline,
          l10n.meetPaywallVipBody,
          Icons.workspace_premium_rounded,
        ),
      };

  String _fineprint(AppLocalizations l10n, StorePackage p, String storeName) {
    final intro = p.introPriceString;
    if (intro == null) return l10n.meetVipLegal(storeName);
    final introText = _per(l10n, p.introPeriod ?? p.period, intro);
    final then = _per(l10n, p.period, p.priceString);
    return '${l10n.meetPaywallIntroThen(introText, p.introCycles ?? 1, then)} '
        '${l10n.meetVipLegal(storeName)}';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final m = context.meetColors;
    final store = ref.watch(subscriptionStoreProvider);
    final held =
        ref.watch(meetEntitlementsProvider).value ?? MeetEntitlements.none;
    final offering = store.isAvailable
        ? ref.watch(meetOfferingProvider(_tier.wire))
        : null;
    final packages = <StorePackage>[...?offering?.value]
      ..sort((a, b) => _periodRank(a.period).compareTo(_periodRank(b.period)));
    final selected =
        packages.where((p) => p.id == _selected[_tier]).firstOrNull ??
        packages.where((p) => p.period == 'P1M').firstOrNull ??
        packages.firstOrNull;
    final holds = held.holds(_tier);
    final sub = held.subscriptionFor(_tier);
    final ends = sub?.currentPeriodEndsAt;
    final endsText = ends == null
        ? null
        : MaterialLocalizations.of(context).formatMediumDate(ends.toLocal());
    final ios = defaultTargetPlatform == TargetPlatform.iOS;
    final storeName = ios ? l10n.meetVipStoreApple : l10n.meetVipStorePlay;
    final (headline, body, icon) = _hero(l10n, _tier);
    final config = ref.watch(appConfigProvider);

    return Scaffold(
      backgroundColor: m.background,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: _Tabs(tier: _tier, onChanged: (t) => setState(() => _tier = t)),
        actions: <Widget>[
          IconButton(
            key: const ValueKey<String>('meet.vip.close'),
            tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
            icon: const Icon(Icons.close_rounded),
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(
          SSpacing.gutter,
          SSpacing.md,
          SSpacing.gutter,
          SSpacing.xxl,
        ),
        children: <Widget>[
          Center(
            child: Container(
              width: 96,
              height: 96,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(colors: m.loveGradient),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: m.love.withValues(alpha: 0.4),
                    blurRadius: 30,
                  ),
                ],
              ),
              child: Icon(icon, size: 46, color: m.onLove),
            ),
          ),
          const SizedBox(height: SSpacing.md),
          Text(
            MeetExLabels.tier(l10n, _tier).toUpperCase(),
            textAlign: TextAlign.center,
            style: theme.textTheme.labelLarge?.copyWith(
              color: m.loveText,
              letterSpacing: 1.6,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: SSpacing.xs),
          Text(
            headline,
            key: ValueKey<String>('meet.vip.headline.${_tier.wire}'),
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: SSpacing.xs),
          Text(
            body,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (holds) ...<Widget>[
            const SizedBox(height: SSpacing.md),
            Card(
              key: const ValueKey<String>('meet.vip.active'),
              child: ListTile(
                leading: const Icon(Icons.verified_rounded),
                title: Text(
                  l10n.meetPaywallActive(MeetExLabels.tier(l10n, _tier)),
                ),
                subtitle: endsText == null
                    ? null
                    : Text(
                        sub?.willRenew ?? false
                            ? l10n.meetVipRenewsOn(endsText)
                            : l10n.meetVipEndsOn(endsText),
                      ),
              ),
            ),
          ],
          const SizedBox(height: SSpacing.lg),
          if (offering == null)
            _Notice(
              key: const ValueKey<String>('meet.vip.unavailable'),
              text: l10n.meetVipUnavailable,
            )
          else if (offering.hasError && !offering.hasValue)
            SErrorState(
              title: l10n.stateErrorGeneric,
              message: localizedError(l10n, offering.error!),
              retryLabel: l10n.actionRetry,
              onRetry: () => ref.invalidate(meetOfferingProvider(_tier.wire)),
            )
          else if (!offering.hasValue)
            const Center(child: CircularProgressIndicator())
          else if (packages.isEmpty)
            _Notice(
              key: const ValueKey<String>('meet.vip.unavailable'),
              text: l10n.meetVipUnavailable,
            )
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                for (final p in packages)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: _PackageTile(
                        package: p,
                        selected: p.id == selected?.id,
                        onTap: () => setState(() => _selected[_tier] = p.id),
                      ),
                    ),
                  ),
              ],
            ),
          const SizedBox(height: SSpacing.lg),
          for (final perk in _perks(l10n, _tier))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: SSpacing.xs),
              child: Row(
                children: <Widget>[
                  Icon(Icons.check_rounded, size: 20, color: m.loveText),
                  const SizedBox(width: SSpacing.sm),
                  Expanded(child: Text(perk, style: theme.textTheme.bodyLarge)),
                ],
              ),
            ),
          const SizedBox(height: SSpacing.lg),
          if (selected != null && !holds) ...<Widget>[
            SButton(
              key: const ValueKey<String>('meet.vip.subscribe'),
              label: l10n.meetPaywallContinue(
                selected.introPriceString ?? selected.priceString,
              ),
              loading: _busy,
              onPressed: _busy
                  ? null
                  : () =>
                        _run(() => store.purchase(selected.id), buying: _tier),
            ),
            const SizedBox(height: SSpacing.sm),
            Text(
              _fineprint(l10n, selected, storeName),
              key: const ValueKey<String>('meet.vip.legal'),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: SSpacing.xs),
            Text(
              l10n.meetPaywallCancelAnytime,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: m.loveText,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
          const SizedBox(height: SSpacing.sm),
          Wrap(
            alignment: WrapAlignment.center,
            children: <Widget>[
              if (store.isAvailable)
                TextButton(
                  key: const ValueKey<String>('meet.vip.restore'),
                  onPressed: _busy ? null : () => _run(store.restore),
                  child: Text(l10n.meetVipRestore),
                ),
              TextButton(
                key: const ValueKey<String>('meet.vip.terms'),
                onPressed: () => openExternalUrl(config.termsUrl),
                child: Text(l10n.meetPaywallTerms),
              ),
              TextButton(
                key: const ValueKey<String>('meet.vip.privacy'),
                onPressed: () => openExternalUrl(config.privacyPolicyUrl),
                child: Text(l10n.meetPaywallPrivacy),
              ),
              if (holds || sub != null)
                TextButton(
                  key: const ValueKey<String>('meet.vip.manage'),
                  onPressed: () => _manage(store),
                  child: Text(l10n.meetVipManage),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Tabs extends StatelessWidget {
  const _Tabs({required this.tier, required this.onChanged});

  final MeetTier tier;
  final ValueChanged<MeetTier> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final m = context.meetColors;
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: dark
            ? Colors.white.withValues(alpha: 0.08)
            : scheme.onSurface.withValues(alpha: 0.06),
        borderRadius: SRadius.borderPill,
      ),
      child: Row(
        children: <Widget>[
          for (final t in MeetTier.values)
            Expanded(
              child: Semantics(
                button: true,
                selected: t == tier,
                child: Material(
                  key: ValueKey<String>('meet.vip.tab.${t.wire}'),
                  color: t == tier ? Colors.white : Colors.transparent,
                  shape: const StadiumBorder(),
                  child: InkWell(
                    customBorder: const StadiumBorder(),
                    onTap: () => onChanged(t),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: SSpacing.sm,
                      ),
                      child: Text(
                        MeetExLabels.tier(l10n, t),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                          color: t == tier
                              ? const Color(0xFF0B1636)
                              : dark
                              ? m.onPhotoMuted
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PackageTile extends StatelessWidget {
  const _PackageTile({
    required this.package,
    required this.selected,
    required this.onTap,
  });

  final StorePackage package;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final m = context.meetColors;
    final p = package;
    final unit = switch (p.period) {
      'P1W' => l10n.meetPaywallWeek,
      'P1M' => l10n.meetPaywallMonth,
      'P1Y' => l10n.meetPaywallYear,
      _ => p.title,
    };
    final intro = p.introPriceString;
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        key: ValueKey<String>('meet.vip.package.${p.id}'),
        borderRadius: SRadius.borderLg,
        onTap: onTap,
        child: Column(
          children: <Widget>[
            SizedBox(
              height: 24,
              child: intro == null
                  ? null
                  : Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: SSpacing.sm,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(colors: m.loveGradient),
                        borderRadius: SRadius.borderPill,
                      ),
                      child: Text(
                        l10n.meetPaywallIntroBadge,
                        style: TextStyle(
                          color: m.onLove,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
            ),
            const SizedBox(height: SSpacing.xs),
            AnimatedContainer(
              duration: SMotion.of(context, SMotion.fast),
              width: double.infinity,
              padding: const EdgeInsets.symmetric(
                vertical: SSpacing.lg,
                horizontal: SSpacing.xs,
              ),
              decoration: BoxDecoration(
                borderRadius: SRadius.borderLg,
                color: selected
                    ? m.love.withValues(alpha: 0.16)
                    : theme.colorScheme.surfaceContainerHighest,
                border: Border.all(
                  color: selected ? m.love : theme.colorScheme.outlineVariant,
                  width: selected ? 2 : 1,
                ),
              ),
              child: Column(
                children: <Widget>[
                  Text(
                    '1',
                    style: theme.textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  Text(unit, style: theme.textTheme.bodySmall),
                  const SizedBox(height: SSpacing.sm),
                  Text(
                    intro ?? p.priceString,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (intro != null)
                    Text(
                      l10n.meetPaywallThen(p.priceString),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.text, super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: SSpacing.md),
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.titleMedium,
    ),
  );
}

/// The small "VIP" mark, on Me and wherever a person's own standing shows.
class MeetVipBadge extends StatelessWidget {
  const MeetVipBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: SSpacing.sm,
        vertical: SSpacing.xxs,
      ),
      decoration: BoxDecoration(
        color: scheme.primary,
        borderRadius: SRadius.borderSm,
      ),
      child: Text(
        AppLocalizations.of(context).meetVipBadge,
        style: Theme.of(context).textTheme.labelSmall
            ?.copyWith(color: scheme.onPrimary),
      ),
    );
  }
}
