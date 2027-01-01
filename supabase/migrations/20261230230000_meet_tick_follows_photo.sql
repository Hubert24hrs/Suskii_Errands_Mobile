-- The blue tick belongs to the photos a selfie was compared with (ADR-0072).
--
--   The approval   keeps the ids of the photos it was compared with
--                  (`meet_verifications.compared_photo_ids`), no copy of a picture, and the profile
--                  keeps which approval its tick comes from (`meet_profiles.photo_verification_id`).
--   The rule       the tick shows as long as the main photo others see, the first approved one, is
--                  one of those photos. More photos, one less, or another order among compared photos
--                  change nothing. When another photo becomes the main one the tick goes, at the
--                  moment others would see that photo, and when a compared one is first again it is
--                  back without a new selfie. `private.meet_refresh_tick` is the one place that
--                  decides it.
--   Where it runs  inside `private.meet_refresh_profile`, which every change of a photo's state
--                  already calls (sending, the worker's check, a member taking one away, staff, the
--                  backlog), and at the end of `meet_reorder_photos`, the one change that does not
--                  call it. Not a trigger on `meet_photos`: that would lock the profile before the
--                  audit log, and an approval locks them the other way round.
--   The member     gets one notice with the way to a new selfie. It is no refusal: nothing counts as
--                  a try and nothing has to be waited for.
--   Staff          the console may say which photos it showed (`p_photo_ids`). Without that, a yes counts
--                  for the photos that were on the list when this person first read it after the selfie
--                  came in.
--
-- `photo_verified_at` keeps its meaning for every reader, so older apps need nothing new. A tick no
-- approval stands behind (set by hand in test data) is left alone.

ALTER TABLE public.meet_verifications
  ADD COLUMN compared_photo_ids uuid[],
  ADD CONSTRAINT meet_verifications_compared
    CHECK (compared_photo_ids IS NULL OR status = 'approved');

-- Kept while the tick is away, so that it can come back; emptied when a person says that the face is
-- not the account's.
ALTER TABLE public.meet_profiles
  ADD COLUMN photo_verification_id uuid
    REFERENCES public.meet_verifications (id) ON DELETE SET NULL;
CREATE INDEX meet_profiles_photo_verification ON public.meet_profiles (photo_verification_id)
  WHERE photo_verification_id IS NOT NULL;

-- ---------------------------------------------------------------------------
-- The rule.
-- ---------------------------------------------------------------------------

-- The photo other members see first. The same test as `private.meet_card`; pgTAP 188 holds the two
-- together.
CREATE FUNCTION private.meet_main_photo(p_profile_id uuid)
RETURNS uuid
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT ph.id FROM public.meet_photos ph
  WHERE ph.profile_id = p_profile_id AND ph.status = 'approved'
    AND ph.media_path IS NOT NULL AND ph.thumb_path IS NOT NULL
  ORDER BY ph.position LIMIT 1;
$$;

-- Whether Meet would let this person start a new selfie today, apart from the few tries a day. The
-- suspension is asked for by itself because newer guidelines, which the person can read and accept,
-- hide it in `meet_access_refusal`.
CREATE FUNCTION private.meet_may_take_selfie(p_user uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.meet_profiles mp
                 WHERE mp.user_id = p_user AND mp.status <> 'removed')
     AND private.meet_suspended_until(p_user) IS NULL
     AND coalesce(private.meet_access_refusal(p_user, 'meet.photo_verification', false), '')
         IN ('', 'ERR_MEET_GUIDELINES_OUTDATED');
$$;

-- A notice that asks for a new selfie, only to somebody who can take one. A notice that cannot be
-- written stops nothing: the photo check and the tick go on without it.
CREATE FUNCTION private.meet_ask_for_selfie(p_user uuid, p_body_key text)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF NOT private.meet_may_take_selfie(p_user) THEN
    RETURN false;
  END IF;
  PERFORM private.notify(p_user, 'meet_account', 'notification.meet.verification.title', p_body_key,
                         '{}'::jsonb, '/meet/me/verify');
  RETURN true;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'a notice about a Meet selfie was not written (%)', SQLSTATE;
  RETURN false;
