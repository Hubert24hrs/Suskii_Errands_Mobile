// The outbox's third reader. It claims the `storage` aggregate and removes objects through the
// Storage API, because Storage refuses direct deletes from storage.objects (storage.protect_delete)
// and erasure runs in SQL (audit 2026-09-27 Y.30). Three events:
//
//   storage.erase_prefix  {bucket, prefix,  one owner's whole folder (account erasure, a deleted
//                          preserve?}       Meet profile)
//   storage.erase_object  {bucket, path,    one object (a Meet photo or status taken down or
//                          preserve?}       removed, a verification selfie past its retention)
//   storage.copy_object   {bucket, from,    a Meet photo copied into its profile's evidence
//                          to}              folder, `e/<report>/`, for a moderator (M1-PR4)
//   storage.erase_evidence {bucket,         one report's evidence folder, `e/<report>/`, once
//                          report_id}       its retention has passed (M1-PR8, `meet-daily`)
//
// Evidence is the one thing an erasure must not take: a `meet-media` erase_prefix leaves the
// profile's `e/` folder alone, and both erasures first make every copy their `preserve` list
// names, so a photo erased before the worker reached a report's copy event (the outbox promises no
// order, and two workers may run at once) still leaves what was reported. A copy that fails for a
// reason worth retrying fails the erasure with it: nothing is erased until the evidence is safe.
//
// Deleting is the one thing a worker must never do too much of, so each event is checked before
// anything is listed or removed: the bucket must be on the allowlist, the prefix or path must sit
// in the event's own folder (the aggregate id), and an object path must have exactly the shape its
// bucket stores. An empty or malformed prefix would otherwise name the whole bucket, and a path
// with `..` or a stray segment would name something else.

export type ClaimedEvent = {
  id: number;
  aggregate: string;
  aggregate_id: string;
  event_type: string;
  payload: Record<string, unknown>;
  attempts: number;
};

export type StoredEntry = { name: string; isFolder: boolean };

export type WorkerDeps = {
  claim(aggregates: string[], limit: number): Promise<ClaimedEvent[]>;
  complete(id: number): Promise<void>;
  fail(id: number, reasonKey: string, retry: boolean): Promise<void>;
  /** One page of a folder's entries (names relative to the folder). */
  list(bucket: string, folder: string, limit: number, offset: number): Promise<StoredEntry[]>;
  remove(bucket: string, paths: string[]): Promise<void>;
  /**
   * Copies one object within a bucket. "exists" when the destination is already there (a retry),
   * "missing" when the source is gone and the destination is not there either.
   */
  copy(bucket: string, from: string, to: string): Promise<"copied" | "exists" | "missing">;
  log(level: "info" | "warn" | "error", message: string, fields?: Record<string, unknown>): void;
};

export type WorkerResult = { claimed: number; completed: number; failed: number; removed: number };

/**
 * Buckets erasure may delete from. kyc-docs is kept for its legal retention period and is never
 * here. The Meet buckets (Meet v5 design §2.7): `meet-inbox` and `meet-verify` are foldered by the
 * uploader's auth uid, `meet-media` by the opaque Meet profile id. `dispute-evidence` (ADR-0058) is
 * foldered by dispute id, and only the database's retention purge erases it, once per dispute.
 */
export const ERASABLE_BUCKETS: ReadonlySet<string> = new Set([
  "avatars",
  "dispute-evidence",
  "meet-inbox",
  "meet-media",
  "meet-verify",
]);

const UUID = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}";
const USER_FOLDER = new RegExp(`^${UUID}/$`);

/**
 * The only object paths `storage.erase_object` may name, per bucket. A bucket without an entry
 * (avatars) is erased by folder only. Folder and file names are lower-case uuids, so no pattern
 * admits `..`, an empty segment or a nested folder.
 */
export const ERASABLE_OBJECTS: Readonly<Record<string, RegExp>> = {
  "meet-media": new RegExp(`^${UUID}/(p|pt|s)/${UUID}\\.(jpg|png|webp)$`),
  "meet-inbox": new RegExp(`^${UUID}/${UUID}\\.(jpg|png|webp)$`),
  "meet-verify": new RegExp(`^${UUID}/${UUID}\\.jpg$`),
};

/** Where a Meet photo is stored, and where its evidence copy goes (`<profile>/e/<report>/<file>`). */
const MEET_SOURCE = new RegExp(`^(${UUID})/(p|pt|s)/(${UUID}\\.(jpg|png|webp))$`);
const MEET_EVIDENCE = new RegExp(`^(${UUID})/e/${UUID}/(${UUID}\\.(jpg|png|webp))$`);
const REPORT_ID = new RegExp(`^${UUID}$`);

export type CopyPair = { from: string; to: string };

const PAGE = 1000;

