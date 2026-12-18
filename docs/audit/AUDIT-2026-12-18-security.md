# Audit 2026-12-18: security pass before the public launch

**Scope:** the whole platform at `origin/main` `b6e9671`: database, Edge Functions, the mobile app, the three web apps, CI and deploy, infrastructure and operations. The owner asked for 34 security measures to be checked and brought up to date before the errands and Meet features go public.

**Method**
1. Twelve read-only reviews ran in parallel, one per area: client secrets, git history, RLS and grants, authorisation, data at rest and sessions, rate limits and billing, injection and uploads, data exposure and webhooks, AI, headers and errors, dependencies and backups, deep links and local authentication.
2. Every finding was checked against the code before it was fixed.
3. Findings are written up here as **what now holds**. How a weakness could have been used stays in the private report set until every backend the public uses has the fix.

**Status:** every PR below was merged into `main` on 2026-12-18, on the owner's approval, in the order given under *Merge order*, and the pipeline deployed the database and server-function changes to staging. The website and app changes go out with the next web deploy and app build, which are started by hand. Nothing here is live on the sandbox, which serves the public app, until the owner applies it there.

## Pull requests

| PR | Area | What it does |
|---|---|---|
| #207 | AI | Ask Suskii's usage is recorded by the server alone, and a recorded turn is bounded. |
| #208 | Mobile | Hardens links, keys, crash reports and captures (detailed under "What changed"). |
| #209 | Operations | Restorable backups; per-bucket storage sync; scanning of `uv.lock` and the Edge Functions' npm dependencies; safe npm and Python updates; Actions pinned to commit SHAs; masked infrastructure logs. |
| #210 | Database | Narrower reads and input checks (detailed under "What changed"). |
| #211 | Web | Hardens the web apps and their deploy (detailed under "What changed"). |
| #212 | Database | Staff sessions and country scope, bounded amounts, minimised webhook storage (ADR-0053), per-person write limits and upload quotas, and payout step-up (off until configured). |
| #214 | Edge Functions, deploy, repository | Payment webhooks, body limits, environment handling, error reporting, deploy settings, `.gitignore`, `.env.example` files and the policy checker (detailed under "What changed"). It supersedes #213. |
| #218 | AI (stacked on #207) | Rolling 24-hour and 30-day allowances, a smaller one for new accounts, anonymous sessions refused, customer text escaped as data, a wider link filter, a cap on tool calls per answer, moderated landmark notes, and a CI check that walks every file the assistant's function reaches. It replaces #216, closed unmerged. |
| #217 | Monitoring (stacked on #212) | A forecast alert on the monthly budget; Vertex AI and Maps budgets that stay dormant until their billing service ids are set; `health?scope=cost` and `scope=security` with uptime checks and alert policies. Terraform applies the alerts only after the migration and the new `health` function are deployed. |
| #215 | Mobile dependencies | 13 patch and minor updates from the safe Flutter set, lockfile only, each released at least two weeks before. |
| #220 | Meet photos (server) | The server's metadata strip keeps a JPEG's orientation, rewritten alone in a minimal block, so a portrait photo is not shown sideways. Location and every other EXIF field are still removed. |

**Merge order.** The database migrations must reach `db push` in timestamp order: **#207 → #210 → #212 → #218 → #217**. Merge with merge commits, as this repository does. Branches are not deleted on merge, so GitHub will not retarget the two stacked PRs by itself. After #207 merges, change #218's base to `main`. After #212 merges, do the same for #217. Then merge each in order. Neither needs a rebase. #218 must not go in before #212, even though it will look ready. The other PRs can merge at any point. A trial merge of every branch in this order, on 2026-12-18, conflicted only in the changelog, the ADR index, the generated catalogue and `HANDOFF.md`. With both sides kept and the catalogue regenerated, it passed every repository checker, all Deno tests and every pgTAP file. No database function or policy is defined by two of the PRs. Each merge that touches `supabase/` deploys to staging. On #214's merge, staging's email code lifetime becomes ten minutes and its code-verification limit becomes 15 per five minutes per IP address.

