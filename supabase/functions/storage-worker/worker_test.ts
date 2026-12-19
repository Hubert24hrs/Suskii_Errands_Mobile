import { assertEquals } from "@std/assert";
import {
  type ClaimedEvent,
  copyPair,
  createStorageWorker,
  erasureTarget,
  evidenceTarget,
  objectTarget,
  type StoredEntry,
  type WorkerDeps,
} from "./handler.ts";

const USER = "11111111-1111-4111-8111-111111111111";

function erase(payload: Record<string, unknown>, extra: Partial<ClaimedEvent> = {}): ClaimedEvent {
  return {
    id: 7,
    aggregate: "storage",
    aggregate_id: USER,
    event_type: "storage.erase_prefix",
    payload,
    attempts: 1,
    ...extra,
  };
}

/** An in-memory bucket keyed by full path. */
function fakeStorage(files: string[]) {
  const store = new Set(files);
  const removed: string[] = [];
  const list = (_bucket: string, folder: string, limit: number, offset: number): Promise<StoredEntry[]> => {
    const prefix = `${folder}/`;
    const children = new Map<string, boolean>();
    for (const path of store) {
      if (!path.startsWith(prefix)) continue;
      const rest = path.slice(prefix.length);
      const [head, ...tail] = rest.split("/");
      children.set(head, tail.length > 0 || children.get(head) === true);
    }
    const entries = [...children.entries()].sort().map(([name, isFolder]) => ({ name, isFolder }));
    return Promise.resolve(entries.slice(offset, offset + limit));
  };
  const remove = (_bucket: string, paths: string[]) => {
    for (const p of paths) {
      store.delete(p);
      removed.push(p);
    }
    return Promise.resolve();
  };
  const copied: string[] = [];
  const copy = (_bucket: string, from: string, to: string): Promise<"copied" | "exists" | "missing"> => {
    if (store.has(to)) return Promise.resolve("exists");
    if (!store.has(from)) return Promise.resolve("missing");
    store.add(to);
    copied.push(to);
    return Promise.resolve("copied");
  };
  return { store, removed, copied, list, remove, copy };
}

function deps(events: ClaimedEvent[], storage = fakeStorage([]), overrides: Partial<WorkerDeps> = {}) {
  const calls: string[] = [];
  const base: WorkerDeps = {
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
    list: storage.list,
    remove: storage.remove,
    copy: storage.copy,
    log: () => {},
    ...overrides,
  };
  return { deps: base, calls };
}

Deno.test("claims only the storage aggregate", async () => {
  const { deps: d, calls } = deps([]);
  await createStorageWorker(d)();
  assertEquals(calls, ["claim:storage"]);
});

Deno.test("removes every object in the user's folder, nested ones included, and nothing else", async () => {
  const storage = fakeStorage([
    `${USER}/avatar.jpg`,
    `${USER}/old/avatar-2025.jpg`,
    "22222222-2222-4222-8222-222222222222/avatar.jpg",
  ]);
  const { deps: d, calls } = deps([erase({ bucket: "avatars", prefix: `${USER}/` })], storage);
  const result = await createStorageWorker(d)();
  assertEquals(storage.removed.sort(), [`${USER}/avatar.jpg`, `${USER}/old/avatar-2025.jpg`]);
  assertEquals([...storage.store], ["22222222-2222-4222-8222-222222222222/avatar.jpg"]);
  assertEquals(calls.at(-1), "complete:7");
  assertEquals(result, { claimed: 1, completed: 1, failed: 0, removed: 2 });
});

Deno.test("an empty folder is still a completed erasure", async () => {
  const { deps: d, calls } = deps([erase({ bucket: "avatars", prefix: `${USER}/` })]);
  const result = await createStorageWorker(d)();
  assertEquals(calls.at(-1), "complete:7");
  assertEquals(result.removed, 0);
});

