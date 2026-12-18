import 'dart:typed_data';

/// The three containers the upload buckets accept.
enum ImageKind {
  jpeg('image/jpeg'),
  png('image/png'),
  webp('image/webp');

  const ImageKind(this.contentType);

  final String contentType;
}

enum ImageMetadataFailure { badType, corrupt, animated }

class ImageMetadataException implements Exception {
  const ImageMetadataException(this.reason);

  final ImageMetadataFailure reason;

  @override
  String toString() => 'ImageMetadataException(${reason.name})';
}

class StrippedImage {
  const StrippedImage({
    required this.kind,
    required this.width,
    required this.height,
    required this.bytes,
  });

  final ImageKind kind;
  final int width;
  final int height;
  final Uint8List bytes;

  String get contentType => kind.contentType;
}

const ImageMetadataException _corrupt = ImageMetadataException(
  ImageMetadataFailure.corrupt,
);
const ImageMetadataException _animated = ImageMetadataException(
  ImageMetadataFailure.animated,
);

/// The container the magic bytes name, or null for anything else.
ImageKind? sniffImageKind(List<int> bytes) {
  final b = _bytes(bytes);
  if (b.length >= 3 && b[0] == 0xff && b[1] == 0xd8 && b[2] == 0xff) {
    return ImageKind.jpeg;
  }
  if (_startsWith(b, 0, _pngSignature)) return ImageKind.png;
  if (_matches(b, 0, 'RIFF', b.length) && _matches(b, 8, 'WEBP', b.length)) {
    return ImageKind.webp;
  }
  return null;
}

/// Removes every metadata block from a photo before it is uploaded: KYC
/// documents, job proofs, goods receipts and Meet pictures.
///
/// A phone writes where and when a picture was taken into the file itself
/// (EXIF GPS in a JPEG's APP1, XMP packets, PNG text chunks, WebP EXIF and
/// XMP chunks), and the image picker copies it into the resized file it hands
/// back. Nothing here decodes or re-encodes pixels: the container is walked,
/// only the blocks an image needs to be drawn are kept (an allowlist, so a
/// private or future metadata block goes too), and the image data is copied
/// exactly as it came.
///
/// This is the server's `_shared/media/strip_metadata.ts` with three
/// deliberate differences for JPEG, because these pictures must still look
/// right:
/// - the EXIF orientation survives, alone in a minimal APP1: on both
///   platforms the picker scales the stored pixels and leaves the rotation in
///   that tag, so a portrait photo would otherwise show sideways;
/// - the ICC colour profile (APP2 `ICC_PROFILE`) is kept;
/// - Adobe's colour-transform header (APP14 `Adobe`) is kept, cut to its
///   fixed size, because without it a decoder can misread the colours.
///
/// Throws [ImageMetadataException] for anything it cannot strip with
/// certainty: a container it cannot walk to its end (`corrupt`), any other
/// container (`badType`), and animation (`animated`), which a single-frame
/// strip would misrepresent.
StrippedImage stripImageMetadata(List<int> input) {
  final b = _bytes(input);
  final kind = sniffImageKind(b);
  if (kind == null) {
    throw const ImageMetadataException(ImageMetadataFailure.badType);
  }
  final _Stripped result;
  try {
    result = switch (kind) {
      ImageKind.jpeg => _stripJpeg(b),
      ImageKind.png => _stripPng(b),
      ImageKind.webp => _stripWebp(b),
    };
  } on RangeError {
    // Every read is bounds-checked first; this is the backstop for a
    // container shaped in a way the checks did not foresee.
    throw _corrupt;
  }
  if (!(result.width > 0 && result.height > 0)) throw _corrupt;
  return StrippedImage(
    kind: kind,
    width: result.width,
    height: result.height,
    bytes: result.bytes,
  );
}

