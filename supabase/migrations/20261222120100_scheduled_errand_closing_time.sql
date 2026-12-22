-- C15 (fix round 2026-12-22). Publishing closed every errand 24 hours later, whatever day it was
-- for. One published on Monday for Saturday was gone on Tuesday, and nobody was told. It now takes
-- offers until its own time when that is later. `greatest` ignores a NULL, so an errand with no day
-- of its own still gets 24 hours.

-- Replaced whole. Otherwise the 20261024120000 definition.
CREATE OR REPLACE FUNCTION private.do_publish_request(p_request_id uuid)
RETURNS public.job_status
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_request public.requests%ROWTYPE;
  v_country public.country_status;
BEGIN
  SELECT * INTO v_request FROM public.requests r WHERE r.id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_REQUEST_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_request.status <> 'draft' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  IF coalesce(private.remote_config_json('customer_verification_required',
                                         v_request.country_code) = 'true'::jsonb, false)
     AND NOT EXISTS (SELECT 1 FROM public.profiles p
                     WHERE p.user_id = v_request.customer_id
                       AND p.customer_verification = 'verified') THEN
    RAISE EXCEPTION 'ERR_VERIFICATION_REQUIRED' USING ERRCODE = 'P0001';
  END IF;

  SELECT c.status INTO v_country FROM public.countries c WHERE c.code = v_request.country_code;
  IF v_country NOT IN ('live', 'beta') THEN
    RAISE EXCEPTION 'ERR_COUNTRY_NOT_SUPPORTED' USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.requests r
  SET status = 'published',
      published_at = now(),
      expires_at = greatest(now() + interval '24 hours', r.scheduled_at),
      version = r.version + 1
  WHERE r.id = p_request_id;

  PERFORM private.emit_event('request', p_request_id::text, 'request.published',
    jsonb_build_object('category_id', v_request.category_id, 'city_id', v_request.city_id,
                       'country_code', v_request.country_code, 'urgency', v_request.urgency,
                       'scheduled_at', v_request.scheduled_at));
  RETURN 'published'::public.job_status;
END $$;
