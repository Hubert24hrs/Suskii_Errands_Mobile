import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:url_launcher/url_launcher.dart';

/// `tel:` for [number], keeping only what a dialler can use: digits after an
/// optional leading `+`. Null when that leaves nothing to dial.
Uri? diallerUri(String number) {
  final cleaned = number.replaceAll(RegExp(r'[\s().-]'), '');
  if (!RegExp(r'^\+?[0-9]+$').hasMatch(cleaned)) return null;
  return Uri(scheme: 'tel', path: cleaned);
}

/// Opens the phone's dialler with [number] filled in. The person still
/// presses call, so no permission is needed. False when nothing opened, for
/// example on a tablet with no phone app.
///
/// `launchUrl` alone needs no `<queries>` entry on Android; `canLaunchUrl`
/// would, and is not used.
Future<bool> openDialler(String number) async {
  final uri = diallerUri(number);
  if (uri == null) return false;
  try {
    return await launchUrl(uri);
  } on Object {
    return false;
  }
}

/// [openDialler], replaced in tests.
final diallerProvider = Provider<Future<bool> Function(String number)>(
  (ref) => openDialler,
);

/// Opens the dialler for [number] and says so in a toast when the phone
/// cannot. Not for a modal sheet, where the toast is drawn under it.
Future<void> dialWithToast(
  BuildContext context,
  WidgetRef ref,
  String number,
) async {
  final opened = await ref.read(diallerProvider)(number);
  if (!opened && context.mounted) {
    showSToast(
      context,
      AppLocalizations.of(context).dialFailed(number),
      isError: true,
    );
  }
}
