# RB-14 — A backend deploy failed, or a release must be rolled back

| | |
|---|---|
| Owner | Claude Code / ops |
| Severity | SEV2 (production functions unhealthy after deploy); SEV3 (dev or staging) |
| Last rehearsed | **2026-10-25, staging**: the first `pipeline-main` deploy watched end to end, and a functions rollback round trip (see the record below). Production: not yet; must be within 6 months of launch |
| Related | [infra-cicd.md](../plan/infra-cicd.md) §6; ADR-0013; RB-01 (incidents), RB-09 (restore from backup), RB-10 (key rotation); workflows `pipeline-main`, `deploy-production`, `rollback-functions`, `infra-deploy` |

## How deploys work (read once, before you need it)

| Stage | Trigger | Workflow | Gate |
|---|---|---|---|
| Checks | Every push to `main` touching `supabase/**` | `pipeline-main` → `backend-db`, `backend-functions` | Migrations from zero, pgTAP, lint, advisors, Deno fmt/lint/check/test |
| Dev | After checks pass | `pipeline-main` → `_deploy-supabase` (`dev`) | Repository variable `DEPLOY_DEV_ENABLED=true` |
| Staging | After dev succeeds (or dev disabled) | `pipeline-main` → `_deploy-supabase` (`staging`) | `DEPLOY_STAGING_ENABLED=true` |
| Production | Manual: Actions → **deploy-production** → SHA + backup confirmation: a daily backup from the last 24 hours, or no data yet (ADR-0061). Before migrations that rewrite or delete data, take a fresh logical backup first (`supabase db dump`, RB-09) | `deploy-production` → `_deploy-supabase` (`production`) | SHA on `main` **and** a successful staging deployment of that SHA; `production` environment reviewers |
| Infrastructure | Manual: Actions → **infra-deploy** → env + plan/apply | `infra-deploy` | `infra-<env>` environment reviewers |

> **Staging is paused (2026-10-27)** to free a Supabase Free slot, and `DEPLOY_STAGING_ENABLED=false`: `pipeline-main`
> runs the checks and skips staging. The dashboard allows a resume until **01 Dec 2027**. Because production needs a
> successful staging deploy of the same SHA, resume staging before any production deploy. To resume:
> 1. Supabase dashboard → `suskii-staging` → **Resume project**; wait until the project shows healthy.
> 2. `gh variable set DEPLOY_STAGING_ENABLED --repo Hubert24hrs/Suskii_Errands_Mobile --body true`
> 3. `gh workflow run pipeline-main.yaml --repo Hubert24hrs/Suskii_Errands_Mobile --ref main`, and check the smoke
>    test. Its secrets, including LiveKit and Vertex, are still in `suskii-staging`'s Secret Manager and are re-applied
>    by the deploy.

Each Supabase deploy runs, in order (§6.2): **Google sign-in check** (only where the website has it: asks Google whether the return address and the secret are right, and stops before anything has changed) → **migrations** (dry run, then apply) → **function secrets** from GCP Secret Manager → **Edge Functions** → **auth/project config** (`config push` with a generated `[remotes.deploy]` block) → **smoke test** (`/functions/v1/health` must return 200 with `release` equal to the deployed SHA).

## Symptoms

- A `pipeline-main`, `deploy-production` or `rollback-functions` run is red.
- The uptime alert *"suskii-<env>: health check failing"* fires after a deploy.
- Sentry shows a new error spike tagged with the new `SUSKII_RELEASE`.

## Impact

Depends on the failed step:

| Failed step | What users see | Money or data at risk? |
|---|---|---|
| Configuration check, link, dry run | Nothing: nothing was changed | No |
| Migrations — apply | Possibly nothing (a failed migration rolls back its transaction) or, if a later migration failed, a partially migrated schema | Possibly: treat production as SEV2 |
| Function secrets / Edge Functions | Functions on the old code with new secrets, or a mix of old and new functions | OTP delivery and device checks may fail |
| Auth config | Sign-in behaviour changes (hooks, redirect URLs, CAPTCHA) | Sign-in may fail |
| Smoke test | New functions are live but unhealthy | Depends on the failing check |

## Immediate actions (first 5 minutes)

1. Open the failed run and note the **failed step** and the **SHA**.
2. If the failure is in *Configuration check*, *Link* or *Migrations — dry run*: nothing changed. Fix the configuration and re-run. Stop here.
3. If *Edge Functions* failed: re-run the failed jobs with the same SHA (production asks for approval again). Old, new and mixed functions all work with the migrated database, so there is time. **Believe the green step, not `/health`**: the name of the release is written one step earlier, so `/health` can already give the new one while the functions are still the old ones.
4. If production users are affected (smoke test or uptime alert): declare an incident per RB-01 and go to **Roll back functions** below. Do not wait for a diagnosis.
   - **First read `checks` in the smoke test's log.** A check that was red before the run, or that counts something older than the release (`outbox_stuck`, a notice that waits), stays red with the old functions too, and rolling back only makes a second red run. See to that check (RB-01), then re-run the job. Asking `/health` once right before a production deploy tells the two apart.
   - **One exception.** In the smoke test's log, `payment_exceptions` is the only check that fails, with `refunds_failed` or `refunds_held` above 0: the release is good, and a customer is still owed money. Do not roll back. Follow RB-02 (*A refund the gateway refused*, *A refund whose outcome is unknown*), then re-run the job.
