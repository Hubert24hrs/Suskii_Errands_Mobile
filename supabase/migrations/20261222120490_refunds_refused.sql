-- B1 and D2 (audit 2026-12-22). A refund the gateway refuses is a customer who is still owed money,
-- so it is never the end of the story in silence:
--   refused for something that can pass (our balance, a setting, our address, our key, too many
--     requests): nothing was sent, so it waits and is tried every hour for five days. The money
--     alarm says that it waits.
--   refused for anything else, or still after five days: `failed`, with an open `refund_failed`
--     exception, and the health check fails until somebody has dealt with it.
--   not clearly answered: `refund_outcome_unknown`, as since 2026-12-17. Nothing sends it again.

ALTER TABLE public.payment_exceptions DROP CONSTRAINT payment_exceptions_kind_check;
ALTER TABLE public.payment_exceptions ADD CONSTRAINT payment_exceptions_kind_check
  CHECK (kind IN ('late_capture', 'amount_mismatch', 'currency_mismatch', 'unknown_reference',
                  'customer_overcharged', 'refund_outcome_unknown', 'chargeback_needs_review',
                  'chargeback_contest', 'earnings_recognise_failed', 'float_release_failed',
                  'payout_held', 'payout_paid_after_end', 'refund_failed'));

-- Replaced whole. Otherwise the 20261219220000 definition.
CREATE OR REPLACE FUNCTION private.record_payment_exception(
  p_payment_id uuid, p_gateway text, p_reference text, p_kind text, p_amount_minor bigint,
  p_currency char(3), p_detail jsonb)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  INSERT INTO public.payment_exceptions AS e (payment_id, gateway, reference, kind, amount_minor,
                                              currency, detail)
  VALUES (p_payment_id, p_gateway, p_reference, p_kind, p_amount_minor, p_currency,
          coalesce(p_detail, '{}'::jsonb))
  ON CONFLICT (gateway, reference, kind) DO UPDATE
  SET payment_id   = coalesce(EXCLUDED.payment_id, e.payment_id),
      amount_minor = EXCLUDED.amount_minor,
      currency     = EXCLUDED.currency,
      -- Flat keys, one change deep: the last reopening carried over, the new report, then what it
      -- replaced. Keys `open_payment_exception` also writes keep its names.
      detail = jsonb_strip_nulls(jsonb_build_object(
                 'reopened_at', e.detail -> 'reopened_at',
                 'previous_resolution', e.detail -> 'previous_resolution'))
               || EXCLUDED.detail
               || jsonb_strip_nulls(jsonb_build_object(
                    'previous_reason',
                    CASE WHEN (e.detail ->> 'reason') IS DISTINCT FROM (EXCLUDED.detail ->> 'reason')
                         THEN e.detail -> 'reason' END,
                    'previous_amount_minor',
                    CASE WHEN e.amount_minor IS DISTINCT FROM EXCLUDED.amount_minor
                         THEN e.amount_minor END))
               || CASE WHEN e.resolved_at IS NOT NULL
                       THEN jsonb_build_object('reopened_at', now(),
                                               'previous_resolution', e.resolution)
                       ELSE '{}'::jsonb END,
      resolved_at = NULL, resolved_by = NULL, resolution = NULL
  -- A new reason, never its absence: a later report that names none does not erase one that did.
  WHERE (EXCLUDED.detail ? 'reason'
         AND (e.detail ->> 'reason') IS DISTINCT FROM (EXCLUDED.detail ->> 'reason'))
     OR (e.kind IN ('refund_outcome_unknown', 'refund_failed') AND e.resolved_at IS NOT NULL);
  PERFORM private.record_health_check('payment_exception', 'warn',
    jsonb_build_object('kind', p_kind, 'gateway', p_gateway));
END $$;

-- One row for each refund, open until somebody has dealt with it.
CREATE FUNCTION private.report_failed_refund(p_refund_id uuid, p_reason_key text)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_refund  public.refunds%ROWTYPE;
  v_payment public.payments%ROWTYPE;
