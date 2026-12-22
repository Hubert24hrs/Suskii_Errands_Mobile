import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/labels.dart';
import '../../app/providers.dart';

bool _isOver(JobRequest job) => job.status.isFinished || job.status.isTerminal;

/// Whether the signed-in person has blocked [other], as far as is known: the
/// server refuses the messages whatever this says.
bool hasBlockedOther(WidgetRef ref, ErrandOtherSide? other) =>
    other != null &&
    other.canBlock &&
    (ref.watch(hasBlockedProvider(other.accountId)).value ?? false);

/// Who a block on [other] is on, in the order they are blocked and unblocked:
/// the worker who came, then the business that sent them. The pages go by the
/// business ([hasBlockedOther]), so one that stops half way still reads as
/// not done, and trying again does both.
Set<String> _blockedWith(ErrandOtherSide other) => <String>{
  other.personId,
  other.accountId,
};

void _readBlocksAgain(ProviderContainer container, ErrandOtherSide other) {
  for (final id in _blockedWith(other)) {
    container.invalidate(hasBlockedProvider(id));
  }
}

/// Whether the worker who came is blocked as well as their business, which
/// may have sent them after it was blocked. Not known yet counts as blocked,
/// so that the switch does not come and go while the sheet opens.
bool _nobodyLeftToBlock(WidgetRef ref, ErrandOtherSide other) =>
    hasBlockedOther(ref, other) &&
    switch (ref.watch(hasBlockedProvider(other.personId))) {
      AsyncValue<bool>(:final value?) => value,
      AsyncError<bool>() => false,
      _ => true,
    };

/// What the entry and its sheet are called.
String reportOrBlockLabel(AppLocalizations l10n, ErrandOtherSide other) =>
    other.canBlock ? l10n.reportOrBlock : l10n.reportCustomer;

/// The sheet behind "Report or block" on an errand (B15): what is wrong, more
/// words if wanted, and whether to block as well.
Future<void> showReportOrBlockSheet(
  BuildContext context, {
  required JobRequest job,
  required ErrandOtherSide other,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => _ReportOrBlockSheet(job: job, other: other),
);

class _ReportOrBlockSheet extends ConsumerStatefulWidget {
  const _ReportOrBlockSheet({required this.job, required this.other});

  final JobRequest job;
  final ErrandOtherSide other;

  @override
  ConsumerState<_ReportOrBlockSheet> createState() =>
      _ReportOrBlockSheetState();
}

class _ReportOrBlockSheetState extends ConsumerState<_ReportOrBlockSheet> {
  final TextEditingController _details = TextEditingController();
  final IntentKey _reportKey = IntentKey();
  UserReportReason? _reason;
  bool _block = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _details.dispose();
    super.dispose();
  }

  Future<void> _send({required bool block}) async {
    final reason = _reason;
    if (reason == null) return;
    // Kept apart from this sheet: pulled down while it sends, it must still
    // leave the pages behind it knowing about the block.
    final container = ProviderScope.containerOf(context, listen: false);
    final safety = ref.read(safetyRepositoryProvider);
    final l10n = AppLocalizations.of(context);
    final details = _details.text.trim();
    final other = widget.other;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // A retry after a failed block replays the report under its key.
      await safety.reportUser(
        userId: other.personId,
        requestId: widget.job.id,
        reason: reason,
        details: details.isEmpty ? null : details,
        idempotencyKey: _reportKey.of((reason, details)),
      );
      if (block) {
        for (final id in _blockedWith(other)) {
          await safety.blockUser(id, reason: reason);
        }
      }
      _reportKey.done();
      if (!mounted) return;
      showSToast(context, block ? l10n.reportSentBlocked : l10n.reportSent);
      Navigator.of(context).pop();
    } on Object catch (error) {
      if (mounted) setState(() => _error = localizedError(l10n, error));
    } finally {
      if (block) _readBlocksAgain(container, other);
      if (mounted) setState(() => _busy = false);
    }
  }

  void _edited() {
    if (_error != null) setState(() => _error = null);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final quiet = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final other = widget.other;
    final offersBlock = other.canBlock && !_nobodyLeftToBlock(ref, other);
    final block = offersBlock && _block;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.only(
          left: SSpacing.lg,
          right: SSpacing.lg,
          bottom: MediaQuery.viewInsetsOf(context).bottom + SSpacing.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              reportOrBlockLabel(l10n, other),
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: SSpacing.sm),
            Text(l10n.reportPrompt, style: theme.textTheme.labelLarge),
            RadioGroup<UserReportReason>(
              groupValue: _reason,
              onChanged: (UserReportReason? value) {
                _edited();
                setState(() => _reason = value);
              },
              child: Column(
                children: <Widget>[
                  for (final reason in UserReportReason.values)
                    RadioListTile<UserReportReason>(
                      key: ValueKey<String>('report.${reason.wire}'),
                      value: reason,
                      title: Text(userReportReasonLabel(l10n, reason)),
                      contentPadding: EdgeInsets.zero,
                    ),
                ],
              ),
            ),
            const SizedBox(height: SSpacing.sm),
            STextField(
              label: l10n.reportDetailsLabel,
              controller: _details,
              maxLines: 3,
              maxLength: 2000,
              onChanged: (_) => _edited(),
            ),
            if (offersBlock)
              SwitchListTile(
                key: const ValueKey<String>('report.block'),
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.reportBlockPerson),
                subtitle: Text(
                  other.accountId == other.personId
                      ? l10n.reportBlockEffect
                      : l10n.reportBlockEffectBusiness,
                ),
                value: _block,
                onChanged: (bool value) => setState(() => _block = value),
              ),
            const SizedBox(height: SSpacing.sm),
            Text(l10n.reportNote, style: quiet),
            if (!_isOver(widget.job)) ...<Widget>[
              const SizedBox(height: SSpacing.xs),
              Text(l10n.reportStillFinish, style: quiet),
            ],
            const SizedBox(height: SSpacing.lg),
            SInlineError(message: _error),
            SButton(
              label: l10n.reportSend,
              loading: _busy,
              onPressed: _reason == null || _busy
                  ? null
                  : () => _send(block: block),
            ),
          ],
        ),
      ),
    );
  }
}

