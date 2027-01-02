-- An errand that is replaced stays once somebody has answered to it (20261231211000). The app and the
-- website look first. What is refused here is an errand that was answered after that look.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(27);

CREATE FUNCTION pg_temp.who(p_n integer) RETURNS uuid LANGUAGE sql IMMUTABLE AS $fn$
  SELECT ('e2000000-0000-4000-8000-00000000000' || p_n)::uuid;
$fn$;
CREATE FUNCTION pg_temp.key() RETURNS text LANGUAGE sql VOLATILE AS $fn$
  SELECT 'key-200-' || gen_random_uuid();
$fn$;

-- 1 the customer, 2 a provider, 3 another customer.
INSERT INTO auth.users (id, phone)
SELECT pg_temp.who(n), '234800020000' || n FROM generate_series(1, 3) n;
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id::text LIKE 'e2000000-%';
UPDATE public.profiles SET provider_verification = 'verified' WHERE user_id = pg_temp.who(2);
INSERT INTO public.provider_profiles (user_id) VALUES (pg_temp.who(2));
-- More errands from one customer than an hour normally allows.
INSERT INTO public.remote_config (key, value, client_visible) VALUES
  ('limits.requests_per_hour', '100', false), ('limits.requests_per_day', '100', false);

-- What a signed-in person gets from a call: its answer, or the error.
CREATE FUNCTION pg_temp.ask(p_n integer, p_sql text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v text;
BEGIN
  PERFORM set_config('request.jwt.claims', jsonb_build_object(
    'sub', pg_temp.who(p_n), 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SET LOCAL ROLE authenticated;
  EXECUTE p_sql INTO v;
  RESET ROLE;
  RETURN v;
EXCEPTION WHEN OTHERS THEN
  RETURN SQLERRM;
END $fn$;
CREATE FUNCTION pg_temp.cancel(p_n integer, p_errand uuid, p_reason text, p_key text DEFAULT pg_temp.key())
RETURNS text LANGUAGE sql VOLATILE AS $fn$
  SELECT pg_temp.ask(p_n, format('SELECT public.cancel_request(%L, %L, %L)', p_errand, p_key, p_reason));
$fn$;

-- An errand of the customer that has come this far, by the calls the apps make.
CREATE FUNCTION pg_temp.errand(p_status public.job_status) RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_errand uuid;
  v_offer  uuid;
BEGIN
  v_errand := pg_temp.ask(1, format(
    'SELECT public.create_request(%L, ''errands_delivery'', ''Two candles'', ''Yaba market'')',
    pg_temp.key()));
  IF p_status <> 'draft' THEN
    PERFORM pg_temp.ask(1, format('SELECT public.publish_request(%L, %L)', v_errand, pg_temp.key()));
  END IF;
  IF p_status IN ('offers_received', 'negotiating', 'agreed') THEN
    v_offer := pg_temp.ask(2, format('SELECT public.create_offer(%L, %L, 650000)',
                                     pg_temp.key(), v_errand));
  END IF;
  IF p_status = 'negotiating' THEN
    PERFORM pg_temp.ask(1, format('SELECT public.counter_offer(%L, %L, 600000)', pg_temp.key(), v_offer));
  ELSIF p_status = 'agreed' THEN
    PERFORM pg_temp.ask(1, format('SELECT public.accept_offer(%L, %L)', pg_temp.key(), v_offer));
  END IF;
  RETURN v_errand;
END $fn$;

-- All there is about an errand, with what was told about it.
CREATE FUNCTION pg_temp.all_of(p_errand uuid) RETURNS jsonb LANGUAGE sql STABLE AS $fn$
  SELECT jsonb_build_object(
    'errand', (SELECT to_jsonb(r) FROM public.requests r WHERE r.id = p_errand),
    'offers', (SELECT jsonb_agg(to_jsonb(o) ORDER BY o.id) FROM public.offers o
               WHERE o.request_id = p_errand),
    'threads', (SELECT jsonb_agg(to_jsonb(t) ORDER BY t.id) FROM public.offer_threads t
                WHERE t.request_id = p_errand),
    'history', (SELECT count(*) FROM public.job_events e WHERE e.request_id = p_errand),
    'events', (SELECT count(*) FROM private.outbox b
               WHERE b.aggregate = 'request' AND b.aggregate_id = p_errand::text));
$fn$;

CREATE TEMP TABLE t200 (name text PRIMARY KEY, id uuid, everything jsonb);
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT id FROM t200 WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.status_of(p_name text) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT r.status::text FROM public.requests r WHERE r.id = pg_temp.id(p_name);
$fn$;

INSERT INTO t200
SELECT s, pg_temp.errand(s::public.job_status)
FROM unnest(ARRAY['draft', 'published', 'offers_received', 'negotiating', 'agreed']) s;
UPDATE t200 SET everything = pg_temp.all_of(id);
SELECT is(pg_temp.status_of(name), name, 'there is one that is ' || name) FROM t200 ORDER BY name;

-- ---------------------------------------------------------------------------
-- Nobody has answered: it goes, and the corrected one takes its place.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.cancel(1, id, 'replaced'), 'cancelled', name || ', and replaced: it is cancelled')
FROM t200 WHERE name IN ('draft', 'published') ORDER BY name;
SELECT is((SELECT r.status || ', ' || r.cancellation_reason_code FROM public.requests r WHERE r.id = t.id),
          'cancelled, replaced', name || ', and replaced: it says why')
FROM t200 t WHERE name IN ('draft', 'published') ORDER BY name;

-- ---------------------------------------------------------------------------
-- Somebody has answered: it stays, whatever the page saw a moment before.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.cancel(1, id, 'replaced'), 'ERR_JOB_NOT_CANCELLABLE', name || ', and replaced: refused')
FROM t200 WHERE name IN ('offers_received', 'negotiating', 'agreed') ORDER BY name;
SELECT is(pg_temp.all_of(id), everything, name || ', and replaced: nothing about it has changed')
FROM t200 WHERE name IN ('offers_received', 'negotiating', 'agreed') ORDER BY name;

-- The customer's own decision is another matter, with a reason and without one.
SELECT is(pg_temp.cancel(1, id, 'changed_mind'), 'cancelled', name || ', and given up: it is cancelled')
FROM t200 WHERE name IN ('offers_received', 'agreed') ORDER BY name;
SELECT is(pg_temp.cancel(1, pg_temp.id('negotiating'), NULL), 'cancelled',
          'negotiating, and given up without a reason: it is cancelled');

-- ---------------------------------------------------------------------------
-- Once every offer has run out the errand is only posted again, and may be replaced. The call that was
-- refused has used up no key.
-- ---------------------------------------------------------------------------
INSERT INTO t200 VALUES ('offer runs out', pg_temp.errand('offers_received'));
SELECT is(pg_temp.cancel(1, pg_temp.id('offer runs out'), 'replaced', 'key-200-the-same-again'),
          'ERR_JOB_NOT_CANCELLABLE', 'an offer is there: refused');
UPDATE public.offers SET expires_at = now() - interval '1 minute'
WHERE request_id = pg_temp.id('offer runs out');
SELECT private.expire_offers() AS run_out;
SELECT is(pg_temp.status_of('offer runs out'), 'published', 'the offer runs out: it is only posted again');
SELECT is(pg_temp.cancel(1, pg_temp.id('offer runs out'), 'replaced', 'key-200-the-same-again'),
          'cancelled', 'and the same call goes through');
SELECT is(pg_temp.cancel(1, pg_temp.id('offer runs out'), 'replaced', 'key-200-the-same-again'),
          'cancelled', 'sent once more, it has the same answer');
SELECT is((SELECT count(*)::integer FROM private.outbox b
           WHERE b.aggregate_id = pg_temp.id('offer runs out')::text AND b.event_type = 'request.cancelled'),
          1, 'and that is told once');

-- ---------------------------------------------------------------------------
-- What is as before.
-- ---------------------------------------------------------------------------
INSERT INTO t200 VALUES ('being paid', pg_temp.errand('agreed'));
UPDATE public.requests SET status = 'payment_pending' WHERE id = pg_temp.id('being paid');
SELECT is(pg_temp.cancel(1, pg_temp.id('being paid'), reason), 'ERR_JOB_NOT_CANCELLABLE',
          'while it is being paid for: refused (' || reason || ')')
FROM unnest(ARRAY['replaced', 'changed_mind']) reason;
INSERT INTO t200 VALUES ('of the first customer', pg_temp.errand('published'));
SELECT is(pg_temp.cancel(3, pg_temp.id('of the first customer'), 'replaced'), 'ERR_REQUEST_NOT_FOUND',
          'somebody else''s errand is not there for them');
SELECT ok(has_function_privilege('authenticated', 'public.cancel_request(uuid, text, text)', 'EXECUTE')
          AND NOT has_function_privilege('anon', 'public.cancel_request(uuid, text, text)', 'EXECUTE'),
          'whoever is signed in may call it, and nobody else');

SELECT * FROM finish();
ROLLBACK;
