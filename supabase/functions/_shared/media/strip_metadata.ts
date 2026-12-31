// Byte-level metadata removal for Meet photos (Meet v5 design §2.7, §8.5).
//
// A phone writes where and when a picture was taken into the file itself: EXIF GPS in a JPEG's
// APP1, XMP packets, PNG text chunks, WebP EXIF and XMP chunks. A Meet photo is shown to
// strangers, so none of it may survive. Nothing here decodes or re-encodes pixels: the container
// is walked, only the blocks an image needs to be drawn are kept (an allowlist, so a private or
// future metadata chunk goes too), and the image data is copied exactly as it came.
//
// One EXIF value survives: a JPEG's orientation. Phones store a portrait photo as landscape pixels
// and say "turn this" in that tag, so without it the photo shows sideways. It describes the pixels,
// not the person, and it is written into a fresh block of our own rather than copied.
//
// Refused outright: anything whose container cannot be walked to its end, and animation (an
// animated WebP or APNG), because a moderator approves the frame they see and nobody else would
// see only that frame.

export type ImageKind = "jpeg" | "png" | "webp";

export type StrippedImage = {
  kind: ImageKind;
  mime: "image/jpeg" | "image/png" | "image/webp";
  extension: "jpg" | "png" | "webp";
  width: number;
  height: number;
  bytes: Uint8Array;
};

export type MediaFailure = "bad_type" | "corrupt" | "animated";

export class MediaError extends Error {
  constructor(readonly reason: MediaFailure) {
    super(reason);
  }
}

const KINDS = {
  jpeg: { mime: "image/jpeg", extension: "jpg" },
  png: { mime: "image/png", extension: "png" },
  webp: { mime: "image/webp", extension: "webp" },
} as const;

const PNG_SIGNATURE = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
// What a still PNG needs to be drawn as intended: the critical chunks, transparency and colour.
const PNG_KEEP = new Set([
  "IHDR",
  "PLTE",
  "IDAT",
  "IEND",
  "tRNS",
  "cHRM",
  "gAMA",
  "iCCP",
  "sBIT",
  "sRGB",
  "cICP",
  "bKGD",
  "pHYs",
]);
const PNG_ANIMATION = new Set(["acTL", "fcTL", "fdAT"]);
const WEBP_KEEP = new Set(["VP8X", "VP8 ", "VP8L", "ALPH", "ICCP"]);
const WEBP_ANIMATION = new Set(["ANIM", "ANMF"]);
// VP8X flag bits: EXIF 0x08, XMP 0x04, animation 0x02.
const VP8X_METADATA_FLAGS = 0x0c;
const VP8X_ANIMATION_FLAG = 0x02;

/**
 * How many parts a file may have; one with more is `corrupt`. A part is what the walk meets next: a
 * JPEG marker with its segment, and with the scan after it, or a PNG or WebP chunk. Restart markers
 * in a scan are none, nor is anything after the end of the picture.
 *
 * What encoders write, in a file of the 8 MB the inbox takes:
 * - JPEG: some 20. 128 more if it were full of metadata, in segments of 64 KB, at most 255 for a
 *   colour profile, and four for each scan of a progressive picture, which has ten or so.
 * - PNG: 1,030 from libpng, which Android, the browsers and the app use (8 KB of pixels to a chunk),
 *   and 2,050 from FFmpeg, whose 4 KB are the least we know of. A chunk for each row of the tallest
 *   picture the worker takes, 4,096 pixels and interlaced, would be 7,680.
 * - WebP: six, with transparency, a colour profile and both kinds of metadata.
 */
const MAX_PARTS: Record<ImageKind, number> = { jpeg: 1024, png: 8192, webp: 1024 };

function ascii(bytes: Uint8Array, at: number, length: number): string {
  return String.fromCharCode(...bytes.subarray(at, at + length));
}

function concat(parts: Uint8Array[]): Uint8Array {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const p of parts) {
    out.set(p, at);
    at += p.length;
  }
  return out;
}