**Before #214's functions reach any project, check its `SUSKII_ENV`.** #214 treats every value except exactly `development` or `staging` as production, including an unset one; main reads an unset value as development. In production, the payment functions refuse to start with a Flutterwave test key unless `FLW_ALLOW_TEST_IN_PRODUCTION=true` (ADR-0034), and the console payment, SMS and notification providers refuse to run. A project that takes test-mode payments therefore needs one of two settings: `staging`, or `production` plus that switch. The sandbox should use the second. The `production` GitHub environment deploys to it, and #214's deploy requires that environment to say `production`. While the switch is set on the project, #214's production deploy refuses to run, so the sandbox stays a by-hand deploy until it takes live payments. A project that says `production` without the switch must hold a live key. Set the switch no later than `production` itself, never after: main's code already refuses the test key under `production`.

## What changed, by area

**Secrets and keys**
- Release builds of the app and the web apps refuse any Supabase key that is not anon or publishable (#208, #211).
- The CI policy check decodes tokens and fails on any role other than anon in client code and workflows. It also fails on RevenueCat secret keys, on credentials written into workflows, and on a client build that takes its value from a server secret (#214).
- The Cloudflare token reaches only the two deploy steps that need it (#211).
- The iOS release can use its own restricted Maps key (#208), and release builds receive the RevenueCat public keys (#208).
- `.gitignore` covers key files, service-account files, local tool credentials, Terraform variable files and build output (#214, #211).
- Every service and app has a `.env.example` with names and placeholders only (#214, #211).

**Who may do what**
- Staff powers need a live session and a second factor entered within 12 hours. Staff work inside their countries: tickets, SOS, partners, withdrawal approval, payment exceptions and dispute evidence. Reading decrypted KYC data needs a second factor entered in the last five minutes, as KYC documents already did (#212).
- Media attached to a request must be the caller's own uploaded objects. A business assigns vehicles only to its own workers, and the owner role cannot be handed out by invitation (#210).
- A verified provider's vehicle type and business name change only through the server (#210).
- Every Edge Function must declare who may call it, and CI fails one that does not (#214).

**What the database shows**
- Provider-feed distances are banded.
- A shared trip shows only that job's trail, and only while the job runs.
- Ratings are read without ids, through `my_rating` and `provider_reviews`.
- Ciphertext and blind-index columns are granted to no client.
- Reads of referrals, promo codes, SOS partners, favourites and the restricted-items list are narrower.

All of the above is #210.

**What the database accepts** (#210, #212)
- Coordinates must be real places.
- Schedules are at most 92 days ahead.
- Names, avatar paths, device fields and JSON columns have shape and size checks.
- Rating tags come from the six the apps offer.
- Offers are held to the country's highest cap when their category has none.
- Goods money is capped per country.
- A tip is at most the job's price, one per job, only within the tip window, and never on a closed job.

**Payment webhooks**
- A refused signature is answered 401 before anything is stored, and is only counted.
- Bodies have a size ceiling.
- Stored Flutterwave events keep only the fields the platform uses, plus a SHA-256 of the original (ADR-0053; #214 and #212).
- The database applies the same rule, so an older receiver cannot store more.
- Retention by partition is ready and waits on counsel (OD-73).

**Limits** (#212, #214, #218)
- Per-person hourly and daily limits on new requests, offers, errand chat, support tickets, reports, calls and integrity checks. SOS is never limited.
- Daily upload quotas.
- A platform-wide daily geocoding ceiling.
- A limited, cached list of payout institutions.
- A lower AI allowance for accounts under a day old.
- Refusals carry `ERR_RATE_LIMITED`.

**Payouts** (#212)
- A hold on newly added payout accounts.
- A recent sign-in for payout changes and withdrawals.
- A notification whenever an account is added.

Both settings are off until the app ships its confirmation prompt (HANDOFF).

**Ask Suskii** (#207, #218)
- The model never reaches data directly. Each tool wraps a function the app already calls, runs as the signed-in person and checks its arguments. CI fails if the assistant can reach a function outside its allowlist (#218 extends the check to every file the deployed function loads).
- Nothing the assistant proposes happens until the person taps it.
- Customer messages, earlier turns and the errand draft reach the model as marked data, with their delimiters escaped (#218).
- Replies are checked against a schema and filtered for links, bare domains included. The same filter runs on the errand fields the assistant fills in (#218).
- One answer can run only a fixed number of tool calls; further calls are refused (#218).
- Landmark notes are moderated like descriptions. A match holds the request for review (#218).
- Only the server records usage (#207). Allowances count the last 24 hours and the last 30 days, and accounts under a day old get a smaller one. Anonymous sessions are refused (#218). Reaching a limit shows a plain message with the time it resets.
- Not done: red-team evaluations, which spend model budget and wait for the owner; and a per-person daily cost cap.

**Web** (#211)
- Error boundaries.
- PKCE.
- Sign-out ends only the current device's session.
- The admin console signs out after 30 minutes idle and after 12 hours.
- Turnstile is wired on the sign-in forms and off without a site key.
- CSV exports are safe from formula injection.
- Admin search is a literal prefix.
- Assistant links come from an allowlist.
- Static assets carry `nosniff`.
- The deploy refuses to ship source maps or dotfiles.

**Mobile** (#208)
- Links cannot sign anyone in.
- A call link does not start a call by itself.
- External opens do not record Meet visits.
- A link cannot set the request currency.
- Photos are stripped on the phone before upload of location and every other metadata block except the orientation. A picture that can't be stripped with certainty is refused rather than uploaded as it is. The server's own strip keeps the same orientation block (#220), so a portrait photo stays upright. The picker's copies are deleted after use.
- Release builds show a generic error screen.
- Crash reports scrub personal data.

**Errors and reporting** (#214)
- Failures reach Sentry with a request id.
- CORS headers survive a 500.
- An unknown environment counts as production, so console providers cannot run there.
- Sentry events are scrubbed of emails and phone numbers.

## Evidence the owner asked to see

### Where every secret lives

No server secret is in any app, website or repository file. Clients carry only public values: the anon or publishable key, the RevenueCat public SDK keys, restricted Maps keys and the Firebase app config.

| Store | What it holds (names only) | Who reads it |
|---|---|---|
| Supabase Edge Function secrets (per project) | `FLW_SECRET_KEY`, `FLW_SECRET_HASH`, `FLW_RELAY_URL`, `FLW_RELAY_SECRET`, `REVENUECAT_WEBHOOK_AUTH`, `REVENUECAT_V2_SECRET_KEY`, `VERTEX_SERVICE_ACCOUNT_JSON`, `FCM_SERVICE_ACCOUNT_JSON`, `GOOGLE_GEOCODING_API_KEY`, `GOOGLE_PLAY_INTEGRITY_SERVICE_ACCOUNT`, `SEND_SMS_HOOK_SECRETS`, `SENTRY_DSN` and others | The Edge Functions, at run time |
| Supabase Vault (per project) | `suskii_field_kek_v1` (field-encryption key, ADR-0007), `worker_api_key`, `edge_functions_url` | Database functions only; no client grant |
| GCP Secret Manager | `send-sms-hook-secrets`, `supabase-service-role-key`, `supabase-db-password`, `supabase-db-backup-url`, `supabase-storage-sync-key`, `flw-relay-secret`, `vertex-service-account`, `fcm-service-account`, `livekit-credentials`, `google-play-integrity-service-account`, `sentry-dsn-*` | Deploy jobs, the backup worker, the relay and the AI service |
| GitHub environment secrets | Deploy credentials (`SUPABASE_ACCESS_TOKEN`, `SUPABASE_DB_PASSWORD`, `CLOUDFLARE_API_TOKEN`), signing keys (`ANDROID_*`, `ASC_*`), store access (`PLAY_SERVICE_ACCOUNT_JSON`) and the public values injected into builds | CI only; never printed |
| Cloudflare | Worker secrets for the web apps | The web apps' server side |

### SQL: every place a query is built at run time

Every other query in the database is static PL/pgSQL. Clients reach the database only through PostgREST and RPC, which pass values as parameters. Eight functions build SQL at run time:

| Function | What it builds | How values get in |
|---|---|---|
| `private.ensure_monthly_partitions` | Monthly partitions | `%I` for names, `%L` for dates |
| `private.drop_expired_location_partitions` | `DROP` of expired partitions | `%I`; the name comes from the catalogue |
| `private.drop_expired_webhook_partitions` | Same | Same |
| `private.meet_drop_expired_safety_partitions` | Same | Same |
| `private.meet_ensure_message_partitions` | Message partitions | `%I` |
| `private.meet_ensure_safety_partitions` | Safety-event partitions | `%I` |
| `public.analytics_report` | A read of one analytics view | The view name is checked against the analytics views, then `%I`; dates through `USING` |
| `private.broadcast` | `realtime.send` | `USING` only |

Admin search matches a literal prefix in both the database (#210) and the console (#211).

### Inputs the server now checks

| Input | Check | PR |
|---|---|---|
| Coordinates in `create_request`, `send_message`, `set_job_status` and `submit_proof` | Latitude within ±90 and longitude within ±180 | #210 |
| `create_request` media | At most ten; each the caller's own uploaded object | #210 |
| KYC document references | Must name an uploaded object | #210 |
| Offer cards in chat | Must belong to that request | #210 |
| `scheduled_at` | At most 92 days ahead | #210 |
| Display and business names | No control or bidirectional characters; length | #210 |
| Avatar path | The caller's own folder and a known shape | #210 |
| Device fields, evidence references, call quality, JSON columns | Size limits | #210 |
| Rating tags | One of the six keys the apps offer | #210 |
| Offer amount | The category's guardrail, or else the country's highest cap | #212 |
| Goods money (item float) | The country's cap; only where the category allows it | #212 |
| Tip | At most the job's price, once, within the window | #212 |
| Webhook bodies | A size ceiling; signature first | #214 |
| Edge Function request bodies | Size ceilings before parsing | #214 |

### Security headers on the web apps, and what each does

| Header | Value (production) | What it does |
|---|---|---|
| `Content-Security-Policy` | `default-src 'self'`; scripts and styles from the app (plus Maps or Turnstile only when configured); images from the app, `data:`, `blob:` and the project's storage; `connect-src` limited to the project's API and realtime; `frame-ancestors 'none'`, `base-uri 'self'`, `form-action 'self'`, `object-src 'none'`; `upgrade-insecure-requests` | Limits where code, data and frames may come from, so injected markup cannot load or send anything elsewhere |
| `Strict-Transport-Security` | `max-age=63072000; includeSubDomains` | Browsers use only HTTPS for two years after a visit. `preload` waits for the owner's DNS review (#211) |
| `X-Content-Type-Options` | `nosniff` | Browsers trust the declared type, so an upload cannot run as a script. Static assets also get it (#211) |
| `X-Frame-Options` | `DENY` | No other site can frame the pages (clickjacking). Older browsers' version of `frame-ancestors` |
| `Referrer-Policy` | `strict-origin-when-cross-origin` | Other sites see only the origin, never the path or query |
| `Cross-Origin-Opener-Policy` | `same-origin` | Isolates the window from pages it opens or that open it |
| `Permissions-Policy` | Camera, microphone, payment, USB and Topics off; geolocation only where an app needs it | Browser features the apps do not use stay off |

`script-src` still allows inline scripts, because Next's App Router inlines its bootstrap. A nonce-based policy needs per-request middleware, which is tracked as a later decision.

### Where logs go

| Source | Destination | Kept for |
|---|---|---|
| Postgres, Auth, PostgREST, Storage, Edge Functions | Each Supabase project's Logs Explorer. There is no drain yet (`infra/terraform/README.md`) | The plan's retention |
| Edge Function errors | Sentry, with a request id, once the owner sets the DSN (#214) | Sentry's plan |
| Staff and sensitive actions | `audit.log` and `audit.kyc_access` in the database | Monthly partitions |
| Health and cost | `health` probes → Cloud Monitoring uptime checks → alert policies → `ALERT_EMAILS` (#217 adds cost and security) | Cloud Monitoring |
| Web apps | Cloudflare Workers observability (#211) | Cloudflare's plan |
| Deploys | GitHub Actions logs, with secrets and alert addresses masked (#209) | GitHub's retention |

### Backups and restore

`docs/runbooks/RB-09-backup-restore.md`, rewritten in #209, is the step-by-step restore:
1. Deploy the migrations to an empty project.
2. Restore the dump data-only, with triggers off.
3. Re-seed Vault.
4. Sync storage per bucket.
5. Run the checks.

Choosing the backup schedule and a restore rehearsal is the owner's (see "Owner actions"), and until then RB-09 says *Last rehearsed: not yet*.

### Two-factor authentication: the accounts to protect first

Ordered by the damage if someone else got in. Prefer a passkey or an authenticator app to SMS codes, because SIM-swap fraud makes SMS the weakest option. Keep every account's backup codes in a password manager.

| # | Account | Why it matters |
|---|---|---|
| 1 | The Google account behind the project | It recovers almost everything below and signs in to Google Cloud, Google Play and the budget alerts |
| 2 | Cloudflare | The domain, DNS, all three websites, the admin console's Access gate and email forwarding |
| 3 | GitHub | The code and the deploy secrets; its workflows deploy to staging and production |
| 4 | Supabase (every member of each organisation) | The database itself |
| 5 | Flutterwave (and Paystack if opened) | Where money moves; turn on 2FA for transfers too if offered |
| 6 | Google Play Console and Apple Developer | They publish the app |
| 7 | RevenueCat | It can grant paid Meet access and holds store credentials |
| 8 | Resend and the SMS provider | Both send in Suskii's name |
| 9 | LiveKit Cloud and Sentry | Calls, and error reports |
| 10 | The password manager | Where every key lives |
| 11 | The mobile carrier | Ask for a SIM or port-out PIN |

On the platform, staff already need an authenticator code (aal2). From #212 that code must also be under 12 hours old.

Give everyone their own login with 2FA, never a shared one, and remove leavers the same day.

## Not built, and why

| Item | Why it waits |
|---|---|
| The app's "Confirm it's you" step before payout changes, and any biometric gate | The server half is in #212 and off. The app half is Kimi's (HANDOFF). A biometric check, if added, stays a local gate on top of the server check |
| Turnstile in the mobile app | Captcha can be switched on only after every client sends a token |
| httpOnly-cookie sessions on the web | Needs a server-side proxy for the API; the web apps call Supabase directly |
| A maximum call length | Needs LiveKit's server API |
| Retention sweeps for chat, calls and proofs (DPIA periods), and sealing the on-site contact phone | Their design touches dispute holds and both apps' readers; filed for the next pass |
| Content checks on uploads outside Meet | Needs an ingest pipeline |
| Running the AI red-team evals | Spends Vertex money; the owner decides |

## Owner actions

Settings in the hosted dashboards, accounts and keys, and the decisions above are the owner's. They are listed in the owner's private checklist, so open settings are not published before they change.

Related: ADR-0053, OD-73, RB-09, RB-10, `contracts/CHANGELOG.md` (the 2026-12-18 entries).
