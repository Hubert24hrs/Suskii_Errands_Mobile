import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gm;
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_providers.dart';
import '../../../app/providers.dart';
import '../../../app/router.dart';
import '../boost/boost_sheet.dart';
import '../common/meet_common.dart';
import '../common/meet_explore_labels.dart';
import '../common/meet_perks.dart';
import '../me/basics_page.dart';
import '../nearby/nearby_page.dart';
import 'card_stack_page.dart';
import 'explore_widgets.dart';

enum _Segment { nearby, popular, map }

/// Explore (Meet redesign): Nearby, Popular and Map. The feeds open on a
/// spotlight card, then people by area in a two-column grid that loads more
/// as it scrolls. When the server says when the feed next refreshes, that
/// is shown with a way to Gold, which refreshes it now. The map counts
/// people per area and is a Gold perk.
class MeetExplorePage extends ConsumerStatefulWidget {
  const MeetExplorePage({super.key});

  @override
  ConsumerState<MeetExplorePage> createState() => _MeetExplorePageState();
}

class _MeetExplorePageState extends ConsumerState<MeetExplorePage> {
  _Segment _segment = _Segment.nearby;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final m = context.meetColors;
    final theme = Theme.of(context);
    // Explore is people nearby (`meet_explore` needs `meet.nearby`); where
    // that is switched off, the Nearby page stands in, which shows Events.
    final access = ref.watch(meetAccessProvider).value;
    if (access != null && !access.has(MeetFeature.nearby)) {
      return const MeetNearbyPage();
    }
    return Scaffold(
      backgroundColor: m.background,
      floatingActionButton: _segment == _Segment.map
          ? null
          : FloatingActionButton.extended(
              key: const ValueKey<String>('meet.explore.moods'),
              heroTag: 'meet.explore.moods',
              backgroundColor: const Color(0xFF17171C),
              foregroundColor: Colors.white,
              shape: const StadiumBorder(),
              onPressed: () => unawaited(showMeetMoodSheet(context)),
              icon: const CircleAvatar(
                radius: 15,
                backgroundColor: Color(0xFF3A3A42),
                child: Icon(
                  Icons.sentiment_satisfied_alt_rounded,
                  size: 18,
                  color: Colors.white,
                ),
              ),
              label: Text(
                l10n.meetExploreMoods,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 16,
                ),
              ),
            ),
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                SSpacing.gutter,
                SSpacing.md,
                SSpacing.gutter,
                SSpacing.md,
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      l10n.meetTabExplore,
                      style: theme.textTheme.headlineMedium?.copyWith(
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.5,
                      ),
                    ),
                  ),
                  _RoundIconButton(
                    key: const ValueKey<String>('meet.explore.filters'),
                    icon: Icons.tune_rounded,
                    tooltip: l10n.meetFilters,
                    onPressed: () =>
                        unawaited(context.push(AppRoutes.meetFilters)),
                  ),
                  const SizedBox(width: SSpacing.sm),
                  _RoundIconButton(
                    key: const ValueKey<String>('meet.explore.boost'),
                    icon: Icons.rocket_launch_rounded,
                    iconColor: const Color(0xFFFFA000),
                    tooltip: l10n.meetBoostTitle,
                    onPressed: () => unawaited(showMeetBoostSheet(context)),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: SSpacing.gutter),
              child: _Segments(
                key: const ValueKey<String>('meet.explore.segments'),
                selected: _segment,
                onSelected: (s) => setState(() => _segment = s),
              ),
            ),
            Expanded(
              child: switch (_segment) {
                _Segment.nearby => const _Feed(
                  key: ValueKey<String>('meet.explore.nearby'),
                  tab: ExploreTab.nearby,
                ),
                _Segment.popular => const _Feed(
                  key: ValueKey<String>('meet.explore.popular'),
                  tab: ExploreTab.popular,
                ),
                _Segment.map => const _AreaMap(),
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// A white circle with a soft shadow, for the header's filter and boost.
class _RoundIconButton extends StatelessWidget {
  const _RoundIconButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    super.key,
    this.iconColor,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Tooltip(
      message: tooltip,
      child: Material(
        color: theme.colorScheme.surface,
        shape: const CircleBorder(),
        elevation: 2,
        shadowColor: Colors.black26,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onPressed,
          child: SizedBox(
            width: 48,
            height: 48,
            child: Icon(
              icon,
              size: 22,
              color: iconColor ?? theme.colorScheme.onSurface,
            ),
          ),
        ),
      ),
    );
  }
}

