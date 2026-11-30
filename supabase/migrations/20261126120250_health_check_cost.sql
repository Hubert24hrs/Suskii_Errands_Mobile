-- The health check stops reading all of pg_cron's history, and that history gets an owner.
--
-- The 2026-11-30 outage (docs/audit/INCIDENT-2026-11-30.md). `scheduled_jobs` counted the last
-- hour's failed runs with a filter on `cron.job_run_details.start_time`, which has no index: the
-- table's only index is its primary key on `runid`. Nothing had ever deleted from that table, so on
-- the testers' sandbox every probe read 440,708 rows (90 MB, 73% of the database), and the uptime
-- checks that call `/health` were themselves the database's biggest caller: 58,895 calls, 80% of
-- all database time since 2026-10-13 [V]. On the Nano instance that spent the CPU allowance, and
-- then every statement timed out — `get_health`, the SOS alarm, and `get_bootstrap`, so the app
-- hung on its splash screen.
--
-- Two changes:
--   * `scheduled_jobs` reads the newest 5,000 runs through the primary key and filters those. Its
--     cost is now fixed rather than proportional to history. The table belongs to `supabase_admin`,
--     so an index on `start_time` is not ours to create. It warns, with `window_covers_hour` false,
--     when those runs no longer reach back an hour.
--   * `private.prune_cron_history()` deletes runs older than `ops.cron_history_days` (7), hourly.
--
-- Every other check in the snapshot is restated unchanged from 20261026140000. A later migration
-- that restates `private.health_snapshot` must start from this one, or it brings the scan back.
--
-- Numbered 120250 on purpose: after `…20261126120200_meet_v5_identity`, the newest on `main` when
-- this was written, and before the open Meet PR #122's `…120300` and the PRs stacked on it, so
-- neither side has to renumber.

CREATE OR REPLACE FUNCTION private.health_snapshot()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  checks        jsonb := '{}'::jsonb;
  v_outbox_max  integer := private.remote_config_int('ops.outbox_max_age_seconds');
  v_backup_max_h integer := private.remote_config_int('ops.backup_max_age_hours');
  v_oldest_s    integer;
  v_pending     bigint;
  v_ahead       integer;
  v_audit       private.health_checks%ROWTYPE;
  v_cron_failed bigint;
  v_cron_covers boolean;
  v_status      text;
