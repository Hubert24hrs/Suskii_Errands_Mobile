-- Flutterwave and the in-app model (ADR-0034, owner 2026-12-05): 10% commission, the platform
-- carries the gateway's fees so the provider gets exactly 90%, captures that check amount and
-- currency and record what they cannot apply, payout accounts sealed in the database and opened
-- only by the worker, Rwanda's MoMo and Airtel, and the balance bugs the migration fixes.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(58);

CREATE FUNCTION pg_temp.admin_claims(p_user text) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
    'amr', jsonb_build_array(jsonb_build_object(
      'method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text;
$fn$;
CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
$fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('f1111111-1111-4111-8111-111111111111', '2348000000981'),   -- NG customer
  ('f2222222-2222-4222-8222-222222222222', '2348000000982'),   -- NG provider
  ('f3333333-3333-4333-8333-333333333333', '250780000983'),    -- RW provider
  ('f4444444-4444-4444-8444-444444444444', '2348000000984');   -- finance officer
UPDATE public.profiles SET country_code = 'NG', customer_verification = 'verified'
WHERE user_id = 'f1111111-1111-4111-8111-111111111111';
UPDATE public.profiles SET country_code = 'NG', provider_verification = 'verified'
WHERE user_id = 'f2222222-2222-4222-8222-222222222222';
UPDATE public.profiles SET country_code = 'RW', provider_verification = 'verified'
WHERE user_id = 'f3333333-3333-4333-8333-333333333333';
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id = 'f4444444-4444-4444-8444-444444444444';
INSERT INTO public.provider_profiles (user_id) VALUES
  ('f2222222-2222-4222-8222-222222222222'), ('f3333333-3333-4333-8333-333333333333');
INSERT INTO public.admin_users (user_id, roles) VALUES
  ('f4444444-4444-4444-8444-444444444444', ARRAY['finance_officer']::public.admin_role[]);
UPDATE public.countries SET config = jsonb_set(config, '{client,payment_mode}', '"in_app"')
WHERE code IN ('NG', 'RW');

CREATE TEMP TABLE fw (name text PRIMARY KEY, id uuid);
GRANT ALL ON fw TO authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Terms.
-- ---------------------------------------------------------------------------
SELECT is(private.remote_config_int('commission_rate_bps'), 1000, 'the commission is 10%');
SELECT is(private.remote_config_text('gateway_fee_bearer'), 'platform',
  'and Suskii carries the gateway''s fees');

-- ---------------------------------------------------------------------------
-- Where a Nigerian provider is paid.
-- ---------------------------------------------------------------------------
SELECT pg_temp.as_user('f2222222-2222-4222-8222-222222222222');
SET LOCAL ROLE authenticated;
INSERT INTO fw VALUES ('ng_acct', public.add_payout_account('key-fw-acct-ng-0000001', 'bank', '058',
  'GTBank', '0123 456 789', 'Ada Obi'));
SELECT ok((SELECT id FROM fw WHERE name = 'ng_acct') IS NOT NULL,
  'a provider adds a bank account by typing its number');
SELECT is((SELECT right(account_masked, 4) FROM public.payout_accounts
           WHERE id = (SELECT id FROM fw WHERE name = 'ng_acct')), '6789',
  'and sees it back masked');
SELECT is((SELECT position('012345' IN account_masked) FROM public.payout_accounts
           WHERE id = (SELECT id FROM fw WHERE name = 'ng_acct')), 0,
  'with nothing but the last four showing');
SELECT throws_ok($$SELECT account_ciphertext FROM public.payout_accounts LIMIT 1$$, '42501', NULL,
  'the sealed number is readable by nobody');
SELECT is(public.add_payout_account('key-fw-acct-ng-0000001', 'bank', '058', 'GTBank',
            '0123456789', 'Ada Obi'), (SELECT id FROM fw WHERE name = 'ng_acct'),
  'a retry with the same key is the same account');
SELECT throws_ok($$SELECT public.add_payout_account('key-fw-acct-ng-0000002', 'bank', '058',
    'GTBank', '0123456789', 'Ada Obi')$$, '22023', 'ERR_INVALID_ARGUMENT',
  'the same account twice is refused');
SELECT throws_ok($$SELECT public.add_payout_account('key-fw-acct-ng-0000003', 'bank', '058',
    'GTBank', '012345678', 'Ada Obi')$$, '22023', 'ERR_INVALID_ARGUMENT',
  'a Nigerian account number is ten digits');
SELECT throws_ok($$SELECT public.add_payout_account('key-fw-acct-ng-0000004', 'mobile_money',
    'MTN', 'MTN', '2348031234567', 'Ada Obi')$$, '22023', 'ERR_INVALID_ARGUMENT',
  'mobile money is only offered where the country names its operators');
SELECT is((SELECT verified_at FROM public.payout_accounts
           WHERE id = (SELECT id FROM fw WHERE name = 'ng_acct')), NULL,
  'unverified until the gateway answers');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM private.outbox WHERE event_type = 'payout_account.registered'
             AND aggregate_id = (SELECT id FROM fw WHERE name = 'ng_acct')::text), 1,
  'and the name enquiry is queued once');

