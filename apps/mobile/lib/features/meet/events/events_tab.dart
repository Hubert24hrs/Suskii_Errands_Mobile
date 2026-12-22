import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/providers.dart';
import '../../../app/router.dart';
import '../common/meet_common.dart';
import '../common/meetups_near.dart';
import '../meet_labels.dart';
import '../meet_page.dart';

/// Today's meet-ups, moved into Meet's Nearby tab as ticket cards (design
/// §6.3 item 11). Same data, same join and host flows as the 1.4.0 page,
/// which still shows when Meet v5 is off.
class MeetEventsTab extends StatelessWidget {
  const MeetEventsTab({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return DefaultTabController(
      length: 2,
      child: Stack(
        children: <Widget>[
          Column(
            children: <Widget>[
              TabBar(
                tabs: <Widget>[
                  Tab(text: l10n.meetEventsUpcoming),
                  Tab(text: l10n.meetEventsMine),
                ],
              ),
              const Expanded(
                child: TabBarView(children: <Widget>[_Upcoming(), _Mine()]),
              ),
            ],
          ),
          Positioned(
            right: SSpacing.gutter,
            bottom: SSpacing.gutter,
            child: FloatingActionButton.extended(
              key: const ValueKey<String>('meet.create'),
              heroTag: 'meet.events.create',
              onPressed: () => context.push(AppRoutes.meetNew),
              icon: const Icon(Icons.add_rounded),
              label: Text(l10n.meetCreate),
            ),
          ),
        ],
      ),
    );
  }
}

class _Upcoming extends ConsumerWidget {
  const _Upcoming();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    return _List(
      value: ref.watch(meetupsAroundProvider),
      header: const MeetupsNearLine(
        padding: EdgeInsets.only(bottom: SSpacing.md),
      ),
      empty: SEmptyState(
        icon: Icons.groups_outlined,
        title: l10n.meetEmptyTitle,
        message: l10n.meetEmptyBody,
      ),
      onRetry: () => ref.invalidate(nearbyMeetupsProvider),
    );
  }
}

class _Mine extends ConsumerWidget {
  const _Mine();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    return _List(
      value: ref.watch(myMeetupsProvider),
      // Which says what each one is to them, and what became of it.
      card: (m) => MeetupCard(meetup: m),
      empty: SEmptyState(
        icon: Icons.event_available_outlined,
        title: l10n.meetMineEmpty,
      ),
      onRetry: () => ref.invalidate(myMeetupsProvider),
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(SSpacing.gutter),
    children: const <Widget>[SSkeletonCard(), SSkeletonCard()],
  );
}

class _List extends StatelessWidget {
  const _List({
    required this.value,
    required this.empty,
    required this.onRetry,
    this.header,
    this.card,
  });

  final AsyncValue<List<Meetup>> value;

  /// Draws one meet-up; a ticket when not given.
  final Widget Function(Meetup meetup)? card;

  /// Above the meet-ups, when there are any.
  final Widget? header;
  final Widget empty;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => MeetAsync<List<Meetup>>(
    value: value,
    onRetry: onRetry,
    loading: const _Loading(),
    data: (meetups) => ListView(
      padding: const EdgeInsets.fromLTRB(
        SSpacing.gutter,
        SSpacing.lg,
        SSpacing.gutter,
        SSpacing.xxxl * 2,
      ),
      children: <Widget>[
        if (meetups.isEmpty)
          empty
        else ...<Widget>[
          ?header,
          for (final m in meetups)
            Padding(
              padding: const EdgeInsets.only(bottom: SSpacing.lg),
              child: card?.call(m) ?? MeetTicket(meetup: m),
            ),
        ],
      ],
    ),
  );
}

/// One meet-up as a ticket: date stub, title, when, where, who is going.
class MeetTicket extends StatelessWidget {
  const MeetTicket({required this.meetup, super.key});

  final Meetup meetup;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final m = meetup;
    final local = m.startsAt.toLocal();
    final material = MaterialLocalizations.of(context);
    final colors = context.meetColors.statusBackgrounds;
    return STicketCard(
      key: ValueKey<String>('meet.card.${m.id}'),
      day: '${local.day}',
      month: material.formatShortMonthDay(local).split(' ').first,
      title: m.title,
      when: meetupWhen(context, m.startsAt),
      where: '${meetupTopicLabel(l10n, m.topic)} · ${m.venueName}',
      goingLabel: l10n.meetGoing(m.attendeeCount),
      hostInitial: m.hostFirstName.isEmpty ? null : m.hostFirstName[0],
      coverColors: colors[m.topic.index % colors.length],
      onTap: () => context.push(AppRoutes.meetDetailPath(m.id)),
      menu: m.isHost
          ? null
          : MeetupMenu(meetup: m, color: context.meetColors.onBubbleTheirs),
    );
  }
}
