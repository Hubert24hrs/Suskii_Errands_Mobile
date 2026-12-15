-- Audit 2026-12-14 M.2 (migration 20261215120200): a paid Meet boost that arrived while it could
-- not be credited (`not_credited`: no Meet profile, or a sandbox purchase this environment refuses)
-- is owed, not lost. It is credited when the buyer's profile is active again, once, queued like any
-- other boost; and RevenueCat's record applied again says what is true (`not_credited` while it
-- still cannot be, `credited` when that apply credits it) instead of `already_applied`, which
-- `meet-subscription` reports to the app as `credited`. What was already owed to an active profile
-- when the migration ran is credited by its one-off run.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(40);

INSERT INTO auth.users (id, phone) VALUES
  ('c1121111-1111-4111-8111-112112112112', '2348000112101'),   -- D: deletes the profile, comes back
  ('c1122222-2222-4222-8222-112112112112', '2348000112102'),   -- E: owed two, one refunded
  ('c1123333-3333-4333-8333-112112112112', '2348000112103'),   -- F: a refused sandbox purchase
  ('c1124444-4444-4444-8444-112112112112', '2348000112104');   -- G: owed before the migration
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
UPDATE public.remote_config SET value = 'true' WHERE key = 'meet.vip.accept_sandbox' AND country_code IS NULL;

CREATE FUNCTION pg_temp.act(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
  SELECT NULL::void;
$fn$;
-- What the media worker's approval does: an approved photo, with an area set, makes the profile
-- active. Returns the status it lands on.
CREATE FUNCTION pg_temp.activate(p_user uuid) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_profile uuid;
  v_photo   uuid := gen_random_uuid();
  v_cell    text := extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5);
BEGIN
  SELECT mp.id INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = p_user;
  UPDATE public.meet_profiles mp
  SET area_geohash = v_cell,
      area_point = extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(v_cell), 4326)::extensions.geography,
      area_set_at = now() - interval '1 day', area_city_code = 'lagos'
  WHERE mp.id = v_profile;
  INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width,
                                  height, mime, status)
  VALUES (v_photo, v_profile, 0, v_profile || '/p/' || v_photo || '.jpg',
          v_profile || '/pt/' || v_photo || '.jpg', sha256(convert_to(v_photo::text, 'UTF8')), 1080,
          1350, 'image/jpeg', 'approved');
  RETURN private.meet_refresh_profile(v_profile);
END $fn$;
-- An eligible member with an active profile.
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
                                 p_env text DEFAULT 'production')
RETURNS jsonb LANGUAGE sql AS $fn$
  SELECT jsonb_build_object('id', p_id, 'customer_id', p_ref, 'original_customer_id', NULL,
    'product_id', p_product, 'purchased_at', (extract(epoch FROM now()) * 1000)::bigint,
    'quantity', 1, 'status', p_status, 'environment', p_env, 'store', 'test_store',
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

INSERT INTO ids VALUES
  ('pd', pg_temp.member('c1121111-1111-4111-8111-112112112112', 'Dayo')::text),
  ('pe', pg_temp.member('c1122222-2222-4222-8222-112112112112', 'Ese')::text),
  ('pf', pg_temp.member('c1123333-3333-4333-8333-112112112112', 'Funke')::text),
  ('pg', pg_temp.member('c1124444-4444-4444-8444-112112112112', 'Gbemi')::text),
  ('rd', public.gateway_meet_customer_ref_for('c1121111-1111-4111-8111-112112112112')::text),
  ('re', public.gateway_meet_customer_ref_for('c1122222-2222-4222-8222-112112112112')::text),
  ('rf', public.gateway_meet_customer_ref_for('c1123333-3333-4333-8333-112112112112')::text);

-- ---------------------------------------------------------------------------
-- Only the database credits an owed boost.
-- ---------------------------------------------------------------------------
SELECT ok(NOT EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'private' AND p.proname = 'meet_boost_credit_owed'
      AND (has_function_privilege('authenticated', p.oid, 'EXECUTE')
           OR has_function_privilege('anon', p.oid, 'EXECUTE')
           OR has_function_privilege('service_role', p.oid, 'EXECUTE'))),
  'no client, and not service_role, can credit an owed boost directly');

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
SELECT ok((pg_temp.row_of('q1')).status = 'not_credited'
          AND NOT EXISTS (SELECT 1 FROM pg_temp.boosts_of('c1121111-1111-4111-8111-112112112112')),
  'a profile still in onboarding is not boosted yet: nobody can see it');
SELECT is(pg_temp.apply(pg_temp.v('rd'), pg_temp.purchase('q1', pg_temp.v('rd'), 'meet_boost_45', 'owned')),
  'not_credited', 'and a replay meanwhile says so');

SELECT is(pg_temp.activate('c1121111-1111-4111-8111-112112112112'), 'active',
  'D''s new profile becomes active');
