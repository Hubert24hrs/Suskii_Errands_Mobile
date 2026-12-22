import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_providers.dart';
import '../../../app/router.dart';
import '../boost/boost_sheet.dart';
import '../common/meet_common.dart';
import '../common/meet_perks.dart';

/// Chats: statuses on top (your own "+" first), then Featured (a Boost
/// button and whoever is boosted nearby), new matches with their 24 h
/// timers, the direct-requests inbox, then conversations, which go on as
/// they are scrolled. With no conversations, "Get discovered" opens the
/// boost sheet. A long press reaches report and block.
class MeetChatsPage extends ConsumerWidget {
  const MeetChatsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final access = ref.watch(meetAccessProvider).value;
    final statusesOn = access?.has(MeetFeature.statuses) ?? false;
    final requests = access?.unread?.requests ?? 0;
    final conversations = ref.watch(meetConversationsProvider);
    final chats = conversations.value ?? const <MeetConversation>[];
    final shown = ref.watch(meetChatsShownProvider);
    // As many as were asked for: there may be more. Less a step, they are on
    // their way or did not come.
    final goesOn =
        chats.length >= shown ||
        (chats.length == shown - MeetChatsShown.step &&
            (conversations.isLoading || conversations.hasError));
    final matches = ref.watch(meetMatchesProvider).value ?? const <MeetMatch>[];
    final fresh = <MeetMatch>[
      for (final m in matches)
        if (m.counting) m,
    ];
    return Scaffold(
      backgroundColor: context.meetPageColor,
      appBar: AppBar(
        title: Text(l10n.meetTabChats),
        actions: <Widget>[
          IconButton(
            key: const ValueKey<String>('meet.chats.requests'),
            tooltip: l10n.meetRequestsTitle,
            onPressed: () => context.push(AppRoutes.meetRequests),
            // A larger number would run off the edge of the screen. The row
            // below says it at the size the person reads.
            icon: MediaQuery.withNoTextScaling(
              child: Badge(
                isLabelVisible: requests > 0,
                label: Text(requests > 9 ? '9+' : '$requests'),
                child: const Icon(Icons.mark_email_unread_outlined),
              ),
            ),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref
            ..invalidate(meetConversationsProvider)
            ..invalidate(meetMatchesProvider)
            ..invalidate(meetStatusRingProvider)
            ..invalidate(meetFeaturedProvider)
            ..invalidate(meetReachInboxProvider);
          await ref.read(meetMatchesProvider.future);
        },
        child: ListView(
          padding: const EdgeInsets.only(bottom: SSpacing.xxl),
          children: <Widget>[
            if (statusesOn) const _StatusRow(),
            const _Featured(),
            const _RequestsEntry(),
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
            if (chats.isEmpty)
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
                data: (_) => MeetGetDiscovered(
                  key: const ValueKey<String>('meet.chats.empty'),
                  lead: l10n.meetActivityEmptyLead,
                  emphasis: l10n.meetChatsEmptyEmphasis,
                  body: l10n.meetChatsEmpty,
                  plain: l10n.meetChatsEmpty,
                  onPressed: () => unawaited(showMeetBoostSheet(context)),
                ),
              )
            else ...<Widget>[
              for (final c in chats) _Tile(conversation: c),
              if (goesOn)
                MeetLoadMore(
                  key: ValueKey<int>(chats.length),
                  error: chats.length < shown ? conversations.error : null,
                  onLoad: () => chats.length < shown
                      ? ref.invalidate(meetConversationsProvider)
                      : ref.read(meetChatsShownProvider.notifier).more(),
                ),
            ],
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

  /// The time of a message from today, and the day of an older one.
  static String _when(BuildContext context, DateTime at) {
    final m = MaterialLocalizations.of(context);
    final local = at.toLocal();
    final now = clock.now();
    if (DateUtils.isSameDay(local, now)) {
      return m.formatTimeOfDay(TimeOfDay.fromDateTime(local));
    }
    return local.year == now.year
        ? m.formatShortMonthDay(local)
        : m.formatShortDate(local);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final c = conversation;
    final last = c.lastMessage;
    final expires = c.matchExpiresAt;
    return SChatTile(
      key: ValueKey<String>('meet.chat.${c.conversationId}'),
      photoPath: c.profile.photo?.thumbPath,
      name: c.profile.firstName,
      verified: c.profile.verified,
      verifiedLabel: l10n.meetVerified,
      preview: last?.preview,
      timeLabel: last == null ? null : _when(context, last.at),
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
            onTap: () => context.pushInApp(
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
                onTap: () => context.pushInApp(
                  AppRoutes.meetStatusPath(e.profile.profileId),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Featured: a Boost button first, where there is a boost to be had, then
/// whoever is boosted in the caller's pool.
class _Featured extends ConsumerWidget {
  const _Featured();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final m = context.meetColors;
    final featured =
        ref.watch(meetFeaturedProvider).value ?? const <ExploreCard>[];
    final boostOn = ref.watch(meetPerkInReachProvider(MeetPerks.weeklyBoost));
    if (!boostOn && featured.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _Heading(l10n.meetChatsFeatured),
        SizedBox(
          height: 84 + MediaQuery.textScalerOf(context).scale(12) * 1.6,
          child: ListView(
            key: const ValueKey<String>('meet.chats.featured'),
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: SSpacing.gutter),
            children: <Widget>[
              if (boostOn)
                Semantics(
                  button: true,
                  label: l10n.meetBoostOpen,
                  excludeSemantics: true,
                  child: InkWell(
                    key: const ValueKey<String>('meet.chats.boost'),
                    customBorder: const CircleBorder(),
                    onTap: () => unawaited(showMeetBoostSheet(context)),
                    child: Column(
                      children: <Widget>[
                        Container(
                          width: 64,
                          height: 64,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: LinearGradient(colors: m.loveGradient),
                          ),
                          child: Icon(
                            Icons.rocket_launch_rounded,
                            color: m.onLove,
                          ),
                        ),
                        const SizedBox(height: SSpacing.xs),
                        Text(
                          l10n.meetBoostShort,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ),
              for (final (i, c) in featured.indexed)
                Padding(
                  padding: EdgeInsets.only(
                    left: boostOn || i > 0 ? SSpacing.md : 0,
                  ),
                  child: InkWell(
                    key: ValueKey<String>('meet.featured.${c.profileId}'),
                    customBorder: const CircleBorder(),
                    onTap: () => context.pushInApp(
                      AppRoutes.meetProfilePath(c.profileId),
                    ),
                    child: Column(
                      children: <Widget>[
                        Stack(
                          children: <Widget>[
                            SizedBox.square(
                              dimension: 64,
                              child: SNetworkPhoto(
                                path: c.thumbPath,
                                borderRadius: SRadius.borderPill,
                              ),
                            ),
                            if (c.online)
                              Positioned(
                                right: 2,
                                bottom: 2,
                                child: Container(
                                  width: 14,
                                  height: 14,
                                  decoration: BoxDecoration(
                                    color: meetOnlineGreen,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: m.background,
                                      width: 2,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: SSpacing.xs),
                        Text(c.firstName, style: const TextStyle(fontSize: 12)),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// "3 message requests": the inbox, when it holds anything.
class _RequestsEntry extends ConsumerWidget {
  const _RequestsEntry();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final inbox =
        ref.watch(meetReachInboxProvider).value ?? const <MeetReachRequest>[];
    if (inbox.isEmpty) return const SizedBox.shrink();
    return ListTile(
      key: const ValueKey<String>('meet.chats.requestsEntry'),
      leading: const Icon(Icons.mark_email_unread_outlined),
      title: Text(l10n.meetRequestsCount(inbox.length)),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => context.push(AppRoutes.meetRequests),
    );
  }
}
