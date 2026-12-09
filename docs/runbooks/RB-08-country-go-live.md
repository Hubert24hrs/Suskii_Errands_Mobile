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
| `config.server.payment_providers` | No way to take money. **Not asked of a direct-payment country** (`config.client.payment_mode = 'direct'`, ADR-0025), where customers pay providers themselves |
| `config.server.payout_providers` | No way to pay providers. Not asked of a direct-payment country either |
| `config.server.payment_providers.console_only` | **The pack routes only to the development provider.** A live country on the console provider would report a customer as paid when nobody paid. The Edge Function refuses it too; refusing it here means nobody has to find out that way |
| `config.client.payment_methods` | **The pack does not say how its customers pay** (ADR-0041, 2026-12-08). A country taking payments in the app names an ordered list from `card`, `bank_transfer`, `ussd`, `mobile_money`, plus `mobile_money_networks` when it offers mobile money, and `config.server.payment_options` in Flutterwave's words. Only methods the gateway collects there: Flutterwave's bank transfer is Nigeria, Ghana, Egypt and Kenya only. Not asked of a direct-payment country |
| `config.client.payment_methods.unknown` | A method no app knows how to show. `start_payment` would refuse it everywhere |

**Direct payment (ADR-0025, 2026-11-21).** `payment_mode` and `sign_in_methods` live under `config.client`, so the app reads them from bootstrap. Set them **in an earlier approved change than the one that proposes `live`**: the gap check reads the country as it is, not as the proposal would leave it. Nigeria already has both from migration `20261121120000_direct_payment_mode` (`direct`; `["email", "google"]`), so its go-live proposal only needs `status`.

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
| Police-clearance recency rule | Client + counsel | OD-09 |
| SOS partner contracted for the city | Client | Client action 12 — and RB-06's escalation is a phone call until it is |
| Trip-share link base set | Ops | `remote_config.trip_share_base_url` (global): the page a trusted contact opens. Until it is set, `create_trip_share` returns no URL and the app says sharing is unavailable. Needs the domain (I-2) |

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
2. **Legal pages.** `legal_documents` has no write path for a client or an admin, on purpose: a
   policy's version and URL are reviewed like code. Once counsel has approved and published the
   pages (action 16, OD-24), add a migration with the rows (`terms`, `privacy`, and for KYC
   `biometric_consent` and `criminal_record_consent`) for the country, `published_at` set.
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
- [ ] RB-01, RB-02, RB-06 and RB-14 rehearsed for this country's staff and hours.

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
| SOS | `ops:sos` | **Any SOS at all** — stop and review before growing |
| Moderation | `moderation_queue()` | Rules firing on ordinary requests, or not firing at all |

### 4. Go live

Same two-signature path, `beta → live`. Then, and only then, marketing.

## Rwanda (added 2026-12-01, ADR-0029)

Migration `20261201120000_rwanda_country_pack` leaves Rwanda `disabled` with an empty gap list:
RWF (exponent 0), the 30 districts, `payment_mode: direct`, `sign_in_methods: ["email", "google"]`,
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
grows payment and payout gaps. The gates in *The things the gap check cannot see* apply as they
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
| 2026-12-09 | **Staging** | Not a rehearsal: GH, KE, UG, ZA, CI taken `disabled → beta` for real, owner-approved. Owner's admin proposes, a second `super_admin` created for it (no sign-in method, disabled afterwards) signs, aal2 + TOTP `amr` in the claims | Five changes applied with one signature each; `approved_by` is the signer; `get_bootstrap` offers all seven countries; a simulated phone sign-up per country (rolled back) lands in the right country and currency. Staging has one real admin, so every four-eyes step there needs this second account until a second person is added |
