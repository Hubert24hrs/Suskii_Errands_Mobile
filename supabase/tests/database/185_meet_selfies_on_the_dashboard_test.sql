-- 20261230200000: Meet selfies among what waits for staff. What has to hold: a selfie is counted, with
-- the age of the oldest, for the roles that decide selfies and in their countries; it does not count
-- without its picture, nor while its member is suspended, turned away or gone; the alarm pages after a
-- day and stops with the decision; the page goes on listing what the card leaves out, because RB-01 has
-- somebody decide it there every day; and the numbers of the other queues do not move.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(53);

CREATE FUNCTION pg_temp.act(p_user text, p_aal text DEFAULT 'aal2') RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', p_aal,
      'amr', jsonb_build_array(jsonb_build_object(
        'method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text, true);
$fn$;
CREATE FUNCTION pg_temp.run(p_by text, p_sql text, p_aal text DEFAULT 'aal2') RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE v text;
BEGIN
  PERFORM pg_temp.act(p_by, p_aal);
  SET LOCAL ROLE authenticated;
  EXECUTE p_sql INTO v;
  RESET ROLE;
  PERFORM set_config('request.jwt.claims', '', true);
  RETURN v;
END $fn$;
-- The error a call ends with, or what it answered.
CREATE FUNCTION pg_temp.refused(p_by text, p_sql text, p_aal text DEFAULT 'aal2') RETURNS text
LANGUAGE plpgsql AS $fn$
BEGIN
  RETURN 'answered ' || coalesce(pg_temp.run(p_by, p_sql, p_aal), 'nothing');
EXCEPTION WHEN OTHERS THEN
  RETURN SQLERRM;
END $fn$;
-- How many wait and the hours of the oldest. A dash is "not for you", or no oldest one.
CREATE FUNCTION pg_temp.card(p_by text, p_country text DEFAULT 'NG') RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.run(p_by, format($q$
    SELECT concat_ws(' ', coalesce(o.meet_selfies_waiting::text, '-'),
                     coalesce(o.meet_selfies_oldest_hours::text, '-'))
    FROM public.admin_overview() o WHERE o.country_code = %L$q$, p_country));
$fn$;
-- What the dashboard and the alarm say about every other queue.
CREATE FUNCTION pg_temp.others(p_by text) RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.run(p_by, $q$
    SELECT concat_ws(' ', o.tickets_waiting, o.kyc_waiting, o.withdrawals_waiting, o.payouts_by_hand_waiting,
                     o.exports_waiting, o.reports_waiting, o.meet_reports_waiting)
    FROM public.admin_overview() o WHERE o.country_code = 'NG'$q$)
    || ' ' || ((public.get_queue_alarm() -> 'checks') - 'meet_selfies')::text;
$fn$;
-- Status, waiting, late, hours of the oldest, hours allowed.
CREATE FUNCTION pg_temp.alarm() RETURNS text LANGUAGE sql AS $fn$
  SELECT concat_ws(' ', c ->> 'status', c ->> 'waiting', c ->> 'late', coalesce(c ->> 'oldest_hours', '-'),
                   c ->> 'after_hours')
  FROM (SELECT public.get_queue_alarm() #> '{checks,meet_selfies}') x (c);
$fn$;
CREATE FUNCTION pg_temp.ago(p_hours integer) RETURNS timestamptz LANGUAGE sql AS $fn$
  SELECT now() - make_interval(hours => p_hours);
$fn$;
-- A Meet member whose selfie waits. Without `p_file` its picture never arrived.
CREATE FUNCTION pg_temp.selfie(p_user uuid, p_name text, p_country text DEFAULT 'NG',
                               p_file boolean DEFAULT true, p_profile text DEFAULT 'active') RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE v_id uuid := gen_random_uuid();
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (p_user, 'eligible', '1994-04-04', 1);
  INSERT INTO public.meet_profiles (user_id, country_code, first_name, status)
  VALUES (p_user, p_country, p_name, p_profile);
  INSERT INTO public.meet_verifications (id, user_id, pose_key, pose_expires_at, selfie_path, consent_id,
                                         status, submitted_at)
  VALUES (v_id, p_user, 'thumb_up', now(), p_user || '/' || v_id || '.jpg', 1, 'submitted', now());
  IF p_file THEN
    INSERT INTO storage.objects (bucket_id, name) VALUES ('meet-verify', p_user || '/' || v_id || '.jpg');
  END IF;
  RETURN v_id;
END $fn$;
CREATE FUNCTION pg_temp.sent(p_user uuid, p_hours integer, p_minutes integer DEFAULT 0) RETURNS void
LANGUAGE sql AS $fn$
  UPDATE public.meet_verifications SET submitted_at = pg_temp.ago(p_hours) - make_interval(mins => p_minutes)
  WHERE user_id = p_user AND status = 'submitted';
$fn$;
-- Who the page of the selfies lists for somebody.
CREATE FUNCTION pg_temp.page(p_by text) RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.run(p_by, $q$SELECT string_agg(q ->> 'first_name', ', ' ORDER BY q ->> 'first_name')
                              FROM public.admin_meet_verification_queue() q$q$);
$fn$;
CREATE FUNCTION pg_temp.decide(p_by text, p_user text, p_reason text DEFAULT NULL) RETURNS text
LANGUAGE sql AS $fn$
  SELECT pg_temp.run(p_by, format(
    'SELECT public.admin_meet_decide_verification(%L, %L, %L, %L) ->> ''status''',
    'key-185-decide-' || left(p_user, 8),
    (SELECT v.id FROM public.meet_verifications v WHERE v.user_id = p_user::uuid AND v.status = 'submitted'),
    p_reason IS NULL, p_reason));
$fn$;

\set ama '''e1850001-0000-4000-8000-000000000001'''
\set bola '''e1850002-0000-4000-8000-000000000002'''
\set chike '''e1850003-0000-4000-8000-000000000003'''
\set dayo '''e1850004-0000-4000-8000-000000000004'''
\set efe '''e1850005-0000-4000-8000-000000000005'''
\set femi '''e1850006-0000-4000-8000-000000000006'''
\set gael '''e1850007-0000-4000-8000-000000000007'''
\set hadiza '''e1850008-0000-4000-8000-000000000008'''
\set owner '''e1850010-0000-4000-8000-000000000010'''
\set verifier '''e1850011-0000-4000-8000-000000000011'''
\set moderator '''e1850012-0000-4000-8000-000000000012'''
\set both '''e1850013-0000-4000-8000-000000000013'''
\set country '''e1850014-0000-4000-8000-000000000014'''
\set support '''e1850015-0000-4000-8000-000000000015'''
\set finance '''e1850016-0000-4000-8000-000000000016'''
\set disputes '''e1850017-0000-4000-8000-000000000017'''
\set verifier_rw '''e1850018-0000-4000-8000-000000000018'''
\set second '''e1850019-0000-4000-8000-000000000019'''

INSERT INTO auth.users (id, email, raw_user_meta_data)
SELECT ('e18500' || n || '-0000-4000-8000-0000000000' || n)::uuid, 'selfies185-' || n || '@example.test',
       '{"country_code": "NG"}'
FROM unnest(ARRAY['01', '02', '03', '04', '05', '06', '07', '08', '10', '11', '12', '13', '14', '15', '16',
                  '17', '18', '19']) n;
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'e18500%';
UPDATE public.profiles SET country_code = 'RW' WHERE user_id = :gael;
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  (:owner, ARRAY['super_admin']::public.admin_role[], NULL),
  (:verifier, ARRAY['verification_officer']::public.admin_role[], ARRAY['NG']::char(2)[]),
  (:moderator, ARRAY['meet_moderator']::public.admin_role[], ARRAY['NG']::char(2)[]),
  (:both, ARRAY['support_agent', 'meet_moderator']::public.admin_role[], ARRAY['NG']::char(2)[]),
  (:country, ARRAY['country_admin']::public.admin_role[], ARRAY['NG']::char(2)[]),
  (:support, ARRAY['support_agent']::public.admin_role[], ARRAY['NG']::char(2)[]),
  (:finance, ARRAY['finance_officer']::public.admin_role[], ARRAY['NG']::char(2)[]),
  (:disputes, ARRAY['dispute_officer']::public.admin_role[], ARRAY['NG']::char(2)[]),
  (:verifier_rw, ARRAY['verification_officer']::public.admin_role[], ARRAY['RW']::char(2)[]),
  (:second, ARRAY['super_admin']::public.admin_role[], NULL);
UPDATE public.feature_flags SET enabled = true
WHERE key IN ('meet.v5', 'meet.photo_verification') AND country_code IS NULL;
INSERT INTO private.meet_testers (user_id) SELECT id FROM auth.users WHERE id::text LIKE 'e18500%';

-- One of each of the other queues, some of them late, to compare with at the end.
SELECT pg_temp.run(:finance,
  $$SELECT public.open_ticket('key-185-ticket-0001', 'payment', 'Where is my money?')$$, 'aal1');
UPDATE public.ticket_messages SET created_at = pg_temp.ago(26) WHERE author_id = :finance;
SELECT pg_temp.run(:finance, $$SELECT public.request_data_export('key-185-export-0001')$$, 'aal1');
SELECT pg_temp.run(:finance,
  format($$SELECT public.report_user('key-185-report-0001', 'harassment', %L, NULL, 'Shouted.')$$, :disputes), 'aal1');
INSERT INTO kyc.kyc_steps (user_id, kind, status, submitted_at)
VALUES (:disputes, 'id_document_capture', 'in_review', pg_temp.ago(30));
INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext, account_blind_index,
                                    account_masked, institution_code, institution_name, holder_name, verified_at)
VALUES ('e185a000-0000-4000-8000-000000000001', :disputes, 'NG', 'bank', '\x01', '\x185a01', '****0001', '058',
        'Test Bank', 'Provider', now());
ALTER TABLE public.withdrawals DISABLE TRIGGER USER;
INSERT INTO public.withdrawals (user_id, source_account, payout_account_id, amount_minor, currency, status)
VALUES (:disputes, 'provider_earnings', 'e185a000-0000-4000-8000-000000000001', 5000000, 'NGN',
        'awaiting_approval');
ALTER TABLE public.withdrawals ENABLE TRIGGER USER;
INSERT INTO public.meet_reports (origin, subject_user_id, subject_kind, subject_id, reason_code, priority,
                                 sla_due_at)
VALUES ('system', :disputes, 'meet_profile', 'profile-185', 'spam', 3, now() + interval '24 hours');
CREATE TEMP TABLE before AS SELECT pg_temp.others(:owner) AS said;
SELECT alike((SELECT said FROM before), '1 1 1 0 1 1 1 {%', 'one of each of the other queues waits');

-- ---------------------------------------------------------------------------------------------
-- 1. From the pose to the card
-- ---------------------------------------------------------------------------------------------
SELECT is(pg_temp.card(:owner) || ', ' || pg_temp.alarm(), '0 -, ok 0 0 - 24', 'nothing waits');
INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
VALUES (:ama, 'eligible', '1994-04-04', 1);
INSERT INTO public.meet_profiles (user_id, country_code, first_name, status) VALUES (:ama, 'NG', 'Ama', 'active');
-- A selfie is compared with a photo, so she has one.
INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width, height, mime, status)
SELECT n.id, mp.id, 0, mp.id || '/p/' || n.id || '.jpg', mp.id || '/pt/' || n.id || '.jpg', sha256('ama'), 1080, 1350,
       'image/jpeg', 'approved'
FROM public.meet_profiles mp, (SELECT gen_random_uuid() AS id) n WHERE mp.user_id = :ama;
INSERT INTO public.consents (user_id, kind, granted) VALUES (:ama, 'biometric', true);
SELECT is(pg_temp.run(:ama, $$SELECT public.meet_verification_pose('key-185-pose-00001') ->> 'status'$$, 'aal1'),
  'issued', 'a member is given a pose');
INSERT INTO storage.objects (bucket_id, name)
SELECT 'meet-verify', v.user_id || '/' || v.id || '.jpg' FROM public.meet_verifications v WHERE v.user_id = :ama;
SELECT is(pg_temp.card(:owner) || ', ' || pg_temp.alarm(), '0 -, ok 0 0 - 24',
  'a pose, and a picture that was not sent yet, wait for nobody');
SELECT is(pg_temp.run(:ama, (SELECT format(
    'SELECT public.meet_submit_verification(''key-185-submit-0001'', %L, %L) ->> ''status''',
    v.id, v.user_id || '/' || v.id || '.jpg') FROM public.meet_verifications v WHERE v.user_id = :ama), 'aal1'),
  'submitted', 'the selfie is sent');
SELECT is(pg_temp.card(:owner) || ', ' || pg_temp.alarm(), '1 0, ok 1 0 0 24',
  'and is counted from that moment, on the dashboard and by the alarm');

-- ---------------------------------------------------------------------------------------------
-- 2. Whose number it is
-- ---------------------------------------------------------------------------------------------
SELECT is(pg_temp.card(:verifier), '1 0', 'a verification officer decides selfies');
SELECT is(pg_temp.card(:both), '1 0', 'so does a Meet moderator, here one with a role that has the dashboard');
SELECT is(pg_temp.card(:country), '1 0',
  'the server lets a country admin do what a verification officer does, as on the page itself');
SELECT is(pg_temp.card(:support) || ', ' || pg_temp.card(:finance) || ', ' || pg_temp.card(:disputes),
  '- -, - -, - -', 'support, finance and dispute officers do not, and get neither number');
SELECT is(pg_temp.refused(:moderator, 'SELECT count(*) FROM public.admin_overview()'), 'ERR_PERMISSION_DENIED',
  'a Meet moderator and nothing else still has no dashboard');
SELECT is(pg_temp.refused(:verifier, 'SELECT count(*) FROM public.admin_overview()', 'aal1'),
  'ERR_PERMISSION_DENIED', 'nor has an officer without the second factor');
SELECT is(pg_temp.refused(:ama, 'SELECT count(*) FROM public.admin_overview()'), 'ERR_PERMISSION_DENIED',
  'nor the member who sent it');
SELECT alike(pg_temp.refused(:ama, 'SELECT count(*) FROM private.staff_queue_items()'), 'permission denied%',
  'nobody reads the list behind it');
SELECT alike(pg_temp.refused(:owner, 'SELECT public.get_queue_alarm()'), 'permission denied%',
  'and the alarm is for the health function alone');

-- ---------------------------------------------------------------------------------------------
-- 3. What does not count
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.selfie(:bola, 'Bola', 'NG', true, 'pending_review');
SELECT is(pg_temp.card(:owner), '2 0', 'a member whose first photo still waits may ask for the tick, and counts');
SELECT pg_temp.selfie(:efe, 'Efe', 'NG', false);
SELECT is(pg_temp.card(:owner) || ', ' || pg_temp.alarm(), '2 0, ok 2 0 0 24',
  'one whose picture is not there does not: there is nothing to look at');

SELECT pg_temp.selfie(:chike, 'Chike');
SELECT is(pg_temp.card(:owner), '3 0', 'another one');
SELECT pg_temp.run(:moderator, format(
  'SELECT public.admin_meet_suspend(''key-185-suspend-001'', %L, now() + interval ''7 days'', ''harassment'', NULL)',
  :chike));
SELECT is(pg_temp.card(:owner) || ', ' || pg_temp.alarm(), '2 0, ok 2 0 0 24', 'a suspended member does not count');
SELECT pg_temp.sent(:chike, 30);
SELECT pg_temp.run(:moderator, (SELECT format(
  'SELECT public.admin_meet_lift_suspension(''key-185-lift-00001'', %L, NULL)', s.id)
  FROM public.meet_suspensions s WHERE s.user_id = :chike));
SELECT is(pg_temp.card(:owner) || ', ' || pg_temp.alarm(), '3 30, fail 3 1 30 24',
  'and does again once the suspension is lifted, with all the time since the selfie was sent');
SELECT pg_temp.sent(:chike, 0);
INSERT INTO public.meet_suspensions (user_id, reason_code, starts_at, ends_at, decided_by)
VALUES (:chike, 'harassment', pg_temp.ago(48), pg_temp.ago(24), :owner);
SELECT is(pg_temp.card(:owner), '3 0', 'as after one that has run out');

SELECT pg_temp.selfie(:dayo, 'Dayo');
SELECT is(pg_temp.card(:owner), '4 0', 'a fourth');
SELECT pg_temp.run(:owner, format(
  'SELECT public.admin_meet_correct_birth_date(''key-185-birth-0001'', %L, ''2012-04-04'', ''ID seen'')', :dayo));
SELECT is(pg_temp.card(:owner) || ', ' || pg_temp.alarm(), '3 0, ok 3 0 0 24',
  'somebody Meet turned away as under 18 does not count');
SELECT pg_temp.run(:owner, format(
  'SELECT public.admin_meet_correct_birth_date(''key-185-birth-0002'', %L, ''1994-04-04'', ''A better scan'')', :dayo));
SELECT is(pg_temp.card(:owner), '4 0', 'and does again when that was a mistake');

SELECT pg_temp.selfie(:femi, 'Femi');
SELECT is(pg_temp.card(:owner), '5 0', 'a fifth');
UPDATE public.meet_profiles SET status = 'removed' WHERE user_id = :femi;
SELECT is(pg_temp.card(:owner), '4 0', 'a removed profile does not count');
UPDATE public.meet_profiles SET status = 'active' WHERE user_id = :femi;
SELECT pg_temp.run(:femi, $$SELECT public.meet_delete_profile('key-185-delete-001')$$, 'aal1');
SELECT is(pg_temp.card(:owner) || ', ' || pg_temp.alarm(), '4 0, ok 4 0 0 24', 'nor does one its owner deleted');

SELECT is(pg_temp.run(:verifier, 'SELECT count(*) FROM public.admin_meet_verification_queue()'), '5',
  'the page lists the same four, and the one without its picture');

-- ---------------------------------------------------------------------------------------------
-- 4. Countries, and one's own
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.selfie(:gael, 'Gael', 'RW');
SELECT is(pg_temp.card(:owner) || ', ' || pg_temp.card(:owner, 'RW'), '4 0, 1 0', 'each country has its own number');
SELECT is(pg_temp.card(:verifier_rw, 'RW') || ', ' || coalesce(pg_temp.card(:verifier_rw), 'no row') || ', '
          || coalesce(pg_temp.card(:verifier, 'RW'), 'no row'), '1 0, no row, no row',
  'an officer gets the countries they work in and no other');
UPDATE public.profiles SET country_code = 'NG' WHERE user_id = :gael;
SELECT is(pg_temp.card(:verifier_rw, 'RW') || ', '
          || pg_temp.run(:verifier_rw, 'SELECT count(*) FROM public.admin_meet_verification_queue()'), '1 0, 1',
  'it is the country of the Meet profile, which is what the page goes by');

SELECT pg_temp.selfie(:verifier, 'Vero');
SELECT is(pg_temp.card(:verifier) || ', ' || pg_temp.card(:owner), '4 0, 5 0',
  'nobody decides their own selfie, so it is not on their card and is on everybody else''s');
SELECT is(pg_temp.alarm(), 'ok 6 0 0 24', 'the alarm counts them all');

-- ---------------------------------------------------------------------------------------------
-- 5. The age, the alarm and the decision
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.sent(:ama, 23, 59);
SELECT pg_temp.sent(:gael, 5);
SELECT is(pg_temp.card(:owner) || ', ' || pg_temp.card(:owner, 'RW') || ', ' || pg_temp.alarm(),
  '5 23, 1 5, ok 6 0 23 24',
  'the card says how many whole hours the oldest of its country has waited');
SELECT pg_temp.sent(:ama, 25);
SELECT is(pg_temp.card(:verifier) || ', ' || pg_temp.alarm() || ', ' || (public.get_queue_alarm() ->> 'status'),
  '4 25, fail 6 1 25 24, fail', 'after a day it is late and the alarm fails');
SELECT unalike((public.get_queue_alarm())::text, '%e185%', 'which says how many and how long, never who');
SELECT is(pg_temp.decide(:moderator, :ama), 'approved', 'a Meet moderator gives the tick');
SELECT is(pg_temp.card(:owner) || ', ' || pg_temp.alarm(), '4 0, ok 5 0 5 24',
  'the selfie is off the card and the alarm is quiet again');
SELECT pg_temp.sent(:gael, 30);
SELECT is(pg_temp.alarm(), 'fail 5 1 30 24', 'one in another country is late as well');
SELECT is(pg_temp.decide(:verifier_rw, :gael, 'not_clear'), 'rejected', 'an officer there says no');
SELECT is(pg_temp.card(:owner, 'RW') || ', ' || pg_temp.alarm(), '0 -, ok 4 0 0 24', 'and that ends it too');
UPDATE public.meet_verifications SET status = 'expired' WHERE user_id = :bola;
SELECT is(pg_temp.card(:owner) || ', ' || pg_temp.alarm(), '3 0, ok 3 0 0 24', 'as closing one without a decision does');

SELECT is(pg_temp.others(:owner), (SELECT said FROM before),
  'and all the while the other queues say what they said at the start');

-- ---------------------------------------------------------------------------------------------
-- 6. The hours are the ones of the other queues, and an erased account
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.sent(:chike, 400);
UPDATE public.remote_config SET value = '500' WHERE key = 'ops.queue_alarm_hours' AND country_code IS NULL;
SELECT is(pg_temp.alarm(), 'ok 3 0 400 500', 'the same setting moves them');
UPDATE public.remote_config SET value = '0' WHERE key = 'ops.queue_alarm_hours' AND country_code IS NULL;
SELECT is(pg_temp.alarm(), 'skipped 3 0 400 0', 'and turns them off');

-- An open child-safety report keeps the attempt and its picture when the account is erased.
SELECT pg_temp.selfie(:hadiza, 'Hadiza');
INSERT INTO public.meet_reports (origin, subject_user_id, subject_kind, subject_id, reason_code, priority,
                                 sla_due_at)
VALUES ('system', :hadiza, 'meet_profile', 'profile-185-h', 'child_safety', 1, now() + interval '2 hours');
SELECT is(pg_temp.card(:owner), '4 400', 'a member with an open report still waits for an answer');
SELECT private.meet_erase_account(:hadiza);
SELECT is((SELECT v.status FROM public.meet_verifications v WHERE v.user_id = :hadiza) || ', '
          || pg_temp.card(:owner) || ', ' || pg_temp.alarm(), 'submitted, 3 400, skipped 3 0 400 0',
  'an erased account does not, though what was sent is still kept for the report');

-- ---------------------------------------------------------------------------------------------
-- 7. What the card leaves out is still on the page, to be decided like any other
-- ---------------------------------------------------------------------------------------------
UPDATE public.remote_config SET value = '24' WHERE key = 'ops.queue_alarm_hours' AND country_code IS NULL;
SELECT pg_temp.run(:owner, format(
  'SELECT public.admin_meet_suspend(''key-185-suspend-002'', %L, NULL, ''ban_evasion'', NULL)', :chike));
SELECT pg_temp.run(:second, (SELECT format('SELECT public.admin_meet_approve_ban(''key-185-ban-000001'', %L)',
  s.approval_id) FROM public.meet_suspensions s WHERE s.user_id = :chike AND s.approval_id IS NOT NULL));
SELECT pg_temp.run(:owner, format(
  'SELECT public.admin_meet_correct_birth_date(''key-185-birth-0003'', %L, ''2012-04-04'', ''ID seen'')', :dayo));
SELECT is(pg_temp.card(:owner) || ', ' || pg_temp.alarm(), '1 0, ok 1 0 0 24',
  'somebody banned for good and somebody turned away are on no card and in no alarm');
SELECT is(pg_temp.page(:moderator), 'Chike, Dayo, Efe, Vero', 'the page lists them all the same');
SELECT is(pg_temp.decide(:moderator, :chike, 'other') || ', ' || pg_temp.decide(:moderator, :dayo, 'other'),
  'rejected, rejected', 'and takes a decision on both');
SELECT is((SELECT string_agg(v.purge_after::date - now()::date || ' days', ', ') FROM public.meet_verifications v
           WHERE v.user_id IN (:chike, :dayo) AND v.status = 'rejected'), '30 days, 30 days',
  'which starts the days until their pictures are deleted');

-- One person who decides alone, and sent one: RB-17 section 1 says what ends it.
UPDATE public.admin_users SET disabled_at = now() WHERE user_id <> :owner;
UPDATE public.meet_verifications SET status = 'expired' WHERE status = 'submitted';
SELECT pg_temp.selfie(:owner, 'Ola');
SELECT pg_temp.sent(:owner, 30);
SELECT is(pg_temp.card(:owner) || ', ' || coalesce(pg_temp.page(:owner), 'nobody') || ', ' || pg_temp.alarm(),
  '0 -, nobody, fail 1 1 30 24', 'their own is on neither their card nor their page, and the alarm counts it');
SELECT is(pg_temp.refused(:owner, format(
    'SELECT public.admin_meet_decide_verification(''key-185-own-000001'', %L, true, NULL)',
    (SELECT v.id FROM public.meet_verifications v WHERE v.user_id = :owner))), 'ERR_PERMISSION_DENIED',
  'and they cannot decide it');

SELECT * FROM finish();
ROLLBACK;
