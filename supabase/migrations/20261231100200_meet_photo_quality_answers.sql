-- Well lit and sharp pictures, part 3: what the media worker's report means now (ADR-0073).
--
--   The wish      A photo whose owner asked for a person is checked for safety as every photo is and
--                 then waits for that person, also where clean photos are approved at once. Its case says
--                 `"needs_person": "asked"`, beside whatever the check found.
--   Measuring     What the worker measured arrives in `p_scan` under `quality` and is taken out before
--                 anything is stored:
--                   light, white   see `private.meet_photo_light`; null when it was not measured
--                   blur           Google's level for the largest face, NO_FACE or NO_ANSWER
--                 It is counted once, when the photo is decided, and kept nowhere (20261231100000).
--   Refusing      Behind its own switch, off at first: a profile photo Google found nothing unsafe in
--                 and calls VERY_LIKELY blurred is `rejected` with `low_quality`, by the system, and its
--                 owner is told. A profile that has no other photo is a draft again, so the way to send
--                 another is open. Nothing is ever refused for being dark, and no status is refused.
--                 After a profile's first refusal the next photo like it goes to a person by itself
--                 (`"needs_person": "blurred"`): the apps up to 1.6.1 cannot ask for one, and somebody
--                 may not be able to take a better photo. It takes one of the day's looks by a person,
--                 as the wish does (20261231100100). With none left the photo is sent back too, and
--                 the next day's goes to a person again.
--
-- Safety first, quality second: a photo that is flagged or could not be checked waits for a person
-- whatever was measured. A worker that measures nothing changes nothing.

