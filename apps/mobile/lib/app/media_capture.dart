import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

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
/// identity documents, proofs and receipts.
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
  final file = await (picker ?? ImagePicker()).pickImage(
    source: source,
    maxWidth: maxDimension,
    maxHeight: maxDimension,
    imageQuality: 80,
    // iOS: no photo-library permission just to read the picture's metadata.
    requestFullMetadata: false,
  );
  if (file == null) return null;
  final List<int> bytes;
  try {
    bytes = await file.readAsBytes();
  } finally {
    await discardPickedFile(file.path);
  }
  final name = file.name.toLowerCase();
  final contentType = name.endsWith('.png')
      ? 'image/png'
      : name.endsWith('.webp')
      ? 'image/webp'
      : 'image/jpeg';
  return CapturedMedia(bytes: bytes, contentType: contentType);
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
