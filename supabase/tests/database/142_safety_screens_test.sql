-- The safety screens say and offer only what works (20261220170000): an SOS records no
-- notification that did not happen, Nigeria's pack lists an emergency number, and the Share live
-- trip buttons sit behind a switch that is off. And an SOS reaches the person who raised it and
-- the staff who work the queue: every one of them hears it live, the desk can ring the person
-- while the alert is open, each look and each change is in the audit log, and only the database
-- sends on the desk's topic. (Staff on the errand itself: 21_safety_test, which has a job.)
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(53);

UPDATE public.countries SET status = 'live' WHERE code IN ('NG', 'RW');

INSERT INTO auth.users (id, phone, email, raw_user_meta_data) VALUES
  ('c1421111-1111-4111-8111-142142142142', '2348000142101', NULL, '{"country_code": "NG"}'),
  ('c1422222-2222-4222-8222-142142142142', '2348000142102', NULL, '{}'),   -- support agent, NG
  ('c1423333-3333-4333-8333-142142142142', '2348000142103', NULL, '{}'),   -- country admin, NG
  ('c1424444-4444-4444-8444-142142142142', '2348000142104', NULL, '{}'),   -- support agent, RW
  ('c1425555-5555-4555-8555-142142142142', '2348000142105', NULL, '{}'),   -- finance officer
  ('c1426666-6666-4666-8666-142142142142', '2348000142106', NULL, '{}'),   -- super admin
  -- Signed up with an e-mail address, so there is no number to give.
  ('c1427777-7777-4777-8777-142142142142', NULL, 'sos-142@example.invalid', '{}');
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id IN ('c1421111-1111-4111-8111-142142142142', 'c1427777-7777-4777-8777-142142142142');
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id::text LIKE 'c142%-142142142142' AND country_code IS NULL;
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('c1422222-2222-4222-8222-142142142142', ARRAY['support_agent']::public.admin_role[], ARRAY['NG']::char(2)[]),
  ('c1423333-3333-4333-8333-142142142142', ARRAY['country_admin']::public.admin_role[], ARRAY['NG']::char(2)[]),
  ('c1424444-4444-4444-8444-142142142142', ARRAY['support_agent']::public.admin_role[], ARRAY['RW']::char(2)[]),
  ('c1425555-5555-4555-8555-142142142142', ARRAY['finance_officer']::public.admin_role[], NULL),
  ('c1426666-6666-4666-8666-142142142142', ARRAY['super_admin']::public.admin_role[], NULL);

-- A partner covering the whole country: the function used to stamp `partner_notified_at` for it.
INSERT INTO public.sos_partners (country_code, name, integration, escalation_phone)
VALUES ('NG', 'Test response partner', 'phone', '+2348000142199');

CREATE TEMP TABLE st (name text PRIMARY KEY, id uuid);
GRANT ALL ON st TO authenticated, service_role;

CREATE FUNCTION pg_temp.act(p_user text, p_aal text DEFAULT 'aal2') RETURNS void
LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', p_aal)::text, true);
  SELECT NULL::void;
$fn$;

-- ---------------------------------------------------------------------------
-- 1. An SOS from somebody with two saved contacts, in a country with a partner on file.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1421111-1111-4111-8111-142142142142', 'aal1');
SET LOCAL ROLE authenticated;
INSERT INTO st VALUES
  ('tc1', public.add_trusted_contact('key-142-contact-00000001', 'Ada', '+2348030001421')),
  ('tc2', public.add_trusted_contact('key-142-contact-00000002', 'Obi', '+2348030001422'));
INSERT INTO st VALUES ('sos', public.raise_sos('key-142-sos-000000000001'));
SELECT is((SELECT status FROM public.sos_incidents WHERE id = (SELECT id FROM st WHERE name = 'sos')),
  'open'::public.sos_status, 'an SOS opens');
SELECT is((SELECT trusted_contacts_notified FROM public.sos_incidents
           WHERE id = (SELECT id FROM st WHERE name = 'sos')), 0,
  'and says no trusted contact was notified, with two saved: nothing sends to them');
RESET ROLE;

