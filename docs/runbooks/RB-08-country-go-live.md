# RB-08 — Taking a country live

| | |
|---|---|
| Owner | Claude Code / ops / the client |
| Severity | Not an incident. A planned change with a rollback, run to a checklist |
| Last rehearsed | **2026-10-26, on staging**, the database half with a fake country (`ZZ`) taken `disabled → beta → live → disabled` through the four-eyes flow by three temporary super admins, inside a block that rolled itself back (rehearsal record below). Everything refused what it should and applied what it should. **Finding:** `countries.approved_by` recorded the proposer, not the approver (fixed in `…20261026195000_country_approved_by`). Not rehearsed: the sign-offs in *The things the gap check cannot see*, the week of watching, and the apps seeing the change at their next bootstrap |
| Related | OD-07, OD-12, OD-14, OD-23, OD-24, OD-54 … OD-59 (Rwanda), ADR-0029, OD-68 … OD-71 and ADR-0048 (wave 1); `docs/research/country-packs/*.yaml`; ADR-0001; RB-13, RB-14, RB-01 |

## What "live" means

`public.countries.status` is `disabled | beta | live`. The spec's rule is one line — a country goes
live only when its pack is complete — and `private.country_pack_gaps(code)` makes it mechanical
rather than a matter of somebody's judgement at the time.

```sql
SELECT * FROM public.country_pack_readiness('NG');
-- country_code | status | gaps | ready
```

`ready` is false while `gaps` is non-empty. The gaps it checks:

| Gap | Means |
|---|---|
| `cities` | No city rows, so matching has nowhere to happen |
| `legal.terms` | No terms document for the country |
| `legal.privacy` | No privacy policy for the country |
| `config.client.accepted_id_types` | Verification does not know what ID to accept |
| `config.server.sms_providers` | No OTP route. **Asked only where phone sign-in is offered**: a country whose `config.client.sign_in_methods` leaves out `phone` (Nigeria at launch: email and Google, OD-31) does not need one |
| `config.server.payment_providers` | No way to take money. **Asked of every country since 2026-12-15** (ADR-0051): there is no direct-payment mode any more, so the waiver ADR-0025 gave a `payment_mode = 'direct'` country is gone. `20261215130000` also gave Nigeria and Rwanda `["flutterwave"]` where they named none |
| `config.server.payout_providers` | No way to pay providers. Asked of every country (ADR-0051) |
| `config.server.payment_providers.console_only` | **The pack routes only to the development provider.** A live country on the console provider would report a customer as paid when nobody paid. The Edge Function refuses it too; refusing it here means nobody has to find out that way |
| `config.client.payment_methods` | **The pack does not say how its customers pay** (ADR-0041, 2026-12-08). A country taking payments in the app names an ordered list from `card`, `bank_transfer`, `ussd`, `mobile_money`, plus `mobile_money_networks` when it offers mobile money, and `config.server.payment_options` in Flutterwave's words. Only methods the gateway collects there: Flutterwave's bank transfer is Nigeria, Ghana, Egypt and Kenya only. Asked of every country (ADR-0051; it used to be waived for a direct-payment country) |
| `config.client.payment_methods.unknown` | A method no app knows how to show. `start_payment` would refuse it everywhere |

**Direct payment (ADR-0025, 2026-11-21).** `payment_mode` and `sign_in_methods` live under `config.client`, so the app reads them from bootstrap. Set them **in an earlier approved change than the one that proposes `live`**: the gap check reads the country as it is, not as the proposal would leave it. Nigeria already has both from migration `20261121120000_direct_payment_mode` (`direct`; `["email", "google"]`), so its go-live proposal only needs `status`.

**Superseded 2026-12-15 (ADR-0051): every country pays in the app.** `20261215130000_remove_direct_payment` strips `payment_mode = 'direct'` and narrows the CHECK to `in_app` or nothing, so a proposal that sets `direct` is refused. On a database where that migration has applied, Nigeria has no `payment_mode` (absent means in the app to every build) and `["flutterwave"]` for both providers, so its go-live needs the gates below and Flutterwave **live** keys, the production relay and OD-12, as well as `status`. The rule about `sign_in_methods` (set in an earlier change) stands. A backend still running direct is moved by *Cut-over from direct to in-app* below.

