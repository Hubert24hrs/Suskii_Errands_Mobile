import { assert, assertEquals } from "@std/assert";
import images from "../_shared/media/testdata/images.json" with { type: "json" };
import { metadataBlocks } from "../_shared/media/strip_metadata.ts";
import {
  type ClaimedEvent,
  createMeetMediaWorker,
  type Ingested,
  ingestTarget,
  type MediaWorkerDeps,
} from "./handler.ts";

const UID = "11111111-1111-4111-8111-111111111111";
const PROFILE = "22222222-2222-4222-8222-222222222222";
const PHOTO = "33333333-3333-4333-8333-333333333333";
const MAIN = `${UID}/44444444-4444-4444-8444-444444444444.jpg`;
const THUMB = `${UID}/55555555-5555-4555-8555-555555555555.jpg`;

function bytes(name: keyof typeof images): Uint8Array {
  return Uint8Array.from(atob(images[name]), (c) => c.charCodeAt(0));
}

/** A JPEG fixture with its SOF height and width rewritten, so a size check can be exercised. */
function jpegSized(width: number, height: number): Uint8Array {
  const b = bytes("gps_exif.jpg").slice();
  const sof = b.findIndex((v, i) => v === 0xff && b[i + 1] === 0xc0);
  b[sof + 5] = height >> 8;
  b[sof + 6] = height & 0xff;
  b[sof + 7] = width >> 8;
  b[sof + 8] = width & 0xff;
  return b;
}

function ingest(payload: Record<string, unknown> = {}, extra: Partial<ClaimedEvent> = {}): ClaimedEvent {
  return {
    id: 9,
    aggregate: "meet_media",
    aggregate_id: PROFILE,
    event_type: "meet.media.ingest",
    payload: { kind: "photo", id: PHOTO, profile_id: PROFILE, inbox_path: MAIN, thumb_inbox_path: THUMB, ...payload },
    attempts: 1,
    ...extra,
  };
}

function harness(
  events: ClaimedEvent[],
  objects: Record<string, Uint8Array>,
  overrides: Partial<MediaWorkerDeps> = {},
) {
  const store = new Map(Object.entries(objects));
  const calls: string[] = [];
  const reports: Ingested[] = [];
  const deps: MediaWorkerDeps = {
    claim: (aggregates) => {
      calls.push(`claim:${aggregates.join(",")}`);
      return Promise.resolve(events);
    },
    complete: (id) => {
      calls.push(`complete:${id}`);
      return Promise.resolve();
    },
    fail: (id, reason, retry) => {
      calls.push(`fail:${id}:${reason}:${retry}`);
      return Promise.resolve();
    },
    download: (bucket, path) => Promise.resolve(store.get(`${bucket}/${path}`) ?? null),
    upload: (bucket, path, data, contentType) => {
      calls.push(`upload:${bucket}/${path}:${contentType}`);
      store.set(`${bucket}/${path}`, data);
      return Promise.resolve();
    },
    remove: (bucket, paths) => {
      for (const p of paths) store.delete(`${bucket}/${p}`);
      calls.push(`remove:${bucket}:${paths.length}`);
      return Promise.resolve();
    },
    ingested: (item) => {
      reports.push(item);
      calls.push(`ingested:${item.id}`);
      return Promise.resolve(true);
    },
    failed: (kind, id, reason) => {
      calls.push(`failed:${kind}:${id}:${reason}`);
      return Promise.resolve();
    },
    log: () => {},
    ...overrides,
  };
  return { deps, store, calls, reports };
}

const thumbnail = () => jpegSized(320, 256);
const inbox = (main = bytes("gps_exif.jpg"), thumb = thumbnail()) => ({
  [`meet-inbox/${MAIN}`]: main,
  [`meet-inbox/${THUMB}`]: thumb,
});

/** The orientation block a phone keeps for a portrait photo (6: turn 90° clockwise to show). */
const PORTRAIT = new Uint8Array([
  ...[0xff, 0xe1, 0x00, 0x22, 0x45, 0x78, 0x69, 0x66, 0x00, 0x00], // APP1, Exif\0\0
  ...[0x4d, 0x4d, 0x00, 0x2a, 0x00, 0x00, 0x00, 0x08, 0x00, 0x01], // big-endian TIFF, one entry
  ...[0x01, 0x12, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01, 0x00, 0x06, 0x00, 0x00], // Orientation, SHORT, 6
  ...[0x00, 0x00, 0x00, 0x00], // no next IFD
]);
/** A fixture as the phone uploads a portrait photo: its JFIF header, then the orientation. */
const portrait = (jpeg: Uint8Array) => new Uint8Array([...jpeg.subarray(0, 20), ...PORTRAIT, ...jpeg.subarray(20)]);