/// Nearby, Popular and Map as three equal parts of one grey pill; the
/// chosen one is a white pill inside it.
class _Segments extends StatelessWidget {
  const _Segments({
    required this.selected,
    required this.onSelected,
    super.key,
  });

  final _Segment selected;
  final ValueChanged<_Segment> onSelected;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final m = context.meetColors;
    final track = theme.colorScheme.onSurface.withValues(alpha: 0.07);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.5);
    Widget part(_Segment s, IconData icon, String label, Color accent) {
      final on = s == selected;
      return Expanded(
        child: Semantics(
          button: true,
          selected: on,
          child: GestureDetector(
            key: ValueKey<String>('meet.explore.segment.${s.name}'),
            behavior: HitTestBehavior.opaque,
            onTap: () => onSelected(s),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              height: 44,
              decoration: BoxDecoration(
                color: on ? theme.colorScheme.surface : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
                boxShadow: on
                    ? const <BoxShadow>[
                        BoxShadow(
                          color: Color(0x1F000000),
                          blurRadius: 6,
                          offset: Offset(0, 2),
                        ),
                      ]
                    : null,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(icon, size: 18, color: on ? accent : muted),
                    const SizedBox(width: 6),
                    Text(
                      label,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: on ? FontWeight.w800 : FontWeight.w600,
                        color: on ? theme.colorScheme.onSurface : muted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: track,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: <Widget>[
          part(
            _Segment.nearby,
            Icons.near_me_rounded,
            l10n.meetExploreNearby,
            m.love,
          ),
          part(
            _Segment.popular,
            Icons.local_fire_department_rounded,
            l10n.meetExplorePopular,
            const Color(0xFFFF7A00),
          ),
          part(
            _Segment.map,
            Icons.map_rounded,
            l10n.meetExploreMap,
            const Color(0xFF3B82F6),
          ),
        ],
      ),
    );
  }
}

class _Feed extends ConsumerStatefulWidget {
  const _Feed({required this.tab, super.key});

  final ExploreTab tab;

  @override
  ConsumerState<_Feed> createState() => _FeedState();
}

class _FeedState extends ConsumerState<_Feed> {
  final List<ExploreCard> _items = <ExploreCard>[];
  List<ExploreCard> _spotlight = const <ExploreCard>[];
  List<ExploreArea> _areas = const <ExploreArea>[];
  DateTime? _refreshesAt;
  int? _next = 0;
  bool _loading = false;
  Object? _error;

  /// Where the current pass through the feed starts in [_items]. At the end
  /// the feed starts again from the top (owner, 2026-12-10), so the same
  /// person may appear once per pass but never twice in one.
  int _passStart = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  /// Bumped by a pull to refresh, so a page still on its way for the old
  /// list is dropped rather than appended to the new one.
  int _generation = 0;

  Future<void> _load({bool reset = false}) async {
    if (_loading && !reset) return;
    if (reset) {
      _generation++;
      _items.clear();
      _passStart = 0;
      _next = 0;
      _error = null;
      _refreshesAt = null;
    }
    final offset = _next;
    if (offset == null) return;
    final generation = _generation;
    setState(() => _loading = true);
    try {
      final page = await ref
          .read(meetExploreRepositoryProvider)
          .explore(tab: widget.tab, offset: offset);
      if (!mounted || generation != _generation) return;
      setState(() {
        if (offset == 0 && _passStart == 0) {
          _spotlight = page.spotlight;
          _areas = page.areas;
        }
        _refreshesAt = page.refreshesAt ?? _refreshesAt;
        final have = {for (final c in _items.skip(_passStart)) c.profileId};
        _items.addAll(page.items.where((c) => have.add(c.profileId)));
        if (page.nextOffset != null && page.items.isNotEmpty) {
          _next = page.nextOffset;
        } else if (page.refreshesAt == null &&
            _items.length > _passStart &&
            !(offset == 0 && page.items.isEmpty)) {
          // The end, with the day's limit not reached: start again from the
          // top. A plan's daily limit (refreshesAt) still ends the feed.
          _passStart = _items.length;
          _next = 0;
        } else {
          _next = null;
        }
        _error = null;
      });
    } on Object catch (error) {
      if (mounted && generation == _generation) {
        setState(() => _error = error);
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final error = _error;
    if (error != null && _items.isEmpty && _spotlight.isEmpty) {
      final tier = meetTierForError(error);
      if (tier != null) {
        return ListView(
          children: <Widget>[
            MeetPerkUpsell(
              tier: tier,
              title: l10n.meetStackLockedTitle(
                meetStackTitle(l10n, widget.tab),
              ),
              body: l10n.meetStackLockedBody,
            ),
          ],
        );
      }
      return MeetAsync<void>(
        value: AsyncValue<void>.error(error, StackTrace.empty),
        onRetry: () => unawaited(_load(reset: true)),
        data: (_) => const SizedBox.shrink(),
      );
    }
    if (_items.isEmpty && _spotlight.isEmpty) {
      if (_loading || _next == 0) {
        return const Center(child: CircularProgressIndicator());
      }
      // At the day's limit with nobody already shown left to show (all of
      // them liked or passed), the server sends no one and a refresh time:
      // people are there, so say when they are back, not that nobody is.
      final refreshes = _refreshesAt;
      if (refreshes != null) {
        return ListView(children: <Widget>[_RefreshNotice(at: refreshes)]);
      }
      return ListView(
        padding: const EdgeInsets.all(SSpacing.gutter),
        children: <Widget>[
          SEmptyState(
            key: const ValueKey<String>('meet.explore.empty'),
            icon: Icons.explore_outlined,
            title: l10n.meetStackEmpty,
          ),
        ],
      );
    }
    // People by area, in the order the server ranked them.
    final byArea = <String, List<ExploreCard>>{};
    for (final c in _items) {
      byArea.putIfAbsent(c.areaLabel ?? '', () => <ExploreCard>[]).add(c);
    }
    final refreshes = _refreshesAt;
    final counts = <String, int>{for (final a in _areas) a.areaLabel: a.count};
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.metrics.extentAfter < 600 && !_loading && _next != null) {
          unawaited(_load());
        }
        return false;
      },
      child: RefreshIndicator(
        onRefresh: () => _load(reset: true),
        child: CustomScrollView(
          slivers: <Widget>[
            if (_spotlight.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(top: SSpacing.lg),
                  child: _Spotlight(
                    cards: _spotlight,
                    onGone: (id) => setState(
                      () => _spotlight = <ExploreCard>[
                        for (final c in _spotlight)
                          if (c.profileId != id) c,
                      ],
                    ),
                  ),
                ),
              ),
            for (final MapEntry(key: area, value: cards)
                in byArea.entries) ...<Widget>[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    SSpacing.gutter,
                    SSpacing.lg,
                    SSpacing.gutter,
                    SSpacing.sm,
                  ),
                  child: Text.rich(
                    TextSpan(
                      children: <InlineSpan>[
                        TextSpan(
                          text: (area.isEmpty ? l10n.meetExploreAround : area)
                              .toUpperCase(),
                        ),
                        TextSpan(
                          text: '  ${counts[area] ?? cards.length}',
                          style: TextStyle(
                            color: theme.colorScheme.onSurface.withValues(
                              alpha: 0.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.1,
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                    ),
                  ),
                ),
              ),
              MeetTileGrid(cards: cards),
            ],
            if (_loading)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(SSpacing.lg),
                  child: Center(child: CircularProgressIndicator()),
                ),
              ),
            if (_next == null && refreshes != null)
              SliverToBoxAdapter(child: _RefreshNotice(at: refreshes)),
            // Room for the Moods button over the last row.
            const SliverToBoxAdapter(child: SizedBox(height: 96)),
          ],
        ),
      ),
    );
  }
}