The status change itself goes through `propose_config_change` / `review_config_change` and needs
**two signatures** — a country going live is on the two-approver list, alongside commission and
referral rates. A proposal is a diff, so a field it does not name is left alone.

## The things the gap check cannot see

`country_pack_gaps` checks what is in the database. These are not in the database and are the ones
that actually block a launch:

| Gate | Who signs | Open decision |
|---|---|---|
| Funds-holding model and operating entity | Counsel | **OD-12** |
| Restricted items and prohibited services list | Counsel | **OD-24** — every rule is currently tagged `[A]` and no lawyer has read one |
| Data protection registration | Counsel | OD-15 |
| Price guardrails calibrated | Client | **OD-23** — today seven of Nigeria's twelve categories have no hard cap, and the other four countries are uncapped entirely. A hard cap is a fraud control, not a pricing opinion |
| Merchant account live, not sandbox | Client | Client action 4 |
| Police-clearance recency rule, only for a country that asks for a police clearance. None does by default since 2026-12-21 (ADR-0063), and one that does needs the app and the website to record the `criminal_record_check` consent first, or nobody applying through them there can be verified | Client + counsel | OD-09 |
| SOS partner contracted for the city | Client | Client action 12 — and RB-06's escalation is a phone call until it is |
| Emergency numbers that are answered across the country | Ops, then Engineering | The SOS screen, Ask Suskii's safety card and the console's SOS alert list `config.client.emergency_numbers`, and it is the only number a person in danger is shown. **Nigeria lists 112 alone** [V: Nigerian Communications Commission, read 2026-12-20]. The same source says five state emergency centres are still to be activated, naming none, and that not every response agency has adopted 112 as its only line; the press release it pairs with describes a 2020 launch in 17 states and the FCT, a list without Lagos. Cities have no status of their own, so every area of a country opens together. **Before Nigeria goes `beta` or `live` on the production database**, find out which states have no working centre and whether a second, verified number must be listed for them; 199 and Lagos's 767 are still [A] and stay out until an official source is read. The desk needs a number it can dial from wherever it sits, because a short code reaches the services of the country the phone is in (RB-06). Nothing on a live database requires or protects the list (audit 2026-12-20, db-4): `country_pack_gaps` does not ask for it, and an approved change that names `config.client` replaces the whole object, so one that leaves the list out removes it. Read `config -> 'client' -> 'emergency_numbers'` back after every country change |
| Trip sharing: built, then switched on, or left off on purpose | Engineering, then Ops | Three things, in this order. **A public page that opens a shared trip, which does not exist**: no website calls `get_shared_trip`. Then `remote_config.trip_share_base_url` (global) set to that page, since `create_trip_share` returns no URL without it. Then the `trip_share` switch on (`propose_config_change`, target `feature_flag`; one signature, and nothing checks the page or the URL first, so this order is kept by people: audit 2026-12-20, db-5). Until then the switch ships off (`20261220170000`; audit 2026-12-20, R.12). The app hides its "Share live trip" buttons while the switch is off from the first build made after that change merges; build 36 (1.6.0) was made before it and still shows them, and they answer that sharing is not available yet. The customer website follows with its own change (`fix/web-copy-matches-product`). An older app can still create a share row, because `create_trip_share` does not read the switch; it returns no link while the URL is unset. The terms of service still say the app "can share a live trip link": launching with the switch off means that sentence is amended first, which is the owner's and counsel's call |

**Do not flip a country to `live` with any of these open.** The gap check passing is necessary and
nowhere near sufficient.

**`beta` is not gated by the pack at all**, on purpose: the testers' sandbox runs Nigeria in `beta`
on the development providers, and closed testing needs that. So the checklist in step 1 is the only
thing between an incomplete pack and real customers in beta. Treat it as a gate, not a formality.

**A refused `live` stays `pending`.** When the last signature hits an incomplete pack, the change
is not applied and is not rejected either; once the pack is complete, the same change lands on the
next signature (`36_admin_config_test` asserts this). If the refusal meant *not yet*, that is
convenient. If it meant *no*, reject the change explicitly, as the 2026-10-26 rehearsal did, so a
signature given weeks ago does not take a country live today.

