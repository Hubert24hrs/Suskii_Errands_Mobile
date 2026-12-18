-- Security pass 2026-12-18 (owner's instruction, finding L1): money leaving the platform is
-- checked again on the server, whatever the app did locally (a fingerprint unlock proves only that
-- somebody holds the phone).
--
-- Both settings ship off. Neither app yet asks the person to confirm it is them, and the length of
-- the hold is the owner's decision. Remote config, global rows:
--
--   payouts.require_recent_auth     boolean, default false. Adding a payout account, making one
--                                   the default and asking for a withdrawal need a sign-in, by
--                                   any method, in the last five minutes (ERR_REAUTH_REQUIRED).
--                                   Turn it on only once the apps ask for that sign-in.
--   payouts.new_account_hold_hours  whole hours, 0 to 720, default 0. A payout account receives
--                                   no money until it is that old. A withdrawal to it is refused
--                                   (ERR_PAYOUT_ACCOUNT_ON_HOLD), and a job's automatic payout
--                                   goes to an older verified account or waits for the next run.
--
-- Adding an account also tells its owner, so an account somebody else added is noticed.

CREATE FUNCTION private.require_recent_auth(p_max_age interval DEFAULT interval '5 minutes')
RETURNS void
LANGUAGE plpgsql
STABLE
SET search_path = ''
AS $$
DECLARE
  v_amr  jsonb := auth.jwt() -> 'amr';
  v_last timestamptz;
BEGIN
  IF jsonb_typeof(v_amr) = 'array' THEN
    SELECT max(to_timestamp((e ->> 'timestamp')::double precision)) INTO v_last
    FROM jsonb_array_elements(v_amr) e
    WHERE jsonb_typeof(e) = 'object'
      AND coalesce(e ->> 'method', '') NOT IN ('', 'anonymous')
      AND (e ->> 'timestamp') ~ '^[0-9]{1,12}(\.[0-9]+)?$';
  END IF;
  IF v_last IS NULL OR v_last < now() - p_max_age THEN
    RAISE EXCEPTION 'ERR_REAUTH_REQUIRED' USING ERRCODE = 'P0001';
  END IF;
END $$;
REVOKE ALL ON FUNCTION private.require_recent_auth(interval) FROM PUBLIC, anon, authenticated;

CREATE FUNCTION private.payout_step_up_on()
RETURNS boolean
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT coalesce((SELECT (rc.value #>> '{}')::boolean FROM public.remote_config rc
                   WHERE rc.key = 'payouts.require_recent_auth' AND rc.country_code IS NULL
                     AND jsonb_typeof(rc.value) = 'boolean'), false);
$$;
REVOKE ALL ON FUNCTION private.payout_step_up_on() FROM PUBLIC, anon, authenticated;

CREATE FUNCTION private.payout_account_hold()
RETURNS interval
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT make_interval(hours => least(coalesce(
    (SELECT (rc.value #>> '{}')::integer FROM public.remote_config rc
     WHERE rc.key = 'payouts.new_account_hold_hours' AND rc.country_code IS NULL
       AND jsonb_typeof(rc.value) = 'number' AND (rc.value #>> '{}') ~ '^[0-9]{1,4}$'), 0), 720));
$$;
REVOKE ALL ON FUNCTION private.payout_account_hold() FROM PUBLIC, anon, authenticated;

-- Payout accounts: a new one, or one becoming the default, is a change of where money goes.
-- Only a person's own call is checked; the platform's jobs run without a signed-in user.
CREATE FUNCTION private.payout_accounts_step_up()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND NOT (NEW.is_default AND NOT OLD.is_default) THEN
    RETURN NEW;
  END IF;
  IF auth.uid() IS NOT NULL AND private.payout_step_up_on() THEN
    PERFORM private.require_recent_auth();
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.payout_accounts_step_up() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER payout_accounts_step_up
  BEFORE INSERT OR UPDATE OF is_default ON public.payout_accounts
  FOR EACH ROW EXECUTE FUNCTION private.payout_accounts_step_up();

CREATE FUNCTION private.payout_accounts_notify_added()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  PERFORM private.notify(NEW.user_id, 'system',
    'notification.payout_account.added.title', 'notification.payout_account.added.body',
    jsonb_build_object('payout_account_id', NEW.id), '/earnings');
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION private.payout_accounts_notify_added() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER payout_accounts_notify_added
  AFTER INSERT ON public.payout_accounts
  FOR EACH ROW EXECUTE FUNCTION private.payout_accounts_notify_added();

-- Withdrawals: the re-check for the person's own request, and the hold whoever asks.
CREATE FUNCTION private.withdrawals_step_up()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF auth.uid() IS NOT NULL AND private.payout_step_up_on() THEN
    PERFORM private.require_recent_auth();
  END IF;
  IF EXISTS (SELECT 1 FROM public.payout_accounts pa
             WHERE pa.id = NEW.payout_account_id
               AND pa.created_at > now() - private.payout_account_hold()) THEN
    RAISE EXCEPTION 'ERR_PAYOUT_ACCOUNT_ON_HOLD' USING ERRCODE = 'P0001';
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.withdrawals_step_up() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER withdrawals_step_up
  BEFORE INSERT ON public.withdrawals
  FOR EACH ROW EXECUTE FUNCTION private.withdrawals_step_up();

-- A job's automatic payout picks the account itself, so the hold is applied where it picks.
-- Otherwise the 20261208120400 definition.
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
    SELECT pa.id INTO v_account FROM public.payout_accounts pa
    WHERE pa.user_id = p_beneficiary AND pa.verified_at IS NOT NULL
      AND pa.created_at <= now() - private.payout_account_hold()
    ORDER BY pa.is_default DESC, pa.created_at
    LIMIT 1;
    IF v_account IS NULL AND EXISTS (SELECT 1 FROM public.payout_accounts pa
                                     WHERE pa.user_id = p_beneficiary
                                       AND pa.verified_at IS NOT NULL) THEN
      -- Only accounts still on hold: the payout waits for the next run.
      RAISE EXCEPTION 'ERR_PAYOUT_ACCOUNT_ON_HOLD' USING ERRCODE = 'P0001';
    END IF;
  END IF;
  IF v_account IS NULL THEN
    -- Not an assertion that they have no account: an unverified one is not somewhere money may
    -- be sent, and saying so is what stops a typo becoming a stranger's windfall.
    RAISE EXCEPTION 'ERR_PAYOUT_ACCOUNT_NOT_FOUND' USING ERRCODE = 'P0001',
      DETAIL = 'no verified payout account';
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
