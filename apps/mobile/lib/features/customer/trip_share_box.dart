import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/providers.dart';

/// When the server makes a link to follow an errand (`create_trip_share`):
/// paid, and still running.
const Set<JobStatus> tripShareStates = <JobStatus>{
  JobStatus.paidHeld,
  JobStatus.assigned,
  JobStatus.enRoute,
  JobStatus.arrived,
  JobStatus.inProgress,
};

/// Share live trip: a link that anybody who has it can follow on the website,
/// without an account, until the errand ends. So it says who can see what, and
/// it can be stopped.
class TripShareBox extends ConsumerStatefulWidget {
  const TripShareBox({required this.jobId, required this.canShare, super.key});

  final String jobId;

  /// Whether a new link can be made (see [tripShareStates]). One made before
  /// stays either way, so that it can be stopped.
  final bool canShare;

  @override
  ConsumerState<TripShareBox> createState() => _TripShareBoxState();
}

class _TripShareBoxState extends ConsumerState<TripShareBox> {
  bool _busy = false;
  String? _key;
  TripShare? _share;
  String? _note;
  bool _failed = false;

  Future<void> _run(Future<String?> Function(AppLocalizations) action) async {
    final l10n = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _note = null;
      _failed = false;
    });
    String? note;
    var failed = false;
    try {
      note = await action(l10n);
    } on Object catch (error) {
      note = localizedError(l10n, error);
      failed = true;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _note = note;
      _failed = failed;
    });
  }

  Future<void> _create() => _run((AppLocalizations l10n) async {
    final share = await ref
        .read(safetyRepositoryProvider)
        .createTripShareLink(
          widget.jobId,
          idempotencyKey: _key ??= newIdempotencyKey(),
        );
    _key = null;
    _share = share;
    return _copied(l10n, share);
  });

  /// The link is there whether or not it could be copied: a phone that refuses
  /// the clipboard still shows it, and says nothing about copying.
  Future<String?> _copied(AppLocalizations l10n, TripShare share) async {
    try {
      await Clipboard.setData(ClipboardData(text: share.url));
      return l10n.tripShareCopied;
    } on Object {
      return null;
    }
  }

  Future<void> _stop(TripShare share) => _run((AppLocalizations l10n) async {
    await ref.read(safetyRepositoryProvider).stopTripShare(share.id);
    _share = null;
    return l10n.tripShareStopped;
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final share = _share;
    final note = _note;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (share == null) ...<Widget>[
          if (widget.canShare) ...<Widget>[
            SButton(
              label: l10n.trackingShareTrip,
              variant: SButtonVariant.secondary,
              icon: Icons.share_outlined,
              loading: _busy,
              onPressed: _busy ? null : _create,
            ),
            const SizedBox(height: SSpacing.xs),
            Text(l10n.tripShareHint, style: theme.textTheme.bodySmall),
          ],
        ] else ...<Widget>[
          SelectableText(share.url, style: theme.textTheme.bodyMedium),
          const SizedBox(height: SSpacing.xs),
          Text(
            l10n.tripShareWorksUntil(
              MaterialLocalizations.of(context).formatTimeOfDay(
                TimeOfDay.fromDateTime(share.expiresAt.toLocal()),
              ),
            ),
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: SSpacing.sm),
          Wrap(
            spacing: SSpacing.sm,
            runSpacing: SSpacing.sm,
            children: <Widget>[
              SButton(
                label: l10n.tripShareCopy,
                variant: SButtonVariant.secondary,
                icon: Icons.copy_outlined,
                expand: false,
                onPressed: _busy
                    ? null
                    : () => _run((AppLocalizations l) => _copied(l, share)),
              ),
              SButton(
                label: l10n.tripShareStop,
                variant: SButtonVariant.ghost,
                expand: false,
                loading: _busy,
                onPressed: _busy ? null : () => _stop(share),
              ),
            ],
          ),
        ],
        if (note != null) ...<Widget>[
          const SizedBox(height: SSpacing.xs),
          Semantics(
            liveRegion: true,
            child: Text(
              note,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: _failed ? theme.colorScheme.error : null,
              ),
            ),
          ),
        ],
      ],
    );
  }
}
