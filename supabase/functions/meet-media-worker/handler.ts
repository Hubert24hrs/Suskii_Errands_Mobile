// The Meet media pipeline's worker (Meet v5 design §2.4, §2.7, §8.5). It claims the `meet_media`
// outbox aggregate, which `meet_submit_photo` writes once per photo and `meet_post_status` once
// per photo status (Meet v5 M1-PR9), and for each one:
//
//   1. downloads the photo and its thumbnail from `meet-inbox/<uid>/`, where only the uploader
//      could write and nobody but this worker can read;
//   2. checks the magic bytes and dimensions and strips metadata byte by byte (no re-encode);
//   3. asks Google what the two pictures show (ADR-0065). Both, because the thumbnail is a file of
//      its own that the uploader chose, and in a list it is the one people see;
//   4. asks the database whether the photo still waits for its files (`gateway_meet_media_waiting`).
//      An event can come back after its photo was decided, and by then the inbox may hold another
//      picture under the same names: nothing is ever written over a decided photo;
//   5. writes both to `meet-media/<profile_id>/p|pt/<photo_id>.<ext>`, or for a status to
//      `meet-media/<profile_id>/s/<status_id>.<ext>` and `.../s/<thumb_id>.<ext>` (the one folder
//      the erase allowlist names for a status), a path with no auth uid in it, because these are
//      the files other people's apps fetch (D15);
//   6. reports through `gateway_meet_media_ingested`, with Google's answer or why there is none.
//      The database decides: a clean photo appears at once where that is on (ADR-0031), any other
//      waits for a person and nobody else sees it before that;
//   7. closes the event and only then deletes the inbox copies.
//
// A photo the worker cannot use is reported through `gateway_meet_media_failed` with a reason the
// app can turn into "try another photo"; that is an answer, not a retry. Storage or database
// trouble is retried, and so is a check Google did not answer, a few times.

import type { NotCheckedReason, SafeSearchCheck, SafeSearchLevels } from "../_shared/google/safe_search.ts";
import { MediaError, type MediaFailure, metadataBlocks, stripMetadata } from "../_shared/media/strip_metadata.ts";

export type ClaimedEvent = {
  id: number;
  aggregate: string;
  aggregate_id: string;
  event_type: string;
  payload: Record<string, unknown>;
  attempts: number;
};

export type MediaKind = "photo" | "status";

/** Google's own levels for each picture it rated, and why it did not rate both. */
export type Scan = { main?: SafeSearchLevels; thumb?: SafeSearchLevels; reason?: NotCheckedReason };

export type Ingested = {
  kind: MediaKind;
  id: string;
  mediaPath: string;
  thumbPath: string;
  sha256: string;
  width: number;
  height: number;
  mime: string;
  scan: Scan;
};

export type FailureReason = MediaFailure | "not_found" | "too_large" | "bad_dimensions";

/** A call to Storage or the database that failed. `detail` is its HTTP status and code, never its message. */
export class CallFailed extends Error {
  constructor(call: string, detail: string) {
    super(`${call} ${detail}`);
  }
}

/** A failed call throws `CallFailed`. */
export type MediaWorkerDeps = {
  claim(aggregates: string[], limit: number): Promise<ClaimedEvent[]>;
  complete(id: number): Promise<void>;
  fail(id: number, reasonKey: string, retry: boolean): Promise<void>;
  /** The object's bytes, or null when it does not exist. */
  download(bucket: string, path: string): Promise<Uint8Array | null>;
  upload(bucket: string, path: string, bytes: Uint8Array, contentType: string): Promise<void>;
  remove(bucket: string, paths: string[]): Promise<void>;
  scan: SafeSearchCheck;
  /** Google gave no answer about the event's photo: counts that, and hands the event back for another run. */
  unanswered(id: number): Promise<void>;
  /**
   * Whether the photo still waits for its files. Once it does not, `stored` says that its row names
   * stored files, which are then the database's to erase.
   */
  waiting(kind: string, id: string): Promise<{ waiting: boolean; stored: boolean }>;
  /** False when the photo is no longer waiting for its files (removed, or the profile deleted). */
  ingested(item: Ingested): Promise<boolean>;
  /** False when the photo was no longer waiting, so nothing was recorded. */
  failed(kind: string, id: string, reason: FailureReason): Promise<boolean>;
  log(level: "info" | "warn" | "error", message: string, fields?: Record<string, unknown>): void;
};

