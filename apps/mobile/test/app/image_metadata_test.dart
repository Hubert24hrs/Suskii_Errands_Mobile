import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_mobile/app/image_metadata.dart';

import '../fixtures/media/media_fixtures.dart';

/// Every string a phone's metadata put in the fixtures and in the JPEGs
/// built here; none may survive. "Exif" is checked separately, because a
/// JPEG keeps its orientation in a minimal block that starts with it.
const List<String> _leaks = <String>[
  'GPS',
  'http://ns.adobe.com',
  'xpacket',
  'PhoneMaker',
  'PhoneModel',
  '2026:11:20',
  'Admiralty',
  'Bode Thomas',
  '6.5244',
  'tEXt',
  'zTXt',
  'iTXt',
  'eXIf',
  'tIME',
  'EXIF',
  'XMP ',
  'ASCII',
];

void _expectNoLeaks(List<int> bytes) {
  for (final leak in _leaks) {
    expect(hasText(bytes, leak), isFalse, reason: '"$leak" survived');
  }
}

ImageMetadataFailure _refusal(List<int> bytes) {
  try {
    stripImageMetadata(bytes);
  } on ImageMetadataException catch (error) {
    return error.reason;
  }
  fail('stripped what it should have refused');
}

/// A PNG chunk. The stripper does not check CRCs (neither does the
/// server's), so these carry none worth the name.
List<int> _chunk(String type, List<int> data) => <int>[
  ...(ByteData(4)..setUint32(0, data.length)).buffer.asUint8List(),
  ...ascii(type),
  ...data,
  0, 0, 0, 0, //
];

/// The whole chunk of [type] in [png], length to CRC.
List<int> _pngChunk(List<int> png, String type) {
  final at = indexOfBytes(png, ascii(type)) - 4;
  final length = ByteData.sublistView(Uint8List.fromList(png)).getUint32(at);
  return png.sublist(at, at + 12 + length);
}

