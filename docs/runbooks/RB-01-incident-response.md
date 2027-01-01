# RB-01 — Something is broken in production: running an incident

| | |
|---|---|
| Owner | Claude Code / ops |
| Severity | Defines SEV1–SEV3 for every other runbook |
| Last rehearsed | Not yet — tabletop exercise before the first production deploy; then every 6 months |
| Related | [infra-cicd.md](../plan/infra-cicd.md) §7 (SLOs, alerts); RB-02 (payments), RB-07 (breach), RB-09 (restore), RB-10 (keys), RB-13 (kill switch), RB-14 (deploy and rollback), RB-17 (Meet moderation) |

**Looking for a routine step, not an incident?** [The queues, every day](#the-queues-every-day) ·
[Copies of personal data, every week](#copies-of-personal-data-every-week) ·
[A member of staff is locked out](#a-member-of-staff-is-locked-out) ·
[Stopping an account](#stopping-an-account)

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
| Money alarm | *suskii-prod: money alarm* (`health?scope=money`): a paid job with no progress for 48 hours, a payout the gateway has not answered for 24, a payout or a refund it refused for a reason of ours, a payout or a refund that has waited 24 hours for our balance, a payout nobody has paid by hand, a payout paid after it had ended, a payment that came in an hour ago and is not in the books, or a dispute an hour past its deadline. Not an outage. The body's `checks` says which: `stalled_paid_jobs`, support works the list (RB-02, *Stalled paid jobs*); `stuck_payouts`, finance looks each transfer up at the gateway (RB-04, *Payout stuck at the gateway*); `held_payouts`, `payouts_waiting_for_balance` and `payouts_by_hand`, finance (RB-04, *Payout held for staff*, *The balance is too low* and *Paying providers by hand*); `payouts_paid_after_end`, finance the same day, because a provider may be paid twice (RB-04, *A payout paid after it had ended*); `unbooked_payments`, finance the same day, because a customer may have paid twice (RB-03, *Payment exceptions*); `refunds_waiting`, finance fixes the cause and the refund goes by itself (RB-02, *A refund the gateway refused*); `overdue_disputes`, dispute officers decide the queue (RB-02, *Disputes*) |
| Queue alarm | *suskii-prod: work waiting for staff* (`health?scope=queues`): a ticket, an ID or business check, a Meet selfie, a withdrawal to approve, a copy of somebody's data or a report has waited for staff more than 24 hours. Not an outage. The body's `checks` says which queue. See [Cost and security alarms](#cost-and-security-alarms) |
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

Four alarms beside the health check, each with its own uptime check and alert policy
(`infra/terraform/modules/environment/alarms.tf`, every 15 minutes from three regions), so that
none can block a deploy. Read the body with the `monitoring` key, or as the database owner in
the SQL editor; both give counts and percentages only, never a person:

```sql
select public.get_cost_alarm();      -- health?scope=cost
select public.get_security_alarm();  -- health?scope=security
select public.get_money_alarm();     -- health?scope=money: stalled paid jobs, overdue disputes and refunds (RB-02), payments not in the books (RB-03), payouts (RB-04)
select public.get_queue_alarm();     -- health?scope=queues: what has waited for staff too long
```

Each check is `ok`, `warn` (shown in the body, pages nobody), `fail` (pages) or `skipped` (a
count check whose threshold is 0, or a share of a ceiling that is unset or 0). The thresholds are global `remote_config` integers: change them on the console's
config page, or in an emergency with the upsert RB-13 uses. **An open alarm cannot page again**
while it stays open, so close it on purpose: fix the cause, or move the threshold and write down why
in the incident log, so that the next problem can page. The money alarm covers many things at once, so its
email is sent again every day while any of them is open (from the first `infra-deploy` after 2026-12-25).
Read every check each time, not only the one you know.

| Check | What it counts | First action | Threshold (default) |
|---|---|---|---|
| `ai_spend` | Share of the day's and the month's `ai.budget` spent, estimated from token counts at the list prices in `ai.pricing`. At 100% the concierge answers everybody with the form until the day or month turns | Console → AI usage, by cost: who is spending it. Spend concentrated in a few accounts: suspend their AI (`admin_set_ai_suspension`). Real growth: the owner decides whether to raise `ai.budget` (`admin_set_ai_budget`, super admin with a second factor). Runaway or harmful output: switch the concierge off (`concierge.text`, RB-13). SEV3, or SEV2 when the concierge has stopped for everyone | `ops.cost_warn_pct` (50), `ops.cost_fail_pct` (80) |
| `geocode` | Share of `geocode.daily_platform` used today (UTC). At 100% address search refuses everybody until midnight UTC, and the count stops there | Most of it from a few accounts: lower `geocode.hourly_per_user`. Real growth: check the Google quota and the Maps budget, then raise `geocode.daily_platform` | Same two percentages |
| `auth_emails` | Accounts sent an auth email (sign-up, password or sign-in code, email change) in the last hour, read from GoTrue's send times on `auth.users`: a lower bound, one per account | A sign-up flood, or the reset form used against somebody. Supabase → Authentication → Users, newest first; the email provider's dashboard for bounces and its quota. The brake is GoTrue's own email rate limit (Authentication → Rate Limits). `warn` with `reason: unmeasurable` means GoTrue changed those columns: the check needs fixing, the others still work | `ops.cost_auth_emails_per_hour` (25) |
| `webhook_signatures` | Refused webhook signatures in the window, by gateway (`by_gateway`); a 15-minute bucket that overlaps the window counts whole | Every Flutterwave webhook refused at once: our `FLW_SECRET_HASH` is out of step with the dashboard (RB-02, *Every webhook failing the signature*); payments still confirm through `verify` on return, settlements that arrive later wait. A stream of refusals while genuine webhooks still pass: somebody is forging them. Nothing is stored or acted on for a refused one; if it continues, rotate the webhook secret (RB-10) | `ops.security_webhook_refusals` (10) |
| `webhook_secret` | Webhooks refused since the gateway last accepted one, over the last 24 hours, by gateway (`refused_since_accepted`). One accepted webhook starts the count again | A wrong `FLW_SECRET_HASH` on a quiet platform, which refuses one or two webhooks a payment and never reaches `webhook_signatures`. Read the gateway's delivery log first: 401s from us mean the secret, no failed deliveries mean somebody else posted to the route (RB-02, Resolution E) | `ops.security_webhook_secret_refusals` (3) |
| `fraud_flags` | New fraud flags in the window, by rule (`by_rule`), device integrity apart | Console → Risk. A burst from one rule just after the hourly sweep is often one pattern, such as one handset behind many accounts. A flag bans nobody (OD-25): suspending somebody is a person's decision | `ops.security_fraud_flags` (20) |
| `device_integrity` | Accounts newly flagged for failing the device check. One open flag per account, so a handset failing all day is one | Many accounts on one platform at once, just after a release or a configuration change, is the verifier and not the users: read the `device-integrity` function's logs for its reasons before acting on any account. A few accounts: Console → Risk | `ops.security_integrity_failures` (10) |
| `tickets`, `id_checks`, `withdrawals`, `exports`, `reports`, `meet_reports`, `meet_selfies` | What waits for staff, by queue: how many (`waiting`), how many of those too long (`late`), and the hours of the oldest. A ticket counts from the first message nobody has answered, so a note to a colleague or taking the ticket does not start it again. An escalated report is counted and is never late. An ID number without a photo of the ID is not counted: it waits for the person (RB-05). A Meet selfie counts from the moment it was sent, while its owner is neither suspended nor turned away from Meet (RB-17 section 1). What was already old when the alarm is switched on pages at once. While the alarm is open, something else that becomes late sends no email of its own: the same email is sent again every day (from the first `infra-deploy` after 2026-12-30), so look at every card each time | Console → Dashboard: each queue has a card and opens its page. The oldest first, until nothing is late. Late, and on no card you can see: it is about you, so somebody else has to do it, or it belongs to somebody who has given no country, or whose country is switched off, and a super admin finds it on the queue's own page. `exports` has no page: a super admin sends those copies from the database | `ops.queue_alarm_hours` (24). `exports` follows `ops.export_alarm_hours` where that is set: use it if the copies go out on one day of the week, or this alarm stays open and cannot page for the rest |

The window is `ops.security_window_minutes` (60; 5 to 1440). A body of
`{"status":"fail","reason":"unreachable"}` means the alarm itself could not run: the function or
the database is down, and the health check is usually failing too. An HTTP 400 with
`ERR_INVALID_ARGUMENT` means the `health` function deployed there predates the scope: the alarm was
applied before the backend reached that project. Deploy the database and functions first (RB-14),
then apply the infrastructure.
Where the infrastructure has to be applied first, set the variable `SCOPED_ALARMS` to `false` on
that `infra-<env>` environment: the cost, security, money and queue alarms stay uncreated until it
is removed. Unset, it is `true` and the four are created. Production needs it while `infra-prod`
still probes the testers' backend: set it there before any prod apply until release day, and
record it in HANDOVER §8 item 5 (RB-08, *Cut-over*, Phase B).

**Budget alerts beside these.** A Vertex AI budget alert with no `ai_spend` alarm is spend the
database never metered: a Vertex key used outside the concierge (rotate it, RB-10) or a price change
(`ai.pricing`). The same holds for Maps and `geocode`. A forecast alert arrives mid-month, while
there is still time to act.

**Not watched here.** SMS sends (SMS pumping, R-31: the SMS vendor's own dashboard),
LiveKit minutes, and the email provider's own quota. What a child-safety concern pages for, and what
clears it, is RB-17 section 1.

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
| Whoever works on the apps | If app behaviour or contracts are affected (`HANDOFF.md`) | Same | Same | Claude Code |

Message template for users: *"Some people can't [do X] right now. Your money is safe and held by Suskii. We're working on it and will update here by [time]."* Never say "escrow" (ADR-0002); never mention other users.

## After the incident

- Blameless write-up within 48 h (SEV1, SEV2): timeline, impact, root cause, what went well, what didn't, follow-ups with owners. It goes in `docs/audit/INCIDENT-YYYY-MM-DD.md`; the first is [2026-11-30](../audit/INCIDENT-2026-11-30.md).
- Follow-up tasks filed; a missing test or alert is a follow-up by default.
- The runbook used is corrected where it was wrong or missing.
- SEV1 write-ups reviewed with the client.

## The queues, every day

Somebody opens the console's **Dashboard** every day that a country is open, weekends included
[A: who and when is the owner's choice], and works through *Waiting for staff*. Each card is a queue
and opens its page. A card shows only to a role that can work it, so either one person per role
looks, or a super admin looks for all of them. A dash instead of a number means the count could not
be read, so open that page and look there.

| Card | Who can work it | What people have been told |
|---|---|---|
| Reports about people and content | Support, country admin, super admin | We review every report (terms 20.6). Child safety comes first: RB-17 section 1 |
| Meet reports | Meet moderator, super admin | Within 24 hours, 2 hours for child safety: RB-17 section 1 |
| Meet selfies to check | Verification officer, Meet moderator, super admin | They read that it is in review, not for how long. We answer within 24 hours: RB-17 section 1 |
| Support tickets | Support, country admin, super admin | We aim to reply within one business day (terms 28.1) |
| ID and document checks | Verification officer, country admin, super admin | A provider cannot take a job until this is done. A business reads "a working day or two" |
| Withdrawals to approve | Finance, super admin | A large withdrawal is paid as soon as it is approved (terms 16.6) |
| Providers to pay by hand | Finance, super admin | Money a provider has earned. Shown while a country's providers are paid by hand (ADR-0066): morning and afternoon on working days, RB-04 *Paying providers by hand* |
| Copies of personal data to send | Super admin | Within 30 days (privacy policy, section 13). There is no page: [see below](#copies-of-personal-data-every-week) |

The *Meet reports* card also counts *Content waiting* on the same page: photos and texts that wait for
a person (RB-17 section 2). A new member cannot be found until their first photo is decided.

Then open two pages, whatever the cards say.

**Meet selfies** (verification officer, Meet moderator, super admin), also when its card shows 0. The
card leaves out a selfie whose owner is suspended or was turned away from Meet, and the page lists it.
Decide those like any other: the decision starts the days until a selfie is deleted (RB-17 section 1).
One that does not open cannot be decided there, so tell whoever looks after the server.

**Finance**, *Payment exceptions* (finance, super admin): a customer who paid twice on one payment page
stands there as a late capture. The second payment is returned at the payment company by hand (RB-03,
case 2). The money alarm says so after an hour, on a server that has `20261225180000`. It says nothing of
the chargebacks there, nor of a job whose earnings or goods money could not be settled: only this look
finds those.

SOS, child safety, stalled paid jobs, payouts, payments that are not in the books and overdue disputes
also have alarms (above), and so has anything on these cards that has waited a day, or eight days for a copy of personal data. Do not
wait for an alarm: this look is what keeps the promises in the last column. What cannot be finished
the same day gets a name beside it before the day ends.

## Copies of personal data, every week

Somebody who taps *Export my data*, in the app or on the website, gets a reference that starts with
`EXP-` and is promised a copy within 30 days. There is no page for it. A super admin does this once a
week in the SQL editor of the production project. Somebody who asks by email has no reference: do
steps 2, 3 and 5 for them, and write it on their ticket.

1. **Who is waiting**, oldest first:

   ```sql
   SELECT e.reference, e.user_id, e.requested_at, now() - e.requested_at AS waiting
   FROM public.data_export_requests e
   WHERE e.status = 'requested'
   ORDER BY e.requested_at;
   ```

2. **The copy, and the address it goes to**, for one person:

   ```sql
   SELECT u.email, jsonb_pretty(private.collect_personal_data(u.id)) AS copy
   FROM auth.users u WHERE u.id = '<user_id>';
   ```

   Treat it like a passport: their mobile number, the name and the birth date of their ID, saved access
   notes, trusted contacts and the people they named at a place are in it in clear. The number of the ID
   is not. Only the database owner and the service role can make it,
   no app and no staff role.
3. **Send it.** Save the `copy` cell as `suskii-data-<reference>.json` and send it, from the mailbox
   that answers `support@suskiierrand.com`, to the `email` of the same row. Never to another address,
   whatever the reason given: somebody who has lost that mailbox proves who they are first (privacy
   policy, section 13). Words that fit: *"Here is the copy of your Suskii data you asked for (EXP-…).
   It opens in any text editor. Photos are listed by file name, and errands and payments by number,
   date and status. If you want the pictures, or more about one of them, just reply."* What somebody
   asks for on top of the file, an engineer collects.
4. **Record it.** One row back means it is recorded, and the person can ask again later. No row means
   the reference is mistyped, or somebody has already done it:

   ```sql
   WITH sent AS (
     UPDATE public.data_export_requests SET status = 'ready', ready_at = now()
     WHERE reference = '<reference>' AND status = 'requested'
     RETURNING id, reference)
   SELECT private.audit_write('account.export_sent', 'public.data_export_requests', s.id::text,
                              NULL, jsonb_build_object('reference', s.reference), 'user_requested')
   FROM sent s;
   ```

5. **Clean up.** Delete the file from your computer and its bin, and do not save the query.

**Never** put the copy in a ticket, a chat channel or a shared folder.

## A member of staff is locked out

No screen puts a lost authenticator right. The console has no *Forgot password* either, and an
account with an authenticator that tries it in the app or on the website is told that the Suskii team
resets it [A: not tried on staging yet]. The way back is the SQL editor, so it belongs to the owner,
or to whoever holds the Supabase dashboard of that project.

1. **Be sure who is asking.** Call them on a number you already had, or see them. "I lost my phone" is
   also what somebody breaking in would write. Stay with them until step 5.
2. **If the phone or the password may be in other hands**, take their staff access away first. It
   counts from their next click, and the audit log records it by itself. The console's *Deactivate*
   (Staff & admins) does the same but waits for a second super admin:

   ```sql
   UPDATE public.admin_users SET disabled_at = now()
   WHERE user_id = (SELECT id FROM auth.users WHERE email = '<their staff email>');
   ```

   Then it is an incident: this runbook from the top, and RB-07 if they could open identity
   documents, money or Meet reports.
3. **Remove the authenticator**, end their sign-ins and record it. One row back means it is done. None
   means there was no authenticator, or the address is mistyped:

   ```sql
   WITH gone AS (
     DELETE FROM auth.mfa_factors f USING auth.users u
     WHERE u.id = f.user_id AND u.email = '<their staff email>'
     RETURNING f.user_id),
   ended AS (
     DELETE FROM auth.sessions s USING gone g WHERE s.user_id = g.user_id)
   SELECT private.audit_write('staff.authenticator_removed', 'auth.mfa_factors', g.user_id::text,
                              NULL, NULL, 'locked_out')
   FROM (SELECT DISTINCT user_id FROM gone) g;
   ```

   Until step 5 the account opens no staff page: every staff function asks for the second step.
4. **A new password, if it was forgotten.** They use *Forgot password*, in the app or on the website,
   with their staff email. It must be one that talks to the same project: until the website moves to
   production (RB-08, *Cut-over*, Phase B), that is the app.
5. **They sign in to the console**, which asks them to set up two-factor authentication again. If you
   did step 2, first set `disabled_at` back to `NULL` the same way.
6. **Look at what was done in their name** since they last had the phone: *Audit log* in the console,
   filtered by them.

**The only super admin is locked out:** the same steps. What they need then is the Supabase dashboard,
not the console, so the way back into *that* login (its recovery codes) belongs where a second person
can reach it. A second super admin (RB-08, step 0) makes this an ordinary day.

Not rehearsed. Try it on staging with a test staff account before it is needed.

## Stopping an account

The console suspends a provider, a worker or a business (*Directory*), and suspends or bans somebody
from Suskii Meet (*Meet safety*, RB-17). Use those first: the ban below stops the person signing in,
but it does not take a provider off the map or hide a Meet profile. *Sign out everywhere* alone stops
nothing for long, because the person can sign in again. To keep somebody out of Suskii altogether:

1. **A person decides**, from a ticket, a report or a dispute that somebody else can read later. A
   fraud flag alone is never the reason (terms 25.2).
2. **Look for what is still open:**

   ```sql
   SELECT private.account_deletion_blocker('<user_id>') AS blocker;
   ```

   | Answer | First |
   |---|---|
   | `open_dispute` | Decide the dispute |
   | `active_job` | Somebody may be on the way, or money may be held. See the list below, and RB-02 for a paid job |
   | `balance_outstanding` | Money already earned for work done as agreed is still theirs (terms 25.4). Unless somebody is in danger, first ask them to withdraw it, or to put their payout account right if a payout failed because of it. After the ban they can do neither: see [*Their money, after a ban*](#their-money-after-a-ban) |
   | empty | Nothing |

   ```sql
   SELECT r.id, r.status, r.scheduled_at, r.customer_id = '<user_id>' AS is_customer
   FROM public.requests r
   LEFT JOIN public.jobs j ON j.request_id = r.id
   WHERE '<user_id>' IN (r.customer_id, j.provider_id, j.worker_id)
     AND r.status NOT IN ('settled', 'closed', 'cancelled', 'expired', 'refunded')
     AND (r.status <> 'draft' OR r.scheduled_at IS NOT NULL);
   ```

   An errand with no provider yet expires by itself, and a scheduled one (`draft` with a time) still
   goes out at its time. Do not wait for any of this when somebody is in danger: ban first.
3. **Ban the account.** A suspension has an end date (terms 25.1), so give it one. Closing the account
   for a serious or repeated breach has none (terms 25.3): for that, write `interval '100 years'`, not
   `infinity`, which Supabase Auth may not be able to read [A].

   ```sql
   WITH banned AS (
     UPDATE auth.users SET banned_until = now() + interval '365 days'
     WHERE id = '<user_id>' RETURNING id, banned_until)
   SELECT private.audit_write('account.banned', 'auth.users', b.id::text, NULL,
                              jsonb_build_object('until', b.banned_until), '<reason_in_one_word>')
   FROM banned b;
   ```

4. **Then *Sign out everywhere*** (*Directory*, the person), in this order: the ban stops new sign-ins
   and the sign-out ends the old ones. An app that is open can carry on for up to an hour.
5. **Tell them** by email: what, until when, and that they can write to `support@suskiierrand.com` to
   have a person look at it again (terms 25.1 and 25.6), unless the law or a safety reason prevents it.
   When the reason is child safety, never say what was found (RB-17 section 4).
6. **To undo it**, run the same statement with `banned_until = NULL` and `'account.unbanned'`.

**Never use *Delete user* in the dashboard.** Jobs, payments and the audit trail point at the account.

### Their money, after a ban

It is still paid, unless it is part of a dispute, a chargeback, a fraud investigation or a legal
requirement (terms 25.4). Only the first line below happens by itself:

| Money | After the ban |
|---|---|
| A finished job, and they have a checked payout account | Paid like any other job: the hourly run makes the payout, and RB-04 says who sends it |
| A finished job, and they have no checked account, or the bank refused the one they have | Waits until they add another account. Staff can check an account (RB-04) but not add one |
| A tip, or money that came back to their balance | Waits until somebody asks for a withdrawal |

1. **When nobody is in danger from them, let them in for it.** Agree a time by email and undo the ban
   (step 6 above). They add the account or withdraw, and you ban them again (steps 3 and 4). What the
   console has suspended stays suspended all the while.
2. **Otherwise ask for the withdrawal in their place** [A: the owner has not agreed this step yet].
   It needs a checked account that the bank has not refused. Whoever holds the SQL editor asks, and
   somebody else approves it: in the console it is one of the *Withdrawals to approve*, and whoever
   asked cannot approve it. From there it is paid and written in the books like any other withdrawal,
   and the audit log says who asked and why. For `NGN` in Nigeria or `RWF` in Rwanda:

   ```sql
   WITH theirs AS (
     SELECT pa.user_id, pa.id AS account, c.code, c.currency_code AS currency, staff.id AS staff_id,
            private.available_minor(pa.user_id, 'provider_earnings', c.currency_code) AS amount
     FROM public.payout_accounts pa
     JOIN public.countries c ON c.code = pa.country_code
     JOIN auth.users staff ON staff.email = '<your staff email>'
     WHERE pa.id = private.job_payout_account('<user_id>', '<NGN or RWF>')),
   asked AS (
     INSERT INTO public.withdrawals (user_id, source_account, payout_account_id, amount_minor,
                                     currency, status, approvals_required)
     SELECT user_id, 'provider_earnings', account, amount, currency, 'awaiting_approval',
            CASE WHEN amount < private.withdrawal_limit_minor('withdrawal_second_approver_minor', code)
                 THEN 1 ELSE 2 END
     FROM theirs WHERE amount > 0
     RETURNING *),
   to_approve AS (
     INSERT INTO public.approvals (subject_kind, subject_id, action, payload, requested_by, level)
     SELECT 'withdrawal', a.id::text, 'withdrawal.approve',
            jsonb_build_object('amount_minor', a.amount_minor, 'currency', a.currency), t.staff_id, n
     FROM asked a JOIN theirs t ON t.user_id = a.user_id, generate_series(1, a.approvals_required) n
     RETURNING subject_id)
   SELECT a.id, a.amount_minor, a.currency, (SELECT count(*) FROM to_approve) AS people_to_approve,
          private.audit_write('withdrawal.asked_for_them', 'public.withdrawals', a.id::text, NULL,
                              jsonb_build_object('user_id', a.user_id, 'asked_by', t.staff_id,
                                                 'amount_minor', a.amount_minor),
                              'account_banned') AS audit_row
   FROM asked a JOIN theirs t ON t.user_id = a.user_id;
   ```

   One row back means that it waits for approval. None means that there is nothing to pay, that they
   have no checked account, or that your email is mistyped. Running it again asks for nothing twice.
3. **No account that works, and they cannot be let in:** the amount stays in the books as theirs. The
   owner decides with them how it is paid [A].

Tell them by email what is paid, when and to which account: they are signed out and read nothing in the app.
Deletion has its own path, 30 days after the person asks for it.
