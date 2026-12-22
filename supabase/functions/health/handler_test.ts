import { assertEquals } from "@std/assert";
import { createHealthHandler, type HealthSnapshot, type SafetyAlarm, type ScopedAlarm } from "./handler.ts";

const snapshot = (status: HealthSnapshot["status"]): HealthSnapshot => ({
  status,
  checked_at: "2026-09-16T12:00:00Z",
  checks: { audit_chain: { status } },
});

const get = () => new Request("http://localhost/health");

Deno.test("healthy and warning states return 200 with the checks", async () => {
  for (const status of ["ok", "warn"] as const) {
    const res = await createHealthHandler({ getHealth: () => Promise.resolve(snapshot(status)) })(get());
    assertEquals(res.status, 200);
    assertEquals((await res.json()).status, status);
    assertEquals(res.headers.get("cache-control"), "no-store");
  }
});

Deno.test("a failing check returns 503 so uptime checks alert", async () => {
  const res = await createHealthHandler({ getHealth: () => Promise.resolve(snapshot("fail")) })(get());
  assertEquals(res.status, 503);
});

Deno.test("an unreachable database returns 503", async () => {
  const res = await createHealthHandler({ getHealth: () => Promise.reject(new Error("connection refused")) })(get());
  assertEquals(res.status, 503);
  const body = await res.json();
  assertEquals(body.checks.database.reason, "unreachable");
  assertEquals(JSON.stringify(body).includes("connection refused"), false);
});

Deno.test("reports database latency and release", async () => {
  let t = 0;
  const res = await createHealthHandler({
    getHealth: () => {
      t = 42;
      return Promise.resolve(snapshot("ok"));
    },
    release: "abc123",
    now: () => t,
  })(get());
  const body = await res.json();
  assertEquals([body.db_latency_ms, body.release], [42, "abc123"]);
});

Deno.test("only GET is allowed", async () => {
  const res = await createHealthHandler({ getHealth: () => Promise.resolve(snapshot("ok")) })(
    new Request("http://localhost/health", { method: "POST" }),
  );
  assertEquals(res.status, 405);
});

const alarm = (status: SafetyAlarm["status"], unacknowledged = 0): SafetyAlarm => ({
  status,
  checked_at: "2026-10-26T03:00:00Z",
  unacknowledged,
  oldest_escalated_seconds: unacknowledged ? 75 : null,
});
const safety = () => new Request("http://localhost/health?scope=safety");

Deno.test("the safety scope returns 503 while an escalated SOS is unacknowledged", async () => {
  const res = await createHealthHandler({
    getHealth: () => Promise.reject(new Error("the default scope must not be read")),
    getSafetyAlarm: () => Promise.resolve(alarm("fail", 1)),
  })(safety());
  assertEquals(res.status, 503);
  assertEquals((await res.json()).unacknowledged, 1);
  assertEquals(res.headers.get("cache-control"), "no-store");
});

Deno.test("the safety scope is 200 with nobody waiting, whatever the platform's health", async () => {
  const res = await createHealthHandler({
    getHealth: () => Promise.resolve(snapshot("fail")),
    getSafetyAlarm: () => Promise.resolve(alarm("ok")),
  })(safety());
  assertEquals(res.status, 200);
});

Deno.test("a safety check that cannot reach the database pages rather than guessing", async () => {
  const res = await createHealthHandler({
    getHealth: () => Promise.resolve(snapshot("ok")),
    getSafetyAlarm: () => Promise.reject(new Error("connection refused")),
  })(safety());
  assertEquals(res.status, 503);
  assertEquals(JSON.stringify(await res.json()).includes("connection refused"), false);
});

Deno.test("an SOS never fails the default scope, which the deploy smoke test reads", async () => {
  const res = await createHealthHandler({
    getHealth: () => Promise.resolve(snapshot("ok")),
    getSafetyAlarm: () => Promise.resolve(alarm("fail", 2)),
  })(get());
  assertEquals(res.status, 200);
});

Deno.test("an unknown scope is refused rather than read as the default", async () => {
  const res = await createHealthHandler({ getHealth: () => Promise.resolve(snapshot("ok")) })(
    new Request("http://localhost/health?scope=everything"),
  );
  assertEquals(res.status, 400);
});

