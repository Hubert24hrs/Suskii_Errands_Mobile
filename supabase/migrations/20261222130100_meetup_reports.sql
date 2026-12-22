-- M2 and the alarm half of the Meet staff work (fix round 2026-12-22): a meet-up can be reported and
-- its host blocked, and staff can see and decide every report about an errand or a meet-up.
--
-- A meet-up shows its host's first name and no id, so the app had nothing to report or block. And a
-- report from an errand (`report_user`) had no staff side: no queue and no way to close it.
--
--   report_meetup           finds the host itself, files the report, opens the meet-up's moderation
--                           case or joins the one already open, and by default blocks the host
--   user_report_queue       the open and taken errand and meet-up reports
--   resolve_user_report     takes one, upholds it or dismisses it
--   moderation_case_detail  what a held errand, message, rating or meet-up says
--   get_safety_alarm        counts child-safety work outside Meet's own reports, and work somebody
--                           took and left
--
-- A report and its case are one piece of work, joined by `reports.case_id`. Deciding the case
-- settles every report on it (a trigger, so no path can forget), resolving a report decides its
-- case, `moderation_queue` leaves out a case its report already shows, and
-- `private.user_reports_waiting` counts the two once.
--
-- The lock order everywhere is the case, then its reports.

-- ---------------------------------------------------------------------------
-- The table.
-- ---------------------------------------------------------------------------
ALTER TABLE public.reports
  -- Said, not worked out from `meetup_id`: that empties when a host's account is erased with the
  -- meet-ups in it, and the report must not turn into an errand report its reporter can read.
  ADD COLUMN kind text NOT NULL DEFAULT 'errand',
  ADD COLUMN meetup_id uuid REFERENCES public.meetups (id) ON DELETE SET NULL,
  ADD COLUMN case_id uuid REFERENCES public.moderation_cases (id) ON DELETE SET NULL,
  ADD CONSTRAINT reports_kind_check
    CHECK (kind = 'meetup' OR (kind = 'errand' AND meetup_id IS NULL));
CREATE INDEX reports_case ON public.reports (case_id) WHERE case_id IS NOT NULL;
CREATE INDEX reports_meetup ON public.reports (meetup_id) WHERE meetup_id IS NOT NULL;

-- The safety alarm runs every minute, so what it counts is kept to an index of exactly that.
CREATE INDEX reports_child_safety ON public.reports (created_at)
  WHERE status IN ('open', 'reviewing') AND reason_code IN ('underage', 'child_safety');
-- A migration that restates `private.meet_case_priority` rebuilds this index in the same file.
CREATE INDEX moderation_cases_child_safety ON public.moderation_cases (created_at)
  WHERE status = 'open' AND private.meet_case_priority(subject_kind, labels) = 1;

-- `resolve_user_report` writes the staff's note and who decided. Neither is the reporter's to read,
-- and nothing a client does needs the new columns.
REVOKE SELECT ON public.reports FROM authenticated;
GRANT SELECT (id, reporter_id, subject_user_id, request_id, reason_code, details, status,
              resolved_at, created_at) ON public.reports TO authenticated;

-- Two changes. A meet-up report carries its host's auth uid, which never reaches a member (D15), so
-- its reporter does not read it back. And nobody reads a report about themselves, staff included.
DROP POLICY reports_read_own ON public.reports;
CREATE POLICY reports_read_own ON public.reports FOR SELECT TO authenticated
  USING ((kind = 'errand' AND reporter_id = (SELECT auth.uid()))
         OR (subject_user_id IS DISTINCT FROM (SELECT auth.uid())
             AND (SELECT private.admin_may_read_user(reports.reporter_id,
                    ARRAY['support_agent', 'dispute_officer']::public.admin_role[]))));