Deno.test("claims only the meet_media aggregate", async () => {
  const h = harness([], {});
  await createMeetMediaWorker(h.deps)();
  assertEquals(h.calls, ["claim:meet_media"]);
});

Deno.test("a photo is stripped, written under the profile id, reported, and only then removed from the inbox", async () => {
  const h = harness([ingest()], inbox());
  const result = await createMeetMediaWorker(h.deps)();
  assertEquals(result, { claimed: 1, ingested: 1, rejected: 0, discarded: 0, failed: 0 });
  assertEquals(h.calls, [
    "claim:meet_media",
    `upload:meet-media/${PROFILE}/p/${PHOTO}.jpg:image/jpeg`,
    `upload:meet-media/${PROFILE}/pt/${PHOTO}.jpg:image/jpeg`,
    `ingested:${PHOTO}`,
    "remove:meet-inbox:2",
    "complete:9",
  ]);
  const written = h.store.get(`meet-media/${PROFILE}/p/${PHOTO}.jpg`)!;
  assertEquals(metadataBlocks(written), [], "nothing a phone wrote survives");
  assertEquals(metadataBlocks(h.store.get(`meet-media/${PROFILE}/pt/${PHOTO}.jpg`)!), []);
  assertEquals([...h.store.keys()].filter((k) => k.startsWith("meet-inbox/")), [], "the inbox is empty");
  const [report] = h.reports;
  assertEquals([report.width, report.height, report.mime], [400, 320, "image/jpeg"]);
  assert(/^[0-9a-f]{64}$/.test(report.sha256));
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", new Uint8Array(written)));
  assertEquals(report.sha256, [...digest].map((b) => b.toString(16).padStart(2, "0")).join(""));
});

Deno.test("no path the worker writes contains the uploader's auth uid", async () => {
  const h = harness([ingest()], inbox());
  await createMeetMediaWorker(h.deps)();
  const written = h.calls.filter((c) => c.startsWith("upload:")).join(" ");
  assert(!written.includes(UID));
  assert(!JSON.stringify(h.reports).includes(UID));
});

Deno.test("the extension follows the bytes, not the name the client chose", async () => {
  const h = harness([ingest()], inbox(bytes("xmp_exif.webp")));
  await createMeetMediaWorker(h.deps)();
  assert(h.calls.includes(`upload:meet-media/${PROFILE}/p/${PHOTO}.webp:image/webp`));
  assertEquals(h.reports[0].mime, "image/webp");
});

Deno.test("an unusable photo is reported as failed with its reason, its inbox copies removed, never retried", async () => {
  const cases: [Record<string, Uint8Array>, string][] = [
    [{ [`meet-inbox/${THUMB}`]: thumbnail() }, "not_found"],
    [inbox(new TextEncoder().encode("<svg/>")), "bad_type"],
    [inbox(bytes("gps_exif.jpg").subarray(0, 900)), "corrupt"],
    [inbox(jpegSized(200, 200)), "bad_dimensions"],
    [inbox(jpegSized(5000, 3000)), "bad_dimensions"],
    [inbox(bytes("gps_exif.jpg"), jpegSized(1080, 1350)), "bad_dimensions"],
  ];
  for (const [objects, reason] of cases) {
    const h = harness([ingest()], objects);
    const result = await createMeetMediaWorker(h.deps)();
    assertEquals(result.rejected, 1, reason);
    assertEquals(h.calls.slice(1), [`failed:photo:${PHOTO}:${reason}`, "remove:meet-inbox:2", "complete:9"], reason);
    assertEquals([...h.store.keys()].filter((k) => k.startsWith("meet-media/")), [], reason);
  }
});

Deno.test("a photo removed while it waited has its new files deleted again", async () => {
  const h = harness([ingest()], inbox(), { ingested: () => Promise.resolve(false) });
  const result = await createMeetMediaWorker(h.deps)();
  assertEquals(result.discarded, 1);
  assertEquals([...h.store.keys()], [], "neither meet-media nor the inbox keeps anything");
  assertEquals(h.calls.at(-1), "complete:9");
});

