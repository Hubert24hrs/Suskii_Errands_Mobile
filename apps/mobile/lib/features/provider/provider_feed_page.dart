import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/device_location.dart';
import '../../app/error_l10n.dart';
import '../../app/job_alerts.dart';
import '../../app/labels.dart';
import '../../app/providers.dart';
import '../../app/push_notifications.dart';
import '../../app/router.dart';
import '../shared/job_card.dart';
import 'feed_request_sheet.dart';
import 'provider_dashboard_header.dart';
import 'provider_position.dart';

/// Provider dashboard: the account header (tier, goal, balance, withdraw),
/// online toggle, today's earnings, document reminders and open requests
/// nearby.
class ProviderFeedPage extends ConsumerStatefulWidget {
  const ProviderFeedPage({super.key});

  @override
  ConsumerState<ProviderFeedPage> createState() => _ProviderFeedPageState();
}

class _ProviderFeedPageState extends ConsumerState<ProviderFeedPage> {
  bool _toggling = false;

  /// Whether an errand posted nearby will sound on this phone: for somebody
  /// verified, online or not (ADR-0059), unless the phone or the switch in
  /// Settings says no.
  bool _hearsOfErrands() =>
      ref.watch(providerHomeProvider).value?.verificationStatus ==
          VerificationStatus.verified &&
      ref.watch(phoneNotificationsProvider).value == true &&
      ref.watch(notificationPrefsProvider).value?.push == true;

  Future<void> _setOnline(bool online) async {
    setState(() => _toggling = true);
    try {
      await ref
          .read(providerRepositoryProvider)
          .setOnline(online, idempotencyKey: newIdempotencyKey());
      ref.invalidate(providerHomeProvider);
    } on Object catch (error) {
      if (mounted) {
        showSToast(
          context,
          localizedError(AppLocalizations.of(context), error),
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _toggling = false);
    }
  }

  /// The phone asks if it still can; after that only its settings help.
  Future<void> _turnOnLocation() async {
    final location = ref.read(deviceLocationProvider);
    final access = await location.ensureAccess();
    if (!mounted) return;
    switch (access) {
      case LocationAccess.granted:
        await ref.read(providerPositionProvider.notifier).send();
      case LocationAccess.blocked:
        await location.openSettings();
      case LocationAccess.serviceOff:
        await location.openLocationSettings();
      case LocationAccess.denied:
    }
  }

  /// A tapped job alert opens the errand it rang for, once. A list that could
  /// not be read says so itself.
  void _openAlerted(String errandId, AsyncValue<List<JobRequest>> nearby) {
    if (!mounted || ref.read(alertedErrandProvider) != errandId) return;
    ref.read(alertedErrandProvider.notifier).done();
    if (nearby.hasError) return;
    final job = nearby.value?.where((j) => j.id == errandId).firstOrNull;
    if (job == null) {
      // Taken, as a rule. It can also be open, further away than the list
      // reaches, with this provider's own offer on it.
      showSToast(context, AppLocalizations.of(context).alertedErrandGone);
    } else {
      unawaited(showFeedRequestSheet(context, job));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).languageCode;
    final summary = ref.watch(providerHomeProvider);
    final noPosition = ref.watch(providerPositionProvider);
    final locationOff =
        noPosition == 'location_off' || noPosition == 'location_denied';
    final nearby = ref.watch(nearbyRequestsProvider);
    final alerted = ref.watch(alertedErrandProvider);
    if (alerted != null && !nearby.isLoading) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _openAlerted(alerted, nearby),
      );
    }
    final categories =
        ref.watch(categoriesProvider).value ?? const <ServiceCategory>[];

