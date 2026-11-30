-- Meet v5 M1, part 9 (`docs/plan/meet-v5-design.md` §2.4, §2.7, §3.2.7, §4.2 State and
-- eligibility, §4.3, §8.5; §9 M1-PR9; D3, D13, D15, D25; OD-41): photo verification, and the photo
-- statuses M1-PR7 left waiting for it. **No money.**
--
--   Verification  `meet_verifications`, one row per attempt. `meet_verification_pose` hands out a
--                 pose (ten minutes to take the selfie); the app uploads one JPEG to
--                 `meet-verify/<uid>/<verification_id>.jpg` (the upload policy now admits exactly
--                 that name, for an issued pose that has not expired, so the bucket cannot be
--                 filled by a script); `meet_submit_verification` needs the person's **biometric
--                 consent** (`record_consent('biometric')`, whose row id is kept on the attempt) and
--                 puts it in front of a person. Five poses a day.
--   Review        `admin_meet_verification_queue`, `admin_meet_decide_verification` and
--                 `admin_meet_verification_access`, for `verification_officer`, `meet_moderator`
--                 (both in country scope) and `super_admin`. **Nobody reviews their own attempt**,
--                 and nobody opens their own selfie. The selfie is reached only through
--                 `kyc-document-url` (`subject: 'meet_verification'`), which calls
--                 `admin_meet_verification_access` as the officer: aal2, a TOTP code entered in the
--                 last five minutes (`private.require_recent_mfa`), the role and the scope, and the
--                 row in `audit.kyc_access` (and `audit.log`) is written **before** the path is
--                 returned; only then does the service role sign it, for 300 s. A verification
--                 officer may also read the profile's photos in `meet-media` while an attempt of
--                 that profile waits (`meet_media_visible_to`), which is what the comparison needs
--                 and nothing more. Approval sets `meet_profiles.photo_verified_at`: the blue tick
--                 every card already draws, and the key to photo statuses; a later rejection as
--                 `not_same_person` or `underage_appearance` withdraws it. A rejection for
--                 `underage_appearance` puts the profile on a discovery hold with a priority-1
--                 child-safety review, as a photo rejected for the same reason does.
--   Purge         `private.meet_purge_verifications` (cron `meet-verify-purge`, daily): an issued
--                 pose past its ten minutes becomes `expired`; a selfie is erased
--                 (`storage.erase_object` on `meet-verify`, aggregate the uid, the folder the
--                 storage worker checks) `meet.retention.verification_selfie_days` (30) after the
--                 decision, or at once when its profile is gone before review, **unless** an open
--                 under-18 or child-safety report holds the person: then it waits for that report
--                 `[A]`; and a file nobody submitted is erased after a day.
--   Photo         M1-PR7 built text statuses and left `kind 'photo'` answering
--   statuses      `ERR_FEATURE_UNAVAILABLE` for a verified profile. Built here: `meet_post_status`
--                 takes the two inbox files, the media worker ingests `kind 'status'` to
--                 `meet-media/<profile_id>/s/<status_id>.<ext>` and its thumbnail to
--                 `.../s/<thumb_id>.<ext>` (`thumb_id` = `md5(status_id || ':thumb')`, carried in the
--                 event, so the thumbnail lives in the one folder the erase allowlist names, `s/`),
--                 `gateway_meet_media_ingested` puts it in `pending_review` behind a `meet_status`
--                 case labelled `review: photo` (OD-41: a person sees it first; the poster is told
--                 the outcome), and `meet_media_visible_to` gains the `s/` branch: the poster, staff
--                 in scope, and a live status's audience (`meet_status_audience`), never through a
--                 signed URL but staff's. A status's 24 hours run from posting, review included `[A]`.
--
-- Restated whole from their latest definitions, each said again where it is restated:
-- `private.meet_upload_allowed`, `private.meet_sweep_inbox`, `private.meet_media_failed`
-- (20261126120200); `private.meet_media_ingested`, `private.meet_media_visible_to`
-- (20261126120300); `public.meet_post_status` (20261126120600); and
-- `private.meet_collect_personal_data`, `private.meet_erase_account` (20261126120700). The five
-- verification stubs of 20261126120100 get their bodies with the same signatures and grants.
--
-- **1.4.0 calls nothing here**, and no shared object outside Meet changes.

-- ---------------------------------------------------------------------------
-- The table (§3.2.7). Functions are the only door: no client role, and not the service role,
-- holds a privilege on it.
-- ---------------------------------------------------------------------------
CREATE TABLE public.meet_verifications (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id         uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  pose_key        text NOT NULL CHECK (pose_key IN ('two_fingers_left', 'thumb_up', 'hand_on_chin',
                                                    'touch_ear', 'wave_right', 'point_up')),
  pose_expires_at timestamptz NOT NULL,
  selfie_path     text,
  -- The `consents` row that said yes to biometric processing when the selfie was submitted.
  consent_id      bigint,
  status          text NOT NULL DEFAULT 'issued'
                  CHECK (status IN ('issued', 'submitted', 'approved', 'rejected', 'expired')),
  reason_code     text CHECK (reason_code IN ('pose_mismatch', 'not_same_person', 'not_clear',
                                              'no_face', 'underage_appearance', 'other')),
  submitted_at    timestamptz,
  decided_by      uuid,
  decided_at      timestamptz,
  purge_after     timestamptz,
  purged_at       timestamptz,
  -- Set by an account erasure that an open under-18 or child-safety report held back: once the
  -- purge has erased the selfie, the row itself goes, which is what the erasure would have done.
  delete_on_purge boolean NOT NULL DEFAULT false,
  created_at      timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT meet_verifications_path
    CHECK (selfie_path IS NULL OR selfie_path = user_id::text || '/' || id::text || '.jpg'),
  CONSTRAINT meet_verifications_submitted
    CHECK (status <> 'submitted' OR (selfie_path IS NOT NULL AND submitted_at IS NOT NULL
                                     AND consent_id IS NOT NULL)),
  CONSTRAINT meet_verifications_decided
    CHECK ((status IN ('approved', 'rejected')) = (decided_at IS NOT NULL)),
  CONSTRAINT meet_verifications_reason
    CHECK ((status = 'rejected') = (reason_code IS NOT NULL)),
  CONSTRAINT meet_verifications_purged CHECK (purged_at IS NULL OR selfie_path IS NULL)
);
CREATE INDEX meet_verifications_user ON public.meet_verifications (user_id, created_at DESC);
CREATE INDEX meet_verifications_queue ON public.meet_verifications (submitted_at)
  WHERE status = 'submitted';
CREATE INDEX meet_verifications_purge ON public.meet_verifications (purge_after)
  WHERE selfie_path IS NOT NULL;
CREATE INDEX meet_verifications_selfie ON public.meet_verifications (selfie_path)
  WHERE selfie_path IS NOT NULL;

ALTER TABLE public.meet_verifications ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_verifications FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.meet_verifications FROM PUBLIC, anon, authenticated, service_role;

