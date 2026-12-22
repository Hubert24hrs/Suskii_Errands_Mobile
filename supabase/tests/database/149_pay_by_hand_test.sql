-- D17 (ADR-0066): paying providers by hand. Which channel a payout gets and that it keeps it, who may
-- take one and what they see, how each ending reaches the books, the job and the provider, the hours
-- between making a payout and paying it, checking an account by hand, and the alarm.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(177);

CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
$fn$;
-- A back-office session whose TOTP code was entered p_age ago.
CREATE FUNCTION pg_temp.as_admin(p_user text, p_age interval DEFAULT '0') RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
      'amr', jsonb_build_array(jsonb_build_object(
        'method', 'totp', 'timestamp', extract(epoch FROM now() - p_age)::bigint)))::text, true);
$fn$;
CREATE FUNCTION pg_temp.as_nobody() RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims', '', true);
$fn$;

INSERT INTO auth.users (id, phone, email) VALUES
  ('e14b0001-0000-4000-8000-000000000001', '2348000149501', NULL),   -- customer
  ('e14b0002-0000-4000-8000-000000000002', '2348000149502', NULL),   -- provider, paid for jobs
  ('e14b0003-0000-4000-8000-000000000003', '2348000149503', NULL),   -- provider, withdrawing
  ('e14b0004-0000-4000-8000-000000000004', '2348000149504', 'finance.one@example.test'),
  ('e14b0005-0000-4000-8000-000000000005', '2348000149505', 'finance.two@example.test'),
  ('e14b0006-0000-4000-8000-000000000006', '2348000149506', 'finance.rw@example.test'),
  ('e14b0007-0000-4000-8000-000000000007', '2348000149507', 'support@example.test'),
  ('e14b0008-0000-4000-8000-000000000008', '2348000149508', 'owner@example.test'),  -- super admin and provider
  ('e14b0009-0000-4000-8000-000000000009', '2348000149509', NULL),   -- provider in Rwanda
  ('e14b0010-0000-4000-8000-000000000010', '2348000149510', NULL),   -- provider, account not checked
  ('e14b0011-0000-4000-8000-000000000011', '2348000149511', NULL);   -- the same, with finished jobs
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id::text LIKE 'e14b00%';
UPDATE public.profiles SET country_code = 'RW' WHERE user_id = 'e14b0009-0000-4000-8000-000000000009';
UPDATE public.profiles SET display_name = 'Provider One' WHERE user_id = 'e14b0002-0000-4000-8000-000000000002';
UPDATE public.profiles SET display_name = 'Finance One' WHERE user_id = 'e14b0004-0000-4000-8000-000000000004';
UPDATE public.profiles SET display_name = '' WHERE user_id = 'e14b0005-0000-4000-8000-000000000005';
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id IN ('e14b0002-0000-4000-8000-000000000002', 'e14b0003-0000-4000-8000-000000000003',
                  'e14b0008-0000-4000-8000-000000000008', 'e14b0009-0000-4000-8000-000000000009',
                  'e14b0010-0000-4000-8000-000000000010', 'e14b0011-0000-4000-8000-000000000011');
INSERT INTO public.provider_profiles (user_id)
SELECT p.user_id FROM public.profiles p
WHERE p.user_id::text LIKE 'e14b00%' AND p.provider_verification = 'verified';
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('e14b0004-0000-4000-8000-000000000004', ARRAY['finance_officer']::public.admin_role[], ARRAY['NG']::char(2)[]),
  ('e14b0005-0000-4000-8000-000000000005', ARRAY['finance_officer']::public.admin_role[], ARRAY['NG']::char(2)[]),
  ('e14b0006-0000-4000-8000-000000000006', ARRAY['finance_officer']::public.admin_role[], ARRAY['RW']::char(2)[]),
  ('e14b0007-0000-4000-8000-000000000007', ARRAY['support_agent']::public.admin_role[], NULL),
  ('e14b0008-0000-4000-8000-000000000008', ARRAY['super_admin']::public.admin_role[], NULL);
-- Accounts checked long ago, with numbers the database can open.
INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext,
                                    account_blind_index, account_masked, institution_code,
                                    institution_name, holder_name, is_default, verified_at, created_at)
SELECT a.id, a.owner, a.country, a.rail::public.payout_rail,
       private.seal('payout_account', a.number, a.id::text),
       private.blind_index('payout_account', a.number), private.mask_tail(a.number, 4), a.code,
       a.institution, a.holder, true, now() - interval '59 days', now() - interval '60 days'
FROM (VALUES
  ('e14ba000-0000-4000-8000-000000000002'::uuid, 'e14b0002-0000-4000-8000-000000000002'::uuid, 'NG',
   'bank', '0149500002', '058', 'Test Bank', 'Provider One Ltd'),
  ('e14ba000-0000-4000-8000-000000000003', 'e14b0003-0000-4000-8000-000000000003', 'NG',
   'bank', '0149500003', '058', 'Test Bank', 'Provider Two Ltd'),
  ('e14ba000-0000-4000-8000-000000000008', 'e14b0008-0000-4000-8000-000000000008', 'NG',
   'bank', '0149500008', '058', 'Test Bank', 'Owner Provider'),
  ('e14ba000-0000-4000-8000-000000000009', 'e14b0009-0000-4000-8000-000000000009', 'RW',
   'mobile_money', '250780149509', 'MTN', 'MTN Mobile Money', 'Provider Rwanda'))
  a (id, owner, country, rail, number, code, institution, holder);
INSERT INTO public.remote_config (key, value, client_visible) VALUES
  ('limits.requests_per_hour', '50', false), ('limits.requests_per_day', '50', false);

CREATE TEMP TABLE po (name text PRIMARY KEY, id uuid);
CREATE TEMP TABLE got (name text PRIMARY KEY, answer jsonb);
GRANT ALL ON po, got TO authenticated, service_role;
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT p.id FROM po p WHERE p.name = p_name;
$fn$;
CREATE FUNCTION pg_temp.earn(p_user text, p_amount bigint, p_key text, p_currency text DEFAULT 'NGN')
RETURNS bigint LANGUAGE sql AS $fn$
  SELECT ledger.post('adjustment', p_currency, p_key, jsonb_build_array(
    jsonb_build_object('owner_kind', 'user', 'owner_id', p_user,
                       'account_type', 'provider_earnings', 'amount_minor', -p_amount),
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                       'amount_minor', p_amount)));
$fn$;
-- A platform account's balance, 0 while it does not exist.
CREATE FUNCTION pg_temp.books(p_account text, p_currency text DEFAULT 'NGN') RETURNS bigint
LANGUAGE sql STABLE AS $fn$
  SELECT coalesce((SELECT b.balance_minor FROM ledger.balances b JOIN ledger.accounts a ON a.id = b.account_id
                   WHERE a.owner_kind = 'platform' AND a.account_type::text = p_account
                     AND a.currency = p_currency), 0);
$fn$;
CREATE FUNCTION pg_temp.owed(p_user text, p_currency text DEFAULT 'NGN') RETURNS bigint
LANGUAGE sql STABLE AS $fn$
  SELECT private.available_minor(p_user::uuid, 'provider_earnings', p_currency);
$fn$;
CREATE FUNCTION pg_temp.switch(p_country text, p_value jsonb) RETURNS void LANGUAGE sql AS $fn$
  DELETE FROM public.remote_config rc
  WHERE rc.key = 'payouts.by_hand' AND rc.country_code IS NOT DISTINCT FROM p_country;
  INSERT INTO public.remote_config (key, country_code, value, client_visible)
  SELECT 'payouts.by_hand', p_country, p_value, false WHERE p_value IS NOT NULL;
$fn$;

-- A job agreed at 10,000.00, paid by card, done, and recognised: it waits for the payout run.
CREATE FUNCTION pg_temp.settled_job(p_tag text, p_provider text DEFAULT 'e14b0002-0000-4000-8000-000000000002')
RETURNS void LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
  v_payment uuid;
  v_amount  bigint;
BEGIN
  PERFORM pg_temp.as_user('e14b0001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-149h-request-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Take the parcel across town',
    p_pickup_label => 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711);
  PERFORM public.publish_request(v_request, 'key-149h-publish-' || p_tag);
  PERFORM pg_temp.as_user(p_provider);
  v_offer := public.create_offer('key-149h-offer-' || p_tag, v_request, 1000000);
  PERFORM pg_temp.as_user('e14b0001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-149h-accept-' || p_tag, v_offer);
  SELECT s.payment_id, s.amount_minor INTO v_payment, v_amount
  FROM public.start_payment('key-149h-payment-' || p_tag, v_request, 'card') s;
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-149h-' || p_tag, NULL);
  IF private.capture_payment('flutterwave', 'suskii-149h-' || p_tag, v_amount, 'NGN',
       private.apply_bps(v_amount, 140), 'ch-149h-' || p_tag) <> 'held' THEN
    RAISE EXCEPTION 'payment % was not captured', p_tag;
  END IF;
  UPDATE public.requests SET status = 'confirmed' WHERE id = v_request;
  UPDATE public.jobs SET completed_at = now() - interval '31 days',
    confirmed_at = now() - interval '30 days' WHERE request_id = v_request;
  IF private.recognise_due_earnings() <> 1 THEN
    RAISE EXCEPTION 'job % was not recognised', p_tag;
  END IF;
  PERFORM pg_temp.as_nobody();
  INSERT INTO po VALUES (p_tag, v_request), (p_tag || '_pay', v_payment);
END $fn$;
-- The job, and the payout the hourly run makes for it, by name.
CREATE FUNCTION pg_temp.paid_out(p_tag text) RETURNS uuid LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.settled_job(p_tag);
  PERFORM private.pay_out_settled_jobs();
  INSERT INTO po SELECT 'p_' || p_tag, p.id FROM public.payouts p WHERE p.request_id = pg_temp.id(p_tag);
  RETURN pg_temp.id('p_' || p_tag);
END $fn$;
CREATE FUNCTION pg_temp.events(p_name text) RETURNS integer LANGUAGE sql STABLE AS $fn$
  SELECT count(*)::int FROM private.outbox o
  WHERE o.aggregate_id = pg_temp.id(p_name)::text AND o.event_type = 'payout.requested';
