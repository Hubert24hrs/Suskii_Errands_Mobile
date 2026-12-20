-- The safety screens say and offer only what works (audit 2026-12-20, R.10 to R.13), and an SOS
-- reaches the person who raised it and Suskii's staff, nobody else (owner, 2026-12-20).
--
-- Read end to end before the 1.6.0 release, an SOS does this: `raise_sos` (20260921120000) writes
-- the incident, an outbox event and a broadcast on `ops:sos`, and when nobody acknowledges it the
-- safety alarm (20261026150000) fails an uptime check, which e-mails the on-call addresses.
-- Nothing else happens. No worker reads the `sos` aggregate, no response partner is contracted
-- (`sos_partners` ships empty, RB-06) and nothing sends anything to a trusted contact. The apps
-- told the person pressing the button that operations, a local security partner and their trusted
-- contacts were all alerted. The words are corrected in the apps and in Ask Suskii; this is the
-- database's share.
--
-- 1. An SOS no longer records notifications that did not happen. `raise_sos` wrote the number of
--    saved contacts into `trusted_contacts_notified`, which the app then showed as "{count}
--    trusted contacts were alerted", and stamped `partner_notified_at` whenever a partner row
--    matched. Both now keep their defaults, 0 and NULL, until something that really sends writes
--    them. `partner_id` stays: it names the partner whose area covers the place, should one ever
--    be contracted, and claims nothing. `update_sos_incident` stops stamping `partner_ack_at` when
--    staff set `dispatched`: only a partner can acknowledge, and there is none.
--
-- 2. The other person on the errand learns nothing about an SOS (owner decision D1): not the row,
--    its status, its place or the desk's note, and not that one exists. `sos_incidents_read` loses
--    its participant clause, and `raise_sos` stops broadcasting on the job's topic. The person who
--    raised it hears on their own `user:{id}` topic instead, from `raise_sos` and from every
--    `update_sos_incident`. For the row that holds when the other person also works for Suskii:
--    staff on the errand neither read the alert nor work it, the rule disputes already keep
--    (nobody judges a job they were on), and nobody works an alert they raised.
--
-- 3. Everybody who works the SOS queue hears a new alert at once (D3). `ops:sos` admitted super
--    admins alone, while support agents and country admins read the same queue in their own
--    countries and saw a new alert only when their page read the list again. It now admits every
--    role the read policy's staff branches admit. A topic cannot be scoped by country, or kept
--    from a desk member who is on the errand, so it carries the alert's id and nothing else: not
--    a person, a place or the errand, and not a country or a status, which would tell a desk
--    member on the errand that the alert they cannot read is theirs, and what became of it. The
--    console re-reads each alert through the policy. A desk member on the errand still receives
--    the id, because a topic is authorised when it is joined, not per message; whether they may
--    work the desk meanwhile is the owner's call (audit 2026-12-20, S2.1). Only the database sends
--    there: `realtime_send_own_topics` refuses every `ops:` topic, or any desk member could
--    broadcast a forged alert to the whole desk.
--
-- 4. The desk can reach the person (D2). `sos_contact_phone` gives staff who can read an open
--    alert the phone number of the person who raised it, and writes an audit row before it
--    answers. It answers NULL when the account has no usable number, which is common: people who
--    sign up themselves use email or Google. `update_sos_incident` also writes an audit row for
--    every change, and adds each note to the ones before it instead of replacing the last.
--
-- 5. Nigeria's pack gets an emergency number. Rwanda's pack and the five wave-1 packs carry
--    `emergency_numbers`; Nigeria's never did, so the SOS screen and Ask Suskii's safety card
--    listed nothing in the first launch country. 112 is the national emergency number, free to
--    call [V: Nigerian Communications Commission, ncc.gov.ng, read 2026-12-20. The Special Duties
--    department's service charter (no date; a 2025 footer) says 112 takes calls from the public at
--    all hours across the country. The same charter says 31 emergency communication centres are
--    working, one is planned per state and five are still to be activated, and it names no state.
--    It also lists as a limitation that response agencies have not all adopted 112 as their only
--    emergency line. A press release with no date of its own describes the launch of 19 March 2020
--    with 112 in 17 states and the FCT, a list without Lagos.] So 112 is the number to show, while
--    whether a call to it is answered in every state is not established by either source. The
--    research pack's other two, police 199 and Lagos 767, are still tagged as assumptions there
--    and are left out: nothing tagged [A] is built as fact.
--
-- 6. `trip_share`, a switch for the "Share live trip" buttons, off. `create_trip_share`
--    (20261218150100) returns a link only once `trip_share_base_url` is set, and it has never
--    been set because no website has a page for the link to open. So the button on the tracking
--    screen, on the SOS screen and on the customer website could only ever answer "This feature
--    is not available yet." The app hides the buttons while the switch is off from the first build
--    made after this change merges; build 36 (1.6.0) was made before it and still shows them. The
--    customer website follows with its own change (fix/web-copy-matches-product). The page and the
--    base URL come first; then the switch (RB-08).
--
-- Signatures, volatility, SECURITY DEFINER, search_path and grants of the three functions
-- replaced here are unchanged; `sos_contact_phone` is new, and the `realtime.messages` send
-- policy is replaced where that table exists.

