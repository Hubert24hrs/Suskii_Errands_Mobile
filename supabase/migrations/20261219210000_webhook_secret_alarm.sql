-- Audit 2026-12-19b, S.2: an alarm for a gateway whose webhooks are all refused.
--
-- Staging's Flutterwave webhook secret stopped matching the dashboard on 2026-12-14, and every
-- Flutterwave webhook since has been refused. Nothing alarmed. `health?scope=security` fails at
-- `ops.security_webhook_refusals` (10) refused signatures an hour, and a quiet platform refuses one
-- or two a payment: 9 in the whole of 2026-12-19. Charges were still confirmed, because every charge
-- is verified with the gateway directly; a payout whose first answer was lost could not be settled.
--
--   * `get_security_alarm()` gains a `webhook_secret` check. For each gateway it counts the
--     webhooks refused since the gateway last accepted one, over the last 24 hours. It fails at
--     `ops.security_webhook_secret_refusals` (3) and warns at half, and 0 switches it off. A gateway
--     that accepts a webhook starts its count again, so a forged webhook amid real traffic is the
--     other check's business, not this one's. Anything sent to a registered gateway's route that
--     fails verification counts, a probe as much as a real webhook: RB-02 says how to tell them
--     apart. An unregistered route is answered 404 and counts nowhere.
--   * `webhook_events (gateway, received_at)`: the gateway's last accepted webhook is read from an
--     index, not a scan. A probe that scans a table which has quietly grown is how the 2026-11-30
--     outage started.
-- `get_security_alarm()` is replaced whole; otherwise the 20261218180000 definition. Counts and
-- gateway names only: no payload, no person.

CREATE INDEX webhook_events_gateway_received ON public.webhook_events (gateway, received_at);

INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('ops.security_webhook_secret_refusals', NULL, '3', false)
ON CONFLICT DO NOTHING;

-- -----------------------------------------------------------------------------------------------
-- get_security_alarm, replaced whole. Otherwise the 20261218180000 definition.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_security_alarm()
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
  v_secret_max   integer := private.alarm_threshold('ops.security_webhook_secret_refusals', 3);
  v_secret_worst bigint;
  v_secret_by_gw jsonb;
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

  -- A wrong webhook secret (RB-02): a gateway whose webhooks have been refused, and none accepted
  -- since. A quiet platform refuses one or two a payment, which never reaches the count above; and
  -- a forged webhook amid real traffic is not counted here, because the next accepted one starts
  -- the count again. Over the last day, counting only the 15-minute buckets that began after the
  -- gateway's last accepted webhook. A refusal in the same bucket as that webhook is not counted,
  -- because the counter cannot say which came first; one in any later bucket is.
  WITH refused AS (
    SELECT r.gateway, r.bucket_start, r.rejected
    FROM private.webhook_rejections r
    WHERE r.bucket_start > now() - interval '24 hours'
  ), accepted AS (
    SELECT k.gateway,
           (SELECT max(w.received_at) FROM public.webhook_events w
            WHERE w.gateway = k.gateway AND w.signature_valid
              AND w.received_at > now() - interval '24 hours') AS last_at
    FROM (SELECT DISTINCT f.gateway FROM refused f) k
  ), since AS (
    SELECT f.gateway, sum(f.rejected) AS refused
    FROM refused f JOIN accepted a ON a.gateway = f.gateway
    WHERE f.bucket_start > coalesce(a.last_at, '-infinity'::timestamptz)
    GROUP BY f.gateway
  )
  SELECT coalesce(max(s.refused), 0), coalesce(jsonb_object_agg(s.gateway, s.refused), '{}'::jsonb)
  INTO v_secret_worst, v_secret_by_gw
  FROM since s;
  checks := checks || jsonb_build_object('webhook_secret', jsonb_build_object(
    'status', private.alarm_level(CASE WHEN v_secret_max > 0 THEN v_secret_worst END,
                                  (v_secret_max + 1) / 2, v_secret_max),
    'refused_since_accepted', v_secret_by_gw,
    'window_hours', 24,
    'fail_at', v_secret_max));

  SELECT CASE
    WHEN bool_or(value ->> 'status' = 'fail') THEN 'fail'
    WHEN bool_or(value ->> 'status' = 'warn') THEN 'warn'
    ELSE 'ok' END
  INTO v_status
  FROM jsonb_each(checks);

  RETURN jsonb_build_object('status', v_status, 'checked_at', now(),
                            'window_minutes', v_minutes, 'checks', checks);
END $$;
