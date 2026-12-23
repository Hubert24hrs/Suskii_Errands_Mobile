import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gm;
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/feature_switches.dart';
import '../../../app/meet_providers.dart';
import '../../../app/providers.dart';
import '../../../app/router.dart';
import '../common/meet_common.dart';
import '../common/meetups_near.dart';
import '../meet_labels.dart';
import '../meet_page.dart';
import 'events_tab.dart';

String _countryName(AppLocalizations l10n, String? code) =>
    switch (code?.toUpperCase()) {
      'NG' => l10n.meetCountryNigeria,
      'RW' => l10n.meetCountryRwanda,
      'GH' => l10n.countryGh,
      'KE' => l10n.countryKe,
      'UG' => l10n.countryUg,
      'ZA' => l10n.countryZa,
      'CI' => l10n.countryCi,
      _ => code ?? '',
    };

/// Events (Meet redesign): the person's own meet-ups, then what is on in
/// their city. Topic chips narrow the list; "Trending" is the meet-ups most
/// people are going to; "Near you" (or "Upcoming", while nobody knows where
/// that is) is all of them by day. While the `referrals` switch is on, an
/// "Invite your friends" card shares the person's referral link. A floating
/// Map button shows them all on a map. "+ Host" creates one.
class MeetEventsPage extends ConsumerStatefulWidget {
  const MeetEventsPage({super.key});

  @override
  ConsumerState<MeetEventsPage> createState() => _MeetEventsPageState();
}

