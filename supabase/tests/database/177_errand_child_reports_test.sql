-- A report about a child on an errand takes the person off Meet, as every page about child safety says
-- (20261222130100).
--
-- What has to hold: it works both ways between the two sides of one errand, the worker a business sent
-- included, and from nobody else; it follows the person to a new Meet profile and to their phone, and
-- flags nobody for it; the person is not told; and it ends when staff have closed the report.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(38);

INSERT INTO auth.users (id, phone) VALUES
  ('c1771111-1111-4111-8111-177177177177', '2348000017701'),   -- C: customer, in Meet
  ('c1772222-2222-4222-8222-177177177177', '2348000017702'),   -- P: provider, in Meet
  ('c1773333-3333-4333-8333-177177177177', '2348000017703'),   -- W: the worker P sent, in Meet
  ('c1774444-4444-4444-8444-177177177177', '2348000017704'),   -- X: nothing to do with the errand
  ('c1775555-5555-4555-8555-177177177177', '2348000017705'),   -- S: support, NG
  ('c1776666-6666-4666-8666-177177177177', '2348000017706');   -- Q: shares a phone with W
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'c177%-177177177177';
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id = 'c1772222-2222-4222-8222-177177177177';
INSERT INTO public.provider_profiles (user_id) VALUES ('c1772222-2222-4222-8222-177177177177');
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('c1775555-5555-4555-8555-177177177177', ARRAY['support_agent']::public.admin_role[], ARRAY['NG']::char(2)[]);
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.v5' AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'c177%-177177177177';
INSERT INTO public.user_devices (user_id, platform, device_fingerprint_hash) VALUES
  ('c1773333-3333-4333-8333-177177177177', 'android', '\x177a'),
  ('c1776666-6666-4666-8666-177177177177', 'android', '\x177a');

-- Acts as one of the people above, by letter.
CREATE FUNCTION pg_temp.who(p_who text) RETURNS uuid LANGUAGE sql IMMUTABLE AS $fn$
  SELECT CASE p_who WHEN 'c' THEN 'c1771111-1111-4111-8111-177177177177'
                    WHEN 'p' THEN 'c1772222-2222-4222-8222-177177177177'
                    WHEN 'w' THEN 'c1773333-3333-4333-8333-177177177177'
                    WHEN 'x' THEN 'c1774444-4444-4444-8444-177177177177'
                    WHEN 's' THEN 'c1775555-5555-4555-8555-177177177177'
                    WHEN 'q' THEN 'c1776666-6666-4666-8666-177177177177' END::uuid;
$fn$;
CREATE FUNCTION pg_temp.act(p_who text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims', jsonb_build_object(
    'sub', pg_temp.who(p_who), 'role', 'authenticated',
    'aal', CASE WHEN p_who = 's' THEN 'aal2' ELSE 'aal1' END,
    'amr', jsonb_build_array(jsonb_build_object('method', 'totp', 'timestamp',
                                                extract(epoch FROM now())::bigint)))::text, true);
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.member(p_who text, p_name text) RETURNS void LANGUAGE plpgsql AS $fn$
DECLARE
  v_cell text := extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5);
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (pg_temp.who(p_who), 'eligible', '1995-02-02', 1) ON CONFLICT DO NOTHING;
  INSERT INTO public.meet_profiles (user_id, country_code, first_name, area_geohash, area_point,
                                    area_set_at)
  VALUES (pg_temp.who(p_who), 'NG', p_name, v_cell,
          extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(v_cell), 4326)::extensions.geography,
          now() - interval '1 day');
END $fn$;
-- What keeps somebody off Meet.
CREATE FUNCTION pg_temp.hold(p_who text) RETURNS text LANGUAGE sql AS $fn$
  SELECT coalesce((SELECT coalesce(mp.hold_reason, 'none') || CASE WHEN mp.hold_at IS NULL THEN '' ELSE ', dated' END
                   FROM public.meet_profiles mp WHERE mp.user_id = pg_temp.who(p_who)), 'no profile');
$fn$;
SELECT pg_temp.member('c', 'Chioma'), pg_temp.member('p', 'Peter'), pg_temp.member('w', 'Wale');

-- An errand of C's that P has taken, was paid for, and handed to W.
CREATE TEMP TABLE ids (name text PRIMARY KEY, id uuid);
GRANT ALL ON ids TO authenticated;
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT i.id FROM ids i WHERE i.name = p_name;
$fn$;
SELECT pg_temp.act('c');
INSERT INTO ids VALUES ('errand', public.create_request('key-177-create-00001', 'personal_assistance',
  'Take the parcel across town', 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711));