-- ---------------------------------------------------------------------------
-- Rwanda: MTN MoMo and Airtel Money.
-- ---------------------------------------------------------------------------
SELECT pg_temp.as_user('f3333333-3333-4333-8333-333333333333');
SET LOCAL ROLE authenticated;
INSERT INTO fw VALUES ('rw_momo', public.add_payout_account('key-fw-acct-rw-0000001', 'mobile_money',
  'MTN', 'MTN MoMo', '078 123 4567', 'Jean Mugisha'));
SELECT ok((SELECT id FROM fw WHERE name = 'rw_momo') IS NOT NULL,
  'a Rwandan provider adds an MTN MoMo number in its local form');
SELECT ok(public.add_payout_account('key-fw-acct-rw-0000002', 'mobile_money', 'MPS',
  'Airtel Money', '0731234567', 'Jean Mugisha', false) IS NOT NULL, 'and an Airtel Money number');
SELECT throws_ok($$SELECT public.add_payout_account('key-fw-acct-rw-0000003', 'mobile_money',
    'XYZ', 'Nobody', '0781111111', 'Jean Mugisha')$$, '22023', 'ERR_INVALID_ARGUMENT',
  'an operator Rwanda does not pay out to is refused');
SELECT throws_ok($$SELECT public.add_payout_account('key-fw-acct-rw-0000004', 'mobile_money',
    'MTN', 'MTN MoMo', '0681234567', 'Jean Mugisha')$$, '22023', 'ERR_INVALID_ARGUMENT',
  'and a number that is not a Rwandan mobile number');
SELECT is((SELECT is_default FROM public.payout_accounts
           WHERE id = (SELECT id FROM fw WHERE name = 'rw_momo')), true,
  'the first account stays the default when the second asks not to be');
SELECT throws_ok(format($$SELECT * FROM public.gateway_payout_account_target(%L)$$,
    (SELECT id FROM fw WHERE name = 'rw_momo')), '42501', NULL,
  'a provider cannot open even their own number through the worker''s door');
RESET ROLE;

SET LOCAL ROLE service_role;
SELECT is((SELECT account_number FROM public.gateway_payout_account_target(
             (SELECT id FROM fw WHERE name = 'rw_momo'))), '250781234567',
  'the worker opens it in the international form Flutterwave addresses');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM audit.log WHERE action = 'payout_account.opened'
             AND target_id = (SELECT id FROM fw WHERE name = 'rw_momo')::text), 1,
  'and the open is audited');
SELECT ok(private.record_payout_account_check((SELECT id FROM fw WHERE name = 'rw_momo'), true,
  NULL, 'not_available'), 'Rwanda has no name enquiry, which is an answer');
SELECT is((SELECT name_check FROM public.payout_accounts
           WHERE id = (SELECT id FROM fw WHERE name = 'rw_momo')), 'not_available',
  'recorded as not checkable, so the app can say so');
SELECT ok((SELECT verified_at IS NOT NULL FROM public.payout_accounts
           WHERE id = (SELECT id FROM fw WHERE name = 'rw_momo')),
  'and the account is usable');

-- Archived, then added again: the same row comes back and is checked from the start.
SELECT pg_temp.as_user('f3333333-3333-4333-8333-333333333333');
SET LOCAL ROLE authenticated;
SELECT ok(public.archive_payout_account((SELECT id FROM fw WHERE name = 'rw_momo')),
  'an account is archived, never deleted');
SELECT is((SELECT count(*)::int FROM public.payout_accounts
           WHERE user_id = 'f3333333-3333-4333-8333-333333333333' AND is_default), 1,
  'and another becomes the default');
SELECT is(public.add_payout_account('key-fw-acct-rw-0000005', 'mobile_money', 'MTN', 'MTN MoMo',
            '250781234567', 'Jean Mugisha'), (SELECT id FROM fw WHERE name = 'rw_momo'),
  'adding it again brings the same account back');
