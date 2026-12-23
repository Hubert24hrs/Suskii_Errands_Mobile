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
import '../common/meet_explore_labels.dart';
import '../common/meet_perks.dart';
import '../explore/explore_widgets.dart';
import 'zodiac.dart';

/// Somebody's full profile (Meet redesign): photos that move on by
/// themselves every three seconds until touched, then cards for what they
/// are looking for, about, basics, interests, star-sign compatibility and
/// languages. A bar at the bottom sends a message (a direct request,
/// Premium), a wink or a like. Report and block are in the overflow, and so
/// is a report of the one photo on screen. A profile that cannot be seen
/// (blocked, paused, held, gone) says only that, never which
/// (ERR_MEET_PROFILE_NOT_FOUND covers them all).
class MeetProfilePage extends ConsumerStatefulWidget {
  const MeetProfilePage({required this.profileId, super.key});

  final String profileId;

  @override
  ConsumerState<MeetProfilePage> createState() => _MeetProfilePageState();
}

class _MeetProfilePageState extends ConsumerState<MeetProfilePage> {
  final GlobalKey<_PhotosState> _photos = GlobalKey<_PhotosState>();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final profileId = widget.profileId;
    final value = ref.watch(meetMemberDetailsProvider(profileId));
    final details = value.value;
    return Scaffold(
      backgroundColor: context.meetColors.background,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        // Their photo stands behind the phone's clock.
        systemOverlayStyle: details == null
            ? null
            : SAppTheme.statusBar(Brightness.dark),
        actions: <Widget>[
          if (details != null)
            MeetPersonMenu(
              profileId: profileId,
              name: details.card.firstName,
              onBlocked: () => context.leave(AppRoutes.meetDiscover),
              photo: () => _photos.currentState?.hold(),
            ),
        ],
      ),
      body: value.hasError && !value.hasValue && _notFound(value.error)
          ? SEmptyState(
              icon: Icons.person_off_outlined,
              title: l10n.meetProfileUnavailable,
            )
          : MeetAsync<MeetMemberDetails>(
              value: value,
              onRetry: () =>
                  ref.invalidate(meetMemberDetailsProvider(profileId)),
              data: (d) => _Body(details: d, photos: _photos),
            ),
      bottomNavigationBar: details == null
          ? null
          : _ActionBar(details: details),
    );
  }

  static bool _notFound(Object? e) =>
      e is AppError && e.code == ErrorCodes.meetProfileNotFound;
}

class _Body extends StatelessWidget {
  const _Body({required this.details, required this.photos});