5. If a migration **apply** failed in production: go to **Migration failed** below.

**Stop conditions:**
- **Never roll back a migration by hand** (no manual `DROP`, no editing `supabase_migrations.schema_migrations`). Fix forward, or restore per RB-09.
- **Never edit an applied migration file** to make a re-run pass: the pipeline refuses out-of-order history on purpose (ADR-0013).
- Never deploy to production a SHA that did not succeed on staging, and never bypass the `production` environment.
- Never paste secrets into workflow inputs or logs; secrets come only from Secret Manager and GitHub environment secrets.

## Diagnosis

| Check | Where | Healthy looks like |
|---|---|---|
| Which release is live | `GET https://<ref>.supabase.co/functions/v1/health` with the `monitoring` API key | `release` = expected SHA, `status` ok or warn |
| Which check fails | Same response, `checks` | Each check `ok` or `skipped` |
| Function errors | Sentry, filter `release:<sha>` and `function:<name>` | No new issue groups |
| Function logs | Supabase dashboard → Edge Functions → Logs; search `request.completed` / `request.unhandled_error` and the `x-request-id` | Status 2xx, no unhandled errors |
| Migration state | `supabase migration list --linked` in a trusted shell | Local and remote columns identical |
| Last good release | Actions → deployments for the environment | Most recent successful deploy SHA |
| Database checks fail before any test, with `toomanyrequests` or `failed to pull docker image from all registries` | The `Start local stack` step's log | Images pull from `public.ecr.aws`. If every pull names `ghcr.io`, something has set `SUPABASE_INTERNAL_IMAGE_REGISTRY` again (#107): that switches off the CLI's fallback across registries |

## Resolution

### Roll back functions (fastest recovery)

1. Actions → **rollback-functions** → environment, and the **last known-good SHA** from *Deployments*.
2. The workflow checks the SHA is on `main`, then redeploys that commit's Edge Functions and secrets. It does **not** touch migrations or auth config.
3. Expected: the smoke test passes with `release` equal to the rollback SHA; the uptime alert clears within 5 minutes.
4. If the rolled-back functions are incompatible with a migration that already applied: migrations are expand-only (§6.3), so older functions keep working. If they do not, that expand/contract rule was broken — escalate as SEV1 and fix forward.
5. A website or an app build that went out after the functions keeps its words, and may speak of something the older functions do not do: *Change payment method* on the payment page is one (ADR-0068). No money is at risk, but customers look for what is not there. Repair forwards, or put the previous version of the website back as well.

### Migration failed

1. Read the error in *Migrations — apply*. Each migration runs in its own transaction; confirm which ones applied with `supabase migration list --linked`.
2. **Lock or statement timeout** (another session held a lock): re-run the pipeline in a quieter window. The same SHA can be re-deployed.
3. **Data-dependent failure** (e.g. a constraint fails on real data): write a new migration that fixes data or the constraint, merge it, and let it flow through dev and staging.
4. **Data damaged by a migration**: stop writes if needed (kill switch, RB-13), then restore per RB-09. Only the database owner and one other approver may start a restore.

### "Google refuses this sign-in" or "Google refuses the secret"

The deploy stopped in its first step and nothing changed (`supabase/tools/check_google_login.py`).

- **`redirect_uri_mismatch`**: in Google Cloud → Google Auth Platform → Clients, open the first
  client in `GOOGLE_CLIENT_IDS` and add the address the message names. Google may need some minutes.
- **`invalid_client`**: the secret in GitHub is not a live secret of that client. Google shows a
  secret once, so add a new one, save it as `SUPABASE_AUTH_EXTERNAL_GOOGLE_SECRET`, then disable and
  delete the old one. Check the ending Google shows (`****abcd`) against what you copied.

Then run the deploy again for the same SHA.

### Auth config push failed

1. Compare the generated `[remotes.deploy]` block in the run log with the environment variables (`SITE_URL`, `ADDITIONAL_REDIRECT_URLS`, project ref).
2. Fix the variable and re-run the deploy for the same SHA; `config push` is idempotent.

### Infrastructure apply failed

1. Re-run **infra-deploy** with `plan` to see the current drift.
2. Fix the Terraform in a PR and apply again. Never apply locally against production except for the one-time bootstrap.

## Backout

- A functions rollback is undone by deploying the newer SHA again through `deploy-production` (it must still have passed staging).
- A forward-fix migration is itself subject to this runbook.

## Communication

- Production incident: follow RB-01 roles and channels.
- Write it in `HANDOFF.md` when a rollback changes behaviour the apps rely on, such as error codes or response shapes.

