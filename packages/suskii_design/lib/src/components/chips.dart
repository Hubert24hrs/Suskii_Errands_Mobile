import 'package:flutter/material.dart';
import 'package:suskii_domain/suskii_domain.dart';

import '../tokens/colors.dart';
import '../tokens/radius.dart';
import '../tokens/spacing.dart';

/// Colored chip for a [JobStatus]. Colors come from the theme's semantic
/// palette; the label text is supplied by the caller (localized).
class SStatusChip extends StatelessWidget {
  const SStatusChip({required this.status, required this.label, super.key});

  final JobStatus status;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (bg, fg) = switch (status) {
      JobStatus.draft ||
      JobStatus.published ||
      JobStatus.offersReceived ||
      JobStatus.negotiating => (
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
      ),
      JobStatus.agreed ||
      JobStatus.paymentPending ||
      JobStatus.paidHeld ||
      JobStatus.assigned => (
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
      ),
      JobStatus.enRoute || JobStatus.arrived || JobStatus.inProgress => (
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
      ),
      JobStatus.completedByProvider ||
      JobStatus.confirmed ||
      JobStatus.settlementPending ||
      JobStatus.settled ||
      JobStatus.closed => (
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
      ),
      JobStatus.disputed => (scheme.errorContainer, scheme.onErrorContainer),
      JobStatus.cancelled || JobStatus.expired || JobStatus.refunded => (
        scheme.surfaceContainerHighest,
        scheme.onSurfaceVariant,
      ),
    };
    return _ChipBase(label: label, background: bg, foreground: fg);
  }
}

/// Trust level badge: NEW / VERIFIED / TRUSTED / ELITE.
class STrustLevelChip extends StatelessWidget {
  const STrustLevelChip({required this.level, required this.label, super.key});

  final TrustLevel level;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (bg, fg, icon) = switch (level) {
      TrustLevel.new_ => (
        scheme.surfaceContainerHighest,
        scheme.onSurfaceVariant,
        Icons.person_outline,
      ),
      TrustLevel.verified => (
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
        Icons.verified_outlined,
      ),
      TrustLevel.trusted => (
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
        Icons.shield_outlined,
      ),
      TrustLevel.elite => (
        scheme.tertiaryContainer,
        scheme.onTertiaryContainer,
        Icons.workspace_premium_outlined,
      ),
    };
    return _ChipBase(label: label, background: bg, foreground: fg, icon: icon);
  }
}

/// The mark of a provider whose ID Suskii has approved: a shield with a check
/// mark and the word, in green. Meet's round blue tick says something else, so
/// this never looks like it.
class SVerifiedBadge extends StatelessWidget {
  const SVerifiedBadge({required this.label, required this.meaning, super.key});

  /// The word beside the shield.
  final String label;

  /// What it means in one sentence: shown on a tap, and read by a screen
  /// reader in place of the word.
  final String meaning;

  @override
  Widget build(BuildContext context) {
    final color = context.sColors.success;
    return Tooltip(
      message: meaning,
      triggerMode: TooltipTriggerMode.tap,
      showDuration: const Duration(seconds: 4),
      excludeFromSemantics: true,
      child: Semantics(
        container: true,
        label: meaning,
        excludeSemantics: true,
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: SSpacing.sm,
            vertical: SSpacing.xxs + 1,
          ),
          // On a page without a card the wallpaper would show through the
          // word.
          decoration: BoxDecoration(
            color: context.sColors.surfaceRaised,
            border: Border.all(color: color),
            borderRadius: SRadius.borderPill,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.verified_user, size: 14, color: color),
              const SizedBox(width: SSpacing.xs),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall
                      ?.copyWith(color: color),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChipBase extends StatelessWidget {
  const _ChipBase({
    required this.label,
    required this.background,
    required this.foreground,
    this.icon,
  });

  final String label;
  final Color background;
  final Color foreground;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: SSpacing.md,
        vertical: SSpacing.xs + 1,
      ),
      decoration: BoxDecoration(
        color: background,
        borderRadius: SRadius.borderPill,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null)
            Icon(icon, size: 14, color: foreground)
          else
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: foreground,
                shape: BoxShape.circle,
              ),
            ),
          const SizedBox(width: SSpacing.xs + 2),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall
                  ?.copyWith(color: foreground),
            ),
          ),
        ],
      ),
    );
  }
}
