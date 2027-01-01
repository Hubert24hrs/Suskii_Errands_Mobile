-- Well lit and sharp pictures, part 1: the settings, and counting what the server measures (ADR-0073).
--
-- The rule is "well lit and sharp" and never "bright on average": light is what the brightest 1 % of
-- the whole picture reaches, so it says how much light there was and not how light a face is.
--
--   photos.quality                   for every picture a person takes or picks, on the phone and on
--                                    the website, before the upload. Client-visible, so it arrives
--                                    with `get_bootstrap` under `remote_config`; an app that cannot
--                                    read it uses its own copy of the same numbers.
--     mode         `off`: nothing is measured. `hint`: a sentence, and the picture can be used.
--                  `ask`: as `hint`, and in Meet a picture under `sharp_ask` is asked for again.
--     sharp_ask    asked for again below this sharpness (Meet only).
--     sharp_hint   a hint below this sharpness.
--     light_ask    counted as "would be asked for again" below this light. Nothing is asked: real
--                  photos have to be measured first.
--     light_hint   a hint below this light.
--     white_hint   a hint when more than this many percent of the picture are white.
--   meet.photos.quality_checks       what the server does itself, for Meet's photos; a country row
--                                    over the global one. Only the value true switches something on.
--     count_light  the media worker measures the light on the small copy; it is counted.
--     ask_blur     it also asks Google how blurred the largest face is, for profile photos; counted.
--     refuse_blur  a profile photo Google calls very likely blurred is sent back (20261231100200).
--                  It needs the answer, so it does nothing while `ask_blur` is off.
--   meet.photos.ask_person_per_day   how many of a member's photos a day go to a person because they
--                                    asked for one (20261231100100) or because the photo was very
--                                    blurred again (20261231100200). Six, as many as a profile holds.
INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('photos.quality', NULL,
   '{"mode": "ask", "sharp_ask": 12, "sharp_hint": 20, "light_ask": 90, "light_hint": 130, "white_hint": 30}',
   true),
  ('meet.photos.quality_checks', NULL,
   '{"count_light": true, "ask_blur": false, "refuse_blur": false}', false),
  ('meet.photos.ask_person_per_day', NULL, '6', false)
ON CONFLICT (key, country_code) DO NOTHING;

-- A setting that is missing or is anything but true reads as off, and never as an error: this is
-- asked about every photo.
CREATE FUNCTION private.meet_photo_check_on(p_switch text, p_country char(2))
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce(private.remote_config_json('meet.photos.quality_checks', p_country) -> p_switch
                    = 'true'::jsonb, false);
$$;

-- ---------------------------------------------------------------------------
-- What the light of a photo means, by the limits the apps of that country were given: the same row
-- `get_bootstrap` picks. A limit that is missing or no number is the shipped one.
--   light   the value from 0 to 255 that the brightest 1 % of the small copy reach
--   white   how many percent of it are at 250 or more
-- NULL when nothing was to be measured. `would_ask` changes nothing for the photo.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_photo_light(p_quality jsonb, p_country char(2))
RETURNS text
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  WITH setting (value) AS (
    SELECT (SELECT rc.value FROM public.remote_config rc
            WHERE rc.key = 'photos.quality' AND rc.client_visible
              AND (rc.country_code IS NULL OR rc.country_code = p_country)
            ORDER BY rc.country_code NULLS LAST LIMIT 1)
  ), limits AS (
    SELECT CASE WHEN jsonb_typeof(s.value -> 'light_ask') = 'number'
                THEN (s.value ->> 'light_ask')::numeric ELSE 90 END AS light_ask,
           CASE WHEN jsonb_typeof(s.value -> 'light_hint') = 'number'
                THEN (s.value ->> 'light_hint')::numeric ELSE 130 END AS light_hint,
           CASE WHEN jsonb_typeof(s.value -> 'white_hint') = 'number'
                THEN (s.value ->> 'white_hint')::numeric ELSE 30 END AS white_hint
    FROM setting s
  ), seen AS (
    SELECT CASE WHEN jsonb_typeof(p_quality -> 'light') = 'number'
                THEN (p_quality ->> 'light')::numeric END AS light,
           CASE WHEN jsonb_typeof(p_quality -> 'white') = 'number'
                THEN (p_quality ->> 'white')::numeric END AS white
  )
  SELECT CASE WHEN NOT coalesce(p_quality ? 'light', false) THEN NULL
              WHEN seen.light IS NULL OR seen.white IS NULL THEN 'not_measured'
              WHEN seen.light < limits.light_ask THEN 'would_ask'
              WHEN seen.light < limits.light_hint THEN 'hint'
              WHEN seen.white > limits.white_hint THEN 'bright'
              ELSE 'fine' END
  FROM seen CROSS JOIN limits;
$$;

