-- The owner's decisions of 2026-12-18 that reach the money path (ADR-0054).
--
-- 1. The 5% service charge when money goes back. ADR-0040 decision 5 returned the same share of
--    the charge as the share of the price refunded. Now a customer who cancels keeps paying it,
--    at any stage; it comes back in full when the provider cancels, or when a dispute finds the
--    provider or Suskii at fault, and not when it finds the customer or nobody at fault. The
--    officer records that finding (`disputes.fault`). A decision made without one, which is every
--    decision until the console can send it, follows the outcome instead: any of the price back
--    returns all of the charge, so an error falls in the customer's favour. A card charged after
--    its attempt closed (`paid_after_close`) and a chargeback still return everything, as before.
-- 2. A customer cannot cancel once the provider has marked the job done: a problem then goes
--    through a dispute. The refusal is `ERR_JOB_NOT_CANCELLABLE`, as at every other stage that
--    refuses. (No app calls `cancel_job` yet, so this and rule 1's cancellation half reach users
--    only once the frontends wire paid-job cancellation; see HANDOFF.md, 2026-12-18.)
-- 3. No cash referral rewards at launch: the rate is 0 in Nigeria and Rwanda, and in the five
--    wave-1 countries too, because they open on Rwanda's terms (ADR-0048) and would otherwise
--    start paying 2.5% the day one opens. The column default goes to 0 for the same reason. At a
--    rate of 0 accrual writes nothing (`referral_track_job` and `accrue_referrals` both skip it).
--    Rewards come back only deliberately: a two-signature config change, or a referral campaign.
--
-- Each function is replaced whole from its latest definition; only the lines above change.
-- `resolve_dispute` and `dispute_resolution_quote` gain an argument, so they are dropped and
-- created rather than replaced, and granted again.

-- ---------------------------------------------------------------------------------------------
-- cancel_job. Latest before this: 20261215130000_remove_direct_payment.sql.
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cancel_job(
  p_idempotency_key text, p_request_id uuid, p_reason_code text)
