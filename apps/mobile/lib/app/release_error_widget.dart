import 'package:flutter/material.dart' show Icons;
import 'package:flutter/widgets.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

/// What a release build shows in place of a part of a screen that failed to
/// build: one plain sentence, never the error. The details go to crash
/// reporting, which scrubs them first.
///
/// Built from plain widgets with its own text direction and colours: the
/// failure may sit above the app's theme and localisations, and an error
/// screen that itself throws would never stop.
class ReleaseErrorWidget extends StatelessWidget {
  const ReleaseErrorWidget({super.key});

  /// When no localisations are reachable from where the failure is.
  static const String fallback = 'Something went wrong. Please try again.';

  @override
  Widget build(BuildContext context) {
    final l10n = Localizations.of<AppLocalizations>(context, AppLocalizations);
    return Directionality(
      textDirection: Directionality.maybeOf(context) ?? TextDirection.ltr,
      child: ColoredBox(
        color: const Color(0xFFEEEEEE),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const Icon(
                  Icons.error_outline,
                  size: 32,
                  color: Color(0xFF616161),
                ),
                const SizedBox(height: 8),
                Text(
                  l10n?.errUnknown ?? fallback,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Color(0xFF424242),
                    fontSize: 14,
                    decoration: TextDecoration.none,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