-- A photo status's held caption (M1-PR9 review): the labels its screen gave at posting, kept until
-- the worker has stored the photo, when one case carries both reviews (`meet_media_ingested`). A
-- case opened at posting could be decided before there was a photo to look at.
ALTER TABLE public.meet_statuses ADD COLUMN caption_labels jsonb
  CHECK (caption_labels IS NULL OR jsonb_typeof(caption_labels) = 'array');

-- ---------------------------------------------------------------------------
-- Helpers.
-- ---------------------------------------------------------------------------

-- Whether an open under-18 or child-safety report names this person: their selfie is then kept
-- past its 30 days, and past an erasure, until the report closes `[A]`. It may be what the review
-- needs, and it is the one copy of their face that is not a profile photo they chose.
CREATE FUNCTION private.meet_verification_held(p_user uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.meet_reports r
                 WHERE r.subject_user_id = p_user
                   AND r.reason_code IN ('underage', 'child_safety')
                   AND r.status IN ('open', 'reviewing', 'escalated'));
$$;

-- Whether a staff member may review this attempt: the role, the profile's country in their scope
-- (super_admin is never scoped), and never their own.
CREATE FUNCTION private.meet_may_review_verification(p_user uuid, p_country char(2))
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT p_user IS DISTINCT FROM auth.uid()
     AND private.admin_may_read_country(p_country,
           ARRAY['verification_officer', 'meet_moderator']::public.admin_role[]);
$$;

-- A selfie's file, queued for the storage worker (§2.7: `meet-verify` paths are
-- `<uid>/<verification_id>.jpg`, and the event's aggregate is the folder).
CREATE FUNCTION private.meet_erase_selfie(p_path text)
RETURNS void
LANGUAGE sql
SET search_path = ''
AS $$
  SELECT private.emit_event('storage', split_part(p_path, '/', 1), 'storage.erase_object',
    jsonb_build_object('bucket', 'meet-verify', 'path', p_path));
  SELECT NULL::void;
$$;

-- ---------------------------------------------------------------------------
-- Client verbs (§4.2), replacing the 20261126120100 stubs with the same signatures and grants.
-- ---------------------------------------------------------------------------

-- A pose to copy in the selfie, valid ten minutes. A person with an attempt already waiting for a
-- person gets that one back (`status: 'submitted'`, no new pose), so the app can say "in review";
-- otherwise any earlier unanswered pose lapses. Five poses a day (`ERR_MEET_RATE_LIMITED`). A
-- verified person may verify again (after changing their photos, say); the tick stays meanwhile,
-- and goes if a person rejects the new attempt as not the same person or as appearing under 18.
CREATE OR REPLACE FUNCTION public.meet_verification_pose(p_idempotency_key text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_waiting public.meet_verifications%ROWTYPE;
  v_pose    text;
  v_id      uuid;
  v_expires timestamptz := now() + interval '10 minutes';
  v_result  jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.photo_verification', false);
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_verification_pose',
    '{}'::jsonb);
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.meet_profiles mp
                 WHERE mp.user_id = v_uid AND mp.status <> 'removed') THEN
    RAISE EXCEPTION 'ERR_MEET_PROFILE_INCOMPLETE' USING ERRCODE = 'P0001';
  END IF;
  -- One person's attempts in order: two taps at once cannot both get past the daily count.
  PERFORM 1 FROM public.meet_profiles mp WHERE mp.user_id = v_uid FOR UPDATE;

  SELECT * INTO v_waiting FROM public.meet_verifications v
  WHERE v.user_id = v_uid AND v.status = 'submitted'
  ORDER BY v.submitted_at DESC LIMIT 1;
  IF v_waiting.id IS NOT NULL THEN
    v_result := jsonb_build_object('verification_id', v_waiting.id, 'pose_key', v_waiting.pose_key,
                                   'expires_at', NULL, 'status', 'submitted');
    PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
    RETURN v_result;
  END IF;
  IF (SELECT count(*) FROM public.meet_verifications v
      WHERE v.user_id = v_uid AND v.created_at > now() - interval '24 hours') >= 5 THEN
    RAISE EXCEPTION 'ERR_MEET_RATE_LIMITED' USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.meet_verifications v SET status = 'expired'
  WHERE v.user_id = v_uid AND v.status = 'issued';
  v_pose := (ARRAY['two_fingers_left', 'thumb_up', 'hand_on_chin', 'touch_ear', 'wave_right',
                   'point_up'])[1 + floor(random() * 6)::integer];
  INSERT INTO public.meet_verifications (user_id, pose_key, pose_expires_at)
  VALUES (v_uid, v_pose, v_expires)
  RETURNING id INTO v_id;

  v_result := jsonb_build_object('verification_id', v_id, 'pose_key', v_pose,
                                 'expires_at', v_expires, 'status', 'issued');
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- Submits the selfie the app uploaded to `meet-verify/<uid>/<verification_id>.jpg`. Every refusal
-- raises before anything is written: no biometric consent (`ERR_CONSENT_REQUIRED`), not the
-- caller's issued attempt, its pose expired or another attempt already in review
-- (`ERR_MEET_VERIFICATION_NOT_FOUND`), no file (`ERR_UPLOAD_NOT_FOUND`).
CREATE OR REPLACE FUNCTION public.meet_submit_verification(
  p_idempotency_key text, p_verification_id uuid, p_selfie_path text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_row     public.meet_verifications%ROWTYPE;
  v_consent bigint;
  v_result  jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.photo_verification', false);
  IF p_verification_id IS NULL OR p_selfie_path IS NULL
     OR p_selfie_path <> v_uid::text || '/' || p_verification_id::text || '.jpg' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_submit_verification',
    jsonb_build_object('verification_id', p_verification_id, 'selfie_path', p_selfie_path));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  -- Biometric processing needs its own explicit yes, recorded by `record_consent('biometric')`;
  -- the attempt keeps the id of the row that gave it.
  SELECT c.id INTO v_consent FROM public.consents c
  WHERE c.user_id = v_uid AND c.kind = 'biometric'
  ORDER BY c.id DESC LIMIT 1;
  IF v_consent IS NULL OR NOT private.has_consent(v_uid, 'biometric') THEN
    RAISE EXCEPTION 'ERR_CONSENT_REQUIRED' USING ERRCODE = 'P0001';
  END IF;

  -- The lock `meet_verification_pose` takes, in the same order (profile, then attempt): a pose
  -- issued while this submission was in flight cannot be submitted alongside it, so one person has
  -- at most one attempt in front of a person (M1-PR9 review).
  PERFORM 1 FROM public.meet_profiles mp WHERE mp.user_id = v_uid FOR UPDATE;
  SELECT * INTO v_row FROM public.meet_verifications v
  WHERE v.id = p_verification_id AND v.user_id = v_uid
  FOR UPDATE;
  IF v_row.id IS NULL OR v_row.status <> 'issued' OR v_row.pose_expires_at <= now()
     OR EXISTS (SELECT 1 FROM public.meet_verifications o
                WHERE o.user_id = v_uid AND o.status = 'submitted') THEN
    RAISE EXCEPTION 'ERR_MEET_VERIFICATION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM storage.objects o
                 WHERE o.bucket_id = 'meet-verify' AND o.name = p_selfie_path) THEN
    RAISE EXCEPTION 'ERR_UPLOAD_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.meet_verifications v
  SET status = 'submitted', selfie_path = p_selfie_path, submitted_at = now(),
      consent_id = v_consent
  WHERE v.id = p_verification_id;

  v_result := jsonb_build_object('verification_id', p_verification_id, 'status', 'submitted');
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- ---------------------------------------------------------------------------
-- Review (§4.3), replacing the 20261126120100 stubs with the same signatures and grants.
-- ---------------------------------------------------------------------------

