import 'package:flutter/material.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import '../../app/labels.dart';

/// Compact job/request card shared by the customer home, requests history,
/// and provider feed surfaces. All money values arrive pre-computed from the
/// server — this widget only formats them for display.
class JobCard extends StatelessWidget {
  const JobCard({
    required this.job,
    required this.categoryLabel,
    super.key,
    this.onTap,
    this.customerView = false,
  });

  final JobRequest job;

  /// Already-localized category label (resolved by the caller, which owns
  /// the category list).
  final String categoryLabel;
  final VoidCallback? onTap;

  /// The customer's own requests: a confirmed job reads as completed.
  final bool customerView;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final locale = Localizations.localeOf(context).languageCode;
    final price = job.agreedPrice ?? job.preferredPrice;
    // A card in the provider's feed carries no names of places.
    final where = job.pickup.label.isNotEmpty
        ? job.pickup.label
        : job.destination != null
        ? l10n.feedIncludesDropOff
        : null;

    return SPressable(
      enabled: onTap != null,
      child: Card(
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(SSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        categoryLabel,
                        style: theme.textTheme.titleMedium,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: SSpacing.sm),
                    SStatusChip(
                      status: job.status,
                      label: customerView
                          ? customerJobStatusLabel(l10n, job.status)
                          : jobStatusLabel(l10n, job.status),
                    ),
                  ],
                ),
                const SizedBox(height: SSpacing.sm),
                Text(
                  job.description,
                  style: theme.textTheme.bodyMedium,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: SSpacing.sm),
                if (job.scheduledAt != null) ...<Widget>[
                  Row(
                    children: <Widget>[
                      Icon(
                        Icons.schedule_rounded,
                        size: 16,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: SSpacing.xs),
                      Expanded(
                        child: Text(
                          l10n.jobScheduledFor(
                            localDateTime(context, job.scheduledAt!),
                          ),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: SSpacing.xs),
                ],
                Row(
                  children: <Widget>[
                    if (where != null) ...<Widget>[
                      Icon(
                        Icons.place_outlined,
                        size: 16,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: SSpacing.xs),
                    ],
                    Expanded(
                      child: Text(
                        where ?? '',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (price != null) ...<Widget>[
                      const SizedBox(width: SSpacing.md),
                      Text(
                        price.format(locale: locale),
                        style: theme.textTheme.titleLarge,
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
