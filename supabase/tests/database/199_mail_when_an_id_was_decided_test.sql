-- 20261231170000: an email when an ID was approved or refused (ADR-0079). What has to hold: the event
-- names one for each decision and not for each step, also when only one half of an ID was sent again; no
-- other notice has one, whatever an older setting says; an email that cannot be sent leaves no event
-- behind; the day's number is limited, because the codes for signing up leave through the same account; and
-- nobody but the worker can ask for an address. That a phone which got the alert makes the email unnecessary
-- is the worker's rule (worker_test.ts).
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(45);

CREATE FUNCTION pg_temp.who(p_n integer) RETURNS uuid LANGUAGE sql IMMUTABLE AS $fn$
  SELECT ('e1990000-0000-4000-8000-' || lpad(p_n::text, 12, '0'))::uuid;
$fn$;
-- 1 to 15 apply as providers, 7 never confirmed the address, 14 has not filled in the provider form, 15 is
-- suspended, 99 is the officer.
INSERT INTO auth.users (id, email, email_confirmed_at)
SELECT pg_temp.who(n), 'person' || n || '@mail199.test', CASE WHEN n <> 7 THEN now() END
FROM unnest(ARRAY[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 99]) n;
UPDATE public.profiles SET country_code = 'NG' WHERE user_id::text LIKE 'e1990000-%';
INSERT INTO public.admin_users (user_id, roles)
VALUES (pg_temp.who(99), ARRAY['verification_officer']::public.admin_role[]);
INSERT INTO public.provider_profiles (user_id) SELECT pg_temp.who(n) FROM generate_series(1, 15) n WHERE n <> 14;
UPDATE public.provider_profiles SET suspended_until = now() + interval '30 days',
                                    suspension_reason_key = 'under_investigation'
WHERE user_id = pg_temp.who(15);
INSERT INTO storage.objects (bucket_id, name)
SELECT 'kyc-docs', pg_temp.who(n) || '/id-' || f || '.jpg'
FROM generate_series(1, 15) n, generate_series(1, 3) f;
DELETE FROM public.remote_config WHERE key = 'kyc_steps_provider';

