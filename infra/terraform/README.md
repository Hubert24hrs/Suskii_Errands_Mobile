# infra/terraform — GCP for Suskii

Owner: Claude Code. Design: [infra-cicd.md](../../docs/plan/infra-cicd.md) §1, §3, §4, §7, §8, §9. CI: `.github/workflows/infra.yaml` (fmt, validate against the provider schemas, tflint).

**Applied on 2026-10-24** by the owner's account, no GCP organisation:

- One billing account ("Suskii Errands"), linked to all four projects. Its id is not written here: it is `BILLING_ACCOUNT_ID` on each `infra-<env>` environment (below).
- `bootstrap`: state bucket `suskii-ops-tfstate` (London) in `suskii-ops`. `state_admins` are the owner and the three `terraform-runner` accounts.
- `envs/dev`, `envs/staging`, `envs/prod`: 54 resources each.
  - Budgets: $20, $20 and $50 a month. These are alerts at 50, 80 and 100% to the owner's Gmail, not caps.
  - The Supabase uptime check is not created yet: no `supabase_project_ref` was passed, because no `health` function was deployed. Staging's has been live since 2026-10-25 (`HEALTH_CHECK_API_KEY` is set on `infra-staging`). Every probe is also an Edge Function call against the Free plan's monthly allowance, so the owner chose a 5-minute period for dev and staging (2026-10-25). Staging's check is applied through `infra-deploy` once `SUPABASE_PROJECT_REF` is set on `infra-staging`.
  - **Prod's checks (health and the SOS alarm) probe with a key.** A check without one gets a 401 on every
    probe and emails on-call about nothing, so they waited for `HEALTH_CHECK_API_KEY`, which has been on
    `infra-prod` since 2026-10-26 (the sandbox's secret API key `monitoring`, stored with
    `python supabase/tools/set_health_key.py slfbtdwzoijgzqszfufp infra-prod`). Both probed the sandbox in
    November (INCIDENT-2026-11-30). On release day the key is replaced with the production project's (RB-08).
  - **Prod still probes the testers' backend (2026-12-20)**, because that is where the public app's users are.
    That backend answers 400 to the cost, security, money and queue alarms' scopes, so set
    `SCOPED_ALARMS=false` on `infra-prod` before any prod apply until release day. It was set on 2026-12-20;
    unset means `true`, and then the next apply creates the four and each opens on its first probe. RB-08
    (*Cut-over*, Phase B) moves all six alarms to the production project on release day.
  - No backup jobs or AI service yet (no images).
- GitHub variables set from the outputs:
  - `GCP_WORKLOAD_IDENTITY_PROVIDER` and `GCP_DEPLOYER_SA` on `dev`, `staging` and `production`;
  - `GCP_TERRAFORM_SA` and `MONTHLY_BUDGET_USD` on `infra-*`;
  - `TF_STATE_BUCKET` on the repository.
- `ALERT_EMAILS` and `BILLING_ACCOUNT_ID` on `infra-*` (set as variables on 2026-10-24). `infra-deploy` reads
  each from an environment secret of that name first and falls back to a variable of that name. Keep both as
  secrets: a variable is printed once in the run log, in the first step's header, before it can be masked.
- Secret Manager holds the secret **names** only; the values are still to be added (RB-14 checklist, RB-16).

## Layout

| Path | What |
|---|---|
| `bootstrap/` | One-time, local state: the Terraform state bucket in the `suskii-ops` project |
| `modules/environment/` | Everything one environment needs on GCP (below). Every env root calls it, so dev, staging and prod cannot drift in shape |
| `modules/cloud_run_service/` | A Cloud Run service with its own runtime identity and secrets by reference; traffic and image left to the deploy pipeline |
| `envs/{dev,staging,prod}/` | Thin roots: backend prefix, the GitHub deploy condition, budgets |

## What `modules/environment` creates

