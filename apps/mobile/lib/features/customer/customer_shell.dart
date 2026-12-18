import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/providers.dart';
import '../shared/app_shell.dart';
import 'requests_page.dart';

/// Customer mode shell: Home / Requests / Messages / Profile.
class CustomerShell extends ConsumerWidget {
  const CustomerShell({required this.navigationShell, super.key});

  final StatefulNavigationShell navigationShell;

  /// Home, Requests, Messages, Profile.
  static const int _requestsTab = 1;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    return AppShellScaffold(
      navigationShell: navigationShell,
      // Requests is kept alive between visits: reload it on the way in, so a
      // request that changed meanwhile shows without a pull-to-refresh (K.5).
      onTabSelected: (int index) {
        if (index != _requestsTab) return;
        ref
          ..invalidate(activeJobsProvider)
          ..invalidate(customerRequestHistoryProvider);
      },
      destinations: <ShellDestination>[
        ShellDestination(
          icon: Icons.home_outlined,
          selectedIcon: Icons.home_rounded,
          label: l10n.navHome,
        ),
        ShellDestination(
          icon: Icons.receipt_long_outlined,
          selectedIcon: Icons.receipt_long_rounded,
          label: l10n.navRequests,
        ),
        ShellDestination(
          icon: Icons.chat_bubble_outline_rounded,
          selectedIcon: Icons.chat_bubble_rounded,
          label: l10n.navMessages,
        ),
        ShellDestination(
          icon: Icons.person_outline_rounded,
          selectedIcon: Icons.person_rounded,
          label: l10n.navProfile,
        ),
      ],
    );
  }
}