void main() {
  test('the fixtures really do carry metadata', () {
    expect(remainingImageMetadata(fixtureImage('gps_exif.jpg')), <String>[
      'jpeg:e1',
      'jpeg:e1',
      'jpeg:fe',
    ]);
    expect(remainingImageMetadata(fixtureImage('text_chunks.png')), <String>[
      'png:tEXt',
      'png:iTXt',
      'png:zTXt',
      'png:eXIf',
      'png:tIME',
    ]);
    expect(remainingImageMetadata(fixtureImage('xmp_exif.webp')), <String>[
      'webp:VP8X-flags',
      'webp:EXIF',
      'webp:XMP',
    ]);
    expect(
      remainingImageMetadata(fixtureImage('plain_lossless.webp')),
      isEmpty,
    );
  });

  group('JPEG', () {
    test('GPS, XMP and the comment go; orientation 6 stays in a minimal '
        'APP1; the ICC profile and the scan are untouched', () {
      final input = jpegWith(<List<int>>[
        jfifSegment,
        exifSegment(endian: Endian.big, orientation: 6),
        xmpSegment,
        commentSegment,
        iccSegment,
        adobeSegment,
      ]);
      expect(remainingImageMetadata(input), <String>[
        'jpeg:e1',
        'jpeg:e1',
        'jpeg:fe',
      ]);
      expect(hasText(input, 'GPS') || hasText(input, 'Admiralty'), isTrue);

      final out = stripImageMetadata(input);
      expect(
        <Object>[out.kind, out.contentType, out.width, out.height],
        <Object>[ImageKind.jpeg, 'image/jpeg', 400, 320],
      );
      expect(remainingImageMetadata(out.bytes), isEmpty);
      _expectNoLeaks(out.bytes);
      expect(app1Segments(out.bytes), <List<int>>[orientationSegment(6)]);
      expect(hasBytes(out.bytes, iccSegment), isTrue, reason: 'ICC kept');
      expect(hasBytes(out.bytes, adobeSegment), isTrue, reason: 'Adobe kept');
      expect(scanOf(out.bytes), scanOf(input), reason: 'the scan, as written');
      // In the order they came: the orientation where the EXIF block was.
      expect(out.bytes, <int>[
        0xFF, 0xD8, //
        ...jfifSegment,
        ...orientationSegment(6),
        ...iccSegment,
        ...adobeSegment,
        ...frameAndScan,
      ]);
      expect(
        stripImageMetadata(out.bytes).bytes,
        out.bytes,
        reason: 'idempotent',
      );
    });

    test('the orientation is read in either byte order, and only 2-8 are '
        'worth a block', () {
      for (final endian in <Endian>[Endian.little, Endian.big]) {
        for (var orientation = 0; orientation <= 9; orientation++) {
          final out = stripImageMetadata(
            jpegWith(<List<int>>[
              exifSegment(endian: endian, orientation: orientation),
            ]),
          ).bytes;
          final expected = orientation >= 2 && orientation <= 8
              ? <List<int>>[orientationSegment(orientation)]
              : <List<int>>[];
          expect(app1Segments(out), expected, reason: '$endian $orientation');
          expect(out, <int>[
            0xFF, 0xD8, //
            for (final s in expected) ...s,
            ...frameAndScan,
          ]);
        }
      }
    });

    test('an orientation written as a LONG is read too', () {
      final out = stripImageMetadata(
        jpegWith(<List<int>>[
          exifSegment(
            endian: Endian.little,
            orientation: 8,
            orientationType: 4,
          ),
        ]),
      ).bytes;
      expect(app1Segments(out), <List<int>>[orientationSegment(8)]);
    });

    test('no orientation tag, no block', () {
      final out = stripImageMetadata(
        jpegWith(<List<int>>[exifSegment(endian: Endian.big)]),
      ).bytes;
      expect(app1Segments(out), isEmpty);
      expect(hasText(out, 'Exif'), isFalse);
    });

    test('an EXIF block that cannot be read loses its orientation, not the '
        'picture', () {
      final exif = exifSegment(endian: Endian.big, orientation: 6);
      final badOrder = List<int>.of(exif)..setRange(10, 12, ascii('XX'));
      final badMagic = List<int>.of(exif)..[13] = 43;
      final badOffset = List<int>.of(exif)..setRange(14, 18, <int>[0, 0, 9, 0]);
      final cut = segment(0xE1, exif.sublist(4, 24));
      for (final broken in <List<int>>[badOrder, badMagic, badOffset, cut]) {
        final out = stripImageMetadata(jpegWith(<List<int>>[broken])).bytes;
        expect(app1Segments(out), isEmpty);
        expect(out, <int>[0xFF, 0xD8, ...frameAndScan]);
      }
    });

    test('only the first EXIF block counts, as for a decoder', () {
      final out = stripImageMetadata(
        jpegWith(<List<int>>[
          exifSegment(endian: Endian.big, orientation: 3),
          exifSegment(endian: Endian.little, orientation: 6),
        ]),
      ).bytes;
      expect(app1Segments(out), <List<int>>[orientationSegment(3)]);
    });

    test(
      'a JPEG with no EXIF is unchanged apart from the dropped segments',
      () {
        final plain = jpegWith(<List<int>>[jfifSegment, iccSegment]);
        expect(stripImageMetadata(plain).bytes, plain);

        final withComment = jpegWith(<List<int>>[
          jfifSegment,
          commentSegment,
          iccSegment,
        ]);
        expect(stripImageMetadata(withComment).bytes, plain);
      },
    );

    test('other APP blocks go: MPF in APP2, Photoshop in APP13, APP15', () {
      final input = jpegWith(<List<int>>[
        jfifSegment,
        segment(0xE2, <int>[...ascii('MPF\x00'), 1, 2, 3, 4]),
        segment(0xED, <int>[...ascii('Photoshop 3.0\x00'), ...ascii('IPTC')]),
        segment(0xEF, ascii('vendor')),
      ]);
      expect(
        stripImageMetadata(input).bytes,
        jpegWith(<List<int>>[jfifSegment]),
      );
    });

    test('an Adobe block is cut to the header a decoder reads', () {
      final long = segment(0xEE, <int>[
        ...adobeSegment.sublist(4),
        ...ascii('more than a decoder reads'),
      ]);
      final out = stripImageMetadata(jpegWith(<List<int>>[long])).bytes;
      expect(out, <int>[0xFF, 0xD8, ...adobeSegment, ...frameAndScan]);
    });

    test('the server fixture: EXIF with GPS, XMP and the comment are gone; '
        'the scan is untouched', () {
      final input = fixtureImage('gps_exif.jpg');
      final out = stripImageMetadata(input);
      expect(<int>[out.width, out.height], <int>[400, 320]);
      expect(remainingImageMetadata(out.bytes), isEmpty);
      _expectNoLeaks(out.bytes);
      // No orientation in this one, so nothing of EXIF at all.
      expect(hasText(out.bytes, 'Exif'), isFalse);
      expect(scanOf(out.bytes), scanOf(input));
      expect(out.bytes.sublist(0, 4), <int>[0xFF, 0xD8, 0xFF, 0xE0]);
      expect(stripImageMetadata(out.bytes).bytes, out.bytes);
    });

    test('an embedded JFIF thumbnail and bytes after EOI are dropped', () {
      final input = fixtureImage('gps_exif.jpg');
      final app0 = input.sublist(2, 20);
      final withThumb = <int>[...app0.sublist(0, 16), 1, 1, 0xAA, 0xBB, 0xCC]
        ..[3] = 16 + 3;
      final crafted = <int>[
        ...input.sublist(0, 2),
        ...withThumb,
        ...input.sublist(20),
        ...ascii('SECOND-PICTURE'),
      ];
      final out = stripImageMetadata(crafted).bytes;
      expect(hasText(out, 'SECOND-PICTURE'), isFalse);
      expect(out.sublist(18, 20), <int>[0, 0], reason: 'no thumbnail');
      expect(out, stripImageMetadata(input).bytes);
      expect(out.sublist(out.length - 2), <int>[0xFF, 0xD9]);
    });

    test('a truncated or malformed JPEG is refused, never passed through', () {
      final whole = jpegWith(<List<int>>[
        exifSegment(endian: Endian.big, orientation: 6),
      ]);
      for (final cut in <int>[3, 4, 30, whole.length ~/ 2, whole.length - 1]) {
        expect(
          _refusal(whole.sublist(0, cut)),
          ImageMetadataFailure.corrupt,
          reason: 'cut at $cut',
        );
      }
      // A segment whose length runs past the end of the file.
      final overlong = Uint8List.fromList(whole)
        ..[4] = 0xFF
        ..[5] = 0xFF;
      expect(_refusal(overlong), ImageMetadataFailure.corrupt);
      // No frame, so no dimensions.
      expect(
        _refusal(<int>[0xFF, 0xD8, ...jfifSegment, 0xFF, 0xD9]),
        ImageMetadataFailure.corrupt,
      );
    });
  });

  group('PNG', () {
    test('tEXt, zTXt, iTXt, eXIf and tIME are gone; IHDR and IDAT are '
        'untouched', () {
      final input = fixtureImage('text_chunks.png');
      final out = stripImageMetadata(input);
      expect(
        <Object>[out.kind, out.contentType, out.width, out.height],
        <Object>[ImageKind.png, 'image/png', 240, 200],
      );
      expect(remainingImageMetadata(out.bytes), isEmpty);
      _expectNoLeaks(out.bytes);
      expect(_pngChunk(out.bytes, 'IHDR'), _pngChunk(input, 'IHDR'));
      expect(_pngChunk(out.bytes, 'IDAT'), _pngChunk(input, 'IDAT'));
      expect(
        String.fromCharCodes(
          out.bytes.sublist(out.bytes.length - 8, out.bytes.length - 4),
        ),
        'IEND',
      );
      expect(stripImageMetadata(out.bytes).bytes, out.bytes);
    });

    test('transparency and colour survive: tRNS, gAMA, cHRM, sRGB, iCCP, '
        'sBIT, bKGD, pHYs, cICP', () {
      final input = fixtureImage('text_chunks.png');
      const ihdrEnd = 8 + 25; // signature, then IHDR's 13 bytes and 12
      final kept = <List<int>>[
        _chunk('gAMA', <int>[0, 0, 0xB1, 0x8F]),
        _chunk('cHRM', List<int>.filled(32, 7)),
        _chunk('sRGB', <int>[0]),
        _chunk('iCCP', <int>[...ascii('profile\x00'), 0, 0x78, 0x9C, 1, 2]),
        _chunk('sBIT', <int>[8, 8, 8]),
        _chunk('cICP', <int>[1, 13, 0, 1]),
        _chunk('bKGD', <int>[0, 0, 0, 0, 0, 0]),
        _chunk('pHYs', <int>[0, 0, 0x0B, 0x13, 0, 0, 0x0B, 0x13, 1]),
        _chunk('tRNS', <int>[0, 1, 0, 2, 0, 3]),
      ];
      final crafted = <int>[
        ...input.sublist(0, ihdrEnd),
        for (final k in kept) ...k,
        ..._chunk('tEXt', ascii('Comment\x00home: 12 Bode Thomas St')),
        ...input.sublist(ihdrEnd),
      ];
      final out = stripImageMetadata(crafted).bytes;
      expect(out, <int>[
        ...input.sublist(0, ihdrEnd),
        for (final k in kept) ...k,
        ...stripImageMetadata(input).bytes.sublist(ihdrEnd),
      ]);
      _expectNoLeaks(out);
    });

    test('a truncated or malformed PNG is refused', () {
      final input = fixtureImage('text_chunks.png');
      expect(
        _refusal(input.sublist(0, input.length ~/ 2)),
        ImageMetadataFailure.corrupt,
      );
      expect(
        _refusal(input.sublist(0, input.length - 12)),
        ImageMetadataFailure.corrupt,
        reason: 'no IEND',
      );
      // An unknown critical chunk cannot be repaired by dropping it.
      final unknown = Uint8List.fromList(input);
      unknown.setRange(
        indexOfBytes(unknown, ascii('tEXt')),
        indexOfBytes(unknown, ascii('tEXt')) + 4,
        ascii('ZZZZ'),
      );
      expect(_refusal(unknown), ImageMetadataFailure.corrupt);
    });

    test('an animated PNG is refused', () {
      final png = Uint8List.fromList(fixtureImage('text_chunks.png'));
      final at = indexOfBytes(png, ascii('tIME'));
      png.setRange(at, at + 4, ascii('acTL'));
      expect(_refusal(png), ImageMetadataFailure.animated);
    });
  });

  group('WebP', () {
    test('EXIF and XMP chunks are gone, VP8X stops announcing them, the RIFF '
        'size is right', () {
      final input = fixtureImage('xmp_exif.webp');
      final out = stripImageMetadata(input);
      expect(
        <Object>[out.kind, out.contentType, out.width, out.height],
        <Object>[ImageKind.webp, 'image/webp', 360, 400],
      );
      expect(remainingImageMetadata(out.bytes), isEmpty);
      _expectNoLeaks(out.bytes);
      final view = ByteData.sublistView(out.bytes);
      expect(view.getUint32(4, Endian.little), out.bytes.length - 8);
      expect(out.bytes[20] & 0x0C, 0, reason: 'EXIF and XMP flags cleared');
      final frame = out.bytes.sublist(indexOfBytes(out.bytes, ascii('VP8 ')));
      final original = input.sublist(indexOfBytes(input, ascii('VP8 ')));
      expect(frame, original.sublist(0, frame.length), reason: 'frame as is');
      expect(stripImageMetadata(out.bytes).bytes, out.bytes);
    });

    test('a lossless image with no metadata comes out as it went in', () {
      final input = fixtureImage('plain_lossless.webp');
      final out = stripImageMetadata(input);
      expect(<int>[out.width, out.height], <int>[320, 400]);
      expect(out.bytes, input);
    });

    test('animation is refused, by flag or by chunk', () {
      final flagged = Uint8List.fromList(fixtureImage('xmp_exif.webp'));
      flagged[20] |= 0x02;
      expect(_refusal(flagged), ImageMetadataFailure.animated);

      final chunked = Uint8List.fromList(fixtureImage('xmp_exif.webp'));
      final at = indexOfBytes(chunked, ascii('XMP '));
      chunked.setRange(at, at + 4, ascii('ANIM'));
      expect(_refusal(chunked), ImageMetadataFailure.animated);
    });

    test('a truncated WebP, or one with no image, is refused', () {
      final input = fixtureImage('xmp_exif.webp');
      expect(
        _refusal(input.sublist(0, input.length ~/ 2)),
        ImageMetadataFailure.corrupt,
      );
      final noImage = Uint8List.fromList(input);
      final at = indexOfBytes(noImage, ascii('VP8 '));
      noImage.setRange(at, at + 4, ascii('JUNK'));
      expect(_refusal(noImage), ImageMetadataFailure.corrupt);
    });
  });

  test('anything that is not one of the three containers is refused', () {
    final cases = <List<int>>[
      ascii("<svg xmlns='http://www.w3.org/2000/svg'/>"),
      ascii('GIF89a........'),
      <int>[0x25, 0x50, 0x44, 0x46, 0x2D],
      <int>[0, 0, 0, 0x18, ...ascii('ftypheic'), 0, 0, 0, 0],
      <int>[],
    ];
    for (final bytes in cases) {
      expect(sniffImageKind(bytes), isNull);
      expect(_refusal(bytes), ImageMetadataFailure.badType);
    }
    expect(sniffImageKind(fixtureImage('gps_exif.jpg')), ImageKind.jpeg);
    expect(sniffImageKind(fixtureImage('text_chunks.png')), ImageKind.png);
    expect(sniffImageKind(fixtureImage('xmp_exif.webp')), ImageKind.webp);
  });

  test('the final check reports what it cannot read', () {
    final jpeg = jpegWith(<List<int>>[jfifSegment]);
    expect(remainingImageMetadata(jpeg.sublist(0, jpeg.length - 1)), <String>[
      'jpeg:unreadable',
    ]);
    expect(remainingImageMetadata(ascii('GIF89a')), <String>['unknown']);
  });
}
