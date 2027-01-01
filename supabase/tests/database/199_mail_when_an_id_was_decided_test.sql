-- 20261231170000: an email when an ID was approved or refused (ADR-0079). What has to hold: it goes to
-- somebody whose phone does not tell them, once for each decision and not for each step; no other notice
-- goes out by email, whatever an older setting says; the day's number is limited, because the codes for
-- signing up leave through the same account; and nobody but the worker can ask for an address.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(35);

CREATE FUNCTION pg_temp.who(p_n integer) RETURNS uuid LANGUAGE sql IMMUTABLE AS $fn$
  SELECT ('e1990000-0000-4000-8000-00000000000' || p_n)::uuid;
$fn$;
-- 1 to 6 apply as providers, 7 never confirmed the address, 9 is the officer.
INSERT INTO auth.users (id, email, email_confirmed_at)
SELECT pg_temp.who(n), 'person' || n || '@mail199.test', CASE WHEN n <> 7 THEN now() END
FROM generate_series(1, 9) n;
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'e1990000-%';
INSERT INTO public.admin_users (user_id, roles)
VALUES (pg_temp.who(9), ARRAY['verification_officer']::public.admin_role[]);
INSERT INTO public.provider_profiles (user_id) SELECT pg_temp.who(n) FROM generate_series(1, 6) n;
INSERT INTO storage.objects (bucket_id, name)
SELECT 'kyc-docs', pg_temp.who(n) || '/id-' || f || '.jpg'
FROM generate_series(1, 6) n, generate_series(1, 3) f;
DELETE FROM public.remote_config WHERE key = 'kyc_steps_provider';