/// The blocks present in [input] that are not on the keep lists, by name;
/// `<kind>:unreadable` when the container cannot be walked and `unknown`
/// when it is none of the three. Empty only for a container
/// [stripImageMetadata] would produce, which is what an upload checks once
/// more before it leaves the device.
List<String> remainingImageMetadata(List<int> input) {
  final b = _bytes(input);
  final found = <String>[];
  final kind = sniffImageKind(b);
  try {
    switch (kind) {
      case ImageKind.jpeg:
        for (final piece in _jpegPieces(b)) {
          final m = piece.marker;
          if (m == null || piece.end - piece.start == 2) continue;
          final allowed = switch (m) {
            0xe0 =>
              piece.end - piece.start == 18 &&
                  _matches(b, piece.start + 4, 'JFIF\x00', piece.end),
            0xe1 => _isOrientationSegment(b, piece.start, piece.end),
            0xe2 => _matches(b, piece.start + 4, 'ICC_PROFILE\x00', piece.end),
            0xee =>
              piece.end - piece.start == 16 &&
                  _matches(b, piece.start + 4, 'Adobe', piece.end),
            _ => _jpegKeeps(m),
          };
          if (!allowed) found.add('jpeg:${m.toRadixString(16)}');
        }
      case ImageKind.png:
        final data = ByteData.sublistView(b);
        for (var i = 8; i < b.length;) {
          if (i + 12 > b.length) throw _corrupt;
          final type = String.fromCharCodes(b, i + 4, i + 8);
          if (!_pngKeep.contains(type)) found.add('png:$type');
          i += 12 + data.getUint32(i);
        }
      case ImageKind.webp:
        final data = ByteData.sublistView(b);
        for (var i = 12; i < b.length;) {
          if (i + 8 > b.length) throw _corrupt;
          final type = String.fromCharCodes(b, i, i + 4);
          final size = data.getUint32(i + 4, Endian.little);
          if (!_webpKeep.contains(type)) found.add('webp:${type.trim()}');
          if (type == 'VP8X' &&
              (i + 8 >= b.length || (b[i + 8] & _vp8xMetadataFlags) != 0)) {
            found.add('webp:VP8X-flags');
          }
          i += 8 + size + (size & 1);
        }
      case null:
        found.add('unknown');
    }
  } on Object {
    found.add('${kind?.name}:unreadable');
  }
  return found;
}

class _Stripped {
  const _Stripped(this.width, this.height, this.bytes);

  final int width;
  final int height;
  final Uint8List bytes;
}

Uint8List _bytes(List<int> input) =>
    input is Uint8List ? input : Uint8List.fromList(input);

Uint8List _view(Uint8List b, int start, int end) =>
    Uint8List.sublistView(b, start, end);

bool _startsWith(Uint8List b, int at, List<int> prefix) {
  if (at + prefix.length > b.length) return false;
  for (var k = 0; k < prefix.length; k++) {
    if (b[at + k] != prefix[k]) return false;
  }
  return true;
}

/// Whether [ascii] is at [at], ending no later than [limit].
bool _matches(Uint8List b, int at, String ascii, int limit) {
  if (at < 0 || at + ascii.length > limit || limit > b.length) return false;
  for (var k = 0; k < ascii.length; k++) {
    if (b[at + k] != ascii.codeUnitAt(k)) return false;
  }
  return true;
}

// ---------------------------------------------------------------------------
// JPEG: markers FFxx; every segment but SOI, EOI, RSTn and TEM carries a
// two-byte length. Kept: frame and scan structure (C0-CF, DA-DF), a bare
// JFIF header (any embedded thumbnail cut away), the ICC profile, Adobe's
// fixed header and, from the first EXIF block, the orientation alone.
// Dropped: everything else in APP0-APP15 (EXIF, XMP, MPF, Photoshop), COM
// and the reserved JPGn range. Entropy-coded data after SOS runs to the next
// marker that is not a stuffed FF00 or a restart marker, and anything after
// EOI goes too: that is where some phones append a second picture.
// ---------------------------------------------------------------------------
bool _jpegKeeps(int marker) =>
    (marker >= 0xc0 && marker <= 0xcf) || (marker >= 0xda && marker <= 0xdf);

/// A marker and what follows it up to the next one, or (with a null marker)
/// the entropy-coded data of a scan. [start] is the marker's own FF: fill
/// bytes before it belong to no piece.
class _JpegPiece {
  const _JpegPiece(this.marker, this.start, this.end);

  final int? marker;
  final int start;
  final int end;
}