SELECT results_eq(
  $$SELECT status, not_credited_reason, boost_id IS NOT NULL FROM public.meet_boost_purchases
    WHERE rc_purchase_id = 'q1'$$,
  $$VALUES ('credited'::text, NULL::text, true)$$,
  'and the purchase it was owed is credited at that moment');
SELECT ok((SELECT b.source = 'purchase' AND b.profile_id = pg_temp.v('pd2')::uuid
                  AND b.starts_at = now() AND b.ends_at = now() + interval '45 minutes'
           FROM public.meet_boosts b WHERE b.id = (pg_temp.row_of('q1')).boost_id),
  'as a 45-minute boost on the new profile, starting now');
SELECT ok(EXISTS (SELECT 1 FROM audit.log l WHERE l.action = 'meet_boost_purchase.credited'
                  AND l.target_id = (pg_temp.row_of('q1')).id::text),
  'and the late credit is audited');

SELECT pg_temp.act('c1121111-1111-4111-8111-112112112112');
SET LOCAL ROLE authenticated;
SELECT is((public.meet_boost_status() ->> 'active_until')::timestamptz, now() + interval '45 minutes',
  'D''s boost sheet sees it running');
SELECT is((SELECT array_agg(status) FROM public.meet_boost_purchases), ARRAY['credited'],
  'and D''s receipt reads credited');
RESET ROLE;

SELECT is(pg_temp.apply(pg_temp.v('rd'), pg_temp.purchase('q1', pg_temp.v('rd'), 'meet_boost_45', 'owned')),
  'already_applied', 'a replay now is already applied, which is true');
SELECT is(pg_temp.reactivate('c1121111-1111-4111-8111-112112112112'), 'active',
  'D''s profile leaves active and comes back');
SELECT is((SELECT count(*)::int FROM pg_temp.boosts_of('c1121111-1111-4111-8111-112112112112')), 1,
  'and still D has exactly one boost: a purchase is credited once');

-- ---------------------------------------------------------------------------
-- E is owed two purchases and refunded a third before coming back.
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c1122222-2222-4222-8222-112112112112');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_delete_profile('key-112-e-000000001')$$, 'E deletes the Meet profile');
RESET ROLE;
SELECT is(ARRAY[
    pg_temp.apply(pg_temp.v('re'), pg_temp.purchase('q2', pg_temp.v('re'), 'meet_boost_30', 'owned')),
    pg_temp.apply(pg_temp.v('re'), pg_temp.purchase('q3', pg_temp.v('re'), 'meet_boost_60', 'owned')),
    pg_temp.apply(pg_temp.v('re'), pg_temp.purchase('q4', pg_temp.v('re'), 'meet_boost_30', 'owned')),
    pg_temp.apply(pg_temp.v('re'), pg_temp.purchase('q4', pg_temp.v('re'), 'meet_boost_30', 'refunded'))],
  ARRAY['not_credited', 'not_credited', 'not_credited', 'refunded'],
  'three purchases arrive with no profile, and the store refunds one of them');

SELECT pg_temp.act('c1122222-2222-4222-8222-112112112112');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.meet_save_profile('key-112-e-000000002', 'Ese', NULL, NULL, NULL,
                    NULL, NULL, NULL)$$, 'E makes a new profile');
RESET ROLE;
SELECT is(pg_temp.activate('c1122222-2222-4222-8222-112112112112'), 'active', 'which becomes active');
SELECT results_eq(
  $$SELECT rc_purchase_id, status, boost_id IS NOT NULL FROM public.meet_boost_purchases
    WHERE rc_purchase_id IN ('q2', 'q3', 'q4') ORDER BY rc_purchase_id$$,
  $$VALUES ('q2'::text, 'credited'::text, true), ('q3', 'credited', true), ('q4', 'refunded', false)$$,
  'both owed purchases are credited; the refunded one stays refunded');
SELECT ok((SELECT count(*) = 2
                  AND min(b.starts_at) = now() AND max(b.ends_at) = now() + interval '90 minutes'
                  AND sum(b.ends_at - b.starts_at) = interval '90 minutes'
           FROM pg_temp.boosts_of('c1122222-2222-4222-8222-112112112112') b),
  'as 30 and 60 minutes back to back from now, never overlapping');
SELECT ok((SELECT bool_and(b.ends_at - b.starts_at = make_interval(mins => p.minutes))
           FROM public.meet_boost_purchases p JOIN public.meet_boosts b ON b.id = p.boost_id
           WHERE p.rc_purchase_id IN ('q2', 'q3')),
  'each as long as the product it paid for');

-- ---------------------------------------------------------------------------
-- F's sandbox purchase, refused while sandbox purchases are not accepted.
-- ---------------------------------------------------------------------------
UPDATE public.remote_config SET value = 'false' WHERE key = 'meet.vip.accept_sandbox' AND country_code IS NULL;
SELECT is(pg_temp.apply(pg_temp.v('rf'), pg_temp.purchase('q5', pg_temp.v('rf'), 'meet_boost_30', 'owned', 'sandbox')),
  'not_credited', 'a sandbox purchase while sandbox is refused');
