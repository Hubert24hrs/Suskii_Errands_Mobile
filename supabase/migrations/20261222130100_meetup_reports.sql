-- M2 and the alarm half of the Meet staff work (fix round 2026-12-22): a meet-up can be reported and
-- its host blocked, and staff can see and decide every report about an errand or a meet-up.
--
-- A meet-up shows its host's first name and no id, so the app had nothing to report or block. And a
-- report from an errand (`report_user`) had no staff side: no queue and no way to close it.
--
--   report_meetup           finds the host itself, files the report, opens the meet-up's moderation
--                           case or joins the one already open, and by default blocks the host
--   report_user             now takes the same fixed reasons
--   user_report_queue       the open and taken errand and meet-up reports, and who took one
--   resolve_user_report     takes one, upholds it, dismisses it, or sends it up to a super admin
--   moderation_case_detail  what a held errand, message, rating or meet-up says
--   get_safety_alarm        counts child-safety work outside Meet's own reports, and work somebody
--                           took and left
--
-- A report and its case are one piece of work, joined by `reports.case_id`. Deciding the case
-- settles every report on it (a trigger, so no path can forget), resolving a report decides its
-- case, `moderation_queue` leaves out a case its report already shows, and
-- `private.user_reports_waiting` counts the two once.
--
-- One exception: a report about a child is never settled along with something else. It can join a
-- case after somebody opened the page, so it is taken by itself, a decision waits until every one of
-- them is taken, and the case is then closed through one of them.
--
-- One about a child holds the host as a report on their Meet profile does, and an upheld one goes on
-- to Meet's own queue, because the support agent who upheld it cannot suspend anybody on Meet.
-- One on an errand, between its two sides, holds them too, as the public child-safety page and the
-- privacy policy say of every such report. It lets go when it is closed: whether they stay off Meet is
-- a super admin's act of its own (RB-17 section 10).
--
-- A meet-up report keeps a copy of what it was about, for as long as Meet's own evidence is kept: a
-- host who closes their account takes their meet-ups with them. One that has to stay open for that
-- copy is escalated, which stops it paging and leaves closing it to a super admin (RB-17 section 4).
--
-- And a block, whichever screen made it, ends both people's places at each other's meet-ups.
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
  -- The meet-up as it was when it was reported, and once the report is closed the day the copy goes.
  ADD COLUMN evidence jsonb,
  ADD COLUMN evidence_until timestamptz,
  -- Who said "I have this one", and when; `resolved_by` is who closed it.
  ADD COLUMN taken_by uuid REFERENCES auth.users (id),
  ADD COLUMN taken_at timestamptz,
  -- Taken, and a super admin's to close. Not a status: everything that reads a taken report as one
  -- still being worked on is right about this one too.
  ADD COLUMN escalated_at timestamptz,
  -- As on `meet_reports`: while this report is live, the person it is about is off Meet.
  ADD COLUMN held_subject boolean NOT NULL DEFAULT false,
  ADD CONSTRAINT reports_kind_check
    CHECK (kind = 'meetup' OR (kind = 'errand' AND meetup_id IS NULL)),
  ADD CONSTRAINT reports_taken_whole CHECK ((taken_by IS NULL) = (taken_at IS NULL));
CREATE INDEX reports_case ON public.reports (case_id) WHERE case_id IS NOT NULL;
CREATE INDEX reports_meetup ON public.reports (meetup_id) WHERE meetup_id IS NOT NULL;
CREATE INDEX reports_evidence_due ON public.reports (evidence_until) WHERE evidence_until IS NOT NULL;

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

-- Two changes. A meet-up report is not read here at all: it carries its host's auth uid, which never
-- reaches a member (D15), its reporter included, and it is support's to read, through
-- `user_report_queue` and `moderation_case_detail`, which write down who looked. And nobody reads a
-- report about themselves, staff included.
DROP POLICY reports_read_own ON public.reports;
CREATE POLICY reports_read_own ON public.reports FOR SELECT TO authenticated
  USING (kind = 'errand'
         AND (reporter_id = (SELECT auth.uid())
              OR (subject_user_id IS DISTINCT FROM (SELECT auth.uid())
                  AND (SELECT private.admin_may_read_user(reports.reporter_id,
                         ARRAY['support_agent', 'dispute_officer']::public.admin_role[])))));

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

