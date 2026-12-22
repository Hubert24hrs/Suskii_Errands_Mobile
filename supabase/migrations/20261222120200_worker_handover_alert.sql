-- V4 (fix round 2026-12-22). A business that handed a paid job to one of its workers told nobody.
-- Payment assigns the job at once to the account that accepted it, so a hand-over always takes the
-- `assigned` branch: only the worker changes, the status does not, and the alert trigger fires on a
-- change of status. The chosen worker is now told here, with the alert the trigger would have sent,
-- and only when the job really changes hands.

-- Replaced whole. Otherwise the 20260918120800 definition.
CREATE OR REPLACE FUNCTION public.dispatch_job(
  p_idempotency_key text, p_request_id uuid, p_worker_id uuid)
RETURNS public.job_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_job    public.jobs%ROWTYPE;
  v_org    uuid;
  v_status public.job_status;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'dispatch_job',
    jsonb_build_object('request_id', p_request_id, 'worker_id', p_worker_id));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.job_status;
  END IF;

  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT pp.organization_id INTO v_org FROM public.provider_profiles pp
  WHERE pp.user_id = v_job.provider_id;
  IF v_org IS NULL THEN
    RAISE EXCEPTION 'ERR_ORG_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF coalesce(private.org_role(v_org, v_uid)::text, '') NOT IN ('owner', 'dispatcher') THEN
    RAISE EXCEPTION 'ERR_ORG_ROLE_REQUIRED' USING ERRCODE = 'P0001';
  END IF;
  PERFORM private.require_dispatchable_worker(v_org, p_worker_id);
  IF NOT private.request_open_to_provider(p_request_id, p_worker_id) THEN
    RAISE EXCEPTION 'ERR_VEHICLE_NOT_ALLOWED_IN_ZONE' USING ERRCODE = 'P0001';
  END IF;

  SELECT r.status INTO v_status FROM public.requests r WHERE r.id = p_request_id;
  IF v_status = 'paid_held' THEN
    v_status := private.assign_job(p_request_id, p_worker_id);
  ELSIF v_status = 'assigned' THEN
    -- Reassignment before anyone sets off is allowed, and logged (BU-06).
    UPDATE public.jobs j SET worker_id = p_worker_id WHERE j.request_id = p_request_id;
    INSERT INTO public.job_events (request_id, from_status, to_status, actor_id, actor_kind,
                                   reason_code, idempotency_key, payload)
    VALUES (p_request_id, v_status, v_status, v_uid, 'admin', 'reassigned', p_idempotency_key,
            jsonb_build_object('worker_id', p_worker_id));
    IF v_job.worker_id IS DISTINCT FROM p_worker_id THEN
      PERFORM private.notify(p_worker_id, 'job_assigned', 'notifJobAssignedProviderTitle',
        'notifJobAssignedProviderBody', jsonb_build_object('request_id', p_request_id),
        '/provider/jobs/' || p_request_id::text);
    END IF;
  ELSE
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', v_status));
  RETURN v_status;
END $$;