/// The spotlight: "SPOTLIGHT 6" and See all, a line on who is in it, then
/// one card at a time, swiped sideways, short enough that the grid below
/// shows. See all lists everybody in it for a member; anybody else gets the
/// Gold paywall.
///
/// Every boosted person gets a turn: the card it opens on moves to the next
/// person every few minutes, and the cards slide on by themselves every 30
/// seconds, pausing while somebody is touching them.
class _Spotlight extends ConsumerStatefulWidget {
  const _Spotlight({required this.cards, required this.onGone});

  final List<ExploreCard> cards;
  final ValueChanged<String> onGone;

  @override
  ConsumerState<_Spotlight> createState() => _SpotlightState();
}

class _SpotlightState extends ConsumerState<_Spotlight> {
  /// How long each boosted person stays in front (owner, 2026-12-06).
  static const Duration _advance = Duration(seconds: 30);
  static const int _turnMinutes = 5;

  final PageController _pages = PageController(viewportFraction: 0.9);
  Timer? _timer;
  bool _touching = false;

  /// The cards starting from whoever's turn it is now.
  List<ExploreCard> get cards {
    final all = widget.cards;
    if (all.length < 2) return all;
    final turn =
        clock.now().millisecondsSinceEpoch ~/
        Duration.millisecondsPerMinute ~/
        _turnMinutes;
    final start = turn % all.length;
    return <ExploreCard>[...all.skip(start), ...all.take(start)];
  }

