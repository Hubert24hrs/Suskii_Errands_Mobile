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
| `config.client.accepted_id_types` | Verification does not know what ID to accept. The form shows the kinds in this order. Nothing checks how a kind is spelt, and `config.client.id_type_details` beside it is not asked for: [*The ID form in a new country*](#the-id-form-in-a-new-country-added-2026-12-30-adr-0070) |
| `config.server.sms_providers` | No OTP route. **Asked only where phone sign-in is offered**: a country whose `config.client.sign_in_methods` leaves out `phone` (Nigeria at launch: email and Google, OD-31) does not need one |
| `config.server.payment_providers` | No way to take money. **Asked of every country since 2026-12-15** (ADR-0051): there is no direct-payment mode any more, so the waiver ADR-0025 gave a `payment_mode = 'direct'` country is gone. `20261215130000` also gave Nigeria and Rwanda `["flutterwave"]` where they named none |
| `config.server.payout_providers` | No way to pay providers. Asked of every country (ADR-0051) |
| `config.server.payment_providers.console_only` | **The pack routes only to the development provider.** A live country on the console provider would report a customer as paid when nobody paid. The Edge Function refuses it too; refusing it here means nobody has to find out that way |
| `config.client.payment_methods` | **The pack does not say how its customers pay** (ADR-0041, 2026-12-08). A country taking payments in the app names an ordered list from `card`, `bank_transfer`, `ussd`, `mobile_money`, plus `mobile_money_networks` when it offers mobile money, and `config.server.payment_options` in Flutterwave's words. Only methods the gateway collects there: Flutterwave's bank transfer is Nigeria, Ghana, Egypt and Kenya only. **The first one is already ticked when somebody comes to pay**, so put first the way from which the payment page can change to every other (ADR-0068, OD-106). Asked of every country (ADR-0051; it used to be waived for a direct-payment country) |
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
| Trip sharing: switched on after the release (OD-93) | Engineering | **The page a link opens is built** (`/en/trip` on the customer website). It reaches production with that website, at line g of the release's order below. Then three things, in this order. **First the privacy policy says who sees a shared trip** (sections 5 and 8): approved by the owner on 2026-12-23 (OD-93), and live with the public site at line b. Then `remote_config.trip_share_base_url` for all countries is set to `https://app.<zone>/en/trip#`. The `#` at its end keeps the secret part of a link out of every server's log, and without the address `create_trip_share` gives no link. An errand can take hours, so set `trip_share_ttl_minutes` to 240 with it; a link ends with its errand anyway. Then the `trip_share` switch on (`propose_config_change`, target `feature_flag`; one signature, and nothing checks the policy, the page or the address first, so people keep this order: audit 2026-12-20, db-5). Until then the switch stays off, and the app published with the release and the website hide *Share live trip*. An older app can still create a share row, because `create_trip_share` does not read the switch, but it gets no link |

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
`mobile_money_networks`, and `id_type_details` once the pack has it; `payment_mode` is absent or `in_app`.)
The gates in *The things the gap check cannot see* apply as they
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
5. Update Ask Suskii's knowledge ("Suskii is open in …", the countries' kinds of ID, payment methods and
   withdrawal limits) the same day, or it keeps saying Nigeria and Rwanda.
6. Watch (section 3), then **live** with two more signatures, after the country's registration (OD-70)
   and terms (OD-68) are where the owner wants them.

Do not propose `config.client` or `config.server` for these countries without restating every key
they hold: a proposal replaces the object whole. The gates in *The things the gap check cannot see*
apply as they are, plus each country's regulator (OD-70): Ghana's DPC, Kenya's ODPC, Uganda's PDPO,
South Africa's Information Regulator and PASA TPPP, Côte d'Ivoire's ARTCI (Law 2013-450). Scope
local staff with `propose_config_change('admin_user', …)` and the country in `country_scope`.

## The ID form in a new country (added 2026-12-30, ADR-0070)

A provider chooses a kind of ID, types its number and adds a photo of it. The kinds and their order are the
pack's, in `config.client.accepted_id_types`. Two things about writing them:

- **Spell a kind as the packs do**, above all `passport` and `drivers_licence`. The app and the website have
  words for `nin`, `bvn`, `voters_card`, `drivers_licence`, `passport`, `national_id`, `ghana_card`, `sa_id`,
  `resident_id` and `refugee_id`. **Any other kind they leave out**, unless the pack says at least its name and
  what its number is called, in `config.client.id_type_details`:

  ```json
  {"accepted_id_types": ["national_id", "passport", "alien_id", "refugee_id"],
   "id_type_details": {"alien_id": {"label": "Foreigner certificate (alien card)",
                                    "number_label": "Number on the card"}}}
  ```

  Each entry may also have `number_hint`, `keyboard` (`digits` or `text`), `photo` and `photo_hint` (what to
  photograph), all in English. Such words take the place of the app's own, also for a kind it knows. Leave
  `photo` out: today the server takes no kind without its photo. Apps before 1.7 ignore `id_type_details` and
  make words out of the key ("Alien ID").