Deno.test("pages through a folder larger than one listing", async () => {
  const files = Array.from({ length: 2500 }, (_, i) => `${USER}/f${String(i).padStart(4, "0")}.jpg`);
  const storage = fakeStorage(files);
  const { deps: d } = deps([erase({ bucket: "avatars", prefix: `${USER}/` })], storage);
  const result = await createStorageWorker(d)();
  assertEquals(result.removed, 2500);
  assertEquals(storage.store.size, 0);
});

Deno.test("never acts on a prefix that is not exactly the event's own user folder", () => {
  const bad = [
    "", // the whole bucket
    "/",
    USER, // no trailing slash: would also match a sibling named USER + "x"
    `${USER}/sub/`,
    "22222222-2222-4222-8222-222222222222/", // somebody else
    "../",
  ];
  for (const prefix of bad) {
    assertEquals(erasureTarget(erase({ bucket: "avatars", prefix })), null, `prefix ${JSON.stringify(prefix)}`);
  }
  assertEquals(erasureTarget(erase({ bucket: "avatars", prefix: `${USER}/` })), {
    bucket: "avatars",
    prefix: `${USER}/`,
  });
});

Deno.test("refuses a bucket outside the allowlist, identity documents above all", async () => {
  const storage = fakeStorage([`${USER}/passport.jpg`]);
  const { deps: d, calls } = deps([erase({ bucket: "kyc-docs", prefix: `${USER}/` })], storage);
  await createStorageWorker(d)();
  assertEquals(storage.removed, []);
  assertEquals(calls.at(-1), "fail:7:ERR_INVALID_PAYLOAD:false");
});

Deno.test("erases a dispute's evidence folder, both sides' files, and nothing beside it", async () => {
  const dispute = "66666666-6666-4666-8666-666666666666";
  const other = "77777777-7777-4777-8777-777777777777";
  const storage = fakeStorage([
    `${dispute}/${USER}/a.jpg`,
    `${dispute}/${USER}/b.webp`,
    `${dispute}/22222222-2222-4222-8222-222222222222/c.png`,
    `${other}/${USER}/d.jpg`,
  ]);
  const { deps: d, calls } = deps(
    [erase({ bucket: "dispute-evidence", prefix: `${dispute}/` }, { aggregate_id: dispute })],
    storage,
  );
  const result = await createStorageWorker(d)();
  assertEquals(storage.removed.sort(), [
    `${dispute}/${USER}/a.jpg`,
    `${dispute}/${USER}/b.webp`,
    `${dispute}/22222222-2222-4222-8222-222222222222/c.png`,
  ]);
  assertEquals([...storage.store], [`${other}/${USER}/d.jpg`], "another dispute's folder is untouched");
  assertEquals(calls.at(-1), "complete:7");
  assertEquals(result, { claimed: 1, completed: 1, failed: 0, removed: 3 });
});

Deno.test("a dispute's folder is erased only by an event about that dispute", () => {
  const dispute = "66666666-6666-4666-8666-666666666666";
  assertEquals(
    erasureTarget(erase({ bucket: "dispute-evidence", prefix: `${dispute}/` }, { aggregate_id: USER })),
    null,
  );
  assertEquals(
    objectTarget(eraseObject({ bucket: "dispute-evidence", path: `${dispute}/${USER}/a.jpg` }, dispute)),
    null,
    "and never one file at a time",
  );
});

Deno.test("an unknown event type fails without retry instead of being completed unread", async () => {
  const { deps: d, calls } = deps([erase({}, { event_type: "storage.something_else" })]);
  await createStorageWorker(d)();
  assertEquals(calls.at(-1), "fail:7:ERR_UNKNOWN_EVENT:false");
});

Deno.test("a Storage outage is retried", async () => {
  const storage = fakeStorage([`${USER}/avatar.jpg`]);
  const { deps: d, calls } = deps([erase({ bucket: "avatars", prefix: `${USER}/` })], storage, {
    remove: () => Promise.reject(new Error("503")),
  });
  await createStorageWorker(d)();
  assertEquals(calls.at(-1), "fail:7:ERR_STORAGE_UNAVAILABLE:true");
});

