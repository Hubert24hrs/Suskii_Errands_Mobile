-- Security pass 2026-12-18 (20261218180000): the cost and security alarms behind
-- `health?scope=cost` and `health?scope=security`, and `meet_moderation_sla` in the default scope.
-- The counts are driven through the writers that keep them (consume_geocode_quota,
-- gateway_note_invalid_webhook, raise_fraud_flag and the device-integrity trigger), so a key, a
-- bucket or a window that disagrees with them fails here. Counts other tests or the seed may leave
-- are read first, and thresholds are set relative to them.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(43);

CREATE FUNCTION pg_temp.put_config(p_key text, p_value jsonb) RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO public.remote_config (key, country_code, value, client_visible)
  VALUES (p_key, NULL, p_value, false)
  ON CONFLICT (key, country_code) DO UPDATE SET value = EXCLUDED.value;
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.cost(p_path text[]) RETURNS text LANGUAGE sql AS $fn$
  SELECT public.get_cost_alarm() #>> p_path;
$fn$;
CREATE FUNCTION pg_temp.sec(p_path text[]) RETURNS text LANGUAGE sql AS $fn$
  SELECT public.get_security_alarm() #>> p_path;
$fn$;

INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('e1250000-0000-4000-8000-000000000001', 'alarm125-a@example.test', '{"country_code": "NG"}'),
  ('e1250000-0000-4000-8000-000000000002', 'alarm125-b@example.test', '{"country_code": "NG"}');
INSERT INTO public.user_devices (id, user_id, platform, device_fingerprint_hash) VALUES
  ('e125dddd-0000-4000-8000-000000000001', 'e1250000-0000-4000-8000-000000000001', 'android', '\x0125a1'),
  ('e125dddd-0000-4000-8000-000000000002', 'e1250000-0000-4000-8000-000000000002', 'android', '\x0125b2');

-- ---------------------------------------------------------------------------------------------
-- 1. Surface
-- ---------------------------------------------------------------------------------------------
SELECT ok(NOT has_function_privilege('anon', 'public.get_cost_alarm()', 'EXECUTE')
          AND NOT has_function_privilege('authenticated', 'public.get_cost_alarm()', 'EXECUTE')
          AND has_function_privilege('service_role', 'public.get_cost_alarm()', 'EXECUTE'),
  'only the service role (the health function) reads the cost alarm');
SELECT ok(NOT has_function_privilege('anon', 'public.get_security_alarm()', 'EXECUTE')
          AND NOT has_function_privilege('authenticated', 'public.get_security_alarm()', 'EXECUTE')
          AND has_function_privilege('service_role', 'public.get_security_alarm()', 'EXECUTE'),
  'and the security alarm');
SELECT ok(NOT has_function_privilege('authenticated', 'private.alarm_threshold(text, integer)', 'EXECUTE')
          AND NOT has_function_privilege('authenticated', 'private.alarm_level(bigint, bigint, bigint)', 'EXECUTE')
          AND NOT has_function_privilege('authenticated', 'private.alarm_pct(bigint, bigint)', 'EXECUTE'),
  'their helpers are nobody''s to call');
