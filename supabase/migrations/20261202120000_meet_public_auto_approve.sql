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
--               `report_threshold` (`meet.reports.auto_hold`, numbers [A], ADR-0031). A reporter
--               counts only while in good standing (not suspended, held or refused) and eligible for
--               `min_reporter_age_days` (7), and reporters sharing a handset count once. Every hold
--               hides the person from discovery, likes, matches, chat and their photos from
--               everybody but themselves (`meet_reachable`). Holds are sticky: they come off only
--               when a person resolves every report that holds them (`admin_meet_resolve_report`,
--               then `meet_release_hold`), and they follow the handset, so a new account on a held
--               person's phone starts held (and raises `meet_hold_evasion`). The subject is never
--               told, and their own `held` does not move.
--   Readiness   `meet_moderators_staffed` is answered by "two moderators with a second factor" **or**
--               "automatic photo approval is on in every launch country". New automatic items
--               `meet_auto_holds_configured` and `meet_child_safety_responder` (one super admin or
--               meet moderator with a verified second factor: a child-safety report must reach a
--               person, and the safety alarm pages on it). `csae_page_live` and
--               `meet_guidelines_page_live` stay the owner's to tick after opening the pages, and
--               count only while the published rows also exist in every launch country (live
--               countries, plus NG and RW): a migration cannot see a website, and a tick cannot
--               see a missing row. The guard itself is unchanged, and `meet.v5` is **not** switched
--               on here: the owner runs that SQL (the PR lists it).
--   Countries   A general (not testers-only) `meet.v5` row admits a person only in a country that
--               can run Meet with nobody watching it: photos approved automatically or moderators
--               staffed, and its child-safety and guidelines pages published. A beta country, or one
--               made live after the release, gets nothing from the global row until it is ready.
--   Alarm       `get_safety_alarm()` also fails while a priority-1 (child-safety) Meet report is
--               open, so the existing safety uptime check pages a person. Counts and an age only.
--
-- **1.4.1 calls nothing here.** No client-callable function changes signature or grant.

-- ---------------------------------------------------------------------------
-- Configuration.
-- ---------------------------------------------------------------------------
INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('meet.photos.auto_approve', NULL, 'false', true),
  ('meet.photos.auto_approve', 'NG', 'true', true),
  ('meet.photos.auto_approve', 'RW', 'true', true),
  ('meet.reports.auto_hold',   NULL,
   '{"distinct_reporters": 3, "window_days": 30, "min_reporter_age_days": 7}', false)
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
-- not be able to hide another alone), a window between a week and 90 days, and a reporter's
-- Meet eligibility at least 0 and at most 90 days old.
CREATE FUNCTION private.meet_auto_hold_config(p_country char(2))
RETURNS TABLE (distinct_reporters integer, window_days integer, min_reporter_age_days integer)
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT least(greatest(coalesce((c.v ->> 'distinct_reporters')::numeric::integer, 3), 2), 20),
         least(greatest(coalesce((c.v ->> 'window_days')::numeric::integer, 30), 7), 90),
         least(greatest(coalesce((c.v ->> 'min_reporter_age_days')::numeric::integer, 7), 0), 90)
  FROM (SELECT CASE WHEN jsonb_typeof(x) = 'object'
                         AND coalesce(jsonb_typeof(x -> 'distinct_reporters'), 'number') = 'number'
                         AND coalesce(jsonb_typeof(x -> 'window_days'), 'number') = 'number'
                         AND coalesce(jsonb_typeof(x -> 'min_reporter_age_days'), 'number') = 'number'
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
-- theirs); closing them as superseded tells nobody and acts on nothing. A function rather than a
-- DO block so pgTAP 92 can run it against a backlog: on an empty database the migration's own call
-- does nothing, and on the testers' sandbox it is the code that actually runs.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_auto_approve_backlog()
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
    WHERE mp.id = ph.profile_id AND ph.status = 'pending_review'
      AND private.meet_photos_auto_approve(mp.country_code)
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
      AND s.media_path IS NOT NULL AND s.expires_at > now()
      AND private.meet_photos_auto_approve(mp.country_code)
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

