-- B11 (20261222120510): what waits for staff, on the dashboard and behind `health?scope=queues`.
-- Which numbers each role gets, what counts as waiting and since when, what is never late, and that
-- the alarm says nothing about anybody. The queues are filled through the functions that fill them
-- where those are short; ages are then written into the rows, because one transaction has one clock.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(52);

-- The count for reports about people is replaced, and two columns are added, by the migration that
-- builds their page. Both states are tested, whichever of them this database is in.
ALTER TABLE public.reports ADD COLUMN IF NOT EXISTS case_id uuid;
ALTER TABLE public.reports ADD COLUMN IF NOT EXISTS escalated_at timestamptz;
DROP FUNCTION IF EXISTS private.user_reports_waiting(char);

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
-- Tickets, ID checks, withdrawals, exports, reports, Meet. A dash is "not for you", which is not 0.
CREATE FUNCTION pg_temp.cards(p_by text, p_country text DEFAULT 'NG') RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.run(p_by, format($q$
    SELECT concat_ws(' ', coalesce(o.tickets_waiting::text, '-'), coalesce(o.kyc_waiting::text, '-'),
                     coalesce(o.withdrawals_waiting::text, '-'), coalesce(o.exports_waiting::text, '-'),
                     coalesce(o.reports_waiting::text, '-'), coalesce(o.meet_reports_waiting::text, '-'))
    FROM public.admin_overview() o WHERE o.country_code = %L$q$, p_country));
