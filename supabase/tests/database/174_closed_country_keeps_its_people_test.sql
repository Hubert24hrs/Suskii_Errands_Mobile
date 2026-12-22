-- 20261222150500: closing a country stops what is new there and strands nobody who has an account in it.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(12);

UPDATE public.countries SET status = 'beta' WHERE code IN ('NG', 'RW');
INSERT INTO auth.users (id, phone) VALUES
  ('e7411111-1111-4111-8111-174174174174', '2348000017401'),   -- lives in Rwanda
  ('e7422222-2222-4222-8222-174174174174', '2348000017402'),   -- lives in Nigeria
  ('e7433333-3333-4333-8333-174174174174', '2348000017403');   -- has given no country
UPDATE public.profiles SET country_code = CASE user_id
    WHEN 'e7411111-1111-4111-8111-174174174174' THEN 'RW'
    WHEN 'e7422222-2222-4222-8222-174174174174' THEN 'NG' END
WHERE user_id::text LIKE 'e74%-174174174174';

CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.pack(p_asked char(2)) RETURNS text LANGUAGE sql AS $fn$
  SELECT concat_ws(' ', b #>> '{country_pack,code}', b #>> '{country_pack,status}',
                   b #>> '{country_pack,currency,code}')
  FROM public.get_bootstrap(p_asked, 'android') b;
$fn$;
GRANT EXECUTE ON FUNCTION pg_temp.pack(char) TO anon, authenticated;

-- An errand is written while the country is open, and the country closes before it goes out.
SELECT pg_temp.act('e7411111-1111-4111-8111-174174174174');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.pack('RW'), 'RW beta RWF', 'while Rwanda is open, an account there starts in it');
CREATE TEMP TABLE errand AS
SELECT public.create_request('key-174-create-00000001', 'personal_assistance',
                             'Queue at the bank for me', 'Kigali') AS id;
RESET ROLE;
UPDATE public.countries SET status = 'disabled' WHERE code = 'RW';

SET LOCAL ROLE authenticated;
SELECT is(pg_temp.pack('RW'), 'RW disabled RWF', 'closed, it still starts there, and is told that it is closed');
SELECT is(pg_temp.pack('NG'), 'RW disabled RWF', 'also when the phone is somewhere else');
SELECT is(public.get_bootstrap('RW', 'android') #>> '{country_pack,client,emergency_numbers,0,number}', '112',
  'with the emergency numbers the SOS page shows');
SELECT is((SELECT count(*)::int FROM jsonb_array_elements(public.get_bootstrap('RW', 'android') -> 'countries') c
           WHERE c ->> 'code' = 'RW'), 0, 'and it is not among the countries that are open');
SELECT throws_ok(
  $$SELECT public.publish_request((SELECT id FROM errand), 'key-174-publish-0000001')$$,
  'P0001', 'ERR_COUNTRY_NOT_SUPPORTED', 'an errand cannot go out there');
RESET ROLE;

SELECT pg_temp.act('e7422222-2222-4222-8222-174174174174');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.pack('RW'), 'NG beta NGN', 'an account of another country keeps its own');
SELECT throws_ok(
  $$SELECT public.change_my_country('key-174-country-0000001', 'RW')$$,
  'P0001', 'ERR_COUNTRY_NOT_SUPPORTED', 'and cannot move into a closed one');
RESET ROLE;

SELECT pg_temp.act('e7433333-3333-4333-8333-174174174174');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.pack('RW'), '', 'an account without a country gets nothing for a closed one');
SELECT is(pg_temp.pack('NG'), 'NG beta NGN', 'and the open one it asks for');
RESET ROLE;

SELECT set_config('request.jwt.claims', '', true);
SET LOCAL ROLE anon;
SELECT is(pg_temp.pack('RW'), '', 'a visitor gets nothing for a closed one either');
SELECT is(pg_temp.pack('NG'), 'NG beta NGN', 'and the open one they ask for');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