/// Under an errand: the way to report or block the other person, and once
/// they are blocked, that they are and how to undo it.
class ReportOrBlockSection extends ConsumerWidget {
  const ReportOrBlockSection({
    required this.job,
    required this.other,
    super.key,
  });

  final JobRequest job;
  final ErrandOtherSide other;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SizedBox(height: SSpacing.lg),
        if (hasBlockedOther(ref, other)) BlockedNotice(job: job, other: other),
        Align(
          child: TextButton.icon(
            key: const ValueKey<String>('report.open'),
            icon: const Icon(Icons.flag_outlined),
            label: Text(reportOrBlockLabel(l10n, other)),
            onPressed: () =>
                showReportOrBlockSheet(context, job: job, other: other),
          ),
        ),
      ],
    );
  }
}

/// That the person blocked the other side, what they can still do, and the
/// way back. In the chat it stands where the message box was.
class BlockedNotice extends ConsumerStatefulWidget {
  const BlockedNotice({required this.job, required this.other, super.key});

  final JobRequest job;
  final ErrandOtherSide other;

  @override
  ConsumerState<BlockedNotice> createState() => _BlockedNoticeState();
}

class _BlockedNoticeState extends ConsumerState<BlockedNotice> {
  bool _busy = false;

  Future<void> _unblock() async {
    final container = ProviderScope.containerOf(context, listen: false);
    final safety = ref.read(safetyRepositoryProvider);
    final l10n = AppLocalizations.of(context);
    final other = widget.other;
    setState(() => _busy = true);
    try {
      for (final id in _blockedWith(other)) {
        await safety.unblockUser(id);
      }
      if (mounted) showSToast(context, l10n.blockedUndone);
    } on Object catch (error) {
      if (mounted) {
        showSToast(context, localizedError(l10n, error), isError: true);
      }
    } finally {
      _readBlocksAgain(container, other);
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Column(
      key: const ValueKey<String>('report.blocked'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          l10n.blockedByYou,
          style: theme.textTheme.bodyMedium,
          textAlign: TextAlign.center,
        ),
        if (!_isOver(widget.job))
          Text(
            l10n.reportStillFinish,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
        Align(
          child: TextButton(
            onPressed: _busy ? null : _unblock,
            child: Text(l10n.blockedUndo),
          ),
        ),
      ],
    );
  }
}