$fn$;
-- Status, waiting, late, hours of the oldest, hours allowed.
CREATE FUNCTION pg_temp.queue(p_queue text) RETURNS text LANGUAGE sql AS $fn$
  SELECT concat_ws(' ', c ->> 'status', c ->> 'waiting', c ->> 'late', coalesce(c ->> 'oldest_hours', '-'),
                   c ->> 'after_hours')
  FROM (SELECT public.get_queue_alarm() #> ARRAY['checks', p_queue]) x (c);
$fn$;
CREATE FUNCTION pg_temp.put(p_key text, p_value text) RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO public.remote_config (key, country_code, value, client_visible)
  VALUES (p_key, NULL, p_value::jsonb, false)
  ON CONFLICT (key, country_code) DO UPDATE SET value = EXCLUDED.value;
$fn$;
CREATE FUNCTION pg_temp.ago(p_hours integer) RETURNS timestamptz LANGUAGE sql AS $fn$
  SELECT now() - make_interval(hours => p_hours);
$fn$;

SELECT is((SELECT rc.value FROM public.remote_config rc
           WHERE rc.key = 'ops.export_alarm_hours' AND rc.country_code IS NULL), '192'::jsonb,
          'a copy of somebody''s data has eight days (20261222150400)');
-- Without it, so that the rest shows what the general hours do.
DELETE FROM public.remote_config WHERE key = 'ops.export_alarm_hours';

\set customer '''e14c0001-0000-4000-8000-000000000001'''
\set provider '''e14c0002-0000-4000-8000-000000000002'''
\set rwandan '''e14c0003-0000-4000-8000-000000000003'''
\set nowhere '''e14c0004-0000-4000-8000-000000000004'''
\set owner '''e14c0010-0000-4000-8000-000000000010'''
\set support '''e14c0011-0000-4000-8000-000000000011'''
\set verifier '''e14c0012-0000-4000-8000-000000000012'''
\set finance '''e14c0013-0000-4000-8000-000000000013'''
\set disputes '''e14c0014-0000-4000-8000-000000000014'''
\set country '''e14c0015-0000-4000-8000-000000000015'''
\set meet '''e14c0016-0000-4000-8000-000000000016'''
\set support_rw '''e14c0017-0000-4000-8000-000000000017'''

INSERT INTO auth.users (id, email, raw_user_meta_data)
SELECT ('e14c00' || n || '-0000-4000-8000-0000000000' || n)::uuid, 'queues149-' || n || '@example.test',
       '{"country_code": "NG"}'
FROM unnest(ARRAY['01', '02', '03', '04', '10', '11', '12', '13', '14', '15', '16', '17']) n;
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'e14c00%';
UPDATE public.profiles SET country_code = 'RW' WHERE user_id = :rwandan;
UPDATE public.profiles SET country_code = NULL WHERE user_id = :nowhere;
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  (:owner, ARRAY['super_admin']::public.admin_role[], NULL),
  (:support, ARRAY['support_agent']::public.admin_role[], ARRAY['NG']::char(2)[]),
  (:verifier, ARRAY['verification_officer']::public.admin_role[], ARRAY['NG']::char(2)[]),
  (:finance, ARRAY['finance_officer']::public.admin_role[], ARRAY['NG']::char(2)[]),
  (:disputes, ARRAY['dispute_officer']::public.admin_role[], ARRAY['NG']::char(2)[]),
  (:country, ARRAY['country_admin']::public.admin_role[], ARRAY['NG']::char(2)[]),
  (:meet, ARRAY['support_agent', 'meet_moderator']::public.admin_role[], ARRAY['NG']::char(2)[]),
  (:support_rw, ARRAY['support_agent']::public.admin_role[], ARRAY['RW']::char(2)[]);

-- ---------------------------------------------------------------------------------------------
-- 1. Surface, and nothing waiting
-- ---------------------------------------------------------------------------------------------
SELECT ok(NOT has_function_privilege('anon', 'public.get_queue_alarm()', 'EXECUTE')
          AND NOT has_function_privilege('authenticated', 'public.get_queue_alarm()', 'EXECUTE')
          AND has_function_privilege('service_role', 'public.get_queue_alarm()', 'EXECUTE'),
  'only the service role (the health function) reads the queue alarm');
SELECT ok(NOT has_function_privilege('anon', 'public.admin_overview()', 'EXECUTE')
          AND has_function_privilege('authenticated', 'public.admin_overview()', 'EXECUTE')
          AND NOT has_function_privilege('authenticated', 'private.staff_queue_items()', 'EXECUTE')
          AND NOT has_function_privilege('authenticated', 'private.report_page_waiting(char)', 'EXECUTE')
          AND NOT has_function_privilege('authenticated', 'private.may_work_queue(text)', 'EXECUTE'),
  'the dashboard keeps its grants, and what it reads is nobody''s to call');
SELECT is((SELECT rc.value #>> '{}' || ' ' || rc.client_visible::text FROM public.remote_config rc
           WHERE rc.key = 'ops.queue_alarm_hours' AND rc.country_code IS NULL), '24 false',
  'a day, server-only, tunable without a release');
SELECT is(pg_temp.cards(:owner), '0 0 0 0 0 0', 'with nothing to do every card is zero');
SELECT is((public.get_queue_alarm() ->> 'status') || ' '
          || (SELECT string_agg(k || ' ' || pg_temp.queue(k), ', ' ORDER BY k)
              FROM jsonb_object_keys(public.get_queue_alarm() -> 'checks') k),
  'ok exports ok 0 0 - 24, id_checks ok 0 0 - 24, meet_reports ok 0 0 - 24, meet_selfies ok 0 0 - 24, '
    || 'reports ok 0 0 - 24, tickets ok 0 0 - 24, withdrawals ok 0 0 - 24',
  'and the alarm reads seven queues and is quiet');

-- ---------------------------------------------------------------------------------------------
-- 2. One of each
-- ---------------------------------------------------------------------------------------------
CREATE TEMP TABLE made (name text PRIMARY KEY, id uuid);
INSERT INTO made
SELECT 'ticket', pg_temp.run(:customer,
  $$SELECT public.open_ticket('key-149q-ticket-1', 'payment', 'Where is my money?')$$, 'aal1')::uuid;
SELECT is(pg_temp.cards(:owner), '1 0 0 0 0 0', 'a ticket');

-- An ID check, a business and somebody else's answered step: the Verification page lists two of them.
INSERT INTO kyc.kyc_steps (user_id, kind, status, submitted_at) VALUES
  (:provider, 'id_document_capture', 'in_review', now()),
  (:provider, 'address', 'verified', now());
INSERT INTO public.organizations (id, legal_name, country_code, registration_number_ciphertext,
                                  registration_blind_index, created_by, verification_status)
VALUES ('e14cb000-0000-4000-8000-000000000001', 'Queue Logistics', 'NG', '\x01', '\x149c01', :provider, 'unverified'),
       ('e14cb000-0000-4000-8000-000000000002', 'Known Logistics', 'NG', '\x01', '\x149c02', :provider, 'verified');
SELECT is(pg_temp.cards(:owner), '1 2 0 0 0 0', 'an ID check and a business to check, on one page');

-- What a withdrawal needs is 42's and 99's to prove; here it only has to be there.
INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext, account_blind_index,
                                    account_masked, institution_code, institution_name, holder_name, verified_at)
