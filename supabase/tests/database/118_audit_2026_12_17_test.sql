-- Audit 2026-12-17 (20261217150000). C.1: a Kenyan country admin cannot sign a Nigerian out,
-- read their summary or KYC, or find them by search; Nigeria's admin can. C.1 also: a Kenyan
-- admin cannot sign out staff. C.2: an admin cannot approve KYC for an account they onboarded.
-- M.2: a member Meet has held or refused cannot host or join a meet-up.
-- 20261222130000: an account refused as under 18 finds no meet-ups either, on the day and after
-- its 30 days, until it has passed a new check-in; one it had a part in stays open to it, so it
-- can leave or call it off.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(24);

UPDATE public.countries SET status = 'beta' WHERE code IN ('NG', 'KE') AND status = 'disabled';

INSERT INTO auth.users (id, phone) VALUES
  ('d1111111-1111-4111-8111-118118118118', '2348000118101'),   -- Nigerian subject
  ('d2222222-2222-4222-8222-118118118118', '2348000118102'),   -- country admin, NG
  ('d3333333-3333-4333-8333-118118118118', '2348000118103'),   -- country admin, KE
  ('d4444444-4444-4444-8444-118118118118', '2348000118104'),   -- Meet member on a hold
  ('d5555555-5555-4555-8555-118118118118', '2348000118105');   -- refused as a minor
UPDATE public.profiles SET country_code = 'NG', display_name = 'Zebedee Subject'
WHERE user_id IN ('d1111111-1111-4111-8111-118118118118', 'd2222222-2222-4222-8222-118118118118',
                  'd4444444-4444-4444-8444-118118118118', 'd5555555-5555-4555-8555-118118118118');
UPDATE public.profiles SET country_code = 'KE'
WHERE user_id = 'd3333333-3333-4333-8333-118118118118';
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('d2222222-2222-4222-8222-118118118118', ARRAY['country_admin']::public.admin_role[],
   ARRAY['NG']::char(2)[]),
  ('d3333333-3333-4333-8333-118118118118', ARRAY['country_admin']::public.admin_role[],
   ARRAY['KE']::char(2)[]);

INSERT INTO kyc.kyc_steps (id, user_id, kind, status, submitted_at) VALUES
  ('d6666666-6666-4666-8666-118118118118', 'd1111111-1111-4111-8111-118118118118',
   'government_id', 'in_review', now());
INSERT INTO public.admin_onboardings (user_id, account_kind, purpose, country_code, onboarded_by)
VALUES ('d1111111-1111-4111-8111-118118118118', 'individual', 'provider', 'NG',
        'd2222222-2222-4222-8222-118118118118');

INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version) VALUES
  ('d4444444-4444-4444-8444-118118118118', 'eligible', '1995-02-02', 1),
  ('d5555555-5555-4555-8555-118118118118', 'refused_minor', NULL, 1);
INSERT INTO public.meet_profiles (user_id, country_code, first_name, gender, area_geohash,
                                  area_point, area_set_at, area_city_code, last_active_on,
                                  hold_reason, hold_at)
SELECT 'd4444444-4444-4444-8444-118118118118', 'NG', 'Held', 'woman', c.cell,
       extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(c.cell), 4326)::extensions.geography,
       now() - interval '1 day', 'lagos',
       private.meet_local_today('d4444444-4444-4444-8444-118118118118'), 'underage_report', now()
FROM (SELECT extensions.ST_GeoHash(
        extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5) AS cell) AS c;

CREATE FUNCTION pg_temp.act(p_user text) RETURNS void
LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
      'amr', jsonb_build_array(jsonb_build_object('method', 'totp',
        'timestamp', extract(epoch FROM now())::bigint)))::text, true);
  SELECT NULL::void;
$fn$;

-- Kenya's admin, Nigerian subject.
SELECT pg_temp.act('d3333333-3333-4333-8333-118118118118');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.admin_revoke_user_sessions('key-118-revoke-ke-001',
  'd1111111-1111-4111-8111-118118118118', 'account_takeover')$$,
  '42501', 'ERR_PERMISSION_DENIED', 'another country''s admin cannot sign the user out');
SELECT throws_ok($$SELECT public.admin_revoke_user_sessions('key-118-revoke-ke-002',
  'd2222222-2222-4222-8222-118118118118', 'account_takeover')$$,
  '42501', 'ERR_PERMISSION_DENIED', 'nor sign out a member of staff');
SELECT throws_ok($$SELECT * FROM public.admin_user_summary('d1111111-1111-4111-8111-118118118118')$$,
  '42501', 'ERR_PERMISSION_DENIED', 'another country''s admin cannot read the summary');
SELECT throws_ok($$SELECT * FROM public.verification_summary('d1111111-1111-4111-8111-118118118118')$$,
  '42501', 'ERR_PERMISSION_DENIED', 'nor the KYC summary');
SELECT is((SELECT count(*)::integer FROM public.admin_user_search('Zebedee')), 0,
  'and search does not find people in other countries');
RESET ROLE;

-- Nigeria's admin.
SELECT pg_temp.act('d2222222-2222-4222-8222-118118118118');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::integer FROM public.admin_user_search('Zebedee')), 4,
  'the country''s own admin finds them');
SELECT is((SELECT country_code::text FROM public.admin_user_summary('d1111111-1111-4111-8111-118118118118')),
  'NG', 'and reads the summary');
SELECT throws_ok($$SELECT public.decide_kyc_step('key-118-kyc-ng-0000001',
  'd6666666-6666-4666-8666-118118118118', 'approved', NULL)$$,
  '42501', 'ERR_PERMISSION_DENIED', 'but cannot approve KYC for an account they onboarded');
