import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_domain/suskii_domain.dart';

import '../../../app/media_capture.dart';
import '../../../app/providers.dart';

/// A picked photo uploaded to `meet-inbox/<uid>/`, as the 1080 px image and
/// its 320 px thumbnail. Keep the paths: a retry of the submit reuses them.
class MeetInboxPhoto {
  const MeetInboxPhoto({required this.path, required this.thumbPath});

  final String path;
  final String thumbPath;
}

/// Makes the 320 px thumbnail. Replaceable in tests, where decoding a real
/// image is work that fake time does not advance.
typedef MeetThumbnailer = Future<CapturedMedia> Function(
  CapturedMedia original,
);

final meetThumbnailerProvider = Provider<MeetThumbnailer>((ref) => _thumbnail);

Future<CapturedMedia> _thumbnail(CapturedMedia original) async {
  try {
    final codec = await ui.instantiateImageCodec(
      Uint8List.fromList(original.bytes),
      targetWidth: 320,
    );
    final frame = await codec.getNextFrame();
    final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
    frame.image.dispose();
    codec.dispose();
    if (data == null) return original;
    return CapturedMedia(
      bytes: data.buffer.asUint8List(),
      contentType: 'image/png',
    );
  } on Object {
    // The worker re-renders every thumbnail anyway; the original will do.
    return original;
  }
}

/// Picks one photo through the system picker or camera (no camera or media
/// permission of our own, design §8.5) and uploads it with its thumbnail.
/// Null when the person backs out.
Future<MeetInboxPhoto?> pickMeetPhoto(
  BuildContext context,
  WidgetRef ref,
) async {
  final picked = await captureImage(context, maxDimension: 1080);
  if (picked == null) return null;
  final thumb = await ref.read(meetThumbnailerProvider)(picked);
  final upload = ref.read(mediaUploadRepositoryProvider);
  final path = await upload.upload(
    bucket: UploadBucket.meetInbox,
    bytes: picked.bytes,
    contentType: picked.contentType,
  );
  final thumbPath = await upload.upload(
    bucket: UploadBucket.meetInbox,
    bytes: thumb.bytes,
    contentType: thumb.contentType,
  );
  return MeetInboxPhoto(path: path, thumbPath: thumbPath);
}
