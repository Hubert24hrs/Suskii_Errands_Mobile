-- Meet-ups name people by their Meet name.
--
-- Both functions below read `profiles.display_name`, the errands name, which predates Meet v5's
-- separate identity. Found on staging 2026-12-11: a member whose errands name is empty joined an
-- event and appeared in "Who's going" as a blank chip, while their Meet profile is called Tobi.
-- The same read also put a member's errands name in front of Meet strangers when they chose a
-- different name for Meet, which is the point of having one.
--
-- The Meet name wins whenever the person has a Meet profile; the errands first name stays only
-- for someone without one, which is what these functions returned before. Signatures, return
-- types and grants are unchanged.

CREATE OR REPLACE FUNCTION private.meetup_rows(p_uid uuid, p_lat double precision, p_lng double precision)
RETURNS TABLE (id uuid, title text, description text, topic public.meetup_topic, venue_name text,
               venue_lat double precision, venue_lng double precision, starts_at timestamptz,
               ends_at timestamptz, capacity integer, attendee_count integer,
               status public.meetup_status, host_first_name text, is_host boolean,
               is_attending boolean, distance_km numeric)
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT m.id, m.title, m.description, m.topic, m.venue_name,
         extensions.ST_Y(m.venue_point::extensions.geometry),
         extensions.ST_X(m.venue_point::extensions.geometry),
         m.starts_at, m.ends_at, m.capacity::integer,
         (SELECT count(*)::integer FROM public.meetup_attendees a WHERE a.meetup_id = m.id),
         m.status,
         COALESCE(hm.first_name, private.first_name(hp.display_name)),
         m.host_id = p_uid,
         EXISTS (SELECT 1 FROM public.meetup_attendees a
                 WHERE a.meetup_id = m.id AND a.user_id = p_uid),
         CASE WHEN p_lat IS NULL OR p_lng IS NULL THEN NULL
              ELSE round((extensions.ST_Distance(m.venue_point,
                     extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326)
                       ::extensions.geography) / 1000)::numeric, 1) END
  FROM public.meetups m
  JOIN public.profiles hp ON hp.user_id = m.host_id
  LEFT JOIN public.meet_profiles hm ON hm.user_id = m.host_id
  WHERE private.meetup_visible_to(m, p_uid,
          (SELECT p.country_code FROM public.profiles p WHERE p.user_id = p_uid));
$$;

CREATE OR REPLACE FUNCTION public.meetup_attendees(p_meetup_id uuid)
RETURNS TABLE (first_name text, is_host boolean, joined_at timestamptz)
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  IF NOT EXISTS (SELECT 1 FROM private.meetup_rows(v_uid, NULL, NULL) r
                 WHERE r.id = p_meetup_id AND (r.is_host OR r.is_attending)) THEN
    RAISE EXCEPTION 'ERR_MEETUP_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  RETURN QUERY
  SELECT COALESCE(mp.first_name, private.first_name(p.display_name)), true, m.created_at
  FROM public.meetups m
  JOIN public.profiles p ON p.user_id = m.host_id
  LEFT JOIN public.meet_profiles mp ON mp.user_id = m.host_id
  WHERE m.id = p_meetup_id
  UNION ALL
  (SELECT COALESCE(mp.first_name, private.first_name(p.display_name)), false, a.joined_at
   FROM public.meetup_attendees a
   JOIN public.profiles p ON p.user_id = a.user_id
   LEFT JOIN public.meet_profiles mp ON mp.user_id = a.user_id
   WHERE a.meetup_id = p_meetup_id
     AND NOT private.is_blocked_pair(a.user_id, v_uid)
   ORDER BY a.joined_at);
END $$;