END $$;

-- Puts the tick where the rule wants it and answers whether it shows. Without a photo others see,
-- nothing changes: there is nothing the tick could say something wrong about.
CREATE FUNCTION private.meet_refresh_tick(p_profile_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_profile  public.meet_profiles%ROWTYPE;
  v_main     uuid;
  v_compared boolean;
  v_decided  timestamptz;
BEGIN
  -- The lock comes before the photos are read: an approval and a new main photo in the same moment
  -- wait for each other here, and the second one sees what the first one did.
  SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.id = p_profile_id FOR UPDATE;
  IF v_profile.status = 'removed' OR v_profile.photo_verification_id IS NULL THEN
    RETURN v_profile.photo_verified_at IS NOT NULL;
  END IF;
  v_main := private.meet_main_photo(p_profile_id);
  IF v_main IS NULL THEN
    RETURN v_profile.photo_verified_at IS NOT NULL;
  END IF;

  SELECT v_main = ANY (v.compared_photo_ids), v.decided_at INTO v_compared, v_decided
  FROM public.meet_verifications v WHERE v.id = v_profile.photo_verification_id;
  IF coalesce(v_compared, false) THEN
    IF v_profile.photo_verified_at IS NULL THEN
      UPDATE public.meet_profiles mp SET photo_verified_at = v_decided WHERE mp.id = p_profile_id;
    END IF;
    RETURN true;
  END IF;

  IF v_profile.photo_verified_at IS NOT NULL THEN
    UPDATE public.meet_profiles mp SET photo_verified_at = NULL WHERE mp.id = p_profile_id;
    -- Told once: not again while the last word about their selfie is this one from today, and not
    -- while a selfie waits, because its answer comes anyway.
    IF NOT EXISTS (SELECT 1 FROM public.meet_verifications v
                   WHERE v.user_id = v_profile.user_id AND v.status = 'submitted')
       AND NOT coalesce(
         (SELECT n.body_key = 'notification.meet.verification.photo_changed'
          FROM public.notifications n
          WHERE n.user_id = v_profile.user_id
            AND n.title_key = 'notification.meet.verification.title'
            AND n.created_at > now() - interval '24 hours'
          ORDER BY n.id DESC LIMIT 1), false) THEN
      PERFORM private.meet_ask_for_selfie(v_profile.user_id,
                                          'notification.meet.verification.photo_changed');
    END IF;
  END IF;
  RETURN false;
END $$;

-- Restated whole from 20261203130000_meet_first_active_visible; only the call of `meet_refresh_tick`
-- is new. Somebody without an approval costs nothing more than before.
CREATE OR REPLACE FUNCTION private.meet_refresh_profile(p_profile_id uuid)
RETURNS text
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_profile  public.meet_profiles%ROWTYPE;
  v_approved integer;
  v_any      integer;
  v_status   text;
BEGIN
  SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.id = p_profile_id FOR UPDATE;
  IF NOT FOUND OR v_profile.status = 'removed' THEN
    RETURN v_profile.status;
  END IF;
  SELECT (count(*) FILTER (WHERE ph.status = 'approved'))::integer,
         (count(*) FILTER (WHERE ph.status IN ('processing', 'pending_review', 'approved')))::integer
  INTO v_approved, v_any
  FROM public.meet_photos ph WHERE ph.profile_id = p_profile_id;
  v_status := CASE
    WHEN v_profile.text_moderation = 'clean' AND v_approved > 0
         AND v_profile.area_geohash IS NOT NULL THEN 'active'
    WHEN v_any > 0 THEN 'pending_review'
    ELSE 'draft' END;
  IF v_status IS DISTINCT FROM v_profile.status
     OR (v_profile.discoverable AND v_status <> 'active')
     OR (v_status = 'active' AND v_profile.newcomer_until IS NULL) THEN
    UPDATE public.meet_profiles mp
    SET status = v_status,
        discoverable = CASE
          WHEN v_status <> 'active' THEN false
          WHEN mp.newcomer_until IS NULL THEN true
          ELSE mp.discoverable END,
        newcomer_until = CASE WHEN v_status = 'active'
                              THEN coalesce(mp.newcomer_until, now() + interval '24 hours')
                              ELSE mp.newcomer_until END
    WHERE mp.id = p_profile_id;
  END IF;
  IF v_profile.photo_verification_id IS NOT NULL THEN
    PERFORM private.meet_refresh_tick(p_profile_id);
  END IF;
  RETURN v_status;
END $$;

-- Restated whole from 20261126120200_meet_v5_identity; only the call of `meet_refresh_tick` is new.
CREATE OR REPLACE FUNCTION public.meet_reorder_photos(p_idempotency_key text, p_photo_ids uuid[])
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_profile uuid;
  v_claim   jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.v5', false);
  IF p_photo_ids IS NULL OR cardinality(p_photo_ids) = 0 OR array_position(p_photo_ids, NULL) IS NOT NULL
     OR cardinality(p_photo_ids) <> (SELECT count(DISTINCT i) FROM unnest(p_photo_ids) i) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_reorder_photos',
    jsonb_build_object('photo_ids', p_photo_ids));
  IF v_claim IS NOT NULL THEN
    RETURN;
  END IF;

  SELECT mp.id INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = v_uid FOR UPDATE;
  IF EXISTS (SELECT 1 FROM unnest(p_photo_ids) i (id)
             WHERE NOT EXISTS (SELECT 1 FROM public.meet_photos ph
                               WHERE ph.id = i.id AND ph.profile_id = v_profile
                                 AND ph.status IN ('processing', 'pending_review', 'approved'))) THEN
    RAISE EXCEPTION 'ERR_MEET_PHOTO_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF (SELECT count(*) FROM public.meet_photos ph
      WHERE ph.profile_id = v_profile
        AND ph.status IN ('processing', 'pending_review', 'approved')) <> cardinality(p_photo_ids) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'every photo, once';
  END IF;
  UPDATE public.meet_photos ph SET position = (o.n - 1)::smallint
  FROM unnest(p_photo_ids) WITH ORDINALITY o (id, n)
  WHERE ph.id = o.id AND ph.position IS DISTINCT FROM (o.n - 1)::smallint;
  PERFORM private.meet_refresh_tick(v_profile);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, NULL);
