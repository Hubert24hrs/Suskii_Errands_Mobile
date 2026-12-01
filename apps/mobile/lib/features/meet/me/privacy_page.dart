import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_providers.dart';
import '../common/meet_common.dart';

/// Privacy: whether you show in Discover and Nearby, a pause, hiding from
/// people you have done errands with (on by default), gender and read
/// receipts.
class MeetPrivacyPage extends ConsumerWidget {
  const MeetPrivacyPage({super.key});

  Future<void> _privacy(
    BuildContext context,
    WidgetRef ref,
    MeetPrivacy next,
  ) async {
    final done = await runMeetIntent<MeetPrivacy>(
      context,
      ref,
      MeetIntents.setPrivacy(
        hideFromErrandContacts: next.hideFromErrandContacts,
        showGender: next.showGender,
        readReceipts: next.readReceipts,
      ),
      (key) => ref
          .read(meetProfileRepositoryProvider)
          .setPrivacy(next, idempotencyKey: key),
    );
    if (done != null) ref.invalidate(meetMyProfileProvider);
  }

  Future<void> _flag(
    BuildContext context,
    WidgetRef ref,
    String intent,
    Future<void> Function(String key) action,
  ) async {
    final done = await runMeetIntent<bool>(context, ref, intent, (key) async {
      await action(key);
      return true;
    });
    if (done == true) {
      ref
        ..invalidate(meetMyProfileProvider)
        ..invalidate(meetAccessProvider);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final me = ref.watch(meetMyProfileProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.meetPrivacy)),
      body: MeetAsync<MeetMyProfile>(
        value: me,
        onRetry: () => ref.invalidate(meetMyProfileProvider),
        data: (p) {
          final privacy = p.privacy;
          final profile = p.profile;
          return ListView(
            padding: const EdgeInsets.symmetric(vertical: SSpacing.md),
            children: <Widget>[
              if (profile != null) ...<Widget>[
                SwitchListTile(
                  key: const ValueKey<String>('meet.privacy.visible'),
                  title: Text(l10n.meetVisible),
                  subtitle: Text(l10n.meetVisibleBody),
                  value: profile.discoverable,
                  onChanged: (v) => _flag(
                    context,
                    ref,
                    MeetIntents.setDiscoverable(v),
                    (key) => ref
                        .read(meetProfileRepositoryProvider)
                        .setDiscoverable(v, idempotencyKey: key),
                  ),
                ),
                SwitchListTile(
                  key: const ValueKey<String>('meet.privacy.paused'),
                  title: Text(l10n.meetPause),
                  subtitle: Text(l10n.meetPauseBody),
                  value: profile.paused,
                  onChanged: (v) => _flag(
                    context,
                    ref,
                    MeetIntents.setPaused(v),
                    (key) => ref
                        .read(meetProfileRepositoryProvider)
                        .setPaused(v, idempotencyKey: key),
                  ),
                ),
              ],
              SwitchListTile(
                key: const ValueKey<String>('meet.privacy.errandContacts'),
                title: Text(l10n.meetHideFromErrandContacts),
                subtitle: Text(l10n.meetHideFromErrandContactsBody),
                value: privacy.hideFromErrandContacts,
                onChanged: (v) => _privacy(
                  context,
                  ref,
                  privacy.copyWith(hideFromErrandContacts: v),
                ),
              ),
              SwitchListTile(
                key: const ValueKey<String>('meet.privacy.gender'),
                title: Text(l10n.meetShowGender),
                value: privacy.showGender,
                onChanged: profile?.gender == null
                    ? null
                    : (v) => _privacy(
                        context,
                        ref,
                        privacy.copyWith(showGender: v),
                      ),
              ),
              SwitchListTile(
                key: const ValueKey<String>('meet.privacy.receipts'),
                title: Text(l10n.meetReadReceipts),
                value: privacy.readReceipts,
                onChanged: (v) =>
                    _privacy(context, ref, privacy.copyWith(readReceipts: v)),
              ),
            ],
          );
        },
      ),
    );
  }
}