const scoped = (status: ScopedAlarm["status"], check = "ai_spend"): ScopedAlarm => ({
  status,
  checked_at: "2026-12-18T18:00:00Z",
  checks: { [check]: { status, day_pct: status === "fail" ? 85 : 10 } },
});
const scopedRequest = (scope: string) => new Request(`http://localhost/health?scope=${scope}`);
const never = () => Promise.reject(new Error("this scope must not be read"));

for (const scope of ["cost", "security", "money", "queues"] as const) {
  const deps = (alarm: () => Promise<ScopedAlarm>) => ({
    getHealth: never,
    getSafetyAlarm: never,
    getCostAlarm: scope === "cost" ? alarm : never,
    getSecurityAlarm: scope === "security" ? alarm : never,
    getMoneyAlarm: scope === "money" ? alarm : never,
    getQueueAlarm: scope === "queues" ? alarm : never,
  });

  Deno.test(`the ${scope} scope returns 503 when a check fails, reading only its own alarm`, async () => {
    const res = await createHealthHandler(deps(() => Promise.resolve(scoped("fail"))))(scopedRequest(scope));
    assertEquals(res.status, 503);
    assertEquals((await res.json()).checks.ai_spend.status, "fail");
    assertEquals(res.headers.get("cache-control"), "no-store");
  });

  Deno.test(`the ${scope} scope is 200 when it is ok or only warns`, async () => {
    for (const status of ["ok", "warn"] as const) {
      const res = await createHealthHandler(deps(() => Promise.resolve(scoped(status))))(scopedRequest(scope));
      assertEquals(res.status, 200);
      assertEquals((await res.json()).status, status);
    }
  });

  Deno.test(`a ${scope} alarm that cannot run pages, without the error`, async () => {
    const res = await createHealthHandler(deps(() => Promise.reject(new Error("permission denied for get_x"))))(
      scopedRequest(scope),
    );
    assertEquals(res.status, 503);
    const body = await res.json();
    assertEquals(body, { status: "fail", reason: "unreachable" });
  });

  Deno.test(`a deployment without the ${scope} alarm refuses the scope rather than reading the default`, async () => {
    const res = await createHealthHandler({ getHealth: () => Promise.resolve(snapshot("ok")) })(scopedRequest(scope));
    assertEquals(res.status, 400);
  });
}

Deno.test("a failing cost, security, money or queue alarm never fails the default scope", async () => {
  const res = await createHealthHandler({
    getHealth: () => Promise.resolve(snapshot("ok")),
    getCostAlarm: () => Promise.resolve(scoped("fail")),
    getSecurityAlarm: () => Promise.resolve(scoped("fail", "webhook_signatures")),
    getMoneyAlarm: () => Promise.resolve(scoped("fail", "stalled_paid_jobs")),
    getQueueAlarm: () => Promise.resolve(scoped("fail", "tickets")),
  })(get());
  assertEquals(res.status, 200);
});

Deno.test("the money scope passes its counts through and names no job", async () => {
  const alarm: ScopedAlarm = {
    status: "fail",
    checked_at: "2026-12-19T09:00:00Z",
    checks: {
      stalled_paid_jobs: {
        status: "fail",
        stalled: 2,
        by_status: { assigned: 1, paid_held: 1 },
        oldest_hours: 50,
        after_hours: 48,
      },
    },
  };
  const res = await createHealthHandler({
    getHealth: never,
    getMoneyAlarm: () => Promise.resolve(alarm),
  })(scopedRequest("money"));
  assertEquals(res.status, 503);
  assertEquals(await res.json(), alarm);
});

Deno.test("a scope named after an object property is refused, not looked up", async () => {
  for (const scope of ["constructor", "__proto__", "toString", "hasOwnProperty"]) {
    const res = await createHealthHandler({
      getHealth: () => Promise.resolve(snapshot("ok")),
      getCostAlarm: () => Promise.resolve(scoped("ok")),
    })(scopedRequest(scope));
    assertEquals(res.status, 400, scope);
  }
});
