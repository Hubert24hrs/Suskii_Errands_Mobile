-- English only (20261203120000, ADR-0032): no country offers Pidgin, no profile holds it, voice is
-- offered in English alone, and a client that still asks for Pidgin gets English rather than an
-- error.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(9);

SELECT is((SELECT count(*)::int FROM public.countries WHERE 'pcm' = ANY (supported_languages)), 0,
  'no country offers Pidgin');
SELECT is((SELECT supported_languages FROM public.countries WHERE code = 'NG'), ARRAY['en'],
  'Nigeria is English only');
SELECT is((SELECT supported_languages FROM public.countries WHERE code = 'RW'), ARRAY['en'],
  'and so is Rwanda');
SELECT is((SELECT count(*)::int FROM public.profiles WHERE language = 'pcm'), 0,
  'no profile is left in Pidgin');
SELECT ok((SELECT NOT (value ? 'pcm') FROM public.remote_config
           WHERE key = 'voice_languages' AND country_code IS NULL),
  'voice is not offered in Pidgin');

-- An older app build signing up in Pidgin lands in English.
INSERT INTO auth.users (id, phone, raw_user_meta_data) VALUES
  ('e9500000-0000-4000-8000-000000000001', '2348000009501', '{"country_code": "ng", "language": "pcm"}'),
  ('e9500000-0000-4000-8000-000000000002', '2348000009502', '{"country_code": "ng", "language": "en"}');
SELECT is((SELECT language FROM public.profiles WHERE user_id = 'e9500000-0000-4000-8000-000000000001'),
  'en', 'a sign-up asking for Pidgin is given English');
SELECT is((SELECT country_code::text FROM public.profiles
           WHERE user_id = 'e9500000-0000-4000-8000-000000000001'),
  'NG', 'and is still in Nigeria');

-- And cannot move a profile to it afterwards.
SELECT throws_ok($$UPDATE public.profiles SET language = 'pcm'
                   WHERE user_id = 'e9500000-0000-4000-8000-000000000002'$$,
  '22023', 'ERR_LANGUAGE_NOT_SUPPORTED', 'a profile cannot be set to Pidgin');
SELECT lives_ok($$UPDATE public.profiles SET language = 'en'
                  WHERE user_id = 'e9500000-0000-4000-8000-000000000002'$$,
  'English still is');

SELECT * FROM finish();
ROLLBACK;
