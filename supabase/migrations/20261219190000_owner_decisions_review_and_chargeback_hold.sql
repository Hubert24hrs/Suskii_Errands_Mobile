-- The owner's answers, on 2026-12-19, to two questions the 2026-12-19 audit raised (ADR-0060).
--
-- OD-77: a review that staff open on a stalled paid job is decided by somebody else.
-- `resolve_dispute` refuses the person who opened it, super admins included, as it already refuses
-- anybody who was on the job. Opening and withdrawing a review are unchanged.
--
-- OD-78: while finance reviews a chargeback on a job (`chargeback_needs_review`), that job's
-- earnings stay out of the provider's available balance if they were recognised and not yet paid
-- out. The rest of the balance can still be withdrawn, and the hold ends when finance resolves the
-- review. The amount is the share the payout run would have paid for the job.
--   * `private.chargeback_reserve_minor` is the held amount, found with the payout run's own test,
--     less anything already taken back from the provider against the job (debits only), so that
--     finance's adjustment after a lost review is not subtracted a second time.
--   * `private.available_minor` (20261205120000) subtracts it, so withdrawals, the balance guard
--     on `withdrawals` and the payout run all see it.
--   * `pay_out_settled_jobs` (20261219170000) leaves a job waiting, rather than marking it paid by
--     a withdrawal, when the hold on another job is the only reason it cannot be paid now.
--   * `available_balance` (20260921121500), which the app shows, never goes below zero.
-- `resolve_dispute` (20261219170000) is replaced whole with one more check.

