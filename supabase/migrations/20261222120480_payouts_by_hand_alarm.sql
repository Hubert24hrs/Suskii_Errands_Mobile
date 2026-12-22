-- D17 (ADR-0066): a payout paid by hand waits for a person, so a person has to hear of it. The money
-- alarm warns from the first one and fails once the oldest has waited longer than
-- `payouts.by_hand_alarm_hours` (12 unless `remote_config` says otherwise, 0 turns the check off),
-- and the dashboard counts them for the roles that can pay them.

-- Replaced whole. Otherwise the 20261222120430 definition.
CREATE OR REPLACE FUNCTION public.get_money_alarm()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_job_hours     integer := private.stalled_job_hours();
  v_payout_hours  integer := private.stuck_payout_hours();
  v_dispute_hours integer := private.overdue_dispute_hours();
  v_by_hand_hours integer := least(private.alarm_threshold('payouts.by_hand_alarm_hours', 12), 8760);
  v_count         bigint;
  v_oldest        timestamptz;
  v_status        jsonb;
  checks          jsonb;
BEGIN
  SELECT coalesce(sum(g.n), 0), min(g.oldest), coalesce(jsonb_object_agg(g.status, g.n), '{}')
  INTO v_count, v_oldest, v_status
  FROM (SELECT s.status, count(*) AS n, min(s.stalled_since) AS oldest
        FROM private.stalled_paid_jobs(v_job_hours) s
        GROUP BY s.status) g;
  checks := jsonb_build_object('stalled_paid_jobs', jsonb_build_object(
    'status', private.alarm_level(CASE WHEN v_job_hours > 0 THEN v_count END, 0, 1),
    'stalled', v_count,
    'by_status', v_status,
    'oldest_hours', floor(extract(epoch FROM now() - v_oldest) / 3600)::bigint,
    'after_hours', v_job_hours));

  SELECT coalesce(sum(g.n), 0), min(g.oldest), coalesce(jsonb_object_agg(g.status, g.n), '{}')
  INTO v_count, v_oldest, v_status
  FROM (SELECT s.status, count(*) AS n, min(s.stuck_since) AS oldest
        FROM private.stuck_payouts(v_payout_hours) s
        GROUP BY s.status) g;
  checks := checks || jsonb_build_object('stuck_payouts', jsonb_build_object(
    'status', private.alarm_level(CASE WHEN v_payout_hours > 0 THEN v_count END, 0, 1),
    'stuck', v_count,
    'by_status', v_status,
    'oldest_hours', floor(extract(epoch FROM now() - v_oldest) / 3600)::bigint,
    'after_hours', v_payout_hours));

  -- `oldest_hours` counts from the deadline, not from the opening: how late, not how old.
  SELECT coalesce(sum(g.n), 0), min(g.oldest), coalesce(jsonb_object_agg(g.status, g.n), '{}')
  INTO v_count, v_oldest, v_status
  FROM (SELECT s.status, count(*) AS n, min(s.due_at) AS oldest
        FROM private.overdue_disputes(v_dispute_hours) s
        GROUP BY s.status) g;
  checks := checks || jsonb_build_object('overdue_disputes', jsonb_build_object(
    'status', private.alarm_level(CASE WHEN v_dispute_hours > 0 THEN v_count END, 0, 1),
    'overdue', v_count,
    'by_status', v_status,
    'oldest_hours', floor(extract(epoch FROM now() - v_oldest) / 3600)::bigint,
    'after_hours', v_dispute_hours));

  -- From the holds and not from their exceptions, so closing the exception does not quiet it.
  SELECT coalesce(sum(g.n), 0), min(g.oldest), coalesce(jsonb_object_agg(g.reason_key, g.n), '{}')
  INTO v_count, v_oldest, v_status
  FROM (SELECT h.reason_key, count(*) AS n, min(h.held_at) AS oldest
        FROM private.payout_holds h WHERE h.ended_at IS NULL
        GROUP BY h.reason_key) g;
  checks := checks || jsonb_build_object('held_payouts', jsonb_build_object(
    'status', private.alarm_level(v_count, 0, 1),
    'held', v_count,
    'by_reason', v_status,
    'oldest_hours', floor(extract(epoch FROM now() - v_oldest) / 3600)::bigint));

  -- One that may not be paid now is counted, but its wait is not: waiting is right for it. Once
  -- somebody has taken it, how it ended has to be recorded either way.
  WITH open AS (
    SELECT p.status, p.currency, p.amount_minor, p.created_at,
           private.manual_payout_block(p.id) IS NOT NULL AS blocked
    FROM public.payouts p
    WHERE p.gateway = 'manual' AND p.status IN ('requested', 'submitted'))
  SELECT count(*), min(o.created_at) FILTER (WHERE o.status = 'submitted' OR NOT o.blocked),
         jsonb_build_object(
           'waiting', count(*) FILTER (WHERE o.status = 'requested'),
           'taken', count(*) FILTER (WHERE o.status = 'submitted'),
           'blocked', count(*) FILTER (WHERE o.blocked),
           'sum_minor', (SELECT coalesce(jsonb_object_agg(s.currency, s.total), '{}')
                         FROM (SELECT x.currency, sum(x.amount_minor) AS total FROM open x
                               GROUP BY x.currency) s))
  INTO v_count, v_oldest, v_status
  FROM open o;
  checks := checks || jsonb_build_object('payouts_by_hand', v_status || jsonb_build_object(
    'status', CASE WHEN v_by_hand_hours = 0 THEN 'skipped'
                   WHEN v_oldest < now() - make_interval(hours => v_by_hand_hours) THEN 'fail'
                   WHEN v_count > 0 THEN 'warn'
                   ELSE 'ok' END,
    'oldest_hours', floor(extract(epoch FROM now() - v_oldest) / 3600)::bigint,
    'after_hours', v_by_hand_hours));

  RETURN jsonb_build_object(
    'status', CASE WHEN EXISTS (SELECT 1 FROM jsonb_each(checks) c
                                WHERE c.value ->> 'status' = 'fail') THEN 'fail'
                   WHEN EXISTS (SELECT 1 FROM jsonb_each(checks) c
                                WHERE c.value ->> 'status' = 'warn') THEN 'warn'
                   ELSE 'ok' END,
    'checked_at', now(), 'checks', checks);