BEGIN
  SELECT * INTO v_refund FROM public.refunds r WHERE r.id = p_refund_id;
  SELECT * INTO v_payment FROM public.payments p WHERE p.id = v_refund.payment_id;
  PERFORM private.record_payment_exception(v_payment.id, coalesce(v_payment.gateway, 'unknown'),
    'refund:' || p_refund_id::text, 'refund_failed', v_refund.amount_minor, v_refund.currency,
    jsonb_strip_nulls(jsonb_build_object('refund_id', p_refund_id,
      'reason', coalesce(p_reason_key, 'gateway_refused'), 'request_id', v_refund.request_id,
      'charge_id', v_payment.gateway_charge_id,
      'charge_reference', v_payment.gateway_reference,
      'why', CASE
        WHEN p_reason_key = 'ERR_REFUND_NOT_FOUND' THEN 'This payment has no charge on a gateway, '
          'so there is nothing for one to send back.'
        -- A worker older than this migration called these refusals too.
        WHEN p_reason_key IS NULL OR p_reason_key ~ '^gateway_http_[235]' THEN 'It may have been '
          'sent all the same. Look for it on the gateway before you send it again.' END)));
END $$;

-- Replaced whole. Otherwise the 20260921121100 definition.
CREATE OR REPLACE FUNCTION private.fail_refund(p_refund_id uuid, p_reason_key text)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  -- The ledger is untouched: the platform still owes the money, which is the truthful position
  -- until it actually reaches the customer. A failed refund is an ops problem, not an accounting
  -- one.
  UPDATE public.refunds r SET status = 'failed' WHERE r.id = p_refund_id AND r.status = 'pending';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_REFUND_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  PERFORM private.emit_event('payment', p_refund_id::text, 'refund.failed',
    jsonb_build_object('refund_id', p_refund_id, 'reason_key', p_reason_key));
  -- Failed by hand because the bank has already repaid the customer: nothing is owed (RB-02).
  IF p_reason_key IS DISTINCT FROM 'charged_back' THEN
    PERFORM private.report_failed_refund(p_refund_id, p_reason_key);
  END IF;
  RETURN true;
END $$;

-- ---------------------------------------------------------------------------------------------
-- An event that comes back later. The worker says that nothing was sent and when to try again; the
-- try is handed back, so waiting never uses the tries up.
-- ---------------------------------------------------------------------------------------------
-- Set when a worker put the event off, NULL for every other event.
ALTER TABLE private.outbox ADD COLUMN not_before timestamptz;

-- Replaced whole. Otherwise the 20260921121600 definition.
CREATE OR REPLACE FUNCTION private.claim_outbox(
  p_aggregates text[], p_limit integer DEFAULT 50, p_max_attempts smallint DEFAULT 8,
  p_stale_after interval DEFAULT interval '5 minutes')
RETURNS TABLE (id bigint, aggregate text, aggregate_id text, event_type text, payload jsonb,
               attempts smallint)
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  RETURN QUERY
  WITH claimed AS (
    SELECT o.id
    FROM private.outbox o
    WHERE o.dispatched_at IS NULL
      AND o.aggregate = ANY (p_aggregates)
      AND o.attempts < p_max_attempts
      AND (o.not_before IS NULL OR o.not_before <= now())
      -- Either never claimed, or claimed by a worker that has since died.
      AND (o.claimed_at IS NULL OR o.claimed_at < now() - p_stale_after)
    ORDER BY o.id
    LIMIT least(greatest(coalesce(p_limit, 50), 1), 500)
    FOR UPDATE SKIP LOCKED
  )
  UPDATE private.outbox o
  SET claimed_at = now(),
      -- A payout that waits for the balance was never sent (`private.waiting_payouts`), so a worker
      -- that was cut off while it had one has used up no try: the next one starts from the beginning.
      attempts = CASE WHEN o.last_error = 'waiting_for_balance' AND o.not_before IS NOT NULL THEN 1
                      ELSE o.attempts + 1 END
  FROM claimed c
  WHERE o.id = c.id
  RETURNING o.id, o.aggregate, o.aggregate_id, o.event_type, o.payload, o.attempts;