-- Gives one report one of `resolve_user_report`'s outcomes and writes that down under its own id: a
-- decision settles several, and the record has to name each, not only the one whose button was pressed.
CREATE FUNCTION private.settle_user_report(
  p_report public.reports, p_outcome text, p_by uuid, p_note text DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_closes boolean := p_outcome IN ('actioned', 'dismissed');
  v_status public.report_status :=
    (CASE WHEN v_closes THEN p_outcome ELSE 'reviewing' END)::public.report_status;
BEGIN
  UPDATE public.reports r
  SET status = v_status,
      taken_by = CASE WHEN v_closes THEN r.taken_by ELSE coalesce(r.taken_by, p_by) END,
      taken_at = CASE WHEN v_closes THEN r.taken_at ELSE coalesce(r.taken_at, now()) END,
      escalated_at = CASE WHEN p_outcome = 'escalated' THEN now() ELSE r.escalated_at END,
      resolved_by = CASE WHEN v_closes THEN p_by END,
      resolved_at = CASE WHEN v_closes THEN now() END,
      resolution_note = coalesce(p_note, r.resolution_note),
      evidence_until = CASE WHEN v_closes AND r.evidence IS NOT NULL THEN now() + make_interval(
                         days => private.meet_retention_days('evidence_after_close_days', 90)) END
  WHERE r.id = p_report.id;
  PERFORM private.audit_write('report.resolve', 'public.reports', p_report.id::text,
    jsonb_build_object('status', p_report.status),
    jsonb_build_object('status', v_status, 'outcome', p_outcome), NULL);
END $$;

-- `resolve_user_report` has closed them all by the time it decides the case. Anything else that
-- decides one is stopped here while a report about a child waits on it.
CREATE FUNCTION private.moderation_case_settles_reports()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.reports r
             WHERE r.case_id = NEW.id AND r.status IN ('open', 'reviewing')
               AND r.reason_code IN ('underage', 'child_safety')) THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'a report about a child is waiting';
  END IF;
  PERFORM private.settle_user_report(r, CASE WHEN NEW.status = 'upheld' THEN 'actioned'
                                             ELSE 'dismissed' END, NEW.reviewer_id)
  FROM public.reports r
  WHERE r.case_id = NEW.id AND r.status IN ('open', 'reviewing');
  RETURN NEW;
END $$;

CREATE TRIGGER moderation_cases_settle_reports AFTER UPDATE OF status ON public.moderation_cases
  FOR EACH ROW
  WHEN (OLD.status = 'open' AND NEW.status <> 'open' AND NEW.subject_kind NOT LIKE 'meet\_%')
  EXECUTE FUNCTION private.moderation_case_settles_reports();

-- Restated from 20261214120000. New: nobody decides a case about their own content, or one their
-- own report is on (the rule Meet's cases, KYC and disputes already keep), a decision asks for a
-- fresh code as a decision on a Meet case does, a case with an escalated report on it is a super
-- admin's, and an answer nobody gave is refused instead of counting as "it may stay".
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
  PERFORM private.require_recent_mfa();
  -- Neither yes nor no decides nothing. It counted as "nothing wrong here".
  IF p_case_id IS NULL OR p_uphold IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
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
  IF EXISTS (SELECT 1 FROM public.reports r
             WHERE r.case_id = p_case_id AND r.status = 'reviewing' AND r.escalated_at IS NOT NULL)
     AND NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501', DETAIL = 'escalated';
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
-- A live report about a child holds the person it is about: out of discovery, their meet-ups shown
-- only to the people going (`private.meetup_visible_to`), and no new one, until somebody decided. They
-- are not told (D25).
-- ---------------------------------------------------------------------------

-- An older hold keeps its own reason and date.
CREATE FUNCTION private.meet_hold_for_report(p_user uuid, p_reason_code text)
RETURNS void
LANGUAGE sql
SET search_path = ''
AS $$
  UPDATE public.meet_profiles mp
  SET hold_reason = coalesce(mp.hold_reason,
                             CASE WHEN p_reason_code = 'child_safety' THEN 'child_safety_report'
                                  ELSE 'underage_report' END),
      hold_at = coalesce(mp.hold_at, now())
  WHERE mp.user_id = p_user;
$$;

-- Restated from 20261202120000 with `public.reports`: the hold that applies to a person, from either
-- table, on their own account or on a handset they share. NULL when none does.
CREATE OR REPLACE FUNCTION private.meet_report_hold_reason(p_user uuid)
RETURNS text
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT CASE x.reason_code WHEN 'child_safety' THEN 'child_safety_report'
                            WHEN 'underage' THEN 'underage_report'
                            ELSE 'report_threshold' END
  FROM (SELECT r.subject_user_id, r.reason_code
        FROM public.meet_reports r
        WHERE r.held_subject AND r.status IN ('open', 'reviewing', 'escalated')
        UNION ALL
        SELECT r.subject_user_id, r.reason_code
        FROM public.reports r
        WHERE r.held_subject AND r.status IN ('open', 'reviewing')) x
  WHERE x.subject_user_id = p_user
     OR x.subject_user_id IN (SELECT other.user_id FROM public.user_devices d
                              JOIN public.user_devices other
                                ON other.device_fingerprint_hash = d.device_fingerprint_hash
                               AND other.user_id <> d.user_id
                              WHERE d.user_id = p_user)
  ORDER BY (x.reason_code = 'child_safety') DESC, (x.reason_code = 'underage') DESC
  LIMIT 1;
$$;

-- Restated from 20261202120000: somebody who joins Meet while a report about themselves is open, on a
-- meet-up or an errand, evades nothing.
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
                       AND r.status IN ('open', 'reviewing', 'escalated'))
         AND NOT EXISTS (SELECT 1 FROM public.reports r
                         WHERE r.subject_user_id = NEW.user_id AND r.held_subject
                           AND r.status IN ('open', 'reviewing')) THEN
        PERFORM private.raise_fraud_flag('user', NEW.user_id::text, 'meet_hold_evasion',
          80::smallint, jsonb_build_object('source', 'meet', 'hold', v_reason));
      END IF;
    END IF;
  END IF;
  RETURN NEW;
