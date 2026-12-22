-- Meet photos are checked by Google before anybody sees them (ADR-0065; owner decision of
-- 2026-12-15, with the one of 2026-12-01 that a photo must not wait for staff).
--
-- Automatic approval (20261202120000, ADR-0031) published every photo in Nigeria, Rwanda and the
-- wave-1 countries with nobody and nothing looking at it. The media worker now asks Google Cloud
-- Vision about the picture and its thumbnail first and reports the answer in `p_scan`; this file
-- decides what the answer means.
--
--   Clean        every watched category of both pictures is below its limit: approved at once where
--                automatic approval is on, as before, with no person involved.
--   Flagged      a category of either picture is at its limit or above: a person looks.
--   Unavailable  not checked, or an answer that cannot be read: a person looks.
--
-- The watched categories are adult, violence and racy, and `meet.photos.scan_hold` says from which
-- level up each is held (a country row over the global one). A category the setting leaves out, a
-- value that is not a level or a setting that is not an object falls back to the defaults below:
-- there is no way to write "let it through". Levels Google calls UNKNOWN are held.
--
-- The photo's case says why it waits: `"scan": "flagged"` with `found`, or `"scan": "unavailable"`
-- with `reason`; `thumb_only` is there when what was found is in the thumbnail and nothing was found
-- in the photo, and `reason` beside `flagged` when Google could rate only one of the two. The member
-- sees "In review" and nothing else: no function a member can call returns `scan`, a label or a
-- category. Google's own answer stays on the row (`scan`), which no API role can read, and in the
-- audit row of an automatic approval.
--
-- Unchanged: held captions, holds, and every photo approved before this. Copies are detected as
-- before, and now also when two are reported in the same moment. Old worker, new database (the
-- database is always deployed first): an eight-argument call leaves `p_scan` NULL, and its photo
-- waits for a person.

INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('meet.photos.scan_hold', NULL,
   '{"adult": "POSSIBLE", "violence": "LIKELY", "racy": "VERY_LIKELY"}', false)
ON CONFLICT (key, country_code) DO NOTHING;

-- What the worker reported: {"main": levels, "thumb": levels}, with a "reason" for each picture that
-- has none. No role holds a privilege on either table, and pgTAP 00 checks that no API role can read
-- these.
ALTER TABLE public.meet_photos   ADD COLUMN scan jsonb CHECK (jsonb_typeof(scan) = 'object');
ALTER TABLE public.meet_statuses ADD COLUMN scan jsonb CHECK (jsonb_typeof(scan) = 'object');

-- ---------------------------------------------------------------------------
-- What an answer means. {"scan": "clean"}, or what the case's label says about a photo that is held.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_photo_scan_verdict(p_scan jsonb, p_country char(2))
RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  WITH scale (levels) AS (
    SELECT ARRAY['VERY_UNLIKELY', 'UNLIKELY', 'POSSIBLE', 'LIKELY', 'VERY_LIKELY']
  ), watched AS (
    SELECT d.n, d.category,
           coalesce(array_position(scale.levels, s.setting ->> d.category),
                    array_position(scale.levels, d.hold_from)) AS hold_from
    FROM scale
    CROSS JOIN (SELECT private.remote_config_json('meet.photos.scan_hold', p_country) AS setting) s
    CROSS JOIN (VALUES (1, 'adult', 'POSSIBLE'), (2, 'violence', 'LIKELY'),
                       (3, 'racy', 'VERY_LIKELY')) d (n, category, hold_from)
  ), seen AS (
    -- `held` is NULL when there is no level to compare: UNKNOWN, a word that is not a level, or
    -- nothing at all. A NULL is never "below the limit".
    SELECT w.n, w.category, p.picture,
           array_position(scale.levels, p_scan -> p.picture ->> w.category) >= w.hold_from AS held
    FROM scale CROSS JOIN watched w CROSS JOIN (VALUES ('main'), ('thumb')) p (picture)
  ), why (reason) AS (
    SELECT CASE WHEN p_scan ->> 'reason' IN ('not_configured', 'refused', 'unavailable')
                THEN p_scan ->> 'reason' ELSE 'bad_answer' END
  )
  SELECT CASE
    WHEN bool_or(seen.held) THEN
      jsonb_build_object('scan', 'flagged',
        'found', (SELECT jsonb_agg(f.category ORDER BY f.n)
                  FROM (SELECT DISTINCT h.n, h.category FROM seen h WHERE h.held) f))
      || CASE WHEN bool_or(seen.held) FILTER (WHERE seen.picture = 'main') THEN '{}'::jsonb
              ELSE '{"thumb_only": true}'::jsonb END
      || CASE WHEN p_scan ? 'reason' THEN jsonb_build_object('reason', (SELECT why.reason FROM why))
              ELSE '{}'::jsonb END
    WHEN bool_and(coalesce(NOT seen.held, false)) AND NOT p_scan ? 'reason'
      THEN '{"scan": "clean"}'::jsonb
    WHEN p_scan IS NULL THEN '{"scan": "unavailable"}'::jsonb
    ELSE jsonb_build_object('scan', 'unavailable', 'reason', (SELECT why.reason FROM why))
  END
  FROM seen;
