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

  /// The conversation as it was last listed. One that closes leaves the list
  /// at once, and the other person must keep their name here, and the report
  /// and the block with it.
  MeetConversation? _conversation;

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

  Future<void> _openGames() async {
    final roundId = await showMeetGamePicker(context, conversationId: _id);
    if (roundId != null && mounted) {
      unawaited(context.push(AppRoutes.meetGamePath(roundId)));
    }
  }

  Future<void> _report(MeetMessage m) => showMeetReportSheet(
    context,
    subjectKind: MeetSubjectKind.message,
    subjectId: '${m.id}',
    profileId: _conversation?.profile.profileId,
    name: _conversation?.profile.firstName,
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
    await runMeetIntent<bool>(context, ref, MeetIntents.react(_id, m.id), (
      key,
    ) async {
      await ref
          .read(meetChatRepositoryProvider)
          .reactToMessage(
            conversationId: _id,
            messageId: m.id,
            emoji: mine?.emoji == choice ? null : choice,
            idempotencyKey: key,
          );
      return true;
    });
  }

  Future<void> _onMenu(String value, MeetConversation c) async {
    final l10n = AppLocalizations.of(context);
    switch (value) {
      case 'profile':
        unawaited(
          context.pushInApp(AppRoutes.meetProfilePath(c.profile.profileId)),
        );
      case 'game':
        await _openGames();
      case 'tips':
        unawaited(context.push(AppRoutes.meetSafety));
      case 'unmatch':
        final match = ref
            .read(meetMatchesProvider)
            .value
            ?.where((m) => m.conversationId == _id)
            .firstOrNull;
        if (match == null) return;
        final yes = await showDialog<bool>(
          context: context,
          builder: (d) => AlertDialog(
            title: Text(l10n.meetUnmatchTitle(c.profile.firstName)),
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
    final conversations = ref.watch(meetConversationsProvider);
    ref.watch(meetMatchesProvider);
    final listed = conversations.value
        ?.where((c) => c.conversationId == _id)
        .firstOrNull;
    final c = _conversation = listed ?? _conversation;
    if (c != null) _listenTyping(c.profile.profileId);
    final page = ref.watch(meetMessagesProvider(_id));
    final messages = page.value;
    if (messages != null) _markRead(messages);
    final now = clock.now();
    final restrictedUntil = access?.restrictedUntil(
      MeetRestrictionScope.messages,
      now,
    );
    final closed = _closed || c?.status == MeetConversationStatus.closed;
    final peerTyping =
        _peerTypingAt != null && now.difference(_peerTypingAt!).inSeconds < 5;
    final gamesOn = access?.has(MeetFeature.games) ?? false;
    final activity = MeetLabels.activity(l10n, c?.profile.active);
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
          title: c == null
              ? null
              : InkWell(
                  onTap: () => context.pushInApp(
                    AppRoutes.meetProfilePath(c.profile.profileId),
                  ),
                  child: Row(
                    children: <Widget>[
                      SizedBox.square(
                        dimension: 36,
                        child: SNetworkPhoto(
                          path: c.profile.photo?.thumbPath,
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
                                    c.profile.firstName,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (c.profile.verified) ...<Widget>[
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
            if (c != null)
              MeetPersonMenu(
                profileId: c.profile.profileId,
                name: c.profile.firstName,
                onBlocked: () => context.leave(AppRoutes.meetChats),
                onExtra: (v) => unawaited(_onMenu(v, c)),
                extra: <PopupMenuEntry<String>>[
                  PopupMenuItem<String>(
                    value: 'profile',
                    child: Text(l10n.meetViewProfile),
                  ),
                  if (gamesOn && !closed)
                    PopupMenuItem<String>(
                      value: 'game',
                      child: Text(l10n.meetPlayIcebreaker),
                    ),
                  if (!closed)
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
                  page: p,
                  showTip: !_tipDismissed,
                  onDismissTip: () => setState(() => _tipDismissed = true),
                  onLongPress: _react,
                  onOpenRound: (id) => context.push(AppRoutes.meetGamePath(id)),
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
                  enabled: !closed && restrictedUntil == null,
                  disabledText: closed
                      ? l10n.meetConversationClosed
                      : restrictedUntil == null
                      ? null
                      : l10n.meetComposerRestricted(
                          MaterialLocalizations.of(context).formatTimeOfDay(
                            TimeOfDay.fromDateTime(restrictedUntil.toLocal()),
                          ),
                        ),
                  leading: gamesOn && !closed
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
    required this.page,
    required this.showTip,
    required this.onDismissTip,
    required this.onLongPress,
    required this.onOpenRound,
  });

  final MeetMessagePage page;
  final bool showTip;
  final VoidCallback onDismissTip;
  final ValueChanged<MeetMessage> onLongPress;
  final ValueChanged<String> onOpenRound;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    // Newest first, drawn bottom-up.
    final list = page.messages;
    final lastMine = list.where((m) => m.fromMe).firstOrNull;
    final peerRead = page.peerLastReadId ?? 0;
    return ListView.builder(
      reverse: true,
      padding: const EdgeInsets.all(SSpacing.md),
      itemCount: list.length + (showTip ? 1 : 0),
      itemBuilder: (context, i) {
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
