-- D1 and V10 (fix round 2026-12-22). A payout the gateway refuses for a reason of the platform's own
-- (its balance, its settings, its address, its key) is held for staff instead of being tried again:
-- a refused transfer keeps its reference at the gateway, so another try cannot tell anybody more.
-- The provider is told once that it is delayed, the money alarm fails until staff deal with it, and
-- only `staff_release_payout` ends it, after which a new payout is made with a reference of its own.
-- A job whose payout failed because of the provider's account waits until that account changes,
-- and the provider is told of such a failure once.

ALTER TABLE public.payment_exceptions DROP CONSTRAINT payment_exceptions_kind_check;
ALTER TABLE public.payment_exceptions ADD CONSTRAINT payment_exceptions_kind_check
  CHECK (kind IN ('late_capture', 'amount_mismatch', 'currency_mismatch', 'unknown_reference',
                  'customer_overcharged', 'refund_outcome_unknown', 'chargeback_contest',
                  'chargeback_needs_review', 'earnings_recognise_failed', 'float_release_failed',
                  'payout_held'));

-- Private, because `payouts` is readable whole by the person paid, and this is about the platform.
CREATE TABLE private.payout_holds (
  payout_id  uuid PRIMARY KEY REFERENCES public.payouts (id) ON DELETE RESTRICT,
  reason_key text NOT NULL CHECK (length(reason_key) BETWEEN 3 AND 60),
  held_at    timestamptz NOT NULL DEFAULT now(),
  ended_at   timestamptz,
  ended_by   uuid REFERENCES auth.users (id) ON DELETE RESTRICT,
  note       text CHECK (note IS NULL OR length(note) BETWEEN 3 AND 500)
);
CREATE INDEX payout_holds_open ON private.payout_holds (held_at) WHERE ended_at IS NULL;
REVOKE ALL ON private.payout_holds FROM PUBLIC, anon, authenticated;

-- Which refusals hold a payout. A timeout, the relay's own refusals and anything unclear are not
-- here: those keep their tries, because the transfer may exist or the next try may go through.
-- In test mode the worker adds the gateway's words after a colon.
CREATE FUNCTION private.payout_refusal_holds(p_reason_key text)
RETURNS boolean
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT coalesce(split_part(p_reason_key, ':', 1) IN
    ('gateway_insufficient_balance', 'gateway_not_enabled', 'gateway_ip_not_allowed',
     'gateway_http_401'), false);
$$;

CREATE FUNCTION private.payout_is_held(p_payout_id uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM private.payout_holds h
                 WHERE h.payout_id = p_payout_id AND h.ended_at IS NULL);
$$;

-- A payout that is over, whatever ended it, is not sent any more: its instruction is closed with it.
CREATE FUNCTION private.close_payout_request(p_payout_id uuid, p_reason_key text)
RETURNS void
LANGUAGE sql
SET search_path = ''
AS $$
  UPDATE private.outbox o
  SET dispatched_at = now(), claimed_at = NULL,
      last_error = left(coalesce(p_reason_key, o.last_error), 200)
  WHERE o.aggregate = 'payout' AND o.aggregate_id = p_payout_id::text
    AND o.event_type = 'payout.requested' AND o.dispatched_at IS NULL;
$$;

-- Holds the payout when the refusal is one of the platform's own. True when it is held, now or
-- already. The payout keeps its status, so its amount stays reserved and no run makes another.
CREATE FUNCTION private.hold_payout(p_payout_id uuid, p_reason_key text, p_why text DEFAULT NULL)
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

  -- Once for the job or the withdrawal, not once for every payout made for it.
  IF NOT EXISTS (SELECT 1 FROM private.payout_holds h JOIN public.payouts p ON p.id = h.payout_id
                 WHERE h.payout_id <> p_payout_id AND p.beneficiary_id = v_payout.beneficiary_id
                   AND (p.request_id = v_payout.request_id
                        OR p.withdrawal_id = v_payout.withdrawal_id)) THEN
    PERFORM private.notify(v_payout.beneficiary_id, 'system',
      'notification.payout.delayed.title', 'notification.payout.delayed.body',
      jsonb_build_object('payout_id', p_payout_id, 'amount_minor', v_payout.amount_minor,
                         'currency', v_payout.currency), '/earnings');
  END IF;
  RETURN true;
END $$;