VALUES ('e14ca000-0000-4000-8000-000000000001', :provider, 'NG', 'bank', '\x01', '\x149ca1', '****0001', '058',
        'Test Bank', 'Provider', now());
ALTER TABLE public.withdrawals DISABLE TRIGGER USER;
INSERT INTO public.withdrawals (id, user_id, source_account, payout_account_id, amount_minor, currency, status)
VALUES ('e14cd000-0000-4000-8000-000000000001', :provider, 'provider_earnings', 'e14ca000-0000-4000-8000-000000000001',
        5000000, 'NGN', 'awaiting_approval'),
       ('e14cd000-0000-4000-8000-000000000002', :provider, 'provider_earnings', 'e14ca000-0000-4000-8000-000000000001',
        5000000, 'NGN', 'approved');
ALTER TABLE public.withdrawals ENABLE TRIGGER USER;
SELECT is(pg_temp.cards(:owner), '1 2 1 0 0 0', 'a withdrawal nobody has approved');

SELECT pg_temp.run(:customer, $$SELECT public.request_data_export('key-149q-export-1')$$, 'aal1');
SELECT is(pg_temp.cards(:owner), '1 2 1 1 0 0', 'a copy of somebody''s data');

INSERT INTO made
SELECT 'report', pg_temp.run(:customer,
  $$SELECT public.report_user('key-149q-report-1', 'harassment', 'e14c0002-0000-4000-8000-000000000002', NULL, 'Shouted.')$$,
  'aal1')::uuid;
SELECT is(pg_temp.cards(:owner), '1 2 1 1 1 0', 'a report about a person');

-- Meet: a report on a held photo is one thing to do, a held photo nobody reported is another.
INSERT INTO public.moderation_cases (id, subject_kind, subject_id, author_id, action, source) VALUES
  ('e14ce000-0000-4000-8000-000000000001', 'meet_photo', 'photo-149-1', :provider, 'hold', 'report'),
  ('e14ce000-0000-4000-8000-000000000002', 'meet_photo', 'photo-149-2', :provider, 'hold', 'rules'),
  ('e14ce000-0000-4000-8000-000000000003', 'meetup', 'e14cf000-0000-4000-8000-000000000009', :provider, 'hold', 'rules');
INSERT INTO public.meet_reports (id, origin, reporter_user_id, subject_user_id, subject_kind, subject_id, reason_code,
                                 priority, sla_due_at, case_id)
VALUES ('e14cf000-0000-4000-8000-000000000001', 'system', NULL, :provider, 'meet_photo', 'photo-149-1', 'spam', 3,
        now() + interval '24 hours', 'e14ce000-0000-4000-8000-000000000001');
SELECT is(pg_temp.cards(:owner), '1 2 1 1 1 2', 'a Meet report with its photo is one, a held Meet photo another');
UPDATE public.meet_reports SET status = 'escalated' WHERE id = 'e14cf000-0000-4000-8000-000000000001';
SELECT is(pg_temp.cards(:owner), '1 2 1 1 1 2', 'an escalated one still waits, for a super admin');
UPDATE public.meet_reports SET status = 'dismissed', resolved_at = now() WHERE id = 'e14cf000-0000-4000-8000-000000000001';
SELECT is(pg_temp.cards(:owner), '1 2 1 1 1 2', 'with its report closed the photo still needs its decision');
UPDATE public.meet_reports SET status = 'reviewing', resolved_at = NULL WHERE id = 'e14cf000-0000-4000-8000-000000000001';

