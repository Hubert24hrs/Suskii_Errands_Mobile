-- A per-account allowance for the `geocode` Edge Function (20261202130000's companion). Every
-- call spends the project's paid Google Geocoding quota, and an account costs nothing to make, so
-- without a limit one account in a loop drains the budget, or, once the owner caps the key's daily
-- quota, takes the address lookup away from every customer until the next day.
--
-- A fixed hourly window per account. Thirty is a few times what one honest person needs (the
-- address step, then "Use my location" on a request or two) and is remote config, so a change is a
-- row: `geocode.hourly_per_user`. The Google-side cap stays as the backstop for many accounts.
--
-- Only `service_role` may spend it: the function counts on the caller's behalf, after it has
-- checked the session, so a client can neither raise nor reset its own count.

CREATE TABLE private.geocode_usage (
  user_id      uuid NOT NULL,
  window_start timestamptz NOT NULL,
  calls        integer NOT NULL DEFAULT 0 CHECK (calls >= 0),
  PRIMARY KEY (user_id, window_start)
);
CREATE INDEX geocode_usage_age ON private.geocode_usage (window_start);

ALTER TABLE private.geocode_usage ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.geocode_usage FORCE ROW LEVEL SECURITY;
REVOKE ALL ON private.geocode_usage FROM PUBLIC, anon, authenticated, service_role;

-- True when this call is within the allowance (and counts it), false when the account has used
-- the hour's allowance. A refused call is not counted, so it does not push the next hour back.
CREATE FUNCTION public.consume_geocode_quota(p_user_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_limit  integer := greatest(coalesce(
    (private.remote_config_json('geocode.hourly_per_user') #>> '{}')::integer, 30), 0);
  v_window timestamptz := date_trunc('hour', now());
  v_calls  integer;
BEGIN
  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  INSERT INTO private.geocode_usage AS u (user_id, window_start, calls)
  VALUES (p_user_id, v_window, 1)
  ON CONFLICT (user_id, window_start) DO UPDATE SET calls = u.calls + 1
    WHERE u.calls < v_limit
  RETURNING u.calls INTO v_calls;

  -- Earlier hours are never read again; the caller's own are cleared as it goes, which keeps
  -- the table to roughly one row per active account without a sweep.
  DELETE FROM private.geocode_usage u
  WHERE u.user_id = p_user_id AND u.window_start < v_window;

  RETURN v_calls IS NOT NULL AND v_calls <= v_limit;
END $$;

REVOKE ALL ON FUNCTION public.consume_geocode_quota(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.consume_geocode_quota(uuid) TO service_role;
