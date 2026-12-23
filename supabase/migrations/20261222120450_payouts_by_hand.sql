-- D17 (owner, 2026-12-22; ADR-0066). Until the gateway may send transfers, a payout can be paid by a
-- person: from the company's bank, with the staff console saying whom, how much and to which account.
--
-- By hand is a channel a payout is given when its row is made, `gateway = 'manual'`, and keeps for
-- good. It gets no instruction for the worker, no function a gateway answers through will touch it,
-- and no payout made for a gateway can be recorded as paid by hand (ADR-0057, decision 5). Turning
-- the switch on or off changes the payouts made after it, and none that exist.

ALTER TABLE public.payouts DROP CONSTRAINT payouts_gateway_check;
ALTER TABLE public.payouts ADD CONSTRAINT payouts_gateway_check
  CHECK (gateway IS NULL OR gateway IN ('flutterwave', 'paystack', 'stripe', 'console', 'manual'));
CREATE INDEX payouts_by_hand ON public.payouts (created_at) WHERE gateway = 'manual';

-- `payouts.by_hand` in `remote_config`. A country's own row wins over the global one. No row, or
-- anything in it but true, is off. Only `create_payout` decides by it.
CREATE FUNCTION private.payouts_by_hand(p_country char(2))
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce((SELECT rc.value = 'true'::jsonb FROM public.remote_config rc
                   WHERE rc.key = 'payouts.by_hand'
                     AND (rc.country_code = p_country OR rc.country_code IS NULL)
                   ORDER BY rc.country_code NULLS LAST LIMIT 1), false);
$$;
REVOKE ALL ON FUNCTION private.payouts_by_hand(char) FROM PUBLIC, anon, authenticated;

-- Replaced whole. Otherwise the 20261222120300 definition.
CREATE OR REPLACE FUNCTION private.create_payout(
  p_beneficiary uuid, p_source ledger.account_type, p_amount_minor bigint, p_currency char(3),
  p_request_id uuid DEFAULT NULL, p_withdrawal_id uuid DEFAULT NULL)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_account uuid;
  v_country char(2);
  v_by_hand boolean;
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

  SELECT pa.country_code, private.payouts_by_hand(pa.country_code) INTO v_country, v_by_hand
  FROM public.payout_accounts pa WHERE pa.id = v_account;

  INSERT INTO public.payouts (beneficiary_id, payout_account_id, request_id, withdrawal_id,
                              source_account, amount_minor, currency, gateway)
  VALUES (p_beneficiary, v_account, p_request_id, p_withdrawal_id, p_source, p_amount_minor,
          p_currency, CASE WHEN v_by_hand THEN 'manual' END)
  RETURNING id INTO v_id;
  -- A person pays this one from the staff console, so the worker is given nothing to send.
  IF v_by_hand THEN
    RETURN v_id;
  END IF;

  PERFORM private.emit_event('payout', v_id::text, 'payout.requested',
    jsonb_build_object('payout_id', v_id, 'beneficiary_id', p_beneficiary,
                       'payout_account_id', v_account, 'amount_minor', p_amount_minor,
                       'currency', p_currency, 'country_code', v_country,
                       'source_account', p_source));
  RETURN v_id;
END $$;

-- Replaced whole. Otherwise the 20261222120430 definition.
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
  v_cash    text;
  v_job     public.job_status;
  v_payment uuid;
  v_entries jsonb;
