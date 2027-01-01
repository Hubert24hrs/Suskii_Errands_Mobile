import { assert, assertEquals } from "@std/assert";
import {
  CHECK_LIMIT_MS,
  type NotCheckedReason,
  type SafeSearchLevels,
  type SafeSearchResult,
} from "../_shared/google/safe_search.ts";
import images from "../_shared/media/testdata/images.json" with { type: "json" };
import { metadataBlocks, stripMetadata } from "../_shared/media/strip_metadata.ts";
import {
  CallFailed,
  type ClaimedEvent,
  createMeetMediaWorker,
  type Ingested,
  ingestedArgs,
  ingestTarget,
  LIGHT_BUDGET_MS,
  type MediaWorkerDeps,
  RUN_BUDGET_MS,
  type Scan,
} from "./handler.ts";

const MB = 1024 * 1024;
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

/** A JPEG that is `size` bytes long once its metadata is gone, the rest being picture data. */
function jpegOf(size: number, width: number, height: number): Uint8Array {
  const b = stripMetadata(jpegSized(width, height)).bytes;
  const sos = b.findIndex((v, i) => v === 0xff && b[i + 1] === 0xda);
  const data = sos + 2 + ((b[sos + 2] << 8) | b[sos + 3]);
  const out = new Uint8Array(size).fill(0x55);
  out.set(b.subarray(0, data));
  out.set(b.subarray(data), size - (b.length - data));
  return out;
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

const CLEAN: SafeSearchLevels = {
  adult: "VERY_UNLIKELY",
  spoof: "UNLIKELY",
  medical: "UNLIKELY",
  violence: "VERY_UNLIKELY",
  racy: "UNLIKELY",
};
const checked = (main: SafeSearchLevels, thumb = main): SafeSearchResult => ({ checked: true, levels: [main, thumb] });
const unanswered = (reason: NotCheckedReason): SafeSearchResult => ({ checked: false, reason, detail: "WHY" });

function harness(
  events: ClaimedEvent[],
  objects: Record<string, Uint8Array>,
  overrides: Partial<MediaWorkerDeps> = {},
) {
  const store = new Map(Object.entries(objects));
  const calls: string[] = [];
  const reports: Ingested[] = [];
  /** What the rows say: whether a photo that no longer waits has stored files. */
  const rows = new Map<string, { stored: boolean }>();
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
    scan: (pictures) => {
      calls.push(`check:${pictures.length}`);
      return Promise.resolve(checked(CLEAN));
    },
    blur: () => {
      calls.push("blur");
      return Promise.resolve("UNLIKELY");
    },
    unanswered: (id) => {
      calls.push(`unanswered:${id}`);
      return Promise.resolve();
    },
    waiting: (kind, id) => {
      calls.push(`waiting:${kind}:${id}`);
      return Promise.resolve({ waiting: !rows.has(id), stored: rows.get(id)?.stored ?? false, bytes: 330_000 });
    },
    ingested: (item) => {
      reports.push(item);
      calls.push(`ingested:${item.id}`);
      rows.set(item.id, { stored: true });
      return Promise.resolve(true);
    },
    failed: (kind, id, reason) => {
      calls.push(`failed:${kind}:${id}:${reason}`);
      const recorded = !rows.has(id);
      if (recorded) rows.set(id, { stored: false });
      return Promise.resolve(recorded);
    },
    log: () => {},
    ...overrides,
  };
  return { deps, store, calls, reports, rows };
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

Deno.test("a photo is stripped, checked, written under the profile id, reported, and only then removed from the inbox", async () => {
  const h = harness([ingest()], inbox());
  const result = await createMeetMediaWorker(h.deps)();
  assertEquals(result, { claimed: 1, ingested: 1, rejected: 0, discarded: 0, failed: 0 });
  assertEquals(h.calls, [
    "claim:meet_media",
    `waiting:photo:${PHOTO}`,
    "check:2",
    `waiting:photo:${PHOTO}`,
    `upload:meet-media/${PROFILE}/p/${PHOTO}.jpg:image/jpeg`,
    `upload:meet-media/${PROFILE}/pt/${PHOTO}.jpg:image/jpeg`,
    `ingested:${PHOTO}`,
    "complete:9",
    "remove:meet-inbox:2",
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
    [inbox(jpegOf(5 * MB + 1, 1080, 1350)), "too_large"],
    [inbox(bytes("gps_exif.jpg"), jpegOf(MB + 1, 320, 400)), "too_large"],
  ];
  for (const [objects, reason] of cases) {
    const h = harness([ingest()], objects);
    const result = await createMeetMediaWorker(h.deps)();
    assertEquals(result.rejected, 1, reason);
    assertEquals(h.calls.slice(2), [`failed:photo:${PHOTO}:${reason}`, "complete:9", "remove:meet-inbox:2"], reason);
    assertEquals([...h.store.keys()].filter((k) => k.startsWith("meet-media/")), [], reason);
  }
  const largest = harness([ingest()], inbox(jpegOf(5 * MB, 1080, 1350), jpegOf(MB, 320, 400)));
  assertEquals((await createMeetMediaWorker(largest.deps)()).ingested, 1);
});

Deno.test("a photo removed while it waited has its new files deleted again", async () => {
  const h = harness([ingest()], inbox(), { ingested: () => Promise.resolve(false) });
  const result = await createMeetMediaWorker(h.deps)();
  assertEquals(result.discarded, 1);
  assertEquals([...h.store.keys()], [], "neither meet-media nor the inbox keeps anything");
  assertEquals(h.calls.slice(-3), ["remove:meet-media:2", "complete:9", "remove:meet-inbox:2"]);
});

Deno.test("storage or database trouble is retried, and the inbox is kept until the report lands", async () => {
  const outages: Partial<MediaWorkerDeps>[] = [
    { download: () => Promise.reject(new Error("503")) },
    { waiting: () => Promise.reject(new Error("503")) },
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
    `waiting:status:${PHOTO}`,
    "check:2",
    `waiting:status:${PHOTO}`,
    `upload:meet-media/${PROFILE}/s/${PHOTO}.jpg:image/jpeg`,
    `upload:meet-media/${PROFILE}/s/${STATUS_THUMB}.jpg:image/jpeg`,
    `ingested:${PHOTO}`,
    "complete:9",
    "remove:meet-inbox:2",
  ]);
  assertEquals(h.reports[0].kind, "status");
  assertEquals(metadataBlocks(h.store.get(`meet-media/${PROFILE}/s/${PHOTO}.jpg`)!), []);
});

Deno.test("an unusable photo status is reported as a failed status", async () => {
  const h = harness([status()], inbox(jpegSized(200, 200)));
  await createMeetMediaWorker(h.deps)();
  assertEquals(h.calls.slice(2), [`failed:status:${PHOTO}:bad_dimensions`, "complete:9", "remove:meet-inbox:2"]);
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

// ADR-0065: Google looks at every picture before anybody else does.
const mediaIn = (store: Map<string, Uint8Array>) => [...store.keys()].filter((k) => k.startsWith("meet-media/"));

Deno.test("nothing is written or reported before Google has answered, for a photo and a status alike", async () => {
  for (const event of [ingest(), status()]) {
    const asked = Promise.withResolvers<void>();
    const answer = Promise.withResolvers<SafeSearchResult>();
    const seen: Uint8Array[] = [];
    const h = harness([event], inbox(), {
      scan: (pictures) => {
        seen.push(...pictures);
        asked.resolve();
        return answer.promise;
      },
    });
    const run = createMeetMediaWorker(h.deps)();
    await asked.promise;
    assertEquals(h.calls, ["claim:meet_media", `waiting:${event.payload.kind}:${PHOTO}`]);
    assertEquals(mediaIn(h.store), []);
    answer.resolve(checked(CLEAN));
    assertEquals((await run).ingested, 1);
    // What Google saw is what people will see: both stored files, already without metadata.
    assertEquals(seen, mediaIn(h.store).map((path) => h.store.get(path)!));
    for (const picture of seen) assertEquals(metadataBlocks(picture), []);
  }
});

Deno.test("the worker reports Google's levels for both pictures and judges neither", async () => {
  const bad: SafeSearchLevels = { ...CLEAN, adult: "VERY_LIKELY", racy: "VERY_LIKELY" };
  for (const [main, thumb] of [[CLEAN, CLEAN], [bad, bad], [CLEAN, bad]]) {
    const h = harness([ingest()], inbox(), { scan: () => Promise.resolve(checked(main, thumb)) });
    const result = await createMeetMediaWorker(h.deps)();
    assertEquals(result, { claimed: 1, ingested: 1, rejected: 0, discarded: 0, failed: 0 });
    assertEquals(h.reports[0].scan, { main, thumb });
  }
});

/** What becomes of a photo Google does not answer about: "asked again" by a later run, or "unchecked". */
async function afterNoAnswer(event: ClaimedEvent, reason: NotCheckedReason = "unavailable"): Promise<string> {
  const h = harness([event], inbox(), { scan: () => Promise.resolve(unanswered(reason)) });
  const result = await createMeetMediaWorker(h.deps)();
  if (result.ingested === 1) {
    assertEquals(h.reports[0].scan, { reason });
    assertEquals(h.calls.at(-2), "complete:9");
    return "unchecked";
  }
  assertEquals(h.calls.slice(2), ["unanswered:9"]);
  assertEquals(result.failed, 1);
  assertEquals(h.store.size, 2, "the originals wait in the inbox, and nothing else was written");
  return "asked again";
}

Deno.test("Google is asked four times about a photo it does not answer about, then the photo goes on unchecked", async () => {
  for (const reason of ["unavailable", "bad_answer"] as const) {
    assertEquals(await afterNoAnswer(ingest(), reason), "asked again");
    for (const [before, outcome] of [[1, "asked again"], [2, "asked again"], [3, "unchecked"]] as const) {
      const event = ingest({ unanswered: before }, { attempts: before + 1 });
      assertEquals(await afterNoAnswer(event, reason), outcome, `${before} unanswered before`);
    }
  }
});

Deno.test("a claim that ended on something else is not one of the four, and the outbox's last are for the photo", async () => {
  // Claims 1 to 4 ended on Storage trouble, or on a run out of time.
  for (const attempts of [5, 6]) assertEquals(await afterNoAnswer(ingest({}, { attempts })), "asked again");
  // After the eighth claim nothing would handle the photo any more, and its report may need a second go.
  for (const attempts of [7, 8]) assertEquals(await afterNoAnswer(ingest({}, { attempts })), "unchecked");
});

Deno.test("without a usable account, or when Google refuses, the photo goes on unchecked at once", async () => {
  for (const reason of ["not_configured", "refused"] as const) {
    const h = harness([ingest()], inbox(), { scan: () => Promise.resolve(unanswered(reason)) });
    const result = await createMeetMediaWorker(h.deps)();
    assertEquals(result.ingested, 1);
    assertEquals(h.reports[0].scan, { reason });
  }
});

Deno.test("what Google says of one picture is reported when it could not rate the other", async () => {
  const bad: SafeSearchLevels = { ...CLEAN, adult: "VERY_LIKELY" };
  const cases: [(SafeSearchLevels | null)[], Scan][] = [
    [[bad, null], { main: bad, reason: "refused" }],
    [[null, bad], { thumb: bad, reason: "refused" }],
  ];
  for (const [levels, scan] of cases) {
    const h = harness([ingest()], inbox(), {
      scan: () => Promise.resolve({ checked: false, reason: "refused", detail: "CODE 3", levels }),
    });
    await createMeetMediaWorker(h.deps)();
    assertEquals(h.reports[0].scan, scan);
  }
});

/** `count` photos of one profile, ids 1 to `count`, each with inbox files of its own. */
function batch(count: number) {
  const events: ClaimedEvent[] = [];
  const objects: Record<string, Uint8Array> = {};
  for (let n = 1; n <= count; n++) {
    const id = (digit: string) => `${digit.repeat(8)}-4444-4444-8444-${String(n).padStart(12, "0")}`;
    const [main, thumb] = [`${UID}/${id("a")}.jpg`, `${UID}/${id("b")}.jpg`];
    events.push(ingest({ id: id("c"), inbox_path: main, thumb_inbox_path: thumb }, { id: n }));
    objects[`meet-inbox/${main}`] = bytes("gps_exif.jpg");
    objects[`meet-inbox/${thumb}`] = thumbnail();
  }
  return { events, objects };
}
const settled = (calls: string[]) => calls.filter((c) => /^(complete|fail|unanswered):/.test(c)).sort();
/** A check that answers only when the run stops waiting for it. */
const cutOff = (signal?: AbortSignal) =>
  new Promise<SafeSearchResult>((resolve) => {
    if (signal!.aborted) resolve(unanswered("unavailable"));
    signal!.addEventListener("abort", () => resolve(unanswered("unavailable")));
  });

Deno.test("one slow and one broken photo do not hold up the rest of the batch", async () => {
  const { events, objects } = batch(10);
  const rest = Promise.withResolvers<SafeSearchResult>();
  let checks = 0;
  const h = harness(events, objects, {
    scan: () => ++checks === 1 ? rest.promise : Promise.resolve(checked(CLEAN)),
  });
  // Google answers about photo 1 only when the eight good ones are done.
  const { complete, download, fail } = h.deps;
  h.deps.complete = async (id) => {
    await complete(id);
    if (settled(h.calls).length === 8) rest.resolve(unanswered("unavailable"));
  };
  // Photo 2 cannot be downloaded, and even that cannot be recorded.
  const broken = events[1].payload.inbox_path;
  h.deps.download = (bucket, path) => path === broken ? Promise.reject(new Error("503")) : download(bucket, path);
  h.deps.fail = (id, reason, retry) => id === 2 ? Promise.reject(new Error("503")) : fail(id, reason, retry);
  const errors: string[] = [];
  h.deps.log = (level, message) => void (level === "error" && errors.push(message));

  const result = await createMeetMediaWorker(h.deps)();
  assertEquals(result, { claimed: 10, ingested: 8, rejected: 0, discarded: 0, failed: 2 });
  assertEquals(settled(h.calls), [
    ...["complete:10", "complete:3", "complete:4", "complete:5", "complete:6", "complete:7", "complete:8"],
    ...["complete:9", "unanswered:1"],
  ]);
  assertEquals(errors, ["meet_media.worker.not_settled"]);
});

Deno.test("five photos are checked at a time, and one that comes late still gets its place", async () => {
  const { events, objects } = batch(11);
  let now = 0;
  let most = 0;
  const h = harness(events, objects, {
    scan: async () => {
      most = Math.max(most, ++now);
      await new Promise((r) => setTimeout(r, 5));
      now--;
      return checked(CLEAN);
    },
  });
  // The database answers about the last one when the other ten are done.
  const others = Promise.withResolvers<void>();
  const { waiting, complete } = h.deps;
  h.deps.waiting = async (kind, id) => {
    if (id === events[10].payload.id) await others.promise;
    return await waiting(kind, id);
  };
  h.deps.complete = async (id) => {
    await complete(id);
    if (settled(h.calls).length === 10) setTimeout(others.resolve);
  };
  assertEquals((await createMeetMediaWorker(h.deps)()).ingested, 11);
  assertEquals(most, 5);
});

Deno.test("large photos take turns, and the ordinary ones go on meanwhile", async () => {
  const { events, objects } = batch(10);
  const h = harness(events, objects);
  const { waiting, download, complete } = h.deps;
  const numberOf = (name: string) => parseInt(name.slice(name.lastIndexOf("-") + 1));
  // Three just over the limit, and one whose size Storage does not say.
  const isLarge = (n: number) => n <= 4;
  h.deps.waiting = async (kind, id) => {
    const n = numberOf(id);
    return { ...await waiting(kind, id), bytes: n === 4 ? null : isLarge(n) ? 2 * MB + 1 : 2 * MB };
  };
  const ordinaryDone = Promise.withResolvers<void>();
  const open = new Set<number>();
  let most = 0;
  h.deps.download = async (bucket, path) => {
    const n = numberOf(path);
    if (isLarge(n)) {
      most = Math.max(most, open.add(n).size);
      await ordinaryDone.promise;
    }
    return await download(bucket, path);
  };
  h.deps.complete = async (id) => {
    await complete(id);
    open.delete(id);
    if (settled(h.calls).length === 6) ordinaryDone.resolve();
  };
  assertEquals((await createMeetMediaWorker(h.deps)()).ingested, 10);
  assertEquals(most, 1);
});

Deno.test("Google has less time than a run, and a run less than its caller waits", () => {
  // `private.invoke_edge_worker` hangs up after 30 seconds.
  assert(CHECK_LIMIT_MS < RUN_BUDGET_MS && RUN_BUDGET_MS < 30_000);
});

Deno.test("a run out of time stops waiting for Google and hands back what it has not started", async () => {
  const { events, objects } = batch(7);
  const h = harness(events, objects, { scan: (_, signal) => cutOff(signal) });
  let downloads = 0;
  const { download } = h.deps;
  h.deps.download = (bucket, path) => {
    downloads++;
    return download(bucket, path);
  };
  const result = await createMeetMediaWorker(h.deps, { budgetMs: 30 })();
  assertEquals(result.failed, 7);
  assertEquals(settled(h.calls), [
    ...["fail:6:RUN_OUT_OF_TIME:true", "fail:7:RUN_OUT_OF_TIME:true"],
    ...["unanswered:1", "unanswered:2", "unanswered:3", "unanswered:4", "unanswered:5"],
  ]);
  assertEquals(downloads, 10, "the last two were not even fetched");
  assertEquals(h.store.size, 14, "and every original is still in the inbox");
});

Deno.test("a run whose time went on the download does not ask Google, nor count it as asked", async () => {
  const h = harness([ingest()], inbox());
  const { download } = h.deps;
  h.deps.download = async (bucket, path) => {
    await new Promise((resolve) => setTimeout(resolve, 60));
    return await download(bucket, path);
  };
  await createMeetMediaWorker(h.deps, { budgetMs: 20 })();
  assertEquals(h.calls.slice(2), ["fail:9:RUN_OUT_OF_TIME:true"]);
});

Deno.test("a run out of time still finishes a photo the outbox is about to give up", async () => {
  const { events, objects } = batch(6);
  events[0].attempts = 7; // cut short
  events[5].attempts = 7; // never started
  const h = harness(events, objects, { scan: (_, signal) => cutOff(signal) });
  const result = await createMeetMediaWorker(h.deps, { budgetMs: 30 })();
  assertEquals(result, { claimed: 6, ingested: 2, rejected: 0, discarded: 0, failed: 4 });
  assertEquals(h.reports.map((r) => r.scan), [{ reason: "unavailable" }, { reason: "unavailable" }]);
  assertEquals(settled(h.calls).slice(0, 2), ["complete:1", "complete:6"]);
});

Deno.test("the database is always told about the check, so an older one refuses rather than publishes", async () => {
  const names = ["p_kind", "p_id", "p_media_path", "p_thumb_path", "p_sha256", "p_width", "p_height", "p_mime"];
  for (const answer of [checked(CLEAN), unanswered("refused")]) {
    const h = harness([ingest()], inbox(), { scan: () => Promise.resolve(answer) });
    await createMeetMediaWorker(h.deps)();
    const sent = JSON.parse(JSON.stringify(ingestedArgs(h.reports[0])));
    assertEquals(Object.keys(sent), [...names, "p_scan"]);
    assertEquals(sent.p_scan, answer.checked ? { main: CLEAN, thumb: CLEAN } : { reason: "refused" });
  }

  // What PostgREST answers while the database still has the eight-argument function (PGRST202).
  let reports = 0;
  const old = harness([ingest()], inbox(), {
    ingested: () => {
      reports++;
      return Promise.reject(new Error("Could not find the function public.gateway_meet_media_ingested"));
    },
  });
  await createMeetMediaWorker(old.deps)();
  assertEquals(reports, 1, "it is not asked again without the check");
  assertEquals(old.calls.at(-1), "fail:9:ERR_STORAGE_UNAVAILABLE:true");
  assert(old.store.has(`meet-inbox/${MAIN}`));
});

Deno.test("the inbox is emptied only once the event is closed", async () => {
  const open = harness([ingest()], inbox(), { complete: () => Promise.reject(new Error("connection reset")) });
  const first = await createMeetMediaWorker(open.deps)();
  assertEquals(first, { claimed: 1, ingested: 0, rejected: 0, discarded: 0, failed: 1 });
  assertEquals(open.calls.at(-1), "fail:9:ERR_STORAGE_UNAVAILABLE:true");
  assert(open.store.has(`meet-inbox/${MAIN}`) && open.store.has(`meet-inbox/${THUMB}`));

  // The other way round, a closed event is not reopened because the inbox could not be emptied.
  const left = harness([ingest()], inbox(), { remove: () => Promise.reject(new Error("503")) });
  assertEquals((await createMeetMediaWorker(left.deps)()).ingested, 1);
  assertEquals(left.calls.at(-1), "complete:9");
});

Deno.test("a photo already decided is left alone when its event comes back, whatever lies in the inbox by then", async () => {
  for (const event of [ingest(), status()]) {
    const h = harness([event], inbox());
    // The first run stores and reports it, and ends before the event is closed or handed back.
    const { complete, fail } = h.deps;
    h.deps.complete = h.deps.fail = () => Promise.reject(new Error("the run was ended"));
    assertEquals((await createMeetMediaWorker(h.deps)()).failed, 1);
    assertEquals(h.reports.length, 1);
    const stored = () => mediaIn(h.store).map((path) => h.store.get(path)!);
    const approved = stored();
    assertEquals(approved.length, 2);

    // The report freed the inbox names, and the uploader puts another picture under them.
    const other = inbox(jpegSized(1080, 1350), jpegSized(320, 400));
    for (const [path, picture] of Object.entries(other)) h.store.set(path, picture);
    Object.assign(h.deps, {
      complete,
      fail,
      scan: () => Promise.resolve(checked({ ...CLEAN, adult: "VERY_LIKELY" })),
    });
    h.calls.length = 0;
    const second = await createMeetMediaWorker(h.deps)();
    assertEquals(second, { claimed: 1, ingested: 0, rejected: 0, discarded: 1, failed: 0 });
    assertEquals(stored(), approved, "the files are the approved ones");
    assertEquals(h.reports.length, 1, "and nothing is reported about the other picture");
    // Not even fetched, and left where it is: it may be another photo's.
    assertEquals(h.calls, ["claim:meet_media", `waiting:${event.payload.kind}:${PHOTO}`, "complete:9"]);
  }
});

Deno.test("a photo that was decided or taken back while Google looked at it is not written any more", async () => {
  for (const stored of [true, false]) {
    const h = harness([ingest()], inbox());
    h.deps.scan = () => {
      h.rows.set(PHOTO, { stored });
      return Promise.resolve(checked(CLEAN));
    };
    assertEquals((await createMeetMediaWorker(h.deps)()).discarded, 1);
    assertEquals(h.calls.slice(3), [...(stored ? [] : ["remove:meet-media:6"]), "complete:9"]);
    assertEquals(h.store.size, 2, "the inbox is left as it is");
  }
});

Deno.test("a photo taken back before it was reported leaves nothing behind", async () => {
  // An earlier run stored it and ended before the report. Its uploads may be gone since, or another
  // picture may lie there, in another format.
  for (const [uploads, extension] of [[inbox(), "jpg"], [inbox(), "png"], [{}, "webp"]] as const) {
    const h = harness([ingest()], {
      ...uploads,
      [`meet-media/${PROFILE}/p/${PHOTO}.${extension}`]: bytes("gps_exif.jpg"),
      [`meet-media/${PROFILE}/pt/${PHOTO}.${extension}`]: thumbnail(),
    });
    h.rows.set(PHOTO, { stored: false });
    assertEquals((await createMeetMediaWorker(h.deps)()).discarded, 1);
    assertEquals(mediaIn(h.store), []);
    assertEquals(h.calls.at(-1), "complete:9", "and only then is the event closed");
    assertEquals(h.reports, []);
  }
});

Deno.test("a photo settled while it was fetched is not refused, and the inbox is left as it is", async () => {
  const h = harness([ingest()], inbox(new TextEncoder().encode("<svg/>")));
  const { download } = h.deps;
  h.deps.download = (bucket, path) => {
    h.rows.set(PHOTO, { stored: true });
    return download(bucket, path);
  };
  assertEquals((await createMeetMediaWorker(h.deps)()).discarded, 1);
  assertEquals(h.calls.at(-1), "complete:9");
  assertEquals(h.store.size, 2);
});

// ADR-0073: how well lit and how sharp the photo is. Counted, never judged here.
type Asked = { light: boolean; blur: boolean };
/** A run about one photo whose small copy is a PNG, as the app sends it, and what the database wants measured. */
function measuring(measure: Asked | undefined, overrides: Partial<MediaWorkerDeps> = {}, event = ingest()) {
  const h = harness([event], inbox(portrait(bytes("gps_exif.jpg")), bytes("text_chunks.png")), overrides);
  const { waiting } = h.deps;
  h.deps.waiting = async (kind, id) => ({ ...await waiting(kind, id), ...(measure && { measure }) });
  return h;
}
const BOTH = { light: true, blur: true };
/** What `measure_light_test.ts` finds on the small copy. */
const LIT = { light: 224, white: 0 };

Deno.test("the light is measured on the small copy and the blur is asked about the photo, and both are reported", async () => {
  const asked: Uint8Array[] = [];
  const h = measuring(BOTH, {
    blur: (picture) => {
      asked.push(picture);
      return Promise.resolve("VERY_LIKELY");
    },
  });
  assertEquals((await createMeetMediaWorker(h.deps)()).ingested, 1);
  // The photo itself, already without its metadata.
  assertEquals(asked, [h.store.get(`meet-media/${PROFILE}/p/${PHOTO}.jpg`)!]);
  assertEquals(h.reports[0].scan, { main: CLEAN, thumb: CLEAN });
  assertEquals(JSON.parse(JSON.stringify(ingestedArgs(h.reports[0]))).p_scan, {
    main: CLEAN,
    thumb: CLEAN,
    quality: { ...LIT, blur: "VERY_LIKELY" },
  });
});

Deno.test("only what the database asks for is measured, and an older one asks for nothing", async () => {
  const cases: [Asked | undefined, unknown][] = [
    [undefined, undefined],
    [{ light: false, blur: false }, undefined],
    [{ light: true, blur: false }, LIT],
    [{ light: false, blur: true }, { blur: "UNLIKELY" }],
  ];
  for (const event of [ingest(), status()]) {
    for (const [measure, quality] of cases) {
      const h = measuring(measure, {}, event);
      assertEquals((await createMeetMediaWorker(h.deps)()).ingested, 1);
      assertEquals(h.reports[0].quality, quality, JSON.stringify(measure));
      assertEquals("quality" in ingestedArgs(h.reports[0]).p_scan, quality !== undefined);
      assertEquals(h.calls.includes("blur"), measure?.blur === true);
    }
  }
});

Deno.test("the light of a large photo is not measured, its blur is", async () => {
  const blur = "UNLIKELY";
  for (const [size, quality] of [[2 * MB, { ...LIT, blur }], [2 * MB + 1, { blur }], [null, { blur }]] as const) {
    for (const asked of [BOTH, { light: true, blur: false }]) {
      const h = measuring(asked);
      const { waiting } = h.deps;
      h.deps.waiting = async (kind, id) => ({ ...await waiting(kind, id), bytes: size });
      assertEquals((await createMeetMediaWorker(h.deps)()).ingested, 1);
      const { blur: _, ...light } = quality;
      const expected = asked.blur ? quality : "light" in light ? light : undefined;
      assertEquals(h.reports[0].quality, expected, `${size} ${JSON.stringify(asked)}`);
    }
  }
});

Deno.test("what cannot be measured is reported as that, and the photo goes on", async () => {
  // A small copy that is no PNG, and a question that breaks where it never should.
  const h = harness([ingest()], inbox(), { blur: () => Promise.reject(new TypeError("connection reset")) });
  const { waiting } = h.deps;
  h.deps.waiting = async (kind, id) => ({ ...await waiting(kind, id), measure: BOTH });
  assertEquals((await createMeetMediaWorker(h.deps)()).ingested, 1);
  assertEquals(h.reports[0].quality, { light: null, white: null, blur: "NO_ANSWER" });
  assertEquals(h.reports[0].scan, { main: CLEAN, thumb: CLEAN });
});

Deno.test("measuring runs beside the check for safety, so a photo does not wait for one and then the other", async () => {
  const both = Promise.withResolvers<void>();
  let begun = 0;
  // Each answers only once the other has been asked too.
  const together = () => {
    if (++begun === 2) both.resolve();
    return both.promise;
  };
  const h = measuring(BOTH, {
    scan: () => together().then(() => checked(CLEAN)),
    blur: () => together().then(() => "LIKELY" as const),
  });
  assertEquals((await createMeetMediaWorker(h.deps)()).ingested, 1);
  assertEquals(h.reports[0].quality, { ...LIT, blur: "LIKELY" });
});

Deno.test("a run spends only so long on measuring, and what is left then goes on unmeasured", async () => {
  const { events, objects } = batch(4);
  for (const { payload } of events) objects[`meet-inbox/${payload.thumb_inbox_path}`] = bytes("text_chunks.png");
  const h = harness(events, objects);
  const { waiting } = h.deps;
  h.deps.waiting = async (kind, id) => ({ ...await waiting(kind, id), measure: { light: true, blur: false } });

  // A clock that stands still, except that each small copy takes 300 ms to unpack.
  const [{ now }, Unpacker] = [performance, globalThis.DecompressionStream];
  let clock = 0;
  performance.now = () => clock;
  globalThis.DecompressionStream = class extends Unpacker {
    constructor(format: CompressionFormat) {
      super(format);
      clock += 300;
    }
  };
  try {
    // The third would pass the 700 ms. The next run begins anew.
    const run = createMeetMediaWorker(h.deps, { lightBudgetMs: 700 });
    for (const again of [false, true]) {
      if (again) {
        h.rows.clear();
        for (const [path, file] of Object.entries(objects)) h.store.set(path, file);
      }
      assertEquals((await run()).ingested, 4);
      const reports = h.reports.splice(0).sort((a, b) => a.id < b.id ? -1 : 1);
      assertEquals(reports.map((r) => r.quality?.light), [224, 224, null, null]);
    }
  } finally {
    performance.now = now;
    globalThis.DecompressionStream = Unpacker;
  }
  // Of two seconds for everything a run does.
  assert(LIGHT_BUDGET_MS <= 500);
});

Deno.test("a photo that is handed back or not checked is no other for having been measured", async () => {
  const again = measuring(BOTH, { scan: () => Promise.resolve(unanswered("unavailable")) });
  assertEquals((await createMeetMediaWorker(again.deps)()).failed, 1);
  assertEquals(again.calls.at(-1), "unanswered:9");
  assertEquals(again.reports, [], "nothing is reported, so nothing is counted twice");

  // The last claim, in a run that is out of time: both are told, and neither answers any more.
  let told: AbortSignal | undefined;
  const last = measuring(BOTH, {
    scan: (_, signal) => cutOff(signal),
    blur: (_, signal) => {
      told = signal;
      return cutOff(signal).then(() => "NO_ANSWER" as const);
    },
  }, ingest({}, { attempts: 7 }));
  assertEquals((await createMeetMediaWorker(last.deps, { budgetMs: 30 })()).ingested, 1);
  assert(told?.aborted);
  assertEquals(last.reports[0].scan, { reason: "unavailable" });
  assertEquals(last.reports[0].quality, { ...LIT, blur: "NO_ANSWER" });
});

Deno.test("no log line says whose photo it was or where it is", async () => {
  const lines: string[] = [];
  const log: MediaWorkerDeps["log"] = (_, message, fields) => void lines.push(JSON.stringify([message, fields]));
  // What a dropped connection's message can read.
  const lost = () => Promise.reject(new TypeError(`error sending request for url (https://x.test/meet-inbox/${MAIN})`));
  const runs: [ClaimedEvent, Partial<MediaWorkerDeps>][] = [
    [ingest(), { scan: () => Promise.resolve(unanswered("unavailable")) }],
    [ingest(), { scan: () => Promise.resolve(unanswered("refused")) }],
    [ingest(), { scan: () => Promise.resolve(checked({ ...CLEAN, adult: "VERY_LIKELY" })) }],
    [ingest(), { remove: lost }],
    [ingest(), { complete: lost }],
    [ingest(), { complete: () => Promise.reject(new CallFailed("complete", "503")), fail: lost }],
    [ingest(), { download: () => Promise.resolve(null) }],
    [ingest({ thumb_inbox_path: MAIN }), {}],
  ];
  for (const [event, overrides] of runs) {
    await createMeetMediaWorker(harness([event], inbox(), { log, ...overrides }).deps)();
  }
  await createMeetMediaWorker(measuring(BOTH, { log, blur: () => Promise.resolve("VERY_LIKELY") }).deps)();
  assertEquals(
    lines.map((l) => JSON.parse(l)).map(([m, { error }]) => [m.replace("meet_media.worker.", ""), error].join(" ")),
    [
      ...["check_again ", "unchecked ", "inbox_left TypeError", "retry TypeError"],
      ...["retry complete 503", "not_settled TypeError", "rejected ", "refused_payload "],
    ],
  );
  for (const line of lines) assert(!/[0-9a-f]{8}-|meet-|LIKELY/.test(line), line);
});