// ---------------------------------------------------------------------------
// storage.erase_object (Meet v5 design §2.7): one object, in an allowlisted bucket, in the
// event's own folder, in exactly the shape that bucket stores.
// ---------------------------------------------------------------------------
const PROFILE = "33333333-3333-4333-8333-333333333333";
const ITEM = "44444444-4444-4444-8444-444444444444";

function eraseObject(payload: Record<string, unknown>, aggregateId = PROFILE): ClaimedEvent {
  return erase(payload, { event_type: "storage.erase_object", aggregate_id: aggregateId });
}

Deno.test("erase_object removes exactly the one Meet object it names", async () => {
  const storage = fakeStorage([
    `${PROFILE}/p/${ITEM}.jpg`,
    `${PROFILE}/pt/${ITEM}.jpg`,
    `${PROFILE}/p/55555555-5555-4555-8555-555555555555.jpg`,
  ]);
  const { deps: d, calls } = deps([eraseObject({ bucket: "meet-media", path: `${PROFILE}/p/${ITEM}.jpg` })], storage);
  const result = await createStorageWorker(d)();
  assertEquals(storage.removed, [`${PROFILE}/p/${ITEM}.jpg`]);
  assertEquals(storage.store.size, 2, "the thumbnail and the other photo are untouched");
  assertEquals(calls.at(-1), "complete:7");
  assertEquals(result, { claimed: 1, completed: 1, failed: 0, removed: 1 });
});

Deno.test("erase_object accepts each Meet bucket's own shape", () => {
  const ok: [string, string, string][] = [
    ["meet-media", PROFILE, `${PROFILE}/pt/${ITEM}.webp`],
    ["meet-media", PROFILE, `${PROFILE}/s/${ITEM}.png`],
    ["meet-inbox", USER, `${USER}/${ITEM}.jpg`],
    ["meet-verify", USER, `${USER}/${ITEM}.jpg`],
  ];
  for (const [bucket, owner, path] of ok) {
    assertEquals(objectTarget(eraseObject({ bucket, path }, owner)), { bucket, path }, `${bucket} ${path}`);
  }
});

Deno.test("erase_object refuses a wrong bucket, a wrong folder, traversal and any other shape", async () => {
  const bad: [Record<string, unknown>, string][] = [
    [{ bucket: "kyc-docs", path: `${PROFILE}/${ITEM}.jpg` }, "identity documents are never erasable"],
    [{ bucket: "avatars", path: `${PROFILE}/avatar.jpg` }, "avatars go by folder only"],
    [{ bucket: "chat-media", path: `${PROFILE}/p/${ITEM}.jpg` }, "a bucket not on the list"],
    [{ bucket: "meet-media", path: `22222222-2222-4222-8222-222222222222/p/${ITEM}.jpg` }, "somebody else's folder"],
    [{ bucket: "meet-media", path: `${PROFILE}/../22222222-2222-4222-8222-222222222222/p/${ITEM}.jpg` }, "traversal"],
    [{ bucket: "meet-media", path: `${PROFILE}/p/../../${ITEM}.jpg` }, "traversal inside the folder"],
    [{ bucket: "meet-media", path: `${PROFILE}/p/${ITEM}.jpg/..` }, "a trailing parent"],
    [{ bucket: "meet-media", path: `${PROFILE}//p/${ITEM}.jpg` }, "an empty segment"],
    [{ bucket: "meet-media", path: `${PROFILE}/e/${ITEM}/${ITEM}.jpg` }, "evidence copies are not erasable this way"],
    [{ bucket: "meet-media", path: `${PROFILE}/p/${ITEM}.gif` }, "a type the bucket never stores"],
    [{ bucket: "meet-media", path: `${PROFILE}/` }, "a folder is not an object"],
    [
      { bucket: "meet-media", path: `${PROFILE}/p/ABCDEF44-4444-4444-8444-444444444444.jpg` },
      "upper case is not what the server writes",
    ],
    [{ bucket: "meet-verify", path: `${PROFILE}/${ITEM}.png` }, "selfies are JPEG only"],
    [{ bucket: "meet-inbox", path: `${PROFILE}/p/${ITEM}.jpg` }, "the inbox has no subfolders"],
    [{ bucket: "meet-media", path: 42 }, "not a string"],
    [{ bucket: "meet-media" }, "no path"],
  ];
  for (const [payload, why] of bad) {
    assertEquals(objectTarget(eraseObject(payload)), null, why);
    const storage = fakeStorage([`${PROFILE}/p/${ITEM}.jpg`]);
    const { deps: d, calls } = deps([eraseObject(payload)], storage);
    await createStorageWorker(d)();
    assertEquals(storage.removed, [], why);
    assertEquals(calls.at(-1), "fail:7:ERR_INVALID_PAYLOAD:false", why);
  }
});

