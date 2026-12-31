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
