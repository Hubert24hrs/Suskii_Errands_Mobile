import { assert, assertEquals } from "@std/assert";
import { measureLight } from "./measure_light.ts";
import images from "./testdata/images.json" with { type: "json" };

type Pixel = readonly number[];
const bytes = (name: keyof typeof images) => Uint8Array.from(atob(images[name]), (c) => c.charCodeAt(0));

async function deflated(raw: Uint8Array): Promise<Uint8Array> {
  const packed = new Blob([raw as Uint8Array<ArrayBuffer>]).stream().pipeThrough(new CompressionStream("deflate"));
  return new Uint8Array(await new Response(packed).arrayBuffer());
}

function chunk(type: string, data: Uint8Array): number[] {
  const size = new Uint8Array(4);
  new DataView(size.buffer).setUint32(0, data.length);
  // The checksum is left at zero: nobody here looks at it.
  return [...size, ...new TextEncoder().encode(type), ...data, 0, 0, 0, 0];
}

type Shape = {
  filter?: (row: number) => number;
  header?: Partial<{ bits: number; colour: number; interlaced: number }>;
  pieces?: number;
  data?: (packed: Uint8Array) => Uint8Array;
};

/** A PNG with these pixels, each row packed with the filter it is given (0 to 4 in turn). */
async function png(width: number, height: number, pixel: (x: number, y: number) => Pixel, shape: Shape = {}) {
  const channels = pixel(0, 0).length;
  const plain = Array.from(
    { length: height },
    (_, y) => Array.from({ length: width }, (_, x) => pixel(x, y)).flat(),
  );
  const rows = plain.map((row, y) => {
    const filter = shape.filter ? shape.filter(y) : y % 5;
    const packed = row.map((value, i) => {
      const [left, up, corner] = [row[i - channels] ?? 0, plain[y - 1]?.[i] ?? 0, plain[y - 1]?.[i - channels] ?? 0];
      const guess = left + up - corner;
      const paeth = [left, up, corner].reduce((a, b) => Math.abs(guess - b) < Math.abs(guess - a) ? b : a);
      return value - [0, left, up, Math.floor((left + up) / 2), paeth, 0][filter];
    });
    return [filter, ...packed];
  });
  const header = new Uint8Array(13);
  new DataView(header.buffer).setUint32(0, width);
  new DataView(header.buffer).setUint32(4, height);
  const { bits = 8, colour = channels === 4 ? 6 : 2, interlaced = 0 } = shape.header ?? {};
  header.set([bits, colour, 0, 0, interlaced], 8);
  const packed = await deflated(Uint8Array.from(rows.flat(), (v) => v & 255));
  const data = shape.data ? shape.data(packed) : packed;
  const each = Math.ceil(data.length / (shape.pieces ?? 1));
  return Uint8Array.from([
    ...[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a],
    ...chunk("IHDR", header),
    ...Array.from({ length: shape.pieces ?? 1 }, (_, i) => chunk("IDAT", data.subarray(i * each, (i + 1) * each)))
      .flat(),
    ...chunk("IEND", new Uint8Array()),
  ]);
}

const grey = (value: number): Pixel => [value, value, value, 255];
/** Dark all over, but for the first `lit` pixels. */
const lamp = (lit: number, value: number, rest = 40) => (x: number, y: number) =>
  grey(y * 100 + x < lit ? value : rest);
/** Every value by chance, the same each time, so that nothing of it can be packed. */
const noise = () => {
  let last = 1;
  const next = () => (last = (last * 48271) % 2147483647) & 255;
  return (): Pixel => [next(), next(), next(), next()];
};

Deno.test("the light is what the brightest hundredth of the pixels reach", async () => {
  // 10,000 pixels, so a hundredth is 100.
  assertEquals(await measureLight(await png(100, 100, lamp(100, 200))), { light: 200, white: 0 });
  assertEquals(await measureLight(await png(100, 100, lamp(99, 200))), { light: 40, white: 0 });
  assertEquals(await measureLight(await png(100, 100, () => grey(0))), { light: 0, white: 0 });
  assertEquals(await measureLight(await png(100, 100, () => grey(255))), { light: 255, white: 100 });
});

Deno.test("white is the share of pixels at 250 or more", async () => {
  assertEquals(await measureLight(await png(100, 100, lamp(3005, 250))), { light: 250, white: 30.1 });
  assertEquals(await measureLight(await png(100, 100, lamp(3000, 250))), { light: 250, white: 30 });
  assertEquals(await measureLight(await png(100, 100, lamp(3005, 249))), { light: 249, white: 0 });
});

Deno.test("a colour counts for what the eye sees of it, and transparency not at all", async () => {
  const colours = [[[255, 0, 0], 76], [[0, 255, 0], 150], [[0, 0, 255], 29], [[200, 150, 100], 159]] as const;
  for (const [colour, light] of colours) {
    assertEquals(await measureLight(await png(64, 64, () => colour)), { light, white: 0 }, String(colour));
    assertEquals(await measureLight(await png(64, 64, () => [...colour, 0])), { light, white: 0 }, String(colour));
  }
});