SELECT public.publish_request(pg_temp.id('errand'), 'key-177-publish-0001');
SELECT pg_temp.act('p');
INSERT INTO ids VALUES ('offer', public.create_offer('key-177-offer-000001', pg_temp.id('errand'), 500000));
SELECT pg_temp.act('c');
SELECT public.accept_offer('key-177-accept-00001', pg_temp.id('offer'));
SELECT private.mark_paid_held(pg_temp.id('errand'));
UPDATE public.jobs SET worker_id = pg_temp.who('w') WHERE request_id = pg_temp.id('errand');

-- ---------------------------------------------------------------------------
-- Who is held, and by whom.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.hold('c') || ' ' || pg_temp.hold('p') || ' ' || pg_temp.hold('w'), 'none none none',
  'nobody is on hold before anything is reported');

SELECT pg_temp.act('x');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.report_user('key-177-stranger-001', 'child_safety', pg_temp.who('p'),
  pg_temp.id('errand'))$$, 'somebody who is not on the errand may report too');
RESET ROLE;
SELECT is(pg_temp.hold('p'), 'none', 'and it goes to staff without hiding anybody');

SELECT pg_temp.act('c');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.report_user('key-177-c-no-errand1', 'underage', pg_temp.who('p'))$$,
  'a report that names no errand is taken');
SELECT lives_ok($$SELECT public.report_user('key-177-c-ordinary-1', 'harassment', pg_temp.who('p'),
  pg_temp.id('errand'))$$, 'and one for another reason');
RESET ROLE;
SELECT is(pg_temp.hold('p'), 'none', 'neither holds the provider');

SELECT pg_temp.act('w');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.report_user('key-177-w-own-side-1', 'child_safety', pg_temp.who('p'),
  pg_temp.id('errand'))$$, 'the worker reports the business that sent them');
RESET ROLE;
SELECT is(pg_temp.hold('p'), 'none', 'which is one side of the errand, not two');
SELECT is((SELECT count(*)::int FROM public.reports r WHERE r.held_subject), 0, 'so far no report holds anybody');

SELECT pg_temp.act('c');
SET LOCAL ROLE authenticated;
INSERT INTO ids VALUES ('about_p', public.report_user('key-177-c-about-p-01', 'underage', pg_temp.who('p'),
  pg_temp.id('errand'), 'Looks fifteen.'));
SELECT is(public.report_user('key-177-c-about-p-01', 'underage', pg_temp.who('p'), pg_temp.id('errand'),
  'Looks fifteen.'), pg_temp.id('about_p'), 'the same request sent twice is one report');
INSERT INTO ids VALUES ('about_w', public.report_user('key-177-c-about-w-01', 'child_safety', pg_temp.who('w'),
  pg_temp.id('errand')));
RESET ROLE;
SELECT is(pg_temp.hold('p'), 'underage_report, dated', 'the customer''s report hides the provider at once');
SELECT is(pg_temp.hold('w'), 'child_safety_report, dated', 'and the one about the worker hides the worker');
SELECT is(pg_temp.hold('c'), 'none', 'the customer is not touched');

SELECT pg_temp.act('p');
SET LOCAL ROLE authenticated;
INSERT INTO ids VALUES ('about_c', public.report_user('key-177-p-about-c-01', 'child_safety', pg_temp.who('c'),
  pg_temp.id('errand')));
RESET ROLE;
SELECT is(pg_temp.hold('c'), 'child_safety_report, dated', 'it works the other way round as well');
SELECT is((SELECT count(*)::int FROM public.reports r WHERE r.held_subject), 3, 'those three reports, and no other');

-- ---------------------------------------------------------------------------
-- What follows from it, and what nobody is told.
-- ---------------------------------------------------------------------------
SELECT is((SELECT count(*)::int FROM public.notifications n
           WHERE n.user_id IN (pg_temp.who('p'), pg_temp.who('w')) AND n.kind = 'meet_account'), 0,
  'the person it is about gets no notice');
SELECT pg_temp.act('p');
SET LOCAL ROLE authenticated;
SELECT isnt(public.meet_get_state() ->> 'status', 'held', 'and Meet does not say it to them');
RESET ROLE;
SELECT pg_temp.act('c');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT held_subject FROM public.reports$$, '42501', NULL,
  'whoever reported cannot read that it did');
RESET ROLE;
SELECT ok(private.meet_verification_held(pg_temp.who('p')), 'a selfie they took is kept while it is open');
SELECT pg_temp.act('p');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.create_meetup('key-177-host-0000001', 'Quiz night', 'Bring a friend.', 'social',
    'Freedom Park, Lagos', 6.44, 3.39, now() + interval '2 days', now() + interval '2 days 2 hours', 10)$$,
  'P0001', 'ERR_MEET_UNAVAILABLE', 'they host nothing meanwhile');
