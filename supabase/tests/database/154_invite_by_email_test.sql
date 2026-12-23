-- C16 and D6 (fix round 2026-12-22, 20261222130500): a business invites people by email address.
-- The person it is for sees and accepts the invitation once that address is confirmed, and nothing
-- the owner can see or read says whether the address has an account, before or after that person
-- has looked.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(68);

INSERT INTO auth.users (id, email, email_confirmed_at) VALUES
  ('f1541111-1111-4111-8111-154154154154', 'owner154@example.test', now()),       -- the owner
  -- The four addresses begin with the same letter, so their masked forms are the same too.
  ('f1542222-2222-4222-8222-154154154154', 'A.Has154@example.test', now()),       -- has an account
  ('f1543333-3333-4333-8333-154154154154', 'a.unproved154@example.test', NULL),   -- never confirmed it
  ('f1544444-4444-4444-8444-154154154154', 'a.member154@example.test', now()),    -- works there already
  ('f1545555-5555-4555-8555-154154154154', 'stranger154@example.test', now()),    -- another provider
  ('f1546666-6666-4666-8666-154154154154', 'abroad154@example.test', now());      -- lives in Rwanda
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified',
       customer_verification = 'verified', display_name = 'Person ' || left(user_id::text, 8)
WHERE user_id::text LIKE 'f154%';
UPDATE public.profiles SET country_code = 'RW'
WHERE user_id = 'f1546666-6666-4666-8666-154154154154';

CREATE TEMP TABLE iv (name text PRIMARY KEY, val text);
GRANT ALL ON iv TO authenticated, service_role;
CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;
CREATE FUNCTION pg_temp.v(p_name text) RETURNS text LANGUAGE sql AS $fn$
  SELECT val FROM iv WHERE name = p_name;
$fn$;
-- Everything the owner can get at: the list in its order, the count, and the table itself.
CREATE FUNCTION pg_temp.owner_view() RETURNS text LANGUAGE sql AS $fn$
  SELECT concat_ws(E'\n',
    (SELECT string_agg(concat_ws('|', m.user_id, m.display_name, m.role, m.status,
              m.verification_status, m.jobs_completed, m.earnings_minor, m.currency),
              E'\n' ORDER BY m.ordinality)
     FROM public.my_organization_members() WITH ORDINALITY m),
    (SELECT 'count ' || o.member_count FROM public.my_organization() o),
    (SELECT string_agg(concat_ws('|', t.user_id, t.role, t.status), E'\n' ORDER BY t.user_id)
     FROM public.organization_members t WHERE t.organization_id = pg_temp.v('org')::uuid));
$fn$;

SELECT pg_temp.act('f1541111-1111-4111-8111-154154154154');
SET LOCAL ROLE authenticated;
INSERT INTO iv VALUES ('org', public.register_organization('key-ie-org-000000001',
  'Email Invite Ltd', 'RC154154')::text);
RESET ROLE;
INSERT INTO public.organization_members (organization_id, user_id, role, status, joined_at)
VALUES (pg_temp.v('org')::uuid, 'f1544444-4444-4444-8444-154154154154', 'dispatcher', 'active', now());

-- ---------------------------------------------------------------------------
-- Who may invite, and what is refused.
-- ---------------------------------------------------------------------------
SELECT ok(NOT has_function_privilege('anon',
  'public.invite_member_by_email(text, uuid, text, public.business_role)', 'EXECUTE'),
  'nobody signed out can invite');
SELECT pg_temp.act('f1545555-5555-4555-8555-154154154154');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.invite_member_by_email('key-ie-stranger-0001', %L,
  'a.has154@example.test', 'worker')$$, pg_temp.v('org')), 'P0001', 'ERR_ORG_ROLE_REQUIRED',
  'a stranger cannot invite into somebody else''s business');
