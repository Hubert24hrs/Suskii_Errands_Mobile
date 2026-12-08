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

import '../../../app/meet_labels.dart';
import '../../../app/meet_providers.dart';
import '../../../app/router.dart';
import '../common/meet_common.dart';
import '../shell/meet_shell.dart';
import 'daily_question_card.dart';
import 'swipe_card.dart';

/// Discover: today's faces as full-bleed photo cards (the owner's direction
/// of 2026-11-30, styled to the owner's reference of 2026-12-01). Swipe
/// right to like, left to pass, up for a super interest. Above the deck: a
/// top bar (back to errands, "Suskii Meet", filters), quick filter chips and,
/// until the user's photo is verified, a banner that leads to verification.
/// Beside the card: round buttons for chat, like and pass, so nobody has to
/// swipe; screen readers also get "Like" and "Pass" as actions on the card.
/// The set is finite: when it runs out, it says so and when the next one
/// comes (no endless scroll).
class DiscoverPage extends ConsumerStatefulWidget {
  const DiscoverPage({super.key});

  @override
  ConsumerState<DiscoverPage> createState() => _DiscoverPageState();
}

/// The quick filters under the top bar. They narrow today's set on the
/// phone; Filters changes what the server sends. Events is a way into the
/// meet-ups, not a filter. There is no "Online": Meet never shows presence.
enum _Chip { nearYou, newHere, verified, popular }

class _DiscoverPageState extends ConsumerState<DiscoverPage> {
  final SCardDeckController _deck = SCardDeckController();

  /// Cards already acted on in this visit, hidden at once while the server
  /// call runs (the set re-read later no longer has them either).
  final Set<String> _gone = <String>{};

  _Chip? _chip;

  @override
  void dispose() {
    _deck.dispose();
    super.dispose();
  }

  Future<void> _onSwipe(DiscoveryCard card, SDeckSwipe swipe) async {
    setState(() => _gone.add(card.profileId));
    final action = swipe == SDeckSwipe.pass
        ? SwipeAction.pass
        : SwipeAction.like;
    final kind = swipe == SDeckSwipe.superInterest
        ? LikeKind.superInterest
        : LikeKind.like;
    final result = await runMeetIntent<SwipeResult>(
      context,
      ref,
      MeetIntents.swipe(card.profileId),
      (key) => ref
          .read(meetDiscoveryRepositoryProvider)
          .swipe(
            profileId: card.profileId,
            action: action,
            likeKind: kind,
            idempotencyKey: key,
          ),
    );
    if (!mounted) return;
    if (result == null) {
      // A refused swipe (a daily limit, a profile gone) recorded nothing:
      // put the card back and read the set again, so what is shown is what
      // the server holds.
      setState(() => _gone.remove(card.profileId));
      ref.invalidate(meetDailySetProvider);
      return;
    }
    final matchId = result.matchId;
    if (result.matched && matchId != null) {
      ref
        ..invalidate(meetMatchesProvider)
        ..invalidate(meetAccessProvider);
      unawaited(context.push(AppRoutes.meetMatchPath(matchId)));
    }
  }

  /// Chat on the top card: the conversation when there already is a match
  /// with them, otherwise their profile, where a wink says hello.
  Future<void> _onChat(DiscoveryCard card) async {
    List<MeetMatch> matches;
    try {
      matches = await ref.read(meetMatchesProvider.future);
    } on Object {
      matches = const <MeetMatch>[];
    }
    if (!mounted) return;
    final conversation = matches
        .where((m) => m.profile.profileId == card.profileId)
        .map((m) => m.conversationId)
        .nonNulls
        .firstOrNull;
    unawaited(
      context.push(
        conversation == null
            ? AppRoutes.meetProfilePath(card.profileId)
            : AppRoutes.meetChatPath(conversation),
      ),
    );
  }

  Future<void> _openFilters() async {
    await context.push(AppRoutes.meetFilters);
    if (!mounted) return;
    setState(_gone.clear);
    ref.invalidate(meetDailySetProvider);
  }

  bool _keeps(DiscoveryCard c) => switch (_chip) {
    null => true,
    _Chip.nearYou =>
      c.distanceBand == DistanceBand.under5 ||
          c.distanceBand == DistanceBand.fiveToTen,
    _Chip.newHere => c.hasTag(MeetCardTag.newHere),
    _Chip.verified => c.verified,
    _Chip.popular => c.hasTag(MeetCardTag.popular),
  };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final access = ref.watch(meetAccessProvider).value;
    final set = ref.watch(meetDailySetProvider);
    final remaining = <DiscoveryCard>[
      for (final c in set.value ?? const <DiscoveryCard>[])
        if (!_gone.contains(c.profileId)) c,
    ];
    final cards = remaining.where(_keeps).toList();
    final m = context.meetColors;

