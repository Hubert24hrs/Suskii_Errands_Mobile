import 'package:flutter/material.dart';

import '../tokens/spacing.dart';
import 'motion.dart';

/// Design-system toast. Neutral by default, error styling when flagged; an
/// error also gives a warning haptic, so a refusal is felt as well as read.
void showSToast(BuildContext context, String message, {bool isError = false}) {
  final scheme = Theme.of(context).colorScheme;
  if (isError) SHaptics.warning();
  final foreground = isError
      ? scheme.onErrorContainer
      : scheme.onInverseSurface;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Row(
          children: <Widget>[
            Icon(
              isError
                  ? Icons.error_outline_rounded
                  : Icons.check_circle_rounded,
              size: 20,
              color: foreground,
            ),
            const SizedBox(width: SSpacing.md),
            Expanded(
              child: Text(
                message,
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: foreground),
              ),
            ),
          ],
        ),
        backgroundColor: isError
            ? scheme.errorContainer
            : scheme.inverseSurface,
      ),
    );
}

/// Something that happened elsewhere while the person is on this page, with
/// the way there when there is one. It goes away by itself.
void showSNotice(
  BuildContext context,
  String message, {
  String? actionLabel,
  VoidCallback? onAction,
}) {
  final scheme = Theme.of(context).colorScheme;
  SHaptics.light();
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 8),
        // Flutter keeps one with a button until it is closed by hand.
        persist: false,
        content: Row(
          children: <Widget>[
            Icon(
              Icons.notifications_rounded,
              size: 20,
              color: scheme.onInverseSurface,
            ),
            const SizedBox(width: SSpacing.md),
            Expanded(child: Text(message)),
          ],
        ),
        action: actionLabel == null || onAction == null
            ? null
            : SnackBarAction(label: actionLabel, onPressed: onAction),
      ),
    );
}

/// A failure said on the sheet or form it belongs to, directly above the
/// button that was pressed. A toast belongs to the page, and Flutter draws
/// the page's toasts underneath an open sheet, where a refusal looks like a
/// dead button (B9). Takes no room while [message] is null.
class SInlineError extends StatefulWidget {
  const SInlineError({required this.message, super.key});

  final String? message;

  @override
  State<SInlineError> createState() => _SInlineErrorState();
}

class _SInlineErrorState extends State<SInlineError> {
  // Felt as well as read, as an error toast is.
  @override
  void initState() {
    super.initState();
    if (widget.message != null) SHaptics.warning();
  }

  @override
  void didUpdateWidget(SInlineError oldWidget) {
    super.didUpdateWidget(oldWidget);
    final message = widget.message;
    if (message != null && message != oldWidget.message) SHaptics.warning();
  }

  @override
  Widget build(BuildContext context) {
    final message = widget.message;
    if (message == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final color = theme.colorScheme.error;
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.only(bottom: SSpacing.md),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(Icons.error_outline_rounded, size: 20, color: color),
            const SizedBox(width: SSpacing.sm),
            Expanded(
              child: Text(
                message,
                style: theme.textTheme.bodyMedium?.copyWith(color: color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Confirmation dialog. Returns true when the user confirms.
/// [note] goes under [message]: something that is there for some people only.
Future<bool> showSConfirmDialog({
  required BuildContext context,
  required String title,
  required String message,
  required String confirmLabel,
  required String cancelLabel,
  bool destructive = false,
  Widget? note,
}) async {
  final scheme = Theme.of(context).colorScheme;
  final result = await showDialog<bool>(
    context: context,
    builder: (BuildContext context) => AlertDialog(
      icon: destructive
          ? Icon(Icons.warning_amber_rounded, color: scheme.error, size: 32)
          : null,
      title: Text(title),
      scrollable: note != null,
      content: note == null
          ? Text(message)
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[Text(message), note],
            ),
      actionsPadding: const EdgeInsets.fromLTRB(
        SSpacing.lg,
        0,
        SSpacing.lg,
        SSpacing.lg,
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(cancelLabel),
        ),
        FilledButton(
          style: destructive
              ? FilledButton.styleFrom(
                  backgroundColor: scheme.error,
                  foregroundColor: scheme.onError,
                )
              : null,
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return result ?? false;
}