SELECT is(public.admin_revoke_user_sessions('key-118-revoke-ng-001',
  'd1111111-1111-4111-8111-118118118118', 'account_takeover'), 0,
  'and signs the user out');
RESET ROLE;

-- Meet-ups.
SELECT pg_temp.act('d4444444-4444-4444-8444-118118118118');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.create_meetup('key-118-meetup-held-01', 'Brunch and board games',
  'Pancakes.', 'social', 'Brunch Spot, Lekki', 6.43, 3.47,
  now() + interval '2 days', now() + interval '2 days 2 hours', 10)$$,
  'P0001', 'ERR_MEET_UNAVAILABLE', 'a member on a Meet hold cannot host a meet-up');
RESET ROLE;
SELECT pg_temp.act('d5555555-5555-4555-8555-118118118118');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.create_meetup('key-118-meetup-minor-1', 'Brunch and board games',
  'Pancakes.', 'social', 'Brunch Spot, Lekki', 6.43, 3.47,
  now() + interval '2 days', now() + interval '2 days 2 hours', 10)$$,
  'P0001', 'ERR_MEET_UNAVAILABLE', 'nor somebody Meet refused as a minor');
RESET ROLE;

-- The one refused as a minor, with two meet-ups of other people's: one they have a place at, which
-- being refused takes away since 20261222130200 (test 157), and one they do not.
CREATE TEMP TABLE mu (name text PRIMARY KEY, id uuid);
GRANT ALL ON mu TO authenticated;
SELECT pg_temp.act('d1111111-1111-4111-8111-118118118118');
SET LOCAL ROLE authenticated;
INSERT INTO mu VALUES ('going', public.create_meetup('key-118-meetup-ok-0001', 'Chess in the park',
  'Bring a board.', 'social', 'Freedom Park, Lagos', 6.44, 3.39,
  now() + interval '2 days', now() + interval '2 days 2 hours', 10));
INSERT INTO mu VALUES ('other', public.create_meetup('key-118-meetup-ok-0002', 'Sunday book swap',
  'One in, one out.', 'learning', 'Freedom Park, Lagos', 6.44, 3.39,
  now() + interval '3 days', now() + interval '3 days 2 hours', 10));
RESET ROLE;
INSERT INTO public.meetup_attendees (meetup_id, user_id)
SELECT id, 'd5555555-5555-4555-8555-118118118118' FROM mu WHERE name = 'going';
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.v5' AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id) VALUES ('d5555555-5555-4555-8555-118118118118');

SELECT pg_temp.act('d5555555-5555-4555-8555-118118118118');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT * FROM public.list_meetups()$$, 'P0001', 'ERR_MEET_UNAVAILABLE',
  'somebody just refused as a minor finds no meet-ups');
SELECT throws_ok(format('SELECT public.join_meetup(%L, %L)', 'key-118-join-minor-001',
  (SELECT id FROM mu WHERE name = 'other')), 'P0001', 'ERR_MEET_UNAVAILABLE', 'joins none');
SELECT throws_ok(format('SELECT * FROM public.get_meetup(%L)', (SELECT id FROM mu WHERE name = 'other')),
  'P0001', 'ERR_MEETUP_NOT_FOUND', 'and opens none from a link');
SELECT is((SELECT is_attending FROM public.get_meetup((SELECT id FROM mu WHERE name = 'going'))), true,
  'but one they have a place at stays open to them');
SELECT is((SELECT count(*)::int FROM public.my_meetups()), 1, 'and in their own list');
RESET ROLE;

UPDATE public.meet_eligibility SET attested_at = now() - interval '31 days'
WHERE user_id = 'd5555555-5555-4555-8555-118118118118';
SELECT pg_temp.act('d5555555-5555-4555-8555-118118118118');
SET LOCAL ROLE authenticated;
SELECT is(public.meet_get_state() ->> 'eligibility', 'none', 'after 31 days they may check in again');
SELECT throws_ok($$SELECT * FROM public.list_meetups()$$, 'P0001', 'ERR_MEET_UNAVAILABLE',
  'which opens nothing before they do: no list');
SELECT throws_ok($$SELECT public.create_meetup('key-118-meetup-minor-2', 'Brunch and board games',
  'Pancakes.', 'social', 'Brunch Spot, Lekki', 6.43, 3.47,
  now() + interval '2 days', now() + interval '2 days 2 hours', 10)$$,
  'P0001', 'ERR_MEET_ELIGIBILITY_REQUIRED', 'no hosting before a new date, which it asks for (20261222150000)');
SELECT throws_ok(format('SELECT public.join_meetup(%L, %L)', 'key-118-join-minor-002',
  (SELECT id FROM mu WHERE name = 'other')), 'P0001', 'ERR_MEET_ELIGIBILITY_REQUIRED', 'nor joining');
SELECT throws_ok($$SELECT public.meet_save_profile('key-118-profile-minor1', 'Zed', NULL, NULL, NULL,
  NULL, NULL, NULL)$$, 'P0001', 'ERR_MEET_UNAVAILABLE', 'and no Meet profile');
SELECT is(public.meet_check_in('key-118-checkin-0000001', '1995-02-02', 1) ->> 'status', 'eligible',
  'a new check-in with an adult''s date passes');
SELECT is((SELECT count(*)::int FROM public.list_meetups() l WHERE l.id IN (SELECT id FROM mu)), 2,
  'and then the meet-ups are there');
SELECT is(public.join_meetup('key-118-join-minor-003', (SELECT id FROM mu WHERE name = 'other')), 1,
  'to join as anybody can');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