## Procedure

### 0. On a new production project (once)

A project built from the migrations alone (RB-14) already holds the six countries, every one
`disabled`, with their service areas (Nigeria's 36 states and the FCT, Rwanda's 30 districts) and the service catalogue
(migration `20261024150000`; CI proves it on every change with
`supabase/tools/check_production_reference.sql` against a database reset with `--no-seed`). It
holds no admin, no legal page, no SMS, payment or payout provider. Nobody can sign up by phone
until a country is `beta`, because the before-user-created hook refuses a number from a country
that is not open; email accounts are accepted.

1. **The first two admins** — the only step outside the four-eyes flow, because there is nobody
   to approve the first approver. Create two email accounts (Supabase dashboard → Authentication →
   Add user, or `auth.admin.createUser` with the service role), then, in the SQL editor as the
   service role:

   ```sql
   INSERT INTO public.admin_users (user_id, roles, country_scope)
   SELECT id, ARRAY['super_admin']::public.admin_role[], NULL
   FROM auth.users WHERE email IN ('<first admin>', '<second admin>');
   ```

   Each signs in to the admin console and enrols TOTP (`aal2`) before any admin verb works. Every
   later staff change goes through `propose_config_change('admin_user', …)`. Record who ran the
   insert, and when, in `HANDOFF.md`.

   **Keep at least two people among `super_admin` and `dispute_officer` from here on.** Since
   2026-12-19 (OD-77, ADR-0060) the person who opens a review of a stalled job cannot decide it,
   so with only one, a review they open can never be decided.
2. **Legal pages.** `legal_documents` has no write path for a client or an admin, on purpose: a
   policy's version and URL are reviewed like code. Once counsel has approved and published the
   pages (action 16, OD-24), add a migration with the rows (`terms`, `privacy`, and for KYC
   `biometric_consent` and `criminal_record_consent`) for the country, `published_at` set. The
   criminal-record consent is needed only where the country asks for a police clearance
   (ADR-0063).
3. **Providers.** Once the SMS sender ID and the gateway merchant accounts exist (actions 4 and 5),
   propose the country's `server` config. `client` and `server` are each replaced whole by a
   proposal, so restate every server key:

   ```sql
   SELECT public.propose_config_change(gen_random_uuid()::text, 'country', 'NG',
     '{"config": {"server": {"sms_providers": ["<vendor>"], "payment_providers": ["flutterwave", "paystack"],
                             "payout_providers": ["flutterwave"]}}}'::jsonb, NULL, 'NG providers');
   ```

   The provider names must be ones the Edge Functions implement; `console` exists for development
   only and `payments-worker` refuses it in production.

### 1. Two weeks before

- [ ] `country_pack_readiness` returns `ready = true`.
- [ ] Every row in the table above is signed, with the sign-off recorded in `docs/OPEN-DECISIONS.md`.
- [ ] The pack's `_status` fields say `verified`, not `assumption`. A pack full of `[A]` tags is a
      research document, not a configuration.
- [ ] Guardrails calibrated for **every** category offered, not just the ones with data (OD-23).
- [ ] `prohibited_items` reviewed by counsel for that jurisdiction (OD-24).
- [ ] RB-01, RB-02, RB-06 and RB-14 rehearsed for this country's staff and hours. RB-06 as
      rewritten on 2026-12-20 has never been rehearsed anywhere; its last section says what to run.
- [ ] An SOS desk for this country: at least one support agent or country admin whose scope covers
      it, with a second factor, so its alerts and *Show number* do not rest on super admins alone;
      and the emergency number the desk dials from where it sits (RB-06).

### 2. Move to `beta` first

Always. `beta` allows sign-ups and jobs; it just means you have not told the world.

```sql
SELECT public.propose_config_change(gen_random_uuid()::text, 'country', 'NG',
  jsonb_build_object('status', 'beta'), NULL, 'Go-live step 1: beta');
-- then, as a second, different admin (signed in with TOTP), or from the admin console:
SELECT public.review_config_change(gen_random_uuid()::text, :id, true);
```

