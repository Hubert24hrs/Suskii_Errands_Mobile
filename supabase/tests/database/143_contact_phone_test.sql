-- Every account gives a phone number Suskii's staff can reach it on (OD-79, 20261221120000). It
-- is typed, sealed, masked on the way back, and read in full only by the SOS desk while an alert
-- is open, by its owner's data export, and by the backfill that brings over the numbers accounts
-- signed in with. Nobody's number is anybody else's business, so no client role touches the table.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(71);

UPDATE public.countries SET status = 'live' WHERE code IN ('NG', 'RW');

INSERT INTO auth.users (id, phone, phone_confirmed_at, email, raw_user_meta_data) VALUES
  -- Made with an e-mail address, the way every account is made now.
  ('c1431111-1111-4111-8111-14301430c0de', NULL, NULL, 'cp-a-143@example.invalid',
   '{"country_code": "NG"}'),
  ('c1433333-3333-4333-8333-14301430c0de', NULL, NULL, 'cp-c-143@example.invalid',
   '{"country_code": "NG"}'),
  ('c1434444-4444-4444-8444-14301430c0de', NULL, NULL, 'cp-d-143@example.invalid', '{}'),  -- support agent, NG
  ('c1437777-7777-4777-8777-14301430c0de', NULL, NULL, 'cp-g-143@example.invalid',
   '{"country_code": "RW"}'),
  -- No country on the profile at all.
  ('c1438888-8888-4888-8888-14301430c0de', NULL, NULL, 'cp-h-143@example.invalid', '{}'),
  ('c1439999-9999-4999-8999-14301430c0de', NULL, NULL, 'cp-s-143@example.invalid', '{}'),  -- super admin
  -- Signed in by phone before phone sign-in was removed: two whose number GoTrue marked confirmed
  -- and one it did not. The first has since given a different number.
  ('c1435555-5555-4555-8555-14301430c0de', '2348000143105', '2025-06-01 09:00:00+00', NULL, '{}'),
  ('c1436666-6666-4666-8666-14301430c0de', '2348000143106', '2026-01-02 03:04:05+00', NULL, '{}'),
  ('c143aaaa-aaaa-4aaa-8aaa-14301430c0de', '2348000143110', NULL, NULL, '{}'),
  -- Opened by staff in the onboarding console (section 10), the way `admin-onboard` leaves it: an
  -- e-mail address, and the number staff typed, marked confirmed though nobody was sent a code.
  ('c143bbbb-bbbb-4bbb-8bbb-14301430c0de', '2348000143111', '2026-12-12 10:00:00+00',
   'cp-o-143@example.invalid', '{"country_code": "NG"}'),
  -- Saves numbers against the daily limit (section 11).
  ('c143cccc-cccc-4ccc-8ccc-14301430c0de', NULL, NULL, 'cp-l-143@example.invalid',
   '{"country_code": "NG"}');
UPDATE public.profiles SET customer_verification = 'verified'
WHERE user_id IN ('c1431111-1111-4111-8111-14301430c0de', 'c1435555-5555-4555-8555-14301430c0de');
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('c1434444-4444-4444-8444-14301430c0de', ARRAY['support_agent']::public.admin_role[], ARRAY['NG']::char(2)[]),
  ('c1439999-9999-4999-8999-14301430c0de', ARRAY['super_admin']::public.admin_role[], NULL);

CREATE TEMP TABLE cp (name text PRIMARY KEY, val jsonb);
CREATE TEMP TABLE st (name text PRIMARY KEY, id uuid);
GRANT ALL ON cp, st TO authenticated, service_role;

CREATE FUNCTION pg_temp.act(p_user text, p_aal text DEFAULT 'aal2') RETURNS void
LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', p_aal)::text, true);
  SELECT NULL::void;
$fn$;

-- ---------------------------------------------------------------------------
-- 1. Who can reach what.
-- ---------------------------------------------------------------------------
SELECT is(
  (SELECT array_agg(r || ':' || priv ORDER BY r, priv)
   FROM unnest(ARRAY['anon', 'authenticated', 'service_role']) r,
        unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES',
                     'TRIGGER']) priv
   WHERE has_table_privilege(r, 'private.contact_phones', priv)),
  NULL, 'no client role, and not service_role, has any privilege on the sealed numbers');