RETURNS TABLE (refund_minor bigint, fee_minor bigint, currency char(3))
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_claim    jsonb;
  v_request  public.requests%ROWTYPE;
  v_job      public.jobs%ROWTYPE;
  v_payment  public.payments%ROWTYPE;
  v_provider boolean;
  v_fee      bigint;
  v_gwfee    bigint;
  v_refund   bigint;
  v_comm     bigint;
  v_sckept   bigint := 0;
  v_scback   bigint := 0;
  v_shown    bigint;
  v_entries  jsonb;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'cancel_job',
    jsonb_build_object('request_id', p_request_id, 'reason', p_reason_code));
  IF v_claim IS NOT NULL THEN
    RETURN QUERY SELECT (v_claim ->> 'refund_minor')::bigint,
                        (v_claim ->> 'fee_minor')::bigint,
                        (v_claim ->> 'currency')::char(3);
    RETURN;
  END IF;
  IF p_reason_code IS NULL OR p_reason_code !~ '^[a-z0-9_]{3,60}$' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_request FROM public.requests r WHERE r.id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_REQUEST_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  v_provider := v_uid IN (v_job.provider_id, v_job.worker_id);
  IF NOT v_provider AND v_request.customer_id <> v_uid THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF v_request.status NOT IN ('paid_held', 'assigned', 'en_route', 'arrived', 'in_progress',
                              'completed_by_provider') THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_CANCELLABLE' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_payment FROM public.payments p
  WHERE p.request_id = p_request_id AND p.kind = 'job' AND p.status = 'held' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYMENT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  -- A float already released is money the provider has spent in a shop. Unwinding that is a
  -- dispute, not a cancellation.
  IF v_job.item_float_approved_at IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_CANCELLABLE' USING ERRCODE = 'P0001',
      DETAIL = 'the item float has already been released';
  END IF;
  -- So is one filed but not yet approved: the receipt says the goods are bought, and refunding
  -- the whole float would leave the provider paying for them. A receipt of nothing is no bar.
  IF coalesce(v_job.item_float_spent_minor, 0) > 0
     OR EXISTS (SELECT 1 FROM public.float_top_ups t WHERE t.request_id = p_request_id) THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_CANCELLABLE' USING ERRCODE = 'P0001',
      DETAIL = 'a goods receipt has been filed';
  END IF;
  -- After the goods checks, so a shopping job keeps the reason that is about its goods.
  -- Once the provider has marked the job done, the customer's way out is a dispute (ADR-0054).
  -- Cancelling here gave back about 90% of the price for work the provider says is finished.
  IF NOT v_provider AND v_request.status = 'completed_by_provider' THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_CANCELLABLE' USING ERRCODE = 'P0001',
      DETAIL = 'the job is marked done: open a dispute instead';
  END IF;

  -- The fee is on the job price, never on the goods money.
  v_fee := private.cancellation_fee_minor(v_payment.job_amount_minor, v_request.status,
                                          v_provider);
  v_gwfee := CASE WHEN v_fee > 0 THEN coalesce(v_job.actual_gateway_fee_minor, 0) ELSE 0 END;
  -- The service charge (ADR-0054, superseding ADR-0040 decision 5): a customer who cancels keeps
  -- paying it, at any stage; a provider who cancels gives all of it back.
  v_sckept := CASE WHEN v_provider THEN 0 ELSE v_payment.service_charge_minor END;
  v_scback := v_payment.service_charge_minor - v_sckept;
  v_refund := v_payment.job_amount_minor + v_payment.service_charge_minor
              + v_payment.float_minor - v_fee - v_sckept - v_gwfee;
  IF v_refund <= 0 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'the fee would consume the whole payment';
  END IF;

  v_entries := jsonb_build_array(
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                       'amount_minor', v_payment.job_amount_minor
                                       + v_payment.service_charge_minor),
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'refunds_payable',
                       'amount_minor', -v_refund));
  IF v_payment.float_minor > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'item_float',
                         'amount_minor', v_payment.float_minor));
  END IF;
  IF v_fee > 0 THEN
    v_comm := private.apply_bps(v_fee, coalesce(v_job.commission_rate_bps, 1250));
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'platform_revenue',
                         'amount_minor', -v_comm),
      jsonb_build_object('owner_kind', 'user', 'owner_id', v_job.provider_id,
                         'account_type', 'provider_earnings', 'amount_minor', -(v_fee - v_comm)));
  END IF;
  IF v_sckept > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'service_charge_revenue',
                         'amount_minor', -v_sckept));
  END IF;
  IF v_gwfee > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                         'amount_minor', -v_gwfee));
  END IF;

  PERFORM ledger.post('cancellation', v_payment.currency,
    'cancel:' || p_request_id::text, v_entries, p_request_id, v_uid);

  INSERT INTO public.refunds (payment_id, request_id, amount_minor, currency, reason_code,
                              requested_by)
  -- No `RETURNING`: the id was only ever wanted for the emit, and the trigger reads it off NEW.
  VALUES (v_payment.id, p_request_id, v_refund, v_payment.currency, p_reason_code, v_uid);

  UPDATE public.payments p SET status = 'refunded' WHERE p.id = v_payment.id;
  PERFORM private.job_transition(p_request_id, v_request.status, 'cancelled', v_uid,
    CASE WHEN v_provider THEN 'provider' ELSE 'customer' END::public.job_actor_kind,
    p_reason_code, p_idempotency_key,
    -- Both parties read a job's events, so the refund is in the job's own terms here, without the
    -- service charge that goes back beside it (ADR-0054).
    jsonb_build_object('refund_minor', v_refund - v_scback, 'fee_minor', v_fee));

  PERFORM private.notify(v_request.customer_id, 'job_status',
    'notification.job.cancelled.title', 'notification.job.cancelled.body',
    jsonb_build_object('request_id', p_request_id, 'refund_minor', v_refund,
                       'fee_minor', v_fee, 'currency', v_payment.currency,
                       'by_provider', v_provider), '/requests/' || p_request_id::text);
  PERFORM private.notify(v_job.provider_id, 'job_status',
    'notification.job.cancelled.title', 'notification.job.cancelled.body',
    jsonb_build_object('request_id', p_request_id,
                       'compensation_minor', v_fee - coalesce(v_comm, 0),
                       'currency', v_payment.currency, 'by_provider', v_provider),
    '/jobs/' || p_request_id::text);

  -- The `refund.requested` event belongs to the table now, not to this function. A provider who
  -- cancels is told the refund in the job's terms, like the event above.
  v_shown := CASE WHEN v_provider THEN v_refund - v_scback ELSE v_refund END;
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('refund_minor', v_shown, 'fee_minor', v_fee,
                       'currency', v_payment.currency));

  RETURN QUERY SELECT v_shown, v_fee, v_payment.currency;
