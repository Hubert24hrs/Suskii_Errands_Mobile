import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/providers.dart';
import '../common/meet_common.dart';

/// Meet's notifications: likes, matches and messages (`social`), and
/// reminders (`social_nudges`). Until set they follow the push setting.
/// Lock screens never show a name or an amount, whatever is chosen here.
class MeetNotificationsPage extends ConsumerWidget {
  const MeetNotificationsPage({super.key});

  Future<void> _save(
    BuildContext context,
    WidgetRef ref,
    NotificationPreferences next,
  ) async {
    final done = await runMeetIntent<NotificationPreferences>(
      context,
      ref,
      'meet.notifications',
      (key) => ref
          .read(settingsRepositoryProvider)
          .updateNotificationPreferences(next, idempotencyKey: key),
    );
    if (done != null) ref.invalidate(notificationPrefsProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final prefs = ref.watch(notificationPrefsProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.meetNotifications)),
      body: MeetAsync<NotificationPreferences>(
        value: prefs,
        onRetry: () => ref.invalidate(notificationPrefsProvider),
        data: (p) => ListView(
          padding: const EdgeInsets.symmetric(vertical: SSpacing.md),
          children: <Widget>[
            SwitchListTile(
              key: const ValueKey<String>('meet.notif.social'),
              title: Text(l10n.meetNotifSocial),
              subtitle: Text(l10n.meetNotifSocialBody),
              value: p.meetSocial ?? p.push,
              onChanged: (v) => _save(context, ref, p.copyWith(meetSocial: v)),
            ),
            SwitchListTile(
              key: const ValueKey<String>('meet.notif.nudges'),
              title: Text(l10n.meetNotifNudges),
              subtitle: Text(l10n.meetNotifNudgesBody),
              value: p.meetNudges ?? p.push,
              onChanged: (v) => _save(context, ref, p.copyWith(meetNudges: v)),
            ),
            Padding(
              padding: const EdgeInsets.all(SSpacing.gutter),
              child: Text(
                l10n.meetNotifPrivacy,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
