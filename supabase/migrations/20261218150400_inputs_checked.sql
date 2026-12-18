-- Security pass 2026-12-18: server-side input validation (data brief items 5 and 9).
--
-- * `private.assert_lat_lng` is the one coordinate rule. PostGIS wraps an out-of-range
--   longitude or latitude silently when the point is cast, so a table CHECK cannot see it; the
--   functions that take coordinates check them before the cast.
-- * `create_request` accepts at most ten photos, each an object the caller uploaded to their own
--   `request-media` folder that still exists.
-- * `send_message` ties an offer card to an offer on the same request.
-- * `submit_kyc_step` requires each upload to exist, as `submit_proof` already does, and refuses
--   with the same ERR_UPLOAD_NOT_FOUND.
-- * `submit_proof` also bounds the device's capture time; `set_job_status` checks the position.
-- * `admin_user_search` and `audit_search` match a literal prefix, never a pattern.
--
-- Signatures and grants are unchanged.

CREATE FUNCTION private.assert_lat_lng(p_lat double precision, p_lng double precision)
RETURNS void
LANGUAGE plpgsql
IMMUTABLE
SET search_path = ''
AS $$
BEGIN
  -- Half a pair has always meant "no point", and still does. A whole pair must be a real place;
  -- NaN and the infinities fail BETWEEN, so they are refused with it.
  IF p_lat IS NULL OR p_lng IS NULL THEN
    RETURN;
  END IF;
  IF NOT (p_lat BETWEEN -90 AND 90) OR NOT (p_lng BETWEEN -180 AND 180) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
END $$;
REVOKE ALL ON FUNCTION private.assert_lat_lng(double precision, double precision) FROM PUBLIC;

-- Replaced from 20260918120000_marketplace_requests.sql. Coordinates are range-checked, and
-- every photo must be an object the caller uploaded to their own `request-media` folder that
-- still exists, ten at most (audit 2026-12-18).
CREATE OR REPLACE FUNCTION public.create_request(
  p_idempotency_key text,
  p_category_key text,
  p_description text,
  p_pickup_label text,
  p_urgency public.urgency DEFAULT 'standard',
  p_is_custom_category boolean DEFAULT false,
  p_custom_category_label text DEFAULT NULL,
  p_pickup_landmark_note text DEFAULT NULL,
  p_pickup_lat double precision DEFAULT NULL,
  p_pickup_lng double precision DEFAULT NULL,
  p_destination_label text DEFAULT NULL,
  p_destination_landmark_note text DEFAULT NULL,
  p_destination_lat double precision DEFAULT NULL,
  p_destination_lng double precision DEFAULT NULL,
  p_scheduled_at timestamptz DEFAULT NULL,
  p_preferred_price_minor bigint DEFAULT NULL,
  p_item_float_minor bigint DEFAULT NULL,
  p_declared_value_minor bigint DEFAULT NULL,
  p_city_code text DEFAULT NULL,
  p_created_via public.request_channel DEFAULT 'app',
  p_media_paths text[] DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_claim    jsonb;
  v_country  char(2);
  v_currency char(3);
  v_city     uuid;
  v_category uuid;
  v_id       uuid;
  v_path     text;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'create_request',
    jsonb_build_object('category', p_category_key, 'description', p_description,
      'pickup', p_pickup_label, 'destination', p_destination_label, 'urgency', p_urgency,
      'scheduled_at', p_scheduled_at, 'preferred_price_minor', p_preferred_price_minor,
      'item_float_minor', p_item_float_minor, 'declared_value_minor', p_declared_value_minor));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'request_id')::uuid;
  END IF;

  PERFORM private.assert_lat_lng(p_pickup_lat, p_pickup_lng);
  PERFORM private.assert_lat_lng(p_destination_lat, p_destination_lng);
  -- A photo is only ever one the caller put in their own folder and that is still there. The
  -- name shape is the one both apps generate (random hex, an image extension).
  IF cardinality(p_media_paths) > 10 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  IF p_media_paths IS NOT NULL THEN
    FOREACH v_path IN ARRAY p_media_paths LOOP
      IF v_path IS NULL
         OR v_path !~ ('^' || v_uid::text || '/[A-Za-z0-9-]{1,64}\.(jpg|jpeg|png|webp)$')
         OR NOT EXISTS (SELECT 1 FROM storage.objects o
                        WHERE o.bucket_id = 'request-media' AND o.name = v_path) THEN
        RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
      END IF;
    END LOOP;
  END IF;

  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = v_uid;
  IF v_country IS NULL THEN
    RAISE EXCEPTION 'ERR_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT c.currency_code INTO v_currency FROM public.countries c WHERE c.code = v_country;

  SELECT sc.id INTO v_category FROM public.service_categories sc
  WHERE sc.key = p_category_key AND sc.active;
  IF v_category IS NULL THEN
    RAISE EXCEPTION 'ERR_CATEGORY_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF p_city_code IS NOT NULL THEN
    SELECT ci.id INTO v_city FROM public.cities ci
    WHERE ci.country_code = v_country AND ci.code = p_city_code;
  END IF;

  INSERT INTO public.requests (
    customer_id, country_code, city_id, category_id, is_custom_category, custom_category_label,
    description, urgency, pickup_label, pickup_landmark_note, pickup_point,
    destination_label, destination_landmark_note, destination_point,
    scheduled_at, preferred_price_minor, item_float_minor, declared_value_minor,
    currency, created_via)
  VALUES (
    v_uid, v_country, v_city, v_category, p_is_custom_category, p_custom_category_label,
    p_description, p_urgency, p_pickup_label, p_pickup_landmark_note,
    CASE WHEN p_pickup_lat IS NULL OR p_pickup_lng IS NULL THEN NULL
         ELSE extensions.ST_SetSRID(extensions.ST_MakePoint(p_pickup_lng, p_pickup_lat), 4326)::extensions.geography END,
    p_destination_label, p_destination_landmark_note,
    CASE WHEN p_destination_lat IS NULL OR p_destination_lng IS NULL THEN NULL
         ELSE extensions.ST_SetSRID(extensions.ST_MakePoint(p_destination_lng, p_destination_lat), 4326)::extensions.geography END,
    p_scheduled_at, p_preferred_price_minor, p_item_float_minor, p_declared_value_minor,
    v_currency, p_created_via)
  RETURNING id INTO v_id;

  IF p_media_paths IS NOT NULL THEN
    FOREACH v_path IN ARRAY p_media_paths LOOP
      INSERT INTO public.request_media (request_id, storage_path) VALUES (v_id, v_path)
      ON CONFLICT DO NOTHING;
    END LOOP;
  END IF;

  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, jsonb_build_object('request_id', v_id));
  RETURN v_id;
