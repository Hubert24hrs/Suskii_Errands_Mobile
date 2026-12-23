-- C16 and D6 (fix round 2026-12-22): a business invites people by email address.
--
-- An invitation by phone was matched to the number an account signs in with. Nobody signs in with
-- a number any more, so it could never be matched, and the owner was still told it had been sent.
-- The number people type at sign-up cannot be used instead: it is unconfirmed, so anybody could
-- type an invited worker's number and join the business. A confirmed email address is something
-- only the person who reads it can answer for.
--
-- Audit Z.20's rule stands (20261013120400): the owner learns nothing about whether an address has
-- an account. Here it holds because the question is never asked.
--   * `invite_member_by_email` writes the same row for every address, in
--     `private.org_email_invitations`: a blind index and a masked form (`a***@g***.com`), never the
--     address. The only account it reads is the caller's own.
--   * Such an invitation never becomes a row of `organization_members`, which the whole business can
--     read with the account ids in it, before the person accepts. Until then its id, its masked
--     address, its date and its place in the list and in the count stay as they were when it was
--     sent, whatever the person does.
--   * It is matched on `auth.users.email` once that is confirmed, when the person looks at their
--     invitations or accepts one, and is theirs from then on even if they change their address.
--
-- `invite_member_by_phone` answers ERR_FEATURE_UNAVAILABLE for everybody: app build 38 still has the
-- form. Invitations sent by phone before this are still listed, withdrawn and accepted as before.
--
-- Closing an account updates `auth.users` and never deletes the row, so no ON DELETE action fires:
-- `private.erase_account` now removes the invitations that account sent, of both kinds.

SELECT private.create_field_data_key('bidx_org_invite_email');

CREATE TABLE private.org_email_invitations (
  organization_id uuid NOT NULL REFERENCES public.organizations (id) ON DELETE CASCADE,
  email_bidx      bytea NOT NULL,
  email_masked    text NOT NULL,
  role            public.business_role NOT NULL CHECK (role <> 'owner'),
  invited_by      uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  -- The account the invitation is for, once it has looked. Nothing a business can read shows it.
  claimed_by      uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  created_at      timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (organization_id, email_bidx)
);
CREATE INDEX org_email_invitations_bidx ON private.org_email_invitations (email_bidx);
CREATE INDEX org_email_invitations_claimed ON private.org_email_invitations (claimed_by)
  WHERE claimed_by IS NOT NULL;
REVOKE ALL ON private.org_email_invitations FROM PUBLIC, anon, authenticated, service_role;

-- The one form an address is indexed and compared in; NULL when it is not an address.
CREATE FUNCTION private.normalise_email(p_email text)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $$
  SELECT e.email FROM (SELECT lower(btrim(p_email, E' \t\r\n')) AS email) e
  WHERE length(e.email) <= 254
    AND e.email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@.[:space:]]{2,63}$';
$$;
REVOKE ALL ON FUNCTION private.normalise_email(text) FROM PUBLIC, anon, authenticated;

-- The stars are always three, so the length of what they hide does not show.
CREATE FUNCTION private.mask_email(p_email text)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $$
  SELECT left(p_email, 1) || '***@' || left(split_part(p_email, '@', 2), 1) || '***.'
         || substring(p_email FROM '[^.]+$');
$$;
REVOKE ALL ON FUNCTION private.mask_email(text) FROM PUBLIC, anon, authenticated;