END $$;

-- ---------------------------------------------------------------------------
-- The approval.
-- ---------------------------------------------------------------------------

-- Since when a photo is on the list that staff compare a selfie with: since its own check ended. For a
-- photo that was let through that is `reviewed_at`. One that waits for a person got its case at that
-- moment, and `reviewed_at` only with that person's decision. Both are the start of the report about the
-- check, so ten seconds are added for the report itself. A photo without either (made by hand in test
-- data) was there from the start.
CREATE FUNCTION private.meet_photo_shown_from(p_photo_id uuid)
RETURNS timestamptz
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce(
           least(ph.reviewed_at, (SELECT min(c.created_at) FROM public.moderation_cases c
                                  WHERE c.subject_kind = 'meet_photo' AND c.subject_id = ph.id::text))
             + interval '10 seconds',
           ph.created_at)
  FROM public.meet_photos ph WHERE ph.id = p_photo_id;
$$;

-- Everything a yes does, for whoever may say it. The caller has checked that they may, and has
-- written the audit line first: the audit log is locked before a profile everywhere in Meet.
--
-- The audit line and this call are one step. A caller that gets NULL raises, so that the line goes
-- away again. One that wants to go on after that puts both into a block with an exception handler.
-- Otherwise the log says yes to a selfie that still waits.
--
-- `p_photo_ids` are the photos that were really looked at, and the main photo has to be one of them:
-- if it is not, it changed while somebody was comparing, nothing is written, and the comparison is
-- made again. A photo that waits for a person (`pending_review`) counts as well: staff see it next to
-- the selfie, and it becomes the main photo only once it is approved.
--
-- Without ids (a console that does not send them) it is the photos that were on the list when this
-- person first read it after the selfie came in. The first time and not the last: a selfie that is open
-- keeps the photos it was opened with, however often the list is read again behind it. With no list
-- since then it is the photos that were ready when the selfie came in. A yes that no person gives has to
-- name its photos.
--
-- Answers whether the tick shows. False only without ids, when the main photo is not one of those: the
-- member is then asked for a new selfie instead of being told that they are verified. NULL when nothing
-- was approved: no waiting selfie, no profile, none of the photos is there any more, the main photo is
-- not among `p_photo_ids`, or neither a photo nor a person is named.
CREATE FUNCTION private.meet_approve_verification(
  p_verification_id uuid, p_photo_ids uuid[], p_decided_by uuid)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_row     public.meet_verifications%ROWTYPE;
  v_profile uuid;
  v_ids     uuid[];
  v_listed  timestamptz;
  v_main    uuid;
  v_tick    boolean;