/// Walks a JPEG from SOI to EOI, throwing `corrupt` for anything that does
/// not reach EOI intact.
Iterable<_JpegPiece> _jpegPieces(Uint8List b) sync* {
  yield const _JpegPiece(0xd8, 0, 2);
  var i = 2;
  while (true) {
    if (i + 1 >= b.length || b[i] != 0xff) throw _corrupt;
    // Fill bytes: any number of FF before a marker.
    while (i + 1 < b.length && b[i + 1] == 0xff) {
      i++;
    }
    if (i + 1 >= b.length) throw _corrupt;
    final marker = b[i + 1];
    if (marker == 0xd9) {
      yield _JpegPiece(marker, i, i + 2);
      return;
    }
    if (marker == 0x01 || (marker >= 0xd0 && marker <= 0xd7)) {
      yield _JpegPiece(marker, i, i + 2);
      i += 2;
      continue;
    }
    if (i + 4 > b.length) throw _corrupt;
    final length = (b[i + 2] << 8) | b[i + 3];
    final end = i + 2 + length;
    if (length < 2 || end > b.length) throw _corrupt;
    yield _JpegPiece(marker, i, end);
    i = end;

    if (marker == 0xda) {
      var j = i;
      while (j + 1 < b.length) {
        final next = b[j + 1];
        if (b[j] == 0xff &&
            next != 0x00 &&
            next != 0xff &&
            !(next >= 0xd0 && next <= 0xd7)) {
          break;
        }
        j++;
      }
      if (j + 1 >= b.length) throw _corrupt;
      yield _JpegPiece(null, i, j);
      i = j;
    }
  }
}

_Stripped _stripJpeg(Uint8List b) {
  final out = BytesBuilder(copy: false);
  var width = 0;
  var height = 0;
  var exifSeen = false;
  for (final piece in _jpegPieces(b)) {
    final i = piece.start;
    final end = piece.end;
    final marker = piece.marker;
    if (marker == null || end - i == 2) {
      // SOI, EOI, RSTn, TEM and the scan data itself, exactly as written.
      out.add(_view(b, i, end));
      continue;
    }
    final length = end - i - 2;
    final isSof =
        marker >= 0xc0 &&
        marker <= 0xcf &&
        marker != 0xc4 &&
        marker != 0xc8 &&
        marker != 0xcc;
    if (isSof) {
      if (length < 8) throw _corrupt;
      height = (b[i + 5] << 8) | b[i + 6];
      width = (b[i + 7] << 8) | b[i + 8];
    }

    switch (marker) {
      case 0xe0:
        if (length >= 16 && _matches(b, i + 4, 'JFIF\x00', end)) {
          // The JFIF header is 14 bytes of payload; Xthumbnail × Ythumbnail
          // × 3 bytes of picture follow it.
          final header = Uint8List.fromList(_view(b, i, i + 18));
          header[2] = 0;
          header[3] = 16;
          header[16] = 0;
          header[17] = 0;
          out.add(header);
        }
      case 0xe1:
        if (!exifSeen && _matches(b, i + 4, 'Exif\x00\x00', end)) {
          // Decoders read the first EXIF block, so only its orientation
          // counts.
          exifSeen = true;
          final orientation = _exifOrientation(b, i + 10, end);
          if (orientation != null && orientation >= 2 && orientation <= 8) {
            out.add(_orientationSegment(orientation));
          }
        }
      case 0xe2:
        if (_matches(b, i + 4, 'ICC_PROFILE\x00', end)) {
          out.add(_view(b, i, end));
        }
      case 0xee:
        // "Adobe", version, two flag words and the colour transform: 12
        // bytes of payload, which is all a decoder reads.
        if (length >= 14 && _matches(b, i + 4, 'Adobe', end)) {
          final header = Uint8List.fromList(_view(b, i, i + 16));
          header[2] = 0;
          header[3] = 14;
          out.add(header);
        }
      default:
        if (_jpegKeeps(marker)) out.add(_view(b, i, end));
    }
  }
  return _Stripped(width, height, out.takeBytes());
}

