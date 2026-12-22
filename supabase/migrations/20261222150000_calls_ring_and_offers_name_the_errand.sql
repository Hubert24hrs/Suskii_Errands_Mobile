-- Five things a person meets on an ordinary errand (fix round 2026-12-22).
--
--   the switches   Every save of a notification switch or of quiet hours was refused. The apps send
--                  the whole row (an upsert), and that needs UPDATE on the key columns as well. A
--                  person still reaches only their own rows: the policies compare `user_id` before
--                  and after the change.
--   calls          The alert of a call waited for the minute's turn of `notifications-dispatch`, came
--                  without a sound of its own, and the call was given up after 45 seconds. It now
--                  leaves with the call, rings, and the call waits 60 seconds, as long as the
--                  caller's app does.
--   my offers      A provider's own offers named no errand: a provider who is not on the job may not
--                  read the request, and nothing else answered it.
--   the map        A customer who opened the map saw no provider until the next message from the
--                  provider's phone, which comes only when it moves. The last known position is
--                  now there at once, with its age.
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

-- Restated whole from 20260921120500. The last statement before the answer is new.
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
  -- Posted once this commits. The cron job still sends whatever this one misses.
  PERFORM private.invoke_edge_worker('notifications-worker');

  RETURN QUERY SELECT v_id, v_room, v_uid::text, v_other,
                      'ringing'::public.call_status, true;
END $$;

-- What a provider's own offers are about: what the card in the feed said, and where the errand
-- stands. Never an address, a name or the exact point, which wait for the paid job. The words staff
-- took down stay down here too.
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
         CASE WHEN r.moderation_status <> 'rejected' THEN r.custom_category_label END,
         CASE WHEN r.moderation_status <> 'rejected' THEN r.description END,
         r.urgency,
         round(extensions.ST_Y(r.pickup_point::extensions.geometry)::numeric, 2)::double precision,
         round(extensions.ST_X(r.pickup_point::extensions.geometry)::numeric, 2)::double precision,
         r.destination_point IS NOT NULL OR r.destination_label IS NOT NULL,
         r.scheduled_at, r.item_float_minor, r.currency, r.status
  FROM public.offer_threads t
  JOIN public.requests r ON r.id = t.request_id
  JOIN public.service_categories sc ON sc.id = r.category_id
  WHERE t.provider_id = v_uid
    AND NOT private.is_blocked_pair(r.customer_id, v_uid)
  ORDER BY t.created_at DESC, t.id
  LIMIT 200;
END $$;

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
  FROM public.location_samples s
  JOIN public.requests r ON r.id = s.request_id
  WHERE s.request_id = p_request_id AND r.status IN ('en_route', 'arrived', 'in_progress')
  ORDER BY s.recorded_at DESC
  LIMIT 1;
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
