-- Security pass 2026-12-18: a shared trip shows this job's trip and nothing else (data brief
-- item 2).
--
-- `get_shared_trip` read the provider's position from `provider_live_location`, which follows a
-- provider everywhere, and kept doing so while the job waited for the customer's confirmation.
-- It now reads the newest `location_samples` row for this request (written only while the
-- provider is on this job, 20260922120500) and returns a position only while the provider is en
-- route, arrived or working. The row itself, with the status, still comes back for every status
-- it did before, so a viewer sees the trip end instead of a dead link.
-- `create_trip_share` refuses a job that is not paid and running, and a link lives four hours at
-- most (it was 24).

CREATE OR REPLACE FUNCTION public.get_shared_trip(p_token text)
RETURNS TABLE (
  status          public.job_status,
  provider_lat    double precision,
  provider_lng    double precision,
  updated_at      timestamptz,
  destination_lat double precision,
  destination_lng double precision,
  expires_at      timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_link public.trip_share_links%ROWTYPE;
BEGIN
  IF p_token IS NULL OR length(p_token) < 32 THEN
    RETURN;
  END IF;

  SELECT * INTO v_link FROM public.trip_share_links l
  WHERE l.token_hash = sha256(convert_to(p_token, 'UTF8'));
  -- An unknown, expired or revoked token returns nothing at all: no row, no error, nothing to
  -- tell someone guessing whether they guessed a real one.
  IF NOT FOUND OR v_link.revoked_at IS NOT NULL OR v_link.expires_at <= now() THEN
    RETURN;
  END IF;

  UPDATE public.trip_share_links l SET last_seen_at = now() WHERE l.id = v_link.id;

  RETURN QUERY
  SELECT r.status,
         extensions.ST_Y(ls.pos::extensions.geometry),
         extensions.ST_X(ls.pos::extensions.geometry),
         ls.recorded_at,
         extensions.ST_Y(r.destination_point::extensions.geometry),
         extensions.ST_X(r.destination_point::extensions.geometry),
         v_link.expires_at
  FROM public.requests r
  -- This job's own trail, and only while the provider is on the way or at work.
  LEFT JOIN LATERAL (
    SELECT s.pos, s.recorded_at
    FROM public.location_samples s
    WHERE s.request_id = r.id
      AND r.status IN ('en_route', 'arrived', 'in_progress')
    ORDER BY s.recorded_at DESC
    LIMIT 1
  ) ls ON true
  WHERE r.id = v_link.request_id
    -- The row while the job is actually running (SH-26).
    AND r.status IN ('assigned', 'en_route', 'arrived', 'in_progress', 'completed_by_provider');
END $$;

-- Replaced from 20261012130200_wallet_home_and_trip_share.sql. A link can be made only while the
-- job is paid and not yet finished, and lives four hours at most (audit 2026-12-18).
CREATE OR REPLACE FUNCTION public.create_trip_share(
  p_idempotency_key text, p_request_id uuid, p_ttl_minutes integer DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_ttl     integer := coalesce(p_ttl_minutes,
                                private.remote_config_int('trip_share_ttl_minutes'), 60);
  v_base    text;
  v_token   text;
  v_id      uuid;
  v_expires timestamptz;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'create_trip_share',
    jsonb_build_object('request_id', p_request_id));
  IF v_claim IS NOT NULL THEN
    -- A replay cannot return the token: it was never stored. It returns the link's id and
    -- expiry, and a caller that lost the token asks for a new link.
    RETURN jsonb_build_object('share_id', v_claim ->> 'share_id', 'token', NULL, 'url', NULL,
                              'expires_at', v_claim ->> 'expires_at');
  END IF;

  IF NOT private.is_job_participant(p_request_id) THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  -- Only a job that is paid and still running has a trip worth following.
  IF NOT EXISTS (SELECT 1 FROM public.requests r
                 WHERE r.id = p_request_id
                   AND r.status IN ('paid_held', 'assigned', 'en_route', 'arrived', 'in_progress')) THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  -- 32 bytes of uuid entropy, hex: unguessable, and nothing about it identifies the job.
  v_token := replace(gen_random_uuid()::text, '-', '') ||
             replace(gen_random_uuid()::text, '-', '');
  v_ttl := least(greatest(v_ttl, 5), 240);

  INSERT INTO public.trip_share_links (request_id, token_hash, created_by, expires_at)
  VALUES (p_request_id, sha256(convert_to(v_token, 'UTF8')), v_uid,
          now() + make_interval(mins => v_ttl))
  RETURNING id, expires_at INTO v_id, v_expires;

  SELECT rc.value #>> '{}' INTO v_base FROM public.remote_config rc
  WHERE rc.key = 'trip_share_base_url' AND rc.country_code IS NULL;

  PERFORM private.emit_event('request', p_request_id::text, 'trip.shared',
    jsonb_build_object('share_id', v_id, 'created_by', v_uid, 'ttl_minutes', v_ttl));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('share_id', v_id, 'expires_at', v_expires));
  RETURN jsonb_build_object('share_id', v_id, 'token', v_token,
                            'url', CASE WHEN v_base IS NOT NULL THEN v_base || v_token END,
                            'expires_at', v_expires);
END $$;