SELECT ok((SELECT partner_id IS NOT NULL FROM public.sos_incidents
           WHERE id = (SELECT id FROM st WHERE name = 'sos')),
  'the incident still names the partner that covers the place');
SELECT ok((SELECT partner_notified_at IS NULL FROM public.sos_incidents
           WHERE id = (SELECT id FROM st WHERE name = 'sos')),
  'and does not say the partner was notified: nothing tells one');
SELECT is((SELECT payload ->> 'trusted_contact_count' FROM private.outbox
           WHERE aggregate = 'sos' AND event_type = 'sos.raised'
             AND aggregate_id = (SELECT id::text FROM st WHERE name = 'sos')), '2',
  'the event still counts the saved contacts, for the sender that will reach them');
SELECT ok(
  has_function_privilege('authenticated',
    'public.raise_sos(text, uuid, double precision, double precision)', 'EXECUTE')
  AND NOT has_function_privilege('anon',
    'public.raise_sos(text, uuid, double precision, double precision)', 'EXECUTE'),
  'raise_sos keeps its grants: signed-in users only');
-- With no errand behind it the alert still reaches the raiser's own topic and operations.
SELECT is((SELECT count(*)::int FROM realtime.messages m
           WHERE m.topic = 'user:c1421111-1111-4111-8111-142142142142' AND m.event = 'sos.raised'
             AND m.payload ->> 'incident_id' = (SELECT id::text FROM st WHERE name = 'sos')
             AND m.payload ->> 'status' = 'open'), 1,
  'the raiser''s own topic is told, with the status');
SELECT is((SELECT count(*)::int FROM realtime.messages m
           WHERE m.topic = 'ops:sos' AND m.event = 'sos.raised'
             AND m.payload ->> 'incident_id' = (SELECT id::text FROM st WHERE name = 'sos')), 1,
  'and so is operations');

-- ---------------------------------------------------------------------------
-- 2. Emergency numbers. (The dev seed sets the pack whole, so this reads the seed's copy; a
--    database built from the migrations alone is checked by check_production_reference.sql.)
-- ---------------------------------------------------------------------------
SELECT ok((SELECT config #> '{client,emergency_numbers}'
                  @> '[{"label_key": "emergencyGeneral", "number": "112"}]'::jsonb
           FROM public.countries WHERE code = 'NG'),
  'Nigeria''s pack lists 112');
