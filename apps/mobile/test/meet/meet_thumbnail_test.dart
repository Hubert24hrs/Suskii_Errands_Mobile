import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_mobile/app/media_capture.dart';
import 'package:suskii_mobile/features/meet/common/meet_media.dart';

// meet-media-worker's THUMB_SIDE: both sides must be within 160–480 px.
const int _min = 160;
const int _max = 480;

Future<CapturedMedia> _png(int width, int height) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = const ui.Color(0xFFFF4D2E),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return CapturedMedia(
    bytes: data!.buffer.asUint8List(),
    contentType: 'image/png',
  );
}

void main() {
  for (final (w, h) in [(608, 1080), (1080, 608), (1080, 1440), (320, 1120)]) {
    testWidgets('a ${w}x$h photo makes a thumbnail the worker accepts', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final thumb = await meetThumbnail(await _png(w, h));
        final codec = await ui.instantiateImageCodec(
          Uint8List.fromList(thumb.bytes),
        );
        final image = (await codec.getNextFrame()).image;
        expect(image.width, inInclusiveRange(_min, _max));
        expect(image.height, inInclusiveRange(_min, _max));
        expect(thumb.contentType, 'image/png');
        image.dispose();
        codec.dispose();
      });
    });
  }

  test('the crop is the centred 4:5 region', () {
    void expectRect(ui.Rect r, List<double> ltwh) {
      expect(r.left, closeTo(ltwh[0], 0.01));
      expect(r.top, closeTo(ltwh[1], 0.01));
      expect(r.width, closeTo(ltwh[2], 0.01));
      expect(r.height, closeTo(ltwh[3], 0.01));
    }

    expectRect(meetThumbnailCrop(608, 1080), [0, 160, 608, 760]);
    expectRect(meetThumbnailCrop(1080, 608), [296.8, 0, 486.4, 608]);
  });

  testWidgets('an undecodable picture is an error, not an upload', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await expectLater(
        meetThumbnail(
          const CapturedMedia(bytes: [1, 2, 3], contentType: 'image/jpeg'),
        ),
        throwsA(isA<AppError>()),
      );
    });
  });
}