SELECT ok(has_column_privilege('authenticated', 'public.profiles', 'contact_phone_set_at', 'SELECT')
          AND NOT has_column_privilege('authenticated', 'public.profiles', 'contact_phone_set_at',
                                       'UPDATE'),
  'whether there is one is readable with the profile, and no client can write it');
SELECT ok(has_function_privilege('authenticated', 'public.set_contact_phone(text, text)', 'EXECUTE')
          AND has_function_privilege('authenticated', 'public.my_contact_phone()', 'EXECUTE')
          AND NOT has_function_privilege('anon', 'public.set_contact_phone(text, text)', 'EXECUTE')
          AND NOT has_function_privilege('anon', 'public.my_contact_phone()', 'EXECUTE'),
  'giving one and reading it back are for signed-in callers');
SELECT is(
  (SELECT array_agg(r ORDER BY r) FROM unnest(ARRAY['anon', 'authenticated', 'service_role']) r
   WHERE has_function_privilege(r, 'private.backfill_contact_phones()', 'EXECUTE')),
  NULL, 'and the backfill is the database owner''s alone');

SET LOCAL ROLE anon;
SELECT throws_ok($$SELECT public.set_contact_phone('+2348031234567', 'key-143-anon-0000000001')$$,
  '42501', NULL, 'a caller who is not signed in cannot give a number');
SELECT throws_ok($$SELECT public.my_contact_phone()$$,
  '42501', NULL, 'or read one');
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.set_contact_phone('+2348031234567', 'key-143-anon-0000000002')$$,
  '28000', 'ERR_UNAUTHENTICATED', 'and the signed-in role without a user is refused inside');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- 2. An account made with an e-mail address has none, and gives one.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1431111-1111-4111-8111-14301430c0de', 'aal1');
SET LOCAL ROLE authenticated;
SELECT is(public.get_bootstrap() -> 'user' ->> 'has_contact_phone', 'false',
  'an account made with an e-mail address starts with no number, and the app is told so');
SELECT is(public.my_contact_phone(), NULL::jsonb, 'so there is nothing to read back');