-- Restated from 20261126120300. A case on a meet-up is no longer read by its host, staff or not:
-- a report opens one now, so seeing it would be seeing that somebody reported them (D25). The
-- host learns of a decision by a notice, as a Meet member does.
DROP POLICY moderation_cases_read ON public.moderation_cases;
CREATE POLICY moderation_cases_read ON public.moderation_cases FOR SELECT TO authenticated
  USING ((subject_kind NOT LIKE 'meet%' AND author_id = (SELECT auth.uid()))
         OR (subject_kind NOT LIKE 'meet\_%'
             AND (subject_kind <> 'meetup' OR author_id IS DISTINCT FROM (SELECT auth.uid()))
             AND (SELECT private.admin_may_read_countries(
                    private.moderation_subject_countries(moderation_cases.subject_kind,
                                                         moderation_cases.subject_id,
                                                         moderation_cases.author_id),
                    ARRAY['support_agent']::public.admin_role[])))
         OR (subject_kind LIKE 'meet\_%'
             AND author_id IS DISTINCT FROM (SELECT auth.uid())
             AND (SELECT private.admin_may_read_countries(
                    private.moderation_subject_countries(moderation_cases.subject_kind,
                                                         moderation_cases.subject_id,
                                                         moderation_cases.author_id),
                    ARRAY['meet_moderator']::public.admin_role[]))));

-- ---------------------------------------------------------------------------
-- Where a report belongs, and how many wait.
-- ---------------------------------------------------------------------------

-- A report on a case is its case's: one officer has both. Any other counts for the errand's country
-- and both people's, and one in scope is enough, as for a fraud flag.
CREATE FUNCTION private.user_report_countries(p_report public.reports)
RETURNS char(2)[]
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce(
    (SELECT private.moderation_subject_countries(c.subject_kind, c.subject_id, c.author_id)
     FROM public.moderation_cases c WHERE c.id = p_report.case_id),
    (SELECT array_agg(DISTINCT x.country_code)
     FROM (SELECT r.country_code FROM public.requests r WHERE r.id = p_report.request_id
           UNION ALL
           SELECT p.country_code FROM public.profiles p
           WHERE p.user_id IN (p_report.reporter_id, p_report.subject_user_id)) x
     WHERE x.country_code IS NOT NULL),
    '{}'::char(2)[]);
$$;

-- For the console's overview: the reports nobody has closed plus the held errand content, a report
-- and its case counted once, and nothing about the caller themselves.
CREATE FUNCTION private.user_reports_waiting(p_country char(2))
RETURNS integer
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT count(*)::integer
  FROM (SELECT coalesce(r.case_id, r.id) AS work
        FROM public.reports r
        WHERE r.status IN ('open', 'reviewing')
          AND (r.subject_user_id = auth.uid()) IS NOT TRUE
          AND p_country = ANY (private.user_report_countries(r))
        UNION
        SELECT c.id
        FROM public.moderation_cases c
        WHERE c.status = 'open' AND c.subject_kind NOT LIKE 'meet\_%'
          AND (c.author_id = auth.uid()) IS NOT TRUE
          AND p_country = ANY (private.moderation_subject_countries(c.subject_kind, c.subject_id,
                                                                    c.author_id))) w;
$$;

-- ---------------------------------------------------------------------------
-- One decision, whichever side it is made from.
-- ---------------------------------------------------------------------------

-- What a decision does, shared by `decide_moderation_case` and `resolve_user_report`. The caller
-- has locked the case, and checked that it is open and the reviewer's to decide. Taken from
-- `decide_moderation_case` (20261214120000), with two changes: a dismissed report says nothing to
-- the person it was about, who was never told of it, and a report's label has no `rule_key`.
CREATE FUNCTION private.apply_moderation_decision(
  p_case public.moderation_cases, p_uphold boolean, p_reviewer uuid)
RETURNS public.moderation_case_status
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_status public.moderation_case_status :=
    CASE WHEN p_uphold THEN 'upheld' ELSE 'overturned' END::public.moderation_case_status;
  v_new    public.moderation_status :=
    CASE WHEN p_uphold THEN 'rejected' ELSE 'approved' END::public.moderation_status;
