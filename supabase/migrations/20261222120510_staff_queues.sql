-- B11: what waits for staff is counted on the dashboard, and pages somebody after a day.
--
--   * `admin_overview` gains six counts, each for the roles that can work that queue.
--   * `get_queue_alarm()` answers `health?scope=queues`, with its own uptime check and alert policy.
--     It is not part of the money alarm because an alert that is open cannot page again: a ticket
--     nobody answered over a weekend would keep a held payout quiet. The default scope, which a
--     deploy's smoke test reads, does not know about it.

-- 0 turns it off. `ops.export_alarm_hours` gives the copies of personal data hours of their own,
-- where they are sent on one day of the week; unset, they follow this one.
INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('ops.queue_alarm_hours', NULL, '24', false)
ON CONFLICT DO NOTHING;

-- The alarm is probed every few minutes from three regions, so it may not scan a table that only
-- grows. The other queues have their index already.
CREATE INDEX organizations_waiting ON public.organizations (created_at)
  WHERE verification_status IN ('unverified', 'pending', 'in_review');

-- One row for each thing that waits for a member of staff, by the rule of the page that lists it.
-- The dashboard and the alarm both read this, so they cannot disagree. `about_user` is the one
-- person whose own list leaves the row out: nobody decides about themselves.
CREATE FUNCTION private.staff_queue_items()
RETURNS TABLE (queue text, country_code char(2), about_user uuid, waiting_since timestamptz,
               escalated boolean)
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  -- A ticket waits from the first message nobody has answered. A note to a colleague is no answer.
  SELECT 'tickets', p.country_code, NULL::uuid,
         coalesce((SELECT min(m.created_at) FROM public.ticket_messages m
                   WHERE m.ticket_id = t.id AND m.author_id = t.user_id
                     AND m.id > coalesce((SELECT max(s.id) FROM public.ticket_messages s
                                          WHERE s.ticket_id = t.id AND s.author_id <> t.user_id
                                            AND NOT s.internal), 0)),
                  t.updated_at),
         false
  FROM public.support_tickets t
  LEFT JOIN public.profiles p ON p.user_id = t.user_id
  WHERE t.status IN ('open', 'waiting_on_support')
  UNION ALL
  SELECT 'id_checks', p.country_code, k.user_id, coalesce(k.submitted_at, k.updated_at), false
  FROM kyc.kyc_steps k
  LEFT JOIN public.profiles p ON p.user_id = k.user_id
  WHERE k.status = 'in_review'
  UNION ALL
  -- The same page lists the businesses to check, from the day each registered until it is decided.
  SELECT 'id_checks', o.country_code, NULL::uuid, o.created_at, false
  FROM public.organizations o
  WHERE o.verification_status IN ('unverified', 'pending', 'in_review')
  UNION ALL
  SELECT 'withdrawals', p.country_code, NULL::uuid, w.created_at, false
  FROM public.withdrawals w
  LEFT JOIN public.profiles p ON p.user_id = w.user_id
  WHERE w.status = 'awaiting_approval'
  UNION ALL
  SELECT 'exports', p.country_code, NULL::uuid, e.requested_at, false
  FROM public.data_export_requests e
  LEFT JOIN public.profiles p ON p.user_id = e.user_id
  WHERE e.status IN ('requested', 'processing')
  UNION ALL
  -- `case_id` and `escalated_at` come with the page for these reports, in a later migration, so
  -- they are read by name. Escalating a report escalates everything on its case.
  SELECT 'reports', coalesce(e.country_code, p.country_code), r.subject_user_id, r.created_at,
         bool_or(to_jsonb(r) ->> 'escalated_at' IS NOT NULL)
           OVER (PARTITION BY coalesce(to_jsonb(r) ->> 'case_id', r.id::text))
  FROM public.reports r
  LEFT JOIN public.requests e ON e.id = r.request_id
  LEFT JOIN public.profiles p ON p.user_id = r.reporter_id
  WHERE r.status IN ('open', 'reviewing')
  UNION ALL
  SELECT 'meet_reports', p.country_code, r.subject_user_id, r.created_at, r.status = 'escalated'
  FROM public.meet_reports r
  LEFT JOIN public.profiles p ON p.user_id = coalesce(r.subject_user_id, r.reporter_user_id)
  WHERE r.status IN ('open', 'reviewing', 'escalated')
  UNION ALL
  -- Held Meet content. With a live report on it, it is decided from the report and counted there.
  SELECT 'meet_content', p.country_code, c.author_id, c.created_at, false
  FROM public.moderation_cases c
  LEFT JOIN public.profiles p ON p.user_id = c.author_id
  WHERE c.status = 'open' AND c.subject_kind LIKE 'meet\_%'
    AND NOT EXISTS (SELECT 1 FROM public.meet_reports r
                    WHERE r.case_id = c.id AND r.status IN ('open', 'reviewing', 'escalated'));
