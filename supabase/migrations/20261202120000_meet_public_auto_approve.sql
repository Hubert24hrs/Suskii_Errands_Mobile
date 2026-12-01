-- Meet for everyone: photos approved automatically, automatic safety holds (ADR-0031, owner
-- decisions of 2026-12-01; supersedes OD-41's "every photo is approved by a person").
--
-- The live backend has no admin accounts, so nothing Meet needs to work may wait on a person.
--
--   Photos      `meet.photos.auto_approve` (remote config, a country row over the global one; global
--               false, NG and RW true). While it is on for the owner's country, a profile photo the
--               media worker has ingested (metadata stripped, thumbnail made) is `approved` at once,
--               with `review_source = 'auto'`, no reviewer, an audit row and no moderation case. A
--               photo status goes `live` the same way unless its caption was held by the text
--               screen, which keeps today's rule: one case, decided by a person. Switching the key
--               off puts new photos back to `pending_review` behind a case, exactly as before.
--               Photos already waiting when this runs are approved the same way, and their
--               photo-only cases close as superseded (nobody is told; `meet_case_decided` skips them).
--               Photo **verification** (the blue tick) is untouched: it still needs a person, and
--               only photo statuses wait on it (D13, binding).
--   Holds       A member report for `underage` or `child_safety` still holds its subject at once
--               (OD-49, unchanged). New: a person reported by `distinct_reporters` (3) different
--               members within `window_days` (30), dismissed reports not counted, is held as
--               `report_threshold` (`meet.reports.auto_hold`). Every hold hides the person from
--               discovery, likes, matches, chat and their photos from everybody but themselves
--               (`meet_reachable`). Holds are sticky: they come off only when a person resolves every
--               report that holds them (`admin_meet_resolve_report`, then `meet_release_hold`). The
--               subject is never told, and their own `held` does not move.
--   Readiness   `meet_moderators_staffed` is answered by "two moderators with a second factor" **or**
--               "automatic photo approval is on in every launch country". New automatic item
--               `meet_auto_holds_configured`. `csae_page_live` and `meet_guidelines_page_live`
--               become automatic: a published `child_safety` / current `meet_guidelines`
--               legal-documents row with a real https URL in every launch country (live countries,
--               plus NG and RW). The guard itself is unchanged, and `meet.v5` is **not** switched
--               on here: the owner runs that SQL (the PR lists it) once the pages are live.
--
-- **1.4.1 calls nothing here.** No client-callable function changes signature or grant.

-- ---------------------------------------------------------------------------
-- Configuration.
-- ---------------------------------------------------------------------------
INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('meet.photos.auto_approve', NULL, 'false', true),
  ('meet.photos.auto_approve', 'NG', 'true', true),
  ('meet.photos.auto_approve', 'RW', 'true', true),
  ('meet.reports.auto_hold',   NULL, '{"distinct_reporters": 3, "window_days": 30}', false)
ON CONFLICT (key, country_code) DO NOTHING;

-- Missing or malformed reads as off: a person reviews, which is the safe default.
CREATE FUNCTION private.meet_photos_auto_approve(p_country char(2))
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce(private.remote_config_json('meet.photos.auto_approve', p_country)
                    = 'true'::jsonb, false);
$$;

-- The countries Meet goes general in: every live country, and Nigeria and Rwanda by the owner's
-- decision of 2026-12-01 whatever their errands status.
CREATE FUNCTION private.meet_launch_countries()
RETURNS char(2)[]
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce(array_agg(c.code ORDER BY c.code), '{}'::char(2)[])
  FROM public.countries c
  WHERE c.status = 'live' OR c.code IN ('NG', 'RW');
$$;

-- The auto-hold numbers for a country, clamped: never fewer than two reporters (one person must
-- not be able to hide another alone) and a window between a week and 90 days.
CREATE FUNCTION private.meet_auto_hold_config(p_country char(2))
RETURNS TABLE (distinct_reporters integer, window_days integer)
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT least(greatest(coalesce((c.v ->> 'distinct_reporters')::integer, 3), 2), 20),
         least(greatest(coalesce((c.v ->> 'window_days')::integer, 30), 7), 90)
  FROM (SELECT CASE WHEN jsonb_typeof(x) = 'object'
                         AND coalesce(jsonb_typeof(x -> 'distinct_reporters'), 'number') = 'number'
                         AND coalesce(jsonb_typeof(x -> 'window_days'), 'number') = 'number'
                    THEN x ELSE '{}'::jsonb END AS v
        FROM (SELECT private.remote_config_json('meet.reports.auto_hold', p_country) AS x) r) c;
$$;

-- ---------------------------------------------------------------------------
-- Photos.
-- ---------------------------------------------------------------------------
ALTER TABLE public.meet_photos ADD COLUMN review_source text
  CHECK (review_source IN ('auto', 'person'));
ALTER TABLE public.meet_photos ADD CONSTRAINT meet_photos_auto_has_no_reviewer
  CHECK (review_source IS DISTINCT FROM 'auto' OR reviewed_by IS NULL);

-- Whoever sets a reviewer is a person (`meet_apply_photo_decision`); that path is not restated.
CREATE FUNCTION private.meet_photos_review_source()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF NEW.reviewed_by IS NOT NULL AND NEW.reviewed_by IS DISTINCT FROM OLD.reviewed_by THEN
    NEW.review_source := 'person';
  END IF;
  RETURN NEW;
END $$;

CREATE TRIGGER meet_photos_review_source
  BEFORE UPDATE OF reviewed_by ON public.meet_photos
  FOR EACH ROW EXECUTE FUNCTION private.meet_photos_review_source();

-- The media worker's report, restated whole from 20261126120800 (its latest definition). Changed,
-- and marked: both branches approve at once when `meet.photos.auto_approve` is on for the owner's
-- country, and open a case only when it is off (or, for a status, when its caption was held).
CREATE OR REPLACE FUNCTION private.meet_media_ingested(
  p_kind text, p_id uuid, p_media_path text, p_thumb_path text, p_sha256 text, p_width integer,
  p_height integer, p_mime text)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_photo   public.meet_photos%ROWTYPE;
  v_status  public.meet_statuses%ROWTYPE;
  v_owner   uuid;
  v_auto    boolean;
  v_ext     text := CASE p_mime WHEN 'image/jpeg' THEN 'jpg' WHEN 'image/png' THEN 'png'
                                WHEN 'image/webp' THEN 'webp' END;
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
    SELECT mp.user_id, private.meet_photos_auto_approve(mp.country_code)
    INTO v_owner, v_auto
    FROM public.meet_profiles mp WHERE mp.id = v_status.profile_id;
    -- ADR-0031: live at once, unless the caption is held (text keeps its human review).
    v_auto := coalesce(v_auto, false) AND v_status.caption_labels IS NULL;
    UPDATE public.meet_statuses s
    SET state = CASE WHEN v_auto THEN 'live' ELSE 'pending_review' END,
        media_path = p_media_path, thumb_path = p_thumb_path,
        inbox_path = NULL, thumb_inbox_path = NULL, caption_labels = NULL
    WHERE s.id = p_id;
    IF v_auto THEN
      PERFORM private.audit_write('meet.status.auto_approve', 'public.meet_statuses', p_id::text,
        jsonb_build_object('state', 'processing'),
        jsonb_build_object('state', 'live', 'review_source', 'auto'), NULL);
      RETURN jsonb_build_object('accepted', true);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.moderation_cases c
                   WHERE c.subject_kind = 'meet_status' AND c.subject_id = p_id::text
                     AND c.status = 'open') THEN
      PERFORM private.open_moderation_case('meet_status', p_id::text, v_owner,
        jsonb_build_object('action', 'hold', 'labels',
          jsonb_build_array(jsonb_build_object('review', 'photo'))
          || coalesce(v_status.caption_labels, '[]'::jsonb)));
    ELSE
      UPDATE public.moderation_cases c
      SET labels = c.labels || jsonb_build_array(jsonb_build_object('review', 'photo'))
      WHERE c.subject_kind = 'meet_status' AND c.subject_id = p_id::text AND c.status = 'open'
        AND NOT c.labels @> '[{"review": "photo"}]';
    END IF;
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
  IF v_photo.status IN ('pending_review', 'approved', 'rejected')
     AND v_photo.media_path = p_media_path AND v_photo.thumb_path = p_thumb_path THEN
    RETURN jsonb_build_object('accepted', true);
  END IF;
  IF v_photo.status <> 'processing' THEN
    RETURN jsonb_build_object('accepted', false);
  END IF;

  SELECT mp.user_id, coalesce(private.meet_photos_auto_approve(mp.country_code), false)
  INTO v_owner, v_auto
  FROM public.meet_profiles mp WHERE mp.id = v_photo.profile_id;

  -- ADR-0031: approved at once, recorded as the system's decision with no reviewer.
  UPDATE public.meet_photos ph
  SET status = CASE WHEN v_auto THEN 'approved' ELSE 'pending_review' END,
      review_source = CASE WHEN v_auto THEN 'auto' END,
      reviewed_at = CASE WHEN v_auto THEN now() END,
      media_path = p_media_path, thumb_path = p_thumb_path,
      sha256 = decode(p_sha256, 'hex'), width = p_width, height = p_height, mime = p_mime,
      inbox_path = NULL, thumb_inbox_path = NULL, failure_reason = NULL
  WHERE ph.id = p_id;

  IF EXISTS (SELECT 1 FROM public.meet_photos other
             JOIN public.meet_profiles op ON op.id = other.profile_id
             WHERE other.sha256 = decode(p_sha256, 'hex') AND op.user_id <> v_owner) THEN
    -- Opaque ids only: the fraud queue is read by errands staff (D25).
    PERFORM private.raise_fraud_flag('user', v_owner::text, 'meet_photo_reuse', 60::smallint,
      jsonb_build_object('source', 'meet', 'photo_id', p_id));
  END IF;

  IF v_auto THEN
    PERFORM private.audit_write('meet.photo.auto_approve', 'public.meet_photos', p_id::text,
      jsonb_build_object('status', 'processing'),
      jsonb_build_object('status', 'approved', 'review_source', 'auto'), NULL);
  ELSIF NOT EXISTS (SELECT 1 FROM public.moderation_cases c
                    WHERE c.subject_kind = 'meet_photo' AND c.subject_id = p_id::text
                      AND c.status = 'open') THEN
    PERFORM private.open_moderation_case('meet_photo', p_id::text, v_owner,
      jsonb_build_object('action', 'hold', 'labels', jsonb_build_array(jsonb_build_object(
        'review', 'photo',
        'first_photo', NOT EXISTS (SELECT 1 FROM public.meet_photos ph
                                   WHERE ph.profile_id = v_photo.profile_id
                                     AND ph.status = 'approved')))));
  END IF;

  PERFORM private.meet_refresh_profile(v_photo.profile_id);
  RETURN jsonb_build_object('accepted', true);