$$;

-- ---------------------------------------------------------------------------
-- What the worker asks before it fetches a photo, and again once Google has answered, directly
-- before it writes a file that other members could be shown. An event can be handled twice: a run may
-- end after its report and before it closes the event. By then the photo is decided and its inbox
-- names are free for another picture, and the second run stored that one over the approved file.
--
--   waiting   it still waits for its files.
--   stored    it no longer does, and its row names stored files. Those are the database's to erase,
--             after a copy for a report, so the worker leaves them alone.
--   bytes     the size of its two uploads, null unless Storage says both. Large ones are fetched one
--             after another, because the worker has little memory.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_media_waiting(p_kind text, p_id uuid)
RETURNS jsonb
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_waiting boolean;
  v_stored  boolean;
  v_uploads text[];
BEGIN
  IF p_kind IS NULL OR p_kind NOT IN ('photo', 'status') OR p_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  IF p_kind = 'photo' THEN
    SELECT ph.status = 'processing', ph.media_path IS NOT NULL, ARRAY[ph.inbox_path, ph.thumb_inbox_path]
    INTO v_waiting, v_stored, v_uploads
    FROM public.meet_photos ph WHERE ph.id = p_id;
  ELSE
    SELECT s.state = 'processing' AND s.expires_at > now(), s.media_path IS NOT NULL,
           ARRAY[s.inbox_path, s.thumb_inbox_path]
    INTO v_waiting, v_stored, v_uploads
    FROM public.meet_statuses s WHERE s.id = p_id AND s.kind = 'photo';
  END IF;
  -- No row at all: its owner deleted the profile.
  RETURN jsonb_build_object('waiting', coalesce(v_waiting, false), 'stored', coalesce(v_stored, false),
    'bytes', (SELECT CASE WHEN count(o.metadata ->> 'size') = 2 THEN sum((o.metadata ->> 'size')::bigint) END
              FROM storage.objects o WHERE o.bucket_id = 'meet-inbox' AND o.name = ANY (v_uploads)));
END $$;

CREATE FUNCTION public.gateway_meet_media_waiting(p_kind text, p_id uuid)
RETURNS jsonb
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$ SELECT private.meet_media_waiting(p_kind, p_id); $$;

-- ---------------------------------------------------------------------------
-- Google gave no answer about a photo: its event goes back for another run, which asks again a few
-- times. How often it was asked is counted here, on the event. The outbox's own count is of claims,
-- and a claim can also end on Storage trouble, or in a run that had no time left for the photo.
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.gateway_meet_media_unanswered(p_event_id bigint)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  UPDATE private.outbox o
  SET claimed_at = NULL, last_error = 'PHOTO_CHECK_UNAVAILABLE',
      payload = o.payload || jsonb_build_object('unanswered',
        coalesce((o.payload ->> 'unanswered')::integer, 0) + 1)
  WHERE o.id = p_event_id AND o.aggregate = 'meet_media' AND o.dispatched_at IS NULL;
