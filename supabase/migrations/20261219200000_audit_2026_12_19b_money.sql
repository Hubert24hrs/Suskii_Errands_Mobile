-- Audit 2026-12-19b (docs/audit/AUDIT-2026-12-19b.md): four defects in the chargeback hold and the
-- payout run that #232 and #234 added the same day (A.1 to A.4), and a column nothing wrote (A.5).
-- A.1, A.3 and A.4 need a chargeback under review, and no gateway we integrate reports one to the
-- database on its own yet (payments-webhook acts only on the development provider's); A.2 and A.5
-- are live.
--
-- A.1 `chargeback_reserve_minor` netted a tip's chargeback against the job's hold. A tip is charged
--     back under the job's request with kind `chargeback`, so the bank taking back a tip released
--     as much of the job's held share as the tip had credited the provider, and that part of the
--     job's earnings could be withdrawn while finance still had the job's own chargeback. A tip's
--     chargeback no longer counts as taken back, as `chargeback_review_open` already leaves tips
--     aside.
-- A.2 `pay_out_settled_jobs` left a job whose share is nothing waiting on every run while the
--     provider had money anywhere else: the OD-78 branch fired with nothing held at all. A job now
--     waits only when it has a share to pay and another job's hold is what stops it, as ADR-0060
--     intends; otherwise it settles as it did before #234.
-- A.3 `pay_out_settled_jobs` decided which jobs were under review once, when its loop opened, and
--     never locked a job, so a review committed mid-run could still be paid out, after which the
--     job dropped out of the hold. Each job is now locked, read again and checked again before it
--     is paid. `gateway_record_chargeback` holds the job's lock until its review row is written,
--     so the run waits for it and then sees the review.
-- A.4 `approve_withdrawal` could pay out what the hold had set aside: only the request was checked.
--     A review that opened between the request and the approval left the withdrawal approvable.
--     Approving now refuses while a hold is open and reaches into it. Without a hold, approval is
--     unchanged: a withdrawal inserted by an operator never passed the balance guard, and the
--     admin console's end-to-end test approves one.
-- A.5 `jobs.settled_at` was never written, so `analytics.jobs_daily.jobs_settled` was always zero.
--     Found on the end-to-end run of 2026-12-19, whose job settled with the column empty.

-- -----------------------------------------------------------------------------------------------
-- chargeback_reserve_minor, replaced whole. Otherwise the 20261219190000 definition.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.chargeback_reserve_minor(p_user uuid, p_currency char(3))
RETURNS bigint
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  -- Each job the payout run would pay but for the review, with the run's own test and amount
  -- (`pay_out_settled_jobs`), less whatever has already been taken back from the provider against
  -- the job: finance's adjustment after a lost review (RB-02), or a chargeback posted later.
  -- Earnings taken back have left the balance once and are not held a second time. Only debits
  -- count as taken back: a split dispute decision (`refund`) and a cancellation fee
  -- (`cancellation`) credit the provider's share under the same kinds, and netting that credit
  -- would cancel finance's take-back and hold the share twice. Tips and goods money credited on
  -- the job are not its earnings and are never held, and so a tip's chargeback, which is posted
  -- under the job's request, takes back the tip and none of the job's earnings: a tip aside, as
  -- `chargeback_review_open` reads it (A.1).
  SELECT coalesce(sum(greatest(
           greatest(j.net_minor - coalesce(j.actual_gateway_fee_minor, 0), 0)
           - coalesce((SELECT sum(greatest(e.amount_minor, 0))
                       FROM ledger.transactions t
                       JOIN ledger.entries e ON e.transaction_id = t.id
                       JOIN ledger.accounts a ON a.id = e.account_id
                       WHERE t.request_id = j.request_id
                         AND t.kind IN ('chargeback', 'adjustment', 'refund', 'cancellation')
                         AND NOT EXISTS (SELECT 1 FROM public.payments tp
                                         WHERE tp.request_id = j.request_id AND tp.kind = 'tip'
                                           AND t.idempotency_key = 'chargeback:' || tp.id::text)
                         AND a.owner_kind = 'user' AND a.owner_id = p_user
                         AND a.account_type = 'provider_earnings'
                         AND a.currency = p_currency), 0),
           0)), 0)::bigint
  FROM public.jobs j
  JOIN public.requests r ON r.id = j.request_id
  WHERE j.provider_id = p_user AND j.currency = p_currency
    AND r.status = 'settlement_pending'
    AND NOT EXISTS (SELECT 1 FROM public.payouts p
                    WHERE p.request_id = j.request_id
                      AND p.status IN ('requested', 'submitted', 'pending', 'succeeded'))
    AND private.chargeback_review_open(j.request_id)
$$;
REVOKE ALL ON FUNCTION private.chargeback_reserve_minor(uuid, char) FROM PUBLIC, anon, authenticated;

-- -----------------------------------------------------------------------------------------------
-- pay_out_settled_jobs, replaced whole. Otherwise the 20261219190000 definition.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.pay_out_settled_jobs(p_limit integer DEFAULT 100)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_count integer := 0;
  v_row   record;
  v_share bigint;
  v_owed  bigint;
  v_avail bigint;
  v_held  bigint;
BEGIN
  IF NOT coalesce((SELECT (rc.value #>> '{}')::boolean FROM public.remote_config rc
                   WHERE rc.key = 'auto_payout_settled_jobs' AND rc.country_code IS NULL
                     AND jsonb_typeof(rc.value) = 'boolean'), true) THEN
    RETURN 0;
  END IF;
  FOR v_row IN
    SELECT j.request_id, j.provider_id, j.currency
    FROM public.jobs j
    JOIN public.requests r ON r.id = j.request_id
    WHERE r.status = 'settlement_pending'
      AND NOT EXISTS (SELECT 1 FROM public.payouts p
                      WHERE p.request_id = j.request_id
                        AND p.status IN ('requested', 'submitted', 'pending', 'succeeded'))
      -- Nothing is paid out on a job while the bank's chargeback on it waits for finance
      -- (ADR-0055): the earnings and goods-money sweeps already wait (audit 2026-12-19).
      AND NOT private.chargeback_review_open(j.request_id)
    ORDER BY j.confirmed_at
    LIMIT least(greatest(coalesce(p_limit, 100), 1), 500)
  LOOP
    BEGIN
      -- The query above saw the jobs as they were when the loop opened. Lock this one and ask
      -- again: `gateway_record_chargeback` holds the job's lock until its review is written, so a
      -- review committed since then is seen here rather than paid out (A.3). The job first, then
      -- the provider's balance, the order the chargeback and earnings paths take.
      SELECT j.net_minor - coalesce(j.actual_gateway_fee_minor, 0) INTO v_share
      FROM public.jobs j WHERE j.request_id = v_row.request_id FOR UPDATE;
      CONTINUE WHEN private.chargeback_review_open(v_row.request_id)
        OR NOT EXISTS (SELECT 1 FROM public.requests r
                       WHERE r.id = v_row.request_id AND r.status = 'settlement_pending')
        OR EXISTS (SELECT 1 FROM public.payouts p
                   WHERE p.request_id = v_row.request_id
                     AND p.status IN ('requested', 'submitted', 'pending', 'succeeded'));
      PERFORM pg_advisory_xact_lock(hashtextextended(
        'available:' || v_row.provider_id::text || ':' || v_row.currency, 0));
      v_held  := private.chargeback_reserve_minor(v_row.provider_id, v_row.currency);
      v_avail := private.available_minor(v_row.provider_id, 'provider_earnings', v_row.currency);
      v_owed  := least(v_share, v_avail);
      IF v_owed > 0 THEN
        PERFORM private.create_payout(v_row.provider_id, 'provider_earnings', v_owed,
          v_row.currency, v_row.request_id, NULL);
        v_count := v_count + 1;
      ELSIF v_share > 0 AND v_held > 0 AND v_avail + v_held > 0 THEN
        -- What is left is held for a chargeback on another of this provider's jobs (OD-78). The
        -- money has not left, so this job waits for that review rather than being marked as paid
        -- by a withdrawal. A job with no share, or a provider with nothing held, settles (A.2).
        NULL;
      ELSE
        -- Already withdrawn by the provider, or nothing to pay: the job's money left by another
        -- route, or there was none.
        PERFORM private.job_transition(v_row.request_id, 'settlement_pending', 'settled',
          NULL, 'system', 'paid_by_withdrawal');
      END IF;
    EXCEPTION WHEN OTHERS THEN
      PERFORM private.emit_event('payout', v_row.request_id::text, 'payout.deferred',
        jsonb_build_object('request_id', v_row.request_id,
                           'reason_key', CASE WHEN SQLERRM ~ '^ERR_[A-Z_]+$'
                                              THEN SQLERRM ELSE 'ERR_INTERNAL' END));
    END;
  END LOOP;
  RETURN v_count;
END $$;

-- -----------------------------------------------------------------------------------------------
-- approve_withdrawal, replaced whole. Otherwise the 20261218160000 definition.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.approve_withdrawal(
  p_idempotency_key text, p_withdrawal_id uuid, p_approve boolean,
  p_reason_key text DEFAULT NULL)
RETURNS public.withdrawal_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_claim    jsonb;
  v_w        public.withdrawals%ROWTYPE;
  v_pending  uuid;
  v_left     integer;
  v_status   public.withdrawal_status;
BEGIN
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'approve_withdrawal',
    jsonb_build_object('withdrawal_id', p_withdrawal_id, 'approve', p_approve));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.withdrawal_status;
  END IF;

  SELECT * INTO v_w FROM public.withdrawals w WHERE w.id = p_withdrawal_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_WITHDRAWAL_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  -- Inside the officer's countries only, as the withdrawals queue already reads.
  IF NOT private.admin_may_read_user(v_w.user_id, ARRAY['finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF v_w.status <> 'awaiting_approval' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  -- Four eyes. The table's own CHECK refuses `approved_by = requested_by`; this refuses the same
  -- approver twice, which the CHECK cannot see.
  IF EXISTS (SELECT 1 FROM public.approvals a
             WHERE a.subject_kind = 'withdrawal' AND a.subject_id = p_withdrawal_id::text
               AND a.approved_by = v_uid) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'you have already signed this one';
  END IF;

  SELECT a.id INTO v_pending FROM public.approvals a
  WHERE a.subject_kind = 'withdrawal' AND a.subject_id = p_withdrawal_id::text
    AND a.status = 'pending'
  ORDER BY a.level LIMIT 1;
  IF v_pending IS NULL THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  -- The request was checked against the balance; a chargeback review that opened since can hold
  -- part of it (OD-78). This withdrawal is already counted against the balance, so with a hold
  -- open a figure below zero means the hold reaches into it, and approving would pay the held
  -- share out. It waits for finance's decision on the chargeback, or is rejected (A.4). Under the
  -- lock the request and the payout run take.
  -- Only while a hold is open: a withdrawal inserted with nobody signed in (back office, test
  -- fixtures) skipped the balance guard on purpose, and its approval is unchanged.
  IF p_approve AND v_w.source_account = 'provider_earnings' THEN
    PERFORM pg_advisory_xact_lock(hashtextextended(
      'available:' || v_w.user_id::text || ':' || v_w.currency, 0));
    IF private.chargeback_reserve_minor(v_w.user_id, v_w.currency) > 0
       AND private.available_minor(v_w.user_id, 'provider_earnings', v_w.currency) < 0 THEN
      RAISE EXCEPTION 'ERR_INSUFFICIENT_BALANCE' USING ERRCODE = 'P0001',
        DETAIL = 'part of this balance is held while finance reviews a chargeback';
    END IF;
  END IF;

  UPDATE public.approvals a
  SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
      approved_by = v_uid, decided_at = now()
  WHERE a.id = v_pending;

  IF NOT p_approve THEN
    v_status := 'rejected';
    UPDATE public.withdrawals w
    SET status = 'rejected', rejection_reason_key = p_reason_key, decided_at = now()
    WHERE w.id = p_withdrawal_id;
    UPDATE public.approvals a SET status = 'cancelled', decided_at = now()
    WHERE a.subject_kind = 'withdrawal' AND a.subject_id = p_withdrawal_id::text
      AND a.status = 'pending';
    PERFORM private.notify(v_w.user_id, 'system',
      'notification.withdrawal.rejected.title', 'notification.withdrawal.rejected.body',
      jsonb_build_object('withdrawal_id', p_withdrawal_id, 'reason_key', p_reason_key),
      '/earnings');
  ELSE
    SELECT count(*)::integer INTO v_left FROM public.approvals a
    WHERE a.subject_kind = 'withdrawal' AND a.subject_id = p_withdrawal_id::text
      AND a.status = 'pending';
    v_status := CASE WHEN v_left = 0 THEN 'approved' ELSE 'awaiting_approval' END
                  ::public.withdrawal_status;
    IF v_left = 0 THEN
      UPDATE public.withdrawals w SET status = 'approved', decided_at = now()
      WHERE w.id = p_withdrawal_id;
    END IF;
  END IF;

  PERFORM private.audit_write('withdrawal.approve', 'public.withdrawals',
    p_withdrawal_id::text, jsonb_build_object('status', v_w.status),
    jsonb_build_object('status', v_status, 'approved', p_approve), p_reason_key);
  PERFORM private.emit_event('withdrawal', p_withdrawal_id::text,
    CASE WHEN p_approve THEN 'withdrawal.approved' ELSE 'withdrawal.rejected' END,
    jsonb_build_object('withdrawal_id', p_withdrawal_id, 'by', v_uid, 'status', v_status));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', v_status));
  RETURN v_status;
END $$;

-- -----------------------------------------------------------------------------------------------
-- A.5 jobs.settled_at: new trigger and a backfill.
-- -----------------------------------------------------------------------------------------------
-- The column has existed since 20260918120300 and nothing wrote it, so `analytics.jobs_daily`
-- counted no settled job, ever. A job is settled when its request becomes `settled`, by any path:
-- its payout succeeding, or the payout run finding its money already withdrawn.
CREATE FUNCTION private.stamp_job_settled()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  UPDATE public.jobs j SET settled_at = now()
  WHERE j.request_id = NEW.id AND j.settled_at IS NULL;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION private.stamp_job_settled() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER requests_stamp_job_settled AFTER UPDATE OF status ON public.requests
  FOR EACH ROW
  WHEN (NEW.status = 'settled' AND OLD.status IS DISTINCT FROM NEW.status)
  EXECUTE FUNCTION private.stamp_job_settled();

-- Jobs settled before this: the time of the job's own `settled` event. Where retention has
-- dropped that event the column stays empty rather than guessed.
UPDATE public.jobs j
SET settled_at = e.at
FROM (SELECT ev.request_id, max(ev.created_at) AS at
      FROM public.job_events ev
      WHERE ev.to_status = 'settled'
      GROUP BY ev.request_id) e,
     public.requests r
WHERE j.request_id = e.request_id AND r.id = e.request_id AND r.status = 'settled'
  AND j.settled_at IS NULL;