$fn$;
CREATE FUNCTION pg_temp.told(p_user text, p_key text) RETURNS integer LANGUAGE sql STABLE AS $fn$
  SELECT count(*)::int FROM public.notifications n
  WHERE n.user_id::text = p_user AND n.title_key = 'notification.' || p_key || '.title';
$fn$;
CREATE FUNCTION pg_temp.is_now(p_name text) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT p.status || ' ' || coalesce((SELECT r.status::text FROM public.requests r WHERE r.id = p.request_id),
                                     (SELECT w.status::text FROM public.withdrawals w WHERE w.id = p.withdrawal_id))
  FROM public.payouts p WHERE p.id = pg_temp.id(p_name);
$fn$;
CREATE FUNCTION pg_temp.err(p_sql text) RETURNS text LANGUAGE plpgsql AS $fn$
BEGIN
  EXECUTE p_sql;
  RETURN 'ok';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLERRM;
END $fn$;
-- As a signed-in member of staff, with a fresh code, one of the four actions.
CREATE FUNCTION pg_temp.take(p_by text, p_name text, p_key text) RETURNS jsonb LANGUAGE plpgsql AS $fn$
DECLARE v jsonb;
BEGIN
  PERFORM pg_temp.as_admin(p_by);
  SET LOCAL ROLE authenticated;
  v := public.staff_take_manual_payout('key-149h-take-' || p_key, pg_temp.id(p_name));
  RESET ROLE;
  PERFORM pg_temp.as_nobody();
  RETURN v;
END $fn$;
CREATE FUNCTION pg_temp.record(p_by text, p_name text, p_key text, p_outcome text,
                               p_reference text DEFAULT NULL, p_fee bigint DEFAULT NULL,
                               p_note text DEFAULT NULL)
RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE v jsonb;
BEGIN
  PERFORM pg_temp.as_admin(p_by);
  SET LOCAL ROLE authenticated;
  v := public.staff_record_manual_payout('key-149h-record-' || p_key, pg_temp.id(p_name), p_outcome,
                                         p_reference, p_fee, p_note);
  RESET ROLE;
  PERFORM pg_temp.as_nobody();
  IF (v ->> 'payout_id')::uuid <> pg_temp.id(p_name) THEN
    RAISE EXCEPTION 'answered for another payout';
  END IF;
  RETURN v ->> 'status';
END $fn$;
CREATE FUNCTION pg_temp.listed(p_by text, p_name text, p_done boolean DEFAULT false) RETURNS jsonb
LANGUAGE plpgsql AS $fn$
DECLARE v jsonb;
BEGIN
  PERFORM pg_temp.as_admin(p_by, '2 hours');   -- the lists need no fresh code
  SET LOCAL ROLE authenticated;
  SELECT to_jsonb(l) INTO v FROM public.staff_manual_payouts(100, p_done) l WHERE l.payout_id = pg_temp.id(p_name);
  RESET ROLE;
  PERFORM pg_temp.as_nobody();
  RETURN v;
END $fn$;
\set f1 '''e14b0004-0000-4000-8000-000000000004'''
\set f2 '''e14b0005-0000-4000-8000-000000000005'''
\set frw '''e14b0006-0000-4000-8000-000000000006'''
\set support '''e14b0007-0000-4000-8000-000000000007'''
\set owner '''e14b0008-0000-4000-8000-000000000008'''
\set p1 '''e14b0002-0000-4000-8000-000000000002'''
\set p2 '''e14b0003-0000-4000-8000-000000000003'''
\set p4 '''e14b0011-0000-4000-8000-000000000011'''

-- ---------------------------------------------------------------------------------------------
-- The switch.
-- ---------------------------------------------------------------------------------------------
DELETE FROM public.remote_config WHERE key IN ('payouts.by_hand', 'payouts.by_hand_alarm_hours');
SELECT is(private.payouts_by_hand('NG'), false, 'with no row, nobody is paid by hand');
SELECT pg_temp.switch(NULL, '"true"');
SELECT is(private.payouts_by_hand('NG'), false, 'nor with anything in the row but true');
SELECT pg_temp.switch(NULL, 'true');
SELECT is(private.payouts_by_hand('NG') AND private.payouts_by_hand('RW'), true, 'a global row is for every country');
SELECT pg_temp.switch('NG', 'false');
SELECT is(private.payouts_by_hand('NG')::text || private.payouts_by_hand('RW')::text, 'falsetrue',
  'and a country''s own row wins over it');
SELECT pg_temp.switch(NULL, NULL);
SELECT is((SELECT count(*)::int FROM public.remote_config rc
           WHERE rc.key LIKE 'payouts.by_hand%' AND rc.client_visible), 0, 'no app can read it');

-- ---------------------------------------------------------------------------------------------
-- Two channels side by side. The switch decides for the payouts made after it.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.paid_out('gate1');
SELECT pg_temp.switch('NG', 'true');
SELECT pg_temp.paid_out('hand1');
SELECT results_eq(
  $$SELECT po.name, p.gateway, pg_temp.events(po.name), p.status::text
    FROM po JOIN public.payouts p ON p.id = po.id ORDER BY 1$$,
  $$VALUES ('p_gate1', NULL, 1, 'requested'), ('p_hand1', 'manual', 0, 'requested')$$,
  'one made with the switch on is paid by hand and the worker is told nothing; the older one is unchanged');
SELECT pg_temp.switch('NG', 'false');
SELECT pg_temp.paid_out('gate2');
SELECT results_eq(
  $$SELECT po.name, p.gateway, pg_temp.events(po.name) FROM po JOIN public.payouts p ON p.id = po.id
    WHERE po.name <> 'p_gate1' ORDER BY 1$$,
  $$VALUES ('p_gate2', NULL, 1), ('p_hand1', 'manual', 0)$$,
  'switched off, the next goes to the gateway and the one paid by hand stays that way');
SELECT is((SELECT o.payload ->> 'country_code' FROM private.outbox o
           WHERE o.aggregate_id = pg_temp.id('p_gate2')::text AND o.event_type = 'payout.requested'), 'NG',
  'the worker is told the country of the account');
SELECT pg_temp.switch('NG', 'true');
SELECT is(private.pay_out_settled_jobs(), 0, 'no run makes a second payout for a job that has one');

-- Nothing the gateway answers through may touch a payout paid by hand.
SELECT throws_ok($$SELECT * FROM public.gateway_payout_target(pg_temp.id('p_hand1'))$$,
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'the worker cannot open its account');
SELECT is((SELECT count(*)::int FROM audit.log l WHERE l.action = 'payout_account.opened'
           AND l.target_id = 'e14ba000-0000-4000-8000-000000000002'), 0, 'and it was not opened');
SELECT throws_ok($$SELECT public.gateway_record_payout_result(pg_temp.id('p_hand1'), 'succeeded', 'flutterwave')$$,
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'no gateway can say it was paid');
SELECT throws_ok($$SELECT public.gateway_record_payout_result(pg_temp.id('p_hand1'), 'failed')$$,
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'or that it failed, even without a name');
SELECT is(public.gateway_record_transfer_id(pg_temp.id('p_hand1'), '777'), NULL, 'or give it a transfer');
-- And the other way round (ADR-0057, decision 5).
SELECT throws_ok($$SELECT public.gateway_record_payout_result(pg_temp.id('p_gate1'), 'succeeded', 'manual', 'X123')$$,
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'the worker cannot call a gateway''s payout paid by hand');
SELECT throws_ok($$SELECT private.record_payout_result(pg_temp.id('p_gate1'), 'succeeded', 'manual', 'X123')$$,
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'and neither can anybody else');
SELECT is(pg_temp.err(format('SELECT pg_temp.take(%L, ''p_gate1'', ''gate1-00001'')', :f1)), 'ERR_PAYOUT_NOT_FOUND',
  'staff cannot take it');
SELECT is(pg_temp.listed(:f1, 'p_gate1'), NULL, 'and do not see it in the list');

-- ---------------------------------------------------------------------------------------------
-- The list and who may read it.
-- ---------------------------------------------------------------------------------------------
SELECT is(pg_temp.listed(:f1, 'p_hand1') - 'created_at' - 'payout_id' - 'amount_minor',
  jsonb_build_object('kind', 'job', 'request_id', pg_temp.id('hand1'), 'currency', 'NGN',
    'country_code', 'NG', 'beneficiary_id', :p1, 'provider_name', 'Provider One',
    'holder_name', 'Provider One Ltd', 'rail', 'bank', 'institution_name', 'Test Bank',
    'account_masked', private.mask_tail('0149500002', 4), 'name_check', NULL, 'status', 'requested',
    'taken_by', NULL, 'taken_by_name', NULL, 'taken_at', NULL, 'blocked_reason', NULL,
    'narration', 'SUSKII ' || upper(left(replace(pg_temp.id('p_hand1')::text, '-', ''), 12)),
    'bank_reference', NULL, 'fee_minor', NULL, 'finished_at', NULL, 'finished_by_name', NULL,
    'note', NULL),
  'finance sees whom to pay, where, and what to write in the bank');
SELECT ok(pg_temp.listed(:f1, 'p_hand1') ->> 'narration' ~ '^[A-Z0-9 ]{10,30}$', 'in words every bank takes');
SELECT ok(pg_temp.listed(:owner, 'p_hand1') IS NOT NULL AND pg_temp.listed(:frw, 'p_hand1') IS NULL,
  'the owner sees it too, an officer for another country does not');
SELECT results_eq(
  $$SELECT r.who, pg_temp.err(format('SELECT pg_temp.listed(%L, ''p_hand1'')', r.id))
    FROM (VALUES ('support', 'e14b0007-0000-4000-8000-000000000007'),
                 ('a provider', 'e14b0002-0000-4000-8000-000000000002')) r (who, id) ORDER BY 1$$,
  $$VALUES ('a provider', 'ERR_PERMISSION_DENIED'), ('support', 'ERR_PERMISSION_DENIED')$$,
  'nobody else may read the list');
