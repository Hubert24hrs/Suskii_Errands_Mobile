-- Audit 2026-12-14 M.2 (migration 20261215120350): a paid Meet boost that arrived while it could
-- not be credited (`not_credited`: no Meet profile, or a store test purchase this environment
-- refuses) is owed, not lost. `meet-owed-boosts` credits it once a boost on the buyer's profile
-- would be seen (active, discoverable, not paused, not held, Meet's access check passing), once,
-- queued behind whatever boost is running; nothing is credited inside the transaction that makes
-- a profile visible. RevenueCat's record applied again credits it there and then when it can, and
-- says what is true (`credited`, or `not_credited` while it still cannot be) instead of
-- `already_applied`, which `meet-subscription` reports to the app as `credited`.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(65);

INSERT INTO auth.users (id, phone) VALUES
  ('c1121111-1111-4111-8111-112112112112', '2348000112101'),   -- D: deletes the profile, comes back
  ('c1122222-2222-4222-8222-112112112112', '2348000112102'),   -- E: owed two, one refunded
  ('c1123333-3333-4333-8333-112112112112', '2348000112103'),   -- F: store test purchases
  ('c1124444-4444-4444-8444-112112112112', '2348000112104'),   -- G: owed before this shipped
  ('c1125555-5555-4555-8555-112112112112', '2348000112105');   -- H: the new profile is removed
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'c112%-112112112112';
UPDATE public.feature_flags SET enabled = true
WHERE key IN ('meet.v5', 'meet.discovery') AND country_code IS NULL;
-- meet.vip's readiness checklist is not what this file tests.
ALTER TABLE public.feature_flags DISABLE TRIGGER feature_flags_meet_readiness;
INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible, payload)
VALUES ('meet.vip', NULL, true, 100, true, '{}')
ON CONFLICT (key, country_code) DO UPDATE SET enabled = true, rollout_pct = 100, payload = '{}';
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'c112%-112112112112';

CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;
-- One run of `meet-owed-boosts`, as pg_cron makes it: nobody's session.
CREATE FUNCTION pg_temp.sweep() RETURNS integer LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims', '', true);
  SELECT private.meet_credit_owed_boosts();
$fn$;
CREATE FUNCTION pg_temp.set_sandbox(p_value jsonb) RETURNS void LANGUAGE sql AS $fn$
  DELETE FROM public.remote_config WHERE key = 'meet.vip.accept_sandbox' AND country_code IS NULL;
  INSERT INTO public.remote_config (key, country_code, value, client_visible)
  SELECT 'meet.vip.accept_sandbox', NULL, p_value, false WHERE p_value IS NOT NULL;
$fn$;
CREATE FUNCTION pg_temp.set_area(p_user uuid) RETURNS void LANGUAGE sql AS $fn$
  UPDATE public.meet_profiles mp
  SET area_geohash = c.cell,
      area_point = extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(c.cell), 4326)::extensions.geography,
      area_set_at = now() - interval '1 day', area_city_code = 'lagos'
  FROM (SELECT extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5)
          AS cell) c
  WHERE mp.user_id = p_user;
$fn$;
-- An approved photo and an area make a profile active. Returns the status it lands on.
CREATE FUNCTION pg_temp.activate(p_user uuid) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_profile uuid := (SELECT mp.id FROM public.meet_profiles mp WHERE mp.user_id = p_user);
  v_photo   uuid := gen_random_uuid();
BEGIN
  PERFORM pg_temp.set_area(p_user);
  INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width,
                                  height, mime, status)
  VALUES (v_photo, v_profile, 0, v_profile || '/p/' || v_photo || '.jpg',
          v_profile || '/pt/' || v_photo || '.jpg', sha256(convert_to(v_photo::text, 'UTF8')), 1080,
          1350, 'image/jpeg', 'approved');
  RETURN private.meet_refresh_profile(v_profile);