/// The Orientation tag (0x0112) of IFD0 in the TIFF structure that starts at
/// [tiff] and ends at [end], or null when there is none or it cannot be read
/// with certainty. A block that cannot be read simply loses its orientation:
/// it is dropped either way.
int? _exifOrientation(Uint8List b, int tiff, int end) {
  if (tiff + 8 > end) return null;
  final Endian endian;
  if (b[tiff] == 0x49 && b[tiff + 1] == 0x49) {
    endian = Endian.little;
  } else if (b[tiff] == 0x4d && b[tiff + 1] == 0x4d) {
    endian = Endian.big;
  } else {
    return null;
  }
  final data = ByteData.sublistView(b, tiff, end);
  if (data.getUint16(2, endian) != 42) return null;
  final ifd = data.getUint32(4, endian);
  if (ifd < 8 || ifd + 2 > data.lengthInBytes) return null;
  final count = data.getUint16(ifd, endian);
  for (var k = 0; k < count; k++) {
    final entry = ifd + 2 + k * 12;
    if (entry + 12 > data.lengthInBytes) return null;
    if (data.getUint16(entry, endian) != 0x0112) continue;
    if (data.getUint32(entry + 4, endian) != 1) return null;
    return switch (data.getUint16(entry + 2, endian)) {
      3 => data.getUint16(entry + 8, endian),
      4 => data.getUint32(entry + 8, endian),
      _ => null,
    };
  }
  return null;
}

/// An APP1 holding nothing but the orientation: "Exif\0\0", a big-endian
/// TIFF header, IFD0 with one SHORT entry (tag 0x0112), and no next IFD.
const List<int> _orientationTemplate = <int>[
  0xff, 0xe1, 0x00, 0x22, // APP1, 34 bytes after the marker
  0x45, 0x78, 0x69, 0x66, 0x00, 0x00, // Exif\0\0
  0x4d, 0x4d, 0x00, 0x2a, 0x00, 0x00, 0x00, 0x08, // MM, 42, IFD0 at 8
  0x00, 0x01, // one entry
  0x01, 0x12, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01, // Orientation, SHORT, 1
  0x00, 0x00, 0x00, 0x00, // the value (set below) and padding
  0x00, 0x00, 0x00, 0x00, // no next IFD
];
const int _orientationValueAt = 29;

Uint8List _orientationSegment(int orientation) =>
    Uint8List.fromList(_orientationTemplate)
      ..[_orientationValueAt] = orientation;

bool _isOrientationSegment(Uint8List b, int at, int end) {
  if (end - at != _orientationTemplate.length || end > b.length) return false;
  for (var k = 0; k < _orientationTemplate.length; k++) {
    if (k == _orientationValueAt) continue;
    if (b[at + k] != _orientationTemplate[k]) return false;
  }
  final value = b[at + _orientationValueAt];
  return value >= 2 && value <= 8;
}

// ---------------------------------------------------------------------------
// PNG: signature, then length (BE) · type · data · CRC chunks until IEND. An
// unknown critical chunk (upper-case first letter) cannot be dropped without
// breaking the image, so the file is refused; every ancillary chunk not on
// the keep list is dropped. Anything after IEND goes.
// ---------------------------------------------------------------------------
const List<int> _pngSignature = <int>[
  0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, //
];
// What a still PNG needs to be drawn as intended: the critical chunks,
// transparency and colour.
const Set<String> _pngKeep = <String>{
  'IHDR', 'PLTE', 'IDAT', 'IEND', 'tRNS', 'cHRM', 'gAMA', //
  'iCCP', 'sBIT', 'sRGB', 'cICP', 'bKGD', 'pHYs',
};
const Set<String> _pngAnimation = <String>{'acTL', 'fcTL', 'fdAT'};

bool _isLetter(int c) => (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a);