CREATE FUNCTION pg_temp.every_call(p_by text, p_age interval) RETURNS SETOF text LANGUAGE plpgsql AS $fn$
DECLARE c text;
BEGIN
  PERFORM pg_temp.as_admin(p_by, p_age);
  SET LOCAL ROLE authenticated;
  FOREACH c IN ARRAY ARRAY[
    'SELECT count(*) FROM public.staff_manual_payouts()',
    'SELECT count(*) FROM public.staff_manual_payout_totals()',
    'SELECT count(*) FROM public.staff_unchecked_payout_accounts()',
    'SELECT public.staff_take_manual_payout(''key-149h-every-take-1'', pg_temp.id(''p_hand1''))',
    'SELECT public.staff_record_manual_payout(''key-149h-every-record-1'', pg_temp.id(''p_hand1''), ''paid'', ''REF-EVERY'')',
    'SELECT public.staff_open_payout_account(''key-149h-every-open-1'', ''e14ba000-0000-4000-8000-000000000010'')',
    'SELECT public.staff_confirm_payout_account(''key-149h-every-confirm-1'', ''e14ba000-0000-4000-8000-000000000010'', true, ''Somebody'')'
  ] LOOP
    RETURN NEXT pg_temp.err(c);
  END LOOP;
  RESET ROLE;
  PERFORM pg_temp.as_nobody();
END $fn$;
SELECT is((SELECT array_agg(DISTINCT e) FROM pg_temp.every_call(:support, '0') e), ARRAY['ERR_PERMISSION_DENIED'],
  'a support agent may call none of the seven');
SELECT is((SELECT array_agg(e) FROM pg_temp.every_call(:f1, '20 minutes') e),
  ARRAY['ok', 'ok', 'ok', 'ERR_REAUTH_REQUIRED', 'ERR_REAUTH_REQUIRED', 'ERR_REAUTH_REQUIRED', 'ERR_REAUTH_REQUIRED'],
  'finance may keep the lists open, and needs a fresh code for every action');
SELECT is((SELECT array_agg(e) FROM pg_temp.every_call(:frw, '0') e),
  ARRAY['ok', 'ok', 'ok', 'ERR_PAYOUT_NOT_FOUND', 'ERR_PAYOUT_NOT_FOUND', 'ERR_PAYOUT_ACCOUNT_NOT_FOUND',
        'ERR_PAYOUT_ACCOUNT_NOT_FOUND'],
  'an officer for another country is told that nothing is there');
SELECT is(pg_temp.is_now('p_hand1'), 'requested settlement_pending', 'and none of that moved anything');

-- ---------------------------------------------------------------------------------------------
-- Taking one.
-- ---------------------------------------------------------------------------------------------
INSERT INTO got SELECT 'take', pg_temp.take(:f1, 'p_hand1', 'hand1-00001');
SELECT is((SELECT g.answer - 'taken_at' FROM got g WHERE g.name = 'take'),
  (SELECT jsonb_build_object('payout_id', p.id, 'account_number', '0149500002',
     'holder_name', 'Provider One Ltd', 'institution_name', 'Test Bank', 'rail', 'bank',
     'amount_minor', p.amount_minor, 'currency', 'NGN',
     'narration', pg_temp.listed(:f1, 'p_hand1') ->> 'narration')
   FROM public.payouts p WHERE p.id = pg_temp.id('p_hand1')),
  'the person who takes it gets the number, the amount and the words');
SELECT is(pg_temp.is_now('p_hand1'), 'submitted settlement_pending', 'it is being paid');
SELECT is((SELECT jsonb_build_array(l ->> 'status', l ->> 'taken_by', l ->> 'taken_by_name',
             l -> 'taken_at' = (SELECT g.answer -> 'taken_at' FROM got g WHERE g.name = 'take'))
           FROM pg_temp.listed(:f2, 'p_hand1') l),
  jsonb_build_array('submitted', :f1, 'Finance One', true), 'and everybody sees who has it, and since when');
SELECT results_eq(
  $$SELECT l.actor_id::text, l.reason_code FROM audit.log l
    WHERE l.action = 'payout_account.opened' AND l.target_id = 'e14ba000-0000-4000-8000-000000000002'$$,
  $$SELECT 'e14b0004-0000-4000-8000-000000000004', 'by_hand:' || pg_temp.id('p_hand1')$$,
  'opening the number is written down');
SELECT is(pg_temp.err(format('SELECT pg_temp.take(%L, ''p_hand1'', ''hand1-other1'')', :f2)), 'ERR_PAYOUT_TAKEN',
  'a second person cannot take it');
SELECT is(pg_temp.err(format('SELECT pg_temp.take(%L, ''p_hand1'', ''hand1-other2'')', :owner)), 'ERR_PAYOUT_TAKEN',
  'whoever they are');
SELECT is(pg_temp.take(:f1, 'p_hand1', 'hand1-00001'), (SELECT g.answer FROM got g WHERE g.name = 'take'),
  'the same request again gets the same answer');
SELECT is(pg_temp.take(:f1, 'p_hand1', 'hand1-00002'), (SELECT g.answer FROM got g WHERE g.name = 'take'),
  'and so does the same person after a reload');
SELECT is((SELECT count(*)::int || ' ' || (SELECT count(*) FROM private.manual_payout_steps s
                                           WHERE s.payout_id = pg_temp.id('p_hand1'))
           FROM audit.log l WHERE l.action = 'payout_account.opened'
             AND l.target_id = 'e14ba000-0000-4000-8000-000000000002'), '3 1',
  'taken once, and the number opened three times on the record');
SELECT is((SELECT count(*)::int FROM private.idempotency_keys k WHERE k.key LIKE 'key-149h-%'
             AND k.response::text LIKE '%0149500002%'), 0, 'no stored answer holds the number');
SELECT pg_temp.as_admin(:f1, '20 minutes');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.staff_take_manual_payout('key-149h-take-hand1-00001', pg_temp.id('p_hand1'))$$,
  'P0001', 'ERR_REAUTH_REQUIRED', 'which a replay does not give without a fresh code');
RESET ROLE;
SELECT pg_temp.as_nobody();

-- While a person pays it, the gateway's own runs and alarms leave it alone.
UPDATE private.outbox o SET dispatched_at = now() WHERE o.dispatched_at IS NULL;
UPDATE public.payouts SET created_at = now() - interval '25 hours' WHERE id = pg_temp.id('p_hand1');
SELECT is((SELECT count(*)::int FROM public.gateway_reconcile_candidates(200) c WHERE c.id = pg_temp.id('p_hand1')), 0,
  'nobody asks the gateway about it');
SELECT is((SELECT count(*)::int FROM private.stuck_payouts(24) s WHERE s.payout_id = pg_temp.id('p_hand1')), 0,
  'it is not a payout stuck at the gateway');
SELECT is(pg_temp.err(format($$SELECT pg_temp.as_admin(%L), public.staff_check_stuck_payout('key-149h-stuck-0001', pg_temp.id('p_hand1'), 'Looked')$$, :f1)),
  'ERR_ILLEGAL_TRANSITION', 'and cannot be checked off as one');
SELECT pg_temp.as_nobody();
SELECT is(private.payments_worker_due(), false, 'the worker is not woken for it');
UPDATE public.payouts SET status = 'pending', gateway = 'flutterwave' WHERE id = pg_temp.id('p_gate1');
SELECT is(private.payments_worker_due(), true, 'as it is for a transfer');
UPDATE public.payouts SET status = 'requested', gateway = NULL WHERE id = pg_temp.id('p_gate1');
UPDATE public.payouts SET created_at = now() WHERE id = pg_temp.id('p_hand1');