END $fn$;
-- The same through the real door: the first photo uploaded and ingested by the media worker with
-- nothing found in it (ADR-0065), approved automatically in Nigeria (which writes its audit row
-- before the profile is refreshed).
CREATE FUNCTION pg_temp.go_live(p_user uuid) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_profile uuid := (SELECT mp.id FROM public.meet_profiles mp WHERE mp.user_id = p_user);
  v_photo   uuid := gen_random_uuid();
  v_clean   jsonb := '{"adult": "UNLIKELY", "violence": "UNLIKELY", "racy": "UNLIKELY"}';
BEGIN
  PERFORM pg_temp.set_area(p_user);
  INSERT INTO public.meet_photos (id, profile_id, position, status)
  VALUES (v_photo, v_profile, 0, 'processing');
  PERFORM public.gateway_meet_media_ingested('photo', v_photo,
    v_profile || '/p/' || v_photo || '.jpg', v_profile || '/pt/' || v_photo || '.jpg',
    encode(sha256(convert_to(v_photo::text, 'UTF8')), 'hex'), 1080, 1350, 'image/jpeg',
    jsonb_build_object('main', v_clean, 'thumb', v_clean));
  RETURN (SELECT mp.status FROM public.meet_profiles mp WHERE mp.id = v_profile);
END $fn$;
-- An eligible member with an active profile, seen in discovery.
CREATE FUNCTION pg_temp.member(p_user uuid, p_name text) RETURNS uuid LANGUAGE plpgsql AS $fn$
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (p_user, 'eligible', '1995-02-02', 1);
  INSERT INTO public.meet_profiles (user_id, country_code, first_name, gender, last_active_on)
  VALUES (p_user, 'NG', p_name, 'woman', private.meet_local_today(p_user));
  PERFORM pg_temp.activate(p_user);
  RETURN (SELECT mp.id FROM public.meet_profiles mp WHERE mp.user_id = p_user);
END $fn$;
-- The profile leaves `active` (a photo waiting for review) and comes back.
CREATE FUNCTION pg_temp.reactivate(p_user uuid) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_profile uuid := (SELECT mp.id FROM public.meet_profiles mp WHERE mp.user_id = p_user);
BEGIN
  UPDATE public.meet_profiles SET status = 'pending_review' WHERE id = v_profile;
  RETURN private.meet_refresh_profile(v_profile);
END $fn$;
CREATE TEMP TABLE ids (name text PRIMARY KEY, val text);
GRANT ALL ON ids TO authenticated;
CREATE FUNCTION pg_temp.v(p_name text) RETURNS text LANGUAGE sql AS $fn$
  SELECT val FROM ids WHERE name = p_name;
$fn$;
-- RevenueCat's purchase record, as the Edge Function slims it.
CREATE FUNCTION pg_temp.purchase(p_id text, p_ref text, p_product text, p_status text,
                                 p_env text DEFAULT 'production', p_qty integer DEFAULT 1)
RETURNS jsonb LANGUAGE sql AS $fn$
  SELECT jsonb_build_object('id', p_id, 'customer_id', p_ref, 'original_customer_id', NULL,
    'product_id', p_product, 'purchased_at', (extract(epoch FROM now()) * 1000)::bigint,
    'quantity', p_qty, 'status', p_status, 'environment', p_env, 'store', 'test_store',
    'store_purchase_identifier', 'tx-' || p_id);
$fn$;
CREATE FUNCTION pg_temp.apply(p_ref text, p_purchase jsonb) RETURNS text LANGUAGE sql AS $fn$
  SELECT public.gateway_meet_boost_purchase_apply(p_ref, p_purchase, 'evt-' || (p_purchase ->> 'id'));
$fn$;
CREATE FUNCTION pg_temp.row_of(p_rc text) RETURNS public.meet_boost_purchases LANGUAGE sql AS $fn$
  SELECT p.* FROM public.meet_boost_purchases p WHERE p.rc_purchase_id = p_rc;
