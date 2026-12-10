-- Two more Meet moods, on the owner's instruction (2026-12-10): "naughty" and "horny".
-- meet_set_mood accepts only what meet.moods lists, so the list grows here; any country
-- override of the key is left as it is.
UPDATE public.remote_config
SET value = value || '["naughty", "horny"]'::jsonb
WHERE key = 'meet.moods' AND country_code IS NULL
  AND NOT (value ? 'naughty' OR value ? 'horny');