-- ---------------------------------------------------------------------------------------------
-- Not sent: free for anybody again.
-- ---------------------------------------------------------------------------------------------
SELECT is((SELECT array_agg(pg_temp.err(format('SELECT pg_temp.record(%L, ''p_hand1'', ''bad-%s'', %s)', :f1, r.n, r.args))
                            ORDER BY r.n)
           FROM (VALUES (1, '''sent'', ''REF1'''), (2, 'NULL, ''REF1'''), (3, '''paid'''), (4, '''paid'', '' a b'''),
                        (5, '''paid'', repeat(''9'', 101)'), (6, '''paid'', ''REF1'', -1'), (7, '''not_sent'''),
                        (8, '''refused'', NULL, NULL, '' x '''), (9, '''not_sent'', NULL, NULL, repeat(''x'', 501)')) r (n, args)),
  array_fill('ERR_INVALID_ARGUMENT'::text, ARRAY[9]),
  'an unknown ending, a payment without its reference and a refusal without a word are refused');
SELECT is(pg_temp.err(format('SELECT pg_temp.record(%L, ''p_hand1'', ''hand1-other1'', ''not_sent'', NULL, NULL, ''I will'')', :f2)),
  'ERR_PERMISSION_DENIED', 'another officer cannot answer for the one who took it');
SELECT is(pg_temp.err(format('SELECT pg_temp.record(%L, ''p_hand1'', ''hand1-early'', ''returned'', NULL, NULL, ''Too early'')', :f1)),
  'ERR_ILLEGAL_TRANSITION', 'nothing can come back before it was paid');
SELECT is(pg_temp.record(:owner, 'p_hand1', 'hand1-notsent', 'not_sent', NULL, NULL, ' The bank app is down '), 'requested',
  'a super admin can, when that person has gone home');
SELECT is((SELECT jsonb_build_array(l -> 'status', l -> 'taken_by', l -> 'taken_by_name', l -> 'taken_at', l -> 'note')
           FROM pg_temp.listed(:f2, 'p_hand1') l),
  '["requested", null, null, null, "The bank app is down"]'::jsonb, 'nobody has it now, and the next person reads why');
SELECT is(pg_temp.err(format('SELECT pg_temp.take(%L, ''p_hand1'', ''hand1-00001'')', :f1)), 'ERR_ILLEGAL_TRANSITION',
  'an old request sent again does not take it back');
SELECT is(pg_temp.take(:f2, 'p_hand1', 'hand1-00003') ->> 'account_number', '0149500002', 'the second officer takes it');
SELECT is(pg_temp.err(format('SELECT pg_temp.record(%L, ''p_hand1'', ''hand1-first'', ''paid'', ''REF-FIRST'')', :f1)),
  'ERR_PERMISSION_DENIED', 'and the first can no longer answer for it');

-- ---------------------------------------------------------------------------------------------
-- Paid: the books, the job and the provider.
-- ---------------------------------------------------------------------------------------------
INSERT INTO got SELECT 'before', jsonb_build_object('gateway', pg_temp.books('gateway_available'),
  'fees', pg_temp.books('gateway_fees'), 'told', pg_temp.told(:p1, 'payout.paid'),
  'amount', (SELECT p.amount_minor FROM public.payouts p WHERE p.id = pg_temp.id('p_hand1')));
SELECT is(pg_temp.record(:f2, 'p_hand1', 'hand1-paid', 'paid', '  gtb  0001a ', 5000), 'succeeded', 'the bank sent it');
SELECT is(pg_temp.is_now('p_hand1'), 'succeeded settled', 'the job is settled');
SELECT results_eq(
  $$SELECT pg_temp.books('platform_bank'), pg_temp.books('gateway_available') - (g.answer ->> 'gateway')::bigint,
           pg_temp.books('gateway_fees') - (g.answer ->> 'fees')::bigint
    FROM got g WHERE g.name = 'before'$$,
  $$SELECT -((g.answer ->> 'amount')::bigint + 5000), 0::bigint, 5000::bigint FROM got g WHERE g.name = 'before'$$,
  'the amount and the bank''s charge left the company''s bank, and nothing left the gateway');
SELECT is((SELECT p.gateway || '|' || p.gateway_reference || '|' || p.fee_minor FROM public.payouts p
           WHERE p.id = pg_temp.id('p_hand1')), 'manual|GTB 0001A|5000', 'the bank''s reference is kept, tidied');
SELECT is(pg_temp.told(:p1, 'payout.paid') - (SELECT (g.answer ->> 'told')::int FROM got g WHERE g.name = 'before'), 1,
  'and the provider is told');
SELECT is(pg_temp.record(:f2, 'p_hand1', 'hand1-paid', 'paid', 'GTB 0001A', 5000), 'succeeded',
  'the same request again gets the same answer');
SELECT is(pg_temp.err(format('SELECT pg_temp.record(%L, ''p_hand1'', ''hand1-twice'', ''paid'', ''GTB 0002A'')', :f2)),
  'ERR_ILLEGAL_TRANSITION', 'and a new one cannot pay it twice');
SELECT is((SELECT array_agg(s.step || ':' || right(s.by_user::text, 1) ORDER BY s.id) FROM private.manual_payout_steps s
           WHERE s.payout_id = pg_temp.id('p_hand1')), ARRAY['taken:4', 'not_sent:8', 'taken:5', 'paid:5'],
  'every step is kept, with who made it');
SELECT is((SELECT count(*)::int FROM audit.log l WHERE l.action = 'payout.recorded_by_hand'
             AND l.target_id = pg_temp.id('p_hand1')::text AND l.after::text LIKE '%bank app%'), 0,
  'the note is not copied to the audit log, which cannot be edited');
SELECT ok(pg_temp.listed(:f1, 'p_hand1') IS NULL
  AND (SELECT l ->> 'bank_reference' = 'GTB 0001A' AND (l ->> 'fee_minor')::int = 5000 AND l ->> 'status' = 'succeeded'
              AND l ->> 'finished_by_name' = 'finance.two@example.test' AND l ->> 'finished_at' IS NOT NULL
              AND l ->> 'blocked_reason' IS NULL
       FROM pg_temp.listed(:f1, 'p_hand1', true) l), 'it moves from the open list to the finished one');

-- A reference proves one payout.
SELECT pg_temp.paid_out('hand2');
SELECT pg_temp.take(:f1, 'p_hand2', 'hand2-00001');
SELECT is(pg_temp.err(format('SELECT pg_temp.record(%L, ''p_hand2'', ''hand2-used'', ''paid'', ''gtb 0001a'')', :f1)),
  'ERR_BANK_REFERENCE_USED', 'one bank reference cannot prove two payouts');
SELECT is(pg_temp.is_now('p_hand2'), 'submitted settlement_pending', 'so that one is still being paid');
SELECT is(pg_temp.record(:f1, 'p_hand2', 'hand2-used', 'paid', 'GTB 0002'), 'succeeded', 'until its own is given');

-- ---------------------------------------------------------------------------------------------
-- Returned: the bank sent the money back.
-- ---------------------------------------------------------------------------------------------
INSERT INTO got SELECT 'returned', jsonb_build_object('bank', pg_temp.books('platform_bank'),
  'owed', pg_temp.owed(:p1), 'fees', pg_temp.books('gateway_fees'));
SELECT is(pg_temp.err(format('SELECT pg_temp.record(%L, ''p_hand1'', ''hand1-back-1'', ''returned'')', :f2)), 'ERR_INVALID_ARGUMENT',
  'a return needs a word');
SELECT is(pg_temp.record(:f2, 'p_hand1', 'hand1-back', 'returned', NULL, NULL, 'Account closed'), 'reversed',
  'the bank sent the money back a day later');
SELECT results_eq(
  $$SELECT pg_temp.books('platform_bank') - (g.answer ->> 'bank')::bigint, pg_temp.owed('e14b0002-0000-4000-8000-000000000002') - (g.answer ->> 'owed')::bigint,
           pg_temp.books('gateway_fees') - (g.answer ->> 'fees')::bigint
    FROM got g WHERE g.name = 'returned'$$,
  $$SELECT p.amount_minor, p.amount_minor, 0::bigint FROM public.payouts p WHERE p.id = pg_temp.id('p_hand1')$$,
  'it is in the company''s bank and in the provider''s balance again; the charge stays spent');
SELECT is((SELECT p.failure_reason_key FROM public.payouts p WHERE p.id = pg_temp.id('p_hand1'))
          || ' ' || pg_temp.told(:p1, 'payout.reversed'), 'returned_by_bank 1', 'and the provider is told why');
SELECT pg_temp.earn(:p1, -pg_temp.owed(:p1), 'key-149h-clear-p1');   -- out of the way of what follows

-- What the company has advanced.
SELECT pg_temp.as_admin(:f1, '2 hours');
SET LOCAL ROLE authenticated;
SELECT results_eq(
  $$SELECT t.currency::text, t.by_hand_on, t.waiting_count, t.waiting_minor, t.paid_count, t.paid_minor, t.fee_minor, t.advanced_minor
    FROM public.staff_manual_payout_totals() t$$,
  $$SELECT 'NGN', true, 0, 0::bigint, 1, p.amount_minor, 5000::bigint, p.amount_minor + 5000
    FROM public.payouts p WHERE p.id = pg_temp.id('p_hand2')$$,
  'the totals count what was paid and not returned, and every charge');
RESET ROLE;
SELECT pg_temp.as_admin(:frw, '2 hours');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.staff_manual_payout_totals()), 0,
  'with nothing by hand in their country an officer has no totals at all');
RESET ROLE;
SELECT pg_temp.as_nobody();

-- ---------------------------------------------------------------------------------------------
-- Refused: the account is wrong, so the job waits for another (V10).
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.paid_out('hand3');
SELECT pg_temp.take(:f1, 'p_hand3', 'hand3-00001');
SELECT is(pg_temp.record(:f1, 'p_hand3', 'hand3-refused', 'refused', NULL, NULL, 'The bank shows another name'), 'failed',
  'the bank shows somebody else''s name');
SELECT is((SELECT p.failure_reason_key FROM public.payouts p WHERE p.id = pg_temp.id('p_hand3'))
          || ' ' || pg_temp.told(:p1, 'payout.failed') || ' ' || pg_temp.is_now('p_hand3'),
  'gateway_account_invalid 1 failed settlement_pending', 'the provider is told to look at the account');
SELECT is(private.pay_out_settled_jobs(), 0, 'and no run makes another payout to it');
INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext, account_blind_index,
                                    institution_code, holder_name, verified_at, created_at)
VALUES ('e14ba000-0000-4000-8000-000000000012', :p1, 'NG', 'bank',
        private.seal('payout_account', '0149500012', 'e14ba000-0000-4000-8000-000000000012'),
        private.blind_index('payout_account', '0149500012'), '044', 'Provider One Ltd',
        now() - interval '2 days', now() - interval '2 days');
UPDATE public.payout_accounts SET is_default = false WHERE id = 'e14ba000-0000-4000-8000-000000000002';
UPDATE public.payout_accounts SET is_default = true WHERE id = 'e14ba000-0000-4000-8000-000000000012';
UPDATE public.payouts SET created_at = created_at - interval '1 hour' WHERE id = pg_temp.id('p_hand3');
SELECT is(private.pay_out_settled_jobs(), 1, 'until they choose another');
INSERT INTO po SELECT 'p_hand3b', p.id FROM public.payouts p
WHERE p.request_id = pg_temp.id('hand3') AND p.id <> pg_temp.id('p_hand3');
SELECT is(pg_temp.take(:f1, 'p_hand3b', 'hand3b-0001') ->> 'account_number', '0149500012',
  'which is paid by hand too, to the new number');
SELECT is(pg_temp.record(:f1, 'p_hand3b', 'hand3b-paid', 'paid', 'GTB 0003'), 'succeeded', 'and is');

-- ---------------------------------------------------------------------------------------------
-- A withdrawal, through every step.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.earn(:p2, 2000000, 'key-149h-earnings-2');
SELECT pg_temp.as_user(:p2);
SET LOCAL ROLE authenticated;
SELECT public.request_withdrawal('key-149h-withdraw-0001', 'provider_earnings', 800000,
  'e14ba000-0000-4000-8000-000000000003');
RESET ROLE;
SELECT pg_temp.as_nobody();
INSERT INTO po SELECT 'w1', p.id FROM public.payouts p WHERE p.beneficiary_id = :p2;
SELECT is((SELECT p.gateway FROM public.payouts p WHERE p.id = pg_temp.id('w1')) || ' ' || pg_temp.events('w1') || ' '
          || (pg_temp.listed(:f1, 'w1') ->> 'kind') || ' ' || pg_temp.is_now('w1') || ' ' || pg_temp.owed(:p2),
  'manual 0 withdrawal requested processing 1200000',
  'a withdrawal is paid by hand too: its amount set aside, and the provider reads that it is being processed');
SELECT pg_temp.take(:f1, 'w1', 'w1-0000001');
SELECT is(pg_temp.is_now('w1'), 'submitted processing', 'taken: the same to the provider');
SELECT pg_temp.record(:f1, 'w1', 'w1-notsent', 'not_sent', NULL, NULL, 'Daily limit reached');
SELECT is(pg_temp.is_now('w1') || ' ' || private.dispatch_approved_withdrawals(), 'requested processing 0',
  'given back: the same again, and no second payout');