RESET ROLE;
SELECT pg_temp.act('f1544444-4444-4444-8444-154154154154');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.invite_member_by_email('key-ie-dispatcher-01', %L,
  'a.has154@example.test', 'worker')$$, pg_temp.v('org')), 'P0001', 'ERR_ORG_ROLE_REQUIRED',
  'nor a dispatcher of it');
RESET ROLE;

SELECT pg_temp.act('f1541111-1111-4111-8111-154154154154');
SET LOCAL ROLE authenticated;
SELECT throws_ok(format($$SELECT public.invite_member_by_email('key-ie-bad-000000001', %L, %L,
  'worker')$$, pg_temp.v('org'), a.address), '22023', 'ERR_INVALID_ARGUMENT',
  'not an email address: ' || a.what)
FROM (VALUES ('+2348000015401', 'a phone number'), ('somebody', 'a word'), ('a@b', 'no ending'),
             ('two people@example.test', 'a space inside'), ('', 'nothing'), (NULL, 'missing'),
             (repeat('a', 250) || '@example.test', 'longer than an address can be')) a (address, what);
SELECT throws_ok(format($$SELECT public.invite_member_by_email('key-ie-owner-0000001', %L,
  'a.has154@example.test', 'owner')$$, pg_temp.v('org')), '22023', 'ERR_INVALID_ARGUMENT',
  'a business has one owner');
SELECT throws_ok(format($$SELECT public.invite_member_by_email('key-ie-norole-000001', %L,
  'a.has154@example.test', NULL)$$, pg_temp.v('org')), '22023', 'ERR_INVALID_ARGUMENT',
  'an invitation says as what');
SELECT throws_ok(format($$SELECT public.invite_member_by_email('key-ie-self-00000001', %L,
  ' Owner154@Example.test', 'worker')$$, pg_temp.v('org')), '22023', 'ERR_INVALID_ARGUMENT',
  'the owner cannot invite their own address, however they type it');
SELECT is((SELECT member_count FROM public.my_organization()), 2, 'nothing refused was kept');

-- ---------------------------------------------------------------------------
-- Four addresses, one answer.
-- ---------------------------------------------------------------------------
INSERT INTO iv VALUES
  ('table before', (SELECT string_agg(concat_ws('|', t.user_id, t.role, t.status), ',' ORDER BY t.user_id)
                    FROM public.organization_members t WHERE t.organization_id = pg_temp.v('org')::uuid)),
  ('has', public.invite_member_by_email('key-ie-has-000000001', pg_temp.v('org')::uuid,
          'a.has154@example.test', 'worker')::text),
  ('none', public.invite_member_by_email('key-ie-none-00000001', pg_temp.v('org')::uuid,
           'a.nobody154@example.test', 'worker')::text),
  ('unproved', public.invite_member_by_email('key-ie-unproved-0001', pg_temp.v('org')::uuid,
               'a.unproved154@example.test', 'worker')::text),
  ('member', public.invite_member_by_email('key-ie-member-000001', pg_temp.v('org')::uuid,
             'a.member154@example.test', 'worker')::text);
SELECT is((SELECT count(*)::int FROM iv WHERE name IN ('has', 'none', 'unproved', 'member')
             AND val IS NOT NULL
             AND val NOT IN (SELECT user_id::text FROM public.organization_members)
             AND val NOT LIKE 'f154%'), 4,
  'each address gets an invitation id, and none is an account''s id');
SELECT is((SELECT count(DISTINCT (m.display_name, m.role, m.status, m.verification_status,
                                  m.jobs_completed, m.earnings_minor, m.currency))::int
                  || ' of ' || count(*)
           FROM public.my_organization_members() m
           WHERE m.user_id::text IN (SELECT val FROM iv
                                     WHERE name IN ('has', 'none', 'unproved', 'member'))),
  '1 of 4', 'all four are in the list at once under that id, and the four rows are the same row');
