-- Meet-ups show the Meet name: an errands name never reaches a Meet stranger once a Meet profile
-- exists, and an empty errands name no longer leaves a blank in "Who's going". Someone without a
-- Meet profile keeps the errands first name (59_suskii_meet_test covers that path).
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(4);

INSERT INTO auth.users (id, phone) VALUES
  ('c1111111-1111-4111-8111-108108108108', '2348000010801'),   -- host, Meet name differs
  ('c2222222-2222-4222-8222-108108108108', '2348000010802');   -- joins, errands name empty
UPDATE public.profiles SET country_code = 'NG', display_name = 'Ada Okafor'
WHERE user_id = 'c1111111-1111-4111-8111-108108108108';
UPDATE public.profiles SET country_code = 'NG', display_name = ''
WHERE user_id = 'c2222222-2222-4222-8222-108108108108';

INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
VALUES ('c1111111-1111-4111-8111-108108108108', 'eligible', '1995-02-02', 1),
       ('c2222222-2222-4222-8222-108108108108', 'eligible', '1996-03-03', 1);
INSERT INTO public.meet_profiles (user_id, country_code, first_name, gender, area_geohash,
                                  area_point, area_set_at, area_city_code, last_active_on)
SELECT t.u, 'NG', t.n, 'woman', c.cell,
       extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(c.cell), 4326)::extensions.geography,
       now() - interval '1 day', 'lagos', private.meet_local_today(t.u)
FROM (VALUES ('c1111111-1111-4111-8111-108108108108'::uuid, 'Adanna'),
             ('c2222222-2222-4222-8222-108108108108'::uuid, 'Tobi')) AS t(u, n)
CROSS JOIN (SELECT extensions.ST_GeoHash(
              extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5) AS cell) AS c;

CREATE TEMP TABLE mv (name text PRIMARY KEY, val text);
GRANT ALL ON mv TO authenticated;
CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;

SELECT pg_temp.act('c1111111-1111-4111-8111-108108108108');
SET LOCAL ROLE authenticated;
INSERT INTO mv VALUES ('m', public.create_meetup('key-meetnames-create-0001', 'Brunch and board games',
  'Pancakes and Ludo.', 'social', 'Brunch Spot, Lekki', 6.4300, 3.4700,
  now() + interval '2 days', now() + interval '2 days 2 hours', 10)::text);
RESET ROLE;

SELECT pg_temp.act('c2222222-2222-4222-8222-108108108108');
SET LOCAL ROLE authenticated;
SELECT is(public.join_meetup('key-meetnames-join-00001', (SELECT val::uuid FROM mv WHERE name = 'm')), 1,
  'Tobi joins');
SELECT is((SELECT host_first_name FROM public.get_meetup((SELECT val::uuid FROM mv WHERE name = 'm'))),
  'Adanna', 'the host is named by their Meet name, not their errands name');
SELECT is((SELECT first_name FROM public.meetup_attendees((SELECT val::uuid FROM mv WHERE name = 'm'))
           WHERE NOT is_host),
  'Tobi', 'an empty errands name no longer leaves a blank: the attendee shows their Meet name');
SELECT is((SELECT count(*)::int FROM public.meetup_attendees((SELECT val::uuid FROM mv WHERE name = 'm'))
           WHERE first_name = 'Ada' OR coalesce(first_name, '') = ''),
  0, 'no errands name and no blank anywhere in the list');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
