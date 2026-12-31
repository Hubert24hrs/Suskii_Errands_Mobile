-- One alert address, one registration (20261230130500): the last one that named it. Every other address
-- stays where it is.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(24);

CREATE FUNCTION pg_temp.who(p_n integer) RETURNS uuid LANGUAGE sql IMMUTABLE AS $fn$
  SELECT ('e1980000-0000-4000-8000-00000000000' || p_n)::uuid;
$fn$;
INSERT INTO auth.users (id, phone)
SELECT pg_temp.who(n), '234800019800' || n FROM generate_series(1, 4) n;

-- The app on one phone, as person p_n registers it after signing in.
CREATE FUNCTION pg_temp.register(p_n integer, p_phone text, p_address text,
                                 p_platform public.device_platform DEFAULT 'android',
                                 p_calls text DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v uuid;
BEGIN
  PERFORM set_config('request.jwt.claims',
    jsonb_build_object('sub', pg_temp.who(p_n), 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SET LOCAL ROLE authenticated;
  v := public.register_device(p_platform, 'install:198-' || p_phone || '-0000000000', '1.6.1',
                              p_address, p_calls);
  RESET ROLE;
  RETURN v;
END $fn$;
-- Where somebody's alerts go, as the sender asks for it.
CREATE FUNCTION pg_temp.alerts(p_n integer) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT coalesce(string_agg(coalesce(d.push_token, '-') || coalesce(' calls ' || d.voip_token, ''), ', '
                             ORDER BY d.push_token), 'nowhere')
  FROM public.dispatch_push_targets_for_kind(pg_temp.who(p_n), 'job_status') d;
$fn$;
CREATE TEMP TABLE t198 (name text PRIMARY KEY, id uuid);

-- ---------------------------------------------------------------------------
-- Two people, one phone. The first has another phone as well.
-- ---------------------------------------------------------------------------
INSERT INTO t198 VALUES ('first here', pg_temp.register(1, 'shared', 'address-shared')),
                        ('first there', pg_temp.register(1, 'other', 'address-other'));
SELECT is(pg_temp.alerts(1), 'address-other, address-shared', 'one person, two phones, two addresses');
INSERT INTO t198 VALUES ('second here', pg_temp.register(2, 'shared', 'address-shared'));
SELECT isnt((SELECT id FROM t198 WHERE name = 'second here'), (SELECT id FROM t198 WHERE name = 'first here'),
  'somebody else signs in on the shared phone: a registration of their own');
SELECT is(pg_temp.alerts(2), 'address-shared', 'their alerts come to it');
SELECT is(pg_temp.alerts(1), 'address-other', 'the first person''s do not any more, and their other phone keeps its own');
SELECT is((SELECT count(*)::int FROM public.user_devices WHERE user_id = pg_temp.who(1)), 2,
  'the first person''s registration stays, only without the address');

SELECT is(pg_temp.register(1, 'shared', 'address-shared'), (SELECT id FROM t198 WHERE name = 'first here'),
  'the first person signs in there again, on the registration they had');
SELECT is(pg_temp.alerts(1) || ' / ' || pg_temp.alerts(2), 'address-other, address-shared / nowhere',
  'and the address is theirs again');

-- ---------------------------------------------------------------------------
-- What changes nobody.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.register(2, 'shared', NULL), (SELECT id FROM t198 WHERE name = 'second here'),
  'the second person''s app starts without an address, for example before alerts are allowed');
SELECT is(pg_temp.alerts(1) || ' / ' || pg_temp.alerts(2), 'address-other, address-shared / nowhere',
  'nobody loses theirs over it');
SELECT is(pg_temp.register(3, 'third', 'address-third') IS NOT NULL, true, 'a third person, a third phone');
SELECT is(pg_temp.alerts(1) || ' / ' || pg_temp.alerts(3),
  'address-other, address-shared / address-third', 'two phones never meet');
SELECT is(pg_temp.register(1, 'shared', 'address-shared'), (SELECT id FROM t198 WHERE name = 'first here'),
  'the app registers at every start');
SELECT is(pg_temp.alerts(1), 'address-other, address-shared', 'and keeps its address');

-- ---------------------------------------------------------------------------
-- The last registration that names an address has it, from whichever phone.
-- ---------------------------------------------------------------------------
SELECT pg_temp.register(4, 'fourth', 'address-third') AS fourth;
SELECT is(pg_temp.alerts(3) || ' / ' || pg_temp.alerts(4), 'nowhere / address-third',
  'an address stands on one registration, between two phones as well');
SELECT pg_temp.register(3, 'third', 'address-third') AS third_starts;
SELECT is(pg_temp.alerts(3) || ' / ' || pg_temp.alerts(4), 'address-third / nowhere',
  'and is back when the app it belongs to starts again');
SELECT pg_temp.register(4, 'fourth', 'ADDRESS-THIRD') AS capitals;
SELECT is(pg_temp.alerts(3) || ' / ' || pg_temp.alerts(4), 'address-third / ADDRESS-THIRD',
  'capital letters make it another address');

-- ---------------------------------------------------------------------------
-- A new address for the same installation, and a new installation on the same phone.
-- ---------------------------------------------------------------------------
SELECT pg_temp.register(1, 'shared', 'address-renewed') AS renewed;
SELECT is(pg_temp.alerts(1), 'address-other, address-renewed', 'a renewed address takes the old one''s place');
SELECT pg_temp.register(1, 'installed again', 'address-renewed') AS installed_again;
SELECT is(pg_temp.alerts(1), 'address-other, address-renewed',
  'the same person under a second registration: one alert, not two');

-- ---------------------------------------------------------------------------
-- An iPhone has a second address, for calls. It follows the same rule by itself.
-- ---------------------------------------------------------------------------
SELECT pg_temp.register(3, 'iphone', 'address-iphone', 'ios', 'calls-iphone') AS iphone;
SELECT is(pg_temp.alerts(3), 'address-iphone calls calls-iphone, address-third', 'both addresses of an iPhone');
SELECT pg_temp.register(2, 'iphone', NULL, 'ios', 'calls-iphone') AS iphone_second;
SELECT is(pg_temp.alerts(3) || ' / ' || pg_temp.alerts(2), 'address-iphone, address-third / - calls calls-iphone',
  'the one for calls moves alone when it is the only one given');

-- ---------------------------------------------------------------------------
-- The longest address allowed, and who may register.
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE long198 AS
SELECT left(string_agg(encode(sha256(convert_to('198-' || n, 'UTF8')), 'base64'), '' ORDER BY n), 4096) AS address
FROM generate_series(1, 100) n;
SELECT pg_temp.register(3, 'third', (SELECT address FROM long198)) AS longest;
SELECT is((SELECT count(*)::int FROM public.user_devices d
           WHERE d.push_token = (SELECT address FROM long198) AND length(d.push_token) = 4096), 1,
  'an address of 4,096 characters is kept and found');
SELECT throws_ok($$SELECT pg_temp.register(3, 'third', repeat('a', 4097))$$, '22023', 'ERR_INVALID_ARGUMENT',
  'a longer one is refused, as before');
SELECT ok(NOT has_function_privilege('anon',
            'public.register_device(public.device_platform, text, text, text, text)', 'EXECUTE')
          AND NOT has_column_privilege('authenticated', 'public.user_devices', 'push_token', 'SELECT')
          AND NOT has_any_column_privilege('authenticated', 'public.user_devices', 'UPDATE'),
  'registering needs a sign-in, and nobody reads or moves an address by hand');
SELECT is((SELECT count(*)::int FROM (SELECT push_token FROM public.user_devices
                                      WHERE push_token IS NOT NULL
                                      GROUP BY push_token HAVING count(*) > 1) x), 0,
  'after all of it, no address stands on two registrations');

SELECT * FROM finish();
ROLLBACK;