END $$;

-- Whether somebody is on hold. A host does not need a Meet profile, and without one there is no row
-- to carry a hold: for them it is the live report itself.
CREATE FUNCTION private.meet_on_hold(p_user uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce((SELECT mp.hold_reason IS NOT NULL FROM public.meet_profiles mp
                   WHERE mp.user_id = p_user),
                  private.meet_report_hold_reason(p_user) IS NOT NULL);
$$;

-- `create_meetup` and `join_meetup` refuse a Meet profile on hold. This refuses everybody on hold,
-- with the same answer, whichever way the row arrives.
CREATE FUNCTION private.meetup_refuse_on_hold()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_user uuid;
BEGIN
  IF TG_TABLE_NAME = 'meetups' THEN
    v_user := NEW.host_id;
  ELSE
    v_user := NEW.user_id;
  END IF;
  IF private.meet_on_hold(v_user) THEN
    RAISE EXCEPTION 'ERR_MEET_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER meetups_refuse_on_hold BEFORE INSERT ON public.meetups
  FOR EACH ROW EXECUTE FUNCTION private.meetup_refuse_on_hold();
CREATE TRIGGER meetup_attendees_refuse_on_hold BEFORE INSERT ON public.meetup_attendees
  FOR EACH ROW EXECUTE FUNCTION private.meetup_refuse_on_hold();

-- Restated from 20261126120300. One report about a child on a meet-up or an errand now does what one
-- on a profile does, so the rule that notices somebody misusing them counts them all.
CREATE OR REPLACE FUNCTION private.meet_risk_rules()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_conf  jsonb := coalesce(private.remote_config_json('meet.risk'), '{}'::jsonb);
  v_count integer := 0;
  v_row   record;
BEGIN
  FOR v_row IN
    SELECT e.user_id, count(*)::integer AS n FROM public.meet_safety_events e
    WHERE e.kind = 'solicitation_blocked' AND e.created_at > now() - interval '7 days'
    GROUP BY e.user_id
    HAVING count(*) >= greatest(coalesce((v_conf ->> 'solicitation_strikes_7d')::integer, 3), 1)
  LOOP
    v_count := v_count + private.meet_risk_case(v_row.user_id, 'solicitation_strikes',
      jsonb_build_object('category', 'solicitation', 'blocked_7d', v_row.n));
  END LOOP;

  FOR v_row IN
    SELECT r.subject_user_id AS user_id, count(DISTINCT r.reporter_user_id)::integer AS n
    FROM public.meet_reports r
    WHERE r.reason_code IN ('scam_or_money_request', 'asking_for_gifts')
      AND r.origin = 'member' AND r.status <> 'dismissed' AND r.subject_user_id IS NOT NULL
      AND r.created_at > now() - interval '30 days'
    GROUP BY r.subject_user_id
    HAVING count(DISTINCT r.reporter_user_id)
           >= greatest(coalesce((v_conf ->> 'money_reports_30d')::integer, 2), 1)
  LOOP
    v_count := v_count + private.meet_risk_case(v_row.user_id, 'money_reports',
      jsonb_build_object('category', 'solicitation', 'reporters_30d', v_row.n));
  END LOOP;

  FOR v_row IN
    SELECT x.user_id, count(*)::integer AS n
    FROM (SELECT r.reporter_user_id AS user_id
          FROM public.meet_reports r
          WHERE r.reason_code IN ('underage', 'child_safety') AND r.status = 'dismissed'
            AND r.reporter_user_id IS NOT NULL AND r.resolved_at > now() - interval '30 days'
          UNION ALL
          SELECT r.reporter_id
          FROM public.reports r
          WHERE r.held_subject
            AND r.status = 'dismissed' AND r.resolved_at > now() - interval '30 days') x
    GROUP BY x.user_id
    HAVING count(*) >= greatest(coalesce((v_conf ->> 'dismissed_child_reports_30d')::integer, 3), 1)
  LOOP
    v_count := v_count + private.meet_risk_case(v_row.user_id, 'report_abuse',
      jsonb_build_object('dismissed_30d', v_row.n));
  END LOOP;
  RETURN v_count;
END $$;

-- ---------------------------------------------------------------------------
-- Blocking somebody.
-- ---------------------------------------------------------------------------

-- A block ends both people's places at each other's meet-ups, whichever screen made it. The host's
-- meet-ups leave the other person's lists with the block, and with them the button that gives a place
-- up; and the host's list of who is going leaves that person out, so a place that stayed would be one
-- the host was not shown. Nobody is told, as nobody is told of a block.
CREATE FUNCTION private.meet_blocks_end_places()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  -- `join_meetup` holds the meet-up's row while it adds a place, so one being added now is waited for.
  PERFORM 1 FROM public.meetups m
  WHERE m.host_id IN (NEW.blocker_id, NEW.blocked_id) AND m.ends_at > now()
  ORDER BY m.id FOR UPDATE;
  DELETE FROM public.meetup_attendees a
  USING public.meetups m
  WHERE a.meetup_id = m.id AND m.ends_at > now()
    AND ((m.host_id = NEW.blocker_id AND a.user_id = NEW.blocked_id)
         OR (m.host_id = NEW.blocked_id AND a.user_id = NEW.blocker_id));
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION private.meet_blocks_end_places() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER meet_blocks_end_places AFTER INSERT ON public.blocks
  FOR EACH ROW EXECUTE FUNCTION private.meet_blocks_end_places();

-- The blocks made before this.
DELETE FROM public.meetup_attendees a
USING public.meetups m
WHERE a.meetup_id = m.id AND m.ends_at > now() AND private.is_blocked_pair(m.host_id, a.user_id);

-- ---------------------------------------------------------------------------
-- Reporting somebody, for an errand or a meet-up.
-- ---------------------------------------------------------------------------

-- The reasons `meet_report` takes too. The alarm, the order of the queue and the hold go by
-- 'underage' and 'child_safety', so a reason is one of these and never something close to one.
CREATE FUNCTION private.is_report_reason(p_reason text)
RETURNS boolean
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT p_reason IS NOT NULL
     AND p_reason IN ('underage', 'child_safety', 'fake_or_impersonation', 'scam_or_money_request',
                      'asking_for_gifts', 'sexual_content', 'harassment', 'hate', 'threat_or_violence',
                      'contact_sharing', 'spam', 'offline_safety', 'other');
$$;
REVOKE ALL ON FUNCTION private.is_report_reason(text) FROM PUBLIC, anon, authenticated;

-- Restated from 20260918120700. The reason was any text of 2 to 60 characters; and what is wrong with
-- a report is said before its key is claimed, words over the column's length included.
CREATE OR REPLACE FUNCTION public.report_user(
  p_idempotency_key text,
  p_reason_code text,
  p_subject_user_id uuid DEFAULT NULL,
  p_request_id uuid DEFAULT NULL,
  p_details text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_details text := nullif(btrim(p_details), '');
  v_claim   jsonb;
  v_held    boolean;
  v_id      uuid;
BEGIN
  IF NOT private.is_report_reason(p_reason_code) OR length(v_details) > 2000
     OR (p_subject_user_id IS NULL AND p_request_id IS NULL)
     OR p_subject_user_id = v_uid THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'report_user',
    jsonb_build_object('subject', p_subject_user_id, 'request', p_request_id,
                       'reason', p_reason_code));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'report_id')::uuid;
  END IF;

  -- A report about a child takes the person off Meet before anybody has read it, so it takes having
  -- dealt with them: the two sides of one errand. One about a stranger holds nobody.
  v_held := p_reason_code IN ('underage', 'child_safety') AND EXISTS (
    SELECT 1 FROM public.requests r
    JOIN public.jobs j ON j.request_id = r.id
    WHERE r.id = p_request_id
      AND ((r.customer_id = v_uid AND p_subject_user_id IN (j.provider_id, j.worker_id))
           OR (r.customer_id = p_subject_user_id AND v_uid IN (j.provider_id, j.worker_id))));
  INSERT INTO public.reports (reporter_id, subject_user_id, request_id, reason_code, details,
                              held_subject)
  VALUES (v_uid, p_subject_user_id, p_request_id, p_reason_code, v_details, v_held)
  RETURNING id INTO v_id;
  IF v_held THEN
    PERFORM private.meet_hold_for_report(p_subject_user_id, p_reason_code);
  END IF;

  -- Reports go to a human queue, so the event is the point: nothing else here judges anything.
  PERFORM private.emit_event('report', v_id::text, 'report.opened',
    jsonb_build_object('reporter_id', v_uid, 'subject_user_id', p_subject_user_id,
                       'request_id', p_request_id, 'reason', p_reason_code));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('report_id', v_id));
  RETURN v_id;
