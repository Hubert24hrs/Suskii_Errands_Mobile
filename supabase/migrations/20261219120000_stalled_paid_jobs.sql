-- The owner's decision 5 of 2026-12-18 (OD-75, ADR-0056): a paid job that has made no progress for
-- 48 hours alerts support, and support has its money refunded or released.
--
--   * **What counts as stalled.** A job whose money is held and which sits in `paid_held`,
--     `assigned`, `en_route`, `arrived` or `in_progress` with no status change for
--     `ops.stalled_job_hours` (48; 0 turns it off). The clock runs from the latest of its last
--     status change, its scheduled time and the last time support checked it. A line of history
--     that changes no status (a PIN looked at, a proof added, a worker swapped) does not restart
--     it. The other states that hold money have a clock of their own already:
--     `completed_by_provider` confirms itself after `job_auto_confirm_hours` (24), `confirmed` is
--     settled by the earnings sweep, and `disputed` has its SLA. A job whose chargeback a person is
--     reviewing (ADR-0055) is left out: the bank has that money back, and a refund through a
--     review would pay the customer twice.
--   * **The alarm.** `get_money_alarm()` answers `health?scope=money`, with its own uptime check and
--     alert policy like the cost and security alarms: 'fail' while any job is stalled. Counts only.
--     It stays red until each stalled job has moved, been checked or been put under review, so a
--     stalled job is always somebody's.
--   * **What support does.** `staff_stalled_jobs()` lists them inside the caller's countries. If the
--     job is in fact moving, support records that it checked (`staff_check_stalled_job`), which
--     restarts the clock. Otherwise support opens a review on it (`staff_open_dispute`, reason
--     `stalled_job`, job transition 35), which a dispute officer decides like any dispute: the
--     money back to the customer, or released to the provider.

-- The five statuses the alarm reads, and nothing else: it is probed every few minutes from three
-- regions, so it must never scan `requests` (the 2026-11-30 outage was a health probe scanning a
-- table that only grows).
CREATE INDEX requests_money_held_working ON public.requests (id)
  WHERE status IN ('paid_held', 'assigned', 'en_route', 'arrived', 'in_progress');

INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('ops.stalled_job_hours', NULL, '48', false)
ON CONFLICT DO NOTHING;