-- Gives an account the invitations waiting for its address, if that address is confirmed.
CREATE FUNCTION private.claim_org_email_invitations(p_user uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_email text;
BEGIN
  SELECT private.normalise_email(u.email) INTO v_email
  FROM auth.users u WHERE u.id = p_user AND u.email_confirmed_at IS NOT NULL;
  IF v_email IS NULL THEN
    RETURN;
  END IF;
  UPDATE private.org_email_invitations i SET claimed_by = p_user
  WHERE i.email_bidx = private.blind_index('org_invite_email', v_email) AND i.claimed_by IS NULL;
END $$;
REVOKE ALL ON FUNCTION private.claim_org_email_invitations(uuid) FROM PUBLIC, anon, authenticated;

-- What a person is invited to, one row per business: the newest, when two of their addresses were
-- invited. The list and the accept both read it, so the role shown is the role given.
CREATE FUNCTION private.org_invitations_for(p_user uuid)
RETURNS TABLE (organization_id uuid, role public.business_role, invited_by uuid,
               invited_at timestamptz)
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT DISTINCT ON (w.organization_id) w.organization_id, w.role, w.invited_by, w.invited_at
  FROM (SELECT m.organization_id, m.role, m.invited_by, m.created_at AS invited_at
        FROM public.organization_members m
        WHERE m.user_id = p_user AND m.status = 'invited'
        UNION ALL
        SELECT i.organization_id, i.role, i.invited_by, i.created_at
        FROM private.org_email_invitations i
        WHERE i.claimed_by = p_user) w
  WHERE NOT EXISTS (SELECT 1 FROM public.organization_members a
                    WHERE a.organization_id = w.organization_id AND a.user_id = p_user
                      AND a.status = 'active')
  ORDER BY w.organization_id, w.invited_at DESC, w.role;
$$;
REVOKE ALL ON FUNCTION private.org_invitations_for(uuid) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Inviting.
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.invite_member_by_email(
  p_idempotency_key text, p_organization_id uuid, p_email text, p_role public.business_role)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid   uuid := private.require_user();
  v_email text := private.normalise_email(p_email);
  v_bidx  bytea;
  v_claim jsonb;
  v_id    uuid;
BEGIN
  IF private.org_role(p_organization_id, v_uid) IS DISTINCT FROM 'owner' THEN
    RAISE EXCEPTION 'ERR_ORG_ROLE_REQUIRED' USING ERRCODE = 'P0001';
  END IF;
  IF v_email IS NULL OR p_role IS NULL OR p_role = 'owner'
     OR EXISTS (SELECT 1 FROM auth.users u
                WHERE u.id = v_uid AND private.normalise_email(u.email) = v_email) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_bidx := private.blind_index('org_invite_email', v_email);

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'invite_member_by_email',
    jsonb_build_object('organization_id', p_organization_id, 'email', encode(v_bidx, 'hex'),
                       'role', p_role));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'invitation_id')::uuid;
  END IF;

  -- The address of somebody already in the business is treated like any other: their role is not
  -- touched, or the change would show whose address it is.
  INSERT INTO private.org_email_invitations (organization_id, email_bidx, email_masked, role,
                                             invited_by)
  VALUES (p_organization_id, v_bidx, private.mask_email(v_email), p_role, v_uid)
  ON CONFLICT (organization_id, email_bidx) DO UPDATE
  SET role = excluded.role, invited_by = excluded.invited_by, claimed_by = NULL;
  v_id := private.org_invitation_id(p_organization_id, 'email:' || encode(v_bidx, 'hex'));

  PERFORM private.emit_event('organization', p_organization_id::text,
    'organization.member_invited',
    jsonb_build_object('invitation_id', v_id, 'role', p_role, 'invited_by', v_uid));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('invitation_id', v_id));
  RETURN v_id;
END $$;
REVOKE ALL ON FUNCTION public.invite_member_by_email(text, uuid, text, public.business_role)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.invite_member_by_email(text, uuid, text, public.business_role)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.invite_member_by_phone(
  p_idempotency_key text, p_organization_id uuid, p_phone_e164 text,
  p_role public.business_role)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  PERFORM private.require_user();
  -- App build 38 still sends these four. Naming them keeps the database lint from failing on
  -- unused parameters; none of them changes the answer.
  PERFORM p_idempotency_key, p_organization_id, p_phone_e164, p_role;
  RAISE EXCEPTION 'ERR_FEATURE_UNAVAILABLE' USING ERRCODE = 'P0001';
END $$;

-- ---------------------------------------------------------------------------
-- What the business sees. Restated from 20261013120400 with the invitations by email added.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.my_organization_members()
RETURNS TABLE (
  user_id uuid, display_name text, role public.business_role,
  status public.org_member_status, verification_status public.verification_status,
  jobs_completed integer, earnings_minor bigint, currency char(3))
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_org      uuid;
  v_role     public.business_role;
  v_currency char(3);