BEGIN
  UPDATE public.moderation_cases c
  SET status = v_status, reviewer_id = p_reviewer, reviewed_at = now()
  WHERE c.id = p_case.id;

  IF p_case.subject_kind = 'message' THEN
    UPDATE public.messages m SET moderation_status = v_new
    WHERE m.id = p_case.subject_id::bigint;
  ELSIF p_case.subject_kind = 'rating' THEN
    UPDATE public.ratings r SET moderation_status = v_new WHERE r.id = p_case.subject_id::uuid;
  ELSIF p_case.subject_kind = 'request' THEN
    UPDATE public.requests r SET moderation_status = v_new WHERE r.id = p_case.subject_id::uuid;
    -- A rejected request has to leave the market, not merely carry a flag: the feed and the
    -- matcher read `status`, and a reviewer who takes content down expects it gone. Only while
    -- nobody has agreed to it — once there is a job and money behind it, taking it down is a
    -- dispute (Phase 5), not a moderation decision.
    IF p_uphold THEN
      UPDATE public.requests r
      SET status = 'cancelled', cancelled_at = now(),
          cancellation_reason_code = 'moderation_upheld', version = r.version + 1
      WHERE r.id = p_case.subject_id::uuid
        AND r.status IN ('draft', 'published', 'offers_received', 'negotiating');
    END IF;
  END IF;

  -- The author is told either way. A hold that is overturned is worth knowing about too: it is
  -- the difference between "the app is broken" and "somebody looked at it".
  IF p_case.author_id IS NOT NULL AND (p_uphold OR p_case.source <> 'report') THEN
    PERFORM private.notify(p_case.author_id, 'system',
      'notification.moderation.title',
      CASE WHEN p_uphold THEN 'notification.moderation.upheld'
           ELSE 'notification.moderation.overturned' END,
      jsonb_build_object('case_id', p_case.id, 'subject_kind', p_case.subject_kind,
                         'rule_keys', ARRAY(SELECT l ->> 'rule_key'
                                            FROM jsonb_array_elements(p_case.labels) AS l
                                            WHERE l ->> 'rule_key' IS NOT NULL)));
  END IF;

  PERFORM private.audit_write('moderation.decide', 'public.moderation_cases', p_case.id::text,
    jsonb_build_object('status', p_case.status), jsonb_build_object('status', v_status), NULL);
  PERFORM private.emit_event('moderation', p_case.id::text, 'moderation.decided',
    jsonb_build_object('case_id', p_case.id, 'status', v_status, 'by', p_reviewer));
  RETURN v_status;
END $$;

CREATE FUNCTION private.moderation_case_settles_reports()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  UPDATE public.reports r
  SET status = CASE WHEN NEW.status = 'upheld' THEN 'actioned'
                    ELSE 'dismissed' END::public.report_status,
      resolved_by = NEW.reviewer_id, resolved_at = now()
  WHERE r.case_id = NEW.id AND r.status IN ('open', 'reviewing');
  RETURN NEW;
END $$;

CREATE TRIGGER moderation_cases_settle_reports AFTER UPDATE OF status ON public.moderation_cases
  FOR EACH ROW
  WHEN (OLD.status = 'open' AND NEW.status <> 'open' AND NEW.subject_kind NOT LIKE 'meet\_%')
  EXECUTE FUNCTION private.moderation_case_settles_reports();

