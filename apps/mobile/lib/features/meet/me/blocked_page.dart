import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_providers.dart';
import '../common/meet_common.dart';

/// People you blocked. Unblocking never restores a match.
class MeetBlockedPage extends ConsumerWidget {
  const MeetBlockedPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final blocked = ref.watch(meetBlockedProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.meetBlockedList)),
      body: MeetAsync<List<BlockedProfile>>(
        value: blocked,
        onRetry: () => ref.invalidate(meetBlockedProvider),
        data: (list) {
          if (list.isEmpty) {
            return SEmptyState(
              icon: Icons.block_rounded,
              title: l10n.meetBlockedEmpty,
            );
          }
          return ListView(
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.all(SSpacing.gutter),
                child: Text(l10n.meetUnblockNote),
              ),
              for (final b in list)
                ListTile(
                  key: ValueKey<String>('meet.blocked.${b.profileId}'),
                  leading: const Icon(Icons.person_off_outlined),
                  title: Text(b.firstName ?? l10n.meetSomeone),
                  trailing: TextButton(
                    key: ValueKey<String>('meet.unblock.${b.profileId}'),
                    onPressed: () async {
                      final done = await runMeetIntent<bool>(
                        context,
                        ref,
                        MeetIntents.unblock(b.profileId),
                        (key) async {
                          await ref
                              .read(meetSafetyRepositoryProvider)
                              .unblock(b.profileId, idempotencyKey: key);
                          return true;
                        },
                      );
                      if (done == true) ref.invalidate(meetBlockedProvider);
                    },
                    child: Text(l10n.meetUnblock),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