_Stripped _stripPng(Uint8List b) {
  final data = ByteData.sublistView(b);
  final out = BytesBuilder(copy: false)..add(_view(b, 0, 8));
  var width = 0;
  var height = 0;
  var i = 8;
  while (true) {
    if (i + 12 > b.length) throw _corrupt;
    final length = data.getUint32(i);
    final end = i + 12 + length;
    if (end > b.length) throw _corrupt;
    for (var k = 4; k < 8; k++) {
      if (!_isLetter(b[i + k])) throw _corrupt;
    }
    final type = String.fromCharCodes(b, i + 4, i + 8);
    if (i == 8) {
      if (type != 'IHDR' || length != 13) throw _corrupt;
      width = data.getUint32(i + 8);
      height = data.getUint32(i + 12);
    }
    if (_pngAnimation.contains(type)) throw _animated;
    if (_pngKeep.contains(type)) {
      out.add(_view(b, i, end));
    } else if (b[i + 4] <= 0x5a) {
      throw _corrupt;
    }
    i = end;
    if (type == 'IEND') break;
  }
  return _Stripped(width, height, out.takeBytes());
}

// ---------------------------------------------------------------------------
// WebP: RIFF · size (LE) · WEBP, then fourcc · size (LE) · data chunks padded
// to even length. Only the image, alpha and colour-profile chunks are kept,
// the VP8X flags announcing EXIF and XMP are cleared, and the RIFF size is
// rewritten. Bytes past the RIFF size go.
// ---------------------------------------------------------------------------
const Set<String> _webpKeep = <String>{'VP8X', 'VP8 ', 'VP8L', 'ALPH', 'ICCP'};
const Set<String> _webpAnimation = <String>{'ANIM', 'ANMF'};
// VP8X flag bits: EXIF 0x08, XMP 0x04, animation 0x02.
const int _vp8xMetadataFlags = 0x0c;
const int _vp8xAnimationFlag = 0x02;

_Stripped _stripWebp(Uint8List b) {
  final data = ByteData.sublistView(b);
  final riffEnd = 8 + data.getUint32(4, Endian.little);
  if (riffEnd > b.length || riffEnd < 12) throw _corrupt;
  final chunks = BytesBuilder(copy: false);
  var width = 0;
  var height = 0;
  var image = false;
  var i = 12;
  while (i < riffEnd) {
    if (i + 8 > riffEnd) throw _corrupt;
    final type = String.fromCharCodes(b, i, i + 4);
    final size = data.getUint32(i + 4, Endian.little);
    final end = i + 8 + size + (size & 1);
    if (end > riffEnd) throw _corrupt;
    final at = i + 8;
    if (_webpAnimation.contains(type)) throw _animated;
    if (type == 'VP8X') {
      if (size < 10) throw _corrupt;
      if ((b[at] & _vp8xAnimationFlag) != 0) throw _animated;
      final chunk = Uint8List.fromList(_view(b, i, end));
      chunk[8] = chunk[8] & ~_vp8xMetadataFlags;
      chunks.add(chunk);
      width = 1 + (b[at + 4] | (b[at + 5] << 8) | (b[at + 6] << 16));
      height = 1 + (b[at + 7] | (b[at + 8] << 8) | (b[at + 9] << 16));
    } else if (_webpKeep.contains(type)) {
      chunks.add(_view(b, i, end));
      if (type == 'VP8 ') {
        // Lossy key frame: a 3-byte frame tag, start code 9D 01 2A, then
        // 14-bit width and height.
        if (size < 10 ||
            b[at + 3] != 0x9d ||
            b[at + 4] != 0x01 ||
            b[at + 5] != 0x2a) {
          throw _corrupt;
        }
        if (width == 0) {
          width = data.getUint16(at + 6, Endian.little) & 0x3fff;
          height = data.getUint16(at + 8, Endian.little) & 0x3fff;
        }
        image = true;
      } else if (type == 'VP8L') {
        // Lossless: signature 2F, then width-1 and height-1 as 14-bit
        // little-endian fields.
        if (size < 5 || b[at] != 0x2f) throw _corrupt;
        if (width == 0) {
          final bits = data.getUint32(at + 1, Endian.little);
          width = (bits & 0x3fff) + 1;
          height = ((bits >> 14) & 0x3fff) + 1;
        }
        image = true;
      }
    }
    i = end;
  }
  if (!image) throw _corrupt;
  final body = chunks.takeBytes();
  final header = Uint8List(12)..setRange(0, 12, b);
  ByteData.sublistView(header).setUint32(4, 4 + body.length, Endian.little);
  return _Stripped(
    width,
    height,
    (BytesBuilder(copy: false)
          ..add(header)
          ..add(body))
        .takeBytes(),
  );
}
