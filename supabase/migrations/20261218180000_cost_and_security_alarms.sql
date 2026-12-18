-- Security pass 2026-12-18, monitoring: RL.12 and the alert half of AI.8, and the two monitoring
-- items FINDINGS §12 leaves to consider. Stacked on 20261218160000-160400, whose tables it reads
-- (private.webhook_rejections and private.rate_limit_counters).
--
-- Two more scopes for the `health` function, each with its own uptime check and alert policy
-- (infra/terraform/modules/environment/alarms.tf), and one more check in the default scope:
--
--   * `get_cost_alarm()`, `health?scope=cost`. Fails at `ops.cost_fail_pct` (80) of either AI
--     ceiling in `ai.budget`, the day's or the month's, the same ceilings the concierge enforces;
--     at that share of the platform's daily geocoding ceiling; and when more accounts were sent an
--     auth email in the last hour than `ops.cost_auth_emails_per_hour` (25). Warns at
--     `ops.cost_warn_pct` (50), and at half the email count.
--   * `get_security_alarm()`, `health?scope=security`. Over the last `ops.security_window_minutes`
--     (60): refused webhook signatures (`ops.security_webhook_refusals`, 10), new fraud flags
--     (`ops.security_fraud_flags`, 20) and accounts newly flagged for a failed device-integrity
--     check (`ops.security_integrity_failures`, 10). Each fails at its count and warns at half.
--   * The default scope reads `meet_moderation_sla`, which the `meet-health` job has recorded every
--     15 minutes since 20261126120300 and nothing read. At most as `warn`: a late moderation queue is
--     work for a person, not an outage, and the default scope is the deploy smoke test. A
--     child-safety report nobody has picked up already pages through `?scope=safety`.
--
-- Every threshold is a global remote_config integer. A count check whose threshold is 0 is off
-- ('skipped'), as is a share of a ceiling that is unset or 0; a percentage of 0 turns that level
-- off. Like every health check, the answers are counts and percentages: no person and no amount.

-- created_at alone: the only index with it leads with `score` and covers open flags. A probe that
-- scans a table which has quietly grown is how the 2026-11-30 outage started.
CREATE INDEX fraud_flags_created ON public.fraud_flags (created_at);