Deno.test("each of the five ways to pack a row is undone, with and without transparency", async () => {
  // Every value and every step between neighbours, so that sums and differences pass 255 and 0.
  const busy = (x: number, y: number): Pixel => [(x * 37 + y * 11) & 255, (x * y) & 255, (x ^ (y * 5)) & 255];
  const plain = await measureLight(await png(97, 101, busy, { filter: () => 0 }));
  for (const filter of [1, 2, 3, 4]) {
    assertEquals(await measureLight(await png(97, 101, busy, { filter: () => filter })), plain, `filter ${filter}`);
  }
  assertEquals(await measureLight(await png(97, 101, (x, y) => [...busy(x, y), (x * 3) & 255])), plain);
  assertEquals(await measureLight(await png(97, 101, busy, { pieces: 7 })), plain, "the pixels in seven chunks");
});

Deno.test("a picture another program wrote gives what another program measures on it", async () => {
  // Pillow 11.2 decoded it, and the same formula in Python gave 224 and 0.
  assertEquals(await measureLight(bytes("text_chunks.png")), { light: 224, white: 0 });
});

Deno.test("the largest small copy the app can write is measured, and a file in many more parts is not", async () => {
  // The app's encoder writes 8 KB to a chunk.
  const largest = await png(320, 400, noise(), { pieces: 63 });
  assert(largest.length > 512_400 && largest.length < 63 * 8192, `${largest.length} bytes`);
  assert(await measureLight(largest));

  // With the first chunk and the last these are 256 and 257.
  assert(await measureLight(await png(64, 64, noise(), { pieces: 254 })));
  assertEquals(await measureLight(await png(64, 64, noise(), { pieces: 255 })), null);
  // Those without pixels are parts too.
  const good = await png(64, 64, noise());
  const empty = Array.from({ length: 254 }, () => chunk("pHYs", new Uint8Array(9))).flat();
  assert(await measureLight(good));
  assertEquals(await measureLight(Uint8Array.from([...good.subarray(0, 33), ...empty, ...good.subarray(33)])), null);
});

Deno.test("measuring ends when its time is over, in the middle of a file too", async () => {
  // 126 pieces of 4 KB, under a clock that goes on by one whenever it is looked at.
  const picture = await png(320, 400, noise());
  const { now } = performance;
  let looks = 0;
  performance.now = () => ++looks;
  try {
    assertEquals(await measureLight(picture, 20), null);
    assertEquals(looks, 20);
    looks = 0;
    assert(await measureLight(picture, 200));
  } finally {
    performance.now = now;
  }
});

Deno.test("what cannot be measured is null, and never an error", async () => {
  const flat = () => grey(90);
  const good = await png(64, 64, flat);
  const strange: [string, Uint8Array | Promise<Uint8Array>][] = [
    ["a JPEG", bytes("gps_exif.jpg")],
    ["a WebP", bytes("plain_lossless.webp")],
    ["nothing", new Uint8Array()],
    ["only a signature", good.subarray(0, 8)],
    ["cut short in the header", good.subarray(0, 20)],
    ["cut short in the pixels", good.subarray(0, good.length - 30)],
    ["under 64 pixels", png(63, 400, flat)],
    ["larger than any small copy", png(513, 64, flat)],
    ["a palette", png(64, 64, flat, { header: { colour: 3 } })],
    ["grey", png(64, 64, flat, { header: { colour: 0 } })],
    ["16 bits a channel", png(64, 64, flat, { header: { bits: 16 } })],
    ["interlaced", png(64, 64, flat, { header: { interlaced: 1 } })],
    ["a filter there is not", png(64, 64, flat, { filter: () => 5 })],
    ["more pixels than it says", png(64, 64, flat, { header: { colour: 2 } })],
    ["fewer pixels than it says", png(64, 64, () => [90, 90, 90], { header: { colour: 6 } })],
    ["no pixels at all", png(64, 64, flat, { pieces: 0, data: () => new Uint8Array() })],
    ["pixels that are not packed", png(64, 64, flat, { data: () => new Uint8Array(500).fill(7) })],
    ["pixels that stop halfway", png(64, 64, flat, { data: (packed) => packed.subarray(0, packed.length >> 1) })],
  ];
  for (const [what, picture] of strange) assertEquals(await measureLight(await picture), null, what);
  assertEquals(await measureLight(good), { light: 90, white: 0 });
});

Deno.test("a small file that unpacks to a huge one is given up at the size it named", async () => {
  // 64 MB of zeros in some 60 KB, under a header that says 64 by 64.
  const bomb = await deflated(new Uint8Array(64 * 1024 * 1024));
  const picture = await png(64, 64, () => grey(0), { data: () => bomb });
  const Unpacker = globalThis.DecompressionStream;
  let unpacked = 0;
  globalThis.DecompressionStream = function (format: CompressionFormat) {
    const { writable, readable } = new Unpacker(format);
    const counted = new TransformStream<Uint8Array, Uint8Array>({
      transform(piece, out) {
        unpacked += piece.length;
        out.enqueue(piece);
      },
    });
    return { writable, readable: readable.pipeThrough(counted) };
  } as unknown as typeof DecompressionStream;
  try {
    assertEquals(await measureLight(picture), null);
  } finally {
    globalThis.DecompressionStream = Unpacker;
  }
  assert(unpacked > 0 && unpacked < 16 * 1024 * 1024, `${unpacked} bytes`);
});

Deno.test("part of a longer buffer is measured like a file of its own", async () => {
  const picture = await png(80, 70, lamp(500, 180));
  const longer = new Uint8Array(picture.length + 11).fill(9);
  longer.set(picture, 11);
  assertEquals(await measureLight(longer.subarray(11)), { light: 180, white: 0 });
});
