import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

import 'image_metadata.dart';

/// A captured file, ready to upload.
class CapturedMedia {
  const CapturedMedia({required this.bytes, required this.contentType});

  final List<int> bytes;
  final String contentType;
}

/// Asks camera or library, then returns the picked image resized and
/// re-encoded (≤2048px, JPEG quality 80) so an upload stays small on slow
/// networks. Null when the user backs out. The camera and photo-library
/// permissions are requested by the platform at this moment, with the usage
/// strings in Info.plist — never before (spec: just-in-time permissions).
///
/// Nothing picked stays on the device: the picker's copies are deleted from
/// the app's cache once read (see [discardPickedFile]), because these are
/// identity documents, proofs and receipts. Android may close the app while
/// the camera is open, and the picture then comes back to nobody: that one
/// goes at the next start, or before the next picture (see
/// [discardLostPictures]).
///
/// Nothing about where or when it was taken leaves the device either: the
/// picker copies the original's EXIF, GPS included, into the file it hands
/// back, so the bytes are stripped of every metadata block before they are
/// returned (see [_withoutMetadata]). A picture that cannot be stripped with
/// certainty (an unknown format, an animation, a damaged file) is refused
/// with a message and the result is null, as if the user had backed out. So it
/// is when the camera or the library does not open.
Future<CapturedMedia?> captureImage(
  BuildContext context, {
  ImagePicker? picker,
  double maxDimension = 2048,
  bool cameraOnly = false,
}) async {
  final l10n = AppLocalizations.of(context);
  final source = cameraOnly
      ? ImageSource.camera
      : await showModalBottomSheet<ImageSource>(
          context: context,
          showDragHandle: true,
          builder: (sheetContext) => SafeArea(
            child: Padding(
              padding: const EdgeInsets.only(bottom: SSpacing.lg),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  ListTile(
                    leading: const Icon(Icons.photo_camera_outlined),
                    title: Text(l10n.captureFromCamera),
                    onTap: () =>
                        Navigator.of(sheetContext).pop(ImageSource.camera),
                  ),
                  ListTile(
                    leading: const Icon(Icons.photo_library_outlined),
                    title: Text(l10n.captureFromLibrary),
                    onTap: () =>
                        Navigator.of(sheetContext).pop(ImageSource.gallery),
                  ),
                ],
              ),
            ),
          ),
        );
  if (source == null) return null;
  final camera = picker ?? ImagePicker();
  await discardLostPictures(picker: camera);
  final XFile? file;
  try {
    file = await camera.pickImage(
      source: source,
      maxWidth: maxDimension,
      maxHeight: maxDimension,
      imageQuality: 80,
      // iOS: no photo-library permission just to read the picture's metadata.
      requestFullMetadata: false,
    );
  } on Object catch (error) {
    if (!_askedTwice(error) && context.mounted) {
      await _say(context, l10n, switch (source) {
        ImageSource.gallery => l10n.captureLibraryFailed,
        ImageSource.camera when cameraOnly => l10n.captureCameraOnlyFailed,
        ImageSource.camera => l10n.captureCameraFailed,
      });
    }
    return null;
  }
  if (file == null) return null;
  final List<int> picked;
  try {
    picked = await file.readAsBytes();
  } finally {
    await discardPickedFile(file.path);
  }
  final stripped = _withoutMetadata(picked);
  if (stripped == null) {
    if (context.mounted) await _say(context, l10n, l10n.captureUnusable);
    return null;
  }
  // The type the bytes say, not the file name: the picker's scaled copy keeps
  // the original's name whatever it re-encoded it as.
  return CapturedMedia(
    bytes: stripped.bytes,
    contentType: stripped.contentType,
  );
}

/// A second tap while the camera or the library opens is no failure: the other
/// of the two requests still brings its picture. Android refuses the second
/// one, and an iPhone ends the first.
bool _askedTwice(Object error) =>
    error is PlatformException &&
    (error.code == 'already_active' || error.code == 'multiple_request');

/// [bytes] with every metadata block removed (see [stripImageMetadata]), or
/// null when that cannot be done with certainty. The original, location and
/// all, is never the fallback.
StrippedImage? _withoutMetadata(List<int> bytes) {
  try {
    final stripped = stripImageMetadata(bytes);
    return remainingImageMetadata(stripped.bytes).isEmpty ? stripped : null;
  } on Object {
    return null;
  }
}

/// A dialog rather than a snackbar: the picker is opened from bottom sheets
/// too, and a snackbar would show under them.
Future<void> _say(BuildContext context, AppLocalizations l10n, String text) =>
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        content: Text(text),
        actions: <Widget>[
          TextButton(
            key: const ValueKey<String>('capture.unusable.ok'),
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(l10n.captureUnusableOk),
          ),
        ],
      ),
    );

/// Deletes the picture that was taken while Android had closed the app. The
/// page that asked for it is gone by then. The plugin knows such a file only
/// until the next one is asked for, and writes it down a moment after the app
/// is back, so this runs at every start and again before each picture.
Future<void> discardLostPictures({ImagePicker? picker}) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  try {
    final lost = await (picker ?? ImagePicker()).retrieveLostData();
    for (final file in lost.files ?? const <XFile>[]) {
      await discardPickedFile(file.path);
    }
  } on Object {
    // Nothing that may keep the app from starting or the camera from opening.
  }
}

final RegExp _uuidName = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  caseSensitive: false,
);

/// Deletes what the image picker left in the app's cache for the file at
/// [path]: the file itself and, on Android, the full-size original it was
/// scaled from, which the plugin keeps beside it (`<cache>/<name>` from the
/// camera, `<cache>/<uuid>/<name>` from the library) with its location
/// data. Only those names are touched, only next to [path]. Best effort: a
/// file that cannot be deleted stays for the system to clear with the rest
/// of the cache.
@visibleForTesting
Future<void> discardPickedFile(String path) async {
  if (kIsWeb || path.isEmpty) return;
  try {
    final picked = File(path);
    final directory = picked.parent;
    final name = picked.uri.pathSegments.last;
    await _deleteQuietly(picked);
    if (!name.startsWith('scaled_')) return;
    final original = name.substring('scaled_'.length);
    if (original.isEmpty) return;
    await _deleteQuietly(File('${directory.path}/$original'));
    await for (final entry in directory.list(followLinks: false)) {
      if (entry is! Directory) continue;
      final folder = entry.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (!_uuidName.hasMatch(folder)) continue;
      final copy = File('${entry.path}/$original');
      if (!copy.existsSync()) continue;
      await _deleteQuietly(copy);
      if (entry.listSync().isEmpty) await entry.delete();
    }
  } on Object {
    // The cache is the system's to clear; a failure here must not lose the
    // picture the person just took.
  }
}

Future<void> _deleteQuietly(File file) async {
  try {
    if (file.existsSync()) await file.delete();
  } on FileSystemException {
    // See discardPickedFile.
  }
}