BEGIN
  SELECT * INTO v_payout FROM public.payouts p WHERE p.id = p_payout_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYOUT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  -- Two channels that never meet: a gateway's word does not move a payout paid by hand, and one
  -- made for a gateway cannot be recorded as paid by hand.
  IF (v_payout.gateway IS NOT DISTINCT FROM 'manual') <> (p_gateway IS NOT DISTINCT FROM 'manual') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'this payout belongs to another channel';
  END IF;
  -- What was paid by hand left the company's own bank, not the gateway's balance.
  v_cash := CASE WHEN v_payout.gateway = 'manual' THEN 'platform_bank' ELSE 'gateway_available' END;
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
    IF v_payout.status = 'failed' AND v_payout.gateway IS DISTINCT FROM 'manual' THEN
      -- The money has left although this payout was over, and another may have been made for it. What
      -- to book, and whether the other can still be stopped, is a person's to say. Until then
      -- `paid_after_end_minor` keeps the amount out of what can be paid.
      SELECT pm.id INTO v_payment FROM public.payments pm
      WHERE pm.request_id = v_payout.request_id AND pm.kind = 'job'
      ORDER BY pm.status = 'held' DESC, pm.created_at DESC LIMIT 1;
      PERFORM private.open_payment_exception(v_payment, coalesce(p_gateway, v_payout.gateway, 'internal'),
        'payout:' || p_payout_id::text, 'payout_paid_after_end', v_payout.amount_minor, v_payout.currency,
        jsonb_strip_nulls(jsonb_build_object('reason', 'paid_after_it_ended', 'payout_id', p_payout_id,
          'request_id', v_payout.request_id, 'withdrawal_id', v_payout.withdrawal_id,
          'gateway_reference', p_gateway_reference, 'fee_minor', v_fee,
          'why', 'The gateway says that it paid this payout after it had ended here. '
                 'The provider may have been paid twice.')));
      RETURN 'failed'::public.payout_status;
    END IF;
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
      jsonb_build_object('owner_kind', 'platform', 'account_type', v_cash,
                         'amount_minor', -v_payout.amount_minor));
    IF v_fee > 0 THEN
      v_entries := v_entries || jsonb_build_array(
        jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                           'amount_minor', v_fee),
        jsonb_build_object('owner_kind', 'platform', 'account_type', v_cash,
                           'amount_minor', -v_fee));
    END IF;
    PERFORM ledger.post('payout_paid', v_payout.currency, 'payout:' || p_payout_id::text,
      v_entries, v_payout.request_id, NULL);

    IF v_payout.withdrawal_id IS NOT NULL THEN
      UPDATE public.withdrawals w SET status = 'paid', paid_at = now()
      WHERE w.id = v_payout.withdrawal_id;
    END IF;
    -- Only a job still waiting for its payout. Money that has left is written down whatever
    -- happened to the job meanwhile.
    SELECT r.status INTO v_job FROM public.requests r WHERE r.id = v_payout.request_id FOR UPDATE;
    IF v_job = 'settlement_pending' THEN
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
    IF v_payout.gateway IS DISTINCT FROM 'manual' AND private.hold_payout(p_payout_id, p_reason_key,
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
      jsonb_build_object('owner_kind', 'platform', 'account_type', v_cash,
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

-- Replaced whole. Otherwise the 20261218200000 definition. Called for each chargeback the books took,
-- with the job locked.
CREATE OR REPLACE FUNCTION private.record_chargeback_contest(
  p_payment_id uuid, p_fee_minor bigint, p_reason_key text)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_payment public.payments%ROWTYPE;
  v_payout  uuid;
BEGIN
  SELECT * INTO v_payment FROM public.payments p WHERE p.id = p_payment_id;
  PERFORM private.record_payment_exception(p_payment_id, coalesce(v_payment.gateway, 'internal'),
    coalesce(v_payment.gateway_reference, p_payment_id::text), 'chargeback_contest',
    v_payment.amount_minor, v_payment.currency,
    jsonb_build_object('request_id', v_payment.request_id, 'payment_kind', v_payment.kind,
                       'fee_minor', p_fee_minor, 'reason_key', p_reason_key,
                       'settled', EXISTS (SELECT 1 FROM ledger.transactions t
                                          WHERE t.request_id = v_payment.request_id
                                            AND t.kind = 'earnings_recognised')));
  -- What the job earned has just been taken back, so a payout of it that nobody has taken ends here.
  -- Left open, it would keep every other payout of that provider on hold. A tip is not the job's.
  IF v_payment.kind = 'job' THEN
    SELECT p.id INTO v_payout FROM public.payouts p
    WHERE p.request_id = v_payment.request_id AND p.gateway = 'manual' AND p.status = 'requested'
    FOR UPDATE;
    IF FOUND THEN
      PERFORM private.record_payout_result(v_payout, 'failed', 'manual', NULL, 0, 'charged_back');
    END IF;
  END IF;
END $$;

-- The gateway's door. A payout paid by hand is not the gateway's to answer for, or to open an
-- account for, or to ask about.
CREATE OR REPLACE FUNCTION public.gateway_record_payout_result(
  p_payout_id uuid, p_status public.payout_status, p_gateway text DEFAULT NULL,
  p_gateway_reference text DEFAULT NULL, p_fee_minor bigint DEFAULT 0,
  p_reason_key text DEFAULT NULL)
RETURNS public.payout_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF p_gateway = 'manual' OR EXISTS (SELECT 1 FROM public.payouts p
                                     WHERE p.id = p_payout_id AND p.gateway = 'manual') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'this payout is paid by hand';
  END IF;
  RETURN private.record_payout_result(p_payout_id, p_status, p_gateway, p_gateway_reference,
                                      p_fee_minor, p_reason_key);
END $$;

-- Replaced whole. Otherwise the 20261222120430 definition.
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
     OR v_payout.gateway = 'manual' OR private.payout_is_held(p_payout_id) THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'this payout is finished, held or paid by hand: there is nothing to send';
  END IF;
  RETURN QUERY SELECT t.* FROM private.payout_target(v_payout.payout_account_id,
                                                     'payout:' || v_payout.id::text) t;
END $$;

-- Replaced whole. Otherwise the 20261205120000 definition.
CREATE OR REPLACE FUNCTION public.gateway_record_transfer_id(p_payout_id uuid, p_transfer_id text)
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  UPDATE public.payouts p SET gateway_transfer_id = p_transfer_id
  WHERE p.id = p_payout_id AND p.gateway_transfer_id IS NULL
    AND p.gateway IS DISTINCT FROM 'manual'
  RETURNING true;
$$;

-- Replaced whole. Otherwise the 20261215120410 definition.
CREATE OR REPLACE FUNCTION public.gateway_reconcile_candidates(p_limit integer DEFAULT 50)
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
  (SELECT 'payment', p.id, p.gateway, p.gateway_reference, p.gateway_charge_id, r.country_code
   FROM public.payments p JOIN public.requests r ON r.id = p.request_id
   WHERE p.status = 'failed' AND p.gateway_reference IS NOT NULL
     AND p.gateway_charge_id IS NULL
     AND p.created_at > now() - interval '1 day'
     AND p.created_at < now() - interval '2 minutes'
     AND coalesce(p.last_reconciled_at, p.created_at)
           < now() - CASE WHEN p.created_at > now() - interval '2 hours'
                          THEN interval '15 minutes' ELSE interval '1 hour' END
     AND NOT EXISTS (SELECT 1 FROM public.refunds f WHERE f.payment_id = p.id)
   ORDER BY p.created_at
   LIMIT least(greatest(coalesce(p_limit, 50), 1), 200))
  UNION ALL
  (SELECT 'payout', o.id, o.gateway, o.gateway_reference, o.gateway_transfer_id, pa.country_code
   FROM public.payouts o JOIN public.payout_accounts pa ON pa.id = o.payout_account_id
   WHERE o.status IN ('submitted', 'pending') AND o.gateway <> 'manual'
     AND coalesce(o.last_reconciled_at, o.created_at)
           < now() - CASE WHEN o.created_at > now() - interval '30 minutes'
                          THEN interval '45 seconds' ELSE interval '5 minutes' END
   ORDER BY o.created_at
   LIMIT least(greatest(coalesce(p_limit, 50), 1), 200));
$$;

-- Replaced whole. Otherwise the 20261222120430 definition.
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
    -- Held for staff, or paid by hand: the money alarm counts each of those by itself.
    AND NOT private.payout_is_held(p.id)
    AND p.gateway IS DISTINCT FROM 'manual'
  ORDER BY 6;
$$;

-- Replaced whole. Otherwise the 20261219130000 definition.
CREATE OR REPLACE FUNCTION public.staff_check_stuck_payout(
  p_idempotency_key text, p_payout_id uuid, p_note text)
RETURNS timestamptz
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_note   text := nullif(btrim(coalesce(p_note, '')), '');
  v_payout public.payouts%ROWTYPE;
  v_check  bigint;
  v_at     timestamptz;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'staff_check_stuck_payout',
    jsonb_build_object('payout_id', p_payout_id));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'checked_at')::timestamptz;
  END IF;
  -- What the gateway said, and where: the next person to look needs it.
  IF v_note IS NULL OR length(v_note) > 500 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  -- Not locked: nothing here writes the payout, and the webhook and the worker must not wait on
  -- a note. One answer for a payout that does not exist and one outside the caller's countries,
  -- so an id cannot be probed.
  SELECT * INTO v_payout FROM public.payouts p WHERE p.id = p_payout_id;
  IF NOT FOUND OR NOT private.admin_may_read_user(
       v_payout.beneficiary_id, ARRAY['finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PAYOUT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  -- Nobody vouches for a payout of their own.
  IF v_uid = v_payout.beneficiary_id THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF v_payout.status NOT IN ('requested', 'submitted', 'pending') OR v_payout.gateway = 'manual' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'only a payout still waiting on the gateway can be checked';
  END IF;

  INSERT INTO private.stuck_payout_checks (payout_id, checked_by, note)
  VALUES (p_payout_id, v_uid, v_note)
  RETURNING id, created_at INTO v_check, v_at;
  -- The note stays in the table. The audit log cannot be edited, and a note may name somebody.
  PERFORM private.audit_write('stuck_payout.checked', 'payouts', p_payout_id::text, NULL,
    jsonb_build_object('status', v_payout.status, 'check_id', v_check));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('checked_at', v_at));
  RETURN v_at;
END $$;

-- Hours can pass before a person pays, and meanwhile the owner of the account may take it away, for
-- example because the number was wrong. One nobody has taken yet is then not sent there: it ends as a
-- withdrawal to a removed account does, and the job is paid to the account they have next.
-- Replaced whole. Otherwise the 20261205120000 definition.
CREATE OR REPLACE FUNCTION public.archive_payout_account(p_payout_account_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_payout uuid;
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
  FOR v_payout IN
    SELECT p.id FROM public.payouts p
    WHERE p.payout_account_id = p_payout_account_id AND p.gateway = 'manual'
      AND p.status = 'requested'
    ORDER BY p.id FOR UPDATE
  LOOP
    PERFORM private.record_payout_result(v_payout, 'failed', 'manual', NULL, 0,
                                         'gateway_account_invalid');
  END LOOP;
  PERFORM private.audit_write('payout_account.archived', 'payout_accounts',
    p_payout_account_id::text, NULL, NULL, NULL);
  RETURN true;
END $$;

-- Whether the payments worker has anything to do, asked every minute. The 20261208120400 schedule's
-- own words, without the payouts a person is paying: those can stay `submitted` for hours.
CREATE FUNCTION private.payments_worker_due()
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM private.outbox o
                 WHERE o.aggregate IN ('payment', 'payout') AND o.dispatched_at IS NULL
                   AND o.attempts < 8
                   AND (o.claimed_at IS NULL OR o.claimed_at < now() - interval '5 minutes'))
      OR EXISTS (SELECT 1 FROM public.payouts o
                 WHERE o.status IN ('submitted', 'pending') AND o.gateway IS DISTINCT FROM 'manual'
                   AND o.created_at > now() - interval '30 minutes')
      OR (extract(minute FROM now())::integer % 5 = 0
          AND (EXISTS (SELECT 1 FROM public.payments p
                       WHERE p.status = 'pending' AND p.gateway_reference IS NOT NULL)
               OR EXISTS (SELECT 1 FROM public.payouts o
                          WHERE o.status IN ('submitted', 'pending')
                            AND o.gateway IS DISTINCT FROM 'manual')));
$$;
REVOKE ALL ON FUNCTION private.payments_worker_due() FROM PUBLIC, anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('payments-dispatch', '* * * * *',
      $cron$SELECT private.invoke_edge_worker('payments-worker') WHERE private.payments_worker_due()$cron$);
  END IF;
END $$;