Deno.test("a Meet profile's folder is erased by prefix like any other", async () => {
  const storage = fakeStorage([`${PROFILE}/p/${ITEM}.jpg`, `${PROFILE}/pt/${ITEM}.jpg`]);
  const { deps: d } = deps(
    [erase({ bucket: "meet-media", prefix: `${PROFILE}/` }, { aggregate_id: PROFILE })],
    storage,
  );
  const result = await createStorageWorker(d)();
  assertEquals(result.removed, 2);
  assertEquals(storage.store.size, 0);
});

Deno.test("an erase_object outage is retried", async () => {
  const { deps: d, calls } = deps(
    [eraseObject({ bucket: "meet-media", path: `${PROFILE}/p/${ITEM}.jpg` })],
    fakeStorage([]),
    {
      remove: () => Promise.reject(new Error("503")),
    },
  );
  await createStorageWorker(d)();
  assertEquals(calls.at(-1), "fail:7:ERR_STORAGE_UNAVAILABLE:true");
});

// ---------------------------------------------------------------------------
// Meet evidence (M1-PR4): a photo copied into its profile's `e/<report>/` folder, which no
// folder sweep removes, and an erasure that makes every pending copy before it empties a folder.
// ---------------------------------------------------------------------------
const REPORT = "66666666-6666-4666-8666-666666666666";
const SOURCE = `${PROFILE}/p/${ITEM}.jpg`;
const EVIDENCE = `${PROFILE}/e/${REPORT}/${ITEM}.jpg`;

function copyObject(payload: Record<string, unknown>, aggregateId = PROFILE): ClaimedEvent {
  return erase(payload, { event_type: "storage.copy_object", aggregate_id: aggregateId });
}

Deno.test("copy_object copies a Meet photo into its own profile's evidence folder", async () => {
  const storage = fakeStorage([SOURCE]);
  const { deps: d, calls } = deps([copyObject({ bucket: "meet-media", from: SOURCE, to: EVIDENCE })], storage);
  const result = await createStorageWorker(d)();
  assertEquals(storage.copied, [EVIDENCE]);
  assertEquals(storage.store.has(SOURCE), true, "the original is untouched");
  assertEquals(calls.at(-1), "complete:7");
  assertEquals(result, { claimed: 1, completed: 1, failed: 0, removed: 0 });
});

Deno.test("copy_object is harmless twice, and a source already gone fails without retry", async () => {
  const twice = fakeStorage([SOURCE, EVIDENCE]);
  const a = deps([copyObject({ bucket: "meet-media", from: SOURCE, to: EVIDENCE })], twice);
  await createStorageWorker(a.deps)();
  assertEquals(a.calls.at(-1), "complete:7");
  const gone = fakeStorage([]);
  const b = deps([copyObject({ bucket: "meet-media", from: SOURCE, to: EVIDENCE })], gone);
  await createStorageWorker(b.deps)();
  assertEquals(b.calls.at(-1), "fail:7:ERR_SOURCE_MISSING:false");
});

