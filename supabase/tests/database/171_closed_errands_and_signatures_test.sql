-- The three rules of 20261222150100: a customer is told when their errand closes with nobody on it,
-- whoever signed a settings change first may still refuse it, and MoMo is a money app in Rwanda.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(26);

INSERT INTO auth.users (id, phone) VALUES
  ('e7111111-1111-4111-8111-171171171171', '2348000017101'),   -- customer
  ('e7122222-2222-4222-8222-171171171171', '2348000017102'),   -- super admin, proposes
  ('e7133333-3333-4333-8333-171171171171', '2348000017103'),   -- super admin, signs first
  ('e7144444-4444-4444-8444-171171171171', '2348000017104');   -- super admin, signs second
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'e71%-171171171171';
INSERT INTO public.admin_users (user_id, roles)
SELECT id, ARRAY['super_admin']::public.admin_role[] FROM auth.users
WHERE id::text LIKE 'e71%-171171171171' AND id <> 'e7111111-1111-4111-8111-171171171171';

CREATE TEMP TABLE ids (name text PRIMARY KEY, id uuid);
GRANT ALL ON ids TO authenticated;
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT id FROM ids WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
      'amr', jsonb_build_array(jsonb_build_object('method', 'totp',
               'timestamp', extract(epoch FROM now())::bigint)))::text, true);
  SELECT NULL::void;
$fn$;

-- ---------------------------------------------------------------------------
-- An errand closes and its customer hears of it, once.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('e7111111-1111-4111-8111-171171171171');
SET LOCAL ROLE authenticated;
INSERT INTO ids
SELECT 'nobody', public.create_request('key-171-create-0000001', 'personal_assistance',
                                       'Queue at the bank for me', 'Yaba')
UNION ALL
SELECT 'offered', public.create_request('key-171-create-0000002', 'personal_assistance',
                                        'Queue at the clinic for me', 'Yaba')
UNION ALL
SELECT 'open', public.create_request('key-171-create-0000003', 'personal_assistance',
                                     'Queue at the embassy for me', 'Yaba');
SELECT public.publish_request(id, 'key-171-publish-' || rpad(name, 8, '0')) FROM ids;
RESET ROLE;
UPDATE public.requests SET expires_at = now() - interval '1 minute' WHERE id = pg_temp.id('nobody');
UPDATE public.requests SET expires_at = now() - interval '1 minute', status = 'offers_received'
WHERE id = pg_temp.id('offered');

SELECT is(private.expire_requests(), 2, 'both errands whose time is up are closed');
SELECT results_eq(
  $$SELECT i.name, r.status::text, r.expires_at IS NULL FROM public.requests r JOIN ids i ON i.id = r.id ORDER BY 1$$,
  $$VALUES ('nobody', 'expired', true), ('offered', 'expired', true), ('open', 'published', false)$$,
  'and the third keeps taking offers');
SELECT results_eq(
  $$SELECT n.kind::text, n.title_key, n.body_key, i.name, n.deep_link = '/requests/' || i.id
    FROM public.notifications n JOIN ids i ON i.id = (n.params ->> 'request_id')::uuid
    WHERE n.user_id = 'e7111111-1111-4111-8111-171171171171'
      AND n.title_key = 'notification.request.expired.title' ORDER BY i.name$$,
  $$VALUES ('system', 'notification.request.expired.title', 'notification.request.expired.body', 'nobody', true),
           ('system', 'notification.request.expired.title', 'notification.request.expired.body', 'offered', true)$$,
  'their customer is told of each, with a link to the errand');
SELECT is((SELECT count(*)::int FROM private.outbox o
           WHERE o.event_type = 'notification.created'
             AND o.payload ->> 'title_key' = 'notification.request.expired.title'
             AND o.payload -> 'channels' ? 'push' AND NOT (o.payload ? 'alert')), 2,
  'by an ordinary push, not the sound of a job');
SELECT is(private.expire_requests(), 0, 'the next run finds nothing');
SELECT is((SELECT count(*)::int FROM public.notifications n
           WHERE n.title_key = 'notification.request.expired.title'
             AND n.user_id = 'e7111111-1111-4111-8111-171171171171'), 2, 'and tells nobody twice');