-- ---------------------------------------------------------------------------------------------
-- 3. Whose numbers they are
-- ---------------------------------------------------------------------------------------------
SELECT is(pg_temp.cards(:support), '1 - - - 1 -', 'support: tickets and reports');
SELECT is(pg_temp.cards(:verifier), '- 2 - - - -', 'a verification officer: ID and business checks');
SELECT is(pg_temp.cards(:finance), '- - 1 - - -', 'finance: withdrawals');
SELECT is(pg_temp.cards(:disputes), '- - - - - -', 'a dispute officer: none of them');
SELECT is(pg_temp.cards(:country), '1 2 - - 1 -', 'a country admin: support''s and the verification officer''s');
SELECT is(pg_temp.cards(:meet), '1 - - - 1 2', 'a Meet moderator: Meet''s, beside those of any other role');
SELECT is(pg_temp.cards(:support_rw, 'NG') IS NULL, true, 'another country''s support has no row for this one');
SELECT is(pg_temp.cards(:support_rw, 'RW') || ', ' || pg_temp.cards(:owner, 'RW'), '0 - - - 0 -, 0 0 0 0 0 0',
  'and nothing of this one in its own');

-- Nobody decides about themselves, so nobody is told that their own item waits for them.
INSERT INTO kyc.kyc_steps (user_id, kind, status, submitted_at) VALUES (:verifier, 'id_document_capture', 'in_review', now());
INSERT INTO public.meet_reports (origin, subject_user_id, subject_kind, subject_id, reason_code, priority, sla_due_at)
VALUES ('system', :meet, 'meet_profile', 'profile-149', 'spam', 3, now() + interval '24 hours');
INSERT INTO public.moderation_cases (subject_kind, subject_id, author_id, action) VALUES ('meet_prompt', 'prompt-149', :meet, 'hold');
SELECT pg_temp.run(:provider,
  $$SELECT public.report_user('key-149q-report-2', 'harassment', 'e14c0011-0000-4000-8000-000000000011', NULL, 'Rude too.')$$, 'aal1');
SELECT is(pg_temp.cards(:verifier) || ', ' || pg_temp.cards(:support) || ', ' || pg_temp.cards(:meet),
  '- 2 - - - -, 1 - - - 1 -, 1 - - - 2 2', 'each of them sees the others'' and not their own');
SELECT is(pg_temp.cards(:owner), '1 3 1 1 2 4', 'a super admin sees them all');

-- Somebody who signed up with an account that gave no country is on no country's row.
INSERT INTO made
SELECT 'nowhere', pg_temp.run(:nowhere,
  $$SELECT public.open_ticket('key-149q-ticket-2', 'account', 'I cannot finish signing up.')$$, 'aal1')::uuid;
SELECT is(pg_temp.cards(:owner) || ' / ' || pg_temp.queue('tickets'), '1 3 1 1 2 4 / ok 2 0 0 24',
  'a ticket from no country is on no card, and the alarm counts it');

-- ---------------------------------------------------------------------------------------------
-- 4. Late
-- ---------------------------------------------------------------------------------------------
SELECT is(public.get_queue_alarm() ->> 'status', 'ok', 'work from today pages nobody');
UPDATE public.ticket_messages SET created_at = pg_temp.ago(23) WHERE ticket_id = (SELECT id FROM made WHERE name = 'ticket');
UPDATE kyc.kyc_steps SET submitted_at = pg_temp.ago(23) WHERE user_id = :provider AND status = 'in_review';
UPDATE public.withdrawals SET created_at = pg_temp.ago(23) WHERE status = 'awaiting_approval';
UPDATE public.data_export_requests SET requested_at = pg_temp.ago(23) WHERE user_id = :customer;
UPDATE public.reports SET created_at = pg_temp.ago(23) WHERE id = (SELECT id FROM made WHERE name = 'report');
UPDATE public.meet_reports SET created_at = pg_temp.ago(23) WHERE id = 'e14cf000-0000-4000-8000-000000000001';
SELECT is(public.get_queue_alarm() ->> 'status', 'ok', 'nor does work from yesterday');
SELECT is(pg_temp.queue('tickets'), 'ok 2 0 23 24', 'though the body says how long the oldest has waited');