SELECT private.meet_auto_approve_backlog();

-- ---------------------------------------------------------------------------
-- Automatic holds.
-- ---------------------------------------------------------------------------
ALTER TABLE public.meet_profiles DROP CONSTRAINT meet_profiles_hold_reason_check;
ALTER TABLE public.meet_profiles ADD CONSTRAINT meet_profiles_hold_reason_check
  CHECK (hold_reason IN ('child_safety_report', 'underage_report', 'report_threshold',
                         'moderation'));

-- The reporters that count towards a threshold hold on `p_subject`: member reports inside the
-- window, not dismissed, from reporters in good standing (eligible, not suspended, not held, not
-- refused by device) whose Meet eligibility is at least `p_min_age_days` old. Reporters who have
-- shared a handset (`user_devices`, the signal the risk engine and `meet_device_refused` use) are
-- one reporter: the result is the number of such groups, found by walking the shared-handset links
-- among the qualifying reporters.
CREATE FUNCTION private.meet_threshold_reporters(p_subject uuid, p_window_days integer,
                                                 p_min_age_days integer)
RETURNS integer
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  WITH RECURSIVE q AS (
    SELECT DISTINCT r.reporter_user_id AS id
    FROM public.meet_reports r
    JOIN public.meet_eligibility e ON e.user_id = r.reporter_user_id AND e.status = 'eligible'
    WHERE r.subject_user_id = p_subject AND r.origin = 'member'
      AND r.reporter_user_id IS NOT NULL AND r.status <> 'dismissed'
      AND r.created_at > now() - make_interval(days => p_window_days)
      AND e.attested_at <= now() - make_interval(days => p_min_age_days)
      AND private.meet_suspended_until(r.reporter_user_id) IS NULL
      AND NOT private.meet_device_refused(r.reporter_user_id)
      AND NOT EXISTS (SELECT 1 FROM public.meet_profiles mp
                      WHERE mp.user_id = r.reporter_user_id AND mp.hold_reason IS NOT NULL)),
  link AS (
    SELECT DISTINCT a.user_id AS a, b.user_id AS b
    FROM public.user_devices a
    JOIN public.user_devices b ON b.device_fingerprint_hash = a.device_fingerprint_hash
                              AND b.user_id <> a.user_id
    WHERE a.user_id IN (SELECT id FROM q) AND b.user_id IN (SELECT id FROM q)),
  reach (root, member) AS (
    SELECT q.id, q.id FROM q
    UNION
    SELECT reach.root, link.b FROM reach JOIN link ON link.a = reach.member)
  SELECT count(DISTINCT g.label)::integer
  FROM (SELECT min(reach.root::text) AS label FROM reach GROUP BY reach.member) g;
$$;

-- After each member report: once `distinct_reporters` reporters (counted as above) have reported
-- the same person within `window_days` (dismissed reports do not count, so a person's dismissal is
-- not undone by the next report alone), every open report on them holds them and their profile is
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
  v_min_age   integer;
BEGIN
  -- Two reports landing together would each count the other as not yet there and both stop one
  -- short. Serialised per subject, the second counts after the first commits.
  PERFORM pg_advisory_xact_lock(hashtextextended('meet_report_hold:' || NEW.subject_user_id::text, 0));
  SELECT coalesce(mp.country_code, p.country_code) INTO v_country
  FROM public.profiles p
  LEFT JOIN public.meet_profiles mp ON mp.user_id = p.user_id
  WHERE p.user_id = NEW.subject_user_id;
  SELECT c.distinct_reporters, c.window_days, c.min_reporter_age_days
  INTO v_reporters, v_window, v_min_age
  FROM private.meet_auto_hold_config(v_country) c;

  IF private.meet_threshold_reporters(NEW.subject_user_id, v_window, v_min_age) < v_reporters THEN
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