END $$;

-- ---------------------------------------------------------------------------
-- What was already waiting. Only photo-only cases close (a reported photo, a held caption keep
-- theirs); closing them as superseded tells nobody and acts on nothing.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  v_ids uuid[];
  v_profile uuid;
BEGIN
  WITH approved AS (
    UPDATE public.meet_photos ph
    SET status = 'approved', review_source = 'auto', reviewed_at = now()
    FROM public.meet_profiles mp
    WHERE mp.id = ph.profile_id AND ph.status = 'pending_review'
      AND private.meet_photos_auto_approve(mp.country_code)
      AND NOT EXISTS (SELECT 1 FROM public.moderation_cases c
                      CROSS JOIN LATERAL jsonb_array_elements(c.labels) l
                      WHERE c.subject_kind = 'meet_photo' AND c.subject_id = ph.id::text
                        AND c.status = 'open' AND l ->> 'review' IS DISTINCT FROM 'photo')
    RETURNING ph.id, ph.profile_id)
  SELECT array_agg(a.id) INTO v_ids FROM approved a;

  IF v_ids IS NOT NULL THEN
    UPDATE public.moderation_cases c
    SET status = 'overturned', reviewer_id = NULL, reviewed_at = now(),
        labels = c.labels || '[{"superseded": true, "auto_approved": true}]'::jsonb
    WHERE c.subject_kind = 'meet_photo' AND c.subject_id = ANY (SELECT unnest(v_ids)::text)
      AND c.status = 'open';
    PERFORM private.audit_write('meet.photo.auto_approve_backlog', 'public.meet_photos', NULL,
      NULL, jsonb_build_object('count', cardinality(v_ids), 'review_source', 'auto'), NULL);
    FOR v_profile IN SELECT DISTINCT ph.profile_id FROM public.meet_photos ph
                     WHERE ph.id = ANY (v_ids) LOOP
      PERFORM private.meet_refresh_profile(v_profile);
    END LOOP;
  END IF;

  WITH live AS (
    UPDATE public.meet_statuses s
    SET state = 'live'
    FROM public.meet_profiles mp
    WHERE mp.id = s.profile_id AND s.kind = 'photo' AND s.state = 'pending_review'
      AND s.media_path IS NOT NULL AND s.expires_at > now()
      AND private.meet_photos_auto_approve(mp.country_code)
      AND NOT EXISTS (SELECT 1 FROM public.moderation_cases c
                      CROSS JOIN LATERAL jsonb_array_elements(c.labels) l
                      WHERE c.subject_kind = 'meet_status' AND c.subject_id = s.id::text
                        AND c.status = 'open' AND l ->> 'review' IS DISTINCT FROM 'photo')
    RETURNING s.id)
  SELECT array_agg(l.id) INTO v_ids FROM live l;

  IF v_ids IS NOT NULL THEN
    UPDATE public.moderation_cases c
    SET status = 'overturned', reviewer_id = NULL, reviewed_at = now(),
        labels = c.labels || '[{"superseded": true, "auto_approved": true}]'::jsonb
    WHERE c.subject_kind = 'meet_status' AND c.subject_id = ANY (SELECT unnest(v_ids)::text)
      AND c.status = 'open';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Automatic holds.
