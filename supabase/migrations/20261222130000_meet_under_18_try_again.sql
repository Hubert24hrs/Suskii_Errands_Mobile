-- Somebody who types an under-18 date at the Meet check-in is told they are not 18 yet, and that
-- is all that happens to them (owner, 2026-12-22). Until now the date also barred every phone they
-- used for a year, for whoever used that phone next: a parent, a brother, the person who bought it.
--
--   the phones     `meet_check_in` no longer lists them in `meet_age_refusal_devices`, and
--                  `private.meet_device_refused` no longer bars a phone because a refused account
--                  uses it. The rows earlier refusals wrote are deleted here. Two bars stay: the
--                  phones of a suspended account (`meet_banned_devices`), and the ones staff barred
--                  on evidence (`admin_meet_correct_birth_date` to a date under 18), until they expire.
--   the account    stays out of Meet and of every meet-up while its own row says `refused_minor`.
--                  After `meet.retention.age_refusal_retry_days` (30, never less than one)
--                  `meet_get_state` answers `none` and a new check-in is judged afresh, replacing the
--                  old row. Until then any date answers `refused` and changes nothing. The wait being
--                  over opens nothing by itself.
--   staff          A refusal staff recorded on evidence is not undone by typing another date: only
--                  another correction lifts it, as before. Holds, under-18 reports, suspensions and
--                  bans are as they were.
--   meet-ups       `create_meetup` and `join_meetup` already refuse a refused account. `list_meetups`
--                  now does too, and `get_meetup` answers it only for a meet-up it hosts or is going
--                  to, so that it can still leave or call it off.

UPDATE public.remote_config
SET value = '{"age_refusal_retry_days": 30}'::jsonb || value
WHERE key = 'meet.retention' AND country_code IS NULL;

-- The phones listed because somebody typed a date (`self_declared`), except one that staff found
-- another under-18 account on. The table names no account, so a phone's accounts are found through
-- `user_devices`, whose rows outlive even an erasure.
DELETE FROM public.meet_age_refusal_devices r
WHERE EXISTS (SELECT 1 FROM public.user_devices d
              JOIN public.meet_eligibility e ON e.user_id = d.user_id
              WHERE d.device_fingerprint_hash = r.device_fingerprint_hash
                AND e.status = 'refused_minor' AND e.method = 'self_declared')
  AND NOT EXISTS (SELECT 1 FROM public.user_devices d
                  JOIN public.meet_eligibility e ON e.user_id = d.user_id
                  WHERE d.device_fingerprint_hash = r.device_fingerprint_hash
                    AND e.status = 'refused_minor' AND e.method <> 'self_declared');

-- Whether an under-18 refusal may be tried again. Counted from `attested_at`, which is when the
-- date was given and which nothing updates; `updated_at` moves with every touch of the row.
CREATE FUNCTION private.meet_age_refusal_lapsed(p_row public.meet_eligibility)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce(
    p_row.status = 'refused_minor' AND p_row.method = 'self_declared'
      AND p_row.attested_at <= now() - make_interval(
            days => private.meet_retention_days('age_refusal_retry_days', 30)), false);
$$;

-- An account Meet turned away for its age, or whose check-in was withdrawn, whether or not it may
-- try again. The account's own row and nothing else: the meet-up lists must not tell somebody that
-- they are on hold, or that their phone is barred.
CREATE FUNCTION private.meet_account_refused(p_user uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.meet_eligibility e
                 WHERE e.user_id = p_user AND e.status IN ('refused_minor', 'revoked'));
$$;

REVOKE ALL ON FUNCTION private.meet_age_refusal_lapsed(public.meet_eligibility),
                       private.meet_account_refused(uuid)
  FROM PUBLIC, anon, authenticated;

-- Restated whole from 20261126120300 without its second limb, the phones a refused account uses.
CREATE OR REPLACE FUNCTION private.meet_device_refused(p_user uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.user_devices d
    JOIN public.meet_age_refusal_devices r ON r.device_fingerprint_hash = d.device_fingerprint_hash
    WHERE d.user_id = p_user AND r.expires_at > now())
  OR EXISTS (
    SELECT 1 FROM public.user_devices d
    JOIN public.meet_banned_devices b ON b.device_fingerprint_hash = d.device_fingerprint_hash
    JOIN public.meet_suspensions s ON s.id = b.suspension_id
    WHERE d.user_id = p_user AND s.user_id <> p_user AND s.lifted_at IS NULL
      AND (b.expires_at IS NULL OR b.expires_at > now()));
$$;

