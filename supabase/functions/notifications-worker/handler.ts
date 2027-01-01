import {
  type DeliveryResult,
  type NotificationMessage,
  type NotificationSender,
  pushPayload,
  type PushTarget,
} from "../_shared/notifications/sender.ts";

// The outbox's second reader. It claims the `user` aggregate and acts on one event type:
//
//   notification.created  → send on each channel `private.notify` already decided
//
// **The decision is not re-made here.** `notify` read the recipient's preferences, applied quiet
// hours, exempted the job-critical kinds (SH-16) and wrote the answer onto the event. A worker
// that recomputed any of that would be a second opinion about whether to wake somebody at 3 a.m.,
// and two opinions is one too many. One thing is left to the worker (ADR-0079): the email that a
// notice names goes out only when no alert reached a phone, which is known here and nowhere else.
//
// **One event, several channels, one outcome each.** A push that fails does not stop the SMS: a
// person who missed a job because their token was stale should still get the text. Each channel's
// answer is recorded separately, so "did they get it" has a per-channel answer rather than a
// shrug. The event is only failed — and so retried — when *every* channel failed, because
// retrying the whole event would re-send the channels that worked.
//
// **An email holds nobody up and leaves no event behind.** The notices that name one come last in a
// run, all emails of a run share one time limit, and an event whose email could not be sent is closed
// after `LAST_MAIL_CLAIM` tries, or at once when the same refusal would come again.

export interface ClaimedEvent {
  id: number;
  aggregate: string;
  aggregate_id: string;
  event_type: string;
  payload: Record<string, unknown>;
  attempts: number;
}

export interface WorkerDeps {
  /** Keyed by channel: `push`, `sms`, `email`, `whatsapp`. */
  senders: ReadonlyMap<string, NotificationSender>;
  claim(aggregates: string[], limit: number): Promise<ClaimedEvent[]>;
  complete(id: number): Promise<void>;
  fail(id: number, reasonKey: string, retry: boolean): Promise<void>;
  /** `dispatch_push_targets_for_kind`: a `meet_*` kind only reaches devices on 1.5.0 or later. */
  pushTargets(userId: string, kind: string): Promise<PushTarget[]>;
  recordDelivery(
    notificationId: number,
    userId: string,
    channel: string,
    provider: string,
    status: "sent" | "failed" | "skipped",
    reasonKey?: string,
  ): Promise<void>;
  log(level: "info" | "warn" | "error", event: string, fields?: Record<string, unknown>): void;
}

export interface WorkerResult {
  claimed: number;
  completed: number;
  failed: number;
  delivered: number;
}

const TIMEOUT_MS = 10_000;
/**
 * The claim after which an event whose email could not be sent is not handed back any more. After its
 * eighth the outbox gives an event up (`private.claim_outbox`) and the health check fails, which stops
 * a deploy too; one is left for a run that was cut off.
 */
const LAST_MAIL_CLAIM = 7;

