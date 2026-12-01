import 'dart:async';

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

/// Discover: today's faces as full-screen photo cards (the owner's direction
/// of 2026-11-30). Swipe right to like, left to pass, up for a super
/// interest. The chrome is a small bar on top (back to errands, today's
/// count, filters) and three small buttons under the card for anyone who
/// cannot swipe; screen readers get "Like" and "Pass" as actions on the
/// card. The set is finite: when it runs out, it says so and when the next
/// one comes (no endless scroll).
class DiscoverPage extends ConsumerStatefulWidget {
  const DiscoverPage({super.key});

  @override
  ConsumerState<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends ConsumerState<DiscoverPage> {
  final SCardDeckController _deck = SCardDeckController();

  /// Cards already acted on in this visit, hidden at once while the server
  /// call runs (the set re-read later no longer has them either).
  final Set<String> _gone = <String>{};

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

  Future<void> _openFilters() async {
    await context.push(AppRoutes.meetFilters);
    if (!mounted) return;
    setState(_gone.clear);
    ref.invalidate(meetDailySetProvider);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final access = ref.watch(meetAccessProvider).value;
    final set = ref.watch(meetDailySetProvider);
    final cards = <DiscoveryCard>[
      for (final c in set.value ?? const <DiscoveryCard>[])
        if (!_gone.contains(c.profileId)) c,
    ];
    final m = context.meetColors;
    final topBar = STopBar(
      leading: SPhotoIconButton(
        key: const ValueKey<String>('meet.backToErrands'),
        icon: Icons.home_outlined,
        tooltip: l10n.meetBackToErrands,
        onPressed: () => context.go(meetErrandsHome(ref)),
      ),
      centre: set.hasValue
          ? STodayPill(label: l10n.meetTodayLeft(cards.length))
          : null,
      onFilters: _openFilters,
      filtersLabel: l10n.meetFilters,
    );

    final Widget body;
    if (access != null && !access.has(MeetFeature.discovery)) {
      body = _Message(icon: Icons.style_outlined, title: l10n.meetFeatureOff);
    } else if (set.hasError && !set.hasValue) {
      final error = set.error;
      body = error is AppError && error.code == ErrorCodes.meetProfileIncomplete
          ? const _InReview()
          : MeetAsync<List<DiscoveryCard>>(
              value: set,
              onRetry: () => ref.invalidate(meetDailySetProvider),
              data: (_) => const SizedBox.shrink(),
            );
    } else if (!set.hasValue) {
      body = const Padding(
        padding: EdgeInsets.fromLTRB(
          SSpacing.lg,
          SSpacing.xxxxl,
          SSpacing.lg,
          SSpacing.xxxl * 2,
        ),
        child: SSkeleton(borderRadius: SRadius.borderXl),
      );
    } else if (cards.isEmpty) {
      body = const _SetDone();
    } else {
      body = Column(
        children: <Widget>[
          Expanded(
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
          _Buttons(deck: _deck),
        ],
      );
    }
    return Scaffold(
      backgroundColor: m.background,
      body: SafeArea(
        bottom: false,
        child: Stack(
          children: <Widget>[
            Positioned.fill(child: body),
            Positioned(top: SSpacing.sm, left: 0, right: 0, child: topBar),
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
    final shared = card.sharedInterests
        .take(2)
        .map((k) => MeetLabels.interest(l10n, k));
    final tag = card.tags.where((t) => t != 'verified').firstOrNull;
    return SPhotoCard(
      key: ValueKey<String>('meet.card.${card.profileId}'),
      photoPaths: paths,
      title: meetTitle(l10n, card.firstName, card.age),
      verified: card.verified,
      verifiedLabel: l10n.meetVerified,
      tagLabel: tag == null ? null : MeetLabels.tag(l10n, tag),
      semanticLabel: card.age == null
          ? null
          : l10n.meetCardSemantics(card.firstName, card.age!),
      nextPhotoLabel: l10n.meetNextPhoto,
      previousPhotoLabel: l10n.meetPreviousPhoto,
      moreLabel: l10n.meetMore,
      chips: <Widget>[
        if (card.distanceBand != null)
          SDistanceBandChip(label: MeetLabels.band(l10n, card.distanceBand!)),
      ],
      sharedLine: shared.isEmpty
          ? null
          : l10n.meetSharedInterests(shared.join(' & ')),
      answerLine: card.dailyAnswer?.answer,
      onOpen: () => context.push(AppRoutes.meetProfilePath(card.profileId)),
      onMore: () => showMeetPersonActions(
        context,
        profileId: card.profileId,
        name: card.firstName,
      ),
    );
  }
}

/// Pass, super interest and like as buttons, under the card and off it.
class _Buttons extends StatelessWidget {
  const _Buttons({required this.deck});

  final SCardDeckController deck;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final m = context.meetColors;
    Widget button({
      required String key,
      required IconData icon,
      required String label,
      required VoidCallback onPressed,
      required Color color,
      double size = 52,
    }) => Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: Tooltip(
        message: label,
        child: SizedBox.square(
          dimension: size,
          child: Material(
            key: ValueKey<String>(key),
            shape: const CircleBorder(),
            color: m.surface,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onPressed,
              child: Icon(icon, color: color, size: size * 0.5),
            ),
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: SSpacing.sm),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          button(
            key: 'meet.pass',
            icon: Icons.close_rounded,
            label: l10n.meetPass,
            onPressed: deck.pass,
            color: m.onPhoto,
          ),
          const SizedBox(width: SSpacing.xl),
          button(
            key: 'meet.superInterest',
            icon: Icons.star_rounded,
            label: l10n.meetSuperInterest,
            onPressed: deck.superInterest,
            color: m.verified,
            size: 44,
          ),
          const SizedBox(width: SSpacing.xl),
          button(
            key: 'meet.like',
            icon: Icons.favorite_rounded,
            label: l10n.meetLike,
            onPressed: deck.like,
            color: m.love,
          ),
        ],
      ),
    );
  }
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
        SSpacing.xxxxl + SSpacing.lg,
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
        SSpacing.xxxxl + SSpacing.lg,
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
  const _Message({required this.icon, required this.title});

  final IconData icon;
  final String title;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: SSpacing.xxxxl),
    child: SEmptyState(icon: icon, title: title),
  );
}