-- Restated whole from 20261126120200. The answers, each recorded with the key and none raised, so
-- that what they record survives (D24):
--   eligible      an adult's date: the date, the guidelines and a `meet_terms` consent;
--   refused       an under-18 date, and any date from that account until it may try again;
--   unavailable   everything else that keeps somebody out, on purpose without saying which: a phone
--                 staff barred, one that failed integrity, a check-in that was withdrawn.
-- An under-18 date is recorded whatever the phone, and a phone that answers `unavailable` answers
-- it for every date, so trying dates there teaches nothing.
CREATE OR REPLACE FUNCTION public.meet_check_in(
  p_idempotency_key text, p_birth_date date, p_guidelines_version integer)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_country char(2);
  v_today   date;
  v_age     integer;
  v_claim   jsonb;
  v_elig    public.meet_eligibility%ROWTYPE;
  v_quiet   boolean;
  v_result  jsonb;
BEGIN
  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = v_uid;
  IF NOT private.meet_flag_on('meet.v5', v_uid, v_country) THEN
    RAISE EXCEPTION 'ERR_FEATURE_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;
  IF v_country IS NULL THEN
    RAISE EXCEPTION 'ERR_COUNTRY_NOT_SET' USING ERRCODE = 'P0001';
  END IF;
  IF p_birth_date IS NULL OR NOT isfinite(p_birth_date) OR p_guidelines_version IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_today := private.meet_local_today(v_uid);
  v_age := private.meet_age_on(p_birth_date, v_today);
  -- A date in the future, or an age over 99 (the oldest a discovery preference can name).
  IF p_birth_date > v_today OR v_age > 99 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  IF p_guidelines_version <> private.meet_guidelines_version() THEN
    RAISE EXCEPTION 'ERR_MEET_GUIDELINES_OUTDATED' USING ERRCODE = 'P0001';
  END IF;

  -- Never the date: the key's request hash is kept for a day, and a hash of a date is the date.
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_check_in',
    jsonb_build_object('adult', v_age >= private.meet_min_age(),
                       'guidelines_version', p_guidelines_version));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended('meet_check_in:' || v_uid::text, 0));
  SELECT * INTO v_elig FROM public.meet_eligibility e WHERE e.user_id = v_uid;
  IF v_elig.status = 'eligible' THEN
    RAISE EXCEPTION 'ERR_MEET_AGE_ALREADY_SET' USING ERRCODE = 'P0001';
  END IF;

  v_quiet := private.meet_device_refused(v_uid) OR private.meet_integrity_failed(v_uid);
  IF v_elig.status IS NOT NULL AND NOT private.meet_age_refusal_lapsed(v_elig) THEN
    PERFORM private.meet_note_safety_event(v_uid, 'age_refused', 'check_in', '{}'::text[]);
    v_result := jsonb_build_object(
      'status', CASE WHEN v_elig.status = 'refused_minor' AND NOT v_quiet THEN 'refused'
                     ELSE 'unavailable' END,
      'age', NULL);
  ELSIF v_age < private.meet_min_age() THEN
    DELETE FROM public.meet_eligibility e WHERE e.user_id = v_uid;
    INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
    VALUES (v_uid, 'refused_minor', NULL, p_guidelines_version);
    PERFORM private.meet_note_safety_event(v_uid, 'age_refused', 'check_in', '{}'::text[]);
    v_result := jsonb_build_object('status', CASE WHEN v_quiet THEN 'unavailable' ELSE 'refused' END,
                                   'age', NULL);
  ELSIF v_quiet THEN
    PERFORM private.meet_note_safety_event(v_uid, 'device_refused', 'check_in', '{}'::text[]);
    v_result := jsonb_build_object('status', 'unavailable', 'age', NULL);
  ELSE
    DELETE FROM public.meet_eligibility e WHERE e.user_id = v_uid;
    INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
    VALUES (v_uid, 'eligible', p_birth_date, p_guidelines_version);
    PERFORM private.meet_record_consent(v_uid, 'meet_terms'::public.consent_kind,
      (private.meet_guidelines_document(v_uid, v_country, p_guidelines_version)).id);
    v_result := jsonb_build_object('status', 'eligible', 'age', v_age);
  END IF;

  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- Restated whole from 20261206140000: a refusal that may be tried again reads as no check-in at all.
CREATE OR REPLACE FUNCTION public.meet_get_state()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_country  char(2);
  v_elig     public.meet_eligibility%ROWTYPE;
  v_profile  public.meet_profiles%ROWTYPE;
  v_required integer := private.meet_guidelines_version();
  v_safety   jsonb;
