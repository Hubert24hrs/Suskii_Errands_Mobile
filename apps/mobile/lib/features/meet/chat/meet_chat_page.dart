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
import '../games/game_picker_sheet.dart';
import '../meet_labels.dart';
import 'meet_message_log.dart';

/// One Meet conversation (design §6.3 item 8): text and emoji only, read
/// over `meet:{conversation_id}` with a timer behind it, typing as a
/// `meet.typing` broadcast at most every 3 s, read receipts when the newest
/// message is on screen. A message the contact filter refuses never becomes
/// a bubble: it shows the reason inline and keeps the draft. A restricted
/// sender sees the composer disabled until the end time.
class MeetChatPage extends ConsumerStatefulWidget {
  const MeetChatPage({
    required this.conversationId,
    this.openGames = false,
    super.key,
  });

  final String conversationId;

  /// Opened from the match screen's "Play an icebreaker".
  final bool openGames;

  @override
  ConsumerState<MeetChatPage> createState() => _MeetChatPageState();
}

class _MeetChatPageState extends ConsumerState<MeetChatPage> {
  final TextEditingController _draft = TextEditingController();
  String _draftId = newMeetDraftId();
  String? _blockedReason;
  bool _sending = false;
  bool _tipDismissed = false;
  int _lastMarked = 0;
  DateTime? _lastTypingSent;
  DateTime? _peerTypingAt;
  Timer? _typingExpiry;
  StreamSubscription<MeetTyping>? _typing;
  String? _typingPeer;

  /// Who it is with, as last known. A chat that closes leaves the lists at
  /// once, and the other person must keep their name here, and the report and
  /// the block with it.
  MeetCardLite? _peer;

  /// The messages read so far, and the newest page as last laid over them.
  final MeetMessageLog _log = MeetMessageLog();
  MeetMessagePage? _newest;

  /// The message whose older ones are on their way, and why the last ones did
  /// not come.
  int? _readingBefore;
  Object? _olderError;

  /// Known only once the server has refused something for it.
  bool _closed = false;

  String get _id => widget.conversationId;