-- ---------------------------------------------------------------------------
-- 1, 2 and 3. raise_sos. Its only earlier definition is in 20260921120000. What differs: the
-- INSERT leaves the two notification columns at their defaults, nothing goes to the job's topic,
-- `ops:sos` carries the alert's id alone, and the raiser's own topic is told.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.raise_sos(
  p_idempotency_key text,
  p_request_id uuid DEFAULT NULL,
  p_lat double precision DEFAULT NULL,
  p_lng double precision DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid       uuid := private.require_user();
  v_claim     jsonb;
  v_existing  uuid;
  v_id        uuid;
  v_point     extensions.geography(Point, 4326);
  v_country   char(2);
  v_city      uuid;
  v_partner   uuid;
  v_contacts  integer;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'raise_sos',
    jsonb_build_object('request_id', p_request_id));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'incident_id')::uuid;
  END IF;

  -- A second press while one is open joins the first. Someone in trouble pressing twice must not
  -- open two cases, and must not be told "you already did that" either.
  SELECT s.id INTO v_existing FROM public.sos_incidents s
  WHERE s.raised_by = v_uid
    AND s.request_id IS NOT DISTINCT FROM p_request_id
    AND s.status IN ('open', 'acknowledged', 'dispatched');
  IF FOUND THEN
    PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
      jsonb_build_object('incident_id', v_existing));
    RETURN v_existing;
  END IF;

  IF p_request_id IS NOT NULL AND NOT private.is_job_participant(p_request_id) THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF p_lat IS NOT NULL AND p_lng IS NOT NULL THEN
    v_point := extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326)::extensions.geography;
  END IF;

  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = v_uid;
  SELECT r.city_id INTO v_city FROM public.requests r WHERE r.id = p_request_id;
  SELECT sp.id INTO v_partner FROM public.sos_partners sp
  WHERE sp.active AND sp.country_code = v_country
    AND (sp.city_id = v_city OR sp.city_id IS NULL)
  ORDER BY sp.city_id NULLS LAST
  LIMIT 1;

  SELECT count(*)::int INTO v_contacts FROM public.trusted_contacts t WHERE t.user_id = v_uid;

  -- `partner_notified_at` and `trusted_contacts_notified` keep their defaults, NULL and 0: nothing
  -- has told either, and the row must not say otherwise. Whatever sends to them writes these.
  INSERT INTO public.sos_incidents (request_id, raised_by, point, partner_id)
  VALUES (p_request_id, v_uid, v_point, v_partner)
  RETURNING id INTO v_id;

  -- The event and the broadcasts leave in this transaction: an incident that exists and was never
  -- announced is the failure mode this design exists to prevent. Nothing reads the `sos` aggregate
  -- yet; its payload names the partner and counts the saved contacts for a sender that one day
  -- will.
  PERFORM private.emit_event('sos', v_id::text, 'sos.raised',
    jsonb_build_object('incident_id', v_id, 'request_id', p_request_id, 'raised_by', v_uid,
                       'country_code', v_country, 'city_id', v_city, 'partner_id', v_partner,
                       'trusted_contact_count', v_contacts,
                       'has_location', v_point IS NOT NULL));
  -- The id alone on `ops:sos` (header, point 3).
  PERFORM private.broadcast('ops:sos', 'sos.raised', jsonb_build_object('incident_id', v_id));
  -- The raiser's own topic, never the job's: the other person on the errand is told nothing.
  PERFORM private.broadcast('user:' || v_uid::text, 'sos.raised',
    jsonb_build_object('incident_id', v_id, 'request_id', p_request_id, 'status', 'open'));

  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('incident_id', v_id));
  RETURN v_id;
