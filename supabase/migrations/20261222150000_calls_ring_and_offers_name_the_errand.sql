-- Five things a person meets on an ordinary errand (fix round 2026-12-22).
--
--   the switches   Every save of a notification switch or of quiet hours was refused. The apps send
--                  the whole row (an upsert), and that needs UPDATE on the key columns as well. A
--                  person still reaches only their own rows: the policies compare `user_id` before
--                  and after the change.
--   calls          The alert of a call waited for the minute's turn of `notifications-dispatch`, came
--                  without a sound of its own, and the call was given up after 45 seconds. It now
--                  leaves with the call, rings, and the call waits 60 seconds, as long as the
--                  caller's app does. An alert that could not be sent in that time is dropped. A
--                  block between the two stops calls as it stops messages.
--   my offers      A provider's own offers named no errand: a provider who is not on the job may not
--                  read the request, and nothing else answered it.
--   the map        A customer who opened the map saw no provider until the next message from the
--                  provider's phone, which comes only when it moves. The last known position is
--                  now there at once, with its age: that of the person doing the job, and only
--                  since they set off.
--   meet-ups       Once Meet is open for an account, whoever hosts or joins a meet-up has given a
--                  date of birth. Looking stays as it was.

GRANT UPDATE (user_id, channel, category) ON public.notification_preferences TO authenticated;

UPDATE public.remote_config SET value = '60'
WHERE key = 'call_ring_timeout_seconds' AND country_code IS NULL AND value = '45';

CREATE OR REPLACE FUNCTION private.notification_alert(p_user uuid, p_kind public.notification_kind)
RETURNS text
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  -- `p_user` is unused today on purpose: the owner's rule is every recipient, and the argument is
  -- where a per-person rule (online only, a mute switch) would read from without touching callers.
  SELECT CASE WHEN p_kind IN ('request_matched', 'call_incoming') THEN 'job' END;
$$;

-- Whether a block stands between the customer and whoever does the job, the business or the worker it
-- sent. The chat asks the same of the business (`messages_refuse_blocked`).
CREATE FUNCTION private.job_is_blocked(p_request_id uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.requests r JOIN public.jobs j ON j.request_id = r.id
    WHERE r.id = p_request_id
      AND (private.is_blocked_pair(r.customer_id, j.provider_id)
           OR private.is_blocked_pair(r.customer_id, j.worker_id)));
$$;
REVOKE ALL ON FUNCTION private.job_is_blocked(uuid) FROM PUBLIC, anon, authenticated;