export type MediaWorkerResult = {
  claimed: number;
  ingested: number;
  rejected: number;
  discarded: number;
  failed: number;
};

export const INBOX = "meet-inbox";
export const MEDIA = "meet-media";

/** meet-media's own limit; the inbox takes up to 8 MB, and stripping only ever shrinks a file. */
export const MAX_BYTES = 5 * 1024 * 1024;
/** Each side, in pixels. The app sends 1080 px and a 320 px thumbnail (§2.7). */
export const MAIN_SIDE = { min: 320, max: 4096 };
export const THUMB_SIDE = { min: 160, max: 480 };

/** How often Google may leave a photo without an answer; after the last it goes on unchecked. */
const CHECK_ATTEMPTS = 4;
/**
 * The claim from which on nothing is put off any more. After its eighth the outbox gives an event up,
 * and this photo would never leave `processing`; one is left for a report that fails.
 */
const LAST_CLAIM = 7;
/** Photos at a time, so ten that each wait the check's full ten seconds still take only twenty. */
const LANES = 5;
/**
 * After this a run starts nothing new and stops waiting for Google. `private.invoke_edge_worker`
 * hangs up after 30 seconds, and a claim is another run's to take after five minutes, so no photo
 * is checked by two runs at once.
 */
const RUN_BUDGET_MS = 22_000;

const UUID = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}";
const INBOX_PATH = new RegExp(`^(${UUID})/${UUID}\\.(jpg|png|webp)$`);
const ID = new RegExp(`^${UUID}$`);

type Target = {
  kind: MediaKind;
  id: string;
  profileId: string;
  inboxPath: string;
  thumbInboxPath: string;
  /** A status's thumbnail id (`md5(status_id || ':thumb')`, chosen by the database). */
  thumbId?: string;
};

/** The event's photo or photo status when every part of it is well formed, else null. */
export function ingestTarget(event: ClaimedEvent): Target | null {
  const p = event.payload ?? {};
  const { kind, id, profile_id: profileId, inbox_path: inboxPath, thumb_inbox_path: thumbInboxPath } = p;
  if (kind !== "photo" && kind !== "status") return null;
  if (typeof id !== "string" || !ID.test(id)) return null;
  const thumbId = p.thumb_id;
  if (kind === "status" && (typeof thumbId !== "string" || !ID.test(thumbId) || thumbId === id)) return null;
  if (typeof profileId !== "string" || profileId !== event.aggregate_id || !ID.test(profileId)) return null;
  if (typeof inboxPath !== "string" || typeof thumbInboxPath !== "string") return null;
  const main = INBOX_PATH.exec(inboxPath);
  const thumb = INBOX_PATH.exec(thumbInboxPath);
  // Both from one uploader's folder, and two different objects.
  if (!main || !thumb || main[1] !== thumb[1] || inboxPath === thumbInboxPath) return null;
  return kind === "status"
    ? { kind, id, profileId, inboxPath, thumbInboxPath, thumbId: thumbId as string }
    : { kind, id, profileId, inboxPath, thumbInboxPath };
}

/** Where the stored copies go: `p/` and `pt/` for a profile photo, both in `s/` for a status. */
export function storedPaths(target: Target, mainExt: string, thumbExt: string): [string, string] {
  if (target.kind === "status") {
    return [`${target.profileId}/s/${target.id}.${mainExt}`, `${target.profileId}/s/${target.thumbId}.${thumbExt}`];
  }
  return [`${target.profileId}/p/${target.id}.${mainExt}`, `${target.profileId}/pt/${target.id}.${thumbExt}`];
}

/** Every name an earlier run can have stored it under. */
const everyStoredPath = (target: Target) => ["jpg", "png", "webp"].flatMap((ext) => storedPaths(target, ext, ext));

