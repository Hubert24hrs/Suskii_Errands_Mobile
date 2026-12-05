-- Flutterwave, and the in-app payment model back (owner, 2026-12-05; ADR-0034).
--
-- Direct payment (ADR-0025) existed because the personal Play account could not carry financial
-- features. The app moved to the Faberon organisation account on 2026-12-04, so the platform
-- collects again: the customer pays Suskii, Suskii holds the money until the job is confirmed and
-- the dispute window has passed, and then the provider's share becomes available to withdraw. The
-- ledger, the holds, refunds, disputes and withdrawals were built in Phase 5 and have waited for a
-- gateway ever since; this migration is what the gateway needs from the database.
--
--   Terms     The commission is 10% (`commission_rate_bps` 1000, OD-06 superseded) and **Suskii
--             absorbs Flutterwave's fees** (`gateway_fee_bearer` = 'platform'): the provider gets
--             exactly 90% of the agreed price. Both are snapshotted per job — the rate at
--             `start_payment` as before, the bearer at capture — so a job keeps the terms it was
--             paid under. Every function that pays a provider already reads
--             `jobs.actual_gateway_fee_minor`, so writing 0 there for a platform-borne fee is the
--             whole change to earnings, disputes, chargebacks, cancellations and the wallet reads.
--             The fee is still posted to `gateway_fees` at capture (1a), where it stays as the
--             platform's cost.
--   Payouts   Flutterwave charges a transfer fee on top of the amount sent, so the provider
--             receives the whole payout and the platform posts the fee (the referral branch of
--             posting 1d, now for every payout). Fixed here as well: settlement payouts in flight
--             were not subtracted from the available balance (a provider could withdraw money
--             already on its way to them), and the settled-job sweep paid the whole balance on the
--             first job, which double-paid with several jobs settled at once. Each job now pays
--             its own share. A withdrawal takes a per-user lock and re-checks the balance, because
--             two concurrent requests both passed the check in the function.
--   Accounts  `add_payout_account` took ciphertext a phone cannot produce, so no app ever called
--             it. The number now arrives over TLS and is sealed here (ADR-0018, class
--             `payout_account`), with a blind index for the shared-account check and a masked copy
--             for display. Only the payments worker opens it, through a `service_role` function
--             that audits every read.
--   Capture   `gateway_capture_payment` checks currency as well as amount, records the gateway's
--             charge id (refunds need it), and **does not raise** on a late or mismatched capture:
--             it records a `payment_exceptions` row for finance and returns, so a webhook is not
--             retried for ever over money that needs a person.
--   Worker    The payments worker had no schedule. It now runs every minute there is outbox work
--             and every five minutes while a payment or payout awaits the gateway's final answer,
--             which is the reconciliation the webhook alone cannot be trusted for.

-- ---------------------------------------------------------------------------
-- Terms: 10% and a platform-borne gateway fee.
-- ---------------------------------------------------------------------------
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('commission_rate_bps', NULL, '1000', false),
       ('gateway_fee_bearer', NULL, '"platform"', false)
ON CONFLICT (key, country_code) DO UPDATE SET value = EXCLUDED.value, updated_at = now();
-- A per-country override would quietly keep the old rate in one market.
UPDATE public.remote_config rc SET value = '1000', updated_at = now()
WHERE rc.key LIKE 'commission_rate_bps_%';

SELECT private.audit_write('config.payment_terms', 'remote_config', 'commission_rate_bps', NULL,
  jsonb_build_object('commission_rate_bps', 1000, 'gateway_fee_bearer', 'platform',
                     'decided_by', 'owner', 'decided_on', '2026-12-05', 'adr', 'ADR-0034'),
  'owner_decision');

CREATE FUNCTION private.remote_config_text(p_key text)
RETURNS text
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT rc.value #>> '{}'
  FROM public.remote_config rc
  WHERE rc.key = p_key AND rc.country_code IS NULL AND jsonb_typeof(rc.value) = 'string';
$$;

ALTER TABLE public.jobs
  ADD COLUMN gateway_fee_bearer text
    CHECK (gateway_fee_bearer IS NULL OR gateway_fee_bearer IN ('provider', 'platform'));
COMMENT ON COLUMN public.jobs.gateway_fee_bearer IS
  'Who carried the collection fee, written once at capture. NULL on jobs paid before ADR-0034 '
  'means the provider, which is what they were paid under.';

ALTER TABLE public.payments
  ADD COLUMN gateway_charge_id  text CHECK (gateway_charge_id IS NULL
                                            OR length(gateway_charge_id) BETWEEN 1 AND 100),
  ADD COLUMN last_reconciled_at timestamptz;
ALTER TABLE public.payouts
  ADD COLUMN gateway_transfer_id text CHECK (gateway_transfer_id IS NULL
                                             OR length(gateway_transfer_id) BETWEEN 1 AND 100),
  ADD COLUMN last_reconciled_at  timestamptz;
CREATE INDEX payments_awaiting_gateway ON public.payments (created_at)
  WHERE status = 'pending' AND gateway_reference IS NOT NULL;
CREATE INDEX payouts_awaiting_gateway ON public.payouts (created_at)
  WHERE status IN ('submitted', 'pending');

-- ---------------------------------------------------------------------------
-- Money that needs a person: a capture we could not apply.
-- ---------------------------------------------------------------------------
CREATE TABLE public.payment_exceptions (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  payment_id    uuid REFERENCES public.payments (id),
  gateway       text NOT NULL,
  reference     text NOT NULL,
  kind          text NOT NULL CHECK (kind IN ('late_capture', 'amount_mismatch',
                                              'currency_mismatch', 'unknown_reference')),
  amount_minor  bigint,
  currency      char(3),
  detail        jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at    timestamptz NOT NULL DEFAULT now(),
  resolved_at   timestamptz,
  resolved_by   uuid REFERENCES auth.users (id),
  resolution    text CHECK (resolution IS NULL OR length(resolution) BETWEEN 3 AND 500),
  UNIQUE (gateway, reference, kind)
);
ALTER TABLE public.payment_exceptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payment_exceptions FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.payment_exceptions FROM anon, authenticated;
GRANT SELECT ON public.payment_exceptions TO authenticated;
GRANT ALL ON public.payment_exceptions TO service_role;
CREATE POLICY payment_exceptions_finance ON public.payment_exceptions FOR SELECT TO authenticated
  USING ((SELECT private.has_admin_role(
            ARRAY['super_admin', 'finance_officer']::public.admin_role[])));

