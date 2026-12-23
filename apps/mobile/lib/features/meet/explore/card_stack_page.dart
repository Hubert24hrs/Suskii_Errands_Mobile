import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_providers.dart';
import '../../../app/router.dart';
import '../common/meet_common.dart';
import '../common/meet_explore_labels.dart';
import '../common/meet_perks.dart';
import '../discover/swipe_card.dart';
import 'explore_widgets.dart';

/// The title of a stack or an Explore section.
String meetStackTitle(AppLocalizations l10n, ExploreTab tab) => switch (tab) {
  ExploreTab.nearby => l10n.meetChipNearYou,
  ExploreTab.online => l10n.meetChipOnline,
  ExploreTab.popular => l10n.meetChipPopular,
  ExploreTab.newHere => l10n.meetChipNew,
  ExploreTab.sameGoal => l10n.meetChipSameGoal,
};

/// A Home chip's card stack: the same swipe as Home, over the people the
/// chip's Explore tab returns. A tab the caller's tier does not open is an
/// upsell rather than an error.
class MeetCardStackPage extends ConsumerStatefulWidget {
  const MeetCardStackPage({required this.tab, super.key});

  final ExploreTab tab;

  @override
  ConsumerState<MeetCardStackPage> createState() => _MeetCardStackPageState();
}

class _MeetCardStackPageState extends ConsumerState<MeetCardStackPage> {
  final SCardDeckController _deck = SCardDeckController();
  final Set<String> _gone = <String>{};

  /// Swipes whose answer is still to come.
  int _sending = 0;

  @override
  void dispose() {
    _deck.dispose();
    super.dispose();
  }

  /// Whom [page] still has to show.
  List<ExploreCard> _left(ExplorePage? page) {
    // The spotlight repeats in the items on some tabs.
    final seen = <String>{..._gone};
    return <ExploreCard>[
      for (final c in <ExploreCard>[...?page?.spotlight, ...?page?.items])
        if (seen.add(c.profileId)) c,
    ];
  }