-- The report hold that applies to a person: an open report that holds them, or one that holds
-- somebody who has used the same handset. A hold follows the phone, so deleting the account and
-- registering again on it is not the way out. NULL when none applies.
CREATE FUNCTION private.meet_report_hold_reason(p_user uuid)
RETURNS text
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT CASE r.reason_code WHEN 'child_safety' THEN 'child_safety_report'
                            WHEN 'underage' THEN 'underage_report'
                            ELSE 'report_threshold' END
  FROM public.meet_reports r
  WHERE r.held_subject AND r.status IN ('open', 'reviewing', 'escalated')
    AND (r.subject_user_id = p_user
         OR r.subject_user_id IN (SELECT other.user_id FROM public.user_devices d
                                  JOIN public.user_devices other
                                    ON other.device_fingerprint_hash = d.device_fingerprint_hash
                                   AND other.user_id <> d.user_id
                                  WHERE d.user_id = p_user))
  ORDER BY (r.reason_code = 'child_safety') DESC, (r.reason_code = 'underage') DESC
  LIMIT 1;
$$;

-- Restated whole from 20261126120300: a report hold of any kind comes off once no open report
-- holds the person, on their own account or on a handset they share. Everybody on that handset is
-- looked at again, so a hold that followed the phone comes off with the reports behind it. A
-- moderation hold is a moderator's and is not touched.
CREATE OR REPLACE FUNCTION private.meet_release_hold(p_user uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  UPDATE public.meet_profiles mp SET hold_reason = NULL, hold_at = NULL
  WHERE mp.hold_reason IN ('child_safety_report', 'underage_report', 'report_threshold')
    AND (mp.user_id = p_user
         OR mp.user_id IN (SELECT other.user_id FROM public.user_devices d
                           JOIN public.user_devices other
                             ON other.device_fingerprint_hash = d.device_fingerprint_hash
                            AND other.user_id <> d.user_id
                           WHERE d.user_id = p_user))
    AND private.meet_report_hold_reason(mp.user_id) IS NULL;
END $$;

-- Restated whole from 20261126120300: a new profile inherits any report hold, a threshold hold
-- included, and one held on another account on the same handset. That second case also raises a
-- fraud flag (opaque ids only, D25) so the risk queue sees it.
CREATE OR REPLACE FUNCTION private.meet_profiles_inherit_hold()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_reason text;
BEGIN
  IF NEW.hold_reason IS NULL THEN
    v_reason := private.meet_report_hold_reason(NEW.user_id);
    IF v_reason IS NOT NULL THEN
      NEW.hold_reason := v_reason;
      NEW.hold_at := now();
      IF NOT EXISTS (SELECT 1 FROM public.meet_reports r
                     WHERE r.subject_user_id = NEW.user_id AND r.held_subject
                       AND r.status IN ('open', 'reviewing', 'escalated')) THEN
        PERFORM private.raise_fraud_flag('user', NEW.user_id::text, 'meet_hold_evasion',
          80::smallint, jsonb_build_object('source', 'meet', 'hold', v_reason));
      END IF;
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
-- Readiness (D23). The guard is unchanged; the items are what changes.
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
              OR jsonb_typeof(coalesce(x.v -> 'window_days', '30')) <> 'number'
              OR jsonb_typeof(coalesce(x.v -> 'min_reporter_age_days', '7')) <> 'number')
  FROM (SELECT private.meet_launch_countries() AS codes) l;
$$;

-- A published page of this type, with a real https URL, in one country. For the guidelines it
-- must be the version members are asked to accept.
CREATE FUNCTION private.meet_legal_page_live(p_country char(2), p_type text)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.legal_documents d
    WHERE d.country_code = p_country AND d.type = p_type
      AND d.published_at <= now()
      AND d.url ~ '^https://[a-z0-9.-]+\.[a-z]{2,}(/|$)'
      AND d.url !~* '\.invalid(/|$)'
      AND (p_type <> 'meet_guidelines' OR d.version = private.meet_guidelines_version()));
