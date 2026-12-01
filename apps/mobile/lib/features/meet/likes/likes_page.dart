import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_providers.dart';
import '../../../app/router.dart';
import '../common/meet_common.dart';

/// Likes (design §6.3 item 6). In M1 "Likes you" is a count over generated
/// silhouettes, never photos: who likes you is found by liking faces in
/// Discover. Super interests and winks are shown by name, because the
/// sender chose to be seen. Matches count down their 24 hours.
class MeetLikesPage extends ConsumerWidget {
  const MeetLikesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        backgroundColor: context.meetColors.background,
        appBar: AppBar(
          title: Text(l10n.meetTabLikes),
          bottom: TabBar(
            tabs: <Widget>[
              Tab(text: l10n.meetLikesYou),
              Tab(text: l10n.meetMatchesTab),
              Tab(text: l10n.meetViewedYou),
            ],
          ),
        ),
        body: const TabBarView(
          children: <Widget>[_LikesYou(), _Matches(), _Viewed()],
        ),
      ),
    );
  }
}

class _LikesYou extends ConsumerWidget {
  const _LikesYou();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final likes = ref.watch(meetLikesProvider);
    return MeetAsync<LikesSummary>(
      value: likes,
      onRetry: () => ref.invalidate(meetLikesProvider),
      data: (s) => RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(meetLikesProvider);
          await ref.read(meetLikesProvider.future);
        },
        child: ListView(
          padding: const EdgeInsets.all(SSpacing.gutter),
          children: <Widget>[
            Text(
              l10n.meetLikesCount(s.likesCount),
              key: const ValueKey<String>('meet.likes.count'),
              style: theme.textTheme.headlineSmall,
            ),
            const SizedBox(height: SSpacing.sm),
            Text(
              l10n.meetLikesHowToFind,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (s.likesCount > 0) ...<Widget>[
              const SizedBox(height: SSpacing.lg),
              Row(
                children: <Widget>[
                  for (var i = 0; i < s.likesCount.clamp(0, 4); i++)
                    Padding(
                      padding: const EdgeInsets.only(right: SSpacing.sm),
                      child: SizedBox(
                        width: 64,
                        height: 80,
                        child: ClipRRect(
                          borderRadius: SRadius.borderSm,
                          child: SMeetPlaceholder(seed: 'like-$i'),
                        ),
                      ),
                    ),
                ],
              ),
            ],
            const SizedBox(height: SSpacing.lg),
            SButton(
              key: const ValueKey<String>('meet.likes.discover'),
              label: l10n.meetGoDiscover,
              variant: SButtonVariant.secondary,
              onPressed: () => context.go(AppRoutes.meetDiscover),
            ),
            for (final c in s.superInterests)
              _Person(card: c, line: l10n.meetSuperInterestFrom(c.firstName)),
            for (final c in s.winks)
              _Person(card: c, line: l10n.meetWinkFrom(c.firstName)),
          ],
        ),
      ),
    );
  }
}

class _Person extends StatelessWidget {
  const _Person({required this.card, required this.line});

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
    onTap: () => context.push(AppRoutes.meetProfilePath(card.profileId)),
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

class _Viewed extends ConsumerWidget {
  const _Viewed();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final likes = ref.watch(meetLikesProvider);
    return MeetAsync<LikesSummary>(
      value: likes,
      onRetry: () => ref.invalidate(meetLikesProvider),
      data: (s) => SEmptyState(
        icon: Icons.visibility_outlined,
        title: l10n.meetViewedToday(s.viewsToday),
      ),
    );
  }
}