-- Restated whole from 20260921120500. New: the block, and the last statement before the answer.
CREATE OR REPLACE FUNCTION public.start_call(p_idempotency_key text, p_request_id uuid)
RETURNS TABLE (
  call_id uuid, room_name text, identity text, counterparty_id uuid,
  status public.call_status, is_caller boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_other  uuid;
  v_live   public.calls%ROWTYPE;
  v_id     uuid;
  v_room   text;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'start_call',
    jsonb_build_object('request_id', p_request_id));
  IF v_claim IS NOT NULL THEN
    RETURN QUERY SELECT (v_claim ->> 'call_id')::uuid, v_claim ->> 'room_name',
                        v_claim ->> 'identity', (v_claim ->> 'counterparty_id')::uuid,
                        (v_claim ->> 'status')::public.call_status,
                        (v_claim ->> 'is_caller')::boolean;
    RETURN;
  END IF;

  IF NOT private.is_job_participant(p_request_id) THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF NOT private.chat_is_open(p_request_id) THEN
    RAISE EXCEPTION 'ERR_CALL_WINDOW_CLOSED' USING ERRCODE = 'P0001';
  END IF;

  v_other := private.call_counterparty(p_request_id, v_uid);
  IF v_other IS NULL OR v_other = v_uid THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF private.job_is_blocked(p_request_id) THEN
    RAISE EXCEPTION 'ERR_BLOCKED' USING ERRCODE = 'P0001';
  END IF;

  -- Simultaneous attempts. Whoever got there first owns the call; the second caller is handed
  -- the same room and told they are the callee, so their screen becomes "answer" rather than a
  -- second ring nobody wanted.
  SELECT * INTO v_live FROM public.calls c
  WHERE c.request_id = p_request_id AND c.status IN ('ringing', 'active')
  FOR UPDATE;
  IF FOUND THEN
    PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
      jsonb_build_object('call_id', v_live.id, 'room_name', v_live.room_name,
                         'identity', v_uid::text,
                         'counterparty_id',
                         CASE WHEN v_live.caller_id = v_uid THEN v_live.callee_id
                              ELSE v_live.caller_id END,
                         'status', v_live.status, 'is_caller', v_live.caller_id = v_uid));
    RETURN QUERY SELECT v_live.id, v_live.room_name, v_uid::text,
                        CASE WHEN v_live.caller_id = v_uid THEN v_live.callee_id
                             ELSE v_live.caller_id END,
                        v_live.status, v_live.caller_id = v_uid;
    RETURN;
  END IF;

  v_room := 'job-' || replace(p_request_id::text, '-', '') || '-'
            || encode(extensions.gen_random_bytes(6), 'hex');
  INSERT INTO public.calls (request_id, room_name, caller_id, callee_id)
  VALUES (p_request_id, v_room, v_uid, v_other)
  RETURNING id INTO v_id;

  PERFORM private.notify(v_other, 'call_incoming',
    'notification.call.incoming.title', 'notification.call.incoming.body',
    jsonb_build_object('request_id', p_request_id, 'call_id', v_id, 'room_name', v_room),
    '/calls/' || v_id::text);
  -- The ring itself: a VoIP push is the reliable path, but a participant with the app open
  -- should not wait for APNs to round-trip.
  PERFORM private.broadcast('job:' || p_request_id::text, 'call.incoming',
    jsonb_build_object('call_id', v_id, 'room_name', v_room, 'caller_id', v_uid,
                       'callee_id', v_other));
  PERFORM private.emit_event('call', v_id::text, 'call.started',
    jsonb_build_object('call_id', v_id, 'request_id', p_request_id, 'room_name', v_room,
                       'caller_id', v_uid, 'callee_id', v_other));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('call_id', v_id, 'room_name', v_room, 'identity', v_uid::text,
                       'counterparty_id', v_other, 'status', 'ringing', 'is_caller', true));
  -- Posted once this commits. The cron job still sends whatever this one misses. As it does, first
  -- drop what is too old: the worker sends everything that waits.
  PERFORM private.expire_stale_notification_events();
  PERFORM private.invoke_edge_worker('notifications-worker');

  RETURN QUERY SELECT v_id, v_room, v_uid::text, v_other,
                      'ringing'::public.call_status, true;
END $$;

-- Restated whole from 20261222120130. New: after a block the call ends in silence. The message in
-- the chat would be refused, and with it the end of the call.
CREATE OR REPLACE FUNCTION private.record_missed_call(p_call public.calls)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_conv     uuid;
  v_customer uuid;
BEGIN
  IF private.job_is_blocked(p_call.request_id) THEN
    RETURN;
  END IF;
  SELECT c.id INTO v_conv FROM public.conversations c WHERE c.request_id = p_call.request_id;
  IF NOT FOUND THEN
    INSERT INTO public.conversations (request_id) VALUES (p_call.request_id)
    ON CONFLICT (request_id) DO UPDATE SET request_id = excluded.request_id
    RETURNING id INTO v_conv;
  END IF;

  -- No body: the type says what happened and the app renders it. A sentence here would be
  -- English in somebody else's language.
  INSERT INTO public.messages (conversation_id, sender_id, type, body)
  VALUES (v_conv, p_call.caller_id, 'system', NULL);

  SELECT r.customer_id INTO v_customer FROM public.requests r WHERE r.id = p_call.request_id;
  PERFORM private.notify(p_call.callee_id, 'call_missed',
    'notification.call.missed.title', 'notification.call.missed.body',
    jsonb_build_object('request_id', p_call.request_id, 'call_id', p_call.id),
    CASE WHEN p_call.callee_id = v_customer THEN '/jobs/' ELSE '/provider/jobs/' END
      || p_call.request_id::text);
END $$;

-- Restated whole from 20260921120500. New: a call whose missed-call message cannot be written still
-- ends, and so does everybody else's.
CREATE OR REPLACE FUNCTION private.expire_calls()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_secs  integer := coalesce(private.remote_config_int('call_ring_timeout_seconds'), 60);
  v_count integer := 0;
  v_call  public.calls%ROWTYPE;
