-- Money that came in and is not in the books sounds the money alarm. One payment page can be paid twice
-- (ADR-0068): the second payment waits in the console's *Payment exceptions* until a person returns it.
-- Until now nobody was told. `payment_exceptions` in the default health check only warns for it, and a
-- warning sends no email.
--
-- `ops.unbooked_payment_alarm_hours` in `remote_config` says after how many hours, 1 when there is no row.
-- 0 switches the check off.

-- Replaced whole. Otherwise the 20261222120500 definition.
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
  v_balance_hours integer := private.balance_wait_alarm_hours();
  v_unbooked_hours integer := least(private.alarm_threshold('ops.unbooked_payment_alarm_hours', 1), 8760);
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

  -- Paid by the gateway after it had ended here, so perhaps twice. Nothing else says so.
  SELECT count(*), min(e.created_at) INTO v_count, v_oldest
  FROM public.payment_exceptions e
  WHERE e.kind = 'payout_paid_after_end' AND e.resolved_at IS NULL;
  checks := checks || jsonb_build_object('payouts_paid_after_end', jsonb_build_object(
    'status', private.alarm_level(v_count, 0, 1),
    'open', v_count,
    'oldest_hours', floor(extract(epoch FROM now() - v_oldest) / 3600)::bigint));

  -- What people have to pay by hand, and the finished jobs that wait for an account to be checked first.
  -- One that may not be paid now is counted, but its wait is not: waiting is right for it. For one that
  -- the balance does not cover that is so for three days: it may never be covered again, it holds up all
  -- of that person's payouts, and only a person can end one of them (RB-04). Once somebody has taken a
  -- payout, how it ended has to be recorded either way.
  WITH open AS (
    SELECT p.status::text AS state, p.currency, p.amount_minor, p.created_at AS since,
           private.manual_payout_block(p.id) AS block
    FROM public.payouts p
    WHERE p.gateway = 'manual' AND p.status IN ('requested', 'submitted')
    UNION ALL
    SELECT 'account_unchecked', w.currency, w.amount_minor, w.waiting_since, NULL
    FROM private.jobs_waiting_for_account_check() w)
  SELECT count(*), min(o.since) FILTER (
           WHERE o.state = 'submitted' OR o.block IS NULL
              OR (o.block = 'balance_short' AND o.since < now() - interval '3 days')),
         jsonb_build_object(
           'waiting', count(*) FILTER (WHERE o.state = 'requested'),
           'taken', count(*) FILTER (WHERE o.state = 'submitted'),
           'blocked', count(*) FILTER (WHERE o.block IS NOT NULL),
           'account_unchecked', count(*) FILTER (WHERE o.state = 'account_unchecked'),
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

  -- Payouts that wait for the balance. It fills by itself on the next business day.
  SELECT count(*), min(w.waiting_since),
         jsonb_build_object('sum_minor', (
           SELECT coalesce(jsonb_object_agg(s.currency, s.total), '{}')
           FROM (SELECT x.currency, sum(x.amount_minor) AS total FROM private.waiting_payouts() x
                 GROUP BY x.currency) s))
  INTO v_count, v_oldest, v_status
  FROM private.waiting_payouts() w;
  checks := checks || jsonb_build_object('payouts_waiting_for_balance', v_status || jsonb_build_object(
    'status', CASE WHEN v_oldest <= now() - make_interval(hours => v_balance_hours) THEN 'fail'
                   WHEN v_count > 0 THEN 'warn'
                   ELSE 'ok' END,
    'waiting', v_count,
    'oldest_hours', floor(extract(epoch FROM now() - v_oldest) / 3600)::bigint,
    'after_hours', v_balance_hours));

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

  -- Money that came in and is not in the books. Only a person gives it back, and the customer has heard
  -- nothing. Of an overcharge, the price is booked and the excess is not. A payment whose charge the
  -- gateway has not named yet closes by itself as a rule, so it has a day.
  WITH open AS (
    SELECT e.kind, e.currency,
           CASE WHEN e.kind = 'customer_overcharged' THEN (e.detail ->> 'excess')::bigint
                ELSE e.amount_minor END AS amount_minor,
           greatest(e.created_at, (e.detail ->> 'reopened_at')::timestamptz) AS since,
           CASE WHEN e.detail ->> 'reason' = 'charge_id_unknown'
                THEN greatest(v_unbooked_hours, 24) ELSE v_unbooked_hours END AS hours
    FROM public.payment_exceptions e
    WHERE e.resolved_at IS NULL
      AND e.kind IN ('late_capture', 'amount_mismatch', 'currency_mismatch', 'unknown_reference',
                     'customer_overcharged'))
  SELECT count(*), min(o.since),
         coalesce(bool_or(o.since <= now() - make_interval(hours => o.hours)), false),
         jsonb_build_object(
           'by_kind', (SELECT coalesce(jsonb_object_agg(s.kind, s.n), '{}')
                       FROM (SELECT x.kind, count(*) AS n FROM open x GROUP BY x.kind) s),
           'sum_minor', (SELECT coalesce(jsonb_object_agg(s.currency, s.total), '{}')
                         FROM (SELECT x.currency, sum(x.amount_minor) AS total FROM open x
                               WHERE x.currency IS NOT NULL GROUP BY x.currency) s))
  INTO v_count, v_oldest, v_person, v_status
  FROM open o;
  checks := checks || jsonb_build_object('unbooked_payments', v_status || jsonb_build_object(
    'status', CASE WHEN v_unbooked_hours = 0 THEN 'skipped'
                   WHEN v_person THEN 'fail'
                   WHEN v_count > 0 THEN 'warn'
                   ELSE 'ok' END,
    'waiting', v_count,
    'oldest_hours', floor(extract(epoch FROM now() - v_oldest) / 3600)::bigint,
    'after_hours', v_unbooked_hours));

  RETURN jsonb_build_object(
    'status', CASE WHEN EXISTS (SELECT 1 FROM jsonb_each(checks) c
                                WHERE c.value ->> 'status' = 'fail') THEN 'fail'
                   WHEN EXISTS (SELECT 1 FROM jsonb_each(checks) c
                                WHERE c.value ->> 'status' = 'warn') THEN 'warn'
                   ELSE 'ok' END,
    'checked_at', now(), 'checks', checks);
END $$;
