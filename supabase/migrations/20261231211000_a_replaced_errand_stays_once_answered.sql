-- An errand that is replaced stays once somebody has answered to it.
--
-- After a tap that failed, the app and the website write the corrected errand as another one and cancel
-- the one before it with the reason `replaced`. An errand a provider has answered to has to stay, so they
-- look first. An offer that came between that look and the cancel was cancelled with its errand all the
-- same. Only here can nothing come in between: `create_offer` holds the errand's row as well.

-- From 20260918120300. New is the second line of the condition: once the errand is neither a draft nor
-- just posted, the reason `replaced` gets the answer that a paid errand gets, which the released apps and
-- the website take for "leave it". With any other reason, or none, a customer cancels as before.
CREATE OR REPLACE FUNCTION public.cancel_request(
  p_request_id uuid, p_idempotency_key text, p_reason_code text DEFAULT NULL)
RETURNS public.job_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_status public.job_status;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'cancel_request',
    jsonb_build_object('request_id', p_request_id, 'reason', p_reason_code));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.job_status;
  END IF;

  SELECT r.status INTO v_status FROM public.requests r
  WHERE r.id = p_request_id AND r.customer_id = v_uid FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_REQUEST_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_status NOT IN ('draft', 'published', 'offers_received', 'negotiating', 'agreed')
     OR (p_reason_code = 'replaced' AND v_status NOT IN ('draft', 'published')) THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_CANCELLABLE' USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.requests r
  SET status = 'cancelled',
      cancelled_at = now(),
      cancellation_reason_code = p_reason_code,
      expires_at = NULL,
      version = r.version + 1
  WHERE r.id = p_request_id;

  -- A draft that was never published has no job history worth keeping; anything further along
  -- does, including the cancellation itself.
  IF v_status <> 'draft' THEN
    INSERT INTO public.job_events (request_id, from_status, to_status, actor_id, actor_kind,
                                   reason_code, idempotency_key)
    VALUES (p_request_id, v_status, 'cancelled', v_uid, 'customer', p_reason_code,
            p_idempotency_key);
  END IF;

  PERFORM private.emit_event('request', p_request_id::text, 'request.cancelled',
    jsonb_build_object('from_status', v_status, 'reason', p_reason_code));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', 'cancelled'));
  RETURN 'cancelled'::public.job_status;
END $$;