END $$;

-- One more column, so dropped first.
DROP FUNCTION public.admin_overview();
-- Replaced whole. Otherwise the 20261208120500 definition.
CREATE OR REPLACE FUNCTION public.admin_overview()
RETURNS TABLE (
  country_code char(2), currency char(3), active_users integer, active_jobs integer,
  offers_per_request numeric, gmv_30d_minor bigint, held_minor bigint,
  open_disputes integer, open_sos integer, payouts_by_hand_waiting integer)
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_super boolean;
  v_money boolean;
BEGIN
  PERFORM private.require_user();
  IF NOT private.has_admin_role(ARRAY['super_admin', 'verification_officer', 'support_agent',
       'finance_officer', 'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  v_super := private.has_admin_role(ARRAY['super_admin']::public.admin_role[]);
  v_money := private.has_admin_role(ARRAY['super_admin', 'finance_officer']::public.admin_role[]);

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
         -- What `staff_manual_payouts` lists as open, by the country that decides who sees it.
         CASE WHEN v_money THEN
           (SELECT count(*)::integer FROM public.payouts o
            JOIN public.profiles p ON p.user_id = o.beneficiary_id
            WHERE p.country_code = c.code AND o.gateway = 'manual'
              AND o.status IN ('requested', 'submitted'))
         END
  FROM public.countries c
  WHERE c.status <> 'disabled'
    AND (v_super OR private.admin_scope_allows(c.code))
  ORDER BY c.code;
END $$;
REVOKE ALL ON FUNCTION public.admin_overview() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_overview() TO authenticated;