CREATE FUNCTION private.end_payout_hold(p_payout_id uuid, p_by uuid, p_note text)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  UPDATE private.payout_holds h SET ended_at = now(), ended_by = p_by, note = p_note
  WHERE h.payout_id = p_payout_id AND h.ended_at IS NULL;
  IF FOUND THEN
    UPDATE public.payment_exceptions e
    SET resolved_at = now(), resolved_by = p_by, resolution = p_note
    WHERE e.kind = 'payout_held' AND e.reference = 'payout:' || p_payout_id::text
      AND e.resolved_at IS NULL;
  END IF;
END $$;

-- Whether the person has already been told of this very failure: the same account, the same reason,
-- and the account neither checked again nor paid since.
CREATE FUNCTION private.payout_failure_told(p_payout_id uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.payouts n
    JOIN public.payout_accounts pa ON pa.id = n.payout_account_id
    JOIN public.payouts f ON f.beneficiary_id = n.beneficiary_id
                         AND f.payout_account_id = n.payout_account_id AND f.id <> n.id
    WHERE n.id = p_payout_id AND f.request_id IS NOT NULL AND f.status = 'failed'
      AND f.failure_reason_key IS NOT DISTINCT FROM n.failure_reason_key
      AND f.settled_at > coalesce(pa.verified_at, '-infinity')
      AND NOT EXISTS (SELECT 1 FROM public.payouts s
                      WHERE s.beneficiary_id = n.beneficiary_id
                        AND s.payout_account_id = n.payout_account_id
                        AND s.status = 'succeeded' AND s.settled_at > f.settled_at));
$$;

-- A job waits when its last payout failed for something about the account and the next one would go
-- to that same account, unchecked since. Any other failure leaves the job to the next run.
CREATE FUNCTION private.payout_waits_for_account(
  p_request_id uuid, p_provider_id uuid, p_currency char(3))
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM (SELECT p.payout_account_id, p.status, p.failure_reason_key, p.settled_at
                   FROM public.payouts p
                   WHERE p.beneficiary_id = p_provider_id AND p.request_id = p_request_id
                   ORDER BY p.created_at DESC, p.id DESC LIMIT 1) l
    JOIN public.payout_accounts pa ON pa.id = l.payout_account_id
    WHERE l.status = 'failed'
      AND l.failure_reason_key IN ('gateway_account_invalid', 'transfer_refused', 'transfer_failed')
      AND coalesce(pa.verified_at <= l.settled_at, true)
      AND private.job_payout_account(p_provider_id, p_currency) = l.payout_account_id);
$$;

-- Ends a held payout so that a new one can be made. Staff come through `staff_release_payout`; the
-- database owner may call this one (RB-04). p_again false gives a withdrawal's amount back to the
-- person instead of sending it again. A job is still owed either way, so the next run pays it.
CREATE FUNCTION private.release_held_payout(
  p_payout_id uuid, p_by uuid, p_note text, p_again boolean DEFAULT true)
RETURNS public.payout_status
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_payout public.payouts%ROWTYPE;
  v_reason text;
  v_again  boolean := coalesce(p_again, true);
BEGIN
  SELECT * INTO v_payout FROM public.payouts p WHERE p.id = p_payout_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYOUT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT h.reason_key INTO v_reason FROM private.payout_holds h
  WHERE h.payout_id = p_payout_id AND h.ended_at IS NULL;
  IF v_reason IS NULL OR v_payout.status NOT IN ('requested', 'submitted', 'pending') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'only a payout held for staff can be released';
  END IF;

  -- The platform's own reason stays on the payout, so the wallet does not show it as the
  -- provider's failure, and nobody is told it failed: a new one follows.
  UPDATE public.payouts p
  SET status = 'failed', failure_reason_key = v_reason, settled_at = now()
  WHERE p.id = p_payout_id;
  PERFORM private.end_payout_hold(p_payout_id, p_by, p_note);
  PERFORM private.close_payout_request(p_payout_id, v_reason);
  PERFORM private.audit_write('payout.released', 'payouts', p_payout_id::text,
    jsonb_build_object('status', v_payout.status),
    jsonb_build_object('status', 'failed', 'reason_key', v_reason), NULL);
  PERFORM private.emit_event('payout', p_payout_id::text, 'payout.failed',
    jsonb_build_object('payout_id', p_payout_id, 'reason_key', v_reason));

  IF v_payout.withdrawal_id IS NOT NULL THEN
    -- Its amount is still reserved here, so below zero means the balance no longer covers it.
    IF v_again THEN
      PERFORM pg_advisory_xact_lock(hashtextextended(
        'available:' || v_payout.beneficiary_id::text || ':' || v_payout.currency, 0));
      v_again := private.available_minor(v_payout.beneficiary_id,
        v_payout.source_account::ledger.account_type, v_payout.currency) >= 0;
    END IF;
    IF v_again THEN
      -- `withdrawals_dispatch_on_approval` makes the new payout.
      UPDATE public.withdrawals w SET status = 'approved'
      WHERE w.id = v_payout.withdrawal_id AND w.status = 'processing';
    ELSE
      UPDATE public.withdrawals w SET status = 'failed'
      WHERE w.id = v_payout.withdrawal_id AND w.status IN ('approved', 'processing');
      PERFORM private.notify(v_payout.beneficiary_id, 'system',
        'notification.payout.failed.title', 'notification.payout.failed.body',
        jsonb_build_object('payout_id', p_payout_id, 'amount_minor', v_payout.amount_minor,
                           'currency', v_payout.currency), '/earnings');
    END IF;
  END IF;
  RETURN 'failed'::public.payout_status;