END $$;

-- Anybody who can reach the meet-up, a Meet member or not, and somebody who is going even after it
-- ended. That a hold has taken it off the lists does not matter: whoever had it open can still say
-- what they saw. The limit of 20 reports a day is the table's own trigger, errand reports included.
-- Nothing is hidden and nobody is judged by any other report: a person reads it.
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
  v_child   boolean := p_reason_code IN ('underage', 'child_safety');
  v_claim   jsonb;
  v_meetup  public.meetups%ROWTYPE;
  v_report  uuid := gen_random_uuid();
  v_label   jsonb;
  v_case    uuid;
  v_result  jsonb;
BEGIN
  IF p_meetup_id IS NULL OR p_block IS NULL OR length(v_details) > 2000
     OR NOT private.is_report_reason(p_reason_code) THEN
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
  IF NOT FOUND OR private.meetup_reachable_by(v_meetup, v_uid,
       (SELECT p.country_code FROM public.profiles p WHERE p.user_id = v_uid)) IS NOT TRUE THEN
    RAISE EXCEPTION 'ERR_MEETUP_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_meetup.host_id = v_uid THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'your own meet-up';
  END IF;

  -- One open case for a meet-up however many people report it. The lock keeps two reports that
  -- arrive together from opening one each; it is not on the meet-up's row, which a decision takes
  -- after the case. One that staff have taken down gets no new case: that is decided, and what is
  -- left to act on is the report, which goes on the case that took it down.
  PERFORM pg_advisory_xact_lock(hashtextextended('report_meetup:' || p_meetup_id::text, 0));
  v_label := jsonb_build_object('review', 'report', 'reason_code', p_reason_code,
                                'report_id', v_report);
  SELECT c.id INTO v_case FROM public.moderation_cases c
  WHERE c.subject_kind = 'meetup' AND c.subject_id = p_meetup_id::text AND c.status = 'open'
  ORDER BY c.created_at LIMIT 1
  FOR UPDATE;
  IF v_case IS NOT NULL THEN
    UPDATE public.moderation_cases c SET labels = c.labels || v_label WHERE c.id = v_case;
  ELSIF EXISTS (SELECT 1 FROM public.meetups m
                WHERE m.id = p_meetup_id AND m.moderation_status = 'rejected') THEN
    SELECT c.id INTO v_case FROM public.moderation_cases c
    WHERE c.subject_kind = 'meetup' AND c.subject_id = p_meetup_id::text AND c.status = 'upheld'
    ORDER BY c.reviewed_at DESC NULLS LAST LIMIT 1;
  ELSE
    v_case := private.open_moderation_case('meetup', p_meetup_id::text, v_meetup.host_id,
      jsonb_build_object('action', 'hold', 'labels', jsonb_build_array(v_label)), 'report');
  END IF;

  INSERT INTO public.reports (id, kind, reporter_id, subject_user_id, meetup_id, case_id,
                              reason_code, details, evidence, held_subject)
  VALUES (v_report, 'meetup', v_uid, v_meetup.host_id, p_meetup_id, v_case, p_reason_code,
          v_details, private.moderation_case_content('meetup', p_meetup_id::text), v_child);
  PERFORM private.emit_event('report', v_report::text, 'report.opened',
    jsonb_build_object('reporter_id', v_uid, 'subject_user_id', v_meetup.host_id,
                       'meetup_id', p_meetup_id, 'reason', p_reason_code));
  IF v_child THEN
    PERFORM private.meet_hold_for_report(v_meetup.host_id, p_reason_code);
  END IF;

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
    -- The block gave up every place still ahead (`private.meet_blocks_end_places`); this one goes even
    -- when the meet-up is over.
    DELETE FROM public.meetup_attendees a WHERE a.meetup_id = p_meetup_id AND a.user_id = v_uid;
  END IF;

  v_result := jsonb_build_object('report_id', v_report, 'blocked', p_block);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- ---------------------------------------------------------------------------