| Area | Resources | Plan reference |
|---|---|---|
| APIs | Run, Artifact Registry, Secret Manager, BigQuery, Monitoring, Logging, IAM, STS, Play Integrity, Billing Budgets | §3 |
| Keyless deploys | Workload Identity pool + GitHub OIDC provider restricted to this repository **and** `main` (dev, staging) or `main` plus the protected `production` / `infra-prod` GitHub environments (prod); a `github-deployer` service account for app deploys and a `terraform-runner` for `infra-deploy.yaml`, impersonable only from `infra-<env>` | §4 |
| Images | Artifact Registry repository `suskii` (Docker) — prod receives the digests that passed staging | §6.1 |
| Secrets | Secret Manager **names only**, replicated in `europe-west2`; values are added out of band and rotated per RB-10 | §4 |
| Analytics | BigQuery datasets `analytics`, `ai_evals`, `ops` in the EU multi-region | OD-15, ai-design §10 |
| Backups | Versioned EU bucket, public access blocked, retention policy (35 days minimum), Coldline after 30 days; a `backup-worker` identity that can only create objects | §8 |
| Alerting | Email notification channels; monthly budget alerts at 50/80/100% and at a forecast of 100% (when the billing account is set), and the same for Vertex AI, Maps and `suskii-ops` once their billing service ids or project number are set (`budgets.tf`); an uptime check on the Supabase `health` function (every 60 s in prod, 5 min on dev and staging, which are on Supabase Free) with the API key header masked, and an alert policy when it fails; the SOS alarm (`?scope=safety`), and the cost, security, money and queue alarms (`?scope=cost`, `security`, `money` and `queues`, every 15 min from three regions, `alarms.tf`; RB-01) | §7, §9 |
| Backup jobs | Cloud Run Jobs `backup-dump` (02:15 UTC), `backup-storage-sync` (03:15 UTC) and `backup-verify` (04:15 UTC) triggered by Cloud Scheduler, running as `backup-worker` (create and read objects only; never delete) with the database URL from Secret Manager; backups deleted after 120 days. KYC document copies go to a separate `<project>-kyc-backups` bucket labelled `data_class=special`. Created only when `backup_worker_image` is set | §8, RB-09 |
| AI service | Cloud Run service, only when `deploy_ai_service = true` (Phase 7) | C4 |

## Usage

```bash
# once
terraform -chdir=bootstrap init
terraform -chdir=bootstrap apply -var ops_project_id=suskii-ops -var state_bucket_name=<name> -var 'state_admins=["user:..."]'

# per environment
cp envs/dev/terraform.tfvars.example envs/dev/terraform.tfvars   # git-ignored
export TF_VAR_health_check_api_key=...                           # the Supabase "monitoring" secret key
terraform -chdir=envs/dev init -backend-config="bucket=<state bucket>"
terraform -chdir=envs/dev plan
```

## Applying from CI

`infra-deploy.yaml` (manual: environment + `plan` or `apply`) runs in the protected GitHub environment `infra-<env>` as that environment's `terraform-runner` service account, which only jobs in that GitHub environment can impersonate. The first apply that creates this identity is run once by a named admin; afterwards add the runner to the state bucket's `state_admins`. Setup checklist: [RB-14](../../docs/runbooks/RB-14-backend-deploy-and-rollback.md#one-time-setup-per-environment-checklist).

## Deliberately not here yet

| Item | Why | When |
|---|---|---|
| Supabase projects and settings | Created by the client's Supabase organisation; schema and functions deploy through the Supabase CLI; auth settings live in `supabase/config.toml` | Phase 2 deploy pipeline |
| Cloudflare (DNS, WAF, Access for admin, Turnstile) | No domain yet and web hosting is undecided (infra-cicd I-2); Cloudflare provider v5 renamed resources, so it is written against the version in use when it lands | After I-2 |
| Sentry projects and alert rules | Community provider; set up with the client's Sentry organisation | With the first deployed environment |
| Log drains from Supabase | Plan-dependent (infra-cicd I-3) | After the Supabase plan is chosen |