$fn$;
CREATE FUNCTION pg_temp.boosts_of(p_user uuid) RETURNS SETOF public.meet_boosts LANGUAGE sql AS $fn$
  SELECT b.* FROM public.meet_boosts b
  JOIN public.meet_profiles mp ON mp.id = b.profile_id WHERE mp.user_id = p_user;
$fn$;
CREATE FUNCTION pg_temp.credit_audit(p_rc text) RETURNS audit.log LANGUAGE sql AS $fn$
  SELECT l.* FROM audit.log l
  WHERE l.action = 'meet_boost_purchase.credited' AND l.target_id = (pg_temp.row_of(p_rc)).id::text;
$fn$;

SELECT pg_temp.set_sandbox('true');
INSERT INTO ids VALUES
  ('pd', pg_temp.member('c1121111-1111-4111-8111-112112112112', 'Dayo')::text),
  ('pe', pg_temp.member('c1122222-2222-4222-8222-112112112112', 'Ese')::text),
  ('pf', pg_temp.member('c1123333-3333-4333-8333-112112112112', 'Funke')::text),
  ('pg', pg_temp.member('c1124444-4444-4444-8444-112112112112', 'Gbemi')::text),
  ('ph', pg_temp.member('c1125555-5555-4555-8555-112112112112', 'Halima')::text),
  ('rd', public.gateway_meet_customer_ref_for('c1121111-1111-4111-8111-112112112112')::text),
  ('re', public.gateway_meet_customer_ref_for('c1122222-2222-4222-8222-112112112112')::text),
  ('rf', public.gateway_meet_customer_ref_for('c1123333-3333-4333-8333-112112112112')::text),
  ('rh', public.gateway_meet_customer_ref_for('c1125555-5555-4555-8555-112112112112')::text);

-- ---------------------------------------------------------------------------
-- Only the database credits an owed boost, and it does so every minute.
-- ---------------------------------------------------------------------------
SELECT ok(NOT EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'private'
      AND p.proname IN ('meet_boost_credit_owed', 'meet_credit_owed_boosts', 'meet_boost_owed_profile',
                        'meet_accepts_sandbox')
      AND (has_function_privilege('authenticated', p.oid, 'EXECUTE')
           OR has_function_privilege('anon', p.oid, 'EXECUTE')
           OR has_function_privilege('service_role', p.oid, 'EXECUTE'))),
  'no client, and not service_role, can credit an owed boost or ask who is owed one');
SELECT is((SELECT count(*)::int FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           WHERE n.nspname = 'private' AND p.proname = 'meet_boost_credit_owed'), 1,
  'and there is one crediting function, not an overload beside an earlier draft');
SELECT CASE WHEN to_regclass('cron.job') IS NULL THEN skip('pg_cron is not installed here', 1)
  ELSE results_eq(
    $$SELECT schedule, command FROM cron.job WHERE jobname = 'meet-owed-boosts'$$,
    $$VALUES ('* * * * *'::text, 'SELECT private.meet_credit_owed_boosts()'::text)$$,
    'meet-owed-boosts runs every minute')
  END;

-- ---------------------------------------------------------------------------
-- D buys a boost, deletes the Meet profile before RevenueCat's record arrives, and comes back.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1121111-1111-4111-8111-112112112112');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_delete_profile('key-112-d-000000001')$$, 'D deletes the Meet profile');
RESET ROLE;
SELECT is(pg_temp.apply(pg_temp.v('rd'), pg_temp.purchase('q1', pg_temp.v('rd'), 'meet_boost_45', 'owned')),
  'not_credited', 'the purchase that arrives with no profile is not credited');
SELECT is((pg_temp.row_of('q1')).not_credited_reason, 'no_profile', 'and the reason is recorded');
SELECT is(pg_temp.apply(pg_temp.v('rd'), pg_temp.purchase('q1', pg_temp.v('rd'), 'meet_boost_45', 'owned')),
  'not_credited',
  'asked again (the app''s sync, a replayed webhook) it still says not_credited, never already_applied');
