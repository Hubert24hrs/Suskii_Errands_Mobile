import { assert, assertEquals, assertThrows } from "@std/assert";
import images from "./testdata/images.json" with { type: "json" };
import { MediaError, metadataBlocks, sniff, stripMetadata } from "./strip_metadata.ts";

function image(name: keyof typeof images): Uint8Array {
  return Uint8Array.from(atob(images[name]), (c) => c.charCodeAt(0));
}

function contains(haystack: Uint8Array, needle: string): boolean {
  const n = new TextEncoder().encode(needle);
  outer: for (let i = 0; i + n.length <= haystack.length; i++) {
    for (let j = 0; j < n.length; j++) if (haystack[i + j] !== n[j]) continue outer;
    return true;
  }
  return false;
}

/** Every string a phone's metadata put in the fixtures; none may survive. */
const LEAKS = [
  "Exif",
  "GPS",
  "http://ns.adobe.com",
  "xpacket",
  "PhoneMaker",
  "PhoneModel",
  "2026:11:20",
  "Admiralty",
  "Bode Thomas",
  "6.5244",
  "tEXt",
  "zTXt",
  "iTXt",
  "eXIf",
  "tIME",
  "EXIF",
  "XMP ",
];

function assertNoLeaks(bytes: Uint8Array) {
  for (const leak of LEAKS) assert(!contains(bytes, leak), `"${leak}" survived`);
}

Deno.test("the fixtures really do carry metadata", () => {
  assertEquals(metadataBlocks(image("gps_exif.jpg")), ["jpeg:e1", "jpeg:e1", "jpeg:fe"]);
  assertEquals(metadataBlocks(image("text_chunks.png")), [
    "png:tEXt",
    "png:iTXt",
    "png:zTXt",
    "png:eXIf",
    "png:tIME",
  ]);
  assertEquals(metadataBlocks(image("xmp_exif.webp")), ["webp:VP8X-flags", "webp:EXIF", "webp:XMP"]);
  assert(contains(image("gps_exif.jpg"), "GPS") || contains(image("gps_exif.jpg"), "Exif"));
});

Deno.test("JPEG: EXIF with GPS, XMP and the comment are gone; the scan is untouched", () => {
  const input = image("gps_exif.jpg");
  const out = stripMetadata(input);
  assertEquals([out.kind, out.mime, out.extension, out.width, out.height], [
    "jpeg",
    "image/jpeg",
    "jpg",
    400,
    320,
  ]);
  assertEquals(metadataBlocks(out.bytes), []);
  assertNoLeaks(out.bytes);
  // The entropy-coded scan, SOS to EOI, is byte-for-byte what the camera wrote.
  const sos = (b: Uint8Array) => b.findIndex((v, i) => v === 0xff && b[i + 1] === 0xda);
  assertEquals(out.bytes.subarray(sos(out.bytes)), input.subarray(sos(input)));
  // Still a JPEG with its JFIF header first.
  assertEquals([...out.bytes.subarray(0, 4)], [0xff, 0xd8, 0xff, 0xe0]);
  assertEquals(stripMetadata(out.bytes).bytes, out.bytes, "stripping is idempotent");
});

Deno.test("JPEG: an embedded JFIF thumbnail and bytes after EOI are dropped", () => {
  const input = image("gps_exif.jpg");
  const app0 = input.subarray(2, 2 + 18);
  // Rebuild APP0 with a 1×1 thumbnail (3 bytes of RGB) and append a second picture after EOI.
  const withThumb = new Uint8Array([...app0.subarray(0, 16), 1, 1, 0xaa, 0xbb, 0xcc]);
  withThumb[3] = 16 + 3;
  const trailer = new TextEncoder().encode("SECOND-PICTURE");
  const crafted = new Uint8Array([...input.subarray(0, 2), ...withThumb, ...input.subarray(20), ...trailer]);
  const out = stripMetadata(crafted);
  assert(!contains(out.bytes, "SECOND-PICTURE"));
  // SOI (2) + marker and length (4) + "JFIF\0" (5) + version, units and densities (7).
  assertEquals([out.bytes[18], out.bytes[19]], [0, 0], "Xthumbnail and Ythumbnail are zero");
  assertEquals(out.bytes, stripMetadata(input).bytes, "only the thumbnail and the trailer differed, and both are gone");
  assertEquals((out.bytes[4] << 8) | out.bytes[5], 16);
  assertEquals([...out.bytes.subarray(-2)], [0xff, 0xd9]);
});