EXCEPTION
  WHEN check_violation OR invalid_text_representation THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
END $$;

-- Replaced from 20260918120600_chat_and_realtime.sql. A location is range-checked, and an offer
-- card must name an offer on this request (audit 2026-12-18).
CREATE OR REPLACE FUNCTION public.send_message(
  p_idempotency_key text,
  p_request_id uuid,
  p_body text DEFAULT NULL,
  p_type public.chat_message_type DEFAULT 'text',
  p_media_path text DEFAULT NULL,
  p_offer_id uuid DEFAULT NULL,
  p_lat double precision DEFAULT NULL,
  p_lng double precision DEFAULT NULL
)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_conv   uuid;
  v_id     bigint;
  v_body   text := nullif(btrim(coalesce(p_body, '')), '');
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'send_message',
    jsonb_build_object('request_id', p_request_id, 'type', p_type, 'body', p_body,
                       'media_path', p_media_path));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'message_id')::bigint;
  END IF;

  IF NOT private.is_job_participant(p_request_id) THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF NOT private.chat_is_open(p_request_id) THEN
    RAISE EXCEPTION 'ERR_CHAT_CLOSED' USING ERRCODE = 'P0001';
  END IF;

  -- Every kind of message has to carry the thing that makes it that kind.
  IF (p_type = 'text' AND v_body IS NULL)
     OR (p_type IN ('image', 'voice_note') AND p_media_path IS NULL)
     OR (p_type = 'location' AND (p_lat IS NULL OR p_lng IS NULL))
     OR (p_type = 'offer_card' AND p_offer_id IS NULL)
     OR (p_type = 'system') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  PERFORM private.assert_lat_lng(p_lat, p_lng);
  IF p_offer_id IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.offers o
                     WHERE o.id = p_offer_id AND o.request_id = p_request_id) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  -- The conversation appears with the first message rather than at assignment: one row, written
  -- when there is something to put in it.
  SELECT c.id INTO v_conv FROM public.conversations c WHERE c.request_id = p_request_id;
  IF NOT FOUND THEN
    INSERT INTO public.conversations (request_id) VALUES (p_request_id)
    ON CONFLICT (request_id) DO UPDATE SET request_id = excluded.request_id
    RETURNING id INTO v_conv;
  END IF;

  INSERT INTO public.messages (conversation_id, sender_id, type, body, media_path, offer_id,
                               location)
  VALUES (v_conv, v_uid, p_type, v_body, p_media_path, p_offer_id,
          CASE WHEN p_lat IS NULL OR p_lng IS NULL THEN NULL
               ELSE extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326)::extensions.geography END)
  RETURNING id INTO v_id;

  PERFORM private.emit_event('request', p_request_id::text, 'chat.message',
    jsonb_build_object('message_id', v_id, 'conversation_id', v_conv, 'sender_id', v_uid,
                       'type', p_type));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('message_id', v_id, 'conversation_id', v_conv));
  RETURN v_id;