UPDATE public.requests SET expires_at = now() - interval '1 minute' WHERE id = pg_temp.id('open');
SELECT is(private.expire_requests(0), 0, 'a run closes no more than it was asked to');
SELECT is(private.expire_requests(1), 1, 'and the one that is left when it is asked for one');

-- ---------------------------------------------------------------------------
-- A change that needs two signatures: the first signer may still refuse.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('e7122222-2222-4222-8222-171171171171');
SET LOCAL ROLE authenticated;
INSERT INTO ids VALUES
  ('rate', public.propose_config_change('key-171-propose-rate-1', 'country', 'NG',
                                        '{"commission_rate_bps": 1450}'::jsonb));
RESET ROLE;
SELECT is((SELECT approvals_required::int FROM public.config_changes WHERE id = pg_temp.id('rate')), 2,
  'what the platform takes needs two');

SELECT pg_temp.act('e7133333-3333-4333-8333-171171171171');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format('SELECT public.review_config_change(%L, %L, NULL)', 'key-171-review-null-1', pg_temp.id('rate')),
  '22023', 'ERR_INVALID_ARGUMENT', 'an answer that is neither yes nor no is refused');
RESET ROLE;
SELECT results_eq(
  $$SELECT a.status::text, count(*)::int FROM public.approvals a
    WHERE a.subject_kind = 'config_change' AND a.subject_id = pg_temp.id('rate')::text GROUP BY 1$$,
  $$VALUES ('pending', 2)$$, 'and signs nothing');

SELECT pg_temp.act('e7133333-3333-4333-8333-171171171171');
SET LOCAL ROLE authenticated;
SELECT is(public.review_config_change('key-171-review-yes-01', pg_temp.id('rate'), true), 'pending',
  'the first signature waits for a second');
SELECT throws_ok(
  format('SELECT public.review_config_change(%L, %L, true)', 'key-171-review-yes-02', pg_temp.id('rate')),
  '42501', 'ERR_PERMISSION_DENIED', 'which cannot be the same person''s');
SELECT is(public.review_config_change('key-171-review-no-001', pg_temp.id('rate'), false, 'changed_my_mind'),
  'rejected', 'but the same person may refuse it after all');
RESET ROLE;
SELECT results_eq(
  $$SELECT c.status::text, c.reason_key, c.applied_at IS NULL FROM public.config_changes c
    WHERE c.id = pg_temp.id('rate')$$,
  $$VALUES ('rejected', 'changed_my_mind', true)$$, 'the change is closed with the reason');
SELECT isnt((SELECT commission_rate_bps FROM public.countries WHERE code = 'NG'), 1450,
  'and never applied');
SELECT is((SELECT count(*)::int FROM public.approvals a
           WHERE a.subject_kind = 'config_change' AND a.subject_id = pg_temp.id('rate')::text
             AND a.status = 'pending'), 0, 'nothing is left waiting for a signature');
SELECT pg_temp.act('e7144444-4444-4444-8444-171171171171');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format('SELECT public.review_config_change(%L, %L, true)', 'key-171-review-late-1', pg_temp.id('rate')),
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'so a later yes does nothing');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Asking for money by its Rwandan names.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.says(p_text text, p_country text) RETURNS text LANGUAGE sql AS $fn$
  SELECT coalesce(private.meet_screen_text(p_text, p_country::char(2), 'message', NULL, NULL) ->> 'action', 'allow');
$fn$;
SELECT is(pg_temp.says('Send me 5000 on MoMo', 'RW'), 'block', 'a request for MoMo is stopped in Rwanda');
SELECT is(pg_temp.says('can you send airtel money', 'RW'), 'block', 'and for Airtel Money, with no amount');
SELECT is(pg_temp.says('my momopay is 45', 'RW'), 'block', 'and a MoMo code');
SELECT is(pg_temp.says('Ohereza 5000 kuri momo', 'RW'), 'block', 'in Kinyarwanda too');
SELECT is(pg_temp.says('Hi, I am Momo', 'RW'), 'allow', 'somebody called Momo is not');
SELECT is(pg_temp.says('Hi Momo, see you at 5', 'RW'), 'allow', 'also when a time is named');
SELECT is(pg_temp.says('I left my mobile at home', 'RW'), 'allow', 'nor is a phone left at home');
SELECT is(pg_temp.says('send me 5000 on opay', 'RW'), 'block', 'the names known before still count');

SELECT * FROM finish();
ROLLBACK;