/** The event's bucket and prefix when both are safe to act on, else null. */
export function erasureTarget(
  event: ClaimedEvent,
): { bucket: string; prefix: string } | null {
  const bucket = event.payload?.["bucket"];
  const prefix = event.payload?.["prefix"];
  if (typeof bucket !== "string" || !ERASABLE_BUCKETS.has(bucket)) return null;
  if (typeof prefix !== "string" || !USER_FOLDER.test(prefix)) return null;
  // The folder must be the one the event is about (a user, or a dispute), not merely any folder.
  if (prefix !== `${event.aggregate_id}/`) return null;
  return { bucket, prefix };
}

/** The event's bucket and object path when both are safe to act on, else null. */
export function objectTarget(
  event: ClaimedEvent,
): { bucket: string; path: string } | null {
  const bucket = event.payload?.["bucket"];
  const path = event.payload?.["path"];
  if (typeof bucket !== "string" || !ERASABLE_BUCKETS.has(bucket)) return null;
  const shape = ERASABLE_OBJECTS[bucket];
  if (!shape || typeof path !== "string" || !shape.test(path)) return null;
  // The object must sit in the folder the event is about, not merely in any folder.
  if (!path.startsWith(`${event.aggregate_id}/`)) return null;
  return { bucket, path };
}

/**
 * A copy from a stored Meet photo to its own profile's evidence folder, or null. Both paths sit in
 * the event's folder and name the same file, so a copy can neither leave the profile nor rename.
 */
export function copyPair(aggregateId: string, value: unknown): CopyPair | null {
  if (typeof value !== "object" || value === null) return null;
  const from = (value as Record<string, unknown>)["from"];
  const to = (value as Record<string, unknown>)["to"];
  if (typeof from !== "string" || typeof to !== "string") return null;
  const source = MEET_SOURCE.exec(from);
  const evidence = MEET_EVIDENCE.exec(to);
  if (!source || !evidence) return null;
  if (source[1] !== aggregateId || evidence[1] !== aggregateId || source[3] !== evidence[2]) return null;
  return { from, to };
}

/**
 * The one report's evidence folder an expired report names, or null. Only `meet-media` holds
 * evidence, the folder is the event's own profile, and the report id is a bare uuid, so the
 * folder is always exactly `<profile>/e/<report>` and never the profile's photos or another
 * report's copies. Only the database's retention purge emits this event (`erase_object` refuses
 * an `e/` path, so neither an owner's nor a moderator's erasure can reach evidence).
 */
export function evidenceTarget(event: ClaimedEvent): { bucket: string; folder: string } | null {
  const bucket = event.payload?.["bucket"];
  const report = event.payload?.["report_id"];
  if (bucket !== "meet-media") return null;
  if (typeof report !== "string" || !REPORT_ID.test(report)) return null;
  if (!REPORT_ID.test(event.aggregate_id)) return null;
  return { bucket, folder: `${event.aggregate_id}/e/${report}` };
}

/** The event's copy when it is safe to make, else null. Only `meet-media` holds evidence. */
export function copyTarget(event: ClaimedEvent): { bucket: string; pair: CopyPair } | null {
  const bucket = event.payload?.["bucket"];
  if (bucket !== "meet-media") return null;
  const pair = copyPair(event.aggregate_id, event.payload);
  return pair ? { bucket, pair } : null;
}

/**
 * The copies an erasure must make first: none when the payload has no `preserve`, null when any
 * entry is unsafe (the whole event is refused rather than half-honoured).
 */
export function preserveList(event: ClaimedEvent, bucket: string): CopyPair[] | null {
  const preserve = event.payload?.["preserve"];
  if (preserve === undefined || preserve === null) return [];
  if (!Array.isArray(preserve) || (preserve.length > 0 && bucket !== "meet-media")) return null;
  const pairs: CopyPair[] = [];
  for (const entry of preserve) {
    const pair = copyPair(event.aggregate_id, entry);
    if (!pair) return null;
    pairs.push(pair);
  }
  return pairs;
}

async function collect(
  deps: WorkerDeps,
  bucket: string,
  folder: string,
  skip: (path: string) => boolean = () => false,
): Promise<string[]> {
  const paths: string[] = [];
  for (let offset = 0;; offset += PAGE) {
    const page = await deps.list(bucket, folder, PAGE, offset);
    for (const entry of page) {
      const path = `${folder}/${entry.name}`;
      if (skip(path)) continue;
      if (entry.isFolder) paths.push(...await collect(deps, bucket, path, skip));
      else paths.push(path);
    }
    if (page.length < PAGE) return paths;
  }
}