BEGIN
  SELECT m.organization_id, m.role INTO v_org, v_role
  FROM public.organization_members m
  WHERE m.user_id = v_uid AND m.status = 'active'
  ORDER BY m.joined_at LIMIT 1;
  IF v_org IS NULL THEN
    RAISE EXCEPTION 'ERR_ORG_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT c.currency_code INTO v_currency FROM public.organizations o
  JOIN public.countries c ON c.code = o.country_code WHERE o.id = v_org;

  RETURN QUERY
  WITH listed AS (
    SELECT m.user_id AS id, coalesce(p.display_name, '') AS name, m.role, m.status,
           coalesce(p.provider_verification, 'unverified') AS verification,
           (SELECT count(*)::integer FROM public.jobs j
            WHERE j.confirmed_at IS NOT NULL
              AND (j.worker_id = m.user_id
                   OR (j.provider_id = m.user_id AND j.worker_id IS NULL))) AS jobs,
           (SELECT coalesce(sum(j.net_minor), 0)::bigint FROM public.jobs j
            WHERE j.confirmed_at IS NOT NULL
              AND (j.worker_id = m.user_id
                   OR (j.provider_id = m.user_id AND j.worker_id IS NULL))) AS earned,
           m.created_at
    FROM public.organization_members m
    LEFT JOIN public.profiles p ON p.user_id = m.user_id
    WHERE m.organization_id = v_org AND m.status = 'active'
    UNION ALL
    -- Invitations, every kind in one shape: nothing here differs between an address or a number
    -- that has an account and one that does not.
    SELECT private.org_invitation_id(v_org, 'email:' || encode(e.email_bidx, 'hex')),
           e.email_masked, e.role, 'invited', 'pending', 0, 0::bigint, e.created_at
    FROM private.org_email_invitations e
    WHERE e.organization_id = v_org
    UNION ALL
    SELECT private.org_invitation_id(v_org, 'user:' || m.user_id::text),
           coalesce(private.mask_phone('+' || u.phone), ''), m.role, 'invited',
           'pending', 0, 0::bigint, m.created_at
    FROM public.organization_members m
    JOIN auth.users u ON u.id = m.user_id
    WHERE m.organization_id = v_org AND m.status = 'invited'
    UNION ALL
    SELECT private.org_invitation_id(v_org, 'phone:' || encode(i.phone_bidx, 'hex')),
           i.phone_masked, i.role, 'invited', 'pending', 0, 0::bigint, i.created_at
    FROM private.org_phone_invitations i
    WHERE i.organization_id = v_org
  )
  SELECT l.id, l.name, l.role, l.status::public.org_member_status,
         l.verification::public.verification_status, l.jobs,
         CASE WHEN v_role = 'owner' THEN l.earned END, v_currency
  FROM listed l
  ORDER BY l.role, l.created_at;
END $$;

CREATE OR REPLACE FUNCTION public.my_organization()
RETURNS TABLE (
  id uuid, name text, owner_id uuid, country_code char(2),
  verification_status public.verification_status, payout_account_set boolean,
  member_count integer, active_vehicle_count integer, my_role public.business_role)
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT o.id, o.legal_name,
         (SELECT m2.user_id FROM public.organization_members m2
          WHERE m2.organization_id = o.id AND m2.role = 'owner' AND m2.status = 'active'
          LIMIT 1),
         o.country_code, o.verification_status,
         EXISTS (SELECT 1 FROM public.payout_accounts pa
                 WHERE pa.user_id = o.created_by AND pa.verified_at IS NOT NULL),
         (SELECT count(*)::integer FROM public.organization_members m3
          WHERE m3.organization_id = o.id AND m3.status <> 'removed')
           + (SELECT count(*)::integer FROM private.org_email_invitations e
              WHERE e.organization_id = o.id)
           + (SELECT count(*)::integer FROM private.org_phone_invitations i
              WHERE i.organization_id = o.id),
         (SELECT count(*)::integer FROM public.vehicles v WHERE v.organization_id = o.id),
         m.role
  FROM public.organization_members m
  JOIN public.organizations o ON o.id = m.organization_id
  WHERE m.user_id = auth.uid() AND m.status = 'active'
  ORDER BY m.joined_at
  LIMIT 1;
$$;

