-- Well lit and sharp pictures, part 2: "please let a person look" (ADR-0073).
--
-- In Meet the app asks for another picture when one is not sharp. Somebody who cannot take a better one
-- must still reach a person, so the app also offers to send the photo to our team: the same photo, with
-- `p_ask_person`. It is checked for safety as every photo is, and then it waits for a person even where
-- clean photos are approved at once (20261231100200). Nobody else sees it before that person said yes.
--
-- The wish has an allowance a day, shared by photos and photo statuses, so that nobody can fill the
-- queue with it. The day is UTC's, the same for everybody, and neither taking the photo back nor making a
-- new profile returns a wish. Over the allowance the photo is refused, not taken without the wish: the
-- member would believe that somebody is looking.
--
-- Apps that do not know the argument call both functions as before.

-- Why nothing but a person may decide this photo.
--   asked     its owner asked for a person
--   blurred   the server would have sent it back as blurred, and has done that before (20261231100200)
ALTER TABLE public.meet_photos ADD COLUMN needs_person text
  CHECK (needs_person IN ('asked', 'blurred'));
ALTER TABLE public.meet_statuses ADD COLUMN needs_person text;
ALTER TABLE public.meet_statuses ADD CONSTRAINT meet_statuses_needs_person
  CHECK (needs_person IS NULL OR (needs_person = 'asked' AND kind = 'photo'));

