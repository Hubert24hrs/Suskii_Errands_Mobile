-- A provider who may not work any more (20261230130000, 20261230130100). The customer who hired them is
-- shown no price and starts no payment, and money that arrives all the same goes back at once.
-- What happens after the work is unchanged: a tip and the goods money of a job that is under way.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(180);

CREATE FUNCTION pg_temp.who(p_n integer) RETURNS uuid LANGUAGE sql IMMUTABLE AS $fn$
  SELECT ('e1950000-0000-4000-8000-00000000000' || p_n)::uuid;
$fn$;
CREATE FUNCTION pg_temp.key() RETURNS text LANGUAGE sql VOLATILE AS $fn$
  SELECT 'key-195-' || gen_random_uuid();
$fn$;

-- 1 the customer, 2 a provider, 3 a super admin, 4 the owner of a business who makes its offers,
-- 5 a worker of that business, 6 another customer.
INSERT INTO auth.users (id, phone)
SELECT pg_temp.who(n), '234800019500' || n FROM generate_series(1, 6) n;
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'e1950000-%';
UPDATE public.profiles SET customer_verification = 'verified'
WHERE user_id IN (pg_temp.who(1), pg_temp.who(6));
INSERT INTO public.provider_profiles (user_id) VALUES (pg_temp.who(2));
INSERT INTO public.admin_users (user_id, roles)
VALUES (pg_temp.who(3), ARRAY['super_admin']::public.admin_role[]);
UPDATE public.countries SET config = jsonb_set(config, '{client,payment_mode}', '"in_app"')
WHERE code = 'NG';
-- More errands from one customer than an hour normally allows.
INSERT INTO public.remote_config (key, value, client_visible) VALUES
  ('limits.requests_per_hour', '100', false), ('limits.requests_per_day', '100', false);
-- 10% off, once per customer.
INSERT INTO public.promo_codes (code, country_code, currency, discount_kind, discount_value,
                                budget_minor, per_user_limit)
VALUES ('ONCE195', 'NG', 'NGN', 'percent', 1000, 1000000, 1);

CREATE TEMP TABLE t195 (name text PRIMARY KEY, id uuid);
GRANT ALL ON t195 TO authenticated, service_role;
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql STABLE AS $fn$
  SELECT id FROM t195 WHERE name = p_name;
$fn$;

