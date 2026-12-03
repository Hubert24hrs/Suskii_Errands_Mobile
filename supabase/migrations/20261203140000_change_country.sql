-- A person's country follows them when they travel (owner, 2026-12-03).
--
-- `set_initial_country` chose the country once and refused every later answer, so a tester who
-- signed up in Nigeria and flew to Kigali stayed a Nigerian customer: Nigerian prices, providers
-- and currency, and Meet refused their area, because `meet_set_area` accepts only an area in the
-- profile's own country (ERR_LOCATION_UNAVAILABLE). Somebody in Rwanda whose phone was placed in
-- Nigeria at sign-up hit the same wall on the "Your area" step.
--
-- `change_my_country` moves the profile to another open country. It refuses while the person is
-- part of something still in progress in the old one (a request with a provider, a job, an open
-- offer), because a job is priced, paid and supervised in the country it was agreed in. Drafts do
-- not block: a draft keeps the country it was written in. Meet goes with the person: the old
-- area is cleared (an area in another country is nobody's neighbourhood), cached decks go, and a
-- profile that was visible is shown again on its first activation in the new country, while a
-- profile its owner hid stays hidden.
--
-- `country_at_point` answers which open country a GPS point is in, from the nearest city of an
-- open country within the same 1,000 km `meet_set_area` uses. The app asks it when it already
-- holds a position (the Meet area, "Use my location") so a phone whose SIM says one thing and
-- whose GPS says another is still offered the right country.

CREATE FUNCTION public.country_at_point(p_lat double precision, p_lng double precision)
RETURNS char(2)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_point   extensions.geography;
  v_country char(2);
BEGIN
  PERFORM private.require_user();
  IF p_lat IS NULL OR p_lng IS NULL OR p_lat NOT BETWEEN -90 AND 90
     OR p_lng NOT BETWEEN -180 AND 180 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_point := extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326)::extensions.geography;
  SELECT ci.country_code INTO v_country
  FROM public.cities ci
  JOIN public.countries co ON co.code = ci.country_code AND co.status IN ('beta', 'live')
  WHERE ci.center IS NOT NULL
    AND extensions.ST_DWithin(ci.center, v_point, 1000000)
  ORDER BY extensions.ST_Distance(ci.center, v_point), ci.code
  LIMIT 1;
  RETURN v_country;
END $$;

CREATE FUNCTION public.change_my_country(p_idempotency_key text, p_country_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_profile  public.profiles%ROWTYPE;
  v_country  char(2);
  v_language text;
  v_claim    jsonb;
  v_result   jsonb;
  v_meet     public.meet_profiles%ROWTYPE;
BEGIN
  SELECT c.code INTO v_country FROM public.countries c
  WHERE c.code = upper(btrim(p_country_code)) AND c.status IN ('beta', 'live');
  IF v_country IS NULL THEN
    RAISE EXCEPTION 'ERR_COUNTRY_NOT_SUPPORTED' USING ERRCODE = 'P0001';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'change_my_country',
    jsonb_build_object('country_code', v_country));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT * INTO v_profile FROM public.profiles p WHERE p.user_id = v_uid FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF v_profile.country_code IS DISTINCT FROM v_country THEN
    -- Anything already under way stays in the country it began in.
    IF EXISTS (
         SELECT 1 FROM public.requests r
         WHERE r.customer_id = v_uid
           AND r.status NOT IN ('draft', 'confirmed', 'settlement_pending', 'settled', 'closed',
                                'cancelled', 'expired', 'refunded'))
       OR EXISTS (
         SELECT 1 FROM public.jobs j JOIN public.requests r ON r.id = j.request_id
         WHERE (j.provider_id = v_uid OR j.worker_id = v_uid)
           AND r.status NOT IN ('confirmed', 'settlement_pending', 'settled', 'closed',
                                'cancelled', 'expired', 'refunded'))
       OR EXISTS (
         SELECT 1 FROM public.offers o
         WHERE o.provider_id = v_uid AND o.status IN ('pending', 'countered')) THEN
      RAISE EXCEPTION 'ERR_COUNTRY_CHANGE_BLOCKED' USING ERRCODE = 'P0001';
    END IF;

    SELECT l INTO v_language
    FROM public.countries c, unnest(c.supported_languages) AS l
    WHERE c.code = v_country AND l = v_profile.language;

    UPDATE public.profiles p
    SET country_code = v_country,
        language = coalesce(v_language,
                            (SELECT c.default_language FROM public.countries c
                             WHERE c.code = v_country),
                            'en'),
        version = p.version + 1
    WHERE p.user_id = v_uid;

    SELECT * INTO v_meet FROM public.meet_profiles mp WHERE mp.user_id = v_uid FOR UPDATE;
    IF FOUND THEN
      UPDATE public.meet_profiles mp
      SET country_code = v_country,
          area_geohash = NULL, area_point = NULL, area_set_at = NULL, area_city_code = NULL,
          -- A visible profile is shown again when it first activates in the new country
          -- (meet_refresh_profile); one its owner hid keeps its newcomer mark and stays hidden.
          newcomer_until = CASE WHEN mp.discoverable THEN NULL ELSE mp.newcomer_until END
      WHERE mp.id = v_meet.id;
      PERFORM private.meet_refresh_profile(v_meet.id);
      DELETE FROM public.meet_daily_sets ds WHERE ds.user_id = v_uid;
    END IF;

    PERFORM private.audit_write('profile.change_country', 'public.profiles', v_uid::text,
      jsonb_build_object('country_code', v_profile.country_code),
      jsonb_build_object('country_code', v_country), NULL);
  END IF;

  v_result := jsonb_build_object('country_code', v_country,
                                 'changed', v_profile.country_code IS DISTINCT FROM v_country);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

REVOKE ALL ON FUNCTION public.country_at_point(double precision, double precision)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.country_at_point(double precision, double precision)
  TO authenticated;
REVOKE ALL ON FUNCTION public.change_my_country(text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.change_my_country(text, text) TO authenticated;