Deno.test("copy_object refuses anything but a photo copied, unrenamed, within its own profile", async () => {
  const other = "22222222-2222-4222-8222-222222222222";
  const bad: [Record<string, unknown>, string][] = [
    [{ bucket: "avatars", from: SOURCE, to: EVIDENCE }, "evidence lives in meet-media only"],
    [{ bucket: "meet-media", from: `${other}/p/${ITEM}.jpg`, to: EVIDENCE }, "from somebody else's folder"],
    [{ bucket: "meet-media", from: SOURCE, to: `${other}/e/${REPORT}/${ITEM}.jpg` }, "into somebody else's"],
    [{ bucket: "meet-media", from: SOURCE, to: `${PROFILE}/e/${REPORT}/${REPORT}.jpg` }, "renamed"],
    [{ bucket: "meet-media", from: SOURCE, to: `${PROFILE}/p/${REPORT}.jpg` }, "not into e/"],
    [{ bucket: "meet-media", from: EVIDENCE, to: `${PROFILE}/e/${ITEM}/${ITEM}.jpg` }, "evidence is not a source"],
    [{ bucket: "meet-media", from: SOURCE, to: `${PROFILE}/e/../p/${ITEM}.jpg` }, "traversal"],
    [{ bucket: "meet-media", from: SOURCE }, "no destination"],
  ];
  for (const [payload, why] of bad) {
    const storage = fakeStorage([SOURCE]);
    const { deps: d, calls } = deps([copyObject(payload)], storage);
    await createStorageWorker(d)();
    assertEquals(storage.copied, [], why);
    assertEquals(calls.at(-1), "fail:7:ERR_INVALID_PAYLOAD:false", why);
  }
  assertEquals(copyPair(PROFILE, { from: SOURCE, to: EVIDENCE }), { from: SOURCE, to: EVIDENCE });
});

Deno.test("a Meet profile's folder sweep leaves e/ alone and makes pending copies first", async () => {
  const kept = `${PROFILE}/e/55555555-5555-4555-8555-555555555555/${ITEM}.png`;
  const storage = fakeStorage([SOURCE, `${PROFILE}/pt/${ITEM}.jpg`, kept]);
  const { deps: d, calls } = deps(
    [erase({ bucket: "meet-media", prefix: `${PROFILE}/`, preserve: [{ from: SOURCE, to: EVIDENCE }] }, {
      aggregate_id: PROFILE,
    })],
    storage,
  );
  const result = await createStorageWorker(d)();
  assertEquals(storage.copied, [EVIDENCE], "the pending copy is made before anything is erased");
  assertEquals([...storage.store].sort(), [EVIDENCE, kept].sort(), "only the evidence folder survives");
  assertEquals(result.removed, 2);
  assertEquals(calls.at(-1), "complete:7");
});

Deno.test("an erase_prefix with an unsafe preserve entry is refused whole", async () => {
  const storage = fakeStorage([SOURCE]);
  const { deps: d, calls } = deps(
    [erase({
      bucket: "meet-media",
      prefix: `${PROFILE}/`,
      preserve: [{ from: SOURCE, to: `22222222-2222-4222-8222-222222222222/e/${REPORT}/${ITEM}.jpg` }],
    }, { aggregate_id: PROFILE })],
    storage,
  );
  await createStorageWorker(d)();
  assertEquals(storage.removed, []);
  assertEquals(calls.at(-1), "fail:7:ERR_INVALID_PAYLOAD:false");
});

Deno.test("another bucket's folder sweep still takes everything, an e folder included", async () => {
  const storage = fakeStorage([`${USER}/e/avatar.jpg`, `${USER}/avatar.jpg`]);
  const { deps: d } = deps([erase({ bucket: "avatars", prefix: `${USER}/` })], storage);
  const result = await createStorageWorker(d)();
  assertEquals(result.removed, 2);
});

// ---------------------------------------------------------------------------
// One photo's erasure carries its evidence copies too (M1-PR4's review): the report's own
// copy_object and the owner's or a moderator's erase_object reach the worker in no promised order.
// ---------------------------------------------------------------------------
Deno.test("erase_object makes the evidence copies it carries before it erases the photo", async () => {
  const storage = fakeStorage([SOURCE]);
  const { deps: d, calls } = deps(
    [eraseObject({ bucket: "meet-media", path: SOURCE, preserve: [{ from: SOURCE, to: EVIDENCE }] })],
    storage,
  );
  const result = await createStorageWorker(d)();
  assertEquals(storage.copied, [EVIDENCE], "the copy is made first");
  assertEquals([...storage.store], [EVIDENCE], "then the photo goes and the evidence stays");
  assertEquals(calls.at(-1), "complete:7");
  assertEquals(result, { claimed: 1, completed: 1, failed: 0, removed: 1 });
});

