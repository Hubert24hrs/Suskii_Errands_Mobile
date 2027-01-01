// Health endpoint for uptime checks (infra-cicd.md §7). Proves the function runtime, the
// database connection and the database's own checks in one call. Returns 503 when any check
// fails so a plain HTTP uptime check alerts without parsing the body; warnings stay 200 and are
// visible in the body and dashboards.

import { json } from "../_shared/http.ts";

export interface HealthSnapshot {
  status: "ok" | "warn" | "fail";
  checked_at: string;
  checks: Record<string, { status: string; [key: string]: unknown }>;
}

// `?scope=safety` is RB-06's alarm: 503 while an escalated SOS is unacknowledged. It has its own uptime
// check and alert, so an SOS never fails the deploy smoke test, which reads the default scope.
export interface SafetyAlarm {
  status: "ok" | "fail";
  checked_at: string;
  unacknowledged: number;
  oldest_escalated_seconds: number | null;
  // ADR-0031: open priority-1 (child-safety) Meet reports nobody has picked up. Also fails it.
  meet_child_safety_open?: number;
  meet_child_safety_oldest_seconds?: number | null;
}

// `?scope=cost` (RL.12, AI.8) and `?scope=security` (FINDINGS §12): 503 while AI spend, geocoding or
// auth email is past its threshold, or while refused webhook signatures, new fraud flags or failed
// device integrity are. Each has its own uptime check and alert, for the same reason as safety: none
// of them is an outage, and none may block a deploy. Counts and percentages only.
// `?scope=money` (ADR-0056, ADR-0057): 503 while a paid job has made no progress for 48 hours,
// until support has checked it or opened a review on it, while a payout has waited 24 hours on the
// gateway, until finance has checked it, while one the gateway refused is held for staff, while one
// a person has to pay has waited 12 hours (ADR-0066), while a payout or a refund has waited 24 hours
// for our balance, while a refund waits for a setting of ours, or while money that came in an hour ago
// is not in the books (ADR-0068). Counts, and a sum in each currency: nobody is named.
// `?scope=queues` (B11): 503 while a ticket, an ID or business check, a Meet selfie, a withdrawal to
// approve, a copy of somebody's data or a report has waited for staff longer than a day. Counts and
// hours only.
export interface ScopedAlarm {
  status: "ok" | "warn" | "fail";
  checked_at: string;
  checks: Record<string, { status: string; [key: string]: unknown }>;
  window_minutes?: number;
}

export interface HealthDeps {
  getHealth(): Promise<HealthSnapshot>;
  getSafetyAlarm?(): Promise<SafetyAlarm>;
  getCostAlarm?(): Promise<ScopedAlarm>;
  getSecurityAlarm?(): Promise<ScopedAlarm>;
  getMoneyAlarm?(): Promise<ScopedAlarm>;
  getQueueAlarm?(): Promise<ScopedAlarm>;
  release?: string;
  now?: () => number;
}

// The alarm behind a scope, or undefined for one this deployment does not answer. A switch, not an
// object lookup, so `?scope=constructor` cannot reach a prototype.
function alarmFor(scope: string, deps: HealthDeps): (() => Promise<{ status: string }>) | undefined {
  switch (scope) {
    case "safety":
      return deps.getSafetyAlarm?.bind(deps);
    case "cost":
      return deps.getCostAlarm?.bind(deps);
    case "security":
      return deps.getSecurityAlarm?.bind(deps);
    case "money":
      return deps.getMoneyAlarm?.bind(deps);
    case "queues":
      return deps.getQueueAlarm?.bind(deps);
    default:
      return undefined;
  }
}

export function createHealthHandler(deps: HealthDeps) {
  const now = deps.now ?? (() => performance.now());

  return async (req: Request): Promise<Response> => {
    if (req.method !== "GET") return json({ error: { code: "ERR_METHOD_NOT_ALLOWED" } }, 405);
    const noStore = { "cache-control": "no-store" };

    const scope = new URL(req.url).searchParams.get("scope");
    if (scope !== null) {
      const getAlarm = alarmFor(scope, deps);
      if (!getAlarm) return json({ error: { code: "ERR_INVALID_ARGUMENT" } }, 400, noStore);
      try {
        const alarm = await getAlarm();
        return json(alarm, alarm.status === "fail" ? 503 : 200, noStore);
      } catch {
        // Not knowing pages too. For an SOS that is the safe direction, and for the others an alarm
        // that cannot run must not look like one with nothing to say.
        return json({ status: "fail", reason: "unreachable" }, 503, noStore);
      }
    }

    const started = now();
    let snapshot: HealthSnapshot;
    try {
      snapshot = await deps.getHealth();
    } catch {
      return json({ status: "fail", checks: { database: { status: "fail", reason: "unreachable" } } }, 503, noStore);
    }
    const dbLatencyMs = Math.round(now() - started);

    return json(
      { ...snapshot, db_latency_ms: dbLatencyMs, release: deps.release ?? null },
      snapshot.status === "fail" ? 503 : 200,
      noStore,
    );
  };
}
