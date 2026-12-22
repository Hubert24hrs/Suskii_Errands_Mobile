import 'dart:async';
import 'dart:ui' as ui;

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_providers.dart';
import '../../../app/router.dart';
import '../boost/boost_sheet.dart';
import '../common/meet_common.dart';
import '../common/meet_perks.dart';
import '../explore/explore_widgets.dart';

/// Activity (Meet redesign): Likes, Matches and Views. Who liked you is a
/// Gold perk and who viewed you a Premium one; without the perk the counts
/// show over blurred placeholders, with the way to the tier. Super
/// interests and winks are always shown by name, because the sender chose
/// to be seen. Rewind brings the last pass back to Home (Gold).
class MeetActivityPage extends ConsumerWidget {
  const MeetActivityPage({super.key});

  Future<void> _rewind(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    final result = await runMeetAction<MeetRewindResult>(
      context,
      ref,
      MeetIntents.rewind,
      (key) =>
          ref.read(meetExploreRepositoryProvider).rewind(idempotencyKey: key),
    );
    if (result == null || !context.mounted) return;
    ref.read(meetLastRewindProvider.notifier).publish(result);
    showMeetMessage(context, l10n.meetRewindDone);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final counts = ref.watch(meetActivityCountsProvider).value;
    final rewindOn = ref.watch(meetPerkInReachProvider(MeetPerks.rewind));
    String tab(String label, int? n) =>
        (n == null || n == 0) ? label : '$label $n';
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        backgroundColor: context.meetColors.background,
        appBar: AppBar(
          title: Text(l10n.meetTabActivity),
          actions: <Widget>[
            if (rewindOn)
              IconButton(
                key: const ValueKey<String>('meet.activity.rewind'),
                tooltip: l10n.meetRewind,
                icon: const Icon(Icons.replay_rounded),
                onPressed: () => unawaited(_rewind(context, ref)),
              ),
          ],
          bottom: TabBar(
            tabs: <Widget>[
              Tab(text: tab(l10n.meetLikesYou, counts?.likes)),
              Tab(text: tab(l10n.meetMatchesTab, counts?.matches)),
              Tab(text: tab(l10n.meetViewedYou, counts?.views)),
            ],
          ),
        ),
        body: const TabBarView(
          children: <Widget>[_Likes(), _Matches(), _Views()],
        ),
      ),
    );
  }
}

class _Likes extends ConsumerWidget {
  const _Likes();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final countsValue = ref.watch(meetActivityCountsProvider);
    final summary = ref.watch(meetLikesProvider).value;
    return MeetAsync<MeetActivityCounts>(
      value: countsValue,
      onRetry: () => ref.invalidate(meetActivityCountsProvider),
      data: (counts) {
        final named = <Widget>[
          for (final c in summary?.superInterests ?? const <MeetCardLite>[])
            _Named(card: c, line: l10n.meetSuperInterestFrom(c.firstName)),
          for (final c in summary?.winks ?? const <MeetCardLite>[])
            _Named(card: c, line: l10n.meetWinkFrom(c.firstName)),
        ];
        Future<void> refresh() async {
          ref
            ..invalidate(meetActivityCountsProvider)
            ..invalidate(meetLikesReceivedProvider)
            ..invalidate(meetLikesProvider);
        }

        if (counts.likes == 0 && named.isEmpty) {
          // Pullable too: a like that arrives while this tab is open must be
          // reachable without restarting the app.
          return RefreshIndicator(
            onRefresh: refresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: <Widget>[
                MeetGetDiscovered(
                  key: const ValueKey<String>('meet.activity.likes.empty'),
                  lead: l10n.meetActivityEmptyLead,
                  emphasis: l10n.meetActivityEmptyLikes,
                  body: l10n.meetActivityEmptyBody,
                  plain: l10n.meetActivityNoLikes,
                  onPressed: () => unawaited(showMeetBoostSheet(context)),
                ),
              ],
            ),
          );
        }
        final Widget people;
        if (!counts.canSeeLikes) {
          people = _Locked(
            count: counts.likes,
            tier: MeetTier.gold,
            title: l10n.meetActivityLikesLocked(counts.likes),
            body: l10n.meetActivityLikesLockedBody,
          );
        } else {
          final likers = ref.watch(meetLikesReceivedProvider);
          people = likers.when(
            data: (list) => list.isEmpty
                ? const SliverToBoxAdapter(child: SizedBox.shrink())
                : MeetTileGrid(
                    cards: list,
                    footer: (c) => c.superInterest
                        ? l10n.meetSuperInterestFrom(c.firstName)
                        : null,
                  ),
            loading: () => const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.all(SSpacing.xl),
                child: Center(child: CircularProgressIndicator()),
              ),
            ),
            error: (e, _) => SliverToBoxAdapter(
              child: meetTierForError(e) == null
                  ? SErrorState(
                      title: l10n.stateErrorGeneric,
                      retryLabel: l10n.actionRetry,
                      onRetry: () => ref.invalidate(meetLikesReceivedProvider),
                    )
                  : MeetPerkUpsell(
                      tier: meetTierForError(e)!,
                      title: l10n.meetActivityLikesLocked(counts.likes),
                      body: l10n.meetActivityLikesLockedBody,
                    ),
            ),
          );
        }
        return RefreshIndicator(
          onRefresh: refresh,
          child: CustomScrollView(
            slivers: <Widget>[
              const SliverToBoxAdapter(child: SizedBox(height: SSpacing.md)),
              people,
              if (named.isNotEmpty)
                SliverPadding(
                  padding: const EdgeInsets.all(SSpacing.gutter),
                  sliver: SliverList.list(children: named),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: SSpacing.xxl)),
            ],
          ),
        );
      },
    );
  }
}