  @override
  void initState() {
    super.initState();
    _draft.addListener(_onDraftChanged);
    if (widget.openGames) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_openGames());
      });
    }
  }

  @override
  void dispose() {
    _draft.dispose();
    unawaited(_typing?.cancel());
    _typingExpiry?.cancel();
    super.dispose();
  }

  void _listenTyping(String peerProfileId) {
    if (_typingPeer == peerProfileId) return;
    _typingPeer = peerProfileId;
    unawaited(_typing?.cancel());
    _typing = ref
        .read(meetChatRepositoryProvider)
        .watchTyping(_id, peerProfileId: peerProfileId)
        .listen((t) {
          if (!mounted) return;
          setState(() => _peerTypingAt = clock.now());
          _typingExpiry?.cancel();
          _typingExpiry = Timer(const Duration(seconds: 5), () {
            if (mounted) setState(() => _peerTypingAt = null);
          });
        }, onError: (Object _) {});
  }

  String _lastText = '';

  void _onDraftChanged() {
    final text = _draft.text;
    if (text == _lastText) return;
    _lastText = text;
    if (_blockedReason != null) setState(() => _blockedReason = null);
    if (text.isEmpty) return;
    final me = meetMyProfileId(ref);
    final now = clock.now();
    final last = _lastTypingSent;
    if (me == null || (last != null && now.difference(last).inSeconds < 3)) {
      return;
    }
    _lastTypingSent = now;
    unawaited(
      ref
          .read(meetChatRepositoryProvider)
          .sendTyping(_id, profileId: me)
          .catchError((Object _) {}),
    );
  }

  Future<void> _send(String text, {bool emoji = false}) async {
    final body = text.trim();
    if (body.isEmpty || _sending) return;
    setState(() => _sending = true);
    final result = await runMeetIntent<MeetSendResult>(
      context,
      ref,
      MeetIntents.send(_id, _draftId),
      (key) async {
        try {
          return await ref
              .read(meetChatRepositoryProvider)
              .sendMessage(
                conversationId: _id,
                body: body,
                kind: emoji ? MeetMessageKind.emoji : MeetMessageKind.text,
                idempotencyKey: key,
              );
        } on AppError catch (error) {
          if (error.code == ErrorCodes.meetConversationClosed && mounted) {
            setState(() => _closed = true);
          }
          rethrow;
        }
      },
    );
    if (!mounted) return;
    setState(() => _sending = false);
    if (result == null) return;
    if (!result.delivered) {
      // The filter's reason, never the words that matched; the draft stays
      // so the person can edit it.
      setState(() => _blockedReason = result.reason ?? '');
      if (result.restrictedUntil != null) ref.invalidate(meetAccessProvider);
      return;
    }
    _draftId = newMeetDraftId();
    if (!emoji) _draft.clear();
    setState(() => _blockedReason = null);
  }

  void _markRead(MeetMessagePage page) {
    final newest = page.messages
        .where((m) => !m.fromMe)
        .map((m) => m.id)
        .fold<int>(0, (a, b) => a > b ? a : b);
    if (newest <= _lastMarked) return;
    _lastMarked = newest;
    unawaited(
      ref
          .read(meetChatRepositoryProvider)
          .markRead(_id, newest)
          .then((_) => ref.invalidate(meetAccessProvider))
          .catchError((Object _) {}),
    );
  }

  /// Reads the messages before the oldest one here.
  Future<void> _readOlder() async {
    final before = _log.oldestId;
    if (before == null || before == _readingBefore) return;
    _readingBefore = before;
    if (_olderError != null) setState(() => _olderError = null);
    try {
      final page = await ref
          .read(meetChatRepositoryProvider)
          .messages(_id, beforeId: before);
      if (mounted) {
        setState(() => _log.older(page.messages, beforeId: before));
      }
    } on Object catch (error) {
      if (mounted) setState(() => _olderError = error);
    } finally {
      if (_readingBefore == before) _readingBefore = null;
    }
  }

  bool get _gamesOn =>
      ref.read(meetAccessProvider).value?.has(MeetFeature.games) ?? false;

  Future<void> _openGames() async {
    if (!_gamesOn) return;
    final roundId = await showMeetGamePicker(context, conversationId: _id);
    if (roundId != null && mounted) {
      unawaited(context.push(AppRoutes.meetGamePath(roundId)));
    }
  }

  Future<void> _report(MeetMessage m) => showMeetReportSheet(
    context,
    subjectKind: MeetSubjectKind.message,
    subjectId: '${m.id}',
    profileId: _peer?.profileId,
    name: _peer?.firstName,
  );

  Future<void> _react(MeetMessage m) async {
    if (_closed) {
      // Nothing to react to any more, and still something to report.
      if (!m.fromMe) await _report(m);
      return;
    }
    final l10n = AppLocalizations.of(context);
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Wrap(
              spacing: SSpacing.sm,
              children: <Widget>[
                for (final e in const <String>[
                  '❤️',
                  '😂',
                  '😮',
                  '😢',
                  '👍',
                  '🔥',
                ])
                  TextButton(
                    onPressed: () => Navigator.of(sheetContext).pop(e),
                    child: Text(e, style: const TextStyle(fontSize: 28)),
                  ),
              ],
            ),
            if (!m.fromMe)
              ListTile(
                key: const ValueKey<String>('meet.message.report'),
                leading: const Icon(Icons.flag_outlined),
                title: Text(l10n.meetReport),
                onTap: () => Navigator.of(sheetContext).pop('report'),
              ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    if (choice == 'report') return _report(m);
    final mine = m.reactions.where((r) => r.fromMe).firstOrNull;
    final emoji = mine?.emoji == choice ? null : choice;
    final done = await runMeetIntent<bool>(
      context,
      ref,
      MeetIntents.react(_id, m.id),
      (key) async {
        await ref
            .read(meetChatRepositoryProvider)
            .reactToMessage(
              conversationId: _id,
              messageId: m.id,
              emoji: emoji,
              idempotencyKey: key,
            );
        return true;
      },
    );
    if (done != true || !mounted) return;
    // An older message is not read again, so it is drawn from here.
    setState(
      () => _log.replace(
        m.copyWith(
          reactions: <MeetReaction>[
            for (final r in m.reactions)
              if (!r.fromMe) r,
            if (emoji != null) MeetReaction(emoji: emoji, fromMe: true),
          ],
        ),
      ),
    );
  }

  Future<void> _onMenu(
    String value,
    MeetCardLite peer,
    MeetMatch? match,
  ) async {
    final l10n = AppLocalizations.of(context);
    switch (value) {
      case 'profile':
        unawaited(context.pushInApp(AppRoutes.meetProfilePath(peer.profileId)));
      case 'game':
        await _openGames();
      case 'tips':
        unawaited(context.push(AppRoutes.meetSafety));
      case 'unmatch':
        if (match == null) return;
        final yes = await showDialog<bool>(
          context: context,
          builder: (d) => AlertDialog(
            title: Text(l10n.meetUnmatchTitle(peer.firstName)),
            content: Text(l10n.meetUnmatchBody),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(d).pop(false),
                child: Text(l10n.actionCancel),
              ),
              TextButton(
                key: const ValueKey<String>('meet.unmatch.confirm'),
                onPressed: () => Navigator.of(d).pop(true),
                child: Text(l10n.meetUnmatch),
              ),
            ],
          ),
        );
        if (yes != true || !mounted) return;
        final done = await runMeetIntent<bool>(
          context,
          ref,
          MeetIntents.unmatch(match.matchId),
          (key) async {
            await ref
                .read(meetMatchRepositoryProvider)
                .unmatch(match.matchId, idempotencyKey: key);
            return true;
          },
        );
        if (done == true && mounted) {
          ref
            ..invalidate(meetMatchesProvider)
            ..invalidate(meetConversationsProvider);
          context.leave(AppRoutes.meetChats);
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final access = ref.watch(meetAccessProvider).value;
    final peer = _peer = ref.watch(meetChatPeerProvider(_id)) ?? _peer;
    final match = ref
        .watch(meetMatchesProvider)
        .value
        ?.where((m) => m.conversationId == _id)
        .firstOrNull;
    if (peer != null) _listenTyping(peer.profileId);
    final page = ref.watch(meetMessagesProvider(_id));
    final newest = page.value;
    if (newest != null && !identical(newest, _newest)) {
      _newest = newest;
      _log.live(newest.messages);
      _markRead(newest);
    }
    final now = clock.now();
    final restrictedUntil = access?.restrictedUntil(
      MeetRestrictionScope.messages,
      now,
    );
    final peerTyping =
        _peerTypingAt != null && now.difference(_peerTypingAt!).inSeconds < 5;
    final gamesOn = access?.has(MeetFeature.games) ?? false;
    final activity = MeetLabels.activity(l10n, peer?.active);
    final chatTheme = ref.watch(meetMemberPrefsProvider).value?.effectiveTheme;
    final themed = meetChatThemeBackground(chatTheme);
    // The chat-theme colours are all dark: over one, the page is drawn in
    // the dark scheme even when the app is light, or its text vanishes.
    final pageTheme = themed != null && theme.brightness == Brightness.light
        ? SAppTheme.dark(doodle: true)
        : theme;

    return Theme(
      data: pageTheme,
      child: Scaffold(
        // A chat theme the member chose wins; otherwise the page shows the
        // wallpaper behind it.
        backgroundColor: themed ?? context.meetPageColor,
        appBar: AppBar(
          titleSpacing: 0,
          title: peer == null
              ? null
              : InkWell(
                  onTap: () => context.pushInApp(
                    AppRoutes.meetProfilePath(peer.profileId),
                  ),
                  child: Row(
                    children: <Widget>[
                      SizedBox.square(
                        dimension: 36,
                        child: SNetworkPhoto(
                          path: peer.photo?.thumbPath,
                          borderRadius: SRadius.borderPill,
                        ),
                      ),
                      const SizedBox(width: SSpacing.sm),
                      Flexible(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Flexible(
                                  child: Text(
                                    peer.firstName,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (peer.verified) ...<Widget>[
                                  const SizedBox(width: SSpacing.xs),
                                  SVerifiedTick(
                                    size: 16,
                                    semanticLabel: l10n.meetVerified,
                                  ),
                                ],
                              ],
                            ),
                            if (peerTyping || activity != null)
                              Text(
                                peerTyping ? l10n.meetTyping : activity!,
                                style: pageTheme.textTheme.bodySmall,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
          actions: <Widget>[
            if (peer != null)
              MeetPersonMenu(
                profileId: peer.profileId,
                name: peer.firstName,
                onBlocked: () => context.leave(AppRoutes.meetChats),
                onExtra: (v) => unawaited(_onMenu(v, peer, match)),
                extra: <PopupMenuEntry<String>>[
                  PopupMenuItem<String>(
                    value: 'profile',
                    child: Text(l10n.meetViewProfile),
                  ),
                  if (gamesOn && !_closed)
                    PopupMenuItem<String>(
                      value: 'game',
                      child: Text(l10n.meetPlayIcebreaker),
                    ),
                  if (!_closed && match != null)
                    PopupMenuItem<String>(
                      key: const ValueKey<String>('meet.menu.unmatch'),
                      value: 'unmatch',
                      child: Text(l10n.meetUnmatch),
                    ),
                  PopupMenuItem<String>(
                    value: 'tips',
                    child: Text(l10n.meetSafetyTips),
                  ),
                ],
              ),
          ],
        ),
        body: Column(
          children: <Widget>[
            Expanded(
              child: MeetAsync<MeetMessagePage>(
                value: page,
                onRetry: () => ref.invalidate(meetMessagesProvider(_id)),
                data: (p) => _Messages(
                  messages: _log.messages,
                  peerLastReadId: p.peerLastReadId,
                  whole: _log.whole,
                  olderError: _olderError,
                  onOlder: _readOlder,
                  showTip: !_tipDismissed,
                  onDismissTip: () => setState(() => _tipDismissed = true),
                  onLongPress: _react,
                  onOpenRound: (id) => _gamesOn
                      ? context.push(AppRoutes.meetGamePath(id))
                      : showMeetMessage(context, l10n.meetFeatureOff),
                ),
              ),
            ),
            if (_blockedReason != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: SSpacing.md),
                child: SSafetyBanner(
                  key: const ValueKey<String>('meet.chat.blocked'),
                  message: MeetLabels.blockedReason(l10n, _blockedReason),
                ),
              ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(SSpacing.sm),
                child: SQuickReplyBar(
                  key: const ValueKey<String>('meet.chat.composer'),
                  controller: _draft,
                  hintText: l10n.meetMessageHint,
                  sendLabel: l10n.meetSend,
                  enabled: !_closed && restrictedUntil == null,
                  disabledText: _closed
                      ? l10n.meetConversationClosed
                      : restrictedUntil == null
                      ? null
                      : l10n.meetComposerRestricted(
                          meetupWhen(context, restrictedUntil),
                        ),
                  leading: gamesOn && !_closed
                      ? IconButton(
                          key: const ValueKey<String>('meet.chat.games'),
                          tooltip: l10n.meetPlayIcebreaker,
                          icon: const Icon(Icons.casino_outlined),
                          onPressed: _openGames,
                        )
                      : null,
                  onSend: _send,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Messages extends StatelessWidget {
  const _Messages({
    required this.messages,
    required this.peerLastReadId,
    required this.whole,
    required this.olderError,
    required this.onOlder,
    required this.showTip,
    required this.onDismissTip,
    required this.onLongPress,
    required this.onOpenRound,
  });

  /// Newest first.
  final List<MeetMessage> messages;
  final int? peerLastReadId;

  /// Whether they begin with the first message of the chat. Until then the
  /// top of the list asks for older ones.
  final bool whole;
  final Object? olderError;
  final VoidCallback onOlder;
  final bool showTip;
  final VoidCallback onDismissTip;
  final ValueChanged<MeetMessage> onLongPress;
  final ValueChanged<String> onOpenRound;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    // Drawn bottom-up.
    final list = messages;
    final lastMine = list.where((m) => m.fromMe).firstOrNull;
    final peerRead = peerLastReadId ?? 0;
    return ListView.builder(
      reverse: true,
      padding: const EdgeInsets.all(SSpacing.md),
      itemCount: list.length + (showTip || !whole ? 1 : 0),
      itemBuilder: (context, i) {
        if (i == list.length && !whole) {
          return MeetLoadMore(
            key: ValueKey<String>('meet.chat.older.${list.lastOrNull?.id}'),
            error: olderError,
            onLoad: onOlder,
          );
        }
        if (i == list.length) {
          return Padding(
            padding: const EdgeInsets.only(bottom: SSpacing.md),
            child: SSafetyTipCard(
              title: l10n.meetSafetyTipTitle,
              body: l10n.meetSafetyTipBody,
              dismissLabel: l10n.meetDismiss,
              onDismiss: onDismissTip,
            ),
          );
        }
        final m = list[i];
        final Widget child;
        switch (m.kind) {
          case MeetMessageKind.system:
            child = Center(
              child: Text(
                m.body ?? '',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            );
          case MeetMessageKind.game:
            final roundId = m.roundId;
            child = Align(
              alignment: m.fromMe
                  ? Alignment.centerRight
                  : Alignment.centerLeft,
              child: ActionChip(
                key: ValueKey<String>('meet.round.$roundId'),
                avatar: const Icon(Icons.casino_outlined, size: 18),
                label: Text(l10n.meetOpenGame),
                onPressed: roundId == null ? null : () => onOpenRound(roundId),
              ),
            );
          default:
            child = SChatBubble(
              key: ValueKey<String>('meet.message.${m.id}'),
              mine: m.fromMe,
              text: m.removed ? null : m.body,
              removedText: l10n.meetMessageRemoved,
              emojiOnly: m.kind == MeetMessageKind.emoji,
              seenLabel: identical(m, lastMine) && peerRead >= m.id
                  ? l10n.meetSeen
                  : null,
              reactions: <SReactionData>[
                for (final r in m.reactions)
                  SReactionData(emoji: r.emoji, mine: r.fromMe),
              ],
              onLongPress: m.removed ? null : () => onLongPress(m),
            );
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: SSpacing.sm),
          child: child,
        );
      },
    );
  }
}

/// The chat background for a VIP chat theme (`effective_theme`, which the
/// server lapses to `classic` when the perk ends). Null for classic.
Color? meetChatThemeBackground(String? theme) => switch (theme) {
  'sunset' => const Color(0xFF2A1420),
  'ocean' => const Color(0xFF0B2233),
  'forest' => const Color(0xFF10261A),
  'midnight' => const Color(0xFF080B1A),
  'rose' => const Color(0xFF2B1220),
  _ => null,
};