CREATE FUNCTION private.record_payment_exception(
  p_payment_id uuid, p_gateway text, p_reference text, p_kind text, p_amount_minor bigint,
  p_currency char(3), p_detail jsonb)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  INSERT INTO public.payment_exceptions (payment_id, gateway, reference, kind, amount_minor,
                                         currency, detail)
  VALUES (p_payment_id, p_gateway, p_reference, p_kind, p_amount_minor, p_currency,
          coalesce(p_detail, '{}'::jsonb))
  ON CONFLICT (gateway, reference, kind) DO NOTHING;
  PERFORM private.record_health_check('payment_exception', 'warn',
    jsonb_build_object('kind', p_kind, 'gateway', p_gateway));
END $$;

CREATE FUNCTION public.resolve_payment_exception(p_exception_id bigint, p_resolution text)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF p_resolution IS NULL OR length(btrim(p_resolution)) < 3 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  UPDATE public.payment_exceptions e
  SET resolved_at = now(), resolved_by = v_uid, resolution = btrim(p_resolution)
  WHERE e.id = p_exception_id AND e.resolved_at IS NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYMENT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  PERFORM private.audit_write('payment_exception.resolved', 'payment_exceptions',
    p_exception_id::text, NULL, jsonb_build_object('resolution', btrim(p_resolution)), NULL);
  RETURN true;
END $$;

-- ---------------------------------------------------------------------------
-- Capture (posting 1a), replaced whole from 20261012120000: the fee bearer. Unchanged otherwise.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.confirm_payment(
  p_gateway text, p_gateway_reference text, p_amount_minor bigint, p_fee_minor bigint)
RETURNS public.job_status
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_payment public.payments%ROWTYPE;
  v_job     public.jobs%ROWTYPE;
  v_top     public.float_top_ups%ROWTYPE;
  v_fee     bigint;
  v_jobfee  bigint;
  v_entries jsonb;
  v_bearer  text := coalesce(private.remote_config_text('gateway_fee_bearer'), 'provider');
  v_tipnet  bigint;
BEGIN
  SELECT * INTO v_payment FROM public.payments p
  WHERE p.gateway = p_gateway AND p.gateway_reference = p_gateway_reference FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYMENT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF v_payment.status = 'held' THEN
    RETURN (SELECT r.status FROM public.requests r WHERE r.id = v_payment.request_id);
  END IF;
  IF v_payment.status <> 'pending' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  IF p_amount_minor <> v_payment.amount_minor THEN
    RAISE EXCEPTION 'ERR_PAYMENT_FAILED' USING ERRCODE = 'P0001',
      DETAIL = format('gateway reported %s, expected %s', p_amount_minor,
                      v_payment.amount_minor);
  END IF;

  v_fee := greatest(coalesce(p_fee_minor, 0), 0);
  UPDATE public.payments p
  SET status = 'held', fee_minor = v_fee, confirmed_at = now()
  WHERE p.id = v_payment.id;

  IF v_payment.kind = 'tip' THEN
    SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = v_payment.request_id;
    -- Posting 2. With a platform-borne fee the provider receives the whole tip.
    v_tipnet := CASE WHEN v_bearer = 'platform' THEN p_amount_minor ELSE p_amount_minor - v_fee END;
    v_entries := jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_pending',
                         'amount_minor', p_amount_minor - v_fee),
      jsonb_build_object('owner_kind', 'user', 'owner_id', v_job.provider_id,
                         'account_type', 'provider_earnings', 'amount_minor', -v_tipnet));
    IF v_fee > 0 THEN
      v_entries := v_entries || jsonb_build_array(
        jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                           'amount_minor', v_fee));
      IF v_bearer <> 'platform' THEN
        v_entries := v_entries || jsonb_build_array(
          jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                             'amount_minor', -v_fee));
      END IF;
    END IF;
    PERFORM ledger.post('tip_captured', v_payment.currency,
      'tip:' || v_payment.id::text, v_entries, v_payment.request_id, NULL);

    PERFORM private.notify(v_job.provider_id, 'job_status',
      'notification.tip.received.title', 'notification.tip.received.body',
      jsonb_build_object('request_id', v_payment.request_id,
                         'amount_minor', v_tipnet,
                         'currency', v_payment.currency), '/earnings');
    PERFORM private.emit_event('payment', v_payment.id::text, 'tip.captured',
      jsonb_build_object('payment_id', v_payment.id, 'request_id', v_payment.request_id,
                         'amount_minor', p_amount_minor));
    RETURN (SELECT r.status FROM public.requests r WHERE r.id = v_payment.request_id);
  END IF;

  -- The surcharge covers the float's share of the fee, as on the job payment (3a).
  v_jobfee := v_fee - v_payment.float_surcharge_minor;

  IF v_payment.kind = 'float_top_up' THEN
    v_entries := jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_pending',
                         'amount_minor', p_amount_minor - v_fee),
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'item_float',
                         'amount_minor', -v_payment.float_minor));
    IF v_jobfee <> 0 THEN
      v_entries := v_entries || jsonb_build_array(
        jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                           'amount_minor', v_jobfee));
    END IF;
    PERFORM ledger.post('payment_captured', v_payment.currency,
      'float_top_up:' || v_payment.id::text, v_entries, v_payment.request_id, NULL);

    UPDATE public.float_top_ups t SET status = 'paid', paid_at = now()
    WHERE t.payment_id = v_payment.id AND t.status = 'approved'
    RETURNING * INTO v_top;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
        DETAIL = 'the top-up is no longer waiting for this payment';
    END IF;
    UPDATE public.jobs j
    SET item_float_spent_minor = v_top.spent_minor, item_float_receipt_path = v_top.receipt_path
    WHERE j.request_id = v_payment.request_id;

    PERFORM private.notify(v_top.requested_by, 'job_status',
      'notification.float.top_up.paid.title', 'notification.float.top_up.paid.body',
      jsonb_build_object('request_id', v_payment.request_id, 'top_up_id', v_top.id,
                         'amount_minor', v_payment.float_minor,
                         'currency', v_payment.currency),
      '/jobs/' || v_payment.request_id::text);
    PERFORM private.emit_event('payment', v_payment.id::text, 'float.top_up_paid',
      jsonb_build_object('payment_id', v_payment.id, 'request_id', v_payment.request_id,
                         'top_up_id', v_top.id, 'amount_minor', p_amount_minor));
    RETURN (SELECT r.status FROM public.requests r WHERE r.id = v_payment.request_id);
  END IF;

  -- `actual_gateway_fee_minor` is the fee *the provider* carries: every earnings path subtracts
  -- it. A platform-borne fee is therefore written as 0 here and stays in `gateway_fees` below.
  UPDATE public.jobs j
  SET actual_gateway_fee_minor = CASE WHEN v_bearer = 'platform' THEN 0
                                      ELSE greatest(v_jobfee, 0) END,
      gateway_fee_bearer = v_bearer
  WHERE j.request_id = v_payment.request_id;

  v_entries := jsonb_build_array(
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_pending',
                       'amount_minor', p_amount_minor - v_fee),
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                       'amount_minor', -v_payment.job_amount_minor));
  IF v_payment.float_minor > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'item_float',
                         'amount_minor', -v_payment.float_minor));
  END IF;
  IF v_jobfee <> 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                         'amount_minor', v_jobfee));
  END IF;
  PERFORM ledger.post('payment_captured', v_payment.currency,
    'payment:' || v_payment.id::text, v_entries, v_payment.request_id, NULL);

  PERFORM private.emit_event('payment', v_payment.id::text, 'payment.held',
    jsonb_build_object('payment_id', v_payment.id, 'request_id', v_payment.request_id,
                       'amount_minor', p_amount_minor, 'fee_minor', v_fee,
                       'float_minor', v_payment.float_minor));
  RETURN private.mark_paid_held(v_payment.request_id);