RESET ROLE;

-- Starting again does not get round it, and is no evasion to flag: the report is about them.
DELETE FROM public.meet_profiles WHERE user_id = pg_temp.who('p');
SELECT pg_temp.member('p', 'Pete');
SELECT is(pg_temp.hold('p'), 'underage_report, dated', 'a new Meet profile starts on hold');
SELECT is((SELECT count(*)::int FROM public.fraud_flags f WHERE f.rule_key = 'meet_hold_evasion'), 0,
  'and raises no flag');
-- Another account on the reported person's phone is held, and that is worth a look.
SELECT pg_temp.member('q', 'Queen');
SELECT is(pg_temp.hold('q'), 'child_safety_report, dated', 'an account on the same phone is held too');
SELECT is((SELECT count(*)::int FROM public.fraud_flags f
           WHERE f.rule_key = 'meet_hold_evasion' AND f.subject_id = pg_temp.who('q')::text), 1,
  'and staff get a flag for that one');

-- ---------------------------------------------------------------------------
-- It ends when staff have closed the report.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('s');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  $$SELECT q ->> 'reason_code', (q ->> 'held_subject')::boolean FROM public.user_report_queue() q
    WHERE (q ->> 'report_id')::uuid IN (pg_temp.id('about_p'), pg_temp.id('about_w'), pg_temp.id('about_c'))
    ORDER BY 1$$,
  $$VALUES ('child_safety', true), ('child_safety', true), ('underage', true)$$,
  'support sees which reports keep somebody off Meet');
SELECT is((SELECT count(*)::int FROM public.user_report_queue() q WHERE NOT (q ->> 'held_subject')::boolean), 4,
  'and which do not');
SELECT is(public.resolve_user_report('key-177-take-p-00001', pg_temp.id('about_p'), 'reviewing') ->> 'status',
  'reviewing', 'support takes the report about the provider');
RESET ROLE;
SELECT is(pg_temp.hold('p'), 'underage_report, dated', 'which changes nothing yet');
SELECT pg_temp.act('s');
SET LOCAL ROLE authenticated;
SELECT is(public.resolve_user_report('key-177-close-p-0001', pg_temp.id('about_p'), 'dismissed',
  'ID says 34.') ->> 'status', 'dismissed', 'finds nothing in it and closes it');
RESET ROLE;
SELECT is(pg_temp.hold('p'), 'none', 'and the provider is back');

SELECT pg_temp.act('s');
SET LOCAL ROLE authenticated;
SELECT is(public.resolve_user_report('key-177-up-w-0000001', pg_temp.id('about_w'), 'escalated') ->> 'status',
  'escalated', 'the one about the worker goes to a super admin');
RESET ROLE;
SELECT is(pg_temp.hold('w') || ' ' || pg_temp.hold('q'), 'child_safety_report, dated child_safety_report, dated',
  'and both accounts stay on hold while it waits there');
UPDATE public.admin_users SET roles = ARRAY['super_admin']::public.admin_role[], country_scope = NULL
WHERE user_id = pg_temp.who('s');
SELECT pg_temp.act('s');
SET LOCAL ROLE authenticated;
SELECT is(public.resolve_user_report('key-177-done-w-00001', pg_temp.id('about_w'), 'actioned',
  'Suspended.') ->> 'status', 'actioned', 'who closes it as dealt with');
RESET ROLE;
SELECT is(pg_temp.hold('w') || ' ' || pg_temp.hold('q'), 'none none', 'and the hold ends for both');
SELECT is((SELECT count(*)::int FROM public.meet_reports), 0,
  'nothing opens in Meet by itself: suspending the person comes first (RB-17 section 10)');

-- An errand that is gone takes no hold with it, and leaves none behind.
UPDATE public.reports SET request_id = NULL WHERE id = pg_temp.id('about_c');
SELECT is(private.meet_report_hold_reason(pg_temp.who('c')), 'child_safety_report',
  'a report whose errand was deleted still holds');
SELECT pg_temp.act('s');
SET LOCAL ROLE authenticated;
SELECT is(public.resolve_user_report('key-177-close-c-0001', pg_temp.id('about_c'), 'dismissed',
  'Nothing in it.') ->> 'status', 'dismissed', 'and can be closed');
RESET ROLE;
SELECT is(pg_temp.hold('c'), 'none', 'which lets the customer go');

SELECT * FROM finish();
ROLLBACK;
