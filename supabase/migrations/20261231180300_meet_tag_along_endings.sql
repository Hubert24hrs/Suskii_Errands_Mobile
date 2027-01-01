-- Tag along: what ends one from outside (ADR-0071). Whoever made plans with somebody is told when that
-- person cannot keep them, whatever the reason, and never what the reason was: a suspension, a refusal,
-- a hold, another country, a deleted profile or account, or the end of their match. A pause, a lapsed
-- plan or a tick that has to be renewed end nothing that was agreed. A post whose time has passed ends
-- by itself, and is deleted some weeks later.
--
-- One thing beside it, because `change_my_country` is restated here anyway: somebody can change their
-- country three times a day, and the six hours between two areas of Meet go on through a change.

-- Somebody leaves: the posts they wrote are called off, their waiting requests are taken back without
-- a word, and where they were expected the author reads that they are not coming. `p_erasing` says
-- that the profile itself is deleted next.
CREATE FUNCTION private.meet_end_tag_alongs_of(p_profile uuid, p_erasing boolean DEFAULT false)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_post record;
BEGIN
  -- Where nobody can have begun there is nothing to end, and nothing to wait for either.
  IF NOT EXISTS (SELECT 1 FROM public.feature_flags f WHERE f.key = 'meet.tag_along' AND f.enabled)
     AND NOT EXISTS (SELECT 1 FROM public.meet_tag_alongs p WHERE p.status IN ('open', 'filled')) THEN
    RETURN;
  END IF;
  -- A profile that is deleted needs neither lock: the audit log has nothing about it, and what they
  -- are writing at this very moment goes with the profile, whose row the deletion waits for.
  IF NOT p_erasing THEN
    -- The audit log before the posts, because staff who decide a case about a post have written it
    -- down first (`private.audit_write` keeps this lock to the end), and most of what comes here
    -- writes it down last. The other way round the two would wait for each other.
    PERFORM pg_advisory_xact_lock(hashtextextended('audit.log', 0));
    -- What they are writing is waited for, and ends with the rest.
    PERFORM pg_advisory_xact_lock(hashtextextended('meet_tag_along:' || mp.user_id::text, 0))
    FROM public.meet_profiles mp WHERE mp.id = p_profile;
  END IF;
  FOR v_post IN
    SELECT p.id, p.profile_id FROM public.meet_tag_alongs p
    WHERE p.status IN ('open', 'filled')
      AND p.id IN (SELECT own.id FROM public.meet_tag_alongs own WHERE own.profile_id = p_profile
                   UNION ALL
                   SELECT r.tag_along_id FROM public.meet_tag_along_requests r
                   WHERE r.from_profile_id = p_profile AND r.status IN ('pending', 'accepted'))
    ORDER BY p.id
    FOR UPDATE
  LOOP
    IF v_post.profile_id = p_profile THEN
      PERFORM private.meet_call_off_tag_along(v_post.id);
    ELSE
      PERFORM private.meet_end_tag_along_request(r.id, false)
      FROM public.meet_tag_along_requests r
      WHERE r.tag_along_id = v_post.id AND r.from_profile_id = p_profile
        AND r.status IN ('pending', 'accepted');
    END IF;
  END LOOP;
END $$;

-- Two people had agreed to go together, and Meet keeps them apart now without having told either
-- (`meet_tag_along_agreed`): a hold, a phone it refuses. Whatever else keeps two people apart ends what
-- they had in the same step. Their pages say so already; here it is written down, and both are told that
-- it is off. Written down means for good: what is lifted later opens their posts again, and they can ask
-- each other anew. The whole question is a dozen lookups for each pair, so it is asked only where one of
-- the two is on hold or has a phone that Meet has refused once; CASE, because the planner takes the two
-- the other way round.
CREATE FUNCTION private.meet_end_parted_tag_alongs()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_request uuid;
  v_n       integer := 0;