-- What staff read and decide. Roles: super_admin and support_agent (which a country admin holds),
-- in their countries, and never a report or a case about themselves.
-- ---------------------------------------------------------------------------

-- What a held errand message, rating, request or meet-up says. Empty when it has been erased. A
-- meet-up report keeps this as its evidence, so a meet-up's coordinates do not belong in it.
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
    'author_country_code', (SELECT p.country_code FROM public.profiles p
                            WHERE p.user_id = v_case.author_id),
    'created_at', v_case.created_at, 'reviewed_at', v_case.reviewed_at,
    -- A meet-up goes with its host's account, and with it anybody's chance to come. What the first
    -- report kept is what there is to judge.
    'content', coalesce(private.moderation_case_content(v_case.subject_kind, v_case.subject_id),
                        (SELECT r.evidence || '{"status": "cancelled", "erased": true}'
                         FROM public.reports r
                         WHERE r.case_id = v_case.id AND r.evidence IS NOT NULL
                         ORDER BY r.created_at, r.id LIMIT 1)),
    'reports', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                         'report_id', r.id, 'reporter_user_id', r.reporter_id,
                         'reason_code', r.reason_code, 'details', r.details,
                         'status', r.status, 'taken_by', r.taken_by,
                         'taken_by_first_name', nullif(private.first_name(tp.display_name), ''),
                         'taken_at', r.taken_at, 'escalated_at', r.escalated_at,
                         'created_at', r.created_at)
                       ORDER BY r.created_at, r.id), '[]'::jsonb)
                FROM public.reports r
                LEFT JOIN public.profiles tp ON tp.user_id = r.taken_by
                WHERE r.case_id = v_case.id));
END $$;