CREATE FUNCTION pg_temp.act(p_n integer) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', pg_temp.who(p_n), 'role', 'authenticated',
      'aal', CASE WHEN p_n = 99 THEN 'aal2' ELSE 'aal1' END,
      'amr', jsonb_build_array(jsonb_build_object(
        'method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text, true);
$fn$;
CREATE FUNCTION pg_temp.number(p_n integer, p_round integer) RETURNS text LANGUAGE sql IMMUTABLE AS $fn$
  SELECT '199' || lpad(p_n::text, 3, '0') || lpad(p_round::text, 3, '0') || '00';
$fn$;
-- A person sends the number and the photo of their ID, or one of the two. The clock stands still inside a
-- transaction, so whatever happened to the steps before this is put back by an hour.
CREATE FUNCTION pg_temp.sends(p_n integer, p_round integer, p_what text DEFAULT 'both') RETURNS void
LANGUAGE plpgsql AS $fn$
BEGIN
  UPDATE kyc.kyc_steps s SET submitted_at = s.submitted_at - interval '1 hour',
                             reviewed_at = s.reviewed_at - interval '1 hour'
  WHERE s.user_id = pg_temp.who(p_n);
  PERFORM pg_temp.act(p_n);
  SET LOCAL ROLE authenticated;
  IF p_what IN ('both', 'number') THEN
    PERFORM public.submit_identity_document(format('k199-number-%s-%s-0000', p_n, p_round), 'nin',
                                            pg_temp.number(p_n, p_round));
  END IF;
  IF p_what IN ('both', 'photo', 'vehicle papers') THEN
    PERFORM public.submit_kyc_step(format('k199-%s-%s-%s-00000', p_what, p_n, p_round),
      CASE WHEN p_what = 'vehicle papers' THEN 'vehicle_documents' ELSE 'id_document_capture' END::public.kyc_step_kind,
      ARRAY[pg_temp.who(p_n) || '/id-' || p_round || '.jpg']);
  END IF;
  RESET ROLE;
END $fn$;
CREATE FUNCTION pg_temp.decides(p_n integer, p_kind public.kyc_step_kind, p_yes boolean) RETURNS text
LANGUAGE plpgsql AS $fn$
DECLARE v_step uuid; v text;
BEGIN
  SELECT s.id INTO v_step FROM kyc.kyc_steps s WHERE s.user_id = pg_temp.who(p_n) AND s.kind = p_kind;
  PERFORM pg_temp.act(99);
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
-- The event of the last notice, without the numbers that differ each time.
CREATE FUNCTION pg_temp.event(p_n integer) RETURNS jsonb LANGUAGE sql AS $fn$
  SELECT o.payload - 'notification_id'
  FROM private.outbox o
  WHERE o.aggregate = 'user' AND o.aggregate_id = pg_temp.who(p_n)::text
    AND o.event_type = 'notification.created' ORDER BY o.id DESC LIMIT 1;
$fn$;
CREATE FUNCTION pg_temp.channels(p_n integer) RETURNS text LANGUAGE sql AS $fn$
  SELECT string_agg(c, ' ') FROM jsonb_array_elements_text(pg_temp.event(p_n) -> 'channels') c;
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
-- 1. Approved: one email, with the step that completes it.
-- ---------------------------------------------------------------------------
SELECT pg_temp.sends(1, 1);
SELECT is(pg_temp.mails(1), 'none', 'sending an ID sends nobody an email');
SELECT is(pg_temp.decides(1, 'government_id', true), 'verified', 'the officer approves the number');
SELECT is(pg_temp.mails(1), 'none', 'which decides half of it, so there is no email yet');
SELECT is(pg_temp.decides(1, 'id_document_capture', true), 'verified', 'and the photo');
SELECT is(pg_temp.mails(1), 'id_approved', 'now all of it is approved, and one email says so');
SELECT is(pg_temp.channels(1), 'push email', 'beside the alert, which the worker tries first');
SELECT ok((SELECT NOT o.payload::text LIKE '%' || pg_temp.number(1, 1) || '%' FROM private.outbox o
           WHERE o.aggregate_id = pg_temp.who(1)::text AND o.payload ? 'mail'),
  'the notice holds no ID number');

-- ---------------------------------------------------------------------------
-- 2. What a person set for alerts does not take the email away, nor does it double the channel. Nor does it
--    ask whether they may work today: the email says what was decided.
-- ---------------------------------------------------------------------------
INSERT INTO public.notification_preferences (user_id, channel, category, enabled)
VALUES (pg_temp.who(2), 'push', 'transactional', true), (pg_temp.who(2), 'email', 'transactional', true),
       (pg_temp.who(3), 'push', 'transactional', false), (pg_temp.who(3), 'email', 'transactional', false);
SELECT pg_temp.sends(n, 1) FROM unnest(ARRAY[2, 3, 14, 15]) n;
SELECT pg_temp.decides(n, k, true)
FROM unnest(ARRAY[2, 3, 14, 15]) n,
     unnest(ARRAY['government_id', 'id_document_capture']::public.kyc_step_kind[]) k;
SELECT is(pg_temp.mails(2) || ': ' || pg_temp.channels(2), 'id_approved: push email',
  'somebody with both on');
SELECT is(pg_temp.mails(3) || ': ' || pg_temp.channels(3), 'id_approved: email',
  'somebody with both off: this is about their application, not news');
SELECT is(pg_temp.mails(14), 'id_approved', 'somebody who has not filled in the provider form yet');
SELECT is(pg_temp.mails(15), 'id_approved', 'and somebody who is suspended, which is why the text promises no work');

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
SELECT pg_temp.sends(4, 3, 'photo');
SELECT is(pg_temp.decides(4, 'government_id', true), 'verified', 'the photo comes again, and the number is fine this time');
SELECT is(pg_temp.mails(4), 'id_refused, id_refused', 'but that is half of it, so nothing says approved');
SELECT is(pg_temp.decides(4, 'id_document_capture', true), 'verified', 'so is the photo');
SELECT is(pg_temp.mails(4), 'id_refused, id_refused, id_approved', 'and now it does');

-- Only one half comes again, and the other one still stands as refused. The website has a button for each.
SELECT pg_temp.sends(n, 1) FROM unnest(ARRAY[10, 11, 13]) n;
SELECT pg_temp.decides(n, k, false)
FROM unnest(ARRAY[10, 11, 13]) n,
     unnest(ARRAY['id_document_capture', 'government_id']::public.kyc_step_kind[]) k;
SELECT is(pg_temp.mails(10), 'id_refused', 'the photo refused first, then the number: one email as well');
SELECT pg_temp.sends(10, 2, 'photo');
SELECT pg_temp.decides(10, 'id_document_capture', false);
SELECT is(pg_temp.mails(10), 'id_refused, id_refused', 'the photo alone is sent again and refused: they are told');
SELECT pg_temp.sends(10, 3, 'photo');
SELECT pg_temp.decides(10, 'id_document_capture', false);
SELECT is(pg_temp.mails(10), 'id_refused, id_refused, id_refused', 'and the time after that');
SELECT pg_temp.sends(11, 2, 'number');
SELECT pg_temp.decides(11, 'government_id', false);
SELECT is(pg_temp.mails(11), 'id_refused, id_refused', 'the number alone is sent again and refused: they are told');
SELECT pg_temp.sends(12, 1, 'number');
SELECT pg_temp.decides(12, 'government_id', false);
SELECT pg_temp.sends(12, 2, 'photo');
SELECT pg_temp.decides(12, 'id_document_capture', false);
SELECT is(pg_temp.mails(12), 'id_refused, id_refused', 'the number comes alone, and the first photo ever after its refusal');
SELECT pg_temp.sends(13, 2);
SELECT pg_temp.sends(13, 3, 'vehicle papers');
SELECT pg_temp.decides(13, 'vehicle_documents', false);
SELECT is(pg_temp.mails(13), 'id_refused', 'papers their country does not ask for: no email');
SELECT pg_temp.decides(13, 'government_id', false);
SELECT is(pg_temp.mails(13), 'id_refused, id_refused', 'and their refusal does not keep that of the ID back');

-- ---------------------------------------------------------------------------
-- 4. Nothing else goes out by email, and the event of every other notice is what it was.
-- ---------------------------------------------------------------------------
SELECT private.notify(pg_temp.who(5), 'job_status', 'notifJobAssignedTitle', 'notifJobAssignedBody',
                      '{"request_id": "r5"}', '/jobs/r5');
SELECT is(pg_temp.event(5), '{"kind": "job_status", "title_key": "notifJobAssignedTitle",
  "body_key": "notifJobAssignedBody", "params": {"request_id": "r5"}, "deep_link": "/jobs/r5",
  "channels": ["push"], "urgent": true}'::jsonb, 'a notice about an errand: its words, its link and its channel');
INSERT INTO public.notification_preferences (user_id, channel, category, enabled)
VALUES (pg_temp.who(5), 'email', 'transactional', true);
SELECT ok(private.notify(pg_temp.who(5), 'job_status', 'notifJobAssignedTitle', 'notifJobAssignedBody') IS NOT NULL
          AND pg_temp.channels(5) = 'push email' AND pg_temp.mails(5) = 'none',
  'it names no text, also when an older setting has email on');
SELECT ok(private.notify(pg_temp.who(5), 'system', 'notifKycRejectedTitle', 'notifKycRejectedBody',
                         '{"kind": "police_clearance"}') IS NOT NULL AND pg_temp.mails(5) = 'none',
  'nor does a step their country does not ask for');
SELECT ok(private.notify(pg_temp.who(5), 'system', 'notifKycRejectedTitle', 'notifKycRejectedBody') IS NOT NULL
          AND pg_temp.mails(5) = 'none', 'nor one that names no step');
SELECT pg_temp.sends(6, 1);
UPDATE public.remote_config SET value = 'false' WHERE key = 'mail.id_decisions';
SELECT ok(pg_temp.decides(6, 'government_id', false) = 'rejected' AND pg_temp.mails(6) = 'none',
  'and with the switch off there is none at all');
UPDATE public.remote_config SET value = 'true' WHERE key = 'mail.id_decisions';

-- ---------------------------------------------------------------------------
-- 5. An email that cannot be sent leaves no event behind, and the health check does not fail for it. The
--    worker gives it up after its seventh try (`LAST_MAIL_CLAIM` in handler.ts), and the queue has to hand
--    it out as often as that.
-- ---------------------------------------------------------------------------
UPDATE private.outbox SET dispatched_at = now() WHERE dispatched_at IS NULL;
DELETE FROM public.notification_deliveries;
SELECT pg_temp.sends(8, 1);
SELECT pg_temp.decides(8, 'government_id', false);
CREATE FUNCTION pg_temp.an_hour_without_the_mail_company() RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE e record; v_tries integer := 0; v_stuck integer := 0;
BEGIN
  FOR minute IN 1..60 LOOP
    FOR e IN SELECT * FROM public.gateway_claim_outbox(ARRAY['user'], 50) LOOP
      v_tries := v_tries + 1;
      v_stuck := greatest(v_stuck, private.outbox_stuck_count());
      PERFORM public.dispatch_record_notification((e.payload ->> 'notification_id')::bigint,
        e.aggregate_id::uuid, 'email', 'resend', 'failed', 'resend_503');
      PERFORM public.gateway_fail_outbox(e.id, 'ERR_NOTIFICATION_UNDELIVERED', e.attempts < 7);
    END LOOP;
    v_stuck := greatest(v_stuck, private.outbox_stuck_count());
  END LOOP;
  RETURN format('%s tries, stuck %s, health %s', v_tries, v_stuck, private.record_notification_health());
END $fn$;
SELECT is(pg_temp.an_hour_without_the_mail_company(), '7 tries, stuck 0, health warn',
  'seven tries, never counted as stuck, and the check warns');
SELECT is((SELECT string_agg(o.last_error || ', ' || (o.dispatched_at IS NOT NULL)::text, '; ') FROM private.outbox o
           WHERE o.aggregate_id = pg_temp.who(8)::text AND o.payload ? 'mail'),
  'ERR_NOTIFICATION_UNDELIVERED, true', 'the event is closed and says why');
SELECT is((SELECT string_agg(d.channel || ' ' || d.status || ' ' || d.reason_key, '; ')
           FROM public.notification_deliveries d WHERE d.user_id = pg_temp.who(8)),
  'email failed resend_503', 'and so does the record of the delivery');

-- ---------------------------------------------------------------------------
-- 6. The address: for the worker alone, confirmed, and only so many a day.
-- ---------------------------------------------------------------------------
SELECT ok(NOT has_function_privilege('anon', 'public.dispatch_mail_address(uuid)', 'EXECUTE')
          AND NOT has_function_privilege('authenticated', 'public.dispatch_mail_address(uuid)', 'EXECUTE')
          AND has_function_privilege('service_role', 'public.dispatch_mail_address(uuid)', 'EXECUTE'),
  'only the worker can ask for an address');
SELECT is(pg_temp.address(1), 'person1@mail199.test -', 'it gets the one the account was confirmed with');
SELECT is(pg_temp.address(7), '- mail_no_address', 'and none that nobody confirmed');
SELECT is(pg_temp.address(0), '- mail_no_address', 'nor one of somebody who is not there');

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

SELECT ok(NOT has_function_privilege('authenticated', 'private.id_decision_mail(uuid, text, jsonb)', 'EXECUTE')
          AND NOT has_function_privilege('anon', 'private.id_decision_mail(uuid, text, jsonb)', 'EXECUTE'),
  'which text goes out is nobody''s to ask');
SELECT is((SELECT count(*)::integer FROM public.remote_config
           WHERE key IN ('mail.id_decisions', 'mail.max_per_day') AND client_visible), 0,
  'and the apps are told neither setting');

SELECT * FROM finish();
ROLLBACK;