BEGIN
  FOR v_call IN
    UPDATE public.calls c
    SET status = 'missed', ended_at = now(), duration_s = 0
    WHERE c.status = 'ringing'
      AND c.started_at < now() - make_interval(secs => v_secs)
    RETURNING c.*
  LOOP
    BEGIN
      PERFORM private.record_missed_call(v_call);
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'missed call % not written to the chat: %', v_call.id, SQLSTATE;
    END;
    PERFORM private.broadcast('job:' || v_call.request_id::text, 'call.ended',
      jsonb_build_object('call_id', v_call.id, 'status', 'missed'));
    PERFORM private.emit_event('call', v_call.id::text, 'call.ended',
      jsonb_build_object('call_id', v_call.id, 'request_id', v_call.request_id,
                         'status', 'missed', 'by', NULL));
    v_count := v_count + 1;
  END LOOP;
  RETURN v_count;
END $$;

-- Restated whole from 20261026120000. New: the alert of a call goes only while the call rings. Sent
-- later, or tried again, it would ring for somebody who is no longer there.
CREATE OR REPLACE FUNCTION private.expire_stale_notification_events()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_minutes integer := greatest(coalesce(private.remote_config_int('notifications.push_max_age_minutes'), 120), 1);
  v_ring    integer := coalesce(private.remote_config_int('call_ring_timeout_seconds'), 60);
  v_count   integer;
BEGIN
  UPDATE private.outbox o
  SET dispatched_at = now(), last_error = 'ERR_NOTIFICATION_STALE'
  WHERE o.dispatched_at IS NULL
    AND o.aggregate = 'user'
    AND o.event_type = 'notification.created'
    AND CASE WHEN o.payload ->> 'kind' = 'call_incoming'
             THEN NOT EXISTS (SELECT 1 FROM public.calls c
                              WHERE c.id = private.try_uuid(o.payload -> 'params' ->> 'call_id')
                                AND c.status = 'ringing'
                                AND c.started_at > now() - make_interval(secs => v_ring))
             ELSE o.created_at < now() - make_interval(mins => v_minutes) END;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END $$;

-- What a provider's own offers are about: what the card in the feed said, and where the errand
-- stands. Never an address, a name or the exact point, which wait for the paid job. The words staff
-- took down stay down here too. Once the errand has left the feed, only the provider who was chosen
-- goes on reading it: to the others it is the service they offered on, and closed.
CREATE FUNCTION public.my_offer_requests()
RETURNS TABLE (
  thread_id uuid, request_id uuid, category_key text, is_custom_category boolean,
  custom_category_label text, description text, urgency public.urgency,
  pickup_approx_lat double precision, pickup_approx_lng double precision,
  has_destination boolean, scheduled_at timestamptz, item_float_minor bigint,
  currency char(3), request_status public.job_status)
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  RETURN QUERY
  SELECT t.id, r.id, sc.key, r.is_custom_category,
         CASE WHEN x.told AND r.moderation_status <> 'rejected' THEN r.custom_category_label END,
         CASE WHEN x.told AND r.moderation_status <> 'rejected' THEN r.description END,
         r.urgency,
         CASE WHEN x.told THEN
           round(extensions.ST_Y(r.pickup_point::extensions.geometry)::numeric, 2)::double precision END,
         CASE WHEN x.told THEN
           round(extensions.ST_X(r.pickup_point::extensions.geometry)::numeric, 2)::double precision END,
         x.told AND (r.destination_point IS NOT NULL OR r.destination_label IS NOT NULL),
         CASE WHEN x.told THEN r.scheduled_at END,
         CASE WHEN x.told THEN r.item_float_minor END,
         r.currency,
         CASE WHEN x.told THEN r.status ELSE 'closed' END
  FROM public.offer_threads t
  JOIN public.requests r ON r.id = t.request_id
  JOIN public.service_categories sc ON sc.id = r.category_id
  LEFT JOIN public.jobs j ON j.request_id = r.id
  CROSS JOIN LATERAL (
    SELECT r.status IN ('published', 'offers_received', 'negotiating')
           OR coalesce(j.provider_id = v_uid, false) AS told) x
  WHERE t.provider_id = v_uid
    -- A block after the choice ends nothing: the customer can still pay, and this is the chosen
    -- provider's only view of the errand until they do.
    AND (coalesce(j.provider_id = v_uid, false) OR NOT private.is_blocked_pair(r.customer_id, v_uid))
  ORDER BY t.created_at DESC, t.id
  LIMIT 200;