Run real jobs with real money in beta. Not test accounts — real customers, real providers, small
volume, watched. The first live payment in a country is the one that finds the thing nobody thought
of, and you want it to find it while you are looking.

### 3. Watch, for at least a week

| Watch | Where | Stop and roll back if |
|---|---|---|
| Payments confirming | RB-02's first query | Any payment charged and not confirmed |
| Ledger clean | `ledger.reconcile()` nightly | One unexplained mismatch (RB-03) |
| Payouts landing | `kpi_payout_failures` | More than a handful, or any reversal |
| OTP delivery | SMS provider dashboard | Sign-ups failing at OTP |
| Verification throughput | `kyc_review_queue()` | Queue growing faster than it drains |
| SOS | The console's SOS alerts page (live on `ops:sos` for super admins, support agents and country admins; read again every 10 s while the page is showing) | **Any SOS at all**: stop and review before growing (RB-06) |
| Moderation | `moderation_queue()` | Rules firing on ordinary requests, or not firing at all |

### 4. Go live

Same two-signature path, `beta → live`. Then, and only then, marketing.

## Rwanda (added 2026-12-01, ADR-0029)

Migration `20261201120000_rwanda_country_pack` leaves Rwanda `disabled` with an empty gap list:
RWF (exponent 0), the 30 districts, `payment_mode: direct` (superseded: `20261215130000` makes it in-app with Flutterwave, ADR-0051), `sign_in_methods: ["email", "google"]`,
`accepted_id_types`, the SOS numbers, and terms and privacy rows pointing at the same pages as
Nigeria. `check_production_reference.sql` asserts all of it. So on any project the steps are only:

1. **Apply the migration** (`supabase db push` against the project, RB-14).
   `SELECT * FROM public.country_pack_readiness('RW');` must say `ready = true`.
   **On the testers' sandbox only**, also run the Rwanda block of `supabase/seed/02_catalog.sql`
   (the `INSERT INTO public.pricing_guardrails … SELECT 'RW', …` statement; `ON CONFLICT DO
   NOTHING`, so safe to repeat). The sandbox was built with the dev seed, so Nigeria has seeded
   guardrails there and Rwanda, which arrives by migration, would otherwise have none: no soft or
   hard price cap and nothing for price hints to start from. Check with
   `SELECT count(*) FROM public.pricing_guardrails WHERE country_code = 'RW';` (5). A production
   project has guardrails for neither country (OD-23), so skip it there.
2. **Beta** — one signature, as above with `'RW'`:
   `propose_config_change(<key>, 'country', 'RW', '{"status": "beta"}', NULL, 'Rwanda beta')`,
   then a second super admin reviews it.
3. **Only then** let the app reach Rwanda: release app 1.4.1 or later and add Rwanda under Play
   Console → Production → Countries/regions. The clients fall back to Nigeria for a country the
   server does not serve, so the other order turns every new Rwandan into a Nigerian account for
   good (OD-57).
4. Watch (section 3), then **live** with two more signatures.

Do not propose `config.client` for Rwanda without restating every key it holds —
`accepted_id_types`, `payment_mode`, `sign_in_methods` and `emergency_numbers` — because a
proposal replaces `client` whole, and a pack that loses `payment_mode` falls back to in-app and
grows payment and payout gaps. (Since `20261215130000` there is no direct mode to lose: restate
`accepted_id_types`, `sign_in_methods`, `emergency_numbers`, `payment_methods` and
`mobile_money_networks`; `payment_mode` is absent or `in_app`.) The gates in *The things the gap check cannot see* apply as they
are, plus two of Rwanda's own: **NCSA registration and the storage certificate** (OD-55, Law
058/2021 Arts 29 and 50) and **terms and privacy that speak to Rwanda** (OD-54). Meet v5 follows the
global rollout in Rwanda, as in Nigeria (owner 2026-12-01, OD-58, ADR-0030; migration `20261201120100`). **Today's group meet-ups
are not gated by country**, so Rwandan accounts can use them from `beta`; if counsel says they
must wait, that is new work (OD-58), not a config change. Scope Rwandan staff with
`propose_config_change('admin_user', …)` and `country_scope ['RW']`.