-- Restated from 20261214120000. New: nobody decides a case about their own content, or one their
-- own report is on (the rule Meet's cases, KYC and disputes already keep).
CREATE OR REPLACE FUNCTION public.decide_moderation_case(
  p_idempotency_key text, p_case_id uuid, p_uphold boolean)
RETURNS public.moderation_case_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_case   public.moderation_cases%ROWTYPE;
  v_status public.moderation_case_status;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'decide_moderation_case',
    jsonb_build_object('case_id', p_case_id, 'uphold', p_uphold));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.moderation_case_status;
  END IF;

  SELECT * INTO v_case FROM public.moderation_cases c WHERE c.id = p_case_id FOR UPDATE;
  -- Meet v5 M1-PR4: a Meet case is decided only through admin_meet_decide_case.
  IF NOT FOUND OR v_case.subject_kind LIKE 'meet\_%' THEN
    RAISE EXCEPTION 'ERR_MODERATION_CASE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF NOT private.admin_may_read_countries(
           private.moderation_subject_countries(v_case.subject_kind, v_case.subject_id,
                                                v_case.author_id),
           ARRAY['support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF v_case.author_id = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501', DETAIL = 'your own content';
  END IF;
  IF EXISTS (SELECT 1 FROM public.reports r
             WHERE r.case_id = p_case_id AND r.reporter_id = v_uid) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501', DETAIL = 'your own report';
  END IF;
  IF v_case.status <> 'open' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  v_status := private.apply_moderation_decision(v_case, p_uphold, v_uid);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', v_status));
  RETURN v_status;
END $$;

-- Restated from 20261126120300. Left out: a case a live report already shows, and the caller's own
-- content, which is not theirs to decide.
CREATE OR REPLACE FUNCTION public.moderation_queue(p_limit integer DEFAULT 50)
RETURNS SETOF public.moderation_cases
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT * FROM public.moderation_cases c
  WHERE c.status = 'open'
    AND c.subject_kind NOT LIKE 'meet\_%'
    AND c.author_id IS DISTINCT FROM v_uid
    AND NOT EXISTS (SELECT 1 FROM public.reports r
                    WHERE r.case_id = c.id AND r.status IN ('open', 'reviewing'))
    AND private.admin_may_read_countries(
          private.moderation_subject_countries(c.subject_kind, c.subject_id, c.author_id),
          ARRAY['support_agent']::public.admin_role[])
  ORDER BY c.created_at
  LIMIT least(greatest(coalesce(p_limit, 50), 1), 200);
END $$;

-- ---------------------------------------------------------------------------
-- Reporting a meet-up.
-- ---------------------------------------------------------------------------

-- Anybody who can see the meet-up, a Meet member or not, and somebody who is going even after it
-- ended. The limit of 20 reports a day is the table's own trigger, errand reports included. Nothing
-- is hidden here and nobody is judged: a person reads it, at once when it is about a child.
CREATE FUNCTION public.report_meetup(
  p_idempotency_key text, p_meetup_id uuid, p_reason_code text, p_details text DEFAULT NULL,
  p_block boolean DEFAULT true)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_details text := nullif(btrim(p_details), '');
  v_claim   jsonb;
  v_meetup  public.meetups%ROWTYPE;
  v_report  uuid := gen_random_uuid();
  v_label   jsonb;
  v_case    uuid;
  v_result  jsonb;
BEGIN
  IF p_meetup_id IS NULL OR p_block IS NULL OR length(v_details) > 2000
     OR p_reason_code IS NULL
     OR p_reason_code NOT IN ('underage', 'child_safety', 'fake_or_impersonation',
                              'scam_or_money_request', 'asking_for_gifts', 'sexual_content',
                              'harassment', 'hate', 'threat_or_violence', 'contact_sharing', 'spam',
                              'offline_safety', 'other') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- Claimed before the meet-up is looked for: the block hides it, and a retry must still get the
  -- answer it missed. A refusal below rolls the claim back.
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'report_meetup',
    jsonb_build_object('meetup_id', p_meetup_id, 'reason_code', p_reason_code,
                       'details', v_details, 'block', p_block));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT * INTO v_meetup FROM public.meetups m WHERE m.id = p_meetup_id;
  IF NOT FOUND OR private.meetup_visible_to(v_meetup, v_uid,
       (SELECT p.country_code FROM public.profiles p WHERE p.user_id = v_uid)) IS NOT TRUE THEN
    RAISE EXCEPTION 'ERR_MEETUP_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_meetup.host_id = v_uid THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'your own meet-up';
  END IF;

  -- One open case for a meet-up however many people report it. The lock keeps two reports that
  -- arrive together from opening one each; it is not on the meet-up's row, which a decision takes
  -- after the case.
  PERFORM pg_advisory_xact_lock(hashtextextended('report_meetup:' || p_meetup_id::text, 0));
  v_label := jsonb_build_object('review', 'report', 'reason_code', p_reason_code,
                                'report_id', v_report);
  SELECT c.id INTO v_case FROM public.moderation_cases c
  WHERE c.subject_kind = 'meetup' AND c.subject_id = p_meetup_id::text AND c.status = 'open'
  ORDER BY c.created_at LIMIT 1
  FOR UPDATE;
  IF v_case IS NULL THEN
    v_case := private.open_moderation_case('meetup', p_meetup_id::text, v_meetup.host_id,
      jsonb_build_object('action', 'hold', 'labels', jsonb_build_array(v_label)), 'report');
  ELSE
    UPDATE public.moderation_cases c SET labels = c.labels || v_label WHERE c.id = v_case;
  END IF;

  INSERT INTO public.reports (id, kind, reporter_id, subject_user_id, meetup_id, case_id,
                              reason_code, details)
  VALUES (v_report, 'meetup', v_uid, v_meetup.host_id, p_meetup_id, v_case, p_reason_code,
          v_details);
  PERFORM private.emit_event('report', v_report::text, 'report.opened',
    jsonb_build_object('reporter_id', v_uid, 'subject_user_id', v_meetup.host_id,
                       'meetup_id', p_meetup_id, 'reason', p_reason_code));

  IF p_block THEN
    -- As `block_user` writes it. A host with a Meet profile is blocked as a Meet block is, because
    -- an errands block shows its blocker the other person's auth uid (D15).
    INSERT INTO public.blocks (blocker_id, blocked_id, reason_code, source)
    VALUES (v_uid, v_meetup.host_id, 'meetup_report',
            CASE WHEN EXISTS (SELECT 1 FROM public.meet_profiles mp
                              WHERE mp.user_id = v_meetup.host_id) THEN 'meet' ELSE 'errands' END)
    ON CONFLICT (blocker_id, blocked_id) DO NOTHING;
    DELETE FROM public.favorites f
    WHERE (f.customer_id = v_uid AND f.provider_id = v_meetup.host_id)
       OR (f.customer_id = v_meetup.host_id AND f.provider_id = v_uid);
    PERFORM private.emit_event('user', v_uid::text, 'user.blocked',
      jsonb_build_object('blocked_id', v_meetup.host_id, 'reason', 'meetup_report'));
    -- Every meet-up of this host leaves the caller's lists with the block, and with it the button
    -- that gives a place up, so the places go here.
    DELETE FROM public.meetup_attendees a
    USING public.meetups m
    WHERE a.meetup_id = m.id AND a.user_id = v_uid AND m.host_id = v_meetup.host_id
      AND (m.id = p_meetup_id OR m.ends_at > now());
  END IF;

  v_result := jsonb_build_object('report_id', v_report, 'blocked', p_block);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- ---------------------------------------------------------------------------