SELECT is(public.get_bootstrap('NG') #> '{country_pack,client,emergency_numbers}',
  (SELECT config #> '{client,emergency_numbers}' FROM public.countries WHERE code = 'NG'),
  'and the bootstrap hands the app that list');
SELECT is((SELECT count(*)::int FROM public.countries
           WHERE code IN ('NG', 'RW')
             AND jsonb_typeof(config #> '{client,emergency_numbers}') = 'array'
             AND jsonb_array_length(config #> '{client,emergency_numbers}') > 0), 2,
  'both launch countries list at least one emergency number');

-- ---------------------------------------------------------------------------
-- 3. The Share live trip switch.
-- ---------------------------------------------------------------------------
SELECT ok((SELECT NOT enabled AND client_visible FROM public.feature_flags
           WHERE key = 'trip_share' AND country_code IS NULL),
  'the trip_share switch exists, switched off, and is sent to the apps');
SELECT is(public.get_bootstrap('NG') #>> '{feature_flags,trip_share}', 'false',
  'the bootstrap says trip sharing is off');

-- ---------------------------------------------------------------------------
-- 4. `ops:sos` admits everybody who works the SOS queue (owner, 2026-12-20), and nobody else.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1422222-2222-4222-8222-142142142142');
SET LOCAL ROLE authenticated;
SELECT ok((SELECT private.may_join_topic('ops:sos')), 'a support agent in Nigeria joins ops:sos');
RESET ROLE;
SELECT pg_temp.act('c1423333-3333-4333-8333-142142142142');
SET LOCAL ROLE authenticated;
SELECT ok((SELECT private.may_join_topic('ops:sos')), 'so does Nigeria''s country admin');
RESET ROLE;
SELECT pg_temp.act('c1426666-6666-4666-8666-142142142142');
SET LOCAL ROLE authenticated;
SELECT ok((SELECT private.may_join_topic('ops:sos')), 'and a super admin, as before');
RESET ROLE;
-- A topic has no country, so Rwanda's agent hears it too; the row stays behind the policy.
SELECT pg_temp.act('c1424444-4444-4444-8444-142142142142');
SET LOCAL ROLE authenticated;
SELECT ok((SELECT private.may_join_topic('ops:sos')), 'a support agent in Rwanda joins as well');
SELECT is((SELECT count(*)::int FROM public.sos_incidents), 0,
  'but reads no Nigerian alert: the console re-reads through the country scope');
RESET ROLE;
SELECT pg_temp.act('c1425555-5555-4555-8555-142142142142');
SET LOCAL ROLE authenticated;
SELECT ok(NOT (SELECT private.may_join_topic('ops:sos')),
  'a finance officer does not: it is the queue''s roles, not any admin');
RESET ROLE;
SELECT pg_temp.act('c1422222-2222-4222-8222-142142142142', 'aal1');
SET LOCAL ROLE authenticated;
SELECT ok(NOT (SELECT private.may_join_topic('ops:sos')),
  'nor a support agent without a second factor');
RESET ROLE;
SELECT pg_temp.act('c1421111-1111-4111-8111-142142142142', 'aal1');
SET LOCAL ROLE authenticated;
SELECT ok(NOT (SELECT private.may_join_topic('ops:sos')), 'nor the customer who raised it');
SELECT ok((SELECT private.may_join_topic('user:c1421111-1111-4111-8111-142142142142'))
          AND NOT (SELECT private.may_join_topic('user:c1422222-2222-4222-8222-142142142142')),
  'who joins their own user topic and nobody else''s');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- 5. sos_contact_phone: the raiser's number, for staff who can read the alert, while it is open,
--    with a look in the audit log before the answer.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1422222-2222-4222-8222-142142142142');
SET LOCAL ROLE authenticated;
SELECT is(public.sos_contact_phone((SELECT id FROM st WHERE name = 'sos')), '+2348000142101',
  'a support agent in the raiser''s country gets the number, in E.164');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM audit.log l
           WHERE l.action = 'sos.contact_phone_read'
             AND l.target_id = (SELECT id::text FROM st WHERE name = 'sos')
             AND l.actor_id = 'c1422222-2222-4222-8222-142142142142'
             AND l.after ->> 'subject_id' = 'c1421111-1111-4111-8111-142142142142'), 1,
  'and the look is in the audit log, naming whose number it was');
SELECT pg_temp.act('c1423333-3333-4333-8333-142142142142');
SET LOCAL ROLE authenticated;
SELECT is(public.sos_contact_phone((SELECT id FROM st WHERE name = 'sos')), '+2348000142101',
  'Nigeria''s country admin gets it too');
RESET ROLE;
SELECT pg_temp.act('c1426666-6666-4666-8666-142142142142');
SET LOCAL ROLE authenticated;
SELECT is(public.sos_contact_phone((SELECT id FROM st WHERE name = 'sos')), '+2348000142101',
  'and a super admin');
RESET ROLE;
SELECT pg_temp.act('c1424444-4444-4444-8444-142142142142');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.sos_contact_phone(%L)', (SELECT id FROM st WHERE name = 'sos')),
  '42501', 'ERR_PERMISSION_DENIED', 'a support agent for another country does not');
RESET ROLE;
SELECT pg_temp.act('c1425555-5555-4555-8555-142142142142');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.sos_contact_phone(%L)', (SELECT id FROM st WHERE name = 'sos')),
  '42501', 'ERR_PERMISSION_DENIED', 'nor does a finance officer');
RESET ROLE;
SELECT pg_temp.act('c1421111-1111-4111-8111-142142142142', 'aal1');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format('SELECT public.sos_contact_phone(%L)', (SELECT id FROM st WHERE name = 'sos')),
  '42501', 'ERR_PERMISSION_DENIED', 'nor anybody who is not staff, the raiser included');
SELECT throws_ok($$SELECT public.sos_contact_phone('c142ffff-ffff-4fff-8fff-142142142142')$$,
  '42501', 'ERR_PERMISSION_DENIED',
  'and to them an alert that does not exist is refused the same way: nothing to probe');