- **A proposal replaces `client` whole**, so restate `id_type_details` with the other keys.

**Before each of these countries opens**, beside the gates above. Read on 30 December 2026; look again before
the day.

| Country | What holds there | What to do first |
|---|---|---|
| Ghana | Since 9 June 2026 a business may not ask for copies of a Ghana Card, photocopy or scan one, or keep a copy; the card is checked by a live biometric comparison with the agency's database, after joining its platform [V: [National Identification Authority, 16 July 2026](https://nia.gov.gh/government-makes-biometric-verification-mandatory-for-ghana-card-verification-under-new-l-i-2523/)] | `ghana_card` leaves the pack, or goes through the agency's platform without a photo in our form. Ask the agency whether a passport or a licence may stand in for it |
| Côte d'Ivoire | A national identification number may be processed only after a permit of the data authority ARTCI. The same article names telephone numbers, biometric data and sending data abroad [V: [Law 2013-450, Art. 7, a copy](https://www.afapdp.org/wp-content/uploads/2018/05/Cote-Ivoire-LOI-SUR-LA-PROTECTION-DES-DONNEES-A-CARACTERE-PERSONNEL.pdf)] | The permit, for ID numbers and telephone numbers too (OD-70) |
| Kenya | Foreign residents have a foreigner certificate and refugees a refugee ID, each with a number of its own [S] | Add `alien_id`, with its words as above, and `refugee_id` |
| Uganda | Foreign residents have had an Alien ID since 20 August 2026; refugees and diplomats need none [V: [Government of Uganda, 21 August 2026](https://govinfohub.go.ug/index.php/2026/08/21/nira-begins-issuing-identification-cards-to-legally-resident-foreign-nationals/)] | Add `alien_id`, with its words, and look at which card refugees carry |
| South Africa | The green ID book is made until 31 March 2027 and valid until 31 March 2028. Naturalised citizens and permanent residents can have the smart card since 4 December 2026 [V: [Department of Home Affairs, 4 December 2026](https://www.gov.za/news/media-statements/home-affairs-launches-next-phase-smart-id-card-rollout-naturalised-citizens)] | `sa_id` stands for both. Tell providers with a green book early in 2028 that they need the card |

Four questions go to counsel for each kind of ID in each country: may we ask for this card, may we keep a
photo of it, may we store its number, and may we recognise the same person by it.

**In Rwanda** the old ID cards give way to a new ID with a new number by June 2027 [S]: what that needs, and
from when, is R-39 in the [risk register](../research/risk-register.md).

## Cut-over from direct to in-app (added 2026-12-15, ADR-0051)

| | |
|---|---|
| Applies to | **Not to production.** The owner's launch answers (2026-12-15) put production on a **new project built from the migrations**, and its users start fresh. That project already contains `20261215130000`, so every country is in the app from the start and nothing needs draining. This procedure is for **the live testers' backend** (`suskii-prod`, `slfbtdwzoijgzqszfufp`), which build 35 talks to. There Nigeria and Rwanda stay direct, with real direct jobs, **until launch day**. It also applies to **any other backend** that still has a direct country or an open direct job when `20261215130000` reaches it, staging included |
| Last rehearsed | **Run for real on 24 December 2026**, lines e to h of *Phase B* between 17:00 and 18:44 UTC. The statements of lines e, f and h had been tried on staging the evening before, with their undo. What happened is in the *Rehearsal record* at the end. Phase A's 48 hours were not kept, by the owner's decision (OD-99): nothing was open there. *The older note:* Not yet rehearsed. No step below has run anywhere. Rehearse it on staging **before** `feat/remove-direct-payment` is merged, because merging to `main` deploys to staging (below). To rehearse: put a country back to `direct`, make one direct job per open status, and run Phase A and the migration |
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
app. No build before this change can file a float receipt. Until a build that compares the number with its
own version is in users' hands, step 6 below changes nothing on their phones. Plan for a store update, a push
or email to active users, and support. Do not assume the forced update works.

### Phase A: stop new direct hires and drain (start at least 48 hours ahead)

The drain takes up to `job_auto_confirm_hours` plus `chat_window_hours_after_confirm`. Both default
to 24 in the code (`coalesce(…, 24)` in `20260918120300_jobs` and `20260918120600_chat_and_realtime`),
so check `remote_config` for overrides. Jobs still `in_progress` take as long as their errands.
**With nothing open there is nothing to wait for:** if step 1 returns no row right after step 2 is in
force, line e can follow the same day. On 2026-12-23 at 03:01 UTC step 1 returned none.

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

**The order for 1.6.0** (2026-12-22; owner's decisions OD-82, OD-88, OD-89, OD-90). Each line starts
when the one above it is done, and **e to i happen on one day**. Until *Publish*, only the team uses
production, so anything before it can still be put right quietly. Everybody else is on the testers'
backend, *the old backend* below, until line h.

- **a. Production runs the release** and passes its smoke test (step 4, RB-14).
- **b. The public site and the staff console are deployed**, the console against production (step 6).
  Two things come first. The [words that change with this
  release](../HANDOVER.md#the-words-that-changed-with-160-approved-by-the-owner-2026-12-23), which the owner
  approved on 23 December (OD-91), are on the pages with that day's date. And there is one deployed console, which from here shows nothing of the people on 1.5.0, so
  somebody has a second console open that does, and has tried it
  ([Who watches the old backend](#who-watches-the-old-backend)).
  Open the privacy policy, the terms, the child safety page and the Meet guidelines on a phone, and
  read what they say about Meet. Then the build and the store forms go to Google for review (RB-15):
  Google reads the policy together with the forms, and managed publishing holds everything back until
  *Publish*. **The review account is on Meet's testers list before that** (RB-17 section 8): the forms
  describe Meet, and until line f nobody else finds it in the app.
  **State on 23 December:** the site went up at 13:14 UTC. Build 39, the store text, the forms and the
  reviewers' login went to Google at 17:13 and were approved by 17:29; they wait behind *Publish*. The
  deployed console still shows the old backend, and `web-customer` has not been built against production yet.
  **Done on 24 December**, after *Publish*: the console at 19:00 UTC, behind Cloudflare Access as before.
- **c. Somebody can pay providers in every open country** ([Rwanda below](#rwanda-on-the-day)):
  `payouts.by_hand` is on for the country, and the person who pays has opened *Payments* in the
  console (RB-04).
- **d. One real errand in each open country** on the build that will be published: paid, confirmed,
  paid out and recorded. One more is paid and refunded (HANDOVER §8). In Rwanda one is paid with MTN
  and one with Airtel. During each errand the two people call each other once in the app. Allow two
  days: a payout falls due 24 hours after the customer confirms (`settlement_hold_hours`). An errand's
  country is the customer's, not the pickup's, and no screen moves an account to a country its owner is
  not in, so for a test from another country both accounts are moved in the database and moved back
  afterwards: never with an errand open or an offer waiting, and with a row in `audit.log`.
  **State on 23 December:** Nigeria's was paid on build 39 by bank transfer and confirmed at 16:31 UTC,
  and its payout falls due 24 hours later. **Rwanda's was waived by the owner (OD-97)**: at 17:26 UTC the
  app opened Flutterwave's live mobile money page for RWF 1,575, nobody paid, and the errand was
  cancelled. So a card, a refund and every payment in Rwanda stay untried with real money: watch the
  first of each; asked again the same evening, the owner chose not to try a card and a refund first
  (OD-100). The provider worked on the website, so the call between two phones is still to be made.
  Items 2 to 5 of Meet's checklist and the test purchases were done that evening.
  **In the same days:**
  - **a few providers in each open country** sign up in the build that will be published, are approved
    in the console, choose their services and their area, and have been online once. Without them the
    first customer gets no offer: production starts empty. **Not done before this release (OD-102):** the
    owner publishes without providers and tells everybody at once. So look at the applications several
    times a day from the first day on, and tell each new provider to add their name and to allow
    notifications: the phone then rings for an errand within 30 km, also while the app is closed;
  - items 2 to 5 of [Meet's checklist](#opening-suskii-meet-to-everyone), which need no alarm;
  - the test purchases of the paid plans (RB-20, *Switching `meet.vip` on*), if the plans are to open
    on the same day as Meet (OD-87);
  - Phase A on the old backend. Start it at least 48 hours before release day, or line e has to wait
    for it, unless step 1 returns no row right after step 2.
- **e. The alarms watch production** (step 4, *Monitoring follows the users*), **and only when Phase A
  has run and step 1 returns no row**. They can watch one backend at a time, and from here only a
  person watches the old one, so nobody may be in the middle of an errand there. An SOS, a
  child-safety report or a payout that waits on production reaches a person only through them, so Meet
  does not open and nothing is published before this has finished. **Tried on 23 December** without
  changing anything: `infra-prod` points at production, and the plan adds 11 parts, changes 2 and
  replaces the 2 old checks. If the replacement of a check is refused, run *apply* again. **Done on 24
  December**, 17:07 UTC, in one run; at 17:24 all six checks had answers from production.
- **f. Meet opens to everyone:** items 1, 6 and 7 of [its
  checklist](#opening-suskii-meet-to-everyone). What items 2 to 5 found is put right by now. Then its
  paid plans, when their own list is complete. **Done on 24 December**, 17:12 and 17:13 UTC.
- **g. Publish the app, and move the customer website to production with it** (step 6). Run step 1 once
  more just before: it must still return no row. **Done on 24 December**: published 17:43 UTC, the website
  at 17:52.
- **h. The old backend asks for the update** (step 4), as soon as Google Play offers the new version to
  everybody and the customer website is on production. From then on its numbers are looked at once a
  day until it is deleted (OD-103; [*Who watches the old backend*](#who-watches-the-old-backend), item 4).
  **Done on 24 December**, 18:44 UTC. Google Play's page showed the new version in both countries half an
  hour after *Publish*. Read that page to its end (`</html>`): over a slow line it came cut off, and a
  cut-off page looks like one without a version.
  1.5.0 shows the words after about 45 seconds of its start screen: it asks ten more times first.
- **i. The people on 1.5.0 get no email** (OD-98). The old version itself asks them to update, for 30
  days (line h).

**If *Publish* slips** after line e, everybody is still on the old backend and no alarm watches it. The
same day, point the alarms back at it (the end of *Monitoring follows the users*, step 4). If line f was
done, close Meet first (`meet.v5` off): its alarm goes with them. If it takes more than a day, let
people hire there again too (*Backout of the cut-over*). Begin again with Phase A and line e.

Ask Suskii is not in the order. It goes on when the steps in RB-11 are done, before or after.

4. **The backends.**
   - **Production** (new project): `deploy-production` applies every migration, this one included,
     then the functions (RB-14). Nothing needs draining there.
   - **The testers' backend**, if it is retired at launch (OD-33; the owner's plan):
     - Do not migrate it.
     - Step 1 returns no row before the alarms leave it (line e), and again before *Publish* (line g).
     - **Do not pause it that day.** 1.5.0 talks to it, and an app whose backend is paused tells people
       to check their network. Make it ask for the update instead (line h), when Google Play offers the
       new version to everybody and the customer website is on production: the website calls the same
       function. On that project only, save what this returns:

       ```sql
       SELECT pg_get_functiondef(
         'public.get_bootstrap(character, public.device_platform)'::regprocedure);
       ```

       and then run this. 1.5.0 opens on "Please update the app to continue." from its next start. An
       app that is open already keeps the settings it started with and goes on until it is closed, so
       this alone does not stop a new errand there: Phase A does. Leave it in force. To undo it, run the
       text you saved.

       ```sql
       CREATE OR REPLACE FUNCTION public.get_bootstrap(
         p_country_code char(2) DEFAULT NULL, p_platform public.device_platform DEFAULT NULL)
       RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
       BEGIN
         RAISE EXCEPTION 'ERR_FORCE_UPDATE_REQUIRED' USING ERRCODE = 'P0001';
       END $$;
       ```

     - Keep it running like that for some weeks [A: how long is the owner's choice], then retire it as
       HANDOVER §2 and RB-15 §3.4 describe. The sandbox is not carried into production.
   - **Monitoring follows the users.** Until the new build is out, `infra-prod` keeps naming the
     testers' backend, so its health check and SOS alarm still cover the people on the public app.
     That backend answers 400 to the cost, security, money and queue alarms' scopes (`alarms.tf`), so set
     `SCOPED_ALARMS=false` on `infra-prod` before any prod apply until release day; the production
     relay needs a prod apply, and HANDOVER §8 item 5 records when the variable is set. Unset, it
     is `true` and the apply creates the four. On release day, when production has passed its smoke
     test, Phase A has run and step 1 returns no row (line e):
     - `python supabase/tools/set_health_key.py <production ref> infra-prod`;
     - set `SUPABASE_PROJECT_REF` on `infra-prod` to the production project and delete
       `SCOPED_ALARMS`;
     - run `infra-deploy` for `prod` with `plan` first: an `apply` run plans and applies without
       stopping. Read the plan in the run summary. The new host replaces the health and SOS checks,
       so expect each marked `+/-` (create replacement and then destroy), their two alert policies
       updated in place (`~`), and a check and a policy added for each of the cost, security, queue and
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
     - once an `apply` has finished cleanly, all six alarms watch production and none watches the
       testers' backend: whoever has its console open is all it has until it asks for the update
       (line h), the same day and not before *Publish*;
     - **if *Publish* slips**, go back the same way:
       `python supabase/tools/set_health_key.py slfbtdwzoijgzqszfufp infra-prod`, then on `infra-prod`
       set `SUPABASE_PROJECT_REF` to that project and `SCOPED_ALARMS` to `false`, then `infra-deploy`
       for `prod` with `plan` and with `apply`. This plan replaces the health and SOS checks as before
       and destroys the four checks of the cost, security, money and queue alarms with their policies, and
       nothing else;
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
   payment that direct mode asked for), and only if the eval gate passed. A new project has it
   deployed and switched off: RB-11, *Switching Ask Suskii on*.

6. **Release the websites and the app.**
   - **First the public site and the console** (line b).
     `python supabase/tools/set_app_backend.py <production ref> web-production`, then `web-deploy` for
     `web-marketing` and `web-admin`. Not `all`, and not `web-customer` before line g: it would be
     built against production too. The rewritten terms are published with the first. Check that
     `openIn` in `apps/web-marketing/src/lib/i18n/en.ts` names the countries that are open.
     The same day, run `web-deploy` for `web-customer` with *Deploy* switched off. It builds the site
     against production, reports its size and changes nothing: a fault found now has days to be
     mended, and on line g's day it would hold up the launch. Done on 23 December: 1,498 KiB
     compressed, where Cloudflare's free plan allows 3 MB.
   - **Then the app and the customer website together** (line g). Publish the new build (RB-15) and run
     `web-deploy` for `web-customer`: from here on people make their accounts on production. When
     Google Play offers the build to everybody, raise `min_supported_app_version` to it (RB-13), never
     above a version that is available in the stores. See the known gap above: until a build compares
     the number with its own version, tell users to update.
   - **No email to the people on 1.5.0** (OD-98, 2026-12-23). Their old version asks for the update, and
     the new one's sign-in page says, after a password has failed, that an old account does not work
     there. So support will be asked, and answers that **people create their account again**. The words
     that were approved for an email stay in `docs/store/notice-to-1-5-0-users.md`, in case the owner
     changes their mind. Nobody is told that the old accounts are deleted after 30 days, so say that when
     the deletion is asked for.

7. **Afterwards:**
   - Look at the queues every day from now on (RB-01, *The queues, every day*).
   - Some weeks later, in the next build and website: take out the sentences that begin "Used Suskii
     before this update?" (`authResetSentNote` and `errInvalidCredentials` in `app_en.arb`, and the same
     two in the website's `en.ts`). They are for the people of 1.5.0, and read wrongly once nobody comes
     from there any more.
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

### Who watches the old backend

From line b the deployed console shows production, while everybody on 1.5.0 and on the customer website
is still on the old backend until line h. An SOS can come in there at any hour. Until line e the SOS
alarm still watches it, so an alarm email in those days is about somebody the deployed console does not
show.

1. **Before line b, name one person, and another one for the nights.** Each has a staff account with a
   second factor on the old backend and gets the alarm's email. Their names do not go into this file,
   because the repository is public.
2. **Each runs a second console on their own computer**, from the commit that is deployed today and not
   from the release: the release asks the database for things the old backend does not have. The commit
   is on the page of the last green `web-deploy` run that has a job `site (web-admin)`.

   ```bash
   git worktree add ../console-old-backend <that commit>
   cd ../console-old-backend && npm ci
   export NEXT_PUBLIC_SUPABASE_URL=https://slfbtdwzoijgzqszfufp.supabase.co
   export NEXT_PUBLIC_SUPABASE_ANON_KEY=<the publishable key of that project>
   npm run dev -w apps/web-admin   # then open http://localhost:3200
   ```

3. **Line b waits until both have signed in there** and opened *SOS alerts*, *Support* and *Disputes*.
   Keep *SOS alerts* open while you watch, and from line e until line h do not leave it alone: no alarm
   sends an email any more. RB-06 is worked as always, except that this console has no *Show number*;
   the SQL below gives what the person left us.
4. **Answer everything that waits there before line h.** After it nobody can open 1.5.0 to read an
   answer. This counts it, reports included, which have no page in that console (SQL editor of the old
   backend):

   ```sql
   SELECT 'SOS alerts' AS waiting, count(*) FROM public.sos_incidents
   WHERE status IN ('open', 'acknowledged', 'dispatched')
   UNION ALL SELECT 'support tickets', count(*) FROM public.support_tickets
   WHERE status IN ('open', 'waiting_on_support')
   UNION ALL SELECT 'reports', count(*) FROM public.reports WHERE status IN ('open', 'reviewing')
   UNION ALL SELECT 'disputes', count(*) FROM public.disputes WHERE status IN ('open', 'under_review');
   ```

   After line h run it once a day for as long as the old backend exists (OD-103). It reads numbers and
   nobody's name, address or message. A number that is not zero is looked at by the owner. Keep the second
   console for that, and remove it with the old backend (`git worktree remove ../console-old-backend`).

**An SOS there when that console does not open.** In the SQL editor of the old backend, as the database
owner. Who needs help, how to reach them, and where they were when they asked:

```sql
SELECT s.id, s.status, s.created_at, u.phone, u.email, p.display_name, p.country_code,
       extensions.st_y(s.point::extensions.geometry) AS latitude,
       extensions.st_x(s.point::extensions.geometry) AS longitude,
       r.pickup_label, r.destination_label
FROM public.sos_incidents s
JOIN auth.users u ON u.id = s.raised_by
LEFT JOIN public.profiles p ON p.user_id = s.raised_by
LEFT JOIN public.requests r ON r.id = s.request_id
WHERE s.status IN ('open', 'acknowledged', 'dispatched')
ORDER BY s.created_at;
```

Before you call, say that you have it. That also stops the alarm:

```sql
UPDATE public.sos_incidents SET status = 'acknowledged', ops_ack_at = now()
WHERE id = '<alert id>' AND status = 'open';
```

Then RB-06, from the call on. When it is over:

```sql
UPDATE public.sos_incidents
SET status = 'resolved', resolved_at = now(), resolution_note = '<who did what, without names>'
WHERE id = '<alert id>' AND status IN ('open', 'acknowledged', 'dispatched');
```

### Rwanda on the day

Rwanda opens together with Nigeria if somebody can pay the providers there by hand (OD-90). **From
launch day that is the owner, from their own MTN Rwanda line** (OD-95, 2026-12-23), with the super admin's
access they already have. Two things are tried before the day:

- the line sends a small amount while it is in Nigeria. MTN Rwanda's pages do not say whether Mobile
  Money works abroad;
- the police headquarters in Kigali answer on their full number, because 112 is a number inside Rwanda
  and an SOS from there reaches staff in Nigeria. The site of the Rwanda National Police gives
  +250 788 311 155 [V: [police.gov.rw](https://www.police.gov.rw/), read 2026-12-23].

When somebody in Rwanda takes the payments over, that person first has:

- an ordinary Suskii account with the email they will use as staff, and never a provider account,
  because money must not reach the person who sends it;
- a finance officer's access for Rwanda only. Two super admins do that by proposal. With one, nobody
  can sign it, so the owner names the person and the insert of step 0 is run with
  `ARRAY['finance_officer']::public.admin_role[]` and `ARRAY['RW']::char(2)[]`;
- their email in the Cloudflare Access policy of the console (`infra/web/README.md`);
- an authenticator app, which the console asks for at the first sign-in.

**If that is not ready, Nigeria opens alone** and Rwanda follows with one switch and no new app. Try to
know it before line b: after that Google is reading store texts that name Rwanda, and changing them
means a second review.

1. **The switch**, on production, before *Publish*. The person who pays may have an account in Rwanda by
   now, and so may the two accounts of line d's real errand. Put their email addresses in the first line
   when you run it, and never in this file. It stops if anybody else has an account there, and while an
   errand, a payout, a withdrawal or a refund in Rwanda is still open: finish those first.

   ```sql
   DO $$
   DECLARE
     v_ours   text[] := ARRAY['<who pays>', '<the customer of line d>', '<the provider of line d>'];
     v_others bigint;
     v_open   bigint;
   BEGIN
     SELECT count(*) INTO v_others
     FROM public.profiles p JOIN auth.users u ON u.id = p.user_id
     WHERE p.country_code = 'RW'
       AND NOT EXISTS (SELECT 1 FROM unnest(v_ours) o WHERE lower(btrim(o)) = lower(u.email));
     IF v_others > 0 THEN
       RAISE EXCEPTION 'Rwanda stays open: % account(s) there that are not in the list', v_others;
     END IF;
     SELECT (SELECT count(*) FROM public.requests r WHERE r.country_code = 'RW' AND r.status NOT IN
               ('draft', 'settled', 'closed', 'cancelled', 'expired', 'refunded'))
          + (SELECT count(*) FROM public.payouts p WHERE p.currency = 'RWF'
               AND p.status IN ('requested', 'submitted', 'pending'))
          + (SELECT count(*) FROM public.withdrawals w WHERE w.currency = 'RWF'
               AND w.status IN ('requested', 'awaiting_approval', 'approved', 'processing'))
          + (SELECT count(*) FROM public.refunds f WHERE f.currency = 'RWF' AND f.status = 'pending')
     INTO v_open;
     IF v_open > 0 THEN
       RAISE EXCEPTION 'Rwanda stays open: % errand(s) or payment(s) there are not finished', v_open;
     END IF;
     UPDATE public.countries SET status = 'disabled' WHERE code = 'RW';
   END $$;
   ```

   If it names accounts that are not in the list, find out whose they are before you do anything else:
   somebody may be waiting for an errand there.
2. **Google Play.** Take Rwanda out of the release's countries. A phone in a country the server does not
   serve gets a Nigerian account (*Rwanda*, step 3 above).
3. **The texts that say Suskii is open in Rwanda:**

   | Text | Where | Who |
   |---|---|---|
   | The public site: the countries it is open in, and the page about Kigali | `openIn` and `kigali` in `apps/web-marketing/src/lib/i18n/en.ts`, `kigali` in `apps/web-marketing/src/lib/cities.ts` | Claude Code, then `web-deploy` for `web-marketing` |
   | The store's description, and what is new in build 39 | `full_description.txt` and `changelogs/39.txt` in `apps/mobile/fastlane/metadata/android/en-US/` | Claude Code; both go to Google for review again |
   | The terms, 4.4 and 4.6 | `apps/web-marketing/src/content/terms-of-service.ts` | **The owner approves the words first** |
   | The privacy policy, section 1 (who it is for) and section 7 (Meet) | `apps/web-marketing/src/content/privacy-policy.ts` | **The owner approves the words first** |
   | The Meet guidelines, their first sentence | `apps/web-marketing/src/content/meet-guidelines.ts` | **The owner approves the words first** |
   | Ask Suskii, only if it is on by then | `supabase/functions/concierge/knowledge.ts` | Claude Code, then a deploy of the functions |

   Sentences that only say what holds in Rwanda, such as its emergency numbers, can stay, and so can
   the child safety page (`child-safety.ts`).
4. **The notice** to the people on 1.5.0 has its own text for those in Rwanda (step 6). Their old app
   asks for an update that Google Play does not offer them yet, and only the notice tells them why.

To open Rwanda later: the status back to `'beta'`, Rwanda back among the release's countries, and the
texts back, with the owner's word for the legal ones.

### Opening Suskii Meet to everyone

The owner's decision (OD-82): Meet is open to every adult in the open countries from the first public
release, in one step. It opens when all of this is true **on production**, and not before. Items 2 to 5
are done in the days before, beside line d: only the team is on production then, and Meet is open to
testers alone. Items 1, 6 and 7 belong to release day.

1. **The alarms watch production** (line e). A child-safety report has to reach somebody within two
   hours, also at night.
2. **Google's check answers.** With Meet open to testers only (RB-17 section 8, steps 1 and 2), send
   one ordinary profile photo from a test account. Two minutes later it must say `clean` (RB-17 section
   2, *Is Google's check running?*). One photo is enough: a photo status goes through the same check,
   and to post one the account would need the blue tick first. Until the check answers, every photo
   waits for a person, and a new member cannot be found before somebody has looked.
   *2026-12-23, 18:23 UTC: `clean` after 17 seconds.*
3. **Staff can act on what comes in.** A second test account reports the first. Somebody else finds it
   in *Meet safety*, takes it, decides it and closes it. What waits under *Content waiting* can be
   allowed or removed there too. Nobody can handle their own report, and a child-safety one keeps the
   alarm on until it is dealt with, so finish it the same hour.
   *2026-12-23: a test meet-up of one test account was reported by another at 18:54 UTC, found in the
   console, taken and removed at 18:59, and could not be opened any more.*
4. **Meet-ups ask for the date of birth.** With Meet still open to testers only, a tester who has not
   given one yet joins somebody else's meet-up in the app, and a second one does it on the website. Both
   must be asked for their date of birth and then be let in. Once Meet is open the server refuses
   everybody who never gave one (`ERR_MEET_ELIGIBILITY_REQUIRED`), so an app or a website that does not
   ask shuts people out of meet-ups that work today. If either does not ask, do not open.
   *2026-12-23: the website asked before Host and before Join; the app asks at Meet's own door.*

   The customer website reaches production only at line g, so run the release's own copy of it on a
   computer, against production, and sign in there with an email address:

   ```bash
   git worktree add ../website-release <the commit that will be deployed>
   cd ../website-release && npm ci
   export NEXT_PUBLIC_SUPABASE_URL=https://<production ref>.supabase.co
   export NEXT_PUBLIC_SUPABASE_ANON_KEY=<production's publishable key>
   npm run dev -w apps/web-customer   # then open http://localhost:3100
   ```
5. **The opening checklist is ticked** (console, *Meet safety*, *Opening checklist*), each item by
   somebody who has just looked, with a note that says what they saw. The two public pages count only
   after line b.
6. **Nothing is missing.** This must return no row:

   ```sql
   SELECT 'checklist' AS what, s.item AS missing FROM private.meet_readiness_state() s
   WHERE 'm1' = ANY (s.gates) AND NOT s.done
   UNION ALL
   SELECT 'country not ready', c.code::text FROM public.countries c
   WHERE c.status IN ('beta', 'live') AND NOT private.meet_country_ready(c.code)
   UNION ALL
   SELECT 'switch with a country of its own', f.key || ' ' || f.country_code FROM public.feature_flags f
   WHERE f.key LIKE 'meet.%' AND f.country_code IS NOT NULL
   UNION ALL
   SELECT 'part still off', p FROM unnest(ARRAY['meet.discovery', 'meet.nearby', 'meet.chat',
     'meet.statuses', 'meet.games', 'meet.photo_verification']) p
   WHERE NOT EXISTS (SELECT 1 FROM public.feature_flags f
     WHERE f.key = p AND f.country_code IS NULL AND f.enabled AND f.rollout_pct = 100)
   UNION ALL
   SELECT 'setting the workers need', n FROM unnest(ARRAY['edge_functions_url', 'worker_api_key']) n
   WHERE NOT EXISTS (SELECT 1 FROM vault.secrets v WHERE v.name = n)
   UNION ALL
   SELECT 'job', 'meet-media-dispatch'
   WHERE NOT EXISTS (SELECT 1 FROM cron.job j WHERE j.jobname = 'meet-media-dispatch' AND j.active);
   ```

   A part that is still off was missed when the testers got in (RB-17 section 8, step 2). It belongs to
   every country at once, never to one.

7. **Open it to everybody.** Do not use the button in the console. `meet.v5` is on already, for the
   testers, so its button proposes to switch it off, and it never touches the payload that keeps
   everybody else out. What has to change is the row of `meet.v5` for all countries: `enabled` true,
   `rollout_pct` 100 and an empty `payload`. The six parts stay on for all countries.
   - **With one super admin** nobody can sign a proposal. The owner says yes in writing, and whoever has
     the Supabase dashboard runs this in production's SQL editor. It does everything or nothing, it
     stops and names what is missing, and running it twice does no harm. `audit.log` keeps each change:

     ```sql
     DO $$
     DECLARE
       v_parts   text[] := ARRAY['meet.discovery', 'meet.nearby', 'meet.chat', 'meet.statuses',
                                 'meet.games', 'meet.photo_verification'];
       v_missing text;
     BEGIN
       SELECT string_agg(m.what, ', ') INTO v_missing
       FROM (SELECT unnest(private.meet_readiness_missing('m1')) AS what
             UNION ALL
             SELECT 'country ' || c.code FROM public.countries c
             WHERE c.status IN ('beta', 'live') AND NOT private.meet_country_ready(c.code)) m;
       IF v_missing IS NOT NULL THEN
         RAISE EXCEPTION 'Meet stays closed. Missing: %', v_missing;
       END IF;
       UPDATE public.feature_flags SET enabled = true, rollout_pct = 100, payload = '{}'
       WHERE country_code IS NULL AND key = ANY (v_parts);
       -- Last, because this is the one that lets people in.
       UPDATE public.feature_flags SET enabled = true, rollout_pct = 100, payload = '{}'
       WHERE country_code IS NULL AND key = 'meet.v5';
       IF (SELECT count(*) FROM public.feature_flags
           WHERE country_code IS NULL AND enabled AND key = ANY (v_parts || 'meet.v5'::text)) <> 7 THEN
         RAISE EXCEPTION 'Meet stays closed. One of its seven switches has no row';
       END IF;
     END $$;
     ```

   - **With two super admins** one proposes it and the other one signs it in the console. Nobody signs
     their own. The console has no form for it, so the proposal is a call with the first one's staff
     session, like the other proposals in this file: `propose_config_change(<key>, 'feature_flag',
     'meet.v5', '{"enabled": true, "rollout_pct": 100, "payload": {}}', NULL, 'Meet opens to everyone
     (OD-82)')`.

   This must now return seven rows, each on, at 100 and with `{}`:

   ```sql
   SELECT key, enabled, rollout_pct, payload FROM public.feature_flags
   WHERE country_code IS NULL AND key LIKE 'meet.%' AND key NOT IN ('meet.vip', 'meet.tag_along')
   ORDER BY key;
   ```

   Then, on a phone in each open country, join with a new account that is not a tester, add a photo and
   see other people.

**Paid plans** open after that, when their own list is complete (RB-20, *Switching `meet.vip` on*).
**Tag along** (`meet.tag_along`) stays off here. It is opened separately, later.

**To close Meet again**, at any moment and for everybody: switch `meet.v5` off, with its button in the
console or, when there is nobody to sign, with this in the SQL editor:

```sql
UPDATE public.feature_flags SET enabled = false WHERE key = 'meet.v5' AND country_code IS NULL;
```

It is never refused, and nothing is deleted. Close it if nobody can look at reports for a night, or if
Google's check stops and the photos pile up faster than people can look. The button opens it again, to
everybody.

### Backout of the cut-over

Before the migration runs on a backend, a country there can be put back to `direct` by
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

**The people there keep the app.** Whoever has an account in a closed country still signs in, sees their
errands, their money and SOS, and reaches support; only a new errand is refused, with "Suskii is not live
in your country yet." (`20261222150500`; before it, neither app started for them at all.)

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
| 2026-12-24 | **For real**: the previous backend and production | *Phase B*, lines e to h (UTC): 17:00 hiring stopped on the previous backend; 17:07 the alarms; 17:12 Meet, 17:13 its paid plans; 17:29 the payout of the first errand fell due; 17:43 *Publish*; 17:52 the customer website; 18:15 *Share live trip*; 18:44 the previous backend asks for the update; 19:00 the staff console on production | Everything held, and each step was read back before the next one. Four things to know next time. **(1)** Production's health check was red from 16:20 because of one notice that nobody can send (RB-02); it was closed by hand, with the owner's OK, and #280 repairs the cause. **(2)** The payout was recorded before the money had been sent, because the page was read as if its buttons moved it (RB-04, #281). The provider was the owner's own test account. **(3)** #281 was merged while its browser tests were red, and the deployment of the staff console was started with it. The deployment was cancelled before anybody approved it, and #282 repairs the tests. Read the checks in one step and merge in the next. **(4)** The internet at the owner's place was slow for some minutes: a cut-off page, or a command without an answer, says nothing about the system behind it |
