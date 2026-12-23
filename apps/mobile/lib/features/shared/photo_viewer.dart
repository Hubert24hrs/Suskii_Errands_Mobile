import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

/// One photo full screen, pinch to zoom, with [caption] under it when there
/// is one.
Future<void> showPhotoViewer(
  BuildContext context,
  Uint8List bytes, {
  String? caption,
}) {
  return showDialog<void>(
    context: context,
    // Black up to the edge; the photo and the button keep clear of it.
    useSafeArea: false,
    builder: (BuildContext context) {
      final l10n = AppLocalizations.of(context);
      final theme = Theme.of(context);
      return AnnotatedRegion<SystemUiOverlayStyle>(
        value: SAppTheme.statusBar(Brightness.dark),
        child: Dialog.fullscreen(
          backgroundColor: Colors.black,
          child: SafeArea(
            child: Stack(
              children: <Widget>[
                Positioned.fill(
                  child: InteractiveViewer(
                    maxScale: 5,
                    child: Center(
                      child: Image.memory(
                        bytes,
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) => Text(
                          l10n.detailProofPhotoUnavailable,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: Colors.white,
                          ),
                        ),
                      ),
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
                    tooltip: MaterialLocalizations.of(context)
                        .closeButtonTooltip,
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ),
                if (caption != null)
                  Positioned(
                    left: SSpacing.md,
                    right: SSpacing.md,
                    bottom: SSpacing.md,
                    child: Text(
                      caption,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: Colors.white,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