class _Views extends ConsumerWidget {
  const _Views();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final countsValue = ref.watch(meetActivityCountsProvider);
    return MeetAsync<MeetActivityCounts>(
      value: countsValue,
      onRetry: () => ref.invalidate(meetActivityCountsProvider),
      data: (counts) {
        if (counts.views == 0) {
          return ListView(
            children: <Widget>[
              MeetGetDiscovered(
                key: const ValueKey<String>('meet.activity.views.empty'),
                lead: l10n.meetActivityEmptyLead,
                emphasis: l10n.meetActivityEmptyViews,
                body: l10n.meetActivityEmptyBody,
                plain: l10n.meetActivityNoViews,
                onPressed: () => unawaited(showMeetBoostSheet(context)),
              ),
            ],
          );
        }
        if (!counts.canSeeViews) {
          return CustomScrollView(
            slivers: <Widget>[
              const SliverToBoxAdapter(child: SizedBox(height: SSpacing.md)),
              _Locked(
                count: counts.views,
                tier: MeetTier.premium,
                title: l10n.meetActivityViewsLocked(counts.views),
                body: l10n.meetActivityViewsLockedBody,
              ),
            ],
          );
        }
        final visitors = ref.watch(meetVisitorsProvider);
        final now = clock.now();
        return MeetAsync<List<ExploreCard>>(
          value: visitors,
          onRetry: () => ref.invalidate(meetVisitorsProvider),
          data: (list) => CustomScrollView(
            slivers: <Widget>[
              const SliverToBoxAdapter(child: SizedBox(height: SSpacing.md)),
              MeetTileGrid(
                cards: list,
                footer: (c) => c.at == null
                    ? null
                    : l10n.meetActivityViewedAgo(
                        _ago(l10n, now.difference(c.at!)),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  static String _ago(AppLocalizations l10n, Duration d) {
    if (d.inMinutes < 60) return l10n.meetAgoMinutes(d.inMinutes.clamp(1, 59));
    if (d.inHours < 24) return l10n.meetAgoHours(d.inHours);
    return l10n.meetAgoDays(d.inDays);
  }
}

/// Blurred placeholders for people the caller's tier does not show, the
/// count, and the way to the tier.
class _Locked extends StatelessWidget {
  const _Locked({
    required this.count,
    required this.tier,
    required this.title,
    required this.body,
  });

  final int count;
  final MeetTier tier;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final shown = count.clamp(0, 4);
    return SliverList.list(
      children: <Widget>[
        if (shown > 0)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: SSpacing.gutter),
            child: GridView.count(
              key: const ValueKey<String>('meet.activity.blurred'),
              crossAxisCount: 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: SSpacing.sm,
              crossAxisSpacing: SSpacing.sm,
              childAspectRatio: 0.72,
              children: <Widget>[
                for (var i = 0; i < shown; i++)
                  ClipRRect(
                    borderRadius: SRadius.borderLg,
                    child: ImageFiltered(
                      imageFilter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                      child: SMeetPlaceholder(seed: 'activity-$i'),
                    ),
                  ),
              ],
            ),
          ),
        MeetPerkUpsell(tier: tier, title: title, body: body),
      ],
    );
  }
}

class _Named extends StatelessWidget {
  const _Named({required this.card, required this.line});

  final MeetCardLite card;
  final String line;

  @override
  Widget build(BuildContext context) => ListTile(
    key: ValueKey<String>('meet.likes.${card.profileId}'),
    contentPadding: const EdgeInsets.symmetric(vertical: SSpacing.xs),
    leading: SizedBox.square(
      dimension: 48,
      child: SNetworkPhoto(
        path: card.photo?.thumbPath,
        borderRadius: SRadius.borderPill,
      ),
    ),
    title: Text(line),
    trailing: MeetPersonMenu(profileId: card.profileId, name: card.firstName),
    onTap: () => context.pushInApp(AppRoutes.meetProfilePath(card.profileId)),
  );
}

class _Matches extends ConsumerWidget {
  const _Matches();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final matches = ref.watch(meetMatchesProvider);
    return MeetAsync<List<MeetMatch>>(
      value: matches,
      onRetry: () => ref.invalidate(meetMatchesProvider),
      data: (list) {
        if (list.isEmpty) {
          return SEmptyState(
            icon: Icons.favorite_border_rounded,
            title: l10n.meetMatchesEmpty,
          );
        }
        final now = clock.now();
        return GridView.count(
          crossAxisCount: 3,
          padding: const EdgeInsets.all(SSpacing.gutter),
          mainAxisSpacing: SSpacing.lg,
          childAspectRatio: 0.75,
          children: <Widget>[
            for (final m in list)
              SMatchBubble(
                key: ValueKey<String>('meet.match.${m.matchId}'),
                photoPath: m.profile.photo?.thumbPath,
                name: m.profile.firstName,
                remaining: m.counting ? m.remainingAt(now) : null,
                onTap: () => context.push(
                  m.conversationId == null
                      ? AppRoutes.meetMatchPath(m.matchId)
                      : AppRoutes.meetChatPath(m.conversationId!),
                ),
              ),
          ],
        );
      },
    );
  }
}
