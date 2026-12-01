-- private.ai_quota, restated whole from 20261103120200_ai_usage (its only definition).
-- One change: the two reset times are computed on the person's local calendar and then
-- converted, instead of adding the interval to a timestamptz. Under a UTC session the old
-- form added a UTC month to local midnight, so for Lagos on 1 December "resets at" came
-- out as 30 December 23:00 UTC (local 31 December) instead of 31 December 23:00 UTC.
-- Counting was already right; only the dates shown to the app were wrong. 70_ai_usage
-- assertion 34 caught it on the first day of a month following a 30-day month.

CREATE OR REPLACE FUNCTION private.ai_quota(p_user uuid, p_for_update boolean DEFAULT false)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_acct        public.ai_usage_accounts%ROWTYPE;
  v_tz          text := private.user_timezone(p_user);
  v_local       timestamp := now() AT TIME ZONE v_tz;
  v_day_start   timestamptz := date_trunc('day', v_local) AT TIME ZONE v_tz;
  v_month_start timestamptz := date_trunc('month', v_local) AT TIME ZONE v_tz;
  v_tiers       jsonb := private.remote_config_json('ai.quota.tiers');
  v_daily       integer;
  v_monthly     integer;
  v_used_day    integer;
  v_used_month  integer;
BEGIN
  IF p_for_update THEN
    INSERT INTO public.ai_usage_accounts (user_id) VALUES (p_user) ON CONFLICT DO NOTHING;
    SELECT * INTO v_acct FROM public.ai_usage_accounts a WHERE a.user_id = p_user FOR UPDATE;
  ELSE
    SELECT * INTO v_acct FROM public.ai_usage_accounts a WHERE a.user_id = p_user;
  END IF;

  v_daily := coalesce((v_tiers -> coalesce(v_acct.tier, 'free') ->> 'daily')::integer,
                      (v_tiers -> 'free' ->> 'daily')::integer, 10);
  v_monthly := coalesce((v_tiers -> coalesce(v_acct.tier, 'free') ->> 'monthly')::integer,
                        (v_tiers -> 'free' ->> 'monthly')::integer, 150);
  IF v_acct.override_expires_at IS NULL OR v_acct.override_expires_at > now() THEN
    v_daily := coalesce(v_acct.daily_limit_override, v_daily);
    v_monthly := coalesce(v_acct.monthly_limit_override, v_monthly);
  END IF;

  SELECT count(*) FILTER (WHERE u.created_at >= v_day_start), count(*)
  INTO v_used_day, v_used_month
  FROM public.ai_usage u
  WHERE u.user_id = p_user AND u.created_at >= v_month_start
    AND u.funded_by = 'allowance' AND u.status <> 'released';

  RETURN jsonb_build_object(
    'tier', coalesce(v_acct.tier, 'free'),
    'daily_limit', v_daily,
    'monthly_limit', v_monthly,
    'used_today', v_used_day,
    'used_this_month', v_used_month,
    'remaining_today', greatest(least(v_daily - v_used_day, v_monthly - v_used_month), 0),
    'remaining_this_month', greatest(v_monthly - v_used_month, 0),
    'credits', coalesce(v_acct.bonus_credits, 0),
    'suspended_until', CASE WHEN v_acct.suspended_until > now() THEN v_acct.suspended_until END,
    'day_resets_at', (date_trunc('day', v_local) + interval '1 day') AT TIME ZONE v_tz,
    'month_resets_at', (date_trunc('month', v_local) + interval '1 month') AT TIME ZONE v_tz);
END $$;