SELECT pg_temp.take(:f1, 'w1', 'w1-0000002');
SELECT pg_temp.record(:f1, 'w1', 'w1-paid', 'paid', 'GTB 0004', 0);
SELECT is(pg_temp.is_now('w1') || ' ' || pg_temp.owed(:p2), 'succeeded paid 1200000', 'paid, once');
SELECT pg_temp.record(:f1, 'w1', 'w1-back', 'returned', NULL, NULL, 'Sent back by the bank');
SELECT is(pg_temp.is_now('w1') || ' ' || pg_temp.owed(:p2), 'reversed failed 2000000', 'returned: it can be asked for again');

-- ---------------------------------------------------------------------------------------------
-- The hours between. No dispute can start once the earnings are recognised; a chargeback can.
-- ---------------------------------------------------------------------------------------------
SELECT pg_temp.paid_out('hand4');
SELECT pg_temp.as_user('e14b0001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.open_dispute('key-149h-dispute-0001', pg_temp.id('hand4'), 'not_done')$$,
  'P0001', 'ERR_DISPUTE_WINDOW_CLOSED', 'the customer cannot open a dispute while the payout waits');
RESET ROLE;
SELECT pg_temp.as_nobody();
CREATE FUNCTION pg_temp.review(p_tag text) RETURNS void LANGUAGE sql AS $fn$
  SELECT private.open_payment_exception(pg_temp.id(p_tag || '_pay'), 'flutterwave', 'suskii-149h-' || p_tag,
    'chargeback_needs_review', 1000000, 'NGN', jsonb_build_object('request_id', pg_temp.id(p_tag)));
$fn$;
-- The review first, then the take.
SELECT pg_temp.review('hand4');
SELECT is(pg_temp.listed(:f1, 'p_hand4') ->> 'blocked_reason', 'chargeback_review', 'one with a chargeback under review says so');
SELECT is(pg_temp.err(format('SELECT pg_temp.take(%L, ''p_hand4'', ''hand4-00001'')', :f1)), 'ERR_PAYOUT_BLOCKED',
  'and cannot be taken');
SELECT is((SELECT count(*)::int FROM audit.log l WHERE l.reason_code = 'by_hand:' || pg_temp.id('p_hand4')), 0,
  'nor its number seen');
UPDATE public.payment_exceptions SET resolved_at = now(), resolution = 'Won' WHERE payment_id = pg_temp.id('hand4_pay');
SELECT ok(pg_temp.take(:f1, 'p_hand4', 'hand4-00002') ->> 'account_number' IS NOT NULL, 'until finance has decided');
-- The take first, then the review: the money may have left already.
SELECT pg_temp.review('hand4');
SELECT is(pg_temp.err(format('SELECT pg_temp.take(%L, ''p_hand4'', ''hand4-00002'')', :f1)), 'ERR_PAYOUT_BLOCKED',
  'a chargeback that comes after it was taken hides the number again');
SELECT is(pg_temp.record(:f1, 'p_hand4', 'hand4-paid', 'paid', 'GTB 0005', 100), 'succeeded',
  'but what the bank has already sent is written down');
SELECT is(pg_temp.is_now('p_hand4'), 'succeeded settled', 'the job is settled all the same');
SELECT results_eq(
  $$SELECT e.payment_id, e.reference, e.detail ->> 'payout_id', e.detail ->> 'why' LIKE '%after the chargeback%', e.resolved_at IS NULL
    FROM public.payment_exceptions e WHERE e.gateway = 'manual'$$,
  $$SELECT pg_temp.id('hand4_pay'), 'payout:' || pg_temp.id('p_hand4'), pg_temp.id('p_hand4')::text, true, true$$,
  'and finance is told that it was paid although a chargeback had come');

-- The balance no longer covers it.
SELECT pg_temp.paid_out('hand5');
SELECT pg_temp.earn(:p1, -100, 'key-149h-taken-back-1');
SELECT is(pg_temp.listed(:f1, 'p_hand5') ->> 'blocked_reason', 'balance_short', 'one the balance no longer covers says so');
SELECT is(pg_temp.err(format('SELECT pg_temp.take(%L, ''p_hand5'', ''hand5-00001'')', :f1)), 'ERR_PAYOUT_BLOCKED', 'and waits');
SELECT pg_temp.earn(:p1, 100, 'key-149h-given-back-1');
SELECT pg_temp.take(:f1, 'p_hand5', 'hand5-00002');
SELECT pg_temp.earn(:p1, -100, 'key-149h-taken-back-2');
SELECT is(pg_temp.record(:f1, 'p_hand5', 'hand5-paid', 'paid', 'GTB 0006'), 'succeeded', 'once taken, it is written down');
SELECT is((SELECT e.detail ->> 'why' LIKE '%no longer covered it%' FROM public.payment_exceptions e
           WHERE e.reference = 'payout:' || pg_temp.id('p_hand5')), true, 'and finance is told');
SELECT pg_temp.earn(:p1, -pg_temp.owed(:p1), 'key-149h-clear-p1b');

-- A chargeback recorded in full while two payouts wait: the earnings of that job are taken back, so its
-- own payout ends and the other is not held up by it. Once for the older of the two, once for the newer.
CREATE FUNCTION pg_temp.ended(p_name text) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT pg_temp.is_now(p_name) || ' ' || coalesce(p.failure_reason_key, '-') FROM public.payouts p
  WHERE p.id = pg_temp.id(p_name);
$fn$;
SELECT pg_temp.paid_out('hand6');
SELECT pg_temp.paid_out('hand10');
UPDATE public.payouts SET created_at = created_at - interval '1 hour' WHERE id = pg_temp.id('p_hand6');
SELECT ok(public.gateway_record_chargeback(pg_temp.id('hand6_pay'), 0, 'fraud') IS NOT NULL, 'the bank takes a payment back');
SELECT is(pg_temp.ended('p_hand6'), 'failed settlement_pending charged_back', 'so its payout ends');
SELECT is(pg_temp.listed(:f1, 'p_hand10') -> 'blocked_reason', 'null'::jsonb, 'and the other can be paid:');
SELECT is(pg_temp.take(:f1, 'p_hand10', 'hand10-0001') ->> 'account_number', '0149500012', 'it is taken');
SELECT is(pg_temp.record(:f1, 'p_hand10', 'hand10-paid', 'paid', 'GTB 0011'), 'succeeded', 'and paid');
SELECT is(private.pay_out_settled_jobs(), 0, 'the next run has nothing to pay for the first job');
SELECT is(pg_temp.is_now('p_hand6') || ' ' || pg_temp.owed(:p1), 'failed settled 0',
  'and closes it; the provider owes nothing and is owed nothing');
SELECT pg_temp.paid_out('hand11');
SELECT pg_temp.paid_out('hand12');
UPDATE public.payouts SET created_at = created_at - interval '1 hour' WHERE id = pg_temp.id('p_hand11');
SELECT public.gateway_record_chargeback(pg_temp.id('hand12_pay'), 0, 'fraud');
SELECT is(pg_temp.ended('p_hand12') || ', ' || pg_temp.ended('p_hand11'),
  'failed settlement_pending charged_back, requested settlement_pending -', 'the same when it is the newer one');
SELECT is(pg_temp.take(:f1, 'p_hand11', 'hand11-0001') ->> 'account_number', '0149500012', 'the older one can be taken');
SELECT pg_temp.record(:f1, 'p_hand11', 'hand11-paid', 'paid', 'GTB 0012');
SELECT private.pay_out_settled_jobs();

-- Taken before the chargeback: the money may have left, so whoever took it says how it ended.
SELECT pg_temp.paid_out('hand13');
SELECT pg_temp.take(:f1, 'p_hand13', 'hand13-0001');
SELECT public.gateway_record_chargeback(pg_temp.id('hand13_pay'), 0, 'fraud');
SELECT is(pg_temp.ended('p_hand13'), 'submitted settlement_pending -', 'one that somebody has taken is theirs to answer for');
SELECT is(pg_temp.record(:f1, 'p_hand13', 'hand13-notsent', 'not_sent', NULL, NULL, 'I saw the hold'), 'failed',
  'and does not go back on the list when nothing was sent');
SELECT is(pg_temp.ended('p_hand13'), 'failed settlement_pending charged_back', 'because its job was charged back');
-- What the provider earned otherwise is theirs, also when the run pays it out for that job.
SELECT pg_temp.earn(:p1, 300000, 'key-149h-other-earnings');
SELECT private.pay_out_settled_jobs();
INSERT INTO po SELECT 'p_hand13b', p.id FROM public.payouts p
WHERE p.request_id = pg_temp.id('hand13') AND p.id <> pg_temp.id('p_hand13');
UPDATE public.payouts SET created_at = now() + interval '1 minute' WHERE id = pg_temp.id('p_hand13b');
SELECT is(pg_temp.take(:f1, 'p_hand13b', 'hand13b-001') ->> 'amount_minor', '300000', 'a payout made after the chargeback');
SELECT is(pg_temp.record(:f1, 'p_hand13b', 'hand13b-back', 'not_sent', NULL, NULL, 'Called away'), 'requested',
  'goes back on the list like any other');
SELECT pg_temp.take(:f1, 'p_hand13b', 'hand13b-002');
SELECT pg_temp.record(:f1, 'p_hand13b', 'hand13b-paid', 'paid', 'GTB 0013');

-- A tip's chargeback takes back the tip and nothing of the job.
INSERT INTO public.remote_config (key, value, client_visible) VALUES ('tip_window_days', '60', false)
ON CONFLICT (key, country_code) DO UPDATE SET value = excluded.value;
SELECT pg_temp.paid_out('hand14');
SELECT pg_temp.as_user('e14b0001-0000-4000-8000-000000000001');
INSERT INTO po SELECT 'hand14_tip', public.add_tip('key-149h-tip-hand14', pg_temp.id('hand14'), 100000);
SELECT pg_temp.as_nobody();
SELECT private.record_gateway_checkout(pg_temp.id('hand14_tip'), 'flutterwave', 'suskii-149h-tip1', NULL);
SELECT private.capture_payment('flutterwave', 'suskii-149h-tip1', 100000, 'NGN', 1400, 'ch-149h-tip1');
SELECT ok(public.gateway_record_chargeback(pg_temp.id('hand14_tip'), 0, 'fraud') IS NOT NULL, 'the bank takes a tip back');
SELECT is(pg_temp.ended('p_hand14'), 'requested settlement_pending -', 'the payout for the job stays');
SELECT pg_temp.take(:f1, 'p_hand14', 'hand14-0001');
SELECT pg_temp.record(:f1, 'p_hand14', 'hand14-paid', 'paid', 'GTB 0014');