$$;

-- ---------------------------------------------------------------------------
-- The media worker's report, restated whole from 20261202120000 (its latest definition). Changed:
-- `p_scan`; "automatic" now also needs a clean answer; the answer is kept; and the case and the
-- audit row say what it was. Dropped first, because a ninth argument beside the old function would
-- leave PostgREST two functions to choose from.
-- ---------------------------------------------------------------------------
DROP FUNCTION public.gateway_meet_media_ingested(text, uuid, text, text, text, integer, integer, text);
DROP FUNCTION private.meet_media_ingested(text, uuid, text, text, text, integer, integer, text);

CREATE FUNCTION private.meet_media_ingested(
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
  v_auto    boolean;
  v_verdict jsonb;
  v_label   jsonb := '{"review": "photo"}'::jsonb;
  v_ext     text := CASE p_mime WHEN 'image/jpeg' THEN 'jpg' WHEN 'image/png' THEN 'png'
                                WHEN 'image/webp' THEN 'webp' END;
  -- A strange answer is an unchecked photo, not an error: an error would be retried until the photo
  -- is stuck in `processing`.
  v_scan    jsonb := CASE WHEN jsonb_typeof(p_scan) = 'object' THEN p_scan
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
    SELECT mp.user_id, private.meet_photos_auto_approve(mp.country_code),
           private.meet_photo_scan_verdict(v_scan, mp.country_code)
    INTO v_owner, v_auto, v_verdict
    FROM public.meet_profiles mp WHERE mp.id = v_status.profile_id;
    -- Where a person looks at every photo anyway, a report without a check reads as it always did.
    IF v_verdict ->> 'scan' <> 'clean' AND (v_scan IS NOT NULL OR v_auto) THEN
      v_label := v_label || v_verdict;
    END IF;
    -- ADR-0031 and ADR-0065: live at once when the photo is clean, unless the caption is held (text
    -- keeps its human review).
    v_auto := v_auto AND v_verdict ->> 'scan' = 'clean' AND v_status.caption_labels IS NULL;
    UPDATE public.meet_statuses s
    SET state = CASE WHEN v_auto THEN 'live' ELSE 'pending_review' END,
        media_path = p_media_path, thumb_path = p_thumb_path, scan = v_scan,
        inbox_path = NULL, thumb_inbox_path = NULL, caption_labels = NULL
    WHERE s.id = p_id;
    IF v_auto THEN
      PERFORM private.audit_write('meet.status.auto_approve', 'public.meet_statuses', p_id::text,
        jsonb_build_object('state', 'processing'),
        jsonb_build_object('state', 'live', 'review_source', 'auto', 'scan', 'clean'), NULL);
      RETURN jsonb_build_object('accepted', true);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.moderation_cases c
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

  SELECT mp.user_id, private.meet_photos_auto_approve(mp.country_code),
         private.meet_photo_scan_verdict(v_scan, mp.country_code)
  INTO v_owner, v_auto, v_verdict
  FROM public.meet_profiles mp WHERE mp.id = v_photo.profile_id;
  IF v_verdict ->> 'scan' <> 'clean' AND (v_scan IS NOT NULL OR v_auto) THEN
    v_label := v_label || v_verdict;
  END IF;
  v_auto := v_auto AND v_verdict ->> 'scan' = 'clean';

  -- Approved at once, recorded as the system's decision with no reviewer.
  UPDATE public.meet_photos ph
  SET status = CASE WHEN v_auto THEN 'approved' ELSE 'pending_review' END,
      review_source = CASE WHEN v_auto THEN 'auto' END,
      reviewed_at = CASE WHEN v_auto THEN now() END,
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

  IF v_auto THEN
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
  RETURN jsonb_build_object('accepted', true);
END $$;

CREATE FUNCTION public.gateway_meet_media_ingested(
  p_kind text, p_id uuid, p_media_path text, p_thumb_path text, p_sha256 text, p_width integer,
  p_height integer, p_mime text, p_scan jsonb DEFAULT NULL)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT private.meet_media_ingested(p_kind, p_id, p_media_path, p_thumb_path, p_sha256, p_width,
                                     p_height, p_mime, p_scan);
$$;

-- ---------------------------------------------------------------------------
-- The queue's order, restated from 20261126120300 with the two lines about the check: a photo
-- Google found something in comes before one it could not look at, a first photo or not. Child
-- safety stays 1 and a member's report 2.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_case_priority(p_subject_kind text, p_labels jsonb)
RETURNS smallint
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT (CASE
    WHEN p_labels @> '[{"category": "underage"}]' OR p_labels @> '[{"category": "child_safety"}]'
      OR p_labels @> '[{"reason_code": "underage"}]' OR p_labels @> '[{"reason_code": "child_safety"}]'
      THEN 1
    WHEN p_labels @> '[{"review": "report"}]' THEN 2
    WHEN p_labels @> '[{"review": "photo", "scan": "flagged"}]' THEN 3
    WHEN p_labels @> '[{"review": "photo", "scan": "unavailable"}]' THEN 4
    WHEN p_labels @> '[{"review": "photo", "first_photo": true}]' THEN 3
    WHEN p_subject_kind IN ('meet_photo', 'meet_status') THEN 4
    ELSE 5 END)::smallint;
$$;
-- Which cases are priority 1 is unchanged, but an index may be built on this function's answer
-- (`moderation_cases_child_safety`), and an index is not told when its function is replaced.
REINDEX TABLE public.moderation_cases;

-- ---------------------------------------------------------------------------
-- What is already waiting when automatic approval is switched on for a country, restated whole
-- from 20261202120000. It approved every photo that waited for nothing but a look; now only those
-- Google found clean, by today's limits. The others keep waiting for a person.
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
    WHERE mp.id = ph.profile_id AND ph.status = 'pending_review'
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

-- ---------------------------------------------------------------------------
-- A case ends with the picture it is about. Now that photos wait in every country, far more cases
-- are open, and nothing closed one whose photo its owner took back or whose status ran out: it
-- stayed in the queue for good, held `meet_moderation_sla` at `warn`, kept an ended status and
-- Google's answer past their day, and a decision told the owner about something they had deleted.
--
-- It closes as superseded, so `private.meet_case_decided` does nothing to the content and tells
-- nobody. A case with a member's report or a child-safety category (priority 1) is about the person
-- too: it stays open. Triggers, because a deleted profile takes its photos with it.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_close_ended_case(p_subject_kind text, p_subject_id text)
RETURNS void
LANGUAGE sql
SET search_path = ''
AS $$
  UPDATE public.moderation_cases c
  SET status = 'overturned', reviewer_id = NULL, reviewed_at = now(),
      labels = c.labels || '[{"superseded": true}]'::jsonb
  WHERE c.subject_kind = p_subject_kind AND c.subject_id = p_subject_id AND c.status = 'open'
    AND private.meet_case_priority(c.subject_kind, c.labels) > 1
    AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(c.labels) l
                    WHERE coalesce(l ->> 'review', '') NOT IN ('photo', 'text'));