END $$;

-- ---------------------------------------------------------------------------------------------
-- A dispute's finding of fault, and what it means for the service charge.
-- ---------------------------------------------------------------------------------------------
-- Both parties read it, like the rest of the decision: it is why the charge did or did not go back.
ALTER TABLE public.disputes ADD COLUMN fault text
  CHECK (fault IN ('customer', 'provider', 'platform', 'none'));

-- How much of the service charge a dispute decision returns: all of it when the dispute finds the
-- provider or Suskii at fault, none when it finds the customer or nobody at fault, whatever
-- happens to the price. Without a finding, any of the price back returns all of it. One place, so
-- the quote the officer sees and the decision that posts cannot disagree.
CREATE FUNCTION private.dispute_charge_back(
  p_fault text, p_refund_minor bigint, p_charge_minor bigint)
RETURNS bigint
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT CASE WHEN coalesce(p_charge_minor, 0) <= 0 THEN 0
              WHEN p_fault IN ('provider', 'platform') THEN p_charge_minor
              WHEN p_fault IS NOT NULL THEN 0
              WHEN coalesce(p_refund_minor, 0) > 0 THEN p_charge_minor
              ELSE 0 END;
$$;
REVOKE ALL ON FUNCTION private.dispute_charge_back(text, bigint, bigint)
  FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------------------------
-- resolve_dispute. Latest before this: 20261217150000_audit_2026_12_17_fixes.sql. It gains
-- `p_fault`, the finding above.
-- ---------------------------------------------------------------------------------------------
DROP FUNCTION public.resolve_dispute(text, uuid, text, bigint, text);
CREATE FUNCTION public.resolve_dispute(
  p_idempotency_key text, p_dispute_id uuid, p_resolution_key text,
  p_refund_minor bigint, p_note text, p_fault text DEFAULT NULL)
RETURNS public.dispute_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid       uuid := private.require_user();
  v_claim     jsonb;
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
     OR nullif(btrim(coalesce(p_note, '')), '') IS NULL THEN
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

  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = v_dispute.request_id FOR UPDATE;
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
      resolution_note = btrim(p_note), refund_minor = p_refund_minor, resolved_at = now(),
      assigned_officer_id = coalesce(d.assigned_officer_id, v_uid)
  WHERE d.id = p_dispute_id;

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
                       'resolution_key', p_resolution_key, 'fault', p_fault), p_resolution_key);
  PERFORM private.emit_event('dispute', p_dispute_id::text, 'dispute.resolved',
    jsonb_build_object('dispute_id', p_dispute_id, 'request_id', v_dispute.request_id,
                       'refund_minor', p_refund_minor, 'service_charge_refund_minor', v_scref,
                       'resolution_key', p_resolution_key, 'fault', p_fault, 'by', v_uid));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', 'resolved'));
  RETURN 'resolved'::public.dispute_status;