Deno.test("PNG: tEXt, zTXt, iTXt, eXIf and tIME are gone; IHDR and IDAT are untouched", () => {
  const input = image("text_chunks.png");
  const out = stripMetadata(input);
  assertEquals([out.kind, out.mime, out.extension, out.width, out.height], [
    "png",
    "image/png",
    "png",
    240,
    200,
  ]);
  assertEquals(metadataBlocks(out.bytes), []);
  assertNoLeaks(out.bytes);
  const chunk = (b: Uint8Array, type: string) => {
    const at = b.findIndex((_, i) => String.fromCharCode(...b.subarray(i + 4, i + 8)) === type);
    const length = new DataView(b.buffer, b.byteOffset).getUint32(at);
    return b.subarray(at, at + 12 + length);
  };
  assertEquals(chunk(out.bytes, "IHDR"), chunk(input, "IHDR"));
  assertEquals(chunk(out.bytes, "IDAT"), chunk(input, "IDAT"), "the pixels, CRC included, as written");
  assertEquals(String.fromCharCode(...out.bytes.subarray(-8, -4)), "IEND");
});

Deno.test("WebP: EXIF and XMP chunks are gone, VP8X stops announcing them, the RIFF size is right", () => {
  const input = image("xmp_exif.webp");
  const out = stripMetadata(input);
  assertEquals([out.kind, out.mime, out.extension, out.width, out.height], [
    "webp",
    "image/webp",
    "webp",
    360,
    400,
  ]);
  assertEquals(metadataBlocks(out.bytes), []);
  assertNoLeaks(out.bytes);
  const view = new DataView(out.bytes.buffer, out.bytes.byteOffset);
  assertEquals(view.getUint32(4, true), out.bytes.length - 8);
  assertEquals(out.bytes[20] & 0x0c, 0, "the EXIF and XMP flags are cleared");
  const vp8 = (b: Uint8Array) =>
    b.subarray(b.findIndex((_, i) => String.fromCharCode(...b.subarray(i, i + 4)) === "VP8 "));
  assertEquals(vp8(out.bytes), vp8(input).subarray(0, vp8(out.bytes).length), "the frame is untouched");
});

Deno.test("WebP: a lossless image with no metadata comes out as it went in", () => {
  const input = image("plain_lossless.webp");
  const out = stripMetadata(input);
  assertEquals([out.width, out.height], [320, 400]);
  assertEquals(out.bytes, input);
});

Deno.test("anything that is not one of the three containers is refused", () => {
  const cases: [Uint8Array, string][] = [
    [new TextEncoder().encode("<svg xmlns='http://www.w3.org/2000/svg'/>"), "bad_type"],
    [new TextEncoder().encode("GIF89a........"), "bad_type"],
    [new Uint8Array([0x25, 0x50, 0x44, 0x46, 0x2d]), "bad_type"],
    [new Uint8Array([]), "bad_type"],
  ];
  for (const [bytes, reason] of cases) {
    const error = assertThrows(() => stripMetadata(bytes), MediaError);
    assertEquals(error.reason, reason);
  }
  assertEquals(sniff(image("gps_exif.jpg")), "jpeg");
});

Deno.test("a truncated or malformed container is refused, never passed through", () => {
  for (const name of ["gps_exif.jpg", "text_chunks.png", "xmp_exif.webp"] as const) {
    const input = image(name);
    const error = assertThrows(() => stripMetadata(input.subarray(0, Math.floor(input.length / 2))), MediaError);
    assertEquals(error.reason, "corrupt", name);
  }
  // A JPEG segment whose length runs past the end of the file.
  const jpeg = image("gps_exif.jpg").slice();
  jpeg[4] = 0xff;
  jpeg[5] = 0xff;
  assertEquals(assertThrows(() => stripMetadata(jpeg), MediaError).reason, "corrupt");
  // A PNG with an unknown critical chunk cannot be repaired by dropping it.
  const png = image("text_chunks.png").slice();
  const at = png.findIndex((_, i) => String.fromCharCode(...png.subarray(i, i + 4)) === "tEXt");
  png.set(new TextEncoder().encode("ZZZZ"), at);
  assertEquals(assertThrows(() => stripMetadata(png), MediaError).reason, "corrupt");
});