/** The container the magic bytes name, or null for anything else. */
export function sniff(bytes: Uint8Array): ImageKind | null {
  if (bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return "jpeg";
  if (bytes.length >= 8 && PNG_SIGNATURE.every((b, i) => bytes[i] === b)) return "png";
  if (bytes.length >= 12 && ascii(bytes, 0, 4) === "RIFF" && ascii(bytes, 8, 4) === "WEBP") return "webp";
  return null;
}

/** Strips every metadata block and reads the dimensions. Throws MediaError on anything else. */
export function stripMetadata(input: Uint8Array): StrippedImage {
  const kind = sniff(input);
  if (!kind) throw new MediaError("bad_type");
  const result = kind === "jpeg" ? stripJpeg(input) : kind === "png" ? stripPng(input) : stripWebp(input);
  if (!(result.width > 0 && result.height > 0)) throw new MediaError("corrupt");
  return { kind, ...KINDS[kind], ...result };
}

type Stripped = { width: number; height: number; bytes: Uint8Array };

// ---------------------------------------------------------------------------
// JPEG: markers FFxx; every segment but SOI, EOI, RSTn and TEM carries a two-byte length.
// Kept: frame and scan structure (C0-CF, DB-DF, DA). Dropped: APP1-APP15, COM and the reserved
// JPGn range (F0-FD), except that the orientation in the first EXIF block is rewritten alone, in
// a minimal APP1, where that block was. APP0 is kept only as a bare JFIF header with any embedded
// thumbnail cut away; anything else in APP0 (a JFXX thumbnail) goes. Entropy-coded data after SOS
// runs to the next marker that is not a stuffed FF00 or a restart marker, and anything after EOI
// goes too: that is where some phones append a second picture.
// ---------------------------------------------------------------------------
function jpegKeeps(marker: number): boolean {
  return (marker >= 0xc0 && marker <= 0xcf) || (marker >= 0xda && marker <= 0xdf);
}

function stripJpeg(b: Uint8Array): Stripped {
  const parts: Uint8Array[] = [b.subarray(0, 2)];
  let width = 0, height = 0;
  let exifSeen = false;
  let i = 2;
  let seen = 0;
  while (true) {
    if (++seen > MAX_PARTS.jpeg) throw new MediaError("corrupt");
    if (i + 1 >= b.length || b[i] !== 0xff) throw new MediaError("corrupt");
    // Fill bytes: any number of FF before a marker.
    while (i + 1 < b.length && b[i + 1] === 0xff) i++;
    const marker = b[i + 1];
    if (marker === 0xd9) {
      parts.push(b.subarray(i, i + 2));
      break;
    }
    if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7)) {
      parts.push(b.subarray(i, i + 2));
      i += 2;
      continue;
    }
    if (i + 4 > b.length) throw new MediaError("corrupt");
    const length = (b[i + 2] << 8) | b[i + 3];
    const end = i + 2 + length;
    if (length < 2 || end > b.length) throw new MediaError("corrupt");

    const isSof = marker >= 0xc0 && marker <= 0xcf && marker !== 0xc4 && marker !== 0xc8 && marker !== 0xcc;
    if (isSof) {
      if (length < 8) throw new MediaError("corrupt");
      height = (b[i + 5] << 8) | b[i + 6];
      width = (b[i + 7] << 8) | b[i + 8];
    }

    if (marker === 0xe0) {
      if (length >= 16 && ascii(b, i + 4, 5) === "JFIF\0") {
        // The JFIF header is 14 bytes of payload; Xthumbnail × Ythumbnail × 3 bytes follow it.
        const header = b.slice(i, i + 2 + 16);
        header[2] = 0;
        header[3] = 16;
        header[16] = 0;
        header[17] = 0;
        parts.push(header);
      }
    } else if (marker === 0xe1) {
      // Decoders read the first EXIF block, so only its orientation counts.
      if (!exifSeen && length >= 8 && ascii(b, i + 4, 6) === "Exif\0\0") {
        exifSeen = true;
        const orientation = exifOrientation(b, i + 10, end);
        if (orientation !== null && orientation >= 2 && orientation <= 8) parts.push(orientationSegment(orientation));
      }
    } else if (jpegKeeps(marker)) {
      parts.push(b.subarray(i, end));
    }
    i = end;

    if (marker === 0xda) {
      let j = i;
      while (j + 1 < b.length) {
        const next = b[j + 1];
        if (b[j] === 0xff && next !== 0x00 && next !== 0xff && !(next >= 0xd0 && next <= 0xd7)) break;
        j++;
      }
      if (j + 1 >= b.length) throw new MediaError("corrupt");
      parts.push(b.subarray(i, j));
      i = j;
    }
  }
  return { width, height, bytes: concat(parts) };
}

// The Orientation tag (0x0112) of IFD0 in the TIFF structure from `tiff` to `end`, or null when
// there is none or it cannot be read with certainty. A block that cannot be read only loses its
// orientation: it is dropped either way.
function exifOrientation(b: Uint8Array, tiff: number, end: number): number | null {
  if (tiff + 8 > end) return null;
  let little: boolean;
  if (b[tiff] === 0x49 && b[tiff + 1] === 0x49) little = true;
  else if (b[tiff] === 0x4d && b[tiff + 1] === 0x4d) little = false;
  else return null;
  const data = new DataView(b.buffer, b.byteOffset + tiff, end - tiff);
  if (data.getUint16(2, little) !== 42) return null;
  const ifd = data.getUint32(4, little);
  if (ifd < 8 || ifd + 2 > data.byteLength) return null;
  const count = data.getUint16(ifd, little);
  for (let k = 0; k < count; k++) {
    const entry = ifd + 2 + k * 12;
    if (entry + 12 > data.byteLength) return null;
    if (data.getUint16(entry, little) !== 0x0112) continue;
    if (data.getUint32(entry + 4, little) !== 1) return null;
    const type = data.getUint16(entry + 2, little);
    if (type === 3) return data.getUint16(entry + 8, little);
    if (type === 4) return data.getUint32(entry + 8, little);
    return null;
  }
  return null;
}