-- The provider takes the account away while three payouts to it wait.
SELECT pg_temp.paid_out('hand7');
SELECT pg_temp.paid_out('hand8');
SELECT pg_temp.paid_out('hand9');
SELECT pg_temp.take(:f1, 'p_hand8', 'hand8-00001');
SELECT pg_temp.take(:f1, 'p_hand9', 'hand9-00001');
SELECT pg_temp.as_user(:p1);
SET LOCAL ROLE authenticated;
SELECT public.archive_payout_account('e14ba000-0000-4000-8000-000000000012');
RESET ROLE;
SELECT pg_temp.as_nobody();
SELECT is(pg_temp.is_now('p_hand7') || ', ' || pg_temp.is_now('p_hand8'),
  'failed settlement_pending, submitted settlement_pending',
  'one that nobody has taken does not go to a removed account; one that somebody is paying is theirs to answer for');
UPDATE public.payouts SET created_at = created_at - interval '1 hour' WHERE id = pg_temp.id('p_hand7');
SELECT private.pay_out_settled_jobs();
INSERT INTO po SELECT 'p_hand7b', p.id FROM public.payouts p
WHERE p.request_id = pg_temp.id('hand7') AND p.id <> pg_temp.id('p_hand7');
SELECT is(pg_temp.take(:f1, 'p_hand7b', 'hand7b-0001') ->> 'account_number', '0149500002',
  'the next run pays the job to the account they have left');
SELECT pg_temp.record(:f1, 'p_hand7b', 'hand7b-paid', 'paid', 'GTB 0008');
SELECT is(pg_temp.record(:f1, 'p_hand9', 'hand9-paid', 'paid', 'GTB 0009'), 'succeeded',
  'what that person had sent by then is written down');
SELECT is(pg_temp.err(format('SELECT pg_temp.take(%L, ''p_hand8'', ''hand8-00002'')', :f1)), 'ERR_PAYOUT_ACCOUNT_NOT_FOUND',
  'after a reload they are not given the removed account''s number again');
UPDATE public.payout_accounts SET archived_at = NULL WHERE id = 'e14ba000-0000-4000-8000-000000000012';
SELECT is(pg_temp.err(format('SELECT pg_temp.take(%L, ''p_hand8'', ''hand8-00003'')', :f1)), 'ERR_PAYOUT_ACCOUNT_NOT_FOUND',
  'nor when its owner has added it again and nobody has checked it');
UPDATE public.payout_accounts SET archived_at = now() WHERE id = 'e14ba000-0000-4000-8000-000000000012';
SELECT is(pg_temp.record(:f1, 'p_hand8', 'hand8-notsent', 'not_sent', NULL, NULL, 'Called away'), 'failed',
  'what they had not sent does not go back on the list for that account');
SELECT is((SELECT p.failure_reason_key FROM public.payouts p WHERE p.id = pg_temp.id('p_hand8')) || ' ' || pg_temp.is_now('p_hand8'),
  'gateway_account_invalid failed settlement_pending', 'but ends like the one that nobody had taken');
UPDATE public.payouts SET created_at = created_at - interval '1 hour' WHERE id = pg_temp.id('p_hand8');
SELECT private.pay_out_settled_jobs();
INSERT INTO po SELECT 'p_hand8b', p.id FROM public.payouts p
WHERE p.request_id = pg_temp.id('hand8') AND p.id <> pg_temp.id('p_hand8');
SELECT is(pg_temp.take(:f1, 'p_hand8b', 'hand8b-0001') ->> 'account_number', '0149500002',
  'and the next run pays the account they have now');
SELECT pg_temp.record(:f1, 'p_hand8b', 'hand8b-paid', 'paid', 'GTB 0010');

-- One's own.
SELECT pg_temp.earn(:owner, 500000, 'key-149h-earnings-8');
SELECT pg_temp.as_user(:owner);
SET LOCAL ROLE authenticated;
SELECT public.request_withdrawal('key-149h-withdraw-own1', 'provider_earnings', 500000,
  'e14ba000-0000-4000-8000-000000000008');
RESET ROLE;
SELECT pg_temp.as_nobody();
INSERT INTO po SELECT 'own', p.id FROM public.payouts p WHERE p.beneficiary_id = :owner;
SELECT is(pg_temp.listed(:owner, 'own') ->> 'blocked_reason', 'own_payout', 'staff who also earn see their own payout');
SELECT is(pg_temp.err(format('SELECT pg_temp.take(%L, ''own'', ''own-000001'')', :owner)), 'ERR_PERMISSION_DENIED',
  'and cannot pay it, not even the owner');
SELECT pg_temp.take(:f1, 'own', 'own-000002');
SELECT is(pg_temp.err(format('SELECT pg_temp.record(%L, ''own'', ''own-paid-1'', ''paid'', ''GTB 0007'')', :owner)),
  'ERR_PERMISSION_DENIED', 'or answer for the person who does');
SELECT is(pg_temp.record(:f1, 'own', 'own-paid-2', 'paid', 'GTB 0007'), 'succeeded', 'somebody else pays it');

-- Rwanda, by mobile money and without decimals, with a switch of its own.
SELECT pg_temp.earn('e14b0009-0000-4000-8000-000000000009', 60000, 'key-149h-earnings-9', 'RWF');
SELECT pg_temp.switch('RW', 'true');
SELECT pg_temp.switch('NG', 'false');
SELECT pg_temp.as_user('e14b0009-0000-4000-8000-000000000009');
SET LOCAL ROLE authenticated;
SELECT public.request_withdrawal('key-149h-withdraw-rw01', 'provider_earnings', 50000,
  'e14ba000-0000-4000-8000-000000000009');
RESET ROLE;
SELECT pg_temp.as_nobody();
INSERT INTO po SELECT 'rw', p.id FROM public.payouts p WHERE p.beneficiary_id = 'e14b0009-0000-4000-8000-000000000009';
SELECT is((SELECT t ->> 'account_number' || ' ' || (t ->> 'rail') || ' ' || (t ->> 'amount_minor') || ' ' || (t ->> 'currency')
           FROM pg_temp.take(:frw, 'rw', 'rw-0000001') t), '250780149509 mobile_money 50000 RWF',
  'the officer for Rwanda pays it to the phone number');
SELECT pg_temp.record(:frw, 'rw', 'rw-paid', 'paid', 'MM-1', 250);
SELECT is(pg_temp.is_now('rw') || ' ' || pg_temp.books('platform_bank', 'RWF'), 'succeeded paid -50250',
  'from the company''s mobile money, in francs');

-- ---------------------------------------------------------------------------------------------
-- An account nobody has checked.
-- ---------------------------------------------------------------------------------------------
INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext, account_blind_index,
                                    account_masked, institution_code, institution_name, holder_name, is_default,
                                    name_check, created_at)
SELECT a.id, 'e14b0010-0000-4000-8000-000000000010', 'NG', 'bank', private.seal('payout_account', a.number, a.id::text),
       private.blind_index('payout_account', a.number), private.mask_tail(a.number, 4), '058', 'Test Bank', a.holder,
       a.first, a.said, now() - a.age
FROM (VALUES ('e14ba000-0000-4000-8000-000000000010'::uuid, '0149500010', 'Provider Three Ltd', true, NULL, interval '20 minutes'),
             ('e14ba000-0000-4000-8000-000000000020', '0149500020', 'Provider Three', false, 'failed', interval '15 minutes'),
             ('e14ba000-0000-4000-8000-000000000030', '0149500030', 'Provider Three', false, NULL, interval '5 minutes'))
  a (id, number, holder, first, said, age);