  final MeetMemberDetails details;
  final GlobalKey<_PhotosState> photos;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final m = context.meetColors;
    final d = details;
    final card = d.card;
    final b = d.basics;
    final basics = <(IconData, String)>[
      if (b.heightCm != null)
        (Icons.straighten_rounded, MeetExLabels.height(l10n, b.heightCm!)),
      if (b.work != null)
        (Icons.work_outline_rounded, MeetExLabels.work(l10n, b.work!)),
      if (b.education != null)
        (Icons.school_outlined, MeetExLabels.education(l10n, b.education!)),
      if (b.kids != null)
        (Icons.child_care_rounded, MeetExLabels.kids(l10n, b.kids!)),
      if (b.smoking != null)
        (Icons.smoke_free_rounded, MeetExLabels.smoking(l10n, b.smoking!)),
      if (b.drinking != null)
        (Icons.local_bar_outlined, MeetExLabels.drinking(l10n, b.drinking!)),
      if (b.ethnicity != null)
        (Icons.public_rounded, MeetExLabels.ethnicity(l10n, b.ethnicity!)),
      if (d.zodiac != null)
        (Icons.auto_awesome_rounded, MeetExLabels.zodiac(l10n, d.zodiac!)),
    ];
    final compat = zodiacCompatibility(d.zodiac, d.viewerZodiac);
    final km = d.km;
    final where = <String>[
      if (km != null)
        MeetExLabels.km(l10n, km)
      else if (card.distanceBand != null)
        MeetLabels.band(l10n, card.distanceBand!),
      ?card.areaLabel,
    ].join(' · ');
    final mood = meetMoodLine(l10n, d.mood);
    final about = <Widget>[
      if ((card.bio ?? '').isNotEmpty)
        Text(card.bio!, style: theme.textTheme.bodyLarge),
      for (final p in card.prompts) ...<Widget>[
        const SizedBox(height: SSpacing.md),
        Text(
          MeetLabels.prompt(l10n, p.key),
          style: theme.textTheme.labelLarge?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: SSpacing.xs),
        Text(p.answer, style: theme.textTheme.titleMedium),
      ],
      if (card.dailyAnswer != null) ...<Widget>[
        const SizedBox(height: SSpacing.md),
        Text(
          card.dailyAnswer!.prompt,
          style: theme.textTheme.labelLarge?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        Text(card.dailyAnswer!.answer),
      ],
    ];
    return ListView(
      padding: const EdgeInsets.only(bottom: SSpacing.xl),
      children: <Widget>[
        _Photos(key: photos, photos: card.photos, online: d.online),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            SSpacing.gutter,
            SSpacing.lg,
            SSpacing.gutter,
            0,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Flexible(
                    child: Text(
                      meetTitle(l10n, card.firstName, card.age),
                      key: const ValueKey<String>('meet.profile.name'),
                      style: meetDisplayStyle(
                        30,
                        theme.brightness == Brightness.dark
                            ? m.onPhoto
                            : theme.colorScheme.onSurface,
                      ),
                    ),
                  ),
                  if (card.verified) ...<Widget>[
                    const SizedBox(width: SSpacing.sm),
                    SVerifiedTick(semanticLabel: l10n.meetVerified),
                  ],
                  if (d.vip) ...<Widget>[
                    const SizedBox(width: SSpacing.sm),
                    const MeetVipMark(),
                  ],
                ],
              ),
              if (where.isNotEmpty) ...<Widget>[
                const SizedBox(height: SSpacing.xs),
                Text(where, style: theme.textTheme.bodyMedium),
              ],
              if (mood != null) ...<Widget>[
                const SizedBox(height: SSpacing.xs),
                Text(mood, style: theme.textTheme.bodyMedium),
              ],
              if (card.superInterestFromThem) ...<Widget>[
                const SizedBox(height: SSpacing.sm),
                Text(
                  l10n.meetSuperInterestFrom(card.firstName),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: m.loveText,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (card.intent != null)
          _Section(
            key: const ValueKey<String>('meet.profile.intent'),
            title: l10n.meetProfileLookingFor,
            child: Row(
              children: <Widget>[
                Icon(Icons.favorite_rounded, color: m.love),
                const SizedBox(width: SSpacing.sm),
                Text(
                  meetIntentLabel(l10n, card.intent!),
                  style: theme.textTheme.titleMedium,
                ),
              ],
            ),
          ),
        if (about.isNotEmpty)
          _Section(
            key: const ValueKey<String>('meet.profile.about'),
            title: l10n.meetProfileAbout,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: about,
            ),
          ),
        if (basics.isNotEmpty)
          _Section(
            key: const ValueKey<String>('meet.profile.basics'),
            title: l10n.meetProfileBasics,
            child: Wrap(
              spacing: SSpacing.sm,
              runSpacing: SSpacing.sm,
              children: <Widget>[
                for (final (icon, label) in basics)
                  Chip(avatar: Icon(icon, size: 16), label: Text(label)),
              ],
            ),
          ),
        if (card.interests.isNotEmpty)
          _Section(
            key: const ValueKey<String>('meet.profile.interests'),
            title: l10n.meetProfileInterests,
            child: Wrap(
              spacing: SSpacing.sm,
              runSpacing: SSpacing.sm,
              children: <Widget>[
                for (final i in card.interests)
                  Chip(label: Text(MeetLabels.interest(l10n, i))),
              ],
            ),
          ),
        if (compat != null)
          _Section(
            key: const ValueKey<String>('meet.profile.zodiac'),
            title: l10n.meetProfileStars(
              '${MeetExLabels.zodiacSymbol(d.viewerZodiac!)} '
                  '${MeetExLabels.zodiac(l10n, d.viewerZodiac!)}',
              '${MeetExLabels.zodiacSymbol(d.zodiac!)} '
                  '${MeetExLabels.zodiac(l10n, d.zodiac!)}',
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: _Gauge(
                        key: const ValueKey<String>('meet.zodiac.love'),
                        label: l10n.meetZodiacLove,
                        value: compat.love,
                      ),
                    ),
                    Expanded(
                      child: _Gauge(
                        key: const ValueKey<String>('meet.zodiac.fun'),
                        label: l10n.meetZodiacFun,
                        value: compat.fun,
                      ),
                    ),
                    Expanded(
                      child: _Gauge(
                        key: const ValueKey<String>('meet.zodiac.friendship'),
                        label: l10n.meetZodiacFriendship,
                        value: compat.friendship,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: SSpacing.sm),
                Text(
                  l10n.meetZodiacForFun,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        if (d.languages.isNotEmpty)
          _Section(
            key: const ValueKey<String>('meet.profile.languages'),
            title: l10n.meetProfileLanguages,
            child: Wrap(
              spacing: SSpacing.sm,
              runSpacing: SSpacing.sm,
              children: <Widget>[
                for (final code in d.languages)
                  Chip(
                    avatar: const Icon(Icons.translate_rounded, size: 16),
                    label: Text(MeetExLabels.language(code)),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// The photos, moving on every three seconds until the person touches
/// them; then they stay where they were put.
class _Photos extends StatefulWidget {
  const _Photos({required this.photos, required this.online, super.key});

  final List<MeetPhotoRef> photos;
  final bool online;

  @override
  State<_Photos> createState() => _PhotosState();
}

class _PhotosState extends State<_Photos> {
  final PageController _pages = PageController();
  Timer? _timer;
  int _index = 0;

  @override
  void initState() {
    super.initState();
    if (widget.photos.length > 1) {
      _timer = Timer.periodic(const Duration(seconds: 3), (_) => _advance());
    }
  }

  /// The photo on screen, which now stays there.
  MeetPhotoRef? hold() {
    _stop();
    return widget.photos.elementAtOrNull(_index);
  }

  void _advance() {
    if (!mounted || !_pages.hasClients) return;
    final next = (_index + 1) % widget.photos.length;
    if (MediaQuery.of(context).disableAnimations) {
      _pages.jumpToPage(next);
    } else {
      unawaited(
        _pages.animateToPage(
          next,
          duration: const Duration(milliseconds: 400),
          curve: Curves.easeOut,
        ),
      );
    }
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  void dispose() {
    _stop();
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final m = context.meetColors;
    final n = widget.photos.length;
    return Listener(
      onPointerDown: (_) => _stop(),
      child: AspectRatio(
        aspectRatio: 4 / 5,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            if (n == 0)
              const SNetworkPhoto(path: null)
            else
              PageView.builder(
                key: const ValueKey<String>('meet.profile.photos'),
                controller: _pages,
                itemCount: n,
                onPageChanged: (i) => setState(() => _index = i),
                itemBuilder: (_, i) {
                  final p = widget.photos[i];
                  return SNetworkPhoto(path: p.path ?? p.thumbPath);
                },
              ),
            if (n > 1)
              Positioned(
                top: MediaQuery.paddingOf(context).top + 56,
                left: SSpacing.md,
                right: SSpacing.md,
                child: Row(
                  children: <Widget>[
                    for (var i = 0; i < n; i++)
                      Expanded(
                        child: Container(
                          height: 3,
                          margin: const EdgeInsets.symmetric(horizontal: 2),
                          decoration: BoxDecoration(
                            color: m.onPhoto.withValues(
                              alpha: i == _index ? 1 : 0.35,
                            ),
                            borderRadius: SRadius.borderPill,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            if (widget.online)
              Positioned(
                left: SSpacing.md,
                bottom: SSpacing.md,
                child: MeetPhotoPill(
                  label: l10n.meetPillOnline,
                  dot: meetOnlineGreen,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child, super.key});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(
        SSpacing.gutter,
        SSpacing.md,
        SSpacing.gutter,
        0,
      ),
      padding: const EdgeInsets.all(SSpacing.lg),
      decoration: BoxDecoration(
        color: context.meetColors.surface,
        borderRadius: SRadius.borderXl,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w800,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: SSpacing.md),
          child,
        ],
      ),
    );
  }
}

class _Gauge extends StatelessWidget {
  const _Gauge({required this.label, required this.value, super.key});

  final String label;
  final int value;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    return Semantics(
      label: '$label $value%',
      excludeSemantics: true,
      child: Column(
        children: <Widget>[
          SizedBox.square(
            dimension: 72,
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                CircularProgressIndicator(
                  value: value / 100,
                  strokeWidth: 7,
                  color: m.love,
                  backgroundColor: m.love.withValues(alpha: 0.15),
                  strokeCap: StrokeCap.round,
                ),
                Center(
                  child: Text(
                    '$value%',
                    style: const TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 16,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: SSpacing.sm),
          Text(label, style: Theme.of(context).textTheme.labelLarge),
        ],
      ),
    );
  }
}

/// "Send message" (a direct request, Premium), a wink, and a like. Send
/// message first goes by what is already between the two: it opens the chat
/// they share, or their request to answer, and says when the caller's own is
/// waiting or was turned down. The server refuses a new request in each of
/// those cases with the not-found it gives a stranger. With nothing between
/// them and no way to get Premium, the wink and the like stand alone.
class _ActionBar extends ConsumerStatefulWidget {
  const _ActionBar({required this.details});

  final MeetMemberDetails details;

  @override
  ConsumerState<_ActionBar> createState() => _ActionBarState();
}

class _ActionBarState extends ConsumerState<_ActionBar> {
  bool _busy = false;

  /// Set once a request goes from here, so the bar says so without reading
  /// the profile again (each read counts a view).
  bool _sent = false;

  DiscoveryCard get card => widget.details.card;

  MeetReachState? get _reach =>
      _sent ? MeetReachState.sent : widget.details.reach;

  /// One action at a time: a second tap while one is on its way does
  /// nothing, rather than sending it twice.
  Future<void> _once(
    Future<void> Function(BuildContext context, WidgetRef ref) action,
  ) async {
    if (_busy) return;
    _busy = true;
    try {
      await action(context, ref);
    } finally {
      _busy = false;
    }
  }

  Future<void> _message(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    final chat = widget.details.conversationId;
    if (chat != null) {
      unawaited(context.push(AppRoutes.meetChatPath(chat)));
      return;
    }
    switch (_reach) {
      case MeetReachState.received:
        unawaited(context.push(AppRoutes.meetRequests));
        return;
      case MeetReachState.sent:
        showMeetMessage(context, l10n.meetReachWaiting(card.firstName));
        return;
      case MeetReachState.notAccepted:
        showMeetMessage(context, l10n.meetReachNotAccepted(card.firstName));
        return;
      case null:
        break;
    }
    MeetEntitlements? ents;
    try {
      ents = await ref.read(meetEntitlementsProvider.future);
    } on Object {
      ents = null;
    }
    if (!context.mounted) return;
    // Premium, said before the note is written rather than after. Unknown
    // goes on to the note: the server still refuses without the perk.
    if (ents != null && !ents.hasPerk(MeetPerks.directRequests)) {
      await openMeetPaywall(context, tier: MeetTier.premium);
      return;
    }
    final text = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _NoteSheet(name: card.firstName),
    );
    if (text == null || text.trim().isEmpty || !context.mounted) return;
    final result = await runMeetAction<MeetReachSendResult>(
      context,
      ref,
      MeetIntents.reachRequest(card.profileId),
      (key) => ref
          .read(meetExploreRepositoryProvider)
          .sendReachRequest(
            profileId: card.profileId,
            message: text.trim(),
            idempotencyKey: key,
          ),
      say: <String, String>{ErrorCodes.meetDailyLimit: l10n.meetReachLimit},
    );
    if (result == null || !context.mounted) return;
    ref.invalidate(meetReachSentProvider);
    if (result.sent && mounted) setState(() => _sent = true);
    showMeetMessage(
      context,
      result.sent
          ? l10n.meetReachSent(card.firstName)
          : l10n.meetReachNotSent(card.firstName),
    );
  }

  Future<void> _wink(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    final done = await runMeetIntent<SignalResult>(
      context,
      ref,
      MeetIntents.signal(
        SignalKind.wink.wire,
        card.profileId,
        meetLocalDate(clock.now()),
      ),
      (key) => ref
          .read(meetDiscoveryRepositoryProvider)
          .sendSignal(
            profileId: card.profileId,
            kind: SignalKind.wink,
            idempotencyKey: key,
          ),
      goldForDailyLimit: true,
    );
    if (done != null && context.mounted) {
      showMeetMessage(context, l10n.meetWinkSent(card.firstName));
    }
  }

  Future<void> _like(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    final result = await runMeetAction<SwipeResult>(
      context,
      ref,
      MeetIntents.swipe(card.profileId),
      (key) => ref
          .read(meetDiscoveryRepositoryProvider)
          .swipe(
            profileId: card.profileId,
            action: SwipeAction.like,
            idempotencyKey: key,
          ),
      goldForDailyLimit: true,
    );
    if (result == null || !context.mounted) return;
    ref.invalidate(meetDailySetProvider);
    final matchId = result.matchId;
    if (result.matched && matchId != null) {
      ref
        ..invalidate(meetMatchesProvider)
        ..invalidate(meetAccessProvider);
      unawaited(context.push(AppRoutes.meetMatchPath(matchId)));
    } else {
      showMeetMessage(context, l10n.meetLikeSent(card.firstName));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final m = context.meetColors;
    // Held, so Send message knows at once whether Premium is there.
    ref.watch(meetEntitlementsProvider);
    final requestsOn = ref.watch(
      meetPerkInReachProvider(MeetPerks.directRequests),
    );
    final canMessage =
        requestsOn || _reach != null || widget.details.conversationId != null;
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(
          SSpacing.gutter,
          SSpacing.sm,
          SSpacing.gutter,
          SSpacing.sm,
        ),
        decoration: BoxDecoration(
          color: m.surface,
          border: Border(
            top: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            if (canMessage) ...<Widget>[
              Expanded(
                child: SButton(
                  key: const ValueKey<String>('meet.profile.message'),
                  label: switch (_reach) {
                    MeetReachState.sent => l10n.meetReachSentLabel,
                    MeetReachState.received => l10n.meetReachSeeTheirs,
                    _ => l10n.meetProfileSendMessage,
                  },
                  icon: switch (_reach) {
                    MeetReachState.sent => Icons.schedule_send_rounded,
                    MeetReachState.received => Icons.mark_email_unread_outlined,
                    _ => Icons.send_rounded,
                  },
                  variant: _reach == MeetReachState.sent
                      ? SButtonVariant.secondary
                      : SButtonVariant.primary,
                  onPressed: () => unawaited(_once(_message)),
                ),
              ),
              const SizedBox(width: SSpacing.sm),
            ],
            IconButton.filledTonal(
              key: const ValueKey<String>('meet.profile.wink'),
              tooltip: l10n.meetWink,
              iconSize: 26,
              onPressed: () => unawaited(_once(_wink)),
              icon: const Icon(Icons.sentiment_satisfied_alt_rounded),
            ),
            const SizedBox(width: SSpacing.sm),
            IconButton.filled(
              key: const ValueKey<String>('meet.profile.like'),
              tooltip: l10n.meetLike,
              iconSize: 28,
              style: IconButton.styleFrom(backgroundColor: m.love),
              onPressed: () => unawaited(_once(_like)),
              icon: Icon(Icons.favorite_rounded, color: m.onLove),
            ),
          ],
        ),
      ),
    );
  }
}

/// The note that goes with a direct request.
class _NoteSheet extends StatefulWidget {
  const _NoteSheet({required this.name});

  final String name;

  @override
  State<_NoteSheet> createState() => _NoteSheetState();
}

class _NoteSheetState extends State<_NoteSheet> {
  final TextEditingController _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        SSpacing.gutter,
        0,
        SSpacing.gutter,
        MediaQuery.viewInsetsOf(context).bottom + SSpacing.gutter,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            l10n.meetReachTitle(widget.name),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: SSpacing.sm),
          Text(l10n.meetReachBody),
          const SizedBox(height: SSpacing.md),
          TextField(
            key: const ValueKey<String>('meet.reach.text'),
            controller: _text,
            autofocus: true,
            maxLength: 300,
            maxLines: 4,
            minLines: 2,
            decoration: InputDecoration(hintText: l10n.meetReachHint),
          ),
          const SizedBox(height: SSpacing.sm),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _text,
            builder: (context, v, _) => SButton(
              key: const ValueKey<String>('meet.reach.send'),
              label: l10n.meetReachSend,
              onPressed: v.text.trim().isEmpty
                  ? null
                  : () => Navigator.of(context).pop(_text.text),
            ),
          ),
        ],
      ),
    );
  }
}