## Ghana, Kenya, Uganda, South Africa and Côte d'Ivoire (added 2026-12-09, ADR-0048)

Migration `20261210130000_wave1_country_packs` leaves all five `disabled` with an empty gap list:
`payment_mode: in_app` with `payment_providers` and `payout_providers` `["flutterwave"]`,
`sign_in_methods: ["email", "google"]`, each country's `payment_methods` and `payment_options`
(KE `mpesa,card`, UG `mobilemoneyuganda,card`, GH, ZA and CI `card`), Kenya's M-Pesa payout operator,
the SOS numbers, withdrawal limits, the four legal pages, and Meet's automatic photo approval. Côte
d'Ivoire also gets XOF (exponent 0) and ten cities in `Africa/Abidjan`. `check_production_reference.sql`
asserts it. The steps, per country, on any project:

1. **Apply the migration** (`supabase db push`, RB-14). `SELECT * FROM public.country_pack_readiness();`
   must say `ready = true` for each. **On the testers' sandbox only**, also run the wave-1 block at the
   end of `supabase/seed/02_catalog.sql` (`ON CONFLICT DO NOTHING`) so the five have placeholder price
   guardrails; check `SELECT country_code, count(*) FROM public.pricing_guardrails GROUP BY 1;`.
   **If a pack was already edited by hand on that project** (it has `sign_in_methods`), the migration
   leaves it alone on purpose: compare it with the migration and fix it by a proposal, not by SQL.
2. **Settle what OD-71 lists for that country in Flutterwave test mode**: one checkout per method, and
   one payout per configured rail. Ghana and Uganda bank payouts and every South African payout need
   payments-worker work first (branch code, `meta`); until it ships, providers there can be paid but
   not paid out, so do not take those countries past `beta`.
3. **Beta** — one signature: `propose_config_change(<key>, 'country', '<CC>', '{"status": "beta"}', NULL,
   '<Country> beta')`, then a second super admin reviews it.
4. **Only then** let the app reach the country: add it under Play Console → Production →
   Countries/regions (and the App Store when there is one). A phone in a country the server does not
   serve is placed in Nigeria for good (OD-57). Côte d'Ivoire also needs the app release that knows
   `CI` (device detection, the map, the console's XOF display).
5. Update Ask Suskii's knowledge ("Suskii is open in …", the countries' payment methods and
   withdrawal limits) the same day, or it keeps saying Nigeria and Rwanda.
6. Watch (section 3), then **live** with two more signatures, after the country's registration (OD-70)
   and terms (OD-68) are where the owner wants them.

Do not propose `config.client` or `config.server` for these countries without restating every key
they hold: a proposal replaces the object whole. The gates in *The things the gap check cannot see*
apply as they are, plus each country's regulator (OD-70): Ghana's DPC, Kenya's ODPC, Uganda's PDPO,
South Africa's Information Regulator and PASA TPPP, Côte d'Ivoire's ARTCI (Law 2013-450). Scope
local staff with `propose_config_change('admin_user', …)` and the country in `country_scope`.

## Cut-over from direct to in-app (added 2026-12-15, ADR-0051)

| | |
|---|---|
| Applies to | **Not to production.** The owner's launch answers (2026-12-15) put production on a **new project built from the migrations**, and its users start fresh. That project already contains `20261215130000`, so every country is in the app from the start and nothing needs draining. This procedure is for **the live testers' backend** (`suskii-prod`, `slfbtdwzoijgzqszfufp`), which build 35 talks to. There Nigeria and Rwanda stay direct, with real direct jobs, **until launch day**. It also applies to **any other backend** that still has a direct country or an open direct job when `20261215130000` reaches it, staging included |
| Last rehearsed | **Not yet rehearsed.** No step below has run anywhere. Rehearse it on staging **before** `feat/remove-direct-payment` is merged, because merging to `main` deploys to staging (below). To rehearse: put a country back to `direct`, make one direct job per open status, and run Phase A and the migration |
| Related | ADR-0051; HANDOVER §2 and §8; RB-13 (forced update); RB-14 (deploy); RB-15 (store release, declarations); `services/ai/README.md` (concierge eval gate); OD-12, OD-29, OD-33, OD-34, OD-72 |