END $$;

CREATE FUNCTION public.staff_release_payout(p_idempotency_key text, p_payout_id uuid, p_note text)
RETURNS public.payout_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_note   text := btrim(coalesce(p_note, ''));
  v_person uuid;
  v_status public.payout_status;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'staff_release_payout',
    jsonb_build_object('payout_id', p_payout_id));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.payout_status;
  END IF;
  -- What Flutterwave's own record says about the reference, and what was fixed.
  IF p_payout_id IS NULL OR length(v_note) NOT BETWEEN 3 AND 500 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  -- One answer for a payout that does not exist and one outside the caller's countries.
  SELECT p.beneficiary_id INTO v_person FROM public.payouts p WHERE p.id = p_payout_id;
  IF v_person IS NULL OR NOT private.admin_may_read_user(
       v_person, ARRAY['finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PAYOUT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_uid = v_person THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;

  v_status := private.release_held_payout(p_payout_id, v_uid, v_note);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', v_status));
  RETURN v_status;
END $$;

REVOKE ALL ON FUNCTION
  private.payout_refusal_holds(text),
  private.payout_is_held(uuid),
  private.close_payout_request(uuid, text),
  private.hold_payout(uuid, text, text),
  private.end_payout_hold(uuid, uuid, text),
  private.payout_failure_told(uuid),
  private.payout_waits_for_account(uuid, uuid, char),
  private.release_held_payout(uuid, uuid, text, boolean),
  public.staff_release_payout(text, uuid, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.staff_release_payout(text, uuid, text) TO authenticated;

-- Replaced whole. Otherwise the 20260921121600 definition.
CREATE OR REPLACE FUNCTION private.fail_outbox(p_id bigint, p_reason_key text, p_retry boolean DEFAULT true)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  UPDATE private.outbox o
  SET claimed_at = NULL,
      last_error = left(coalesce(p_reason_key, 'ERR_INTERNAL'), 200),
      -- A permanent failure is marked dispatched so it stops being retried; it is still in the
      -- table with its error, which is what an operator needs to see.
      -- An event already closed stays closed: a worker that answers late does not reopen it.
      dispatched_at = CASE WHEN p_retry THEN o.dispatched_at ELSE now() END
  WHERE o.id = p_id;
  RETURN FOUND;
END $$;

-- The door every worker's "no" comes through. For a payout refused for a reason of the platform's
-- own it holds the payout and closes the instruction in one step, so a worker that has not been
-- updated cannot send it again either. Replaces the 20260921121700 wrapper.
CREATE OR REPLACE FUNCTION public.gateway_fail_outbox(
  p_id bigint, p_reason_key text, p_retry boolean DEFAULT true)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_event private.outbox%ROWTYPE;
  v_held  boolean := false;
BEGIN
  SELECT * INTO v_event FROM private.outbox o
  WHERE o.id = p_id AND o.event_type = 'payout.requested' AND o.dispatched_at IS NULL;
  IF FOUND THEN
    v_held := private.hold_payout(v_event.aggregate_id::uuid, p_reason_key,
      CASE WHEN v_event.attempts > 1 THEN 'An earlier try had no clear answer. Look for this '
        'payout on Flutterwave before you release it.' END);
  END IF;
  RETURN private.fail_outbox(p_id, p_reason_key, p_retry AND NOT v_held);
END $$;

-- An account is opened only for a payout that may still be sent. Replaces the 20261205120000
-- definition, which opened it for any.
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
  SELECT * INTO v_payout FROM public.payouts p WHERE p.id = p_payout_id;
  IF NOT FOUND THEN
    RETURN;
  END IF;
  IF v_payout.status NOT IN ('requested', 'submitted', 'pending')
     OR private.payout_is_held(p_payout_id) THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'this payout is finished or held: there is nothing to send';
  END IF;
  RETURN QUERY SELECT t.* FROM private.payout_target(v_payout.payout_account_id,
                                                     'payout:' || v_payout.id::text) t;
END $$;

-- Replaced whole. Otherwise the 20261205120000 definition.
CREATE OR REPLACE FUNCTION private.record_payout_result(
  p_payout_id uuid, p_status public.payout_status, p_gateway text DEFAULT NULL,
  p_gateway_reference text DEFAULT NULL, p_fee_minor bigint DEFAULT 0,
  p_reason_key text DEFAULT NULL)
RETURNS public.payout_status
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_payout  public.payouts%ROWTYPE;
  v_fee     bigint := greatest(coalesce(p_fee_minor, 0), 0);
  v_entries jsonb;
BEGIN
  SELECT * INTO v_payout FROM public.payouts p WHERE p.id = p_payout_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYOUT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_payout.status = p_status THEN
    RETURN p_status;   -- the gateway is retrying; nothing new has happened
  END IF;
  -- A final answer is final: a late "pending" must not reopen a payout that already succeeded or
  -- failed.
  IF v_payout.status IN ('succeeded', 'failed', 'reversed') AND p_status IN ('submitted', 'pending') THEN
    RETURN v_payout.status;
  END IF;

  IF p_status IN ('submitted', 'pending') THEN
    UPDATE public.payouts p SET status = p_status, gateway = coalesce(p_gateway, p.gateway),
      gateway_reference = coalesce(p_gateway_reference, p.gateway_reference)
    WHERE p.id = p_payout_id;
    IF v_payout.withdrawal_id IS NOT NULL THEN
      UPDATE public.withdrawals w SET status = 'processing'
      WHERE w.id = v_payout.withdrawal_id AND w.status = 'approved';
    END IF;
    RETURN p_status;
  END IF;

  IF p_status = 'succeeded' THEN
    IF v_payout.status NOT IN ('requested', 'submitted', 'pending') THEN
      RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
    END IF;
    UPDATE public.payouts p
    SET status = 'succeeded', fee_minor = v_fee, settled_at = now(),
        gateway = coalesce(p_gateway, p.gateway),
        gateway_reference = coalesce(p_gateway_reference, p.gateway_reference)
    WHERE p.id = p_payout_id;
    -- It went through after all, so there is nothing left to hold or to send.
    PERFORM private.end_payout_hold(p_payout_id, NULL, 'The gateway says it was paid.');
    PERFORM private.close_payout_request(p_payout_id, NULL);

    v_entries := jsonb_build_array(
      jsonb_build_object('owner_kind', 'user', 'owner_id', v_payout.beneficiary_id,
                         'account_type', v_payout.source_account,
                         'amount_minor', v_payout.amount_minor),
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_available',
                         'amount_minor', -v_payout.amount_minor));
    IF v_fee > 0 THEN
      v_entries := v_entries || jsonb_build_array(
        jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                           'amount_minor', v_fee),
        jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_available',
                           'amount_minor', -v_fee));
    END IF;
    PERFORM ledger.post('payout_paid', v_payout.currency, 'payout:' || p_payout_id::text,
      v_entries, v_payout.request_id, NULL);

    IF v_payout.withdrawal_id IS NOT NULL THEN
      UPDATE public.withdrawals w SET status = 'paid', paid_at = now()
      WHERE w.id = v_payout.withdrawal_id;
    END IF;
    IF v_payout.request_id IS NOT NULL THEN
      PERFORM private.job_transition(v_payout.request_id, 'settlement_pending', 'settled',
        NULL, 'system', 'payout_succeeded');
    END IF;

    PERFORM private.notify(v_payout.beneficiary_id, 'system',
      'notification.payout.paid.title', 'notification.payout.paid.body',
      jsonb_build_object('payout_id', p_payout_id,
                         'amount_minor', v_payout.amount_minor,
                         'currency', v_payout.currency), '/earnings');
    PERFORM private.emit_event('payout', p_payout_id::text, 'payout.succeeded',
      jsonb_build_object('payout_id', p_payout_id, 'amount_minor', v_payout.amount_minor,
                         'fee_minor', v_fee));
    RETURN 'succeeded'::public.payout_status;
  END IF;

  IF p_status = 'failed' THEN
    IF v_payout.status NOT IN ('requested', 'submitted', 'pending') THEN
      RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
    END IF;
    -- A refusal of the platform's own is not the end of the payout, and neither is a later
    -- answer about one already held: staff decide (`staff_release_payout`).
    IF private.hold_payout(p_payout_id, p_reason_key,
         CASE WHEN v_payout.status <> 'requested'
              THEN 'The gateway took the transfer and refused it later.' END) THEN
      RETURN v_payout.status;
    END IF;
    UPDATE public.payouts p
    SET status = 'failed', failure_reason_key = p_reason_key, settled_at = now()
    WHERE p.id = p_payout_id;
    PERFORM private.close_payout_request(p_payout_id, p_reason_key);
    -- Nothing is posted: the money never left, so the beneficiary is still owed it and the books
    -- already say so. The balance is available again the moment this commits.
    IF v_payout.withdrawal_id IS NOT NULL THEN
      UPDATE public.withdrawals w SET status = 'failed' WHERE w.id = v_payout.withdrawal_id;
    END IF;
    -- Once for each cause. A withdrawal is always answered: the person asked for it.
    IF v_payout.withdrawal_id IS NOT NULL OR NOT private.payout_failure_told(p_payout_id) THEN
      PERFORM private.notify(v_payout.beneficiary_id, 'system',
        'notification.payout.failed.title', 'notification.payout.failed.body',
        jsonb_build_object('payout_id', p_payout_id, 'amount_minor', v_payout.amount_minor,
                           'currency', v_payout.currency), '/earnings');
    END IF;
    PERFORM private.emit_event('payout', p_payout_id::text, 'payout.failed',
      jsonb_build_object('payout_id', p_payout_id, 'reason_key', p_reason_key));
    RETURN 'failed'::public.payout_status;
  END IF;

  -- Reversed: posting 8. The bank sent it back. The beneficiary's balance is restored in full; the
  -- transfer fee stays spent, and the platform carries it because the beneficiary did nothing
  -- wrong.
  IF v_payout.status <> 'succeeded' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'only a succeeded payout can reverse';
  END IF;
  UPDATE public.payouts p
  SET status = 'reversed', failure_reason_key = p_reason_key WHERE p.id = p_payout_id;

  PERFORM ledger.post('payout_paid', v_payout.currency, 'payout-reversal:' || p_payout_id::text,
    jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_available',
                         'amount_minor', v_payout.amount_minor),
      jsonb_build_object('owner_kind', 'user', 'owner_id', v_payout.beneficiary_id,
                         'account_type', v_payout.source_account,
                         'amount_minor', -v_payout.amount_minor)),
    v_payout.request_id, NULL);

  IF v_payout.withdrawal_id IS NOT NULL THEN
    UPDATE public.withdrawals w SET status = 'failed' WHERE w.id = v_payout.withdrawal_id;
  END IF;
  PERFORM private.notify(v_payout.beneficiary_id, 'system',
    'notification.payout.reversed.title', 'notification.payout.reversed.body',
    jsonb_build_object('payout_id', p_payout_id, 'amount_minor', v_payout.amount_minor,
                       'currency', v_payout.currency, 'reason_key', p_reason_key), '/earnings');
  PERFORM private.emit_event('payout', p_payout_id::text, 'payout.reversed',
    jsonb_build_object('payout_id', p_payout_id, 'reason_key', p_reason_key));
  RETURN 'reversed'::public.payout_status;
