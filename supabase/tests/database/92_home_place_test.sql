-- The home place (20261202130000): one per account, set only through `set_home_place`, read back as
-- coordinates through `my_home_place`, and nobody else's business.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(13);

INSERT INTO auth.users (id, email) VALUES
  ('f9111111-1111-4111-8111-111111111111', 'home-a@example.test'),
  ('f9222222-2222-4222-8222-222222222222', 'home-b@example.test');
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id IN ('f9111111-1111-4111-8111-111111111111', 'f9222222-2222-4222-8222-222222222222');

CREATE TEMP TABLE ids (name text PRIMARY KEY, id uuid);
GRANT ALL ON ids TO authenticated;

CREATE FUNCTION pg_temp.act(p_user text) RETURNS void
LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;

SELECT pg_temp.act('f9111111-1111-4111-8111-111111111111');
SET LOCAL ROLE authenticated;

SELECT is((SELECT count(*)::int FROM public.my_home_place()), 0, 'no home place to begin with');

INSERT INTO ids VALUES ('home', public.set_home_place('key-home-place-0000000001',
  '  12 Admiralty Way, Lekki  ', 6.4459, 3.4750));
SELECT is(public.set_home_place('key-home-place-0000000001', '  12 Admiralty Way, Lekki  ',
            6.4459, 3.4750),
  (SELECT id FROM ids WHERE name = 'home'), 'a replayed key returns the same place');
SELECT throws_ok($$SELECT public.set_home_place('key-home-place-0000000001', 'Somewhere else',
                   6.5, 3.3)$$,
  NULL, NULL, 'the same key with a different address is refused');

SELECT is((SELECT label || '|' || round(lat::numeric, 4) || '|' || round(lng::numeric, 4)
           FROM public.my_home_place()),
  '12 Admiralty Way, Lekki|6.4459|3.4750', 'read back trimmed, as latitude and longitude');
SELECT is((SELECT is_home FROM public.saved_places WHERE id = (SELECT id FROM ids WHERE name = 'home')),
  true, 'it is a saved place marked as home');

-- Moving home keeps the row: its id, and with it any access note set on it.
SELECT is(public.set_home_place('key-home-place-0000000002', '3 Bourdillon Road, Ikoyi', 6.4500, 3.4300),
  (SELECT id FROM ids WHERE name = 'home'), 'setting it again moves the same place');
SELECT is((SELECT count(*)::int FROM public.saved_places WHERE is_home), 1, 'still one home');
SELECT is((SELECT label FROM public.my_home_place()), '3 Bourdillon Road, Ikoyi', 'with the new address');

-- An ordinary saved place is not home, and the client cannot make it one.
INSERT INTO ids VALUES ('office', public.add_saved_place('key-home-place-0000000003',
  'Office, Victoria Island', 6.4300, 3.4200));
SELECT throws_ok($$UPDATE public.saved_places SET is_home = true
                   WHERE id = (SELECT id FROM ids WHERE name = 'office')$$,
  '42501', NULL, 'is_home has no client update grant');

SELECT throws_ok($$SELECT public.set_home_place('key-home-place-0000000004', 'x', 6.4, 3.4)$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a one-letter address is refused');
SELECT throws_ok($$SELECT public.set_home_place('key-home-place-0000000005', 'Somewhere', 91, 3.4)$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a latitude off the planet is refused');

-- Somebody else sees none of it.
SELECT pg_temp.act('f9222222-2222-4222-8222-222222222222');
SELECT is((SELECT count(*)::int FROM public.my_home_place()), 0, 'another account has no home place');
RESET ROLE;

SELECT is(has_function_privilege('anon', 'public.my_home_place()', 'EXECUTE'), false,
  'anon cannot call my_home_place');

SELECT * FROM finish();
ROLLBACK;
