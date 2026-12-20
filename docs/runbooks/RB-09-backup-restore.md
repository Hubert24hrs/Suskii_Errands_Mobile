# RB-09 — Data is damaged or lost: restoring the database, and the restore drill

| | |
|---|---|
| Owner | Claude Code / ops |
| Severity | SEV1 for production data loss or corruption (RB-01) |
| Last rehearsed | **2026-10-13, locally**: the logical-backup path (dump, verify, damage, restore) against the CLI's local stack, with the real worker, restoring into a plain PostgreSQL database. PITR, Storage restore and every console step are **not** rehearsed: they need staging (client actions 1 and 8). **The data-only restore into a Supabase project (rewritten 2026-12-18) is not yet rehearsed on a Supabase target.** Quarterly drill on staging, first one before launch |
| Related | [infra-cicd.md](../plan/infra-cicd.md) §8 (targets); RB-01, RB-07, RB-13, RB-14; `infra/terraform` (backup bucket) |

## What exists, and what does not yet

Be honest about this during an incident: plan with what is actually there.

| Layer | Target (§8) | Status on 2026-09-16 |
|---|---|---|
| Supabase **point-in-time recovery (PITR)** on production | RPO ≤ 5 min [A — confirm granularity on the chosen plan] | **Not used.** The owner chose Pro's daily backups without the PITR add-on (2026-12-15, ADR-0061). PITR costs from about $100 a month for 7 days, and enabling it stops the daily backups [V: supabase.com/docs/guides/platform/backups] |
| Supabase **daily backups** (Pro plan) on production | RPO ≤ 24 h | **On** since the production project was created in a Pro organisation (2026-12-20): Pro projects are backed up daily and the last 7 days are kept. They hold the database only, not Storage objects [V: supabase.com/docs/guides/platform/backups]. Not yet rehearsed |
| Daily **logical backup** (`pg_dump`) to the EU backup bucket | Survives loss of the Supabase project or account | **Built** (`services/workers`, `suskii-backup dump`): snapshot-consistent dump plus manifest with exact row counts, the dumped schemas and, from 2026-12-18, the source's newest applied migration (`migration_head`), which a restore deploys up to; Cloud Run Job at 02:15 UTC in Terraform. Not yet running anywhere: needs the GCP project and the `supabase-db-backup-url` secret |
| Nightly **automated restore test** of the logical backup | Row counts and ledger balance check | **Built** (`suskii-backup verify`): checksum, full restore into a throwaway **plain PostgreSQL** database, exact row counts, audit chain, ledger zero-sum; Cloud Run Job at 04:15 UTC; results in the `health` endpoint (`backup_dump`, `backup_verify`) once `ops.backup_max_age_hours` is set. It proves the dump is intact and complete, **not** that it restores into a Supabase project: see below |
| Storage bucket sync (private buckets, `kyc-docs` separately) | Nightly | **Built** (`suskii-backup storage-sync`): incremental, immutable copies with a per-run index; `kyc-docs` into its own bucket; Cloud Run Job at 03:15 UTC; tested against the real Storage API in CI. Buckets: every one the migrations create except `meet-inbox` and `meet-verify`, which wait on the DPIA decision, and `dispute-evidence`, which waits on OD-76 (a restore brings back dispute evidence rows whose files were never mirrored; the console then shows the row without its photo) (Terraform `storage_sync_buckets`, kept equal to the migrations by a unit test). A missing bucket or a failed listing fails that bucket alone, and the run exits non-zero |
| Schema and configuration as code | Rebuild a project from git | **Exists**: migrations, `config.toml`, Terraform, deploy pipelines (RB-14) |

**RTO target: ≤ 4 h [A].** The logical backup, its restore test and the storage sync are built, but only protect production once they run there (GCP project, secrets, `backup_worker_image`) and have passed for several nights. Until then production relies on Supabase's daily backups alone, which can be up to a day old and do not cover Storage objects. Running them in production remains a launch blocker (Phase 10 "backups, PITR").

## Symptoms

- Rows missing or wrong after a deploy, a migration, a bad admin action or a bug.
- Ledger health: unbalanced transactions or reconciliation drift (RB-03).
- Audit chain broken (`ops.audit_chain_broken`): possible tampering, which is also RB-07.
- The Supabase project, region or account is unavailable for an extended period.