`20261215130000_remove_direct_payment` **refuses to run while a direct job is open**: one whose
request is not `closed` or `cancelled`. It reports the count by status and the ten oldest request ids.
It also stops every build released before the change from finishing a goods errand, and the new builds need the
migration to upload a receipt. The work comes in two phases: draining, which takes days, and a
release day.

**Merging to `main` deploys to staging.**
- `pipeline-main` runs `_deploy-supabase` on staging: first `supabase db push`, then
  `functions deploy`, the concierge included.
- Before merging, run the step-1 query on staging. If it returns rows, drain them (Phase A) first,
  or the deploy fails at the migration.
- The concierge then reaches staging before its eval gate has run. That is acceptable on staging
  only, and nowhere with real users.

**Before you start:**
- The new app build (in-app checkout and float receipts) is approved on Play and ready to promote. The
  website build is ready.
- For launch, HANDOVER §8 items 2 to 8 are done for the **new production project**. On the testers'
  backend they are not, and need not be. It never takes live money.
- The terms rewritten for in-app payment are approved and ready to publish with the release (OD-34).
- The concierge has passed the eval gate in `services/ai/README.md`.
- Support has a script for customers on old builds, and for customers with an agreed request
  carrying a goods cap (step 4).

**Known gap: there is no update prompt yet.** Neither app reads `min_supported_app_version` (RB-13).
Build 35, the one live on Play, predates the in-app checkout (#164, 2026-12-09) and cannot pay in the
app. No build before this change can file a float receipt. Until a build that shows a blocking update
screen is in users' hands, step 6 below changes nothing on their phones. Plan for a store update, a push
or email to active users, and support. Do not assume the forced update works.

### Phase A: stop new direct hires and drain (start at least 48 hours ahead)

The drain takes up to `job_auto_confirm_hours` plus `chat_window_hours_after_confirm`. Both default
to 24 in the code (`coalesce(…, 24)` in `20260918120300_jobs` and `20260918120600_chat_and_realtime`),
so check `remote_config` for overrides. Jobs still `in_progress` take as long as their errands.

**What users cannot do during Phase A.** Once step 2 applies, nobody in a switched country can hire.
On build 35, Pay needs an in-app checkout the build does not have, and on the testers' backend there
are no live keys to pay with. `[A]`: check on a build-35 phone during the rehearsal. Open direct jobs
carry on. **Announce the pause before step 2.** Keep it short by starting Phase A no earlier than the
drain needs.

1. **Count what is open** (SQL editor, read-only):

   ```sql
   SELECT r.country_code, r.status, count(*)
   FROM public.jobs j JOIN public.requests r ON r.id = j.request_id
   WHERE j.direct_payment AND r.status NOT IN ('closed', 'cancelled')
   GROUP BY 1, 2 ORDER BY 1, 2;
   ```

2. **Stop new direct hires.** For each direct country, propose an approved config change that sets
   `payment_mode` to `in_app` and names its providers. A proposal replaces `client` and `server` whole,
   so restate every key the pack already holds. For Rwanda that means `accepted_id_types`,
   `sign_in_methods`, `emergency_numbers`, `payment_methods` and `mobile_money_networks`; on `server`,
   restate `sms_providers`, `payment_options` and any `mobile_money_operators`. Read the pack first:
   `SELECT config FROM public.countries WHERE code = 'RW';`. Then:

   ```sql
   SELECT public.propose_config_change(gen_random_uuid()::text, 'country', 'RW',
     '{"config": {"client": {<every existing client key>, "payment_mode": "in_app"},
                  "server": {<every existing server key>, "payment_providers": ["flutterwave"],
                             "payout_providers": ["flutterwave"]}}}'::jsonb, NULL, 'RW in-app');
   ```

   A second admin reviews it. From then on `confirm_hire` refuses, and a job already hired keeps the
   direct path to its end (`jobs.direct_payment` is read, not the country).

3. **Let the open direct jobs finish** on their own path, which is the migration's HINT:
   - `assigned`, `en_route`, `arrived` or `in_progress`: either side cancels with `cancel_job`. Support
     can ask them to, or they finish and the provider marks the job done.
   - `completed_by_provider`: the customer confirms, or `auto_confirm_jobs` does after
     `job_auto_confirm_hours`.
   - `confirmed`: `private.close_direct_jobs()` closes it (hourly cron `direct-jobs-close`) once
     `chat_window_hours_after_confirm` has passed.

   Nothing else cancels a direct job. Repeat step 1 until it returns no rows.

### Phase B: release day

4. **The backends.**
   - **Production** (new project): `deploy-production` applies every migration, this one included,
     then the functions (RB-14). Nothing needs draining there.
   - **The testers' backend**, if it is retired at launch (OD-33; the owner's plan):
     - Do not migrate it.
     - Confirm step 1 returns no rows, so nobody is mid-errand.
     - Then retire it as HANDOVER §2 and RB-15 §3.4 describe. The sandbox is not carried into
       production, so pause it once the new build is out.
   - **Monitoring follows the users.** Until the new build is out, `infra-prod` keeps naming the
     testers' backend, so its health check and SOS alarm still cover the people on the public app.
     That backend answers 400 to the cost, security and money alarms' scopes (`alarms.tf`), so set
     `SCOPED_ALARMS=false` on `infra-prod` before any prod apply until release day; the production
     relay needs a prod apply, and HANDOVER §8 item 5 records when the variable is set. Unset, it
     is `true` and the apply creates the three. On release day, once production has passed its
     smoke test:
     - `python supabase/tools/set_health_key.py <production ref> infra-prod`;
     - set `SUPABASE_PROJECT_REF` on `infra-prod` to the production project and delete
       `SCOPED_ALARMS`;
     - run `infra-deploy` for `prod` with `plan` first: an `apply` run plans and applies without
       stopping. Read the plan in the run summary. The new host replaces the health and SOS checks,
       so expect each marked `+/-` (create replacement and then destroy), their two alert policies
       updated in place (`~`), and a check and a policy added for each of the cost, security and
       money alarms. Anything else replaced or destroyed needs a reason before you apply. A check
       marked `-/+` (destroy and then create replacement) would be deleted while its alert policy
       still uses it: stop, because `create_before_destroy` is missing from the uptime checks in
       `infra/terraform/modules/environment`;
     - run `infra-deploy` for `prod` with `apply`. If it fails deleting an old check, production is
       already watched: Terraform deletes an old check only after creating its replacement and
       moving the alert policy onto it, and keeps the old one in its state to delete later. Run
       `apply` again. If the delete is refused again, something made outside Terraform still uses
       the old check, usually an alert policy: find it in Cloud Monitoring (Alerting), take the old
       check out of it, and apply once more;
     - once an `apply` has finished cleanly, all five alarms watch production and nothing watches
       the testers' backend, so pause it the same day, and not before;
     - This path has never run against Google. Checked offline on 2026-12-20 with Terraform 1.16.3,
       the pinned `google` 8.3.0 and a hand-written state: a new host forces each check's
       replacement, `+/-` here and `-/+` without `create_before_destroy`; the policies change in
       place; and the prod apply graph deletes each old check only after its policy has moved.
       With stand-in resources, an old check left in state (the plan calls it "left over from a
       partially-failed replacement") is deleted by the next apply. `[A]`: that a refused delete
       leaves the old check in state, and that Monitoring refuses to delete a check a policy still
       uses, are recalled, not verified; the delete may simply succeed. Either way, creating first
       is safe.
   - **The testers' backend, if it is kept:** it is migrated **by hand** (HANDOVER §2: never
     `deploy-production`).
     - If the migration raises `direct payment cannot be removed: N direct job(s) still open`,
       nothing was changed. Go back to step 3 with the request ids it printed.
   - **Any backend migrated while requests are still open:** read the log for the NOTICE
     `request(s) not yet hired in a country that paid directly carry a goods cap`.
     - Each of those customers set a goods cap under direct terms. It is now an item float they
       **prepay** with the price and the 5% service charge. The float surcharge is 0 while the
       platform bears the fees (ADR-0040 §6).
     - The quote shows it, but tell them before they pay.