SELECT is((SELECT m.display_name || ' ' || m.status || ' ' || m.verification_status
           FROM public.my_organization_members() m WHERE m.user_id = pg_temp.v('has')::uuid),
  'a***@e***.test invited pending', 'which shows a masked address, waiting');
SELECT is((SELECT member_count FROM public.my_organization()), 6, 'the count includes all four');
SELECT is((SELECT string_agg(concat_ws('|', t.user_id, t.role, t.status), ',' ORDER BY t.user_id)
           FROM public.organization_members t WHERE t.organization_id = pg_temp.v('org')::uuid),
  pg_temp.v('table before'),
  'the members table, which the business can read, shows none of them, and the member''s role is '
  || 'as it was');
SELECT is(public.invite_member_by_email('key-ie-has-000000001', pg_temp.v('org')::uuid,
  'a.has154@example.test', 'worker')::text, pg_temp.v('has'), 'a retry is the same invitation');
SELECT throws_ok(format($$SELECT public.invite_member_by_email('key-ie-has-000000001', %L,
  'a.nobody154@example.test', 'worker')$$, pg_temp.v('org')), 'P0001',
  'ERR_IDEMPOTENCY_KEY_REUSED', 'and a key is good for one address');
SELECT is(public.invite_member_by_email('key-ie-none-00000002', pg_temp.v('org')::uuid,
  E'\tA.Nobody154@EXAMPLE.test \n', 'dispatcher')::text, pg_temp.v('none'),
  'the same address typed another way is the same invitation');
SELECT is((SELECT m.role::text || ' ' || (SELECT member_count FROM public.my_organization())
           FROM public.my_organization_members() m WHERE m.user_id = pg_temp.v('none')::uuid),
  'dispatcher 6', 'with the role asked for last');
RESET ROLE;

-- What is kept.
SELECT is((SELECT count(*)::int FROM private.org_email_invitations i
           WHERE i::text ILIKE '%154@%' OR i::text ILIKE '%example%'), 0,
  'the table holds no address');
SELECT is((SELECT count(*)::int FROM private.outbox o
           WHERE o.aggregate_id = pg_temp.v('org') AND o.payload::text ILIKE '%154@%')
          + (SELECT count(*)::int FROM private.idempotency_keys k
             WHERE k.user_id = 'f1541111-1111-4111-8111-154154154154'
               AND k.response::text ILIKE '%154@%'), 0,
  'nor does the event or the stored answer');
SELECT is((SELECT count(DISTINCT (SELECT string_agg(k, ',' ORDER BY k)
                                  FROM jsonb_object_keys(o.payload) k))::int
                  || ' ' || bool_or(o.payload ? 'user_id')
           FROM private.outbox o
           WHERE o.aggregate_id = pg_temp.v('org') AND o.event_type = 'organization.member_invited'),
  '1 false', 'and the event has one shape for every address, with no account in it');
SELECT ok(NOT has_table_privilege('authenticated', 'private.org_email_invitations', 'SELECT')
          AND NOT has_table_privilege('anon', 'private.org_email_invitations', 'SELECT')
          AND NOT has_table_privilege('service_role', 'private.org_email_invitations', 'SELECT'),
  'no API role reads the pending invitations');
SELECT is((SELECT count(*)::int FROM unnest(ARRAY[
             'private.claim_org_email_invitations(uuid)', 'private.org_invitations_for(uuid)',
             'private.normalise_email(text)', 'private.mask_email(text)']) f,
             unnest(ARRAY['anon', 'authenticated']) r
           WHERE has_function_privilege(r, f, 'EXECUTE')), 0, 'or runs the helpers');

-- ---------------------------------------------------------------------------
-- The people look. The owner's view does not move.
-- ---------------------------------------------------------------------------
UPDATE private.org_email_invitations i
SET created_at = now() - (CASE private.org_invitation_id(i.organization_id,
                                 'email:' || encode(i.email_bidx, 'hex'))::text
                            WHEN pg_temp.v('has') THEN interval '4 hours'
                            WHEN pg_temp.v('none') THEN interval '3 hours'
                            WHEN pg_temp.v('unproved') THEN interval '2 hours'
                            ELSE interval '1 hour' END);