-- At least one, whatever the setting says: no setting may leave somebody without a person to turn to.
CREATE FUNCTION private.meet_person_asks_per_day()
RETURNS integer
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT least(greatest(CASE WHEN jsonb_typeof(s.value) = 'number'
                             THEN (s.value #>> '{}')::numeric ELSE 6 END, 1), 100)::integer
  FROM (SELECT private.remote_config_json('meet.photos.ask_person_per_day')) s (value);
$$;

-- Takes one of the day's looks by a person, or says that none is left. Counted with the platform's other
-- limits (20261218160300), by the day of UTC; a transaction that fails gives it back.
CREATE FUNCTION private.meet_take_person_ask(p_user uuid)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  INSERT INTO private.rate_limit_counters AS c (subject, action, window_secs, window_start, hits)
  VALUES (p_user, 'meet_ask_person', 86400, date_trunc('day', now(), 'UTC'), 1)
  ON CONFLICT (subject, action, window_secs, window_start) DO UPDATE SET hits = c.hits + 1
    WHERE c.hits < private.meet_person_asks_per_day();
  RETURN FOUND;
END $$;
REVOKE ALL ON FUNCTION private.meet_person_asks_per_day(), private.meet_take_person_ask(uuid)
  FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- A profile photo, restated whole from 20261126120200 (its latest definition) with the wish. Dropped
-- first, because a fifth argument beside the old function would leave PostgREST two to choose from.
-- ---------------------------------------------------------------------------
DROP FUNCTION public.meet_submit_photo(text, text, text, integer);
CREATE FUNCTION public.meet_submit_photo(
  p_idempotency_key text, p_inbox_path text, p_thumb_inbox_path text, p_position integer,
  p_ask_person boolean DEFAULT false)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_max     integer := least(greatest(coalesce(private.remote_config_int('meet.photos.max'), 6), 1), 6);
  v_ask     boolean := coalesce(p_ask_person, false);
  v_shape   text;
  v_profile public.meet_profiles%ROWTYPE;
  v_claim   jsonb;
  v_old     uuid;
  v_id      uuid;
  v_result  jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.v5', false);
  v_shape := '^' || v_uid::text || '/[0-9a-f-]{36}\.(jpg|png|webp)$';
  IF p_inbox_path IS NULL OR p_thumb_inbox_path IS NULL OR p_position IS NULL
     OR p_inbox_path !~ v_shape OR p_thumb_inbox_path !~ v_shape
     OR p_inbox_path = p_thumb_inbox_path OR p_position NOT BETWEEN 0 AND v_max - 1 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  IF (SELECT count(*) FROM storage.objects o
      WHERE o.bucket_id = 'meet-inbox' AND o.name IN (p_inbox_path, p_thumb_inbox_path)) <> 2 THEN
    RAISE EXCEPTION 'ERR_UPLOAD_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  -- The wish is part of the request only when there is one: a photo sent without it before this and
  -- repeated after it is still the same request.
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_submit_photo',
    jsonb_build_object('inbox_path', p_inbox_path, 'thumb_inbox_path', p_thumb_inbox_path,
                       'position', p_position)
    || CASE WHEN v_ask THEN '{"ask_person": true}'::jsonb ELSE '{}'::jsonb END);
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  -- The day's allowance before the profile, as everywhere: two requests at once wait in one order.
  IF v_ask THEN
    IF NOT private.meet_take_person_ask(v_uid) THEN
      RAISE EXCEPTION 'ERR_MEET_DAILY_LIMIT' USING ERRCODE = 'P0001';
    END IF;
  END IF;
  SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = v_uid FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_MEET_PROFILE_INCOMPLETE' USING ERRCODE = 'P0001';
  END IF;
  IF EXISTS (SELECT 1 FROM public.meet_photos ph
             WHERE ph.inbox_path IN (p_inbox_path, p_thumb_inbox_path)
                OR ph.thumb_inbox_path IN (p_inbox_path, p_thumb_inbox_path)) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'already submitted';
  END IF;
  IF (SELECT count(*) FROM public.meet_photos ph
      WHERE ph.profile_id = v_profile.id
        AND ph.status IN ('processing', 'pending_review', 'approved')) >= v_max THEN
    RAISE EXCEPTION 'ERR_MEET_PHOTO_LIMIT' USING ERRCODE = 'P0001';
  END IF;
  IF EXISTS (SELECT 1 FROM public.meet_photos ph
             WHERE ph.profile_id = v_profile.id AND ph.position = p_position
               AND ph.status IN ('processing', 'pending_review', 'approved')) THEN
    RAISE EXCEPTION 'ERR_MEET_PHOTO_LIMIT' USING ERRCODE = 'P0001', DETAIL = 'position taken';
  END IF;

  FOR v_old IN
    SELECT ph.id FROM public.meet_photos ph
    WHERE ph.profile_id = v_profile.id AND ph.position = p_position
      AND ph.status IN ('rejected', 'failed')
  LOOP
    PERFORM private.meet_erase_photo_files(v_old);
    UPDATE public.meet_photos ph SET status = 'removed' WHERE ph.id = v_old;
  END LOOP;

  INSERT INTO public.meet_photos (profile_id, position, inbox_path, thumb_inbox_path, needs_person)
  VALUES (v_profile.id, p_position, p_inbox_path, p_thumb_inbox_path,
          CASE WHEN v_ask THEN 'asked' END)
  RETURNING id INTO v_id;
  PERFORM private.emit_event('meet_media', v_profile.id::text, 'meet.media.ingest',
    jsonb_build_object('kind', 'photo', 'id', v_id, 'profile_id', v_profile.id,
                       'inbox_path', p_inbox_path, 'thumb_inbox_path', p_thumb_inbox_path));
  PERFORM private.meet_refresh_profile(v_profile.id);

  v_result := jsonb_build_object('photo_id', v_id, 'status', 'processing');
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- ---------------------------------------------------------------------------
-- A status, restated whole from 20261126120800 (its latest definition) with the wish, for a photo
-- status only.
-- ---------------------------------------------------------------------------
DROP FUNCTION public.meet_post_status(text, text, text, text, text, text, text);
CREATE FUNCTION public.meet_post_status(
  p_idempotency_key text, p_kind text, p_body text, p_background_key text, p_inbox_path text,
  p_thumb_inbox_path text, p_audience text, p_ask_person boolean DEFAULT false)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_body     text := nullif(btrim(p_body), '');
  v_audience text := coalesce(p_audience, 'matches');
  v_ask      boolean := coalesce(p_ask_person, false);
  v_claim    jsonb;
  v_me       public.meet_profiles%ROWTYPE;
  v_day      date;
  v_counter  public.meet_daily_counters%ROWTYPE;
  v_ttl      integer;
  v_verdict  jsonb;
  v_state    text;
  v_status   uuid;
  v_shape    text;
  v_result   jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.statuses', true);
  IF p_kind IS NULL OR p_kind NOT IN ('text', 'photo')
     OR v_audience NOT IN ('matches', 'matches_and_admirers')
     OR length(v_body) > 200
     OR (p_kind = 'text'
         AND (v_body IS NULL OR p_background_key IS NULL OR p_background_key !~ '^g[1-8]$'
              OR p_inbox_path IS NOT NULL OR p_thumb_inbox_path IS NOT NULL OR v_ask))
     OR (p_kind = 'photo'
         AND (p_inbox_path IS NULL OR p_thumb_inbox_path IS NULL OR p_background_key IS NOT NULL)) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- Only a hash of the arguments is kept with the key, never the text. The wish only when there is one,
  -- as in `meet_submit_photo`.
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_post_status',
    jsonb_build_object('kind', p_kind, 'body', v_body, 'background_key', p_background_key,
                       'inbox_path', p_inbox_path, 'thumb_inbox_path', p_thumb_inbox_path,
                       'audience', v_audience)
    || CASE WHEN v_ask THEN '{"ask_person": true}'::jsonb ELSE '{}'::jsonb END);
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;
  SELECT * INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;

  IF NOT private.meet_has_card(v_uid,
       coalesce(private.remote_config_json('meet.status.post_min_card') #>> '{}', 'member'), 0) THEN
    RAISE EXCEPTION 'ERR_MEET_CARD_REQUIRED' USING ERRCODE = 'P0001';
  END IF;
  IF private.meet_restricted_until(v_uid, 'statuses') IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_MEET_RESTRICTED' USING ERRCODE = 'P0001';
  END IF;
  IF p_kind = 'photo' THEN
    -- D13 is binding: the config can add the requirement and never remove it.
    IF v_me.photo_verified_at IS NULL THEN
      RAISE EXCEPTION 'ERR_MEET_VERIFICATION_REQUIRED' USING ERRCODE = 'P0001';
    END IF;
    -- M1-PR9: the two files the app put in its inbox, as for a profile photo.
    v_shape := '^' || v_uid::text || '/[0-9a-f-]{36}\.(jpg|png|webp)$';
    IF p_inbox_path !~ v_shape OR p_thumb_inbox_path !~ v_shape
       OR p_inbox_path = p_thumb_inbox_path THEN
      RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
    END IF;
    IF (SELECT count(*) FROM storage.objects o
        WHERE o.bucket_id = 'meet-inbox' AND o.name IN (p_inbox_path, p_thumb_inbox_path)) <> 2 THEN
      RAISE EXCEPTION 'ERR_UPLOAD_NOT_FOUND' USING ERRCODE = 'P0001';
    END IF;
    IF EXISTS (SELECT 1 FROM public.meet_photos ph
               WHERE ph.inbox_path IN (p_inbox_path, p_thumb_inbox_path)
                  OR ph.thumb_inbox_path IN (p_inbox_path, p_thumb_inbox_path))
       OR EXISTS (SELECT 1 FROM public.meet_statuses s
                  WHERE s.inbox_path IN (p_inbox_path, p_thumb_inbox_path)
                     OR s.thumb_inbox_path IN (p_inbox_path, p_thumb_inbox_path)) THEN
      RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'already submitted';
    END IF;
  END IF;

  v_day := private.meet_local_today(v_uid);
  v_counter := private.meet_lock_counters(v_uid, v_day);
  IF v_counter.statuses_posted >= greatest(coalesce(
       private.remote_config_int('meet.status.max_per_day'), 3), 0) THEN
    RAISE EXCEPTION 'ERR_MEET_STATUS_LIMIT' USING ERRCODE = 'P0001';
  END IF;
  IF v_ask THEN
    IF NOT private.meet_take_person_ask(v_uid) THEN
      RAISE EXCEPTION 'ERR_MEET_DAILY_LIMIT' USING ERRCODE = 'P0001';
    END IF;
  END IF;
  -- Raises on a block, before anything is written. A photo's caption is screened the same way.
  IF v_body IS NOT NULL THEN
    v_verdict := private.meet_screen_field_verdict(v_body, v_me.country_code, 'status');
  END IF;
  v_state := CASE WHEN p_kind = 'photo' THEN 'processing'
                  WHEN v_verdict ->> 'state' = 'held' THEN 'pending_review' ELSE 'live' END;
  v_ttl := least(greatest(coalesce(private.remote_config_int('meet.status.ttl_hours'), 24), 1), 48);

  INSERT INTO public.meet_statuses (profile_id, kind, body, background_key, inbox_path,
                                    thumb_inbox_path, audience, state, expires_at, caption_labels,
                                    needs_person)
  VALUES (v_me.id, p_kind, v_body, p_background_key, p_inbox_path, p_thumb_inbox_path,
          v_audience, v_state, now() + make_interval(hours => v_ttl),
          CASE WHEN p_kind = 'photo' AND v_verdict ->> 'state' = 'held'
               THEN v_verdict -> 'labels' END,
          CASE WHEN v_ask THEN 'asked' END)
  RETURNING id INTO v_status;
  UPDATE public.meet_daily_counters c SET statuses_posted = c.statuses_posted + 1
  WHERE c.user_id = v_uid AND c.day = v_day;
  IF v_state = 'pending_review' THEN
    PERFORM private.open_moderation_case('meet_status', v_status::text, v_uid,
      jsonb_build_object('action', 'hold', 'labels', v_verdict -> 'labels'));
  END IF;
  -- M1-PR9: the worker takes the files from here, and a person sees the photo before anybody else
  -- does (`meet_media_ingested`). A held caption is decided with it: its labels wait on the row
  -- (`caption_labels`) and join the photo's case once there is a photo to look at, which puts the
  -- status live or takes it down, caption and all.
  IF p_kind = 'photo' THEN
    PERFORM private.emit_event('meet_media', v_me.id::text, 'meet.media.ingest',
      jsonb_build_object('kind', 'status', 'id', v_status, 'profile_id', v_me.id,
                         'inbox_path', p_inbox_path, 'thumb_inbox_path', p_thumb_inbox_path,
                         'thumb_id', md5(v_status::text || ':thumb')::uuid));
  END IF;

  v_result := jsonb_build_object('status_id', v_status, 'state', v_state);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- A new function starts with nobody's rights but its own; these are the ones the old two had.
REVOKE ALL ON FUNCTION
  public.meet_submit_photo(text, text, text, integer, boolean),
  public.meet_post_status(text, text, text, text, text, text, text, boolean)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
  public.meet_submit_photo(text, text, text, integer, boolean),
  public.meet_post_status(text, text, text, text, text, text, text, boolean)
TO authenticated;
