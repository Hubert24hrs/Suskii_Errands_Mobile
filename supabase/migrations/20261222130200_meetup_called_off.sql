-- M3 (fix round 2026-12-22): people going are told when a meet-up is called off, whoever calls it
-- off.
--
-- A host who cancels tells them, with a link that opens the meet-up as cancelled. Two other ways a
-- meet-up ends did not. Staff taking one down told nobody but the host, and hid it from the people
-- going, who could still travel to it. And asking for an account to be deleted signed the host out
-- everywhere and left their meet-ups published for the 30 days until the account is erased.
--
-- And one never ended it at all: Meet turning the host away. An account refused as under 18 or
-- suspended kept its meet-ups in everybody's list, open to join, and its places at other people's.
--
-- All of them now end a meet-up through the function `cancel_meetup` uses. Somebody going still opens one
-- staff took down, as cancelled: without the description, which may be why it came down, and without
-- the host's name. Nobody else sees it, its host included, as before.

-- Calls a meet-up off and tells the people going, unless it is already over. Does nothing to one
-- that is off already.
CREATE FUNCTION private.do_cancel_meetup(p_meetup_id uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_ends timestamptz;
BEGIN
  UPDATE public.meetups m
  SET status = 'cancelled', cancelled_at = now(), version = m.version + 1
  WHERE m.id = p_meetup_id AND m.status = 'published'
  RETURNING m.ends_at INTO v_ends;
  IF NOT FOUND THEN
    RETURN;
  END IF;
  IF v_ends > now() THEN
    -- The push carries no title or venue: a lock screen shows only that a meet-up was cancelled.
    PERFORM private.notify(a.user_id, 'system', 'notification.meetup.cancelled.title',
      'notification.meetup.cancelled.body', jsonb_build_object('meetup_id', p_meetup_id),
      '/meet/' || p_meetup_id::text)
    FROM public.meetup_attendees a WHERE a.meetup_id = p_meetup_id;
  END IF;
  PERFORM private.emit_event('meetup', p_meetup_id::text, 'meetup.cancelled', '{}'::jsonb);
END $$;
REVOKE ALL ON FUNCTION private.do_cancel_meetup(uuid) FROM PUBLIC, anon, authenticated;

-- Restated from 20261024120100: the update, the notices and the event are the function above.
CREATE OR REPLACE FUNCTION public.cancel_meetup(p_idempotency_key text, p_meetup_id uuid)
RETURNS public.meetup_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_meetup public.meetups%ROWTYPE;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'cancel_meetup',
    jsonb_build_object('meetup_id', p_meetup_id));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.meetup_status;
  END IF;

  SELECT * INTO v_meetup FROM public.meetups m
  WHERE m.id = p_meetup_id AND m.host_id = v_uid FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_MEETUP_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_meetup.status = 'published' AND v_meetup.ends_at <= now() THEN
    RAISE EXCEPTION 'ERR_MEETUP_CLOSED' USING ERRCODE = 'P0001';
  END IF;
  PERFORM private.do_cancel_meetup(p_meetup_id);

  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', 'cancelled'));
  RETURN 'cancelled'::public.meetup_status;
END $$;

-- Restated from 20261024120100. An upheld case marks the text rejected even when its host had
-- already called the meet-up off, or the people going would go on reading it. An overturned one never
-- puts back what another case took down. The host is told by `private.apply_moderation_decision`.
CREATE OR REPLACE FUNCTION private.meetup_case_decided()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_meetup uuid := private.try_uuid(NEW.subject_id);
BEGIN
  IF NEW.status = 'upheld' THEN
    UPDATE public.meetups m SET moderation_status = 'rejected', version = m.version + 1
    WHERE m.id = v_meetup;
    PERFORM private.do_cancel_meetup(v_meetup);
  ELSIF NEW.status = 'overturned' THEN
    UPDATE public.meetups m SET moderation_status = 'approved', version = m.version + 1
    WHERE m.id = v_meetup AND m.moderation_status <> 'rejected';
  END IF;
  RETURN NEW;
END $$;

-- Who can know of a meet-up at all, and so report it: somebody going, whatever became of it, and
-- everybody in the country while it stands. Its host too, until staff took it down.
CREATE FUNCTION private.meetup_reachable_by(
  p_meetup public.meetups, p_user uuid, p_country char(2))
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT p_meetup.country_code = p_country
     AND (EXISTS (SELECT 1 FROM public.meetup_attendees a
                  WHERE a.meetup_id = p_meetup.id AND a.user_id = p_user)
          OR (p_meetup.moderation_status <> 'rejected'
              AND (p_meetup.status = 'published' OR p_meetup.host_id = p_user)))
     AND NOT private.is_blocked_pair(p_meetup.host_id, p_user);