RESET ROLE;
SELECT pg_temp.act('c1422222-2222-4222-8222-142142142142');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.sos_contact_phone('c142ffff-ffff-4fff-8fff-142142142142')$$,
  'P0001', 'ERR_SOS_NOT_FOUND', 'staff asking about an alert that does not exist are told so');
SELECT throws_ok($$SELECT public.sos_contact_phone(NULL)$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'and an alert must be named');
RESET ROLE;

-- Somebody with no number on file: the answer is NULL, and the look is still recorded.
SELECT pg_temp.act('c1427777-7777-4777-8777-142142142142', 'aal1');
SET LOCAL ROLE authenticated;
INSERT INTO st VALUES ('sos_nophone', public.raise_sos('key-142-sos-nophone-00001'));
RESET ROLE;
SELECT pg_temp.act('c1422222-2222-4222-8222-142142142142');
SET LOCAL ROLE authenticated;
SELECT is(public.sos_contact_phone((SELECT id FROM st WHERE name = 'sos_nophone')), NULL,
  'a raiser with no phone number gives NULL');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM audit.log l
           WHERE l.action = 'sos.contact_phone_read'
             AND l.target_id = (SELECT id::text FROM st WHERE name = 'sos_nophone')), 1,
  'and that look is recorded too');

-- Four looks answered and six refused: only the four are in the log, and no number is in it.
SELECT is((SELECT count(*)::int FROM audit.log l WHERE l.action = 'sos.contact_phone_read'), 4,
  'every answered look is in the audit log, and a refused one writes nothing');
SELECT ok((SELECT bool_and(position('8000142101' IN coalesce(l.before::text, '')
                                    || coalesce(l.after::text, '')
                                    || coalesce(l.reason_code, '')) = 0)
           FROM audit.log l WHERE l.action LIKE 'sos.%'),
  'and the number itself is never written into it');
SELECT ok(
  has_function_privilege('authenticated', 'public.sos_contact_phone(uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.sos_contact_phone(uuid)', 'EXECUTE'),
  'sos_contact_phone is for signed-in callers; the staff check is inside');
SELECT is((SELECT provolatile FROM pg_proc WHERE oid = 'public.sos_contact_phone(uuid)'::regprocedure),
  'v'::"char", 'and it is volatile, because it writes the audit row');

-- ---------------------------------------------------------------------------
-- 6. update_sos_incident: no partner acknowledgement that did not happen, every note kept, every
--    change audited, and the raiser's own topic told.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1422222-2222-4222-8222-142142142142');
SET LOCAL ROLE authenticated;
SELECT is(public.update_sos_incident('key-142-ack-000000000001', (SELECT id FROM st WHERE name = 'sos'),
            'acknowledged', 'Rang the customer, no answer.'),
  'acknowledged'::public.sos_status, 'the desk acknowledges with a note');
SELECT is(public.update_sos_incident('key-142-dsp-000000000001', (SELECT id FROM st WHERE name = 'sos'),
            'dispatched', 'Police called on 112.'),
  'dispatched'::public.sos_status, 'then records that help is moving, with another');
SELECT is(public.update_sos_incident('key-142-dsp-000000000002', (SELECT id FROM st WHERE name = 'sos'),
            'dispatched', '   '),
  'dispatched'::public.sos_status, 'a blank note is no note');
RESET ROLE;
SELECT ok((SELECT partner_ack_at IS NULL FROM public.sos_incidents
           WHERE id = (SELECT id FROM st WHERE name = 'sos')),
  'dispatched does not claim a partner acknowledged: only a partner can, and none did');
SELECT is((SELECT resolution_note FROM public.sos_incidents
           WHERE id = (SELECT id FROM st WHERE name = 'sos')),
  E'Rang the customer, no answer.\nPolice called on 112.',
  'both notes are kept, oldest first, and the blank one added nothing');
SELECT is((SELECT array_agg((l.before ->> 'status') || '>' || (l.after ->> 'status') || ':'
                            || (l.after ->> 'note_added') ORDER BY l.id)
           FROM audit.log l
           WHERE l.action = 'sos.update_incident'
             AND l.target_id = (SELECT id::text FROM st WHERE name = 'sos')),
  ARRAY['open>acknowledged:true', 'acknowledged>dispatched:true', 'dispatched>dispatched:false'],
  'each change is in the audit log: from, to, and whether a note came');
