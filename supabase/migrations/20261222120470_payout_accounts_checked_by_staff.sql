-- D17 (ADR-0066): a payout account nobody has checked is an account nobody is paid to. Where payouts
-- are made by hand and the gateway will not answer for an account either, a member of staff types the
-- number into the bank's app, reads the name it shows and says whether it is the same person.
-- Same people and rules as paying: finance officers and super admins, their own countries, a fresh
-- code, an audit row before a number leaves, and never one's own account.

ALTER TABLE public.payout_accounts DROP CONSTRAINT payout_accounts_name_check_check;
ALTER TABLE public.payout_accounts ADD CONSTRAINT payout_accounts_name_check_check
  CHECK (name_check IS NULL OR name_check IN ('matched', 'not_available', 'failed', 'staff'));

-- What staff saw. Private: the name in the bank's app may be a stranger's.
CREATE TABLE private.payout_account_checks (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  account_id  uuid NOT NULL REFERENCES public.payout_accounts (id) ON DELETE RESTRICT,
  checked_by  uuid NOT NULL REFERENCES auth.users (id) ON DELETE RESTRICT,
  matches     boolean NOT NULL,
  -- The name the person gave us, as it was when somebody compared it.
  holder_name text NOT NULL,
  name_seen   text NOT NULL CHECK (length(name_seen) BETWEEN 2 AND 120),
  note        text CHECK (note IS NULL OR length(note) BETWEEN 1 AND 500),
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX payout_account_checks_account ON private.payout_account_checks (account_id, id DESC);
REVOKE ALL ON private.payout_account_checks FROM PUBLIC, anon, authenticated;

-- Replaced whole. Otherwise the 20261205120000 definition.
CREATE OR REPLACE FUNCTION private.record_payout_account_check(
  p_payout_account_id uuid, p_verified boolean, p_holder_name text, p_name_check text)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  UPDATE public.payout_accounts pa
  SET name_check = CASE WHEN p_name_check IN ('matched', 'not_available', 'failed', 'staff')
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

-- An account a member of staff may open or answer for: still in use, not checked yet, in a country
-- where payouts are made by hand, of a person of the caller's countries, and not the caller's own.
CREATE FUNCTION private.lock_unchecked_account(p_account_id uuid, p_by uuid)
RETURNS public.payout_accounts
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_account public.payout_accounts%ROWTYPE;
BEGIN
  SELECT * INTO v_account FROM public.payout_accounts pa
  WHERE pa.id = p_account_id AND pa.archived_at IS NULL FOR UPDATE;
  IF NOT FOUND OR NOT private.admin_may_read_user(
       v_account.user_id, ARRAY['finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PAYOUT_ACCOUNT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF p_by = v_account.user_id THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'nobody checks their own account';
  END IF;
  IF v_account.verified_at IS NOT NULL OR NOT private.payouts_by_hand(v_account.country_code) THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'only an unchecked account, where payouts are made by hand';
  END IF;
  RETURN v_account;
END $$;
REVOKE ALL ON FUNCTION private.lock_unchecked_account(uuid, uuid) FROM PUBLIC, anon, authenticated;

-- The money alarm asks for these every few minutes, so it may not read every account there is.
CREATE INDEX payout_accounts_unchecked ON public.payout_accounts (created_at)
  WHERE archived_at IS NULL AND verified_at IS NULL;

-- The accounts staff have to check. The gateway gets ten minutes to answer by itself. One that staff
-- found in another name is the person's to put right, so it is not here again until they add it again.
CREATE FUNCTION private.accounts_to_check()
RETURNS TABLE (account_id uuid, person_id uuid, currency char(3), created_at timestamptz)
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT pa.id, pa.user_id, c.currency_code, pa.created_at
  FROM public.payout_accounts pa
  JOIN public.countries c ON c.code = pa.country_code
  WHERE pa.archived_at IS NULL AND pa.verified_at IS NULL
    AND pa.created_at < now() - interval '10 minutes'
    AND private.payouts_by_hand(pa.country_code)
    AND NOT (pa.name_check IS NOT DISTINCT FROM 'failed'
             AND EXISTS (SELECT 1 FROM private.payout_account_checks k
                         WHERE k.account_id = pa.id AND NOT k.matches
                           AND k.holder_name = pa.holder_name));
$$;

-- The finished jobs that wait for one of those checks. No payout can be made for them before it, so
-- nothing else counts them. Their provider has no checked account, or the bank refused the one they have.
-- A job is here once, however many accounts wait, with what the provider's balance holds for it.
CREATE FUNCTION private.jobs_waiting_for_account_check()
RETURNS TABLE (request_id uuid, provider_id uuid, currency char(3), amount_minor bigint,
               waiting_since timestamptz)
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT w.request_id, w.provider_id, w.currency, least(w.share, w.left_over)::bigint, w.waiting_since
  FROM (
    SELECT j.request_id, j.provider_id, j.currency, s.share,
           -- What the jobs before it leave, in the order the hourly run pays them.
           private.available_minor(j.provider_id, 'provider_earnings', j.currency)
             - coalesce(sum(s.share) OVER (
                 PARTITION BY j.provider_id, j.currency ORDER BY j.confirmed_at, j.request_id
                 ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0) AS left_over,
           greatest(e.created_at, a.added_at) AS waiting_since
    FROM (SELECT u.person_id, u.currency, min(u.created_at) AS added_at
          FROM private.accounts_to_check() u GROUP BY u.person_id, u.currency) a
    JOIN public.jobs j ON j.provider_id = a.person_id AND j.currency = a.currency
    JOIN public.requests r ON r.id = j.request_id AND r.status = 'settlement_pending'
    CROSS JOIN LATERAL (SELECT j.net_minor - coalesce(j.actual_gateway_fee_minor, 0) AS share) s
    -- Its last change of status, which is when its earnings were released.
    LEFT JOIN LATERAL (SELECT je.created_at FROM public.job_events je
                       WHERE je.request_id = j.request_id AND je.to_status IS DISTINCT FROM je.from_status
                       ORDER BY je.id DESC LIMIT 1) e ON true
    WHERE NOT EXISTS (SELECT 1 FROM public.payouts o
                      WHERE o.beneficiary_id = j.provider_id AND o.request_id = j.request_id
                        AND o.status IN ('requested', 'submitted', 'pending', 'succeeded'))
      AND NOT private.chargeback_review_open(j.request_id)
      AND (private.payout_waits_for_account(j.request_id, j.provider_id, j.currency)
           OR NOT EXISTS (SELECT 1 FROM public.payout_accounts pa
                          JOIN public.countries c ON c.code = pa.country_code
                          WHERE pa.user_id = j.provider_id AND pa.verified_at IS NOT NULL
                            AND c.currency_code = j.currency))) w
  WHERE least(w.share, w.left_over) > 0;
$$;
REVOKE ALL ON FUNCTION private.accounts_to_check(), private.jobs_waiting_for_account_check()
  FROM PUBLIC, anon, authenticated;

-- Oldest first. `waiting_minor` is what waits for the person: checking one of their accounts releases it,
-- so it is the same on each of them.
CREATE FUNCTION public.staff_unchecked_payout_accounts(p_limit integer DEFAULT 100)
RETURNS TABLE (account_id uuid, created_at timestamptz, country_code char(2), person_id uuid,
               person_name text, holder_name text, rail text, institution_name text,
               account_masked text, name_check text, currency char(3), waiting_minor bigint)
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
  SELECT pa.id, pa.created_at, pa.country_code, pa.user_id, pr.display_name, pa.holder_name,
         pa.rail::text, pa.institution_name, pa.account_masked, pa.name_check, a.currency,
         coalesce(w.waiting, 0)
  FROM private.accounts_to_check() a
  JOIN public.payout_accounts pa ON pa.id = a.account_id
  LEFT JOIN public.profiles pr ON pr.user_id = pa.user_id
  LEFT JOIN (SELECT j.provider_id, j.currency, sum(j.amount_minor)::bigint AS waiting
             FROM private.jobs_waiting_for_account_check() j
             GROUP BY j.provider_id, j.currency) w
    ON w.provider_id = a.person_id AND w.currency = a.currency
  WHERE private.admin_may_read_user(pa.user_id, ARRAY['finance_officer']::public.admin_role[])
  ORDER BY pa.created_at, pa.id
  LIMIT least(greatest(coalesce(p_limit, 100), 1), 200);
END $$;

-- The number, to type into the bank's app. Asked for again it is opened, and audited, again.
CREATE FUNCTION public.staff_open_payout_account(p_idempotency_key text, p_account_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_account public.payout_accounts%ROWTYPE;
  v_number  text;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'staff_open_payout_account',
    jsonb_build_object('account_id', p_account_id));
  v_account := private.lock_unchecked_account(p_account_id, v_uid);
  -- Writes its audit row before it gives the number.
  SELECT t.account_number INTO v_number
  FROM private.payout_target(p_account_id, 'staff_name_check') t;
  IF v_number IS NULL THEN
    RAISE EXCEPTION 'ERR_PAYOUT_ACCOUNT_NOT_FOUND' USING ERRCODE = 'P0001',
      DETAIL = 'the account number cannot be opened';
  END IF;
  -- The record of the request keeps the account's id, never the number.
  IF v_claim IS NULL THEN
    PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
      jsonb_build_object('account_id', p_account_id));
  END IF;
  RETURN jsonb_build_object('account_id', p_account_id, 'account_number', v_number,
    'holder_name', v_account.holder_name, 'institution_name', v_account.institution_name,
    'rail', v_account.rail);
END $$;

-- The answer. The same person: the account can be paid. Another name: what the gateway's own
-- mismatch does, and the person is told to change the account.
CREATE FUNCTION public.staff_confirm_payout_account(
  p_idempotency_key text, p_account_id uuid, p_matches boolean, p_name_seen text,
  p_note text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_seen    text := btrim(coalesce(p_name_seen, ''));
  v_note    text := nullif(btrim(coalesce(p_note, '')), '');
  v_account public.payout_accounts%ROWTYPE;
  v_answer  jsonb;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'staff_confirm_payout_account',
    jsonb_build_object('account_id', p_account_id, 'matches', p_matches));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;
  IF p_account_id IS NULL OR p_matches IS NULL OR length(v_seen) NOT BETWEEN 2 AND 120
     OR length(v_note) > 500 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  v_account := private.lock_unchecked_account(p_account_id, v_uid);
  INSERT INTO private.payout_account_checks (account_id, checked_by, matches, holder_name,
                                             name_seen, note)
  VALUES (p_account_id, v_uid, p_matches, v_account.holder_name, v_seen, v_note);
  PERFORM private.record_payout_account_check(p_account_id, p_matches, NULL,
    CASE WHEN p_matches THEN 'staff' ELSE 'failed' END);
  -- Whatever the gateway was still to say about it: a person has answered, and a late answer must not
  -- undo theirs.
  UPDATE private.outbox o SET dispatched_at = now(), claimed_at = NULL
  WHERE o.aggregate = 'payout' AND o.aggregate_id = p_account_id::text
    AND o.event_type = 'payout_account.registered' AND o.dispatched_at IS NULL;
  -- Neither name goes into the audit log, which cannot be edited.
  PERFORM private.audit_write('payout_account.checked_by_staff', 'payout_accounts',
    p_account_id::text, NULL, jsonb_build_object('matches', p_matches));

  SELECT jsonb_build_object('account_id', pa.id, 'name_check', pa.name_check,
                            'verified_at', pa.verified_at) INTO v_answer
  FROM public.payout_accounts pa WHERE pa.id = p_account_id;
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_answer);
  RETURN v_answer;
END $$;

REVOKE ALL ON FUNCTION
  public.staff_unchecked_payout_accounts(integer),
  public.staff_open_payout_account(text, uuid),
  public.staff_confirm_payout_account(text, uuid, boolean, text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
  public.staff_unchecked_payout_accounts(integer),
  public.staff_open_payout_account(text, uuid),
  public.staff_confirm_payout_account(text, uuid, boolean, text, text)
  TO authenticated;

-- Replaced whole. Otherwise the 20261222120430 definition.
CREATE OR REPLACE FUNCTION public.gateway_fail_outbox(
  p_id bigint, p_reason_key text, p_retry boolean DEFAULT true)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_event private.outbox%ROWTYPE;
  v_closed boolean := false;
BEGIN
  SELECT * INTO v_event FROM private.outbox o
  WHERE o.id = p_id AND o.dispatched_at IS NULL;
  IF v_event.event_type = 'payout.requested' THEN
    v_closed := private.hold_payout(v_event.aggregate_id::uuid, p_reason_key,
      CASE WHEN v_event.attempts > 1 THEN 'An earlier try had no clear answer. Look for this '
        'payout on Flutterwave before you release it.' END);
  ELSIF v_event.event_type = 'payout_account.registered' THEN
    -- The gateway will not check accounts for us. Where payouts are made by hand the account is on
    -- the staff's own list, so asking again, and then a stuck event, would say nothing new.
    v_closed := private.payout_refusal_holds(p_reason_key)
      AND EXISTS (SELECT 1 FROM public.payout_accounts pa
                  WHERE pa.id = v_event.aggregate_id::uuid
                    AND private.payouts_by_hand(pa.country_code));
  END IF;
  RETURN private.fail_outbox(p_id, p_reason_key, p_retry AND NOT v_closed);
END $$;