BEGIN
  FOR v_request IN
    SELECT r.id FROM public.meet_tag_alongs p
    JOIN public.meet_tag_along_requests r ON r.tag_along_id = p.id AND r.status = 'accepted'
    JOIN public.meet_profiles a ON a.id = p.profile_id
    JOIN public.meet_profiles b ON b.id = r.from_profile_id
    WHERE p.status = 'filled' AND p.ends_at > now()
      AND CASE WHEN a.hold_reason IS NOT NULL OR b.hold_reason IS NOT NULL
                    OR EXISTS (SELECT 1 FROM public.user_devices d
                               WHERE d.user_id IN (a.user_id, b.user_id)
                                 AND (d.device_fingerprint_hash IN (
                                        SELECT x.device_fingerprint_hash FROM public.meet_age_refusal_devices x)
                                      OR d.device_fingerprint_hash IN (
                                        SELECT x.device_fingerprint_hash FROM public.meet_banned_devices x)))
               THEN NOT private.meet_tag_along_agreed(p, p.profile_id, r.from_profile_id)
               ELSE false END
    ORDER BY p.id
    LIMIT 1000
    FOR UPDATE OF p SKIP LOCKED
  LOOP
    PERFORM private.meet_end_tag_along_request(v_request, NULL);
    v_n := v_n + 1;
  END LOOP;
  RETURN v_n;
END $$;

-- An open post that has begun without anybody, and every post whose end has passed.
CREATE FUNCTION private.meet_end_past_tag_alongs()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_post uuid;
  v_n    integer := 0;
BEGIN
  FOR v_post IN
    SELECT p.id FROM public.meet_tag_alongs p
    WHERE p.status IN ('open', 'filled') AND p.starts_at <= now()
      AND (p.status = 'open' OR p.ends_at <= now())
    ORDER BY p.id
    LIMIT 1000
    FOR UPDATE SKIP LOCKED
  LOOP
    PERFORM private.meet_close_tag_along(v_post);
    v_n := v_n + 1;
  END LOOP;
  RETURN v_n;
END $$;

-- Meet turns somebody away: refused as under 18, or suspended. As for meet-ups (20261222130200), also
-- when a suspension gets a new end. On a suspension it runs before their matches close: a post is
-- always locked before a match.
CREATE FUNCTION private.meet_turned_away_ends_tag_alongs()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF private.meet_account_refused(NEW.user_id)
     OR private.meet_suspended_until(NEW.user_id) IS NOT NULL THEN
    PERFORM private.meet_end_tag_alongs_of(mp.id)
    FROM public.meet_profiles mp WHERE mp.user_id = NEW.user_id;
  END IF;
  RETURN NULL;
END $$;
CREATE TRIGGER meet_eligibility_calls_off_tag_alongs
  AFTER INSERT OR UPDATE OF status ON public.meet_eligibility
  FOR EACH ROW EXECUTE FUNCTION private.meet_turned_away_ends_tag_alongs();
CREATE TRIGGER meet_suspensions_call_off_tag_alongs
  AFTER INSERT OR UPDATE OF ends_at ON public.meet_suspensions
  FOR EACH ROW EXECUTE FUNCTION private.meet_turned_away_ends_tag_alongs();

-- A profile that is taken out of Meet and not deleted.
CREATE FUNCTION private.meet_removed_ends_tag_alongs()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  PERFORM private.meet_end_tag_alongs_of(NEW.id);
  RETURN NULL;
END $$;
CREATE TRIGGER meet_profiles_call_off_tag_alongs
  AFTER UPDATE OF status ON public.meet_profiles
  FOR EACH ROW WHEN (NEW.status = 'removed' AND OLD.status IS DISTINCT FROM 'removed')
  EXECUTE FUNCTION private.meet_removed_ends_tag_alongs();

REVOKE ALL ON FUNCTION
  private.meet_end_tag_alongs_of(uuid, boolean),
  private.meet_end_parted_tag_alongs(),
  private.meet_end_past_tag_alongs(),
  private.meet_turned_away_ends_tag_alongs(),
  private.meet_removed_ends_tag_alongs()
FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Restated whole, each from its newest definition, with that step added.
-- ---------------------------------------------------------------------------
-- From 20261126120400: whoever ends the match ends what the two had planned.
CREATE OR REPLACE FUNCTION public.meet_unmatch(p_idempotency_key text, p_match_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid   uuid := private.require_user();
  v_claim jsonb;
  v_me    uuid;
  v_match public.meet_matches%ROWTYPE;
BEGIN
  PERFORM private.meet_require_exit(v_uid);
  IF p_match_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_unmatch',
    jsonb_build_object('match_id', p_match_id));
  IF v_claim IS NOT NULL THEN
    RETURN;
  END IF;
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  SELECT * INTO v_match FROM public.meet_matches m
  WHERE m.id = p_match_id AND (m.profile_low = v_me OR m.profile_high = v_me);
  IF v_match.id IS NOT NULL THEN
    PERFORM private.meet_end_tag_alongs_between(v_me,
      CASE WHEN v_match.profile_low = v_me THEN v_match.profile_high ELSE v_match.profile_low END);
    -- The pair's lock, as `meet_swipe` takes it, so a like in flight sees the unmatch.
    PERFORM pg_advisory_xact_lock(hashtextextended(
      v_match.profile_low::text || v_match.profile_high::text, 0));
    SELECT * INTO v_match FROM public.meet_matches m
    WHERE m.id = p_match_id
      AND (m.status = 'active' OR (m.status = 'pending' AND m.expires_at > now()))
    FOR UPDATE;
  END IF;
  IF v_match.id IS NULL THEN
    RAISE EXCEPTION 'ERR_MEET_MATCH_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  UPDATE public.meet_matches m
  SET status = 'unmatched', closed_at = now(), closed_by_profile = v_me
  WHERE m.id = v_match.id;
  INSERT INTO public.meet_swipes AS sw (from_profile_id, to_profile_id, action, like_kind,
                                        pass_until, source)
  VALUES (v_match.profile_low, v_match.profile_high, 'pass', NULL, 'infinity', 'profile'),
         (v_match.profile_high, v_match.profile_low, 'pass', NULL, 'infinity', 'profile')
  ON CONFLICT (from_profile_id, to_profile_id) DO UPDATE
  SET action = 'pass', like_kind = NULL, pass_until = 'infinity', created_at = now();
  PERFORM private.meet_close_conversation(v_match.id, 'unmatched');
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, NULL);
END $$;

-- ---------------------------------------------------------------------------
-- The wait between two areas goes on through a change of country.
-- ---------------------------------------------------------------------------
-- An area has a time; from now on the time may outlive its area.
ALTER TABLE public.meet_profiles DROP CONSTRAINT meet_profiles_area_whole;
ALTER TABLE public.meet_profiles ADD CONSTRAINT meet_profiles_area_whole
  CHECK ((area_geohash IS NULL) = (area_point IS NULL)
         AND (area_geohash IS NULL OR area_set_at IS NOT NULL));

-- Who has to wait, as `meet_set_area` has asked since 20261222130300: a profile that has been live, or
-- that somebody has matched, liked or winked at. Nobody else has been shown a distance, so they may
-- still correct a wrong area. A time without an area was kept by a change of country, for exactly these.
CREATE FUNCTION private.meet_area_waits(p_profile public.meet_profiles)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT p_profile.status = 'active' OR p_profile.newcomer_until IS NOT NULL
      OR (p_profile.area_geohash IS NULL AND p_profile.area_set_at IS NOT NULL)
      OR EXISTS (SELECT 1 FROM public.meet_matches m
                 WHERE p_profile.id IN (m.profile_low, m.profile_high))
      OR EXISTS (SELECT 1 FROM public.meet_swipes s WHERE s.to_profile_id = p_profile.id)
      OR EXISTS (SELECT 1 FROM public.meet_signals g WHERE g.to_profile_id = p_profile.id);
$$;
REVOKE ALL ON FUNCTION private.meet_area_waits(public.meet_profiles)
FROM PUBLIC, anon, authenticated, service_role;

-- From 20261222130300, with that question asked by name.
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
  IF private.meet_area_waits(v_profile)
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

-- From 20261220140000: a post belongs to the country it was written in, and nobody travels to it. At
-- most three real changes a day; the time of the last area stays with whoever has to wait for the next.
CREATE OR REPLACE FUNCTION public.change_my_country(p_idempotency_key text, p_country_code text)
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
    -- A business is verified in one country and its people work under that verification, so a
    -- member moves only into the business's country, which also brings back anybody already
    -- elsewhere; to go anywhere else they leave it first. An invitation not yet accepted, or a
    -- membership that has ended, holds nobody: accepting one checks the country itself.
    IF EXISTS (SELECT 1 FROM public.organization_members m
               JOIN public.organizations o ON o.id = m.organization_id
               WHERE m.user_id = v_uid AND m.status = 'active'
                 AND o.country_code <> v_country) THEN
      RAISE EXCEPTION 'ERR_COUNTRY_CHANGE_BLOCKED' USING ERRCODE = 'P0001',
        DETAIL = 'belongs to a business';
    END IF;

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
         WHERE o.provider_id = v_uid AND o.status = 'pending') THEN
      RAISE EXCEPTION 'ERR_COUNTRY_CHANGE_BLOCKED' USING ERRCODE = 'P0001';
    END IF;
    PERFORM private.consume_rate_limit(v_uid, 'change_country', 3, interval '1 day');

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

    PERFORM private.meet_end_tag_alongs_of(mp.id)
    FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
    SELECT * INTO v_meet FROM public.meet_profiles mp WHERE mp.user_id = v_uid FOR UPDATE;
    IF FOUND THEN
      UPDATE public.meet_profiles mp
      SET country_code = v_country,
          area_geohash = NULL, area_point = NULL, area_city_code = NULL,
          area_set_at = CASE WHEN private.meet_area_waits(v_meet) THEN mp.area_set_at END,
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

