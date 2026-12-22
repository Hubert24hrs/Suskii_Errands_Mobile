import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_labels.dart';
import '../../../app/meet_providers.dart';
import '../../../app/router.dart';
import '../common/meet_common.dart';

/// One icebreaker round. Answers stay hidden until both have answered, then
/// flip together with a result ("Same pick!").
class MeetGameRoundPage extends ConsumerStatefulWidget {
  const MeetGameRoundPage({required this.roundId, super.key});

  final String roundId;

  @override
  ConsumerState<MeetGameRoundPage> createState() => _MeetGameRoundPageState();
}

class _MeetGameRoundPageState extends ConsumerState<MeetGameRoundPage> {
  final TextEditingController _text = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _answer(GameAnswerInput input) async {
    setState(() => _busy = true);
    final result = await runMeetIntent<GameAnswerResult>(
      context,
      ref,
      MeetIntents.answerGame(widget.roundId),
      (key) => ref
          .read(meetGameRepositoryProvider)
          .answer(roundId: widget.roundId, answer: input, idempotencyKey: key),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (result != null) ref.invalidate(meetRoundProvider(widget.roundId));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final value = ref.watch(meetRoundProvider(widget.roundId));
    final conversationId = value.value?.conversationId;
    final peer = conversationId == null
        ? null
        : ref.watch(meetChatPeerProvider(conversationId));
    final theyWrote = value.value?.answers
        ?.where((a) => !a.fromMe)
        .firstOrNull
        ?.text;
    return Scaffold(
      backgroundColor: context.meetPageColor,
      appBar: AppBar(
        title: Text(
          value.value == null
              ? ''
              : MeetLabels.gameTitle(l10n, value.value!.gameKey),
        ),
        // Report and block within two taps of a game answer (§8.4). The
        // report names the person: meet_get_round does not return an
        // answer's id, which a `meet_game_answer` report needs. So it takes
        // along what they wrote.
        actions: <Widget>[
          if (peer != null)
            MeetPersonMenu(
              profileId: peer.profileId,
              name: peer.firstName,
              reportDetails: theyWrote == null
                  ? null
                  : l10n.meetReportTheyWrote(theyWrote),
              onBlocked: () => context.leave(AppRoutes.meetChats),
            ),
        ],
      ),
      body: MeetAsync<GameRound>(
        value: value,
        onRetry: () => ref.invalidate(meetRoundProvider(widget.roundId)),
        data: (round) {
          String? label(GameAnswer? a) {
            if (a == null || a.withheld) return null;
            return a.label ?? a.text ?? a.choice?.toString();
          }

          final answers = round.answers ?? const <GameAnswer>[];
          final theirs = answers.where((a) => !a.fromMe).firstOrNull;
          final revealed = round.state == GameRoundState.revealed;
          final answered = round.myAnswer != null;
          final String? status;
          if (revealed) {
            status = null;
          } else if (round.state == GameRoundState.expired) {
            status = l10n.meetGameExpired;
          } else if (answered) {
            status = l10n.meetGameAnswered;
          } else {
            status = null;
          }
          return ListView(
            padding: const EdgeInsets.all(SSpacing.gutter),
            children: <Widget>[
              SGameCard(
                key: const ValueKey<String>('meet.round.card'),
                title: MeetLabels.gameTitle(l10n, round.gameKey),
                prompt: round.prompt,
                options: round.options,
                onChoose: answered || _busy || round.freeText
                    ? null
                    : (i) => _answer(GameAnswerInput.choice(i)),
                statusLine: status,
                myAnswer: label(round.myAnswer),
                theirAnswer: revealed ? label(theirs) : null,
                resultLabel: revealed && !round.freeText
                    ? (round.sameChoice
                          ? l10n.meetGameSamePick
                          : l10n.meetGameDifferentPick)
                    : null,
              ),
              if (round.freeText && !answered) ...<Widget>[
                const SizedBox(height: SSpacing.lg),
                TextField(
                  key: const ValueKey<String>('meet.round.text'),
                  controller: _text,
                  maxLength: 150,
                  decoration: InputDecoration(
                    hintText: l10n.meetGameYourAnswer,
                  ),
                ),
                SButton(
                  key: const ValueKey<String>('meet.round.send'),
                  label: l10n.meetSend,
                  loading: _busy,
                  onPressed: () {
                    final t = _text.text.trim();
                    if (t.isNotEmpty)
                      unawaited(_answer(GameAnswerInput.text(t)));
                  },
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
