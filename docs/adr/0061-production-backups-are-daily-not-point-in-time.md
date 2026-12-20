# ADR-0061: Production is protected by Supabase's daily backups, not point-in-time recovery

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-20 |
| Deciders | The owner, 2026-12-15: Supabase Pro in Faberon's own organisation, a new production project, daily backups and no PITR. The owner paid for Pro and created the project on 2026-12-20. Claude Code: what the deploy gate asks and the runbook changes |
| Supersedes | OD-33's 2026-11-21 answer (Supabase Free, with the testers' sandbox becoming production). Changes the PITR rows of `docs/plan/infra-cicd.md` and the `pitr_confirmed` input of `deploy-production` |
| Related | OD-33, RB-09 (backup and restore), RB-14 (deploy and rollback), `.github/workflows/deploy-production.yaml`, `.github/workflows/rollback-functions.yaml`, `services/workers` (the nightly logical backup) |

## Context

The build spec asks for point-in-time recovery on production (`docs/spec/SUSKII_BUILD_PROMPT.json`,
the security tasks and Phase 10's launch configuration), and the Phase 1 plan put it there with an RPO
of 5 minutes or less (`infra-cicd.md`). `deploy-production` enforced it: the run refused to start unless the operator ticked
`pitr_confirmed`, described as "a fresh point-in-time recovery point exists". OD-33 later chose
Supabase Free for launch, which has neither PITR nor daily backups, and left the nightly logical
backup worker to carry the load.

On 2026-12-15 the owner decided instead: a new production project on Supabase Pro in Faberon's own
organisation, built from the migrations, with daily backups and **no PITR**. On 2026-12-20 the Pro
plan was paid and the project was created in London. It holds no data yet.

What Supabase says about the two options [V: supabase.com/docs/guides/platform/backups, read
2026-12-20]:

- Pro projects are backed up daily and the last 7 days are kept (Team 14, Enterprise up to 30).
- Backups hold the database only: "Database backups do not include objects you store via the
  Storage API".
- The project is unavailable while a backup is restored.
- PITR is a paid add-on, and once it is enabled the daily backups stop.

The page does not say when a new project's first daily backup is taken.

Left as it was, the gate could never be satisfied honestly: nobody can confirm a PITR point on a
project without PITR, so every production deploy would need somebody to tick a box that is false.
A gate people learn to tick without checking protects nothing.

## Decision

1. **Production relies on Supabase's daily backups, with the nightly logical backup alongside once it
   runs in production.** The RPO is 24 hours or less, not 5 minutes. PITR is not bought. This departs
   from the spec on the owner's instruction, which is what this record is for.
2. **`deploy-production` asks a question that has a true answer.** `pitr_confirmed` becomes
   `backup_confirmed`: "I confirmed production has a usable backup from the last 24 hours, or holds no
   data yet". The run still refuses without it. The first deploy to the empty project qualifies
   under "no data yet", which is also the answer to not knowing when the first backup is taken.
3. **A deploy whose migrations rewrite or delete data takes a fresh logical backup first**
   (`supabase db dump`, RB-09), because the newest daily backup can be almost a day old. RB-14 says
   so next to the gate.
4. **Storage objects stay outside both backups' reach until the worker's `storage-sync` runs in
   production.** That gap was already recorded in RB-09 as a launch blocker, and this decision does
   not change it.
5. **A daily-backup restore can be rehearsed only on production, before launch.** Staging and the
   sandbox sit in the "Suskii Errands" organisation on the Free plan, which has no daily backups.
   RB-09's drill table carries a row for it.

## Consequences

- Up to a day of writes can be lost in a full restore. RB-09 step 4 already reconciles what a restore
  rewinds (gateway payments, KYC results, payouts) by replaying them through the normal functions,
  and with daily backups that step carries more weight than it did with PITR.
- The old answer to "restore to a separate project" was PITR's restore-to-new-project. Without PITR,
  RB-09's partial restore loads the newest verified logical backup into a scratch project instead.
- If the owner later buys PITR, this ADR is superseded. The gate would go back to asking for a fresh
  PITR point, and the RPO rows in RB-09 and `infra-cicd.md` would change with it. Enabling PITR also
  ends the daily backups, so RB-09 would need both rows rewritten, not one.
