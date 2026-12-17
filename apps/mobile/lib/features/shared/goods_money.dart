import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/providers.dart';

/// Statuses in which the goods money is worth showing: from the work
/// starting, when the provider is buying, to the end of the job.
const Set<JobStatus> goodsMoneyStates = <JobStatus>{
  JobStatus.inProgress,
  JobStatus.completedByProvider,
  JobStatus.confirmed,
  JobStatus.settlementPending,
  JobStatus.settled,
  JobStatus.closed,
  JobStatus.disputed,
};

/// A server time as a person reads it: the date and the time of day.
String goodsDateTime(BuildContext context, DateTime at) {
  final material = MaterialLocalizations.of(context);
  final local = at.toLocal();
  return '${material.formatMediumDate(local)}, '
      '${material.formatTimeOfDay(TimeOfDay.fromDateTime(local))}';
}

/// When the server approves a receipt nobody has: a rule until the job is
/// marked complete, then a date counted from the later of completion and
/// filing, then "within the hour" once that date has passed and the hourly
/// sweep is due.
String goodsAutoApproveNote(
  BuildContext context,
  WidgetRef ref,
  ItemFloat goods,
) {
  final l10n = AppLocalizations.of(context);
  final hours = ref.watch(bootstrapProvider).value?.floatAutoApproveHours ?? 24;
  final from = goods.autoApproveFrom;
  if (from == null) return l10n.goodsAutoApproveAfterCompletion(hours);
  final due = from.add(Duration(hours: hours));
  if (!due.isAfter(ref.watch(serverClockProvider).now())) {
    return l10n.goodsAutoApproveSoon;
  }
  return l10n.goodsAutoApproveOn(goodsDateTime(context, due));
}

/// What happened to a top-up, in a line, for the states that need no
/// action.
String? goodsTopUpOutcome(AppLocalizations l10n, FloatTopUp topUp) =>
    switch (topUp.status) {
      FloatTopUpStatus.paid => l10n.goodsTopUpPaid(topUp.amount.format()),
      FloatTopUpStatus.declined => l10n.goodsTopUpDeclined,
      FloatTopUpStatus.expired => l10n.goodsTopUpExpired,
      FloatTopUpStatus.cancelled => l10n.goodsTopUpCancelled,
      FloatTopUpStatus.refunded => l10n.goodsTopUpRefunded,
      FloatTopUpStatus.requested || FloatTopUpStatus.approved => null,
    };

/// One label and value on a line, as the job pages lay out their facts.
class GoodsRow extends StatelessWidget {
  const GoodsRow({required this.label, required this.value, super.key});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: SSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(child: Text(label, style: theme.textTheme.bodySmall)),
          const SizedBox(width: SSpacing.sm),
          Text(value, style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }
}

/// The receipt photo, read through the authenticated `receipts` endpoint,
/// with a tap to see it full screen. Nothing here can be saved or shared.
class GoodsReceiptPhoto extends ConsumerWidget {
  const GoodsReceiptPhoto({required this.path, super.key});

  final String path;

  static const double _size = 96;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final bytes = ref.watch(floatReceiptPhotoProvider(path));
    final loaded = bytes.value;
    final placeholder = ColoredBox(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Icon(
        bytes.hasError
            ? Icons.broken_image_outlined
            : Icons.receipt_long_outlined,
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
    final Widget picture = loaded == null
        ? placeholder
        : Image.memory(
            loaded,
            // Decoded at tile size: a camera photo at full size is tens of MB.
            cacheWidth: (_size * MediaQuery.devicePixelRatioOf(context))
                .round(),
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => placeholder,
          );
    return Semantics(
      button: loaded != null,
      label: l10n.goodsReceiptPhotoOpen,
      excludeSemantics: true,
      child: InkWell(
        key: const Key('goods-receipt-photo'),
        borderRadius: BorderRadius.circular(SRadius.sm),
        onTap: loaded == null ? null : () => _showFullScreen(context, loaded),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(SRadius.sm),
          child: SizedBox.square(dimension: _size, child: picture),
        ),
      ),
    );
  }

  Future<void> _showFullScreen(BuildContext context, Uint8List bytes) {
    return showDialog<void>(
      context: context,
      builder: (BuildContext context) => Dialog.fullscreen(
        backgroundColor: Colors.black,
        child: SafeArea(
          child: Stack(
            children: <Widget>[
              Positioned.fill(
                child: InteractiveViewer(
                  maxScale: 5,
                  child: Center(
                    child: Image.memory(bytes, fit: BoxFit.contain),
                  ),
                ),
              ),
              Positioned(
                top: SSpacing.sm,
                left: SSpacing.sm,
                child: IconButton.filled(
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black54,
                    foregroundColor: Colors.white,
                  ),
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