-- The reports nobody has closed, one row each, the most urgent first and what waits for a super
-- admin last. `child_safety`, `due_at`, `overdue` and `reports_on_case` speak for the whole piece of
-- work: every live report on the same case. The hours are Meet's own (`meet.moderation.sla_hours`):
-- two for a child, a day for the rest. Escalated work is never late, until another report about a
-- child joins it. Within a case the report to act on comes first.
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
           'taken_by', r.taken_by, 'taken_by_first_name', nullif(private.first_name(tp.display_name), ''),
           'taken_at', r.taken_at, 'escalated_at', r.escalated_at, 'held_subject', r.held_subject,
           'child_safety', w.child, 'due_at', w.due, 'overdue', w.due < now() AND NOT w.escalated,
           'case_id', r.case_id, 'reports_on_case', w.n,
           'reporter_user_id', r.reporter_id,
           'reporter_first_name', private.first_name(rp.display_name),
           'reporter_country_code', rp.country_code,
           'subject_user_id', r.subject_user_id,
           'subject_country_code', sp.country_code,
           -- The name the reporter saw: a meet-up shows its host's Meet name when there is one.
           'subject_first_name', CASE WHEN r.kind = 'meetup' THEN
                                        coalesce(sm.first_name, private.first_name(sp.display_name))
                                      ELSE private.first_name(sp.display_name) END,
           'request_id', r.request_id, 'request_text', rq.description, 'request_status', rq.status,
           'meetup_id', r.meetup_id, 'meetup_title', coalesce(m.title, r.evidence ->> 'title'),
           'meetup_starts_at', coalesce(to_jsonb(m.starts_at), r.evidence -> 'starts_at'),
           'meetup_status', coalesce(m.status::text,
                                     CASE WHEN r.evidence IS NOT NULL THEN 'cancelled' END))
  FROM public.reports r
  CROSS JOIN LATERAL (
    SELECT count(*) AS n, bool_or(x.child) AS child,
           bool_or(x.sent_up) AND NOT bool_or(x.child AND NOT x.sent_up) AS escalated,
           coalesce(min(x.due) FILTER (WHERE NOT x.sent_up), min(x.due)) AS due
    FROM (SELECT c.child, o.escalated_at IS NOT NULL AS sent_up,
                 private.meet_sla_due(CASE WHEN c.child THEN 1 ELSE 2 END::smallint, o.created_at)
                   AS due
          FROM public.reports o,
               LATERAL (SELECT o.reason_code IN ('underage', 'child_safety') AS child) c
          WHERE o.id = r.id OR (o.case_id = r.case_id AND o.status IN ('open', 'reviewing'))) x) w
  LEFT JOIN public.profiles rp ON rp.user_id = r.reporter_id
  LEFT JOIN public.profiles sp ON sp.user_id = r.subject_user_id
  LEFT JOIN public.profiles tp ON tp.user_id = r.taken_by
  LEFT JOIN public.meet_profiles sm ON sm.user_id = r.subject_user_id
  LEFT JOIN public.requests rq ON rq.id = r.request_id
  LEFT JOIN public.meetups m ON m.id = r.meetup_id
  WHERE r.status IN ('open', 'reviewing')
    AND r.subject_user_id IS DISTINCT FROM v_uid
    AND private.admin_may_read_countries(private.user_report_countries(r),
                                         ARRAY['support_agent']::public.admin_role[])
  ORDER BY w.escalated, w.child DESC, w.due,
           (r.reason_code IN ('underage', 'child_safety') AND r.escalated_at IS NULL) DESC,
           (r.reason_code IN ('underage', 'child_safety')) DESC, r.created_at, r.id
  LIMIT least(greatest(coalesce(p_limit, 50), 1), 200);
END $$;

-- An upheld report about a child on a meet-up is not the end of it: the meet-up is down and its host
-- is still at Meet. What follows for them is decided from Meet's own queue, by somebody who can
-- suspend, so it becomes a report there. It keeps the host on hold and has the usual two hours; one
-- nobody has taken pages (RB-17), and somebody who can suspend and upheld it themselves has taken it.
-- It carries the words of the reports that were upheld, never of one that was put aside, and when they
-- are too many for it, the oldest go.
--
-- Each one upheld after it opens its own, with the words of them all, and the host stays on hold until
-- every one is decided. It is never added to a report somebody else may be reading: closing that one
-- would close it unread. What somebody upholds while they have the host's report themselves goes onto
-- that one, except without a case, where only its own words are known.
ALTER TABLE public.meet_reports DROP CONSTRAINT meet_reports_subject_kind_check;
ALTER TABLE public.meet_reports
  ADD CONSTRAINT meet_reports_subject_kind_check
    CHECK (subject_kind IN ('meet_profile', 'meet_photo', 'meet_prompt', 'meet_message',
                            'meet_status', 'meet_game_answer', 'meet_reach', 'meetup', 'none')),
  -- As on `reports`; `admin_meet_take_report` (20261222130400) writes them for every other report.
  ADD COLUMN taken_by uuid REFERENCES auth.users (id),
  ADD COLUMN taken_at timestamptz,
  ADD CONSTRAINT meet_reports_taken_whole CHECK ((taken_by IS NULL) = (taken_at IS NULL));