## After the incident

- Timeline written up within 24 h
- Follow-up tasks filed (missing test, missing expand/contract step, flaky smoke test)
- This runbook corrected where it was wrong
- Uptime and Sentry alerts tuned if they fired late or noisily

## One-time setup per environment (checklist)

| Item | Where |
|---|---|
| GCP project + billing; `terraform apply` of `infra/terraform/envs/<env>` by a named admin (creates WIF, deployer and terraform-runner identities, secret names) | `infra/terraform/README.md` |
| Secret values added: `send-sms-hook-secrets` and `supabase-db-password` (required); `sentry-dsn-edge-functions` and `google-play-integrity-service-account` (optional: with no version the deploy logs a notice and the function runs with that feature off) | GCP Secret Manager |
| Supabase project in the client organisation; named secret API key `monitoring`. Set `HEALTH_CHECK_API_KEY` with `python supabase/tools/set_health_key.py <project-ref> <env> infra-<env>`, which proves the key against `health` before saving it, rather than by copy and paste. A truncated or wrong-project key fails the smoke test with 401 | Supabase dashboard |
| GitHub environment `<env>` (`dev`, `staging`, `production`) with the variables and secrets listed at the top of `_deploy-supabase.yaml`; required reviewers on `production` (needs a paid GitHub plan on a private repo, infra-cicd I-1) | GitHub → Settings → Environments |
| App Attest capability on the iOS App ID; `IOS_APP_ID` = `<team id>.<bundle id>`; `APP_ATTEST_ENVIRONMENT` matching the build the environment serves (`development` for Xcode builds; `production` for TestFlight and App Store, with `APP_ATTEST_VALIDATION_CATEGORIES=2,4` where TestFlight builds must pass). A mismatch shows as verdict reason `environment_mismatch` | Apple Developer account; GitHub environment variables |
| Social sign-in (optional per environment): `GOOGLE_CLIENT_IDS` with the **web** client ID first, then Android and iOS; `GOOGLE_SKIP_NONCE_CHECK=true` when an iOS client ID is listed (Supabase's instruction for native iOS); `APPLE_CLIENT_IDS` with the app bundle ID (and the Services ID if the web app offers Apple). Secrets `SUPABASE_AUTH_EXTERNAL_GOOGLE_SECRET` / `SUPABASE_AUTH_EXTERNAL_APPLE_SECRET` only for the web OAuth flow; the Apple one expires every 6 months (RB-10). The secret must belong to the **first** client ID, whose *Authorised redirect URIs* must hold `https://<project-ref>.supabase.co/auth/v1/callback`, and `ADDITIONAL_REDIRECT_URLS` must hold the website (`https://app.suskiierrand.com/**` in production). Production has a client of its own for the website, *Suskii website (production)*, listed before the one the app signs in with, because the older client still serves the previous backend. After the first push, confirm in the dashboard that every client ID is listed | Google Cloud console, Apple Developer account; GitHub environment |
| GitHub environment `infra-<env>` with the variables listed in `infra-deploy.yaml` | GitHub → Settings → Environments |
| Repository variables `DEPLOY_DEV_ENABLED` / `DEPLOY_STAGING_ENABLED` = `true`, and `TF_STATE_BUCKET` | GitHub → Settings → Variables |
| First deploy watched end to end; rollback rehearsed once on staging | This runbook |

## Rehearsal record

| Date | Environment | What ran | Result | Findings |
|---|---|---|---|---|
| 2026-10-25 | Staging (`suskii-staging`, Supabase Free) | The first `pipeline-main` deploy, ending at `5af8944` | Healthy on `5af8944` on the seventh attempt, across runs 40192049960, 40192851300 and 40194927909 | Five setup defects, each fixed before the next attempt. **(1)** Fixed before the first run: the secret action refused the Sentry DSN and Play Integrity key, which had no version. Both are optional now (PR #68). **(2)** `db push` and `functions deploy` validate all of `config.toml`, and were not given `SEND_SMS_HOOK_SECRETS` (PR #69). **(3)** The stored hook secret ended in `\r\n` from a Windows PowerShell pipe; a clean version replaced it, and RB-10 now warns about this. **(4)** `config push` failed with 402: vector buckets, a Pro feature nothing uses, were on (PR #70). **(5)** The pasted `HEALTH_CHECK_API_KEY` was not the `monitoring` key. It was set again by a helper that proves the key against `health` before saving it. **Worth knowing:** a deploy that fails at the smoke test has already applied its migrations and functions. The pipeline is not atomic, and expand-only migrations are what make that safe |
| 2026-10-25 | Staging | `rollback-functions` to `0c909ae` (run 40198340925), then to `5af8944` (run 40198441305). The function code is identical between the two, so only the release changed | Healthy on the requested SHA each time, about a minute after dispatch | The release marker that `health` reports follows the rollback, which is what an operator reads to confirm one. The database is untouched, as this runbook says |
