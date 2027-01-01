# Handover

| | |
|---|---|
| Owner | Claude Code (backend and operations); the builder for the accounts |
| Date | 2026-10-26 |
| Status | **Pre-launch.** The testers' sandbox and staging run; nothing takes money; Google Play has a closed test under review |
| Read with | `docs/runbooks/README.md` (operations), `docs/OPEN-DECISIONS.md` (what the client must decide), `docs/plan/timeline.md` (client actions), `HANDOFF.md` (the build log) |

This is the document for whoever takes Suskii Errands over: the client, an operations team, or the
next engineer. It says what exists, where, who controls it today, how to run it, and what is still
missing. It holds **no secret values**: it names each secret and where it lives.

## 1. Who owns what, and the move to the client

**Every account today is in the builder's name**, not the client's: the builder chose personal
accounts to move fast before the client's entity existed. Suskii is owned by a client, so each of
these has to move before launch. The order matters: the domain and the Play organisation account
gate the rest.

| Service | Today | What moves, and how | Blocks |
|---|---|---|---|
| **Domain** `suskiierrand.com` | Cloudflare Registrar, the builder's account (bought 2026-10-24) | Cloudflare's inter-account move: both accounts confirm, DNSSEC off first. The source loses every setting (DNS records, Workers routes, Email Routing, Access), so recreate them in the target from `infra/web/` and §4. Possible once the domain is more than 10 days old, so **from 2026-11-03**; transfer-locked for 30 days after [V: Cloudflare Registrar docs] | Email, the websites, the admin console |
| **Google Play** | Personal developer account "Hubert.dev"; app `com.suskiierrands.app` | **OD-29**: before any build takes payments, the client needs CAC registration, a D-U-N-S number and a Play **organisation** account; then the app is transferred to it and the builder is invited. Play rejected a financial-features declaration on the personal account on 2026-10-25 for exactly this reason. **Under way**: transfer of `com.suskiierrands.app` to the organisation account **Faberon Group Technologies Limited** (4666222165226650947) requested and accepted 2026-12-02, **completed 2026-12-04**: the app now lives in the organisation account. Still to do there: invite the builder and grant the CI service account (`PLAY_SERVICE_ACCOUNT_JSON`) access, or releases cannot upload. Trader status declared (account and app level) | Payments in the app |
| **Apple** | No account | The client enrols as an organisation (same D-U-N-S); iOS push, App Attest and TestFlight wait for it | iOS |
| **GitHub** `Hubert24hrs/Suskii_Errands_Mobile` | The builder's personal account, public repo | Transfer the repository to the client's organisation. Repository secrets stay with the repository [V: GitHub docs]; **whether environment secrets do is not documented** [VERIFY on a throwaway repo first], so plan to re-enter them (§5) | CI/CD |
| **Google Cloud** | Projects `suskii-ops`, `suskii-dev`, `suskii-staging`, `suskii-prod` under the builder's Google account, **no organisation**; billing account "Suskii Errands" on the builder's card (its id: the Cloud console's Billing page, and `BILLING_ACCOUNT_ID` on each `infra-<env>` environment, `infra/terraform/README.md`) | Add the client as Owner on all four projects, link them to a client billing account, then remove the builder. Better: the client creates a Cloud Identity organisation and the projects move into it. Firebase (push) lives in `suskii-prod` and moves with it | Everything server-side outside Supabase |
| **Supabase** | Organisation "Suskii Errands" (**Free**) in the builder's account: `suskii-dev` (paused), `suskii-staging`, `suskii-prod` (the testers' sandbox) | Invite the client as Owner, transfer ownership, and put the plan on the client's card (Pro for production) | The database |
| **Cloudflare** | The builder's account: the zone, three Workers sites, the admin console's Access policy (the owner's email only), Email Routing for `privacy@` and `support@` | Moves with the domain (above) | |
| **Resend** (email) | The builder's existing Resend account; the domain is verified there | The client opens their own account, verifies the domain again (new DKIM records), and the sandbox's SMTP setting gets the new key. **Free plan by the owner's decision (OD-88): 100 emails a day, staging included**; above that sign-up emails are refused until midnight UTC. The owner changes it to Pro on Resend's billing page on 24 December, before *Publish* (OD-104); no deploy needed | Sign-in emails |
| **LiveKit Cloud** (calls) | Created by the owner for go-live item 6 (free Build plan) | The client opens their own project, creates a key, and runs `infra/tools/set_livekit_credentials.py` | In-app calls |
| **Termii** (SMS) | Signed up 2026-10-26 under the workspace name "Tech Tribe Institute", **paused** by the owner; wallet empty | The sender ID "Suskii" needs the client's CAC certificate, business licence and network letters, 2–4 weeks [S: Termii]. Open it in the client's name | Phone sign-in |
| **Android signing** | Upload key at `C:\Users\HP\suskii-signing\upload.jks` on the builder's machine; the password is the builder's. Play App Signing holds the real app key | Hand the keystore and password over through a password manager, never in chat or email. If it is lost, Play can reset the upload key | Every Android release |

**Expiring credentials**: put these in a calendar.

| What | Expires | Rotates through |
|---|---|---|
| Supabase access token `github-deploy-staging` | ~2027-01-23 | RB-10 |
| Supabase access token `github-deploy-dev` | ~2027-01-10 | RB-10 |
| Cloudflare API token (`web-production`) | 2027-01-23 | RB-10 |
| The fixed-code review sign-in for Google's reviewers (sandbox Auth → Phone) | 2027-10-25 | RB-15 |

## 2. Environments

| Environment | Where | What it is for | Deploys |
|---|---|---|---|
| dev | Supabase `suskii-dev`, GCP `suskii-dev` | Development. **Paused** (Free allows two active projects) | Off (`DEPLOY_DEV_ENABLED` unset) |
| staging | Supabase `suskii-staging` (`lglvoguvycdrwwxqynul`), GCP `suskii-staging` | Rehearsals and pre-release checks. Every country `disabled` | **Automatic** from `main` through `pipeline-main` |
| sandbox | Supabase `suskii-prod` (`slfbtdwzoijgzqszfufp`), GCP `suskii-prod` | **The testers' sandbox**: the closed-test app talks to it. It holds the dev seed and was migrated by hand | By hand, with a script the owner runs; **never** `deploy-production` |
| production | Not created | Launch | `deploy-production` (RB-14) |

**The sandbox must be recreated before launch** (RB-15 §3.4): it was seeded with development data
and its field-encryption key was generated in place. Production is a new project built from the
migrations alone, with the five countries `disabled` until RB-08 takes one live.

## 3. How it fits together

One page each, in `docs/plan/`: `architecture-c4.md` (the containers), `data-flow.md` (where
personal data goes), `money-flows.md` (every posting), `rls-policy-matrix.md` (who reads what),
`state-machines/`. The short version:

- **Supabase** is the system of record: Postgres with RLS on every table, database functions
  that are the only write path (the client-callable ones are catalogued in `contracts/v1/rpc-catalog`), eight Edge Functions, Storage, Auth and Realtime.
  `supabase/README.md` has its rules.
- **pg_cron** runs the schedule: notifications every minute, SOS escalation every minute, the
  nightly ledger reconciliation, partition upkeep, KYC expiry, the reputation sweep and more.
  `select jobname, schedule from cron.job` lists them.
- **Google Cloud** runs what Supabase cannot: the backup jobs (Cloud Run Jobs), the AI service
  when it exists, Secret Manager, monitoring and budgets. All of it is Terraform in `infra/terraform`.
- **Cloudflare** serves the three websites (marketing at the apex, the customer web app at `app.`,
  the admin console at `admin.` behind Access) and routes email to people.
- **Clients**: the Flutter app (`apps/mobile`), the three Next.js sites (`apps/web-*`). Kimi Code
  built them; `AGENTS.md` and `README.md` cover building them.

## 4. Running it

| Task | How | Runbook |
|---|---|---|
| Ship backend changes | Merge to `main`: `pipeline-main` checks, then deploys staging, and refuses to finish unless `/health` passes on the new release | RB-14 |
| Roll back functions | `rollback-functions` workflow, to a named SHA | RB-14 |
| Ship the Android app | `mobile-release` workflow (approve the `prod` environment), then promote in Play | RB-15 |
| Ship a website | `web-deploy` workflow with `app=` the site (approve `web-production`) | `infra/web/README.md` |
| Change infrastructure | `infra-deploy` workflow, `plan` then `apply` (approve `infra-<env>`) | RB-14 |
| Turn a feature off | Upsert the flag (RB-13). From 1.6.0 on, the app and the website follow `promos`, `referrals`, `trip_share`, `concierge.text` and Meet's switches; RB-13 says what each of the others does | RB-13 |
| Anything on fire | RB-01 first, always | RB-01 |

All eighteen runbooks are written, RB-01 to RB-17 and RB-20. Staging rehearsals so far: RB-03, RB-05
(queue half), RB-06 (before it was rewritten on 2026-12-20), RB-08 (database half), RB-11 (Ask
Suskii's test cases), RB-13, RB-14 and RB-16 (the escrow). **Not rehearsed**: RB-01 and RB-07
(tabletops; they need people), RB-02 and RB-04, RB-09 on staging (waits on the backup secrets), RB-10
(secret writes the owner runs), RB-12 (blocked; it says why), RB-17 and RB-20 (before Meet and its
plans open to everyone).

## 5. Secrets: names and places, never values

| Where | Names | Set by |
|---|---|---|
| GCP Secret Manager, per project (created **empty** by Terraform) | `supabase-db-password`, `supabase-service-role-key`, `supabase-db-backup-url`, `supabase-storage-sync-key`, `send-sms-hook-secrets`, `suskii-field-kek-v1`, `google-play-integrity-service-account`, `sentry-dsn-edge-functions`, `sentry-dsn-ai-service`, `fcm-service-account`, `vertex-service-account` (Ask Suskii), `livekit-credentials` (calls) | The owner, with the helper scripts in `supabase/tools/` and `infra/tools/`, which store a value without showing it |
| GitHub environment `prod` (mobile releases) | `ANDROID_UPLOAD_KEYSTORE_BASE64`, `ANDROID_UPLOAD_KEYSTORE_PASSWORD`, `ANDROID_UPLOAD_KEY_ALIAS`, `ANDROID_UPLOAD_KEY_PASSWORD`, `GOOGLE_MAPS_API_KEY`, `PLAY_SERVICE_ACCOUNT_JSON`, `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `FIREBASE_ANDROID_API_KEY`, `REVENUECAT_ANDROID_KEY` (the production RevenueCat project's Play key; a release build refuses a `test_` key) | The owner; `set_app_backend.py <ref> prod` for the two Supabase values |
| GitHub environments `dev`, `staging`, `production` | `SUPABASE_ACCESS_TOKEN`, `SUPABASE_DB_PASSWORD`, `HEALTH_CHECK_API_KEY` | The owner; `set_health_key.py` for the last. `production`'s access token is scoped to the production project and expires after 90 days (RB-10) |
| GitHub environments `infra-*` | `HEALTH_CHECK_API_KEY` (the uptime checks wait for it); `ALERT_EMAILS` and `BILLING_ACCOUNT_ID`, which `infra-deploy` reads as secrets before variables. Since 2026-12-20 all three environments hold both as **secrets** and the variables are deleted, so no run prints them (§6) | `set_health_key.py <ref> infra-<env>`; the owner for the other two |
| GitHub environment `web-production` | `CLOUDFLARE_API_TOKEN`, `NEXT_PUBLIC_SUPABASE_ANON_KEY` | The owner |
| Supabase Vault, per project | `edge_functions_url`, `worker_api_key` (pg_cron calls the workers with them); the field-encryption key | `set_worker_key.py <ref>`; the KEK by migration, escrowed with `escrow_kek.py` |
| Supabase secret API keys, per project | `monitoring` (uptime checks), `worker` (pg_cron to the workers), `backup` (the Storage mirror) | Created in the dashboard |

The rules (CLAUDE.md, ADR-0007): no service-role key in any client or the repository, secrets
only in Secret Manager, Vault or GitHub secrets, and rotation through RB-10.

## 6. Alerts and money

**Alerts go to `ALERT_EMAILS`**, today the builder's Gmail. Change it to the client's on-call address
as the `infra-*` environment secret of that name, which `infra-deploy` reads before a variable of
that name, and delete any such variable (`infra/terraform/README.md`); then `infra-deploy` apply.

| Alert | Fires when | Then |
|---|---|---|
| *health check failing* | `/health` returns 503 from multiple regions: the database, the outbox, the audit chain, partitions, backups, the ledger reconciliation, notifications or scheduled jobs | RB-01, and the body says which |
| *SOS or child-safety report waiting* (CRITICAL; *SOS unacknowledged* until the next `infra-deploy`) | An SOS was escalated after three minutes and nobody has acknowledged it, or nobody has taken a report about a child (RB-17, section 3) | RB-06, now. It is an email, not a pager: a live country needs the console staffed |
| Budgets | 50, 80 and 100% of $20 (dev), $20 (staging), $50 (prod) a month | Look; budgets are alerts, not caps |

**What it costs today**: GCP within the budgets above, Supabase Free, Cloudflare Free, Resend's free
tier, Play's one-off $25 already paid. Cloud Monitoring bills alerting at about **$0.10 a condition a
month** from 2026-05-01 [S: Google's alerting cost guide]; there are two conditions per environment.

**What launch adds**, from `docs/research/cost-model.md` and the vendors' pages at the time of writing:

| Item | Cost | Why |
|---|---|---|
| Supabase Pro for production | $25 a month and up, plus compute | Free compute is not production: the 2026-10-26 load test fits launch traffic with little room to spare |
| Point-in-time recovery | **$100 a month for 7 days** (14 days $200, 28 days $400) on a Pro project [V: Supabase pricing] | RB-09's recovery point; daily logical backups alone lose up to a day. **Owner's decision, 2026-10-26: a launch requirement on the production project, not the sandbox** |
| Apple Developer Program | $99 a year | iOS |
| Play organisation account | $25 once | OD-29 |
| SMS | Per message, prepaid (Termii) | Phone sign-in |

## 7. What is not done

| Gap | Waiting on | Where it is written |
|---|---|---|
| Live payments and payouts through Flutterwave | §8: live keys, the production relay and its whitelisted IP, OD-12 | §8, RB-04 |
| Identity verification vendor | A contract (client action 7) | RB-05 |
| SOS partner | Client action 12 | RB-06 |
| Phone sign-in by SMS | Termii resumed with a CAC-backed sender ID | §1 |
| Voice concierge; a ringing screen and VoIP push for calls | LiveKit Agents worker; the device lab (S-03) | HANDOFF parts 20 and 21 |
| The apps reading feature flags and forcing updates | Kimi (HANDOFF part 19, X.1 and X.2) | RB-13 |
| Independent penetration test | A vendor, booked about six weeks ahead | Timeline row 20 |
| Target-scale load test | The production-sized project, before launch (owner's decision, 2026-10-26) | `tests/load/README.md` |
| Counsel's sign-off: terms, restricted items, funds holding | Counsel (OD-12, OD-24) | `docs/OPEN-DECISIONS.md` |

The open decisions themselves live in `docs/OPEN-DECISIONS.md`, with the default the build uses
until each is answered. Read that file before changing anything about money, verification or a
country.

## 8. Before production: in-app payments (as of 2026-12-15)

Everything built for in-app payments is merged into `main` and runs on **staging**. On 2026-12-09
the owner asked when it goes to production. It does not yet, because of the items below. Work through them in
order; nothing on this list may be skipped by deploying anyway.

**2026-12-21:** items 2, 4, 5 and 8 are done, and item 6 is half done (OD-12 answered, OD-18
open). Item 9 has begun: Nigeria and Rwanda are `beta` on production with Flutterwave as their
payment and payout route (the owner's approval). Production sends sign-up email through
Resend and has one super admin with two-step login; RB-08 step 0 wants a second person. Left
before release day: the restore drill (3), the Play declarations (7), the second staff
person, version 2 of the terms and privacy policy (OD-80, published with the production
deploy) and the launch build with OD-79's phone number at sign-up (build 38). Then the rest of
item 9, and item 10.

**2026-12-21, afternoon:** the production redeploy (`c636375d`, with OD-79 and version 2 of the terms and
privacy policy) is done and checked, and build 38 is in internal testing, built against production. Item 9
is down to the owner promoting 38 and the release-day repoints. The marketing site carries the version 2
pages. Its `web-deploy` failed the HTTPS check because Cloudflare's *Always Use HTTPS* was off
(`infra/web/README.md` step 4); the owner had it switched on the same afternoon, with the minimum TLS
version at 1.2, so the release-day `web-deploy` will not fail that way.
Since build 38 talks to production, item 10's small real payment can run from internal testing before the
promotion; its payout follows 24 hours after the customer confirms the job.

**2026-12-22:** the customer website's sign-in and sign-up page carries the app's line, *By continuing you
agree to the Terms of Service and the Privacy Policy*, with links to both pages (OD-80). It reaches people
with release day's `web-deploy` (item 9).

**2026-12-15: direct (cash) payment is removed** (owner; ADR-0051, migration
`20261215130000_remove_direct_payment`, on branch `feat/remove-direct-payment` for `main`). Errands
are paid only in the app, and no country may run direct. That turns this list from "before in-app
payments are switched on" into **"before the next production release"**: the next errands release
cannot go out on direct terms. No environment has the migration yet.

- **Merging the branch deploys it to staging.** `pipeline-main` pushes the migration, then the
  functions, the concierge included. Before merging, run RB-08's step-1 query on staging, and
  rehearse the cut-over there first.
- **Production is a new project built from the migrations** (owner, 2026-12-15), so it starts in
  the app with nothing to drain.
- **The live testers' backend (`slfbtdwzoijgzqszfufp`) keeps Nigeria and Rwanda direct until launch
  day**, with real direct jobs. RB-08 *Cut-over from direct to in-app* (not yet rehearsed) drains
  it: stop new direct hires and let the open jobs finish, at least 48 hours ahead. It is then
  retired, or migrated by hand. The migration refuses while a direct job is open.
- **The release order runs both ways.** The new app and website need the migration to upload
  goods receipts, and the migration stops every older build from finishing a goods errand. So on
  release day the production backend, the app build, the website and the concierge go out
  together (item 9).

**Where staging stands.** Nigeria and Rwanda are `in_app`, with `payment_providers` and
`payout_providers` both `["flutterwave"]` in Flutterwave **test mode**. Staging does not have
`20261215130000` yet. **Superseded 2026-12-14/15: payouts are proven on staging** (RB-04)
[S: observed on staging]. Flutterwave enabled whitelisting, `35.246.102.218` is whitelisted, and
transfers are set to "Enable Transfers via API only". The first Flutterwave payout succeeded on
2026-12-14. On 2026-12-15 the stuck backlog was failed and re-made to resolvable accounts, all of
which went to `succeeded`, along with a ₦1,000 withdrawal and an end-to-end order (₦5,775 held,
₦4,950 paid out). Those were Nigerian; RB-04 does not record the Rwandan RWF 4,500 payout
(`4d446898…`) being paid, so check it before Rwanda's first live payout. The rest of this paragraph
is the 2026-12-09 state. Proven end to end: Nigeria
on 2026-12-08 (checkout, held, job, confirm, 10% commission, withdrawal). Rwanda on 2026-12-09, 15 of 16
checks: RWF 5,250 held and RWF 4,500 earned, but **the payout was refused** with
`gateway_ip_not_allowed`. Flutterwave refuses transfers from IP addresses that are not whitelisted,
test mode included, and Edge Functions have no fixed address (ADR-0039). The relay that fixes this
(ADR-0039 option 1, accepted 2026-12-09) is **live on staging**, with outbound IP **35.246.102.218**,
its secrets set and the payment functions redeployed. Staging withdrawals keep failing until the owner
whitelists that IP on the Flutterwave dashboard.

| # | Item | Who | Status |
|---|---|---|---|
| 1 | Prove payouts on staging: the relay live, the IP whitelisted, the stuck RWF 4,500 payout (`4d446898…`) paid, and a Nigerian withdrawal paid | Claude Code; the owner whitelists the IP | **Done 2026-12-14/15** for Nigeria (RB-04; see *Where staging stands*). Left: confirm the Rwandan payout `4d446898…` settled. Was: **Blocked on Flutterwave**: the relay is live, but on 2026-12-09 the dashboard's Settings → Whitelist IP page answered "Not approved to use this feature" for SUSKII.COM LTD (test mode; the Home page still asks for profile details to fully verify the account). The owner asks Flutterwave support to enable whitelisting and add 35.246.102.218 |
| 2 | **Create the production Supabase project from the migrations alone.** The public app still talks to the sandbox `slfbtdwzoijgzqszfufp`, which holds dev seed data and has a field-encryption key generated in place (§2, RB-15 §3.4) | Owner pays and creates; Claude Code migrates | **Done 2026-12-20/21.** `deploy-production` built it from the migrations on 2026-12-20 and redeployed `main` at `5f49633f` on 2026-12-21 (run 50692097115: 192 migrations, all sixteen Edge Functions). The field-encryption key is escrowed (RB-16) and `check_production_reference.sql` passes. It holds no accounts, no staff and no jobs, and every country is `disabled`. GitHub's `prod` environment (the app) has built against it since 2026-12-20; `infra-prod` and `web-production` still name the testers' backend on purpose until release day (RB-08 Phase B) |
| 3 | Paid Supabase plan and **daily backups** on that project; rehearse RB-09 restore once | Owner pays; Claude Code rehearses | **Pro paid 2026-12-20** in Faberon's organisation and the production project created; daily backups are automatic on Pro (ADR-0061). The restore is not rehearsed yet (RB-09) |
| 4 | **Flutterwave live mode**: the business approved for live, live keys loaded by the owner, and the live webhook secret. **Never switched without the owner's explicit go-ahead** | Owner; **Claude Code builds the live-key path** | **Done 2026-12-21, on the owner's go-ahead.** The owner ran `set_flutterwave_live_keys.py` against production: Flutterwave accepted the key, and `FLW_SECRET_KEY`, `FLW_SECRET_HASH` and `FLW_ALLOW_LIVE` are set (checked by name; `FLW_ALLOW_TEST_IN_PRODUCTION` is absent). The live webhook URL and secret hash are saved in the live dashboard's settings, and the dashboard shows the business with no notice asking for verification. A live key that was shown on screen during setup was never loaded: the owner generated new live keys first, which retires the old ones. **Live settings read and corrected 2026-12-22** (each change approved by the owner, read again after a reload): transfers were *Disable all transfers*, now **via API only** (07:20Z); preferred payment methods were on, now **off** (07:17Z, so the checkout shows every enabled method); earnings were *Settle to my bank account*, now **to my payout balance** (07:31Z: one balance per currency, and transfers are taken from it); **partial refunds allowed** (the owner accepted Flutterwave's agreement); every fee is charged to the business, as ADR-0034 wants; collections via API and Checkout; no payout rules. Flutterwave shows the account as activated and every onboarding step as approved. **Still open**: adding money by bank transfer answers *Not approved to use this feature*, and the Balances and Transfers pages *Compliance approval required to use this feature*. Support was asked by chat at 08:12Z whether transfers by API work in naira and Rwandan francs; the answer comes by email. Until then provider payouts on production are unproven, and the balance is ₦0 |
| 5 | The production relay: `services-flw-relay` for `prod` (its publish job runs in the GitHub environment `production` and is approved there, since 2026-12-20), `FLW_RELAY_IMAGE` on `infra-prod`, `infra-deploy` prod apply, the secret in Secret Manager and on the production functions, and the production IP **whitelisted on the live dashboard** (RB-04) | Claude Code; the owner approves the apply and whitelists | **Done 2026-12-21**, each step approved by the owner: `services-flw-relay` published the image from `main` (run 50723789281) and its digest is `FLW_RELAY_IMAGE` on `infra-prod`; `infra-deploy` plan (run 50730035465: 12 to add, 3 to change, nothing destroyed, and no alarms because `SCOPED_ALARMS=false`) and apply (run 50730604684). `flw-relay-secret` has its first version, and `FLW_RELAY_URL` and `FLW_RELAY_SECRET` are set on production's functions; a call without the secret is refused (401). The egress IP **35.234.128.192** is whitelisted on Flutterwave's live dashboard. No production country lists a payout provider yet: that is item 9 (RB-04) |
| 6 | **Counsel signs off holding customers' money** (OD-12: gateway merchant balance with payment-collection-agent terms) for Nigeria and Rwanda; tax treatment of payouts (OD-18) | Owner and counsel | **OD-12 answered 2026-12-21** (owner: counsel approved; `docs/OPEN-DECISIONS.md`). **OD-18 open**: no referral reward is paid (the rate is 0), so it holds nothing back until one is |
| 7 | Play: the Faberon organisation account invites the owner and the CI service account (`PLAY_SERVICE_ACCOUNT_JSON`). The financial-features declaration (today "none") is changed for in-app payments and the IARC questionnaire retaken, **before the in-app build ships** (RB-15 §3.4, `docs/store/`) | Owner | **Done: published 2026-12-24, 17:43 UTC** (version 1.6.0, build 39, Nigeria and Rwanda). *How it got there:* **Saved 2026-12-21, not sent yet.** The owner and the CI service account work in the Faberon account (builds 36 to 38 came from CI). With the owner's approval: Financial features (*Mobile payments and digital wallets*), the IARC retake (cash rewards No while no cash reward is paid; digital purchases Yes), Data safety, the full description, and build 38 promoted to production for Nigeria and Rwanda at 100%. Managed publishing is on, so all of it waits in Publishing overview. Left: the owner puts an email review account on production into *Sign-in details*; then everything is sent for review together, and published only when item 10 has passed **and** RB-08 Phase B's same-day steps are ready (the users' notice, `web-production` and `infra-prod` repointed, `web-deploy` of all three sites, and the testers' backend checked for open errands and, once the update is out, made to ask for it instead of being paused, with the owner's OK). Publishing moves every 1.5.0 user onto production the day it happens |
| 8 | Meet subscriptions as real Play products (Premium, Gold, VIP). RevenueCat's Test Store works in debug builds only (RB-20) | Owner in Play Console; Claude Code wires the IDs | **Done 2026-12-20**: Premium, Gold and VIP and the three boosts are active in Play at the owner's prices, and RevenueCat's production project maps them (entitlements `premium`, `gold`, `vip`; offerings `premium`, `gold`, `vip`, `boosts`) with its webhook on production's `revenuecat-webhook` (`HANDOFF.md` 2026-12-20, *go-live*). Nothing has been bought with real money on production |
| 9 | Release in order, each step approved on GitHub: `deploy-production` (migrations, then functions), country packs `in_app` with Flutterwave (the owner runs the SQL), `mobile-release` to internal, then the owner promotes it, then `web-deploy`. **Together with RB-08 *Cut-over from direct to in-app***: Phase A drains the testers' backend at least 48 hours ahead (a hiring pause there). Phase B is release day: production built from the migrations, the concierge after its eval gate, the app, `min_supported_app_version`, the website, then the testers' backend retired. Neither app has a forced-update screen yet (RB-13), so build 35's users must be told to update. The rewritten terms (OD-34) are published with it | Claude Code; the owner approves | **Done 2026-12-24.** The staff console moved to production last, at 19:00 UTC. RB-08's rehearsal record has the times. *How it got there:* **Under way 2026-12-21**: production deployed (`c636375d`), Nigeria and Rwanda `beta` with Flutterwave, build 38 in internal testing, the version 2 legal pages on the website. Left: build 38's production release goes out with item 7 (saved 2026-12-21; the gate is in item 7), `infra-prod` and `web-production` repointed, `web-deploy` of all three sites |
| 10 | One supervised real low-value payment and payout in each country before anything is announced | Owner and Claude Code | **Nigeria: the payment 2026-12-23, by bank transfer, ₦1,575; the job settled 2026-12-24.** The provider's ₦1,350 was sent by hand and arrived (the owner, 2026-12-25). Rwanda, a card and a refund were left untried by the owner's choice (OD-97, OD-100). *Before that:* Can start now: build 38 in internal testing talks to production. The provider must be a second account, verified by the staff account (nobody reviews their own KYC). The payout can be asked for 24 hours after the customer confirms the job (`settlement_hold_hours`), at least ₦1,000 or RWF 1,000 (`min_withdrawal_minor`), and needs no approver below ₦500,000 or RWF 500,000. Run it while Google reviews item 7. It is half of item 7's Publish gate (2026-12-21). **It runs on build 39, not 38** (2026-12-22). Flutterwave releases a customer's money to the payout balance on the next business day, and weekends and public holidays do not count [V: [settlement schedule](https://flutterwave.com/ng/support/payments/settlement-schedule), read 2026-12-22], so the first payout needs either money already in the balance or a wait over the holiday. The phone must be signed in with a customer account that is not staff |
| 11 | After the cut-over: find float jobs left with no receipt (OD-72, query in RB-08). Later, the contract migration that drops `jobs.direct_payment`, `goods_spent_minor`, `goods_receipt_path` and `goods_recorded_at`, once `min_supported_app_version` has passed every build that selects them (ADR-0051 D1) | Claude Code | After 9 |

**Still untested and not blocking money:** the Meet Verify selfie (needs a real face), paid boosts
(no store products yet), and Ghana, Kenya, Uganda and South Africa, which stay `disabled` until each
goes through RB-08.

### The words that changed with 1.6.0 (approved by the owner, 2026-12-23)

This release changes how a few things work, and some sentences of the privacy policy, the terms and the
Meet guidelines changed with it. The owner approved all of them (OD-91); they stand numbered in the second
tab of the go-live guide. They are in the pages (`apps/web-marketing/src/content`), which go up with
the public site at line *b* of [RB-08's order](runbooks/RB-08-country-go-live.md#phase-b-release-day).
**The four dates in `privacy-policy.ts` and `terms-of-service.ts` are the day the pages go up.** On another
day than the one written there, change them first.

Two sentences are promises that people keep, not the server:

- **Providers are paid within one working day** (terms 7.7 and 16.6), by hand for now (OD-89).
- **An account our staff find to belong to somebody under 18 is closed, and its data deleted** (privacy
  policy 15). A date of birth typed into Suskii Meet closes only Suskii Meet, for 30 days (ADR-0064).

The policy also says who sees a shared trip (sections 5 and 8). *Share live trip* itself stays switched off
until the customer website is live (OD-93; RB-08's table, *Trip sharing*).

### To check before *Publish* (added 2026-12-22)

[RB-08](runbooks/RB-08-country-go-live.md), *Phase B*, has the order of release day and replaces row
9's: the public site and the console come before the app. None of these needs a deploy.

1. **Flutterwave's live settings, read again on the day** (row 4). Transfers *via API only*, earnings
   *to the payout balance*, every fee charged to the business, preferred payment methods off, partial
   refunds allowed. They live in Flutterwave's dashboard, so no test of ours notices a change.
2. **Money in the right places, in naira and in francs.** Refunds come out of the Flutterwave balance
   of the payment's currency, which gets a payment on the next business day (row 10). Until then a
   refund may be refused for lack of money. Providers are paid by hand for now (OD-89), from the
   company's own money: its bank account in Nigeria, and the mobile money account of the person who
   pays in Rwanda. When Flutterwave pays providers itself, its balance needs enough for a few days of
   payouts in both currencies.
3. **Three amounts are the same.** During the real payment (row 10) compare the total in the app, the
   amount on Flutterwave's page, and what left the bank or mobile money account. Do it once in naira
   and once in francs. Then this returns no row (SQL editor):

   ```sql
   SELECT reference, currency, amount_minor, detail, created_at
   FROM public.payment_exceptions WHERE kind = 'customer_overcharged';
   ```

   A row means the customer was charged more than our total, most likely because Flutterwave added its
   fee. Look at *Fee settings* in its dashboard, and stop until it is the business that pays the fee.
   **Naira, 2026-12-23: the same.** The app's total, Flutterwave's page and the amount it received were
   NGN 1,575, and its fee of NGN 31.50 came from us. In francs the page asked for the app's RWF 1,575,
   and nobody has paid there yet (OD-97).
4. **One real payout in each open country, sent by hand** and recorded in the production console
   (RB-04). Nigeria's falls due on 24 December at about 17:29 UTC. Rwanda's follows the first customer
   there (OD-97).
5. **One real cancellation, with its refund.** The owner chose to go public without it (OD-100), so
   the first real refund is watched. Pay for a small errand and have it cancelled before the
   provider sets off. There is no cancel button after payment, so the customer opens a dispute from the
   job and says they want to cancel. A dispute officer who had no part in the errand decides it with
   the finding *customer*: the whole price goes back and the service charge stays (ADR-0054). Wait
   until the money is back on the card, in the bank or in the wallet it came from. The status in the
   console is not enough, and a mobile money refund can take up to 7 days.
6. **Emails.** The Resend plan has a daily limit that staging shares (OD-88), and everybody on 1.5.0
   makes a new account that day. So staging sends none, and somebody looks at Resend's usage page
   during the day. The people on 1.5.0 get no email (OD-98). If it comes close to the
   limit shown there, change the plan to Pro on its billing page. Signing in with Google needs no
   email. **The plan stays the free one for now (OD-105, 24 December, instead of OD-104 the day before)
   and becomes Pro when many people register.** Once the day's 100 emails are used, nobody can sign up
   with an email or get a new password until midnight UTC. So count the day's emails from release day on,
   and ask the owner at about 60. The message to new providers and customers says that "Continue with
   Google" is the quickest way in.
7. **Play's Data safety form says Yes to partial deletion**, because Meet opens with this release
   (`docs/store/play-data-safety.md`). Saved on 2026-12-23; it goes out with the release.
8. **Meet**: RB-08, *Opening Suskii Meet to everyone*.
9. **The production release that waits in Play Console is build 39**, for Nigeria and Rwanda, at 100%.
   Approved by Google on 23 December. It took the place of the one saved on 2026-12-21 (row 7), which held
   build 38 (RB-15 §4).

**Not needed for *Publish*, and not to be forgotten:**

- **Ask Suskii is on** since 23 December, 19:27 UTC (OD-101). Its budget is 2 US dollars a day for
  everybody together, about 100 answers; past it people are handed to the request form until the next
  day. The console's *AI usage* page shows how much is used and has the switch
  ([RB-11](runbooks/RB-11-model-swap-and-rollback.md)).
- **Airtel Money in Rwanda.** Flutterwave's own pages give two different codes for it, and ours
  (`MPS`, in `config.server.mobile_money_operators`) has not been used with real money. Before
  Flutterwave itself pays providers there, make one supervised payout to an Airtel number and one to
  an MTN number (RB-04). If the Airtel one fails, correct the code, or take Airtel out of that list
  until it is right. No deploy is needed for either. Paying by hand does not use the code.