/**
 * `gateway_meet_media_ingested`'s arguments. `p_scan` is always one of them: a database that does
 * not have it yet refuses the call and the photo waits, where the eight-argument call would have
 * published it unchecked.
 */
export function ingestedArgs(item: Ingested) {
  return {
    p_kind: item.kind,
    p_id: item.id,
    p_media_path: item.mediaPath,
    p_thumb_path: item.thumbPath,
    p_sha256: item.sha256,
    p_width: item.width,
    p_height: item.height,
    p_mime: item.mime,
    p_scan: item.scan,
  };
}

function withinSides(width: number, height: number, side: { min: number; max: number }): boolean {
  return [width, height].every((v) => v >= side.min && v <= side.max);
}

/** What a log may say of an error. Any other message can hold a file's address, and so the uploader's id. */
const loggable = (error: unknown) =>
  error instanceof CallFailed ? error.message : error instanceof Error ? error.name : "unknown";

async function sha256Hex(bytes: Uint8Array): Promise<string> {
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", new Uint8Array(bytes)));
  return [...digest].map((b) => b.toString(16).padStart(2, "0")).join("");
}

class Unusable extends Error {
  constructor(readonly reason: FailureReason) {
    super(reason);
  }
}

function prepare(bytes: Uint8Array, side: { min: number; max: number }) {
  let out;
  try {
    out = stripMetadata(bytes);
  } catch (error) {
    if (error instanceof MediaError) throw new Unusable(error.reason);
    throw error;
  }
  if (metadataBlocks(out.bytes).length > 0) throw new Unusable("corrupt");
  if (out.bytes.length > MAX_BYTES) throw new Unusable("too_large");
  if (!withinSides(out.width, out.height, side)) throw new Unusable("bad_dimensions");
  return out;
}

