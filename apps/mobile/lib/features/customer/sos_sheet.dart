import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/device_location.dart';
import '../../app/dialler.dart';
import '../../app/error_l10n.dart';
import '../../app/feature_switches.dart';
import '../../app/labels.dart';
import '../../app/providers.dart';

/// SOS is there from the agreed price on, for both sides of the errand. The
/// server takes one from anybody on the job whatever its state, so it does
/// not wait for the payment the way writing and calling do, and it stays when
/// a dispute is opened, which may be while the two are together.
const Set<JobStatus> sosStates = <JobStatus>{
  JobStatus.agreed,
  JobStatus.paymentPending,
  JobStatus.paidHeld,
  JobStatus.assigned,
  JobStatus.enRoute,
  JobStatus.arrived,
  JobStatus.inProgress,
  JobStatus.completedByProvider,
  JobStatus.disputed,
};

/// Whether [userId] may send an SOS about [job]. A colleague sees an errand
/// of their business without being on it, and the server takes an alert about
/// an errand only from somebody who is. While the app cannot say who is
/// looking, the button is there.
bool mayRaiseSos(JobRequest job, String? userId) =>
    userId == null || userId.isEmpty || job.hasOnIt(userId);

/// SOS bottom sheet (M4): confirm, then `raise_sos`. The server records the
/// incident and puts it on Suskii's safety console. Nothing is sent to a
/// partner or to a trusted contact, and the other person on the errand learns
/// nothing about it (20261220170000). A position goes with it only when the
/// app already has location permission. The copy must say no more than that.
///
/// The country pack's emergency numbers, each of which opens the dialler, and
/// the Send button stay on the sheet whether the alert's status is loading,
/// cannot be read or is known. A failed send is reported on the sheet itself,
/// because a toast would be drawn under it. Everything except the action
/// scrolls, so the largest text sizes lose neither. The live-trip share
/// action shows only while the server's switch is on (feature_switches.dart)
/// and the errand is one it makes a link for ([canShareTrip]).
///
/// The sheet can be closed while an alert is on its way. One that then fails
/// opens it again to say so, over whatever page is there by then.
Future<void> showSosSheet(
  BuildContext context,
  String jobId, {
  required bool canShareTrip,
}) {
  final root = Navigator.of(context, rootNavigator: true);
  Future<void> open(BuildContext over, {required bool failed}) =>
      showModalBottomSheet<void>(
        context: over,
        useRootNavigator: failed,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => SosSheet(
          jobId: jobId,
          canShareTrip: canShareTrip,
          sendFailed: failed,
          onFailedUnseen: () {
            if (root.mounted) unawaited(open(root.context, failed: true));
          },
        ),
      );
  return open(context, failed: false);
}

class SosSheet extends ConsumerStatefulWidget {
  const SosSheet({
    required this.jobId,
    required this.canShareTrip,
    this.sendFailed = false,
    this.onFailedUnseen,
    super.key,
  });

  final String jobId;
  final bool canShareTrip;

  /// Opened again for an alert that failed after the sheet was closed.
  final bool sendFailed;

  /// An alert failed, and the sheet it was sent from is no longer there.
  final VoidCallback? onFailedUnseen;

  @override
  ConsumerState<SosSheet> createState() => _SosSheetState();
}

class _SosSheetState extends ConsumerState<SosSheet> {
  /// The longest a send waits for a position before going without one.
  static const Duration _locationBudget = Duration(seconds: 5);

  /// A connection that accepts and never answers still ends in the failure
  /// message. The bootstrap's deadline.
  static const Duration _sendDeadline = Duration(seconds: 20);

  bool _busy = false;

  /// One key per SOS intent (M3.14), and the position read for it: a retry
  /// after a failure is the same intent and sends the same position.
  String? _sosKey;
  GeoPoint? _sosPoint;
  String? _shareKey;

  /// The alert a send returned, shown until the stream has caught up with it.
  SosAlert? _sent;
  bool _sendFailed = false;

  /// The number the phone could not open its dialler for.
  String? _dialFailed;

  /// How sharing the trip went: what to say, and whether it is a failure.
  String? _shareNote;
  bool _shareFailed = false;

  @override
  void initState() {
    super.initState();
    // Unless the alert had arrived after all, and the status says so.
    _sendFailed =
        widget.sendFailed &&
        ref.read(activeSosProvider(widget.jobId)).value == null;
  }