END $$;
REVOKE ALL ON FUNCTION public.resolve_dispute(text, uuid, text, bigint, text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.resolve_dispute(text, uuid, text, bigint, text, text)
  TO authenticated;

-- ---------------------------------------------------------------------------------------------
-- dispute_resolution_quote. Latest before this: 20261208120100_customer_service_charge.sql. It
-- takes the same finding as resolve_dispute; the columns are unchanged.
-- ---------------------------------------------------------------------------------------------
DROP FUNCTION public.dispute_resolution_quote(uuid, integer);
CREATE FUNCTION public.dispute_resolution_quote(
  p_dispute_id uuid, p_refund_bps integer, p_fault text DEFAULT NULL)
RETURNS TABLE (
  currency char(3), held_minor bigint, refund_minor bigint, commission_minor bigint,
  gateway_fee_minor bigint, provider_minor bigint,
  service_charge_refund_minor bigint, customer_refund_minor bigint,
  service_charge_kept_minor bigint, promo_minor bigint)
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_dispute  public.disputes%ROWTYPE;
  v_job      public.jobs%ROWTYPE;
  v_payment  public.payments%ROWTYPE;
  v_refund   bigint;
  v_refunded bigint;
  v_scref    bigint;
  v_promo    bigint;
  v_kept     bigint;
  v_comm     bigint;
  v_fee      bigint;
BEGIN
  PERFORM private.require_user();
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF p_refund_bps IS NULL OR p_refund_bps < 0 OR p_refund_bps > 10000
     OR (p_fault IS NOT NULL AND p_fault NOT IN ('customer', 'provider', 'platform', 'none')) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_dispute FROM public.disputes d WHERE d.id = p_dispute_id;
  IF NOT FOUND OR NOT private.admin_may_read_request(v_dispute.request_id,
       ARRAY['dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_DISPUTE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_dispute.status NOT IN ('open', 'under_review') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = v_dispute.request_id;
  SELECT * INTO v_payment FROM public.payments p
  WHERE p.request_id = v_dispute.request_id AND p.kind = 'job' AND p.status = 'held';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYMENT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  v_refund := private.apply_bps(v_payment.job_amount_minor, p_refund_bps);
  v_scref := private.dispute_charge_back(p_fault, v_refund, v_payment.service_charge_minor);
  SELECT coalesce(sum(r.amount_minor), 0)::bigint INTO v_refunded
  FROM public.refunds r WHERE r.payment_id = v_payment.id AND r.status <> 'failed';
  IF v_refunded + v_refund + v_scref > v_payment.amount_minor THEN
    RAISE EXCEPTION 'ERR_REFUND_EXCEEDS_PAYMENT' USING ERRCODE = 'P0001';
  END IF;

  v_promo := CASE WHEN v_refund = 0 THEN v_payment.discount_minor
                  ELSE private.proportional_share(v_payment.discount_minor,
                         v_payment.job_amount_minor - v_refund,
                         v_payment.job_amount_minor) END;
  v_kept := v_payment.job_amount_minor - v_refund + v_promo;
  v_comm := private.apply_bps(v_kept, coalesce(v_job.commission_rate_bps, 1250));
  v_fee  := coalesce(v_job.actual_gateway_fee_minor, 0);

  RETURN QUERY SELECT v_payment.currency, v_payment.job_amount_minor, v_refund, v_comm, v_fee,
                      v_kept - v_comm - v_fee, v_scref, v_refund + v_scref,
                      v_payment.service_charge_minor - v_scref, v_promo;
END $$;
REVOKE ALL ON FUNCTION public.dispute_resolution_quote(uuid, integer, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.dispute_resolution_quote(uuid, integer, text) TO authenticated;

-- ---------------------------------------------------------------------------------------------
-- Referral rewards off at launch, everywhere.
-- ---------------------------------------------------------------------------------------------
ALTER TABLE public.countries ALTER COLUMN referral_rate_bps SET DEFAULT 0;
UPDATE public.countries SET referral_rate_bps = 0 WHERE referral_rate_bps <> 0;
