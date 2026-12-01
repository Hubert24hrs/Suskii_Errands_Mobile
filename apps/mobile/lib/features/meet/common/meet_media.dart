import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

import '../../../app/media_capture.dart';
import '../../../app/providers.dart';

/// A picked photo uploaded to `meet-inbox/<uid>/`, as the 1080 px image and
/// its 320 x 400 thumbnail. Keep the paths: a retry of the submit reuses them.
class MeetInboxPhoto {
  const MeetInboxPhoto({required this.path, required this.thumbPath});

  final String path;
  final String thumbPath;
}

/// Makes the thumbnail. Replaceable in tests, where decoding a real image is
/// work that fake time does not advance.
typedef MeetThumbnailer = Future<CapturedMedia> Function(
  CapturedMedia original,
);

final meetThumbnailerProvider = Provider<MeetThumbnailer>(
  (ref) => meetThumbnail,
);

/// The thumbnail's size. meet-media-worker validates a thumbnail rather than
/// re-rendering it, and refuses one whose either side is outside 160–480 px
/// (`THUMB_SIDE`), so the picture is centre-cropped to a fixed 4:5 instead of
/// scaled by width: a 9:16 photo scaled to 320 wide is 569 tall.
const int meetThumbWidth = 320;
const int meetThumbHeight = 400;

/// The centred 4:5 region of a [width] x [height] image.
ui.Rect meetThumbnailCrop(int width, int height) {
  const aspect = meetThumbWidth / meetThumbHeight;
  if (width / height > aspect) {
    final w = height * aspect;
    return ui.Rect.fromLTWH((width - w) / 2, 0, w, height.toDouble());
  }
  final h = width / aspect;
  return ui.Rect.fromLTWH(0, (height - h) / 2, width.toDouble(), h);
}

/// Crops and scales [original] to [meetThumbWidth] x [meetThumbHeight] PNG.
/// Throws [AppError] when the picture cannot be decoded: uploading the
/// original as its own thumbnail would only be refused by the worker.
Future<CapturedMedia> meetThumbnail(CapturedMedia original) async {
  final ui.Image image;
  try {
    final codec = await ui.instantiateImageCodec(
      Uint8List.fromList(original.bytes),
    );
    image = (await codec.getNextFrame()).image;
    codec.dispose();
  } on Object {
    throw const AppError(ErrorCodes.invalidArgument);
  }
  try {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImageRect(
      image,
      meetThumbnailCrop(image.width, image.height),
      const ui.Rect.fromLTWH(0, 0, meetThumbWidth + 0.0, meetThumbHeight + 0.0),
      ui.Paint()..filterQuality = ui.FilterQuality.medium,
    );
    final picture = recorder.endRecording();
    final thumb = await picture.toImage(meetThumbWidth, meetThumbHeight);
    picture.dispose();
    final data = await thumb.toByteData(format: ui.ImageByteFormat.png);
    thumb.dispose();
    if (data == null) throw const AppError(ErrorCodes.invalidArgument);
    return CapturedMedia(
      bytes: data.buffer.asUint8List(),
      contentType: 'image/png',
    );
  } finally {
    image.dispose();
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
