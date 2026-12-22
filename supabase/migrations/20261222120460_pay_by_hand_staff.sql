-- D17 (ADR-0066): the staff console's side of paying a provider by hand. One person takes a payout,
-- which gives them the account number and keeps everybody else off it, pays it from the company's
-- bank, and records how that ended. Finance officers and super admins, each for the people of their
-- own countries, and never their own payout.

-- Who took a payout, how it ended and what they wrote. Private, because `payouts` is readable whole
-- by the person paid.
CREATE TABLE private.manual_payout_steps (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  payout_id  uuid NOT NULL REFERENCES public.payouts (id) ON DELETE RESTRICT,
  step       text NOT NULL CHECK (step IN ('taken', 'paid', 'not_sent', 'refused', 'returned')),
  by_user    uuid NOT NULL REFERENCES auth.users (id) ON DELETE RESTRICT,
  note       text CHECK (note IS NULL OR length(note) BETWEEN 1 AND 500),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX manual_payout_steps_payout ON private.manual_payout_steps (payout_id, id DESC);
REVOKE ALL ON private.manual_payout_steps FROM PUBLIC, anon, authenticated;

-- What to write in the bank's description, so that a line on the statement leads back to its payout.
CREATE FUNCTION private.manual_payout_narration(p_payout_id uuid)
RETURNS text
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$ SELECT 'SUSKII ' || upper(left(replace(p_payout_id::text, '-', ''), 12)); $$;

CREATE FUNCTION private.staff_name(p_user uuid)
RETURNS text
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce(nullif(btrim(p.display_name), ''), u.email::text)
  FROM auth.users u LEFT JOIN public.profiles p ON p.user_id = u.id
  WHERE u.id = p_user;
$$;

-- Why an open payout may not be paid now, or NULL. Hours can pass between making it and paying it,
-- so it is asked again each time: the job is still waiting for its payout, no chargeback on it is
-- under review, and the balance still covers it. This payout is already taken off that balance, so
-- below zero means something was taken from it, or set aside, since.
CREATE FUNCTION private.manual_payout_block(p_payout_id uuid)
RETURNS text
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT CASE
    WHEN p.request_id IS NOT NULL
         AND (r.status IS DISTINCT FROM 'settlement_pending'
              OR private.chargeback_review_open(p.request_id)) THEN 'chargeback_review'
    WHEN private.available_minor(p.beneficiary_id, p.source_account::ledger.account_type,
                                 p.currency) < 0 THEN 'balance_short' END
  FROM public.payouts p LEFT JOIN public.requests r ON r.id = p.request_id
  WHERE p.id = p_payout_id AND p.status IN ('requested', 'submitted');
$$;

-- The payout, locked, for a member of staff who may act on it. The job first, then the payout, then
-- the balance: the order the payout run and a chargeback take, so what is read afterwards holds. The
-- account comes before the payout, as in `archive_payout_account`: that ends each payout nobody has
-- taken, and must not miss one that is given back at the same moment.
CREATE FUNCTION private.lock_manual_payout(p_payout_id uuid, p_by uuid)
RETURNS public.payouts
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_payout public.payouts%ROWTYPE;
BEGIN
  SELECT * INTO v_payout FROM public.payouts p WHERE p.id = p_payout_id AND p.gateway = 'manual';
  -- One answer for a payout that does not exist, one a gateway pays, and one outside the caller's
  -- countries.
  IF NOT FOUND OR NOT private.admin_may_read_user(
       v_payout.beneficiary_id, ARRAY['finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PAYOUT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF p_by = v_payout.beneficiary_id THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'nobody pays their own payout';
  END IF;
  PERFORM 1 FROM public.jobs j WHERE j.request_id = v_payout.request_id FOR UPDATE;
  PERFORM 1 FROM public.payout_accounts pa WHERE pa.id = v_payout.payout_account_id FOR SHARE;
  SELECT * INTO v_payout FROM public.payouts p WHERE p.id = p_payout_id FOR UPDATE;
  PERFORM pg_advisory_xact_lock(hashtextextended(
    'available:' || v_payout.beneficiary_id::text || ':' || v_payout.currency, 0));
  RETURN v_payout;
END $$;

REVOKE ALL ON FUNCTION
  private.manual_payout_narration(uuid), private.staff_name(uuid),
  private.manual_payout_block(uuid), private.lock_manual_payout(uuid, uuid)
  FROM PUBLIC, anon, authenticated;

-- The open ones, oldest first, or the finished ones, newest first.
CREATE FUNCTION public.staff_manual_payouts(p_limit integer DEFAULT 100, p_done boolean DEFAULT false)
RETURNS TABLE (payout_id uuid, created_at timestamptz, kind text, request_id uuid,
               amount_minor bigint, currency char(3), country_code char(2), beneficiary_id uuid,
               provider_name text, holder_name text, rail text, institution_name text,
               account_masked text, name_check text, status text, taken_by uuid,
               taken_by_name text, taken_at timestamptz, blocked_reason text, narration text,
               bank_reference text, fee_minor bigint, finished_at timestamptz,
               finished_by_name text, note text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid  uuid := private.require_user();
  v_done boolean := coalesce(p_done, false);
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT p.id, p.created_at, CASE WHEN p.withdrawal_id IS NULL THEN 'job' ELSE 'withdrawal' END,
         p.request_id, p.amount_minor, p.currency, pa.country_code, p.beneficiary_id,
         pr.display_name, pa.holder_name, pa.rail::text, pa.institution_name, pa.account_masked,
         pa.name_check, p.status::text, t.by_user, private.staff_name(t.by_user), t.created_at,
         CASE WHEN v_done THEN NULL
              WHEN p.beneficiary_id = v_uid THEN 'own_payout'
              ELSE private.manual_payout_block(p.id) END,
         private.manual_payout_narration(p.id), p.gateway_reference,
         -- The bank's charge is known only once somebody has paid.
         CASE WHEN p.status IN ('succeeded', 'reversed') THEN p.fee_minor END,
         CASE WHEN v_done THEN coalesce(l.created_at, p.settled_at) END,
         CASE WHEN v_done THEN private.staff_name(l.by_user) END,
         l.note
  FROM public.payouts p
  JOIN public.payout_accounts pa ON pa.id = p.payout_account_id
  LEFT JOIN public.profiles pr ON pr.user_id = p.beneficiary_id
  LEFT JOIN LATERAL (SELECT s.by_user, s.note, s.created_at FROM private.manual_payout_steps s
                     WHERE s.payout_id = p.id ORDER BY s.id DESC LIMIT 1) l ON true
  -- Given back, a payout belongs to nobody again.
  LEFT JOIN LATERAL (SELECT s.by_user, s.created_at FROM private.manual_payout_steps s
                     WHERE s.payout_id = p.id AND s.step = 'taken'
                     ORDER BY s.id DESC LIMIT 1) t ON p.status <> 'requested'
  WHERE p.gateway = 'manual'
    AND (p.status IN ('requested', 'submitted')) <> v_done
    AND private.admin_may_read_user(p.beneficiary_id,
          ARRAY['finance_officer']::public.admin_role[])
  ORDER BY CASE WHEN NOT v_done THEN p.created_at END,
           CASE WHEN v_done THEN coalesce(l.created_at, p.settled_at) END DESC, p.id
  LIMIT least(greatest(coalesce(p_limit, 100), 1), 200);
END $$;

-- Per currency of the caller's countries, where paying by hand is on or ever was used.
CREATE FUNCTION public.staff_manual_payout_totals()
RETURNS TABLE (currency char(3), by_hand_on boolean, waiting_count integer, waiting_minor bigint,
               paid_count integer, paid_minor bigint, fee_minor bigint, advanced_minor bigint)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  WITH places AS (
    SELECT c.currency_code AS cur, bool_or(private.payouts_by_hand(c.code)) AS is_on
    FROM public.countries c
    WHERE c.status <> 'disabled'
      AND (private.has_admin_role(ARRAY['super_admin']::public.admin_role[])
           OR private.admin_scope_allows(c.code))
    GROUP BY c.currency_code),
  made AS (
    SELECT p.currency AS cur,
           count(*) FILTER (WHERE p.status IN ('requested', 'submitted')) AS open_n,
           sum(p.amount_minor) FILTER (WHERE p.status IN ('requested', 'submitted')) AS open_sum,
           count(*) FILTER (WHERE p.status = 'succeeded') AS paid_n,
           sum(p.amount_minor) FILTER (WHERE p.status = 'succeeded') AS paid_sum,
           sum(p.fee_minor) FILTER (WHERE p.status IN ('succeeded', 'reversed')) AS fees
    FROM public.payouts p
    WHERE p.gateway = 'manual'
      AND private.admin_may_read_user(p.beneficiary_id,
            ARRAY['finance_officer']::public.admin_role[])
    GROUP BY p.currency)
  SELECT coalesce(places.cur, made.cur), coalesce(places.is_on, false),
         coalesce(made.open_n, 0)::integer, coalesce(made.open_sum, 0)::bigint,
         coalesce(made.paid_n, 0)::integer, coalesce(made.paid_sum, 0)::bigint,
         coalesce(made.fees, 0)::bigint,
         -- From the books: what left the company's bank, less what it has taken back since.
         greatest(coalesce((SELECT -b.balance_minor FROM ledger.balances b
                            JOIN ledger.accounts a ON a.id = b.account_id
                            WHERE a.owner_kind = 'platform' AND a.account_type = 'platform_bank'
                              AND a.currency = coalesce(places.cur, made.cur)), 0), 0)
  FROM places FULL JOIN made ON made.cur = places.cur
  WHERE places.is_on OR made.cur IS NOT NULL
  ORDER BY 1;
END $$;

-- One person at a time. The same person may take it again, after a reload, and gets the same answer;
-- everything is checked again first, and every time the number leaves there is an audit row for it.
CREATE FUNCTION public.staff_take_manual_payout(p_idempotency_key text, p_payout_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_payout  public.payouts%ROWTYPE;
  v_account public.payout_accounts%ROWTYPE;
  v_taker   uuid;
  v_taken   timestamptz;
  v_block   text;
  v_number  text;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'staff_take_manual_payout',
    jsonb_build_object('payout_id', p_payout_id));

  v_payout := private.lock_manual_payout(p_payout_id, v_uid);
  IF v_payout.status = 'submitted' THEN
    SELECT s.by_user, s.created_at INTO v_taker, v_taken FROM private.manual_payout_steps s
    WHERE s.payout_id = p_payout_id AND s.step = 'taken' ORDER BY s.id DESC LIMIT 1;
    IF v_taker IS DISTINCT FROM v_uid THEN
      RAISE EXCEPTION 'ERR_PAYOUT_TAKEN' USING ERRCODE = 'P0001';
    END IF;
  -- An old request sent again does not take a payout that was given back since.
  ELSIF v_payout.status <> 'requested' OR v_claim IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  v_block := private.manual_payout_block(p_payout_id);
  IF v_block IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_PAYOUT_BLOCKED' USING ERRCODE = 'P0001', DETAIL = v_block;
  END IF;
  SELECT * INTO v_account FROM public.payout_accounts pa WHERE pa.id = v_payout.payout_account_id;
  IF v_account.archived_at IS NOT NULL OR v_account.verified_at IS NULL THEN
    RAISE EXCEPTION 'ERR_PAYOUT_ACCOUNT_NOT_FOUND' USING ERRCODE = 'P0001',
      DETAIL = 'its owner has removed this account';
  END IF;

  IF v_payout.status = 'requested' THEN
    PERFORM private.record_payout_result(p_payout_id, 'submitted', 'manual');
    INSERT INTO private.manual_payout_steps (payout_id, step, by_user)
    VALUES (p_payout_id, 'taken', v_uid) RETURNING created_at INTO v_taken;
    PERFORM private.audit_write('payout.taken_by_hand', 'payouts', p_payout_id::text,
      jsonb_build_object('status', 'requested'), jsonb_build_object('status', 'submitted'));
  END IF;
  -- Writes its audit row before it gives the number.
  SELECT t.account_number INTO v_number
  FROM private.payout_target(v_payout.payout_account_id, 'by_hand:' || p_payout_id::text) t;
  IF v_number IS NULL THEN
    RAISE EXCEPTION 'ERR_PAYOUT_ACCOUNT_NOT_FOUND' USING ERRCODE = 'P0001',
      DETAIL = 'the account number cannot be opened';
  END IF;

  -- The record of the request keeps the payout's id, never the number.
  IF v_claim IS NULL THEN
    PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
      jsonb_build_object('payout_id', p_payout_id));
  END IF;
  RETURN jsonb_build_object('payout_id', p_payout_id, 'account_number', v_number,
    'holder_name', v_account.holder_name, 'institution_name', v_account.institution_name,
    'rail', v_account.rail, 'amount_minor', v_payout.amount_minor, 'currency', v_payout.currency,
    'narration', private.manual_payout_narration(p_payout_id), 'taken_at', v_taken);
END $$;

-- How it ended, from the person who took it or a super admin:
--   paid      the bank sent it. Its reference is what makes the payout provable, and cannot be used
--             for a second one.
--   not_sent  nothing was sent; anybody may take it again, unless its owner has removed the account or
--             the job was charged back.
--   refused   the bank does not know the account, or shows somebody else's name: the payout fails as
--             the provider's to fix, and the job waits for another account.
--   returned  the bank sent the money back after it was paid; it is the provider's balance again.
CREATE FUNCTION public.staff_record_manual_payout(
  p_idempotency_key text, p_payout_id uuid, p_outcome text, p_bank_reference text DEFAULT NULL,
  p_fee_minor bigint DEFAULT NULL, p_note text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid        uuid := private.require_user();
  v_claim      jsonb;
  v_reference  text := upper(btrim(regexp_replace(coalesce(p_bank_reference, ''), '\s+', ' ', 'g')));
  v_note       text := nullif(btrim(coalesce(p_note, '')), '');
  v_fee        bigint := coalesce(p_fee_minor, 0);
  v_payout     public.payouts%ROWTYPE;
  v_payment    public.payments%ROWTYPE;
  v_taker      uuid;
  v_block      text;
  v_constraint text;
  v_ended      text;
  v_status     public.payout_status;
  v_answer     jsonb;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'staff_record_manual_payout',
    jsonb_build_object('payout_id', p_payout_id, 'outcome', p_outcome, 'reference', v_reference,
                       'fee_minor', v_fee));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;
  IF p_payout_id IS NULL OR length(v_note) > 500
     OR coalesce(p_outcome NOT IN ('paid', 'not_sent', 'refused', 'returned'), true)
     OR (p_outcome = 'paid' AND (length(v_reference) NOT BETWEEN 4 AND 100 OR v_fee < 0))
     OR (p_outcome <> 'paid' AND coalesce(length(v_note), 0) < 3) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  v_payout := private.lock_manual_payout(p_payout_id, v_uid);
  IF v_payout.status <> (CASE p_outcome WHEN 'returned' THEN 'succeeded' ELSE 'submitted' END)::public.payout_status THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  SELECT s.by_user INTO v_taker FROM private.manual_payout_steps s
  WHERE s.payout_id = p_payout_id AND s.step = 'taken' ORDER BY s.id DESC LIMIT 1;
  IF v_taker IS DISTINCT FROM v_uid
     AND NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'the person who took it records how it ended, or a super admin';
  END IF;

  IF p_outcome = 'paid' THEN
    v_block := private.manual_payout_block(p_payout_id);
    BEGIN
      v_status := private.record_payout_result(p_payout_id, 'succeeded', 'manual', v_reference, v_fee);
    EXCEPTION WHEN unique_violation THEN
      GET STACKED DIAGNOSTICS v_constraint = CONSTRAINT_NAME;
      IF v_constraint <> 'payouts_gateway_reference' THEN
        RAISE;
      END IF;
      RAISE EXCEPTION 'ERR_BANK_REFERENCE_USED' USING ERRCODE = 'P0001';
    END;
    IF v_block IS NOT NULL THEN
      -- The money has left, so it is written down all the same. But a chargeback reached the job, or
      -- the balance, after the payout was taken, and finance has to know that it was paid anyway.
      SELECT * INTO v_payment FROM public.payments pm
      WHERE pm.request_id = v_payout.request_id AND pm.kind = 'job'
      ORDER BY pm.status = 'held' DESC, pm.created_at DESC LIMIT 1;
      PERFORM private.open_payment_exception(v_payment.id, 'manual', 'payout:' || p_payout_id::text,
        'chargeback_needs_review', v_payout.amount_minor, v_payout.currency,
        jsonb_strip_nulls(jsonb_build_object('reason_key', 'ERR_CHARGEBACK_NEEDS_REVIEW',
          'payout_id', p_payout_id, 'request_id', v_payout.request_id,
          'withdrawal_id', v_payout.withdrawal_id,
          'why', CASE v_block
            WHEN 'chargeback_review' THEN 'The provider was paid by hand for this job after the '
              'chargeback arrived. If the chargeback is lost, take the amount back from their balance.'
            ELSE 'The provider was paid by hand, and by then their balance no longer covered it. '
              'What is missing comes out of what they earn next.' END)));
    END IF;
  ELSIF p_outcome = 'not_sent' THEN
    -- What would have ended it while nobody had it ends it now: the chargeback of its job, or an
    -- account that was removed. A payout made after the chargeback is of what the provider earned
    -- otherwise.
    v_ended := CASE
      WHEN EXISTS (SELECT 1 FROM public.payments pm
                   JOIN ledger.transactions t ON t.kind = 'chargeback'
                                             AND t.idempotency_key = 'chargeback:' || pm.id::text
                   WHERE pm.request_id = v_payout.request_id AND pm.kind = 'job'
                     AND t.created_at >= v_payout.created_at) THEN 'charged_back'
      WHEN EXISTS (SELECT 1 FROM public.payout_accounts pa
                   WHERE pa.id = v_payout.payout_account_id
                     AND (pa.archived_at IS NOT NULL OR pa.verified_at IS NULL))
        THEN 'gateway_account_invalid' END;
    IF v_ended IS NULL THEN
      UPDATE public.payouts p SET status = 'requested' WHERE p.id = p_payout_id;
      v_status := 'requested';
    ELSE
      v_status := private.record_payout_result(p_payout_id, 'failed', 'manual', NULL, 0, v_ended);
    END IF;
  ELSIF p_outcome = 'refused' THEN
    v_status := private.record_payout_result(p_payout_id, 'failed', 'manual', NULL, 0,
                                             'gateway_account_invalid');
  ELSE
    v_status := private.record_payout_result(p_payout_id, 'reversed', 'manual', NULL, 0,
                                             'returned_by_bank');
  END IF;

  INSERT INTO private.manual_payout_steps (payout_id, step, by_user, note)
  VALUES (p_payout_id, p_outcome, v_uid, v_note);
  -- The note stays in its table: it may name somebody, and the audit log cannot be edited.
  PERFORM private.audit_write('payout.recorded_by_hand', 'payouts', p_payout_id::text,
    jsonb_build_object('status', v_payout.status),
    jsonb_strip_nulls(jsonb_build_object('status', v_status, 'outcome', p_outcome,
      'bank_reference', CASE WHEN p_outcome = 'paid' THEN v_reference END,
      'fee_minor', CASE WHEN p_outcome = 'paid' THEN v_fee END)));
  v_answer := jsonb_build_object('payout_id', p_payout_id, 'status', v_status);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_answer);
  RETURN v_answer;
END $$;

REVOKE ALL ON FUNCTION
  public.staff_manual_payouts(integer, boolean),
  public.staff_manual_payout_totals(),
  public.staff_take_manual_payout(text, uuid),
  public.staff_record_manual_payout(text, uuid, text, text, bigint, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
  public.staff_manual_payouts(integer, boolean),
  public.staff_manual_payout_totals(),
  public.staff_take_manual_payout(text, uuid),
  public.staff_record_manual_payout(text, uuid, text, text, bigint, text)
  TO authenticated;
