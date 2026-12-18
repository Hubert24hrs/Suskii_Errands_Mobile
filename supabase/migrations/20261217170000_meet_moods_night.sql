-- Four more Meet moods, on the owner's instruction (2026-12-17), in place of "horny"
-- (removed in 20261217160000): date_night, looking_for_company, night_out and flirty.
-- meet_set_mood accepts only what meet.moods lists, so the default list grows here; a country
-- override of the key is left as it is, as 20261210160000 did.
UPDATE public.remote_config rc
SET value = rc.value || (SELECT coalesce(jsonb_agg(m.mood), '[]'::jsonb)
                         FROM jsonb_array_elements_text(
                                '["date_night", "looking_for_company", "night_out", "flirty"]'::jsonb) AS m(mood)
                         WHERE NOT rc.value ? m.mood)
WHERE rc.key = 'meet.moods' AND rc.country_code IS NULL AND jsonb_typeof(rc.value) = 'array';
