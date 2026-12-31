import 'package:flutter/material.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

/// Said where a face would be checked, while nobody does that for Suskii
/// (`identityVerificationAdapterProvider`).
class FaceCheckUnavailable extends StatelessWidget {
  const FaceCheckUnavailable({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SEmptyState(
      icon: Icons.no_photography_outlined,
      title: l10n.faceCheckUnavailableTitle,
      message: l10n.faceCheckUnavailableBody,
    );
  }
}
