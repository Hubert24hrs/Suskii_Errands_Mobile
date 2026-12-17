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

/// "It's a Match!": both photos, a quick reply that sends at once, the 24 h
/// window, an icebreaker, and back to browsing (design §6.3 item 5).
class MeetMatchPage extends ConsumerWidget {
  const MeetMatchPage({required this.matchId, super.key});

  final String matchId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final matches = ref.watch(meetMatchesProvider);
    final shown = matches.value
        ?.where((m) => m.matchId == matchId)
        .firstOrNull
        ?.profile;
    return Scaffold(
      backgroundColor: context.meetPageColor,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        // Report and block within two taps of the match screen (§8.4).
        actions: <Widget>[
          if (shown != null)
            MeetPersonMenu(
              profileId: shown.profileId,
              name: shown.firstName,
              onBlocked: () => context.leave(AppRoutes.meetDiscover),
            ),
        ],
      ),
      body: MeetAsync<List<MeetMatch>>(
        value: matches,
        onRetry: () => ref.invalidate(meetMatchesProvider),
        data: (list) {
          final match = list.where((m) => m.matchId == matchId).firstOrNull;
          // A match made a moment ago is not in the list the provider still holds while it
          // reloads (it was invalidated just before this page was pushed). Wait for the fresh
          // list before saying the match has ended.
          if (match == null && matches.isLoading) {
            return const Center(child: CircularProgressIndicator());
          }
          if (match == null) {
            return SEmptyState(
              icon: Icons.hourglass_bottom_rounded,
              title: l10n.meetMatchGone,
              actionLabel: l10n.meetKeepBrowsing,
              onAction: () => context.go(AppRoutes.meetDiscover),
            );
          }
          return _Body(match: match);
        },
      ),
    );
  }
}

class _Body extends ConsumerStatefulWidget {
  const _Body({required this.match});

  final MeetMatch match;

  @override
  ConsumerState<_Body> createState() => _BodyState();
}

class _BodyState extends ConsumerState<_Body> {
  /// One draft, one intent: a fresh id after each delivered message.
  String _draftId = newMeetDraftId();
  String? _blockedReason;

  Future<void> _send(String text, {bool emoji = false}) async {
    final conversationId = widget.match.conversationId;
    final body = text.trim();
    if (conversationId == null || body.isEmpty) return;
    final result = await runMeetIntent<MeetSendResult>(
      context,
      ref,
      MeetIntents.send(conversationId, _draftId),
      (key) => ref
          .read(meetChatRepositoryProvider)
          .sendMessage(
            conversationId: conversationId,
            body: body,
            kind: emoji ? MeetMessageKind.emoji : MeetMessageKind.text,
            idempotencyKey: key,
          ),
    );
    if (!mounted || result == null) return;
    if (!result.delivered) {
      setState(() => _blockedReason = result.reason ?? '');
      return;
    }
    _draftId = newMeetDraftId();
    ref
      ..invalidate(meetMatchesProvider)
      ..invalidate(meetConversationsProvider);
    context.pushReplacement(AppRoutes.meetChatPath(conversationId));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final match = widget.match;
    final name = match.profile.firstName;
    final me = ref.watch(meetMyProfileProvider).value;
    final myPhoto = me?.photos
        .where((p) => p.status == MeetPhotoStatus.approved)
        .map((p) => p.thumbPath ?? p.mediaPath)
        .firstOrNull;
    final conversationId = match.conversationId;
    final restrictedUntil = ref
        .watch(meetAccessProvider)
        .value
        ?.restrictedUntil(MeetRestrictionScope.messages, clock.now());
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(SSpacing.gutter),
        children: <Widget>[
          SMatchCelebration(
            myPhotoPath: myPhoto,
            theirPhotoPath:
                match.profile.photo?.path ?? match.profile.photo?.thumbPath,
            lead: l10n.meetItsA,
            headline: l10n.meetMatchHeadline,
            semanticLabel: l10n.meetMatchSemantics(name),
          ),
          const SizedBox(height: SSpacing.lg),
          Text(
            l10n.meetMatchedWith(name),
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: SSpacing.sm),
          Center(
            child: Chip(
              avatar: const Icon(Icons.schedule_rounded, size: 18),
              label: Text(l10n.meetSayHiWithin),
            ),
          ),
          const SizedBox(height: SSpacing.lg),
          if (_blockedReason != null) ...<Widget>[
            SSafetyBanner(
              key: const ValueKey<String>('meet.match.blocked'),
              message: MeetLabels.blockedReason(l10n, _blockedReason),
            ),
            const SizedBox(height: SSpacing.sm),
          ],
          SQuickReplyBar(
            key: const ValueKey<String>('meet.match.reply'),
            hintText: l10n.meetSayHiHint(name),
            sendLabel: l10n.meetSend,
            enabled: conversationId != null && restrictedUntil == null,
            disabledText: restrictedUntil == null
                ? null
                : l10n.meetComposerRestricted(
                    MaterialLocalizations.of(context).formatTimeOfDay(
                      TimeOfDay.fromDateTime(restrictedUntil.toLocal()),
                    ),
                  ),
            quickReplies: const <String>['👋', '😉', '❤️', '😍'],
            onQuickReply: (e) => _send(e, emoji: true),
            onSend: _send,
          ),
          const SizedBox(height: SSpacing.lg),
          if (conversationId != null)
            SButton(
              key: const ValueKey<String>('meet.match.icebreaker'),
              label: l10n.meetPlayIcebreaker,
              variant: SButtonVariant.secondary,
              icon: Icons.casino_outlined,
              onPressed: () => context.pushReplacement(
                AppRoutes.meetChatPath(conversationId, game: true),
              ),
            ),
          TextButton(
            key: const ValueKey<String>('meet.match.keepBrowsing'),
            onPressed: () => context.leave(AppRoutes.meetDiscover),
            child: Text(l10n.meetKeepBrowsing),
          ),
        ],
      ),
    );
  }
}