-- -----------------------------------------------------------------------------------------------
-- chargeback_reserve_minor: new.
-- -----------------------------------------------------------------------------------------------
CREATE FUNCTION private.chargeback_reserve_minor(p_user uuid, p_currency char(3))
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
  -- the job are not its earnings and are never held.
  SELECT coalesce(sum(greatest(
           greatest(j.net_minor - coalesce(j.actual_gateway_fee_minor, 0), 0)
           - coalesce((SELECT sum(greatest(e.amount_minor, 0))
                       FROM ledger.transactions t
                       JOIN ledger.entries e ON e.transaction_id = t.id
                       JOIN ledger.accounts a ON a.id = e.account_id
                       WHERE t.request_id = j.request_id
                         AND t.kind IN ('chargeback', 'adjustment', 'refund', 'cancellation')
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
-- available_minor, replaced whole. Otherwise the 20261205120000 definition.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.available_minor(
  p_user uuid, p_account ledger.account_type, p_currency char(3))
RETURNS bigint
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce((SELECT -b.balance_minor FROM ledger.balances b
                   JOIN ledger.accounts a ON a.id = b.account_id
                   WHERE a.owner_kind = 'user' AND a.owner_id = p_user
                     AND a.account_type = p_account AND a.currency = p_currency), 0)
       - coalesce((SELECT sum(w.amount_minor)::bigint FROM public.withdrawals w
                   WHERE w.user_id = p_user AND w.source_account = p_account::text
                     AND w.currency = p_currency
                     AND w.status IN ('requested', 'awaiting_approval', 'approved',
                                      'processing')), 0)
       - coalesce((SELECT sum(p.amount_minor)::bigint FROM public.payouts p
                   WHERE p.beneficiary_id = p_user AND p.source_account = p_account::text
                     AND p.currency = p_currency AND p.withdrawal_id IS NULL
                     AND p.status IN ('requested', 'submitted', 'pending')), 0)
       - CASE WHEN p_account = 'referral_earnings' THEN
           coalesce((SELECT sum(rc.amount_minor)::bigint
                     FROM public.referral_commissions rc
                     WHERE rc.referrer_id = p_user AND rc.currency = p_currency
                       AND rc.status = 'holding'), 0)
         ELSE 0 END
       -- A job's earnings while its chargeback waits for finance (OD-78). This can take the
       -- figure below zero, when the provider withdrew before the chargeback arrived: every gate
       -- compares an amount with it, so a negative figure refuses everything.
       - CASE WHEN p_account = 'provider_earnings'
              THEN private.chargeback_reserve_minor(p_user, p_currency) ELSE 0 END;
$$;

-- -----------------------------------------------------------------------------------------------
-- available_balance, replaced whole. Otherwise the 20260921121500 definition.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.available_balance(p_source text, p_currency char(3))
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  IF p_source NOT IN ('provider_earnings', 'referral_earnings', 'customer_wallet') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- What the app shows: a hold can take the gate's figure below zero (OD-78), and nobody has
  -- less than nothing to withdraw.
  RETURN greatest(private.available_minor(v_uid, p_source::ledger.account_type, p_currency), 0);
END $$;

-- -----------------------------------------------------------------------------------------------
-- pay_out_settled_jobs, replaced whole. Otherwise the 20261219170000 definition.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.pay_out_settled_jobs(p_limit integer DEFAULT 100)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_count integer := 0;
  v_row   record;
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
    SELECT j.request_id, j.provider_id, j.currency,
           j.net_minor - coalesce(j.actual_gateway_fee_minor, 0) AS share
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
      PERFORM pg_advisory_xact_lock(hashtextextended(
        'available:' || v_row.provider_id::text || ':' || v_row.currency, 0));
      v_held  := private.chargeback_reserve_minor(v_row.provider_id, v_row.currency);
      v_avail := private.available_minor(v_row.provider_id, 'provider_earnings', v_row.currency);
      v_owed  := least(v_row.share, v_avail);
      IF v_owed > 0 THEN
        PERFORM private.create_payout(v_row.provider_id, 'provider_earnings', v_owed,
          v_row.currency, v_row.request_id, NULL);
        v_count := v_count + 1;
      ELSIF v_avail + v_held > 0 THEN
        -- What is left is held for a chargeback on another of this provider's jobs (OD-78). The
        -- money has not left, so this job waits for that review rather than being marked as paid
        -- by a withdrawal.
        NULL;
      ELSE
        -- Already withdrawn by the provider: the job's money left by another route.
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
-- resolve_dispute, replaced whole. Otherwise the 20261219170000 definition.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.resolve_dispute(
  p_idempotency_key text, p_dispute_id uuid, p_resolution_key text,
  p_refund_minor bigint, p_note text, p_fault text DEFAULT NULL,
  p_party_reason text DEFAULT NULL)
RETURNS public.dispute_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid       uuid := private.require_user();
  v_claim     jsonb;
  v_reason    text := nullif(btrim(coalesce(p_party_reason, '')), '');
  v_dispute   public.disputes%ROWTYPE;
  v_job       public.jobs%ROWTYPE;
  v_payment   public.payments%ROWTYPE;
  v_refunded  bigint;
  v_kept      bigint;
  v_comm      bigint;
  v_fee       bigint;
  v_provider  bigint;
  v_scref     bigint;
  v_back      bigint;
  v_promo     bigint;
  v_customer  uuid;
  v_entries   jsonb;
  v_top       uuid;
BEGIN
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  IF p_resolution_key IS NULL OR p_resolution_key !~ '^[a-z0-9_]{3,60}$'
     OR nullif(btrim(coalesce(p_note, '')), '') IS NULL
     OR length(btrim(p_note)) > 2000 OR length(v_reason) > 2000 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'a resolution needs a key and a written reason';
  END IF;
  IF p_fault IS NOT NULL AND p_fault NOT IN ('customer', 'provider', 'platform', 'none') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'fault is customer, provider, platform or none';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'resolve_dispute',
    jsonb_build_object('dispute_id', p_dispute_id, 'resolution', p_resolution_key,
                       'refund_minor', p_refund_minor, 'fault', p_fault));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.dispute_status;
  END IF;

  SELECT * INTO v_dispute FROM public.disputes d WHERE d.id = p_dispute_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_DISPUTE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF NOT private.admin_may_read_request(v_dispute.request_id,
                                        ARRAY['dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF v_dispute.status NOT IN ('open', 'under_review') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  -- And nobody decides a job they were on, however senior they are.
  IF private.is_job_participant(v_dispute.request_id) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'you were on this job';
  END IF;
  -- Nor a review they opened (OD-77): somebody else decides it. A customer or provider who opened
  -- a dispute was refused just above, so the caller is `opened_by` only when they are the staff
  -- member who put the job under review.
  IF v_dispute.opened_by = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'you opened this review: another officer decides it';
  END IF;

  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = v_dispute.request_id FOR UPDATE;
  -- The bank has taken this payment back and finance has the case (ADR-0055 decision 3). A
  -- decision now would release or return money the platform no longer holds, so finance settles
  -- the chargeback first (audit 2026-12-19). Asked under the job's lock, which a chargeback holds
  -- until its review row is committed.
  IF private.chargeback_review_open(v_dispute.request_id) THEN
    RAISE EXCEPTION 'ERR_CHARGEBACK_NEEDS_REVIEW' USING ERRCODE = 'P0001',
      DETAIL = 'the bank has taken this payment back: finance settles the chargeback first';
  END IF;
  -- The goods money is settled first, on the receipt: the provider is reimbursed what it says
  -- was spent and the rest goes back, exactly as approval would. The officer decides the job's
  -- price; left alone, the float would stay held under a payment no longer `held`, and nothing
  -- could ever release it. No receipt means nothing bought; an unanswered top-up settles as the
  -- sweep would settle it. Only a top-up checkout still in flight makes the officer wait.
  IF v_job.item_float_approved_at IS NULL
     AND EXISTS (SELECT 1 FROM public.payments p
                 WHERE p.request_id = v_dispute.request_id AND p.kind = 'job'
                   AND p.status = 'held' AND p.float_minor > 0) THEN
    IF EXISTS (SELECT 1 FROM public.float_top_ups t
               JOIN public.payments p ON p.id = t.payment_id
               WHERE t.request_id = v_dispute.request_id AND t.status = 'approved'
                 AND p.status = 'pending') THEN
      RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
        DETAIL = 'a top-up payment is still in flight';
    END IF;
    FOR v_top IN SELECT t.id FROM public.float_top_ups t
                 WHERE t.request_id = v_dispute.request_id
                   AND t.status IN ('requested', 'approved') LOOP
      PERFORM private.settle_unpaid_top_up(v_top, 'expired');
    END LOOP;
    UPDATE public.jobs j SET item_float_spent_minor = 0
    WHERE j.request_id = v_dispute.request_id AND j.item_float_spent_minor IS NULL;
    PERFORM private.release_item_float(v_dispute.request_id, v_uid);
    SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = v_dispute.request_id;
  END IF;
  SELECT * INTO v_payment FROM public.payments p
  WHERE p.request_id = v_dispute.request_id AND p.kind = 'job' AND p.status = 'held' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYMENT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF p_refund_minor IS NULL OR p_refund_minor < 0
     OR p_refund_minor > v_payment.job_amount_minor THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'the refund cannot exceed what is held for the job';
  END IF;

  -- **Checked here, catchably.** The `refunds` invariant is a deferred constraint trigger, whose
  -- abort cannot be caught and would take this whole transaction — the audit row, the events,
  -- everything — with it (S-14). A partial refund decided by a person is the first thing in the
  -- system that can actually breach it.
  -- The decision is in the job's own terms. The service charge goes back whole or not at all, on
  -- the finding of fault (ADR-0054). What the customer is actually paid back is `v_back`, which is
  -- the charge alone when Suskii was at fault and the provider is still paid in full.
  v_scref := private.dispute_charge_back(p_fault, p_refund_minor, v_payment.service_charge_minor);
  v_back := p_refund_minor + v_scref;
  SELECT coalesce(sum(r.amount_minor), 0)::bigint INTO v_refunded
  FROM public.refunds r WHERE r.payment_id = v_payment.id AND r.status <> 'failed';
  IF v_refunded + v_back > v_payment.amount_minor THEN
    RAISE EXCEPTION 'ERR_REFUND_EXCEEDS_PAYMENT' USING ERRCODE = 'P0001',
      DETAIL = format('%s already refunded against a payment of %s',
                      v_refunded, v_payment.amount_minor);
  END IF;

  -- A promo is funded for what is kept, in proportion. The provider's share used to be taken from
  -- the discounted amount while the whole discount was still posted as the platform's expense, so
  -- the entries did not balance and a dispute on a promo job could not be resolved at all.
  v_promo := CASE WHEN p_refund_minor = 0 THEN v_payment.discount_minor
                  ELSE private.proportional_share(v_payment.discount_minor,
                         v_payment.job_amount_minor - p_refund_minor,
                         v_payment.job_amount_minor) END;
  v_kept := v_payment.job_amount_minor - p_refund_minor + v_promo;
  v_comm := private.apply_bps(v_kept, coalesce(v_job.commission_rate_bps, 1250));
  v_fee  := coalesce(v_job.actual_gateway_fee_minor, 0);
  -- The provider still bears the collection fee on the original charge (ADR-0003), even when
  -- most of it goes back: the gateway kept it either way.
  v_provider := v_kept - v_comm - v_fee;

  v_entries := jsonb_build_array(
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                       'amount_minor', v_payment.job_amount_minor
                                       + v_payment.service_charge_minor));
  IF v_back > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'refunds_payable',
                         'amount_minor', -v_back));
  END IF;
  IF v_payment.service_charge_minor - v_scref > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'service_charge_revenue',
                         'amount_minor', -(v_payment.service_charge_minor - v_scref)));
  END IF;
  IF v_comm <> 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'platform_revenue',
                         'amount_minor', -v_comm));
  END IF;
  IF v_fee <> 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                         'amount_minor', -v_fee));
  END IF;
  IF v_provider <> 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'user', 'owner_id', v_job.provider_id,
                         'account_type', 'provider_earnings', 'amount_minor', -v_provider));
  END IF;
  IF v_promo > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'platform_promo_expense',
                         'amount_minor', v_promo));
  END IF;

  -- money-flows 6a's last two lines: the referral is **recalculated**, not reversed. The job
  -- still happened and the referrer still introduced somebody; what changed is how much the job
  -- was worth, so 2.5% of the reduced net is what is owed. Nothing was posted for it before now,
  -- because a dispute freezes settlement before `recognise_earnings` ever runs.
  v_entries := v_entries || private.accrue_referrals(v_dispute.request_id, v_kept - v_comm,
                                                     v_payment.currency);

  PERFORM ledger.post('refund', v_payment.currency, 'dispute:' || p_dispute_id::text,
    v_entries, v_dispute.request_id, v_uid);

  -- The job row says what was just posted. With nothing taken off the price the figures are the
  -- ones written at payment, so the row is left exactly as it was.
  IF p_refund_minor > 0 THEN
    UPDATE public.jobs j
    SET dispute_adjustment_minor = j.agreed_amount_minor - v_kept,
        commission_minor = v_comm,
        net_minor = v_kept - v_comm
    WHERE j.request_id = v_dispute.request_id;
  END IF;

  -- On what goes back, not on the price: the charge alone is still owed, and a credit to
  -- `refunds_payable` with no refund row would leave nothing to pay it.
  IF v_back > 0 THEN
    INSERT INTO public.refunds (payment_id, request_id, amount_minor, currency, reason_code,
                                requested_by, approved_by)
    VALUES (v_payment.id, v_dispute.request_id, v_back, v_payment.currency,
            p_resolution_key, v_dispute.opened_by, v_uid);
  END IF;

  -- The whole price back settles the payment as `cancel_job` does, charge returned or not.
  UPDATE public.payments p
  SET status = CASE WHEN p_refund_minor > 0 AND p_refund_minor >= p.job_amount_minor
                    THEN 'refunded'
                    WHEN v_back > 0 THEN 'partially_refunded'
                    ELSE p.status END::public.payment_status
  WHERE p.id = v_payment.id;

  UPDATE public.disputes d
  SET status = 'resolved', resolution_key = p_resolution_key, fault = p_fault,
      resolution_note = v_reason, refund_minor = p_refund_minor, resolved_at = now(),
      assigned_officer_id = coalesce(d.assigned_officer_id, v_uid)
  WHERE d.id = p_dispute_id;
  INSERT INTO public.dispute_notes (dispute_id, kind, note, author_id)
  VALUES (p_dispute_id, 'resolution', btrim(p_note), v_uid);

  PERFORM private.job_transition(v_dispute.request_id, 'disputed',
    CASE WHEN v_kept > 0 THEN 'settlement_pending' ELSE 'refunded' END::public.job_status,
    v_uid, 'admin', p_resolution_key, p_idempotency_key,
    jsonb_build_object('dispute_id', p_dispute_id, 'refund_minor', p_refund_minor));

  -- Each side is told in its own terms: the customer what comes back to them, service charge
  -- included; the provider the decision on the job's price, which says nothing about the charge.
  SELECT r.customer_id INTO v_customer FROM public.requests r WHERE r.id = v_dispute.request_id;
  PERFORM private.notify(v_customer, 'job_status',
    'notification.dispute.resolved.title', 'notification.dispute.resolved.body',
    jsonb_build_object('dispute_id', p_dispute_id, 'resolution_key', p_resolution_key,
                       'refund_minor', v_back, 'currency', v_payment.currency),
    '/disputes/' || p_dispute_id::text);
  PERFORM private.notify(v_job.provider_id, 'job_status',
    'notification.dispute.resolved.title', 'notification.dispute.resolved.body',
    jsonb_build_object('dispute_id', p_dispute_id, 'resolution_key', p_resolution_key,
                       'refund_minor', p_refund_minor, 'currency', v_payment.currency),
    '/disputes/' || p_dispute_id::text);

  PERFORM private.audit_write('dispute.resolve', 'public.disputes', p_dispute_id::text,
    jsonb_build_object('status', v_dispute.status),
    jsonb_build_object('status', 'resolved', 'refund_minor', p_refund_minor,
                       'resolution_key', p_resolution_key, 'fault', p_fault,
                       'party_reason_given', v_reason IS NOT NULL), p_resolution_key);
  PERFORM private.emit_event('dispute', p_dispute_id::text, 'dispute.resolved',
    jsonb_build_object('dispute_id', p_dispute_id, 'request_id', v_dispute.request_id,
                       'refund_minor', p_refund_minor, 'service_charge_refund_minor', v_scref,
                       'resolution_key', p_resolution_key, 'fault', p_fault, 'by', v_uid));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', 'resolved'));
  RETURN 'resolved'::public.dispute_status;
END $$;

REVOKE ALL ON FUNCTION public.resolve_dispute(text, uuid, text, bigint, text, text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.resolve_dispute(text, uuid, text, bigint, text, text, text)
  TO authenticated;
