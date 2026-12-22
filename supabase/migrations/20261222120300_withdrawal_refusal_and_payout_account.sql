-- V17 and V18 (fix round 2026-12-22).
--
--   * V17. A withdrawal above the second threshold needs two different people. The check for that
--     also stopped the person who had signed first from refusing it, so with one officer it could be
--     neither finished nor refused, and the amount stayed off the provider's balance. The rule is
--     about approving: the same person may still refuse. An answer that is neither yes nor no is
--     refused before anything is written.
--   * V18. An automatic payout for a job took the provider's default account whatever its country. A
--     provider who moved from Nigeria to Rwanda with a job still to be paid had their naira sent to
--     the Rwandan account. Only an account in a country that uses the payout's currency counts now.
--     With none, the job waits as it does for a provider with no account. An account is added for
--     the country the person is in, so one who moved without an account where they worked has to
--     move back to add it. A withdrawal is not affected: its currency comes from the account the
--     person chose.

-- The account a job's payout goes to now, or NULL. Also the answer to whether a new try would go to
-- the same account as the last one.
CREATE FUNCTION private.job_payout_account(p_beneficiary uuid, p_currency char(3))
RETURNS uuid
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT pa.id FROM public.payout_accounts pa
  JOIN public.countries c ON c.code = pa.country_code
  WHERE pa.user_id = p_beneficiary AND pa.verified_at IS NOT NULL
    AND c.currency_code = p_currency
    AND pa.created_at <= now() - private.payout_account_hold()
  ORDER BY pa.is_default DESC, pa.created_at
  LIMIT 1;
$$;
REVOKE ALL ON FUNCTION private.job_payout_account(uuid, char) FROM PUBLIC, anon, authenticated;

-- Replaced whole. Otherwise the 20261218160400 definition.
CREATE OR REPLACE FUNCTION private.create_payout(
  p_beneficiary uuid, p_source ledger.account_type, p_amount_minor bigint, p_currency char(3),
  p_request_id uuid DEFAULT NULL, p_withdrawal_id uuid DEFAULT NULL)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_account uuid;
  v_id      uuid;
BEGIN
  IF p_withdrawal_id IS NOT NULL THEN
    -- The account the person chose when they asked, if it is still theirs and still verified.
    -- The hold was applied when they asked.
    SELECT pa.id INTO v_account
    FROM public.withdrawals w
    JOIN public.payout_accounts pa ON pa.id = w.payout_account_id
    WHERE w.id = p_withdrawal_id AND pa.user_id = p_beneficiary AND pa.verified_at IS NOT NULL;
  ELSE
    v_account := private.job_payout_account(p_beneficiary, p_currency);
    IF v_account IS NULL AND EXISTS (SELECT 1 FROM public.payout_accounts pa
                                     JOIN public.countries c ON c.code = pa.country_code
                                     WHERE pa.user_id = p_beneficiary
                                       AND pa.verified_at IS NOT NULL
                                       AND c.currency_code = p_currency) THEN
      -- Only accounts still on hold: the payout waits for the next run.
      RAISE EXCEPTION 'ERR_PAYOUT_ACCOUNT_ON_HOLD' USING ERRCODE = 'P0001';
    END IF;
  END IF;
  IF v_account IS NULL THEN
    -- Not an assertion that they have no account: an unverified one is not somewhere money may
    -- be sent, and saying so is what stops a typo becoming a stranger's windfall.
    RAISE EXCEPTION 'ERR_PAYOUT_ACCOUNT_NOT_FOUND' USING ERRCODE = 'P0001',
      DETAIL = 'no verified payout account for this currency';
  END IF;

  INSERT INTO public.payouts (beneficiary_id, payout_account_id, request_id, withdrawal_id,
                              source_account, amount_minor, currency)
  VALUES (p_beneficiary, v_account, p_request_id, p_withdrawal_id, p_source, p_amount_minor,
          p_currency)
  RETURNING id INTO v_id;

  PERFORM private.emit_event('payout', v_id::text, 'payout.requested',
    jsonb_build_object('payout_id', v_id, 'beneficiary_id', p_beneficiary,
                       'payout_account_id', v_account, 'amount_minor', p_amount_minor,
                       'currency', p_currency, 'source_account', p_source));
  RETURN v_id;
END $$;

-- Replaced whole. Otherwise the 20261219200000 definition.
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
  -- Neither yes nor no decides nothing.
  IF p_approve IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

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
  -- approver twice, which the CHECK cannot see. Refusing takes one person, and it may be the one
  -- who has already signed: otherwise a single officer could neither finish it nor let it go.
  IF p_approve AND EXISTS (SELECT 1 FROM public.approvals a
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
    IF private.chargeback_reserve_minor(v_w.user_id, v_w.currency)
         + private.paid_after_end_minor(v_w.user_id, 'provider_earnings', v_w.currency) > 0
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