    String categoryLabelFor(String categoryId) {
      for (final ServiceCategory category in categories) {
        if (category.id == categoryId) return serviceName(l10n, category);
      }
      return l10n.catCustom;
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.providerHomeTitle),
        actions: <Widget>[
          TextButton(
            onPressed: () => unawaited(context.push(AppRoutes.providerOffers)),
            child: Text(l10n.myOffersTitle),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref
            ..invalidate(providerHomeProvider)
            ..invalidate(walletSummaryProvider)
            ..invalidate(earningsGoalProvider);
          await ref.read(providerHomeProvider.future);
        },
        child: ListView(
          padding: const EdgeInsets.all(SSpacing.lg),
          children: <Widget>[
            const ProviderDashboardHeader(),
            const SizedBox(height: SSpacing.lg),
            // Read again on every visit to the tab. One that fails on the way
            // must not take the online switch off the screen.
            summary.when(
              skipLoadingOnReload: true,
              skipError: true,
              loading: () => const Column(
                children: <Widget>[SSkeletonListTile(), SSkeletonListTile()],
              ),
              error: (Object error, _) => SErrorState(
                title: l10n.stateErrorGeneric,
                message: localizedError(l10n, error),
                retryLabel: l10n.actionRetry,
                onRetry: () => ref.invalidate(providerHomeProvider),
              ),
              data: (ProviderHomeSummary data) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (data.verificationStatus == VerificationStatus.pending ||
                      data.verificationStatus == VerificationStatus.inReview)
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.hourglass_top_outlined),
                        title: Text(l10n.providerVerificationPending),
                      ),
                    )
                  // Only somebody verified gets into provider mode, so this
                  // is an ID that ran out or a newer one refused.
                  else if (data.verificationStatus !=
                      VerificationStatus.verified)
                    Card(
                      child: ListTile(
                        leading: Icon(
                          Icons.error_outline,
                          color: theme.colorScheme.error,
                        ),
                        title: Text(l10n.providerVerificationLapsed),
                        subtitle: Text(l10n.providerVerificationLapsedBody),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => context.push(AppRoutes.providerKyc),
                      ),
                    ),
                  Card(
                    child: SwitchListTile(
                      title: Text(
                        data.online
                            ? l10n.providerOnlineNow
                            : l10n.providerOfflineNow,
                      ),
                      // Alerts still come (ADR-0059), by another place.
                      subtitle:
                          data.online ||
                              data.verificationStatus !=
                                  VerificationStatus.verified
                          ? null
                          : Text(l10n.feedOfflineNote),
                      secondary: Icon(
                        Icons.circle,
                        size: 14,
                        color: data.online
                            ? theme.colorScheme.primary
                            : theme.colorScheme.outline,
                      ),
                      value: data.online,
                      onChanged: _toggling
                          ? null
                          : (bool value) => unawaited(_setOnline(value)),
                    ),
                  ),
                  if (data.online && noPosition != null)
                    _Notice(
                      key: const ValueKey<String>('feed.noPosition'),
                      icon: Icons.location_off_outlined,
                      text: locationOff
                          ? l10n.feedLocationOff
                          : l10n.feedLocationUnknown,
                      action: locationOff ? l10n.mapTurnOnLocation : null,
                      onAction: _turnOnLocation,
                    ),
                  if (ref.watch(phoneNotificationsProvider).value == false)
                    _Notice(
                      key: const ValueKey<String>('feed.alertsOff'),
                      icon: Icons.notifications_off_outlined,
                      text: l10n.feedAlertsOff,
                      action: l10n.addressOpenSettings,
                      onAction: ref.read(deviceLocationProvider).openSettings,
                    ),
                  const SizedBox(height: SSpacing.sm),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(SSpacing.lg),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            l10n.providerTodayEarnings,
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: SSpacing.xs),
                          Text(
                            data.todayEarnings.format(locale: locale),
                            style: theme.textTheme.headlineMedium,
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (data.documentWarnings.isNotEmpty) ...<Widget>[
                    const SizedBox(height: SSpacing.lg),
                    Text(
                      l10n.feedDocWarnings,
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: SSpacing.sm),
                    for (final DocumentExpiryWarning warning
                        in data.documentWarnings)
                      Card(
                        child: ListTile(
                          leading: Icon(
                            Icons.warning_amber_outlined,
                            color: theme.colorScheme.error,
                          ),
                          title: Text(
                            l10n.providerDocExpiryWarning(
                              documentTypeLabel(l10n, warning.documentTypeKey),
                              warning.daysRemaining,
                            ),
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: SSpacing.lg),
            Text(
              l10n.providerNearbyRequests,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: SSpacing.sm),
            nearby.when(
              loading: () => const Column(
                children: <Widget>[SSkeletonListTile(), SSkeletonListTile()],
              ),
              error: (Object error, _) => SErrorState(
                title: l10n.stateErrorGeneric,
                message: localizedError(l10n, error),
                retryLabel: l10n.actionRetry,
                onRetry: () => ref.invalidate(nearbyRequestsProvider),
              ),
              data: (List<JobRequest> jobs) {
                if (jobs.isEmpty) {
                  return SEmptyState(
                    icon: Icons.explore_outlined,
                    title: l10n.feedNearbyEmpty,
                    message: _hearsOfErrands() ? l10n.feedAlertsOn : null,
                  );
                }
                return Column(
                  children: <Widget>[
                    for (final JobRequest job in jobs)
                      JobCard(
                        job: job,
                        categoryLabel: categoryLabelFor(job.categoryId),
                        onTap: () => showFeedRequestSheet(context, job),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// Something on this phone keeps jobs from the provider, and the way out.
class _Notice extends StatelessWidget {
  const _Notice({
    required this.icon,
    required this.text,
    required this.onAction,
    this.action,
    super.key,
  });

  final IconData icon;
  final String text;
  final String? action;
  final Future<void> Function() onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.lg),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(icon, color: theme.colorScheme.error),
            const SizedBox(width: SSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(text, style: theme.textTheme.bodyMedium),
                  if (action case final String action)
                    TextButton(
                      onPressed: () => unawaited(onAction()),
                      child: Text(action),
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