## Impact

Restoring the whole database **rewinds everyone's data** to the chosen point: payments, offers, chat and verifications made after that time are lost from the database even though gateways, vendors and users remember them. A restore is therefore the last resort after smaller repairs have been ruled out.

## Immediate actions

1. Open a SEV1 incident (RB-01). If personal data may have been exposed, start RB-07 too.
2. **Stop the damage from growing**: switch off the feature or job causing it (RB-13); pause deploys (disable `DEPLOY_*_ENABLED`); pause payouts and withdrawals if money data is involved.
3. **Pin the moment**: the last known-good time, from audit rows, deploy times (GitHub Deployments), `job_events`, or the first error in Sentry. Write it down in UTC.
4. **Choose the smallest repair** using the table below.

| Situation | Preferred repair |
|---|---|
| A few rows wrong, cause understood | Forward-fix migration or a reviewed one-off function through the pipeline; audit-logged |
| A table's data damaged, rest fine | Restore to a **separate project** at the pinned time and copy back only the affected rows |
| Widespread corruption, or the cause is unknown and ongoing | Full restore of production from the newest daily backup taken before the pinned time (no PITR, ADR-0061) |
| Supabase project lost | Rebuild from code (RB-14 pipeline), then restore the latest **verified** logical backup (below) |

**Stop conditions:**
- A full production restore needs the **IC and a second named approver**, recorded in the incident log.
- Never restore over production to "look at" old data; restore to a separate project for investigation.
- Never hand-edit ledger, payment or verification rows to match a guess. Money repairs go through posting functions so the ledger stays zero-sum.
- Never delete the damaged data before a copy is taken: it is evidence.

## Resolution

### Full restore from a daily backup (production)

1. Announce a maintenance window to users (RB-01 comms). Switch on the kill switches for publishing, payments and payouts (RB-13) so no new writes arrive mid-restore.
2. Supabase dashboard → project → Database → Backups: choose the newest daily backup taken before the pinned time [V: supabase.com/docs/guides/platform/backups]. The project is unavailable while it restores, for longer the bigger the database; logical-replication subscriptions or slots added by hand must be dropped first and re-created after, while Realtime's own slot is handled [V, same page]. Everything written after that backup is rewound, up to a day of it, which is what step 4 reconciles. Whether the restore is in place is **confirmed in the first drill** [S].
3. After the restore completes:
   - `supabase migration list --linked` — local and remote match.
   - `GET /functions/v1/health` — 200.
   - `SELECT private.run_audit_chain_check();` — `ok`.
   - Ledger health check (RB-03) — zero unbalanced transactions.
4. **Reconcile what was rewound**: payments confirmed by gateways after the pinned time (gateway dashboards and stored webhooks), verifications completed at the KYC vendor, payouts sent. Replay them through the normal functions; never re-insert rows by hand.
5. Switch features back on one at a time; watch health and Sentry for 30 minutes.

### Restore from a logical backup into a Supabase project (project lost, or the daily backups unusable)

**Not yet rehearsed on a Supabase target.** The 2026-10-13 rehearsal restored into a plain PostgreSQL database. The path below follows from how `pg_dump`, `pg_restore` and Supabase projects behave [A]. Prove it in the first staging drill before anyone relies on it, and write down every step that differs.

**Why the full restore does not work on a Supabase project.** `suskii-backup verify` restores the whole dump with `pg_restore --no-owner --no-privileges --exit-on-error --single-transaction` into a fresh plain PostgreSQL database, and that proves the dump is intact and complete. The same command against a Supabase project fails in three ways:
1. **It stops at `auth`.** The default `BACKUP_SCHEMAS` includes `auth`, so the dump carries `CREATE SCHEMA auth` and the auth tables. A Supabase project already has a platform-owned `auth` schema, and the single transaction rolls back at that statement.
2. **No grants survive.** `--no-privileges` skips every GRANT and REVOKE, about 650 lines in the migrations: schema usage, the column-level grants (for example on `payments.checkout_url`) and the function allowlist that `00_structure_test.sql` asserts. The apps would be locked out. Re-granting schema access by hand would make functions that were revoked from `PUBLIC` callable again.
3. **The project would not run.** The dump leaves out schemas that a Supabase project needs and our migrations fill:
   - `supabase_migrations`: without the history, the pipeline would replay every migration over the restored objects;
   - `cron`: the scheduled jobs (outbox dispatchers, `sos-escalate`, partition maintenance and the rest);
   - `storage`: the bucket rows and the `storage.objects` policies;
   - `realtime`: its policies;
   - `vault`: the field-encryption KEK, `edge_functions_url` and `worker_api_key`.

