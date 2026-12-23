import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/device_location.dart';
import '../../app/providers.dart';
import '../shared/app_shell.dart';
import 'provider_position.dart';

/// Provider mode shell: Feed / Jobs / Earnings / Profile.
class ProviderShell extends StatelessWidget {
  const ProviderShell({required this.navigationShell, super.key});

  final StatefulNavigationShell navigationShell;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return _OnlineHeartbeat(
      child: AppShellScaffold(
        navigationShell: navigationShell,
        readOnce: <List<ProviderBase<Object?>>>[
          <ProviderBase<Object?>>[
            providerHomeProvider,
            walletSummaryProvider,
            earningsGoalProvider,
          ],
          <ProviderBase<Object?>>[providerJobsHistoryProvider],
          <ProviderBase<Object?>>[
            walletSummaryProvider,
            walletTransactionsProvider,
          ],
        ],
        destinations: <ShellDestination>[
          ShellDestination(
            icon: Icons.explore_outlined,
            selectedIcon: Icons.explore_rounded,
            label: l10n.navFeed,
          ),
          ShellDestination(
            icon: Icons.work_outline_rounded,
            selectedIcon: Icons.work_rounded,
            label: l10n.navJobs,
          ),
          ShellDestination(
            icon: Icons.account_balance_wallet_outlined,
            selectedIcon: Icons.account_balance_wallet_rounded,
            label: l10n.navEarnings,
          ),
          ShellDestination(
            icon: Icons.person_outline_rounded,
            selectedIcon: Icons.person_rounded,
            label: l10n.navProfile,
          ),
        ],
      ),
    );
  }
}

/// While the provider is online, their position goes to the server: matching
/// only considers a position younger than two minutes, so without this an
/// online provider is never told about a request. Foreground only — the app
/// declares no background location.
class _OnlineHeartbeat extends ConsumerStatefulWidget {
  const _OnlineHeartbeat({required this.child});

  final Widget child;

  @override
  ConsumerState<_OnlineHeartbeat> createState() => _OnlineHeartbeatState();
}

class _OnlineHeartbeatState extends ConsumerState<_OnlineHeartbeat> {
  /// Inside the two-minute matching window with room for one missed tick.
  static const Duration _interval = Duration(seconds: 45);

  Timer? _timer;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: () => unawaited(_resumed()));
    ref.listenManual<AsyncValue<ProviderHomeSummary>>(
      providerHomeProvider,
      (_, next) => _sync(online: next.value?.online ?? false),
      fireImmediately: true,
    );
  }

  void _sync({required bool online}) {
    if (online && _timer == null) {
      unawaited(_tick());
      _timer = Timer.periodic(_interval, (_) => unawaited(_tick()));
    } else if (!online && _timer != null) {
      _timer!.cancel();
      _timer = null;
      ref.invalidate(providerPositionProvider);
    }
  }

  Future<void> _tick() => ref.read(providerPositionProvider.notifier).send();

  /// Back from the phone's settings, where the feed page sends whoever has
  /// location off. Not while the phone can still ask by itself: closing that
  /// question is a resume too, and a refusal would bring it straight back.
  Future<void> _resumed() async {
    if (_timer == null || ref.read(providerPositionProvider) == null) return;
    if (await ref.read(deviceLocationProvider).canAsk() || !mounted) return;
    await _tick();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