$$;

-- How many reports about people and content that page lists for the caller. The migration that builds
-- the page brings the count; NULL until it is there, so this asks at every call.
CREATE FUNCTION private.report_page_waiting(p_country char(2))
RETURNS integer
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_count_fn regprocedure := to_regprocedure('private.user_reports_waiting(character)');
  v_waiting  integer;
BEGIN
  IF v_count_fn IS NOT NULL THEN
    EXECUTE format('SELECT %s($1)', v_count_fn::regproc) INTO v_waiting USING p_country;
  END IF;
  RETURN v_waiting;
END $$;

-- Who can work each queue: the roles its own functions admit.
CREATE FUNCTION private.may_work_queue(p_queue text)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT private.has_admin_role(CASE p_queue
    WHEN 'tickets' THEN ARRAY['super_admin', 'support_agent']::public.admin_role[]
    WHEN 'id_checks' THEN ARRAY['super_admin', 'verification_officer']::public.admin_role[]
    WHEN 'withdrawals' THEN ARRAY['super_admin', 'finance_officer']::public.admin_role[]
    WHEN 'exports' THEN ARRAY['super_admin']::public.admin_role[]
    WHEN 'reports' THEN ARRAY['super_admin', 'support_agent']::public.admin_role[]
    WHEN 'meet_reports' THEN ARRAY['super_admin', 'meet_moderator']::public.admin_role[] END);
$$;

REVOKE ALL ON FUNCTION private.staff_queue_items(), private.report_page_waiting(char),
  private.may_work_queue(text) FROM PUBLIC, anon, authenticated;

-- Six more columns, so dropped first. Otherwise the 20261222120480 definition.
DROP FUNCTION public.admin_overview();
CREATE FUNCTION public.admin_overview()
RETURNS TABLE (
  country_code char(2), currency char(3), active_users integer, active_jobs integer,
  offers_per_request numeric, gmv_30d_minor bigint, held_minor bigint,
  open_disputes integer, open_sos integer, payouts_by_hand_waiting integer,
  tickets_waiting integer, kyc_waiting integer, withdrawals_waiting integer,
  exports_waiting integer, reports_waiting integer, meet_reports_waiting integer)
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid         uuid := private.require_user();
  v_super       boolean;
  v_money       boolean;
  v_tickets     boolean;
  v_id_checks   boolean;
  v_withdrawals boolean;
  v_exports     boolean;
  v_reports     boolean;
  v_meet        boolean;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'verification_officer', 'support_agent',
       'finance_officer', 'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  v_super := private.has_admin_role(ARRAY['super_admin']::public.admin_role[]);
  v_money := private.has_admin_role(ARRAY['super_admin', 'finance_officer']::public.admin_role[]);
  v_tickets := private.may_work_queue('tickets');
  v_id_checks := private.may_work_queue('id_checks');
  v_withdrawals := private.may_work_queue('withdrawals');
  v_exports := private.may_work_queue('exports');
  v_reports := private.may_work_queue('reports');
  v_meet := private.may_work_queue('meet_reports');

  RETURN QUERY
  SELECT c.code, c.currency_code,
         (SELECT count(DISTINCT d.user_id)::integer
          FROM public.user_devices d
          JOIN public.profiles p ON p.user_id = d.user_id
          WHERE p.country_code = c.code AND d.last_seen_at >= now() - interval '24 hours'),
         (SELECT count(*)::integer FROM public.requests r
          WHERE r.country_code = c.code
            AND r.status IN ('paid_held', 'assigned', 'en_route', 'arrived', 'in_progress',
                             'completed_by_provider')),
         (SELECT round(avg(x.n), 1)
          FROM (SELECT count(o.id) AS n
                FROM public.requests r
                LEFT JOIN public.offers o ON o.request_id = r.id
                WHERE r.country_code = c.code AND r.published_at >= now() - interval '7 days'
                GROUP BY r.id) x),
         CASE WHEN v_money THEN
           (SELECT coalesce(sum(j.agreed_amount_minor), 0)::bigint
            FROM public.jobs j JOIN public.requests r ON r.id = j.request_id
            WHERE r.country_code = c.code AND j.currency = c.currency_code
              AND j.confirmed_at >= now() - interval '30 days')
         END,
         -- `admin_finance_summary`'s held figure: a settled job's payment is still `held`, so the
         -- request's status says whose money the platform is still holding.
         CASE WHEN v_money THEN
           (SELECT coalesce(sum(p.job_amount_minor + p.service_charge_minor), 0)::bigint
            FROM public.payments p JOIN public.requests r ON r.id = p.request_id
            WHERE r.country_code = c.code AND p.currency = c.currency_code
              AND p.kind = 'job' AND p.status = 'held'
              AND r.status IN ('paid_held', 'assigned', 'en_route', 'arrived', 'in_progress',
                               'completed_by_provider', 'confirmed', 'disputed'))
         END,
         (SELECT count(*)::integer FROM public.disputes d
          JOIN public.requests r ON r.id = d.request_id
          WHERE r.country_code = c.code AND d.status IN ('open', 'under_review')),
         (SELECT count(*)::integer FROM public.sos_incidents s
          LEFT JOIN public.requests r ON r.id = s.request_id
          LEFT JOIN public.profiles p ON p.user_id = s.raised_by
          WHERE coalesce(r.country_code, p.country_code) = c.code
            AND s.status IN ('open', 'acknowledged', 'dispatched')),
         -- What `staff_manual_payouts` lists as open, and the finished jobs that get there once an account
         -- has been checked, by the country that decides who sees them.
         CASE WHEN v_money THEN
           (SELECT count(*)::integer FROM public.payouts o
            JOIN public.profiles p ON p.user_id = o.beneficiary_id
            WHERE p.country_code = c.code AND o.gateway = 'manual'
              AND o.status IN ('requested', 'submitted'))
           + (SELECT count(*)::integer FROM private.jobs_waiting_for_account_check() w
              JOIN public.profiles p ON p.user_id = w.provider_id
              WHERE p.country_code = c.code)
         END,
         -- NULL is "not this role's queue", which is not the same as an empty one.
         CASE WHEN v_tickets THEN coalesce(w.tickets, 0) END,
         CASE WHEN v_id_checks THEN coalesce(w.id_checks, 0) END,
         CASE WHEN v_withdrawals THEN coalesce(w.withdrawals, 0) END,
         CASE WHEN v_exports THEN coalesce(w.exports, 0) END,
         CASE WHEN v_reports THEN coalesce(private.report_page_waiting(c.code), w.reports, 0) END,
         CASE WHEN v_meet THEN coalesce(w.meet, 0) END
  FROM public.countries c
  LEFT JOIN (
    SELECT q.country_code AS code,
           (count(*) FILTER (WHERE q.queue = 'tickets'))::integer AS tickets,
           (count(*) FILTER (WHERE q.queue = 'id_checks'))::integer AS id_checks,
           (count(*) FILTER (WHERE q.queue = 'withdrawals'))::integer AS withdrawals,
           (count(*) FILTER (WHERE q.queue = 'exports'))::integer AS exports,
           (count(*) FILTER (WHERE q.queue = 'reports'))::integer AS reports,
           (count(*) FILTER (WHERE q.queue IN ('meet_reports', 'meet_content')))::integer AS meet
    FROM private.staff_queue_items() q
    WHERE q.about_user IS DISTINCT FROM v_uid
    GROUP BY q.country_code) w ON w.code = c.code
  WHERE c.status <> 'disabled'
    AND (v_super OR private.admin_scope_allows(c.code))
  ORDER BY c.code;
