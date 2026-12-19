-- =============================================================================================
-- Dispute resolution (ADR-0058): a reason the parties read, kept apart from the officer's own
-- note, and a job row that agrees with the money a partial decision actually moved.
-- =============================================================================================

-- ---------------------------------------------------------------------------------------------
-- The officer's notes. A table of their own because `disputes` is granted to participants
-- table-wide: any column added there is readable by both sides through the API.
-- ---------------------------------------------------------------------------------------------
CREATE TABLE public.dispute_notes (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  dispute_id uuid NOT NULL REFERENCES public.disputes (id) ON DELETE CASCADE,
  kind       text NOT NULL DEFAULT 'resolution' CHECK (kind IN ('resolution', 'case')),
  note       text NOT NULL CHECK (length(note) BETWEEN 1 AND 2000),
  -- NULL only for notes moved here from before this table existed whose author was not recorded.
  author_id  uuid REFERENCES auth.users (id),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX dispute_notes_dispute ON public.dispute_notes (dispute_id, created_at);

ALTER TABLE public.dispute_notes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.dispute_notes FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.dispute_notes FROM anon, authenticated;
GRANT SELECT ON public.dispute_notes TO authenticated;
GRANT ALL ON public.dispute_notes TO service_role;
CREATE POLICY dispute_notes_read ON public.dispute_notes FOR SELECT TO authenticated
  USING ((SELECT private.dispute_officer_may_read(dispute_notes.dispute_id)));

-- Every note written before this migration was typed into `p_note`, which from here is the
-- officer's own. They move here, and the parties see the stock sentence for the decision instead.
-- The author is whoever posted the decision, where the ledger recorded it. A one-off repair,
-- kept as a function so a test can run it; `p_before` stops it touching a reason written since.
CREATE FUNCTION private.move_dispute_notes_to_staff(p_before timestamptz)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_count integer;
BEGIN
  INSERT INTO public.dispute_notes (dispute_id, kind, note, author_id, created_at)
  SELECT d.id, 'resolution', d.resolution_note,
         (SELECT t.created_by FROM ledger.transactions t
          WHERE t.kind = 'refund' AND t.idempotency_key = 'dispute:' || d.id::text),
         coalesce(d.resolved_at, d.updated_at)
  FROM public.disputes d
  WHERE d.resolution_note IS NOT NULL AND coalesce(d.resolved_at, d.updated_at) <= p_before;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  UPDATE public.disputes d SET resolution_note = NULL
  WHERE d.resolution_note IS NOT NULL AND coalesce(d.resolved_at, d.updated_at) <= p_before;
  RETURN v_count;
END $$;
REVOKE ALL ON FUNCTION private.move_dispute_notes_to_staff(timestamptz)
  FROM PUBLIC, anon, authenticated;
SELECT private.move_dispute_notes_to_staff(now());

-- ---------------------------------------------------------------------------------------------
-- The job row after a partial decision. `commission_minor` and `net_minor` were written once at
-- payment and never again, so a job half refunded still said the provider was owed all of it: the
-- payout sweep attributed the wrong share to the job, and the provider's home, job earnings and
-- pending balance and the finance summary all overstated it.
--
-- `dispute_adjustment_minor` is how much of the agreed price a decision took off, in the job's
-- own terms (before any promo, like the agreed price), and the invariant gains it. Every reader
-- of `net_minor` is then right without being edited.
-- ---------------------------------------------------------------------------------------------
ALTER TABLE public.jobs
  ADD COLUMN dispute_adjustment_minor bigint,
  ADD CONSTRAINT jobs_dispute_adjustment_in_range CHECK (
    dispute_adjustment_minor IS NULL
    OR dispute_adjustment_minor BETWEEN 0 AND agreed_amount_minor),
  DROP CONSTRAINT jobs_net_is_amount_less_commission,
  ADD CONSTRAINT jobs_net_is_amount_less_commission CHECK (
    commission_minor IS NULL OR net_minor IS NULL
    OR net_minor = agreed_amount_minor - coalesce(dispute_adjustment_minor, 0) - commission_minor);

-- Decisions already made: the arithmetic `resolve_dispute` uses, applied only where it agrees with
-- what the ledger actually posted for the provider and the platform. A row that disagrees is left
-- as it was and named in a warning, for a person to look at (RB-02). Safe to run again: a row it
-- has corrected, or that a decision since has written, carries its adjustment and is skipped.
CREATE FUNCTION private.backfill_dispute_adjustments()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_row      record;
  v_promo    bigint;
  v_kept     bigint;
  v_comm     bigint;
  v_provider bigint;
  v_revenue  bigint;
  v_fee      bigint;
  v_fixed    integer := 0;
  v_skipped  text[] := ARRAY[]::text[];
BEGIN
  FOR v_row IN
    SELECT d.id AS dispute_id, d.refund_minor, j.request_id, j.provider_id,
           j.agreed_amount_minor, j.commission_rate_bps, t.id AS tx_id,
           (SELECT count(*) FROM public.payments p
            WHERE p.request_id = d.request_id AND p.kind = 'job'
              AND p.status IN ('refunded', 'partially_refunded')) AS payments
    FROM public.disputes d
    JOIN public.jobs j ON j.request_id = d.request_id
    JOIN ledger.transactions t
      ON t.kind = 'refund' AND t.idempotency_key = 'dispute:' || d.id::text
    WHERE d.status = 'resolved' AND d.refund_minor > 0
      AND j.dispute_adjustment_minor IS NULL
  LOOP
    IF v_row.payments <> 1 THEN
      v_skipped := v_skipped || v_row.dispute_id::text;
      CONTINUE;
    END IF;
    SELECT private.proportional_share(p.discount_minor,
             p.job_amount_minor - v_row.refund_minor, p.job_amount_minor),
           p.job_amount_minor - v_row.refund_minor
    INTO v_promo, v_kept
    FROM public.payments p
    WHERE p.request_id = v_row.request_id AND p.kind = 'job'
      AND p.status IN ('refunded', 'partially_refunded');
    v_kept := v_kept + v_promo;
    v_comm := private.apply_bps(v_kept, coalesce(v_row.commission_rate_bps, 1250));

    SELECT coalesce(-sum(e.amount_minor) FILTER (
             WHERE a.owner_kind = 'user' AND a.owner_id = v_row.provider_id
               AND a.account_type = 'provider_earnings'), 0)::bigint,
           coalesce(-sum(e.amount_minor) FILTER (
             WHERE a.owner_kind = 'platform' AND a.account_type = 'platform_revenue'), 0)::bigint,
           coalesce(-sum(e.amount_minor) FILTER (
             WHERE a.owner_kind = 'platform' AND a.account_type = 'gateway_fees'), 0)::bigint
    INTO v_provider, v_revenue, v_fee
    FROM ledger.entries e JOIN ledger.accounts a ON a.id = e.account_id
    WHERE e.transaction_id = v_row.tx_id;

    IF v_kept > v_row.agreed_amount_minor OR v_revenue <> v_comm
       OR v_provider <> v_kept - v_comm - v_fee THEN
      v_skipped := v_skipped || v_row.dispute_id::text;
      CONTINUE;
    END IF;
    UPDATE public.jobs j
    SET dispute_adjustment_minor = j.agreed_amount_minor - v_kept,
        commission_minor = v_comm,
        net_minor = v_kept - v_comm
    WHERE j.request_id = v_row.request_id;
    v_fixed := v_fixed + 1;
  END LOOP;
  IF cardinality(v_skipped) > 0 THEN
    RAISE WARNING 'dispute adjustment backfill left % job rows as they were; disputes: %',
      cardinality(v_skipped), array_to_string(v_skipped, ', ');
  END IF;
  RETURN v_fixed;
END $$;
REVOKE ALL ON FUNCTION private.backfill_dispute_adjustments() FROM PUBLIC, anon, authenticated;
SELECT private.backfill_dispute_adjustments();

-- ---------------------------------------------------------------------------------------------
-- resolve_dispute. Latest before this: 20261218190000_owner_decisions_2026_12_18.sql. It gains
-- `p_party_reason`, which is what both parties read (stored in `resolution_note`, the column they
-- have always been able to read); `p_note` is still required and is now the officer's own, kept
-- in `dispute_notes`. A decision that takes money off the price also corrects the job row. The
-- money it posts is unchanged.
-- ---------------------------------------------------------------------------------------------
DROP FUNCTION public.resolve_dispute(text, uuid, text, bigint, text, text);
CREATE FUNCTION public.resolve_dispute(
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

-- ---------------------------------------------------------------------------------------------
-- my_pending_balance. Latest before this: 20261012130200_wallet_home_and_trip_share.sql. A job a
-- dispute decided has had the provider's share posted by that decision, so it is available, not
-- pending; it used to be counted in both until the payout settled the job. Only the decision's
-- own posting counts here: a goods refund is also a `refund` and leaves the job pending.
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.my_pending_balance(p_source text, p_currency char(3))
RETURNS bigint
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  IF p_source IS NULL OR p_currency IS NULL
     OR p_source NOT IN ('provider_earnings', 'referral_earnings', 'customer_wallet') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  IF p_source = 'provider_earnings' THEN
    -- Funded and not yet recognised: what `recognise_earnings` will post once the dispute window
    -- closes, less the collection fee where the gateway has told us what it was.
    RETURN coalesce((
      SELECT sum(j.net_minor - coalesce(j.actual_gateway_fee_minor, 0))::bigint
      FROM public.jobs j
      JOIN public.requests r ON r.id = j.request_id
      WHERE j.provider_id = v_uid AND j.currency = p_currency AND j.net_minor IS NOT NULL
        AND r.status IN ('paid_held', 'assigned', 'en_route', 'arrived', 'in_progress',
                         'completed_by_provider', 'confirmed', 'settlement_pending', 'disputed')
        AND NOT EXISTS (SELECT 1 FROM ledger.transactions t
                        WHERE t.request_id = j.request_id
                          AND (t.kind = 'earnings_recognised'
                               OR (t.kind = 'refund' AND t.idempotency_key LIKE 'dispute:%')))),
      0);
  ELSIF p_source = 'referral_earnings' THEN
    RETURN coalesce((
      SELECT sum(rc.amount_minor)::bigint FROM public.referral_commissions rc
      WHERE rc.referrer_id = v_uid AND rc.currency = p_currency
        AND rc.status IN ('pending', 'earned', 'holding')), 0);
  END IF;
  RETURN 0;
END $$;

-- ---------------------------------------------------------------------------------------------
-- get_job_earnings. Latest before this: 20261208120100_customer_service_charge.sql. It gains
-- `dispute_adjustment_minor`, last, so a screen can show agreed − adjustment − commission = net.
-- ---------------------------------------------------------------------------------------------
DROP FUNCTION public.get_job_earnings(uuid[]);
CREATE FUNCTION public.get_job_earnings(p_request_ids uuid[])
RETURNS TABLE (request_id uuid, currency char(3), agreed_amount_minor bigint,
               commission_rate_bps integer, commission_minor bigint, net_minor bigint,
               estimated_gateway_fee_minor bigint, actual_gateway_fee_minor bigint,
               tip_minor bigint, dispute_adjustment_minor bigint)
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  IF p_request_ids IS NULL OR cardinality(p_request_ids) > 200 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'between 0 and 200 jobs at a time';
  END IF;
  -- The provider side of `jobs_read_participant`, and the back office's read, without the
  -- customer's clause.
  RETURN QUERY
  SELECT j.request_id, j.currency, j.agreed_amount_minor, j.commission_rate_bps,
         j.commission_minor, j.net_minor, j.estimated_gateway_fee_minor,
         j.actual_gateway_fee_minor, j.tip_minor, j.dispute_adjustment_minor
  FROM public.jobs j
  WHERE j.request_id = ANY (p_request_ids)
    AND (v_uid IN (j.provider_id, j.worker_id)
         OR private.admin_may_read_request(j.request_id,
              ARRAY['finance_officer', 'dispute_officer', 'support_agent']::public.admin_role[]));
END $$;
REVOKE ALL ON FUNCTION public.get_job_earnings(uuid[]) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_job_earnings(uuid[]) TO authenticated;
