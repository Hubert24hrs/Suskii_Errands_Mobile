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

/// Chats: statuses on top (your own "+" first), new matches with their 24 h
/// timers, then conversations. A long press reaches report and block.
class MeetChatsPage extends ConsumerWidget {
  const MeetChatsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final access = ref.watch(meetAccessProvider).value;
    final statusesOn = access?.has(MeetFeature.statuses) ?? false;
    final conversations = ref.watch(meetConversationsProvider);
    final matches = ref.watch(meetMatchesProvider).value ?? const <MeetMatch>[];
    final fresh = <MeetMatch>[
      for (final m in matches)
        if (m.counting) m,
    ];
    return Scaffold(
      backgroundColor: context.meetColors.background,
      appBar: AppBar(title: Text(l10n.meetTabChats)),
      body: RefreshIndicator(
        onRefresh: () async {
          ref
            ..invalidate(meetConversationsProvider)
            ..invalidate(meetMatchesProvider)
            ..invalidate(meetStatusRingProvider);
          await ref.read(meetMatchesProvider.future);
        },
        child: ListView(
          padding: const EdgeInsets.only(bottom: SSpacing.xxl),
          children: <Widget>[
            if (statusesOn) const _StatusRow(),
            if (fresh.isNotEmpty) ...<Widget>[
              _Heading(l10n.meetNewMatches),
              SizedBox(
                height: 96 + MediaQuery.textScalerOf(context).scale(12) * 2.4,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(
                    horizontal: SSpacing.gutter,
                  ),
                  children: <Widget>[
                    for (final m in fresh)
                      Padding(
                        padding: const EdgeInsets.only(right: SSpacing.md),
                        child: SMatchBubble(
                          key: ValueKey<String>('meet.newMatch.${m.matchId}'),
                          photoPath: m.profile.photo?.thumbPath,
                          name: m.profile.firstName,
                          remaining: m.remainingAt(clock.now()),
                          semanticLabel: l10n.meetMatchTimeLeft(
                            m.remainingAt(clock.now()).inHours,
                          ),
                          onTap: () => context.push(
                            m.conversationId == null
                                ? AppRoutes.meetMatchPath(m.matchId)
                                : AppRoutes.meetChatPath(m.conversationId!),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            _Heading(l10n.meetTabChats),
            MeetAsync<List<MeetConversation>>(
              value: conversations,
              onRetry: () => ref.invalidate(meetConversationsProvider),
              loading: const Column(
                children: <Widget>[
                  SSkeletonListTile(),
                  SSkeletonListTile(),
                  SSkeletonListTile(),
                ],
              ),
              data: (list) {
                if (list.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.all(SSpacing.xl),
                    child: SEmptyState(
                      icon: Icons.chat_bubble_outline_rounded,
                      title: l10n.meetChatsEmpty,
                    ),
                  );
                }
                return Column(
                  children: <Widget>[
                    for (final c in list) _Tile(conversation: c),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(
      SSpacing.gutter,
      SSpacing.lg,
      SSpacing.gutter,
      SSpacing.sm,
    ),
    child: Text(text, style: Theme.of(context).textTheme.titleSmall),
  );
}

class _Tile extends StatelessWidget {
  const _Tile({required this.conversation});

  final MeetConversation conversation;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final c = conversation;
    final last = c.lastMessage;
    final time = last == null
        ? null
        : MaterialLocalizations.of(context)
              .formatTimeOfDay(TimeOfDay.fromDateTime(last.at.toLocal()));
    final expires = c.matchExpiresAt;
    return SChatTile(
      key: ValueKey<String>('meet.chat.${c.conversationId}'),
      photoPath: c.profile.photo?.thumbPath,
      name: c.profile.firstName,
      verified: c.profile.verified,
      verifiedLabel: l10n.meetVerified,
      preview: last?.preview,
      timeLabel: time,
      unread: c.unread,
      unreadLabel: l10n.meetUnreadCount(c.unread),
      remaining: expires?.difference(clock.now()),
      onTap: () => context.push(AppRoutes.meetChatPath(c.conversationId)),
      onLongPress: () => showMeetPersonActions(
        context,
        profileId: c.profile.profileId,
        name: c.profile.firstName,
      ),
    );
  }
}

/// Your status first ("+" to post), then matches with something new.
class _StatusRow extends ConsumerWidget {
  const _StatusRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final ring = ref.watch(meetStatusRingProvider).value;
    final entries = ring ?? const <StatusRingEntry>[];
    final mine = entries.where((e) => e.isMe).firstOrNull;
    final others = entries.where((e) => !e.isMe);
    return SizedBox(
      height: 84 + MediaQuery.textScalerOf(context).scale(12) * 1.6,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(
          SSpacing.gutter,
          SSpacing.sm,
          SSpacing.gutter,
          0,
        ),
        children: <Widget>[
          SStoryRing(
            key: const ValueKey<String>('meet.status.mine'),
            photoPath: mine?.profile.photo?.thumbPath,
            label: l10n.meetStatusYours,
            isMe: true,
            segments: mine?.statuses.length ?? 0,
            seen: mine?.statuses.length ?? 0,
            onTap: () => context.push(
              mine == null || mine.statuses.isEmpty
                  ? AppRoutes.meetStatusNew
                  : AppRoutes.meetStatusPath(mine.profile.profileId),
            ),
          ),
          for (final e in others)
            Padding(
              padding: const EdgeInsets.only(left: SSpacing.md),
              child: SStoryRing(
                key: ValueKey<String>('meet.status.${e.profile.profileId}'),
                photoPath: e.profile.photo?.thumbPath,
                label: e.profile.firstName,
                segments: e.statuses.length,
                seen: e.statuses.where((s) => s.seen).length,
                onTap: () =>
                    context.push(AppRoutes.meetStatusPath(e.profile.profileId)),
              ),
            ),
        ],
      ),
    );
  }
}