-- The super admin has just entered their code.
CREATE FUNCTION pg_temp.act(p_n integer) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims', CASE WHEN p_n = 3
    THEN jsonb_build_object('sub', pg_temp.who(p_n), 'role', 'authenticated', 'aal', 'aal2',
           'amr', jsonb_build_array(jsonb_build_object(
             'method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))
    ELSE jsonb_build_object('sub', pg_temp.who(p_n), 'role', 'authenticated', 'aal', 'aal1')
    END::text, true);
$fn$;
-- What a signed-in person gets from a call: its answer, or the error.
CREATE FUNCTION pg_temp.ask(p_n integer, p_sql text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v text;
BEGIN
  PERFORM pg_temp.act(p_n);
  SET LOCAL ROLE authenticated;
  EXECUTE p_sql INTO v;
  RESET ROLE;
  RETURN v;
EXCEPTION WHEN OTHERS THEN
  RETURN SQLERRM;
END $fn$;

-- The business, with one worker who has joined it.
INSERT INTO t195 VALUES ('org', pg_temp.ask(4, format(
  'SELECT public.register_organization(%L, ''Test Errands Ltd'', ''RC195195'')', pg_temp.key()))::uuid);
UPDATE public.organizations SET verification_status = 'verified' WHERE id = pg_temp.id('org');
SELECT pg_temp.ask(4, format('SELECT public.invite_member(%L, %L, %L, ''worker'')',
                             pg_temp.key(), pg_temp.id('org'), pg_temp.who(5))) AS invited;
SELECT pg_temp.ask(5, format('SELECT public.accept_organization_invite(%L, %L)',
                             pg_temp.key(), pg_temp.id('org'))) AS joined;

-- Everything a provider must show, approved, so that losing one of them is what changes their standing.
CREATE FUNCTION pg_temp.approve(p_n integer) RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  INSERT INTO kyc.kyc_steps (user_id, kind, status, reviewed_at, expires_at)
  SELECT pg_temp.who(p_n), k, 'verified', now(), now() + interval '1 year'
  FROM unnest(private.required_kyc_steps('NG', 'provider')) k
  ON CONFLICT (user_id, kind) DO UPDATE
    SET status = 'verified', rejection_reason_key = NULL, expires_at = EXCLUDED.expires_at;
  PERFORM private.refresh_verification(pg_temp.who(p_n));
END $fn$;
SELECT pg_temp.approve(n) FROM unnest(ARRAY[2, 4, 5]) n;
SELECT is((SELECT count(*)::int FROM unnest(ARRAY[2, 4, 5]) n
           WHERE private.is_active_provider(pg_temp.who(n))), 3,
  'the provider, the business owner and the worker may all work to begin with');

-- The ways to lose that, each through its own door, and back. In a business it is the owner who made
-- the offer, so the errand hangs on the owner and on the business.
CREATE FUNCTION pg_temp.seller(p_how text) RETURNS integer LANGUAGE sql IMMUTABLE AS $fn$
  SELECT CASE WHEN p_how LIKE 'business%' THEN 4 ELSE 2 END;
$fn$;
CREATE FUNCTION pg_temp.stop(p_how text) RETURNS void LANGUAGE plpgsql AS $fn$
DECLARE
  v_user uuid := pg_temp.who(pg_temp.seller(p_how));
BEGIN
  CASE
    WHEN p_how = 'business suspended' THEN
      PERFORM pg_temp.ask(3, format('SELECT public.suspend_organization(%L, %L, ''under_review'', %L)',
        pg_temp.key(), pg_temp.id('org'), now() + interval '7 days'));
    WHEN p_how LIKE '%suspended' THEN
      PERFORM pg_temp.ask(3, format('SELECT public.suspend_provider(%L, %L, ''under_review'', %L)',
        pg_temp.key(), v_user, now() + interval '7 days'));
    WHEN p_how LIKE '%expired' THEN
      UPDATE kyc.kyc_steps SET expires_at = now() - interval '1 day'
      WHERE user_id = v_user AND kind = 'government_id';
      PERFORM private.expire_kyc_documents();
    WHEN p_how LIKE '%taken back' THEN
      UPDATE kyc.kyc_steps SET status = 'rejected', rejection_reason_key = 'photo_unclear'
      WHERE user_id = v_user AND kind = 'government_id';
      PERFORM private.refresh_verification(v_user);
  END CASE;
END $fn$;
CREATE FUNCTION pg_temp.back(p_how text) RETURNS void LANGUAGE plpgsql AS $fn$
BEGIN
  CASE
    WHEN p_how = 'business suspended' THEN
      PERFORM pg_temp.ask(3, format('SELECT public.reinstate_organization(%L, %L, ''review_done'')',
        pg_temp.key(), pg_temp.id('org')));
    WHEN p_how LIKE '%suspended' THEN
      PERFORM pg_temp.ask(3, format('SELECT public.reinstate_provider(%L, %L, ''review_done'')',
        pg_temp.key(), pg_temp.who(pg_temp.seller(p_how))));
    ELSE
      PERFORM pg_temp.approve(pg_temp.seller(p_how));
  END CASE;
END $fn$;

-- An errand at 5,000.00 that the customer has given to provider p_n: 5,250.00 with the 5% service
-- charge, and p_goods on top.
CREATE FUNCTION pg_temp.agreed(p_n integer, p_goods bigint DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
BEGIN
  PERFORM pg_temp.act(1);
  v_request := public.create_request(p_idempotency_key => pg_temp.key(),
    p_category_key => 'personal_assistance', p_description => 'Buy and bring groceries',
    p_pickup_label => 'Yaba', p_item_float_minor => p_goods);
  PERFORM public.publish_request(v_request, pg_temp.key());
  PERFORM pg_temp.act(p_n);
  v_offer := public.create_offer(pg_temp.key(), v_request, 500000);
  PERFORM pg_temp.act(1);
  PERFORM public.accept_offer(pg_temp.key(), v_offer);
  RETURN v_request;
END $fn$;
-- What the customer is told a payment would cost, and what starting one answers.
CREATE FUNCTION pg_temp.price(p_request uuid, p_promo text DEFAULT NULL) RETURNS text
LANGUAGE sql AS $fn$
  SELECT pg_temp.ask(1, format('SELECT total_minor FROM public.get_payment_quote(%L, %L)',
                               p_request, p_promo));
$fn$;
CREATE FUNCTION pg_temp.start(p_request uuid, p_key text, p_promo text DEFAULT NULL) RETURNS text
LANGUAGE sql AS $fn$
  SELECT pg_temp.ask(1, format(
    'SELECT amount_minor || '' '' || status FROM public.start_payment(%L, %L, ''card'', %L)',
    p_key, p_request, p_promo));
$fn$;
-- An attempt with its payment page, under the reference `suskii-<tag>`.
CREATE FUNCTION pg_temp.open(p_request uuid, p_tag text, p_promo text DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql AS $fn$
DECLARE
  v_payment uuid;
BEGIN
  PERFORM pg_temp.act(1);
  SELECT payment_id INTO v_payment
  FROM public.start_payment(pg_temp.key(), p_request, 'card', p_promo);
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-' || p_tag,
    'https://checkout.flutterwave.com/v3/hosted/pay/' || p_tag);
  RETURN v_payment;
END $fn$;
CREATE FUNCTION pg_temp.attempt(p_tag text) RETURNS public.payments LANGUAGE sql STABLE AS $fn$
  SELECT p FROM public.payments p
  WHERE p.gateway = 'flutterwave' AND p.gateway_reference = 'suskii-' || p_tag;
$fn$;
-- The gateway says it has been paid, through the door its messages use; its fee is 70.00.
CREATE FUNCTION pg_temp.paid(p_tag text, p_charge text, p_amount bigint DEFAULT 525000) RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE
  v text;
BEGIN
  SET LOCAL ROLE service_role;
  v := public.gateway_capture_payment('flutterwave', 'suskii-' || p_tag, p_amount, 'NGN', 7000,
                                      p_charge);
  RESET ROLE;
  RETURN v;
END $fn$;

CREATE FUNCTION pg_temp.state(p_tag text) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT (SELECT r.status FROM public.requests r WHERE r.id = p.request_id) || ' / ' || p.status
         || coalesce(' (' || p.failed_reason_key || ')', '')
  FROM pg_temp.attempt(p_tag) p;
$fn$;
CREATE FUNCTION pg_temp.books(p_request uuid) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT string_agg(x.account || ' ' || x.minor, ', ' ORDER BY x.account)
  FROM (SELECT a.account_type::text AS account, sum(e.amount_minor) AS minor
        FROM ledger.entries e
        JOIN ledger.transactions t ON t.id = e.transaction_id
        JOIN ledger.accounts a ON a.id = e.account_id
        WHERE t.request_id = p_request
        GROUP BY a.account_type) x
  WHERE x.minor <> 0;
$fn$;
-- The refund, the worker's order to send it, and what the customer was told about paying.
CREATE FUNCTION pg_temp.given_back(p_tag text) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT coalesce((SELECT string_agg(f.amount_minor || ' ' || f.status || ' ' || f.reason_code, ', ')
                   FROM public.refunds f WHERE f.payment_id = p.id), 'nothing')
      || '; ordered ' || (SELECT count(*) FROM private.outbox o
                          WHERE o.event_type = 'refund.requested'
                            AND o.payload ->> 'payment_id' = p.id::text)
      || '; told ' || coalesce((SELECT string_agg(split_part(n.title_key, '.', 3), ', ' ORDER BY n.title_key)
                                FROM public.notifications n
                                WHERE n.user_id = p.payer_id
                                  AND n.title_key LIKE 'notification.payment.%'
                                  AND n.params ->> 'request_id' = p.request_id::text), 'nothing')
  FROM pg_temp.attempt(p_tag) p;
$fn$;

-- ---------------------------------------------------------------------------
-- 1. Before anything is paid, for each way.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.before_paying(p_how text) RETURNS SETOF text LANGUAGE plpgsql AS $fn$
DECLARE
  r     uuid := pg_temp.agreed(pg_temp.seller(p_how));
  v_key text := pg_temp.key();
BEGIN
  RETURN NEXT is(pg_temp.price(r), '525000',
    p_how || ': the customer sees the price while the provider may work');
  PERFORM pg_temp.stop(p_how);
  RETURN NEXT is(pg_temp.start(r, v_key), 'ERR_OFFER_NOT_ACTIVE',
    p_how || ', after the price was shown: no payment starts');
  RETURN NEXT is(pg_temp.price(r), 'ERR_OFFER_NOT_ACTIVE',
    p_how || ', before the price is shown: there is none');
  RETURN NEXT is(
    (SELECT q.status || ', ' || (SELECT count(*) FROM public.payments p WHERE p.request_id = r)
            || ' payments, ' || (SELECT count(*) FROM public.job_events e
                                 WHERE e.request_id = r AND e.to_status = 'payment_pending')
            || ' steps, ' || (SELECT count(*) FROM private.outbox o
                              WHERE o.event_type = 'payment.requested'
                                AND o.payload ->> 'request_id' = r::text)
            || ' orders, commission ' || coalesce(j.commission_rate_bps::text, 'open')
     FROM public.requests q JOIN public.jobs j ON j.request_id = q.id WHERE q.id = r),
    'agreed, 0 payments, 0 steps, 0 orders, commission open', p_how || ': nothing was written');
  PERFORM pg_temp.back(p_how);
  RETURN NEXT is(pg_temp.start(r, v_key), '525000 pending',
    p_how || ', and allowed again: the same call works now, so the refusal left nothing behind');
END $fn$;
SELECT t.* FROM unnest(ARRAY['suspended', 'expired', 'taken back',
                             'business suspended', 'business owner expired']) w,
  LATERAL pg_temp.before_paying(w) t;

-- ---------------------------------------------------------------------------
-- 2. Between the start and the bank's message, for each way.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.paid_meanwhile(p_how text, p_tag text) RETURNS SETOF text
LANGUAGE plpgsql AS $fn$
DECLARE
  r       uuid := pg_temp.agreed(pg_temp.seller(p_how));
  v_owed  text := 'gateway_fees 7000, gateway_pending 518000, refunds_payable -525000';
  v_given text := '525000 pending paid_after_close; ordered 1; told refunded';
BEGIN
  PERFORM pg_temp.open(r, p_tag);
  PERFORM pg_temp.stop(p_how);
  RETURN NEXT is(pg_temp.start(r, pg_temp.key()), 'ERR_OFFER_NOT_ACTIVE',
    p_how || ' with an attempt open: it is not handed out again');
  RETURN NEXT is(pg_temp.price(r), 'ERR_OFFER_NOT_ACTIVE', p_how || ': nor is its price shown');
  RETURN NEXT is(pg_temp.paid(p_tag, 'c-' || p_tag), 'refunded',
    p_how || ' before the bank''s message: the money goes back at once');
  RETURN NEXT is(pg_temp.state(p_tag), 'agreed / failed (provider_unavailable)',
    p_how || ': the attempt is over and the errand waits for no payment');
  RETURN NEXT is(pg_temp.books(r), v_owed,
    p_how || ': the books owe the customer all of it, the platform bears the fee');
  RETURN NEXT is(
    (SELECT string_agg(t.kind || ' ' || split_part(t.idempotency_key, ':', 1), ', ')
     FROM ledger.transactions t WHERE t.request_id = r), 'refund paid_after_close',
    p_how || ': in one posting, so nothing was ever held for the errand');
  RETURN NEXT is(pg_temp.given_back(p_tag), v_given,
    p_how || ': one refund, one order to send it, one notice');
  RETURN NEXT is(
    (SELECT string_agg(e.from_status || ' > ' || e.to_status || ' ' || e.actor_kind || ' '
                       || coalesce(e.reason_code, '-'), ', ' ORDER BY e.id)
     FROM public.job_events e WHERE e.request_id = r AND e.from_status = 'payment_pending'),
    'payment_pending > agreed system provider_unavailable',
    p_how || ': the errand''s record has the way back, and no payment');
  RETURN NEXT ok(
    (SELECT j.assigned_at IS NULL AND j.worker_id = j.provider_id
            AND j.actual_gateway_fee_minor IS NULL
     FROM public.jobs j WHERE j.request_id = r)
    AND NOT EXISTS (SELECT 1 FROM private.outbox o
                    WHERE o.event_type = 'payment.held' AND o.payload ->> 'request_id' = r::text)
    AND (SELECT count(*) = 1 FROM private.outbox o
         WHERE o.event_type = 'payment.failed' AND o.payload ->> 'request_id' = r::text
           AND o.payload ->> 'reason_key' = 'provider_unavailable'),
    p_how || ': the booking was undone whole, and the ended attempt is announced');
  RETURN NEXT is(pg_temp.paid(p_tag, 'c-' || p_tag), 'already_refunded',
    p_how || ': the bank''s second message changes nothing');
  RETURN NEXT is(pg_temp.given_back(p_tag) || ' | ' || pg_temp.books(r), v_given || ' | ' || v_owed,
    p_how || ': so the money goes back once');
  RETURN NEXT is(
    pg_temp.ask(1, format('SELECT public.cancel_request(%L, %L, ''changed_mind'')', r, pg_temp.key())),
    'cancelled', p_how || ': the customer can cancel the errand');
  RETURN NEXT is(pg_temp.books(r), v_owed, p_how || ': which costs them nothing');
  PERFORM pg_temp.back(p_how);
END $fn$;
SELECT t.* FROM (VALUES ('suspended', 'm1'), ('expired', 'm2'), ('taken back', 'm3'),
                        ('business suspended', 'm4'), ('business owner expired', 'm5')) w(how, tag),
  LATERAL pg_temp.paid_meanwhile(w.how, w.tag) t;

-- ---------------------------------------------------------------------------
-- 3. The bank's message after the payment's half hour, for each way.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.paid_too_late(p_how text, p_tag text) RETURNS SETOF text
LANGUAGE plpgsql AS $fn$
DECLARE
  r uuid := pg_temp.agreed(pg_temp.seller(p_how));
BEGIN
  PERFORM pg_temp.open(r, p_tag);
  PERFORM pg_temp.stop(p_how);
  UPDATE public.payments SET expires_at = now() - interval '1 minute'
  WHERE gateway_reference = 'suskii-' || p_tag;
  PERFORM private.expire_payments();
  RETURN NEXT is(pg_temp.paid(p_tag, 'c-' || p_tag), 'refunded',
    p_how || ', and the half hour is over: the money goes back');
  RETURN NEXT is(pg_temp.state(p_tag), 'agreed / failed (payment_ttl_expired)',
    p_how || ': the attempt keeps the reason it ended for');
  RETURN NEXT is(pg_temp.given_back(p_tag) || ' | ' || pg_temp.books(r),
    '525000 pending paid_after_close; ordered 1; told expired, refunded'
    || ' | gateway_fees 7000, gateway_pending 518000, refunds_payable -525000',
    p_how || ': all of it, in the same way');
  RETURN NEXT is(pg_temp.paid(p_tag, 'c-' || p_tag), 'already_refunded', p_how || ': and once');
  PERFORM pg_temp.back(p_how);
END $fn$;
SELECT t.* FROM (VALUES ('suspended', 'l1'), ('expired', 'l2'), ('taken back', 'l3'),
                        ('business suspended', 'l4'), ('business owner expired', 'l5')) w(how, tag),
  LATERAL pg_temp.paid_too_late(w.how, w.tag) t;

-- ---------------------------------------------------------------------------
-- 4. What the customer can do then, and a provider who may work again.
-- ---------------------------------------------------------------------------
INSERT INTO t195 VALUES ('a', pg_temp.agreed(2));
SELECT pg_temp.stop('suspended');
SELECT is(pg_temp.ask(1, format('SELECT public.cancel_request(%L, %L, ''changed_mind'')',
                                pg_temp.id('a'), pg_temp.key())), 'cancelled',
  'an errand that was never paid for is cancelled');
SELECT is((SELECT count(*)::int FROM ledger.transactions WHERE request_id = pg_temp.id('a'))
          + (SELECT count(*)::int FROM public.payments WHERE request_id = pg_temp.id('a')), 0,
  'and no money is involved');
INSERT INTO t195 VALUES ('a2', pg_temp.agreed(4));
SELECT is((SELECT status::text FROM public.requests WHERE id = pg_temp.id('a2')), 'agreed',
  'a new errand is posted and given to somebody else at once');
SELECT pg_temp.back('suspended');

INSERT INTO t195 VALUES ('b', pg_temp.agreed(2));
INSERT INTO t195 VALUES ('b1', pg_temp.open(pg_temp.id('b'), 'b1'));
SELECT pg_temp.stop('suspended');
SELECT pg_temp.back('suspended');
SELECT is(pg_temp.paid('b1', 'c-b1'), 'held',
  'a provider who may work again when the money arrives: it is held as usual');
SELECT is(pg_temp.state('b1') || ' | ' || pg_temp.books(pg_temp.id('b')),
  'assigned / held | gateway_fees 7000, gateway_pending 518000, held_funds -525000',
  'and the errand is theirs');

INSERT INTO t195 VALUES ('c', pg_temp.agreed(2));
INSERT INTO t195 VALUES ('c1', pg_temp.open(pg_temp.id('c'), 'c1'));
SELECT pg_temp.stop('expired');
SELECT is(pg_temp.paid('c1', 'c-c1'), 'refunded', 'one attempt is given back');
SELECT pg_temp.back('expired');
SELECT is(pg_temp.price(pg_temp.id('c')), '525000', 'the document is renewed: the price is back');
INSERT INTO t195 VALUES ('c2', pg_temp.open(pg_temp.id('c'), 'c2'));
SELECT isnt(pg_temp.id('c2'), pg_temp.id('c1'), 'a new attempt is a new payment');
SELECT is(pg_temp.paid('c1', 'c-c1'), 'already_refunded',
  'the first attempt''s message again: it has had its answer');
SELECT is(pg_temp.paid('c2', 'c-c2'), 'held', 'the new attempt pays for the errand');
SELECT is(pg_temp.state('c2') || ' | ' || pg_temp.state('c1'),
  'assigned / held | assigned / failed (provider_unavailable)',
  'and the old one stays what it was');
SELECT ok(private.execute_refund((SELECT f.id FROM public.refunds f WHERE f.payment_id = pg_temp.id('c1')),
                                 'flw-refund-195-c') IS NOT NULL, 'the gateway returns the first');
SELECT is(pg_temp.books(pg_temp.id('c')),
  'gateway_available -525000, gateway_fees 14000, gateway_pending 1036000, held_funds -525000',
  'nothing is owed any more, and one payment is held for the errand');

-- The answer to a call that was lost on the way is the answer it had. A page opened with it can
-- still be paid, and that money comes back as in 2.
INSERT INTO t195 VALUES ('d', pg_temp.agreed(2));
SELECT is(pg_temp.start(pg_temp.id('d'), 'key-195-lost-answer-0001'), '525000 pending', 'started');
SELECT pg_temp.stop('taken back');
SELECT is(pg_temp.start(pg_temp.id('d'), 'key-195-lost-answer-0001'), '525000 pending',
  'the same call again repeats its answer');
SELECT is(pg_temp.start(pg_temp.id('d'), 'key-195-new-call-000001'), 'ERR_OFFER_NOT_ACTIVE',
  'a new one is refused');
SELECT pg_temp.back('taken back');

-- An open attempt keeps the errand waiting, whoever the provider is.
INSERT INTO t195 VALUES ('e', pg_temp.agreed(2));
INSERT INTO t195 VALUES ('e1', pg_temp.open(pg_temp.id('e'), 'e1'));
SELECT pg_temp.stop('suspended');
SELECT is(pg_temp.ask(1, format('SELECT public.cancel_request(%L, %L, ''changed_mind'')',
                                pg_temp.id('e'), pg_temp.key())), 'ERR_JOB_NOT_CANCELLABLE',
  'while an attempt is open the errand is not cancelled, as before');
UPDATE public.payments SET expires_at = now() - interval '1 minute' WHERE id = pg_temp.id('e1');
SELECT private.expire_payments() AS half_hour_over;
SELECT is(pg_temp.ask(1, format('SELECT public.cancel_request(%L, %L, ''changed_mind'')',
                                pg_temp.id('e'), pg_temp.key())), 'cancelled',
  'once the attempt has ended it is');
SELECT pg_temp.back('suspended');

-- ---------------------------------------------------------------------------
-- 5. A promo and goods money: 5,000.00 less 500.00, with 250.00 service charge and 2,000.00 goods.
-- ---------------------------------------------------------------------------
INSERT INTO t195 VALUES ('p', pg_temp.agreed(2, 200000));
SELECT is(pg_temp.price(pg_temp.id('p'), 'ONCE195'), '675000', 'the price with both');
INSERT INTO t195 VALUES ('p1', pg_temp.open(pg_temp.id('p'), 'p1', 'ONCE195'));
CREATE FUNCTION pg_temp.promo() RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT (SELECT count(*) FROM public.promo_redemptions x WHERE x.promo_id = c.id) || ' used, '
         || c.spent_minor || ' spent'
  FROM public.promo_codes c WHERE c.code = 'ONCE195';
$fn$;
SELECT is(pg_temp.promo(), '1 used, 50000 spent', 'the attempt uses the promo');
SELECT pg_temp.stop('expired');
SELECT is(pg_temp.price(pg_temp.id('p'), 'NOSUCH195'), 'ERR_OFFER_NOT_ACTIVE',
  'the provider is asked about before the promo');
SELECT is(pg_temp.paid('p1', 'c-p1', 675000), 'refunded', 'the money goes back');
SELECT is(pg_temp.given_back('p1') || ' | ' || pg_temp.books(pg_temp.id('p')),
  '675000 pending paid_after_close; ordered 1; told refunded'
  || ' | gateway_fees 7000, gateway_pending 668000, refunds_payable -675000',
  'exactly what was paid, the goods money with it, and no discount is booked');
SELECT is(pg_temp.promo(), '0 used, 0 spent', 'the promo is given back too');
SELECT pg_temp.back('expired');
SELECT is(pg_temp.start(pg_temp.id('p'), pg_temp.key(), 'ONCE195'), '675000 pending',
  'so a promo for one use can be used on the next attempt');

-- ---------------------------------------------------------------------------
-- 6. What only a person can sort out goes to finance, and the customer is not kept waiting for it.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.for_finance(p_tag text) RETURNS text LANGUAGE sql STABLE AS $fn$
  SELECT string_agg(e.kind || ' ' || coalesce(e.detail ->> 'reason', e.detail ->> 'charge_id', '-')
                    || CASE WHEN e.resolved_at IS NULL THEN ' open' ELSE ' closed' END, ', '
                    ORDER BY e.kind, e.id)
  FROM public.payment_exceptions e WHERE e.reference = 'suskii-' || p_tag;
$fn$;
INSERT INTO t195 VALUES ('f', pg_temp.agreed(2)), ('g', pg_temp.agreed(2));
INSERT INTO t195 VALUES ('f1', pg_temp.open(pg_temp.id('f'), 'f1')),
                        ('g1', pg_temp.open(pg_temp.id('g'), 'g1'));
SELECT pg_temp.stop('suspended');
SELECT is(pg_temp.paid('f1', NULL), 'exception:late_capture',
  'a message that does not name its charge: no refund could be sent for it');
SELECT is(pg_temp.state('f1') || ' | ' || pg_temp.given_back('f1'),
  'agreed / failed (provider_unavailable) | nothing; ordered 0; told nothing',
  'the attempt ends, and nobody is promised money that is not on its way');
SELECT is(pg_temp.for_finance('f1'), 'late_capture charge_id_unknown open', 'finance sees it');
UPDATE public.payments SET created_at = now() - interval '20 minutes' WHERE id = pg_temp.id('f1');
SELECT ok(EXISTS (SELECT 1 FROM public.gateway_reconcile_candidates(200) c WHERE c.id = pg_temp.id('f1')),
  'and the gateway is asked about it again');
SELECT is(pg_temp.paid('f1', 'c-f1'), 'refunded', 'a message that names the charge returns the money');
SELECT is(pg_temp.given_back('f1') || ' | ' || pg_temp.for_finance('f1'),
  '525000 pending paid_after_close; ordered 1; told refunded | late_capture charge_id_unknown closed',
  'and closes finance''s case');

SELECT is(pg_temp.paid('g1', 'c-short', 500000), 'exception:amount_mismatch',
  'too little is never a payment, whoever the provider is');
SELECT is(pg_temp.state('g1'), 'payment_pending / pending', 'and the attempt goes on');
SELECT is(pg_temp.paid('g1', 'c-right'), 'exception:late_capture',
  'then the right amount under another charge: which one to return is for a person');
SELECT is(pg_temp.state('g1') || ' | ' || pg_temp.given_back('g1') || ' | ' || pg_temp.for_finance('g1'),
  'agreed / failed (provider_unavailable) | nothing; ordered 0; told nothing'
  || ' | amount_mismatch - open, late_capture c-right open',
  'the errand is free again, and finance has both charges');
SELECT pg_temp.back('suspended');

-- The provider may work again before the gateway names the charge: the errand takes the money after
-- all, and finance has nothing left to return. One attempt was open at the first message, the other
-- had run out by then.
INSERT INTO t195 VALUES ('i', pg_temp.agreed(2)), ('j', pg_temp.agreed(2));
INSERT INTO t195 VALUES ('i1', pg_temp.open(pg_temp.id('i'), 'i1')),
                        ('j1', pg_temp.open(pg_temp.id('j'), 'j1'));
SELECT pg_temp.stop('suspended');
UPDATE public.payments SET expires_at = now() - interval '1 minute' WHERE id = pg_temp.id('j1');
SELECT private.expire_payments() AS half_hour_over;
SELECT is(pg_temp.paid('i1', NULL) || ', ' || pg_temp.paid('j1', NULL),
  'exception:late_capture, exception:late_capture', 'two more messages that do not name their charge');
SELECT is(pg_temp.for_finance('i1') || ', ' || pg_temp.for_finance('j1'),
  'late_capture charge_id_unknown open, late_capture charge_id_unknown open', 'finance sees both');
SELECT pg_temp.back('suspended');
SELECT is(pg_temp.paid('i1', 'c-i1') || ', ' || pg_temp.paid('j1', NULL), 'held, held',
  'the provider may work again at the next message, with the charge or still without it: the money is held');
SELECT is(pg_temp.state(w.tag) || ' | ' || pg_temp.books(pg_temp.id(w.errand)) || ' | '
          || pg_temp.for_finance(w.tag),
  'assigned / held | gateway_fees 7000, gateway_pending 518000, held_funds -525000'
  || ' | late_capture charge_id_unknown closed',
  w.how || ': the errand goes on, and finance''s case is closed')
FROM (VALUES ('i', 'i1', 'an attempt that was open'), ('j', 'j1', 'one that had run out')) w(errand, tag, how);
SELECT is((SELECT count(*)::int FROM public.payment_exceptions e
           WHERE e.reference IN ('suskii-i1', 'suskii-j1') AND e.resolved_by IS NULL
             AND e.resolution LIKE 'Used for the errand after all%'), 2,
  'both by themselves, and they say why');
-- A case about another charge is about other money.
SELECT is(pg_temp.paid('g1', 'c-short'), 'held',
  'the charge on record, now reported with the right amount, pays for its errand');
SELECT is(pg_temp.for_finance('g1'), 'amount_mismatch - open, late_capture c-right open',
  'and what finance has to sort out about the other one stays open');

-- ---------------------------------------------------------------------------
-- 7. Any other refusal still comes out, so the bank's message comes again.
-- ---------------------------------------------------------------------------
INSERT INTO t195 VALUES ('h', pg_temp.agreed(2));
INSERT INTO t195 VALUES ('h1', pg_temp.open(pg_temp.id('h'), 'h1'));
SELECT pg_temp.stop('suspended');
UPDATE public.requests SET status = 'cancelled' WHERE id = pg_temp.id('h');
SELECT throws_ok($$SELECT private.capture_payment('flutterwave', 'suskii-h1', 525000, 'NGN', 7000, 'c-h1')$$,
  'P0001', 'ERR_ILLEGAL_TRANSITION', 'an errand that cannot take the money for another reason');
SELECT is(pg_temp.state('h1') || ' | ' || pg_temp.given_back('h1'),
  'cancelled / pending | nothing; ordered 0; told nothing', 'and nothing is ended or returned');
UPDATE public.requests SET status = 'payment_pending' WHERE id = pg_temp.id('h');
SELECT is(pg_temp.paid('h1', 'c-h1'), 'refunded', 'once that is put right, the message is answered');
SELECT pg_temp.back('suspended');

-- ---------------------------------------------------------------------------
-- 8. A business: the worker is nobody's question before the errand is paid for.
-- ---------------------------------------------------------------------------
INSERT INTO t195 VALUES ('w', pg_temp.agreed(4));
UPDATE kyc.kyc_steps SET expires_at = now() - interval '1 day'
WHERE user_id = pg_temp.who(5) AND kind = 'government_id';
SELECT private.expire_kyc_documents() AS worker_expired;
SELECT is(pg_temp.price(pg_temp.id('w')), '525000',
  'a worker''s document has expired: the owner made the offer, so the price is shown');
INSERT INTO t195 VALUES ('w1', pg_temp.open(pg_temp.id('w'), 'w1'));
SELECT is(pg_temp.paid('w1', 'c-w1'), 'held', 'the payment is held');
SELECT is((SELECT j.worker_id FROM public.jobs j WHERE j.request_id = pg_temp.id('w')), pg_temp.who(4),
  'and the errand is the owner''s until somebody is sent');
SELECT is(pg_temp.ask(4, format('SELECT public.dispatch_job(%L, %L, %L)',
                                pg_temp.key(), pg_temp.id('w'), pg_temp.who(5))),
  'ERR_WORKER_NOT_ELIGIBLE', 'the worker is refused when they are to be sent, as before');
SELECT pg_temp.approve(5);
SELECT is(pg_temp.ask(4, format('SELECT public.dispatch_job(%L, %L, %L)',
                                pg_temp.key(), pg_temp.id('w'), pg_temp.who(5))), 'assigned',
  'and sent once their document is renewed');

-- ---------------------------------------------------------------------------
-- 9. Money for work that has begun or is done still reaches a provider whose document has expired.
-- ---------------------------------------------------------------------------
INSERT INTO t195 VALUES ('t', pg_temp.agreed(2, 200000));
INSERT INTO t195 VALUES ('t1', pg_temp.open(pg_temp.id('t'), 't1'));
SELECT is(pg_temp.paid('t1', 'c-t1', 725000), 'held', 'an errand with goods money is paid for');
UPDATE public.requests SET status = 'in_progress' WHERE id = pg_temp.id('t');
SELECT pg_temp.stop('expired');
SELECT ok(NOT private.is_active_provider(pg_temp.who(2)), 'the provider''s document runs out meanwhile');
INSERT INTO t195 VALUES ('top', pg_temp.ask(2, format(
  'SELECT public.request_float_top_up(%L, %L, 230000, %L)', pg_temp.key(), pg_temp.id('t'),
  pg_temp.id('t') || '/receipt.jpg'))::uuid);
INSERT INTO t195 VALUES ('top1', pg_temp.ask(1, format(
  'SELECT public.respond_float_top_up(%L, %L, true)', pg_temp.key(), pg_temp.id('top')))::uuid);
SELECT ok(private.record_gateway_checkout(pg_temp.id('top1'), 'flutterwave', 'suskii-top1', NULL),
  'they can still ask for the rest of the goods money, and the customer agrees to it');
SELECT is(pg_temp.paid('top1', 'c-top1', 30000), 'held', 'which is paid');
SELECT is((SELECT status FROM public.float_top_ups WHERE id = pg_temp.id('top')), 'paid',
  'and reaches the errand');
UPDATE public.requests SET status = 'completed_by_provider' WHERE id = pg_temp.id('t');
INSERT INTO t195 VALUES ('tip1', pg_temp.ask(1, format('SELECT public.add_tip(%L, %L, 50000)',
                                                       pg_temp.key(), pg_temp.id('t')))::uuid);
SELECT ok(private.record_gateway_checkout(pg_temp.id('tip1'), 'flutterwave', 'suskii-tip1', NULL),
  'the work is done: the customer can still give a tip');
SELECT is(pg_temp.paid('tip1', 'c-tip1', 50000), 'held', 'which is paid');
SELECT is((SELECT -sum(e.amount_minor)::bigint FROM ledger.entries e
           JOIN ledger.transactions t ON t.id = e.transaction_id
           JOIN ledger.accounts a ON a.id = e.account_id
           WHERE t.kind = 'tip_captured' AND t.request_id = pg_temp.id('t')
             AND a.owner_id = pg_temp.who(2) AND a.account_type = 'provider_earnings'), 50000::bigint,
  'and the provider earns it');

-- ---------------------------------------------------------------------------
-- 10. Who may ask, and what they learn. The provider's document is still out of date.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.price(pg_temp.id('d')), 'ERR_OFFER_NOT_ACTIVE', 'the customer: not available');
SELECT is(pg_temp.ask(6, format('SELECT total_minor FROM public.get_payment_quote(%L)', pg_temp.id('d'))),
  'ERR_REQUEST_NOT_FOUND', 'another customer learns nothing about the errand or its provider');
SELECT is(pg_temp.ask(6, format('SELECT amount_minor FROM public.start_payment(%L, %L, ''card'')',
                                pg_temp.key(), pg_temp.id('d'))),
  'ERR_REQUEST_NOT_FOUND', 'nor by trying to pay for it');
SELECT is(pg_temp.ask(2, format('SELECT total_minor FROM public.get_payment_quote(%L)', pg_temp.id('d'))),
  'ERR_REQUEST_NOT_FOUND', 'nor does the provider');
SELECT is(pg_temp.ask(1, $$SELECT string_agg(DISTINCT x.reason, ', ' ORDER BY x.reason) FROM (
             SELECT failed_reason_key AS reason FROM public.payments
             UNION ALL SELECT reason_code FROM public.job_events
             UNION ALL SELECT params ->> 'reason_key' FROM public.notifications) x$$),
  'changed_mind, paid_after_close, payment_paid_after_failure, payment_ttl_expired, '
  || 'provider_unavailable, reassigned',
  'every reason the customer can read: none says why a provider may not work');
SELECT ok(NOT has_function_privilege('anon', 'public.get_payment_quote(uuid, text)', 'EXECUTE')
          AND NOT has_function_privilege('anon', 'public.start_payment(text, uuid, text, text)', 'EXECUTE'),
  'nobody asks without signing in');
SELECT ok(NOT has_function_privilege('authenticated',
            'private.capture_payment(text, text, bigint, char, bigint, text)', 'EXECUTE')
          AND NOT has_function_privilege('authenticated',
            'public.gateway_capture_payment(text, text, bigint, char, bigint, text)', 'EXECUTE')
          AND NOT has_function_privilege('anon',
            'private.capture_payment(text, text, bigint, char, bigint, text)', 'EXECUTE'),
  'and nobody can say that a payment has arrived');

-- ---------------------------------------------------------------------------
-- The books, after all of it.
-- ---------------------------------------------------------------------------
SET CONSTRAINTS ALL IMMEDIATE;
SELECT is((SELECT count(*)::int FROM ledger.unbalanced_transactions()), 0, 'every posting balances');
SELECT is((SELECT count(*)::int FROM ledger.reconcile()), 0, 'the balances agree with the entries');
SELECT is((SELECT -sum(e.amount_minor)::bigint FROM ledger.entries e
           JOIN ledger.accounts a ON a.id = e.account_id WHERE a.account_type = 'refunds_payable'),
          (SELECT sum(f.amount_minor)::bigint FROM public.refunds f WHERE f.status = 'pending'),
  'and what they owe customers is exactly the refunds on their way');

SELECT * FROM finish();
ROLLBACK;