export function createNotificationsWorker(deps: WorkerDeps) {
  return async function run(limit = 50): Promise<WorkerResult> {
    // Those that name an email come last, and the others keep their order: no other alert and no call
    // waits for the mail company.
    const namesMail = (event: ClaimedEvent) => Number(typeof event.payload?.mail === "string");
    const events = (await deps.claim(["user"], limit)).sort((a, b) => namesMail(a) - namesMail(b));
    let completed = 0, failed = 0, delivered = 0;
    let mailLimit: AbortSignal | undefined;

    for (const event of events) {
      let mailFailed = false;
      const handBack = () => !(mailFailed && event.attempts >= LAST_MAIL_CLAIM);
      try {
        if (event.event_type !== "notification.created") {
          // Another `user` event — a mode switch, a device registration. Not ours, and marked
          // done so it stops being claimed, but said out loud: an event nobody handles on an
          // aggregate we claim is how a refund went missing once (audit T.2).
          deps.log("warn", "notifications.worker.unhandled_event", {
            event_id: event.id,
            event_type: event.event_type,
          });
          await deps.complete(event.id);
          completed++;
          continue;
        }

        const message = toMessage(event);
        if (!message) {
          await deps.fail(event.id, "ERR_INVALID_PAYLOAD", false);
          failed++;
          continue;
        }

        const channels = readChannels(event.payload);
        if (channels.length === 0) {
          // Quiet hours, or every channel switched off. Not a failure — the decision was taken
          // upstream and the inbox row is the record either way.
          deps.log("info", "notifications.worker.no_channels", {
            notification_id: message.notificationId,
          });
          await deps.complete(event.id);
          completed++;
          continue;
        }

        const targets = channels.includes("push")
          ? targetsForKind(message.kind, await deps.pushTargets(message.userId, message.kind))
          : [];
        let anySent = false;
        let anyFailed = false;
        let mayPass = false;
        let pushSent = false;

        for (const channel of channels) {
          // ADR-0079: the email is for somebody whose phone got no alert.
          const mail = channel === "email" && message.mail !== undefined;
          if (mail && pushSent) {
            await deps.recordDelivery(
              message.notificationId,
              message.userId,
              channel,
              "none",
              "skipped",
              "push_was_sent",
            );
            continue;
          }
          const sender = deps.senders.get(channel);
          if (!sender) {
            // A channel the deployment has no sender for. Recorded as skipped rather than failed:
            // nothing went wrong, something is not configured, and the two want different alerts.
            await deps.recordDelivery(
              message.notificationId,
              message.userId,
              channel,
              "none",
              "skipped",
              "no_sender_configured",
            );
            continue;
          }

          let result: DeliveryResult;
          try {
            // One limit for all emails of the run: a mail company that does not answer costs it ten seconds,
            // however many emails wait.
            const signal = mail ? (mailLimit ??= AbortSignal.timeout(TIMEOUT_MS)) : AbortSignal.timeout(TIMEOUT_MS);
            result = await sender.send(message, targets, signal);
          } catch (error) {
            result = {
              ok: false,
              provider: sender.name,
              reason: error instanceof Error ? "sender_threw" : "unknown",
            };
          }

          // Nobody to push to is not a failure: the person has not opened the app on a phone yet,
          // and retrying will not give them one. Nor is a notice that has no email.
          const skipped = !result.ok && (result.skipped === true || result.reason === "no_registered_device");
          if (mail && !result.ok && !skipped) mailFailed = true;
          await deps.recordDelivery(
            message.notificationId,
            message.userId,
            channel,
            result.provider,
            result.ok ? "sent" : skipped ? "skipped" : "failed",
            result.ok ? undefined : (result.reason ?? "unknown"),
          );
          if (result.ok) {
            anySent = true;
            if (channel === "push") pushSent = true;
            delivered++;
          } else if (!skipped) {
            anyFailed = true;
            if (!result.final) mayPass = true;
          }
        }

        if (anySent || !anyFailed) {
          await deps.complete(event.id);
          completed++;
        } else {
          // Every channel failed, so the whole event is worth retrying while one of the failures may
          // pass. Retrying when one channel succeeded would re-send that one.
          await deps.fail(event.id, "ERR_NOTIFICATION_UNDELIVERED", mayPass && handBack());
          failed++;
        }
      } catch (error) {
        deps.log("error", "notifications.worker.unhandled", {
          event_id: event.id,
          reason: error instanceof Error ? error.message : "unknown",
        });
        await deps.fail(event.id, "ERR_INTERNAL", handBack());
        failed++;
      }
    }

    return { claimed: events.length, completed, failed, delivered };
  };
}

const CHANNELS = ["push", "sms", "email", "whatsapp"];

/**
 * The first app version that knows Meet v5 (design §2.8, §2.10). The database already leaves
 * older devices out of a `meet_*` kind's targets and can raise this floor through
 * `meet.min_client_version`; the worker holds the floor itself as well, so a target list from
 * anywhere else can never put a Meet push on the public 1.4.0, which would show its title key raw.
 */
export const MEET_MIN_PUSH_VERSION = "1.5.0";

/** The targets a kind may reach: every one, except a Meet kind on a device older than the floor. */
export function targetsForKind(kind: string, targets: PushTarget[]): PushTarget[] {
  if (!kind.startsWith("meet_")) return targets;
  return targets.filter((t) => versionAtLeast(t.appVersion, MEET_MIN_PUSH_VERSION));
}

/** The first three numbers of a version at least another's; an unknown version never is. */
export function versionAtLeast(version: string | null | undefined, min: string): boolean {
  const parse = (v: string | null | undefined) => {
    const m = /^(\d{1,6})\.(\d{1,6})\.(\d{1,6})/.exec(v ?? "");
    return m ? [Number(m[1]), Number(m[2]), Number(m[3])] : null;
  };
  const a = parse(version), b = parse(min);
  if (!a || !b) return false;
  for (let i = 0; i < 3; i++) {
    if (a[i] !== b[i]) return a[i] > b[i];
  }
  return true;
}

/** In the order of `CHANNELS`, whatever the event's: an email waits for the answer about the push. */
function readChannels(payload: Record<string, unknown>): string[] {
  const raw = payload.channels;
  return Array.isArray(raw) ? CHANNELS.filter((c) => raw.includes(c)) : [];
}

function toMessage(event: ClaimedEvent): NotificationMessage | null {
  const p = event.payload;
  const id = Number(p.notification_id);
  const userId = String(event.aggregate_id ?? "");
  if (!Number.isFinite(id) || id <= 0 || userId === "") return null;
  return {
    notificationId: id,
    userId,
    kind: String(p.kind ?? "system"),
    titleKey: String(p.title_key ?? ""),
    bodyKey: String(p.body_key ?? ""),
    params: (p.params && typeof p.params === "object" && !Array.isArray(p.params))
      ? p.params as Record<string, unknown>
      : {},
    deepLink: typeof p.deep_link === "string" ? p.deep_link : undefined,
    urgent: p.urgent === true,
    ...(p.alert === "job" ? { alert: "job" as const } : {}),
    ...(typeof p.mail === "string" ? { mail: p.mail } : {}),
  };
}

export { pushPayload };