Deno.test("animation is refused: a moderator approves the frame they see", () => {
  const webp = image("xmp_exif.webp").slice();
  webp[20] |= 0x02;
  assertEquals(assertThrows(() => stripMetadata(webp), MediaError).reason, "animated");
  const png = image("text_chunks.png").slice();
  const at = png.findIndex((_, i) => String.fromCharCode(...png.subarray(i, i + 4)) === "tIME");
  png.set(new TextEncoder().encode("acTL"), at);
  assertEquals(assertThrows(() => stripMetadata(png), MediaError).reason, "animated");
});

// ---------------------------------------------------------------------------
// JPEG orientation: the one EXIF value that survives.
// ---------------------------------------------------------------------------

function join(...parts: ArrayLike<number>[]): Uint8Array {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const p of parts) {
    out.set(p, at);
    at += p.length;
  }
  return out;
}

function segment(marker: number, payload: ArrayLike<number>): Uint8Array {
  const length = payload.length + 2;
  return join([0xff, marker, length >> 8, length & 0xff], payload);
}

/** The block the stripper writes for an orientation, byte for byte. apps/mobile writes the same. */
function orientationBlock(value: number): Uint8Array {
  return new Uint8Array([
    ...[0xff, 0xe1, 0x00, 0x22], // APP1, 34 bytes after the marker
    ...[0x45, 0x78, 0x69, 0x66, 0x00, 0x00], // Exif\0\0
    ...[0x4d, 0x4d, 0x00, 0x2a, 0x00, 0x00, 0x00, 0x08], // big-endian TIFF, IFD0 at 8
    ...[0x00, 0x01, 0x01, 0x12, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01], // one entry: Orientation, SHORT, 1
    ...[0x00, value, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00], // the value, then no next IFD
  ]);
}

/** An EXIF block as a camera writes one: the maker, the orientation unless null, and a GPS IFD. */
function exifBlock(little: boolean, orientation: number | null, type: 3 | 4 = 3): Uint8Array {
  const maker = new TextEncoder().encode("PhoneMaker\0");
  const entries = orientation === null ? 2 : 3;
  const gps = 8 + 2 + entries * 12 + 4;
  const makerAt = gps + 2 + 12 + 4;
  const tiff = new Uint8Array(makerAt + maker.length);
  const v = new DataView(tiff.buffer);
  tiff.set(little ? [0x49, 0x49] : [0x4d, 0x4d]);
  v.setUint16(2, 42, little);
  v.setUint32(4, 8, little);
  v.setUint16(8, entries, little);
  let at = 10;
  const entry = (tag: number, kind: number, count: number, value: number) => {
    v.setUint16(at, tag, little);
    v.setUint16(at + 2, kind, little);
    v.setUint32(at + 4, count, little);
    if (kind === 3) v.setUint16(at + 8, value, little);
    else v.setUint32(at + 8, value, little);
    at += 12;
  };
  entry(0x010f, 2, maker.length, makerAt); // Make
  if (orientation !== null) entry(0x0112, type, 1, orientation);
  entry(0x8825, 4, 1, gps); // the GPS IFD
  v.setUint16(gps, 1, little);
  v.setUint16(gps + 2, 0x0001, little); // GPSLatitudeRef, ASCII, "N"
  v.setUint16(gps + 4, 2, little);
  v.setUint32(gps + 6, 2, little);
  tiff.set([0x4e, 0x00], gps + 10);
  tiff.set(maker, makerAt);
  return segment(0xe1, join(new TextEncoder().encode("Exif\0\0"), tiff));
}

/** Every APP1 segment before the scan, in order. */
function app1Segments(jpeg: Uint8Array): number[][] {
  const found: number[][] = [];
  for (let i = 2; i + 3 < jpeg.length && jpeg[i] === 0xff && jpeg[i + 1] !== 0xda;) {
    const end = i + 2 + ((jpeg[i + 2] << 8) | jpeg[i + 3]);
    if (jpeg[i + 1] === 0xe1) found.push([...jpeg.subarray(i, end)]);
    i = end;
  }
  return found;
}