Deno.test("when the evidence copy fails, the erasure waits and the photo survives", async () => {
  const storage = fakeStorage([SOURCE]);
  let attempts = 0;
  const { deps: d, calls } = deps(
    [
      copyObject({ bucket: "meet-media", from: SOURCE, to: EVIDENCE }),
      { ...eraseObject({ bucket: "meet-media", path: SOURCE, preserve: [{ from: SOURCE, to: EVIDENCE }] }), id: 8 },
    ],
    storage,
    {
      copy: () => {
        attempts++;
        return Promise.reject(new Error("503"));
      },
    },
  );
  const result = await createStorageWorker(d)();
  assertEquals(attempts, 2, "the report's copy and the erasure's own copy both tried");
  assertEquals(storage.removed, [], "nothing is erased while the copy cannot be made");
  assertEquals(storage.store.has(SOURCE), true, "the reported photo survives for the retry");
  assertEquals(calls.slice(-2), ["fail:7:ERR_STORAGE_UNAVAILABLE:true", "fail:8:ERR_STORAGE_UNAVAILABLE:true"]);
  assertEquals(result, { claimed: 2, completed: 0, failed: 2, removed: 0 });
});

Deno.test("an erase_object whose copy is already made, or whose source is gone, still erases", async () => {
  const done = fakeStorage([SOURCE, EVIDENCE]);
  const a = deps(
    [eraseObject({ bucket: "meet-media", path: SOURCE, preserve: [{ from: SOURCE, to: EVIDENCE }] })],
    done,
  );
  await createStorageWorker(a.deps)();
  assertEquals([...done.store], [EVIDENCE]);
  assertEquals(a.calls.at(-1), "complete:7");
  const gone = fakeStorage([]);
  const b = deps(
    [eraseObject({ bucket: "meet-media", path: SOURCE, preserve: [{ from: SOURCE, to: EVIDENCE }] })],
    gone,
  );
  await createStorageWorker(b.deps)();
  assertEquals(b.calls.at(-1), "complete:7", "nothing left to keep is not a reason to retry for ever");
});

Deno.test("an erase_object preserve entry must copy the object it erases, safely", async () => {
  const other = `${PROFILE}/p/55555555-5555-4555-8555-555555555555.jpg`;
  const bad: [Record<string, unknown>, string][] = [
    [
      {
        bucket: "meet-media",
        path: SOURCE,
        preserve: [{ from: other, to: `${PROFILE}/e/${REPORT}/55555555-5555-4555-8555-555555555555.jpg` }],
      },
      "a copy of some other photo",
    ],
    [
      {
        bucket: "meet-media",
        path: SOURCE,
        preserve: [{ from: SOURCE, to: `22222222-2222-4222-8222-222222222222/e/${REPORT}/${ITEM}.jpg` }],
      },
      "a copy into somebody else's folder",
    ],
    [{ bucket: "meet-media", path: SOURCE, preserve: "all" }, "not a list"],
    [
      { bucket: "meet-inbox", path: `${USER}/${ITEM}.jpg`, preserve: [{ from: SOURCE, to: EVIDENCE }] },
      "evidence is meet-media's",
    ],
  ];
  for (const [payload, why] of bad) {
    const owner = payload.bucket === "meet-inbox" ? USER : PROFILE;
    const storage = fakeStorage([SOURCE, other, `${USER}/${ITEM}.jpg`]);
    const { deps: d, calls } = deps([eraseObject(payload, owner)], storage);
    await createStorageWorker(d)();
    assertEquals(storage.removed, [], why);
    assertEquals(storage.copied, [], why);
    assertEquals(calls.at(-1), "fail:7:ERR_INVALID_PAYLOAD:false", why);
  }
});