END $$;

-- What the gateway paid on payouts that had ended here (`record_payout_result`), until finance has booked
-- it. The person has that money while the books still say that it is owed to them, so it is not theirs to
-- withdraw, and nothing pays it once more. Once it is booked the payout is `succeeded`.
CREATE FUNCTION private.paid_after_end_minor(
  p_user uuid, p_account ledger.account_type, p_currency char(3))
RETURNS bigint
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce(sum(p.amount_minor), 0)::bigint
  FROM public.payouts p
  WHERE p.beneficiary_id = p_user AND p.source_account = p_account::text
    AND p.currency = p_currency AND p.status = 'failed'
    AND EXISTS (SELECT 1 FROM public.payment_exceptions e
                WHERE e.reference = 'payout:' || p.id::text AND e.kind = 'payout_paid_after_end'
                  AND e.resolved_at IS NULL);
$$;
REVOKE ALL ON FUNCTION private.paid_after_end_minor(uuid, ledger.account_type, char)
  FROM PUBLIC, anon, authenticated;

-- Replaced whole. Otherwise the 20261219190000 definition.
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
              THEN private.chargeback_reserve_minor(p_user, p_currency) ELSE 0 END
       - private.paid_after_end_minor(p_user, p_account, p_currency);
$$;

-- Replaced whole. Otherwise the 20261219200000 definition.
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
      -- A job waiting for its provider to change the account would otherwise keep a place at
      -- the front of every run. With nothing left to pay it still comes through, to be settled.
      AND NOT (private.payout_waits_for_account(j.request_id, j.provider_id, j.currency)
               AND private.available_minor(j.provider_id, 'provider_earnings', j.currency) > 0)
    -- Jobs that can be paid come first. One whose provider has no checked account fails on every
    -- run, and a hundred of them would leave no place for anybody else.
    ORDER BY private.job_payout_account(j.provider_id, j.currency) IS NULL, j.confirmed_at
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
      v_held  := private.chargeback_reserve_minor(v_row.provider_id, v_row.currency)
                 + private.paid_after_end_minor(v_row.provider_id, 'provider_earnings', v_row.currency);
      v_avail := private.available_minor(v_row.provider_id, 'provider_earnings', v_row.currency);
      v_owed  := least(v_share, v_avail);
      IF v_owed > 0
         AND private.payout_waits_for_account(v_row.request_id, v_row.provider_id, v_row.currency) THEN
        NULL;   -- failed since the query above
      ELSIF v_owed > 0 THEN
        PERFORM private.create_payout(v_row.provider_id, 'provider_earnings', v_owed,
          v_row.currency, v_row.request_id, NULL);
        v_count := v_count + 1;
      ELSIF v_share > 0 AND v_held > 0 AND v_avail + v_held > 0 THEN
        -- What is left is held for a chargeback on another of this provider's jobs (OD-78), or because
        -- the gateway paid a payout that had ended. This job waits for finance rather than being marked
        -- as paid by a withdrawal. A job with no share, or a provider with nothing held, settles (A.2).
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