END $$;

-- Replaced from 20260927120000_account_lifecycle.sql. The capture location is range-checked and
-- the device's capture time must be plausible (audit 2026-12-18).
CREATE OR REPLACE FUNCTION public.submit_proof(
  p_idempotency_key text,
  p_request_id uuid,
  p_kind public.proof_kind,
  p_storage_path text,
  p_device_captured_at timestamptz DEFAULT NULL,
  p_lat double precision DEFAULT NULL,
  p_lng double precision DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_status public.job_status;
  v_job    public.jobs%ROWTYPE;
  v_id     uuid;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'submit_proof',
    jsonb_build_object('request_id', p_request_id, 'kind', p_kind, 'path', p_storage_path));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'proof_id')::uuid;
  END IF;
  PERFORM private.assert_lat_lng(p_lat, p_lng);
  -- The device's own clock, kept as evidence: refused when it cannot be true, not trusted when
  -- it can. A day of skew either way, and nothing older than the platform's dispute horizon.
  IF p_device_captured_at IS NOT NULL
     AND (p_device_captured_at > now() + interval '1 day'
          OR p_device_captured_at < now() - interval '30 days') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  IF p_storage_path IS NULL OR private.path_request_id(p_storage_path) IS DISTINCT FROM p_request_id THEN
    -- The folder is the request id, so a proof cannot be filed against someone else's job.
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = p_request_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_uid <> v_job.provider_id AND v_uid <> coalesce(v_job.worker_id, v_job.provider_id) THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  SELECT r.status INTO v_status FROM public.requests r WHERE r.id = p_request_id;
  IF v_status NOT IN ('in_progress', 'completed_by_provider') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM storage.objects o
                 WHERE o.bucket_id = 'job-proofs' AND o.name = p_storage_path) THEN
    RAISE EXCEPTION 'ERR_UPLOAD_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO public.proofs (request_id, kind, storage_path, device_captured_at, device_point,
                             uploaded_by)
  VALUES (p_request_id, p_kind, p_storage_path, p_device_captured_at,
          CASE WHEN p_lat IS NULL OR p_lng IS NULL THEN NULL
               ELSE extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326)::extensions.geography END,
          v_uid)
  RETURNING id INTO v_id;

  INSERT INTO public.job_events (request_id, from_status, to_status, actor_id, actor_kind,
                                 reason_code, idempotency_key, payload)
  VALUES (p_request_id, v_status, v_status, v_uid, 'provider', 'proof_submitted',
          p_idempotency_key, jsonb_build_object('proof_id', v_id, 'kind', p_kind));
  PERFORM private.emit_event('request', p_request_id::text, 'job.proof_submitted',
    jsonb_build_object('proof_id', v_id, 'kind', p_kind, 'provider_id', v_uid));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('proof_id', v_id));
  RETURN v_id;
END $$;

