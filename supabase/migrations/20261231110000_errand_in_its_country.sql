-- The places of an errand lie in the errand's country (the owner, 2026-12-30; ADR-0074).
--
-- Somebody abroad orders an errand at home, so where the phone is says nothing about where the
-- errand is. The errand is offered to the providers of its own country, and its pickup, and its
-- drop-off where there is one, belong there. `private.do_publish_request` does not publish an
-- errand with a place further than `requests.place_max_km` from every stored city of its country
-- (ERR_PLACE_OUTSIDE_COUNTRY, whose detail says `pickup` or `destination`). Posting by hand and
-- the sweep that posts scheduled errands both go through it. A draft may hold any pin, so nothing
-- somebody has typed is lost over a wrong one.
--
-- Ask Suskii's card saves no drafts: one tap writes its errand and posts it. The website's card then
-- goes on posting the errand it wrote, and nothing changes the pin of a written errand, so if only
-- the posting refused it, moving the pin there would not help. (The app's card writes a new errand
-- and cancels the old one.) Therefore `public.create_request` refuses the same places for the card
-- (`p_created_via` = `concierge`), before there is an errand.
--
-- The distance is wide on purpose. It keeps another part of the world out; it does not judge a
-- border town, and no place inside the country may be refused. Measured on 2026-12-31 against the
-- stored cities:
--
--   * Nigeria, a grid of 0.1 degrees and the border itself. The furthest place is on the border,
--     on the Mambilla plateau in Taraba, 250 km from the nearest city. The outline is a coarse
--     one, so the same was done half a degree further out all the way round: 306 km. The setting
--     is 350.
--   * Rwanda, a grid of 0.02 degrees over the whole rectangle around it: 86 km. The setting is 100.
--   * Every other country: 2,500 until it has a value of its own. The packs that are ready start
--     from one city or a few, and Cape Town is 1,262 km from Johannesburg. A country that opens
--     gets a measured value first (RB-08).
--
-- pgTAP 191 walks grids like these with the function below. Nothing is refused while the setting is
-- missing or is not a positive number, or while the country has no stored city.

INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('requests.place_max_km', NULL, '2500', false),
  ('requests.place_max_km', 'NG', '350', false),
  ('requests.place_max_km', 'RW', '100', false)
ON CONFLICT DO NOTHING;

-- Whether a pin may be a place of an errand of this country. Yes where there is nothing to measure
-- with: no pin, no stored city, no usable distance.
CREATE FUNCTION private.errand_place_accepted(p_country char(2), p_point extensions.geography)
RETURNS boolean
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_setting jsonb := private.remote_config_json('requests.place_max_km', p_country);
  v_max_km  numeric;
BEGIN
  IF p_point IS NULL OR jsonb_typeof(v_setting) IS DISTINCT FROM 'number' THEN
    RETURN true;
  END IF;
  -- 20,100 km is past the far side of the Earth: a larger number says no more, and one that a
  -- double cannot hold would stop every errand of the country.
  v_max_km := least((v_setting #>> '{}')::numeric, 20100);
  IF v_max_km <= 0 THEN
    RETURN true;
  END IF;
  RETURN EXISTS (SELECT 1 FROM public.cities c
                 WHERE c.country_code = p_country
                   AND extensions.ST_DWithin(c.center, p_point, v_max_km * 1000))
    OR NOT EXISTS (SELECT 1 FROM public.cities c
                   WHERE c.country_code = p_country AND c.center IS NOT NULL);
END $$;
REVOKE ALL ON FUNCTION private.errand_place_accepted(char, extensions.geography)
  FROM PUBLIC, anon, authenticated, service_role;

-- Replaced whole. Otherwise the 20261222120100 definition.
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

  IF NOT private.errand_place_accepted(v_request.country_code, v_request.pickup_point) THEN
    RAISE EXCEPTION 'ERR_PLACE_OUTSIDE_COUNTRY' USING ERRCODE = 'P0001', DETAIL = 'pickup';
  END IF;
  IF NOT private.errand_place_accepted(v_request.country_code, v_request.destination_point) THEN
    RAISE EXCEPTION 'ERR_PLACE_OUTSIDE_COUNTRY' USING ERRCODE = 'P0001', DETAIL = 'destination';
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

-- Replaced whole. Otherwise the 20261218150400 definition.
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
  v_pickup   extensions.geography(Point, 4326);
  v_drop     extensions.geography(Point, 4326);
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

  IF p_pickup_lat IS NOT NULL AND p_pickup_lng IS NOT NULL THEN
    v_pickup := extensions.ST_SetSRID(extensions.ST_MakePoint(p_pickup_lng, p_pickup_lat), 4326)::extensions.geography;
  END IF;
  IF p_destination_lat IS NOT NULL AND p_destination_lng IS NOT NULL THEN
    v_drop := extensions.ST_SetSRID(extensions.ST_MakePoint(p_destination_lng, p_destination_lat), 4326)::extensions.geography;
  END IF;
  -- Ask Suskii's card posts what it writes with the same tap, and nothing moves a pin once it is
  -- written. So the card hears it here; everybody else may save the draft and hears it on posting.
  IF p_created_via = 'concierge' THEN
    IF NOT private.errand_place_accepted(v_country, v_pickup) THEN
      RAISE EXCEPTION 'ERR_PLACE_OUTSIDE_COUNTRY' USING ERRCODE = 'P0001', DETAIL = 'pickup';
    END IF;
    IF NOT private.errand_place_accepted(v_country, v_drop) THEN
      RAISE EXCEPTION 'ERR_PLACE_OUTSIDE_COUNTRY' USING ERRCODE = 'P0001', DETAIL = 'destination';
    END IF;
  END IF;

  INSERT INTO public.requests (
    customer_id, country_code, city_id, category_id, is_custom_category, custom_category_label,
    description, urgency, pickup_label, pickup_landmark_note, pickup_point,
    destination_label, destination_landmark_note, destination_point,
    scheduled_at, preferred_price_minor, item_float_minor, declared_value_minor,
    currency, created_via)
  VALUES (
    v_uid, v_country, v_city, v_category, p_is_custom_category, p_custom_category_label,
    p_description, p_urgency, p_pickup_label, p_pickup_landmark_note, v_pickup,
    p_destination_label, p_destination_landmark_note, v_drop,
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
