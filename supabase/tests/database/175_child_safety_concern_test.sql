-- 20261222150600: "Report a child-safety concern" works for everybody who can open Suskii Meet, with
-- or without a Meet account of their own. The child-safety page promises it.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(13);

INSERT INTO auth.users (id, phone) VALUES
  ('e7511111-1111-4111-8111-175175175175', '2348000017501'),   -- never joined Meet
  ('e7522222-2222-4222-8222-175175175175', '2348000017502'),   -- turned away as under 18
  ('e7533333-3333-4333-8333-175175175175', '2348000017503'),   -- a member
  ('e7544444-4444-4444-8444-175175175175', '2348000017504');   -- has given no country
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id::text LIKE 'e75%-175175175175' AND user_id <> 'e7544444-4444-4444-8444-175175175175';
UPDATE public.profiles SET country_code = NULL WHERE user_id = 'e7544444-4444-4444-8444-175175175175';
UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.v5' AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'e75%-175175175175';
INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version) VALUES
  ('e7522222-2222-4222-8222-175175175175', 'refused_minor', NULL, 1),
  ('e7533333-3333-4333-8333-175175175175', 'eligible', '1990-01-01', 1);

CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.concern(p_key text, p_details text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT (public.meet_report(p_key, 'none', NULL, 'child_safety', p_details, false) ->> 'report_id')::uuid;
$fn$;
GRANT EXECUTE ON FUNCTION pg_temp.concern(text, text) TO authenticated;

SELECT pg_temp.act('e7511111-1111-4111-8111-175175175175');
SET LOCAL ROLE authenticated;
CREATE TEMP TABLE sent AS SELECT pg_temp.concern('key-175-concern-0000001', 'A child is in one of the photos') AS id;
SELECT isnt((SELECT id FROM sent), NULL, 'somebody who never joined Meet can report a concern');
SELECT is(pg_temp.concern('key-175-concern-0000001', 'A child is in one of the photos'), (SELECT id FROM sent),
  'and trying again after a lost answer sends no second one');
SELECT throws_ok(
  $$SELECT public.meet_report('key-175-profile-0000001', 'meet_profile', gen_random_uuid()::text, 'underage')$$,
  'P0001', 'ERR_MEET_ELIGIBILITY_REQUIRED', 'a report about somebody still needs a Meet account');
SELECT throws_ok(
  $$SELECT public.meet_report('key-175-other-00000001', 'none', NULL, 'harassment')$$,
  'P0001', 'ERR_MEET_ELIGIBILITY_REQUIRED', 'and so does any other report without a subject');
RESET ROLE;
SELECT results_eq(
  $$SELECT r.reporter_profile_id IS NULL, r.subject_user_id IS NULL, r.reason_code, r.priority::int,
           r.status, r.details, r.sla_due_at <= now() + interval '2 hours'
    FROM public.meet_reports r WHERE r.id = (SELECT id FROM sent)$$,
  $$VALUES (true, true, 'child_safety', 1, 'open', 'A child is in one of the photos', true)$$,
  'it waits first in the queue, on the two-hour clock');
SELECT is((SELECT country_code::text FROM private.staff_queue_items() q
           WHERE q.queue = 'meet_reports' AND q.waiting_since = now()), 'NG',
  'in the queue of the country of whoever reported');

SELECT pg_temp.act('e7522222-2222-4222-8222-175175175175');
SET LOCAL ROLE authenticated;
SELECT isnt(pg_temp.concern('key-175-concern-0000002', 'Somebody wrote to me here'), NULL,
  'somebody Meet turned away as under 18 can too');
SELECT throws_ok(
  $$SELECT public.meet_report('key-175-profile-0000002', 'meet_profile', gen_random_uuid()::text, 'underage')$$,
  'P0001', 'ERR_MEET_UNAVAILABLE', 'and nothing else of Meet opens for them');
RESET ROLE;

SELECT pg_temp.act('e7533333-3333-4333-8333-175175175175');
SET LOCAL ROLE authenticated;
SELECT isnt(pg_temp.concern('key-175-concern-0000003', NULL), NULL, 'a member can, as before');
SELECT throws_ok(
  $$SELECT public.meet_report('key-175-other-00000003', 'none', NULL, 'harassment')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a report without a subject is about a child or it is none');
RESET ROLE;

SELECT pg_temp.act('e7544444-4444-4444-8444-175175175175');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT pg_temp.concern('key-175-concern-0000004', NULL)$$, 'P0001', 'ERR_COUNTRY_NOT_SET',
  'an account without a country is asked for it first');
RESET ROLE;

UPDATE public.remote_config SET value = '1' WHERE key = 'meet.limits.reports_per_day';
SELECT pg_temp.act('e7511111-1111-4111-8111-175175175175');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT pg_temp.concern('key-175-concern-0000005', NULL)$$, 'P0001', 'ERR_MEET_RATE_LIMITED',
  'the daily limit counts these too');
RESET ROLE;
UPDATE public.feature_flags SET enabled = false WHERE key = 'meet.v5';
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT pg_temp.concern('key-175-concern-0000006', NULL)$$, 'P0001', 'ERR_FEATURE_UNAVAILABLE',
  'and where Meet is closed there is nothing to report from');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