export function createMeetMediaWorker(deps: MediaWorkerDeps, options: { budgetMs?: number } = {}) {
  /** Both pictures as they will be stored. The originals, up to 8 MB each, end with this call. */
  async function pictures(target: Target) {
    const [main, thumb] = await Promise.all([
      deps.download(INBOX, target.inboxPath),
      deps.download(INBOX, target.thumbInboxPath),
    ]);
    if (!main || !thumb) throw new Unusable("not_found");
    return { photo: prepare(main, MAIN_SIDE), small: prepare(thumb, THUMB_SIDE) };
  }

  /** What to tell the database, or null when the event was handed back for another run to ask again. */
  async function check(event: ClaimedEvent, both: Uint8Array[], deadline: AbortSignal): Promise<Scan | null> {
    const answer = await deps.scan(both, deadline);
    const [main, thumb] = answer.levels ?? [];
    const rated: Scan = { ...(main && { main }), ...(thumb && { thumb }) };
    if (answer.checked) return rated;
    const passing = answer.reason === "unavailable" || answer.reason === "bad_answer";
    const asked = Number(event.payload.unanswered ?? 0) + 1;
    const again = passing && asked < CHECK_ATTEMPTS && event.attempts < LAST_CLAIM;
    deps.log("warn", again ? "meet_media.worker.check_again" : "meet_media.worker.unchecked", {
      event_id: event.id,
      reason: answer.reason,
      detail: answer.detail,
    });
    if (!again) return { ...rated, reason: answer.reason };
    await deps.unanswered(event.id);
    return null;
  }

  /** Past its budget a run starts nothing: the event goes back. The oldest are claimed first, so it is next. */
  async function outOfTime(event: ClaimedEvent, deadline: AbortSignal): Promise<boolean> {
    if (!deadline.aborted || event.attempts >= LAST_CLAIM) return false;
    await deps.fail(event.id, "RUN_OUT_OF_TIME", true);
    return true;
  }

  /**
   * The event is closed first, so a removal that fails cannot bring it back; what that leaves behind
   * is swept daily (`private.meet_sweep_inbox`). A run can also end just before this, with the photo
   * decided and its inbox names free: the run that takes over the event finds that out from
   * `deps.waiting`.
   */
  async function finish(event: ClaimedEvent, target: Target): Promise<void> {
    await deps.complete(event.id);
    try {
      await deps.remove(INBOX, [target.inboxPath, target.thumbInboxPath]);
    } catch (error) {
      deps.log("warn", "meet_media.worker.inbox_left", { event_id: event.id, error: loggable(error) });
    }
  }

  /**
   * The photo no longer waits: it is decided, or its owner took it back or deleted the profile. Files
   * its row names are the database's. Any other was stored by a run that ended before its report, and
   * nothing may keep it. The inbox is left alone: its names may be another photo's by now.
   */
  async function drop(event: ClaimedEvent, target: Target, stored: boolean): Promise<"discarded"> {
    if (!stored) await deps.remove(MEDIA, everyStoredPath(target));
    await deps.complete(event.id);
    return "discarded";
  }

  async function handle(
    event: ClaimedEvent,
    deadline: AbortSignal,
  ): Promise<Exclude<keyof MediaWorkerResult, "claimed">> {
    if (event.event_type !== "meet.media.ingest") {
      deps.log("error", "meet_media.worker.unknown_event", { event_id: event.id, event_type: event.event_type });
      await deps.fail(event.id, "ERR_UNKNOWN_EVENT", false);
      return "failed";
    }
    const target = ingestTarget(event);
    if (!target) {
      deps.log("error", "meet_media.worker.refused_payload", { event_id: event.id });
      await deps.fail(event.id, "ERR_INVALID_PAYLOAD", false);
      return "failed";
    }

    try {
      let photo, small;
      try {
        ({ photo, small } = await pictures(target));
      } catch (error) {
        if (!(error instanceof Unusable)) throw error;
        if (!await deps.failed(target.kind, target.id, error.reason)) {
          return await drop(event, target, (await deps.waiting(target.kind, target.id)).stored);
        }
        await finish(event, target);
        // The reason only: never the path, which names the uploader.
        deps.log("info", "meet_media.worker.rejected", { event_id: event.id, reason: error.reason });
        return "rejected";
      }

      if (await outOfTime(event, deadline)) return "failed";
      const scan = await check(event, [photo.bytes, small.bytes], deadline);
      if (!scan) return "failed";

      const { waiting, stored } = await deps.waiting(target.kind, target.id);
      if (!waiting) return await drop(event, target, stored);

      const [mediaPath, thumbPath] = storedPaths(target, photo.extension, small.extension);
      await deps.upload(MEDIA, mediaPath, photo.bytes, photo.mime);
      await deps.upload(MEDIA, thumbPath, small.bytes, small.mime);

      const accepted = await deps.ingested({
        kind: target.kind,
        id: target.id,
        mediaPath,
        thumbPath,
        sha256: await sha256Hex(photo.bytes),
        width: photo.width,
        height: photo.height,
        mime: photo.mime,
        scan,
      });
      // Removed while it waited, or the profile was deleted: nothing may keep its files.
      if (!accepted) await deps.remove(MEDIA, [mediaPath, thumbPath]);
      await finish(event, target);
      return accepted ? "ingested" : "discarded";
    } catch (error) {
      deps.log("warn", "meet_media.worker.retry", { event_id: event.id, error: loggable(error) });
      await deps.fail(event.id, "ERR_STORAGE_UNAVAILABLE", true);
      return "failed";
    }
  }

  return async function run(limit = 10): Promise<MediaWorkerResult> {
    const events = await deps.claim(["meet_media"], limit);
    const result: MediaWorkerResult = { claimed: events.length, ingested: 0, rejected: 0, discarded: 0, failed: 0 };
    const deadline = AbortSignal.timeout(options.budgetMs ?? RUN_BUDGET_MS);

    const waiting = events.values();
    const lane = async () => {
      for (const event of waiting) {
        try {
          result[await outOfTime(event, deadline) ? "failed" : await handle(event, deadline)]++;
        } catch (error) {
          // Not even its failure could be recorded: the claim runs out in five minutes. The other
          // photos of this run go on.
          deps.log("error", "meet_media.worker.not_settled", { event_id: event.id, error: loggable(error) });
          result.failed++;
        }
      }
    };
    await Promise.all(Array.from({ length: LANES }, lane));
    return result;
  };
}
