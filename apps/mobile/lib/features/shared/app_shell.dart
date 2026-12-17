import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/country_follow.dart';
import '../../app/providers.dart';

/// One destination of a mode shell.
class ShellDestination {
  const ShellDestination({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    this.badgeCount,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;

  /// A count on the icon (Meet's unread chats and new likes). Null or zero
  /// shows nothing, so the errands shells are unchanged.
  final int? badgeCount;
}

/// The frame both mode shells share: the offline banner above every tab and
/// a frosted navigation bar with a hairline top edge. Switching tabs gives a
/// selection haptic; re-selecting the current tab returns it to its root.
class AppShellScaffold extends ConsumerWidget {
  const AppShellScaffold({
    required this.navigationShell,
    required this.destinations,
    this.onTabSelected,
    super.key,
  });

  final StatefulNavigationShell navigationShell;
  final List<ShellDestination> destinations;

  /// Called with the tab's index on every tap, before switching. Tabs are kept alive, so a
  /// shell uses this to reload what a tab shows when the member comes back to it.
  final ValueChanged<int>? onTabSelected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final offline =
        ref.watch(connectivityProvider) == ConnectivityStatus.offline;
    final palette = context.sColors;

    return CountryFollower(
      child: Scaffold(
        body: Column(
          children: <Widget>[
            if (offline) SOfflineBanner(label: l10n.stateOfflineBanner),
            Expanded(child: navigationShell),
          ],
        ),
        bottomNavigationBar: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: palette.glassBorder)),
          ),
          child: NavigationBar(
            selectedIndex: navigationShell.currentIndex,
            onDestinationSelected: (int index) {
              if (index != navigationShell.currentIndex) SHaptics.selection();
              onTabSelected?.call(index);
              navigationShell.goBranch(
                index,
                initialLocation: index == navigationShell.currentIndex,
              );
            },
            destinations: <NavigationDestination>[
              for (final ShellDestination d in destinations)
                NavigationDestination(
                  icon: _badged(d, Icon(d.icon)),
                  selectedIcon: _badged(d, Icon(d.selectedIcon)),
                  label: d.label,
                  tooltip: d.label,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

Widget _badged(ShellDestination d, Widget icon) {
  final count = d.badgeCount ?? 0;
  if (count <= 0) return icon;
  return Badge(label: Text(count > 9 ? '9+' : '$count'), child: icon);
}