-- ---------------------------------------------------------------------------
ALTER TABLE public.meet_profiles DROP CONSTRAINT meet_profiles_hold_reason_check;
ALTER TABLE public.meet_profiles ADD CONSTRAINT meet_profiles_hold_reason_check
  CHECK (hold_reason IN ('child_safety_report', 'underage_report', 'report_threshold',
                         'moderation'));

-- After each member report: once `distinct_reporters` different members have reported the same
-- person within `window_days` (dismissed reports do not count, so a person's dismissal is not
-- undone by the next report alone), every open report on them holds them and their profile is
-- held. Nothing is sent to anybody.
CREATE FUNCTION private.meet_report_threshold_hold()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_country   char(2);
  v_reporters integer;
  v_window    integer;
BEGIN
  -- Two reports landing together would each count the other as not yet there and both stop one
  -- short. Serialised per subject, the second counts after the first commits.
  PERFORM pg_advisory_xact_lock(hashtextextended('meet_report_hold:' || NEW.subject_user_id::text, 0));
  SELECT coalesce(mp.country_code, p.country_code) INTO v_country
  FROM public.profiles p
  LEFT JOIN public.meet_profiles mp ON mp.user_id = p.user_id
  WHERE p.user_id = NEW.subject_user_id;
  SELECT c.distinct_reporters, c.window_days INTO v_reporters, v_window
  FROM private.meet_auto_hold_config(v_country) c;

  IF (SELECT count(DISTINCT r.reporter_user_id) FROM public.meet_reports r
      WHERE r.subject_user_id = NEW.subject_user_id AND r.origin = 'member'
        AND r.reporter_user_id IS NOT NULL AND r.status <> 'dismissed'
        AND r.created_at > now() - make_interval(days => v_window)) < v_reporters THEN
    RETURN NULL;
  END IF;

  UPDATE public.meet_reports r SET held_subject = true
  WHERE r.subject_user_id = NEW.subject_user_id AND r.origin = 'member' AND NOT r.held_subject
    AND r.status IN ('open', 'reviewing', 'escalated')
    AND r.created_at > now() - make_interval(days => v_window);
  UPDATE public.meet_profiles mp
  SET hold_reason = coalesce(mp.hold_reason, 'report_threshold'),
      hold_at = coalesce(mp.hold_at, now())
  WHERE mp.user_id = NEW.subject_user_id;
  RETURN NULL;