-- An invitation is withdrawn by the id the list showed, whichever kind it is.
CREATE OR REPLACE FUNCTION public.remove_member(p_organization_id uuid, p_user_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  IF private.org_role(p_organization_id, v_uid) IS DISTINCT FROM 'owner' THEN
    RAISE EXCEPTION 'ERR_ORG_ROLE_REQUIRED' USING ERRCODE = 'P0001';
  END IF;
  IF p_user_id = v_uid THEN
    -- An owner removing themselves would leave a business nobody can administer.
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  DELETE FROM private.org_email_invitations e
  WHERE e.organization_id = p_organization_id
    AND private.org_invitation_id(p_organization_id, 'email:' || encode(e.email_bidx, 'hex'))
        = p_user_id;
  IF FOUND THEN
    RETURN true;
  END IF;

  DELETE FROM private.org_phone_invitations i
  WHERE i.organization_id = p_organization_id
    AND private.org_invitation_id(p_organization_id, 'phone:' || encode(i.phone_bidx, 'hex'))
        = p_user_id;
  IF FOUND THEN
    RETURN true;
  END IF;

  UPDATE public.organization_members m SET status = 'removed'
  WHERE m.organization_id = p_organization_id AND m.status = 'invited'
    AND private.org_invitation_id(p_organization_id, 'user:' || m.user_id::text) = p_user_id;
  IF FOUND THEN
    RETURN true;
  END IF;

  UPDATE public.organization_members m SET status = 'removed'
  WHERE m.organization_id = p_organization_id AND m.user_id = p_user_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_ORG_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  -- Access ends now, including to work in flight (BU-03).
  UPDATE public.provider_profiles pp SET organization_id = NULL, online = false
  WHERE pp.user_id = p_user_id AND pp.organization_id = p_organization_id;
  DELETE FROM public.provider_live_location l WHERE l.provider_id = p_user_id;

  PERFORM private.emit_event('organization', p_organization_id::text,
    'organization.member_removed', jsonb_build_object('user_id', p_user_id, 'by', v_uid));
  RETURN true;
END $$;

-- ---------------------------------------------------------------------------
-- What the invited person sees and does.
-- ---------------------------------------------------------------------------
-- Restated from 20261013120400. An invitation by phone still becomes a row of its own here, as
-- before; one by email is only marked as theirs.
CREATE OR REPLACE FUNCTION public.my_organization_invitations()
RETURNS TABLE (organization_id uuid, name text, role public.business_role,
               invited_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid   uuid := private.require_user();
  v_phone text;
  v_bidx  bytea;
BEGIN
  SELECT private.normalise_phone('+' || u.phone) INTO v_phone
  FROM auth.users u WHERE u.id = v_uid AND coalesce(u.phone, '') <> '';
  IF v_phone IS NOT NULL THEN
    v_bidx := private.blind_index('org_invite_phone', v_phone);
    INSERT INTO public.organization_members (organization_id, user_id, role, invited_by)
    SELECT i.organization_id, v_uid, i.role, i.invited_by
    FROM private.org_phone_invitations i WHERE i.phone_bidx = v_bidx
    ON CONFLICT ON CONSTRAINT organization_members_pkey DO NOTHING;
    DELETE FROM private.org_phone_invitations i WHERE i.phone_bidx = v_bidx;
  END IF;
  PERFORM private.claim_org_email_invitations(v_uid);

  RETURN QUERY
  SELECT o.id, o.legal_name, i.role, i.invited_at
  FROM private.org_invitations_for(v_uid) i
  JOIN public.organizations o ON o.id = i.organization_id
  ORDER BY i.invited_at DESC;
END $$;

-- Restated from 20261220140000. The membership is written here now, because an invitation by email
-- has no row in `organization_members` to turn active.
CREATE OR REPLACE FUNCTION public.accept_organization_invite(
  p_idempotency_key text, p_organization_id uuid)
RETURNS public.business_role
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_role    public.business_role;
  v_by      uuid;
  v_country char(2);
BEGIN
  -- The replay matters most here: the invitation is gone once it is accepted, so a client
  -- retrying after a lost response used to be told the organisation did not exist.
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'accept_organization_invite',
    jsonb_build_object('organization_id', p_organization_id));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'role')::public.business_role;
  END IF;

  PERFORM private.claim_org_email_invitations(v_uid);
  -- Held to the end: an invitation withdrawn at this moment is either gone already, and not found
  -- below, or still here, and its withdrawal waits and finds a member instead.
  PERFORM 1 FROM private.org_email_invitations i
  WHERE i.organization_id = p_organization_id AND i.claimed_by = v_uid FOR UPDATE;
  PERFORM 1 FROM public.organization_members m
  WHERE m.organization_id = p_organization_id AND m.user_id = v_uid FOR UPDATE;

  SELECT i.role, i.invited_by INTO v_role, v_by
  FROM private.org_invitations_for(v_uid) i WHERE i.organization_id = p_organization_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_ORG_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  -- Somebody in another country switches to the business's before joining, since a member
  -- cannot switch away after. The lock keeps change_my_country, which locks the same row, from
  -- moving them between this test and the membership it allows. A business that has not invited
  -- them stays ERR_ORG_NOT_FOUND above and its country is not given away.
  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = v_uid FOR SHARE;
  IF EXISTS (SELECT 1 FROM public.organizations o
             WHERE o.id = p_organization_id AND o.country_code IS DISTINCT FROM v_country) THEN
    RAISE EXCEPTION 'ERR_ORGANIZATION_COUNTRY_MISMATCH' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO public.organization_members (organization_id, user_id, role, status, invited_by,
                                           joined_at)
  VALUES (p_organization_id, v_uid, v_role, 'active', v_by, now())
  ON CONFLICT (organization_id, user_id) DO UPDATE
  SET role = excluded.role, status = excluded.status, invited_by = excluded.invited_by,
      joined_at = excluded.joined_at;
  DELETE FROM private.org_email_invitations i
  WHERE i.organization_id = p_organization_id AND i.claimed_by = v_uid;

  PERFORM private.ensure_provider_profile(v_uid);
  UPDATE public.provider_profiles pp SET organization_id = p_organization_id
  WHERE pp.user_id = v_uid;

  PERFORM private.emit_event('organization', p_organization_id::text,
    'organization.member_joined', jsonb_build_object('user_id', v_uid, 'role', v_role));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('role', v_role));
  RETURN v_role;