-- A threshold from a global remote_config row: a whole number of up to nine digits, else the
-- default. Unlike remote_config_int, a row of the wrong shape falls back instead of raising, so a
-- typo in one threshold cannot take an alarm down with it.
CREATE FUNCTION private.alarm_threshold(p_key text, p_default integer)
RETURNS integer
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce(
    (SELECT (rc.value #>> '{}')::integer
     FROM public.remote_config rc
     WHERE rc.key = p_key AND rc.country_code IS NULL
       AND jsonb_typeof(rc.value) = 'number' AND (rc.value #>> '{}') ~ '^[0-9]{1,9}$'),
    p_default);
$$;

-- Whole percent of a ceiling used; NULL when there is no ceiling to measure against.
CREATE FUNCTION private.alarm_pct(p_used bigint, p_ceiling bigint)
RETURNS bigint
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT CASE WHEN p_ceiling > 0 THEN coalesce(p_used, 0) * 100 / p_ceiling END;
$$;

-- 'fail' at or past p_fail, 'warn' at or past p_warn, 'skipped' with nothing to measure. A level
-- whose threshold is 0 is off.
CREATE FUNCTION private.alarm_level(p_value bigint, p_warn bigint, p_fail bigint)
RETURNS text
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT CASE
    WHEN p_value IS NULL THEN 'skipped'
    WHEN p_fail > 0 AND p_value >= p_fail THEN 'fail'
    WHEN p_warn > 0 AND p_value >= p_warn THEN 'warn'
    ELSE 'ok' END;
$$;

INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('ops.cost_warn_pct', NULL, '50', false),
  ('ops.cost_fail_pct', NULL, '80', false),
  ('ops.cost_auth_emails_per_hour', NULL, '25', false),
  ('ops.security_window_minutes', NULL, '60', false),
  ('ops.security_webhook_refusals', NULL, '10', false),
  ('ops.security_fraud_flags', NULL, '20', false),
  ('ops.security_integrity_failures', NULL, '10', false)
ON CONFLICT DO NOTHING;

-- ---------------------------------------------------------------------------
-- health?scope=cost
-- ---------------------------------------------------------------------------
-- At 100% of `ai.budget` the concierge already answers everybody with the form; this pages before
-- that, while somebody can still see who is spending it. Both ceilings count, and a burst reaches
-- the day's first.
CREATE FUNCTION public.get_cost_alarm()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_warn_pct  integer := private.alarm_threshold('ops.cost_warn_pct', 50);
  v_fail_pct  integer := private.alarm_threshold('ops.cost_fail_pct', 80);
  v_email_max integer := private.alarm_threshold('ops.cost_auth_emails_per_hour', 25);
  v_ai        jsonb   := private.ai_budget_state();
  v_day_pct   bigint;
  v_month_pct bigint;
  -- The ceiling exactly as consume_geocode_quota reads it, and today's count where it keeps it.
  -- That count stops at the ceiling, so the alarm has to fire below 100%.
  v_geo_max   integer := greatest(coalesce(
    (private.remote_config_json('geocode.daily_platform') #>> '{}')::integer, 2000), 0);
  v_geo_used  integer;
  v_emails    bigint;
  checks      jsonb := '{}'::jsonb;
  v_status    text;
BEGIN
  v_day_pct := private.alarm_pct((v_ai ->> 'spent_today_micros')::bigint,
                                 (v_ai ->> 'daily_micros')::bigint);
  v_month_pct := private.alarm_pct((v_ai ->> 'spent_this_month_micros')::bigint,
                                   (v_ai ->> 'monthly_micros')::bigint);
  checks := checks || jsonb_build_object('ai_spend', jsonb_build_object(
    'status', private.alarm_level(greatest(v_day_pct, v_month_pct), v_warn_pct, v_fail_pct),
    'day_pct', v_day_pct,
    'month_pct', v_month_pct,
    'day_exceeded', coalesce((v_ai ->> 'day_exceeded')::boolean, false),
    'month_exceeded', coalesce((v_ai ->> 'month_exceeded')::boolean, false)));

  SELECT c.hits INTO v_geo_used
  FROM private.rate_limit_counters c
  WHERE c.subject = '00000000-0000-0000-0000-000000000000' AND c.action = 'geocode.platform'
    AND c.window_secs = 86400 AND c.window_start = date_trunc('day', now(), 'UTC');
  v_geo_used := coalesce(v_geo_used, 0);
  checks := checks || jsonb_build_object('geocode', jsonb_build_object(
    'status', private.alarm_level(private.alarm_pct(v_geo_used, v_geo_max), v_warn_pct, v_fail_pct),
    'used_today', v_geo_used,
    'daily_ceiling', v_geo_max,
    'pct', private.alarm_pct(v_geo_used, v_geo_max)));

  -- Auth emails (sign-up confirmations, password and sign-in codes, email changes) are sent by
  -- GoTrue and leave no row of ours, so this reads its send times on auth.users, which these
  -- functions already read. A lower bound: an account counts once however many emails it was
  -- sent in the hour, so it measures how many people are being emailed, which is what a sign-up
  -- flood looks like. Those columns have no index and none is ours to create, so this is a scan;
  -- at one probe a quarter of an hour per region it is a small one. Should GoTrue rename a column,
  -- the check warns as unmeasurable instead of taking the alarm down.
  BEGIN
    SELECT count(*) INTO v_emails
    FROM auth.users u
    WHERE u.email IS NOT NULL
      AND greatest(u.confirmation_sent_at, u.recovery_sent_at, u.email_change_sent_at,
                   u.reauthentication_sent_at) > now() - interval '1 hour';
  EXCEPTION WHEN undefined_column THEN
    v_emails := NULL;
  END;
  checks := checks || jsonb_build_object('auth_emails', CASE
    WHEN v_emails IS NULL THEN jsonb_build_object('status', 'warn', 'reason', 'unmeasurable')
    ELSE jsonb_build_object(
      'status', private.alarm_level(CASE WHEN v_email_max > 0 THEN v_emails END,
                                    (v_email_max + 1) / 2, v_email_max),
      'sent_last_hour', v_emails,
      'fail_at', v_email_max) END);

  SELECT CASE
    WHEN bool_or(value ->> 'status' = 'fail') THEN 'fail'
    WHEN bool_or(value ->> 'status' = 'warn') THEN 'warn'
    ELSE 'ok' END
  INTO v_status
  FROM jsonb_each(checks);

  RETURN jsonb_build_object('status', v_status, 'checked_at', now(), 'checks', checks);
END $$;

-- ---------------------------------------------------------------------------
-- health?scope=security
-- ---------------------------------------------------------------------------
-- Over the last `ops.security_window_minutes` (5 to 1440):
--   * refused webhook signatures, from the 15-minute buckets that gateway_note_invalid_webhook and
--     ingest_webhook write. A bucket that overlaps the window counts whole, so the count can reach
--     up to 15 minutes further back: over rather than under.
--   * new fraud flags, other than failed device integrity, which has its own count.
--   * accounts newly flagged for failed device integrity. There is one open flag per account and
--     rule (fraud_flags_open_once), so this counts people, not attempts: a handset failing all day
--     is one, and a check that starts failing for everybody shows as many.
CREATE FUNCTION public.get_security_alarm()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_minutes  integer := least(greatest(
    private.alarm_threshold('ops.security_window_minutes', 60), 5), 1440);
  v_since    timestamptz := now() - make_interval(mins => v_minutes);
  v_hook_max integer := private.alarm_threshold('ops.security_webhook_refusals', 10);
  v_flag_max integer := private.alarm_threshold('ops.security_fraud_flags', 20);
  v_dev_max  integer := private.alarm_threshold('ops.security_integrity_failures', 10);
  v_refused  bigint;
  v_gateways jsonb;
  v_flags    bigint;
  v_rules    jsonb;
  v_devices  bigint;
  checks     jsonb := '{}'::jsonb;
  v_status   text;
BEGIN
  SELECT coalesce(sum(g.n), 0), coalesce(jsonb_object_agg(g.gateway, g.n), '{}'::jsonb)
  INTO v_refused, v_gateways
  FROM (SELECT r.gateway, sum(r.rejected) AS n
        FROM private.webhook_rejections r
        WHERE r.bucket_start > v_since - interval '15 minutes'
        GROUP BY r.gateway) g;
  checks := checks || jsonb_build_object('webhook_signatures', jsonb_build_object(
    'status', private.alarm_level(CASE WHEN v_hook_max > 0 THEN v_refused END,
                                  (v_hook_max + 1) / 2, v_hook_max),
    'refused', v_refused,
    'by_gateway', v_gateways,
    'fail_at', v_hook_max));

  SELECT coalesce(sum(x.n) FILTER (WHERE x.rule_key <> 'device_integrity_failed'), 0),
         coalesce(jsonb_object_agg(x.rule_key, x.n)
                    FILTER (WHERE x.rule_key <> 'device_integrity_failed'), '{}'::jsonb),
         coalesce(sum(x.n) FILTER (WHERE x.rule_key = 'device_integrity_failed'), 0)
  INTO v_flags, v_rules, v_devices
  FROM (SELECT f.rule_key, count(*) AS n
        FROM public.fraud_flags f
        WHERE f.created_at > v_since
        GROUP BY f.rule_key) x;
  checks := checks || jsonb_build_object('fraud_flags', jsonb_build_object(
    'status', private.alarm_level(CASE WHEN v_flag_max > 0 THEN v_flags END,
                                  (v_flag_max + 1) / 2, v_flag_max),
    'new', v_flags,
    'by_rule', v_rules,
    'fail_at', v_flag_max));
  checks := checks || jsonb_build_object('device_integrity', jsonb_build_object(
    'status', private.alarm_level(CASE WHEN v_dev_max > 0 THEN v_devices END,
                                  (v_dev_max + 1) / 2, v_dev_max),
    'accounts_failed', v_devices,
    'fail_at', v_dev_max));

  SELECT CASE
    WHEN bool_or(value ->> 'status' = 'fail') THEN 'fail'
    WHEN bool_or(value ->> 'status' = 'warn') THEN 'warn'
    ELSE 'ok' END
  INTO v_status
  FROM jsonb_each(checks);

  RETURN jsonb_build_object('status', v_status, 'checked_at', now(),
                            'window_minutes', v_minutes, 'checks', checks);
END $$;

-- ---------------------------------------------------------------------------
-- The default scope. Restated whole from 20261217150000, which itself starts from 20261126120250
-- (the bounded pg_cron read); the only change is the `meet_moderation_sla` check before the
-- roll-up, and the `v_sla` variable it needs.
-- ---------------------------------------------------------------------------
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
  v_exc_open    bigint;
  v_refund_held bigint;
  v_sla         jsonb;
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

  -- Payment exceptions nobody has resolved (P.1, audit 2026-12-17). A refund whose outcome is
  -- unknown is money a customer may still be owed, so it fails the check and the uptime check
  -- pages; any other open exception warns. Small table, resolved_at filtered: cheap.
  SELECT count(*), count(*) FILTER (WHERE e.kind = 'refund_outcome_unknown')
  INTO v_exc_open, v_refund_held
  FROM public.payment_exceptions e WHERE e.resolved_at IS NULL;
  checks := checks || jsonb_build_object('payment_exceptions', jsonb_build_object(
    'status', CASE WHEN v_refund_held > 0 THEN 'fail' WHEN v_exc_open > 0 THEN 'warn' ELSE 'ok' END,
    'open', v_exc_open,
    'refunds_held', v_refund_held));

  -- Meet's moderation SLA, recorded by the `meet-health` job every 15 minutes: stale at three
  -- times its cadence, like the ten-minute jobs above. A recorded `fail` (a child-safety item past its
  -- SLA) is read as `warn` and keeps `recorded_status`, so the body still says so.
  v_sla := private.recorded_check('meet_moderation_sla', interval '45 minutes');
  IF v_sla #>> '{meet_moderation_sla,status}' = 'fail' THEN
    v_sla := jsonb_set(jsonb_set(v_sla, '{meet_moderation_sla,status}', '"warn"'),
                       '{meet_moderation_sla,recorded_status}', '"fail"');
  END IF;
  checks := checks || v_sla;

  SELECT CASE
    WHEN bool_or(value ->> 'status' = 'fail') THEN 'fail'
    WHEN bool_or(value ->> 'status' = 'warn') THEN 'warn'
    ELSE 'ok' END
  INTO v_status
  FROM jsonb_each(checks);

  RETURN jsonb_build_object('status', v_status, 'checked_at', now(), 'checks', checks);
END $$;

REVOKE ALL ON FUNCTION
  private.alarm_threshold(text, integer),
  private.alarm_pct(bigint, bigint),
  private.alarm_level(bigint, bigint, bigint),
  public.get_cost_alarm(),
  public.get_security_alarm()
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_cost_alarm(), public.get_security_alarm() TO service_role;