`verify` cannot see any of this, because it counts rows only in the schemas it dumped. **So the schema comes from the migrations and the backup supplies only the data.**

1. **Pick the backup.**
   - Take the newest one with a passing `.verify-*.json` next to its manifest (`db/prod/…`). Never use a backup that has no manifest.
   - Download the `.dump` and check its sha256 against the manifest.
   - Note two manifest fields. `migration_head` is the newest migration the source had applied; manifests written before 2026-12-18 do not have it, so take the newest migration in the commit that was deployed to that environment at the backup's `created_at` (GitHub Deployments, RB-14). `dumped_schemas` is what the dump holds.
2. **Create the project and deploy up to that migration.**
   - Create the replacement project in the client's Supabase organisation and point the pipeline at it (RB-14).
   - Deploy the repository at the commit that added `migration_head` (put a branch on that commit and deploy it the way RB-14 deploys a release). The schema, grants, policies, cron jobs, buckets, and storage and realtime policies then match the backup:
     ```bash
     git log -1 --format=%H --diff-filter=A -- "supabase/migrations/${MIGRATION_HEAD}_*.sql"
     ```
     Migrations are only ever added in order (the deploy refuses an older one), so that commit has every migration up to the head and none after it. Newer migrations come in step 9.
3. **Pause every scheduled job** so that no dispatcher acts on rows while they load. Write the active job ids into the incident log first; step 9 re-activates exactly those.
   ```sql
   SELECT jobid, jobname FROM cron.job WHERE active ORDER BY jobid;
   SELECT cron.alter_job(jobid, active := false) FROM cron.job WHERE active;
   ```
4. **Load the data with triggers off.**
   - Triggers must not fire during the load. `refunds_request_execution` would ask the gateway again for every `pending` refund, on top of the outbox row restored with it, and the audit-log trigger would rewrite the hash chain. With triggers off, the chain stays identical.
   - Leave out the tables the new project's auth service has already filled. That is at least `auth.schema_migrations`; check `auth.instances` and any other auth table that is not empty in the new project [VERIFY in the first drill].
   - Then load in one transaction:
     ```bash
     pg_restore -l "$DUMP" | grep -v 'TABLE DATA auth schema_migrations' > restore.list
     PGOPTIONS='-c session_replication_role=replica' \
       pg_restore --data-only --no-owner --no-privileges --exit-on-error --single-transaction \
         -L restore.list -d "$TARGET_DB_URL" "$DUMP"
     ```
   - **VERIFY in the first drill** that the project's `postgres` role may set `session_replication_role`. Supabase's own migration guide uses it [S]. If the role may not, the connection is refused before anything is written: stop and raise it with Supabase support. Never load with triggers on.
5. **Re-seed Vault.** The dump never contains it.
   - Restore the field-encryption KEK from escrow (RB-16 §1). Without it, sealed columns cannot be opened (`ERR_ENCRYPTION_KEY_UNAVAILABLE`, RB-16 §4).
   - Run `python supabase/tools/set_worker_key.py <new-project-ref>`. It writes `worker_api_key` and `edge_functions_url`, and proves the database can reach the workers.
