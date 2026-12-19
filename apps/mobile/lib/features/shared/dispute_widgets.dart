import 'package:flutter/material.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/labels.dart';

bool disputeIsActive(Dispute dispute) =>
    dispute.status == DisputeStatus.open ||
    dispute.status == DisputeStatus.inReview;

/// A deadline in the reader's own time, with the hour: a question can leave a
/// side 24 hours, and the server's timestamps are UTC.
String disputeDeadline(BuildContext context, DateTime at) {
  final dates = MaterialLocalizations.of(context);
  final local = at.toLocal();
  return '${dates.formatMediumDate(local)}, '
      '${dates.formatTimeOfDay(TimeOfDay.fromDateTime(local))}';
}

/// Who opened [dispute], as the person reading it would say it. Support opens
/// a review of a paid job that stopped moving, and neither side did that.
String disputeOpenedByLabel(AppLocalizations l10n, Dispute dispute) =>
    dispute.openedByStaff
    ? l10n.disputeOpenedByStaff
    : dispute.openedByMe
    ? l10n.disputeOpenedByYou
    : l10n.disputeOpenedByOther;

/// The one money line a side reads for a decided dispute: what came back to
/// the customer, service charge included, or what the provider received.
/// Null when the server could not state it (a bank chargeback, or a decision
/// older than these figures): no amount is better than a wrong one, and the
/// job price refund is never shown in its place, because that is what made
/// the list say ₦2,500 when ₦2,750 came back.
String? disputeMoneyLine(
  AppLocalizations l10n,
  Dispute dispute,
  String locale,
) {
  final outcome = dispute.outcome;
  if (outcome == null) return null;
  if (dispute.myRole == DisputeRole.provider) {
    final received = outcome.providerReceived;
    if (received == null) return null;
    if (received.minorUnits < 0) {
      // A full refund where this side bears the payment fee; the page says
      // what the fee is.
      return '${l10n.disputeYouReceived}: '
          '${Money(0, received.currencyCode).format(locale: locale)}';
    }
    return received.minorUnits == 0
        ? l10n.disputeYouReceivedNothing
        : '${l10n.disputeYouReceived}: ${received.format(locale: locale)}';
  }
  final back = outcome.customerReturned;
  if (back == null) return null;
  return back.minorUnits == 0
      ? l10n.disputeNothingReturned
      : '${l10n.disputeReturnedToYou}: ${back.format(locale: locale)}';
}

/// A dispute in a list or on a job page: reason, status, the response date
/// while it is open and the decision once it is made. The whole card opens
/// the dispute page, and reads as one button to a screen reader.
class DisputeSummaryCard extends StatelessWidget {
  const DisputeSummaryCard({
    super.key,
    required this.dispute,
    required this.onOpen,
    this.title,
  });

  final Dispute dispute;
  final VoidCallback onOpen;