CREATE FUNCTION private.meetup_report_to_meet(p_report public.reports, p_by uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_meetup text := p_report.evidence ->> 'meetup_id';
  v_taken  boolean := private.has_admin_role(
                        ARRAY['meet_moderator', 'super_admin']::public.admin_role[]);
  v_reason text;
  v_words  text;
  v_report uuid;
BEGIN
  SELECT CASE WHEN bool_or(r.reason_code = 'child_safety') THEN 'child_safety' ELSE 'underage' END,
         right(string_agg(r.details, E'\n\n' ORDER BY r.created_at, r.id), 2000)
  INTO v_reason, v_words
  FROM public.reports r
  WHERE (r.id = p_report.id OR r.case_id = p_report.case_id) AND r.status = 'actioned'
    AND r.reason_code IN ('underage', 'child_safety');

  UPDATE public.meet_reports r SET reason_code = v_reason, details = v_words
  WHERE r.origin = 'system' AND r.subject_kind = 'meetup' AND r.subject_id = v_meetup
    AND r.status = 'reviewing' AND r.taken_by = p_by AND p_report.case_id IS NOT NULL;
  IF FOUND THEN
    RETURN;
  END IF;

  INSERT INTO public.meet_reports (origin, subject_user_id, subject_profile_id, subject_kind,
                                   subject_id, reason_code, details, priority, status,
                                   taken_by, taken_at, held_subject, sla_due_at)
  VALUES ('system', p_report.subject_user_id,
          (SELECT mp.id FROM public.meet_profiles mp WHERE mp.user_id = p_report.subject_user_id),
          'meetup', v_meetup, v_reason, v_words, 1,
          CASE WHEN v_taken THEN 'reviewing' ELSE 'open' END,
          CASE WHEN v_taken THEN p_by END, CASE WHEN v_taken THEN now() END,
          true, private.meet_sla_due(1::smallint, now()))
  RETURNING id INTO v_report;
  -- `first_name` is the key `meet_erase_account` takes out.
  INSERT INTO public.meet_report_evidence (report_id, snapshot)
  VALUES (v_report, (p_report.evidence - 'host_first_name') || jsonb_strip_nulls(jsonb_build_object(
            'kind', 'meetup', 'first_name', p_report.evidence -> 'host_first_name',
            'decision', 'upheld', 'decided_by', p_by, 'report_id', p_report.id)));
END $$;

-- `reviewing` takes a report that is open, and with it every other open report on the same case but
-- one about a child, which somebody has to take by itself. `actioned` and `dismissed` close it, and
-- with a case every report on it, and decide the case, upheld or overturned: an upheld meet-up comes
-- down. That is refused while another report about a child waits untaken, and through an ordinary
-- report while there is one about a child at all. Without a case the report alone is closed, and
-- what follows for the account is a separate, explicit act (OD-25).
-- `escalated` sends the whole piece of work to a super admin on the same terms: it stays open, stops
-- paging, and only they close it. It is not a way to put aside what nobody has read.
-- Every outcome but `reviewing` asks for a fresh code, as a decision on a Meet report does: whoever
-- the alarm woke can take it first, and enter the code when they decide.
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
  v_child  boolean;
  v_result jsonb;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF p_outcome IS DISTINCT FROM 'reviewing' THEN
    PERFORM private.require_recent_mfa();
  END IF;
  IF p_report_id IS NULL OR p_outcome IS NULL
     OR p_outcome NOT IN ('reviewing', 'actioned', 'dismissed', 'escalated')
     OR length(v_note) > 1000 THEN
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
     OR (p_outcome = 'reviewing' AND v_report.status <> 'open')
     OR (p_outcome = 'escalated' AND v_report.escalated_at IS NOT NULL) THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  v_child := v_report.reason_code IN ('underage', 'child_safety');
  IF p_outcome <> 'reviewing' AND EXISTS (
       SELECT 1 FROM public.reports r
       WHERE r.case_id = v_report.case_id AND r.id <> p_report_id
         AND r.reason_code IN ('underage', 'child_safety')
         AND (r.status = 'open' OR (r.status = 'reviewing' AND NOT v_child))) THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'a report about a child is waiting';
  END IF;
  -- The one who sent it up does not bring it back, not through another report on the case either.
  IF p_outcome IN ('actioned', 'dismissed')
     AND EXISTS (SELECT 1 FROM public.reports r
                 WHERE (r.id = p_report_id OR r.case_id = v_report.case_id)
                   AND r.status = 'reviewing' AND r.escalated_at IS NOT NULL)
     AND NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501', DETAIL = 'escalated';
  END IF;
  -- Whoever reads it next has to know what it was put aside on.
  IF p_outcome = 'dismissed' AND v_note IS NULL AND v_child THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'note';
  END IF;

  PERFORM private.settle_user_report(r, p_outcome, v_uid, v_note)
  FROM public.reports r
  WHERE r.id = p_report_id
     OR (r.case_id = v_report.case_id
         AND CASE p_outcome
               WHEN 'reviewing'
                 THEN r.status = 'open' AND r.reason_code NOT IN ('underage', 'child_safety')
               WHEN 'escalated'
                 THEN r.status IN ('open', 'reviewing') AND r.escalated_at IS NULL
               ELSE r.status IN ('open', 'reviewing') END);
  IF p_outcome IN ('actioned', 'dismissed') AND v_case.status = 'open' THEN
    PERFORM private.apply_moderation_decision(v_case, p_outcome = 'actioned', v_uid);
  END IF;
  -- After the reports are closed, so that they no longer count for the hold themselves.
  IF p_outcome IN ('actioned', 'dismissed') AND v_report.held_subject THEN
    IF p_outcome = 'actioned' AND v_report.kind = 'meetup' THEN
      PERFORM private.meetup_report_to_meet(v_report, v_uid);
    END IF;
    PERFORM private.meet_release_hold(v_report.subject_user_id);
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
           count(*) FILTER (WHERE x.status = 'reviewing' AND x.escalated_at IS NULL
                              AND x.created_at < d.cutoff) AS late
    FROM public.reports x
    WHERE x.status IN ('open', 'reviewing') AND x.reason_code IN ('underage', 'child_safety')) r
  CROSS JOIN LATERAL (
    SELECT count(*) AS late
    FROM public.moderation_cases x
    CROSS JOIN LATERAL (
      SELECT ARRAY(SELECT y.status FROM public.meet_reports y WHERE y.case_id = x.id AND y.priority = 1
                   UNION ALL
                   SELECT y.status::text FROM public.reports y
                   WHERE y.case_id = x.id AND y.reason_code IN ('underage', 'child_safety')) AS statuses) k
    WHERE x.status = 'open' AND private.meet_case_priority(x.subject_kind, x.labels) = 1
      AND x.created_at < d.cutoff
      AND NOT EXISTS (SELECT 1 FROM public.meet_reports y
                      WHERE y.case_id = x.id AND y.priority = 1
                        AND y.status IN ('open', 'reviewing', 'escalated'))
      AND NOT EXISTS (SELECT 1 FROM public.reports y
                      WHERE y.case_id = x.id AND y.status IN ('open', 'reviewing')
                        AND y.reason_code IN ('underage', 'child_safety'))
      -- A dismissed report about a child leaves its reason on the case, and another report may keep
      -- the case open. Then nothing about a child is left to decide, unless our own check found the
      -- words or another report about a child was upheld.
      AND (x.labels @> '[{"category": "underage"}]' OR x.labels @> '[{"category": "child_safety"}]'
           OR 'dismissed' <> ALL (k.statuses) OR 'actioned' = ANY (k.statuses))) c;