SELECT pg_temp.act('f1541111-1111-4111-8111-154154154154');
SET LOCAL ROLE authenticated;
INSERT INTO iv VALUES ('view', pg_temp.owner_view());
RESET ROLE;

SELECT pg_temp.act('f1542222-2222-4222-8222-154154154154');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.organizations), 0,
  'an invited person cannot read the business through the table');
SELECT is((SELECT i.name || ':' || i.role || ':' || (i.invited_at = now() - interval '4 hours')
           FROM public.my_organization_invitations() i), 'Email Invite Ltd:worker:true',
  'the person with the account sees who invited them, as what and when');
SELECT is((SELECT count(*)::int FROM public.my_organization_invitations()), 1,
  'and sees it again the next time');
RESET ROLE;
SELECT pg_temp.act('f1543333-3333-4333-8333-154154154154');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.my_organization_invitations()), 0,
  'an account that never confirmed the address sees nothing');
SELECT throws_ok(format($$SELECT public.accept_organization_invite('key-ie-unproved-acc1', %L)$$,
  pg_temp.v('org')), 'P0001', 'ERR_ORG_NOT_FOUND', 'and cannot accept either');
RESET ROLE;
SELECT pg_temp.act('f1544444-4444-4444-8444-154154154154');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.my_organization_invitations()), 0,
  'somebody already in the business is not invited to it');
SELECT throws_ok(format($$SELECT public.accept_organization_invite('key-ie-member-acc-1', %L)$$,
  pg_temp.v('org')), 'P0001', 'ERR_ORG_NOT_FOUND', 'and cannot take the other role with it');
RESET ROLE;
SELECT pg_temp.act('f1545555-5555-4555-8555-154154154154');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.my_organization_invitations()), 0,
  'a stranger sees nobody''s invitations');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.organization_members
           WHERE organization_id = pg_temp.v('org')::uuid), 2,
  'looking wrote no membership');

SELECT pg_temp.act('f1541111-1111-4111-8111-154154154154');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.owner_view(), pg_temp.v('view'),
  'and to the owner nothing at all has changed: the ids, the order, the count or the table');

-- ---------------------------------------------------------------------------
-- Withdrawing one that has been seen, and sending it again.
-- ---------------------------------------------------------------------------
SELECT ok(public.remove_member(pg_temp.v('org')::uuid, pg_temp.v('has')::uuid),
  'the owner withdraws an invitation by the id in the list');
SELECT is((SELECT member_count FROM public.my_organization()), 5, 'and it is gone');
SELECT throws_ok(format($$SELECT public.remove_member(%L, %L)$$, pg_temp.v('org'), pg_temp.v('has')),
  'P0001', 'ERR_ORG_NOT_FOUND', 'once');
RESET ROLE;
SELECT pg_temp.act('f1542222-2222-4222-8222-154154154154');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.my_organization_invitations()), 0,
  'it is gone for the person who had seen it too');
SELECT throws_ok(format($$SELECT public.accept_organization_invite('key-ie-withdrawn-01', %L)$$,
  pg_temp.v('org')), 'P0001', 'ERR_ORG_NOT_FOUND', 'who can no longer accept it');
RESET ROLE;
SELECT pg_temp.act('f1541111-1111-4111-8111-154154154154');
SET LOCAL ROLE authenticated;
SELECT is(public.invite_member_by_email('key-ie-has-000000002', pg_temp.v('org')::uuid,
  'a.has154@example.test', 'worker')::text, pg_temp.v('has'), 'sent again, it has the same id');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Accepting.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('f1542222-2222-4222-8222-154154154154');
