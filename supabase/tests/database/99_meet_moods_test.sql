-- The owner's two added moods (2026-12-10) are on the list meet_set_mood checks.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(3);
SELECT ok((SELECT value ? 'naughty' FROM public.remote_config WHERE key = 'meet.moods' AND country_code IS NULL),
          'meet.moods lists naughty');
SELECT ok((SELECT value ? 'horny' FROM public.remote_config WHERE key = 'meet.moods' AND country_code IS NULL),
          'meet.moods lists horny');
SELECT ok((SELECT value ? 'romantic' FROM public.remote_config WHERE key = 'meet.moods' AND country_code IS NULL),
          'the earlier moods are kept');
SELECT * FROM finish();
ROLLBACK;