SELECT throws_ok($$SELECT public.set_contact_phone('803 123 4567', 'key-143-a-bad-000000001')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a number with neither a + nor a trunk 0 is refused');
SELECT throws_ok($$SELECT public.set_contact_phone('+234 803', 'key-143-a-bad-000000002')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'so is one too short to be a phone number');
SELECT throws_ok($$SELECT public.set_contact_phone('00234 803 123 4567', 'key-143-a-bad-000000003')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'and one dialled from abroad, two zeros first');
SELECT throws_ok($$SELECT public.set_contact_phone(NULL, 'key-143-a-bad-000000004')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'and no number at all');
SELECT throws_ok($$SELECT public.set_contact_phone('+2348031234567', 'short')$$,
  '22023', 'ERR_IDEMPOTENCY_KEY_INVALID', 'a key that is not a key is refused');

INSERT INTO cp VALUES ('a1', public.set_contact_phone('+234 (803) 123-4567', 'key-143-a-set-000000001'));
SELECT is((SELECT val ->> 'masked' FROM cp WHERE name = 'a1'), '+234••••••4567',
  'a number typed with spaces, brackets and dashes is accepted, and only its mask comes back');
SELECT is((SELECT val ->> 'verified' FROM cp WHERE name = 'a1'), 'false',
  'unconfirmed: nothing sends a code yet');
SELECT is(public.get_bootstrap() -> 'user' ->> 'has_contact_phone', 'true',
  'and the app is told the account has one now');
SELECT is(public.my_contact_phone(), (SELECT val FROM cp WHERE name = 'a1'),
  'my_contact_phone reads back exactly what giving it answered');
SELECT is(public.set_contact_phone('+2348031234567', 'key-143-a-set-000000001'),
  (SELECT val FROM cp WHERE name = 'a1'),
  'the same key and the same number, however written, replay the first answer');
SELECT throws_ok($$SELECT public.set_contact_phone('+2348039999999', 'key-143-a-set-000000001')$$,
  'P0001', 'ERR_IDEMPOTENCY_KEY_REUSED', 'the same key with a different number is refused');
SELECT throws_ok(
  $$UPDATE public.profiles SET contact_phone_set_at = NULL
    WHERE user_id = 'c1431111-1111-4111-8111-14301430c0de'$$,
  '42501', NULL, 'the client cannot clear the flag itself');
RESET ROLE;

SELECT ok((SELECT position(convert_to('2348031234567', 'UTF8') IN c.phone_ciphertext) = 0
           FROM private.contact_phones c WHERE c.user_id = 'c1431111-1111-4111-8111-14301430c0de'),
  'what is stored is not the number');
SELECT is((SELECT private.open('contact_phone', c.phone_ciphertext, 'contact_phone:' || c.user_id)
           FROM private.contact_phones c WHERE c.user_id = 'c1431111-1111-4111-8111-14301430c0de'),
  '+2348031234567', 'it opens in E.164, with its own key and its own row');
SELECT ok((SELECT c.phone_blind_index = private.blind_index('contact_phone', '+2348031234567')
                  AND c.phone_masked = '+234••••••4567'
           FROM private.contact_phones c WHERE c.user_id = 'c1431111-1111-4111-8111-14301430c0de'),
  'its index is the keyed one the database computes, and the mask is kept beside it');
SELECT is((SELECT count(*)::int FROM audit.log l
           WHERE l.action = 'profile.contact_phone_set'
             AND l.target_id = 'c1431111-1111-4111-8111-14301430c0de'), 1,
  'giving it is in the audit log once: the replay wrote nothing');

-- ---------------------------------------------------------------------------
-- 3. A national number is completed with the calling code of the caller's own country.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1437777-7777-4777-8777-14301430c0de', 'aal1');
SET LOCAL ROLE authenticated;
SELECT is(public.set_contact_phone('0788 123 456', 'key-143-g-set-000000001') ->> 'masked',
  '+250•••••3456', 'a Rwandan writes the number the Rwandan way');
RESET ROLE;
SELECT is((SELECT private.open('contact_phone', c.phone_ciphertext, 'contact_phone:' || c.user_id)
           FROM private.contact_phones c WHERE c.user_id = 'c1437777-7777-4777-8777-14301430c0de'),
  '+250788123456', 'and it is kept in E.164, the trunk 0 replaced by 250');

SELECT pg_temp.act('c1433333-3333-4333-8333-14301430c0de', 'aal1');
SET LOCAL ROLE authenticated;
SELECT is(public.set_contact_phone('0803-123-4567', 'key-143-c-set-000000001') ->> 'masked',
  '+234••••••4567', 'a Nigerian gives the first account''s number the Nigerian way');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM private.contact_phones c
           WHERE c.phone_blind_index = private.blind_index('contact_phone', '+2348031234567')), 2,
  'and both accounts keep it: a family phone is one number on two accounts');

SELECT pg_temp.act('c1438888-8888-4888-8888-14301430c0de', 'aal1');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.set_contact_phone('0803 123 4567', 'key-143-h-set-000000001')$$,
  '22023', 'ERR_INVALID_ARGUMENT', 'a national number needs a country on the profile to complete it');
SELECT is(public.set_contact_phone('+2348031110000', 'key-143-h-set-000000002') ->> 'masked',
  '+234••••••0000', 'while a number in E.164 needs none');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- 4. A confirmed number stays confirmed while it is the same number.
-- ---------------------------------------------------------------------------
UPDATE private.contact_phones SET verified_at = now() - interval '1 day'
WHERE user_id = 'c1431111-1111-4111-8111-14301430c0de';
SELECT pg_temp.act('c1431111-1111-4111-8111-14301430c0de', 'aal1');
SET LOCAL ROLE authenticated;
SELECT is(public.set_contact_phone('08031234567', 'key-143-a-set-000000002') ->> 'verified', 'true',
  'giving the same number again keeps its confirmation');
