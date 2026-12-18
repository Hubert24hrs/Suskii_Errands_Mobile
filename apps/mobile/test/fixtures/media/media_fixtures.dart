import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// `images.json` is the server's fixture set
/// (`supabase/functions/_shared/media/testdata/images.json`), copied: images
/// as a phone writes them, base64-encoded. Every coordinate, address, make
/// and model in them is invented.
final Map<String, dynamic> _fixtures = jsonDecode(
  File('test/fixtures/media/images.json').readAsStringSync(),
) as Map<String, dynamic>;

/// `gps_exif.jpg`, `text_chunks.png`, `xmp_exif.webp` or
/// `plain_lossless.webp`.
Uint8List fixtureImage(String name) => base64Decode(_fixtures[name] as String);

List<int> ascii(String text) => text.codeUnits;

/// Where [needle] first occurs in [haystack], or -1.
int indexOfBytes(List<int> haystack, List<int> needle, [int from = 0]) {
  outer:
  for (var i = from; i + needle.length <= haystack.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}

bool hasBytes(List<int> haystack, List<int> needle) =>
    indexOfBytes(haystack, needle) >= 0;

bool hasText(List<int> haystack, String needle) =>
    hasBytes(haystack, ascii(needle));

/// A JPEG segment: FF, [marker], a big-endian length that counts itself,
/// then [payload].
List<int> segment(int marker, List<int> payload) => <int>[
  0xFF,
  marker,
  (payload.length + 2) >> 8,
  (payload.length + 2) & 0xFF,
  ...payload,
];

/// The JFIF APP0 header a camera writes first (no thumbnail).
final List<int> jfifSegment = segment(0xE0, <int>[
  ...ascii('JFIF\x00'),
  1, 1, 0, 0, 1, 0, 1, 0, 0, //
]);

/// An EXIF APP1 as a phone writes one: IFD0 with the phone's make, the
/// orientation when given, and a pointer to a GPS IFD carrying a latitude
/// and the name of the place.
List<int> exifSegment({
  required Endian endian,
  int? orientation,
  int orientationType = 3,
}) {
  const make = 'PhoneMaker\x00';
  const area = 'ASCII\x00\x00\x00Admiralty Way';
  final ifd0Count = orientation == null ? 2 : 3;
  const gpsCount = 3;
  const ifd0 = 8;
  final gpsIfd = ifd0 + 2 + ifd0Count * 12 + 4;
  final makeAt = gpsIfd + 2 + gpsCount * 12 + 4;
  final latitudeAt = makeAt + make.length;
  final areaAt = latitudeAt + 24;
  final t = ByteData(areaAt + area.length);
  final order = endian == Endian.little ? 0x49 : 0x4D;
  t
    ..setUint8(0, order)
    ..setUint8(1, order)
    ..setUint16(2, 42, endian)
    ..setUint32(4, ifd0, endian);
  var at = ifd0;
  void entry(int tag, int type, int count, int value) {
    t
      ..setUint16(at, tag, endian)
      ..setUint16(at + 2, type, endian)
      ..setUint32(at + 4, count, endian);
    // A SHORT sits in the first two bytes of the value field.
    if (type == 3) {
      t.setUint16(at + 8, value, endian);
    } else {
      t.setUint32(at + 8, value, endian);
    }
    at += 12;
  }

  t.setUint16(at, ifd0Count, endian);
  at += 2;
  entry(0x010F, 2, make.length, makeAt);
  if (orientation != null) entry(0x0112, orientationType, 1, orientation);
  entry(0x8825, 4, 1, gpsIfd);
  t.setUint32(at, 0, endian);
  at += 4;
  t.setUint16(at, gpsCount, endian);
  at += 2;
  entry(0x0001, 2, 2, 0);
  t.setUint8(at - 4, 0x4E); // "N", inline: ASCII is written byte by byte
  entry(0x0002, 5, 3, latitudeAt);
  entry(0x001C, 7, area.length, areaAt);
  t.setUint32(at, 0, endian);
  for (var k = 0; k < make.length; k++) {
    t.setUint8(makeAt + k, make.codeUnitAt(k));
  }
  // 6° 31' 27.84": three rationals.
  const latitude = <int>[6, 1, 31, 1, 2784, 100];
  for (var k = 0; k < latitude.length; k++) {
    t.setUint32(latitudeAt + k * 4, latitude[k], endian);
  }
  for (var k = 0; k < area.length; k++) {
    t.setUint8(areaAt + k, area.codeUnitAt(k));
  }
  return segment(0xE1, <int>[
    ...ascii('Exif\x00\x00'),
    ...t.buffer.asUint8List(),
  ]);
}

final List<int> xmpSegment = segment(0xE1, <int>[
  ...ascii('http://ns.adobe.com/xap/1.0/\x00'),
  ...ascii(
    '<?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>'
    '<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF><rdf:Description '
    'exif:GPSLatitude="6,31.4640N" exif:GPSLongitude="3,22.7520E"/>'
    '</rdf:RDF></x:xmpmeta><?xpacket end="w"?>',
  ),
]);

final List<int> commentSegment = segment(
  0xFE,
  ascii('shot at 6 Admiralty Way'),
);

final List<int> iccSegment = segment(0xE2, <int>[
  ...ascii('ICC_PROFILE\x00'),
  1, 1, // chunk 1 of 1
  ...ascii('a colour profile, byte for byte'),
]);

/// Adobe's APP14: "Adobe", version 100, two flag words, transform 1.
final List<int> adobeSegment = segment(0xEE, <int>[
  ...ascii('Adobe'),
  0, 100, 0, 0, 0, 0, 1, //
]);

/// The JPEG fixture from its first table to EOI: quantisation and Huffman
/// tables, a 400×320 frame and its scan, as Pillow encoded them.
Uint8List get frameAndScan {
  final jpeg = fixtureImage('gps_exif.jpg');
  var i = 2;
  while (jpeg[i + 1] != 0xDB) {
    i += 2 + ((jpeg[i + 2] << 8) | jpeg[i + 3]);
  }
  return Uint8List.sublistView(jpeg, i);
}

/// SOI, [segments] in order, then [frameAndScan] and anything in [after].
Uint8List jpegWith(List<List<int>> segments, {List<int> after = const []}) =>
    Uint8List.fromList(<int>[
      0xFF, 0xD8, //
      for (final s in segments) ...s,
      ...frameAndScan,
      ...after,
    ]);

/// The minimal APP1 the stripper writes for [orientation].
List<int> orientationSegment(int orientation) => <int>[
  0xFF, 0xE1, 0x00, 0x22, //
  ...ascii('Exif\x00\x00'),
  0x4D, 0x4D, 0x00, 0x2A, 0x00, 0x00, 0x00, 0x08, //
  0x00, 0x01, //
  0x01, 0x12, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01, //
  0x00, orientation, 0x00, 0x00, //
  0x00, 0x00, 0x00, 0x00, //
];

/// Every APP1 segment before the first scan, whole.
List<List<int>> app1Segments(List<int> jpeg) {
  final found = <List<int>>[];
  var i = 2;
  while (i + 3 < jpeg.length && jpeg[i] == 0xFF && jpeg[i + 1] != 0xDA) {
    final end = i + 2 + ((jpeg[i + 2] << 8) | jpeg[i + 3]);
    if (jpeg[i + 1] == 0xE1) found.add(jpeg.sublist(i, end));
    i = end;
  }
  return found;
}

/// From SOS to EOI inclusive. FF D9 cannot occur inside a scan, where every
/// FF is followed by 00 or a restart marker.
List<int> scanOf(List<int> jpeg) {
  final sos = indexOfBytes(jpeg, <int>[0xFF, 0xDA]);
  final eoi = indexOfBytes(jpeg, <int>[0xFF, 0xD9], sos);
  return jpeg.sublist(sos, eoi + 2);
}