  /// A heading above the reason, where the card needs one (the job pages).
  final String? title;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).languageCode;
    final dates = MaterialLocalizations.of(context);
    final outcome = dispute.outcome;
    final money = disputeMoneyLine(l10n, dispute, locale);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: MergeSemantics(
        child: Semantics(
          button: true,
          child: InkWell(
            key: Key('dispute-card-${dispute.id}'),
            onTap: onOpen,
            child: Padding(
              padding: const EdgeInsets.all(SSpacing.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (title != null) ...<Widget>[
                    Text(title!, style: theme.textTheme.titleSmall),
                    const SizedBox(height: SSpacing.xs),
                  ],
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          disputeReasonLabel(l10n, dispute.reasonKey),
                          style: theme.textTheme.titleMedium,
                        ),
                      ),
                      const SizedBox(width: SSpacing.sm),
                      Chip(
                        label: Text(disputeStatusLabel(l10n, dispute.status)),
                      ),
                    ],
                  ),
                  Text(
                    '${l10n.disputeOpenedOn(dates.formatShortDate(dispute.createdAt.toLocal()))}'
                    ' · '
                    '${disputeOpenedByLabel(l10n, dispute)}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  if (disputeIsActive(dispute) &&
                      dispute.slaDeadline != null) ...<Widget>[
                    const SizedBox(height: SSpacing.xs),
                    Text(
                      l10n.disputeSlaLabel(
                        dates.formatShortDate(dispute.slaDeadline!.toLocal()),
                      ),
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                  if (outcome != null) ...<Widget>[
                    const SizedBox(height: SSpacing.sm),
                    Text(
                      disputeOutcomeLabel(l10n, outcome.resolutionKey),
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  if (money != null) ...<Widget>[
                    const SizedBox(height: SSpacing.xs),
                    Text(
                      money,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ],
                  const SizedBox(height: SSpacing.sm),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          l10n.disputeViewCta,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.chevron_right,
                        color: theme.colorScheme.primary,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The decision, as the side reading it is owed it: what was decided in
/// plain words, why (the officer's words, or a stock sentence when there
/// are none), who was found at fault, and the money in that side's terms.
class DisputeOutcomeCard extends StatelessWidget {
  const DisputeOutcomeCard({super.key, required this.dispute});

  final Dispute dispute;

  @override
  Widget build(BuildContext context) {
    final outcome = dispute.outcome;
    if (outcome == null) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).languageCode;
    final fault = outcome.fault;
    return Card(
      key: const Key('dispute-outcome'),
      child: Padding(
        padding: const EdgeInsets.all(SSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              l10n.disputeOutcomeTitle,
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: SSpacing.xs),
            Text(
              disputeOutcomeLabel(l10n, outcome.resolutionKey),
              style: theme.textTheme.titleLarge,
            ),
            if (outcome.resolvedAt != null)
              Text(
                MaterialLocalizations.of(context)
                    .formatMediumDate(outcome.resolvedAt!.toLocal()),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            const SizedBox(height: SSpacing.sm),
            Text(
              outcome.partyReason ??
                  disputeStockReason(l10n, outcome.resolutionKey),
              style: theme.textTheme.bodyMedium,
            ),
            if (fault != null) ...<Widget>[
              const SizedBox(height: SSpacing.sm),
              Text(
                disputeFaultLabel(l10n, fault),
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            ...dispute.myRole == DisputeRole.provider
                ? _providerAmounts(l10n, theme, outcome, locale)
                : _customerAmounts(l10n, theme, outcome, locale),
          ],
        ),
      ),
    );
  }

  List<Widget> _customerAmounts(
    AppLocalizations l10n,
    ThemeData theme,
    DisputeOutcome outcome,
    String locale,
  ) {
    final back = outcome.customerReturned;
    if (back == null) return const <Widget>[];
    if (back.minorUnits == 0) {
      return <Widget>[
        const SizedBox(height: SSpacing.md),
        Text(l10n.disputeNothingReturned, style: theme.textTheme.bodyMedium),
      ];
    }
    final charge = outcome.serviceChargeReturned;
    return <Widget>[
      const SizedBox(height: SSpacing.md),
      _amountRow(theme, l10n.disputeReturnedToYou, back, locale),
      if (charge != null)
        Padding(
          padding: const EdgeInsets.only(top: SSpacing.xs),
          child: Text(
            charge.minorUnits > 0
                ? l10n.disputeServiceChargeIncluded(
                    charge.format(locale: locale),
                  )
                : l10n.disputeServiceChargeKept,
            style: theme.textTheme.bodySmall,
          ),
        ),
    ];
  }

  List<Widget> _providerAmounts(
    AppLocalizations l10n,
    ThemeData theme,
    DisputeOutcome outcome,
    String locale,
  ) {
    final received = outcome.providerReceived;
    final refund = outcome.refundOnJob;
    return <Widget>[
      if (received != null) ...<Widget>[
        const SizedBox(height: SSpacing.md),
        if (received.minorUnits == 0)
          Text(
            l10n.disputeYouReceivedNothing,
            style: theme.textTheme.bodyMedium,
          )
        else if (received.minorUnits < 0) ...<Widget>[
          // A full refund where this side bears the payment fee: nothing came
          // in, and the fee still comes out of earnings.
          _amountRow(
            theme,
            l10n.disputeYouReceived,
            Money(0, received.currencyCode),
            locale,
          ),
          Padding(
            padding: const EdgeInsets.only(top: SSpacing.xs),
            child: Text(
              l10n.disputePaymentFeeFromEarnings(
                Money(
                  -received.minorUnits,
                  received.currencyCode,
                ).format(locale: locale),
              ),
              key: const Key('dispute-outcome-fee'),
              style: theme.textTheme.bodySmall,
            ),
          ),
        ] else
          _amountRow(theme, l10n.disputeYouReceived, received, locale),
      ],
      if (refund != null && refund.minorUnits > 0)
        Padding(
          padding: const EdgeInsets.only(top: SSpacing.xs),
          child: Text(
            '${l10n.disputeRefundedToCustomer}: ${refund.format(locale: locale)}',
            style: theme.textTheme.bodySmall,
          ),
        ),
    ];
  }

  Widget _amountRow(
    ThemeData theme,
    String label,
    Money amount,
    String locale,
  ) => Row(
    children: <Widget>[
      Expanded(child: Text(label, style: theme.textTheme.bodyLarge)),
      Text(
        amount.format(locale: locale),
        key: const Key('dispute-outcome-amount'),
        style: theme.textTheme.titleMedium?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w700,
        ),
      ),
    ],
  );
}
