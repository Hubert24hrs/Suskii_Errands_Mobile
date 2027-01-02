import 'package:flutter/material.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

/// "Verified" beside a provider's name: Suskii has approved this person's ID.
/// It is shown where the server says so and nowhere else; a provider who is
/// not verified gets no mark and no word about it.
class VerifiedBadge extends StatelessWidget {
  const VerifiedBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SVerifiedBadge(
      label: l10n.verifiedBadge,
      meaning: l10n.verifiedBadgeMeaning,
    );
  }
}