SELECT ok(NOT EXISTS (SELECT 1 FROM audit.log l
                      WHERE l.action = 'sos.update_incident'
                        AND (l.before::text || l.after::text) LIKE '%Police%'),
  'the note''s words stay out of the log, which can never be erased');
SELECT is((SELECT array_agg(m.payload ->> 'status' ORDER BY m.payload ->> 'status')
           FROM realtime.messages m
           WHERE m.topic = 'user:c1421111-1111-4111-8111-142142142142' AND m.event = 'sos.updated'
             AND m.payload ->> 'incident_id' = (SELECT id::text FROM st WHERE name = 'sos')),
  ARRAY['acknowledged', 'dispatched', 'dispatched'],
  'the raiser''s own topic hears every change');

-- Closed, the number is no longer given.
SELECT pg_temp.act('c1422222-2222-4222-8222-142142142142');
SET LOCAL ROLE authenticated;
SELECT is(public.update_sos_incident('key-142-res-000000000001', (SELECT id FROM st WHERE name = 'sos'),
            'resolved', 'Customer safe at home.'),
  'resolved'::public.sos_status, 'the desk resolves it');
SELECT throws_ok(format('SELECT public.sos_contact_phone(%L)', (SELECT id FROM st WHERE name = 'sos')),
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'and once it is closed the number is not given');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM audit.log l WHERE l.action = 'sos.contact_phone_read'), 4,
  'nor is that refusal written down as a look');

-- ---------------------------------------------------------------------------
-- 7. What `ops:sos` carried, all of it, raised and updated alike: the alert's id and nothing
--    else. A desk member on the errand hears the topic too and would recognise the errand, and a
--    country or a status would tell them that the alert they cannot read is theirs.
-- ---------------------------------------------------------------------------
SELECT is((SELECT array_agg(DISTINCT k ORDER BY k)
           FROM realtime.messages m, LATERAL jsonb_object_keys(m.payload - 'id') k
           WHERE m.topic = 'ops:sos'),
  ARRAY['incident_id'],
  'ops:sos carries the alert''s id alone: no person, place, errand, country or status');

-- ---------------------------------------------------------------------------
-- 8. Only the database speaks on `ops:sos`. The whole desk hears it, so a desk member who could
--    send there could put a forged alert in front of every desk. Each insert names `extension`, as
--    Realtime does: the hosted column has no default (the local shim's does), so a row without it
--    fails NOT NULL after the policy has passed it.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.on_topic(p_topic text) RETURNS void
LANGUAGE sql AS $fn$
  SELECT set_config('realtime.topic', p_topic, true);
  SELECT NULL::void;
$fn$;

SELECT pg_temp.act('c1422222-2222-4222-8222-142142142142');
SELECT pg_temp.on_topic('ops:sos');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$INSERT INTO realtime.messages (topic, event, payload, private, extension)
                   VALUES ('ops:sos', 'sos.raised',
                           '{"incident_id": "c142ffff-ffff-4fff-8fff-142142142142"}', true, 'broadcast')$$,
  '42501', NULL, 'a support agent who hears ops:sos cannot send on it');
RESET ROLE;
SELECT pg_temp.act('c1426666-6666-4666-8666-142142142142');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$INSERT INTO realtime.messages (topic, event, payload, private, extension)
                   VALUES ('ops:sos', 'sos.updated',
                           '{"incident_id": "c142ffff-ffff-4fff-8fff-142142142142"}', true, 'broadcast')$$,
  '42501', NULL, 'nor can a super admin');
RESET ROLE;
SELECT pg_temp.on_topic('user:c1426666-6666-4666-8666-142142142142');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$INSERT INTO realtime.messages (topic, event, payload, private, extension)
                  VALUES ('user:c1426666-6666-4666-8666-142142142142', 'ping', '{}', true, 'broadcast')$$,
  'while a topic one may join still takes what one sends, as before');
RESET ROLE;
SELECT pg_temp.on_topic('');

SELECT * FROM finish();
ROLLBACK;