-- Attempts waiting for a person, oldest first, in the caller's scope and never their own. Each
-- names the profile and its photos (paths in `meet-media`, which the console signs for at most
-- 300 s under the staff branch of the read policy) so the selfie can be compared with them; the
-- selfie itself comes only through `kyc-document-url`. Reading the queue is audited.
CREATE OR REPLACE FUNCTION public.admin_meet_verification_queue(p_limit integer DEFAULT 50)
RETURNS SETOF jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  IF NOT private.has_admin_role(ARRAY['verification_officer', 'meet_moderator',
       'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.audit_write('meet.verification_queue.read', 'public.meet_verifications', NULL,
    NULL, jsonb_build_object('limit', p_limit), NULL);
  RETURN QUERY
  SELECT jsonb_build_object(
           'verification_id', v.id, 'profile_id', mp.id, 'first_name', mp.first_name,
           'country_code', mp.country_code, 'pose_key', v.pose_key,
           'submitted_at', v.submitted_at,
           'already_verified', mp.photo_verified_at IS NOT NULL,
           'attempts_30d', (SELECT count(*)::integer FROM public.meet_verifications o
                            WHERE o.user_id = v.user_id AND o.status IN ('submitted', 'approved', 'rejected')
                              AND o.created_at > now() - interval '30 days'),
           'photos', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                        'photo_id', ph.id, 'position', ph.position,
                                        'status', ph.status, 'media_path', ph.media_path,
                                        'thumb_path', ph.thumb_path)
                                      ORDER BY ph.position), '[]'::jsonb)
                      FROM public.meet_photos ph
                      WHERE ph.profile_id = mp.id
                        AND ph.status IN ('pending_review', 'approved')))
  FROM public.meet_verifications v
  JOIN public.meet_profiles mp ON mp.user_id = v.user_id AND mp.status <> 'removed'
  WHERE v.status = 'submitted'
    AND private.meet_may_review_verification(v.user_id, mp.country_code)
  ORDER BY v.submitted_at, v.id
  LIMIT least(greatest(coalesce(p_limit, 50), 1), 200);
END $$;

-- A person's decision on a waiting attempt. Approval gives the profile its tick; a rejection says
-- why (`pose_mismatch`, `not_same_person`, `not_clear`, `no_face`, `underage_appearance`,
-- `other`). An earlier tick survives a rejection for the picture (`pose_mismatch`, `not_clear`,
-- `no_face`, `other`) and is withdrawn by one about the person (`not_same_person`,
-- `underage_appearance`): the tick says the face in the photos is the account's, and a person
-- has just said otherwise (M1-PR9 review). `underage_appearance` holds the profile from
-- discovery and opens a priority-1 child-safety review, as for a photo (§8.3). The person is told
-- the outcome by key, never the reason. Not one's own attempt. The selfie is erased
-- `verification_selfie_days` later (`meet_purge_verifications`).
CREATE OR REPLACE FUNCTION public.admin_meet_decide_verification(
  p_idempotency_key text, p_verification_id uuid, p_approve boolean, p_reason_code text)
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
           'other'))) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'admin_meet_decide_verification',
    jsonb_build_object('verification_id', p_verification_id, 'approve', p_approve,
                       'reason_code', p_reason_code));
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

  v_status := CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END;
  PERFORM private.audit_write('meet.verification.decide', 'public.meet_verifications',
    p_verification_id::text, jsonb_build_object('status', v_row.status),
    jsonb_build_object('status', v_status, 'reason_code', p_reason_code), p_reason_code);
  UPDATE public.meet_verifications v
  SET status = v_status, reason_code = p_reason_code, decided_by = v_uid, decided_at = now(),
      purge_after = now() + make_interval(days => private.meet_retention_days(
                                            'verification_selfie_days', 30))
  WHERE v.id = p_verification_id;

  IF p_approve THEN
    UPDATE public.meet_profiles mp SET photo_verified_at = now() WHERE mp.id = v_profile.id;
  ELSIF p_reason_code IN ('not_same_person', 'underage_appearance') THEN
    UPDATE public.meet_profiles mp SET photo_verified_at = NULL
    WHERE mp.id = v_profile.id AND mp.photo_verified_at IS NOT NULL;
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
  PERFORM private.notify(v_row.user_id, 'meet_account', 'notification.meet.verification.title',
    CASE WHEN p_approve THEN 'notification.meet.verification.approved'
         ELSE 'notification.meet.verification.rejected' END, '{}'::jsonb, '/meet/me/verify');

  v_result := jsonb_build_object('verification_id', p_verification_id, 'status', v_status);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- The selfie's `meet-verify` path, for `kyc-document-url` to sign (300 s), and nothing else may
-- return it. Called as the staff member: aal2 and the role, a TOTP code in the last five minutes,
-- the attempt in their scope and not their own, a file still kept. `audit.kyc_access` (the access
-- log every identity document read goes to, append-only for every role) and `audit.log` are
-- written **before** the path is returned, so no URL can exist without the record of it.
CREATE OR REPLACE FUNCTION public.admin_meet_verification_access(p_verification_id uuid, p_reason_code text)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_row     public.meet_verifications%ROWTYPE;
  v_country char(2);