END $$;

-- The gateway's answer, checked against what we asked for. Returns rather than raises for every
-- outcome a retry cannot change, so the webhook acknowledges and finance is told instead.
CREATE FUNCTION private.capture_payment(
  p_gateway text, p_reference text, p_amount_minor bigint, p_currency char(3),
  p_fee_minor bigint, p_charge_id text)
RETURNS text
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_payment public.payments%ROWTYPE;
BEGIN
  SELECT * INTO v_payment FROM public.payments p
  WHERE p.gateway = p_gateway AND p.gateway_reference = p_reference FOR UPDATE;
  IF NOT FOUND THEN
    PERFORM private.record_payment_exception(NULL, p_gateway, p_reference, 'unknown_reference',
      p_amount_minor, p_currency, jsonb_build_object('charge_id', p_charge_id));
    RETURN 'exception:unknown_reference';
  END IF;

  IF p_charge_id IS NOT NULL AND v_payment.gateway_charge_id IS NULL THEN
    UPDATE public.payments p SET gateway_charge_id = p_charge_id WHERE p.id = v_payment.id;
  END IF;
  IF v_payment.status = 'held' THEN
    RETURN 'already_held';
  END IF;
  IF upper(p_currency) <> v_payment.currency THEN
    PERFORM private.record_payment_exception(v_payment.id, p_gateway, p_reference,
      'currency_mismatch', p_amount_minor, upper(p_currency),
      jsonb_build_object('expected', v_payment.currency));
    RETURN 'exception:currency_mismatch';
  END IF;
  -- Less than we asked for is never a payment. More is money to give back: Flutterwave's own
  -- guidance is to give value and refund the excess, but an overpayment here is rare enough that a
  -- person decides, rather than code that refunds automatically.
  IF p_amount_minor <> v_payment.amount_minor THEN
    PERFORM private.record_payment_exception(v_payment.id, p_gateway, p_reference,
      'amount_mismatch', p_amount_minor, v_payment.currency,
      jsonb_build_object('expected', v_payment.amount_minor));
    RETURN 'exception:amount_mismatch';
  END IF;
  IF v_payment.status <> 'pending' THEN
    -- Paid after the attempt expired or failed: the customer's money is with the platform and
    -- the job is not. Finance refunds it (RB-03).
    PERFORM private.record_payment_exception(v_payment.id, p_gateway, p_reference,
      'late_capture', p_amount_minor, v_payment.currency,
      jsonb_build_object('status', v_payment.status));
    RETURN 'exception:late_capture';
  END IF;

  PERFORM private.confirm_payment(p_gateway, p_reference, p_amount_minor, p_fee_minor);
  RETURN 'held';
END $$;

-- A charge the gateway says failed or was abandoned: the attempt ends and the job goes back to
-- agreed, so the customer can try again with a new attempt.
CREATE FUNCTION private.fail_gateway_payment(p_gateway text, p_reference text, p_reason_key text)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_payment public.payments%ROWTYPE;
  v_reason  text := CASE WHEN p_reason_key ~ '^[a-z0-9_]{3,60}$' THEN p_reason_key
                         ELSE 'gateway_declined' END;
BEGIN
  SELECT * INTO v_payment FROM public.payments p
  WHERE p.gateway = p_gateway AND p.gateway_reference = p_reference FOR UPDATE;
  IF NOT FOUND OR v_payment.status <> 'pending' THEN
    RETURN false;
  END IF;
  UPDATE public.payments p SET status = 'failed', failed_reason_key = v_reason
  WHERE p.id = v_payment.id;
  IF v_payment.kind = 'job' AND EXISTS (SELECT 1 FROM public.requests r
             WHERE r.id = v_payment.request_id AND r.status = 'payment_pending') THEN
    PERFORM private.job_transition(v_payment.request_id, 'payment_pending', 'agreed', NULL,
      'system', v_reason);
  END IF;
  PERFORM private.notify(v_payment.payer_id, 'system',
    'notification.payment.failed.title', 'notification.payment.failed.body',
    jsonb_build_object('request_id', v_payment.request_id, 'reason_key', v_reason),
    '/requests/' || v_payment.request_id::text);
  PERFORM private.emit_event('payment', v_payment.id::text, 'payment.failed',
    jsonb_build_object('payment_id', v_payment.id, 'request_id', v_payment.request_id,
                       'reason_key', v_reason));
  RETURN true;