Deno.test("storage or database trouble is retried, and the inbox is kept until the report lands", async () => {
  const outages: Partial<MediaWorkerDeps>[] = [
    { download: () => Promise.reject(new Error("503")) },
    { upload: () => Promise.reject(new Error("503")) },
    { ingested: () => Promise.reject(new Error("connection reset")) },
  ];
  for (const outage of outages) {
    const h = harness([ingest()], inbox(), outage);
    await createMeetMediaWorker(h.deps)();
    assertEquals(h.calls.at(-1), "fail:9:ERR_STORAGE_UNAVAILABLE:true");
    assert(h.store.has(`meet-inbox/${MAIN}`), "the original is still there for the retry");
  }
});

Deno.test("a malformed event fails without retry and touches nothing", async () => {
  const bad: ClaimedEvent[] = [
    ingest({ kind: "status" }),
    ingest({ id: "not-a-uuid" }),
    ingest({ profile_id: "66666666-6666-4666-8666-666666666666" }), // not the aggregate
    ingest({ inbox_path: `../${MAIN}` }),
    ingest({ inbox_path: `${UID}/sub/44444444-4444-4444-8444-444444444444.jpg` }),
    ingest({ inbox_path: `${UID}/44444444-4444-4444-8444-444444444444.gif` }),
    ingest({ thumb_inbox_path: `66666666-6666-4666-8666-666666666666/55555555-5555-4555-8555-555555555555.jpg` }),
    ingest({ thumb_inbox_path: MAIN }),
  ];
  for (const event of bad) {
    assertEquals(ingestTarget(event), null, JSON.stringify(event.payload));
    const h = harness([event], inbox());
    await createMeetMediaWorker(h.deps)();
    assertEquals(h.calls.slice(1), ["fail:9:ERR_INVALID_PAYLOAD:false"]);
    assertEquals(h.store.size, 2);
  }
  const unknown = harness([ingest({}, { event_type: "meet.media.other" })], inbox());
  await createMeetMediaWorker(unknown.deps)();
  assertEquals(unknown.calls.at(-1), "fail:9:ERR_UNKNOWN_EVENT:false");
});

// Meet v5 M1-PR9: photo statuses.
const STATUS_THUMB = "77777777-7777-4777-8777-777777777777";
const status = (payload: Record<string, unknown> = {}) =>
  ingest({ kind: "status", thumb_id: STATUS_THUMB, ...payload });

Deno.test("a photo status is stored in the status folder, its thumbnail under the id the database chose", async () => {
  const h = harness([status()], inbox());
  const result = await createMeetMediaWorker(h.deps)();
  assertEquals(result, { claimed: 1, ingested: 1, rejected: 0, discarded: 0, failed: 0 });
  assertEquals(h.calls, [
    "claim:meet_media",
    `upload:meet-media/${PROFILE}/s/${PHOTO}.jpg:image/jpeg`,
    `upload:meet-media/${PROFILE}/s/${STATUS_THUMB}.jpg:image/jpeg`,
    `ingested:${PHOTO}`,
    "remove:meet-inbox:2",
    "complete:9",
  ]);
  assertEquals(h.reports[0].kind, "status");
  assertEquals(metadataBlocks(h.store.get(`meet-media/${PROFILE}/s/${PHOTO}.jpg`)!), []);
});

Deno.test("an unusable photo status is reported as a failed status", async () => {
  const h = harness([status()], inbox(jpegSized(200, 200)));
  await createMeetMediaWorker(h.deps)();
  assertEquals(h.calls.slice(1), [`failed:status:${PHOTO}:bad_dimensions`, "remove:meet-inbox:2", "complete:9"]);
});

Deno.test("a photo status without a well-formed thumbnail id of its own is refused", () => {
  for (const thumbId of [undefined, "nope", PHOTO]) {
    assertEquals(ingestTarget(status({ thumb_id: thumbId })), null, String(thumbId));
  }
});

Deno.test("a portrait photo keeps its orientation, so it is not shown sideways", async () => {
  const h = harness([ingest()], inbox(portrait(bytes("gps_exif.jpg")), portrait(thumbnail())));
  const result = await createMeetMediaWorker(h.deps)();
  assertEquals(result, { claimed: 1, ingested: 1, rejected: 0, discarded: 0, failed: 0 });
  for (const path of [`meet-media/${PROFILE}/p/${PHOTO}.jpg`, `meet-media/${PROFILE}/pt/${PHOTO}.jpg`]) {
    const written = h.store.get(path)!;
    assertEquals(metadataBlocks(written), [], path);
    assertEquals([...written.subarray(20, 20 + PORTRAIT.length)], [...PORTRAIT], path);
  }
});