-- From 20261222130200: on the day somebody asks for their account to be deleted, as for their meet-ups.
CREATE OR REPLACE FUNCTION public.request_account_deletion(p_idempotency_key text)
RETURNS timestamptz
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid   uuid := private.require_user();
  v_claim jsonb;
  v_when  timestamptz;
  v_id    uuid;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'request_account_deletion', '{}'::jsonb);
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'scheduled_for')::timestamptz;
  END IF;

  PERFORM private.do_cancel_meetup(m.id)
  FROM public.meetups m
  WHERE m.host_id = v_uid AND m.status = 'published' AND m.ends_at > now()
  ORDER BY m.id;
  PERFORM private.meet_end_tag_alongs_of(mp.id)
  FROM public.meet_profiles mp WHERE mp.user_id = v_uid;

  -- Asking twice is not two deletions: the second answer is the first date.
  SELECT d.scheduled_for INTO v_when FROM public.account_deletion_requests d
  WHERE d.user_id = v_uid AND d.status = 'scheduled';

  IF v_when IS NULL THEN
    v_when := now() + make_interval(days =>
      greatest(1, coalesce(private.remote_config_int('account_deletion_grace_days'), 30)));
    INSERT INTO public.account_deletion_requests (user_id, scheduled_for)
    VALUES (v_uid, v_when)
    RETURNING id INTO v_id;

    PERFORM private.audit_write('account.deletion_requested', 'public.account_deletion_requests',
      v_id::text, NULL, jsonb_build_object('scheduled_for', v_when), 'user_requested');
    PERFORM private.emit_event('user', v_uid::text, 'account.deletion_requested',
      jsonb_build_object('scheduled_for', v_when));
    -- Every device, this one included: the app signs out locally on success.
    DELETE FROM auth.sessions s WHERE s.user_id = v_uid;
  END IF;

  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('scheduled_for', v_when));
  RETURN v_when;
END $$;

