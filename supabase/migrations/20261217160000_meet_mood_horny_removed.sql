-- The owner removed the "horny" Meet mood (2026-12-17), added on 2026-12-10
-- (20261210160000). It is a likely problem under Google Play's sexual-content policy for a
-- non-adult app listing. meet_set_mood accepts only what meet.moods lists, so dropping it from
-- the list stops anyone setting it; members who already have it set lose it, since a mood the
-- app no longer has a label for would show as a bare key. Country overrides are cleaned too.
UPDATE public.remote_config
SET value = value - 'horny'
WHERE key = 'meet.moods' AND jsonb_typeof(value) = 'array' AND value ? 'horny';

UPDATE public.meet_member_prefs
SET mood = NULL, mood_set_at = NULL
WHERE mood = 'horny';