  Future<void> _trigger() async {
    // Read before the first await: the send goes on if the sheet is closed
    // while it is under way.
    final safety = ref.read(safetyRepositoryProvider);
    final location = ref.read(deviceLocationProvider);
    final jobId = widget.jobId;
    final failedUnseen = widget.onFailedUnseen;
    setState(() {
      _busy = true;
      _sendFailed = false;
    });
    try {
      var alert = await _send(safety, location, jobId);
      // A key kept after an attempt that reached the server late replays
      // that alert, which staff may have closed since: then this press is a
      // new intent, sent once more under a new key.
      if (alert.status != SosStatus.active) {
        _forgetIntent();
        alert = await _send(safety, location, jobId);
      }
      // The next press is a new intent. Replaying this key would return this
      // alert even after staff have closed it, and open nothing.
      _forgetIntent();
      if (!mounted) return;
      final streamed = ref.read(activeSosProvider(jobId)).value;
      setState(() {
        _sent = alert.status == SosStatus.active && streamed?.id != alert.id
            ? alert
            : null;
      });
    } on Object {
      if (!mounted) {
        failedUnseen?.call();
        return;
      }
      if (ref.read(activeSosProvider(jobId)).value != null) {
        // The status shows this person's alert open, which is what the
        // press asked for, whether this attempt reached the server late or
        // an earlier one did: nothing failed.
        _forgetIntent();
      } else {
        // The key is kept: if this attempt reached the server after all, the
        // retry returns that alert rather than opening a second.
        setState(() => _sendFailed = true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Sends this intent, minting its key and reading its position the first
  /// time. Works on its own copies, so a status update that ends the intent
  /// while this is under way cannot pull them out from under it.
  Future<SosAlert> _send(
    SafetyRepository safety,
    DeviceLocation location,
    String jobId,
  ) async {
    if (_sosKey == null) {
      final point = await location.positionForAlert().timeout(
        _locationBudget,
        onTimeout: () => null,
      );
      _sosKey = newIdempotencyKey();
      _sosPoint = point;
    }
    final key = _sosKey!;
    final point = _sosPoint;
    return safety
        .triggerSos(jobId: jobId, idempotencyKey: key, location: point)
        .timeout(_sendDeadline);
  }

  void _forgetIntent() {
    _sosKey = null;
    _sosPoint = null;
  }

  Future<void> _dial(String number) async {
    final opened = await ref.read(diallerProvider)(number);
    if (mounted) setState(() => _dialFailed = opened ? null : number);
  }

  Future<void> _shareTrip() => _run(() async {
    _shareKey ??= newIdempotencyKey();
    final share = await ref
        .read(safetyRepositoryProvider)
        .createTripShareLink(widget.jobId, idempotencyKey: _shareKey!);
    // Same rule as the tracking page: the share succeeded even if the clipboard refused.
    var copied = true;
    try {
      await Clipboard.setData(ClipboardData(text: share.url));
    } on Object {
      copied = false;
    }
    if (mounted) {
      setState(
        () => _shareNote = copied
            ? AppLocalizations.of(context).sosTripShared
            : share.url,
      );
    }
  });

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _shareNote = null;
      _shareFailed = false;
    });
    try {
      await action();
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _shareNote = localizedError(AppLocalizations.of(context), error);
          _shareFailed = true;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// The country's emergency numbers, or nothing where the pack lists none.
  List<Widget> _emergencyNumbers(
    AppLocalizations l10n,
    ThemeData theme,
    List<EmergencyNumber> numbers,
  ) {
    if (numbers.isEmpty) return const <Widget>[];
    return <Widget>[
      const SizedBox(height: SSpacing.lg),
      Text(l10n.sosEmergencyNumbers, style: theme.textTheme.titleSmall),
      Text(l10n.sosTapToCall, style: theme.textTheme.bodySmall),
      for (final number in numbers)
        ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.phone_in_talk_outlined),
          title: Text(emergencyNumberLabel(l10n, number.labelKey)),
          trailing: Text(number.number, style: theme.textTheme.titleMedium),
          onTap: () => unawaited(_dial(number.number)),
        ),
    ];
  }

  List<Widget> _confirm(
    AppLocalizations l10n,
    ThemeData theme,
    List<EmergencyNumber> numbers,
  ) => <Widget>[
    Text(l10n.sosTitle, style: theme.textTheme.titleLarge),
    const SizedBox(height: SSpacing.md),
    Text(l10n.sosCallFirst, style: theme.textTheme.titleMedium),
    ..._emergencyNumbers(l10n, theme, numbers),
    const SizedBox(height: SSpacing.lg),
    Text(l10n.sosConfirmBody, style: theme.textTheme.bodyMedium),
  ];

  List<Widget> _active(
    AppLocalizations l10n,
    ThemeData theme,
    List<EmergencyNumber> numbers,
    SosAlert active,
  ) => <Widget>[
    Row(
      children: <Widget>[
        Icon(Icons.sos, color: theme.colorScheme.error),
        const SizedBox(width: SSpacing.sm),
        Flexible(
          child: Text(l10n.sosActiveTitle, style: theme.textTheme.titleLarge),
        ),
      ],
    ),
    const SizedBox(height: SSpacing.md),
    Text(l10n.sosActiveBody, style: theme.textTheme.bodyMedium),
    ..._emergencyNumbers(l10n, theme, numbers),
    const SizedBox(height: SSpacing.lg),
    // What the desk sees: the point stored with the alert, if any.
    Text(
      active.location == null ? l10n.sosLocationNotSent : l10n.sosLocationSent,
      key: const ValueKey<String>('sos.location'),
      style: theme.textTheme.bodyMedium,
    ),
    const SizedBox(height: SSpacing.sm),
    Text(l10n.sosContactsYourself, style: theme.textTheme.bodyMedium),
    const SizedBox(height: SSpacing.sm),
    Text(l10n.sosSendAgainHint, style: theme.textTheme.bodySmall),
  ];

  Widget _notice(ThemeData theme, String key, String text) => Padding(
    padding: const EdgeInsets.only(top: SSpacing.md),
    child: Semantics(
      liveRegion: true,
      child: Text(
        text,
        key: ValueKey<String>(key),
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.error,
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    ref.listen<AsyncValue<SosAlert?>>(activeSosProvider(widget.jobId), (
      _,
      next,
    ) {
      if (next is! AsyncData<SosAlert?>) return;
      setState(() {
        // Once the stream answers again it is the truth: a null then means
        // the alert was closed.
        _sent = null;
        // An open alert is what any press still pending asked for, even one
        // reported as failed that reached the server late: it is done, and
        // the next press is a new intent.
        if (next.value != null) {
          _sendFailed = false;
          _forgetIntent();
        }
      });
    });
    // Null while the status loads, when it cannot be read, and when no alert
    // is open. Send is offered in every state: raise_sos joins this person's
    // open alert rather than opening a second, and opens a new one if staff
    // have closed the last, which a status not yet refreshed can hide.
    final active = ref.watch(activeSosProvider(widget.jobId)).value ?? _sent;
    final boot = ref.watch(bootstrapProvider).value;
    final numbers =
        boot?.countryPack.emergencyNumbers ?? const <EmergencyNumber>[];
    final shareOn = widget.canShareTrip && (boot?.tripShareOn ?? false);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: SSpacing.lg,
          right: SSpacing.lg,
          bottom: MediaQuery.of(context).viewInsets.bottom + SSpacing.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: active == null
                      ? _confirm(l10n, theme, numbers)
                      : _active(l10n, theme, numbers, active),
                ),
              ),
            ),
            if (_dialFailed != null)
              _notice(theme, 'sos.dialFailed', l10n.dialFailed(_dialFailed!)),
            if (_sendFailed)
              _notice(theme, 'sos.sendFailed', l10n.sosSendFailed),
            const SizedBox(height: SSpacing.lg),
            SButton(
              key: const ValueKey<String>('sos.send'),
              label: l10n.sosSend,
              variant: SButtonVariant.danger,
              icon: Icons.sos_outlined,
              loading: _busy,
              onPressed: _busy ? null : _trigger,
            ),
            if (active != null && shareOn) ...<Widget>[
              const SizedBox(height: SSpacing.md),
              if (_shareFailed)
                SInlineError(message: _shareNote)
              else if (_shareNote != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: SSpacing.md),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(_shareNote!, style: theme.textTheme.bodyMedium),
                  ),
                ),
              SButton(
                label: l10n.sosShareTrip,
                variant: SButtonVariant.secondary,
                icon: Icons.share_outlined,
                loading: _busy,
                onPressed: _busy ? null : _shareTrip,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