-- What staff read and decide. Roles: super_admin and support_agent (which a country admin holds),
-- in their countries, and never a report or a case about themselves.
-- ---------------------------------------------------------------------------

-- What a held errand message, rating, request or meet-up says. Empty when it has been erased.
CREATE FUNCTION private.moderation_case_content(p_subject_kind text, p_subject_id text)
RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT CASE p_subject_kind
    WHEN 'request' THEN (
      SELECT jsonb_build_object('request_id', r.id, 'category_key', sc.key,
                                'custom_category_label', r.custom_category_label,
                                'description', r.description, 'status', r.status,
                                'created_at', r.created_at)
      FROM public.requests r
      LEFT JOIN public.service_categories sc ON sc.id = r.category_id
      WHERE r.id = private.try_uuid(p_subject_id))
    WHEN 'message' THEN (
      SELECT jsonb_build_object('request_id', cv.request_id, 'type', m.type, 'body', m.body,
                                'created_at', m.created_at)
      FROM public.messages m
      JOIN public.conversations cv ON cv.id = m.conversation_id
      WHERE p_subject_id ~ '^[0-9]{1,18}$' AND m.id = p_subject_id::bigint)
    WHEN 'rating' THEN (
      SELECT jsonb_build_object('request_id', rt.request_id, 'stars', rt.stars,
                                'tags', to_jsonb(rt.tags), 'comment', rt.comment,
                                'created_at', rt.created_at)
      FROM public.ratings rt WHERE rt.id = private.try_uuid(p_subject_id))
    WHEN 'meetup' THEN (
      SELECT jsonb_build_object('meetup_id', m.id, 'title', m.title, 'description', m.description,
                                'topic', m.topic, 'venue_name', m.venue_name,
                                'starts_at', m.starts_at, 'ends_at', m.ends_at,
                                'status', m.status,
                                'going', (SELECT count(*) FROM public.meetup_attendees a
                                          WHERE a.meetup_id = m.id),
                                'host_first_name', coalesce(hm.first_name,
                                                            private.first_name(hp.display_name)))
      FROM public.meetups m
      LEFT JOIN public.profiles hp ON hp.user_id = m.host_id
      LEFT JOIN public.meet_profiles hm ON hm.user_id = m.host_id
      WHERE m.id = private.try_uuid(p_subject_id))
    WHEN 'profile' THEN (
      SELECT jsonb_build_object('display_name', p.display_name)
      FROM public.profiles p WHERE p.user_id = private.try_uuid(p_subject_id))
  END;
