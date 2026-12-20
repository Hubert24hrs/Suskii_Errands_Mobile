# RB-01 — Something is broken in production: running an incident

| | |
|---|---|
| Owner | Claude Code / ops |
| Severity | Defines SEV1–SEV3 for every other runbook |
| Last rehearsed | Not yet — tabletop exercise before the first production deploy; then every 6 months |
| Related | [infra-cicd.md](../plan/infra-cicd.md) §7 (SLOs, alerts); RB-02 (payments), RB-07 (breach), RB-09 (restore), RB-10 (keys), RB-13 (kill switch), RB-14 (deploy and rollback), RB-17 (Meet moderation) |

Response times and on-call staffing below are **proposals [A]**: the client decides who is on call and when (timeline client actions). Until then, the named on-call is whoever holds the pager rota the client approves.

## Severity ladder

Pick the **highest** row that matches. When unsure, go one level up; downgrading later is cheap.

| Severity | Any one of these | First response [A] | Updates [A] |
|---|---|---|---|
| **SEV1** | Money moved wrongly or held funds at risk · personal, biometric, criminal-record, ID or payout data exposed (also start **RB-07**) · SOS path not working · core flows (sign-in, publish, offer, accept, pay, track, complete) down in a live country · audit chain broken (`ops.audit_chain_broken`) | 15 min, any hour | Every 30 min |
| **SEV2** | A core flow degraded (slow, partial, one gateway or SMS route failing) · health endpoint 503 for > 5 min · a failed production deploy (RB-14) · a beta country fully down | 30 min in waking hours, 1 h at night | Every 60 min |
| **SEV3** | Non-core feature broken (concierge, promos, referrals dashboard) with a working fallback · staging or dev down · cost alert at 80% | Next working day | Daily |

Safety overrides everything: **any report that a person may be in danger is handled under RB-06 immediately**, whatever the technical severity.

## Symptoms (how incidents arrive)

