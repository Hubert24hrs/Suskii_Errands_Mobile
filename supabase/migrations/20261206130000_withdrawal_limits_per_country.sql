-- Withdrawal limits per country. `min_withdrawal_minor` and the two approval thresholds were
-- one global number of minor units, read without a country: 100000 is NGN 1,000 but RWF 100,000,
-- because the franc has no minor unit (exponent 0). A Rwandan provider could not withdraw less
-- than about USD 70. Found in the on-phone end-to-end test, 2026-12-06.
--
-- The lookup now prefers the payout account's country row and falls back to the global one.
-- Rwanda's figures are the Nigerian ones converted and rounded `[A]` (OD-63): minimum RWF 1,000,
-- one approver from RWF 500,000, two from RWF 2,000,000.

CREATE FUNCTION private.withdrawal_limit_minor(p_key text, p_country char(2))
RETURNS bigint
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT (rc.value #>> '{}')::bigint
  FROM public.remote_config rc
  WHERE rc.key = p_key AND (rc.country_code = p_country OR rc.country_code IS NULL)
    AND jsonb_typeof(rc.value) = 'number'
  ORDER BY rc.country_code NULLS LAST
  LIMIT 1;
$$;
REVOKE ALL ON FUNCTION private.withdrawal_limit_minor(text, char) FROM PUBLIC;

INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('min_withdrawal_minor', 'RW', '1000', true),
  ('withdrawal_single_approver_minor', 'RW', '500000', false),
  ('withdrawal_second_approver_minor', 'RW', '2000000', false)
ON CONFLICT (key, country_code) DO NOTHING;

CREATE OR REPLACE FUNCTION public.request_withdrawal(
  p_idempotency_key text, p_source text, p_amount_minor bigint, p_payout_account_id uuid)
RETURNS public.withdrawal_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid       uuid := private.require_user();
  v_claim     jsonb;
  v_account   public.payout_accounts%ROWTYPE;
  v_currency  char(3);
  v_available bigint;
  v_min       integer;
  v_one       integer;
  v_two       integer;
  v_required  smallint;
  v_status    public.withdrawal_status;
  v_id        uuid;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'request_withdrawal',
    jsonb_build_object('source', p_source, 'amount_minor', p_amount_minor,
                       'payout_account_id', p_payout_account_id));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.withdrawal_status;
  END IF;

  IF p_source NOT IN ('provider_earnings', 'referral_earnings')
     OR p_amount_minor IS NULL OR p_amount_minor <= 0 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_account FROM public.payout_accounts pa
  WHERE pa.id = p_payout_account_id AND pa.user_id = v_uid;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYOUT_ACCOUNT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_account.verified_at IS NULL THEN
    RAISE EXCEPTION 'ERR_PAYOUT_ACCOUNT_NOT_FOUND' USING ERRCODE = 'P0001',
      DETAIL = 'the account has not been verified with the bank yet';
  END IF;

  SELECT c.currency_code INTO v_currency FROM public.countries c
  WHERE c.code = v_account.country_code;

  v_min := coalesce(private.withdrawal_limit_minor('min_withdrawal_minor', v_account.country_code), 100000);
  IF p_amount_minor < v_min THEN
    RAISE EXCEPTION 'ERR_WITHDRAWAL_BELOW_MINIMUM' USING ERRCODE = 'P0001',
      DETAIL = format('minimum is %s', v_min);
  END IF;

  -- Available, not earned: money already committed to a withdrawal in flight is not available
  -- again, which is what stops the same balance being withdrawn twice.
  v_available := private.available_minor(v_uid, p_source::ledger.account_type, v_currency);
  IF p_amount_minor > v_available THEN
    RAISE EXCEPTION 'ERR_INSUFFICIENT_BALANCE' USING ERRCODE = 'P0001',
      DETAIL = format('available %s', v_available);
  END IF;

  v_one := coalesce(private.withdrawal_limit_minor('withdrawal_single_approver_minor', v_account.country_code), 50000000);
  v_two := coalesce(private.withdrawal_limit_minor('withdrawal_second_approver_minor', v_account.country_code), 200000000);
  v_required := CASE WHEN p_amount_minor >= v_two THEN 2
                     WHEN p_amount_minor >= v_one THEN 1
                     ELSE 0 END::smallint;
  v_status := CASE WHEN v_required = 0 THEN 'approved' ELSE 'awaiting_approval' END
                ::public.withdrawal_status;

  INSERT INTO public.withdrawals (user_id, source_account, payout_account_id, amount_minor,
                                  currency, status, approvals_required)
  VALUES (v_uid, p_source, p_payout_account_id, p_amount_minor, v_currency,
          v_status, v_required)
  RETURNING id INTO v_id;

  IF v_required > 0 THEN
    INSERT INTO public.approvals (subject_kind, subject_id, action, payload, requested_by, level)
    SELECT 'withdrawal', v_id::text, 'withdrawal.approve',
           jsonb_build_object('amount_minor', p_amount_minor, 'currency', v_currency),
           v_uid, lvl
    FROM generate_series(1, v_required) lvl;
  END IF;

  PERFORM private.emit_event('withdrawal', v_id::text, 'withdrawal.requested',
    jsonb_build_object('withdrawal_id', v_id, 'user_id', v_uid, 'amount_minor', p_amount_minor,
                       'currency', v_currency, 'source_account', p_source,
                       'approvals_required', v_required, 'status', v_status));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', v_status, 'withdrawal_id', v_id));
  RETURN v_status;
END $$;