CREATE FUNCTION pg_temp.act(p_n integer) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', pg_temp.who(p_n), 'role', 'authenticated',
      'aal', CASE WHEN p_n = 9 THEN 'aal2' ELSE 'aal1' END,
      'amr', jsonb_build_array(jsonb_build_object(
        'method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text, true);
$fn$;
-- A person sends the number and the photo of their ID, or the photo alone.
CREATE FUNCTION pg_temp.sends(p_n integer, p_round integer, p_number boolean DEFAULT true) RETURNS void
LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM pg_temp.act(p_n);
  SET LOCAL ROLE authenticated;
  IF p_number THEN
    PERFORM public.submit_identity_document(format('k199-number-%s-%s-0000', p_n, p_round), 'nin',
                                            '1990000' || p_n || p_round || '00');
  END IF;
  PERFORM public.submit_kyc_step(format('k199-photo-%s-%s-00000', p_n, p_round), 'id_document_capture',
                                 ARRAY[pg_temp.who(p_n) || '/id-' || p_round || '.jpg']);
  RESET ROLE;
END $fn$;
CREATE FUNCTION pg_temp.decides(p_n integer, p_kind public.kyc_step_kind, p_yes boolean) RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE v_step uuid; v text;
BEGIN
  SELECT s.id INTO v_step FROM kyc.kyc_steps s WHERE s.user_id = pg_temp.who(p_n) AND s.kind = p_kind;
  PERFORM pg_temp.act(9);
  SET LOCAL ROLE authenticated;
  SELECT public.decide_kyc_step('k199-decide-' || gen_random_uuid(), v_step,
           CASE WHEN p_yes THEN 'approved' ELSE 'rejected' END::public.kyc_decision,
           CASE WHEN NOT p_yes THEN 'document_unreadable' END)::text INTO v;
  RESET ROLE;
  RETURN v;
END $fn$;
-- Every email the person gets, in order.
CREATE FUNCTION pg_temp.mails(p_n integer) RETURNS text LANGUAGE sql AS $fn$
  SELECT coalesce(string_agg(o.payload ->> 'mail', ', ' ORDER BY o.id), 'none')
  FROM private.outbox o
  WHERE o.aggregate = 'user' AND o.aggregate_id = pg_temp.who(p_n)::text
    AND o.event_type = 'notification.created' AND o.payload ? 'mail';
$fn$;
-- The channels of the last notice.
CREATE FUNCTION pg_temp.channels(p_n integer) RETURNS text LANGUAGE sql AS $fn$
  SELECT (SELECT string_agg(c, ' ') FROM jsonb_array_elements_text(o.payload -> 'channels') c)
  FROM private.outbox o
  WHERE o.aggregate = 'user' AND o.aggregate_id = pg_temp.who(p_n)::text
    AND o.event_type = 'notification.created' ORDER BY o.id DESC LIMIT 1;
$fn$;
CREATE FUNCTION pg_temp.address(p_n integer) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE v text;
BEGIN
  SET LOCAL ROLE service_role;
  SELECT coalesce(a.address, '-') || ' ' || coalesce(a.reason, '-') INTO v
  FROM public.dispatch_mail_address(pg_temp.who(p_n)) a;
  RESET ROLE;
  RETURN v;
END $fn$;

-- ---------------------------------------------------------------------------
-- 1. Approved: one email, with the step that completes it, for somebody without the app.
-- ---------------------------------------------------------------------------
SELECT pg_temp.sends(1, 1);
SELECT is(pg_temp.mails(1), 'none', 'sending an ID sends nobody an email');
SELECT is(pg_temp.decides(1, 'government_id', true), 'verified', 'the officer approves the number');
SELECT is(pg_temp.mails(1), 'none', 'which decides half of it, so there is no email yet');
SELECT is(pg_temp.decides(1, 'id_document_capture', true), 'verified', 'and the photo');
SELECT is(pg_temp.mails(1), 'id_approved', 'now they may work, and one email says so');
SELECT is(pg_temp.channels(1), 'push email', 'on a channel of its own beside the phone they may have one day');
SELECT ok((SELECT NOT o.payload::text LIKE '%1990000%' FROM private.outbox o
           WHERE o.aggregate_id = pg_temp.who(1)::text AND o.payload ? 'mail'),
  'the notice holds no ID number');

-- ---------------------------------------------------------------------------
-- 2. A phone that takes our alerts tells them; one that may not, does not.
-- ---------------------------------------------------------------------------
INSERT INTO public.user_devices (user_id, platform, device_fingerprint_hash, push_token, app_version)
SELECT pg_temp.who(n), 'android', sha256(('phone199-' || n)::bytea), 'push-199-' || n, '1.6.1'
FROM generate_series(2, 3) n;
INSERT INTO public.notification_preferences (user_id, channel, category, enabled)
VALUES (pg_temp.who(3), 'push', 'transactional', false);
SELECT pg_temp.sends(2, 1), pg_temp.sends(3, 1);
SELECT pg_temp.decides(n, k, true)
FROM generate_series(2, 3) n, unnest(ARRAY['government_id', 'id_document_capture']::public.kyc_step_kind[]) k;
SELECT is((SELECT count(*)::integer FROM public.profiles p
           WHERE p.user_id IN (pg_temp.who(2), pg_temp.who(3)) AND p.provider_verification = 'verified'), 2,
  'two people with a phone are approved');
SELECT is(pg_temp.mails(2), 'none', 'the one whose phone tells them gets no email');
SELECT is(pg_temp.channels(2), 'push', 'only the alert');
SELECT is(pg_temp.mails(3), 'id_approved', 'the one who switched alerts off gets one');
SELECT is(pg_temp.channels(3), 'email', 'and no alert');

-- ---------------------------------------------------------------------------
-- 3. Refused: one email for what they sent, however many steps are refused, and one for the next time.
-- ---------------------------------------------------------------------------
SELECT pg_temp.sends(4, 1);
SELECT is(pg_temp.decides(4, 'government_id', false), 'rejected', 'the officer refuses a number');
SELECT is(pg_temp.mails(4), 'id_refused', 'an email says so');
SELECT is(pg_temp.decides(4, 'id_document_capture', false), 'rejected', 'and the photo with it');
SELECT is(pg_temp.mails(4), 'id_refused', 'which is the same news, so there is no second one');
SELECT pg_temp.sends(4, 2);
SELECT is(pg_temp.decides(4, 'id_document_capture', false), 'rejected', 'they send both again, and the photo is refused');
SELECT is(pg_temp.mails(4), 'id_refused, id_refused', 'which is news');
SELECT pg_temp.sends(4, 3, false);
SELECT is(pg_temp.decides(4, 'government_id', true), 'verified', 'the photo comes again, and the number is fine this time');
SELECT is(pg_temp.mails(4), 'id_refused, id_refused', 'but they may not work yet, so nothing says that they may');
SELECT is(pg_temp.decides(4, 'id_document_capture', true), 'verified', 'so is the photo');
SELECT is(pg_temp.mails(4), 'id_refused, id_refused, id_approved', 'and now it does');

-- ---------------------------------------------------------------------------
-- 4. Nothing else goes out by email.
-- ---------------------------------------------------------------------------
INSERT INTO public.notification_preferences (user_id, channel, category, enabled)
VALUES (pg_temp.who(5), 'email', 'transactional', true);
SELECT ok(private.notify(pg_temp.who(5), 'job_status', 'notifJobAssignedTitle', 'notifJobAssignedBody') IS NOT NULL
          AND pg_temp.channels(5) = 'push email' AND pg_temp.mails(5) = 'none',
  'a notice about an errand names no text, also when an older setting has email on');
SELECT ok(private.notify(pg_temp.who(5), 'system', 'notifKycRejectedTitle', 'notifKycRejectedBody',
                         '{"kind": "police_clearance"}') IS NOT NULL AND pg_temp.mails(5) = 'none',
  'nor does a step their country does not ask for');
SELECT ok(private.notify(pg_temp.who(5), 'system', 'notifKycRejectedTitle', 'notifKycRejectedBody') IS NOT NULL
          AND pg_temp.mails(5) = 'none', 'nor one that names no step');
SELECT pg_temp.sends(6, 1);
UPDATE public.remote_config SET value = 'false' WHERE key = 'mail.id_decisions';
SELECT ok(pg_temp.decides(6, 'government_id', false) = 'rejected' AND pg_temp.mails(6) = 'none',
  'and with the switch off there is none at all');

-- ---------------------------------------------------------------------------
-- 5. The address: for the worker alone, confirmed, and only so many a day.
-- ---------------------------------------------------------------------------
SELECT ok(NOT has_function_privilege('anon', 'public.dispatch_mail_address(uuid)', 'EXECUTE')
          AND NOT has_function_privilege('authenticated', 'public.dispatch_mail_address(uuid)', 'EXECUTE')
          AND has_function_privilege('service_role', 'public.dispatch_mail_address(uuid)', 'EXECUTE'),
  'only the worker can ask for an address');
SELECT is(pg_temp.address(1), 'person1@mail199.test -', 'it gets the one the account was confirmed with');
SELECT is(pg_temp.address(7), '- mail_no_address', 'and none that nobody confirmed');
SELECT is(pg_temp.address(8 - 8), '- mail_no_address', 'nor one of somebody who is not there');

UPDATE public.remote_config SET value = '2' WHERE key = 'mail.max_per_day';
INSERT INTO public.notification_deliveries (notification_id, user_id, channel, provider, status, attempted_at)
VALUES (199001, pg_temp.who(1), 'email', 'resend', 'sent', now()),
       (199002, pg_temp.who(1), 'email', 'resend', 'sent', now() - interval '25 hours'),
       (199003, pg_temp.who(1), 'email', 'resend', 'failed', now()),
       (199004, pg_temp.who(1), 'email', 'console', 'sent', now()),
       (199005, pg_temp.who(1), 'push', 'fcm', 'sent', now());
SELECT is(pg_temp.address(1), 'person1@mail199.test -',
  'yesterday''s, failed ones, practice and alerts do not count towards the day');
INSERT INTO public.notification_deliveries (notification_id, user_id, channel, provider, status)
VALUES (199006, pg_temp.who(1), 'email', 'resend', 'sent');
SELECT is(pg_temp.address(1), '- mail_day_full', 'when the day is full there is no address any more');
DELETE FROM public.remote_config WHERE key = 'mail.max_per_day';
SELECT is(pg_temp.address(1), '- mail_day_full', 'and none without a number for the day');

SELECT ok(NOT has_function_privilege('authenticated', 'private.id_decision_mail(uuid, text, jsonb, text[])', 'EXECUTE')
          AND NOT has_function_privilege('anon', 'private.id_decision_mail(uuid, text, jsonb, text[])', 'EXECUTE'),
  'which text goes out is nobody''s to ask');
SELECT is((SELECT count(*)::integer FROM public.remote_config
           WHERE key IN ('mail.id_decisions', 'mail.max_per_day') AND client_visible), 0,
  'and the apps are told neither setting');

SELECT * FROM finish();
ROLLBACK;