END $$;

-- ---------------------------------------------------------------------------
-- Closing an account. Restated from 20261221120000 with the invitations and the host's name in a
-- meet-up report added.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.erase_account(p_user uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  UPDATE public.profiles
  SET display_name = '', avatar_path = NULL, timezone = NULL, contact_phone_set_at = NULL
  WHERE user_id = p_user;

  DELETE FROM public.trusted_contacts WHERE user_id = p_user;
  -- OD-79: the contact number. `auth.users` is updated below, never deleted, so the row's
  -- ON DELETE CASCADE would not fire.
  DELETE FROM private.contact_phones WHERE user_id = p_user;
  DELETE FROM public.saved_places WHERE user_id = p_user;
  -- Invitations to a business this person sent hold a masked address or number of somebody else.
  -- One sent to this person stays, as it would for an address nobody has an account with, and only
  -- stops pointing at them; its owner is told nothing.
  DELETE FROM private.org_email_invitations WHERE invited_by = p_user;
  DELETE FROM private.org_phone_invitations WHERE invited_by = p_user;
  UPDATE private.org_email_invitations SET claimed_by = NULL WHERE claimed_by = p_user;
  -- Concierge history goes with the account; its turns were redacted, and nothing needs them.
  DELETE FROM public.ai_conversations WHERE user_id = p_user;
  -- Meet-ups the person hosted are their words and their chosen place; attendance is who they
  -- met. Both go, and anybody still going to an upcoming one is told it is off.
  PERFORM private.notify(a.user_id, 'system', 'notification.meetup.cancelled.title',
    'notification.meetup.cancelled.body', jsonb_build_object('meetup_id', m.id))
  FROM public.meetups m JOIN public.meetup_attendees a ON a.meetup_id = m.id
  WHERE m.host_id = p_user AND m.status = 'published' AND m.ends_at > now();
  DELETE FROM public.meetups WHERE host_id = p_user;
  DELETE FROM public.meetup_attendees WHERE user_id = p_user;
  -- What a report about one of them kept stays, without the host's name, as Meet's evidence does.
  UPDATE public.reports r
  SET evidence = (r.evidence - 'host_first_name') || '{"pseudonymised": true}'
  WHERE r.subject_user_id = p_user AND r.evidence ? 'host_first_name';
  -- Meet v5 (M1-PR2, M1-PR3, M1-PR8): the tester row, the Meet profile and everything hanging off
  -- it, an adult's birth date, counters, restrictions and strikes; reports pseudonymised.
  PERFORM private.meet_erase_account(p_user);
  DELETE FROM private.request_access_notes n
  USING public.requests r
  WHERE r.id = n.request_id AND r.customer_id = p_user;
  DELETE FROM public.favorites WHERE customer_id = p_user OR provider_id = p_user;
  -- Device rows are referenced by consents, which are the record of what was agreed; the
  -- addresses a push could still reach are what identify the handset, so those go.
  UPDATE public.user_devices SET push_token = NULL, voip_token = NULL WHERE user_id = p_user;
  UPDATE public.provider_profiles SET online = false WHERE user_id = p_user;

  DELETE FROM auth.sessions WHERE user_id = p_user;
  DELETE FROM auth.identities WHERE user_id = p_user;
  DELETE FROM auth.mfa_factors WHERE user_id = p_user;
  UPDATE auth.users
  SET phone = NULL, email = NULL, encrypted_password = NULL,
      raw_user_meta_data = '{}'::jsonb,
      banned_until = 'infinity', deleted_at = now()
  WHERE id = p_user;

  -- The user's folder in `avatars` (one folder per user, named by id).
  PERFORM private.emit_event('storage', p_user::text, 'storage.erase_prefix',
    jsonb_build_object('bucket', 'avatars', 'prefix', p_user::text || '/'));

  PERFORM private.audit_write('account.erased', 'auth.users', p_user::text, NULL, NULL,
    'deletion_grace_elapsed');
END $$;