CREATE FUNCTION pg_temp.unchecked(p_by text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE v text;
BEGIN
  PERFORM pg_temp.as_admin(p_by, '2 hours');
  SET LOCAL ROLE authenticated;
  SELECT string_agg(right(a.account_id::text, 2) || ':' || a.account_masked, ' ') INTO v
  FROM public.staff_unchecked_payout_accounts() a WHERE a.person_id = 'e14b0010-0000-4000-8000-000000000010';
  RESET ROLE;
  PERFORM pg_temp.as_nobody();
  RETURN coalesce(v, 'none');
END $fn$;
SELECT is(pg_temp.unchecked(:f1), 'none', 'while the gateway pays, its answer is waited for');
SELECT pg_temp.switch('NG', 'true');
SELECT is(pg_temp.unchecked(:f1),
  '10:' || private.mask_tail('0149500010', 4) || ' 20:' || private.mask_tail('0149500020', 4),
  'where payouts are made by hand, staff see each account not checked after ten minutes, oldest first');
SELECT is(pg_temp.unchecked(:frw), 'none', 'in their own countries');

CREATE FUNCTION pg_temp.open_account(p_by text, p_account text, p_key text) RETURNS jsonb LANGUAGE plpgsql AS $fn$
DECLARE v jsonb;
BEGIN
  PERFORM pg_temp.as_admin(p_by);
  SET LOCAL ROLE authenticated;
  v := public.staff_open_payout_account('key-149h-open-' || p_key, ('e14ba000-0000-4000-8000-0000000000' || p_account)::uuid);
  RESET ROLE;
  PERFORM pg_temp.as_nobody();
  RETURN v;
END $fn$;
CREATE FUNCTION pg_temp.confirm(p_by text, p_account text, p_key text, p_matches boolean, p_seen text,
                                p_note text DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql AS $fn$
DECLARE v jsonb;
BEGIN
  PERFORM pg_temp.as_admin(p_by);
  SET LOCAL ROLE authenticated;
  v := public.staff_confirm_payout_account('key-149h-confirm-' || p_key,
    ('e14ba000-0000-4000-8000-0000000000' || p_account)::uuid, p_matches, p_seen, p_note);
  RESET ROLE;
  PERFORM pg_temp.as_nobody();
  RETURN v;
END $fn$;
SELECT is(pg_temp.open_account(:f1, '10', '10-00001'),
  jsonb_build_object('account_id', 'e14ba000-0000-4000-8000-000000000010', 'account_number', '0149500010',
    'holder_name', 'Provider Three Ltd', 'institution_name', 'Test Bank', 'rail', 'bank'),
  'the number, to type into the bank''s app');
SELECT pg_temp.open_account(:f1, '10', '10-00001');
SELECT is((SELECT count(*)::int || ' ' || min(l.reason_code) FROM audit.log l WHERE l.action = 'payout_account.opened'
           AND l.target_id = 'e14ba000-0000-4000-8000-000000000010'), '2 staff_name_check',
  'on the record each time, the same request included');
SELECT is((SELECT count(*)::int FROM private.idempotency_keys k WHERE k.key LIKE 'key-149h-%'
             AND k.response::text LIKE '%0149500010%'), 0, 'and never in a stored answer');
-- The gateway has not given up on it.
SELECT private.emit_event('payout', 'e14ba000-0000-4000-8000-000000000010', 'payout_account.registered',
  jsonb_build_object('payout_account_id', 'e14ba000-0000-4000-8000-000000000010'));
SELECT is(pg_temp.err(format('SELECT pg_temp.confirm(%L, ''10'', ''10-bad01'', NULL, ''Provider Three Ltd'')', :f1)) || ' '
          || pg_temp.err(format('SELECT pg_temp.confirm(%L, ''10'', ''10-bad02'', true, '' '')', :f1)),
  'ERR_INVALID_ARGUMENT ERR_INVALID_ARGUMENT', 'an answer says yes or no, and what the app showed');
SELECT is(pg_temp.confirm(:f1, '10', '10-00001', true, 'PROVIDER THREE LTD', 'Same company')
          - 'verified_at', jsonb_build_object('account_id', 'e14ba000-0000-4000-8000-000000000010', 'name_check', 'staff'),
  'the names match');
SELECT is((SELECT (pa.verified_at IS NOT NULL)::text || ' ' || pa.holder_name FROM public.payout_accounts pa
           WHERE pa.id = 'e14ba000-0000-4000-8000-000000000010')
          || ' ' || pg_temp.told('e14b0010-0000-4000-8000-000000000010', 'payout_account.verified'),
  'true Provider Three Ltd 1', 'the account can be paid, and its owner is told');
SELECT results_eq(
  $$SELECT c.checked_by::text, c.matches, c.holder_name, c.name_seen, c.note FROM private.payout_account_checks c$$,
  $$VALUES ('e14b0004-0000-4000-8000-000000000004', true, 'Provider Three Ltd', 'PROVIDER THREE LTD', 'Same company')$$,
  'who compared which names is kept');
SELECT is((SELECT count(*)::int FROM audit.log l WHERE l.action = 'payout_account.checked_by_staff'
           AND l.target_id = 'e14ba000-0000-4000-8000-000000000010' AND l.after = '{"matches": true}'::jsonb), 1,
  'and the audit log says that it was done, without either name');
SELECT is((SELECT count(*)::int FROM public.gateway_claim_outbox(ARRAY['payout'], 500) c
           WHERE c.event_type = 'payout_account.registered' AND c.aggregate_id = 'e14ba000-0000-4000-8000-000000000010'), 0,
  'the gateway is not asked any more, so a late answer cannot undo it');
SELECT is(pg_temp.err(format('SELECT pg_temp.confirm(%L, ''10'', ''10-00002'', false, ''Somebody'')', :f2)) || ' '
          || pg_temp.err(format('SELECT pg_temp.open_account(%L, ''10'', ''10-00002'')', :f2)),
  'ERR_ILLEGAL_TRANSITION ERR_ILLEGAL_TRANSITION', 'a checked account is not opened or answered for again');

SELECT is(pg_temp.confirm(:f1, '20', '20-00001', false, 'Somebody Else') ,
  jsonb_build_object('account_id', 'e14ba000-0000-4000-8000-000000000020', 'name_check', 'failed', 'verified_at', NULL),
  'another name');
SELECT is(pg_temp.told('e14b0010-0000-4000-8000-000000000010', 'payout_account.failed') || ' ' || pg_temp.unchecked(:f1),
  '1 none', 'its owner is told to change it, and it leaves the list');
UPDATE public.payout_accounts SET holder_name = 'Somebody Else' WHERE id = 'e14ba000-0000-4000-8000-000000000020';
SELECT is(pg_temp.unchecked(:f1), '20:' || private.mask_tail('0149500020', 4), 'until they give another name');
SELECT is(pg_temp.err(format('SELECT pg_temp.confirm(%L, ''20'', ''20-rw001'', true, ''Somebody Else'')', :frw)),
  'ERR_PAYOUT_ACCOUNT_NOT_FOUND', 'an officer for another country cannot answer for it');
UPDATE public.payout_accounts SET user_id = :owner WHERE id = 'e14ba000-0000-4000-8000-000000000020';
SELECT is(pg_temp.err(format('SELECT pg_temp.confirm(%L, ''20'', ''20-own01'', true, ''Somebody Else'')', :owner)),
  'ERR_PERMISSION_DENIED', 'nobody checks their own account');
UPDATE public.payout_accounts SET user_id = 'e14b0010-0000-4000-8000-000000000010', archived_at = now()
WHERE id = 'e14ba000-0000-4000-8000-000000000020';
SELECT is(pg_temp.err(format('SELECT pg_temp.open_account(%L, ''20'', ''20-gone1'')', :f1)), 'ERR_PAYOUT_ACCOUNT_NOT_FOUND',
  'and one its owner took away is gone');

-- The gateway will not check accounts: where payouts are made by hand it is not asked eight times.
CREATE FUNCTION pg_temp.enquiry(p_reason text) RETURNS boolean LANGUAGE plpgsql AS $fn$
DECLARE v_event bigint; v_open boolean;
BEGIN
  PERFORM private.emit_event('payout', 'e14ba000-0000-4000-8000-000000000030', 'payout_account.registered',
    jsonb_build_object('payout_account_id', 'e14ba000-0000-4000-8000-000000000030'));
  SELECT c.id INTO v_event FROM public.gateway_claim_outbox(ARRAY['payout'], 500) c
  WHERE c.event_type = 'payout_account.registered' AND c.aggregate_id = 'e14ba000-0000-4000-8000-000000000030';
  PERFORM public.gateway_fail_outbox(v_event, p_reason, true);
  SELECT o.dispatched_at IS NULL INTO v_open FROM private.outbox o WHERE o.id = v_event;
  UPDATE private.outbox o SET dispatched_at = now() WHERE o.id = v_event;
  RETURN v_open;
END $fn$;
SELECT is(pg_temp.enquiry('gateway_not_enabled'), false, 'the gateway refuses to check accounts: staff do, so it is not asked again');
SELECT is(pg_temp.enquiry('gateway_timeout'), true, 'an unclear answer is asked for again');
SELECT pg_temp.switch('NG', 'false');
SELECT is(pg_temp.enquiry('gateway_not_enabled'), true, 'and so is a refusal where nobody pays by hand');
SELECT is(pg_temp.err(format('SELECT pg_temp.open_account(%L, ''30'', ''30-off01'')', :f1)), 'ERR_ILLEGAL_TRANSITION',
  'nor may staff open an account there');

-- ---------------------------------------------------------------------------------------------
-- The alarm and the dashboard.
-- ---------------------------------------------------------------------------------------------
CREATE FUNCTION pg_temp.alarm() RETURNS jsonb LANGUAGE sql STABLE AS $fn$
  SELECT public.get_money_alarm() #> '{checks,payouts_by_hand}';
$fn$;
CREATE FUNCTION pg_temp.waiting(p_by text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE v text;
BEGIN
  PERFORM pg_temp.as_admin(p_by, '2 hours');
  SET LOCAL ROLE authenticated;
  SELECT coalesce(o.payouts_by_hand_waiting::text, 'not for them') INTO v FROM public.admin_overview() o WHERE o.country_code = 'NG';
  RESET ROLE;
  PERFORM pg_temp.as_nobody();
  RETURN v;
END $fn$;
SELECT is(pg_temp.alarm(), '{"status": "ok", "waiting": 0, "taken": 0, "blocked": 0, "account_unchecked": 0,
  "sum_minor": {}, "oldest_hours": null, "after_hours": 12}'::jsonb, 'with nothing to pay the alarm is quiet');
SELECT is(pg_temp.waiting(:f1), '0', 'and so is the dashboard');
SELECT pg_temp.switch('NG', 'true');

-- Finished jobs of a provider whose only account nobody has checked. No payout can be made for them, so no
-- list of payouts shows them.
CREATE FUNCTION pg_temp.new_account(p_account text, p_age interval) RETURNS void LANGUAGE sql AS $fn$
  UPDATE public.payout_accounts SET is_default = false WHERE user_id = 'e14b0011-0000-4000-8000-000000000011';
  INSERT INTO public.payout_accounts (id, user_id, country_code, rail, account_ciphertext, account_blind_index,
                                      account_masked, institution_code, holder_name, is_default, created_at)
  SELECT a.id, 'e14b0011-0000-4000-8000-000000000011', 'NG', 'bank',
         private.seal('payout_account', '01495000' || p_account, a.id::text),
         private.blind_index('payout_account', '01495000' || p_account),
         private.mask_tail('01495000' || p_account, 4), '058', 'Provider Four', true, now() - p_age
  FROM (SELECT ('e14ba000-0000-4000-8000-0000000000' || p_account)::uuid AS id) a;
$fn$;
CREATE FUNCTION pg_temp.share(p_tag text) RETURNS bigint LANGUAGE sql STABLE AS $fn$
  SELECT j.net_minor - coalesce(j.actual_gateway_fee_minor, 0) FROM public.jobs j WHERE j.request_id = pg_temp.id(p_tag);
$fn$;
-- What the alarm says about them: the status, how many, how much and since when.
CREATE FUNCTION pg_temp.unpaid() RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT concat_ws(' ', a ->> 'status', a ->> 'account_unchecked', a #>> '{sum_minor,NGN}', a ->> 'oldest_hours')
  FROM pg_temp.alarm() a;
$fn$;
CREATE FUNCTION pg_temp.waits_for(p_account text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE v text;
BEGIN
  PERFORM pg_temp.as_admin('e14b0004-0000-4000-8000-000000000004', '2 hours');
  SET LOCAL ROLE authenticated;
  SELECT concat_ws(' ', to_jsonb(a) ->> 'waiting_minor', to_jsonb(a) ->> 'currency') INTO v
  FROM public.staff_unchecked_payout_accounts() a WHERE right(a.account_id::text, 2) = p_account;
  RESET ROLE;
  PERFORM pg_temp.as_nobody();
  RETURN coalesce(v, 'not listed');
END $fn$;
SELECT pg_temp.new_account('40', '20 minutes');
SELECT pg_temp.settled_job('wait1', :p4);
SELECT pg_temp.settled_job('wait2', :p4);
UPDATE public.jobs SET confirmed_at = now() - interval '31 days' WHERE request_id = pg_temp.id('wait1');
SELECT is(private.pay_out_settled_jobs(), 0, 'no payout is made to an account nobody has checked');
SELECT is(pg_temp.unpaid(), format('warn 2 %s 0', pg_temp.share('wait1') + pg_temp.share('wait2')),
  'but the money that waits for the check is in the alarm');
SELECT is(pg_temp.waiting(:f1) || ', ' || pg_temp.waiting(:owner) || ', ' || pg_temp.waiting(:support), '2, 2, not for them',
  'and on the dashboard');
SELECT is(pg_temp.waits_for('40'), format('%s NGN', pg_temp.share('wait1') + pg_temp.share('wait2')),
  'and staff see how much waits for the account');
-- Yesterday can be last month, which has no partition until something needs one.
CREATE TABLE public.job_events_backdated PARTITION OF public.job_events DEFAULT;
ALTER TABLE public.job_events DISABLE TRIGGER job_events_no_update_delete;
UPDATE public.job_events SET created_at = now() - interval '13 hours' WHERE request_id = pg_temp.id('wait1');
UPDATE public.payout_accounts SET created_at = now() - interval '5 hours'
WHERE id = 'e14ba000-0000-4000-8000-000000000040';
SELECT is(pg_temp.unpaid(), format('warn 2 %s 5', pg_temp.share('wait1') + pg_temp.share('wait2')),
  'it waits from the day the account was added');
UPDATE public.payout_accounts SET created_at = now() - interval '9 days'
WHERE id = 'e14ba000-0000-4000-8000-000000000040';
SELECT is(pg_temp.unpaid(), format('fail 2 %s 13', pg_temp.share('wait1') + pg_temp.share('wait2')),
  'or from the release of the money, if that was later, and after twelve hours the alarm fails');
SELECT pg_temp.new_account('50', '1 hour');
SELECT is(pg_temp.unpaid() || ', ' || pg_temp.waiting(:f1),
  format('fail 2 %s 13, 2', pg_temp.share('wait1') + pg_temp.share('wait2')), 'a second account does not count them twice');
SELECT pg_temp.earn(:p4, -pg_temp.share('wait2') - 100, 'key-149h-taken-back-w1');
SELECT is(pg_temp.unpaid(), format('fail 1 %s 13', pg_temp.share('wait1') - 100), 'nor does it say more than the balance holds');
SELECT pg_temp.earn(:p4, pg_temp.share('wait2') + 100, 'key-149h-given-back-w1');
SELECT pg_temp.review('wait1');
SELECT is(pg_temp.unpaid(), format('warn 1 %s 0', pg_temp.share('wait2')), 'one with a chargeback under review waits for finance');
UPDATE public.payment_exceptions SET resolved_at = now(), resolution = 'Won' WHERE payment_id = pg_temp.id('wait1_pay');
SELECT pg_temp.confirm(:f1, '40', '40-00001', false, 'Somebody Else');
SELECT pg_temp.confirm(:f1, '50', '50-00001', false, 'Somebody Else');
SELECT is(pg_temp.unpaid() || ', ' || pg_temp.waiting(:f1), 'ok 0, 0', 'accounts in another name are the provider''s to change');
UPDATE public.payout_accounts SET holder_name = 'Somebody Else' WHERE id = 'e14ba000-0000-4000-8000-000000000050';
SELECT is(pg_temp.unpaid(), format('warn 2 %s 1', pg_temp.share('wait1') + pg_temp.share('wait2')),
  'and once they have, the money waits for staff again');
SELECT pg_temp.confirm(:f1, '50', '50-00002', true, 'Somebody Else');
SELECT is(private.pay_out_settled_jobs(), 2, 'with the account checked, both are paid out');
INSERT INTO po SELECT 'p_' || t.tag, p.id FROM public.payouts p
JOIN (VALUES ('wait1'), ('wait2')) t (tag) ON p.request_id = pg_temp.id(t.tag);
SELECT pg_temp.take(:f1, 'p_wait1', 'wait1-00001');
SELECT pg_temp.record(:f1, 'p_wait1', 'wait1-paid', 'paid', 'GTB 0040');
SELECT pg_temp.take(:f1, 'p_wait2', 'wait2-00001');
-- The bank refuses that account after all, and the provider adds another.
SELECT pg_temp.record(:f1, 'p_wait2', 'wait2-refused', 'refused', NULL, NULL, 'Account closed');
SELECT is(pg_temp.unpaid(), 'ok 0', 'a job whose account the bank refused waits for the provider');
SELECT pg_temp.new_account('60', '13 hours');
UPDATE public.job_events SET created_at = now() - interval '14 hours' WHERE request_id = pg_temp.id('wait2');
SELECT is(pg_temp.unpaid(), format('fail 1 %s 13', pg_temp.share('wait2')), 'until there is another account to check');
SELECT pg_temp.confirm(:f1, '60', '60-00001', true, 'Provider Four');
UPDATE public.payouts SET created_at = created_at - interval '1 hour' WHERE id = pg_temp.id('p_wait2');
SELECT private.pay_out_settled_jobs();
INSERT INTO po SELECT 'p_wait2b', p.id FROM public.payouts p
WHERE p.request_id = pg_temp.id('wait2') AND p.id <> pg_temp.id('p_wait2');
SELECT pg_temp.take(:f1, 'p_wait2b', 'wait2b-0001');
SELECT pg_temp.record(:f1, 'p_wait2b', 'wait2b-paid', 'paid', 'GTB 0041');
SELECT is(pg_temp.unpaid(), 'ok 0', 'checked and paid, it is off the alarm');

SELECT pg_temp.paid_out('late1');
SELECT pg_temp.paid_out('late2');
SELECT is(pg_temp.alarm() - 'sum_minor' || jsonb_build_object('sum', pg_temp.alarm() #>> '{sum_minor,NGN}'),
  jsonb_build_object('status', 'warn', 'waiting', 2, 'taken', 0, 'blocked', 0, 'account_unchecked', 0,
    'oldest_hours', 0, 'after_hours', 12,
    'sum', (SELECT sum(p.amount_minor)::text FROM public.payouts p WHERE p.gateway = 'manual' AND p.status = 'requested')),
  'the first one warns, and says how much is waiting');
SELECT is(pg_temp.waiting(:f1) || ', ' || pg_temp.waiting(:owner) || ', ' || pg_temp.waiting(:support), '2, 2, not for them',
  'the dashboard counts them for the people who can pay them');
SELECT is(public.get_money_alarm() ->> 'status' <> 'ok', true, 'and the money alarm says that something waits');
UPDATE public.payouts SET created_at = now() - interval '13 hours' WHERE id = pg_temp.id('p_late1');
SELECT is((SELECT (a ->> 'status') || ' ' || (a ->> 'oldest_hours') FROM pg_temp.alarm() a), 'fail 13', 'after twelve hours it fails');
SELECT pg_temp.review('late1');
SELECT is((SELECT (a ->> 'status') || ' ' || (a ->> 'blocked') || ' ' || (a ->> 'oldest_hours') FROM pg_temp.alarm() a), 'warn 1 0',
  'unless that one may not be paid now');
UPDATE public.payment_exceptions SET resolved_at = now(), resolution = 'Won' WHERE payment_id = pg_temp.id('late1_pay');
-- The provider may never earn back what the balance lacks, and until then neither is paid.
CREATE FUNCTION pg_temp.short() RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT concat_ws(' ', a ->> 'status', a ->> 'blocked', a ->> 'oldest_hours') FROM pg_temp.alarm() a;
$fn$;
SELECT pg_temp.earn(:p1, -100 - pg_temp.owed(:p1), 'key-149h-taken-back-3');
UPDATE public.payouts SET created_at = now() - interval '71 hours' WHERE id = pg_temp.id('p_late1');
SELECT is(pg_temp.short(), 'warn 2', 'nor one that the balance does not cover');
UPDATE public.payouts SET created_at = now() - interval '73 hours' WHERE id = pg_temp.id('p_late1');
SELECT is(pg_temp.short(), 'fail 2 73', 'but after three days a person has to end one of them');
SELECT private.record_payout_result(pg_temp.id('p_late2'), 'failed', 'manual', NULL, 0, 'charged_back');
SELECT is(pg_temp.listed(:f1, 'p_late1') -> 'blocked_reason', 'null'::jsonb, 'with the newer one ended, the older one can be paid');
SELECT is(private.pay_out_settled_jobs(), 1, 'and the next run pays the other job');
SELECT is((SELECT p.amount_minor FROM public.payouts p WHERE p.request_id = pg_temp.id('late2') AND p.status = 'requested'),
  pg_temp.share('late2') - 100, 'what the balance still holds');
UPDATE public.payouts SET created_at = now() - interval '13 hours' WHERE id = pg_temp.id('p_late1');
SELECT pg_temp.take(:f1, 'p_late1', 'late1-0001');
SELECT pg_temp.review('late1');
SELECT is((SELECT (a ->> 'status') || ' ' || (a ->> 'taken') || ' ' || (a ->> 'oldest_hours') FROM pg_temp.alarm() a), 'fail 1 13',
  'one somebody has taken must be answered for either way');
INSERT INTO public.remote_config (key, value, client_visible) VALUES ('payouts.by_hand_alarm_hours', '24', false);
SELECT is(pg_temp.alarm() ->> 'status', 'warn', 'the hours can be changed');
UPDATE public.remote_config SET value = '0' WHERE key = 'payouts.by_hand_alarm_hours';
SELECT is(pg_temp.alarm() ->> 'status', 'skipped', 'and 0 turns it off');

SELECT is((SELECT count(*)::int FROM ledger.reconcile()), 0, 'after all of it, the books balance');
SELECT * FROM finish();
ROLLBACK;