SELECT is(pg_temp.apply(pg_temp.v('re'), pg_temp.purchase('q1', pg_temp.v('re'), 'meet_boost_45', 'owned')),
  'owner_mismatch', 'and nobody else can claim it');

SELECT pg_temp.act('c1121111-1111-4111-8111-112112112112');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_save_profile('key-112-d-000000002', 'Dayo', NULL, NULL, NULL,
                    NULL, NULL, NULL)$$, 'D makes a new profile');
RESET ROLE;
INSERT INTO ids SELECT 'pd2', id::text FROM public.meet_profiles
WHERE user_id = 'c1121111-1111-4111-8111-112112112112';
SELECT is(pg_temp.sweep(), 0, 'a profile still in onboarding is owed nothing yet: nobody can see it');
SELECT ok((pg_temp.row_of('q1')).status = 'not_credited'
          AND NOT EXISTS (SELECT 1 FROM pg_temp.boosts_of('c1121111-1111-4111-8111-112112112112')),
  'so the purchase waits, and no boost runs');
SELECT is(pg_temp.apply(pg_temp.v('rd'), pg_temp.purchase('q1', pg_temp.v('rd'), 'meet_boost_45', 'owned')),
  'not_credited', 'and a replay meanwhile says so');

SELECT is(pg_temp.go_live('c1121111-1111-4111-8111-112112112112'), 'active',
  'D''s first photo is ingested and approved by the media worker, and the new profile goes live');
SELECT ok((pg_temp.row_of('q1')).status = 'not_credited'
          AND NOT EXISTS (SELECT 1 FROM pg_temp.boosts_of('c1121111-1111-4111-8111-112112112112')),
  'going live credits nothing in the member''s own transaction');
SELECT is(pg_temp.sweep(), 1, 'the next run of meet-owed-boosts credits the one purchase owed');
SELECT results_eq(
  $$SELECT status, not_credited_reason, boost_id IS NOT NULL FROM public.meet_boost_purchases
    WHERE rc_purchase_id = 'q1'$$,
  $$VALUES ('credited'::text, NULL::text, true)$$,
  'the purchase is credited');
SELECT ok((SELECT b.source = 'purchase' AND b.profile_id = pg_temp.v('pd2')::uuid
                  AND b.starts_at = now() AND b.ends_at = now() + interval '45 minutes'
           FROM public.meet_boosts b WHERE b.id = (pg_temp.row_of('q1')).boost_id),
  'as a 45-minute boost on the new profile, starting now');
SELECT ok((SELECT l.actor_id IS NULL AND l.before ->> 'source' = 'sweep'
                  AND l.before ->> 'not_credited_reason' = 'no_profile' AND l.before ? 'owed_since'
           FROM pg_temp.credit_audit('q1') l),
  'audited as the system''s late credit, not as whoever made the profile live');

SELECT pg_temp.act('c1121111-1111-4111-8111-112112112112');
SET LOCAL ROLE authenticated;
SELECT is((public.meet_boost_status() ->> 'active_until')::timestamptz, now() + interval '45 minutes',
  'D''s boost sheet sees it running');
SELECT is((SELECT array_agg(status) FROM public.meet_boost_purchases), ARRAY['credited'],
  'and D''s receipt reads credited');
RESET ROLE;

SELECT is(pg_temp.apply(pg_temp.v('rd'), pg_temp.purchase('q1', pg_temp.v('rd'), 'meet_boost_45', 'owned')),
  'already_applied', 'a replay now is already applied, which is true');
SELECT is(pg_temp.sweep(), 0, 'and the next run credits nothing twice');
SELECT is(pg_temp.reactivate('c1121111-1111-4111-8111-112112112112'), 'active',
  'D''s profile leaves active and comes back');