$$;

-- The same, in every launch country.
CREATE FUNCTION private.meet_legal_pages_live(p_type text)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT cardinality(l.codes) > 0
         AND NOT EXISTS (SELECT 1 FROM unnest(l.codes) c (code)
                         WHERE NOT private.meet_legal_page_live(c.code, p_type))
  FROM (SELECT private.meet_launch_countries() AS codes) l;
$$;

-- Somebody who can act on a child-safety report: a super admin or a meet moderator who can sign
-- in to the console, which needs a verified second factor (every admin function requires aal2).
-- Google Play's child-safety standards require the developer to act on CSAM and report it; an
-- automatic hold contains the harm, and this is the person the safety alarm reaches.
CREATE FUNCTION private.meet_child_safety_responder()
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.admin_users a
    WHERE a.disabled_at IS NULL
      AND a.roles::text[] && ARRAY['super_admin', 'meet_moderator']
      AND EXISTS (SELECT 1 FROM auth.mfa_factors f
                  WHERE f.user_id = a.user_id AND f.status = 'verified'));
$$;

INSERT INTO private.meet_readiness (item, milestone, gates, auto, done, note) VALUES
  ('meet_auto_holds_configured', 'm1', ARRAY['m1'], true, false,
   'ADR-0031: meet.reports.auto_hold set in every launch country'),
  ('meet_child_safety_responder', 'm1', ARRAY['m1'], true, false,
   'ADR-0031: one super admin or meet moderator with a verified second factor')
ON CONFLICT (item) DO NOTHING;
-- The two pages stay ticked by hand (somebody has opened them) and also need their rows; what is
-- already ticked stays ticked.
UPDATE private.meet_readiness r
SET note = CASE r.item
      WHEN 'csae_page_live' THEN
        'ADR-0031: ticked once the child-safety page has been opened, and needs its published legal document in every launch country'
      WHEN 'meet_guidelines_page_live' THEN
        'ADR-0031: ticked once the guidelines page has been opened, and needs the current published legal document in every launch country'
      ELSE 'ADR-0031: two meet moderators with a verified factor, or automatic photo approval in every launch country'
    END
WHERE r.item IN ('csae_page_live', 'meet_guidelines_page_live', 'meet_moderators_staffed');

-- Restated whole from 20261126120100 with the automatic rules and the two page conditions.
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
           WHEN 'meet_child_safety_responder' THEN private.meet_child_safety_responder()
           WHEN 'csae_page_live' THEN r.done AND private.meet_legal_pages_live('child_safety')
           WHEN 'meet_guidelines_page_live' THEN
             r.done AND private.meet_legal_pages_live('meet_guidelines')
           ELSE r.done END,
         r.auto, r.note, r.set_by, r.set_at
  FROM private.meet_readiness r;
$$;

-- ---------------------------------------------------------------------------
-- Countries. The gate is checked when a flag is written and covers the launch countries; this is
-- checked every time somebody asks, and covers every country.
-- ---------------------------------------------------------------------------

-- A country can run Meet with nobody watching it: a photo is reviewed (automatically, or by two
-- staffed moderators), and its child-safety and guidelines pages are published. Definer, because
-- the access checks that call it can run as the member, who reads neither the staff list nor
-- their factors; it answers one boolean and no client role may call it.
CREATE FUNCTION private.meet_country_ready(p_country char(2))
RETURNS boolean
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT p_country IS NOT NULL
         AND (private.meet_photos_auto_approve(p_country) OR private.meet_moderators_staffed())
         AND private.meet_legal_page_live(p_country, 'child_safety')
         AND private.meet_legal_page_live(p_country, 'meet_guidelines');
$$;