5. **Deploy the concierge** only after the migration on that backend (its prompts flag the cash
   payment that direct mode asked for), and only if the eval gate passed.

6. **Release the app and the website.** Promote the new build (RB-15), then raise
   `min_supported_app_version` to it (RB-13), but never above a version that is available in the
   stores. Then run `web-deploy` and publish the rewritten terms. See the known gap above: until the
   update screen exists, tell users to update.

7. **Afterwards:**
   - One supervised, real, low-value payment and payout in each country (HANDOVER §8 item 10).
   - On any backend that was migrated with float jobs in flight, find those left without a receipt
     (OD-72 (c)). Support asks each provider to file a first receipt from the job screen:

     ```sql
     SELECT r.id, r.country_code, r.status, p.float_minor, p.currency
     FROM public.requests r
     JOIN public.jobs j ON j.request_id = r.id
     JOIN public.payments p ON p.request_id = r.id AND p.kind = 'job' AND p.status = 'held'
     WHERE p.float_minor > 0 AND j.item_float_spent_minor IS NULL
       AND r.status IN ('completed_by_provider', 'confirmed');
     ```

   - Record the date, the counts from step 1 and anything that surprised you in `HANDOFF.md`, and
     fill in *Last rehearsed* above.

**Backout.** Before the migration runs on a backend, a country there can be put back to `direct` by
another approved change. Once it has run, it cannot: the CHECK refuses `direct`, and `confirm_hire`
and its kin are dropped. From then on, fix forward. A broken app release is stopped in the store
(RB-15 §7).

