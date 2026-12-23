-- D16 (fix round 2026-12-22). A payout waits for its money instead of being refused. What a customer
-- pays reaches the balance that transfers are taken from on the next business day, and a job's payout
-- is due 24 hours after the customer confirms, so on every weekend and holiday the money is not there
-- yet. The worker asks for the balance first, and with too little it puts the payout off, unsent: no
-- reference and no try is used up, and it comes back a quarter of an hour later.
--
-- A payout that waits counts as never sent, which is what makes it safe to end one and pay again. So
-- `gateway_payout_target`, the only way the worker gets an account number, first writes down that it
-- gave it out; from then on the payout cannot wait any more, whatever becomes of the worker or of the
-- number of tries. Until then it still waits, also when a worker that had it was cut off or met an
-- error. And nobody ends a payout while a worker has it.

CREATE FUNCTION private.balance_wait_alarm_hours()
RETURNS integer
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT least(private.alarm_threshold('payout_balance_wait_alarm_hours', 24), 8760);
$$;

-- `stuck_payouts` asks when a payout that waited was last due, also once it has been sent.
CREATE INDEX outbox_put_off ON private.outbox (aggregate_id) WHERE not_before IS NOT NULL;

-- The payouts that wait: put off by `gateway_defer_outbox`, the only one that writes both this reason
-- and `not_before`, and their account not opened since.
CREATE FUNCTION private.waiting_payouts()
RETURNS TABLE (payout_id uuid, currency char(3), amount_minor bigint, waiting_since timestamptz)
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT p.id, p.currency, p.amount_minor, o.created_at
  FROM private.outbox o
  JOIN public.payouts p ON p.id = o.aggregate_id::uuid
  WHERE o.aggregate = 'payout' AND o.event_type = 'payout.requested' AND o.dispatched_at IS NULL
    AND o.last_error = 'waiting_for_balance' AND o.not_before IS NOT NULL
    AND p.status = 'requested' AND NOT private.payout_is_held(p.id);
$$;

