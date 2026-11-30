-- The health check reads a bounded slice of pg_cron's history, and that history is pruned
-- (20261126120250, INCIDENT-2026-11-30).
--
-- Repeatable read because pg_cron keeps writing `cron.job_run_details` while this runs: the counts
-- below compare one probe with the next, and a real job finishing in between must not move them.
-- Synthetic runs carry explicit `runid`s, negative for the old ones and far above the real ones for
-- the recent ones, so they keep pg_cron's order (runid follows start time) without its sequence.
-- Everything that names `cron` is dynamic, so a database without pg_cron skips rather than errors.
BEGIN ISOLATION LEVEL REPEATABLE READ;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(23);

CREATE FUNCTION pg_temp.has_cron() RETURNS boolean LANGUAGE sql AS
  $$SELECT EXISTS (SELECT 1 FROM pg_catalog.pg_extension WHERE extname = 'pg_cron')$$;

CREATE FUNCTION pg_temp.cron_value(p_sql text) RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE
  v_n bigint;
BEGIN
  EXECUTE p_sql INTO v_n;
  RETURN v_n;
END $$;

CREATE FUNCTION pg_temp.cron_runs(p_where text) RETURNS bigint LANGUAGE sql AS
  $$SELECT pg_temp.cron_value('SELECT count(*) FROM cron.job_run_details WHERE ' || p_where)$$;

CREATE FUNCTION pg_temp.add_runs(p_from bigint, p_to bigint, p_status text, p_start timestamptz)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE $q$INSERT INTO cron.job_run_details
               (jobid, runid, database, username, command, status, start_time, end_time)
             SELECT 0, g, current_database(), current_user, 'SELECT 1', $3, $4, $4
             FROM generate_series($1, $2) g$q$
  USING p_from, p_to, p_status, p_start;
END $$;