6. **Restore Storage objects** bucket by bucket, from the index that matches the backup's time (next section).
7. **Check before any traffic.**
   - `npx supabase@2.117.0 test db --db-url "$TARGET_DB_URL" supabase/tests/database/00_structure_test.sql`: grants, the function allowlist and RLS match the migrations [VERIFY: needs the `pgtap` extension, and the CLI's flags against a remote database].
   - Row counts against the manifest's `table_row_counts`.
   - `SELECT private.audit_verify_chain();` returns NULL, and `SELECT private.run_audit_chain_check();` returns `ok`.
   - `SELECT * FROM ledger.reconcile();` returns no rows, and the zero-sum query `suskii-backup verify` runs finds no unbalanced transaction (RB-03).
   - `GET /functions/v1/health` returns 200.
8. **Reconcile what was rewound** while dispatch is still paused. That means payments confirmed by gateways after the backup, verifications completed at the KYC vendor, and payouts and refunds sent (PITR section, step 4). A payout or refund that is `pending` in the backup but was really sent afterwards would be sent again by its dispatcher, so settle each one before step 9.
9. **Roll forward, then resume.**
   - Deploy the current `main` through the pipeline, so migrations newer than `migration_head` apply over the restored data.
   - Then check `cron.job` again, because a migration that re-schedules a job can re-activate it.
   - Re-activate exactly the jobs recorded in step 3, plus any job a newer migration added:
     ```sql
     SELECT cron.alter_job(jobid, active := true) FROM cron.job WHERE jobid IN (/* ids from step 3 */);
     ```
   - Switch features back on one at a time (RB-13), and watch health and Sentry for 30 minutes.

### Restore Storage objects

1. In the backup bucket (or the KYC backup bucket for `kyc-docs`), open the newest `storage/<env>/<bucket>/index/<stamp>.json`, or an older one to go back in time.
2. Each entry maps an object path to its backup key; skip entries with `deleted_at` unless the deletion itself is being undone (and never for account-deletion requests).
3. Upload each object back to the bucket at its original path with the Storage API or `supabase storage cp`, using a service key in a trusted shell. KYC documents are restored only with the Verification lead's approval, and every restore is logged in the incident.

### Partial restore via a separate project

1. Create a restore project in the client's Supabase organisation and load the newest verified logical backup from before the pinned time into it (section above). A daily backup is not the tool here: restoring one rewinds the project it belongs to [V: supabase.com/docs/guides/platform/backups]; restoring to a new project is a PITR feature, and production has no PITR (ADR-0061).
2. Check that the rows you need are in that backup, since it is from its nightly run rather than the pinned time. Never point apps or deploy pipelines at the restore project.
3. Export only the affected rows by id; review the diff with a second person.
4. Apply them to production through a reviewed migration or function (audit-logged). Delete the restore project afterwards; it contains production personal data.

## The drill (quarterly, on staging)

1. Write known sentinel rows to staging; record the time T.
2. Damage them deliberately (delete a table's rows through a migration on a branch deployed to staging).
3. Restore staging to T using the steps above; time every step.
4. Verify: sentinel rows present, migrations match, health 200, audit chain ok.
5. Record in the table below. A drill that exceeds the RTO target is a finding.

| Date | Environment | Method | Time to restore | RTO met? | Findings |
|---|---|---|---|---|---|
| 2026-10-13 | Local (CLI stack, PostgreSQL 17.6; restore server PostGIS 17.5 in a container) | Logical: `suskii-backup dump` → `verify` → sentinel deleted from the source → manual restore by the steps above | Dump 2 s, verify 2 s (119 tables, exact row counts, audit chain, ledger zero-sum), manual restore 2 s for a 1.4 MB dump | Not measured against a target: a local database is not a production-sized one | Step 4 failed as written (`CREATE SCHEMA public` on a fresh database); fixed above. The sentinel came back; sha256 matched the manifest |
| — | Staging | Logical | — | — | First staging drill before launch (needs client actions 1 and 8) |
| — | Production, before launch, while it holds no customer data | Daily backup | — | — | Staging is on the Free plan, and only Pro, Team and Enterprise projects are backed up daily [V: supabase.com/docs/guides/platform/backups], so this is the one place to rehearse it (ADR-0061) |

## Backout

A restore cannot be undone except by restoring again to a later point. That is why the pinned time and the second approver matter.

## Communication

RB-01 for users and the client. If data was lost for identifiable people, counsel decides whether RB-07 obligations apply.

## After the incident

- Write-up with the pinned time, data lost, data replayed, and what could not be recovered.
- Follow-ups: the missing test or guard that let the damage happen; progress on the logical backup worker if it was needed and missing.