// An APP1 holding nothing but the orientation: "Exif\0\0", a big-endian TIFF header, IFD0 with
// one SHORT entry (tag 0x0112) and no next IFD. apps/mobile (lib/app/image_metadata.dart) writes
// the same bytes, so the block the phone wrote comes through as it was. The phone also keeps the
// ICC profile and Adobe's header, which this file still drops.
const ORIENTATION_TEMPLATE = [
  ...[0xff, 0xe1, 0x00, 0x22], // APP1, 34 bytes after the marker
  ...[0x45, 0x78, 0x69, 0x66, 0x00, 0x00], // Exif\0\0
  ...[0x4d, 0x4d, 0x00, 0x2a, 0x00, 0x00, 0x00, 0x08], // MM, 42, IFD0 at 8
  ...[0x00, 0x01], // one entry
  ...[0x01, 0x12, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01], // Orientation, SHORT, count 1
  ...[0x00, 0x00, 0x00, 0x00], // the value (set below) and padding
  ...[0x00, 0x00, 0x00, 0x00], // no next IFD
];
const ORIENTATION_VALUE_AT = 29;

function orientationSegment(orientation: number): Uint8Array {
  const segment = Uint8Array.from(ORIENTATION_TEMPLATE);
  segment[ORIENTATION_VALUE_AT] = orientation;
  return segment;
}

function isOrientationSegment(b: Uint8Array, at: number, end: number): boolean {
  if (end - at !== ORIENTATION_TEMPLATE.length || end > b.length) return false;
  for (let k = 0; k < ORIENTATION_TEMPLATE.length; k++) {
    if (k !== ORIENTATION_VALUE_AT && b[at + k] !== ORIENTATION_TEMPLATE[k]) return false;
  }
  const value = b[at + ORIENTATION_VALUE_AT];
  return value >= 2 && value <= 8;
}

// ---------------------------------------------------------------------------
// PNG: signature, then length (BE) · type · data · CRC chunks until IEND. An unknown critical
// chunk (upper-case first letter) cannot be dropped without breaking the image, so the file is
// refused; every ancillary chunk not on the keep list is dropped. Anything after IEND goes.
// ---------------------------------------------------------------------------
function stripPng(b: Uint8Array): Stripped {
  const view = new DataView(b.buffer, b.byteOffset, b.byteLength);
  const parts: Uint8Array[] = [b.subarray(0, 8)];
  let width = 0, height = 0;
  let i = 8;
  let seen = 0;
  while (true) {
    if (++seen > MAX_PARTS.png) throw new MediaError("corrupt");
    if (i + 12 > b.length) throw new MediaError("corrupt");
    const length = view.getUint32(i);
    const type = ascii(b, i + 4, 4);
    const end = i + 12 + length;
    if (end > b.length || !/^[A-Za-z]{4}$/.test(type)) throw new MediaError("corrupt");
    if (i === 8) {
      if (type !== "IHDR" || length !== 13) throw new MediaError("corrupt");
      width = view.getUint32(i + 8);
      height = view.getUint32(i + 12);
    }
    if (PNG_ANIMATION.has(type)) throw new MediaError("animated");
    if (PNG_KEEP.has(type)) parts.push(b.subarray(i, end));
    else if (type[0] === type[0].toUpperCase()) throw new MediaError("corrupt");
    i = end;
    if (type === "IEND") break;
  }
  return { width, height, bytes: concat(parts) };
}

