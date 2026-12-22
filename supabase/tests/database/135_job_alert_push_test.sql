-- Job alerts (ADR-0059): a new job reaching a provider is pushed as a loud, vibrating alert.
-- The decision is made by `private.notify` and travels on the outbox event; the worker and the
-- FCM sender only read it.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(16);

INSERT INTO auth.users (id, phone) VALUES
  ('b5111111-1111-4111-8111-aaaaaaaaaaaa', '2348000013501'),   -- provider, online
  ('b5222222-2222-4222-8222-aaaaaaaaaaaa', '2348000013502'),   -- provider, offline
  ('b5333333-3333-4333-8333-aaaaaaaaaaaa', '2348000013503');   -- customer
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id IN ('b5111111-1111-4111-8111-aaaaaaaaaaaa', 'b5222222-2222-4222-8222-aaaaaaaaaaaa',
                  'b5333333-3333-4333-8333-aaaaaaaaaaaa');
INSERT INTO public.provider_profiles (user_id, online, online_since) VALUES
  ('b5111111-1111-4111-8111-aaaaaaaaaaaa', true, now()),
  ('b5222222-2222-4222-8222-aaaaaaaaaaaa', false, NULL);

CREATE TEMP TABLE ev (name text PRIMARY KEY, payload jsonb);

CREATE FUNCTION pg_temp.notify_and_read(p_user uuid, p_kind public.notification_kind)
RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  PERFORM private.notify(p_user, p_kind, 'notification.test.title', 'notification.test.body',
    jsonb_build_object('request_id', 'b5999999-9999-4999-8999-aaaaaaaaaaaa'),
    '/provider/requests/b5999999-9999-4999-8999-aaaaaaaaaaaa');
  RETURN (SELECT o.payload FROM private.outbox o
          WHERE o.event_type = 'notification.created' AND o.aggregate_id = p_user::text
          ORDER BY o.id DESC LIMIT 1);
END $$;

-- ---------------------------------------------------------------------------
-- The rule
-- ---------------------------------------------------------------------------
SELECT has_function('private', 'notification_alert', ARRAY['uuid', 'notification_kind'],
  'the alert decision is one function, so narrowing it later is a change in one place');
SELECT is(private.notification_alert(NULL, 'request_matched'), 'job',
  'a new job reaching a provider is a job alert');
SELECT is((SELECT string_agg(k::text, ',' ORDER BY k::text)
           FROM unnest(enum_range(NULL::public.notification_kind)) AS k
           WHERE private.notification_alert(NULL, k) IS NOT NULL), 'call_incoming,request_matched',
  'a call rings too (20261222150000), and nothing else: a chat message or a Meet like stays an ordinary push');
SELECT ok(NOT has_function_privilege('authenticated',
            'private.notification_alert(uuid, public.notification_kind)', 'EXECUTE')
          AND NOT has_function_privilege('anon',
            'private.notification_alert(uuid, public.notification_kind)', 'EXECUTE'),
  'no app can call the decision');

-- ---------------------------------------------------------------------------
-- Every provider the job reaches, online or offline (the owner, 2026-12-19)
-- ---------------------------------------------------------------------------
INSERT INTO ev VALUES ('online', pg_temp.notify_and_read('b5111111-1111-4111-8111-aaaaaaaaaaaa', 'request_matched'));
SELECT is((SELECT payload ->> 'alert' FROM ev WHERE name = 'online'), 'job',
  'an online provider''s new-job push carries the alert');
INSERT INTO ev VALUES ('offline', pg_temp.notify_and_read('b5222222-2222-4222-8222-aaaaaaaaaaaa', 'request_matched'));
SELECT is((SELECT payload ->> 'alert' FROM ev WHERE name = 'offline'), 'job',
  'so does an offline provider''s: the owner chose every provider the job reaches');
SELECT is((SELECT payload -> 'channels' FROM ev WHERE name = 'offline'), '["push"]'::jsonb,
  'who is told is unchanged: push, as before');
SELECT is((SELECT payload ->> 'urgent' FROM ev WHERE name = 'offline'), 'false',
  'and a new job is still not job-critical, so it does not jump quiet hours');
SELECT is((SELECT array_agg(k ORDER BY k) FROM ev, jsonb_object_keys(ev.payload) AS k WHERE ev.name = 'online'),
  ARRAY['alert', 'body_key', 'channels', 'deep_link', 'kind', 'notification_id', 'params',
        'title_key', 'urgent'],
  'the alert is one added key on the event the worker already reads');

-- ---------------------------------------------------------------------------
-- Every other kind is exactly what it was
-- ---------------------------------------------------------------------------
INSERT INTO ev VALUES ('offer', pg_temp.notify_and_read('b5111111-1111-4111-8111-aaaaaaaaaaaa', 'offer_accepted'));
SELECT ok(NOT (SELECT payload ? 'alert' FROM ev WHERE name = 'offer'),
  'an accepted offer to the same provider carries no alert');
SELECT is((SELECT array_agg(k ORDER BY k) FROM ev, jsonb_object_keys(ev.payload) AS k WHERE ev.name = 'offer'),
  ARRAY['body_key', 'channels', 'deep_link', 'kind', 'notification_id', 'params', 'title_key', 'urgent'],
  'and its event has exactly the eight keys it had before');
INSERT INTO ev VALUES ('customer', pg_temp.notify_and_read('b5333333-3333-4333-8333-aaaaaaaaaaaa', 'rating_received'));
SELECT ok(NOT (SELECT payload ? 'alert' FROM ev WHERE name = 'customer'),
  'a customer''s ordinary notification carries none either');

-- ---------------------------------------------------------------------------
-- When the push is held back, there is nothing to ring
-- ---------------------------------------------------------------------------
INSERT INTO public.notification_preferences (user_id, channel, category, enabled, quiet_start, quiet_end)
VALUES ('b5222222-2222-4222-8222-aaaaaaaaaaaa', 'push', 'transactional', true,
        ((now() AT TIME ZONE 'Africa/Lagos')::time - interval '1 hour')::time,
        ((now() AT TIME ZONE 'Africa/Lagos')::time + interval '1 hour')::time);
INSERT INTO ev VALUES ('quiet', pg_temp.notify_and_read('b5222222-2222-4222-8222-aaaaaaaaaaaa', 'request_matched'));
SELECT is((SELECT payload -> 'channels' FROM ev WHERE name = 'quiet'), '[]'::jsonb,
  'inside the provider''s quiet hours a new job still waits, as it did before');
SELECT ok(NOT (SELECT payload ? 'alert' FROM ev WHERE name = 'quiet'),
  'and the event carries no alert, because no push will ring');

INSERT INTO public.notification_preferences (user_id, channel, category, enabled)
VALUES ('b5111111-1111-4111-8111-aaaaaaaaaaaa', 'push', 'transactional', false);
INSERT INTO ev VALUES ('push_off', pg_temp.notify_and_read('b5111111-1111-4111-8111-aaaaaaaaaaaa', 'request_matched'));
SELECT ok(NOT (SELECT payload ? 'alert' FROM ev WHERE name = 'push_off'),
  'a provider who turned push off gets no alert either');
SELECT is((SELECT count(*)::int FROM public.notifications
           WHERE user_id = 'b5111111-1111-4111-8111-aaaaaaaaaaaa' AND kind = 'request_matched'), 2,
  'the inbox row is written whatever the push does, so the job is still there when they look');

SELECT * FROM finish();
ROLLBACK;