SELECT is(public.set_contact_phone('+2348035550000', 'key-143-a-set-000000003') ->> 'verified',
  'false', 'a different number starts unconfirmed');
RESET ROLE;
SELECT is((SELECT c.verified_at FROM private.contact_phones c
           WHERE c.user_id = 'c1431111-1111-4111-8111-14301430c0de'), NULL::timestamptz,
  'and the stored confirmation went with the old number');
SELECT is((SELECT private.open('contact_phone', c.phone_ciphertext, 'contact_phone:' || c.user_id)
           FROM private.contact_phones c WHERE c.user_id = 'c1431111-1111-4111-8111-14301430c0de'),
  '+2348035550000', 'the new number replaced the old one: an account has one');
SELECT is((SELECT l.after FROM audit.log l
           WHERE l.action = 'profile.contact_phone_set'
             AND l.target_id = 'c1431111-1111-4111-8111-14301430c0de'
           ORDER BY l.id DESC LIMIT 1),
  '{"replaced": true, "changed": true, "verified": false}'::jsonb,
  'the audit row says a number was replaced by a different one, and nothing more');
SELECT ok((SELECT bool_and(position('803' IN coalesce(l.before::text, '') || coalesce(l.after::text, ''))
                           = 0
                           AND position('•' IN coalesce(l.before::text, '')
                                               || coalesce(l.after::text, '')) = 0)
           FROM audit.log l WHERE l.action = 'profile.contact_phone_set'),
  'no number, and no mask of one, is ever written into it');

-- ---------------------------------------------------------------------------
-- 5. Each account reads its own, and nobody else's.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1437777-7777-4777-8777-14301430c0de', 'aal1');
SET LOCAL ROLE authenticated;
SELECT is(public.my_contact_phone() ->> 'masked', '+250•••••3456',
  'my_contact_phone answers with the caller''s own number and takes no other');
SELECT throws_ok($$SELECT * FROM private.contact_phones$$, '42501', NULL,
  'and the table itself is out of reach');
RESET ROLE;
SELECT pg_temp.act('c1434444-4444-4444-8444-14301430c0de');
SET LOCAL ROLE authenticated;
SELECT is(public.my_contact_phone(), NULL::jsonb,
  'an account with none gets NULL, staff included, never somebody else''s');
SELECT is((SELECT p.contact_phone_set_at FROM public.profiles p
           WHERE p.user_id = 'c1434444-4444-4444-8444-14301430c0de'), NULL::timestamptz,
  'and its profile says so');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- 6. The SOS desk rings the number the person gave.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1435555-5555-4555-8555-14301430c0de', 'aal1');
SET LOCAL ROLE authenticated;
SELECT is(public.set_contact_phone('+234 800 014 3999', 'key-143-e-set-000000001') ->> 'masked',
  '+234••••••3999', 'somebody who once signed in by phone gives a different number');
INSERT INTO st VALUES ('sos_e', public.raise_sos('key-143-sos-e-0000000001'));
RESET ROLE;
SELECT pg_temp.act('c1431111-1111-4111-8111-14301430c0de', 'aal1');
SET LOCAL ROLE authenticated;
INSERT INTO st VALUES ('sos_a', public.raise_sos('key-143-sos-a-0000000001'));
RESET ROLE;

SELECT pg_temp.act('c1434444-4444-4444-8444-14301430c0de');
SET LOCAL ROLE authenticated;
SELECT is(public.sos_contact_phone((SELECT id FROM st WHERE name = 'sos_e')), '+2348000143999',
  'the desk gets the number the person gave, not the one they once signed in with');
SELECT is(public.sos_contact_phone((SELECT id FROM st WHERE name = 'sos_a')), '+2348035550000',
  'and an account made with an e-mail address now has a number to ring');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM audit.log l
           WHERE l.action = 'sos.contact_phone_read'
             AND l.target_id IN (SELECT id::text FROM st)), 2,
  'each look is still in the audit log');