$$;

-- Restated from 20261024120100. Every list, page and join goes by this. While a host is on hold
-- (`private.meet_on_hold`) their meet-ups are shown to the people going and to the host, who sees no
-- difference, and to nobody else. The meet-ups of a host Meet has turned away are called off, below;
-- one that was being made at that moment is not, so it is hidden the same way.
CREATE OR REPLACE FUNCTION private.meetup_visible_to(
  p_meetup public.meetups, p_user uuid, p_country char(2))
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT private.meetup_reachable_by(p_meetup, p_user, p_country)
     AND (p_meetup.host_id = p_user
          OR EXISTS (SELECT 1 FROM public.meetup_attendees a
                     WHERE a.meetup_id = p_meetup.id AND a.user_id = p_user)
          OR NOT (private.meet_on_hold(p_meetup.host_id)
                  OR private.meet_account_refused(p_meetup.host_id)
                  OR private.meet_suspended_until(p_meetup.host_id) IS NOT NULL));
$$;

REVOKE ALL ON FUNCTION private.meetup_reachable_by(public.meetups, uuid, char)
  FROM PUBLIC, anon, authenticated;

-- Restated from 20261211120000 with the two withheld fields. Every list and page reads this.
CREATE OR REPLACE FUNCTION private.meetup_rows(p_uid uuid, p_lat double precision, p_lng double precision)
RETURNS TABLE (id uuid, title text, description text, topic public.meetup_topic, venue_name text,
               venue_lat double precision, venue_lng double precision, starts_at timestamptz,
               ends_at timestamptz, capacity integer, attendee_count integer,
               status public.meetup_status, host_first_name text, is_host boolean,
               is_attending boolean, distance_km numeric)
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT m.id, m.title, CASE WHEN m.moderation_status <> 'rejected' THEN m.description END,
         m.topic, m.venue_name,
         extensions.ST_Y(m.venue_point::extensions.geometry),
         extensions.ST_X(m.venue_point::extensions.geometry),
         m.starts_at, m.ends_at, m.capacity::integer,
         (SELECT count(*)::integer FROM public.meetup_attendees a WHERE a.meetup_id = m.id),
         m.status,
         CASE WHEN m.moderation_status <> 'rejected'
              THEN COALESCE(hm.first_name, private.first_name(hp.display_name)) END,
         m.host_id = p_uid,
         EXISTS (SELECT 1 FROM public.meetup_attendees a
                 WHERE a.meetup_id = m.id AND a.user_id = p_uid),
         CASE WHEN p_lat IS NULL OR p_lng IS NULL THEN NULL
              ELSE round((extensions.ST_Distance(m.venue_point,
                     extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326)
                       ::extensions.geography) / 1000)::numeric, 1) END
  FROM public.meetups m
  JOIN public.profiles hp ON hp.user_id = m.host_id
  LEFT JOIN public.meet_profiles hm ON hm.user_id = m.host_id
  WHERE private.meetup_visible_to(m, p_uid,
          (SELECT p.country_code FROM public.profiles p WHERE p.user_id = p_uid));
$$;

-- Restated from 20261211120000: no host among the names once staff took it down, and no names for
-- somebody Meet has turned away, who still opens the meet-ups they hosted.
CREATE OR REPLACE FUNCTION public.meetup_attendees(p_meetup_id uuid)
RETURNS TABLE (first_name text, is_host boolean, joined_at timestamptz)
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  IF NOT EXISTS (SELECT 1 FROM private.meetup_rows(v_uid, NULL, NULL) r
                 WHERE r.id = p_meetup_id AND (r.is_host OR r.is_attending)) THEN
    RAISE EXCEPTION 'ERR_MEETUP_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF private.meet_account_refused(v_uid) OR private.meet_suspended_until(v_uid) IS NOT NULL THEN
    RETURN;
  END IF;
  RETURN QUERY
  SELECT COALESCE(mp.first_name, private.first_name(p.display_name)), true, m.created_at
  FROM public.meetups m
  JOIN public.profiles p ON p.user_id = m.host_id
  LEFT JOIN public.meet_profiles mp ON mp.user_id = m.host_id
  WHERE m.id = p_meetup_id AND m.moderation_status <> 'rejected'
  UNION ALL
  (SELECT COALESCE(mp.first_name, private.first_name(p.display_name)), false, a.joined_at
   FROM public.meetup_attendees a
   JOIN public.profiles p ON p.user_id = a.user_id
   LEFT JOIN public.meet_profiles mp ON mp.user_id = a.user_id
   WHERE a.meetup_id = p_meetup_id
     AND NOT private.is_blocked_pair(a.user_id, v_uid)
   ORDER BY a.joined_at);