END $$;

-- ---------------------------------------------------------------------------
-- 1, 2 and 4. update_sos_incident. Latest definition in 20261214120000. What differs:
-- `partner_ack_at` is left alone, a note is added to the earlier ones, an audit row is written,
-- the raiser's own topic is told as well as `ops:sos`, which loses the status (header, point 3),
-- and nobody works an alert they raised or one raised on an errand they are on.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.update_sos_incident(
  p_idempotency_key text,
  p_incident_id uuid,
  p_status public.sos_status,
  p_note text DEFAULT NULL
)
RETURNS public.sos_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_from    public.sos_status;
  v_raiser  uuid;
  v_request uuid;
  v_note    text := nullif(btrim(p_note), '');
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'update_sos_incident',
    jsonb_build_object('incident_id', p_incident_id, 'status', p_status));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.sos_status;
  END IF;

  SELECT s.status, s.raised_by, s.request_id INTO v_from, v_raiser, v_request
  FROM public.sos_incidents s
  WHERE s.id = p_incident_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_SOS_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF NOT private.admin_may_read_user(v_raiser, ARRAY['support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  -- Nobody works their own alert, and the other person on the errand learns nothing of it (D1),
  -- whatever else either of them is.
  IF v_raiser = v_uid OR (v_request IS NOT NULL AND private.is_job_participant(v_request)) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'you raised this alert or are on its errand';
  END IF;
  -- A closed incident stays closed: reopening hides how long the first one really took.
  IF v_from IN ('resolved', 'false_alarm') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  -- `partner_ack_at` is a partner's to write, and no partner exists. Notes run oldest first.
  UPDATE public.sos_incidents s
  SET status = p_status,
      ops_assignee_id = coalesce(s.ops_assignee_id, v_uid),
      ops_ack_at = coalesce(s.ops_ack_at, now()),
      resolution_note = CASE WHEN v_note IS NULL THEN s.resolution_note
                             WHEN s.resolution_note IS NULL THEN v_note
                             ELSE s.resolution_note || E'\n' || v_note END,
      resolved_at = CASE WHEN p_status IN ('resolved', 'false_alarm') THEN now()
                         ELSE s.resolved_at END
  WHERE s.id = p_incident_id;

  -- Whether a note came, not its words: the log is append-only and can never be erased, while the
  -- incident and the outbox keep the words.
  PERFORM private.audit_write('sos.update_incident', 'public.sos_incidents', p_incident_id::text,
    jsonb_build_object('status', v_from),
    jsonb_build_object('status', p_status, 'note_added', v_note IS NOT NULL), NULL);
  PERFORM private.emit_event('sos', p_incident_id::text, 'sos.' || p_status::text,
    jsonb_build_object('incident_id', p_incident_id, 'from_status', v_from,
                       'to_status', p_status, 'by', v_uid, 'note', p_note));
  PERFORM private.broadcast('ops:sos', 'sos.updated', jsonb_build_object('incident_id', p_incident_id));
  PERFORM private.broadcast('user:' || v_raiser::text, 'sos.updated',
    jsonb_build_object('incident_id', p_incident_id, 'request_id', v_request,
                       'status', p_status));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', p_status));
  RETURN p_status;
END $$;

-- ---------------------------------------------------------------------------
-- 2. Who reads an incident: the person who raised it, and staff who are not on its errand.
--    Latest definition in 20261218160000. The participant clause is gone, and the two staff
--    branches, otherwise unchanged, leave out an alert raised on an errand the reader is on.
-- ---------------------------------------------------------------------------
DROP POLICY sos_incidents_read ON public.sos_incidents;
CREATE POLICY sos_incidents_read ON public.sos_incidents FOR SELECT TO authenticated
  USING (raised_by = (SELECT auth.uid())
         OR ((request_id IS NULL OR NOT private.is_job_participant(request_id))
             AND ((SELECT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]))
                  OR ((SELECT private.has_admin_role(ARRAY['support_agent']::public.admin_role[]))
                      AND private.admin_scope_allows(
                            (SELECT p.country_code FROM public.profiles p
                             WHERE p.user_id = sos_incidents.raised_by))))));