-- ---------------------------------------------------------------------------
-- 7. Staff find an account by its whole number.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1434444-4444-4444-8444-14301430c0de');
SET LOCAL ROLE authenticated;
SELECT is((SELECT array_agg(s.user_id) FROM public.admin_user_search('+234 803 123 4567') s),
  ARRAY['c1433333-3333-4333-8333-14301430c0de']::uuid[],
  'a support agent finds the account whose number it is now, however it is spaced');
SELECT is((SELECT array_agg(s.user_id) FROM public.admin_user_search('2348035550000') s),
  ARRAY['c1431111-1111-4111-8111-14301430c0de']::uuid[], 'or typed as digits without the +');
SELECT is((SELECT count(*)::int FROM public.admin_user_search('5550000')), 0,
  'but the last digits of a contact number find nobody: a sealed number has no tail to match');
SELECT is((SELECT count(*)::int FROM public.admin_user_search('+250 788 123 456')), 0,
  'and the country scope still holds: a Nigerian desk does not find a Rwandan number');
SELECT is((SELECT array_agg(s.user_id) FROM public.admin_user_search('0143110') s),
  ARRAY['c143aaaa-aaaa-4aaa-8aaa-14301430c0de']::uuid[],
  'the last digits of the number somebody signed in with still confirm their account');
RESET ROLE;
SELECT ok((SELECT bool_and(position('803' IN coalesce(l.after::text, '')) = 0)
           FROM audit.log l WHERE l.action = 'admin.user_search'),
  'every search is recorded by its length, never by the number');

-- ---------------------------------------------------------------------------
-- 8. The onboarding list shows it masked.
-- ---------------------------------------------------------------------------
INSERT INTO public.admin_onboardings (user_id, account_kind, purpose, country_code, onboarded_by)
VALUES ('c1435555-5555-4555-8555-14301430c0de', 'individual', 'customer', 'NG',
        'c1439999-9999-4999-8999-14301430c0de'),
       ('c143aaaa-aaaa-4aaa-8aaa-14301430c0de', 'individual', 'provider', 'NG',
        'c1439999-9999-4999-8999-14301430c0de');
SELECT pg_temp.act('c1439999-9999-4999-8999-14301430c0de');
SET LOCAL ROLE authenticated;
SELECT is((SELECT array_agg(o.phone ORDER BY o.phone) FROM public.admin_onboardings_list() o),
  ARRAY['+234••••••3110', '+234••••••3999'],
  'the onboarding list masks the contact number, or the sign-in number where there is none yet');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- 9. The owner's data export carries it; erasure removes it.
-- ---------------------------------------------------------------------------
SELECT is(private.collect_personal_data('c1431111-1111-4111-8111-14301430c0de')
            -> 'account' ->> 'contact_phone', '+2348035550000',
  'a data export gives the owner their number back, opened');
SELECT ok((private.collect_personal_data('c1431111-1111-4111-8111-14301430c0de') -> 'account')
            ? 'contact_phone_verified_at'
          AND (private.collect_personal_data('c1431111-1111-4111-8111-14301430c0de')
                 -> 'account' ->> 'contact_phone_set_at') IS NOT NULL,
  'with when it was given and whether a code confirmed it');
SELECT is((SELECT count(*)::int
           FROM jsonb_object_keys(private.collect_personal_data('c1431111-1111-4111-8111-14301430c0de'))),
  16, 'still sixteen sections: the number sits inside the account section');

SELECT private.erase_account('c1437777-7777-4777-8777-14301430c0de');
SELECT is((SELECT count(*)::int FROM private.contact_phones
           WHERE user_id = 'c1437777-7777-4777-8777-14301430c0de'), 0,
  'erasing an account deletes its number');
SELECT is((SELECT contact_phone_set_at FROM public.profiles
           WHERE user_id = 'c1437777-7777-4777-8777-14301430c0de'), NULL::timestamptz,
  'and its profile no longer says it has one');

-- ---------------------------------------------------------------------------
-- 10. The backfill: the numbers accounts signed in with become their contact numbers, unconfirmed.
-- ---------------------------------------------------------------------------
INSERT INTO public.admin_onboardings (user_id, account_kind, purpose, country_code, onboarded_by)
VALUES ('c143bbbb-bbbb-4bbb-8bbb-14301430c0de', 'individual', 'provider', 'NG',
        'c1439999-9999-4999-8999-14301430c0de');
