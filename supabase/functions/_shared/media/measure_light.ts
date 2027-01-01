// How much light there was on a picture, measured on the small copy the app uploads beside a Meet
// photo (ADR-0073). The rule is the app's own (`photos.quality`): what the brightest 1 % of the
// whole picture reach, never an average, which would say how light the people on it are. This file
// only measures; the database says what the numbers mean and counts them.
//
// The app writes that copy itself, 320 by 400: a PNG with 8 bits a channel that is not interlaced.
// Nothing else is measured. A JPEG or a WebP would need a library and much more processor time than
// a run of the worker has.

import { sniff } from "./strip_metadata.ts";

export type Light = {
  /** From 0 to 255: what the brightest 1 % of the pixels reach. */
  light: number;
  /** How many percent of the pixels are at 250 or more, to one decimal. */
  white: number;
};

/** Under this many pixels a side the rule says nothing. */
const MIN_SIDE = 64;
/** Above any small copy the worker takes. It also bounds what is unpacked, whatever the file says. */
const MAX_SIDE = 512;
/** The app's encoder writes 8 KB to a chunk, so its largest small copy has some 65. Each costs a call. */
const MAX_CHUNKS = 256;
/**
 * How many bytes are unpacked at a time. What one piece holds comes out whole, and can be a thousand
 * times as large: 64 KB of a file somebody made for that would fill 64 MB of the worker's memory.
 */
const PIECE = 4096;

/** Null when the picture cannot be measured, or not before `until` (`performance.now()`). Never throws. */
export async function measureLight(picture: Uint8Array, until = Infinity): Promise<Light | null> {
  try {
    return await measure(picture, until);
  } catch {
    return null;
  }
}

async function measure(b: Uint8Array, until: number): Promise<Light | null> {
  if (sniff(b) !== "png") return null;
  const view = new DataView(b.buffer, b.byteOffset, b.byteLength);
  // IHDR comes first: width, height, bits a channel, colour type, compression, filter, interlacing.
  const [width, height] = [view.getUint32(16), view.getUint32(20)];
  if ([width, height].some((side) => side < MIN_SIDE || side > MAX_SIDE)) return null;
  const [bits, colour, , , interlaced] = b.subarray(24, 29);
  const channels = colour === 2 ? 3 : colour === 6 ? 4 : 0;
  if (bits !== 8 || channels === 0 || interlaced !== 0) return null;

  const data: Uint8Array<ArrayBuffer>[] = [];
  let chunks = 0;
  for (let i = 8; i + 8 <= b.length;) {
    if (++chunks > MAX_CHUNKS) return null;
    const [length, type] = [view.getUint32(i), String.fromCharCode(...b.subarray(i + 4, i + 8))];
    if (type === "IDAT") data.push(b.subarray(i + 8, i + 8 + length) as Uint8Array<ArrayBuffer>);
    i += 12 + length;
  }
  // Each row is one byte that names its filter, and then its pixels.
  const row = 1 + width * channels;
  const pixels = await unpacked(data, row * height, until);
  if (!pixels || !unfiltered(pixels, row, channels)) return null;

  const seen = new Uint32Array(256);
  for (let start = 1; start < pixels.length; start += row) {
    for (let p = start; p < start + row - 1; p += channels) {
      seen[(0.299 * pixels[p] + 0.587 * pixels[p + 1] + 0.114 * pixels[p + 2] + 0.5) | 0]++;
    }
  }
  const all = width * height;
  let [left, light] = [Math.ceil(all * 0.01), 255];
  while (light > 0 && (left -= seen[light]) > 0) light--;
  const white = seen.subarray(250).reduce((sum, n) => sum + n, 0);
  return { light, white: Math.round(1000 * white / all) / 10 };
}

/** The clock is looked at before each piece: how long a file takes to unpack does not follow from its size. */
function* pieces(data: Uint8Array<ArrayBuffer>[], until: number) {
  for (const part of data) {
    for (let i = 0; i < part.length; i += PIECE) {
      if (performance.now() >= until) throw new Error("out of time");
      yield part.subarray(i, i + PIECE);
    }
  }
}

/** The pixels as they were packed, or null when there are not exactly `size` bytes of them. */
async function unpacked(data: Uint8Array<ArrayBuffer>[], size: number, until: number): Promise<Uint8Array | null> {
  const out = new Uint8Array(size);
  let at = 0;
  const packed = ReadableStream.from(pieces(data, until));
  for await (const piece of packed.pipeThrough(new DecompressionStream("deflate"))) {
    if (at + piece.length > size) return null;
    out.set(piece, at);
    at += piece.length;
  }
  return at === size ? out : null;
}

/** Undoes the filters in place (PNG specification, section 9). A `Uint8Array` keeps the lowest eight bits, as it asks. */
function unfiltered(b: Uint8Array, row: number, channels: number): boolean {
  for (let start = 0; start < b.length; start += row) {
    const filter = b[start];
    if (filter > 4) return false;
    if (filter === 0) continue;
    for (let i = start + 1; i < start + row; i++) {
      const left = i - channels > start ? b[i - channels] : 0;
      const up = start > 0 ? b[i - row] : 0;
      if (filter === 1) b[i] += left;
      else if (filter === 2) b[i] += up;
      else if (filter === 3) b[i] += (left + up) >> 1;
      else b[i] += nearest(left, up, start > 0 && i - channels > start ? b[i - row - channels] : 0);
    }
  }
  return true;
}

/** Of the pixel to the left, the one above and the one between them, the one the filter calls Paeth names. */
function nearest(left: number, up: number, corner: number): number {
  const guess = left + up - corner;
  const toLeft = Math.abs(guess - left);
  const toUp = Math.abs(guess - up);
  const toCorner = Math.abs(guess - corner);
  return toLeft <= toUp && toLeft <= toCorner ? left : toUp <= toCorner ? up : corner;
}
