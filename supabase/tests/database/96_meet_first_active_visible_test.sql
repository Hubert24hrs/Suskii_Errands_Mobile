-- A Meet profile is shown the first time it becomes active (20261203130000, B13): a profile that
-- finished onboarding while its area (or a photo) was pending turns visible when it activates; a
-- later activation keeps a choice to hide; leaving `active` hides it.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(8);

INSERT INTO auth.users (id, phone) VALUES
  ('b9611111-1111-4111-8111-969696969696', '2348000009601');
INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
VALUES ('b9611111-1111-4111-8111-969696969696', 'eligible', '1995-01-01', 1);
INSERT INTO public.meet_profiles (user_id, country_code, first_name)
SELECT 'b9611111-1111-4111-8111-969696969696', p.country_code, 'Ada'
FROM public.profiles p WHERE p.user_id = 'b9611111-1111-4111-8111-969696969696';

CREATE TEMP TABLE ids AS
SELECT mp.id, gen_random_uuid() AS photo FROM public.meet_profiles mp
WHERE mp.user_id = 'b9611111-1111-4111-8111-969696969696';
CREATE FUNCTION pg_temp.shown() RETURNS boolean LANGUAGE sql AS
  $$ SELECT mp.discoverable FROM public.meet_profiles mp WHERE mp.id = (SELECT id FROM ids) $$;

-- An approved photo but no area yet: onboarding finished, the profile is not active.
INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width,
                                height, mime, status)
SELECT photo, id, 0, id || '/p/' || photo || '.jpg', id || '/pt/' || photo || '.jpg',
       sha256(convert_to('ada', 'UTF8')), 1080, 1350, 'image/jpeg', 'approved'
FROM ids;
SELECT is(private.meet_refresh_profile((SELECT id FROM ids)), 'pending_review',
  'with no area the profile is not active');
SELECT is(pg_temp.shown(), false, 'and is hidden');

-- The area arrives: the first activation shows the profile.
UPDATE public.meet_profiles SET area_geohash = 's1z0g', area_set_at = now(),
  area_point = extensions.ST_SetSRID(extensions.ST_PointFromGeoHash('s1z0g'), 4326)::extensions.geography
WHERE id = (SELECT id FROM ids);
SELECT is(private.meet_refresh_profile((SELECT id FROM ids)), 'active', 'the area makes it active');
SELECT is(pg_temp.shown(), true, 'and the first activation shows it');

-- The person hides it; a later refresh while active keeps that choice.
UPDATE public.meet_profiles SET discoverable = false WHERE id = (SELECT id FROM ids);
SELECT is(private.meet_refresh_profile((SELECT id FROM ids)), 'active', 'still active');
SELECT is(pg_temp.shown(), false, 'and a later refresh keeps a choice to hide');

-- Losing the only photo leaves active and hides, as before.
UPDATE public.meet_profiles SET discoverable = true WHERE id = (SELECT id FROM ids);
DELETE FROM public.meet_photos WHERE profile_id = (SELECT id FROM ids);
SELECT is(private.meet_refresh_profile((SELECT id FROM ids)), 'draft', 'with no photo it is a draft');
SELECT is(pg_temp.shown(), false, 'and leaving active hides it');

SELECT * FROM finish();
ROLLBACK;