$$;

CREATE FUNCTION private.meet_waiting_content_ended()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  PERFORM private.meet_close_ended_case(TG_ARGV[0], OLD.id::text);
  RETURN NULL;
END $$;

-- Only what was waiting. Staff who take down an approved photo change it before they close its case
-- (`admin_meet_decide_photo`), and that decision is theirs.
CREATE TRIGGER meet_photos_waiting_removed AFTER UPDATE OF status ON public.meet_photos
  FOR EACH ROW WHEN (OLD.status = 'pending_review' AND NEW.status = 'removed')
  EXECUTE FUNCTION private.meet_waiting_content_ended('meet_photo');
CREATE TRIGGER meet_photos_waiting_deleted AFTER DELETE ON public.meet_photos
  FOR EACH ROW WHEN (OLD.status = 'pending_review')
  EXECUTE FUNCTION private.meet_waiting_content_ended('meet_photo');
CREATE TRIGGER meet_statuses_waiting_ended AFTER UPDATE OF state ON public.meet_statuses
  FOR EACH ROW WHEN (OLD.state = 'pending_review' AND NEW.state IN ('expired', 'removed'))
  EXECUTE FUNCTION private.meet_waiting_content_ended('meet_status');
CREATE TRIGGER meet_statuses_waiting_deleted AFTER DELETE ON public.meet_statuses
  FOR EACH ROW WHEN (OLD.state = 'pending_review')
  EXECUTE FUNCTION private.meet_waiting_content_ended('meet_status');