$$;

-- One case with the content being judged and every report on it. Private words, so the read is
-- audited before anything comes back.
CREATE FUNCTION public.moderation_case_detail(p_case_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid  uuid := private.require_user();
  v_case public.moderation_cases%ROWTYPE;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_case FROM public.moderation_cases c WHERE c.id = p_case_id;
  IF NOT FOUND OR v_case.subject_kind LIKE 'meet\_%' OR v_case.author_id = v_uid
     OR NOT private.admin_may_read_countries(
              private.moderation_subject_countries(v_case.subject_kind, v_case.subject_id,
                                                   v_case.author_id),
              ARRAY['support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_MODERATION_CASE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  PERFORM private.audit_write('moderation.case.read', 'public.moderation_cases', p_case_id::text,
    NULL, NULL, NULL);
  RETURN jsonb_build_object(
    'case_id', v_case.id, 'subject_kind', v_case.subject_kind, 'status', v_case.status,
    'source', v_case.source, 'labels', v_case.labels, 'author_user_id', v_case.author_id,
    'created_at', v_case.created_at, 'reviewed_at', v_case.reviewed_at,
    'content', private.moderation_case_content(v_case.subject_kind, v_case.subject_id),
    'reports', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                         'report_id', r.id, 'reporter_user_id', r.reporter_id,
                         'reason_code', r.reason_code, 'details', r.details,
                         'status', r.status, 'created_at', r.created_at)
                       ORDER BY r.created_at), '[]'::jsonb)
                FROM public.reports r WHERE r.case_id = v_case.id));
END $$;

-- The reports nobody has closed, one row each, the most urgent first. `child_safety`, `due_at` and
-- `reports_on_case` speak for the whole piece of work: every live report on the same case. The
-- hours are Meet's own (`meet.moderation.sla_hours`): two for a child, a day for the rest.
CREATE FUNCTION public.user_report_queue(p_limit integer DEFAULT 50)
RETURNS SETOF jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.audit_write('report.queue.read', 'public.reports', NULL, NULL, NULL, NULL);
  RETURN QUERY
  SELECT jsonb_build_object(
           'report_id', r.id, 'kind', r.kind, 'status', r.status, 'reason_code', r.reason_code,
           'details', r.details, 'created_at', r.created_at,
           'child_safety', w.child, 'due_at', w.due, 'overdue', w.due < now(),
           'case_id', r.case_id, 'reports_on_case', w.n,
           'reporter_user_id', r.reporter_id,
           'reporter_first_name', private.first_name(rp.display_name),
           'subject_user_id', r.subject_user_id,
           -- The name the reporter saw: a meet-up shows its host's Meet name when there is one.
           'subject_first_name', CASE WHEN r.kind = 'meetup' THEN
                                        coalesce(sm.first_name, private.first_name(sp.display_name))
                                      ELSE private.first_name(sp.display_name) END,
           'request_id', r.request_id, 'request_text', rq.description, 'request_status', rq.status,
           'meetup_id', r.meetup_id, 'meetup_title', m.title, 'meetup_starts_at', m.starts_at,
           'meetup_status', m.status)
  FROM public.reports r
  CROSS JOIN LATERAL (
    SELECT count(*) AS n, bool_or(x.child) AS child,
           min(private.meet_sla_due(CASE WHEN x.child THEN 1 ELSE 2 END::smallint, x.created_at))
             AS due
    FROM (SELECT o.created_at, o.reason_code IN ('underage', 'child_safety') AS child
          FROM public.reports o
          WHERE o.id = r.id OR (o.case_id = r.case_id AND o.status IN ('open', 'reviewing'))) x) w
  LEFT JOIN public.profiles rp ON rp.user_id = r.reporter_id
  LEFT JOIN public.profiles sp ON sp.user_id = r.subject_user_id
  LEFT JOIN public.meet_profiles sm ON sm.user_id = r.subject_user_id
  LEFT JOIN public.requests rq ON rq.id = r.request_id
  LEFT JOIN public.meetups m ON m.id = r.meetup_id
  WHERE r.status IN ('open', 'reviewing')
    AND r.subject_user_id IS DISTINCT FROM v_uid
    AND private.admin_may_read_countries(private.user_report_countries(r),
                                         ARRAY['support_agent']::public.admin_role[])
  ORDER BY w.child DESC, w.due, r.created_at, r.id
  LIMIT least(greatest(coalesce(p_limit, 50), 1), 200);