BEGIN
  IF NOT private.has_admin_role(ARRAY['verification_officer', 'meet_moderator',
       'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  IF p_verification_id IS NULL OR p_reason_code IS NULL OR p_reason_code !~ '^[a-z0-9_]{3,60}$' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_row FROM public.meet_verifications v WHERE v.id = p_verification_id;
  -- The profile's country, or the account's once the Meet profile is gone (a decided attempt
  -- under an open child-safety report outlives it).
  SELECT coalesce((SELECT mp.country_code FROM public.meet_profiles mp
                   WHERE mp.user_id = v_row.user_id),
                  (SELECT p.country_code FROM public.profiles p WHERE p.user_id = v_row.user_id))
  INTO v_country;
  IF v_row.id IS NULL OR v_row.selfie_path IS NULL
     OR v_row.status NOT IN ('submitted', 'approved', 'rejected')
     OR NOT private.admin_may_read_country(v_country,
              ARRAY['verification_officer', 'meet_moderator']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_MEET_VERIFICATION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_row.user_id = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501', DETAIL = 'your own verification';
  END IF;

  INSERT INTO audit.kyc_access (officer_id, subject_id, upload_ref, reason_code)
  VALUES (v_uid, v_row.user_id, 'meet-verify/' || v_row.selfie_path, p_reason_code);
  PERFORM private.audit_write('meet.verification.access', 'storage.objects',
    'meet-verify/' || v_row.selfie_path, NULL,
    jsonb_build_object('verification_id', v_row.id, 'subject_id', v_row.user_id), p_reason_code);
  RETURN v_row.selfie_path;
END $$;

-- ---------------------------------------------------------------------------
-- The purge (§2.7, §8.5: "deleted 30 days after review"), daily. At most 500 selfies a run.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_purge_verifications()
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_expired integer;
  v_purged  integer := 0;
  v_orphans integer := 0;
  v_due     record;
BEGIN
  UPDATE public.meet_verifications v SET status = 'expired'
  WHERE v.status = 'issued' AND v.pose_expires_at <= now();
  GET DIAGNOSTICS v_expired = ROW_COUNT;

  -- Decided and past its days, or waiting for a profile that is gone; never while an open
  -- under-18 or child-safety report holds the person.
  FOR v_due IN
    SELECT v.id, v.selfie_path, v.delete_on_purge
    FROM public.meet_verifications v
    WHERE v.selfie_path IS NOT NULL
      AND (v.purge_after <= now()
           OR (v.status = 'submitted'
               AND NOT EXISTS (SELECT 1 FROM public.meet_profiles mp
                               WHERE mp.user_id = v.user_id AND mp.status <> 'removed')))
      AND NOT private.meet_verification_held(v.user_id)
    ORDER BY v.purge_after NULLS FIRST, v.id
    LIMIT 500
    FOR UPDATE SKIP LOCKED
  LOOP
    PERFORM private.meet_erase_selfie(v_due.selfie_path);
    -- An erased account's attempt, held back by a report that has now closed, goes whole.
    IF v_due.delete_on_purge THEN
      DELETE FROM public.meet_verifications v WHERE v.id = v_due.id;
    ELSE
      UPDATE public.meet_verifications v
      SET selfie_path = NULL, purged_at = now(),
          status = CASE WHEN v.status = 'submitted' THEN 'expired' ELSE v.status END
      WHERE v.id = v_due.id;
    END IF;
    v_purged := v_purged + 1;
  END LOOP;

  -- Files nobody submitted (a pose abandoned after the upload), a day on.
  FOR v_due IN
    SELECT o.name FROM storage.objects o
    WHERE o.bucket_id = 'meet-verify'
      AND o.name ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.jpg$'
      AND o.created_at < now() - interval '24 hours'
      AND NOT EXISTS (SELECT 1 FROM public.meet_verifications v WHERE v.selfie_path = o.name)
    ORDER BY o.created_at
    LIMIT 1000
  LOOP
    PERFORM private.meet_erase_selfie(v_due.name);
    v_orphans := v_orphans + 1;
  END LOOP;

  RETURN jsonb_build_object('poses_expired', v_expired, 'selfies_purged', v_purged,
                            'orphans_erased', v_orphans);
END $$;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('meet-verify-purge', '20 2 * * *',
      $cron$SELECT private.meet_purge_verifications()$cron$);
  END IF;
END $$;

REVOKE ALL ON FUNCTION
  private.meet_verification_held(uuid),
  private.meet_may_review_verification(uuid, char),
  private.meet_erase_selfie(text),
  private.meet_purge_verifications()
  FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- The upload policies' check, restated whole from 20261126120200 (its only definition) with one
-- change: a selfie may be uploaded only under the name of one of the caller's issued attempts whose
-- pose has not expired, so `meet-verify` holds at most one file per pose (five a day) rather than
-- whatever a script sends. The inbox is unchanged.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_upload_allowed(p_bucket text, p_name text)
RETURNS boolean
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL OR p_name IS NULL THEN
    RETURN false;
  END IF;
  IF p_bucket = 'meet-inbox'
     AND p_name ~ ('^' || v_uid::text || '/[0-9a-f-]{36}\.(jpg|png|webp)$') THEN
    RETURN private.meet_access_refusal(v_uid, 'meet.v5', false) IS NULL
       AND (SELECT count(*) FROM storage.objects o
            WHERE o.bucket_id = 'meet-inbox' AND o.name LIKE v_uid::text || '/%')
           < 2 * (least(greatest(coalesce(private.remote_config_int('meet.photos.max'), 6), 1), 6) + 1);
  END IF;
  IF p_bucket = 'meet-verify' AND p_name ~ ('^' || v_uid::text || '/[0-9a-f-]{36}\.jpg$') THEN
    -- M1-PR9: only the file an issued, unexpired pose of the caller's is waiting for.
    RETURN private.meet_access_refusal(v_uid, 'meet.photo_verification', false) IS NULL
       AND EXISTS (SELECT 1 FROM public.meet_verifications v
                   WHERE v.id = private.try_uuid(split_part(split_part(p_name, '/', 2), '.', 1))
                     AND v.user_id = v_uid AND v.status = 'issued'
                     AND v.pose_expires_at > now());
  END IF;
  RETURN false;
END $$;

-- ---------------------------------------------------------------------------
-- The inbox sweep, restated whole from 20261126120200 (its only definition): a photo status
-- waiting for the worker keeps its inbox files too.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_sweep_inbox()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_n integer := 0;
  v_object record;
BEGIN
  FOR v_object IN
    SELECT o.name FROM storage.objects o
    WHERE o.bucket_id = 'meet-inbox'
      AND o.name ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.(jpg|png|webp)$'
      AND o.created_at < now() - interval '24 hours'
      AND NOT EXISTS (SELECT 1 FROM public.meet_photos ph
                      WHERE ph.status = 'processing'
                        AND (ph.inbox_path = o.name OR ph.thumb_inbox_path = o.name))
      AND NOT EXISTS (SELECT 1 FROM public.meet_statuses s
                      WHERE s.state = 'processing'
                        AND (s.inbox_path = o.name OR s.thumb_inbox_path = o.name))
    ORDER BY o.created_at
    LIMIT 1000
  LOOP
    PERFORM private.emit_event('storage', split_part(v_object.name, '/', 1), 'storage.erase_object',
      jsonb_build_object('bucket', 'meet-inbox', 'path', v_object.name));
    v_n := v_n + 1;
  END LOOP;
  RETURN v_n;
END $$;

-- ---------------------------------------------------------------------------
-- The worker's failure report, restated whole from 20261126120200 (its only definition) with
-- `kind 'status'`.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_media_failed(p_kind text, p_id uuid, p_reason text)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_profile_id uuid;
BEGIN
  IF p_kind IS NULL OR p_kind NOT IN ('photo', 'status') OR p_id IS NULL
     OR p_reason IS NULL OR p_reason NOT IN ('not_found', 'bad_type', 'corrupt', 'animated',
                                             'too_large', 'bad_dimensions') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- M1-PR9: a photo status the worker could not use comes down. The poster's ring stops showing
  -- it; the day's allowance is not given back, as for a deleted status.
  IF p_kind = 'status' THEN
    UPDATE public.meet_statuses s
    SET state = 'removed', removed_at = now(), inbox_path = NULL, thumb_inbox_path = NULL
    WHERE s.id = p_id AND s.state = 'processing'
    RETURNING s.profile_id INTO v_profile_id;
    RETURN jsonb_build_object('recorded', v_profile_id IS NOT NULL);
  END IF;
  UPDATE public.meet_photos ph
  SET status = 'failed', failure_reason = p_reason, inbox_path = NULL, thumb_inbox_path = NULL
  WHERE ph.id = p_id AND ph.status = 'processing'
  RETURNING ph.profile_id INTO v_profile_id;
  IF v_profile_id IS NULL THEN
    RETURN jsonb_build_object('recorded', false);
  END IF;
  PERFORM private.meet_refresh_profile(v_profile_id);
  RETURN jsonb_build_object('recorded', true);
END $$;

-- ---------------------------------------------------------------------------
-- The media worker's report, restated whole from 20261126120300 (its latest definition) with
-- `kind 'status'`, marked. The photo branch is unchanged.
-- ---------------------------------------------------------------------------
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
  v_ext     text := CASE p_mime WHEN 'image/jpeg' THEN 'jpg' WHEN 'image/png' THEN 'png'
                                WHEN 'image/webp' THEN 'webp' END;
BEGIN
  IF p_kind IS NULL OR p_kind NOT IN ('photo', 'status') OR p_id IS NULL OR v_ext IS NULL
     OR p_sha256 IS NULL OR p_sha256 !~ '^[0-9a-f]{64}$'
     OR p_width IS NULL OR p_height IS NULL OR p_width NOT BETWEEN 1 AND 4096
     OR p_height NOT BETWEEN 1 AND 4096 OR p_media_path IS NULL OR p_thumb_path IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  -- M1-PR9: a photo status. Its files sit in the status folder, `<profile>/s/`: the photo under the
  -- status id, the thumbnail under `md5(status_id || ':thumb')`, which the event carried. A person
  -- then decides (OD-41), through a `meet_status` case labelled `review: photo`, so the poster is
  -- told the outcome; overturning it puts the status live (`meet_case_decided`).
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
    UPDATE public.meet_statuses s
    SET state = 'pending_review', media_path = p_media_path, thumb_path = p_thumb_path,
        inbox_path = NULL, thumb_inbox_path = NULL, caption_labels = NULL
    WHERE s.id = p_id;
    SELECT mp.user_id INTO v_owner FROM public.meet_profiles mp WHERE mp.id = v_status.profile_id;
    -- One case for the photo and a held caption together (M1-PR9 review): the caption's labels
    -- were kept at posting, so its priority (a child-safety caption's 1) travels with the photo.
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

  UPDATE public.meet_photos ph
  SET status = 'pending_review', media_path = p_media_path, thumb_path = p_thumb_path,
      sha256 = decode(p_sha256, 'hex'), width = p_width, height = p_height, mime = p_mime,
      inbox_path = NULL, thumb_inbox_path = NULL, failure_reason = NULL
  WHERE ph.id = p_id;

  SELECT mp.user_id INTO v_owner FROM public.meet_profiles mp WHERE mp.id = v_photo.profile_id;
  IF EXISTS (SELECT 1 FROM public.meet_photos other
             JOIN public.meet_profiles op ON op.id = other.profile_id
             WHERE other.sha256 = decode(p_sha256, 'hex') AND op.user_id <> v_owner) THEN
    -- Opaque ids only: the fraud queue is read by errands staff (D25).
    PERFORM private.raise_fraud_flag('user', v_owner::text, 'meet_photo_reuse', 60::smallint,
      jsonb_build_object('source', 'meet', 'photo_id', p_id));
  END IF;

  -- Meet v5 M1-PR4: the person who decides (OD-41).
  IF NOT EXISTS (SELECT 1 FROM public.moderation_cases c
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
-- The `meet-media` read policy, restated whole from 20261126120300 (its latest definition) with
-- two additions, marked: the `s/` branch for photo statuses, and a verification officer's read of a
-- profile's photos while an attempt of that profile waits for them. Everything else is unchanged.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_media_visible_to(p_name text, p_viewer uuid)
RETURNS boolean
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_parts   text[];
  v_profile public.meet_profiles%ROWTYPE;
  v_status  text;
  v_viewer  public.meet_profiles%ROWTYPE;
  v_st      public.meet_statuses%ROWTYPE;
  v_signing boolean := coalesce(current_setting('storage.operation', true), '')
                         IN ('storage.object.sign', 'storage.object.sign_many', 'object.sign',
                             'object.sign_many');
BEGIN
  IF p_viewer IS NULL OR p_viewer IS DISTINCT FROM auth.uid() OR p_name IS NULL THEN
    RETURN false;
  END IF;
  -- Meet v5 M1-PR4: report evidence, staff only.
  IF p_name ~ '^[0-9a-f-]{36}/e/[0-9a-f-]{36}/[0-9a-f-]{36}\.(jpg|png|webp)$' THEN
    v_parts := string_to_array(p_name, '/');
    RETURN EXISTS (
      SELECT 1 FROM public.meet_report_evidence ev
      JOIN public.meet_reports r ON r.id = ev.report_id
      WHERE ev.report_id = private.try_uuid(v_parts[3]) AND p_name = ANY (ev.media_copies)
        AND r.subject_user_id IS DISTINCT FROM p_viewer
        AND private.admin_may_read_user(r.subject_user_id,
                                        ARRAY['meet_moderator']::public.admin_role[]));
  END IF;
  -- Meet v5 M1-PR9: a photo status's files. Staff in scope while it waits or is live; its poster
  -- the same; anybody else only while it is live, unexpired and they are in its audience
  -- (`meet_status_audience`: both ways reachable, a live match or, for `matches_and_admirers`, an
  -- unanswered like), and only with Meet statuses open to them. Signing is staff's alone.
  IF p_name ~ '^[0-9a-f-]{36}/s/[0-9a-f-]{36}\.(jpg|png|webp)$' THEN
    v_parts := string_to_array(p_name, '/');
    SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.id = private.try_uuid(v_parts[1]);
    IF NOT FOUND OR v_profile.status = 'removed' THEN
      RETURN false;
    END IF;
    SELECT s.* INTO v_st FROM public.meet_statuses s
    WHERE s.profile_id = v_profile.id AND s.kind = 'photo'
      AND (s.media_path = p_name OR s.thumb_path = p_name)
    LIMIT 1;
    IF v_st.id IS NULL OR v_st.state NOT IN ('pending_review', 'live') THEN
      RETURN false;
    END IF;
    IF private.admin_may_read_country(v_profile.country_code,
                                      ARRAY['meet_moderator']::public.admin_role[]) THEN
      RETURN true;
    END IF;
    IF v_signing THEN
      RETURN false;
    END IF;
    IF v_profile.user_id = p_viewer THEN
      RETURN true;
    END IF;
    IF v_st.state <> 'live' OR v_st.expires_at <= now() THEN
      RETURN false;
    END IF;
    SELECT * INTO v_viewer FROM public.meet_profiles mp WHERE mp.user_id = p_viewer;
    RETURN FOUND
       AND private.meet_access_refusal(p_viewer, 'meet.statuses', false) IS NULL
       AND private.meet_status_audience(v_viewer.id, v_profile.id, v_st.audience);
  END IF;
  IF p_name !~ '^[0-9a-f-]{36}/(p|pt)/[0-9a-f-]{36}\.(jpg|png|webp)$' THEN
    RETURN false;
  END IF;
  v_parts := string_to_array(p_name, '/');
  SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.id = private.try_uuid(v_parts[1]);
  IF NOT FOUND OR v_profile.status = 'removed' THEN
    RETURN false;
  END IF;
  SELECT ph.status INTO v_status FROM public.meet_photos ph
  WHERE ph.id = private.try_uuid(split_part(v_parts[3], '.', 1))
    AND ph.profile_id = v_profile.id
    AND (ph.media_path = p_name OR ph.thumb_path = p_name);
  IF v_status IS NULL THEN
    RETURN false;
  END IF;
  IF private.admin_may_read_country(v_profile.country_code,
                                    ARRAY['meet_moderator']::public.admin_role[]) THEN
    RETURN v_status IN ('pending_review', 'approved', 'rejected');
  END IF;
  -- Meet v5 M1-PR9: a verification officer in scope compares a waiting selfie with the profile's
  -- photos, and may read them while that profile's attempt waits, not their own; nothing else.
  IF v_status IN ('pending_review', 'approved') AND v_profile.user_id <> p_viewer
     AND private.admin_may_read_country(v_profile.country_code,
                                        ARRAY['verification_officer']::public.admin_role[])
     AND EXISTS (SELECT 1 FROM public.meet_verifications v
                 WHERE v.user_id = v_profile.user_id AND v.status = 'submitted') THEN
    RETURN true;
  END IF;
  IF v_signing THEN
    RETURN false;
  END IF;
  IF v_profile.user_id = p_viewer THEN
    RETURN v_status IN ('pending_review', 'approved', 'rejected');
  END IF;
  IF v_status <> 'approved' THEN
    RETURN false;
  END IF;
  SELECT * INTO v_viewer FROM public.meet_profiles mp WHERE mp.user_id = p_viewer;
  RETURN FOUND
     AND private.meet_access_refusal(p_viewer, 'meet.v5', false) IS NULL
     AND private.meet_may_view(v_viewer.id, v_profile.id);
END $$;

-- ---------------------------------------------------------------------------
-- Posting a status, restated whole from 20261126120600 (its latest definition) with photo
-- statuses (D13, OD-41): a photo-verified poster, two inbox files, `processing` until the worker has
-- stored them and then `pending_review` until a person clears it. Text is unchanged.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.meet_post_status(
  p_idempotency_key text, p_kind text, p_body text, p_background_key text, p_inbox_path text,
  p_thumb_inbox_path text, p_audience text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_body     text := nullif(btrim(p_body), '');
  v_audience text := coalesce(p_audience, 'matches');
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
              OR p_inbox_path IS NOT NULL OR p_thumb_inbox_path IS NOT NULL))
     OR (p_kind = 'photo'
         AND (p_inbox_path IS NULL OR p_thumb_inbox_path IS NULL OR p_background_key IS NOT NULL)) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- Only a hash of the arguments is kept with the key, never the text.
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_post_status',
    jsonb_build_object('kind', p_kind, 'body', v_body, 'background_key', p_background_key,
                       'inbox_path', p_inbox_path, 'thumb_inbox_path', p_thumb_inbox_path,
                       'audience', v_audience));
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
  -- Raises on a block, before anything is written. A photo's caption is screened the same way.
  IF v_body IS NOT NULL THEN
    v_verdict := private.meet_screen_field_verdict(v_body, v_me.country_code, 'status');
  END IF;
  v_state := CASE WHEN p_kind = 'photo' THEN 'processing'
                  WHEN v_verdict ->> 'state' = 'held' THEN 'pending_review' ELSE 'live' END;
  v_ttl := least(greatest(coalesce(private.remote_config_int('meet.status.ttl_hours'), 24), 1), 48);

  INSERT INTO public.meet_statuses (profile_id, kind, body, background_key, inbox_path,
                                    thumb_inbox_path, audience, state, expires_at, caption_labels)
  VALUES (v_me.id, p_kind, v_body, p_background_key, p_inbox_path, p_thumb_inbox_path,
          v_audience, v_state, now() + make_interval(hours => v_ttl),
          CASE WHEN p_kind = 'photo' AND v_verdict ->> 'state' = 'held'
               THEN v_verdict -> 'labels' END)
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

-- ---------------------------------------------------------------------------
-- The Meet export, restated whole from 20261126120700 (its only definition) with one key added
-- at the end: `verifications`.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_collect_personal_data(p_user uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  WITH me AS (
    SELECT mp.* FROM public.meet_profiles mp WHERE mp.user_id = p_user
  ), mine AS (
    SELECT cm.conversation_id, cm.profile_id, cm.muted, cm.messages_sent
    FROM public.meet_conversation_members cm WHERE cm.user_id = p_user
  )
  SELECT jsonb_build_object(
    'eligibility', (SELECT jsonb_build_object('status', e.status, 'birth_date', e.birth_date,
                                              'method', e.method,
                                              'guidelines_version', e.guidelines_version,
                                              'guidelines_accepted_at', e.guidelines_accepted_at,
                                              'attested_at', e.attested_at)
                    FROM public.meet_eligibility e WHERE e.user_id = p_user),
    'profile', (SELECT jsonb_build_object(
                         'id', m.id, 'country_code', m.country_code, 'first_name', m.first_name,
                         'bio', m.bio, 'intent', m.intent, 'gender', m.gender,
                         'show_gender', m.show_gender, 'interests', to_jsonb(m.interests),
                         'area_geohash', m.area_geohash, 'area_city_code', m.area_city_code,
                         'area_set_at', m.area_set_at, 'status', m.status,
                         'text_moderation', m.text_moderation, 'discoverable', m.discoverable,
                         'paused_at', m.paused_at,
                         'hide_from_errand_contacts', m.hide_from_errand_contacts,
                         'read_receipts', m.read_receipts, 'photo_verified_at', m.photo_verified_at,
                         'last_active_on', m.last_active_on, 'created_at', m.created_at,
                         'updated_at', m.updated_at)
                FROM me m),
    -- Everything the person set except "show me" (§8.7; see the header).
    'discovery_prefs', (SELECT jsonb_build_object('age_min', dp.age_min, 'age_max', dp.age_max,
                                                  'max_band_km', dp.max_band_km,
                                                  'intents', to_jsonb(dp.intents),
                                                  'updated_at', dp.updated_at)
                        FROM public.meet_discovery_prefs dp WHERE dp.user_id = p_user),
    'photos', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                 'id', ph.id, 'position', ph.position, 'status', ph.status,
                                 'media_path', ph.media_path, 'mime', ph.mime, 'width', ph.width,
                                 'height', ph.height, 'created_at', ph.created_at)
                               ORDER BY ph.created_at, ph.id), '[]'::jsonb)
               FROM public.meet_photos ph JOIN me m ON m.id = ph.profile_id),
    'prompts', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                  'prompt_key', pr.prompt_key, 'answer', pr.answer,
                                  'position', pr.position, 'moderation', pr.moderation,
                                  'created_at', pr.created_at)
                                ORDER BY pr.position), '[]'::jsonb)
                FROM public.meet_prompts pr JOIN me m ON m.id = pr.profile_id),
    'swipes_made', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                      'to_profile_id', s.to_profile_id, 'action', s.action,
                                      'like_kind', s.like_kind, 'source', s.source,
                                      'created_at', s.created_at)
                                    ORDER BY s.created_at, s.to_profile_id), '[]'::jsonb)
                    FROM public.meet_swipes s JOIN me m ON m.id = s.from_profile_id),
    'signals_sent', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                       'to_profile_id', g.to_profile_id, 'kind', g.kind,
                                       'created_at', g.created_at)
                                     ORDER BY g.id), '[]'::jsonb)
                     FROM public.meet_signals g JOIN me m ON m.id = g.from_profile_id),
    -- A match the other member closed is just `closed`: `closed_block` would tell the person they
    -- were blocked (§8.8, never shown to the blocked person), `closed_moderation` that the other
    -- member was suspended, `unmatched` that the other member walked away. Their own closing keeps
    -- its status; their own suspension sets no `closed_by_profile` and so reads `closed` too.
    'matches', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                  'id', x.id,
                                  'partner_profile_id', CASE WHEN x.profile_low = m.id
                                                             THEN x.profile_high
                                                             ELSE x.profile_low END,
                                  'origin', x.origin,
                                  'status', CASE WHEN x.status IN ('pending', 'active', 'expired')
                                                   THEN x.status
                                                 WHEN x.closed_by_profile = m.id THEN x.status
                                                 ELSE 'closed' END,
                                  'matched_at', x.matched_at, 'expires_at', x.expires_at,
                                  'engaged_at', x.engaged_at, 'closed_at', x.closed_at,
                                  'closed_by_me', coalesce(x.closed_by_profile = m.id, false))
                                ORDER BY x.matched_at, x.id), '[]'::jsonb)
                FROM public.meet_matches x JOIN me m ON m.id IN (x.profile_low, x.profile_high)),
    -- The conversation's state, never why it closed (the reason may be the other member's
    -- erasure, block or moderation), and only the person's own messages: the other member's
    -- words are theirs (§8.7's partner-copy rule).
    'conversations', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                        'id', c.id, 'my_profile_id', mn.profile_id,
                                        'peer_profile_id', CASE WHEN c.profile_low = mn.profile_id
                                                                THEN c.profile_high
                                                                ELSE c.profile_low END,
                                        'status', c.status, 'opened_at', c.opened_at,
                                        'closed_at', c.closed_at, 'muted', mn.muted,
                                        'messages_sent', mn.messages_sent,
                                        'my_messages', (
                                          SELECT coalesce(jsonb_agg(jsonb_build_object(
                                                   'id', msg.id, 'kind', msg.kind,
                                                   'body', msg.body,
                                                   'removed', msg.removed_at IS NOT NULL,
                                                   'sent_at', msg.created_at)
                                                 ORDER BY msg.id), '[]'::jsonb)
                                          FROM public.meet_messages msg
                                          WHERE msg.conversation_id = c.id
                                            AND msg.sender_profile_id = mn.profile_id))
                                      ORDER BY c.opened_at, c.id), '[]'::jsonb)
                      FROM mine mn JOIN public.meet_conversations c ON c.id = mn.conversation_id),
    'reactions', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                    'conversation_id', rx.conversation_id,
                                    'message_id', rx.message_id, 'emoji', rx.emoji,
                                    'created_at', rx.created_at)
                                  ORDER BY rx.created_at, rx.message_id), '[]'::jsonb)
                  FROM public.meet_message_reactions rx
                  JOIN mine mn ON mn.conversation_id = rx.conversation_id
                              AND mn.profile_id = rx.profile_id),
    'statuses', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                   'id', st.id, 'kind', st.kind, 'body', st.body,
                                   'background_key', st.background_key,
                                   'media_path', st.media_path, 'audience', st.audience,
                                   'state', st.state, 'created_at', st.created_at,
                                   'expires_at', st.expires_at, 'removed_at', st.removed_at,
                                   'view_count', (SELECT count(*) FROM public.meet_status_views v
                                                  WHERE v.status_id = st.id))
                                 ORDER BY st.created_at, st.id), '[]'::jsonb)
                 FROM public.meet_statuses st JOIN me m ON m.id = st.profile_id),
    'statuses_viewed', (SELECT coalesce(jsonb_agg(jsonb_build_object('status_id', v.status_id,
                                                                     'viewed_at', v.viewed_at)
                                                  ORDER BY v.viewed_at, v.status_id), '[]'::jsonb)
                        FROM public.meet_status_views v JOIN me m ON m.id = v.viewer_profile_id),
    'game_rounds_started', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                              'id', r.id, 'conversation_id', r.conversation_id,
                                              'game_key', r.game_key, 'prompt_key', r.prompt_key,
                                              'state', r.state, 'created_at', r.created_at)
                                            ORDER BY r.created_at, r.id), '[]'::jsonb)
                            FROM public.meet_game_rounds r
                            JOIN mine mn ON mn.conversation_id = r.conversation_id
                                        AND mn.profile_id = r.started_by_profile),
    'game_answers', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                       'round_id', a.round_id, 'answer', a.answer,
                                       'text', a.answer_text, 'answered_at', a.answered_at)
                                     ORDER BY a.answered_at, a.round_id), '[]'::jsonb)
                     FROM public.meet_game_answers a
                     JOIN public.meet_game_rounds r ON r.id = a.round_id
                     JOIN mine mn ON mn.conversation_id = r.conversation_id
                                 AND mn.profile_id = a.profile_id),
    'daily_question_answers', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                                 'day', q.day, 'prompt_key', q.prompt_key,
                                                 'answer', q.answer, 'answered_at', q.answered_at)
                                               ORDER BY q.day), '[]'::jsonb)
                               FROM public.meet_daily_question_answers q WHERE q.user_id = p_user),
    'daily_counters', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                         'day', dc.day, 'likes', dc.likes,
                                         'super_interests', dc.super_interests,
                                         'winks', dc.winks, 'pokes', dc.pokes,
                                         'new_conversations', dc.new_conversations,
                                         'reports', dc.reports, 'nearby_seen', dc.nearby_seen,
                                         'statuses_posted', dc.statuses_posted,
                                         'game_rounds', dc.game_rounds)
                                       ORDER BY dc.day), '[]'::jsonb)
                       FROM public.meet_daily_counters dc WHERE dc.user_id = p_user),
    'profile_views', (SELECT coalesce(jsonb_agg(jsonb_build_object('day', pv.day,
                                                                   'views', pv.views)
                                                ORDER BY pv.day), '[]'::jsonb)
                      FROM public.meet_profile_view_counts pv JOIN me m ON m.id = pv.profile_id),
    -- A Meet block names the other person by their Meet profile, never the auth uid behind it
    -- (D15), and only while they still have one.
    'blocks', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                 'profile_id', (SELECT bp.id FROM public.meet_profiles bp
                                                WHERE bp.user_id = b.blocked_id),
                                 'created_at', b.created_at)
                               ORDER BY b.created_at), '[]'::jsonb)
               FROM public.blocks b WHERE b.blocker_id = p_user AND b.source = 'meet'),
    -- What the person reported and why, in their own words; never what came of it (D25).
    'reports_filed', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                        'id', rp.id, 'subject_kind', rp.subject_kind,
                                        'subject_id', rp.subject_id,
                                        'reason_code', rp.reason_code, 'details', rp.details,
                                        'created_at', rp.created_at)
                                      ORDER BY rp.created_at, rp.id), '[]'::jsonb)
                      FROM public.meet_reports rp
                      WHERE rp.reporter_user_id = p_user AND rp.origin = 'member'),
    -- A restriction and a suspension as the app shows them (`meet_state_safety`): never the
    -- restriction's `source`, which says whether a report was actioned (D25), and never a
    -- suspension reason that names a child-safety or under-18 review (OD-49: naming it would tell
    -- the person what was noticed); those read `other`.
    'restrictions', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                       'scope', rs.scope,
                                       'starts_at', rs.starts_at, 'ends_at', rs.ends_at,
                                       'lifted_at', rs.lifted_at)
                                     ORDER BY rs.starts_at, rs.id), '[]'::jsonb)
                     FROM public.meet_restrictions rs WHERE rs.user_id = p_user),
    'suspensions', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                      'reason_code', CASE WHEN su.reason_code IN ('underage',
                                                                                  'child_safety')
                                                          THEN 'other'
                                                          ELSE su.reason_code END,
                                      'starts_at', su.starts_at,
                                      'ends_at', su.ends_at, 'lifted_at', su.lifted_at)
                                    ORDER BY su.starts_at, su.id), '[]'::jsonb)
                    FROM public.meet_suspensions su WHERE su.user_id = p_user),
    -- Refusals the person was answered with at the time, by kind and surface. Rule keys stay out
    -- (they would map the filter), and so does the silent platform-mention signal.
    'safety_events', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                        'kind', se.kind, 'surface', se.surface,
                                        'created_at', se.created_at)
                                      ORDER BY se.created_at, se.id), '[]'::jsonb)
                      FROM public.meet_safety_events se
                      WHERE se.user_id = p_user AND se.kind <> 'platform_mention'),
    -- M1-PR9: verification attempts. Never who decided, and a rejection for appearing under 18
    -- reads `other` (OD-49, as for a suspension). The selfie is not in the file: `selfie_kept`
    -- says whether it still exists; it is erased on its own clock.
    'verifications', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                        'id', v.id, 'pose_key', v.pose_key, 'status', v.status,
                                        'reason_code', CASE WHEN v.reason_code = 'underage_appearance'
                                                            THEN 'other' ELSE v.reason_code END,
                                        'created_at', v.created_at,
                                        'submitted_at', v.submitted_at,
                                        'decided_at', v.decided_at,
                                        'selfie_kept', v.selfie_path IS NOT NULL)
                                      ORDER BY v.created_at, v.id), '[]'::jsonb)
                      FROM public.meet_verifications v WHERE v.user_id = p_user)
  );