UPDATE public.ticket_messages SET created_at = pg_temp.ago(25) WHERE ticket_id = (SELECT id FROM made WHERE name = 'ticket');
SELECT is((public.get_queue_alarm() ->> 'status') || ', ' || pg_temp.queue('tickets'), 'fail, fail 2 1 25 24',
  'a ticket nobody has answered for a day pages');
UPDATE kyc.kyc_steps SET submitted_at = pg_temp.ago(25) WHERE user_id = :provider AND status = 'in_review';
SELECT is(pg_temp.queue('id_checks'), 'fail 3 1 25 24', 'an ID check does');
UPDATE kyc.kyc_steps SET submitted_at = now() WHERE user_id = :provider AND status = 'in_review';
UPDATE public.organizations SET created_at = pg_temp.ago(49) WHERE legal_name IN ('Queue Logistics', 'Known Logistics');
SELECT is(pg_temp.queue('id_checks'), 'fail 3 1 49 24', 'a business to check does, and one that was checked does not');
UPDATE public.withdrawals SET created_at = pg_temp.ago(25);
SELECT is(pg_temp.queue('withdrawals'), 'fail 1 1 25 24', 'a withdrawal does, and one on its way does not');
UPDATE public.data_export_requests SET requested_at = pg_temp.ago(25) WHERE user_id = :customer;
SELECT is(pg_temp.queue('exports'), 'fail 1 1 25 24', 'a copy of somebody''s data does');
UPDATE public.reports SET created_at = pg_temp.ago(25) WHERE id = (SELECT id FROM made WHERE name = 'report');
SELECT is(pg_temp.queue('reports'), 'fail 2 1 25 24', 'a report about a person does');
UPDATE public.meet_reports SET created_at = pg_temp.ago(25) WHERE id = 'e14cf000-0000-4000-8000-000000000001';
SELECT is(pg_temp.queue('meet_reports'), 'fail 2 1 25 24', 'and so does a Meet report that somebody took and left');
UPDATE public.moderation_cases SET created_at = pg_temp.ago(400);
SELECT is(pg_temp.queue('meet_reports') || ', ' || pg_temp.queue('reports'), 'fail 2 1 25 24, fail 2 1 25 24',
  'held content nobody reported has its own clock and is not counted here');
SELECT unalike(public.get_queue_alarm()::text, '%e14c%', 'the alarm says how many and how long, never who');

-- An escalated report is a super admin's, and may have to stay open for as long as it takes.
UPDATE public.meet_reports SET status = 'escalated' WHERE id = 'e14cf000-0000-4000-8000-000000000001';
SELECT is(pg_temp.queue('meet_reports'), 'ok 2 0 0 24', 'an escalated Meet report waits and never pages');
UPDATE public.reports SET escalated_at = now() WHERE id = (SELECT id FROM made WHERE name = 'report');
SELECT is(pg_temp.queue('reports'), 'ok 2 0 0 24', 'nor does one about a person');
-- Not reachable through one report alone: the second is put on the first one's case.
ALTER TABLE public.reports DISABLE TRIGGER USER;
UPDATE public.reports SET case_id = 'e14ce000-0000-4000-8000-000000000003', created_at = pg_temp.ago(30)
WHERE reporter_id IN (:customer, :provider);
ALTER TABLE public.reports ENABLE TRIGGER USER;
SELECT is(pg_temp.queue('reports'), 'ok 2 0 - 24', 'nor another report on the case that was escalated');
UPDATE public.reports SET escalated_at = NULL WHERE escalated_at IS NOT NULL;
SELECT is(pg_temp.queue('reports'), 'fail 2 2 30 24', 'which are late when nobody has escalated it');