## Backout

Going back is cheap and should feel cheap. `live → beta` hides the country without stopping anyone
mid-job. `beta → disabled` stops new sign-ups; the Before User Created Hook refuses phone sign-ups
for a non-live/beta country immediately, while apps see it at their next bootstrap.

**In-flight jobs keep running.** Disabling a country must never strand a provider halfway through a
delivery with money held. If the country genuinely must stop dead, let the open jobs finish and
settle first, or you have converted a configuration change into RB-02 and RB-04 at once.

## Communication

- **Internal, before:** the date, who is watching, and what would make us roll back — agreed in
  advance, so the decision is not taken by whoever is most tired.
- **Providers, before customers.** A country that goes live with demand and no supply teaches
  customers it does not work, and they do not come back for the second launch.
- **Counsel:** confirm the sign-offs are current on the day, not from six weeks ago.
- **Regulator:** per-country registration is OD-15. If registration is a precondition rather than a
  notification, it belongs in section 1, not here.

## After

- Write down what the first week found, in `docs/research/country-packs/<CODE>.yaml`, with evidence
  tags. This is the moment the pack stops being `[A]`.
- Re-check the guardrails against real prices. The placeholders were always meant to be replaced by
  pilot data, and this is the pilot data.
- Update the Status table in `CLAUDE.md` and file a HANDOFF entry.

## Rehearsal record

| Date | Environment | What ran | Result |
|---|---|---|---|
| 2026-10-26 | **Staging** (`suskii-staging`) | One `DO` block that ends by raising its findings, so every write rolls back. A fake country `ZZ` inserted `disabled`, as a migration would; three temporary `super_admin`s (A proposes, B and C sign) with `aal2` and a TOTP `amr` entry; then: `live` straight away; cities and legal pages by insert; providers by proposal, first the development provider, then real ones; `beta`; `live`; back out to `beta` and `disabled` | Gaps at the start: all seven. `live` needs **2** signatures, `beta` and the backout **1** each. A reviewing their own change: `ERR_PERMISSION_DENIED`. The early `live` took B's signature, then C's hit `ERR_COUNTRY_PACK_INCOMPLETE`; the change stayed `pending` and the country `disabled`; C then rejected it. On the development provider the only gap left was `config.server.payment_providers.console_only`. A config proposal naming only `server` kept `client` (`accepted_id_types` still `["nin"]`): a proposal is a diff, as written. Then `ready`, `beta`, `live` (B again: refused as already signed; C with a TOTP ten minutes old: `ERR_REAUTH_REQUIRED`; C fresh: applied), and the backout to `disabled`. Version 7, six changes applied and one rejected, 58 audit rows. **Finding:** `countries.approved_by` was the proposer, A, on every step; fixed, and asserted in `36_admin_config_test` |