| Source | Example |
|---|---|
| Uptime alert | *suskii-prod: health check failing* (Cloud Monitoring, email channels) |
| Health body | `checks.audit_chain.status = fail`, `checks.outbox.status = fail`, `checks.scheduled_jobs.status = warn`; `checks.meet_moderation_sla.status = warn` is a late Meet moderation queue (RB-17), never an outage |
| Cost alarm | *suskii-prod: cost alarm* (`health?scope=cost`): AI spend, geocoding or auth email past its threshold. See [Cost and security alarms](#cost-and-security-alarms) |
| Security alarm | *suskii-prod: security alarm* (`health?scope=security`): refused webhook signatures, new fraud flags or failed device integrity past their thresholds. Same section |
| Money alarm | *suskii-prod: money alarm* (`health?scope=money`): a paid job with no progress for 48 hours, a payout the gateway has not answered for 24, or a dispute an hour past its deadline. Not an outage. The body's `checks` says which: `stalled_paid_jobs`, support works the list (RB-02, *Stalled paid jobs*); `stuck_payouts`, finance looks each transfer up at the gateway (RB-04, *Payout stuck at the gateway*); `overdue_disputes`, dispute officers decide the queue (RB-02, *Disputes*) |
| Sentry | New issue spike on a function, filtered by `release` |
| Budget alert | GCP budget at 50%, 80% or 100%, or forecast to pass 100% by the month's end; the same for the Vertex AI, Maps and `suskii-ops` budgets once their ids are set (`infra/terraform/modules/environment/budgets.tf`) |
| Support / users | Tickets, social media, partner calls (SOS partner, gateway, KYC vendor) |
| Vendors | Status pages or account managers for Supabase, Flutterwave, Paystack, Smile ID, LiveKit, SMS providers |

## Roles

A small team will double up; the roles still need names in the incident channel.

| Role | Does | Does not |
|---|---|---|
| **Incident commander (IC)** | Declares severity, owns decisions, assigns work, decides when it is over | Debug alone in silence |
| **Operator** | Diagnoses and applies fixes from the runbooks | Change production outside a runbook step without telling the IC |
| **Comms** | Status updates internally, to support, to partners and — with the client — to users and regulators | Promise causes or timelines not confirmed by the IC |
| **Scribe** | Timestamped log of every action and observation | Summarise later from memory |

## Immediate actions (first 15 minutes)

1. **Open the incident**: channel named `inc-YYYYMMDD-short-name`; post severity, IC, what is known, and the start time (UTC and Lagos time).
2. **Stabilise before diagnosing**:
   - Bad deploy suspected → roll back functions (RB-14).
   - A feature is causing harm → switch it off (RB-13).
   - Personal data may be exposed → start RB-07 in parallel **now**; its clocks start at awareness, not at confirmation.
   - Money path affected → pause the affected payment method or payouts via RB-13 flags; never "fix" balances by hand.
3. **Check the health endpoint** and note which check fails.
4. **Tell support** what users will see and what to say (see Communication).

**Stop conditions:**
- Never edit ledger rows, payment statuses, verification outcomes or the audit log by hand.
- Never disable RLS, drop a policy, or grant a client role wider access to "get things working".
- Never share production data (exports, screenshots with personal data) in the incident channel.
- Never restore a backup without the IC and a second approver (RB-09).

## Diagnosis

| Check | Where | Healthy looks like |
|---|---|---|
| Overall health | `GET /functions/v1/health` with the `monitoring` key | 200, `status` ok |
| Recent deploys | GitHub Actions → Deployments | No deploy in the hour before the incident, or roll back first |
| Function errors | Sentry by `release` and `function`; `x-request-id` from user reports | No new issue groups |
| Database load and locks | Supabase dashboard → Database → Query performance, active connections | No long-running locks, connections under pool size |
| Advisors | `supabase db advisors --linked` from a trusted shell | No new security findings |
| Scheduled jobs | Health `checks.scheduled_jobs`; `cron.job_run_details` | No failures in the last hour, and `window_covers_hour` true (false means more than 5,000 runs an hour, so the count is incomplete) |
| Every call timing out at once | PostgREST logs: `57014 canceling statement due to statement timeout` on `get_health`, `get_safety_alarm` and `get_bootstrap`; `cron.job_run_details`: `job startup timeout`; `pg_stat_statements` ordered by `total_exec_time` | On Free/Nano this is the instance starved, not one query broken: find what has been eating the allowance (2026-11-30 it was the health probe itself, [INCIDENT-2026-11-30](../audit/INCIDENT-2026-11-30.md)) |
| Vendors | Status pages of Supabase, GCP, Flutterwave, Paystack, Smile ID, LiveKit, SMS providers | Operational |
| Costs | GCP billing, Supabase usage; `health?scope=cost` | No unexpected spike (e.g. SMS pumping, R-31) |
| Security signals | `health?scope=security` | `status` ok |

## Cost and security alarms

Two alarms beside the health check, each with its own uptime check and alert policy
(`infra/terraform/modules/environment/alarms.tf`, every 15 minutes from three regions), so that
neither can block a deploy. Read the body with the `monitoring` key, or as the database owner in
the SQL editor; both give counts and percentages only, never a person:

```sql
select public.get_cost_alarm();      -- health?scope=cost
select public.get_security_alarm();  -- health?scope=security
select public.get_money_alarm();     -- health?scope=money: stalled paid jobs and overdue disputes (RB-02), stuck payouts (RB-04)
```

Each check is `ok`, `warn` (shown in the body, pages nobody), `fail` (pages) or `skipped` (a
count check whose threshold is 0, or a share of a ceiling that is unset or 0). The thresholds are global `remote_config` integers: change them on the console's
config page, or in an emergency with the upsert RB-13 uses. **An open alarm cannot page again**
while it stays open, so close it on purpose: fix the cause, or move the threshold and write down why
in the incident log, so that the next problem can page.

| Check | What it counts | First action | Threshold (default) |
|---|---|---|---|
| `ai_spend` | Share of the day's and the month's `ai.budget` spent, estimated from token counts at the list prices in `ai.pricing`. At 100% the concierge answers everybody with the form until the day or month turns | Console → AI usage, by cost: who is spending it. Spend concentrated in a few accounts: suspend their AI (`admin_set_ai_suspension`). Real growth: the owner decides whether to raise `ai.budget` (`admin_set_ai_budget`, super admin with a second factor). Runaway or harmful output: switch the concierge off (`concierge.text`, RB-13). SEV3, or SEV2 when the concierge has stopped for everyone | `ops.cost_warn_pct` (50), `ops.cost_fail_pct` (80) |
| `geocode` | Share of `geocode.daily_platform` used today (UTC). At 100% address search refuses everybody until midnight UTC, and the count stops there | Most of it from a few accounts: lower `geocode.hourly_per_user`. Real growth: check the Google quota and the Maps budget, then raise `geocode.daily_platform` | Same two percentages |
| `auth_emails` | Accounts sent an auth email (sign-up, password or sign-in code, email change) in the last hour, read from GoTrue's send times on `auth.users`: a lower bound, one per account | A sign-up flood, or the reset form used against somebody. Supabase → Authentication → Users, newest first; the email provider's dashboard for bounces and its quota. The brake is GoTrue's own email rate limit (Authentication → Rate Limits). `warn` with `reason: unmeasurable` means GoTrue changed those columns: the check needs fixing, the others still work | `ops.cost_auth_emails_per_hour` (25) |
| `webhook_signatures` | Refused webhook signatures in the window, by gateway (`by_gateway`); a 15-minute bucket that overlaps the window counts whole | Every Flutterwave webhook refused at once: our `FLW_SECRET_HASH` is out of step with the dashboard (RB-02, *Every webhook failing the signature*); payments still confirm through `verify` on return, settlements that arrive later wait. A stream of refusals while genuine webhooks still pass: somebody is forging them. Nothing is stored or acted on for a refused one; if it continues, rotate the webhook secret (RB-10) | `ops.security_webhook_refusals` (10) |
| `webhook_secret` | Webhooks refused since the gateway last accepted one, over the last 24 hours, by gateway (`refused_since_accepted`). One accepted webhook starts the count again | A wrong `FLW_SECRET_HASH` on a quiet platform, which refuses one or two webhooks a payment and never reaches `webhook_signatures`. Read the gateway's delivery log first: 401s from us mean the secret, no failed deliveries mean somebody else posted to the route (RB-02, Resolution E) | `ops.security_webhook_secret_refusals` (3) |
| `fraud_flags` | New fraud flags in the window, by rule (`by_rule`), device integrity apart | Console → Risk. A burst from one rule just after the hourly sweep is often one pattern, such as one handset behind many accounts. A flag bans nobody (OD-25): suspending somebody is a person's decision | `ops.security_fraud_flags` (20) |
| `device_integrity` | Accounts newly flagged for failing the device check. One open flag per account, so a handset failing all day is one | Many accounts on one platform at once, just after a release or a configuration change, is the verifier and not the users: read the `device-integrity` function's logs for its reasons before acting on any account. A few accounts: Console → Risk | `ops.security_integrity_failures` (10) |

The window is `ops.security_window_minutes` (60; 5 to 1440). A body of
`{"status":"fail","reason":"unreachable"}` means the alarm itself could not run: the function or
the database is down, and the health check is usually failing too. An HTTP 400 with
`ERR_INVALID_ARGUMENT` means the `health` function deployed there predates the scope: the alarm was
applied before the backend reached that project. Deploy the database and functions first (RB-14),
then apply the infrastructure.
Where the infrastructure has to be applied first, set the variable `SCOPED_ALARMS` to `false` on
that `infra-<env>` environment: the cost, security and money alarms stay uncreated until it is
removed. Unset, it is `true` and the three are created. Production needs it while `infra-prod`
still probes the testers' backend: set it there before any prod apply until release day, and
record it in HANDOVER §8 item 5 (RB-08, *Cut-over*, Phase B).

**Budget alerts beside these.** A Vertex AI budget alert with no `ai_spend` alarm is spend the
database never metered: a Vertex key used outside the concierge (rotate it, RB-10) or a price change
(`ai.pricing`). The same holds for Maps and `geocode`. A forecast alert arrives mid-month, while
there is still time to act.

**Not watched here.** SMS sends (SMS pumping, R-31: the SMS vendor's own dashboard),
LiveKit minutes, and the email provider's own quota. A child-safety item in Meet's queue pages
through the safety alarm only while a report is `open` (RB-17).

## Resolution

Resolve through the runbook for the failure mode (RB-02…RB-14). When there is none, the IC decides; the scribe records the exact commands so the runbook can be written afterwards.

## Closing an incident

The IC closes it when the SLO signal has been healthy for 30 minutes and no user-facing harm is ongoing. Money and data incidents close only when reconciliation (RB-03) or the breach assessment (RB-07) is complete.

## Communication

| Audience | SEV1 | SEV2 | SEV3 | Who |
|---|---|---|---|---|
| Client leadership | Immediately | Within 1 h | Daily summary | IC |
| Support agents | Immediately, with a script | Within 30 min | If asked | Comms |
| Users | In-app banner / status message for a core-flow outage; never speculate on cause | If a flow is visibly broken | No | Comms, approved by client |
| Partners (gateway, KYC, SOS, SMS) | When their service is involved | When involved | No | Operator |
| Regulators | Only through RB-07 | — | — | Client + counsel |
| Kimi Code | If app behaviour or contracts are affected (`HANDOFF.md`) | Same | Same | Claude Code |

Message template for users: *"Some people can't [do X] right now. Your money is safe and held by Suskii. We're working on it and will update here by [time]."* Never say "escrow" (ADR-0002); never mention other users.

## After the incident

- Blameless write-up within 48 h (SEV1, SEV2): timeline, impact, root cause, what went well, what didn't, follow-ups with owners. It goes in `docs/audit/INCIDENT-YYYY-MM-DD.md`; the first is [2026-11-30](../audit/INCIDENT-2026-11-30.md).
- Follow-up tasks filed; a missing test or alert is a follow-up by default.
- The runbook used is corrected where it was wrong or missing.
- SEV1 write-ups reviewed with the client.