SELECT is(private.backfill_contact_phones(), 3,
  'the three accounts with a sign-in number and no contact number get theirs sealed');
SELECT is((SELECT private.open('contact_phone', c.phone_ciphertext, 'contact_phone:' || c.user_id)
           FROM private.contact_phones c WHERE c.user_id = 'c1436666-6666-4666-8666-14301430c0de'),
  '+2348000143106', 'in E.164, sealed like a number given in the app');
SELECT is((SELECT count(*)::int FROM private.contact_phones c
           WHERE c.user_id IN ('c1436666-6666-4666-8666-14301430c0de',
                               'c143aaaa-aaaa-4aaa-8aaa-14301430c0de',
                               'c143bbbb-bbbb-4bbb-8bbb-14301430c0de')
             AND c.verified_at IS NULL), 3,
  'all three unconfirmed, though GoTrue marked two confirmed: its mark does not show a code arrived');
SELECT pg_temp.act('c143bbbb-bbbb-4bbb-8bbb-14301430c0de', 'aal1');
SET LOCAL ROLE authenticated;
SELECT is(public.my_contact_phone() ->> 'verified', 'false',
  'so the account staff opened is not told its number is confirmed');
RESET ROLE;
SELECT ok((SELECT bool_and(p.contact_phone_set_at IS NOT NULL) FROM public.profiles p
           WHERE p.user_id IN ('c1436666-6666-4666-8666-14301430c0de',
                               'c143aaaa-aaaa-4aaa-8aaa-14301430c0de')),
  'their profiles say they have one, so the apps do not ask');
SELECT is((SELECT private.open('contact_phone', c.phone_ciphertext, 'contact_phone:' || c.user_id)
           FROM private.contact_phones c WHERE c.user_id = 'c1435555-5555-4555-8555-14301430c0de'),
  '+2348000143999', 'a number already given is left alone');
SELECT is(private.backfill_contact_phones(), 0, 'and running it again changes nothing');

-- ---------------------------------------------------------------------------
-- 11. Saving one is limited per person per day: every save is an audit row.
-- ---------------------------------------------------------------------------
INSERT INTO public.remote_config (key, value, client_visible)
VALUES ('limits.contact_phone_per_day', '2', false);
SELECT pg_temp.act('c143cccc-cccc-4ccc-8ccc-14301430c0de', 'aal1');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.set_contact_phone('+2348031110001', 'key-143-l-set-000000001')$$,
  'a first save');
SELECT lives_ok($$SELECT public.set_contact_phone('+2348031110002', 'key-143-l-set-000000002')$$,
  'and a second, at a limit of two a day');
SELECT throws_ok($$SELECT public.set_contact_phone('+2348031110003', 'key-143-l-set-000000003')$$,
  'P0001', 'ERR_RATE_LIMITED', 'a third the same day is refused');
SELECT is(public.set_contact_phone('+2348031110001', 'key-143-l-set-000000001') ->> 'masked',
  '+234••••••0001', 'while a replay of an accepted save still answers: it is not another save');
RESET ROLE;
SELECT is((SELECT private.open('contact_phone', c.phone_ciphertext, 'contact_phone:' || c.user_id)
           FROM private.contact_phones c WHERE c.user_id = 'c143cccc-cccc-4ccc-8ccc-14301430c0de'),
  '+2348031110002', 'the refused save changed nothing: the second number is still on file');
SELECT is((SELECT count(*)::int FROM audit.log l
           WHERE l.action = 'profile.contact_phone_set'
             AND l.target_id = 'c143cccc-cccc-4ccc-8ccc-14301430c0de'), 2,
  'and wrote nothing to the audit log');
SELECT is((SELECT count(*)::int FROM private.idempotency_keys k
           WHERE k.user_id = 'c143cccc-cccc-4ccc-8ccc-14301430c0de'
             AND k.key = 'key-143-l-set-000000003'), 0,
  'nor kept its key, so the same key works once the day has passed');

SELECT * FROM finish();
ROLLBACK;
