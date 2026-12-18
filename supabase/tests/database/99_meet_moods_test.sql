-- The owner's added mood "naughty" (2026-12-10) is on the list meet_set_mood checks; "horny"
-- was removed on 2026-12-17 (20261217160000), and four added the same day (20261217170000).
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(4);
SELECT ok((SELECT value ? 'naughty' FROM public.remote_config WHERE key = 'meet.moods' AND country_code IS NULL),
          'meet.moods lists naughty');
SELECT ok(NOT EXISTS (SELECT 1 FROM public.remote_config WHERE key = 'meet.moods' AND value ? 'horny'),
          'horny is no longer a mood anywhere (owner, 2026-12-17)');
SELECT ok((SELECT value ? 'romantic' FROM public.remote_config WHERE key = 'meet.moods' AND country_code IS NULL),
          'the earlier moods are kept');
SELECT ok((SELECT value @> '["date_night", "looking_for_company", "night_out", "flirty"]'::jsonb
           FROM public.remote_config WHERE key = 'meet.moods' AND country_code IS NULL),
          'meet.moods lists the four moods added 2026-12-17');
SELECT * FROM finish();
ROLLBACK;