-- ---------------------------------------------------------------------------------------------
-- 5. Since when a ticket waits: the first message nobody has answered
-- ---------------------------------------------------------------------------------------------
CREATE FUNCTION pg_temp.say(p_by text, p_n text, p_internal text DEFAULT 'false') RETURNS void LANGUAGE sql AS $fn$
  SELECT pg_temp.run(p_by, format('SELECT public.reply_to_ticket(%L, %L, %L, %s)', 'key-149q-message-' || p_n,
    (SELECT m.id FROM made m WHERE m.name = 'ticket'), 'Message ' || p_n, p_internal));
$fn$;
DELETE FROM public.support_tickets WHERE id = (SELECT id FROM made WHERE name = 'nowhere');
SELECT pg_temp.say(:customer, '1');
SELECT is(pg_temp.queue('tickets'), 'fail 1 1 25 24', 'a reminder from the customer does not start it again');
SELECT pg_temp.say(:support, '2', 'true');
SELECT pg_temp.run(:support, format('SELECT public.update_ticket(%L, %L, NULL, %L, 2::smallint)', 'key-149q-ticket-taken',
  (SELECT id FROM made WHERE name = 'ticket'), :support));
SELECT is(pg_temp.queue('tickets'), 'fail 1 1 25 24', 'nor does a note to a colleague, or taking the ticket');
SELECT pg_temp.say(:support, '3');
SELECT is(pg_temp.queue('tickets') || ', ' || pg_temp.cards(:support), 'ok 0 0 - 24, 0 - - - 1 -',
  'an answer ends it');
SELECT pg_temp.say(:customer, '4');
SELECT is(pg_temp.queue('tickets') || ', ' || pg_temp.cards(:support), 'ok 1 0 0 24, 1 - - - 1 -',
  'the customer''s next message starts a new wait');
UPDATE public.ticket_messages SET created_at = pg_temp.ago(26) WHERE body = 'Message 4';
SELECT is(pg_temp.queue('tickets'), 'fail 1 1 26 24', 'which counts from that message, not from the first');

-- ---------------------------------------------------------------------------------------------
-- 6. The setting
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.put('ops.queue_alarm_hours', '30');
SELECT is(pg_temp.queue('tickets') || ', ' || pg_temp.queue('exports'), 'ok 1 0 26 30, ok 1 0 25 30',
  'the hours are configuration');
SELECT pg_temp.put('ops.export_alarm_hours', '20');
SELECT is(pg_temp.queue('tickets') || ', ' || pg_temp.queue('exports'), 'ok 1 0 26 30, fail 1 1 25 20',
  'the copies of data can have hours of their own');
SELECT pg_temp.put('ops.queue_alarm_hours', '0');
SELECT is(pg_temp.queue('tickets') || ', ' || pg_temp.queue('exports'), 'skipped 1 0 26 0, fail 1 1 25 20',
  '0 turns the others off');
SELECT pg_temp.put('ops.export_alarm_hours', '0');
SELECT is((public.get_queue_alarm() ->> 'status') || ', ' || pg_temp.queue('exports'), 'ok, skipped 1 0 25 0',
  'and these too, and then nothing pages');

-- ---------------------------------------------------------------------------------------------
-- 7. With the page for reports about people, its own count is the card's
-- ---------------------------------------------------------------------------------------------
SELECT is(pg_temp.cards(:owner), '1 3 1 1 2 4', 'until then the open reports are counted');
CREATE FUNCTION private.user_reports_waiting(p_country char(2)) RETURNS integer LANGUAGE sql STABLE
SET search_path = '' AS $fn$ SELECT CASE p_country WHEN 'NG' THEN 41 ELSE 7 END $fn$;
SELECT is(pg_temp.cards(:owner) || ', ' || pg_temp.cards(:support_rw, 'RW') || ', ' || pg_temp.cards(:finance),
  '1 3 1 1 41 4, 0 - - - 7 -, - - 1 - - -', 'then that count is used, for the same people');

SELECT * FROM finish();
ROLLBACK;