END $$;

-- ---------------------------------------------------------------------------
-- Payout results, replaced whole from 20260921121500: the transfer fee is charged on top of the
-- amount sent, so the beneficiary receives the whole payout and the platform carries the fee
-- (posting 1d now has the referral branch's shape for every source). A failed payout tells the
-- beneficiary. A reversal restores the whole amount; the fee stays spent.
-- ---------------------------------------------------------------------------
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
    UPDATE public.payouts p
    SET status = 'failed', failure_reason_key = p_reason_key, settled_at = now()
    WHERE p.id = p_payout_id;
    -- Nothing is posted: the money never left, so the beneficiary is still owed it and the books
    -- already say so. The balance is available again the moment this commits.
    IF v_payout.withdrawal_id IS NOT NULL THEN
      UPDATE public.withdrawals w SET status = 'failed' WHERE w.id = v_payout.withdrawal_id;
    END IF;
    PERFORM private.notify(v_payout.beneficiary_id, 'system',
      'notification.payout.failed.title', 'notification.payout.failed.body',
      jsonb_build_object('payout_id', p_payout_id, 'amount_minor', v_payout.amount_minor,
                         'currency', v_payout.currency), '/earnings');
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

-- ---------------------------------------------------------------------------
-- Available balance, replaced whole from 20260922120100: settlement payouts in flight are
-- committed money too. Before this, a provider could withdraw a balance the settled-job sweep was
-- already paying out.
-- ---------------------------------------------------------------------------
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
         ELSE 0 END;
$$;

-- The settled-job sweep, replaced whole: each job pays its own share, capped by what is actually
-- available, so several jobs settling together are several payouts and none is paid twice.
CREATE OR REPLACE FUNCTION private.pay_out_settled_jobs(p_limit integer DEFAULT 100)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_count integer := 0;
  v_row   record;
  v_owed  bigint;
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
      AND NOT j.direct_payment
      AND NOT EXISTS (SELECT 1 FROM public.payouts p
                      WHERE p.request_id = j.request_id
                        AND p.status IN ('requested', 'submitted', 'pending', 'succeeded'))
    ORDER BY j.confirmed_at
    LIMIT least(greatest(coalesce(p_limit, 100), 1), 500)
  LOOP
    BEGIN
      PERFORM pg_advisory_xact_lock(hashtextextended(
        'available:' || v_row.provider_id::text || ':' || v_row.currency, 0));
      v_owed := least(v_row.share,
                      private.available_minor(v_row.provider_id, 'provider_earnings',
                                              v_row.currency));
      IF v_owed > 0 THEN
        PERFORM private.create_payout(v_row.provider_id, 'provider_earnings', v_owed,
          v_row.currency, v_row.request_id, NULL);
        v_count := v_count + 1;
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

-- Two withdrawals for the same balance, started together, each passed `request_withdrawal`'s
-- check before either was inserted. The lock serialises them per person and currency, and the
-- re-check runs in a statement that sees the first one's row. It guards a person's request (a
-- signed-in caller); an insert with no user behind it (back office, test fixtures) is the
-- operator's own statement and is let through. Definer rights: the caller cannot read `ledger`.
CREATE FUNCTION private.withdrawals_guard_balance()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN NEW;
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(
    'available:' || NEW.user_id::text || ':' || NEW.currency, 0));
  IF NEW.amount_minor > private.available_minor(NEW.user_id,
                          NEW.source_account::ledger.account_type, NEW.currency) THEN
    RAISE EXCEPTION 'ERR_INSUFFICIENT_BALANCE' USING ERRCODE = 'P0001';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.withdrawals_guard_balance() FROM PUBLIC;
CREATE TRIGGER withdrawals_guard_balance BEFORE INSERT ON public.withdrawals
  FOR EACH ROW EXECUTE FUNCTION private.withdrawals_guard_balance();

-- ---------------------------------------------------------------------------
-- Payout accounts: sealed here, opened only by the payments worker.
-- ---------------------------------------------------------------------------
SELECT private.create_field_data_key('payout_account');
SELECT private.create_field_data_key('bidx_payout_account');

ALTER TABLE public.payout_accounts
  ADD COLUMN account_masked   text CHECK (account_masked IS NULL OR length(account_masked) <= 40),
  ADD COLUMN institution_name text CHECK (institution_name IS NULL
                                          OR length(btrim(institution_name)) BETWEEN 2 AND 120),
  ADD COLUMN archived_at      timestamptz;
ALTER TABLE public.payout_accounts
  -- What the gateway's name enquiry said. `not_available` is the honest answer where the gateway
  -- has no enquiry for the rail (Rwanda's mobile money and banks, as far as the documentation
  -- shows): the account is usable, and the app tells the provider to check the number twice.
  ADD COLUMN name_check text CHECK (name_check IS NULL
                                    OR name_check IN ('matched', 'not_available', 'failed'));
GRANT SELECT (account_masked, institution_name, archived_at, name_check)
  ON public.payout_accounts TO authenticated;

-- Rwanda pays out to MTN MoMo, Airtel Money and bank accounts (owner, 2026-12-05). Cards are a
-- way to pay, not a way to be paid: Flutterwave's payout routes for RWF are mobile money and
-- bank transfer. The operator codes are configuration because the documentation lists `MPS` and
-- `MTN` for Rwanda without saying which network `MPS` reaches (VERIFY-IN-RESEARCH; settled by the
-- first test-mode transfer, RB-04).
UPDATE public.countries c
SET config = jsonb_set(coalesce(c.config, '{}'::jsonb), '{server,mobile_money_operators}',
  '[{"id": "mtn", "name": "MTN MoMo", "code": "MTN"},
    {"id": "airtel", "name": "Airtel Money", "code": "MPS"}]'::jsonb, true)