SELECT is(pg_temp.apply(pg_temp.v('rf'), pg_temp.purchase('q5', pg_temp.v('rf'), 'meet_boost_30', 'owned', 'sandbox')),
  'not_credited', 'asked again it still says not_credited');
SELECT is(pg_temp.reactivate('c1123333-3333-4333-8333-112112112112'), 'active',
  'F''s profile comes back to active');
SELECT ok((pg_temp.row_of('q5')).status = 'not_credited'
          AND (pg_temp.row_of('q5')).not_credited_reason = 'sandbox'
          AND NOT EXISTS (SELECT 1 FROM pg_temp.boosts_of('c1123333-3333-4333-8333-112112112112')),
  'and a refused sandbox purchase stays refused');
UPDATE public.remote_config SET value = 'true' WHERE key = 'meet.vip.accept_sandbox' AND country_code IS NULL;
SELECT is(pg_temp.apply(pg_temp.v('rf'), pg_temp.purchase('q5', pg_temp.v('rf'), 'meet_boost_30', 'owned', 'sandbox')),
  'credited', 'once sandbox is accepted again, the next apply credits it and says credited');
SELECT ok((SELECT b.starts_at = now() AND b.ends_at = now() + interval '30 minutes'
                  AND b.profile_id = pg_temp.v('pf')::uuid
           FROM public.meet_boosts b WHERE b.id = (pg_temp.row_of('q5')).boost_id)
          AND (pg_temp.row_of('q5')).not_credited_reason IS NULL,
  'as a 30-minute boost on F''s profile');
SELECT is(pg_temp.apply(pg_temp.v('rf'), pg_temp.purchase('q5', pg_temp.v('rf'), 'meet_boost_30', 'owned', 'sandbox')),
  'already_applied', 'and a further replay credits nothing');
SELECT is((SELECT count(*)::int FROM pg_temp.boosts_of('c1123333-3333-4333-8333-112112112112')), 1,
  'F has exactly one boost');

-- A late-credited purchase refunded while its boost runs is taken back like any other.
UPDATE public.meet_boosts SET starts_at = now() - interval '10 minutes', ends_at = now() + interval '20 minutes'
WHERE id = (pg_temp.row_of('q5')).boost_id;
SELECT is(pg_temp.apply(pg_temp.v('rf'), pg_temp.purchase('q5', pg_temp.v('rf'), 'meet_boost_30', 'refunded', 'sandbox')),
  'refunded', 'refunding it ten minutes in');
SELECT ok((SELECT b.ends_at = now() FROM public.meet_boosts b WHERE b.id = (pg_temp.row_of('q5')).boost_id)
          AND (pg_temp.row_of('q5')).refund_outcome = 'ended_early',
  'ends the boost now and records it ended early');

-- ---------------------------------------------------------------------------
-- G was owed a purchase before the migration, and G's profile is already active again: no
-- activation is coming, so the migration's one-off run (the same statement) credits it.
-- ---------------------------------------------------------------------------
INSERT INTO public.meet_boost_purchases (user_id, rc_purchase_id, store, store_transaction_id,
  product_id, minutes, environment, status, not_credited_reason)
VALUES ('c1124444-4444-4444-8444-112112112112', 'q6', 'test_store', 'tx-q6', 'meet_boost_60', 60,
        'production', 'not_credited', 'no_profile');
SELECT lives_ok($sql$
  DO $do$ BEGIN
    PERFORM private.meet_boost_credit_owed(o.user_id)
    FROM (SELECT DISTINCT p.user_id FROM public.meet_boost_purchases p
          WHERE p.status = 'not_credited') o;
  END $do$
$sql$, 'the one-off run over every purchase still owed');
SELECT ok((pg_temp.row_of('q6')).status = 'credited'
          AND (SELECT b.starts_at = now() AND b.ends_at = now() + interval '60 minutes'
                      AND b.profile_id = pg_temp.v('pg')::uuid
               FROM public.meet_boosts b WHERE b.id = (pg_temp.row_of('q6')).boost_id),
  'credits G''s purchase as a 60-minute boost on the active profile');
SELECT is((SELECT count(*)::int FROM public.meet_boost_purchases
           WHERE status = 'not_credited' AND user_id::text LIKE 'c112%-112112112112'), 0,
  'and leaves nothing owed that could be credited');
SELECT lives_ok($sql$
  DO $do$ BEGIN
    PERFORM private.meet_boost_credit_owed(o.user_id)
    FROM (SELECT DISTINCT p.user_id FROM public.meet_boost_purchases p
          WHERE p.status = 'not_credited') o;
  END $do$
$sql$, 'run again');
SELECT is((SELECT count(*)::int FROM pg_temp.boosts_of('c1124444-4444-4444-8444-112112112112')), 1,
  'it credits nothing twice');

SELECT * FROM finish();
ROLLBACK;