-- Replaced from 20260918120300_jobs.sql. The reported position is range-checked before the
-- pickup geofence reads it (audit 2026-12-18).
CREATE OR REPLACE FUNCTION public.set_job_status(
  p_idempotency_key text,
  p_request_id uuid,
  p_target public.job_status,
  p_reason_code text DEFAULT NULL,
  p_lat double precision DEFAULT NULL,
  p_lng double precision DEFAULT NULL
)
RETURNS public.job_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_claim    jsonb;
  v_status   public.job_status;
  v_job      public.jobs%ROWTYPE;
  v_request  public.requests%ROWTYPE;
  v_geofence integer := coalesce(private.remote_config_int('job_arrival_geofence_m'), 150);
  v_point    extensions.geography(Point, 4326);
  v_near     boolean := false;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'set_job_status',
    jsonb_build_object('request_id', p_request_id, 'target', p_target));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.job_status;
  END IF;
  PERFORM private.assert_lat_lng(p_lat, p_lng);

  SELECT * INTO v_request FROM public.requests r WHERE r.id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_REQUEST_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  v_status := v_request.status;

  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_uid <> v_job.provider_id
     AND v_uid <> coalesce(v_job.worker_id, v_job.provider_id) THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF p_target = 'en_route' THEN
    IF v_status <> 'assigned' THEN
      RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
    END IF;
    UPDATE public.jobs j SET en_route_at = now() WHERE j.request_id = p_request_id;

  ELSIF p_target = 'arrived' THEN
    IF v_status <> 'en_route' THEN
      RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
    END IF;
    -- Inside the geofence, or manual with a reason the dispute file can read later.
    IF p_lat IS NOT NULL AND p_lng IS NOT NULL AND v_request.pickup_point IS NOT NULL THEN
      v_point := extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326)::extensions.geography;
      v_near := extensions.ST_DWithin(v_request.pickup_point, v_point, v_geofence);
    END IF;
    IF NOT v_near AND p_reason_code IS NULL THEN
      RAISE EXCEPTION 'ERR_NOT_AT_PICKUP' USING ERRCODE = 'P0001';
    END IF;
    UPDATE public.jobs j
    SET arrived_at = now(), arrived_reason_code = CASE WHEN v_near THEN NULL ELSE p_reason_code END
    WHERE j.request_id = p_request_id;

  ELSIF p_target = 'completed_by_provider' THEN
    IF v_status <> 'in_progress' THEN
      RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
    END IF;
    -- Proof completeness is configuration per category (state machine); the part that exists
    -- today is the delivery PIN, and a delivery is not complete without it.
    IF v_job.delivery_pin_required AND v_job.delivery_pin_verified_at IS NULL THEN
      RAISE EXCEPTION 'ERR_PROOF_REQUIRED' USING ERRCODE = 'P0001';
    END IF;
    UPDATE public.jobs j SET completed_at = now() WHERE j.request_id = p_request_id;

  ELSE
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  PERFORM private.job_transition(p_request_id, v_status, p_target, v_uid, 'provider',
    p_reason_code, p_idempotency_key,
    CASE WHEN p_target = 'arrived' THEN jsonb_build_object('inside_geofence', v_near)
         ELSE '{}'::jsonb END);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', p_target));
  RETURN p_target;
END $$;

-- Replaced from 20261012130100_kyc_completeness.sql. Each upload must exist in `kyc-docs`, not
-- only be named under the caller's folder (audit 2026-12-18).
CREATE OR REPLACE FUNCTION public.submit_kyc_step(
  p_idempotency_key text,
  p_kind public.kyc_step_kind,
  p_upload_refs text[] DEFAULT NULL,
  p_payload jsonb DEFAULT NULL
)
RETURNS public.kyc_step_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_ref     text;
  v_payload jsonb;
BEGIN
  IF p_kind IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- The answer steps need their answer; the others never take one.
  IF p_kind IN ('address', 'guarantor', 'credentials') THEN
    IF p_payload IS NOT NULL OR p_kind <> 'credentials' THEN
      v_payload := private.kyc_payload_clean(p_kind, p_payload);
    END IF;
  ELSIF p_payload IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'submit_kyc_step',
    jsonb_build_object('kind', p_kind, 'refs', p_upload_refs,
                       'payload', CASE WHEN v_payload IS NOT NULL
                                       THEN md5(v_payload::text) END));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.kyc_step_status;
  END IF;

  -- Every upload must sit in the caller's own folder: `kyc-docs/<user_id>/<file>`.
  IF p_upload_refs IS NOT NULL THEN
    FOREACH v_ref IN ARRAY p_upload_refs LOOP
      IF (string_to_array(v_ref, '/'))[1] IS DISTINCT FROM v_uid::text THEN
        RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
      END IF;
      IF NOT EXISTS (SELECT 1 FROM storage.objects o
                     WHERE o.bucket_id = 'kyc-docs' AND o.name = v_ref) THEN
        RAISE EXCEPTION 'ERR_UPLOAD_NOT_FOUND' USING ERRCODE = 'P0001';
      END IF;
    END LOOP;
  END IF;

  IF v_payload IS NOT NULL THEN
    INSERT INTO kyc.kyc_step_payloads (user_id, kind, payload_ciphertext)
    VALUES (v_uid, p_kind,
            private.seal('kyc_payload', v_payload::text, 'kyc_payload:' || v_uid || ':' || p_kind))
    ON CONFLICT (user_id, kind) DO UPDATE
    SET payload_ciphertext = excluded.payload_ciphertext, updated_at = now();
  END IF;

  INSERT INTO kyc.kyc_steps (user_id, kind, status, upload_refs, attempt_count, submitted_at)
  VALUES (v_uid, p_kind, 'in_review', coalesce(p_upload_refs, '{}'::text[]), 1, now())
  ON CONFLICT (user_id, kind) DO UPDATE
  SET status = 'in_review',
      upload_refs = coalesce(excluded.upload_refs, kyc.kyc_steps.upload_refs),
      attempt_count = kyc.kyc_steps.attempt_count + 1,
      rejection_reason_key = NULL,
      reviewer_id = NULL,
      reviewed_at = NULL,
      submitted_at = now();

  PERFORM private.emit_event('kyc', v_uid::text, 'kyc.step_submitted',
    jsonb_build_object('user_id', v_uid, 'kind', p_kind));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', 'in_review'));
  RETURN 'in_review'::public.kyc_step_status;