SELECT is((SELECT verified_at FROM public.payout_accounts
           WHERE id = (SELECT id FROM fw WHERE name = 'rw_momo')), NULL,
  'unverified again');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- A job paid through Flutterwave.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.agreed_job(p_tag text, p_amount bigint) RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
  v_payment uuid;
BEGIN
  PERFORM pg_temp.as_user('f1111111-1111-4111-8111-111111111111');
  v_request := public.create_request(p_idempotency_key => 'key-fw-req-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Deliver a parcel to Yaba',
    p_pickup_label => 'Yaba');
  PERFORM public.publish_request(v_request, 'key-fw-pub-' || p_tag);
  PERFORM pg_temp.as_user('f2222222-2222-4222-8222-222222222222');
  v_offer := public.create_offer('key-fw-off-' || p_tag, v_request, p_amount);
  PERFORM pg_temp.as_user('f1111111-1111-4111-8111-111111111111');
  PERFORM public.accept_offer('key-fw-acc-' || p_tag, v_offer);
  SELECT payment_id INTO v_payment FROM public.start_payment('key-fw-pay-' || p_tag, v_request);
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-' || p_tag,
    'https://checkout.flutterwave.com/v3/hosted/pay/' || p_tag);
  RETURN v_request;
END $fn$;

INSERT INTO fw VALUES ('job', pg_temp.agreed_job('a0000001', 1000000));
SELECT is((SELECT net_minor FROM public.jobs WHERE request_id = (SELECT id FROM fw WHERE name = 'job')),
  900000::bigint, 'a 10,000.00 job leaves 9,000.00 for the provider');

-- The customer pays the price and the 5% service charge on top (ADR-0040): 10,500.00.
SELECT is(private.capture_payment('flutterwave', 'suskii-a0000001', 1050000, 'USD', 14000, '555'),
  'exception:currency_mismatch', 'paid in the wrong currency: recorded, not held');
SELECT is(private.capture_payment('flutterwave', 'suskii-a0000001', 1000000, 'NGN', 14000, '555'),
  'exception:amount_mismatch', 'paid the price without the service charge: recorded, not held');
SELECT is((SELECT status FROM public.payments WHERE gateway_reference = 'suskii-a0000001'),
  'pending'::public.payment_status, 'and the payment is still waiting');
SELECT is(private.capture_payment('flutterwave', 'suskii-a0000001', 1050000, 'NGN', 14000, '555'),
  'held', 'the right amount in the right currency is held');
SELECT is(private.capture_payment('flutterwave', 'suskii-a0000001', 1050000, 'NGN', 14000, '555'),
  'already_held', 'and the webhook''s retry changes nothing');
SELECT is((SELECT gateway_charge_id FROM public.payments WHERE gateway_reference = 'suskii-a0000001'),
  '555', 'the charge id a refund will need is kept');
SELECT is((SELECT actual_gateway_fee_minor FROM public.jobs
           WHERE request_id = (SELECT id FROM fw WHERE name = 'job')), 0::bigint,
  'the 140.00 collection fee is not the provider''s');
SELECT is(private.capture_payment('flutterwave', 'nobody-knows-this', 100, 'NGN', 0, NULL),
  'exception:unknown_reference', 'a payment we never asked for is recorded too');

-- Confirmed, the dispute window passed, earnings recognised.
UPDATE public.requests SET status = 'confirmed' WHERE id = (SELECT id FROM fw WHERE name = 'job');
UPDATE public.jobs SET confirmed_at = now() - interval '30 days'
WHERE request_id = (SELECT id FROM fw WHERE name = 'job');
SELECT private.recognise_due_earnings();
SELECT is((SELECT -b.balance_minor FROM ledger.balances b
           JOIN ledger.accounts a ON a.id = b.account_id
           WHERE a.owner_id = 'f2222222-2222-4222-8222-222222222222'
             AND a.account_type = 'provider_earnings' AND a.currency = 'NGN'), 900000::bigint,
  'the provider is owed exactly 90%');
SELECT is((SELECT -b.balance_minor FROM ledger.balances b
           JOIN ledger.accounts a ON a.id = b.account_id
           WHERE a.account_type = 'service_charge_revenue' AND a.currency = 'NGN'), 50000::bigint,
  'and the customer''s 500.00 service charge is the platform''s own revenue');
SELECT is((SELECT count(*)::int FROM ledger.unbalanced_transactions()), 0, 'it balances');

-- ---------------------------------------------------------------------------
-- Paid out, and the balance cannot be spent twice.
-- ---------------------------------------------------------------------------
SELECT ok(private.record_payout_account_check((SELECT id FROM fw WHERE name = 'ng_acct'), true,
  'ADA OBI', 'matched'), 'the bank confirms the Nigerian account');