-- What was left behind before this.
DO $$
BEGIN
  PERFORM private.meet_close_ended_case(c.subject_kind, c.subject_id)
  FROM public.moderation_cases c
  WHERE c.status = 'open'
    AND ((c.subject_kind = 'meet_photo'
          AND NOT EXISTS (SELECT 1 FROM public.meet_photos ph
                          WHERE ph.id::text = c.subject_id AND ph.status <> 'removed'))
         OR (c.subject_kind = 'meet_status'
             AND NOT EXISTS (SELECT 1 FROM public.meet_statuses s
                             WHERE s.id::text = c.subject_id
                               AND s.state NOT IN ('expired', 'removed'))));
END $$;

-- Restated whole from 20261126120600 without its `meet_supersede_cases` call: the trigger does it,
-- and that call also closed the case when the status carried a child-safety caption or a report.
CREATE OR REPLACE FUNCTION public.meet_delete_status(p_idempotency_key text, p_status_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_status public.meet_statuses%ROWTYPE;
BEGIN
  PERFORM private.meet_require_exit(v_uid);
  IF p_status_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_delete_status',
    jsonb_build_object('status_id', p_status_id));
  IF v_claim IS NOT NULL THEN
    RETURN;
  END IF;
  SELECT s.* INTO v_status
  FROM public.meet_statuses s
  JOIN public.meet_profiles mp ON mp.id = s.profile_id
  WHERE s.id = p_status_id AND mp.user_id = v_uid
  FOR UPDATE OF s;
  IF v_status.id IS NULL THEN
    RAISE EXCEPTION 'ERR_MEET_STATUS_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_status.state <> 'removed' THEN
    UPDATE public.meet_statuses s SET state = 'removed', removed_at = now()
    WHERE s.id = p_status_id;
    PERFORM private.meet_erase_status_files(p_status_id);
  END IF;
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, NULL);
END $$;

-- ---------------------------------------------------------------------------
-- Grants. A function that was dropped has lost its own; `CREATE OR REPLACE` keeps them.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION
  private.meet_photo_scan_verdict(jsonb, char),
  private.meet_media_waiting(text, uuid),
  private.meet_media_ingested(text, uuid, text, text, text, integer, integer, text, jsonb),
  private.meet_close_ended_case(text, text),
  private.meet_waiting_content_ended(),
  public.gateway_meet_media_waiting(text, uuid),
  public.gateway_meet_media_unanswered(bigint),
  public.gateway_meet_media_ingested(text, uuid, text, text, text, integer, integer, text, jsonb)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
  public.gateway_meet_media_waiting(text, uuid),
  public.gateway_meet_media_unanswered(bigint),
  public.gateway_meet_media_ingested(text, uuid, text, text, text, integer, integer, text, jsonb)
TO service_role;