-- Restated whole from 20261126120100. Changed, and marked: a general (not testers-only) `meet.v5`
-- row admits nobody in a country that is not ready. A beta country (sign-up accepts them), or one
-- made live after the release, would otherwise get Meet from the global row with photos stuck in
-- review and no pages. Testers-only is the owner's own testing and is not affected. A person with
-- no country is left to the access check, which refuses them with `ERR_COUNTRY_NOT_SET`.
CREATE OR REPLACE FUNCTION private.meet_flag_on(p_key text, p_user uuid, p_country char(2))
RETURNS boolean
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_key     text;
  v_on      boolean;
  v_testers boolean;
BEGIN
  IF p_user IS NULL OR p_key IS NULL OR p_key !~ '^meet\.[a-z0-9_.]+$' THEN
    RETURN false;
  END IF;
  FOREACH v_key IN ARRAY CASE WHEN p_key = 'meet.v5' THEN ARRAY['meet.v5']
                              ELSE ARRAY['meet.v5', p_key] END LOOP
    SELECT f.enabled AND CASE
             WHEN f.payload ->> 'testers_only' = 'true' THEN
               EXISTS (SELECT 1 FROM private.meet_testers t WHERE t.user_id = p_user)
             ELSE private.flag_on_for(f.key, f.rollout_pct, p_user) END,
           coalesce(f.payload ->> 'testers_only' = 'true', false)
    INTO v_on, v_testers
    FROM public.feature_flags f
    WHERE f.key = v_key AND (f.country_code IS NULL OR f.country_code = p_country)
    ORDER BY f.country_code NULLS LAST
    LIMIT 1;
    IF NOT coalesce(v_on, false) THEN
      RETURN false;
    END IF;
    -- ADR-0031: general admission only where the country is ready.
    IF v_key = 'meet.v5' AND NOT v_testers AND p_country IS NOT NULL
       AND NOT private.meet_country_ready(p_country) THEN
      RETURN false;
    END IF;
  END LOOP;
  RETURN true;
END $$;

-- ---------------------------------------------------------------------------
-- The safety alarm. Restated whole from 20261026150000 with the Meet half: an open priority-1
-- (child-safety or underage) report that nobody has picked up fails it too, so the `?scope=safety`
-- uptime check pages a person. An automatic hold contains the harm; this makes sure somebody acts.
-- Counts and ages only, as before: no person, no report id leaves the database.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_safety_alarm()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'status', CASE WHEN s.n > 0 OR m.n > 0 THEN 'fail' ELSE 'ok' END,
    'checked_at', now(),
    'unacknowledged', s.n,
    'oldest_escalated_seconds', s.oldest,
    'meet_child_safety_open', m.n,
    'meet_child_safety_oldest_seconds', m.oldest)
  FROM (SELECT count(*) AS n,
               extract(epoch FROM now() - min(x.escalated_at))::integer AS oldest
        FROM public.sos_incidents x
        WHERE x.status = 'open' AND x.escalated_at IS NOT NULL) s,
       (SELECT count(*) AS n,
               extract(epoch FROM now() - min(r.created_at))::integer AS oldest
        FROM public.meet_reports r
        WHERE r.priority = 1 AND r.status = 'open') m;
$$;

REVOKE ALL ON FUNCTION public.get_safety_alarm() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_safety_alarm() TO service_role;

REVOKE ALL ON FUNCTION
  private.meet_photos_auto_approve(char),
  private.meet_launch_countries(),
  private.meet_auto_hold_config(char),
  private.meet_photos_review_source(),
  private.meet_auto_approve_backlog(),
  private.meet_threshold_reporters(uuid, integer, integer),
  private.meet_report_threshold_hold(),
  private.meet_report_hold_reason(uuid),
  private.meet_photo_review_automatic(),
  private.meet_auto_holds_configured(),
  private.meet_legal_page_live(char, text),
  private.meet_legal_pages_live(text),
  private.meet_child_safety_responder(),
  private.meet_country_ready(char)
FROM PUBLIC, anon, authenticated;