SET LOCAL ROLE authenticated;
SELECT is(public.accept_organization_invite('key-ie-has-accept-01', pg_temp.v('org')::uuid),
  'worker'::public.business_role, 'the person accepts, without looking at the list first');
SELECT is(public.accept_organization_invite('key-ie-has-accept-01', pg_temp.v('org')::uuid),
  'worker'::public.business_role, 'and a retry has the same answer');
RESET ROLE;
SELECT is((SELECT m.role || ' ' || m.status || ' ' || (m.joined_at IS NOT NULL) || ' ' || m.invited_by
           FROM public.organization_members m
           WHERE m.organization_id = pg_temp.v('org')::uuid
             AND m.user_id = 'f1542222-2222-4222-8222-154154154154'),
  'worker active true f1541111-1111-4111-8111-154154154154', 'they are a member');
SELECT is((SELECT pp.organization_id::text FROM public.provider_profiles pp
           WHERE pp.user_id = 'f1542222-2222-4222-8222-154154154154'), pg_temp.v('org'),
  'and work for the business');

-- Somebody with no account when they were invited.
INSERT INTO auth.users (id, email, email_confirmed_at)
VALUES ('f1547777-7777-4777-8777-154154154154', 'a.nobody154@example.test', now());
UPDATE public.profiles SET country_code = 'NG', display_name = 'Nkechi New'
WHERE user_id = 'f1547777-7777-4777-8777-154154154154';
SELECT pg_temp.act('f1547777-7777-4777-8777-154154154154');
SET LOCAL ROLE authenticated;
SELECT is((SELECT name || ':' || role::text FROM public.my_organization_invitations()),
  'Email Invite Ltd:dispatcher', 'somebody who signs up later finds the invitation waiting');
SELECT is(public.accept_organization_invite('key-ie-new-accept-01', pg_temp.v('org')::uuid),
  'dispatcher'::public.business_role, 'and accepts it, in the role shown');
SELECT is((SELECT count(*)::int FROM public.my_organization_invitations()), 0,
  'after which it is not an invitation any more');
RESET ROLE;
SELECT pg_temp.act('f1541111-1111-4111-8111-154154154154');
SET LOCAL ROLE authenticated;
SELECT is((SELECT display_name FROM public.my_organization_members()
           WHERE user_id = 'f1547777-7777-4777-8777-154154154154'), 'Nkechi New',
  'the owner then sees a member, by name and real id');
SELECT is((SELECT member_count FROM public.my_organization()), 6,
  'in place of the invitation, so the count is the same');
RESET ROLE;

-- The address is confirmed at last.
UPDATE auth.users SET email_confirmed_at = now()
WHERE id = 'f1543333-3333-4333-8333-154154154154';
SELECT pg_temp.act('f1543333-3333-4333-8333-154154154154');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.my_organization_invitations()), 1,
  'confirming the address is what shows the invitation');
RESET ROLE;

-- They change their address, and somebody else signs up with the old one.
UPDATE auth.users SET email = 'moved154@example.test'
WHERE id = 'f1543333-3333-4333-8333-154154154154';
INSERT INTO auth.users (id, email, email_confirmed_at)
VALUES ('f1548888-8888-4888-8888-154154154154', 'a.unproved154@example.test', now());
SELECT pg_temp.act('f1548888-8888-4888-8888-154154154154');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.my_organization_invitations()), 0,
  'an invitation somebody has seen is not handed to the next holder of the address');

-- Both of one person's addresses are invited: one business, one line, and the newest role.
SELECT pg_temp.act('f1541111-1111-4111-8111-154154154154');
SELECT isnt(public.invite_member_by_email('key-ie-moved-0000001', pg_temp.v('org')::uuid,
  'moved154@example.test', 'dispatcher')::text, pg_temp.v('unproved'),
  'the new address is another invitation');
SELECT pg_temp.act('f1543333-3333-4333-8333-154154154154');
SELECT is((SELECT string_agg(role::text, ',') FROM public.my_organization_invitations()),
  'dispatcher', 'to the person it is one business, and the newest role');