END $$;

-- `reviewing` takes a report that is open, and every open report on the same case with it.
-- `actioned` and `dismissed` close it. With a case they decide the case, upheld or overturned, and
-- the trigger above closes every report on it: an upheld meet-up comes down. Without one the report
-- alone is closed, and what follows for the account is a separate, explicit act (OD-25).
CREATE FUNCTION public.resolve_user_report(
  p_idempotency_key text, p_report_id uuid, p_outcome text, p_note text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_note   text := nullif(btrim(p_note), '');
  v_claim  jsonb;
  v_case   public.moderation_cases%ROWTYPE;
  v_report public.reports%ROWTYPE;
  v_result jsonb;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF p_report_id IS NULL OR p_outcome IS NULL
     OR p_outcome NOT IN ('reviewing', 'actioned', 'dismissed') OR length(v_note) > 1000 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'resolve_user_report',
    jsonb_build_object('report_id', p_report_id, 'outcome', p_outcome, 'note', v_note));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT c.* INTO v_case FROM public.moderation_cases c
  WHERE c.id = (SELECT r.case_id FROM public.reports r WHERE r.id = p_report_id)
  FOR UPDATE;
  SELECT * INTO v_report FROM public.reports r WHERE r.id = p_report_id FOR UPDATE;
  IF NOT FOUND OR v_report.subject_user_id = v_uid
     OR NOT private.admin_may_read_countries(private.user_report_countries(v_report),
                                             ARRAY['support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_REPORT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_report.reporter_id = v_uid
     OR EXISTS (SELECT 1 FROM public.reports r
                WHERE r.case_id = v_report.case_id AND r.reporter_id = v_uid) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501', DETAIL = 'your own report';
  END IF;
  IF v_report.status NOT IN ('open', 'reviewing')
     OR (p_outcome = 'reviewing' AND v_report.status <> 'open') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  PERFORM private.audit_write('report.resolve', 'public.reports', p_report_id::text,
    jsonb_build_object('status', v_report.status), jsonb_build_object('status', p_outcome), NULL);
  UPDATE public.reports r
  SET status = p_outcome::public.report_status,
      resolved_by = CASE WHEN p_outcome <> 'reviewing' THEN v_uid END,
      resolved_at = CASE WHEN p_outcome <> 'reviewing' THEN now() END,
      resolution_note = coalesce(v_note, r.resolution_note)
  WHERE r.id = p_report_id
     OR (r.case_id = v_report.case_id AND r.status IN ('open', 'reviewing')
         AND (p_outcome <> 'reviewing' OR r.status = 'open'));
  IF p_outcome <> 'reviewing' AND v_case.status = 'open' THEN
    PERFORM private.apply_moderation_decision(v_case, p_outcome = 'actioned', v_uid);
  END IF;

  v_result := jsonb_build_object('report_id', p_report_id, 'status', p_outcome);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- ---------------------------------------------------------------------------
-- The safety alarm, restated whole from 20261202120000. It failed for an escalated SOS and for a
-- child-safety Meet report nobody had taken, and now also for:
--   * one that was taken and is past its hours (`meet.moderation.sla_hours`, two for a child);
--   * a child-safety report about a meet-up or an errand, on the same two terms;
--   * an open child-safety case past those hours: a held text, or content whose report was closed
--     without deciding it. A case a live child-safety report is on is that report's to count, so
--     taking the report clears the page even when the case is older.
-- An escalated report is a super admin's and does not page: it may have to stay open for as long as
-- the evidence is needed (RB-17 section 4), and an alarm that never clears hides the next SOS.
-- Counts and ages only: no person, no report id leaves the database.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_safety_alarm()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'status', CASE WHEN s.n + m.n + m.late + r.n + r.late + c.late > 0 THEN 'fail' ELSE 'ok' END,
    'checked_at', now(),
    'unacknowledged', s.n,
    'oldest_escalated_seconds', s.oldest,
    'meet_child_safety_open', m.n,
    'meet_child_safety_oldest_seconds', m.oldest,
    'meet_child_safety_late', m.late,
    'child_safety_reports_open', r.n,
    'child_safety_reports_late', r.late,
    'child_safety_cases_late', c.late)
  FROM (SELECT now() - (private.meet_sla_due(1::smallint, now()) - now()) AS cutoff) d
  CROSS JOIN LATERAL (
    SELECT count(*) AS n, extract(epoch FROM now() - min(x.escalated_at))::integer AS oldest
    FROM public.sos_incidents x
    WHERE x.status = 'open' AND x.escalated_at IS NOT NULL) s
  CROSS JOIN LATERAL (
    SELECT count(*) FILTER (WHERE x.status = 'open') AS n,
           extract(epoch FROM now() - min(x.created_at) FILTER (WHERE x.status = 'open'))::integer
             AS oldest,
           count(*) FILTER (WHERE x.status = 'reviewing' AND x.sla_due_at < now()) AS late
    FROM public.meet_reports x
    WHERE x.priority = 1 AND x.status IN ('open', 'reviewing')) m
  CROSS JOIN LATERAL (
    SELECT count(*) FILTER (WHERE x.status = 'open') AS n,
           count(*) FILTER (WHERE x.status = 'reviewing' AND x.created_at < d.cutoff) AS late
    FROM public.reports x
    WHERE x.status IN ('open', 'reviewing') AND x.reason_code IN ('underage', 'child_safety')) r
  CROSS JOIN LATERAL (
    SELECT count(*) AS late
    FROM public.moderation_cases x
    WHERE x.status = 'open' AND private.meet_case_priority(x.subject_kind, x.labels) = 1
      AND x.created_at < d.cutoff
      AND NOT EXISTS (SELECT 1 FROM public.meet_reports y
                      WHERE y.case_id = x.id AND y.priority = 1
                        AND y.status IN ('open', 'reviewing', 'escalated'))
      AND NOT EXISTS (SELECT 1 FROM public.reports y
                      WHERE y.case_id = x.id AND y.status IN ('open', 'reviewing')
                        AND y.reason_code IN ('underage', 'child_safety'))) c;
$$;

-- ---------------------------------------------------------------------------
-- Grants. `CREATE OR REPLACE` keeps the ones the restated functions had.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION
  private.user_report_countries(public.reports),
  private.user_reports_waiting(char),
  private.apply_moderation_decision(public.moderation_cases, boolean, uuid),
  private.moderation_case_settles_reports(),
  private.moderation_case_content(text, text)
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION
  public.report_meetup(text, uuid, text, text, boolean),
  public.moderation_case_detail(uuid),
  public.user_report_queue(integer),
  public.resolve_user_report(text, uuid, text, text)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
  public.report_meetup(text, uuid, text, text, boolean),
  public.moderation_case_detail(uuid),
  public.user_report_queue(integer),
  public.resolve_user_report(text, uuid, text, text)
TO authenticated;