BEGIN
  IF p_photo_ids IS NULL AND p_decided_by IS NULL THEN
    RETURN NULL;
  END IF;
  SELECT * INTO v_row FROM public.meet_verifications v WHERE v.id = p_verification_id FOR UPDATE;
  IF v_row.status IS DISTINCT FROM 'submitted' THEN
    RETURN NULL;
  END IF;
  -- Before the photos are read, for the reason given in `meet_refresh_tick`.
  SELECT mp.id INTO v_profile FROM public.meet_profiles mp
  WHERE mp.user_id = v_row.user_id AND mp.status <> 'removed' FOR UPDATE;
  SELECT array_agg(ph.id ORDER BY ph.position) INTO v_ids
  FROM public.meet_photos ph
  WHERE ph.profile_id = v_profile AND ph.status IN ('approved', 'pending_review')
    AND (p_photo_ids IS NULL OR ph.id = ANY (p_photo_ids));
  IF v_ids IS NULL THEN
    RETURN NULL;
  END IF;
  IF p_photo_ids IS NULL THEN
    -- `admin_meet_verification_queue` writes this line. Ten seconds earlier as well, for a selfie that
    -- came in while the list was being read.
    SELECT coalesce(min(l.created_at), v_row.submitted_at) INTO v_listed
    FROM audit.log l
    WHERE l.actor_id = p_decided_by AND l.action = 'meet.verification_queue.read'
      AND l.created_at >= v_row.submitted_at - interval '10 seconds';
    SELECT coalesce(array_agg(ph.id ORDER BY ph.position), '{}'::uuid[]) INTO v_ids
    FROM public.meet_photos ph
    WHERE ph.id = ANY (v_ids) AND private.meet_photo_shown_from(ph.id) <= v_listed;
  END IF;

  v_main := private.meet_main_photo(v_profile);
  v_tick := CASE WHEN v_main IS NULL THEN cardinality(v_ids) > 0 ELSE v_main = ANY (v_ids) END;
  IF NOT v_tick AND p_photo_ids IS NOT NULL THEN
    RETURN NULL;
  END IF;
  UPDATE public.meet_verifications v
  SET status = 'approved', decided_by = p_decided_by, decided_at = now(),
      compared_photo_ids = v_ids,
      purge_after = now() + make_interval(days => private.meet_retention_days(
                                            'verification_selfie_days', 30))
  WHERE v.id = p_verification_id;
  UPDATE public.meet_profiles mp
  SET photo_verification_id = p_verification_id,
      photo_verified_at = CASE WHEN v_tick THEN now() END
  WHERE mp.id = v_profile;

  IF v_tick THEN
    PERFORM private.notify(v_row.user_id, 'meet_account', 'notification.meet.verification.title',
      'notification.meet.verification.approved', '{}'::jsonb, '/meet/me/verify');
  ELSE
    PERFORM private.meet_ask_for_selfie(v_row.user_id,
                                        'notification.meet.verification.photo_changed');
  END IF;
  RETURN v_tick;
END $$;

