import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_providers.dart';
import '../common/meet_common.dart';

/// The chats that can no longer be opened, to report somebody from one.
/// Whoever unmatches, blocks or deletes their profile takes the chat off
/// every list, and must not get away from a report with it.
Future<void> showMeetEndedChats(BuildContext context) async {
  final chat = await showModalBottomSheet<MeetEndedChat>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    // What somebody wrote: kept out of screenshots, as in the chat itself.
    builder: (_) => const MeetFrame(secure: true, child: _EndedChats()),
  );
  if (chat == null || !context.mounted) return;
  await showMeetReportSheet(
    context,
    subjectKind: MeetSubjectKind.message,
    subjectId: '${chat.messageId}',
    profileId: chat.profileId,
    name: chat.firstName,
  );
}

class _EndedChats extends ConsumerWidget {
  const _EndedChats();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final dates = MaterialLocalizations.of(context);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.8,
        ),
        child: ListView(
          key: const ValueKey<String>('meet.endedChats'),
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(
            SSpacing.gutter,
            0,
            SSpacing.gutter,
            SSpacing.lg,
          ),
          children: <Widget>[
            Text(l10n.meetEndedChatsReport, style: theme.textTheme.titleLarge),
            const SizedBox(height: SSpacing.sm),
            Text(l10n.meetEndedChatsBody),
            const SizedBox(height: SSpacing.md),
            MeetAsync<List<MeetEndedChat>>(
              value: ref.watch(meetEndedChatsProvider),
              onRetry: () => ref.invalidate(meetEndedChatsProvider),
              loading: const SSkeletonListTile(),
              data: (chats) => chats.isEmpty
                  ? Text(
                      l10n.meetEndedChatsEmpty,
                      style: theme.textTheme.bodyLarge,
                    )
                  : Column(
                      children: <Widget>[
                        for (final chat in chats)
                          ListTile(
                            key: ValueKey<String>(
                              'meet.endedChat.${chat.conversationId}',
                            ),
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              chat.firstName ?? l10n.meetEndedChatsDeleted,
                            ),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                if (chat.preview case final preview?)
                                  Text(
                                    preview,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                Text(
                                  l10n.meetEndedChatsWhen(
                                    dates.formatMediumDate(
                                      chat.endedAt.toLocal(),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            trailing: const Icon(Icons.flag_outlined),
                            onTap: () => Navigator.of(context).pop(chat),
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