    final topBar = STopBar(
      leading: SPhotoIconButton(
        key: const ValueKey<String>('meet.backToErrands'),
        icon: Icons.home_outlined,
        tooltip: l10n.meetBackToErrands,
        onPressed: () => context.go(meetErrandsHome(ref)),
      ),
      centre: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const SMeetMark(size: 26),
          const SizedBox(width: SSpacing.sm),
          Flexible(
            child: Text(
              l10n.meetDiscoverTitle,
              key: const ValueKey<String>('meet.discover.title'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: meetDisplayStyle(22, m.onPhoto),
            ),
          ),
        ],
      ),
      onFilters: _openFilters,
      filtersLabel: l10n.meetFilters,
    );

    final profile = access?.profile;
    final showVerify =
        profile != null &&
        !profile.verified &&
        access!.has(MeetFeature.photoVerification);

    final Widget deckArea;
    if (access != null && !access.has(MeetFeature.discovery)) {
      deckArea = _Message(
        icon: Icons.style_outlined,
        title: l10n.meetFeatureOff,
      );
    } else if (set.hasError && !set.hasValue) {
      final error = set.error;
      deckArea =
          error is AppError && error.code == ErrorCodes.meetProfileIncomplete
          ? const _InReview()
          : MeetAsync<List<DiscoveryCard>>(
              value: set,
              onRetry: () => ref.invalidate(meetDailySetProvider),
              data: (_) => const SizedBox.shrink(),
            );
    } else if (!set.hasValue) {
      deckArea = const Padding(
        padding: EdgeInsets.fromLTRB(
          SSpacing.sm,
          SSpacing.sm,
          SSpacing.sm,
          SSpacing.md,
        ),
        child: SSkeleton(borderRadius: SRadius.borderXl),
      );
    } else if (remaining.isEmpty) {
      deckArea = const _SetDone();
    } else if (cards.isEmpty) {
      deckArea = _Message(
        key: const ValueKey<String>('meet.chip.nobody'),
        icon: Icons.filter_alt_off_outlined,
        title: l10n.meetChipNobody,
        action: SButton(
          key: const ValueKey<String>('meet.chip.clear'),
          label: l10n.meetChipShowEveryone,
          variant: SButtonVariant.secondary,
          expand: false,
          onPressed: () => setState(() => _chip = null),
        ),
      );
    } else {
      final top = cards.first;
      deckArea = Padding(
        padding: const EdgeInsets.fromLTRB(
          SSpacing.sm,
          SSpacing.xs,
          SSpacing.sm,
          SSpacing.md,
        ),
        child: Stack(
          children: <Widget>[
            Positioned.fill(
              child: SCardDeck<DiscoveryCard>(
                key: const ValueKey<String>('meet.deck'),
                items: cards,
                keyOf: (c) => c.profileId,
                controller: _deck,
                likeLabel: l10n.meetLike,
                passLabel: l10n.meetPass,
                superInterestLabel: l10n.meetSuperInterest,
                onSwipe: (c, s) => unawaited(_onSwipe(c, s)),
                cardBuilder: (context, card) => _Card(card: card),
              ),
            ),
            Positioned(
              right: SSpacing.sm,
              bottom: SSpacing.xl,
              child: MeetSwipeRail(
                onSuperInterest: _deck.superInterest,
                onChat: () => unawaited(_onChat(top)),
                onLike: _deck.like,
                onPass: _deck.pass,
                superInterestLabel: l10n.meetSuperInterest,
                chatLabel: l10n.meetChatOrWink,
                likeLabel: l10n.meetLike,
                passLabel: l10n.meetPass,
              ),
            ),
          ],
        ),
      );
    }

    // The top card's first photo, blurred, behind everything: the page
    // takes the colour of whoever is showing.
    final backdrop = cards.firstOrNull?.photos.firstOrNull?.thumbPath;
    return Scaffold(
      backgroundColor: context.meetPageColor,
      body: Stack(
        children: <Widget>[
          if (backdrop != null)
            Positioned.fill(
              child: ExcludeSemantics(
                child: ImageFiltered(
                  imageFilter: ui.ImageFilter.blur(sigmaX: 36, sigmaY: 36),
                  child: SNetworkPhoto(path: backdrop),
                ),
              ),
            ),
          if (backdrop != null)
            Positioned.fill(
              child: ColoredBox(color: m.background.withValues(alpha: 0.72)),
            ),
          SafeArea(
            bottom: false,
            child: Column(
              children: <Widget>[
                const SizedBox(height: SSpacing.sm),
                topBar,
                const SizedBox(height: SSpacing.md),
                _Chips(
                  selected: _chip,
                  onSelected: (c) =>
                      setState(() => _chip = _chip == c ? null : c),
                  onEvents: () => context.go(AppRoutes.meetNearby),
                ),
                if (showVerify) ...<Widget>[
                  const SizedBox(height: SSpacing.md),
                  const _VerifyBanner(),
                ],
                const SizedBox(height: SSpacing.sm),
                Expanded(child: deckArea),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Chips extends StatelessWidget {
  const _Chips({
    required this.selected,
    required this.onSelected,
    required this.onEvents,
  });

  final _Chip? selected;
  final ValueChanged<_Chip> onSelected;
  final VoidCallback onEvents;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final m = context.meetColors;
    // White on glass over the dark frost; ink on white over light paper.
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    Widget chip({
      required String key,
      required IconData icon,
      required Color iconColor,
      required String label,
      required bool on,
      required VoidCallback onTap,
    }) => Semantics(
      button: true,
      selected: on,
      child: Material(
        key: ValueKey<String>(key),
        color: dark
            ? (on ? Colors.white : const Color(0x26FFFFFF))
            : (on ? scheme.onSurface : scheme.surface),
        shape: StadiumBorder(
          side: BorderSide(
            color: dark
                ? Colors.white.withValues(alpha: on ? 1 : 0.16)
                : (on ? scheme.onSurface : scheme.outlineVariant),
          ),
        ),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: SSpacing.md),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(icon, size: 16, color: iconColor),
                  const SizedBox(width: SSpacing.xs + 2),
                  Text(
                    label,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5,
                      color: dark
                          ? (on ? const Color(0xFF0B1636) : Colors.white)
                          : (on ? scheme.surface : scheme.onSurface),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final filters = <(_Chip, String, IconData, Color, String)>[
      (
        _Chip.nearYou,
        'nearYou',
        Icons.place_rounded,
        m.love,
        l10n.meetChipNearYou,
      ),
      (
        _Chip.newHere,
        'new',
        Icons.auto_awesome_rounded,
        m.cowrieGold,
        l10n.meetChipNew,
      ),
      (
        _Chip.verified,
        'verified',
        Icons.verified_rounded,
        m.verified,
        l10n.meetChipVerified,
      ),
      (
        _Chip.popular,
        'popular',
        Icons.local_fire_department_rounded,
        m.love,
        l10n.meetChipPopular,
      ),
    ];
    final items = <Widget>[
      chip(
        key: 'meet.chip.events',
        icon: Icons.celebration_rounded,
        iconColor: m.cowrieGold,
        label: l10n.meetChipEvents,
        on: false,
        onTap: onEvents,
      ),
      for (final (c, key, icon, colour, label) in filters)
        chip(
          key: 'meet.chip.$key',
          icon: icon,
          iconColor: colour,
          label: label,
          on: selected == c,
          onTap: () => onSelected(c),
        ),
    ];
    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: SSpacing.lg),
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: SSpacing.sm),
        itemBuilder: (_, i) => items[i],
      ),
    );
  }
}

/// Until a reviewer has verified the user's photo: what verification gives,
/// and the way to it.
class _VerifyBanner extends StatelessWidget {
  const _VerifyBanner();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final m = context.meetColors;
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: SSpacing.lg),
      child: Container(
        key: const ValueKey<String>('meet.verifyBanner'),
        padding: const EdgeInsets.all(SSpacing.md),
        decoration: BoxDecoration(
          color: dark ? const Color(0x1FFFFFFF) : scheme.surface,
          borderRadius: SRadius.borderLg,
          border: Border.all(
            color: dark
                ? Colors.white.withValues(alpha: 0.14)
                : scheme.outlineVariant,
          ),
        ),
        child: Row(
          children: <Widget>[
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: m.verified,
                borderRadius: SRadius.borderSm,
              ),
              child: const Icon(
                Icons.verified_user_rounded,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: SSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    l10n.meetVerifyBannerTitle,
                    style: TextStyle(
                      color: dark ? Colors.white : scheme.onSurface,
                      fontWeight: FontWeight.w800,
                      fontSize: 15,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    l10n.meetVerifyBannerBody,
                    style: TextStyle(
                      color: dark ? m.onPhotoMuted : scheme.onSurfaceVariant,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: SSpacing.sm),
            Material(
              key: const ValueKey<String>('meet.verifyBanner.action'),
              color: dark ? Colors.white : scheme.onSurface,
              shape: const StadiumBorder(),
              child: InkWell(
                customBorder: const StadiumBorder(),
                onTap: () => context.push(AppRoutes.meetMeVerify),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 40),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: SSpacing.lg,
                    ),
                    child: Center(
                      widthFactor: 1,
                      child: Text(
                        l10n.meetVerifyBannerAction,
                        style: TextStyle(
                          color: dark
                              ? const Color(0xFF0B1636)
                              : scheme.surface,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Card extends ConsumerWidget {
  const _Card({required this.card});

  final DiscoveryCard card;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final saver = ref.watch(meetDataSaverProvider);
    final paths = <String>[
      for (final (int i, MeetPhotoRef p) in card.photos.indexed)
        (saver && i > 0) ? p.thumbPath : (p.path ?? p.thumbPath),
    ];
    final band = card.distanceBand == null
        ? null
        : MeetLabels.band(l10n, card.distanceBand!);
    final place = <String>[?card.areaLabel, ?band].join(' · ');
    final tag = card.tags.where((t) => t != 'verified').firstOrNull;
    final shared = card.sharedInterests
        .take(2)
        .map((k) => MeetLabels.interest(l10n, k));
    final intent = card.intent;
    return MeetSwipeCard(
      key: ValueKey<String>('meet.card.${card.profileId}'),
      photoPaths: paths,
      name: card.firstName,
      age: card.age,
      verified: card.verified,
      verifiedLabel: l10n.meetVerified,
      placeLine: place.isEmpty ? null : place,
      status: intent == null ? null : _status(l10n, intent),
      bio:
          card.bio ??
          card.dailyAnswer?.answer ??
          (shared.isEmpty
              ? null
              : l10n.meetSharedInterests(shared.join(' & '))),
      tagLabel: tag == null ? null : MeetLabels.tag(l10n, tag),
      semanticLabel: card.age == null
          ? null
          : l10n.meetCardSemantics(card.firstName, card.age!),
      nextPhotoLabel: l10n.meetNextPhoto,
      previousPhotoLabel: l10n.meetPreviousPhoto,
      openLabel: l10n.meetOpenProfile,
      moreLabel: l10n.meetMore,
      railWidth: MeetSwipeRail.width,
      onOpen: () => context.push(AppRoutes.meetProfilePath(card.profileId)),
      onMore: () => showMeetPersonActions(
        context,
        profileId: card.profileId,
        name: card.firstName,
      ),
    );
  }

  static String _status(AppLocalizations l10n, MeetIntent intent) =>
      switch (intent) {
        MeetIntent.love => l10n.meetStatusLove,
        MeetIntent.friendship => l10n.meetStatusFriendship,
        MeetIntent.hangout => l10n.meetStatusHangout,
        MeetIntent.open => l10n.meetStatusOpen,
      };
}

/// The end of today's set, with when the next one comes.
class _SetDone extends StatelessWidget {
  const _SetDone();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final now = clock.now();
    final midnight = DateTime(now.year, now.month, now.day + 1);
    final left = midnight.difference(now);
    final time = '${left.inHours}h ${left.inMinutes.remainder(60)}m';
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        SSpacing.gutter,
        SSpacing.xl,
        SSpacing.gutter,
        SSpacing.xl,
      ),
      children: <Widget>[
        SEmptyState(
          key: const ValueKey<String>('meet.setDone'),
          icon: Icons.wb_twilight_rounded,
          title: l10n.meetSetDone,
          message: l10n.meetSetCountdown(time),
        ),
        const SizedBox(height: SSpacing.xl),
        const DailyQuestionCard(),
      ],
    );
  }
}

/// Before the first photo is approved: what is happening, and something to
/// do meanwhile (design §6.3 "quick win").
class _InReview extends StatelessWidget {
  const _InReview();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        SSpacing.gutter,
        SSpacing.xl,
        SSpacing.gutter,
        SSpacing.xl,
      ),
      children: <Widget>[
        SEmptyState(
          key: const ValueKey<String>('meet.inReview'),
          icon: Icons.hourglass_top_rounded,
          title: l10n.meetPhotoInReview,
          message: l10n.meetPhotosReviewNote,
        ),
        const SizedBox(height: SSpacing.xl),
        const DailyQuestionCard(),
      ],
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({
    super.key,
    required this.icon,
    required this.title,
    this.action,
  });

  final IconData icon;
  final String title;
  final Widget? action;

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(
      SSpacing.gutter,
      SSpacing.xxxl,
      SSpacing.gutter,
      SSpacing.xl,
    ),
    children: <Widget>[
      SEmptyState(icon: icon, title: title),
      if (action != null) ...<Widget>[
        const SizedBox(height: SSpacing.lg),
        Center(child: action),
      ],
    ],
  );
}