SELECT set_eq(
  $$SELECT key || '=' || (value #>> '{}') FROM public.remote_config
    WHERE country_code IS NULL AND NOT client_visible
      AND key IN ('ops.cost_warn_pct', 'ops.cost_fail_pct', 'ops.cost_auth_emails_per_hour',
                  'ops.security_window_minutes', 'ops.security_webhook_refusals',
                  'ops.security_fraud_flags', 'ops.security_integrity_failures')$$,
  ARRAY['ops.cost_warn_pct=50', 'ops.cost_fail_pct=80', 'ops.cost_auth_emails_per_hour=25',
        'ops.security_window_minutes=60', 'ops.security_webhook_refusals=10',
        'ops.security_fraud_flags=20', 'ops.security_integrity_failures=10'],
  'seven thresholds, server-only, tunable without a release');
SELECT has_index('public', 'fraud_flags', 'fraud_flags_created', 'created_at',
  'new flags are counted through an index, not a scan');

-- ---------------------------------------------------------------------------------------------
-- 2. health?scope=cost
-- ---------------------------------------------------------------------------------------------
SELECT is(ARRAY(SELECT jsonb_object_keys(public.get_cost_alarm() -> 'checks') ORDER BY 1),
  ARRAY['ai_spend', 'auth_emails', 'geocode'], 'the cost alarm reads AI spend, geocoding and auth email');

-- AI spend, against both ceilings. A ceiling far above anything else spent today keeps the
-- percentages exact whatever other usage exists.
SELECT pg_temp.put_config('ai.budget', '{"daily_micros": 1000000000000, "monthly_micros": 1000000000000}');
INSERT INTO public.ai_usage (user_id, idempotency_key, status, cost_micros)
VALUES ('e1250000-0000-4000-8000-000000000001', 'alarm125-usage-0001', 'completed', 600000000000);
SELECT is(pg_temp.cost('{checks,ai_spend,status}') || ' ' || pg_temp.cost('{checks,ai_spend,day_pct}')
          || ' ' || pg_temp.cost('{checks,ai_spend,month_pct}'),
  'warn 60 60', 'AI spend at 60% of the ceilings warns');
INSERT INTO public.ai_usage (user_id, idempotency_key, status, cost_micros)
VALUES ('e1250000-0000-4000-8000-000000000002', 'alarm125-usage-0002', 'completed', 250000000000);
SELECT is(pg_temp.cost('{checks,ai_spend,status}') || ' ' || pg_temp.cost('{checks,ai_spend,day_pct}'),
  'fail 85', 'and at 85% it fails, before the concierge stops for everybody at 100%');
SELECT is(pg_temp.cost('{status}'), 'fail', 'and so does the alarm');
SELECT pg_temp.put_config('ai.budget', '{"daily_micros": 1000000000000, "monthly_micros": 100000000000000}');
SELECT is(pg_temp.cost('{checks,ai_spend,status}') || ' ' || pg_temp.cost('{checks,ai_spend,month_pct}'),
  'fail 0', 'the day''s ceiling alone is enough: a burst reaches it long before the month''s');
SELECT pg_temp.put_config('ops.cost_fail_pct', '90');
SELECT is(pg_temp.cost('{checks,ai_spend,status}'), 'warn', 'the threshold is configuration');
SELECT pg_temp.put_config('ops.cost_fail_pct', '80');
SELECT pg_temp.put_config('ai.budget', '{}');
SELECT is(pg_temp.cost('{checks,ai_spend,status}'), 'skipped', 'with no ceiling there is nothing to measure');

-- Geocoding, through consume_geocode_quota itself.
DELETE FROM private.rate_limit_counters
WHERE subject = '00000000-0000-0000-0000-000000000000' AND action = 'geocode.platform';
SELECT pg_temp.put_config('geocode.daily_platform', '10');
SELECT is(pg_temp.cost('{checks,geocode,status}') || ' ' || pg_temp.cost('{checks,geocode,used_today}'),
  'ok 0', 'no geocoding today is ok');
DO $$ BEGIN
  FOR i IN 1..5 LOOP PERFORM public.consume_geocode_quota('e1250000-0000-4000-8000-000000000001'); END LOOP;
END $$;
SELECT is(pg_temp.cost('{checks,geocode,status}') || ' ' || pg_temp.cost('{checks,geocode,pct}'),
  'warn 50', 'half the platform''s daily ceiling warns');
DO $$ BEGIN
  FOR i IN 1..3 LOOP PERFORM public.consume_geocode_quota('e1250000-0000-4000-8000-000000000002'); END LOOP;
END $$;
SELECT is(pg_temp.cost('{checks,geocode,status}') || ' ' || pg_temp.cost('{checks,geocode,pct}'),
  'fail 80', 'and 80% of it fails');
DO $$ BEGIN
  FOR i IN 1..4 LOOP PERFORM public.consume_geocode_quota('e1250000-0000-4000-8000-000000000002'); END LOOP;
END $$;
SELECT is(pg_temp.cost('{checks,geocode,used_today}') || ' ' || pg_temp.cost('{checks,geocode,daily_ceiling}'),
  '10 10', 'the count stops at the ceiling, which is why the alarm fires below it');
SELECT pg_temp.put_config('geocode.daily_platform', '0');
SELECT is(pg_temp.cost('{checks,geocode,status}'), 'skipped', 'geocoding switched off is not measured');

-- Auth email: accounts sent one in the last hour, read from GoTrue's send times.
CREATE TEMP TABLE email_base AS
SELECT (public.get_cost_alarm() #>> '{checks,auth_emails,sent_last_hour}')::int AS n;
SELECT pg_temp.put_config('ops.cost_auth_emails_per_hour', to_jsonb((SELECT n FROM email_base) + 4));
INSERT INTO auth.users (id, email, raw_user_meta_data, confirmation_sent_at) VALUES
  ('e1250000-0000-4000-8000-000000000011', 'alarm125-c@example.test', '{"country_code": "NG"}', now()),
  ('e1250000-0000-4000-8000-000000000012', 'alarm125-d@example.test', '{"country_code": "NG"}', now());
INSERT INTO auth.users (id, email, raw_user_meta_data, recovery_sent_at) VALUES
  ('e1250000-0000-4000-8000-000000000013', 'alarm125-e@example.test', '{"country_code": "NG"}',
   now() - interval '2 hours');
SELECT is(pg_temp.cost('{checks,auth_emails,status}') || ' '
          || (pg_temp.cost('{checks,auth_emails,sent_last_hour}')::int - (SELECT n FROM email_base)),
  'warn 2', 'two sign-up emails in the hour, at a limit of four, warn; one two hours ago is not counted');
INSERT INTO auth.users (id, email, raw_user_meta_data, recovery_sent_at) VALUES
  ('e1250000-0000-4000-8000-000000000014', 'alarm125-f@example.test', '{"country_code": "NG"}', now());
INSERT INTO auth.users (id, email, raw_user_meta_data, email_change_sent_at) VALUES
  ('e1250000-0000-4000-8000-000000000015', 'alarm125-g@example.test', '{"country_code": "NG"}', now());
SELECT is(pg_temp.cost('{checks,auth_emails,status}') || ' '
          || (pg_temp.cost('{checks,auth_emails,sent_last_hour}')::int - (SELECT n FROM email_base)),
  'fail 4', 'a recovery and an email change count too, and four fail');
INSERT INTO auth.users (id, phone, raw_user_meta_data, confirmation_sent_at) VALUES
  ('e1250000-0000-4000-8000-000000000016', '2348000125016', '{"country_code": "NG"}', now());
SELECT is(pg_temp.cost('{checks,auth_emails,sent_last_hour}')::int - (SELECT n FROM email_base), 4,
  'an account with no email address was sent no email');
SELECT pg_temp.put_config('ops.cost_auth_emails_per_hour', '0');
SELECT is(pg_temp.cost('{checks,auth_emails,status}'), 'skipped', 'a limit of 0 switches the check off');

-- ---------------------------------------------------------------------------------------------
-- 3. health?scope=security
-- ---------------------------------------------------------------------------------------------
SELECT is(ARRAY(SELECT jsonb_object_keys(public.get_security_alarm()) ORDER BY 1),
  ARRAY['checked_at', 'checks', 'status', 'window_minutes'], 'the security alarm''s shape');
SELECT is(ARRAY(SELECT jsonb_object_keys(public.get_security_alarm() -> 'checks') ORDER BY 1),
  ARRAY['device_integrity', 'fraud_flags', 'webhook_secret', 'webhook_signatures'],
  'it reads refused webhooks, a gateway refused since it last accepted one (20261219210000), new fraud flags and failed device integrity');

-- Refused webhook signatures, through gateway_note_invalid_webhook.
DELETE FROM private.webhook_rejections;
SELECT pg_temp.put_config('ops.security_webhook_refusals', '4');
INSERT INTO private.webhook_rejections (gateway, bucket_start, rejected)
VALUES ('flutterwave', date_bin('15 minutes', now() - interval '3 hours', timestamptz '2000-01-01 00:00:00+00'), 50);
SELECT is(pg_temp.sec('{checks,webhook_signatures,status}') || ' ' || pg_temp.sec('{checks,webhook_signatures,refused}'),
  'ok 0', 'refusals three hours ago are outside the window');
SELECT public.gateway_note_invalid_webhook('flutterwave');
SELECT public.gateway_note_invalid_webhook('flutterwave');
SELECT is(pg_temp.sec('{checks,webhook_signatures,status}') || ' ' || pg_temp.sec('{checks,webhook_signatures,refused}'),
  'warn 2', 'two refused signatures at a limit of four warn');
SELECT public.gateway_note_invalid_webhook('flutterwave');
SELECT public.gateway_note_invalid_webhook('revenuecat');
SELECT is(pg_temp.sec('{checks,webhook_signatures,status}') || ' ' || pg_temp.sec('{checks,webhook_signatures,by_gateway}'),
  'fail {"revenuecat": 1, "flutterwave": 3}', 'four fail, and the body says which gateway');
SELECT is(pg_temp.sec('{status}'), 'fail', 'and so does the alarm');

-- New fraud flags, through raise_fraud_flag.
CREATE TEMP TABLE flag_base AS
SELECT (public.get_security_alarm() #>> '{checks,fraud_flags,new}')::int AS flags,
       (public.get_security_alarm() #>> '{checks,device_integrity,accounts_failed}')::int AS devices;
SELECT pg_temp.put_config('ops.security_fraud_flags', to_jsonb((SELECT flags FROM flag_base) + 2));
INSERT INTO public.fraud_flags (subject_kind, subject_id, rule_key, score, created_at)
VALUES ('user', 'e1250000-0000-4000-8000-000000000001', 'alarm_test_old', 50, now() - interval '3 hours');
SELECT private.raise_fraud_flag('user', 'e1250000-0000-4000-8000-000000000001', 'alarm_test_burst', 50::smallint);
SELECT is(pg_temp.sec('{checks,fraud_flags,status}') || ' '
          || (pg_temp.sec('{checks,fraud_flags,new}')::int - (SELECT flags FROM flag_base)),
  'warn 1', 'a new flag counts and one from three hours ago does not');
SELECT private.raise_fraud_flag('user', 'e1250000-0000-4000-8000-000000000002', 'alarm_test_burst', 50::smallint);
SELECT is(pg_temp.sec('{checks,fraud_flags,status}') || ' ' || pg_temp.sec('{checks,fraud_flags,by_rule,alarm_test_burst}'),
  'fail 2', 'at the limit it fails, and the body counts by rule');

-- Failed device integrity, through the trigger the device-integrity function's write fires.
SELECT pg_temp.put_config('ops.security_integrity_failures', to_jsonb((SELECT devices FROM flag_base) + 2));
UPDATE public.user_devices SET integrity_verdict = '{"status": "fail", "reasons": ["alarm_test"]}'
WHERE id = 'e125dddd-0000-4000-8000-000000000001';
SELECT is(pg_temp.sec('{checks,device_integrity,status}') || ' '
          || (pg_temp.sec('{checks,device_integrity,accounts_failed}')::int - (SELECT devices FROM flag_base)),
  'warn 1', 'a device failing its check is counted');
UPDATE public.user_devices SET integrity_verdict = '{"status": "fail", "reasons": ["alarm_test"]}'
WHERE id = 'e125dddd-0000-4000-8000-000000000002';
UPDATE public.user_devices SET integrity_verdict = '{"status": "fail", "reasons": ["alarm_test_again"]}'
WHERE id = 'e125dddd-0000-4000-8000-000000000001';
SELECT is(pg_temp.sec('{checks,device_integrity,status}') || ' '
          || (pg_temp.sec('{checks,device_integrity,accounts_failed}')::int - (SELECT devices FROM flag_base)),
  'fail 2', 'accounts, not attempts: the same handset failing again is still one');
SELECT is(pg_temp.sec('{checks,fraud_flags,new}')::int - (SELECT flags FROM flag_base), 2,
  'and integrity failures are not counted twice among the fraud flags');

SELECT pg_temp.put_config('ops.security_window_minutes', '1');
SELECT is(pg_temp.sec('{window_minutes}'), '5', 'the window is at least five minutes');
SELECT pg_temp.put_config('ops.security_window_minutes', '60');
SELECT pg_temp.put_config('ops.security_webhook_refusals', '2.5');
SELECT is(pg_temp.sec('{checks,webhook_signatures,fail_at}'), '10',
  'a threshold of the wrong shape falls back to the default instead of breaking the alarm');
SELECT pg_temp.put_config('ops.security_fraud_flags', '0');
SELECT is(pg_temp.sec('{checks,fraud_flags,status}'), 'skipped', 'a limit of 0 switches the check off');
SELECT ok(public.get_security_alarm()::text !~ '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}'
          AND public.get_cost_alarm()::text !~ '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}'
          AND public.get_security_alarm()::text !~ 'alarm125',
  'counts only: no account, device or address in either body');

-- ---------------------------------------------------------------------------------------------
-- 4. The default scope reads meet_moderation_sla, at most as a warning
-- ---------------------------------------------------------------------------------------------
DELETE FROM private.health_checks WHERE check_key = 'meet_moderation_sla';
SELECT is(public.get_health() #>> '{checks,meet_moderation_sla,status}', 'warn',
  'a moderation SLA check that never ran warns');
SELECT private.record_health_check('meet_moderation_sla', 'ok', '{"cases_late": 0}');
SELECT is(public.get_health() #>> '{checks,meet_moderation_sla,status}', 'ok', 'a recent ok is ok');
SELECT private.record_health_check('meet_moderation_sla', 'fail',
  '{"cases_late": 1, "cases_child_safety_late": 1, "reports_late": 0, "reports_child_safety_late": 0}');
SELECT is(public.get_health() #>> '{checks,meet_moderation_sla,status}', 'warn',
  'a child-safety item past its SLA is read as a warning: no deploy is blocked and no outage paged');
SELECT is(public.get_health() #>> '{checks,meet_moderation_sla,recorded_status}', 'fail',
  'but the body says what was recorded');
SELECT is(public.get_health() #>> '{checks,meet_moderation_sla,detail,cases_child_safety_late}', '1',
  'with its counts');
INSERT INTO private.health_checks (check_key, status, checked_at)
VALUES ('meet_moderation_sla', 'ok', now() - interval '2 hours');
SELECT is(public.get_health() #>> '{checks,meet_moderation_sla,status}', 'warn',
  'an ok older than three runs is stale, and warns');
SELECT ok((public.get_health() -> 'checks') ?& ARRAY['outbox', 'audit_partitions', 'audit_chain',
            'backup_dump', 'backup_verify', 'storage_sync', 'ledger_reconcile', 'partitions',
            'analytics_export', 'notifications', 'outbox_stuck', 'payment_exceptions'],
  'and every check the snapshot had before is still there');

SELECT * FROM finish();
ROLLBACK;