SELECT is(pg_temp.sweep(), 0, 'and a run after that credits nothing either');
SELECT is((SELECT count(*)::int FROM pg_temp.boosts_of('c1121111-1111-4111-8111-112112112112')), 1,
  'D has exactly one boost: a purchase is credited once');

-- ---------------------------------------------------------------------------
-- E is owed two purchases (one of them two boosts in one) and refunded a third before coming
-- back, while a free boost is already running.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1122222-2222-4222-8222-112112112112');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_delete_profile('key-112-e-000000001')$$, 'E deletes the Meet profile');
RESET ROLE;
SELECT is(ARRAY[
    pg_temp.apply(pg_temp.v('re'), pg_temp.purchase('q2', pg_temp.v('re'), 'meet_boost_30', 'owned',
                                                    'production', 2)),
    pg_temp.apply(pg_temp.v('re'), pg_temp.purchase('q3', pg_temp.v('re'), 'meet_boost_60', 'owned')),
    pg_temp.apply(pg_temp.v('re'), pg_temp.purchase('q4', pg_temp.v('re'), 'meet_boost_30', 'owned')),
    pg_temp.apply(pg_temp.v('re'), pg_temp.purchase('q4', pg_temp.v('re'), 'meet_boost_30', 'refunded'))],
  ARRAY['not_credited', 'not_credited', 'not_credited', 'refunded'],
  'three purchases arrive with no profile, and the store refunds one of them');
SELECT is((pg_temp.row_of('q2')).minutes, 60, 'two 30-minute boosts bought at once are owed as 60 minutes');

SELECT pg_temp.act('c1122222-2222-4222-8222-112112112112');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_save_profile('key-112-e-000000002', 'Ese', NULL, NULL, NULL,
                    NULL, NULL, NULL)$$, 'E makes a new profile');
RESET ROLE;
SELECT is(pg_temp.activate('c1122222-2222-4222-8222-112112112112'), 'active', 'which goes live');
INSERT INTO public.meet_boosts (profile_id, source, starts_at, ends_at)
SELECT mp.id, 'weekly_perk', now() - interval '10 minutes', now() + interval '20 minutes'
FROM public.meet_profiles mp WHERE mp.user_id = 'c1122222-2222-4222-8222-112112112112';
SELECT is(pg_temp.sweep(), 2, 'the next run credits both purchases still owed');
SELECT results_eq(
  $$SELECT rc_purchase_id, status, boost_id IS NOT NULL FROM public.meet_boost_purchases
    WHERE rc_purchase_id IN ('q2', 'q3', 'q4') ORDER BY rc_purchase_id$$,
  $$VALUES ('q2'::text, 'credited'::text, true), ('q3', 'credited', true), ('q4', 'refunded', false)$$,
  'and the refunded one stays refunded');
SELECT ok((SELECT count(*) = 2
                  AND min(b.starts_at) = now() + interval '20 minutes'
                  AND max(b.ends_at) = now() + interval '140 minutes'
                  AND sum(b.ends_at - b.starts_at) = interval '120 minutes'
           FROM pg_temp.boosts_of('c1122222-2222-4222-8222-112112112112') b
           WHERE b.source = 'purchase'),
  'queued behind the free boost already running, back to back, never overlapping');
SELECT ok((SELECT bool_and(b.ends_at - b.starts_at = make_interval(mins => p.minutes))
           FROM public.meet_boost_purchases p JOIN public.meet_boosts b ON b.id = p.boost_id
           WHERE p.rc_purchase_id IN ('q2', 'q3')),
  'each as long as what it paid for');

-- ---------------------------------------------------------------------------
-- F's store test purchases, while this environment refuses them.
-- ---------------------------------------------------------------------------
SELECT pg_temp.set_sandbox('false');
SELECT is(pg_temp.apply(pg_temp.v('rf'), pg_temp.purchase('q5', pg_temp.v('rf'), 'meet_boost_30', 'owned', 'sandbox')),
  'not_credited', 'a sandbox purchase while sandbox purchases are refused');