END $$;

-- Replaced whole. Otherwise the 20261222120450 definition.
CREATE OR REPLACE FUNCTION private.payments_worker_due()
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM private.outbox o
                 WHERE o.aggregate IN ('payment', 'payout') AND o.dispatched_at IS NULL
                   AND o.attempts < 8
                   AND (o.not_before IS NULL OR o.not_before <= now())
                   AND (o.claimed_at IS NULL OR o.claimed_at < now() - interval '5 minutes'))
      OR EXISTS (SELECT 1 FROM public.payouts o
                 WHERE o.status IN ('submitted', 'pending') AND o.gateway IS DISTINCT FROM 'manual'
                   AND o.created_at > now() - interval '30 minutes')
      OR (extract(minute FROM now())::integer % 5 = 0
          AND (EXISTS (SELECT 1 FROM public.payments p
                       WHERE p.status = 'pending' AND p.gateway_reference IS NOT NULL)
               OR EXISTS (SELECT 1 FROM public.payouts o
                          WHERE o.status IN ('submitted', 'pending')
                            AND o.gateway IS DISTINCT FROM 'manual')));
$$;

-- True while the event waits. False when it is closed: finished already, or a refund that has now
-- been refused for five days, which ends as `failed` here, in the same step.
CREATE FUNCTION public.gateway_defer_outbox(p_id bigint, p_reason_key text, p_wait_minutes integer)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_event private.outbox%ROWTYPE;
BEGIN
  IF p_id IS NULL OR p_reason_key IS NULL OR p_wait_minutes IS NULL
     OR p_wait_minutes NOT BETWEEN 1 AND 1440 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_event FROM private.outbox o
  WHERE o.id = p_id AND o.dispatched_at IS NULL FOR UPDATE;
  IF NOT FOUND THEN
    RETURN false;
  END IF;
  IF v_event.event_type = 'refund.requested' AND v_event.created_at < now() - interval '5 days' THEN
    -- Unless a person has recorded how it ended meanwhile.
    IF EXISTS (SELECT 1 FROM public.refunds r
               WHERE r.id = v_event.aggregate_id::uuid AND r.status = 'pending') THEN
      PERFORM private.fail_refund(v_event.aggregate_id::uuid, p_reason_key);
      UPDATE public.payment_exceptions e
      SET detail = e.detail || jsonb_build_object('why', 'It was tried again and again for five '
                                                         'days and refused each time.')
      WHERE e.kind = 'refund_failed' AND e.reference = 'refund:' || v_event.aggregate_id
        AND e.resolved_at IS NULL;
    END IF;
    PERFORM private.fail_outbox(p_id, p_reason_key, false);
    RETURN false;
  END IF;
  UPDATE private.outbox o
  SET claimed_at = NULL, attempts = greatest(o.attempts - 1, 0),
      not_before = now() + make_interval(mins => p_wait_minutes),
      last_error = left(p_reason_key, 200)
  WHERE o.id = p_id;
  RETURN true;
END $$;

-- ---------------------------------------------------------------------------------------------
-- Sending one again, for the database owner (RB-02): after the reason is fixed, or after a person
-- has seen on the gateway that nothing was sent.
-- ---------------------------------------------------------------------------------------------
CREATE FUNCTION private.ask_for_refund(p_refund public.refunds)
RETURNS bigint
LANGUAGE sql
SET search_path = ''
AS $$
  SELECT private.emit_event('payment', p_refund.id::text, 'refund.requested',
    jsonb_build_object('refund_id', p_refund.id, 'payment_id', p_refund.payment_id,
                       'request_id', p_refund.request_id, 'amount_minor', p_refund.amount_minor,
                       'currency', p_refund.currency, 'reason_code', p_refund.reason_code));