-- A person's decision on a waiting attempt. Restated whole from 20261126120800_meet_v5_verification.
-- New:
--   * `p_photo_ids`, the photos the console really showed next to the selfie. Only an approval reads
--     it, and a console that does not know it can leave it out.
--   * a yes goes through `meet_approve_verification`. With no photo to compare with there is no yes
--     (`ERR_MEET_PHOTO_NOT_FOUND`), and none either when the member's main photo is not one of those
--     that were shown (`ERR_ILLEGAL_TRANSITION`: look at the attempt again).
--   * `not_same_person` and `underage_appearance` also end the approval behind the tick, so no change
--     of the photos brings it back.
--   * the notice about a refusal says that the person can try again, so it goes only to somebody Meet
--     lets in.
--   * the answer also says whether the profile shows the tick now (`verified`) and whether the person
--     can start again (`can_try_again`).
DROP FUNCTION public.admin_meet_decide_verification(text, uuid, boolean, text);
CREATE FUNCTION public.admin_meet_decide_verification(
  p_idempotency_key text, p_verification_id uuid, p_approve boolean, p_reason_code text,
  p_photo_ids uuid[] DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_row     public.meet_verifications%ROWTYPE;
  v_profile public.meet_profiles%ROWTYPE;
  v_status  text;
  v_report  uuid;
  v_again   boolean;
  v_result  jsonb;
BEGIN
  IF NOT private.has_admin_role(ARRAY['verification_officer', 'meet_moderator',
       'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  IF p_verification_id IS NULL OR p_approve IS NULL
     OR (p_approve AND p_reason_code IS NOT NULL)
     OR (NOT p_approve AND (p_reason_code IS NULL OR p_reason_code NOT IN (
           'pose_mismatch', 'not_same_person', 'not_clear', 'no_face', 'underage_appearance',
           'other')))
     OR (p_approve AND p_photo_ids IS NOT NULL
         AND (cardinality(p_photo_ids) NOT BETWEEN 1 AND 20
              OR array_position(p_photo_ids, NULL) IS NOT NULL)) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'admin_meet_decide_verification',
    jsonb_build_object('verification_id', p_verification_id, 'approve', p_approve,
                       'reason_code', p_reason_code)
    || CASE WHEN p_approve AND p_photo_ids IS NOT NULL
            THEN jsonb_build_object('photo_ids', p_photo_ids) ELSE '{}'::jsonb END);
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT * INTO v_row FROM public.meet_verifications v WHERE v.id = p_verification_id FOR UPDATE;
  SELECT * INTO v_profile FROM public.meet_profiles mp
  WHERE mp.user_id = v_row.user_id AND mp.status <> 'removed';
  IF v_row.id IS NULL OR v_profile.id IS NULL
     OR NOT private.admin_may_read_country(v_profile.country_code,
              ARRAY['verification_officer', 'meet_moderator']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_MEET_VERIFICATION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_row.user_id = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501', DETAIL = 'your own verification';
  END IF;
  IF v_row.status <> 'submitted' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  IF p_approve AND EXISTS (SELECT 1 FROM unnest(p_photo_ids) i (id)
                           WHERE NOT EXISTS (SELECT 1 FROM public.meet_photos ph
                                             WHERE ph.id = i.id AND ph.profile_id = v_profile.id)) THEN
    RAISE EXCEPTION 'ERR_MEET_PHOTO_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  v_status := CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END;
  PERFORM private.audit_write('meet.verification.decide', 'public.meet_verifications',
    p_verification_id::text, jsonb_build_object('status', v_row.status),
    jsonb_build_object('status', v_status, 'reason_code', p_reason_code), p_reason_code);

  IF p_approve THEN
    IF private.meet_approve_verification(p_verification_id, p_photo_ids, v_uid) IS NULL THEN
      IF p_photo_ids IS NOT NULL AND private.meet_main_photo(v_profile.id) IS NOT NULL THEN
        RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
          DETAIL = 'the main photo is not among them';
      END IF;
      RAISE EXCEPTION 'ERR_MEET_PHOTO_NOT_FOUND' USING ERRCODE = 'P0001';
    END IF;
  ELSE
    UPDATE public.meet_verifications v
    SET status = v_status, reason_code = p_reason_code, decided_by = v_uid, decided_at = now(),
        purge_after = now() + make_interval(days => private.meet_retention_days(
                                              'verification_selfie_days', 30))
    WHERE v.id = p_verification_id;
    IF p_reason_code IN ('not_same_person', 'underage_appearance') THEN
      UPDATE public.meet_profiles mp SET photo_verified_at = NULL, photo_verification_id = NULL
      WHERE mp.id = v_profile.id
        AND (mp.photo_verified_at IS NOT NULL OR mp.photo_verification_id IS NOT NULL);
    END IF;
  END IF;
  IF p_reason_code = 'underage_appearance' THEN
    UPDATE public.meet_profiles mp
    SET hold_reason = coalesce(mp.hold_reason, 'underage_report'),
        hold_at = coalesce(mp.hold_at, now())
    WHERE mp.id = v_profile.id;
    INSERT INTO public.meet_reports (origin, subject_user_id, subject_profile_id, subject_kind,
                                     subject_id, reason_code, priority, held_subject, sla_due_at)
    VALUES ('system', v_row.user_id, v_profile.id, 'meet_profile', v_profile.id::text, 'underage',
            1, true, private.meet_sla_due(1::smallint, now()))
    RETURNING id INTO v_report;
    INSERT INTO public.meet_report_evidence (report_id, snapshot)
    VALUES (v_report, jsonb_build_object('kind', 'verification',
                                         'verification_id', p_verification_id,
                                         'decision', 'underage_appearance', 'decided_by', v_uid,
                                         'first_name', v_profile.first_name));
  END IF;
  v_again := private.meet_may_take_selfie(v_row.user_id);
  IF NOT p_approve AND v_again THEN
    PERFORM private.notify(v_row.user_id, 'meet_account', 'notification.meet.verification.title',
      'notification.meet.verification.rejected', '{}'::jsonb, '/meet/me/verify');
  END IF;

  v_result := jsonb_build_object(
    'verification_id', p_verification_id, 'status', v_status,
    'verified', (SELECT mp.photo_verified_at IS NOT NULL FROM public.meet_profiles mp
                 WHERE mp.id = v_profile.id),
    'can_try_again', v_again);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- ---------------------------------------------------------------------------
-- What the member's own app reads.
-- ---------------------------------------------------------------------------

-- Restated whole from 20261126120200_meet_v5_identity. New: `compared` on every photo (the tick's
-- approval was given with it), and `verification`: `main_photo_changed` while the tick is away
-- because of the main photo, `in_review` while a selfie waits for its answer.
CREATE OR REPLACE FUNCTION public.meet_get_my_profile()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_profile  public.meet_profiles%ROWTYPE;
  v_compared uuid[];
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.v5', false);
  SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  SELECT v.compared_photo_ids INTO v_compared
  FROM public.meet_verifications v WHERE v.id = v_profile.photo_verification_id;
  RETURN jsonb_build_object(
    'profile', private.meet_own_profile_json(v_profile.id),
    'photos', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                 'id', ph.id, 'position', ph.position, 'status', ph.status,
                 -- An underage-appearance rejection opens a child-safety review (RB-17); naming
                 -- it would tell the person what was noticed.
                 'reason_code', CASE WHEN ph.reason_code = 'underage_appearance' THEN 'other'
                                     ELSE ph.reason_code END,
                 'failure_reason', ph.failure_reason,
                 'media_path', ph.media_path, 'thumb_path', ph.thumb_path,
                 'compared', coalesce(ph.id = ANY (v_compared), false))
                 ORDER BY ph.position, ph.created_at), '[]'::jsonb)
               FROM public.meet_photos ph
               WHERE ph.profile_id = v_profile.id AND ph.status <> 'removed'),
    'verification', jsonb_build_object(
      'main_photo_changed', v_profile.photo_verification_id IS NOT NULL
                            AND v_profile.photo_verified_at IS NULL,
      'in_review', EXISTS (SELECT 1 FROM public.meet_verifications v
                           WHERE v.user_id = v_uid AND v.status = 'submitted')),
    'prompts', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                  'id', pr.id, 'prompt_key', pr.prompt_key, 'answer', pr.answer,
                  'position', pr.position, 'moderation', pr.moderation)
                  ORDER BY pr.position), '[]'::jsonb)
                FROM public.meet_prompts pr
                WHERE pr.profile_id = v_profile.id AND pr.moderation <> 'removed'),
    'prefs', (SELECT jsonb_build_object('seeking', coalesce(dp.seeking, 'everyone'),
                       'age_min', coalesce(dp.age_min, private.meet_min_age()),
                       'age_max', coalesce(dp.age_max, 60),
                       'max_band_km', coalesce(dp.max_band_km, 50),
                       'intents', to_jsonb(coalesce(dp.intents, '{}'::text[])))
              FROM (SELECT v_uid AS user_id) me
              LEFT JOIN public.meet_discovery_prefs dp ON dp.user_id = me.user_id),
    'privacy', jsonb_build_object(
      'hide_from_errand_contacts', coalesce(v_profile.hide_from_errand_contacts, true),
      'show_gender', coalesce(v_profile.show_gender, false),
      'read_receipts', coalesce(v_profile.read_receipts, true)),
    'catalogue', jsonb_build_object(
      'interests', (SELECT coalesce(jsonb_agg(k.key ORDER BY k.sort, k.key), '[]'::jsonb)
                    FROM public.meet_interest_keys k WHERE k.active),
      'prompts', (SELECT coalesce(jsonb_agg(k.key ORDER BY k.sort, k.key), '[]'::jsonb)
                  FROM public.meet_prompt_keys k WHERE k.active)));