SELECT is(public.accept_organization_invite('key-ie-moved-accept1', pg_temp.v('org')::uuid),
  'dispatcher'::public.business_role, 'which is the one they get');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM private.org_email_invitations
           WHERE claimed_by = 'f1543333-3333-4333-8333-154154154154'), 0,
  'and both invitations are used up');

-- A member who was removed and is invited back, in another role.
SELECT pg_temp.act('f1541111-1111-4111-8111-154154154154');
SET LOCAL ROLE authenticated;
SELECT ok(public.remove_member(pg_temp.v('org')::uuid, 'f1544444-4444-4444-8444-154154154154'),
  'the owner removes a member');
SELECT pg_temp.act('f1544444-4444-4444-8444-154154154154');
SELECT is((SELECT name || ':' || role::text FROM public.my_organization_invitations()),
  'Email Invite Ltd:worker', 'whose invitation, waiting all along, is now one they can use');
SELECT is(public.accept_organization_invite('key-ie-back-accept-1', pg_temp.v('org')::uuid),
  'worker'::public.business_role, 'and accept');
RESET ROLE;
SELECT is((SELECT m.role || ' ' || m.status FROM public.organization_members m
           WHERE m.organization_id = pg_temp.v('org')::uuid
             AND m.user_id = 'f1544444-4444-4444-8444-154154154154'),
  'worker active', 'so they are back, in the new role');

-- Another country.
SELECT pg_temp.act('f1541111-1111-4111-8111-154154154154');
SET LOCAL ROLE authenticated;
INSERT INTO iv VALUES ('abroad', public.invite_member_by_email('key-ie-abroad-000001',
  pg_temp.v('org')::uuid, 'abroad154@example.test', 'worker')::text);
SELECT pg_temp.act('f1546666-6666-4666-8666-154154154154');
SELECT throws_ok(format($$SELECT public.accept_organization_invite('key-ie-abroad-acc-01', %L)$$,
  pg_temp.v('org')), 'P0001', 'ERR_ORGANIZATION_COUNTRY_MISMATCH',
  'somebody in another country cannot join');
SELECT is((SELECT count(*)::int FROM public.my_organization_invitations()), 1,
  'and keeps the invitation for when they have moved');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Closing accounts.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('f1541111-1111-4111-8111-154154154154');
SET LOCAL ROLE authenticated;
UPDATE iv SET val = pg_temp.owner_view() WHERE name = 'view';
RESET ROLE;
SELECT private.erase_account('f1546666-6666-4666-8666-154154154154');
SELECT is((SELECT i.claimed_by IS NULL FROM private.org_email_invitations i
           WHERE private.org_invitation_id(i.organization_id, 'email:' || encode(i.email_bidx, 'hex'))
                 = pg_temp.v('abroad')::uuid), true,
  'closing the invited account lets go of the invitation');
SELECT pg_temp.act('f1541111-1111-4111-8111-154154154154');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.owner_view(), pg_temp.v('view'), 'and the owner cannot tell');
RESET ROLE;

INSERT INTO private.org_phone_invitations (organization_id, phone_bidx, phone_masked, role, invited_by)
VALUES (pg_temp.v('org')::uuid, private.blind_index('org_invite_phone', '+2348000015499'),
        private.mask_phone('+2348000015499'), 'worker', 'f1541111-1111-4111-8111-154154154154');
SELECT private.erase_account('f1541111-1111-4111-8111-154154154154');
SELECT is((SELECT count(*)::int FROM private.org_email_invitations
           WHERE organization_id = pg_temp.v('org')::uuid)
          + (SELECT count(*)::int FROM private.org_phone_invitations
             WHERE organization_id = pg_temp.v('org')::uuid), 0,
  'closing the inviting account removes the invitations it sent, of both kinds');

SELECT * FROM finish();
ROLLBACK;