$$;

-- Replaced whole. Otherwise the 20260922120400 definition.
CREATE OR REPLACE FUNCTION private.refunds_request_execution()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  PERFORM private.ask_for_refund(NEW);
  RETURN NULL;
END $$;

-- Whether the customer's bank has the money of this refund: a chargeback on its job or payment is
-- under review, or one on its payment is booked. Open reviews only: resolving the review is what
-- lets the refund go. The refund's own payment is asked separately because the job-wide test leaves
-- tips out.
CREATE FUNCTION private.refund_charged_back(p_request_id uuid, p_payment_id uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT private.chargeback_review_open(p_request_id)
     OR EXISTS (SELECT 1 FROM public.payment_exceptions e
                WHERE e.payment_id = p_payment_id AND e.kind = 'chargeback_needs_review'
                  AND e.resolved_at IS NULL)
     OR EXISTS (SELECT 1 FROM ledger.transactions t
                WHERE t.kind = 'chargeback'
                  AND t.idempotency_key = 'chargeback:' || p_payment_id::text);
$$;

-- Replaced whole. Otherwise the 20261219220000 definition.
CREATE OR REPLACE FUNCTION public.gateway_refund_begin(p_refund_id uuid)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_refund public.refunds%ROWTYPE;
BEGIN
  IF p_refund_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = 'P0001';
  END IF;
  -- The job before the refund, the order `record_chargeback` takes them in: a chargeback arriving
  -- now is either seen below or waits until this attempt is written down.
  PERFORM 1 FROM public.jobs j
  WHERE j.request_id = (SELECT r.request_id FROM public.refunds r WHERE r.id = p_refund_id)
  FOR UPDATE;
  SELECT * INTO v_refund FROM public.refunds r WHERE r.id = p_refund_id FOR UPDATE;
  IF NOT FOUND OR v_refund.status <> 'pending' THEN
    RETURN 'done';
  END IF;
  IF private.refund_charged_back(v_refund.request_id, v_refund.payment_id) THEN
    RAISE EXCEPTION 'ERR_CHARGEBACK_NEEDS_REVIEW' USING ERRCODE = 'P0001',
      DETAIL = 'the customer''s bank has taken this payment back: finance decides this refund';
  END IF;
  INSERT INTO private.refund_attempts (refund_id) VALUES (p_refund_id)
  ON CONFLICT (refund_id) DO NOTHING;
  RETURN CASE WHEN FOUND THEN 'send' ELSE 'hold' END;
END $$;

CREATE FUNCTION private.send_refund_again(p_refund_id uuid, p_note text)
RETURNS bigint
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_refund public.refunds%ROWTYPE;
  v_event  bigint;
BEGIN
  IF p_refund_id IS NULL OR length(btrim(coalesce(p_note, ''))) NOT BETWEEN 3 AND 500 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'say what you saw on the gateway';
  END IF;
  -- The job before the refund, as `gateway_refund_begin` takes them.
  PERFORM 1 FROM public.jobs j
  WHERE j.request_id = (SELECT r.request_id FROM public.refunds r WHERE r.id = p_refund_id)
  FOR UPDATE;
  SELECT * INTO v_refund FROM public.refunds r WHERE r.id = p_refund_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_REFUND_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_refund.status NOT IN ('failed', 'pending') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'this refund has been paid';
  END IF;
  -- The written attempt is taken away below, and it is what stops a second send. So not while a
  -- worker may be sending: only once the event is closed, or its tries are used up.
  IF EXISTS (SELECT 1 FROM private.outbox o
             WHERE o.aggregate = 'payment' AND o.aggregate_id = p_refund_id::text
               AND o.event_type = 'refund.requested' AND o.dispatched_at IS NULL
               AND (o.attempts < 8 OR o.claimed_at > now() - interval '5 minutes')) THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'it is still being tried and goes by itself';
  END IF;
  IF private.refund_charged_back(v_refund.request_id, v_refund.payment_id) THEN
    RAISE EXCEPTION 'ERR_CHARGEBACK_NEEDS_REVIEW' USING ERRCODE = 'P0001',
      DETAIL = 'the customer''s bank has taken this payment back: finance decides this refund';
  END IF;

  UPDATE private.outbox o SET dispatched_at = now()
  WHERE o.aggregate = 'payment' AND o.aggregate_id = p_refund_id::text
    AND o.event_type = 'refund.requested' AND o.dispatched_at IS NULL;
  UPDATE public.refunds r SET status = 'pending' WHERE r.id = p_refund_id AND r.status = 'failed';
  PERFORM public.gateway_refund_unsent(p_refund_id);
  UPDATE public.payment_exceptions e
  SET resolved_at = now(), resolution = 'Sent again. ' || btrim(p_note)
  WHERE e.reference = 'refund:' || p_refund_id::text
    AND e.kind IN ('refund_failed', 'refund_outcome_unknown') AND e.resolved_at IS NULL;
  v_event := private.ask_for_refund(v_refund);
  PERFORM private.audit_write('refund.sent_again', 'refunds', p_refund_id::text,
    jsonb_build_object('status', v_refund.status), jsonb_build_object('status', 'pending'));
  RETURN v_event;
END $$;

-- ---------------------------------------------------------------------------------------------
-- The two alarms.
-- ---------------------------------------------------------------------------------------------
-- Replaced whole. Otherwise the 20261218180000 definition.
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
  v_refund_failed bigint;
  v_sla         jsonb;
BEGIN
  -- Outbox backlog. Skipped until a dispatcher exists and ops sets the threshold, otherwise
  -- every environment would report failure for undelivered events nobody consumes yet.
  -- An event that was put off counts from when it is due.
  SELECT count(*), greatest(extract(epoch FROM now() - min(greatest(created_at, not_before))), 0)::integer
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

  -- Payment exceptions nobody has resolved (P.1, audit 2026-12-17). A refund that was refused, or
  -- whose outcome is unknown, is money a customer may still be owed, so it fails the check and
  -- the uptime check pages; any other open exception warns. Small table, resolved_at filtered:
  -- cheap.
  SELECT count(*), count(*) FILTER (WHERE e.kind = 'refund_outcome_unknown'),
         count(*) FILTER (WHERE e.kind = 'refund_failed')
  INTO v_exc_open, v_refund_held, v_refund_failed
  FROM public.payment_exceptions e WHERE e.resolved_at IS NULL;
  checks := checks || jsonb_build_object('payment_exceptions', jsonb_build_object(
    'status', CASE WHEN v_refund_held + v_refund_failed > 0 THEN 'fail'
                   WHEN v_exc_open > 0 THEN 'warn' ELSE 'ok' END,
    'open', v_exc_open,
    'refunds_held', v_refund_held,
    'refunds_failed', v_refund_failed));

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

-- Replaced whole. Otherwise the 20261222120480 definition.
CREATE OR REPLACE FUNCTION public.get_money_alarm()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_job_hours     integer := private.stalled_job_hours();
  v_payout_hours  integer := private.stuck_payout_hours();
  v_dispute_hours integer := private.overdue_dispute_hours();
  v_by_hand_hours integer := least(private.alarm_threshold('payouts.by_hand_alarm_hours', 12), 8760);
  v_balance_hours integer := least(private.alarm_threshold('payout_balance_wait_alarm_hours', 24), 8760);
  v_person        boolean;
  v_count         bigint;
  v_oldest        timestamptz;
  v_status        jsonb;
  checks          jsonb;
BEGIN
  SELECT coalesce(sum(g.n), 0), min(g.oldest), coalesce(jsonb_object_agg(g.status, g.n), '{}')
  INTO v_count, v_oldest, v_status
  FROM (SELECT s.status, count(*) AS n, min(s.stalled_since) AS oldest
        FROM private.stalled_paid_jobs(v_job_hours) s
        GROUP BY s.status) g;
  checks := jsonb_build_object('stalled_paid_jobs', jsonb_build_object(
    'status', private.alarm_level(CASE WHEN v_job_hours > 0 THEN v_count END, 0, 1),
    'stalled', v_count,
    'by_status', v_status,
    'oldest_hours', floor(extract(epoch FROM now() - v_oldest) / 3600)::bigint,
    'after_hours', v_job_hours));

  SELECT coalesce(sum(g.n), 0), min(g.oldest), coalesce(jsonb_object_agg(g.status, g.n), '{}')
  INTO v_count, v_oldest, v_status
  FROM (SELECT s.status, count(*) AS n, min(s.stuck_since) AS oldest
        FROM private.stuck_payouts(v_payout_hours) s
        GROUP BY s.status) g;
  checks := checks || jsonb_build_object('stuck_payouts', jsonb_build_object(
    'status', private.alarm_level(CASE WHEN v_payout_hours > 0 THEN v_count END, 0, 1),
    'stuck', v_count,
    'by_status', v_status,
    'oldest_hours', floor(extract(epoch FROM now() - v_oldest) / 3600)::bigint,
    'after_hours', v_payout_hours));

  -- `oldest_hours` counts from the deadline, not from the opening: how late, not how old.
  SELECT coalesce(sum(g.n), 0), min(g.oldest), coalesce(jsonb_object_agg(g.status, g.n), '{}')
  INTO v_count, v_oldest, v_status
  FROM (SELECT s.status, count(*) AS n, min(s.due_at) AS oldest
        FROM private.overdue_disputes(v_dispute_hours) s
        GROUP BY s.status) g;
  checks := checks || jsonb_build_object('overdue_disputes', jsonb_build_object(
    'status', private.alarm_level(CASE WHEN v_dispute_hours > 0 THEN v_count END, 0, 1),
    'overdue', v_count,
    'by_status', v_status,
    'oldest_hours', floor(extract(epoch FROM now() - v_oldest) / 3600)::bigint,
    'after_hours', v_dispute_hours));

  -- From the holds and not from their exceptions, so closing the exception does not quiet it.
  SELECT coalesce(sum(g.n), 0), min(g.oldest), coalesce(jsonb_object_agg(g.reason_key, g.n), '{}')
  INTO v_count, v_oldest, v_status
  FROM (SELECT h.reason_key, count(*) AS n, min(h.held_at) AS oldest
        FROM private.payout_holds h WHERE h.ended_at IS NULL
        GROUP BY h.reason_key) g;
  checks := checks || jsonb_build_object('held_payouts', jsonb_build_object(
    'status', private.alarm_level(v_count, 0, 1),
    'held', v_count,
    'by_reason', v_status,
    'oldest_hours', floor(extract(epoch FROM now() - v_oldest) / 3600)::bigint));

  -- One that may not be paid now is counted, but its wait is not: waiting is right for it. Once
  -- somebody has taken it, how it ended has to be recorded either way.
  WITH open AS (
    SELECT p.status, p.currency, p.amount_minor, p.created_at,
           private.manual_payout_block(p.id) IS NOT NULL AS blocked
    FROM public.payouts p
    WHERE p.gateway = 'manual' AND p.status IN ('requested', 'submitted'))
  SELECT count(*), min(o.created_at) FILTER (WHERE o.status = 'submitted' OR NOT o.blocked),
         jsonb_build_object(
           'waiting', count(*) FILTER (WHERE o.status = 'requested'),
           'taken', count(*) FILTER (WHERE o.status = 'submitted'),
           'blocked', count(*) FILTER (WHERE o.blocked),
           'sum_minor', (SELECT coalesce(jsonb_object_agg(s.currency, s.total), '{}')
                         FROM (SELECT x.currency, sum(x.amount_minor) AS total FROM open x
                               GROUP BY x.currency) s))
  INTO v_count, v_oldest, v_status
  FROM open o;
  checks := checks || jsonb_build_object('payouts_by_hand', v_status || jsonb_build_object(
    'status', CASE WHEN v_by_hand_hours = 0 THEN 'skipped'
                   WHEN v_oldest < now() - make_interval(hours => v_by_hand_hours) THEN 'fail'
                   WHEN v_count > 0 THEN 'warn'
                   ELSE 'ok' END,
    'oldest_hours', floor(extract(epoch FROM now() - v_oldest) / 3600)::bigint,
    'after_hours', v_by_hand_hours));

  -- Refunds that wait to be tried again. The balance fills by itself on most days, so it has some
  -- hours; a setting, an address or a key waits for a person from the first minute.
  WITH waiting AS (
    SELECT r.amount_minor, r.currency, o.created_at, o.last_error,
           private.payout_refusal_holds(o.last_error)
             AND o.last_error <> 'gateway_insufficient_balance' AS needs_person
    FROM private.outbox o
    JOIN public.refunds r ON r.id::text = o.aggregate_id AND r.status = 'pending'
    WHERE o.aggregate = 'payment' AND o.event_type = 'refund.requested'
      AND o.dispatched_at IS NULL AND o.not_before IS NOT NULL)
  SELECT count(*), min(w.created_at), coalesce(bool_or(w.needs_person), false),
         jsonb_build_object(
           'by_reason', (SELECT coalesce(jsonb_object_agg(s.last_error, s.n), '{}')
                         FROM (SELECT x.last_error, count(*) AS n FROM waiting x
                               GROUP BY x.last_error) s),
           'sum_minor', (SELECT coalesce(jsonb_object_agg(s.currency, s.total), '{}')
                         FROM (SELECT x.currency, sum(x.amount_minor) AS total FROM waiting x
                               GROUP BY x.currency) s))
  INTO v_count, v_oldest, v_person, v_status
  FROM waiting w;
  checks := checks || jsonb_build_object('refunds_waiting', v_status || jsonb_build_object(
    'status', CASE WHEN v_person OR v_oldest <= now() - make_interval(hours => v_balance_hours) THEN 'fail'
                   WHEN v_count > 0 THEN 'warn'
                   ELSE 'ok' END,
    'waiting', v_count,
    'oldest_hours', floor(extract(epoch FROM now() - v_oldest) / 3600)::bigint,
    'after_hours', v_balance_hours));

  RETURN jsonb_build_object(
    'status', CASE WHEN EXISTS (SELECT 1 FROM jsonb_each(checks) c
                                WHERE c.value ->> 'status' = 'fail') THEN 'fail'
                   WHEN EXISTS (SELECT 1 FROM jsonb_each(checks) c
                                WHERE c.value ->> 'status' = 'warn') THEN 'warn'
                   ELSE 'ok' END,
    'checked_at', now(), 'checks', checks);
END $$;

REVOKE ALL ON FUNCTION
  private.report_failed_refund(uuid, text),
  private.ask_for_refund(public.refunds),
  private.refund_charged_back(uuid, uuid),
  private.send_refund_again(uuid, text),
  public.gateway_defer_outbox(bigint, text, integer)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.gateway_defer_outbox(bigint, text, integer) TO service_role;

-- Refunds that were refused before today have no row yet, and each is a customer still owed. The
-- reason is in their event while it is kept (30 days); one failed because the bank had repaid the
-- customer needs no row.
SELECT private.report_failed_refund(r.id, e.reason_key)
FROM public.refunds r
LEFT JOIN LATERAL (SELECT o.payload ->> 'reason_key' AS reason_key FROM private.outbox o
                   WHERE o.aggregate = 'payment' AND o.aggregate_id = r.id::text
                     AND o.event_type = 'refund.failed'
                   ORDER BY o.id DESC LIMIT 1) e ON true
WHERE r.status = 'failed' AND e.reason_key IS DISTINCT FROM 'charged_back';