BEGIN
  -- Outbox backlog. Skipped until a dispatcher exists and ops sets the threshold, otherwise
  -- every environment would report failure for undelivered events nobody consumes yet.
  SELECT count(*), extract(epoch FROM now() - min(created_at))::integer
  INTO v_pending, v_oldest_s
  FROM private.outbox WHERE dispatched_at IS NULL;
  checks := checks || jsonb_build_object('outbox', jsonb_build_object(
    'status', CASE
      WHEN v_outbox_max IS NULL THEN 'skipped'
      WHEN coalesce(v_oldest_s, 0) > v_outbox_max * 3 THEN 'fail'
      WHEN coalesce(v_oldest_s, 0) > v_outbox_max THEN 'warn'
      ELSE 'ok' END,
    'pending', v_pending,
    'oldest_age_seconds', coalesce(v_oldest_s, 0)));

  -- Audit log partitions must exist ahead of time, or audit writes fail at month end.
  SELECT count(*)::integer INTO v_ahead
  FROM pg_catalog.pg_inherits i
  JOIN pg_catalog.pg_class c ON c.oid = i.inhrelid
  WHERE i.inhparent = 'audit.log'::regclass
    AND c.relname >= format('log_y%sm%s', to_char(now() + interval '1 month', 'YYYY'),
                                          to_char(now() + interval '1 month', 'MM'));
  checks := checks || jsonb_build_object('audit_partitions', jsonb_build_object(
    'status', CASE WHEN v_ahead = 0 THEN 'fail' WHEN v_ahead = 1 THEN 'warn' ELSE 'ok' END,
    'months_ahead', v_ahead));

  SELECT * INTO v_audit FROM private.health_checks
  WHERE check_key = 'audit_chain' ORDER BY id DESC LIMIT 1;
  checks := checks || jsonb_build_object('audit_chain', jsonb_build_object(
    'status', CASE
      WHEN v_audit.id IS NULL THEN 'warn'
      WHEN v_audit.status = 'fail' THEN 'fail'
      WHEN v_audit.checked_at < now() - interval '36 hours' THEN 'warn'
      ELSE 'ok' END,
    'last_checked_at', v_audit.checked_at));

  -- Backups (RB-09): the last successful dump and the last successful restore verification must
  -- be recent. Skipped until ops sets the threshold for an environment that runs the worker.
  checks := checks || private.backup_check('backup_dump', v_backup_max_h)
                   || private.backup_check('backup_verify', v_backup_max_h)
                   || private.backup_check('storage_sync', v_backup_max_h);

  -- What the scheduled jobs recorded. Windows are the job's cadence with room for one missed run:
  -- daily jobs at 36 hours, the ten-minute ones at 30 minutes.
  checks := checks || private.recorded_check('ledger_reconcile', interval '36 hours')
                   || private.recorded_check('partitions', interval '36 hours')
                   || private.recorded_check('analytics_export', interval '36 hours')
                   || private.recorded_check('notifications', interval '30 minutes')
                   || private.recorded_check('outbox_stuck', interval '30 minutes');

  -- The newest 5,000 runs by `runid`, which pg_cron allocates in start order: about twelve hours at
  -- the ~410 runs an hour of 2026-11-30, so the last hour is covered with room to spare. A failure
  -- behind them is not counted; that is the price of a probe that costs the same on day 400 as on
  -- day 1. Should the run rate ever pass 5,000 an hour, the window stops reaching back an hour and
  -- the count would quietly under-report, so the check says so and warns instead of reporting `ok`.
  -- Dynamic because a database without pg_cron has no `cron` schema to parse.
  IF EXISTS (SELECT 1 FROM pg_catalog.pg_extension WHERE extname = 'pg_cron') THEN
    EXECUTE $q$SELECT count(*) FILTER (WHERE r.status = 'failed'
                                         AND r.start_time > now() - interval '1 hour'),
                      count(*) < 5000
                        OR coalesce(min(r.start_time) <= now() - interval '1 hour', false)
               FROM (SELECT d.status, d.start_time FROM cron.job_run_details d
                     ORDER BY d.runid DESC LIMIT 5000) r$q$
    INTO v_cron_failed, v_cron_covers;
    checks := checks || jsonb_build_object('scheduled_jobs', jsonb_build_object(
      'status', CASE WHEN v_cron_failed > 0 OR NOT v_cron_covers THEN 'warn' ELSE 'ok' END,
      'failed_last_hour', v_cron_failed,
      'window_covers_hour', v_cron_covers));
  END IF;

  SELECT CASE
    WHEN bool_or(value ->> 'status' = 'fail') THEN 'fail'
    WHEN bool_or(value ->> 'status' = 'warn') THEN 'warn'
    ELSE 'ok' END
  INTO v_status
  FROM jsonb_each(checks);

  RETURN jsonb_build_object('status', v_status, 'checked_at', now(), 'checks', checks);
END $$;

-- Not SECURITY DEFINER, like `prune_outbox`: pg_cron runs a job as the role that scheduled it,
-- which is `postgres`, and `postgres` holds DELETE on `cron.job_run_details` [V].
CREATE FUNCTION private.prune_cron_history()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_days integer := coalesce(private.remote_config_int('ops.cron_history_days'), 7);
  v_n    integer;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_extension WHERE extname = 'pg_cron') THEN
    RETURN 0;
  END IF;
  -- A run that never started has no `start_time`: pg_cron inserts the row without one, and after a
  -- restart marks it `failed` without dating it (pg_cron source, `MarkPendingRunsAsFailed`) [V].
  -- Its `runid` dates it instead: one below a run already past the cutoff is older still, while a
  -- run being scheduled right now has the highest `runid` of all.
  EXECUTE $q$DELETE FROM cron.job_run_details d
             WHERE d.start_time < $1
                OR (d.start_time IS NULL
                    AND d.runid < (SELECT max(o.runid) FROM cron.job_run_details o
                                   WHERE o.start_time < $1))$q$
  USING now() - make_interval(days => greatest(v_days, 1));
  GET DIAGNOSTICS v_n = ROW_COUNT;
  RETURN v_n;
END $$;

REVOKE ALL ON FUNCTION private.prune_cron_history() FROM PUBLIC, anon, authenticated;

INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('ops.cron_history_days', NULL, '7', false)
ON CONFLICT DO NOTHING;

-- Hourly, so after the first run each delete is about an hour of runs. That first run on a
-- long-lived database deletes the whole backlog in one statement; on the testers' sandbox the owner
-- purges it by hand before applying this (INCIDENT-2026-11-30, follow-up 1).
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('cron-history-prune', '51 * * * *',
      $cron$SELECT private.prune_cron_history()$cron$);
  END IF;
END $$;