-- ---------------------------------------------------------------------------
-- 3. Realtime. Restated whole from 20261126120500, its newest definition; only `ops:sos`
--    changes. It admits the roles the staff branches of `sos_incidents_read` admit: super admins,
--    support agents, and country admins, whom `has_admin_role` lets through wherever
--    `support_agent` is asked for. `user:{user_id}` admits that one user and nobody else, which
--    is where an SOS now reaches the person who raised it. Then the send policy, below it.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.may_join_topic(p_topic text)
RETURNS boolean
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := auth.uid();
  v_parts   text[];
  v_request uuid;
BEGIN
  IF v_uid IS NULL OR p_topic IS NULL THEN
    RETURN false;
  END IF;
  v_parts := string_to_array(p_topic, ':');
  v_request := private.try_uuid(v_parts[2]);

  -- user:{user_id}
  IF v_parts[1] = 'user' THEN
    RETURN v_parts[2] = v_uid::text;
  END IF;

  -- request:{request_id}:customer  and  request:{request_id}:provider:{provider_id}
  IF v_parts[1] = 'request' AND v_request IS NOT NULL THEN
    IF v_parts[3] = 'customer' THEN
      RETURN EXISTS (SELECT 1 FROM public.requests r
                     WHERE r.id = v_request AND r.customer_id = v_uid);
    END IF;
    IF v_parts[3] = 'provider' THEN
      -- The provider named in the topic, and only on a request they have a thread on.
      RETURN v_parts[4] = v_uid::text
             AND EXISTS (SELECT 1 FROM public.offer_threads t
                         WHERE t.request_id = v_request AND t.provider_id = v_uid);
    END IF;
    RETURN false;
  END IF;

  -- job:{request_id} — participants, once there is a job
  IF v_parts[1] = 'job' AND v_request IS NOT NULL THEN
    RETURN private.is_job_participant(v_request);
  END IF;

  -- meet:{conversation_id} — its two members, while it is open, Meet chat is open to them and
  -- the two can reach each other both ways (as `meet_send_message` asks). Exactly two parts, so
  -- no suffix rides on a member's right to the conversation.
  IF v_parts[1] = 'meet' THEN
    RETURN v_request IS NOT NULL AND cardinality(v_parts) = 2
           AND EXISTS (SELECT 1 FROM public.meet_conversation_members cm
                       JOIN public.meet_conversations c ON c.id = cm.conversation_id
                       JOIN public.meet_conversation_members peer
                         ON peer.conversation_id = cm.conversation_id
                        AND peer.profile_id <> cm.profile_id
                       WHERE cm.conversation_id = v_request AND cm.user_id = v_uid
                         AND c.status = 'open'
                         AND private.meet_reachable(cm.profile_id, peer.profile_id, false)
                         AND private.meet_reachable(peer.profile_id, cm.profile_id, false))
           AND private.meet_access_refusal(v_uid, 'meet.chat', false) IS NULL;
  END IF;

  -- ops:sos, for everybody who works the SOS queue, in any country
  IF p_topic = 'ops:sos' THEN
    RETURN private.has_admin_role(ARRAY['super_admin', 'support_agent']::public.admin_role[]);
  END IF;

  RETURN false;