-- Replaced whole. Otherwise the 20261219130000 definition.
CREATE OR REPLACE FUNCTION private.stuck_payouts(p_hours integer)
RETURNS TABLE (payout_id uuid, status public.payout_status, currency char(3), amount_minor bigint,
               country_code char(2), stuck_since timestamptz, last_checked_at timestamptz)
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT p.id, p.status, p.currency, p.amount_minor, pr.country_code,
         greatest(p.created_at, c.created_at), c.created_at
  FROM public.payouts p
  LEFT JOIN LATERAL (SELECT sc.created_at FROM private.stuck_payout_checks sc
                     WHERE sc.payout_id = p.id ORDER BY sc.id DESC LIMIT 1) c ON true
  LEFT JOIN public.profiles pr ON pr.user_id = p.beneficiary_id
  WHERE p_hours > 0
    -- `payouts_open`'s own predicate, so the probe reads that index and never the table, which
    -- gains a row for every job and every withdrawal.
    AND p.status IN ('requested', 'submitted', 'pending')
    -- Implied by the line below; it lets the index bound the scan by its own column.
    AND p.created_at < now() - make_interval(hours => p_hours)
    AND greatest(p.created_at, c.created_at) < now() - make_interval(hours => p_hours)
    -- Held for staff, which the money alarm counts by itself.
    AND NOT private.payout_is_held(p.id)
  ORDER BY 6;
$$;

-- Replaced whole. Otherwise the 20261219150300 definition.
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

  RETURN jsonb_build_object(
    'status', CASE WHEN EXISTS (SELECT 1 FROM jsonb_each(checks) c
                                WHERE c.value ->> 'status' = 'fail') THEN 'fail'
                   WHEN EXISTS (SELECT 1 FROM jsonb_each(checks) c
                                WHERE c.value ->> 'status' = 'warn') THEN 'warn'
                   ELSE 'ok' END,
    'checked_at', now(), 'checks', checks);
END $$;