class _MeetEventsPageState extends ConsumerState<MeetEventsPage> {
  MeetupTopic? _topic;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final m = context.meetColors;
    final city = ref.watch(meetMyProfileProvider).value?.profile?.area?.label;
    final country = _countryName(l10n, ref.watch(selectedCountryProvider));
    final value = ref.watch(meetupsAroundProvider);
    final areNear = ref.watch(meetupsAreNearProvider) ?? false;
    final referralsOn =
        ref.watch(bootstrapProvider).value?.referralsOn ?? false;
    return Scaffold(
      backgroundColor: m.background,
      appBar: AppBar(
        actions: <Widget>[
          Padding(
            padding: const EdgeInsets.only(right: SSpacing.sm),
            child: TextButton.icon(
              key: const ValueKey<String>('meet.events.host'),
              onPressed: () => context.push(AppRoutes.meetNew),
              icon: const Icon(Icons.add_rounded),
              label: Text(l10n.meetEventsHost),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const ValueKey<String>('meet.events.map'),
        heroTag: 'meet.events.map',
        onPressed: () => context.push(AppRoutes.meetEventsMap),
        icon: const Icon(Icons.map_rounded),
        label: Text(l10n.meetExploreMap),
      ),
      body: RefreshIndicator(
        onRefresh: () {
          ref.invalidate(myMeetupsProvider);
          return refreshMeetupsAround(ref);
        },
        child: ListView(
          padding: const EdgeInsets.only(bottom: 96),
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: SSpacing.gutter),
              child: Text(
                city == null
                    ? l10n.meetEventsHeadlineAnywhere
                    : l10n.meetEventsHeadline(city),
                key: const ValueKey<String>('meet.events.headline'),
                style: meetDisplayStyle(
                  28,
                  theme.brightness == Brightness.dark
                      ? m.onPhoto
                      : theme.colorScheme.onSurface,
                ),
              ),
            ),
            const _MyMeetups(),
            const SizedBox(height: SSpacing.md),
            SizedBox(
              height: 40,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(
                  horizontal: SSpacing.gutter,
                ),
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.only(right: SSpacing.sm),
                    child: ChoiceChip(
                      key: const ValueKey<String>('meet.events.topic.all'),
                      label: Text(l10n.meetEventsAll),
                      selected: _topic == null,
                      onSelected: (_) => setState(() => _topic = null),
                    ),
                  ),
                  for (final t in MeetupTopic.values)
                    Padding(
                      padding: const EdgeInsets.only(right: SSpacing.sm),
                      child: ChoiceChip(
                        key: ValueKey<String>('meet.events.topic.${t.name}'),
                        avatar: Icon(meetupTopicIcon(t), size: 16),
                        label: Text(meetupTopicLabel(l10n, t)),
                        selected: _topic == t,
                        onSelected: (_) =>
                            setState(() => _topic = _topic == t ? null : t),
                      ),
                    ),
                ],
              ),
            ),
            if (value.value?.isNotEmpty ?? false)
              const MeetupsNearLine(
                padding: EdgeInsets.fromLTRB(
                  SSpacing.gutter,
                  SSpacing.md,
                  SSpacing.gutter,
                  0,
                ),
              ),
            MeetAsync<List<Meetup>>(
              value: value,
              onRetry: () => ref
                ..invalidate(myMeetupsProvider)
                ..invalidate(nearbyMeetupsProvider),
              loading: const Column(
                children: <Widget>[
                  SSkeletonListTile(),
                  SSkeletonListTile(),
                  SSkeletonListTile(),
                ],
              ),
              data: (all) {
                final list = <Meetup>[
                  for (final e in all)
                    if (_topic == null || e.topic == _topic) e,
                ];
                if (list.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.all(SSpacing.gutter),
                    child: SEmptyState(
                      key: const ValueKey<String>('meet.events.empty'),
                      icon: Icons.event_outlined,
                      title: l10n.meetEventsNone,
                      actionLabel: l10n.meetEventsHost,
                      onAction: () => context.push(AppRoutes.meetNew),
                    ),
                  );
                }
                final trending = <Meetup>[...list]
                  ..sort((a, b) => b.attendeeCount.compareTo(a.attendeeCount));
                final byDay = <DateTime, List<Meetup>>{};
                for (final e in <Meetup>[
                  ...list,
                ]..sort((a, b) => a.startsAt.compareTo(b.startsAt))) {
                  final l = e.startsAt.toLocal();
                  byDay
                      .putIfAbsent(
                        DateTime(l.year, l.month, l.day),
                        () => <Meetup>[],
                      )
                      .add(e);
                }
                final material = MaterialLocalizations.of(context);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    _Heading(
                      country.isEmpty
                          ? l10n.meetEventsTrendingAnywhere
                          : l10n.meetEventsTrending(country),
                    ),
                    SizedBox(
                      height: 300,
                      child: ListView.separated(
                        key: const ValueKey<String>('meet.events.trending'),
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(
                          horizontal: SSpacing.gutter,
                        ),
                        itemCount: trending.take(6).length,
                        separatorBuilder: (_, _) =>
                            const SizedBox(width: SSpacing.md),
                        itemBuilder: (_, i) => SizedBox(
                          width: 260,
                          child: MeetTicket(meetup: trending[i]),
                        ),
                      ),
                    ),
                    if (referralsOn) const _InviteCard(),
                    _Heading(
                      areNear
                          ? l10n.meetEventsNearYou
                          : l10n.meetEventsUpcoming,
                    ),
                    for (final MapEntry(key: day, value: events)
                        in byDay.entries) ...<Widget>[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          SSpacing.gutter,
                          SSpacing.sm,
                          SSpacing.gutter,
                          SSpacing.xs,
                        ),
                        child: Text(
                          material.formatFullDate(day),
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: m.loveText,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      for (final e in events)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: SSpacing.gutter,
                            vertical: SSpacing.xs,
                          ),
                          child: MeetTicket(
                            key: ValueKey<String>('meet.events.near.${e.id}'),
                            meetup: e,
                          ),
                        ),
                    ],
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

/// The meet-ups the person hosts or goes to: the next one first, what is
/// over last, and past the second only when they ask. Nothing at all for
/// somebody with none.
class _MyMeetups extends ConsumerStatefulWidget {
  const _MyMeetups();

