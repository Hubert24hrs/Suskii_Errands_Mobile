import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/device_location.dart';
import '../../app/job_alerts.dart';

/// Settings, under the push switch. The switch is what the server sends; a
/// phone that was told no hides all of it, and the switch still read "on"
/// (V12). Nothing here while the phone shows them, or cannot tell.
class PhoneAlertsOffTile extends ConsumerWidget {
  const PhoneAlertsOffTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(phoneNotificationsProvider).value != false) {
      return const SizedBox.shrink();
    }
    final l10n = AppLocalizations.of(context);
    return ListTile(
      key: const ValueKey<String>('settings.phoneAlertsOff'),
      leading: Icon(
        Icons.notifications_off_outlined,
        color: Theme.of(context).colorScheme.error,
      ),
      title: Text(l10n.settingsPhoneAlertsOff),
      subtitle: Text(l10n.settingsPhoneAlertsOffBody),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => unawaited(ref.read(deviceLocationProvider).openSettings()),
    );
  }
}