END $$;

-- Restated whole from 20260922120500. New: a position belongs to the job its sender has set off for.
-- A business reports none for a job its worker does, and a paid job that has not begun says nothing
-- about where its provider is: they may be at another customer's door, or at home.
CREATE OR REPLACE FUNCTION public.heartbeat(
  p_lat double precision,
  p_lng double precision,
  p_heading smallint DEFAULT NULL,
  p_speed_cm_s integer DEFAULT NULL,
  p_accuracy_m integer DEFAULT NULL,
  p_is_mock boolean DEFAULT false
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_point    extensions.geography(Point, 4326);
  v_existing public.provider_live_location%ROWTYPE;
  v_min_move integer := coalesce(private.remote_config_int('location_min_move_m'), 25);
  v_max_gap  integer := coalesce(private.remote_config_int('location_max_interval_s'), 60);
  v_request  uuid;
BEGIN
  IF p_lat IS NULL OR p_lng IS NULL
     OR p_lat NOT BETWEEN -90 AND 90 OR p_lng NOT BETWEEN -180 AND 180 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  PERFORM private.require_active_provider(v_uid);

  v_point := extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326)::extensions.geography;

  SELECT * INTO v_existing FROM public.provider_live_location l
  WHERE l.provider_id = v_uid FOR UPDATE;
  IF FOUND
     AND v_existing.updated_at > now() - make_interval(secs => v_max_gap)
     AND extensions.ST_DWithin(v_existing.pos, v_point, v_min_move) THEN
    RETURN false;
  END IF;

  INSERT INTO public.provider_live_location AS l
    (provider_id, pos, heading, speed_cm_s, accuracy_m, is_mock, updated_at)
  VALUES (v_uid, v_point, p_heading, p_speed_cm_s, p_accuracy_m, coalesce(p_is_mock, false), now())
  ON CONFLICT (provider_id) DO UPDATE
  SET pos = excluded.pos, heading = excluded.heading, speed_cm_s = excluded.speed_cm_s,
      accuracy_m = excluded.accuracy_m, is_mock = excluded.is_mock, updated_at = now();

  -- **Only while on a job**, from setting off to the end of the work. A provider between jobs is
  -- not tracked, which is the whole difference between a trip trail and surveillance. With two
  -- jobs begun, the one they set off for last.
  SELECT j.request_id INTO v_request
  FROM public.jobs j
  JOIN public.requests r ON r.id = j.request_id
  WHERE (j.provider_id = v_uid OR j.worker_id = v_uid)
    AND coalesce(j.worker_id, j.provider_id) = v_uid
    AND r.status IN ('en_route', 'arrived', 'in_progress')
  ORDER BY j.en_route_at DESC NULLS LAST
  LIMIT 1;

  IF v_request IS NOT NULL THEN
    INSERT INTO public.location_samples
      (request_id, provider_id, pos, heading, speed_cm_s, accuracy_m, is_mock)
    VALUES (v_request, v_uid, v_point, p_heading, p_speed_cm_s, p_accuracy_m,
            coalesce(p_is_mock, false));
  END IF;
  RETURN true;
END $$;

-- The point both maps show: where the person doing the job was last seen since they set off. Older
-- rows say where they were before that, and may be a business's while its worker was on the way.
CREATE FUNCTION private.job_last_seen(p_request_id uuid)
RETURNS TABLE (pos extensions.geography(Point, 4326), recorded_at timestamptz)
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT s.pos, s.recorded_at
  FROM public.requests r
  JOIN public.jobs j ON j.request_id = r.id
  JOIN public.location_samples s ON s.request_id = r.id
                                AND s.provider_id = coalesce(j.worker_id, j.provider_id)
                                AND s.recorded_at >= j.en_route_at
  WHERE r.id = p_request_id AND r.status IN ('en_route', 'arrived', 'in_progress')
  ORDER BY s.recorded_at DESC
  LIMIT 1;
$$;
REVOKE ALL ON FUNCTION private.job_last_seen(uuid) FROM PUBLIC, anon, authenticated;