$$;

-- ---------------------------------------------------------------------------
-- Erasure, restated whole from 20261126120700 (its only definition) with the verifications.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_erase_account(p_user uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF p_user IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  -- M1-PR2: the tester row and its staff note. `auth.users` is updated, never deleted, so the
  -- row's ON DELETE CASCADE would not fire.
  DELETE FROM private.meet_testers t WHERE t.user_id = p_user;

  -- Reports are pseudonymised, never deleted (see the header). The evidence first, while the
  -- subject's uid still finds it: their first name leaves every snapshot that carries one.
  UPDATE public.meet_report_evidence ev
  SET snapshot = (ev.snapshot - 'first_name') || jsonb_build_object('pseudonymised', true)
  FROM public.meet_reports r
  WHERE r.id = ev.report_id AND r.subject_user_id = p_user AND ev.snapshot ? 'first_name';
  UPDATE public.meet_reports r
  SET subject_user_id = NULL
  WHERE r.subject_user_id = p_user AND r.resolved_at IS NOT NULL;
  UPDATE public.meet_reports r
  SET reporter_profile_id = NULL,
      reporter_user_id = CASE WHEN r.subject_user_id IS NULL AND r.resolved_at IS NULL
                              THEN r.reporter_user_id END,
      details = CASE WHEN r.resolved_at IS NULL THEN r.details END
  WHERE r.reporter_user_id = p_user;

  -- M1-PR3 to M1-PR7: the profile, its photos, prompts, swipes, signals, matches, statuses and
  -- files, "show me", the daily sets and answers; each open conversation closed as `erased` for
  -- both members and purged by `meet-daily` after `closed_conversation_days`.
  PERFORM private.meet_erase_profile(p_user);
  -- An adult's eligibility row with its birth date. A refusal (no date) stays: it bars the phones
  -- the refused account registered after it (`meet_device_refused`).
  DELETE FROM public.meet_eligibility e WHERE e.user_id = p_user AND e.status = 'eligible';
  -- `meet_erase_profile` keeps today's counters so a re-created profile gets no fresh allowance;
  -- an erased account never comes back, so they all go.
  DELETE FROM public.meet_daily_counters c WHERE c.user_id = p_user;
  DELETE FROM public.meet_restrictions r WHERE r.user_id = p_user;
  DELETE FROM public.meet_safety_events se WHERE se.user_id = p_user;
  -- M1-PR9: verification attempts and their selfies, unless an open under-18 or child-safety
  -- report holds the person: then the attempts with a selfie stay, due at once, and
  -- `meet_purge_verifications` erases each selfie and then deletes its row when the report closes.
  -- A file never submitted is the purge's too.
  IF NOT private.meet_verification_held(p_user) THEN
    PERFORM private.meet_erase_selfie(v.selfie_path)
    FROM public.meet_verifications v
    WHERE v.user_id = p_user AND v.selfie_path IS NOT NULL;
    DELETE FROM public.meet_verifications v WHERE v.user_id = p_user;
  ELSE
    DELETE FROM public.meet_verifications v WHERE v.user_id = p_user AND v.selfie_path IS NULL;
    UPDATE public.meet_verifications v SET purge_after = now(), delete_on_purge = true
    WHERE v.user_id = p_user;
  END IF;
END $$;