END $$;

CREATE TRIGGER meet_reports_threshold_hold
  AFTER INSERT ON public.meet_reports
  FOR EACH ROW
  WHEN (NEW.origin = 'member' AND NEW.subject_user_id IS NOT NULL
        AND NEW.reporter_user_id IS NOT NULL)
  EXECUTE FUNCTION private.meet_report_threshold_hold();

-- Restated whole from 20261126120300: a report hold of any kind comes off once no open report
-- holds the person. A moderation hold is a moderator's and is not touched.
CREATE OR REPLACE FUNCTION private.meet_release_hold(p_user uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.meet_reports r
                 WHERE r.subject_user_id = p_user AND r.held_subject
                   AND r.status IN ('open', 'reviewing', 'escalated')) THEN
    UPDATE public.meet_profiles mp SET hold_reason = NULL, hold_at = NULL
    WHERE mp.user_id = p_user
      AND mp.hold_reason IN ('child_safety_report', 'underage_report', 'report_threshold');
  END IF;
END $$;

-- Restated whole from 20261126120300: a new profile inherits a threshold hold as well, so deleting
-- and re-creating is not the way out of one either.
CREATE OR REPLACE FUNCTION private.meet_profiles_inherit_hold()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_reason text;
BEGIN
  IF NEW.hold_reason IS NULL THEN
    SELECT CASE r.reason_code WHEN 'child_safety' THEN 'child_safety_report'
                              WHEN 'underage' THEN 'underage_report'
                              ELSE 'report_threshold' END
    INTO v_reason
    FROM public.meet_reports r
    WHERE r.subject_user_id = NEW.user_id AND r.held_subject
      AND r.status IN ('open', 'reviewing', 'escalated')
    ORDER BY (r.reason_code = 'child_safety') DESC, (r.reason_code = 'underage') DESC
    LIMIT 1;
    IF v_reason IS NOT NULL THEN
      NEW.hold_reason := v_reason;
      NEW.hold_at := now();
    END IF;
  END IF;
  RETURN NEW;