BEGIN
  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = v_uid;
  IF NOT private.meet_flag_on('meet.v5', v_uid, v_country) THEN
    RETURN jsonb_build_object('v5', false, 'features', '[]'::jsonb, 'eligibility', NULL,
      'guidelines', NULL, 'profile', NULL, 'restrictions', '[]'::jsonb, 'suspension', NULL,
      'unread', NULL);
  END IF;
  IF v_country IS NULL THEN
    RAISE EXCEPTION 'ERR_COUNTRY_NOT_SET' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_elig FROM public.meet_eligibility e WHERE e.user_id = v_uid;
  IF private.meet_age_refusal_lapsed(v_elig) THEN
    v_elig := NULL;
  END IF;
  SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  v_safety := private.meet_state_safety(v_uid);
  RETURN jsonb_build_object(
    'v5', true,
    'features', (SELECT coalesce(jsonb_agg(f.name ORDER BY f.n), '[]'::jsonb)
                 FROM unnest(ARRAY['discovery', 'nearby', 'chat', 'statuses', 'games',
                                   'photo_verification', 'vip']) WITH ORDINALITY f (name, n)
                 WHERE private.meet_flag_on('meet.' || f.name, v_uid, v_country)),
    'eligibility', CASE
      WHEN v_elig.status = 'refused_minor' THEN 'refused'
      WHEN v_elig.status = 'revoked' OR private.meet_device_refused(v_uid) THEN 'unavailable'
      WHEN v_elig.status = 'eligible' THEN 'eligible'
      ELSE 'none' END,
    'guidelines', jsonb_build_object(
      'required_version', v_required,
      'accepted_version', v_elig.guidelines_version,
      'url', (private.meet_guidelines_document(v_uid, v_country, v_required)).url),
    'profile', CASE WHEN v_profile.id IS NULL THEN NULL ELSE jsonb_build_object(
      'id', v_profile.id,
      'status', v_profile.status,
      'discoverable', v_profile.discoverable,
      'paused', v_profile.paused_at IS NOT NULL,
      'verified', v_profile.photo_verified_at IS NOT NULL,
      'held', v_profile.text_moderation = 'held'
              OR (v_profile.hold_reason IS NOT NULL
                  AND v_profile.hold_reason NOT IN ('child_safety_report', 'underage_report',
                                                    'report_threshold')),
      'completeness', private.meet_profile_completeness(v_profile.id)) END,
    'restrictions', coalesce(v_safety -> 'restrictions', '[]'::jsonb),
    'suspension', v_safety -> 'suspension',
    'unread', private.meet_state_unread(v_profile.id));
END $$;

-- Restated whole from 20261024120100 with the refusal.
CREATE OR REPLACE FUNCTION public.list_meetups(
  p_lat double precision DEFAULT NULL, p_lng double precision DEFAULT NULL,
  p_radius_km integer DEFAULT 50, p_topic public.meetup_topic DEFAULT NULL,
  p_limit integer DEFAULT 50)
RETURNS TABLE (id uuid, title text, description text, topic public.meetup_topic, venue_name text,
               venue_lat double precision, venue_lng double precision, starts_at timestamptz,
               ends_at timestamptz, capacity integer, attendee_count integer,
               status public.meetup_status, host_first_name text, is_host boolean,
               is_attending boolean, distance_km numeric)
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  PERFORM private.require_profile_country(v_uid);
  IF private.meet_account_refused(v_uid) THEN
    RAISE EXCEPTION 'ERR_MEET_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;
  RETURN QUERY
  SELECT r.* FROM private.meetup_rows(v_uid, p_lat, p_lng) r
  WHERE r.status = 'published' AND r.ends_at > now()
    AND (p_topic IS NULL OR r.topic = p_topic)
    AND (r.distance_km IS NULL
         OR r.distance_km <= least(greatest(coalesce(p_radius_km, 50), 1), 500))
  ORDER BY r.starts_at, r.distance_km NULLS LAST, r.id
  LIMIT least(greatest(coalesce(p_limit, 50), 1), 100);
END $$;

-- Restated whole from 20261024120100: a refused account opens only a meet-up it has a part in.
CREATE OR REPLACE FUNCTION public.get_meetup(p_meetup_id uuid)
RETURNS TABLE (id uuid, title text, description text, topic public.meetup_topic, venue_name text,
               venue_lat double precision, venue_lng double precision, starts_at timestamptz,
               ends_at timestamptz, capacity integer, attendee_count integer,
               status public.meetup_status, host_first_name text, is_host boolean,
               is_attending boolean, distance_km numeric)
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  RETURN QUERY
  SELECT r.* FROM private.meetup_rows(v_uid, NULL, NULL) r
  WHERE r.id = p_meetup_id
    AND (r.is_host OR r.is_attending OR NOT private.meet_account_refused(v_uid));
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_MEETUP_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
END $$;