WHERE c.code = 'RW';

CREATE FUNCTION private.record_payout_account_check(
  p_payout_account_id uuid, p_verified boolean, p_holder_name text, p_name_check text)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  UPDATE public.payout_accounts pa
  SET name_check = CASE WHEN p_name_check IN ('matched', 'not_available', 'failed')
                        THEN p_name_check END
  WHERE pa.id = p_payout_account_id AND pa.archived_at IS NULL;
  IF NOT FOUND THEN
    -- Archived while the enquiry was in flight: nothing to verify any more.
    RETURN false;
  END IF;
  PERFORM private.record_payout_account_verification(p_payout_account_id, p_verified,
                                                     p_holder_name);
  PERFORM private.notify((SELECT pa.user_id FROM public.payout_accounts pa
                          WHERE pa.id = p_payout_account_id), 'system',
    CASE WHEN p_verified THEN 'notification.payout_account.verified.title'
         ELSE 'notification.payout_account.failed.title' END,
    CASE WHEN p_verified THEN 'notification.payout_account.verified.body'
         ELSE 'notification.payout_account.failed.body' END,
    jsonb_build_object('payout_account_id', p_payout_account_id, 'name_check', p_name_check),
    '/earnings/payout-accounts');
  RETURN true;
END $$;

CREATE FUNCTION public.gateway_record_account_check(
  p_payout_account_id uuid, p_verified boolean, p_holder_name text, p_name_check text)
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$ SELECT private.record_payout_account_check(p_payout_account_id, p_verified,
                                                 p_holder_name, p_name_check); $$;

DROP FUNCTION public.add_payout_account(text, public.payout_rail, text, text, bytea, bytea,
                                        boolean);

CREATE FUNCTION public.add_payout_account(
  p_idempotency_key text, p_rail public.payout_rail, p_institution_code text,
  p_institution_name text, p_account_number text, p_holder_name text,
  p_make_default boolean DEFAULT true)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_country char(2);
  v_number  text := regexp_replace(coalesce(p_account_number, ''), '[[:space:]+-]', '', 'g');
  v_bidx    bytea;
  v_shared  integer;
  v_id      uuid := gen_random_uuid();
  v_old     public.payout_accounts%ROWTYPE;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'add_payout_account',
    jsonb_build_object('rail', p_rail, 'institution_code', p_institution_code));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'payout_account_id')::uuid;
  END IF;

  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = v_uid;
  IF v_country IS NULL THEN
    RAISE EXCEPTION 'ERR_COUNTRY_NOT_SUPPORTED' USING ERRCODE = 'P0001';
  END IF;

  -- A Nigerian account is a ten-digit NUBAN. A mobile money number is the phone number with the
  -- country's calling code, which is how Flutterwave addresses it (a Rwandan MoMo number is
  -- 2507xxxxxxxx). A leading 0 is the local form of the same number.
  IF p_rail = 'mobile_money' AND v_country = 'RW' AND v_number ~ '^0?7[0-9]{8}$' THEN
    v_number := '250' || right(v_number, 9);
  END IF;
  IF v_number !~ '^[0-9]{6,20}$'
     OR (p_rail = 'bank' AND v_country = 'NG' AND v_number !~ '^[0-9]{10}$')
     OR (p_rail = 'mobile_money' AND v_country = 'RW' AND v_number !~ '^2507[0-9]{8}$')
     OR (p_rail = 'mobile_money' AND v_number !~ '^[1-9][0-9]{8,14}$')
     OR p_institution_code IS NULL OR p_institution_code !~ '^[A-Za-z0-9]{2,20}$'
     OR p_holder_name IS NULL OR length(btrim(p_holder_name)) NOT BETWEEN 2 AND 120 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- The institution must be one this country pays out to: a bank code from the gateway's list is
  -- checked by the gateway itself, but a mobile money operator is ours to name.
  IF p_rail = 'mobile_money' AND NOT EXISTS (
       SELECT 1 FROM public.countries c,
              jsonb_array_elements(coalesce(c.config -> 'server' -> 'mobile_money_operators',
                                            '[]'::jsonb)) o
       WHERE c.code = v_country AND upper(o ->> 'code') = upper(p_institution_code)) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'mobile money operator not offered in this country';
  END IF;

  -- Five live accounts, three new ones a day: enough for anybody changing banks, too few to use
  -- this as an account-number oracle.
  IF (SELECT count(*) FROM public.payout_accounts pa
      WHERE pa.user_id = v_uid AND pa.archived_at IS NULL) >= 5
     OR (SELECT count(*) FROM public.payout_accounts pa
         WHERE pa.user_id = v_uid AND pa.created_at > now() - interval '1 day') >= 3 THEN
    RAISE EXCEPTION 'ERR_RATE_LIMITED' USING ERRCODE = 'P0001';
  END IF;

  v_bidx := private.blind_index('payout_account',
              v_country || '|' || upper(p_institution_code) || '|' || v_number);
  SELECT * INTO v_old FROM public.payout_accounts pa
  WHERE pa.user_id = v_uid AND pa.account_blind_index = v_bidx;
  IF FOUND AND v_old.archived_at IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'this account is already registered';
  END IF;
  SELECT count(DISTINCT pa.user_id)::integer INTO v_shared FROM public.payout_accounts pa
  WHERE pa.account_blind_index = v_bidx AND pa.user_id <> v_uid;

  IF v_old.id IS NOT NULL THEN
    -- The same account, archived earlier and added again: brought back rather than duplicated
    -- (one row per person and account is a constraint), and checked again from the start.
    v_id := v_old.id;
    UPDATE public.payout_accounts pa
    SET archived_at = NULL, verified_at = NULL, name_check = NULL,
        institution_name = nullif(btrim(coalesce(p_institution_name, '')), ''),
        holder_name = btrim(p_holder_name)
    WHERE pa.id = v_id;
  ELSE
    INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext,
                                        account_blind_index, account_masked, institution_code,
                                        institution_name, holder_name)
    VALUES (v_id, v_uid, v_country, p_rail,
            private.seal('payout_account', v_number, v_id::text), v_bidx,
            private.mask_tail(v_number, 4), upper(p_institution_code),
            nullif(btrim(coalesce(p_institution_name, '')), ''), btrim(p_holder_name));
  END IF;

  IF p_make_default OR NOT EXISTS (SELECT 1 FROM public.payout_accounts pa
                                   WHERE pa.user_id = v_uid AND pa.is_default) THEN
    -- Two statements: the one-default index is checked row by row, so flipping both in one
    -- UPDATE can meet the new default before the old one is cleared.
    UPDATE public.payout_accounts pa SET is_default = false
    WHERE pa.user_id = v_uid AND pa.is_default AND pa.id <> v_id;
    UPDATE public.payout_accounts pa SET is_default = true WHERE pa.id = v_id;
  END IF;

  IF v_shared > 0 THEN
    PERFORM private.raise_fraud_flag('user', v_uid::text, 'payout_account_reuse', 65::smallint,
      jsonb_build_object('other_accounts', v_shared, 'payout_account_id', v_id));
  END IF;

  -- The gateway's name enquiry confirms the account exists and whose it is. Until it answers,
  -- `verified_at` stays NULL and no payout can use it.
  PERFORM private.emit_event('payout', v_id::text, 'payout_account.registered',
    jsonb_build_object('payout_account_id', v_id, 'user_id', v_uid, 'rail', p_rail,
                       'institution_code', upper(p_institution_code), 'country_code', v_country));
  PERFORM private.audit_write('payout_account.added', 'payout_accounts', v_id::text, NULL,
    jsonb_build_object('rail', p_rail, 'institution_code', upper(p_institution_code),
                       'account_masked', private.mask_tail(v_number, 4)), NULL);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('payout_account_id', v_id));
  RETURN v_id;