  @override
  void initState() {
    super.initState();
    _restartTimer();
  }

  /// A swipe by hand starts the wait again, so whoever it brings to the
  /// front gets the whole [_advance] too.
  void _restartTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(_advance, (_) => _next());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pages.dispose();
    super.dispose();
  }

  void _next() {
    final n = widget.cards.length;
    if (!mounted || _touching || n < 2 || !_pages.hasClients) return;
    final at = (_pages.page ?? 0).round();
    final to = at + 1 >= n ? 0 : at + 1;
    if (to == 0 || MediaQuery.of(context).disableAnimations) {
      _pages.jumpToPage(to);
    } else {
      unawaited(
        _pages.animateToPage(
          to,
          duration: const Duration(milliseconds: 450),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final cards = this.cards;
    final onGone = widget.onGone;
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.55);
    final width = MediaQuery.sizeOf(context).width;
    // Held while the spotlight shows, so See all knows who is a member.
    ref.watch(meetEntitlementsProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: SSpacing.gutter),
          child: Row(
            children: <Widget>[
              Container(
                width: 8,
                height: 8,
                decoration: const BoxDecoration(
                  color: meetOnlineGreen,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: <InlineSpan>[
                      TextSpan(text: l10n.meetExploreSpotlight.toUpperCase()),
                      TextSpan(
                        text: '  ${cards.length}',
                        style: TextStyle(
                          color: theme.colorScheme.onSurface.withValues(
                            alpha: 0.4,
                          ),
                        ),
                      ),
                    ],
                  ),
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.1,
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                  ),
                ),
              ),
              TextButton(
                key: const ValueKey<String>('meet.explore.seeAll'),
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(48, 36),
                  foregroundColor: const Color(0xFF1E88E5),
                  textStyle: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                onPressed: () => unawaited(_seeAll(context)),
                child: Text(l10n.meetExploreSeeAll),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            SSpacing.gutter,
            0,
            SSpacing.gutter,
            SSpacing.sm,
          ),
          child: Text(
            l10n.meetExploreSpotlightBody,
            style: theme.textTheme.bodyMedium?.copyWith(color: muted),
          ),
        ),
        SizedBox(
          // Short enough that the first row of the grid shows below it.
          height: (width * 0.82).clamp(280.0, 420.0),
          child: Listener(
            onPointerDown: (_) => _touching = true,
            onPointerUp: (_) {
              _touching = false;
              _restartTimer();
            },
            onPointerCancel: (_) {
              _touching = false;
              _restartTimer();
            },
            child: PageView.builder(
              key: const ValueKey<String>('meet.explore.spotlight'),
              controller: _pages,
              padEnds: false,
              itemCount: cards.length,
              itemBuilder: (context, i) => Padding(
                padding: EdgeInsets.only(
                  left: i == 0 ? SSpacing.gutter : SSpacing.xs,
                  right: SSpacing.xs,
                ),
                child: _SpotlightCard(card: cards[i], onGone: onGone),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _seeAll(BuildContext context) async {
    MeetEntitlements? ents;
    try {
      ents = await ref.read(meetEntitlementsProvider.future);
    } on Object {
      ents = null;
    }
    if (!context.mounted) return;
    if (ents?.topTier == null) {
      await openMeetPaywall(context);
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _SpotlightAllPage(cards: widget.cards),
      ),
    );
  }
}

/// Everybody in the spotlight, for a member's See all.
class _SpotlightAllPage extends StatelessWidget {
  const _SpotlightAllPage({required this.cards});

  final List<ExploreCard> cards;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      key: const ValueKey<String>('meet.explore.spotlightAll'),
      backgroundColor: context.meetColors.background,
      appBar: AppBar(title: Text(l10n.meetExploreSpotlight)),
      body: CustomScrollView(
        slivers: <Widget>[
          const SliverToBoxAdapter(child: SizedBox(height: SSpacing.sm)),
          MeetTileGrid(cards: cards),
          const SliverToBoxAdapter(child: SizedBox(height: SSpacing.xxl)),
        ],
      ),
    );
  }
}

/// A spotlight person: the photo, their mood as a pill, name, age and tick,
/// km and what they are looking for, where they are from, and a big like
/// and a small pass on the right. Tapping the photo opens the profile.
class _SpotlightCard extends ConsumerStatefulWidget {
  const _SpotlightCard({required this.card, required this.onGone});

  final ExploreCard card;
  final ValueChanged<String> onGone;

  @override
  ConsumerState<_SpotlightCard> createState() => _SpotlightCardState();
}

class _SpotlightCardState extends ConsumerState<_SpotlightCard> {
  bool _busy = false;

  Future<void> _swipe(SwipeAction action) async {
    if (_busy) return;
    setState(() => _busy = true);
    final c = widget.card;
    final result = await runMeetAction<SwipeResult>(
      context,
      ref,
      MeetIntents.swipe(c.profileId),
      (key) => ref
          .read(meetDiscoveryRepositoryProvider)
          .swipe(profileId: c.profileId, action: action, idempotencyKey: key),
      goldForDailyLimit: action == SwipeAction.like,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (result == null) return;
    widget.onGone(c.profileId);
    final matchId = result.matchId;
    if (result.matched && matchId != null) {
      ref
        ..invalidate(meetMatchesProvider)
        ..invalidate(meetAccessProvider);
      unawaited(context.push(AppRoutes.meetMatchPath(matchId)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final m = context.meetColors;
    final c = widget.card;
    final path = c.photos.isNotEmpty
        ? (c.photos.first.path ?? c.photos.first.thumbPath)
        : c.photo?.thumbPath ?? c.thumbPath;
    final km = c.km;
    final intent = c.intent;
    final facts = <String>[
      if (km != null) MeetExLabels.km(l10n, km),
      if (intent != null) meetIntentLabel(l10n, intent),
    ].join(' · ');
    final mood = meetMoodLine(l10n, c.mood);
    const white = Colors.white;
    return Semantics(
      label: c.age == null
          ? c.firstName
          : l10n.meetCardSemantics(c.firstName, c.age!),
      child: ClipRRect(
        key: ValueKey<String>('meet.spotlight.${c.profileId}'),
        borderRadius: BorderRadius.circular(28),
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            GestureDetector(
              onTap: () =>
                  context.pushInApp(AppRoutes.meetProfilePath(c.profileId)),
              child: SNetworkPhoto(path: path),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 200,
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
            Positioned(
              left: SSpacing.lg,
              right: 96,
              bottom: SSpacing.lg,
              child: IgnorePointer(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (mood != null)
                      Container(
                        margin: const EdgeInsets.only(bottom: SSpacing.sm),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.35),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          mood,
                          style: const TextStyle(
                            color: white,
                            fontWeight: FontWeight.w700,
                            fontSize: 13.5,
                          ),
                        ),
                      ),
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text.rich(
                            TextSpan(
                              children: <InlineSpan>[
                                TextSpan(
                                  text: c.firstName,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                                if (c.age != null)
                                  TextSpan(
                                    text: ' ${c.age}',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w400,
                                    ),
                                  ),
                              ],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: white, fontSize: 24),
                          ),
                        ),
                        if (c.verified) ...<Widget>[
                          const SizedBox(width: 6),
                          SVerifiedTick(
                            size: 20,
                            semanticLabel: l10n.meetVerified,
                          ),
                        ],
                        if (c.vip) ...<Widget>[
                          const SizedBox(width: 6),
                          const MeetVipMark(compact: true),
                        ],
                      ],
                    ),
                    if (facts.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Row(
                          children: <Widget>[
                            const Icon(
                              Icons.near_me_rounded,
                              size: 15,
                              color: white,
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                facts,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: white,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 14.5,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (c.areaLabel != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          l10n.meetExploreFrom(c.areaLabel!),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: white.withValues(alpha: 0.85),
                            fontSize: 14,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Positioned(
              right: SSpacing.md,
              bottom: SSpacing.md,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  _CircleAction(
                    key: ValueKey<String>('meet.spotlight.like.${c.profileId}'),
                    size: 76,
                    background: white,
                    icon: Icons.favorite_rounded,
                    iconColor: const Color(0xFFF2334E),
                    iconSize: 38,
                    label: l10n.meetLike,
                    onTap: _busy ? null : () => _swipe(SwipeAction.like),
                  ),
                  const SizedBox(height: SSpacing.sm),
                  _CircleAction(
                    key: ValueKey<String>('meet.spotlight.pass.${c.profileId}'),
                    size: 54,
                    background: Colors.black.withValues(alpha: 0.55),
                    icon: Icons.close_rounded,
                    iconColor: white,
                    iconSize: 26,
                    label: l10n.meetPass,
                    onTap: _busy ? null : () => _swipe(SwipeAction.pass),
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

class _CircleAction extends StatelessWidget {
  const _CircleAction({
    required this.size,
    required this.background,
    required this.icon,
    required this.iconColor,
    required this.iconSize,
    required this.label,
    required this.onTap,
    super.key,
  });

  final double size;
  final Color background;
  final IconData icon;
  final Color iconColor;
  final double iconSize;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    child: Material(
      color: background,
      shape: const CircleBorder(),
      elevation: 3,
      shadowColor: Colors.black38,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: size,
          height: size,
          child: Icon(icon, color: iconColor, size: iconSize),
        ),
      ),
    ),
  );
}

/// "New people at 18:00", with Gold as the way to more now.
class _RefreshNotice extends ConsumerWidget {
  const _RefreshNotice({required this.at});

  final DateTime at;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final gold =
        ref.watch(meetEntitlementsProvider).value?.holds(MeetTier.gold) ??
        false;
    // No plans on sale: the paywall would not open, so nothing is offered.
    final plans =
        ref.watch(meetAccessProvider).value?.has(MeetFeature.vip) ?? false;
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

/// How many people are in each area (Gold): a map when this build has a
/// Maps key, otherwise the same counts as a list.
class _AreaMap extends ConsumerWidget {
  const _AreaMap();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final value = ref.watch(meetAreaMapProvider);
    final tier = value.hasError ? meetTierForError(value.error!) : null;
    if (tier != null) {
      return ListView(
        children: <Widget>[
          MeetPerkUpsell(
            tier: tier,
            title: l10n.meetExploreMapLockedTitle,
            body: l10n.meetExploreMapLockedBody,
            icon: Icons.map_rounded,
          ),
        ],
      );
    }
    final hasMaps = ref.watch(appConfigProvider).hasMaps;
    return MeetAsync<List<MeetAreaCount>>(
      value: value,
      onRetry: () => ref.invalidate(meetAreaMapProvider),
      data: (areas) {
        if (areas.isEmpty) {
          return SEmptyState(
            key: const ValueKey<String>('meet.explore.mapEmpty'),
            icon: Icons.map_outlined,
            title: l10n.meetStackEmpty,
          );
        }
        final placed = areas.where((a) => a.lat != null && a.lng != null);
        final list = ListView(
          key: const ValueKey<String>('meet.explore.areas'),
          shrinkWrap: hasMaps,
          children: <Widget>[
            for (final a in areas)
              ListTile(
                leading: const Icon(Icons.place_outlined),
                title: Text(a.areaLabel),
                trailing: Text(
                  l10n.meetExplorePeople(a.count),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                onTap: () =>
                    context.push(AppRoutes.meetStackPath(ExploreTab.nearby)),
              ),
          ],
        );
        if (!hasMaps || placed.isEmpty) return list;
        final first = placed.first;
        return Column(
          children: <Widget>[
            Expanded(
              child: gm.GoogleMap(
                initialCameraPosition: gm.CameraPosition(
                  target: gm.LatLng(first.lat!, first.lng!),
                  zoom: 11,
                ),
                myLocationButtonEnabled: false,
                circles: <gm.Circle>{
                  for (final a in placed)
                    gm.Circle(
                      circleId: gm.CircleId('${a.cityCode}/${a.areaLabel}'),
                      center: gm.LatLng(a.lat!, a.lng!),
                      radius: 600.0 + 60 * a.count.clamp(0, 40),
                      fillColor: context.meetColors.love.withValues(
                        alpha: 0.28,
                      ),
                      strokeColor: context.meetColors.love,
                      strokeWidth: 1,
                    ),
                },
                markers: <gm.Marker>{
                  for (final a in placed)
                    gm.Marker(
                      markerId: gm.MarkerId('${a.cityCode}/${a.areaLabel}'),
                      position: gm.LatLng(a.lat!, a.lng!),
                      infoWindow: gm.InfoWindow(
                        title: a.areaLabel,
                        snippet: l10n.meetExplorePeople(a.count),
                      ),
                    ),
                },
              ),
            ),
            SizedBox(height: 200, child: list),
          ],
        );
      },
    );
  }
}
