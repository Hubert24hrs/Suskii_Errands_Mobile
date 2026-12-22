import 'dart:async';
import 'dart:ui' as ui;

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_providers.dart';
import '../../../app/router.dart';
import '../common/meet_explore_labels.dart';
import '../common/meet_perks.dart';

/// "Looking for love" and the rest, for a person's intent.
String meetIntentLabel(AppLocalizations l10n, MeetIntent intent) =>
    switch (intent) {
      MeetIntent.love => l10n.meetStatusLove,
      MeetIntent.friendship => l10n.meetStatusFriendship,
      MeetIntent.hangout => l10n.meetStatusHangout,
      MeetIntent.open => l10n.meetStatusOpen,
    };

/// "Feeling chill 😌", or null without a mood.
String? meetMoodLine(AppLocalizations l10n, String? mood) => mood == null
    ? null
    : '${MeetExLabels.moodEmoji(mood)} ${MeetExLabels.mood(l10n, mood)}';

/// One person as a portrait tile: photo, pills, name, age, tick, VIP, and
/// the distance. [blurred] hides who it is (a liker without the perk).
class MeetExploreTile extends StatelessWidget {
  const MeetExploreTile({
    required this.card,
    super.key,
    this.blurred = false,
    this.onTap,
    this.footer,
  });

  final ExploreCard card;
  final bool blurred;
  final VoidCallback? onTap;

  /// A line under the name instead of the distance ("Liked you 2h ago").
  final String? footer;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final m = context.meetColors;
    final c = card;
    final photo = SNetworkPhoto(
      path: c.thumbPath,
      borderRadius: SRadius.borderLg,
    );
    final km = c.km;
    final sub =
        footer ?? (km == null ? c.areaLabel : MeetExLabels.km(l10n, km));
    return Semantics(
      button: onTap != null,
      label: blurred ? l10n.meetActivityHidden : c.firstName,
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey<String>('meet.tile.${c.profileId}'),
        borderRadius: SRadius.borderLg,
        onTap: onTap,
        child: ClipRRect(
          borderRadius: SRadius.borderLg,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              if (blurred)
                ImageFiltered(
                  imageFilter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                  child: photo,
                )
              else
                photo,
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 110,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: m.photoScrim,
                        stops: const <double>[0, 0.45, 1],
                      ),
                    ),
                  ),
                ),
              ),
              if (!blurred && (c.online || c.tags.isNotEmpty))
                Positioned(
                  top: SSpacing.sm,
                  left: SSpacing.sm,
                  right: SSpacing.sm,
                  child: Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: meetCardPills(l10n, c).take(2).toList(),
                  ),
                ),
              if (blurred)
                Center(
                  child: Icon(Icons.lock_rounded, color: m.onPhoto, size: 28),
                )
              else
                Positioned(
                  left: SSpacing.sm,
                  right: SSpacing.sm,
                  bottom: SSpacing.sm,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Flexible(
                            child: Text(
                              c.age == null
                                  ? c.firstName
                                  : '${c.firstName}, ${c.age}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: m.onPhoto,
                                fontWeight: FontWeight.w800,
                                fontSize: 16,
                              ),
                            ),
                          ),
                          if (c.verified) ...<Widget>[
                            const SizedBox(width: 4),
                            SVerifiedTick(
                              size: 14,
                              semanticLabel: l10n.meetVerified,
                            ),
                          ],
                          if (c.vip) ...<Widget>[
                            const SizedBox(width: 4),
                            const MeetVipMark(compact: true),
                          ],
                        ],
                      ),
                      if (sub != null)
                        Text(
                          sub,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: m.onPhotoMuted,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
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

/// A two-column portrait grid of people, as a sliver.
class MeetTileGrid extends StatelessWidget {
  const MeetTileGrid({
    required this.cards,
    super.key,
    this.blurred = false,
    this.footer,
    this.onTap,
  });

  final List<ExploreCard> cards;
  final bool blurred;
  final String? Function(ExploreCard card)? footer;
  final void Function(ExploreCard card)? onTap;

  @override
  Widget build(BuildContext context) => SliverPadding(
    padding: const EdgeInsets.symmetric(horizontal: SSpacing.gutter),
    sliver: SliverGrid.builder(
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: SSpacing.sm,
        crossAxisSpacing: SSpacing.sm,
        childAspectRatio: 0.72,
      ),
      itemCount: cards.length,
      itemBuilder: (context, i) {
        final c = cards[i];
        return MeetExploreTile(
          card: c,
          blurred: blurred,
          footer: footer?.call(c),
          onTap: onTap == null
              ? (blurred
                    ? null
                    : () => context.pushInApp(
                        AppRoutes.meetProfilePath(c.profileId),
                      ))
              : () => onTap!(c),
        );
      },
    ),
  );
}

/// What a perk would give, and the way to the tier that carries it. Shown
/// where the server refused with ERR_MEET_PERK_REQUIRED. With no plans on
/// sale there is no way to it, and that is what it says.
class MeetPerkUpsell extends ConsumerWidget {
  const MeetPerkUpsell({
    required this.tier,
    required this.title,
    required this.body,
    super.key,
    this.icon = Icons.lock_open_rounded,
  });

  final MeetTier tier;
  final String title;
  final String body;
  final IconData icon;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final plans = ref.watch(meetPlansOnProvider);
    final theme = Theme.of(context);
    final m = context.meetColors;
    return Container(
      key: ValueKey<String>('meet.upsell.${tier.wire}'),
      margin: const EdgeInsets.all(SSpacing.gutter),
      padding: const EdgeInsets.all(SSpacing.lg),
      decoration: BoxDecoration(
        borderRadius: SRadius.borderXl,
        gradient: LinearGradient(
          colors: <Color>[
            m.love.withValues(alpha: 0.22),
            m.love.withValues(alpha: 0.06),
          ],
        ),
        border: Border.all(color: m.love.withValues(alpha: 0.4)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 36, color: m.loveText),
          const SizedBox(height: SSpacing.sm),
          Text(
            title,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: SSpacing.xs),
          Text(
            plans ? body : l10n.meetFeatureOff,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (plans) ...<Widget>[
            const SizedBox(height: SSpacing.md),
            SButton(
              key: const ValueKey<String>('meet.upsell.open'),
              label: l10n.meetUpsellGet(MeetExLabels.tier(l10n, tier)),
              expand: false,
              onPressed: () => unawaited(openMeetPaywall(context, tier: tier)),
            ),
          ],
        ],
      ),
    );
  }
}

/// "New people at 18:00", with Gold as the way to more now.
class MeetRefreshNotice extends ConsumerWidget {
  const MeetRefreshNotice({required this.at, super.key});

  final DateTime at;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final gold =
        ref.watch(meetEntitlementsProvider).value?.holds(MeetTier.gold) ??
        false;
    final plans = ref.watch(meetPlansOnProvider);
    final local = at.toLocal();
    final now = clock.now();
    final time = TimeOfDay.fromDateTime(local).format(context);
    final when = local.day == now.day ? time : l10n.meetExploreTomorrow(time);
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(
            SSpacing.gutter,
            SSpacing.xl,
            SSpacing.gutter,
            0,
          ),
          child: Text(
            l10n.meetExploreRefreshes(when),
            key: const ValueKey<String>('meet.explore.refreshes'),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ),
        if (!gold && plans)
          MeetPerkUpsell(
            tier: MeetTier.gold,
            title: l10n.meetExploreMoreTitle,
            body: l10n.meetExploreMoreBody,
            icon: Icons.all_inclusive_rounded,
          ),
      ],
    );
  }
}