export function createStorageWorker(deps: WorkerDeps) {
  return async function run(limit = 20): Promise<WorkerResult> {
    const events = await deps.claim(["storage"], limit);
    let completed = 0, failed = 0, removed = 0;

    for (const event of events) {
      if (event.event_type === "storage.copy_object") {
        const target = copyTarget(event);
        if (!target) {
          deps.log("error", "storage.worker.refused_target", { event_id: event.id });
          await deps.fail(event.id, "ERR_INVALID_PAYLOAD", false);
          failed++;
          continue;
        }
        try {
          const outcome = await deps.copy(target.bucket, target.pair.from, target.pair.to);
          if (outcome === "missing") {
            // Nothing left to copy and nothing to retry for: the report keeps its snapshot.
            deps.log("error", "storage.worker.evidence_source_missing", { event_id: event.id });
            await deps.fail(event.id, "ERR_SOURCE_MISSING", false);
            failed++;
            continue;
          }
          await deps.complete(event.id);
          completed++;
          deps.log("info", "storage.worker.copied", { event_id: event.id, outcome });
        } catch (error) {
          deps.log("warn", "storage.worker.retry", {
            event_id: event.id,
            error: error instanceof Error ? error.message : String(error),
          });
          await deps.fail(event.id, "ERR_STORAGE_UNAVAILABLE", true);
          failed++;
        }
        continue;
      }
      if (event.event_type === "storage.erase_object") {
        const object = objectTarget(event);
        const preserve = object ? preserveList(event, object.bucket) : null;
        // An object's preserve list copies that object and nothing else.
        if (!object || !preserve || preserve.some((pair) => pair.from !== object.path)) {
          deps.log("error", "storage.worker.refused_target", { event_id: event.id });
          await deps.fail(event.id, "ERR_INVALID_PAYLOAD", false);
          failed++;
          continue;
        }
        try {
          for (const pair of preserve) {
            if (await deps.copy(object.bucket, pair.from, pair.to) === "missing") {
              deps.log("error", "storage.worker.evidence_source_missing", { event_id: event.id });
            }
          }
          // Removing an object that is already gone succeeds, so a retry is harmless.
          await deps.remove(object.bucket, [object.path]);
          removed += 1;
          await deps.complete(event.id);
          completed++;
          deps.log("info", "storage.worker.erased", { event_id: event.id, bucket: object.bucket, objects: 1 });
        } catch (error) {
          deps.log("warn", "storage.worker.retry", {
            event_id: event.id,
            error: error instanceof Error ? error.message : String(error),
          });
          await deps.fail(event.id, "ERR_STORAGE_UNAVAILABLE", true);
          failed++;
        }
        continue;
      }
      if (event.event_type === "storage.erase_evidence") {
        const evidence = evidenceTarget(event);
        if (!evidence) {
          deps.log("error", "storage.worker.refused_target", { event_id: event.id });
          await deps.fail(event.id, "ERR_INVALID_PAYLOAD", false);
          failed++;
          continue;
        }
        try {
          // Listing a folder that is gone (never copied, or a retry) finds nothing to remove.
          const paths = await collect(deps, evidence.bucket, evidence.folder);
          for (let i = 0; i < paths.length; i += PAGE) {
            await deps.remove(evidence.bucket, paths.slice(i, i + PAGE));
          }
          removed += paths.length;
          await deps.complete(event.id);
          completed++;
          deps.log("info", "storage.worker.evidence_erased", { event_id: event.id, objects: paths.length });
        } catch (error) {
          deps.log("warn", "storage.worker.retry", {
            event_id: event.id,
            error: error instanceof Error ? error.message : String(error),
          });
          await deps.fail(event.id, "ERR_STORAGE_UNAVAILABLE", true);
          failed++;
        }
        continue;
      }
      if (event.event_type !== "storage.erase_prefix") {
        // Only erasure writes this aggregate, so anything else is a bug upstream: kept visible
        // as a failure rather than completed unread.
        deps.log("error", "storage.worker.unknown_event", {
          event_id: event.id,
          event_type: event.event_type,
        });
        await deps.fail(event.id, "ERR_UNKNOWN_EVENT", false);
        failed++;
        continue;
      }
      const target = erasureTarget(event);
      const preserve = target ? preserveList(event, target.bucket) : null;
      if (!target || !preserve) {
        deps.log("error", "storage.worker.refused_target", { event_id: event.id });
        await deps.fail(event.id, "ERR_INVALID_PAYLOAD", false);
        failed++;
        continue;
      }
      try {
        for (const pair of preserve) {
          if (await deps.copy(target.bucket, pair.from, pair.to) === "missing") {
            deps.log("error", "storage.worker.evidence_source_missing", { event_id: event.id });
          }
        }
        const evidence = `${target.prefix}e`;
        const paths = await collect(
          deps,
          target.bucket,
          target.prefix.slice(0, -1),
          (path) => target.bucket === "meet-media" && path === evidence,
        );
        for (let i = 0; i < paths.length; i += PAGE) {
          await deps.remove(target.bucket, paths.slice(i, i + PAGE));
        }
        removed += paths.length;
        await deps.complete(event.id);
        completed++;
        deps.log("info", "storage.worker.erased", {
          event_id: event.id,
          bucket: target.bucket,
          objects: paths.length,
        });
      } catch (error) {
        deps.log("warn", "storage.worker.retry", {
          event_id: event.id,
          error: error instanceof Error ? error.message : String(error),
        });
        await deps.fail(event.id, "ERR_STORAGE_UNAVAILABLE", true);
        failed++;
      }
    }
    return { claimed: events.length, completed, failed, removed };
  };
}
