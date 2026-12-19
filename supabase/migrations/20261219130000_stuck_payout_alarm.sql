-- Payouts stuck at the gateway (ADR-0057). Found by the end-to-end run of 2026-12-19: two staging
-- payouts had sat `pending` at Flutterwave for about 45 hours with no webhook, and nothing noticed.
--
--   * **What counts as stuck.** A payout still `requested`, `submitted` or `pending` whose clock is
--     older than `ops.stuck_payout_hours` (24; 0 turns it off). The clock runs from the later of
--     its creation and finance's last check. Not from `last_reconciled_at`: the worker stamps that
--     after every attempt to ask the gateway, an error or a non-final answer included, so it says
--     when we last asked and not that anything moved. A healthy payout is final within minutes.
--   * **Why nothing saw it.** The worker asks about every open payout every five minutes for ever,
--     and a non-final answer is not an error. `outbox_stuck` sees only an instruction the gateway
--     refused; once it accepts the transfer, the event is done. Meanwhile the amount is reserved
--     (`private.available_minor`), so the provider has it neither in the app nor in the bank.
--   * **The alarm.** `get_money_alarm()` gains `checks.stuck_payouts` beside ADR-0056's stalled
--     paid jobs, so `health?scope=money` fails while either does. Counts only.
--   * **What finance does.** `staff_stuck_payouts()` lists them inside the caller's countries, with
--     what the gateway's dashboard is searched by. Finance looks the transfer up and records what
--     the gateway said (`staff_check_stuck_payout`), which restarts the clock. Nothing here changes
--     a payout or posts anything: the outcome comes from the gateway. Failing a transfer the
--     gateway has accepted would release the amount while the transfer can still complete.

INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('ops.stuck_payout_hours', NULL, '24', false)
ON CONFLICT DO NOTHING;

-- Finance's record that it looked a stuck transfer up at the gateway. Restarts the payout's clock.
CREATE TABLE private.stuck_payout_checks (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  payout_id  uuid NOT NULL REFERENCES public.payouts (id) ON DELETE RESTRICT,
  checked_by uuid NOT NULL REFERENCES auth.users (id) ON DELETE RESTRICT,
  note       text NOT NULL CHECK (length(note) BETWEEN 1 AND 500),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX stuck_payout_checks_payout ON private.stuck_payout_checks (payout_id, id DESC);
REVOKE ALL ON private.stuck_payout_checks FROM PUBLIC, anon, authenticated;

-- The stuck payouts, longest-stuck first, with the beneficiary's country, which is the one staff
-- are scoped by. Nothing is stuck when p_hours is 0 or less.
CREATE FUNCTION private.stuck_payouts(p_hours integer)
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
  ORDER BY 6;
$$;

CREATE FUNCTION private.stuck_payout_hours()
RETURNS integer
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT least(private.alarm_threshold('ops.stuck_payout_hours', 24), 8760);
$$;

-- ---------------------------------------------------------------------------------------------
-- health?scope=money, replaced whole. The stalled paid jobs check is unchanged.
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_money_alarm()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_job_hours    integer := private.stalled_job_hours();
  v_payout_hours integer := private.stuck_payout_hours();
  v_count        bigint;
  v_oldest       timestamptz;
  v_status       jsonb;
  checks         jsonb;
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

  RETURN jsonb_build_object(
    'status', CASE WHEN 'fail' IN (checks #>> '{stalled_paid_jobs,status}',
                                   checks #>> '{stuck_payouts,status}')
                   THEN 'fail' ELSE 'ok' END,
    'checked_at', now(), 'checks', checks);
END $$;

-- ---------------------------------------------------------------------------------------------
-- Finance's list, and the one thing finance can do about a stuck payout.
-- ---------------------------------------------------------------------------------------------
CREATE FUNCTION public.staff_stuck_payouts(p_limit integer DEFAULT 50)
RETURNS TABLE (payout_id uuid, status public.payout_status, currency char(3), amount_minor bigint,
               country_code char(2), gateway text, gateway_reference text,
               gateway_transfer_id text, stuck_since timestamptz, hours_stuck integer,
               last_checked_at timestamptz)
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
  SELECT s.payout_id, s.status, s.currency, s.amount_minor, s.country_code, p.gateway,
         p.gateway_reference, p.gateway_transfer_id, s.stuck_since,
         floor(extract(epoch FROM now() - s.stuck_since) / 3600)::integer, s.last_checked_at
  FROM private.stuck_payouts(private.stuck_payout_hours()) s
  JOIN public.payouts p ON p.id = s.payout_id
  -- The scope the `payouts` read policy applies, so the list never shows a payout the table hides.
  WHERE private.admin_may_read_user(p.beneficiary_id,
          ARRAY['finance_officer']::public.admin_role[])
  ORDER BY s.stuck_since
  LIMIT least(greatest(coalesce(p_limit, 50), 1), 200);
END $$;

-- Finance has looked the transfer up at the gateway: the clock restarts. Any payout the gateway has
-- not answered yet, stuck or not, so a transfer known to be slow can be checked before it alarms.
CREATE FUNCTION public.staff_check_stuck_payout(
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
  IF v_payout.status NOT IN ('requested', 'submitted', 'pending') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'the gateway has answered: only a payout still waiting on it can be checked';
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

REVOKE ALL ON FUNCTION private.stuck_payouts(integer), private.stuck_payout_hours()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_money_alarm() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_money_alarm() TO service_role;
REVOKE ALL ON FUNCTION public.staff_stuck_payouts(integer),
  public.staff_check_stuck_payout(text, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.staff_stuck_payouts(integer),
  public.staff_check_stuck_payout(text, uuid, text) TO authenticated;