-- ---------------------------------------------------------------------------
-- How many photos came out how. A day, the version of the app that sent them, a result and a number:
-- no person, no photo, no picture and nothing about a face.
-- ---------------------------------------------------------------------------
CREATE TABLE private.meet_photo_quality_counts (
  day         date NOT NULL,
  app_version text NOT NULL
              CHECK (app_version ~ '^([0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}|unknown)$'),
  measure     text NOT NULL,
  result      text NOT NULL,
  photos      integer NOT NULL DEFAULT 1 CHECK (photos > 0),
  PRIMARY KEY (day, app_version, measure, result),
  CONSTRAINT meet_photo_quality_counts_result CHECK (
    (measure = 'light' AND result IN ('fine', 'hint', 'would_ask', 'bright', 'not_measured'))
    -- Google's own levels for the largest face; no face in it; no answer.
    OR (measure = 'blur' AND result IN ('very_unlikely', 'unlikely', 'possible', 'likely',
                                        'very_likely', 'unknown', 'no_face', 'no_answer')))
);
ALTER TABLE private.meet_photo_quality_counts ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.meet_photo_quality_counts FORCE ROW LEVEL SECURITY;
REVOKE ALL ON private.meet_photo_quality_counts FROM PUBLIC, anon, authenticated, service_role;

-- Called last, when the photo is decided and everything about it is written: it must not hold the
-- shared rows longer than it takes to count, and whatever goes wrong here is not the photo's problem.
-- Both measures are counted in one order, so two photos at once cannot wait for each other.
CREATE FUNCTION private.meet_count_photo_quality(p_user uuid, p_country char(2), p_quality jsonb)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_version text;
BEGIN
  IF jsonb_typeof(p_quality) IS DISTINCT FROM 'object' THEN
    RETURN;
  END IF;
  -- The version of the device last seen, its three numbers only. The person's app writes it.
  SELECT substring(d.app_version FROM '^([0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3})(?:[^0-9].*)?$')
  INTO v_version
  FROM public.user_devices d
  WHERE d.user_id = p_user
  ORDER BY d.last_seen_at DESC
  LIMIT 1;
  INSERT INTO private.meet_photo_quality_counts AS c (day, app_version, measure, result)
  SELECT (now() AT TIME ZONE 'UTC')::date, coalesce(v_version, 'unknown'), x.measure, x.result
  FROM (VALUES
    -- A word nobody knows here is no answer, and does not cost the light its count.
    ('blur', CASE WHEN p_quality ->> 'blur' IN ('VERY_UNLIKELY', 'UNLIKELY', 'POSSIBLE', 'LIKELY',
                                                'VERY_LIKELY', 'UNKNOWN', 'NO_FACE')
                  THEN lower(p_quality ->> 'blur')
                  WHEN p_quality ? 'blur' THEN 'no_answer' END),
    ('light', private.meet_photo_light(p_quality, p_country))) x (measure, result)
  WHERE x.result IS NOT NULL
  ORDER BY x.measure
  ON CONFLICT (day, app_version, measure, result) DO UPDATE SET photos = c.photos + 1;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'photo quality not counted: %', SQLSTATE;
END $$;

-- ---------------------------------------------------------------------------
-- What the worker asks before it fetches a photo, restated whole from 20261222140000 (its only
-- definition) with `measure`: what it may measure about this one. A worker that does not know the key
-- measures nothing, and so does one that is not given it. Google is asked about a face only for a
-- profile photo: nothing else could be sent back for it.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_media_waiting(p_kind text, p_id uuid)
RETURNS jsonb
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_waiting boolean;
  v_stored  boolean;
  v_uploads text[];
  v_country char(2);
BEGIN
  IF p_kind IS NULL OR p_kind NOT IN ('photo', 'status') OR p_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  IF p_kind = 'photo' THEN
    SELECT ph.status = 'processing', ph.media_path IS NOT NULL,
           ARRAY[ph.inbox_path, ph.thumb_inbox_path], mp.country_code
    INTO v_waiting, v_stored, v_uploads, v_country
    FROM public.meet_photos ph JOIN public.meet_profiles mp ON mp.id = ph.profile_id
    WHERE ph.id = p_id;
  ELSE
    SELECT s.state = 'processing' AND s.expires_at > now(), s.media_path IS NOT NULL,
           ARRAY[s.inbox_path, s.thumb_inbox_path], mp.country_code
    INTO v_waiting, v_stored, v_uploads, v_country
    FROM public.meet_statuses s JOIN public.meet_profiles mp ON mp.id = s.profile_id
    WHERE s.id = p_id AND s.kind = 'photo';
  END IF;
  -- No row at all: its owner deleted the profile.
  RETURN jsonb_build_object('waiting', coalesce(v_waiting, false), 'stored', coalesce(v_stored, false),
    'bytes', (SELECT CASE WHEN count(o.metadata ->> 'size') = 2 THEN sum((o.metadata ->> 'size')::bigint) END
              FROM storage.objects o WHERE o.bucket_id = 'meet-inbox' AND o.name = ANY (v_uploads)),
    'measure', jsonb_build_object(
      'light', private.meet_photo_check_on('count_light', v_country),
      'blur', p_kind = 'photo' AND private.meet_photo_check_on('ask_blur', v_country)));
END $$;

REVOKE ALL ON FUNCTION
  private.meet_photo_check_on(text, char),
  private.meet_photo_light(jsonb, char),
  private.meet_count_photo_quality(uuid, char, jsonb)
FROM PUBLIC, anon, authenticated, service_role;
