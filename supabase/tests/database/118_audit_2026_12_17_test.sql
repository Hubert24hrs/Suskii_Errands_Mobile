-- Audit 2026-12-17 (20261217150000). C.1: a Kenyan country admin cannot sign a Nigerian out,
-- read their summary or KYC, or find them by search; Nigeria's admin can. C.1 also: a Kenyan
-- admin cannot sign out staff. C.2: an admin cannot approve KYC for an account they onboarded.
-- M.2: a member Meet has held or refused cannot host or join a meet-up.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(11);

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

SELECT * FROM finish();
ROLLBACK;