END $$;

-- Sending takes the right to join, as in 20260918120600, except on `ops:` topics, where only the
-- database speaks. Guarded the same way, because `realtime.messages` belongs to the realtime
-- service and is absent from a plain PostgreSQL.
DO $$
BEGIN
  IF to_regclass('realtime.messages') IS NOT NULL
     AND EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                 WHERE n.nspname = 'realtime' AND p.proname = 'topic') THEN
    EXECUTE 'DROP POLICY IF EXISTS realtime_send_own_topics ON realtime.messages';
    EXECUTE $pol$
      CREATE POLICY realtime_send_own_topics ON realtime.messages
      FOR INSERT TO authenticated
      WITH CHECK (NOT starts_with(coalesce(realtime.topic(), ''), 'ops:')
                  AND private.may_join_topic(realtime.topic()))
    $pol$;
  ELSE
    RAISE NOTICE 'realtime.messages not present: channel policies skipped';
  END IF;
EXCEPTION
  WHEN insufficient_privilege OR duplicate_object THEN
    RAISE NOTICE 'realtime channel policies not applied here: %', SQLERRM;
END $$;

-- ---------------------------------------------------------------------------
-- 4. sos_contact_phone: the number of the person who raised an alert, for the staff who can read
--    it, while it is open. NULL when the account has no usable number.
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.sos_contact_phone(p_incident_id uuid)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_raiser  uuid;
  v_request uuid;
  v_status  public.sos_status;
  v_phone   text;
BEGIN
  -- The role before the lookup, so nobody outside the desk can tell a missing alert from a
  -- refused one.
  IF NOT private.has_admin_role(ARRAY['super_admin', 'support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF p_incident_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  SELECT s.raised_by, s.request_id, s.status INTO v_raiser, v_request, v_status
  FROM public.sos_incidents s WHERE s.id = p_incident_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_SOS_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  -- The staff branches of `sos_incidents_read`, asked the way `update_sos_incident` asks them,
  -- before the status, so a refusal writes nothing to the audit log.
  IF NOT private.admin_may_read_user(v_raiser, ARRAY['support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF v_raiser = v_uid OR (v_request IS NOT NULL AND private.is_job_participant(v_request)) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'you raised this alert or are on its errand';
  END IF;
  -- Open is every status before closing: the set the queue and one-open indexes are built on.
  IF v_status NOT IN ('open', 'acknowledged', 'dispatched') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  -- Written before the number leaves, and without it.
  PERFORM private.audit_write('sos.contact_phone_read', 'public.sos_incidents',
    p_incident_id::text, NULL,
    jsonb_build_object('subject_id', v_raiser, 'status', v_status), NULL);

  SELECT private.normalise_phone('+' || ltrim(u.phone, '+')) INTO v_phone
  FROM auth.users u
  WHERE u.id = v_raiser AND coalesce(u.phone, '') <> '';
  RETURN v_phone;
END $$;

REVOKE ALL ON FUNCTION public.sos_contact_phone(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.sos_contact_phone(uuid) TO authenticated;

-- ---------------------------------------------------------------------------
-- 5. Nigeria's emergency number. Only where the pack has no list, so an approved change is never
--    undone by a replay.
-- ---------------------------------------------------------------------------
UPDATE public.countries c
SET config = coalesce(c.config, '{}'::jsonb)
             || jsonb_build_object('client', coalesce(c.config -> 'client', '{}'::jsonb)
                  || jsonb_build_object('emergency_numbers',
                       '[{"label_key": "emergencyGeneral", "number": "112"}]'::jsonb))
WHERE c.code = 'NG'
  AND NOT coalesce(c.config -> 'client' ? 'emergency_numbers', false);

-- ---------------------------------------------------------------------------
-- 6. The switch for the "Share live trip" buttons. Off, and present.
-- ---------------------------------------------------------------------------
INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible) VALUES
  ('trip_share', NULL, false, 100, true)
ON CONFLICT DO NOTHING;
