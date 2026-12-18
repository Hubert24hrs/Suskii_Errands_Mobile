import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../../app/meet_providers.dart';
import '../../../app/providers.dart';
import '../../../app/router.dart';
import '../../shared/app_shell.dart';
import '../common/meet_common.dart';

/// Suskii Meet's shell: Home, Chats, Explore, Activity and Account, in
/// [MeetFrame]'s theme. Entering Meet lands on Discover. Android back at a
/// tab's root leaves Meet for the errands home of the current mode, never
/// the system home.
class MeetShell extends ConsumerWidget {
  const MeetShell({required this.navigationShell, super.key});

  final StatefulNavigationShell navigationShell;

  /// Home, Chats, Explore, Activity, Account.
  static const int _exploreTab = 2;
  static const int _activityTab = 3;
  static const int _accountTab = 4;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final state = ref.watch(meetAccessProvider).value;
    final unread = state?.unread;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, _) {
        if (didPop) return;
        if (navigationShell.currentIndex != 0) {
          navigationShell.goBranch(0);
          return;
        }
        context.go(meetErrandsHome(ref));
      },
      child: MeetFrame(
        child: _MeetNavTheme(
          child: AppShellScaffold(
            navigationShell: navigationShell,
            // Tabs are kept alive between visits: reload what can change elsewhere on the way
            // in, so it shows without a pull-to-refresh. Activity: a like that arrived (K.2).
            // Explore: the area map after a Rewind or a pass changed who counts (K.7).
            // Account: the verified tick after a moderator approves the selfie (K.6).
            onTabSelected: (int index) {
              switch (index) {
                case _exploreTab:
                  ref.invalidate(meetAreaMapProvider);
                case _activityTab:
                  ref
                    ..invalidate(meetActivityCountsProvider)
                    ..invalidate(meetLikesProvider)
                    ..invalidate(meetLikesReceivedProvider)
                    ..invalidate(meetVisitorsProvider)
                    ..invalidate(meetMatchesProvider);
                case _accountTab:
                  ref.invalidate(meetMyProfileProvider);
              }
            },
            destinations: <ShellDestination>[
              ShellDestination(
                icon: Icons.home_outlined,
                selectedIcon: Icons.home_rounded,
                label: l10n.meetTabHome,
              ),
              ShellDestination(
                icon: Icons.chat_bubble_outline_rounded,
                selectedIcon: Icons.chat_bubble_rounded,
                label: l10n.meetTabChats,
                badgeCount:
                    (unread?.chats ?? 0) +
                    (unread?.matches ?? 0) +
                    (unread?.requests ?? 0),
              ),
              ShellDestination(
                icon: Icons.explore_outlined,
                selectedIcon: Icons.explore_rounded,
                label: l10n.meetTabExplore,
              ),
              ShellDestination(
                icon: Icons.favorite_border_rounded,
                selectedIcon: Icons.favorite_rounded,
                label: l10n.meetTabActivity,
                badgeCount: unread?.likes ?? 0,
              ),
              ShellDestination(
                icon: Icons.person_outline_rounded,
                selectedIcon: Icons.person_rounded,
                label: l10n.meetTabAccount,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Meet's bottom bar: labels always shown, and the current tab in a soft
/// rounded block rather than the errands shell's pill around the icon.
class _MeetNavTheme extends StatelessWidget {
  const _MeetNavTheme({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final m = context.meetColors;
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return NavigationBarTheme(
      data: NavigationBarThemeData(
        height: 72,
        backgroundColor: m.surface,
        indicatorColor: dark
            ? Colors.white.withValues(alpha: 0.12)
            : scheme.onSurface.withValues(alpha: 0.08),
        indicatorShape: const RoundedRectangleBorder(
          borderRadius: SRadius.borderMd,
        ),
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            size: 26,
            color: states.contains(WidgetState.selected)
                ? m.love
                : dark
                ? m.onPhotoMuted
                : scheme.onSurfaceVariant,
          ),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => TextStyle(
            fontSize: 12.5,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w800
                : FontWeight.w600,
            color: states.contains(WidgetState.selected)
                ? (dark ? m.onPhoto : scheme.onSurface)
                : (dark ? m.onPhotoMuted : scheme.onSurfaceVariant),
          ),
        ),
      ),
      child: child,
    );
  }
}

/// Where "Back to Errands" goes: the home of the current mode.
String meetErrandsHome(WidgetRef ref) =>
    ref.read(modeControllerProvider) == UserMode.provider
    ? AppRoutes.providerFeed
    : AppRoutes.customerHome;