CREATE FUNCTION pg_temp.failed_last_hour() RETURNS bigint LANGUAGE sql AS
  $$SELECT (public.get_health() #>> '{checks,scheduled_jobs,failed_last_hour}')::bigint$$;

CREATE TEMP TABLE t (base bigint, baseline bigint);
DO $$
BEGIN
  IF pg_temp.has_cron() THEN
    INSERT INTO t VALUES (
      pg_temp.cron_value('SELECT coalesce(max(runid), 0) + 1000000000 FROM cron.job_run_details'),
      pg_temp.failed_last_hour());
  END IF;
END $$;

-- What holds with or without pg_cron.
SELECT function_returns('private', 'prune_cron_history', ARRAY[]::text[], 'integer',
  'prune_cron_history returns how many runs it deleted');
SELECT ok(NOT has_function_privilege('anon', 'private.prune_cron_history()', 'EXECUTE'),
  'anon cannot prune pg_cron history');
SELECT ok(NOT has_function_privilege('authenticated', 'private.prune_cron_history()', 'EXECUTE'),
  'nor can authenticated');
SELECT ok(EXISTS (SELECT 1 FROM public.remote_config
                  WHERE key = 'ops.cron_history_days' AND country_code IS NULL
                    AND value = '7'::jsonb AND NOT client_visible),
  'retention is seven days, server-only, tunable without a migration');
SELECT is(ARRAY(SELECT jsonb_object_keys(public.get_health()) ORDER BY 1),
  ARRAY['checked_at', 'checks', 'status'], 'the snapshot keeps its shape');
SELECT ok((public.get_health() -> 'checks') ?& ARRAY['outbox', 'audit_partitions', 'audit_chain',
            'backup_dump', 'backup_verify', 'storage_sync', 'ledger_reconcile', 'partitions',
            'analytics_export', 'notifications', 'outbox_stuck'],
  'and every check it had before');

SELECT CASE WHEN pg_temp.has_cron() THEN skip('pg_cron is installed here', 1)
  ELSE is(private.prune_cron_history(), 0, 'without pg_cron there is nothing to prune') END;
SELECT CASE WHEN pg_temp.has_cron() THEN skip('pg_cron is installed here', 1)
  ELSE ok(NOT (public.get_health() -> 'checks') ? 'scheduled_jobs',
          'and no scheduled_jobs check to report') END;

SELECT CASE WHEN NOT pg_temp.has_cron() THEN skip('pg_cron is not installed here', 1)
  ELSE results_eq(
    $$SELECT schedule, command FROM cron.job WHERE jobname = 'cron-history-prune'$$,
    $$VALUES ('51 * * * *'::text, 'SELECT private.prune_cron_history()'::text)$$,
    'cron-history-prune runs prune_cron_history hourly at :51') END;
SELECT CASE WHEN NOT pg_temp.has_cron() THEN skip('pg_cron is not installed here', 1)
  ELSE is(ARRAY(SELECT jsonb_object_keys(public.get_health() #> '{checks,scheduled_jobs}') ORDER BY 1),
          ARRAY['failed_last_hour', 'status', 'window_covers_hour'],
          'scheduled_jobs reports its failures and whether its window covers the hour') END;

-- The health check counts the last hour of the newest runs.
DO $$
BEGIN
  IF pg_temp.has_cron() THEN
    PERFORM pg_temp.add_runs(t.base + 1, t.base + 1, 'failed', now() - interval '5 minutes') FROM t;
  END IF;
END $$;
SELECT CASE WHEN NOT pg_temp.has_cron() THEN skip('pg_cron is not installed here', 1)
  ELSE is(pg_temp.failed_last_hour(), (SELECT baseline + 1 FROM t),
          'a run that failed five minutes ago is counted') END;
SELECT CASE WHEN NOT pg_temp.has_cron() THEN skip('pg_cron is not installed here', 1)
  ELSE is(public.get_health() #>> '{checks,scheduled_jobs,status}', 'warn', 'and the check warns') END;

DO $$
BEGIN
  IF pg_temp.has_cron() THEN
    PERFORM pg_temp.add_runs(t.base + 2, t.base + 2, 'failed', now() - interval '2 hours') FROM t;
  END IF;
END $$;
SELECT CASE WHEN NOT pg_temp.has_cron() THEN skip('pg_cron is not installed here', 1)
  ELSE is(pg_temp.failed_last_hour(), (SELECT baseline + 1 FROM t),
          'a run that failed two hours ago is not, however recent its runid') END;
SELECT CASE WHEN NOT pg_temp.has_cron() THEN skip('pg_cron is not installed here', 1)
  ELSE is(public.get_health() #>> '{checks,scheduled_jobs,window_covers_hour}', 'true',
          'while the newest 5,000 runs reach back an hour, the check says so') END;

DO $$
BEGIN
  IF pg_temp.has_cron() THEN
    PERFORM pg_temp.add_runs(t.base + 3, t.base + 5002, 'succeeded', now() - interval '1 minute') FROM t;
  END IF;
END $$;
SELECT CASE WHEN NOT pg_temp.has_cron() THEN skip('pg_cron is not installed here', 1)
  ELSE is(pg_temp.failed_last_hour(), 0::bigint,
          'a failure behind the newest 5,000 runs is not read: the probe''s cost does not grow with history') END;
SELECT CASE WHEN NOT pg_temp.has_cron() THEN skip('pg_cron is not installed here', 1)
  ELSE is((public.get_health() #> '{checks,scheduled_jobs}') - 'failed_last_hour'::text,
          '{"status": "warn", "window_covers_hour": false}'::jsonb,
          'but when 5,000 runs no longer reach back an hour, the check warns rather than say ok') END;

-- The prune. The old runs sit below every real one; the last run is one being scheduled now.
CREATE TEMP TABLE p (before bigint, n integer, after bigint);
DO $$
BEGIN
  IF pg_temp.has_cron() THEN
    PERFORM pg_temp.add_runs(-9000000005, -9000000005, 'succeeded', now() - interval '40 days');
    PERFORM pg_temp.add_runs(-9000000004, -9000000004, 'failed', NULL);
    PERFORM pg_temp.add_runs(-9000000003, -9000000003, 'succeeded', now() - interval '8 days');
    PERFORM pg_temp.add_runs(-9000000002, -9000000002, 'succeeded', now() - interval '6 days');
    PERFORM pg_temp.add_runs(t.base + 5003, t.base + 5003, 'starting', NULL) FROM t;

    UPDATE public.remote_config SET value = '30'
    WHERE key = 'ops.cron_history_days' AND country_code IS NULL;
    INSERT INTO p (before) VALUES (pg_temp.cron_runs('true'));
    UPDATE p SET n = private.prune_cron_history();
    UPDATE p SET after = pg_temp.cron_runs('true');
  END IF;
END $$;
SELECT CASE WHEN NOT pg_temp.has_cron() THEN skip('pg_cron is not installed here', 1)
  ELSE is((SELECT n::bigint FROM p), (SELECT before - after FROM p),
          'the prune returns how many runs it deleted') END;
SELECT CASE WHEN NOT pg_temp.has_cron() THEN skip('pg_cron is not installed here', 1)
  ELSE is(pg_temp.cron_runs('runid = -9000000005'), 0::bigint,
          'a run older than the retention is deleted') END;
SELECT CASE WHEN NOT pg_temp.has_cron() THEN skip('pg_cron is not installed here', 1)
  ELSE is(pg_temp.cron_runs('runid = -9000000003'), 1::bigint,
          'and the retention is read from remote config: at 30 days an 8-day-old run stays') END;

DO $$
BEGIN
  IF pg_temp.has_cron() THEN
    DELETE FROM public.remote_config WHERE key = 'ops.cron_history_days';
    PERFORM private.prune_cron_history();
  END IF;
END $$;
SELECT CASE WHEN NOT pg_temp.has_cron() THEN skip('pg_cron is not installed here', 1)
  ELSE ok(pg_temp.cron_runs('runid = -9000000003') = 0 AND pg_temp.cron_runs('runid = -9000000002') = 1,
          'with no setting it is seven days: an 8-day-old run goes, a 6-day-old one stays') END;
SELECT CASE WHEN NOT pg_temp.has_cron() THEN skip('pg_cron is not installed here', 1)
  ELSE is(pg_temp.cron_runs('runid = -9000000004'), 0::bigint,
          'a run that never started, dated by a runid below an expired run, goes') END;
SELECT CASE WHEN NOT pg_temp.has_cron() THEN skip('pg_cron is not installed here', 1)
  ELSE is(pg_temp.cron_runs(format('runid = %s', (SELECT base + 5003 FROM t))), 1::bigint,
          'a run being scheduled now, with no start time yet, stays') END;
SELECT CASE WHEN NOT pg_temp.has_cron() THEN skip('pg_cron is not installed here', 1)
  ELSE is(pg_temp.cron_runs(format('runid BETWEEN %s AND %s', (SELECT base + 1 FROM t),
                                   (SELECT base + 5002 FROM t))),
          5002::bigint, 'and so do the recent runs the health check reads') END;

SELECT * FROM finish();
ROLLBACK;