const CLEAN = stripMetadata(image("gps_exif.jpg")).bytes;
// SOI and the bare JFIF header; then the frame, the scan and EOI.
const HEAD = CLEAN.subarray(0, 20);
const BODY = CLEAN.subarray(20);
const jpegWith = (...segments: Uint8Array[]) => join(HEAD, ...segments, BODY);

Deno.test("JPEG: the orientation survives alone in a block of its own; GPS, the maker and the rest go", () => {
  const fixture = image("gps_exif.jpg");
  const input = join(fixture.subarray(0, 20), exifBlock(false, 6), fixture.subarray(20));
  const out = stripMetadata(input);
  assertEquals(out.bytes, jpegWith(orientationBlock(6)));
  assertEquals(metadataBlocks(out.bytes), []);
  for (const leak of LEAKS.filter((l) => l !== "Exif")) assert(!contains(out.bytes, leak), `"${leak}" survived`);
  assertEquals([out.width, out.height], [400, 320], "the stored pixels, which the size rules measure");
  assertEquals(stripMetadata(out.bytes).bytes, out.bytes, "stripping twice changes nothing");
});

Deno.test("JPEG: the orientation is read in either byte order, and only 2-8 are kept", () => {
  for (const little of [true, false]) {
    for (let orientation = 0; orientation <= 9; orientation++) {
      const out = stripMetadata(jpegWith(exifBlock(little, orientation))).bytes;
      const expected = orientation >= 2 && orientation <= 8 ? [[...orientationBlock(orientation)]] : [];
      assertEquals(app1Segments(out), expected, `${little ? "II" : "MM"} ${orientation}`);
    }
  }
});

Deno.test("JPEG: an orientation written as a LONG is read too", () => {
  for (const little of [true, false]) {
    assertEquals(app1Segments(stripMetadata(jpegWith(exifBlock(little, 8, 4))).bytes), [[...orientationBlock(8)]]);
  }
});

Deno.test("JPEG: no orientation tag, no block", () => {
  const out = stripMetadata(jpegWith(exifBlock(false, null))).bytes;
  assertEquals(out, CLEAN);
  assert(!contains(out, "Exif"));
});

Deno.test("JPEG: an EXIF block that cannot be read loses its orientation, not the picture", () => {
  const exif = exifBlock(false, 6);
  const badOrder = exif.slice();
  badOrder.set([0x58, 0x58], 10);
  const badMagic = exif.slice();
  badMagic[13] = 43;
  const badOffset = exif.slice();
  badOffset.set([0, 0, 9, 0], 14);
  const cut = segment(0xe1, exif.subarray(4, 24));
  for (const broken of [badOrder, badMagic, badOffset, cut]) {
    assertEquals(stripMetadata(jpegWith(broken)).bytes, CLEAN);
  }
});

Deno.test("JPEG: only the first EXIF block counts, as for a decoder", () => {
  const out = stripMetadata(jpegWith(exifBlock(false, 3), exifBlock(true, 6))).bytes;
  assertEquals(app1Segments(out), [[...orientationBlock(3)]]);
});

Deno.test("the check after stripping accepts the orientation block and nothing that only resembles it", () => {
  assertEquals(metadataBlocks(jpegWith(orientationBlock(6))), []);
  for (const value of [0, 1, 9]) assertEquals(metadataBlocks(jpegWith(orientationBlock(value))), ["jpeg:e1"]);
  const longer = segment(0xe1, join(orientationBlock(6).subarray(4), [0]));
  const otherTag = orientationBlock(6);
  otherTag[21] = 0x10; // 0x0110, the camera model
  for (const block of [longer, otherTag]) assertEquals(metadataBlocks(jpegWith(block)), ["jpeg:e1"]);
  // A JFIF header is 14 bytes of payload. This one carries 270, and its length's low byte still reads 16.
  const jfif = segment(0xe0, join(new TextEncoder().encode("JFIF\0"), new Uint8Array(265)));
  assertEquals(metadataBlocks(join(HEAD.subarray(0, 2), jfif, BODY)), ["jpeg:e0"]);
});

