import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/country_follow.dart';
import '../../app/providers.dart';
import '../../app/reload_cached.dart';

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
class AppShellScaffold extends ConsumerStatefulWidget {
  const AppShellScaffold({
    required this.navigationShell,
    required this.destinations,
    this.readOnce = const <List<ProviderBase<Object?>>>[],
    this.onTabSelected,
    super.key,
  });

  final StatefulNavigationShell navigationShell;
  final List<ShellDestination> destinations;

  /// What each tab reads once, in tab order. Tabs are kept alive, so these
  /// are read again whenever their tab comes into view (K.5, V2): by the tab
  /// bar, by an alert that opens it, by a return to this shell, or by a
  /// return to the app. Streams look after themselves.
  final List<List<ProviderBase<Object?>>> readOnce;

  /// Called with the tab's index on every tap, before switching. Tabs are kept alive, so a
  /// shell uses this to reload what a tab shows when the member comes back to it.
  final ValueChanged<int>? onTabSelected;

  @override
  ConsumerState<AppShellScaffold> createState() => _AppShellScaffoldState();
}

class _AppShellScaffoldState extends ConsumerState<AppShellScaffold> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _reloadTab();
    _lifecycle = AppLifecycleListener(onShow: _reloadTab);
  }

  @override
  void didUpdateWidget(AppShellScaffold oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.navigationShell.currentIndex !=
        widget.navigationShell.currentIndex) {
      _reloadTab();
    }
  }

  void _reloadTab() {
    final tab = widget.navigationShell.currentIndex;
    if (tab < widget.readOnce.length) ref.reloadCached(widget.readOnce[tab]);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final navigationShell = widget.navigationShell;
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
              if (index != navigationShell.currentIndex) {
                SHaptics.selection();
              } else {
                _reloadTab();
              }
              widget.onTabSelected?.call(index);
              navigationShell.goBranch(
                index,
                initialLocation: index == navigationShell.currentIndex,
              );
            },
            destinations: <NavigationDestination>[
              for (final ShellDestination d in widget.destinations)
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