SELECT is(private.pay_out_settled_jobs(), 1, 'the settled job is paid out');
SELECT is((SELECT amount_minor FROM public.payouts
           WHERE request_id = (SELECT id FROM fw WHERE name = 'job')), 900000::bigint,
  'its own share, and only that');
SELECT is(private.pay_out_settled_jobs(), 0, 'and only once');

SELECT pg_temp.as_user('f2222222-2222-4222-8222-222222222222');
SET LOCAL ROLE authenticated;
SELECT is(public.available_balance('provider_earnings', 'NGN'), 0::bigint,
  'money on its way to the bank is not available to withdraw as well');
RESET ROLE;

INSERT INTO fw VALUES ('payout', (SELECT id FROM public.payouts
                                  WHERE request_id = (SELECT id FROM fw WHERE name = 'job')));
SELECT is(private.record_payout_result((SELECT id FROM fw WHERE name = 'payout'), 'succeeded',
            'flutterwave', 'suskii-payout-x', 5375),
  'succeeded'::public.payout_status, 'the transfer lands');
SELECT is((SELECT -b.balance_minor FROM ledger.balances b
           JOIN ledger.accounts a ON a.id = b.account_id
           WHERE a.owner_id = 'f2222222-2222-4222-8222-222222222222'
             AND a.account_type = 'provider_earnings' AND a.currency = 'NGN'), 0::bigint,
  'the provider received the whole 9,000.00: the transfer fee was on top');
SELECT is((SELECT b.balance_minor FROM ledger.balances b
           JOIN ledger.accounts a ON a.id = b.account_id
           WHERE a.account_type = 'gateway_fees' AND a.currency = 'NGN'), 19375::bigint,
  'and both fees are the platform''s');
SELECT is((SELECT count(*)::int FROM ledger.unbalanced_transactions()), 0, 'it balances');

-- ---------------------------------------------------------------------------
-- A charge the gateway declines, then pays anyway.
-- ---------------------------------------------------------------------------
INSERT INTO fw VALUES ('job2', pg_temp.agreed_job('a0000002', 500000));
SELECT ok(private.fail_gateway_payment('flutterwave', 'suskii-a0000002', 'gateway_declined'),
  'a declined charge ends the attempt');
SELECT is((SELECT status FROM public.requests WHERE id = (SELECT id FROM fw WHERE name = 'job2')),
  'agreed'::public.job_status, 'and the customer can try again');
SELECT is(private.capture_payment('flutterwave', 'suskii-a0000002', 525000, 'NGN', 7000, '777'),
  'held', 'a retry on the same checkout that succeeds still funds the job (audit A.4)');

-- ---------------------------------------------------------------------------
-- Finance.
-- ---------------------------------------------------------------------------
SELECT pg_temp.as_user('f2222222-2222-4222-8222-222222222222');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.payment_exceptions), 0,
  'a provider sees no payment exceptions');
RESET ROLE;
SELECT set_config('request.jwt.claims', pg_temp.admin_claims('f4444444-4444-4444-8444-444444444444'), true);
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.payment_exceptions WHERE resolved_at IS NULL), 3,
  'finance sees all three');
SELECT ok(public.resolve_payment_exception((SELECT id FROM public.payment_exceptions
                                            WHERE kind = 'amount_mismatch'), 'Refunded by hand'),
  'and resolves one with a note');
SELECT is((SELECT commission_minor FROM public.admin_finance_summary(current_date - 1, current_date, 'NG')
           WHERE currency = 'NGN'), 150000::bigint,
  'the finance summary shows the 10% commission on both paid jobs');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- A webhook that failed on our side is handed back when the gateway retries.
-- ---------------------------------------------------------------------------
SELECT ok(private.ingest_webhook('flutterwave', 'charge.completed:1:successful', true, '{}') IS NOT NULL,
  'a new event is stored');
SELECT is(private.ingest_webhook('flutterwave', 'charge.completed:1:successful', true, '{}'),
  (SELECT id FROM public.webhook_events WHERE gateway_event_id = 'charge.completed:1:successful'),
  'unprocessed, its retry is processed again');
SET LOCAL ROLE service_role;
SELECT public.gateway_mark_webhook_processed(
  (SELECT id FROM public.webhook_events WHERE gateway_event_id = 'charge.completed:1:successful'));
RESET ROLE;
SELECT is(private.ingest_webhook('flutterwave', 'charge.completed:1:successful', true, '{}'), NULL,
  'processed, its retry is a duplicate');

SELECT * FROM finish();
ROLLBACK;