-- From 20261126120600: people are told before a profile and everything on it is gone.
-- `private.meet_erase_account` comes through here.
CREATE OR REPLACE FUNCTION private.meet_erase_profile(p_user uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_profile  uuid;
  v_preserve jsonb;
BEGIN
  IF p_user IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT mp.id INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = p_user;
  IF v_profile IS NOT NULL THEN
    PERFORM private.meet_end_tag_alongs_of(v_profile, true);
    SELECT coalesce(jsonb_agg(jsonb_build_object('from', s.src, 'to', s.dst)), '[]'::jsonb)
    INTO v_preserve
    FROM public.meet_report_evidence ev
    JOIN public.meet_reports r ON r.id = ev.report_id,
         unnest(ev.media_sources, ev.media_copies) s (src, dst)
    WHERE r.subject_profile_id = v_profile;
    PERFORM private.meet_close_conversation_row(c.id, 'erased')
    FROM public.meet_conversations c
    WHERE (c.profile_low = v_profile OR c.profile_high = v_profile) AND c.status = 'open';
  END IF;
  DELETE FROM public.meet_profiles mp WHERE mp.user_id = p_user;
  DELETE FROM public.meet_discovery_prefs dp WHERE dp.user_id = p_user;
  DELETE FROM public.meet_daily_sets s WHERE s.user_id = p_user;
  DELETE FROM public.meet_daily_counters c
  WHERE c.user_id = p_user AND c.day < private.meet_local_today(p_user);
  DELETE FROM public.meet_daily_question_answers a WHERE a.user_id = p_user;
  IF v_profile IS NOT NULL THEN
    PERFORM private.emit_event('storage', v_profile::text, 'storage.erase_prefix',
      jsonb_build_object('bucket', 'meet-media', 'prefix', v_profile::text || '/',
                         'preserve', v_preserve));
  END IF;
  PERFORM private.emit_event('storage', p_user::text, 'storage.erase_prefix',
    jsonb_build_object('bucket', 'meet-inbox', 'prefix', p_user::text || '/'));
END $$;

-- From 20261126120600: what two people can no longer keep, and posts whose time has passed.
CREATE OR REPLACE FUNCTION private.meet_sweeps()
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  RETURN jsonb_build_object('expired_matches', private.meet_expire_matches(),
                            'match_reminders', private.meet_match_reminders(),
                            'expired_statuses', private.meet_expire_statuses(),
                            'expired_rounds', private.meet_expire_rounds(),
                            'parted_tag_alongs', private.meet_end_parted_tag_alongs(),
                            'ended_tag_alongs', private.meet_end_past_tag_alongs());
END $$;

-- From 20261126120700: old posts go, and the words kept with a decided case.
CREATE OR REPLACE FUNCTION private.meet_daily_maintenance()
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_sets         integer;
  v_views        integer;
  v_counters     integer;
  v_signals      integer;
  v_messages     integer;
  v_statuses     integer;
  v_rounds       integer;
  v_answers      integer;
  v_questions    integer;
  v_evidence     integer;
  v_case_text    integer;
  v_devices      integer;
  v_bars         integer;
  v_restrictions integer;
  v_reports      integer;
  v_reporters    integer;
  v_tag_alongs   integer;
BEGIN
  DELETE FROM public.meet_daily_sets s
  WHERE s.set_date < current_date - private.meet_retention_days('daily_set_days', 7);
  GET DIAGNOSTICS v_sets = ROW_COUNT;
  DELETE FROM public.meet_profile_view_counts vc
  WHERE vc.day < current_date - private.meet_retention_days('view_counter_days', 30);
  GET DIAGNOSTICS v_views = ROW_COUNT;
  DELETE FROM public.meet_daily_counters c WHERE c.day < current_date - 2;
  GET DIAGNOSTICS v_counters = ROW_COUNT;
  DELETE FROM public.meet_signals g WHERE g.created_on < current_date - 30;
  GET DIAGNOSTICS v_signals = ROW_COUNT;
  DELETE FROM public.meet_game_rounds r
  USING public.meet_conversations c
  WHERE r.conversation_id = c.id
    AND ((c.status = 'closed' AND c.purge_after <= now()) OR r.created_at < c.opened_at);
  GET DIAGNOSTICS v_rounds = ROW_COUNT;
  DELETE FROM public.meet_messages m
  USING public.meet_conversations c
  WHERE m.conversation_id = c.id AND c.status = 'closed' AND c.purge_after <= now();
  GET DIAGNOSTICS v_messages = ROW_COUNT;
  UPDATE public.meet_conversations c
  SET purge_after = NULL, last_message_id = NULL, last_message_at = NULL
  WHERE c.status = 'closed' AND c.purge_after <= now();
  DELETE FROM public.meet_conversations c
  WHERE c.status = 'closed' AND c.purge_after IS NULL
    AND (NOT EXISTS (SELECT 1 FROM public.meet_profiles mp WHERE mp.id = c.profile_low)
         OR NOT EXISTS (SELECT 1 FROM public.meet_profiles mp WHERE mp.id = c.profile_high));
  DELETE FROM public.meet_statuses s
  WHERE s.state IN ('expired', 'removed')
    AND least(s.expires_at, coalesce(s.removed_at, s.expires_at)) < now() - interval '1 day'
    AND NOT EXISTS (SELECT 1 FROM public.moderation_cases mc
                    WHERE mc.subject_kind = 'meet_status' AND mc.subject_id = s.id::text
                      AND mc.status = 'open');
  GET DIAGNOSTICS v_statuses = ROW_COUNT;
  DELETE FROM public.meet_daily_question_answers a WHERE a.day < current_date - 7;
  GET DIAGNOSTICS v_answers = ROW_COUNT;
  DELETE FROM public.meet_daily_questions q WHERE q.day < current_date - 30;
  GET DIAGNOSTICS v_questions = ROW_COUNT;
  -- A Tag along and its requests some weeks after it was over, unless somebody still has to look at it.
  DELETE FROM public.meet_tag_alongs p
  WHERE p.status IN ('cancelled', 'ended')
    AND coalesce(p.cancelled_at, p.ends_at) < now() - make_interval(
          days => private.meet_retention_days('tag_along_days', 30))
    AND NOT EXISTS (SELECT 1 FROM public.moderation_cases mc
                    WHERE mc.subject_kind = 'meet_tag_along' AND mc.status = 'open'
                      AND (mc.subject_id = p.id::text
                           OR mc.subject_id IN (SELECT r.id::text
                                                FROM public.meet_tag_along_requests r
                                                WHERE r.tag_along_id = p.id)));
  GET DIAGNOSTICS v_tag_alongs = ROW_COUNT;

  -- M1-PR8.
  v_evidence := private.meet_purge_evidence();
  UPDATE public.moderation_cases mc
  SET labels = (SELECT coalesce(jsonb_agg(x.l - 'snapshot' ORDER BY x.o), '[]'::jsonb)
                FROM jsonb_array_elements(mc.labels) WITH ORDINALITY x (l, o))
  WHERE mc.subject_kind IN ('meet_message', 'meet_game_answer', 'meet_status', 'meet_profile',
                            'meet_photo', 'meet_prompt', 'meet_tag_along')
    AND mc.status <> 'open'
    AND jsonb_typeof(mc.labels) = 'array'
    AND coalesce(mc.reviewed_at, mc.created_at) < now() - make_interval(
          days => private.meet_retention_days('evidence_after_close_days', 90))
    AND EXISTS (SELECT 1 FROM jsonb_array_elements(mc.labels) y (l) WHERE y.l ? 'snapshot');
  GET DIAGNOSTICS v_case_text = ROW_COUNT;
  DELETE FROM public.meet_age_refusal_devices d WHERE d.expires_at <= now();
  GET DIAGNOSTICS v_devices = ROW_COUNT;
  DELETE FROM public.meet_banned_devices b WHERE b.expires_at IS NOT NULL AND b.expires_at <= now();
  GET DIAGNOSTICS v_bars = ROW_COUNT;
  DELETE FROM public.meet_restrictions r
  WHERE least(r.ends_at, coalesce(r.lifted_at, r.ends_at)) < now() - make_interval(
          months => greatest(coalesce(
            (private.remote_config_json('meet.retention') ->> 'safety_event_months')::integer, 3), 1));
  GET DIAGNOSTICS v_restrictions = ROW_COUNT;
  -- Reports still open when somebody was erased, closed since: what `meet_erase_account` would
  -- have done had they been closed then. An erased subject's uid; an erased reporter's uid, profile
  -- id and words. A member report with no reporter uid is one whose reporter was erased (every
  -- member report is filed with one, and `auth.users` rows are never deleted).
  UPDATE public.meet_reports r
  SET subject_user_id = NULL
  WHERE r.resolved_at IS NOT NULL AND r.subject_user_id IS NOT NULL
    AND EXISTS (SELECT 1 FROM auth.users u
                WHERE u.id = r.subject_user_id AND u.deleted_at IS NOT NULL);
  GET DIAGNOSTICS v_reports = ROW_COUNT;
  UPDATE public.meet_reports r
  SET reporter_user_id = NULL, reporter_profile_id = NULL, details = NULL
  WHERE r.resolved_at IS NOT NULL AND r.origin = 'member'
    AND ((r.reporter_user_id IS NULL AND (r.details IS NOT NULL OR r.reporter_profile_id IS NOT NULL))
         OR EXISTS (SELECT 1 FROM auth.users u
                    WHERE u.id = r.reporter_user_id AND u.deleted_at IS NOT NULL));
  GET DIAGNOSTICS v_reporters = ROW_COUNT;

  RETURN jsonb_build_object('daily_sets', v_sets, 'view_counts', v_views,
                            'counters', v_counters, 'signals', v_signals, 'messages', v_messages,
                            'statuses', v_statuses, 'rounds', v_rounds,
                            'daily_answers', v_answers, 'daily_questions', v_questions,
                            'evidence', v_evidence, 'case_text', v_case_text,
                            'refusal_devices', v_devices, 'device_bars', v_bars,
                            'restrictions', v_restrictions,
                            'reports_pseudonymised', v_reports + v_reporters,
                            'tag_alongs', v_tag_alongs);
END $$;