// ---------------------------------------------------------------------------
// How many parts a file may have. The limits stand here as numbers, not taken from the code: they were
// chosen from what encoders write (see MAX_PARTS), so changing one is a decision about real pictures.
// ---------------------------------------------------------------------------

const text = (s: string) => new TextEncoder().encode(s);
const word = (n: number) => [n >>> 24, (n >>> 16) & 0xff, (n >>> 8) & 0xff, n & 0xff];

function times(count: number, unit: ArrayLike<number>): Uint8Array {
  const out = new Uint8Array(count * unit.length);
  for (let i = 0; i < count; i++) out.set(unit, i * unit.length);
  return out;
}

/** A PNG chunk. Its checksum is zero: nothing here reads it. */
const chunk = (type: string, data: ArrayLike<number> = []) => join(word(data.length), text(type), data, word(0));
/** A WebP chunk with an even number of bytes. */
const fourcc = (type: string, data: ArrayLike<number> = []) => join(text(type), word(data.length).reverse(), data);

/** A JPEG of three parts (the frame, the scan, the end) and whatever is put before the frame or after the scan. */
function jpeg(more: { before?: ArrayLike<number>; scan?: ArrayLike<number>; after?: ArrayLike<number> } = {}) {
  const { before = [], scan = [0x55], after = [] } = more;
  const frame = segment(0xc0, [8, 400 >> 8, 400 & 0xff, 320 >> 8, 320 & 0xff, 1, 1, 0x11, 0]);
  return join([0xff, 0xd8], before, frame, segment(0xda, [1, 1, 0, 0, 63, 0]), scan, after, [0xff, 0xd9]);
}

/** A PNG of three parts (IHDR, IDAT, IEND) and whatever is put between the first two. */
function png(before: ArrayLike<number> = []) {
  const header = chunk("IHDR", [...word(320), ...word(400), 8, 2, 0, 0, 0]);
  return join([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a], header, before, chunk("IDAT", [0x55]), chunk("IEND"));
}

/** A WebP of one part, the picture, and whatever is put after it. */
function webp(after: ArrayLike<number> = []) {
  const body = join(text("WEBP"), fourcc("VP8L", [0x2f, 0x3f, 0xc1, 0x63, 0, 0]), after);
  return join(text("RIFF"), word(body.length).reverse(), body);
}

const JPEG_LIMIT = 1024;
const PNG_LIMIT = 8192;
const WEBP_LIMIT = 1024;

/** What is counted: the most that fit beside the picture's own parts, one of them, and whether it is kept. */
const PARTS: [string, (more: Uint8Array) => Uint8Array, number, ArrayLike<number>, boolean][] = [
  ["JPEG, a table", (more) => jpeg({ before: more }), JPEG_LIMIT - 3, [0xff, 0xc4, 0, 2], true],
  ["JPEG, a comment", (more) => jpeg({ before: more }), JPEG_LIMIT - 3, [0xff, 0xfe, 0, 2], false],
  ["JPEG, a marker without a length", (more) => jpeg({ after: more }), JPEG_LIMIT - 3, [0xff, 0x01], true],
  ["JPEG, a scan", (more) => jpeg({ after: more }), JPEG_LIMIT - 3, [0xff, 0xda, 0, 2, 0x55], true],
  ["PNG, pixels", png, PNG_LIMIT - 3, chunk("IDAT"), true],
  ["PNG, text", png, PNG_LIMIT - 3, chunk("tEXt"), false],
  ["WebP, a colour profile", webp, WEBP_LIMIT - 1, fourcc("ICCP"), true],
  ["WebP, metadata", webp, WEBP_LIMIT - 1, fourcc("EXIF"), false],
];

Deno.test("a file in as many parts as the limit allows comes out as ever, and with one more it is refused", () => {
  for (const [name, picture, most, part, kept] of PARTS) {
    const input = picture(times(most, part));
    const out = stripMetadata(input);
    assertEquals([out.width, out.height], [320, 400], name);
    assertEquals(out.bytes, kept ? input : picture(new Uint8Array()), name);
    assertEquals(metadataBlocks(out.bytes), [], name);
    const error = assertThrows(() => stripMetadata(picture(times(most + 1, part))), MediaError, undefined, name);
    assertEquals(error.reason, "corrupt", name);
  }
});