END $$;

-- Restated whole from 20261126120300 with one change each: a threshold hold, like a report's
-- child-safety hold, is not shown to its subject (D25: a hold that flips `held` is a report oracle).
CREATE OR REPLACE FUNCTION private.meet_own_profile_json(p_profile_id uuid)
RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'id', mp.id,
    'first_name', mp.first_name,
    'bio', mp.bio,
    'intent', mp.intent,
    'gender', mp.gender,
    'show_gender', mp.show_gender,
    'interests', to_jsonb(mp.interests),
    'area', CASE WHEN mp.area_geohash IS NULL THEN NULL
                 ELSE jsonb_build_object('label', c.name, 'city_code', mp.area_city_code,
                                         'set_at', mp.area_set_at) END,
    'status', mp.status,
    'discoverable', mp.discoverable,
    'paused', mp.paused_at IS NOT NULL,
    'verified', mp.photo_verified_at IS NOT NULL,
    'held', mp.text_moderation = 'held'
            OR (mp.hold_reason IS NOT NULL
                AND mp.hold_reason NOT IN ('child_safety_report', 'underage_report',
                                           'report_threshold')),
    'text_moderation', mp.text_moderation,
    'completeness', private.meet_profile_completeness(mp.id),
    'version', mp.version)
  FROM public.meet_profiles mp
  LEFT JOIN public.cities c ON c.country_code = mp.country_code AND c.code = mp.area_city_code
  WHERE mp.id = p_profile_id;
