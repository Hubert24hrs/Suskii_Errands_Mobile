import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_providers.dart';
import '../common/meet_common.dart';

/// Today's question: one tap, and the answer shows on the card for people
/// who answered too. Nothing when there is no question today or games are
/// off.
class DailyQuestionCard extends ConsumerWidget {
  const DailyQuestionCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final access = ref.watch(meetAccessProvider).value;
    if (access == null || !access.has(MeetFeature.games)) {
      return const SizedBox.shrink();
    }
    final question = ref.watch(meetDailyQuestionProvider).value;
    if (question == null) return const SizedBox.shrink();
    final mine = question.myAnswer?.choice;
    return SGameCard(
      key: const ValueKey<String>('meet.dailyQuestion'),
      title: l10n.meetGameDailyQuestion,
      prompt: question.prompt,
      options: question.options,
      myAnswer: mine == null ? null : question.options.elementAtOrNull(mine),
      statusLine: mine == null ? null : l10n.meetGameAnswered,
      onChoose: mine != null
          ? null
          : (int choice) async {
              final done = await runMeetIntent<bool>(
                context,
                ref,
                MeetIntents.answerDailyQuestion(meetLocalDate(clock.now())),
                (key) async {
                  await ref
                      .read(meetGameRepositoryProvider)
                      .answerDailyQuestion(choice: choice, idempotencyKey: key);
                  return true;
                },
              );
              if (done == true) ref.invalidate(meetDailyQuestionProvider);
            },
    );
  }
}
