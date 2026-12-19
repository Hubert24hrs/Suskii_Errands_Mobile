-- Disputes past their deadline (ADR-0058). `stalled_paid_jobs` (ADR-0056) leaves `disputed` jobs
-- out on purpose, because a dispute has an SLA of its own: but nothing watched the SLA. A dispute
-- nobody decides holds the customer's money and the provider's earnings indefinitely, and the only
-- place it showed was the officers' queue, which is read by the people who are not reading it.
--
--   * **What counts as overdue.** A dispute still `open` or `under_review` whose deadline passed
--     more than `ops.overdue_dispute_hours` ago (1; 0 turns it off). The deadline is the later of
--     the SLA (`dispute_sla_hours`, 72) and either side's evidence window: an officer who asked a
--     party for more (`request_dispute_info`) is waiting for an answer, not late.
--   * **The alarm.** `get_money_alarm()` gains `checks.overdue_disputes` beside the stalled jobs
--     and the stuck payouts, in the same shape, so `health?scope=money` fails while any of the
--     three does. Counts only.
--   * **What clears it.** A decision, or the dispute being withdrawn. Nothing here changes a
--     dispute: the officers' queue already lists them, oldest deadline first.

INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('ops.overdue_dispute_hours', NULL, '1', false)
ON CONFLICT DO NOTHING;

-- The overdue disputes, longest overdue first, with the job's country, which is the one officers
-- are scoped by. None when p_hours is 0 or less.
CREATE FUNCTION private.overdue_disputes(p_hours integer)
RETURNS TABLE (dispute_id uuid, status public.dispute_status, country_code char(2),
               due_at timestamptz)
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT d.id, d.status, r.country_code,
         greatest(d.sla_due_at, d.customer_evidence_due_at, d.provider_evidence_due_at)
  FROM public.disputes d
  JOIN public.requests r ON r.id = d.request_id
  WHERE p_hours > 0
    -- `disputes_queue`'s own predicate, so the probe reads that index and never the table.
    AND d.status IN ('open', 'under_review')
    -- Implied by the line below; it lets the index bound the scan by its own column.
    AND d.sla_due_at < now() - make_interval(hours => p_hours)
    AND greatest(d.sla_due_at, d.customer_evidence_due_at, d.provider_evidence_due_at)
        < now() - make_interval(hours => p_hours)
  ORDER BY 4;
$$;

CREATE FUNCTION private.overdue_dispute_hours()
RETURNS integer
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT least(private.alarm_threshold('ops.overdue_dispute_hours', 1), 8760);
$$;

-- ---------------------------------------------------------------------------------------------
-- health?scope=money, replaced whole. The stalled paid jobs and stuck payouts checks are
-- unchanged (latest definition: 20261219130000_stuck_payout_alarm.sql).
-- ---------------------------------------------------------------------------------------------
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

  RETURN jsonb_build_object(
    'status', CASE WHEN 'fail' IN (checks #>> '{stalled_paid_jobs,status}',
                                   checks #>> '{stuck_payouts,status}',
                                   checks #>> '{overdue_disputes,status}')
                   THEN 'fail' ELSE 'ok' END,
    'checked_at', now(), 'checks', checks);
END $$;

REVOKE ALL ON FUNCTION private.overdue_disputes(integer), private.overdue_dispute_hours()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_money_alarm() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_money_alarm() TO service_role;