SELECT is((pg_temp.row_of('q5')).not_credited_reason, 'sandbox', 'says why');
SELECT is(pg_temp.apply(pg_temp.v('rf'), pg_temp.purchase('q5', pg_temp.v('rf'), 'meet_boost_30', 'owned', 'sandbox')),
  'not_credited', 'and asked again still says not_credited');
SELECT is(pg_temp.apply(pg_temp.v('rf'), pg_temp.purchase('q5b', pg_temp.v('rf'), 'meet_boost_30', 'owned', 'sandbox')),
  'not_credited', 'as does a second one');
SELECT is(pg_temp.sweep(), 0, 'F can be seen, but a refused test purchase stays refused');
SELECT pg_temp.set_sandbox(NULL);
SELECT is(pg_temp.sweep(), 0, 'with no switch at all as well');
SELECT pg_temp.set_sandbox('"maybe"');
SELECT is(pg_temp.sweep(), 0, 'and a malformed switch reads as off without breaking the run');
SELECT ok((SELECT bool_and(p.status = 'not_credited')
           FROM public.meet_boost_purchases p WHERE p.rc_purchase_id IN ('q5', 'q5b'))
          AND NOT EXISTS (SELECT 1 FROM pg_temp.boosts_of('c1123333-3333-4333-8333-112112112112')),
  'nothing of F''s was credited meanwhile');

SELECT pg_temp.set_sandbox('true');
SELECT is(pg_temp.apply(pg_temp.v('rf'), pg_temp.purchase('q5', pg_temp.v('rf'), 'meet_boost_30', 'owned', 'sandbox')),
  'credited', 'once this environment accepts them, the next apply credits it and says credited');
SELECT ok((SELECT b.starts_at = now() AND b.ends_at = now() + interval '30 minutes'
                  AND b.profile_id = pg_temp.v('pf')::uuid
           FROM public.meet_boosts b WHERE b.id = (pg_temp.row_of('q5')).boost_id)
          AND (pg_temp.row_of('q5')).not_credited_reason IS NULL,
  'as a 30-minute boost on F''s profile');
SELECT ok((SELECT l.before ->> 'source' = 'replay' AND l.before ->> 'event_id' = 'evt-q5'
           FROM pg_temp.credit_audit('q5') l),
  'audited as credited on RevenueCat''s record, with its event');
SELECT is(pg_temp.sweep(), 1, 'and the run credits the one nobody replayed');
SELECT ok((SELECT b.starts_at = now() + interval '30 minutes' AND b.ends_at = now() + interval '60 minutes'
           FROM public.meet_boosts b WHERE b.id = (pg_temp.row_of('q5b')).boost_id),
  'straight after the first');
SELECT is(pg_temp.apply(pg_temp.v('rf'), pg_temp.purchase('q5', pg_temp.v('rf'), 'meet_boost_30', 'owned', 'sandbox')),
  'already_applied', 'a further replay credits nothing');
SELECT is((SELECT count(*)::int FROM pg_temp.boosts_of('c1123333-3333-4333-8333-112112112112')), 2,
  'F has exactly two boosts');

-- A late-credited purchase refunded while its boost runs is taken back like any other.
UPDATE public.meet_boosts SET starts_at = now() - interval '10 minutes', ends_at = now() + interval '20 minutes'
WHERE id = (pg_temp.row_of('q5')).boost_id;
SELECT is(pg_temp.apply(pg_temp.v('rf'), pg_temp.purchase('q5', pg_temp.v('rf'), 'meet_boost_30', 'refunded', 'sandbox')),
  'refunded', 'refunding it ten minutes in');