END $$;

-- An account is never deleted: payouts that went to it must still say where they went. Archiving
-- takes it out of use, and a payout already created keeps its account.
CREATE FUNCTION public.archive_payout_account(p_payout_account_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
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
  PERFORM private.audit_write('payout_account.archived', 'payout_accounts',
    p_payout_account_id::text, NULL, NULL, NULL);
  RETURN true;
END $$;

CREATE FUNCTION public.set_default_payout_account(p_payout_account_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.payout_accounts pa
                 WHERE pa.id = p_payout_account_id AND pa.user_id = v_uid
                   AND pa.archived_at IS NULL) THEN
    RAISE EXCEPTION 'ERR_PAYOUT_ACCOUNT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  UPDATE public.payout_accounts pa SET is_default = false
  WHERE pa.user_id = v_uid AND pa.is_default AND pa.id <> p_payout_account_id;
  UPDATE public.payout_accounts pa SET is_default = true WHERE pa.id = p_payout_account_id;
  RETURN true;
END $$;

-- The only place a payout account number is opened. `service_role` alone, and every open is
-- written to the audit log with the reason it was needed.
CREATE FUNCTION private.payout_target(p_account_id uuid, p_reason text)
RETURNS TABLE (rail public.payout_rail, institution_code text, account_number text,
               holder_name text, country_code char(2), currency char(3))
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  PERFORM private.audit_write('payout_account.opened', 'payout_accounts', p_account_id::text,
    NULL, NULL, p_reason);
  RETURN QUERY
  SELECT pa.rail, pa.institution_code,
         private.open('payout_account', pa.account_ciphertext, pa.id::text),
         pa.holder_name, pa.country_code, c.currency_code
  FROM public.payout_accounts pa
  JOIN public.countries c ON c.code = pa.country_code
  -- Accounts registered under the Phase 5 signature carry ciphertext from outside the database,
  -- which this key cannot open. None were ever created (no app could call it), but the guard is
  -- cheap: a blob that is not ours is skipped rather than raising inside a payout.
  WHERE pa.id = p_account_id AND get_byte(pa.account_ciphertext, 0) = 1;
END $$;

CREATE FUNCTION public.gateway_payout_target(p_payout_id uuid)
RETURNS TABLE (rail public.payout_rail, institution_code text, account_number text,
               holder_name text, country_code char(2), currency char(3))
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT t.* FROM public.payouts p,
         LATERAL private.payout_target(p.payout_account_id, 'payout:' || p.id::text) t
  WHERE p.id = p_payout_id;
$$;

CREATE FUNCTION public.gateway_payout_account_target(p_payout_account_id uuid)
RETURNS TABLE (rail public.payout_rail, institution_code text, account_number text,
               holder_name text, country_code char(2), currency char(3))
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT * FROM private.payout_target(p_payout_account_id, 'name_enquiry');
$$;

-- ---------------------------------------------------------------------------
-- The gateway seam's new doors (service_role only, like the rest of `gateway_*`).
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.gateway_capture_payment(
  p_gateway text, p_gateway_reference text, p_amount_minor bigint, p_currency char(3),
  p_fee_minor bigint, p_charge_id text DEFAULT NULL)
RETURNS text
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$ SELECT private.capture_payment(p_gateway, p_gateway_reference, p_amount_minor, p_currency,
                                     p_fee_minor, p_charge_id); $$;

CREATE FUNCTION public.gateway_fail_payment(
  p_gateway text, p_gateway_reference text, p_reason_key text)
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$ SELECT private.fail_gateway_payment(p_gateway, p_gateway_reference, p_reason_key); $$;

CREATE FUNCTION public.gateway_record_transfer_id(p_payout_id uuid, p_transfer_id text)
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  UPDATE public.payouts p SET gateway_transfer_id = p_transfer_id
  WHERE p.id = p_payout_id AND p.gateway_transfer_id IS NULL
  RETURNING true;
$$;

-- What the worker should ask the gateway about: payments still pending a few minutes after the
-- checkout was created, and payouts submitted but not yet final. Each is asked at most every five
-- minutes, and a payment past its expiry is left to `expire_payments`.
CREATE FUNCTION public.gateway_reconcile_candidates(p_limit integer DEFAULT 50)
RETURNS TABLE (kind text, id uuid, gateway text, reference text, external_id text,
               country_code char(2))
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  (SELECT 'payment', p.id, p.gateway, p.gateway_reference, p.gateway_charge_id, r.country_code
   FROM public.payments p JOIN public.requests r ON r.id = p.request_id
   WHERE p.status = 'pending' AND p.gateway_reference IS NOT NULL
     AND p.created_at < now() - interval '2 minutes'
     AND coalesce(p.last_reconciled_at, p.created_at) < now() - interval '5 minutes'
   ORDER BY p.created_at
   LIMIT least(greatest(coalesce(p_limit, 50), 1), 200))
  UNION ALL
  (SELECT 'payout', o.id, o.gateway, o.gateway_reference, o.gateway_transfer_id, pa.country_code
   FROM public.payouts o JOIN public.payout_accounts pa ON pa.id = o.payout_account_id
   WHERE o.status IN ('submitted', 'pending') AND o.gateway IS NOT NULL
     AND coalesce(o.last_reconciled_at, o.created_at) < now() - interval '5 minutes'
   ORDER BY o.created_at
   LIMIT least(greatest(coalesce(p_limit, 50), 1), 200));
$$;

CREATE FUNCTION public.gateway_mark_reconciled(p_kind text, p_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF p_kind = 'payment' THEN
    UPDATE public.payments p SET last_reconciled_at = now() WHERE p.id = p_id;
  ELSIF p_kind = 'payout' THEN
    UPDATE public.payouts p SET last_reconciled_at = now() WHERE p.id = p_id;
  END IF;
END $$;

REVOKE ALL ON FUNCTION
  public.gateway_capture_payment(text, text, bigint, char, bigint, text),
  public.gateway_fail_payment(text, text, text),
  public.gateway_record_transfer_id(uuid, text),
  public.gateway_reconcile_candidates(integer),
  public.gateway_mark_reconciled(text, uuid),
  public.gateway_payout_target(uuid),
  public.gateway_payout_account_target(uuid),
  public.gateway_record_account_check(uuid, boolean, text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
  public.gateway_capture_payment(text, text, bigint, char, bigint, text),
  public.gateway_fail_payment(text, text, text),
  public.gateway_record_transfer_id(uuid, text),
  public.gateway_reconcile_candidates(integer),
  public.gateway_mark_reconciled(text, uuid),
  public.gateway_payout_target(uuid),
  public.gateway_payout_account_target(uuid),
  public.gateway_record_account_check(uuid, boolean, text, text)
  TO service_role;

REVOKE ALL ON FUNCTION
  private.remote_config_text(text),
  private.record_payment_exception(uuid, text, text, text, bigint, char, jsonb),
  private.capture_payment(text, text, bigint, char, bigint, text),
  private.fail_gateway_payment(text, text, text),
  private.withdrawals_guard_balance(),
  private.payout_target(uuid, text),
  private.record_payout_account_check(uuid, boolean, text, text)
  FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION
  public.add_payout_account(text, public.payout_rail, text, text, text, text, boolean),
  public.archive_payout_account(uuid),
  public.set_default_payout_account(uuid),
  public.resolve_payment_exception(bigint, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.add_payout_account(text, public.payout_rail, text, text, text, text, boolean),
  public.archive_payout_account(uuid),
  public.set_default_payout_account(uuid),
  public.resolve_payment_exception(bigint, text)
  TO authenticated;

-- ---------------------------------------------------------------------------
-- Finance: one summary per country and currency, scoped like every other KPI.
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.admin_finance_summary(p_from date, p_to date, p_country char(2) DEFAULT NULL)
RETURNS TABLE (country_code char(2), currency char(3),
               payments_count bigint, collected_minor bigint, gateway_fees_minor bigint,
               commission_minor bigint, provider_share_minor bigint,
               refunded_minor bigint,
               payouts_succeeded_count bigint, payouts_succeeded_minor bigint,
               payouts_failed_count bigint, payouts_in_flight_minor bigint,
               held_now_minor bigint, open_exceptions bigint)
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_scope char(2)[] := private.kpi_guard(
    ARRAY['super_admin', 'finance_officer']::public.admin_role[], p_country);
BEGIN
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from OR p_to - p_from > 366 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  RETURN QUERY
  WITH pay AS (
    SELECT r.country_code AS cc, p.currency AS cur, count(*)::bigint AS n,
           sum(p.amount_minor)::bigint AS amt, sum(p.fee_minor)::bigint AS fee
    FROM public.payments p JOIN public.requests r ON r.id = p.request_id
    WHERE p.confirmed_at >= p_from AND p.confirmed_at < p_to + 1
      AND p.status IN ('held', 'refunded', 'partially_refunded')
      AND (v_scope IS NULL OR r.country_code = ANY (v_scope))
    GROUP BY 1, 2),
  job AS (
    SELECT r.country_code AS cc, j.currency AS cur,
           sum(coalesce(j.commission_minor, 0))::bigint AS comm,
           sum(coalesce(j.net_minor, 0) - coalesce(j.actual_gateway_fee_minor, 0))::bigint AS share
    FROM public.jobs j JOIN public.requests r ON r.id = j.request_id
    JOIN public.payments p ON p.request_id = j.request_id AND p.kind = 'job'
      AND p.status IN ('held', 'refunded', 'partially_refunded')
    WHERE p.confirmed_at >= p_from AND p.confirmed_at < p_to + 1
      AND (v_scope IS NULL OR r.country_code = ANY (v_scope))
    GROUP BY 1, 2),
  ref AS (
    SELECT r.country_code AS cc, f.currency AS cur, sum(f.amount_minor)::bigint AS amt
    FROM public.refunds f JOIN public.requests r ON r.id = f.request_id
    WHERE f.status = 'succeeded' AND f.created_at >= p_from AND f.created_at < p_to + 1
      AND (v_scope IS NULL OR r.country_code = ANY (v_scope))
    GROUP BY 1, 2),
  pout AS (
    SELECT pa.country_code AS cc, o.currency AS cur,
           count(*) FILTER (WHERE o.status = 'succeeded')::bigint AS ok_n,
           coalesce(sum(o.amount_minor) FILTER (WHERE o.status = 'succeeded'), 0)::bigint AS ok_amt,
           count(*) FILTER (WHERE o.status = 'failed')::bigint AS bad_n,
           coalesce(sum(o.amount_minor) FILTER (WHERE o.status IN ('requested', 'submitted',
                                                                   'pending')), 0)::bigint AS fly
    FROM public.payouts o JOIN public.payout_accounts pa ON pa.id = o.payout_account_id
    WHERE o.created_at >= p_from AND o.created_at < p_to + 1
      AND (v_scope IS NULL OR pa.country_code = ANY (v_scope))
    GROUP BY 1, 2),
  held AS (
    SELECT r.country_code AS cc, p.currency AS cur, sum(p.job_amount_minor)::bigint AS amt
    FROM public.payments p JOIN public.requests r ON r.id = p.request_id
    WHERE p.status = 'held' AND p.kind = 'job'
      AND r.status IN ('paid_held', 'assigned', 'en_route', 'arrived', 'in_progress',
                       'completed_by_provider', 'confirmed', 'disputed')
      AND (v_scope IS NULL OR r.country_code = ANY (v_scope))
    GROUP BY 1, 2),
  keys AS (
    SELECT cc, cur FROM pay UNION SELECT cc, cur FROM pout UNION SELECT cc, cur FROM held)
  SELECT k.cc, k.cur, coalesce(pay.n, 0), coalesce(pay.amt, 0), coalesce(pay.fee, 0),
         coalesce(job.comm, 0), coalesce(job.share, 0), coalesce(ref.amt, 0),
         coalesce(pout.ok_n, 0), coalesce(pout.ok_amt, 0), coalesce(pout.bad_n, 0),
         coalesce(pout.fly, 0), coalesce(held.amt, 0),
         (SELECT count(*) FROM public.payment_exceptions e
          WHERE e.resolved_at IS NULL AND (e.currency IS NULL OR e.currency = k.cur))::bigint
  FROM keys k
  LEFT JOIN pay ON pay.cc = k.cc AND pay.cur = k.cur
  LEFT JOIN job ON job.cc = k.cc AND job.cur = k.cur
  LEFT JOIN ref ON ref.cc = k.cc AND ref.cur = k.cur
  LEFT JOIN pout ON pout.cc = k.cc AND pout.cur = k.cur
  LEFT JOIN held ON held.cc = k.cc AND held.cur = k.cur
  ORDER BY 1, 2;
END $$;
REVOKE ALL ON FUNCTION public.admin_finance_summary(date, date, char) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_finance_summary(date, date, char) TO authenticated;

-- ---------------------------------------------------------------------------
-- The payments worker's schedule: every minute there is outbox work for it, and every five
-- minutes while something waits on the gateway's final answer.
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('payments-dispatch', '* * * * *',
      $cron$SELECT private.invoke_edge_worker('payments-worker')
            WHERE EXISTS (SELECT 1 FROM private.outbox o
                          WHERE o.aggregate IN ('payment', 'payout') AND o.dispatched_at IS NULL
                            AND o.attempts < 8
                            AND (o.claimed_at IS NULL
                                 OR o.claimed_at < now() - interval '5 minutes'))
               OR (extract(minute FROM now())::integer % 5 = 0
                   AND (EXISTS (SELECT 1 FROM public.payments p
                                WHERE p.status = 'pending' AND p.gateway_reference IS NOT NULL)
                        OR EXISTS (SELECT 1 FROM public.payouts o
                                   WHERE o.status IN ('submitted', 'pending'))))$cron$);
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- A webhook that failed on our side is processed again when the gateway retries.
--
-- `ingest_webhook` refused any event id it had seen, so a valid event whose processing failed
-- (the handler answers 500 to ask for exactly this retry) was dropped as a duplicate when the
-- retry came, and nothing ever marked a valid event processed. Now the handler marks it, and an
-- event seen but never processed is handed back. Every function downstream is idempotent —
-- `capture_payment` answers `already_held`, `record_payout_result` returns early on the same
-- status — so two copies arriving together cost a second call, not a second posting.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.ingest_webhook(
  p_gateway text, p_event_id text, p_signature_valid boolean, p_payload jsonb)
RETURNS bigint
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_id bigint;
  v_processed timestamptz;
  v_valid boolean;
BEGIN
  SELECT w.id, w.processed_at, w.signature_valid INTO v_id, v_processed, v_valid
  FROM public.webhook_events w
  WHERE w.gateway = p_gateway AND w.gateway_event_id = p_event_id
  ORDER BY w.received_at
  LIMIT 1;
  IF FOUND THEN
    -- Seen and finished, or seen and forged: the gateway is retrying, not telling us anything.
    IF v_processed IS NOT NULL OR NOT v_valid OR NOT p_signature_valid THEN
      RETURN NULL;
    END IF;
    UPDATE public.webhook_events w SET attempts = w.attempts + 1 WHERE w.id = v_id;
    RETURN v_id;
  END IF;

  INSERT INTO public.webhook_events (gateway, gateway_event_id, signature_valid, payload)
  VALUES (p_gateway, p_event_id, p_signature_valid, p_payload)
  ON CONFLICT DO NOTHING
  RETURNING id INTO v_id;

  IF v_id IS NULL THEN
    RETURN NULL;
  END IF;
  IF NOT p_signature_valid THEN
    UPDATE public.webhook_events w SET processed_at = now(), error = 'ERR_INVALID_PAYLOAD'
    WHERE w.id = v_id;
    PERFORM private.emit_event('payment', v_id::text, 'webhook.signature_invalid',
      jsonb_build_object('gateway', p_gateway, 'event_id', p_event_id));
  END IF;
  RETURN v_id;
END $$;

ALTER TABLE public.webhook_events ADD COLUMN IF NOT EXISTS attempts integer NOT NULL DEFAULT 1;

CREATE FUNCTION public.gateway_mark_webhook_processed(p_id bigint, p_error text DEFAULT NULL)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  UPDATE public.webhook_events w SET processed_at = now(), error = left(p_error, 120)
  WHERE w.id = p_id AND w.processed_at IS NULL;
$$;

REVOKE ALL ON FUNCTION public.gateway_mark_webhook_processed(bigint, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.gateway_mark_webhook_processed(bigint, text) TO service_role;