END $$;

-- ---------------------------------------------------------------------------
-- The members who have the tick already.
-- ---------------------------------------------------------------------------

-- Gives a tick that has no approval behind it the member's last approval, with the photos staff could
-- see when it was decided, and then asks the rule. A tick with no approval at all stays as it is. Safe
-- to run again.
CREATE FUNCTION private.meet_adopt_ticks()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_due   record;
  v_count integer := 0;
BEGIN
  FOR v_due IN
    SELECT mp.id AS profile_id, a.id AS verification_id, a.decided_at
    FROM public.meet_profiles mp
    CROSS JOIN LATERAL (SELECT v.id, v.decided_at FROM public.meet_verifications v
                        WHERE v.user_id = mp.user_id AND v.status = 'approved'
                          AND v.decided_at >= mp.created_at
                        ORDER BY v.decided_at DESC, v.id DESC LIMIT 1) a
    WHERE mp.photo_verified_at IS NOT NULL AND mp.photo_verification_id IS NULL
      AND mp.status <> 'removed'
    ORDER BY mp.id
  LOOP
    PERFORM 1 FROM public.meet_profiles mp
    WHERE mp.id = v_due.profile_id AND mp.photo_verified_at IS NOT NULL
      AND mp.photo_verification_id IS NULL
    FOR UPDATE;
    CONTINUE WHEN NOT FOUND;
    UPDATE public.meet_verifications v
    SET compared_photo_ids = (SELECT coalesce(array_agg(ph.id ORDER BY ph.position), '{}'::uuid[])
                              FROM public.meet_photos ph
                              WHERE ph.profile_id = v_due.profile_id
                                AND ph.status IN ('approved', 'pending_review')
                                AND private.meet_photo_shown_from(ph.id) <= v_due.decided_at)
    WHERE v.id = v_due.verification_id AND v.compared_photo_ids IS NULL;
    UPDATE public.meet_profiles mp SET photo_verification_id = v_due.verification_id
    WHERE mp.id = v_due.profile_id;
    PERFORM private.meet_refresh_tick(v_due.profile_id);
    v_count := v_count + 1;
  END LOOP;
  RETURN v_count;
END $$;

-- ---------------------------------------------------------------------------
-- Rights.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION
  private.meet_main_photo(uuid),
  private.meet_may_take_selfie(uuid),
  private.meet_ask_for_selfie(uuid, text),
  private.meet_refresh_tick(uuid),
  private.meet_photo_shown_from(uuid),
  private.meet_approve_verification(uuid, uuid[], uuid),
  private.meet_adopt_ticks()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION
  public.admin_meet_decide_verification(text, uuid, boolean, text, uuid[])
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.admin_meet_decide_verification(text, uuid, boolean, text, uuid[])
  TO authenticated;

SELECT private.meet_adopt_ticks();