-- Support's record that it looked at a stalled job and found it moving. Restarts the job's clock.
CREATE TABLE private.stalled_job_checks (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  request_id uuid NOT NULL REFERENCES public.requests (id) ON DELETE RESTRICT,
  checked_by uuid NOT NULL REFERENCES auth.users (id) ON DELETE RESTRICT,
  note       text NOT NULL CHECK (length(note) BETWEEN 1 AND 500),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX stalled_job_checks_request ON private.stalled_job_checks (request_id, id DESC);
REVOKE ALL ON private.stalled_job_checks FROM PUBLIC, anon, authenticated;

-- The stalled jobs, longest-stalled first. Nothing is stalled when p_hours is 0 or less.
CREATE FUNCTION private.stalled_paid_jobs(p_hours integer)
RETURNS TABLE (request_id uuid, status public.job_status, country_code char(2),
               stalled_since timestamptz, last_checked_at timestamptz)
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT r.id, r.status, r.country_code,
         greatest(coalesce(e.created_at, r.created_at), r.scheduled_at, c.created_at),
         c.created_at
  FROM public.requests r
  -- A status change, not any line of history: a customer opening their PIN screen every few hours
  -- while waiting for a provider who never comes is exactly the job this is for.
  LEFT JOIN LATERAL (SELECT je.created_at FROM public.job_events je
                     WHERE je.request_id = r.id AND je.to_status IS DISTINCT FROM je.from_status
                     ORDER BY je.id DESC LIMIT 1) e ON true
  LEFT JOIN LATERAL (SELECT sc.created_at FROM private.stalled_job_checks sc
                     WHERE sc.request_id = r.id ORDER BY sc.id DESC LIMIT 1) c ON true
  WHERE p_hours > 0
    AND r.status IN ('paid_held', 'assigned', 'en_route', 'arrived', 'in_progress')
    AND greatest(coalesce(e.created_at, r.created_at), r.scheduled_at, c.created_at)
        < now() - make_interval(hours => p_hours)
    -- Money actually held, which is also what a dispute officer needs to decide a review. A job
    -- left over from the retired cash mode has none.
    AND EXISTS (SELECT 1 FROM public.payments hp
                WHERE hp.request_id = r.id AND hp.kind = 'job' AND hp.status = 'held')
    AND NOT EXISTS (SELECT 1 FROM public.payment_exceptions x
                    JOIN public.payments p ON p.id = x.payment_id
                    WHERE p.request_id = r.id AND p.kind <> 'tip'
                      AND x.kind = 'chargeback_needs_review' AND x.resolved_at IS NULL)
  ORDER BY 4;
$$;

CREATE FUNCTION private.stalled_job_hours()
RETURNS integer
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT least(private.alarm_threshold('ops.stalled_job_hours', 48), 8760);
$$;

-- ---------------------------------------------------------------------------------------------
-- health?scope=money
-- ---------------------------------------------------------------------------------------------
CREATE FUNCTION public.get_money_alarm()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_hours  integer := private.stalled_job_hours();
  v_count  bigint;
  v_oldest timestamptz;
  v_status jsonb;
  checks   jsonb;
BEGIN
  SELECT coalesce(sum(g.n), 0), min(g.oldest), coalesce(jsonb_object_agg(g.status, g.n), '{}')
  INTO v_count, v_oldest, v_status
  FROM (SELECT s.status, count(*) AS n, min(s.stalled_since) AS oldest
        FROM private.stalled_paid_jobs(v_hours) s
        GROUP BY s.status) g;
  checks := jsonb_build_object('stalled_paid_jobs', jsonb_build_object(
    'status', private.alarm_level(CASE WHEN v_hours > 0 THEN v_count END, 0, 1),
    'stalled', v_count,
    'by_status', v_status,
    'oldest_hours', floor(extract(epoch FROM now() - v_oldest) / 3600)::bigint,
    'after_hours', v_hours));
  RETURN jsonb_build_object(
    'status', CASE WHEN checks #>> '{stalled_paid_jobs,status}' = 'fail' THEN 'fail' ELSE 'ok' END,
    'checked_at', now(), 'checks', checks);
END $$;

-- ---------------------------------------------------------------------------------------------
-- The console's list and the two things support can do about a stalled job.
-- ---------------------------------------------------------------------------------------------
CREATE FUNCTION public.staff_stalled_jobs(p_limit integer DEFAULT 50)
RETURNS TABLE (request_id uuid, status public.job_status, country_code char(2),
               stalled_since timestamptz, hours_stalled integer, last_checked_at timestamptz)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'support_agent', 'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT s.request_id, s.status, s.country_code, s.stalled_since,
         floor(extract(epoch FROM now() - s.stalled_since) / 3600)::integer, s.last_checked_at
  FROM private.stalled_paid_jobs(private.stalled_job_hours()) s
  WHERE private.admin_may_read_request(
          s.request_id, ARRAY['support_agent', 'dispute_officer']::public.admin_role[])
  ORDER BY s.stalled_since
  LIMIT least(greatest(coalesce(p_limit, 50), 1), 200);
END $$;

-- Support has asked both sides and the job is moving: the clock restarts. Any job in one of the five
-- statuses, stalled yet or not, so a job known to be long can be checked before it alarms.
CREATE FUNCTION public.staff_check_stalled_job(
  p_idempotency_key text, p_request_id uuid, p_note text)
RETURNS timestamptz
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_note    text := nullif(btrim(coalesce(p_note, '')), '');
  v_request public.requests%ROWTYPE;
  v_job     public.jobs%ROWTYPE;
  v_check   bigint;
  v_at      timestamptz;
BEGIN
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'support_agent', 'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'staff_check_stalled_job',
    jsonb_build_object('request_id', p_request_id));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'checked_at')::timestamptz;
  END IF;
  -- What was checked, and with whom: the next person to look needs it.
  IF v_note IS NULL OR length(v_note) > 500 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_request FROM public.requests r WHERE r.id = p_request_id FOR UPDATE;
  IF NOT FOUND OR NOT private.admin_may_read_request(
       p_request_id, ARRAY['support_agent', 'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = p_request_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_uid IN (v_request.customer_id, v_job.provider_id)
     OR v_uid IS NOT DISTINCT FROM v_job.worker_id THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF v_request.status NOT IN ('paid_held', 'assigned', 'en_route', 'arrived', 'in_progress') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'only a paid job that is not yet done can be checked';
  END IF;

  INSERT INTO private.stalled_job_checks (request_id, checked_by, note)
  VALUES (p_request_id, v_uid, v_note)
  RETURNING id, created_at INTO v_check, v_at;
  -- The note stays in the table. The audit log cannot be edited, and a note may name somebody.
  PERFORM private.audit_write('stalled_job.checked', 'requests', p_request_id::text, NULL,
    jsonb_build_object('status', v_request.status, 'check_id', v_check));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('checked_at', v_at));
  RETURN v_at;
END $$;

-- Support opens a review on a stalled job. The same dispute a participant opens (open_dispute), with
-- support as the opener: frozen where it was, both sides told, and decided by a dispute officer.
CREATE FUNCTION public.staff_open_dispute(
  p_idempotency_key text, p_request_id uuid, p_note text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_note    text := nullif(btrim(coalesce(p_note, '')), '');
  v_request public.requests%ROWTYPE;
  v_job     public.jobs%ROWTYPE;
  v_hours   integer;
  v_id      uuid;
BEGIN
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'support_agent', 'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'staff_open_dispute',
    jsonb_build_object('request_id', p_request_id));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'dispute_id')::uuid;
  END IF;
  -- What support found, for the officer who decides it. Both sides read it as the dispute's
  -- description, so it is written for them too.
  IF v_note IS NULL OR length(v_note) > 2000 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_request FROM public.requests r WHERE r.id = p_request_id FOR UPDATE;
  IF NOT FOUND OR NOT private.admin_may_read_request(
       p_request_id, ARRAY['support_agent', 'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = p_request_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  -- Nobody puts a job they are on under review.
  IF v_uid IN (v_request.customer_id, v_job.provider_id)
     OR v_uid IS NOT DISTINCT FROM v_job.worker_id THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  -- Only a stalled job: every other state has a clock of its own, and either side can open a
  -- dispute themselves.
  IF NOT EXISTS (SELECT 1 FROM private.stalled_paid_jobs(private.stalled_job_hours()) s
                 WHERE s.request_id = p_request_id) THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'only a stalled paid job can be put under review by staff';
  END IF;
  IF EXISTS (SELECT 1 FROM public.disputes d
             WHERE d.request_id = p_request_id AND d.status IN ('open', 'under_review')) THEN
    RAISE EXCEPTION 'ERR_DISPUTE_ALREADY_OPEN' USING ERRCODE = 'P0001';
  END IF;

  v_hours := coalesce(private.remote_config_int('dispute_sla_hours'), 72);
  INSERT INTO public.disputes (request_id, opened_by, reason_code, description, sla_due_at,
                               frozen_from)
  VALUES (p_request_id, v_uid, 'stalled_job', v_note, now() + make_interval(hours => v_hours),
          v_request.status)
  RETURNING id INTO v_id;
  PERFORM private.job_transition(p_request_id, v_request.status, 'disputed', v_uid, 'admin',
    'stalled_job', p_idempotency_key, jsonb_build_object('dispute_id', v_id));

  PERFORM private.notify(v_request.customer_id, 'job_status',
    'notification.dispute.opened.title', 'notification.dispute.opened.body',
    jsonb_build_object('request_id', p_request_id, 'dispute_id', v_id,
                       'reason_key', 'stalled_job', 'by_staff', true), '/disputes/' || v_id::text);
  PERFORM private.notify(v_job.provider_id, 'job_status',
    'notification.dispute.opened.title', 'notification.dispute.opened.body',
    jsonb_build_object('request_id', p_request_id, 'dispute_id', v_id,
                       'reason_key', 'stalled_job', 'by_staff', true), '/disputes/' || v_id::text);
  PERFORM private.emit_event('dispute', v_id::text, 'dispute.opened',
    jsonb_build_object('dispute_id', v_id, 'request_id', p_request_id, 'opened_by', v_uid,
                       'reason_code', 'stalled_job', 'by_staff', true,
                       'sla_due_at', now() + make_interval(hours => v_hours)));
  PERFORM private.audit_write('dispute.opened_by_staff', 'disputes', v_id::text, NULL,
    jsonb_build_object('request_id', p_request_id, 'frozen_from', v_request.status));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('dispute_id', v_id));
  RETURN v_id;
END $$;

-- Withdrawing a review. Unchanged for the customer and the provider; a review support opened is
-- withdrawn by support (the job was moving after all), which needs a live staff session, is
-- recorded as staff rather than as the provider, and is audited. Like any status change, it
-- restarts the job's stalled clock.
CREATE OR REPLACE FUNCTION public.withdraw_dispute(p_idempotency_key text, p_dispute_id uuid)
RETURNS public.dispute_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_dispute public.disputes%ROWTYPE;
  v_kind    public.job_actor_kind;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'withdraw_dispute',
    jsonb_build_object('dispute_id', p_dispute_id));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.dispute_status;
  END IF;

  SELECT * INTO v_dispute FROM public.disputes d WHERE d.id = p_dispute_id FOR UPDATE;
  IF NOT FOUND OR v_dispute.opened_by <> v_uid THEN
    RAISE EXCEPTION 'ERR_DISPUTE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_dispute.status <> 'open' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'once an officer has it, withdrawing is their decision to record';
  END IF;
  SELECT CASE WHEN r.customer_id = v_uid THEN 'customer'
              WHEN v_uid IN (j.provider_id, j.worker_id) THEN 'provider'
              ELSE 'admin' END::public.job_actor_kind
  INTO v_kind
  FROM public.requests r LEFT JOIN public.jobs j ON j.request_id = r.id
  WHERE r.id = v_dispute.request_id;
  IF v_kind = 'admin' AND NOT private.has_admin_role(
       ARRAY['super_admin', 'support_agent', 'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;

  UPDATE public.disputes d SET status = 'withdrawn', resolved_at = now() WHERE d.id = p_dispute_id;
  -- Back to exactly where it was frozen. A job disputed at `in_progress` resumes at
  -- `in_progress`; only one that was already `confirmed` returns to the settlement sweep.
  PERFORM private.job_transition(v_dispute.request_id, 'disputed', v_dispute.frozen_from, v_uid,
    v_kind, 'dispute_withdrawn', p_idempotency_key);

  PERFORM private.emit_event('dispute', p_dispute_id::text, 'dispute.withdrawn',
    jsonb_build_object('dispute_id', p_dispute_id, 'request_id', v_dispute.request_id,
                       'by', v_uid));
  IF v_kind = 'admin' THEN
    PERFORM private.audit_write('dispute.withdrawn_by_staff', 'disputes', p_dispute_id::text,
      NULL, jsonb_build_object('request_id', v_dispute.request_id,
                               'back_to', v_dispute.frozen_from));
  END IF;
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', 'withdrawn'));
  RETURN 'withdrawn'::public.dispute_status;
END $$;

REVOKE ALL ON FUNCTION private.stalled_paid_jobs(integer), private.stalled_job_hours()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_money_alarm() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_money_alarm() TO service_role;
REVOKE ALL ON FUNCTION public.staff_stalled_jobs(integer),
  public.staff_check_stalled_job(text, uuid, text), public.staff_open_dispute(text, uuid, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.staff_stalled_jobs(integer),
  public.staff_check_stalled_job(text, uuid, text), public.staff_open_dispute(text, uuid, text)
  TO authenticated;
