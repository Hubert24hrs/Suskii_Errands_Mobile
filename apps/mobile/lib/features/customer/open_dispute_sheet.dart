import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/error_l10n.dart';
import '../../app/labels.dart';
import '../../app/providers.dart';
import '../../app/router.dart';

const List<String> _reasonKeys = <String>[
  'disputeReasonNotDelivered',
  'disputeReasonDamaged',
  'disputeReasonLate',
  'disputeReasonOther',
];

/// Open-dispute sheet (M5), shown from the job detail page while the job is
/// in a disputable state. Opening freezes the payout server-side, and the
/// person goes straight on to the dispute page, which is where evidence is
/// added.
Future<void> showOpenDisputeSheet(BuildContext context, String jobId) async {
  final disputeId = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (BuildContext context) => OpenDisputeSheet(jobId: jobId),
  );
  if (disputeId == null || !context.mounted) return;
  await context.push(AppRoutes.disputeDetailPath(disputeId));
}

class OpenDisputeSheet extends ConsumerStatefulWidget {
  const OpenDisputeSheet({required this.jobId, super.key});

  final String jobId;

  @override
  ConsumerState<OpenDisputeSheet> createState() => _OpenDisputeSheetState();
}

class _OpenDisputeSheetState extends ConsumerState<OpenDisputeSheet> {
  String _reasonKey = _reasonKeys.first;
  final TextEditingController _details = TextEditingController();
  bool _busy = false;
  String? _error;

  /// One key per dispute (M3.14).
  final IntentKey _disputeKey = IntentKey();

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final details = _details.text.trim();
      final dispute = await ref
          .read(disputeRepositoryProvider)
          .openDispute(
            jobId: widget.jobId,
            reasonKey: _reasonKey,
            idempotencyKey: _disputeKey.of((_reasonKey, details)),
            details: details.isEmpty ? null : details,
          );
      _disputeKey.done();
      ref
        ..invalidate(myDisputesProvider)
        ..invalidate(disputeForJobProvider(widget.jobId));
      if (mounted) {
        final l10n = AppLocalizations.of(context);
        showSToast(context, l10n.disputeOpenedToast);
        Navigator.of(context).pop(dispute.id);
      }
    } on Object catch (error) {
      if (mounted) {
        setState(
          () => _error = localizedError(AppLocalizations.of(context), error),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _edited([Object? _]) {
    if (_error != null) setState(() => _error = null);
  }

  @override
  void dispose() {
    _details.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.only(
          left: SSpacing.lg,
          right: SSpacing.lg,
          bottom: MediaQuery.of(context).viewInsets.bottom + SSpacing.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(l10n.disputeOpenCta, style: theme.textTheme.titleLarge),
            const SizedBox(height: SSpacing.sm),
            Text(l10n.disputeReasonLabel, style: theme.textTheme.labelLarge),
            RadioGroup<String>(
              groupValue: _reasonKey,
              onChanged: (String? value) {
                if (value == null) return;
                _edited();
                setState(() => _reasonKey = value);
              },
              child: Column(
                children: <Widget>[
                  for (final key in _reasonKeys)
                    RadioListTile<String>(
                      value: key,
                      title: Text(disputeReasonLabel(l10n, key)),
                      contentPadding: EdgeInsets.zero,
                    ),
                ],
              ),
            ),
            STextField(
              label: l10n.disputeDetailsHint,
              controller: _details,
              maxLines: 3,
              onChanged: _edited,
            ),
            const SizedBox(height: SSpacing.xs),
            Text(
              l10n.disputeEvidenceHint,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: SSpacing.lg),
            SInlineError(message: _error),
            SButton(
              label: l10n.disputeSubmitCta,
              variant: SButtonVariant.danger,
              loading: _busy,
              onPressed: _busy ? null : _submit,
            ),
          ],
        ),
      ),
    );
  }
}