END $$;

-- ---------------------------------------------------------------------------
-- Somebody Meet turns away, refused as under 18 (by their own date or a corrected one) or suspended,
-- hosts nothing and goes to nothing. What is over stays as it was. Being let back in later brings
-- nothing back: the people going were told.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_end_meetups(p_user uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  PERFORM private.do_cancel_meetup(m.id)
  FROM public.meetups m
  WHERE m.host_id = p_user AND m.status = 'published' AND m.ends_at > now()
  ORDER BY m.id;  -- the order a block locks them in
  DELETE FROM public.meetup_attendees a
  USING public.meetups m
  WHERE a.meetup_id = m.id AND a.user_id = p_user AND m.ends_at > now();
END $$;

CREATE FUNCTION private.meet_turned_away_ends_meetups()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF private.meet_account_refused(NEW.user_id)
     OR private.meet_suspended_until(NEW.user_id) IS NOT NULL THEN
    PERFORM private.meet_end_meetups(NEW.user_id);
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION private.meet_end_meetups(uuid), private.meet_turned_away_ends_meetups()
  FROM PUBLIC, anon, authenticated;
CREATE TRIGGER meet_eligibility_ends_meetups AFTER INSERT OR UPDATE OF status ON public.meet_eligibility
  FOR EACH ROW EXECUTE FUNCTION private.meet_turned_away_ends_meetups();
-- On `ends_at` as well: a permanent ban is a suspension that loses its end when the second person signs,
-- and by then it may have run out and the person be hosting again.
CREATE TRIGGER meet_suspensions_end_meetups AFTER INSERT OR UPDATE OF ends_at ON public.meet_suspensions
  FOR EACH ROW EXECUTE FUNCTION private.meet_turned_away_ends_meetups();

-- The accounts turned away before this.
DO $$
BEGIN
  PERFORM private.meet_end_meetups(x.user_id)
  FROM (SELECT e.user_id FROM public.meet_eligibility e WHERE private.meet_account_refused(e.user_id)
        UNION
        SELECT s.user_id FROM public.meet_suspensions s
        WHERE private.meet_suspended_until(s.user_id) IS NOT NULL) x;
END $$;

-- Restated from 20260927120000 with one step: what the person was still to host is called off, on
-- every request, so that a meet-up made after a first request goes too. Keeping the account later
-- does not bring them back: the people going were told.
CREATE OR REPLACE FUNCTION public.request_account_deletion(p_idempotency_key text)
RETURNS timestamptz
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid   uuid := private.require_user();
  v_claim jsonb;
  v_when  timestamptz;
  v_id    uuid;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'request_account_deletion', '{}'::jsonb);
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'scheduled_for')::timestamptz;
  END IF;

  PERFORM private.do_cancel_meetup(m.id)
  FROM public.meetups m
  WHERE m.host_id = v_uid AND m.status = 'published' AND m.ends_at > now()
  ORDER BY m.id;

  -- Asking twice is not two deletions: the second answer is the first date.
  SELECT d.scheduled_for INTO v_when FROM public.account_deletion_requests d
  WHERE d.user_id = v_uid AND d.status = 'scheduled';

  IF v_when IS NULL THEN
    v_when := now() + make_interval(days =>
      greatest(1, coalesce(private.remote_config_int('account_deletion_grace_days'), 30)));
    INSERT INTO public.account_deletion_requests (user_id, scheduled_for)
    VALUES (v_uid, v_when)
    RETURNING id INTO v_id;

    PERFORM private.audit_write('account.deletion_requested', 'public.account_deletion_requests',
      v_id::text, NULL, jsonb_build_object('scheduled_for', v_when), 'user_requested');
    PERFORM private.emit_event('user', v_uid::text, 'account.deletion_requested',
      jsonb_build_object('scheduled_for', v_when));
    -- Every device, this one included: the app signs out locally on success.
    DELETE FROM auth.sessions s WHERE s.user_id = v_uid;
  END IF;

  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('scheduled_for', v_when));
  RETURN v_when;
END $$;