$$;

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
  SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  v_safety := private.meet_state_safety(v_uid);
  RETURN jsonb_build_object(
    'v5', true,
    'features', (SELECT coalesce(jsonb_agg(f.name ORDER BY f.n), '[]'::jsonb)
                 FROM unnest(ARRAY['discovery', 'nearby', 'chat', 'statuses', 'games',
                                   'photo_verification']) WITH ORDINALITY f (name, n)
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

-- ---------------------------------------------------------------------------
-- Readiness (D23). The guard is unchanged; four items are now answered by the database.
-- ---------------------------------------------------------------------------

-- Photo review needs nobody when every launch country approves automatically.
CREATE FUNCTION private.meet_photo_review_automatic()
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT cardinality(l.codes) > 0
         AND NOT EXISTS (SELECT 1 FROM unnest(l.codes) c (code)
                         WHERE NOT private.meet_photos_auto_approve(c.code))
  FROM (SELECT private.meet_launch_countries() AS codes) l;
$$;

-- The auto-hold rule is configured as a JSON object with numbers (or absent keys, which take the
-- defaults) in every launch country.
CREATE FUNCTION private.meet_auto_holds_configured()
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT cardinality(l.codes) > 0
         AND NOT EXISTS (
           SELECT 1 FROM unnest(l.codes) c (code)
           CROSS JOIN LATERAL (SELECT private.remote_config_json('meet.reports.auto_hold', c.code)
                               AS v) x
           WHERE x.v IS NULL OR jsonb_typeof(x.v) <> 'object'
              OR jsonb_typeof(coalesce(x.v -> 'distinct_reporters', '3')) <> 'number'
              OR jsonb_typeof(coalesce(x.v -> 'window_days', '30')) <> 'number')
  FROM (SELECT private.meet_launch_countries() AS codes) l;
$$;

-- A published page of this type, with a real https URL, in every launch country. For the
-- guidelines it must be the version members are asked to accept.
CREATE FUNCTION private.meet_legal_pages_live(p_type text)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT cardinality(l.codes) > 0
         AND NOT EXISTS (
           SELECT 1 FROM unnest(l.codes) c (code)
           WHERE NOT EXISTS (
             SELECT 1 FROM public.legal_documents d
             WHERE d.country_code = c.code AND d.type = p_type
               AND d.published_at <= now()
               AND d.url ~ '^https://[a-z0-9.-]+\.[a-z]{2,}(/|$)'
               AND d.url !~* '\.invalid(/|$)'
               AND (p_type <> 'meet_guidelines'
                    OR d.version = private.meet_guidelines_version())))
  FROM (SELECT private.meet_launch_countries() AS codes) l;
$$;

INSERT INTO private.meet_readiness (item, milestone, gates, auto, done, note) VALUES
  ('meet_auto_holds_configured', 'm1', ARRAY['m1'], true, false,
   'ADR-0031: meet.reports.auto_hold set in every launch country')
ON CONFLICT (item) DO NOTHING;
UPDATE private.meet_readiness r
SET auto = true, done = false,
    note = CASE r.item
      WHEN 'csae_page_live' THEN
        'ADR-0031: a published child_safety legal document with a real URL in every launch country'
      WHEN 'meet_guidelines_page_live' THEN
        'ADR-0031: the current meet_guidelines legal document, published with a real URL, in every launch country'
      ELSE 'ADR-0031: two meet moderators with a verified factor, or automatic photo approval in every launch country'
    END
WHERE r.item IN ('csae_page_live', 'meet_guidelines_page_live', 'meet_moderators_staffed');

-- Restated whole from 20261126120100 with the four automatic rules.
CREATE OR REPLACE FUNCTION private.meet_readiness_state()
RETURNS TABLE (item text, milestone text, gates text[], done boolean, auto boolean, note text,
               set_by uuid, set_at timestamptz)
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT r.item, r.milestone, r.gates,
         CASE r.item
           WHEN 'meet_moderators_staffed' THEN private.meet_moderators_staffed()
                                               OR private.meet_photo_review_automatic()
           WHEN 'meet_auto_holds_configured' THEN private.meet_auto_holds_configured()
           WHEN 'csae_page_live' THEN private.meet_legal_pages_live('child_safety')
           WHEN 'meet_guidelines_page_live' THEN private.meet_legal_pages_live('meet_guidelines')
           ELSE r.done END,
         r.auto, r.note, r.set_by, r.set_at
  FROM private.meet_readiness r;
$$;

REVOKE ALL ON FUNCTION
  private.meet_photos_auto_approve(char),
  private.meet_launch_countries(),
  private.meet_auto_hold_config(char),
  private.meet_photos_review_source(),
  private.meet_report_threshold_hold(),
  private.meet_photo_review_automatic(),
  private.meet_auto_holds_configured(),
  private.meet_legal_pages_live(text)
FROM PUBLIC, anon, authenticated;
