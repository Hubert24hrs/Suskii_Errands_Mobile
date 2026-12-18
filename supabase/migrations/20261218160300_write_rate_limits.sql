-- Security pass 2026-12-18 (owner's instruction): per-person limits on the errands writes, uploads,
-- integrity nonces and calls, and one platform-wide ceiling on paid geocoding (RL.5-RL.8, RL.10).
--
-- Every limit is a fixed window counted per person, read from global remote_config so operations
-- can move it without a release; the defaults below apply while no row exists. A refused write
-- raises ERR_RATE_LIMITED, which rolls its own count back, so only accepted writes are counted.
-- Writes the system makes for somebody (a scheduled publish, a call's system message, a fixture
-- written as the database owner) are not counted: the limits apply to what a person does.
--
--   limits.requests_per_hour          10   requests created (drafts included)
--   limits.requests_per_day           30
--   limits.offers_per_hour            60   offers and counter-offers
--   limits.chat_messages_per_minute   20   errand chat messages
--   limits.tickets_per_day             5   support tickets opened
--   limits.reports_per_day            20   reports filed
--   limits.calls_per_day              20   calls started
--   limits.integrity_nonces_per_day   20   device-integrity nonces (never for an SOS)
--   limits.uploads_per_day.<bucket>        avatars 20, kyc-docs 30, request-media 100
--   geocode.daily_platform          2000   geocode calls for the whole platform per UTC day

CREATE TABLE private.rate_limit_counters (
  subject      uuid        NOT NULL,
  action       text        NOT NULL CHECK (action ~ '^[a-z_.]{1,60}$'),
  window_secs  integer     NOT NULL CHECK (window_secs > 0),
  window_start timestamptz NOT NULL,
  hits         integer     NOT NULL CHECK (hits >= 0),
  PRIMARY KEY (subject, action, window_secs, window_start)
);
CREATE INDEX rate_limit_counters_age ON private.rate_limit_counters (window_start);
ALTER TABLE private.rate_limit_counters ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.rate_limit_counters FORCE ROW LEVEL SECURITY;
REVOKE ALL ON private.rate_limit_counters FROM PUBLIC, anon, authenticated, service_role;

-- Counts one more `p_action` for `p_subject` in the current window and refuses it past `p_limit`.
-- A NULL or negative limit means the action is not limited.
CREATE FUNCTION private.consume_rate_limit(
  p_subject uuid, p_action text, p_limit integer, p_window interval)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_secs integer := extract(epoch FROM p_window)::integer;
  v_hits integer;
BEGIN
  IF p_subject IS NULL OR p_limit IS NULL OR p_limit < 0 OR v_secs IS NULL OR v_secs <= 0 THEN
    RETURN;
  END IF;
  INSERT INTO private.rate_limit_counters AS c (subject, action, window_secs, window_start, hits)
  VALUES (p_subject, p_action, v_secs,
          date_bin(p_window, now(), timestamptz '2000-01-01 00:00:00+00'), 1)
  ON CONFLICT (subject, action, window_secs, window_start) DO UPDATE SET hits = c.hits + 1
  RETURNING c.hits INTO v_hits;
  IF v_hits > p_limit THEN
    RAISE EXCEPTION 'ERR_RATE_LIMITED' USING ERRCODE = 'P0001';
  END IF;
END $$;

-- BEFORE INSERT trigger. Arguments: the action name, the column naming the person (or '' for
-- whoever is signed in), then one or more (config key, default limit, window) triples.
CREATE FUNCTION private.rate_limit_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  i     integer := 2;
BEGIN
  IF v_uid IS NULL THEN
    RETURN NEW;
  END IF;
  IF TG_ARGV[1] <> '' AND (to_jsonb(NEW) ->> TG_ARGV[1]) IS DISTINCT FROM v_uid::text THEN
    RETURN NEW;
  END IF;
  WHILE i + 2 < TG_NARGS LOOP
    PERFORM private.consume_rate_limit(v_uid, TG_ARGV[0],
      coalesce(private.remote_config_int(TG_ARGV[i]), TG_ARGV[i + 1]::integer),
      TG_ARGV[i + 2]::interval);
    i := i + 3;
  END LOOP;
  RETURN NEW;
END $$;

REVOKE ALL ON FUNCTION private.consume_rate_limit(uuid, text, integer, interval),
                       private.rate_limit_insert()
  FROM PUBLIC, anon, authenticated;

CREATE TRIGGER requests_rate_limit BEFORE INSERT ON public.requests
  FOR EACH ROW EXECUTE FUNCTION private.rate_limit_insert(
    'requests', 'customer_id',
    'limits.requests_per_hour', '10', '1 hour',
    'limits.requests_per_day', '30', '1 day');

CREATE TRIGGER offers_rate_limit BEFORE INSERT ON public.offers
  FOR EACH ROW EXECUTE FUNCTION private.rate_limit_insert(
    'offers', '',
    'limits.offers_per_hour', '60', '1 hour');

CREATE TRIGGER messages_rate_limit BEFORE INSERT ON public.messages
  FOR EACH ROW EXECUTE FUNCTION private.rate_limit_insert(
    'chat_messages', 'sender_id',
    'limits.chat_messages_per_minute', '20', '1 minute');

CREATE TRIGGER support_tickets_rate_limit BEFORE INSERT ON public.support_tickets
  FOR EACH ROW EXECUTE FUNCTION private.rate_limit_insert(
    'support_tickets', 'user_id',
    'limits.tickets_per_day', '5', '1 day');

CREATE TRIGGER reports_rate_limit BEFORE INSERT ON public.reports
  FOR EACH ROW EXECUTE FUNCTION private.rate_limit_insert(
    'reports', 'reporter_id',
    'limits.reports_per_day', '20', '1 day');

CREATE TRIGGER calls_rate_limit BEFORE INSERT ON public.calls
  FOR EACH ROW EXECUTE FUNCTION private.rate_limit_insert(
    'calls', 'caller_id',
    'limits.calls_per_day', '20', '1 day');

-- An SOS never waits on a limit.
CREATE TRIGGER integrity_nonces_rate_limit BEFORE INSERT ON private.integrity_nonces
  FOR EACH ROW WHEN (NEW.purpose <> 'sos') EXECUTE FUNCTION private.rate_limit_insert(
    'integrity_nonces', 'user_id',
    'limits.integrity_nonces_per_day', '20', '1 day');

-- Uploads: a daily count in the INSERT policy, as Meet's buckets have. Objects live under the
-- uploader's own folder, so the folder is the count; an upload that replaces an object is an
-- UPDATE and is not counted.
CREATE FUNCTION private.upload_quota_ok(p_bucket text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT auth.uid() IS NOT NULL AND (
    SELECT count(*) FROM storage.objects o
    WHERE o.bucket_id = p_bucket
      AND o.name LIKE auth.uid()::text || '/%'
      AND o.created_at > now() - interval '1 day')
    < coalesce(private.remote_config_int('limits.uploads_per_day.' || p_bucket),
               CASE p_bucket WHEN 'avatars' THEN 20 WHEN 'kyc-docs' THEN 30
                             WHEN 'request-media' THEN 100 ELSE 0 END);
$$;
REVOKE ALL ON FUNCTION private.upload_quota_ok(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.upload_quota_ok(text) TO authenticated;

ALTER POLICY avatars_own_folder_insert ON storage.objects
  WITH CHECK (bucket_id = 'avatars' AND (string_to_array(name, '/'))[1] = (SELECT auth.uid())::text
              AND (SELECT private.upload_quota_ok('avatars')));
ALTER POLICY kyc_docs_own_folder_insert ON storage.objects
  WITH CHECK (bucket_id = 'kyc-docs' AND (string_to_array(name, '/'))[1] = (SELECT auth.uid())::text
              AND (SELECT private.upload_quota_ok('kyc-docs')));
ALTER POLICY request_media_own_folder_insert ON storage.objects
  WITH CHECK (bucket_id = 'request-media'
              AND (string_to_array(name, '/'))[1] = (SELECT auth.uid())::text
              AND (SELECT private.upload_quota_ok('request-media')));

-- Geocoding: the per-person hourly allowance is unchanged; a platform-wide daily ceiling is added
-- so that many accounts together cannot spend the paid Google quota (RL.7).
CREATE OR REPLACE FUNCTION public.consume_geocode_quota(p_user_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_limit  integer := greatest(coalesce(
    (private.remote_config_json('geocode.hourly_per_user') #>> '{}')::integer, 30), 0);
  v_daily  integer := greatest(coalesce(
    (private.remote_config_json('geocode.daily_platform') #>> '{}')::integer, 2000), 0);
  v_window timestamptz := date_trunc('hour', now());
  v_calls  integer;
  v_total  integer;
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

  IF v_calls IS NULL OR v_calls > v_limit THEN
    RETURN false;
  END IF;

  -- The platform's count, under the nil uuid. Returning rather than raising keeps both counts.
  INSERT INTO private.rate_limit_counters AS c (subject, action, window_secs, window_start, hits)
  VALUES ('00000000-0000-0000-0000-000000000000', 'geocode.platform', 86400,
          date_trunc('day', now(), 'UTC'), 1)
  ON CONFLICT (subject, action, window_secs, window_start) DO UPDATE SET hits = c.hits + 1
    WHERE c.hits < v_daily
  RETURNING c.hits INTO v_total;

  RETURN v_total IS NOT NULL AND v_total <= v_daily;
END $$;

REVOKE ALL ON FUNCTION public.consume_geocode_quota(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.consume_geocode_quota(uuid) TO service_role;

-- Counters are read only inside their window; a day after the longest one they are gone.
CREATE FUNCTION private.prune_rate_limit_counters()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_count integer;
BEGIN
  DELETE FROM private.rate_limit_counters c
  WHERE c.window_start + make_interval(secs => c.window_secs) < now() - interval '1 day';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END $$;
REVOKE ALL ON FUNCTION private.prune_rate_limit_counters() FROM PUBLIC, anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('rate-limit-prune', '37 3 * * *',
      $cron$SELECT private.prune_rate_limit_counters()$cron$);
  END IF;
END $$;