// ---------------------------------------------------------------------------
// WebP: RIFF · size (LE) · WEBP, then fourcc · size (LE) · data chunks padded to even length.
// Only the image, alpha and colour-profile chunks are kept, the VP8X flags announcing EXIF and
// XMP are cleared, and the RIFF size is rewritten. Bytes past the RIFF size go.
// ---------------------------------------------------------------------------
function stripWebp(b: Uint8Array): Stripped {
  const view = new DataView(b.buffer, b.byteOffset, b.byteLength);
  const riffEnd = 8 + view.getUint32(4, true);
  if (riffEnd > b.length || riffEnd < 12) throw new MediaError("corrupt");
  const chunks: Uint8Array[] = [];
  let width = 0, height = 0;
  let image = false;
  let i = 12;
  let seen = 0;
  while (i < riffEnd) {
    if (++seen > MAX_PARTS.webp) throw new MediaError("corrupt");
    if (i + 8 > riffEnd) throw new MediaError("corrupt");
    const type = ascii(b, i, 4);
    const size = view.getUint32(i + 4, true);
    const end = i + 8 + size + (size & 1);
    if (end > riffEnd) throw new MediaError("corrupt");
    const at = i + 8;
    if (WEBP_ANIMATION.has(type)) throw new MediaError("animated");
    if (type === "VP8X") {
      if (size < 10) throw new MediaError("corrupt");
      if (b[at] & VP8X_ANIMATION_FLAG) throw new MediaError("animated");
      const chunk = b.slice(i, end);
      chunk[8] &= ~VP8X_METADATA_FLAGS;
      chunks.push(chunk);
      width = 1 + (b[at + 4] | (b[at + 5] << 8) | (b[at + 6] << 16));
      height = 1 + (b[at + 7] | (b[at + 8] << 8) | (b[at + 9] << 16));
    } else if (WEBP_KEEP.has(type)) {
      chunks.push(b.subarray(i, end));
      if (type === "VP8 ") {
        // Lossy key frame: a 3-byte frame tag, start code 9D 01 2A, then 14-bit width and height.
        if (size < 10 || b[at + 3] !== 0x9d || b[at + 4] !== 0x01 || b[at + 5] !== 0x2a) {
          throw new MediaError("corrupt");
        }
        if (!width) {
          width = view.getUint16(at + 6, true) & 0x3fff;
          height = view.getUint16(at + 8, true) & 0x3fff;
        }
        image = true;
      } else if (type === "VP8L") {
        // Lossless: signature 2F, then width-1 and height-1 as 14-bit little-endian fields.
        if (size < 5 || b[at] !== 0x2f) throw new MediaError("corrupt");
        if (!width) {
          const bits = view.getUint32(at + 1, true);
          width = (bits & 0x3fff) + 1;
          height = ((bits >>> 14) & 0x3fff) + 1;
        }
        image = true;
      }
    }
    i = end;
  }
  if (!image) throw new MediaError("corrupt");
  const body = concat(chunks);
  const header = new Uint8Array(12);
  header.set(b.subarray(0, 12));
  new DataView(header.buffer).setUint32(4, 4 + body.length, true);
  return { width, height, bytes: concat([header, body]) };
}

/**
 * The blocks still present that are not on the keep lists, by name. Empty for anything this
 * module produced; the worker checks it once more before a file is written. The limit on parts holds
 * here too: the walk ends there and names it (`png:parts`). This answers and never throws.
 */
export function metadataBlocks(input: Uint8Array): string[] {
  const kind = sniff(input);
  const found: string[] = [];
  let seen = 0;
  if (kind === "jpeg") {
    let i = 2;
    while (i + 3 < input.length && input[i] === 0xff) {
      if (++seen > MAX_PARTS.jpeg) return [...found, "jpeg:parts"];
      const m = input[i + 1];
      if (m === 0xda || m === 0xd9) break;
      const end = i + 2 + ((input[i + 2] << 8) | input[i + 3]);
      const allowed = m === 0xe0
        ? end - i === 18 && ascii(input, i + 4, 5) === "JFIF\0"
        : m === 0xe1
        ? isOrientationSegment(input, i, end)
        : jpegKeeps(m);
      if (!allowed) found.push(`jpeg:${m.toString(16)}`);
      i = end;
    }
  } else if (kind === "png") {
    const view = new DataView(input.buffer, input.byteOffset, input.byteLength);
    for (let i = 8; i + 8 <= input.length;) {
      if (++seen > MAX_PARTS.png) return [...found, "png:parts"];
      const type = ascii(input, i + 4, 4);
      if (!PNG_KEEP.has(type)) found.push(`png:${type}`);
      i += 12 + view.getUint32(i);
    }
  } else if (kind === "webp") {
    const view = new DataView(input.buffer, input.byteOffset, input.byteLength);
    for (let i = 12; i + 8 <= input.length;) {
      if (++seen > MAX_PARTS.webp) return [...found, "webp:parts"];
      const type = ascii(input, i, 4);
      const size = view.getUint32(i + 4, true);
      if (!WEBP_KEEP.has(type)) found.push(`webp:${type.trim()}`);
      if (type === "VP8X" && (input[i + 8] & VP8X_METADATA_FLAGS) !== 0) found.push("webp:VP8X-flags");
      i += 8 + size + (size & 1);
    }
  }
  return found;
}