$$;

-- ---------------------------------------------------------------------------
-- How long what was reported is kept.
-- ---------------------------------------------------------------------------

-- Restated from 20261126120700 with the last step: a meet-up report's copy and its words go on the
-- day Meet's would.
CREATE OR REPLACE FUNCTION private.meet_purge_evidence()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_due     record;
  v_folder  text;
  v_count   integer := 0;
  v_meetups integer;
BEGIN
  FOR v_due IN
    SELECT ev.report_id, ev.media_copies
    FROM public.meet_report_evidence ev
    WHERE ev.retain_until <= now()
    ORDER BY ev.retain_until
    LIMIT 500
    FOR UPDATE SKIP LOCKED
  LOOP
    FOR v_folder IN
      SELECT DISTINCT split_part(cp.path, '/', 1)
      FROM unnest(v_due.media_copies) cp (path)
      WHERE cp.path ~ ('^[0-9a-f-]{36}/e/' || v_due.report_id::text || '/')
    LOOP
      PERFORM private.emit_event('storage', v_folder, 'storage.erase_evidence',
        jsonb_build_object('bucket', 'meet-media', 'report_id', v_due.report_id));
    END LOOP;
    DELETE FROM public.meet_report_evidence ev WHERE ev.report_id = v_due.report_id;
    UPDATE public.meet_reports r SET details = NULL WHERE r.id = v_due.report_id;
    v_count := v_count + 1;
  END LOOP;
  UPDATE public.reports r SET evidence = NULL, evidence_until = NULL, details = NULL
  WHERE r.evidence_until <= now();
  GET DIAGNOSTICS v_meetups = ROW_COUNT;
  RETURN v_count + v_meetups;
END $$;

-- Restated from 20261126120800 with the second table: a selfie is what a report that somebody is under
-- 18 may turn on, whether it was made on their profile, their meet-up or an errand.
CREATE OR REPLACE FUNCTION private.meet_verification_held(p_user uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.meet_reports r
                 WHERE r.subject_user_id = p_user
                   AND r.reason_code IN ('underage', 'child_safety')
                   AND r.status IN ('open', 'reviewing', 'escalated'))
      OR EXISTS (SELECT 1 FROM public.reports r
                 WHERE r.subject_user_id = p_user AND r.held_subject
                   AND r.status IN ('open', 'reviewing'));
$$;

-- ---------------------------------------------------------------------------
-- Grants. `CREATE OR REPLACE` keeps the ones the restated functions had.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION
  private.user_report_countries(public.reports),
  private.user_reports_waiting(char),
  private.apply_moderation_decision(public.moderation_cases, boolean, uuid),
  private.settle_user_report(public.reports, text, uuid, text),
  private.meet_hold_for_report(uuid, text),
  private.meet_on_hold(uuid),
  private.meetup_refuse_on_hold(),
  private.meetup_report_to_meet(public.reports, uuid),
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