-- ---------------------------------------------------------------------------
-- Restated whole from 20261222140000 (its latest definition).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_media_ingested(
  p_kind text, p_id uuid, p_media_path text, p_thumb_path text, p_sha256 text, p_width integer,
  p_height integer, p_mime text, p_scan jsonb DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_photo   public.meet_photos%ROWTYPE;
  v_status  public.meet_statuses%ROWTYPE;
  v_owner   uuid;
  v_country char(2);
  v_auto    boolean;
  v_refuse  boolean;
  v_person  text;
  v_verdict jsonb;
  v_label   jsonb := '{"review": "photo"}'::jsonb;
  v_ext     text := CASE p_mime WHEN 'image/jpeg' THEN 'jpg' WHEN 'image/png' THEN 'png'
                                WHEN 'image/webp' THEN 'webp' END;
  v_quality jsonb := CASE WHEN jsonb_typeof(p_scan) = 'object' THEN p_scan -> 'quality' END;
  -- A strange answer is an unchecked photo, not an error: an error would be retried until the photo
  -- is stuck in `processing`.
  v_scan    jsonb := CASE WHEN jsonb_typeof(p_scan) = 'object' THEN p_scan - 'quality'
                          WHEN p_scan IS NOT NULL THEN '{"reason": "bad_answer"}' END;
BEGIN
  IF p_kind IS NULL OR p_kind NOT IN ('photo', 'status') OR p_id IS NULL OR v_ext IS NULL
     OR p_sha256 IS NULL OR p_sha256 !~ '^[0-9a-f]{64}$'
     OR p_width IS NULL OR p_height IS NULL OR p_width NOT BETWEEN 1 AND 4096
     OR p_height NOT BETWEEN 1 AND 4096 OR p_media_path IS NULL OR p_thumb_path IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  IF p_kind = 'status' THEN
    SELECT s.* INTO v_status FROM public.meet_statuses s WHERE s.id = p_id FOR UPDATE;
    IF NOT FOUND OR v_status.kind <> 'photo' THEN
      RETURN jsonb_build_object('accepted', false);
    END IF;
    IF p_media_path <> v_status.profile_id::text || '/s/' || p_id::text || '.' || v_ext
       OR p_thumb_path !~ ('^' || v_status.profile_id::text || '/s/'
                           || md5(p_id::text || ':thumb')::uuid::text || '\.(jpg|png|webp)$') THEN
      RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'path';
    END IF;
    IF v_status.state IN ('pending_review', 'live')
       AND v_status.media_path = p_media_path AND v_status.thumb_path = p_thumb_path THEN
      RETURN jsonb_build_object('accepted', true);
    END IF;
    IF v_status.state <> 'processing' OR v_status.expires_at <= now() THEN
      RETURN jsonb_build_object('accepted', false);
    END IF;
    SELECT mp.user_id, mp.country_code, private.meet_photos_auto_approve(mp.country_code),
           private.meet_photo_scan_verdict(v_scan, mp.country_code)
    INTO v_owner, v_country, v_auto, v_verdict
    FROM public.meet_profiles mp WHERE mp.id = v_status.profile_id;
    -- Where a person looks at every photo anyway, a report without a check reads as it always did.
    IF v_verdict ->> 'scan' <> 'clean' AND (v_scan IS NOT NULL OR v_auto) THEN
      v_label := v_label || v_verdict;
    END IF;
    IF v_status.needs_person IS NOT NULL THEN
      v_label := v_label || jsonb_build_object('needs_person', v_status.needs_person);
    END IF;
    -- ADR-0031 and ADR-0065: live at once when the photo is clean, unless the caption is held (text
    -- keeps its human review) or its owner asked for a person.
    v_auto := v_auto AND v_verdict ->> 'scan' = 'clean' AND v_status.caption_labels IS NULL
              AND v_status.needs_person IS NULL;
    UPDATE public.meet_statuses s
    SET state = CASE WHEN v_auto THEN 'live' ELSE 'pending_review' END,
        media_path = p_media_path, thumb_path = p_thumb_path, scan = v_scan,
        inbox_path = NULL, thumb_inbox_path = NULL, caption_labels = NULL
    WHERE s.id = p_id;
    IF v_auto THEN
      PERFORM private.audit_write('meet.status.auto_approve', 'public.meet_statuses', p_id::text,
        jsonb_build_object('state', 'processing'),
        jsonb_build_object('state', 'live', 'review_source', 'auto', 'scan', 'clean'), NULL);
    ELSIF NOT EXISTS (SELECT 1 FROM public.moderation_cases c
                      WHERE c.subject_kind = 'meet_status' AND c.subject_id = p_id::text
                        AND c.status = 'open') THEN
      PERFORM private.open_moderation_case('meet_status', p_id::text, v_owner,
        jsonb_build_object('action', 'hold', 'labels',
          jsonb_build_array(v_label) || coalesce(v_status.caption_labels, '[]'::jsonb)));
    ELSE
      UPDATE public.moderation_cases c
      SET labels = c.labels || jsonb_build_array(v_label)
      WHERE c.subject_kind = 'meet_status' AND c.subject_id = p_id::text AND c.status = 'open'
        AND NOT c.labels @> '[{"review": "photo"}]';
    END IF;
    PERFORM private.meet_count_photo_quality(v_owner, v_country, v_quality);
    RETURN jsonb_build_object('accepted', true);
  END IF;

  SELECT ph.* INTO v_photo FROM public.meet_photos ph WHERE ph.id = p_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('accepted', false);
  END IF;
  IF p_media_path <> v_photo.profile_id::text || '/p/' || p_id::text || '.' || v_ext
     OR p_thumb_path !~ ('^' || v_photo.profile_id::text || '/pt/' || p_id::text || '\.(jpg|png|webp)$') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'path';
  END IF;
  -- Another picture stored over a decided one is not accepted, and the worker takes its files away.
  IF v_photo.status IN ('pending_review', 'approved', 'rejected')
     AND v_photo.media_path = p_media_path AND v_photo.thumb_path = p_thumb_path
     AND v_photo.sha256 = decode(p_sha256, 'hex') THEN
    RETURN jsonb_build_object('accepted', true);
  END IF;
  IF v_photo.status <> 'processing' THEN
    RETURN jsonb_build_object('accepted', false);
  END IF;

  SELECT mp.user_id, mp.country_code, private.meet_photos_auto_approve(mp.country_code),
         private.meet_photo_scan_verdict(v_scan, mp.country_code)
  INTO v_owner, v_country, v_auto, v_verdict
  FROM public.meet_profiles mp WHERE mp.id = v_photo.profile_id;
  IF v_verdict ->> 'scan' <> 'clean' AND (v_scan IS NOT NULL OR v_auto) THEN
    v_label := v_label || v_verdict;
  END IF;

  v_person := v_photo.needs_person;
  v_refuse := coalesce(v_person IS NULL AND v_verdict ->> 'scan' = 'clean'
                       AND v_quality ->> 'blur' = 'VERY_LIKELY'
                       AND private.meet_photo_check_on('ask_blur', v_country)
                       AND private.meet_photo_check_on('refuse_blur', v_country), false);
  IF v_refuse THEN
    -- One of a profile's photos at a time: the worker reports several at once, and each would find
    -- that it is the first. Replaced and removed photos keep their row, so a refusal is found for as
    -- long as the profile is there.
    PERFORM pg_advisory_xact_lock(hashtextextended('meet_photo_refuse:' || v_photo.profile_id::text, 0));
    IF EXISTS (SELECT 1 FROM public.meet_photos earlier
               WHERE earlier.profile_id = v_photo.profile_id AND earlier.review_source = 'auto'
                 AND earlier.reason_code = 'low_quality') THEN
      IF private.meet_take_person_ask(v_owner) THEN
        v_refuse := false;
        v_person := 'blurred';
      END IF;
    END IF;
  END IF;
  IF v_person IS NOT NULL THEN
    v_label := v_label || jsonb_build_object('needs_person', v_person);
  END IF;
  v_auto := v_auto AND v_verdict ->> 'scan' = 'clean' AND v_person IS NULL AND NOT v_refuse;

  -- Decided at once, recorded as the system's decision with no reviewer.
  UPDATE public.meet_photos ph
  SET status = CASE WHEN v_refuse THEN 'rejected' WHEN v_auto THEN 'approved'
                    ELSE 'pending_review' END,
      reason_code = CASE WHEN v_refuse THEN 'low_quality' END,
      review_source = CASE WHEN v_refuse OR v_auto THEN 'auto' END,
      reviewed_at = CASE WHEN v_refuse OR v_auto THEN now() END,
      needs_person = v_person,
      media_path = p_media_path, thumb_path = p_thumb_path, scan = v_scan,
      sha256 = decode(p_sha256, 'hex'), width = p_width, height = p_height, mime = p_mime,
      inbox_path = NULL, thumb_inbox_path = NULL, failure_reason = NULL
  WHERE ph.id = p_id;

  -- One report of a picture at a time: the worker sends several at once, and two accounts' copies of
  -- one picture, reported in the same moment, would each find no other.
  PERFORM pg_advisory_xact_lock(hashtextextended('meet_photo_reuse:' || p_sha256, 0));
  IF EXISTS (SELECT 1 FROM public.meet_photos other
             JOIN public.meet_profiles op ON op.id = other.profile_id
             WHERE other.sha256 = decode(p_sha256, 'hex') AND op.user_id <> v_owner) THEN
    -- Opaque ids only: the fraud queue is read by errands staff (D25).
    PERFORM private.raise_fraud_flag('user', v_owner::text, 'meet_photo_reuse', 60::smallint,
      jsonb_build_object('source', 'meet', 'photo_id', p_id));
  END IF;

  IF v_refuse THEN
    PERFORM private.audit_write('meet.photo.auto_refuse', 'public.meet_photos', p_id::text,
      jsonb_build_object('status', 'processing'),
      jsonb_build_object('status', 'rejected', 'review_source', 'auto', 'scan', 'clean',
                         'reason_code', 'low_quality'), NULL);
  ELSIF v_auto THEN
    PERFORM private.audit_write('meet.photo.auto_approve', 'public.meet_photos', p_id::text,
      jsonb_build_object('status', 'processing'),
      jsonb_build_object('status', 'approved', 'review_source', 'auto', 'scan', 'clean'), NULL);
  ELSIF NOT EXISTS (SELECT 1 FROM public.moderation_cases c
                    WHERE c.subject_kind = 'meet_photo' AND c.subject_id = p_id::text
                      AND c.status = 'open') THEN
    PERFORM private.open_moderation_case('meet_photo', p_id::text, v_owner,
      jsonb_build_object('action', 'hold', 'labels', jsonb_build_array(v_label || jsonb_build_object(
        'first_photo', NOT EXISTS (SELECT 1 FROM public.meet_photos ph
                                   WHERE ph.profile_id = v_photo.profile_id
                                     AND ph.status = 'approved')))));
  END IF;

  PERFORM private.meet_refresh_profile(v_photo.profile_id);
  IF v_refuse THEN
    -- The words of a person's refusal: every app in use knows them, and a new key would be an empty
    -- line there. The reason is with the photo (`meet_get_my_profile`), and here for an app that
    -- wants to say it.
    PERFORM private.notify(v_owner, 'meet_account', 'notification.meet.review.title',
      'notification.meet.review.upheld', '{"reason_code": "low_quality"}'::jsonb, '/meet/me');
  END IF;
  PERFORM private.meet_count_photo_quality(v_owner, v_country, v_quality);
  RETURN jsonb_build_object('accepted', true);
END $$;

-- ---------------------------------------------------------------------------
-- What is already waiting when automatic approval is switched on for a country, restated whole from
-- 20261222140000 (its latest definition). A photo or a status that needs a person goes on waiting for
-- one, however clean it is.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_auto_approve_backlog()
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_ids      uuid[];
  v_photos   integer := 0;
  v_statuses integer := 0;
  v_profile  uuid;
BEGIN
  WITH approved AS (
    UPDATE public.meet_photos ph
    SET status = 'approved', review_source = 'auto', reviewed_at = now()
    FROM public.meet_profiles mp
    WHERE mp.id = ph.profile_id AND ph.status = 'pending_review' AND ph.needs_person IS NULL
      AND private.meet_photos_auto_approve(mp.country_code)
      AND private.meet_photo_scan_verdict(ph.scan, mp.country_code) ->> 'scan' = 'clean'
      AND NOT EXISTS (SELECT 1 FROM public.moderation_cases c
                      CROSS JOIN LATERAL jsonb_array_elements(c.labels) l
                      WHERE c.subject_kind = 'meet_photo' AND c.subject_id = ph.id::text
                        AND c.status = 'open' AND l ->> 'review' IS DISTINCT FROM 'photo')
    RETURNING ph.id, ph.profile_id)
  SELECT array_agg(a.id) INTO v_ids FROM approved a;

  IF v_ids IS NOT NULL THEN
    v_photos := cardinality(v_ids);
    UPDATE public.moderation_cases c
    SET status = 'overturned', reviewer_id = NULL, reviewed_at = now(),
        labels = c.labels || '[{"superseded": true, "auto_approved": true}]'::jsonb
    WHERE c.subject_kind = 'meet_photo' AND c.subject_id = ANY (SELECT unnest(v_ids)::text)
      AND c.status = 'open';
    PERFORM private.audit_write('meet.photo.auto_approve_backlog', 'public.meet_photos', NULL,
      NULL, jsonb_build_object('count', v_photos, 'review_source', 'auto'), NULL);
    FOR v_profile IN SELECT DISTINCT ph.profile_id FROM public.meet_photos ph
                     WHERE ph.id = ANY (v_ids) LOOP
      PERFORM private.meet_refresh_profile(v_profile);
    END LOOP;
  END IF;

  v_ids := NULL;
  WITH live AS (
    UPDATE public.meet_statuses s
    SET state = 'live'
    FROM public.meet_profiles mp
    WHERE mp.id = s.profile_id AND s.kind = 'photo' AND s.state = 'pending_review'
      AND s.needs_person IS NULL
      AND s.media_path IS NOT NULL AND s.expires_at > now()
      AND private.meet_photos_auto_approve(mp.country_code)
      AND private.meet_photo_scan_verdict(s.scan, mp.country_code) ->> 'scan' = 'clean'
      AND NOT EXISTS (SELECT 1 FROM public.moderation_cases c
                      CROSS JOIN LATERAL jsonb_array_elements(c.labels) l
                      WHERE c.subject_kind = 'meet_status' AND c.subject_id = s.id::text
                        AND c.status = 'open' AND l ->> 'review' IS DISTINCT FROM 'photo')
    RETURNING s.id)
  SELECT array_agg(l.id) INTO v_ids FROM live l;

  IF v_ids IS NOT NULL THEN
    v_statuses := cardinality(v_ids);
    UPDATE public.moderation_cases c
    SET status = 'overturned', reviewer_id = NULL, reviewed_at = now(),
        labels = c.labels || '[{"superseded": true, "auto_approved": true}]'::jsonb
    WHERE c.subject_kind = 'meet_status' AND c.subject_id = ANY (SELECT unnest(v_ids)::text)
      AND c.status = 'open';
    PERFORM private.audit_write('meet.status.auto_approve_backlog', 'public.meet_statuses', NULL,
      NULL, jsonb_build_object('count', v_statuses, 'review_source', 'auto'), NULL);
  END IF;

  RETURN jsonb_build_object('photos', v_photos, 'statuses', v_statuses);
END $$;