-- Takes a waiting payout's instruction away from the worker, so that the payout can be ended. False
-- when it does not wait, and when a worker has it at this moment, which may be sending it.
CREATE FUNCTION private.stop_waiting_payout(p_payout_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  PERFORM 1 FROM public.payouts p
  WHERE p.id = p_payout_id AND p.status = 'requested' FOR UPDATE;
  IF NOT FOUND OR private.payout_is_held(p_payout_id) THEN
    RETURN false;
  END IF;
  -- Waits for a worker that is just taking it, and then finds it taken.
  UPDATE private.outbox o SET dispatched_at = now()
  WHERE o.aggregate = 'payout' AND o.aggregate_id = p_payout_id::text
    AND o.event_type = 'payout.requested' AND o.dispatched_at IS NULL
    AND o.claimed_at IS NULL AND o.last_error = 'waiting_for_balance' AND o.not_before IS NOT NULL;
  RETURN FOUND;
END $$;

-- Replaced whole. Otherwise the 20261222120430 definition.
CREATE OR REPLACE FUNCTION private.fail_outbox(p_id bigint, p_reason_key text, p_retry boolean DEFAULT true)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  UPDATE private.outbox o
  SET claimed_at = NULL,
      -- One that waits for the balance keeps saying so after an error of our own: its account was not
      -- opened, so it was not sent. And once it was opened, no late answer makes it look unsent again.
      last_error = CASE
        WHEN p_retry AND o.not_before IS NOT NULL
             AND (p_reason_key = 'waiting_for_balance'
                  OR (o.last_error = 'waiting_for_balance' AND starts_with(p_reason_key, 'ERR_')))
          THEN o.last_error
        ELSE left(coalesce(p_reason_key, 'ERR_INTERNAL'), 200) END,
      -- A permanent failure is marked dispatched so it stops being retried; it is still in the
      -- table with its error, which is what an operator needs to see.
      -- An event already closed stays closed: a worker that answers late does not reopen it.
      dispatched_at = CASE WHEN p_retry THEN o.dispatched_at ELSE now() END
  WHERE o.id = p_id;
  RETURN FOUND;
END $$;

-- "Your payout is delayed", once for each job or withdrawal, however many payouts are made for it and
-- whatever delays them.
CREATE FUNCTION private.tell_payout_delayed(p_payout_id uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_payout public.payouts%ROWTYPE;
BEGIN
  SELECT * INTO v_payout FROM public.payouts p WHERE p.id = p_payout_id;
  IF NOT FOUND OR EXISTS (
       SELECT 1 FROM public.notifications n
       JOIN public.payouts p ON p.id::text = n.params ->> 'payout_id'
       WHERE n.user_id = v_payout.beneficiary_id
         AND n.title_key = 'notification.payout.delayed.title'
         AND p.beneficiary_id = v_payout.beneficiary_id
         AND (p.request_id = v_payout.request_id OR p.withdrawal_id = v_payout.withdrawal_id)) THEN
    RETURN;
  END IF;
  PERFORM private.notify(v_payout.beneficiary_id, 'system',
    'notification.payout.delayed.title', 'notification.payout.delayed.body',
    jsonb_build_object('payout_id', p_payout_id, 'amount_minor', v_payout.amount_minor,
                       'currency', v_payout.currency), '/earnings');
END $$;

-- Replaced whole. Otherwise the 20261222120430 definition.
CREATE OR REPLACE FUNCTION private.hold_payout(p_payout_id uuid, p_reason_key text, p_why text DEFAULT NULL)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_payout  public.payouts%ROWTYPE;
  v_reason  text := split_part(p_reason_key, ':', 1);
  v_payment public.payments%ROWTYPE;
BEGIN
  SELECT * INTO v_payout FROM public.payouts p WHERE p.id = p_payout_id FOR UPDATE;
  IF NOT FOUND OR v_payout.status NOT IN ('requested', 'submitted', 'pending') THEN
    RETURN false;
  END IF;
  IF private.payout_is_held(p_payout_id) THEN
    RETURN true;
  END IF;
  IF NOT private.payout_refusal_holds(p_reason_key) THEN
    RETURN false;
  END IF;
  INSERT INTO private.payout_holds (payout_id, reason_key) VALUES (p_payout_id, v_reason);

  -- The job's own payment, which is also what lets an officer of that country close the exception.
  SELECT * INTO v_payment FROM public.payments pm
  WHERE pm.request_id = v_payout.request_id AND pm.kind = 'job'
  ORDER BY pm.status = 'held' DESC, pm.created_at DESC LIMIT 1;
  PERFORM private.open_payment_exception(v_payment.id,
    coalesce(v_payout.gateway, v_payment.gateway, 'internal'), 'payout:' || p_payout_id::text,
    'payout_held', v_payout.amount_minor, v_payout.currency,
    jsonb_strip_nulls(jsonb_build_object('reason', v_reason, 'payout_id', p_payout_id,
      'request_id', v_payout.request_id, 'withdrawal_id', v_payout.withdrawal_id, 'why', p_why)));

  PERFORM private.tell_payout_delayed(p_payout_id);
  RETURN true;
END $$;

-- For the database owner (RB-04): staff hold the payout instead, and release it in the console as any
-- other. True when it is held now.
CREATE FUNCTION private.hold_waiting_payout(p_payout_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF NOT private.stop_waiting_payout(p_payout_id) THEN
    RETURN false;
  END IF;
  RETURN private.hold_payout(p_payout_id, 'gateway_insufficient_balance',
    'It was waiting for the balance and was never sent, so it can be released as it is.');
END $$;

-- Replaced whole. Otherwise the 20261222120490 definition.
CREATE OR REPLACE FUNCTION public.gateway_defer_outbox(p_id bigint, p_reason_key text, p_wait_minutes integer)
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
  IF v_event.event_type = 'payout.requested' THEN
    -- Any other reason, an earlier try or an account given out may mean that it was sent.
    IF p_reason_key <> 'waiting_for_balance' OR v_event.attempts > 1
       OR coalesce(v_event.last_error, 'waiting_for_balance') <> 'waiting_for_balance' THEN
      RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
        DETAIL = 'only a payout that was never sent can wait for the balance';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.payouts p
                   WHERE p.id = v_event.aggregate_id::uuid AND p.status = 'requested'
                     AND p.gateway IS DISTINCT FROM 'manual'
                     AND NOT private.payout_is_held(p.id)) THEN
      PERFORM private.fail_outbox(p_id, p_reason_key, false);
      RETURN false;
    END IF;
    IF v_event.created_at <= now() - make_interval(hours => private.balance_wait_alarm_hours()) THEN
      PERFORM private.tell_payout_delayed(v_event.aggregate_id::uuid);
    END IF;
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

-- One that waited may have been made days ago, so what was asked then is asked again before its
-- account is opened: the account is still there and verified, no chargeback on the job is under
-- review, and the person's balance still covers it. If not the payout is ended, unsent, and the payout
-- run or the withdrawal decides afresh. True when it was.
CREATE FUNCTION private.take_back_waiting_payout(p_payout_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_payout public.payouts%ROWTYPE;
  v_why    text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM private.waiting_payouts() w WHERE w.payout_id = p_payout_id) THEN
    RETURN false;
  END IF;
  -- The job first, then the payout, then the balance: the order the payout run and a chargeback take,
  -- so what is read afterwards holds.
  SELECT * INTO v_payout FROM public.payouts p WHERE p.id = p_payout_id;
  PERFORM 1 FROM public.jobs j WHERE j.request_id = v_payout.request_id FOR UPDATE;
  PERFORM 1 FROM public.payouts p WHERE p.id = p_payout_id FOR UPDATE;
  PERFORM pg_advisory_xact_lock(hashtextextended(
    'available:' || v_payout.beneficiary_id::text || ':' || v_payout.currency, 0));
  -- Once more, now that nothing can change: after a claim that lapsed two workers have it, and the
  -- other one may have opened the account meanwhile and be sending it.
  IF NOT EXISTS (SELECT 1 FROM private.waiting_payouts() w WHERE w.payout_id = p_payout_id) THEN
    RETURN false;
  END IF;
  v_why := CASE
    WHEN EXISTS (SELECT 1 FROM public.payout_accounts pa
                 WHERE pa.id = v_payout.payout_account_id
                   AND (pa.archived_at IS NOT NULL OR pa.verified_at IS NULL))
      THEN 'account_not_verified'
    ELSE private.manual_payout_block(p_payout_id) END;
  IF v_why IS NULL THEN
    RETURN false;
  END IF;
  INSERT INTO private.payout_holds (payout_id, reason_key)
  VALUES (p_payout_id, 'gateway_insufficient_balance');
  PERFORM private.release_held_payout(p_payout_id, NULL,
    'It waited for the balance and was never sent. Taken back: ' || v_why || '.');
  RETURN true;
END $$;

-- Replaced whole. Otherwise the 20261222120450 definition.
CREATE OR REPLACE FUNCTION public.gateway_payout_target(p_payout_id uuid)
RETURNS TABLE (rail public.payout_rail, institution_code text, account_number text,
               holder_name text, country_code char(2), currency char(3))
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_payout public.payouts%ROWTYPE;
BEGIN
  -- No row: the worker sends nothing and closes what it was given.
  IF private.take_back_waiting_payout(p_payout_id) THEN
    RETURN;
  END IF;
  SELECT * INTO v_payout FROM public.payouts p WHERE p.id = p_payout_id;
  IF NOT FOUND THEN
    RETURN;
  END IF;
  IF v_payout.status NOT IN ('requested', 'submitted', 'pending')
     OR v_payout.gateway = 'manual' OR private.payout_is_held(p_payout_id) THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'this payout is finished, held or paid by hand: there is nothing to send';
  END IF;
  -- Committed before the worker sees the number: from here on it may have been sent.
  UPDATE private.outbox o SET last_error = 'account_opened'
  WHERE o.aggregate = 'payout' AND o.aggregate_id = p_payout_id::text
    AND o.event_type = 'payout.requested' AND o.dispatched_at IS NULL;
  RETURN QUERY SELECT t.* FROM private.payout_target(v_payout.payout_account_id,
                                                     'payout:' || v_payout.id::text) t;
END $$;

-- Replaced whole. Otherwise the 20261222120450 definition.
CREATE OR REPLACE FUNCTION public.archive_payout_account(p_payout_account_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_payout record;
BEGIN
  UPDATE public.payout_accounts pa
  SET archived_at = now(), verified_at = NULL, is_default = false
  WHERE pa.id = p_payout_account_id AND pa.user_id = v_uid AND pa.archived_at IS NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYOUT_ACCOUNT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.payout_accounts pa
                 WHERE pa.user_id = v_uid AND pa.is_default) THEN
    UPDATE public.payout_accounts pa SET is_default = true
    WHERE pa.id = (SELECT x.id FROM public.payout_accounts x
                   WHERE x.user_id = v_uid AND x.archived_at IS NULL
                   ORDER BY x.verified_at IS NULL, x.created_at DESC LIMIT 1);
  END IF;
  -- What nobody has sent yet: by hand and not taken, or waiting for the balance.
  FOR v_payout IN
    SELECT p.id, p.gateway FROM public.payouts p
    WHERE p.payout_account_id = p_payout_account_id AND p.status = 'requested'
    ORDER BY p.id FOR UPDATE
  LOOP
    IF v_payout.gateway = 'manual' OR private.stop_waiting_payout(v_payout.id) THEN
      PERFORM private.record_payout_result(v_payout.id, 'failed', v_payout.gateway, NULL, 0,
                                           'gateway_account_invalid');
    END IF;
  END LOOP;
  PERFORM private.audit_write('payout_account.archived', 'payout_accounts',
    p_payout_account_id::text, NULL, NULL, NULL);
  RETURN true;
END $$;

-- Replaced whole. Otherwise the 20261222120450 definition.
CREATE OR REPLACE FUNCTION private.stuck_payouts(p_hours integer)
RETURNS TABLE (payout_id uuid, status public.payout_status, currency char(3), amount_minor bigint,
               country_code char(2), stuck_since timestamptz, last_checked_at timestamptz)
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT p.id, p.status, p.currency, p.amount_minor, pr.country_code,
         greatest(p.created_at, c.created_at, w.due_at), c.created_at
  FROM public.payouts p
  LEFT JOIN LATERAL (SELECT sc.created_at FROM private.stuck_payout_checks sc
                     WHERE sc.payout_id = p.id ORDER BY sc.id DESC LIMIT 1) c ON true
  -- One that waited for the balance is late from when it was last due, not from when it was made.
  LEFT JOIN LATERAL (SELECT max(o.not_before) AS due_at FROM private.outbox o
                     WHERE o.aggregate_id = p.id::text AND o.not_before IS NOT NULL
                       AND o.event_type = 'payout.requested') w ON true
  LEFT JOIN public.profiles pr ON pr.user_id = p.beneficiary_id
  WHERE p_hours > 0
    -- `payouts_open`'s own predicate, so the probe reads that index and never the table, which
    -- gains a row for every job and every withdrawal.
    AND p.status IN ('requested', 'submitted', 'pending')
    -- Implied by the line below; it lets the index bound the scan by its own column.
    AND p.created_at < now() - make_interval(hours => p_hours)
    AND greatest(p.created_at, c.created_at, w.due_at) < now() - make_interval(hours => p_hours)
    -- Held for staff, waiting for the balance or paid by hand: the money alarm counts each of those
    -- by itself.
    AND NOT private.payout_is_held(p.id)
    AND NOT EXISTS (SELECT 1 FROM private.waiting_payouts() x WHERE x.payout_id = p.id)
    AND p.gateway IS DISTINCT FROM 'manual'
  ORDER BY 6;
$$;

-- Replaced whole. Otherwise the 20261222120490 definition.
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

  RETURN jsonb_build_object(
    'status', CASE WHEN EXISTS (SELECT 1 FROM jsonb_each(checks) c
                                WHERE c.value ->> 'status' = 'fail') THEN 'fail'
                   WHEN EXISTS (SELECT 1 FROM jsonb_each(checks) c
                                WHERE c.value ->> 'status' = 'warn') THEN 'warn'
                   ELSE 'ok' END,
    'checked_at', now(), 'checks', checks);
END $$;

REVOKE ALL ON FUNCTION
  private.balance_wait_alarm_hours(),
  private.waiting_payouts(),
  private.stop_waiting_payout(uuid),
  private.tell_payout_delayed(uuid),
  private.hold_waiting_payout(uuid),
  private.take_back_waiting_payout(uuid)
  FROM PUBLIC, anon, authenticated;