  Future<void> _onSwipe(ExploreCard card, SDeckSwipe swipe) async {
    _sending++;
    setState(() => _gone.add(card.profileId));
    final result = await runMeetAction<SwipeResult>(
      context,
      ref,
      MeetIntents.swipe(card.profileId),
      (key) => ref
          .read(meetDiscoveryRepositoryProvider)
          .swipe(
            profileId: card.profileId,
            action: swipe == SDeckSwipe.pass
                ? SwipeAction.pass
                : SwipeAction.like,
            likeKind: swipe == SDeckSwipe.superInterest
                ? LikeKind.superInterest
                : LikeKind.like,
            idempotencyKey: key,
          ),
      goldForDailyLimit: swipe == SDeckSwipe.like,
    );
    _sending--;
    if (!mounted) return;
    if (result == null) {
      setState(() => _gone.remove(card.profileId));
      return;
    }
    final stack = meetStackProvider(widget.tab);
    if (_sending == 0 && _left(ref.read(stack).value).isEmpty) {
      // The next people. From the top and not from `nextOffset`: the server
      // has already left out everybody who was swiped, so that would pass
      // over as many again.
      ref.invalidate(stack);
    }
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
    final page = ref.watch(meetStackProvider(widget.tab));
    final error = page.error;
    final tier = error == null ? null : meetTierForError(error);
    final cards = _left(page.value);
    final refreshes = page.value?.refreshesAt;
    // The stacks are Explore's people, so they go with `meet.nearby`.
    final access = ref.watch(meetAccessProvider).value;

    final Widget body;
    if (access != null && !access.has(MeetFeature.nearby)) {
      body = SEmptyState(
        icon: Icons.style_outlined,
        title: l10n.meetFeatureOff,
      );
    } else if (tier != null) {
      body = ListView(
        children: <Widget>[
          MeetPerkUpsell(
            tier: tier,
            title: l10n.meetStackLockedTitle(meetStackTitle(l10n, widget.tab)),
            body: l10n.meetStackLockedBody,
          ),
        ],
      );
    } else if (!page.hasValue || (cards.isEmpty && error != null)) {
      body = MeetAsync<void>(
        value: error == null
            ? const AsyncValue<void>.loading()
            : AsyncValue<void>.error(error, StackTrace.empty),
        onRetry: () => ref.invalidate(meetStackProvider(widget.tab)),
        data: (_) => const SizedBox.shrink(),
      );
    } else if (cards.isEmpty && (page.isLoading || _sending > 0)) {
      body = const Center(child: CircularProgressIndicator());
    } else if (cards.isEmpty && refreshes != null) {
      body = ListView(children: <Widget>[MeetRefreshNotice(at: refreshes)]);
    } else if (cards.isEmpty) {
      body = ListView(
        padding: const EdgeInsets.all(SSpacing.gutter),
        children: <Widget>[
          SEmptyState(
            key: const ValueKey<String>('meet.stack.empty'),
            icon: Icons.style_outlined,
            title: l10n.meetStackEmpty,
          ),
        ],
      );
    } else {
      body = Padding(
        padding: const EdgeInsets.fromLTRB(
          SSpacing.sm,
          SSpacing.xs,
          SSpacing.sm,
          SSpacing.md,
        ),
        child: Stack(
          children: <Widget>[
            Positioned.fill(
              child: SCardDeck<ExploreCard>(
                key: const ValueKey<String>('meet.stack.deck'),
                items: cards,
                keyOf: (c) => c.profileId,
                controller: _deck,
                likeLabel: l10n.meetLike,
                passLabel: l10n.meetPass,
                superInterestLabel: l10n.meetSuperInterest,
                onSwipe: (c, s) => unawaited(_onSwipe(c, s)),
                cardBuilder: (context, card) =>
                    MeetExploreSwipeCard(card: card),
              ),
            ),
            Positioned(
              right: SSpacing.sm,
              bottom: SSpacing.xl,
              child: MeetSwipeRail(
                onSuperInterest: _deck.superInterest,
                onChat: () => context.pushInApp(
                  AppRoutes.meetProfilePath(cards.first.profileId),
                ),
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
    return Scaffold(
      backgroundColor: m.background,
      appBar: AppBar(
        title: Text(
          meetStackTitle(l10n, widget.tab),
          key: const ValueKey<String>('meet.stack.title'),
        ),
      ),
      body: body,
    );
  }
}

/// An Explore person as a full swipe card: presence, tags, VIP, mood and
/// whole kilometres (ADR-0038: the owner allowed Online and exact km).
class MeetExploreSwipeCard extends StatelessWidget {
  const MeetExploreSwipeCard({required this.card, super.key});

  final ExploreCard card;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final c = card;
    final paths = <String>[
      for (final p in c.photos) p.path ?? p.thumbPath,
      if (c.photos.isEmpty && c.photo != null) c.photo!.thumbPath,
    ];
    final km = c.km;
    final place = <String>[
      ?c.areaLabel,
      if (km != null) MeetExLabels.km(l10n, km),
    ].join(' · ');
    final intent = c.intent;
    return MeetSwipeCard(
      key: ValueKey<String>('meet.card.${c.profileId}'),
      photoPaths: paths,
      name: c.firstName,
      age: c.age,
      verified: c.verified,
      verifiedLabel: l10n.meetVerified,
      placeLine: place.isEmpty ? null : place,
      moodLine: meetMoodLine(l10n, c.mood),
      status: intent == null ? null : meetIntentLabel(l10n, intent),
      bio: c.bio,
      pills: meetCardPills(l10n, c),
      badge: c.vip ? const MeetVipMark() : null,
      semanticLabel: c.age == null
          ? null
          : l10n.meetCardSemantics(c.firstName, c.age!),
      nextPhotoLabel: l10n.meetNextPhoto,
      previousPhotoLabel: l10n.meetPreviousPhoto,
      openLabel: l10n.meetOpenProfile,
      moreLabel: l10n.meetMore,
      railWidth: MeetSwipeRail.width,
      onOpen: () => context.pushInApp(AppRoutes.meetProfilePath(c.profileId)),
      onMore: () => showMeetPersonActions(
        context,
        profileId: c.profileId,
        name: c.firstName,
      ),
    );
  }
}