SELECT ok((SELECT b.ends_at = now() FROM public.meet_boosts b WHERE b.id = (pg_temp.row_of('q5')).boost_id)
          AND (pg_temp.row_of('q5')).refund_outcome = 'ended_early',
  'ends the boost now and records it ended early');

-- ---------------------------------------------------------------------------
-- G was owed a purchase before this shipped, and G's profile is live: the run credits it, but
-- only while a boost on it would be seen.
-- ---------------------------------------------------------------------------
INSERT INTO public.meet_boost_purchases (user_id, rc_purchase_id, store, store_transaction_id,
  product_id, minutes, environment, status, not_credited_reason)
VALUES ('c1124444-4444-4444-8444-112112112112', 'q6', 'test_store', 'tx-q6', 'meet_boost_60', 60,
        'production', 'not_credited', 'no_profile');
UPDATE public.meet_profiles SET paused_at = now() WHERE user_id = 'c1124444-4444-4444-8444-112112112112';
SELECT is(pg_temp.sweep(), 0, 'not while G has paused Meet');
UPDATE public.meet_profiles SET paused_at = NULL, discoverable = false
WHERE user_id = 'c1124444-4444-4444-8444-112112112112';
SELECT is(pg_temp.sweep(), 0, 'nor while G is hidden from discovery');
UPDATE public.meet_profiles SET discoverable = true, hold_reason = 'moderation', hold_at = now()
WHERE user_id = 'c1124444-4444-4444-8444-112112112112';
SELECT is(pg_temp.sweep(), 0, 'nor while G is held for review');
UPDATE public.meet_profiles SET hold_reason = NULL, hold_at = NULL
WHERE user_id = 'c1124444-4444-4444-8444-112112112112';
UPDATE public.remote_config SET value = '2' WHERE key = 'meet.guidelines_version' AND country_code IS NULL;
SELECT is(pg_temp.sweep(), 0, 'nor while G has not accepted the current guidelines');
UPDATE public.remote_config SET value = '1' WHERE key = 'meet.guidelines_version' AND country_code IS NULL;
SELECT is((pg_temp.row_of('q6')).status, 'not_credited', 'all that time it stayed owed');
SELECT is(pg_temp.sweep(), 1, 'once G can be seen again, the run credits it');
SELECT ok((SELECT b.starts_at = now() AND b.ends_at = now() + interval '60 minutes'
                  AND b.profile_id = pg_temp.v('pg')::uuid
           FROM public.meet_boosts b WHERE b.id = (pg_temp.row_of('q6')).boost_id),
  'as a 60-minute boost on G''s profile, starting now');
SELECT is(pg_temp.sweep(), 0, 'and credits nothing twice');

-- ---------------------------------------------------------------------------
-- H's new profile is removed: nothing is credited to it, and the purchase stays owed for support.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1125555-5555-4555-8555-112112112112');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_delete_profile('key-112-h-000000001')$$, 'H deletes the Meet profile');
RESET ROLE;
SELECT is(pg_temp.apply(pg_temp.v('rh'), pg_temp.purchase('q7', pg_temp.v('rh'), 'meet_boost_45', 'owned')),
  'not_credited', 'H''s purchase arrives with no profile');
SELECT pg_temp.act('c1125555-5555-4555-8555-112112112112');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_save_profile('key-112-h-000000002', 'Halima', NULL, NULL, NULL,
                    NULL, NULL, NULL)$$, 'H makes a new profile');
RESET ROLE;
UPDATE public.meet_profiles SET status = 'removed' WHERE user_id = 'c1125555-5555-4555-8555-112112112112';
SELECT is(pg_temp.go_live('c1125555-5555-4555-8555-112112112112'), 'removed',
  'which moderation removes before it goes live');
SELECT is(pg_temp.sweep(), 0, 'so the run credits nothing to it');
SELECT is((pg_temp.row_of('q7')).status, 'not_credited', 'and the purchase stays owed, for support');

SELECT * FROM finish();
ROLLBACK;