END $$;

-- Replaced from 20261217150000_audit_2026_12_17_fixes.sql. A name matches by prefix only: the
-- term is compared, never interpreted as a pattern (audit 2026-12-18).
CREATE OR REPLACE FUNCTION public.admin_user_search(p_query text, p_limit integer DEFAULT 20)
RETURNS TABLE (user_id uuid, display_name text, country_code char(2),
               customer_verification public.verification_status,
               provider_verification public.verification_status,
               created_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_term text := btrim(coalesce(p_query, ''));
BEGIN
  -- Read-only, so nothing here needs the caller's id; it still needs there to be a caller.
  PERFORM private.require_user();
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'support_agent', 'verification_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF length(v_term) < 4 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'give at least four characters; a shorter search is a browse';
  END IF;

  PERFORM private.audit_write('admin.user_search', 'public.profiles', NULL, NULL,
    jsonb_build_object('term_length', length(v_term)), NULL);

  RETURN QUERY
  SELECT p.user_id, p.display_name, p.country_code,
         p.customer_verification, p.provider_verification, p.created_at
  FROM public.profiles p
  JOIN auth.users u ON u.id = p.user_id
  WHERE private.admin_may_read_country(p.country_code, ARRAY['support_agent',
          'verification_officer']::public.admin_role[])
    AND (p.user_id = private.try_uuid(v_term)
     -- The last digits only: a staff member who already has the number confirms an account with
     -- it; nobody discovers a number they did not have.
     OR (v_term ~ '^[0-9]{4,}$' AND u.phone LIKE '%' || v_term)
     OR (v_term !~ '^[0-9]+$' AND starts_with(lower(p.display_name), lower(v_term))))
  ORDER BY p.created_at DESC
  LIMIT least(greatest(coalesce(p_limit, 20), 1), 50);
END $$;

-- Replaced from 20261013120000_admin_console.sql. The action filter is a literal prefix, never a
-- pattern (audit 2026-12-18).
CREATE OR REPLACE FUNCTION public.audit_search(
  p_before_id bigint DEFAULT NULL,
  p_limit integer DEFAULT 100,
  p_actor_id uuid DEFAULT NULL,
  p_action_prefix text DEFAULT NULL,
  p_target_id text DEFAULT NULL)
RETURNS TABLE (
  id bigint, actor_id uuid, actor_name text, actor_role text, action text,
  target_table text, target_id text, reason_code text, created_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  PERFORM private.require_user();
  IF NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF p_action_prefix IS NOT NULL AND p_action_prefix !~ '^[a-z0-9_.]{1,60}$' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  PERFORM private.audit_write('audit.search', 'audit.log', NULL, NULL,
    jsonb_strip_nulls(jsonb_build_object('before_id', p_before_id, 'actor_id', p_actor_id,
      'action_prefix', p_action_prefix, 'target_id', p_target_id)), NULL);

  -- Display name, not contact details: the trail says who acted, not how to reach them.
  RETURN QUERY
  SELECT l.id, l.actor_id, coalesce(p.display_name, u.email::text), l.actor_role, l.action,
         l.target_table, l.target_id, l.reason_code, l.created_at
  FROM audit.log l
  LEFT JOIN public.profiles p ON p.user_id = l.actor_id
  LEFT JOIN auth.users u ON u.id = l.actor_id
  WHERE (p_before_id IS NULL OR l.id < p_before_id)
    AND (p_actor_id IS NULL OR l.actor_id = p_actor_id)
    AND (p_action_prefix IS NULL OR starts_with(l.action, p_action_prefix))
    AND (p_target_id IS NULL OR l.target_id = p_target_id)
  ORDER BY l.id DESC
  LIMIT least(greatest(coalesce(p_limit, 100), 1), 500);
END $$;