END $$;
REVOKE ALL ON FUNCTION public.admin_overview() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_overview() TO authenticated;

-- Counts and ages only: no person and no reference leaves the database. An escalated report waits
-- for a super admin and may have to stay open for as long as its evidence is needed, so it is
-- counted and never late. Held content has its own clock (`meet_moderation_sla`) and is not here.
CREATE FUNCTION public.get_queue_alarm()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_hours integer := least(private.alarm_threshold('ops.queue_alarm_hours', 24), 8760);
  v_checks jsonb;
BEGIN
  SELECT jsonb_object_agg(c.queue, jsonb_build_object(
           'status', private.alarm_level(CASE WHEN c.hours > 0 THEN c.late END, 0, 1),
           'waiting', c.waiting,
           'late', c.late,
           'oldest_hours', floor(extract(epoch FROM now() - c.oldest) / 3600)::bigint,
           'after_hours', c.hours))
  INTO v_checks
  FROM (SELECT s.queue, s.hours, count(q.queue) AS waiting,
               count(*) FILTER (WHERE s.hours > 0 AND NOT q.escalated
                                  AND q.waiting_since < now() - make_interval(hours => s.hours)) AS late,
               min(q.waiting_since) FILTER (WHERE NOT q.escalated) AS oldest
        FROM (VALUES ('tickets', v_hours), ('id_checks', v_hours), ('withdrawals', v_hours),
                     ('exports', least(private.alarm_threshold('ops.export_alarm_hours', v_hours), 8760)),
                     ('reports', v_hours), ('meet_reports', v_hours)) s (queue, hours)
        LEFT JOIN private.staff_queue_items() q ON q.queue = s.queue
        GROUP BY s.queue, s.hours) c;

  RETURN jsonb_build_object(
    'status', CASE WHEN EXISTS (SELECT 1 FROM jsonb_each(v_checks) c
                                WHERE c.value ->> 'status' = 'fail') THEN 'fail' ELSE 'ok' END,
    'checked_at', now(), 'checks', v_checks);
END $$;
REVOKE ALL ON FUNCTION public.get_queue_alarm() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_queue_alarm() TO service_role;