// ---------------------------------------------------------------------------
// storage.erase_evidence (M1-PR8): one report's evidence folder, once the database's retention
// purge says its time is up, and nothing else in the profile's folder.
// ---------------------------------------------------------------------------
function eraseEvidence(payload: Record<string, unknown>, aggregateId = PROFILE): ClaimedEvent {
  return erase(payload, { event_type: "storage.erase_evidence", aggregate_id: aggregateId });
}

Deno.test("erase_evidence removes one report's copies and nothing else", async () => {
  const otherReport = `${PROFILE}/e/55555555-5555-4555-8555-555555555555/${ITEM}.jpg`;
  const storage = fakeStorage([
    EVIDENCE,
    `${PROFILE}/e/${REPORT}/55555555-5555-4555-8555-555555555555.png`,
    otherReport,
    SOURCE,
  ]);
  const { deps: d, calls } = deps([eraseEvidence({ bucket: "meet-media", report_id: REPORT })], storage);
  const result = await createStorageWorker(d)();
  assertEquals(
    storage.removed.sort(),
    [EVIDENCE, `${PROFILE}/e/${REPORT}/55555555-5555-4555-8555-555555555555.png`].sort(),
  );
  assertEquals([...storage.store].sort(), [otherReport, SOURCE].sort(), "another report's copy and the photo stay");
  assertEquals(calls.at(-1), "complete:7");
  assertEquals(result, { claimed: 1, completed: 1, failed: 0, removed: 2 });
});

Deno.test("erase_evidence of a folder already gone completes", async () => {
  const { deps: d, calls } = deps([eraseEvidence({ bucket: "meet-media", report_id: REPORT })], fakeStorage([]));
  const result = await createStorageWorker(d)();
  assertEquals(calls.at(-1), "complete:7", "a retry, or a copy never made, is not a failure");
  assertEquals(result.removed, 0);
});

Deno.test("erase_evidence refuses anything but one report's folder in its own profile", async () => {
  const bad: [Record<string, unknown>, string, string][] = [
    [{ bucket: "avatars", report_id: REPORT }, PROFILE, "evidence is meet-media's"],
    [{ bucket: "meet-media" }, PROFILE, "no report"],
    [{ bucket: "meet-media", report_id: "" }, PROFILE, "an empty report would name the whole e/ folder"],
    [{ bucket: "meet-media", report_id: `${REPORT}/..` }, PROFILE, "traversal"],
    [{ bucket: "meet-media", report_id: `../${REPORT}` }, PROFILE, "traversal before"],
    [
      { bucket: "meet-media", report_id: "ABCDEF66-6666-4666-8666-666666666666" },
      PROFILE,
      "not what the server writes",
    ],
    [{ bucket: "meet-media", report_id: 42 }, PROFILE, "not a string"],
    [{ bucket: "meet-media", report_id: REPORT }, "not-a-profile", "the aggregate must be a profile folder"],
    [{ bucket: "meet-media", report_id: REPORT }, `${PROFILE}/p`, "a folder inside the profile"],
  ];
  for (const [payload, owner, why] of bad) {
    assertEquals(evidenceTarget(eraseEvidence(payload, owner)), null, why);
    const storage = fakeStorage([EVIDENCE, SOURCE]);
    const { deps: d, calls } = deps([eraseEvidence(payload, owner)], storage);
    await createStorageWorker(d)();
    assertEquals(storage.removed, [], why);
    assertEquals(calls.at(-1), "fail:7:ERR_INVALID_PAYLOAD:false", why);
  }
  assertEquals(
    evidenceTarget(eraseEvidence({ bucket: "meet-media", report_id: REPORT })),
    { bucket: "meet-media", folder: `${PROFILE}/e/${REPORT}` },
  );
});

Deno.test("an erase_evidence outage is retried", async () => {
  const { deps: d, calls } = deps(
    [eraseEvidence({ bucket: "meet-media", report_id: REPORT })],
    fakeStorage([EVIDENCE]),
    { remove: () => Promise.reject(new Error("503")) },
  );
  await createStorageWorker(d)();
  assertEquals(calls.at(-1), "fail:7:ERR_STORAGE_UNAVAILABLE:true");
});
