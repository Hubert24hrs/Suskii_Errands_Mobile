import 'dart:async';
import 'dart:math' show max;

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/feature_switches.dart';
import '../../app/labels.dart';
import '../../app/providers.dart';
import '../../app/trip_map.dart';
import 'sos_sheet.dart';
import 'trip_share_box.dart';

/// Live provider tracking for an active job (M4): the errand on a map, where
/// the provider was last seen, and how long ago that was.
class TrackingPage extends ConsumerWidget {
  const TrackingPage({required this.jobId, super.key});

  final String jobId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final job = ref.watch(requestDetailProvider(jobId));
    final me = ref.watch(sessionUserIdProvider);
    final location = ref.watch(providerLocationProvider(jobId));
    // The share button follows the server's switch (feature_switches.dart).
    final shareOn = ref.watch(bootstrapProvider).value?.tripShareOn ?? false;
    final canShare = tripShareStates.contains(job.value?.status);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.trackingTitle),
        actions: <Widget>[
          if (job.value == null || mayRaiseSos(job.value!, me))
            IconButton(
              icon: Icon(
                Icons.sos_outlined,
                color: Theme.of(context).colorScheme.error,
              ),
              tooltip: l10n.sosButton,
              onPressed: () =>
                  showSosSheet(context, jobId, canShareTrip: canShare),
            ),
        ],
      ),
      body: SafeArea(
        child: job.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (Object error, _) => SErrorState(
            title: l10n.stateErrorGeneric,
            message: localizedError(l10n, error),
            retryLabel: l10n.actionRetry,
            onRetry: () => ref.invalidate(requestDetailProvider(jobId)),
          ),
          data: (JobRequest request) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(SSpacing.lg),
                  child: TripMap(
                    pickup: request.pickup.point,
                    destination: request.destination?.point,
                    provider: _onTheMove.contains(request.status)
                        ? location.value?.point
                        : null,
                  ),
                ),
              ),
              ConstrainedBox(
                // The map keeps half of the page, whatever the text size.
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height / 2,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: SSpacing.lg),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Text(
                        _headline(l10n, request.status),
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: SSpacing.xs),
                      _PositionLine(
                        status: request.status,
                        seenAt: location.value?.at,
                      ),
                      if (location.hasError) ...<Widget>[
                        const SizedBox(height: SSpacing.xs),
                        Text(
                          localizedError(l10n, location.error!),
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: Theme.of(context).colorScheme.error,
                              ),
                        ),
                      ],
                      if (shareOn) ...<Widget>[
                        const SizedBox(height: SSpacing.lg),
                        TripShareBox(jobId: jobId, canShare: canShare),
                      ],
                      const SizedBox(height: SSpacing.lg),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// When the server gives the provider's position to the people on the job.
  static const Set<JobStatus> _onTheMove = <JobStatus>{
    JobStatus.enRoute,
    JobStatus.arrived,
    JobStatus.inProgress,
  };

  String _headline(AppLocalizations l10n, JobStatus status) => switch (status) {
    JobStatus.enRoute => l10n.trackingEnRoute,
    JobStatus.arrived => l10n.trackingArrived,
    JobStatus.inProgress => l10n.trackingInProgress,
    _ => customerJobStatusLabel(l10n, status),
  };
}

/// What the map can say about the provider now. The age grows by itself, also
/// while nothing arrives.
class _PositionLine extends StatefulWidget {
  const _PositionLine({required this.status, required this.seenAt});

  final JobStatus status;
  final DateTime? seenAt;

  @override
  State<_PositionLine> createState() => _PositionLineState();
}

class _PositionLineState extends State<_PositionLine> {
  /// From here on the position says little about where they are now.
  static const int _oldAfterMinutes = 5;

  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 15), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final style = Theme.of(context).textTheme.bodySmall;
    final seenAt = widget.seenAt;
    if (!TrackingPage._onTheMove.contains(widget.status)) {
      return Text(switch (widget.status) {
        JobStatus.completedByProvider ||
        JobStatus.confirmed ||
        JobStatus.settlementPending ||
        JobStatus.settled ||
        JobStatus.closed => l10n.trackingDone,
        // The work may have ended halfway.
        JobStatus.disputed ||
        JobStatus.cancelled ||
        JobStatus.expired ||
        JobStatus.refunded => l10n.trackingStopped,
        _ => l10n.trackingNotYet,
      }, style: style);
    }
    if (seenAt == null) return Text(l10n.trackingWaiting, style: style);
    final minutes = max(0, clock.now().difference(seenAt).inMinutes);
    return Text(
      <String>[
        l10n.trackingSeen(minutes),
        if (minutes >= _oldAfterMinutes) l10n.trackingOld,
      ].join(' '),
      style: style,
    );
  }
}
