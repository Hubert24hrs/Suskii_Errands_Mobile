-- M18 and M19 (fix round 2026-12-22).
--
-- M18. Somebody who picked the wrong area while signing up to Meet could not correct it for six
-- hours. The limit is there for a member others can see: moving about is how somebody would work out
-- where another person is. It now starts when the profile first goes live. `newcomer_until` is that
-- mark: `private.meet_refresh_profile` writes it the first time and `change_my_country` clears it
-- with the area. A profile that was live and fell back to draft keeps the limit, or taking a photo
-- off would lift it. So does one somebody has matched, liked or winked at, whatever became of the
-- mark: it can still open those people, with the distance.
--
-- M19. The app adds `unread.requests` to its Chats badge and the server always answered 0.

-- Restated whole from 20261206170000 with one condition added to the limit.
CREATE OR REPLACE FUNCTION public.meet_set_area(
  p_idempotency_key text, p_lat double precision, p_lng double precision)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_profile public.meet_profiles%ROWTYPE;
  v_cell    text;
  v_centre  extensions.geography;
  v_city    public.cities%ROWTYPE;
  v_claim   jsonb;
  v_result  jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.v5', false);
  IF p_lat IS NULL OR p_lng IS NULL OR p_lat NOT BETWEEN -90 AND 90
     OR p_lng NOT BETWEEN -180 AND 180 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_cell := extensions.ST_GeoHash(
    extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326), 5);
  v_centre := extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(v_cell), 4326)::extensions.geography;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_set_area',
    jsonb_build_object('cell', v_cell));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = v_uid FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_MEET_PROFILE_INCOMPLETE' USING ERRCODE = 'P0001';
  END IF;
  IF NOT private.has_consent(v_uid, 'location'::public.consent_kind) THEN
    RAISE EXCEPTION 'ERR_CONSENT_REQUIRED' USING ERRCODE = 'P0001';
  END IF;
  IF (v_profile.status = 'active' OR v_profile.newcomer_until IS NOT NULL
      OR EXISTS (SELECT 1 FROM public.meet_matches m
                 WHERE v_profile.id IN (m.profile_low, m.profile_high))
      OR EXISTS (SELECT 1 FROM public.meet_swipes s WHERE s.to_profile_id = v_profile.id)
      OR EXISTS (SELECT 1 FROM public.meet_signals g WHERE g.to_profile_id = v_profile.id))
     AND v_profile.area_set_at > now() - make_interval(
       hours => greatest(coalesce((private.remote_config_json('meet.area.min_update_hours')
                                   #>> '{}')::integer, 6), 0)) THEN
    RAISE EXCEPTION 'ERR_MEET_RATE_LIMITED' USING ERRCODE = 'P0001';
  END IF;

  SELECT c.* INTO v_city FROM public.cities c
  WHERE c.center IS NOT NULL
  ORDER BY extensions.ST_Distance(c.center, v_centre), c.code
  LIMIT 1;
  IF v_city.country_code IS DISTINCT FROM v_profile.country_code
     OR extensions.ST_Distance(v_city.center, v_centre) > 1000000 THEN
    RAISE EXCEPTION 'ERR_LOCATION_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.meet_profiles mp
  SET area_geohash = v_cell, area_point = v_centre, area_city_code = v_city.code,
      distance_point = extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(extensions.ST_GeoHash(
        extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326), 6)), 4326)::extensions.geography,
      area_set_at = now()
  WHERE mp.id = v_profile.id;
  PERFORM private.meet_refresh_profile(v_profile.id);

  v_result := jsonb_build_object('area_label', v_city.name, 'city_code', v_city.code);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- Restated whole from 20261126120500 with the requests counted. The conditions and the cap are
-- those of `meet_reach_requests('inbox')`: one the inbox hides would never leave the badge.
CREATE OR REPLACE FUNCTION private.meet_state_unread(p_profile_id uuid)
RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'chats', (SELECT count(*)::integer
              FROM public.meet_conversation_members mine
              JOIN public.meet_conversations c ON c.id = mine.conversation_id
              WHERE mine.profile_id = me.id AND c.status = 'open'
                AND EXISTS (SELECT 1 FROM public.meet_messages m
                            WHERE m.conversation_id = c.id
                              AND m.id > mine.last_read_message_id
                              AND m.sender_profile_id IS DISTINCT FROM me.id
                              AND m.removed_at IS NULL)
                AND private.meet_reachable(me.id, CASE WHEN c.profile_low = me.id
                                                       THEN c.profile_high ELSE c.profile_low END,
                                           false)),
    'likes', (SELECT count(*)::integer
              FROM public.meet_swipes s
              JOIN public.meet_profiles f ON f.id = s.from_profile_id
              WHERE s.to_profile_id = me.id AND s.action = 'like' AND s.seen_by_target_at IS NULL
                AND f.status = 'active'
                AND private.meet_reachable(me.id, f.id, false)
                AND NOT EXISTS (SELECT 1 FROM public.meet_swipes r
                                WHERE r.from_profile_id = me.id
                                  AND r.to_profile_id = s.from_profile_id)),
    'matches', (SELECT count(*)::integer
                FROM public.meet_matches m
                JOIN public.meet_profiles o
                  ON o.id = CASE WHEN m.profile_low = me.id THEN m.profile_high ELSE m.profile_low END
                WHERE (m.profile_low = me.id OR m.profile_high = me.id)
                  AND m.status = 'pending' AND m.expires_at > now()
                  AND private.meet_reachable(me.id, o.id, false)),
    'requests', (SELECT count(*)::integer
                 FROM (SELECT 1 FROM public.meet_reach_requests r
                       WHERE r.to_profile_id = me.id AND r.status = 'pending' AND r.expires_at > now()
                         AND private.meet_may_view(me.id, r.from_profile_id)
                       LIMIT 100) q))
  FROM public.meet_profiles me
  WHERE me.id = p_profile_id;
$$;