Deno.test("the walk ends at the limit, not at the end of the file", () => {
  for (const [name, picture, most, part, kept] of PARTS) {
    if (!kept) continue;
    const input = picture(times(5 * most, part));
    // Each part that is kept is cut out of the file, so the last cut tells how far the walk came.
    let furthest = 0;
    const cut = input.subarray.bind(input);
    input.subarray = (from, to = input.length) => {
      furthest = Math.max(furthest, to);
      return cut(from, to);
    };
    assertThrows(() => stripMetadata(input), MediaError, undefined, name);
    const [least, enough] = [most * part.length, picture(times(most + 1, part)).length];
    assert(furthest >= least && furthest <= enough, `${name}: ${furthest} is not within ${least} and ${enough}`);
  }
  // An animation says so in its first parts, so one with many frames is still refused as an animation.
  for (const input of [png(times(20_000, chunk("fcTL"))), webp(times(20_000, fourcc("ANMF")))]) {
    assertEquals(assertThrows(() => stripMetadata(input), MediaError).reason, "animated");
  }
});

Deno.test("restart markers in a scan, fill bytes and whatever follows the end are no parts", () => {
  const many = 10_000;
  const restarts = [0, 1, 2, 3, 4, 5, 6, 7].flatMap((n) => [0x55, 0xff, 0xd0 + n]);
  const inScan = jpeg({ scan: times(many / 8, restarts) });
  assertEquals(stripMetadata(inScan).bytes, inScan);
  assertEquals(stripMetadata(jpeg({ before: times(many, [0xff]) })).bytes, jpeg());
  assertEquals(stripMetadata(join(jpeg(), times(many, [0xff, 0xfe, 0, 2]))).bytes, jpeg());
  assertEquals(stripMetadata(join(png(), times(many, chunk("tEXt")))).bytes, png());
  assertEquals(stripMetadata(join(webp(), times(many, fourcc("EXIF")))).bytes, webp());
});

Deno.test("what encoders write stays below the limit, in files as large as the inbox takes", () => {
  const same = (a: Uint8Array, b: Uint8Array) => a.length === b.length && a.every((v, i) => v === b[i]);
  // FFmpeg puts 4 KB of pixels into a chunk, the least of any common encoder.
  const smallChunks = png(times(2040, chunk("IDAT", new Uint8Array(4096).fill(0x55))));
  // A chunk for every row of the tallest picture the worker takes, in the seven passes of an interlaced one.
  const chunkPerRow = png(times(3 * 512 + 2 * 1024 + 2 * 2048, chunk("IDAT", [0x55])));
  for (const input of [smallChunks, chunkPerRow]) assert(same(stripMetadata(input).bytes, input));

  // A progressive picture of 100 scans, each with its tables, behind 8 MB of metadata in full segments
  // and a colour profile in the most pieces it can have.
  const scan = join(times(3, segment(0xc4, [0])), segment(0xda, [1, 1, 0, 0, 63, 0]), [0x55]);
  const metadata = times(127, segment(0xe1, new Uint8Array(65533)));
  const profile = times(255, segment(0xe2, text("ICC_PROFILE\0")));
  const progressive = stripMetadata(jpeg({ before: join(metadata, profile), after: times(99, scan) }));
  assertEquals(progressive.bytes, jpeg({ after: times(99, scan) }));
});

Deno.test("the check after stripping ends at the limit too, and answers rather than fails", () => {
  const many = 20_000;
  assertEquals(metadataBlocks(jpeg({ before: times(many, [0xff, 0xc4, 0, 2]) })), ["jpeg:parts"]);
  assertEquals(metadataBlocks(png(times(many, chunk("IDAT")))), ["png:parts"]);
  assertEquals(metadataBlocks(webp(times(many, fourcc("ICCP")))), ["webp:parts"]);
  // After a marker without a length the check may go on anywhere in the file, the scan included, so it
  // counts for itself. What it names there is refused, as ever.
  for (const shift of [0, 1, 2, 3]) {
    const scan = join(times(shift, [0x55]), times(many, [0xff, 0x00, 0x00, 0x02]));
    const left = metadataBlocks(stripMetadata(jpeg({ before: [0xff, 0x01], scan })).bytes);
    assert(left.length > 0 && left.length <= JPEG_LIMIT + 1, `${left.length} blocks named`);
  }
});