  @override
  ConsumerState<_MyMeetups> createState() => _MyMeetupsState();
}

class _MyMeetupsState extends ConsumerState<_MyMeetups> {
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final value = ref.watch(myMeetupsProvider);
    // Without a connection the list below says so, for both.
    final failed =
        !value.hasValue &&
        value.hasError &&
        !ref.watch(meetupsAroundProvider).hasError;
    if (!failed && (value.value?.isEmpty ?? true)) {
      return const SizedBox.shrink();
    }
    return Column(
      key: const ValueKey<String>('meet.events.mine'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _Heading(l10n.meetTabMine),
        MeetAsync<List<Meetup>>(
          value: value,
          onRetry: () => ref.invalidate(myMeetupsProvider),
          data: (mine) {
            final now = clock.now();
            final list = <Meetup>[
              ...mine.where((e) => e.endsAt.isAfter(now)).toList()
                ..sort((a, b) => a.startsAt.compareTo(b.startsAt)),
              ...mine.where((e) => !e.endsAt.isAfter(now)).toList()
                ..sort((a, b) => b.startsAt.compareTo(a.startsAt)),
            ];
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: SSpacing.gutter),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  for (final e in _all ? list : list.take(2))
                    MeetupCard(meetup: e),
                  if (!_all && list.length > 2)
                    TextButton(
                      key: const ValueKey<String>('meet.events.mine.all'),
                      onPressed: () => setState(() => _all = true),
                      child: Text(l10n.meetExploreSeeAll),
                    ),
                ],
              ),
            );
          },
        ),
      ],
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
      SSpacing.xl,
      SSpacing.gutter,
      SSpacing.sm,
    ),
    child: Text(
      text,
      style: Theme.of(context).textTheme.titleLarge
          ?.copyWith(fontWeight: FontWeight.w800),
    ),
  );
}

/// The person's own referral code and link, copied to share: the Referrals
/// page's code, so it is shown only when that page is (feature_switches.dart).
class _InviteCard extends ConsumerWidget {
  const _InviteCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final m = context.meetColors;
    final summary = ref.watch(referralSummaryProvider).value;
    if (summary == null) return const SizedBox.shrink();
    return Container(
      key: const ValueKey<String>('meet.events.invite'),
      margin: const EdgeInsets.fromLTRB(
        SSpacing.gutter,
        SSpacing.xl,
        SSpacing.gutter,
        0,
      ),
      padding: const EdgeInsets.all(SSpacing.lg),
      decoration: BoxDecoration(
        borderRadius: SRadius.borderXl,
        gradient: LinearGradient(colors: m.loveGradient),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  l10n.meetEventsInviteTitle,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: m.onLove,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: SSpacing.xs),
                Text(
                  l10n.meetEventsInviteBody(summary.code),
                  style: theme.textTheme.bodyMedium?.copyWith(color: m.onLove),
                ),
              ],
            ),
          ),
          const SizedBox(width: SSpacing.md),
          FilledButton.tonal(
            key: const ValueKey<String>('meet.events.invite.copy'),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: summary.shareLink));
              if (context.mounted) {
                showMeetMessage(context, l10n.meetEventsInviteCopied);
              }
            },
            child: Text(l10n.meetEventsInviteAction),
          ),
        ],
      ),
    );
  }
}

/// Every upcoming meet-up on a map; a list when this build has no Maps key.
class MeetEventsMapPage extends ConsumerWidget {
  const MeetEventsMapPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final value = ref.watch(meetupsAroundProvider);
    final hasMaps = ref.watch(appConfigProvider).hasMaps;
    return Scaffold(
      backgroundColor: context.meetColors.background,
      appBar: AppBar(title: Text(l10n.meetEventsMapTitle)),
      body: MeetAsync<List<Meetup>>(
        value: value,
        onRetry: () => ref.invalidate(nearbyMeetupsProvider),
        data: (list) {
          if (list.isEmpty) {
            return SEmptyState(
              icon: Icons.event_outlined,
              title: l10n.meetEventsNone,
            );
          }
          if (!hasMaps) {
            return ListView(
              key: const ValueKey<String>('meet.events.mapList'),
              padding: const EdgeInsets.all(SSpacing.gutter),
              children: <Widget>[
                for (final e in list)
                  Padding(
                    padding: const EdgeInsets.only(bottom: SSpacing.sm),
                    child: MeetTicket(meetup: e),
                  ),
              ],
            );
          }
          final first = list.first.venue;
          return gm.GoogleMap(
            initialCameraPosition: gm.CameraPosition(
              target: gm.LatLng(first.latitude, first.longitude),
              zoom: 11,
            ),
            myLocationButtonEnabled: false,
            markers: <gm.Marker>{
              for (final e in list)
                gm.Marker(
                  markerId: gm.MarkerId(e.id),
                  position: gm.LatLng(e.venue.latitude, e.venue.longitude),
                  infoWindow: gm.InfoWindow(
                    title: e.title,
                    snippet: e.venueName,
                    onTap: () => context.push(AppRoutes.meetDetailPath(e.id)),
                  ),
                ),
            },
          );
        },
      ),
    );
  }
}