-- Where the provider was last seen on this job, for the people on it, while they are on the way or at
-- work: the point a shared trip link shows (`get_shared_trip`). Never the trail, which waits for the
-- end of the job. The age is counted here, because the clock of a phone can be wrong.
CREATE FUNCTION public.job_live_position(p_request_id uuid)
RETURNS TABLE (lat double precision, lng double precision, seconds_ago integer)
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  PERFORM private.require_user();
  IF NOT coalesce(private.is_job_participant(p_request_id), false) THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  RETURN QUERY
  SELECT extensions.ST_Y(s.pos::extensions.geometry), extensions.ST_X(s.pos::extensions.geometry),
         greatest(extract(epoch FROM now() - s.recorded_at), 0)::integer
  FROM private.job_last_seen(p_request_id) s;
END $$;

-- Restated whole from 20261218150100, with the same point.
CREATE OR REPLACE FUNCTION public.get_shared_trip(p_token text)
RETURNS TABLE (
  status          public.job_status,
  provider_lat    double precision,
  provider_lng    double precision,
  updated_at      timestamptz,
  destination_lat double precision,
  destination_lng double precision,
  expires_at      timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_link public.trip_share_links%ROWTYPE;
BEGIN
  IF p_token IS NULL OR length(p_token) < 32 THEN
    RETURN;
  END IF;

  SELECT * INTO v_link FROM public.trip_share_links l
  WHERE l.token_hash = sha256(convert_to(p_token, 'UTF8'));
  -- An unknown, expired or revoked token returns nothing at all: no row, no error, nothing to
  -- tell someone guessing whether they guessed a real one.
  IF NOT FOUND OR v_link.revoked_at IS NOT NULL OR v_link.expires_at <= now() THEN
    RETURN;
  END IF;

  UPDATE public.trip_share_links l SET last_seen_at = now() WHERE l.id = v_link.id;

  RETURN QUERY
  SELECT r.status,
         extensions.ST_Y(ls.pos::extensions.geometry),
         extensions.ST_X(ls.pos::extensions.geometry),
         ls.recorded_at,
         extensions.ST_Y(r.destination_point::extensions.geometry),
         extensions.ST_X(r.destination_point::extensions.geometry),
         v_link.expires_at
  FROM public.requests r
  LEFT JOIN LATERAL private.job_last_seen(r.id) ls ON true
  WHERE r.id = v_link.request_id
    -- The row while the job is actually running (SH-26).
    AND r.status IN ('assigned', 'en_route', 'arrived', 'in_progress', 'completed_by_provider');
END $$;

REVOKE ALL ON FUNCTION public.my_offer_requests(), public.job_live_position(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_offer_requests(), public.job_live_position(uuid) TO authenticated;

-- Restated whole from 20261217150000. New: no date of birth is asked for, not refused, and only
-- while the account can answer (`meet_check_in` needs the same switch). A refusal that may be tried
-- again (20261222130000) is the same case; while Meet is off it stays a refusal.
CREATE OR REPLACE FUNCTION private.meet_meetup_refusal_raise(p_user uuid)
RETURNS void
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_elig public.meet_eligibility%ROWTYPE;
  v_ask  boolean;
BEGIN
  SELECT * INTO v_elig FROM public.meet_eligibility e WHERE e.user_id = p_user;
  v_ask := (v_elig.status IS NULL OR private.meet_age_refusal_lapsed(v_elig))
           AND private.meet_flag_on('meet.v5', p_user, (SELECT p.country_code
                                                        FROM public.profiles p
                                                        WHERE p.user_id = p_user));
  IF private.meet_device_refused(p_user)
     OR (NOT v_ask AND v_elig.status IN ('refused_minor', 'revoked'))
     OR EXISTS (SELECT 1 FROM public.meet_profiles mp
                WHERE mp.user_id = p_user AND mp.hold_reason IS NOT NULL) THEN
    RAISE EXCEPTION 'ERR_MEET_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;
  IF private.meet_suspended_until(p_user) IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_MEET_SUSPENDED' USING ERRCODE = 'P0001';
  END IF;
  IF v_ask THEN
    RAISE EXCEPTION 'ERR_MEET_ELIGIBILITY_REQUIRED' USING ERRCODE = 'P0001';
  END IF;
END $$;
