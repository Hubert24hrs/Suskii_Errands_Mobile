-- Audit 2026-12-19b S.2 (20261219210000): `health?scope=security` fails when a gateway's webhooks
-- have been refused and none accepted since, over the last day. That is what a wrong webhook secret
-- looks like on a quiet platform, where the refusals an hour never reach their own alarm. Driven
-- through the writers that keep the counts: gateway_note_invalid_webhook, and gateway_ingest_webhook
-- for a webhook accepted or refused at its signature.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(17);

CREATE FUNCTION pg_temp.put_config(p_key text, p_value jsonb) RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO public.remote_config (key, country_code, value, client_visible)
  VALUES (p_key, NULL, p_value, false)
  ON CONFLICT (key, country_code) DO UPDATE SET value = EXCLUDED.value;
  SELECT NULL::void;
$fn$;
-- The check's status and what it counted, by gateway, as one string.
CREATE FUNCTION pg_temp.secret() RETURNS text LANGUAGE sql AS $fn$
  SELECT (public.get_security_alarm() #>> '{checks,webhook_secret,status}') || ' '
         || (public.get_security_alarm() #>> '{checks,webhook_secret,refused_since_accepted}');
$fn$;
-- A bucket of refusals at a given time, as gateway_note_invalid_webhook keeps them.
CREATE FUNCTION pg_temp.refused(p_gateway text, p_at timestamptz, p_n integer) RETURNS void
LANGUAGE sql AS $fn$
  INSERT INTO private.webhook_rejections (gateway, bucket_start, rejected)
  VALUES (p_gateway, date_bin('15 minutes', p_at, timestamptz '2000-01-01 00:00:00+00'), p_n)
  ON CONFLICT (gateway, bucket_start) DO UPDATE SET rejected = EXCLUDED.rejected;
  SELECT NULL::void;
$fn$;

DELETE FROM private.webhook_rejections;
DELETE FROM public.webhook_events WHERE gateway IN ('flutterwave', 'paystack');

-- ---------------------------------------------------------------------------------------------
-- 1. Surface
-- ---------------------------------------------------------------------------------------------
SELECT has_index('public', 'webhook_events', 'webhook_events_gateway_received',
  ARRAY['gateway', 'received_at'], 'a gateway''s last accepted webhook is read from an index');
SELECT is((SELECT rc.value #>> '{}' FROM public.remote_config rc
           WHERE rc.key = 'ops.security_webhook_secret_refusals' AND rc.country_code IS NULL
             AND NOT rc.client_visible),
  '3', 'it fails at three refusals by default, a threshold the apps cannot read');
SELECT ok((public.get_security_alarm() -> 'checks') ? 'webhook_secret',
  'the security alarm has the check');
SELECT is(pg_temp.secret(), 'ok {}', 'with nothing refused it is quiet');

-- ---------------------------------------------------------------------------------------------
-- 2. A gateway that has accepted nothing: every refusal in the last day counts
-- ---------------------------------------------------------------------------------------------
SELECT public.gateway_note_invalid_webhook('flutterwave');
SELECT is(pg_temp.secret(), 'ok {"flutterwave": 1}', 'one refusal is counted and is not yet a warning');
SELECT is(public.gateway_ingest_webhook('flutterwave', 'evt-139-refused', false,
    '{"_minimised": true}'::jsonb), NULL::bigint, 'a webhook refused at its signature is not stored');
SELECT is(pg_temp.secret(), 'warn {"flutterwave": 2}', 'and is counted: two warn');
SELECT public.gateway_note_invalid_webhook('flutterwave');
SELECT is(pg_temp.secret(), 'fail {"flutterwave": 3}', 'three fail, and the body says which gateway');
SELECT is((public.get_security_alarm() #>> '{checks,webhook_signatures,status}') || ' '
          || (public.get_security_alarm() #>> '{status}'),
  'ok fail', 'the hourly count, at ten, does not see three; the alarm fails all the same');
SELECT pg_temp.refused('flutterwave', now() - interval '25 hours', 50);
SELECT is(pg_temp.secret(), 'fail {"flutterwave": 3}', 'refusals more than a day old are not counted');

-- ---------------------------------------------------------------------------------------------
-- 3. An accepted webhook starts the gateway's count again
-- ---------------------------------------------------------------------------------------------
SELECT ok(public.gateway_ingest_webhook('flutterwave', 'evt-139-accepted', true,
    '{"_minimised": true}'::jsonb) IS NOT NULL, 'a webhook accepted at its signature is stored');
SELECT is(pg_temp.secret(), 'ok {}', 'and the refusals before it no longer count');
-- Within one transaction the clock stands still, so the bucket after the accepted webhook is
-- written ahead of it.
SELECT pg_temp.refused('flutterwave', now() + interval '15 minutes', 3);
SELECT is(pg_temp.secret(), 'fail {"flutterwave": 3}', 'refusals after it count again');
DELETE FROM private.webhook_rejections WHERE bucket_start > now();

SELECT public.gateway_note_invalid_webhook('paystack') FROM generate_series(1, 3);
SELECT is(pg_temp.secret(), 'fail {"paystack": 3}', 'one gateway accepting does not clear another');

-- ---------------------------------------------------------------------------------------------
-- 4. Configuration
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.put_config('ops.security_webhook_secret_refusals', '6');
SELECT is(pg_temp.secret(), 'warn {"paystack": 3}', 'the threshold is configuration: at six, three warn');
SELECT pg_temp.put_config('ops.security_webhook_secret_refusals', '0');
SELECT is(public.get_security_alarm() #>> '{checks,webhook_secret,status}', 'skipped',
  'a limit of 0 switches the check off');
SELECT ok(public.get_security_alarm()::text !~ '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}'
          AND public.get_security_alarm()::text !~ 'evt-139',
  'gateway names and counts only: no event, no person');

SELECT * FROM finish();
ROLLBACK;
