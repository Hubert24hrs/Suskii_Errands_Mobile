-- Every account gives a phone number Suskii's own staff can reach it on (OD-79, owner,
-- 2026-12-21).
--
-- Phone sign-in was removed (#258) and stays removed: people sign in with an e-mail address,
-- Google or Apple. An account made since then has no number at all, so the SOS desk's "Show
-- number" (`sos_contact_phone`, 20261220170000) found none to ring. The owner's answer: the apps
-- ask for a number at sign-up, straight after a first Google or Apple sign-in, and at the next
-- launch for an account that has none. It is typed, required of everybody, saved encrypted, and
-- confirmed by a texted code later, once an SMS company is contracted. It exists so the safety
-- desk and support can reach the person. Providers, customers and Meet members never see it.
--
-- 1. `private.contact_phones`: one sealed number per account (ADR-0007, the `contact_phone`
--    class), with its blind index and its masked form. No client role has any privilege on it.
--    The index is not unique: a family phone or a shared handset is one number on two accounts,
--    and refusing the second would leave somebody unable to finish signing up.
-- 2. `profiles.contact_phone_set_at`: NULL while there is no number on file. Readable with the
--    rest of the row; only `set_contact_phone` writes it.
-- 3. `set_contact_phone` and `my_contact_phone`, and `get_bootstrap` says `has_contact_phone`.
--    Saving is limited per person, `limits.contact_phone_per_day` in global remote_config (default
--    10), like the writes 20261218160300 limits: each save writes an audit row, and every audit
--    write waits on the same lock.
-- 4. Where the number is read: the SOS desk (`sos_contact_phone`), the owner's data export and
--    account erasure, staff search by an exact number (`admin_user_search`), and the onboarding
--    list, which shows it masked now (`admin_onboardings_list`).
-- 5. `private.backfill_contact_phones()`: every account that signed in by phone keeps that number
--    as its contact number, unconfirmed. GoTrue's `phone_confirmed_at` cannot tell a code that
--    reached the number from one that never did: `admin-onboard` sets it for the numbers staff
--    type, and the only SMS provider `auth-send-sms` registers is the console one, which sends
--    nothing. Run once, at the end.
--
-- Supabase Auth's phone settings stay off. Beyond the backfill, `auth.users.phone` is read only as
-- the fallback for an account that has never given a contact number.
--
-- Deliberately unchanged: `invite_member_by_phone` and `my_organization_invitations` keep matching
-- the number an account signed in with, and `my_organization_members` keeps showing an invited
-- member as the mask of that number, which is the number the business owner typed. Showing the
-- contact number there would put part of a number the owner never typed in front of a customer or
-- provider, and an invitation to an account would stop looking the same as one to a number with no
-- account, which is the oracle audit Z.20 closed (20261013120400).

-- ---------------------------------------------------------------------------
-- 1. The sealed number.
-- ---------------------------------------------------------------------------
SELECT private.create_field_data_key(c)
FROM unnest(ARRAY['contact_phone', 'bidx_contact_phone']) AS c;

CREATE TABLE private.contact_phones (
  user_id           uuid PRIMARY KEY REFERENCES auth.users (id) ON DELETE CASCADE,
  -- Sealed with the context 'contact_phone:' || user_id, so a blob opens only on its own row.
  phone_ciphertext  bytea NOT NULL,
  phone_blind_index bytea NOT NULL,
  phone_masked      text NOT NULL,
  -- Set when a texted code confirms the number; nothing sends one yet.
  verified_at       timestamptz,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX contact_phones_blind_index ON private.contact_phones (phone_blind_index);
REVOKE ALL ON private.contact_phones FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2. Whether there is one, on the profile.
-- ---------------------------------------------------------------------------
-- `authenticated` reads profiles through a table-wide grant and updates them through a column
-- list, so the new column is readable on the rows the policy shows and writable by no client.
ALTER TABLE public.profiles ADD COLUMN contact_phone_set_at timestamptz;

-- ---------------------------------------------------------------------------
-- 3. Giving it, and reading it back.
-- ---------------------------------------------------------------------------
-- E.164, or a national number with its one trunk 0 ("0803 123 4567"), completed with the calling
-- code of the country on the caller's profile. The same number again keeps its confirmation; a
-- different one starts unconfirmed.
CREATE FUNCTION public.set_contact_phone(p_phone text, p_idempotency_key text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_typed    text := regexp_replace(coalesce(p_phone, ''), '[[:space:]()-]', '', 'g');
  v_calling  text;
  v_phone    text;
  v_index    bytea;
  v_claim    jsonb;
  v_previous bytea;
  v_verified timestamptz;
  v_out      jsonb;
BEGIN
  IF v_typed ~ '^0[1-9][0-9]*$' THEN
    SELECT c.calling_code INTO v_calling
    FROM public.profiles p
    JOIN public.countries c ON c.code = p.country_code
    WHERE p.user_id = v_uid;
    v_typed := '+' || v_calling || substr(v_typed, 2);
  END IF;
  v_phone := private.normalise_phone(v_typed);
  IF v_phone IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  v_index := private.blind_index('contact_phone', v_phone);
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'set_contact_phone',
    jsonb_build_object('blind_index', encode(v_index, 'hex')));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  -- After the claim, so a replay is free. A refused save raises ERR_RATE_LIMITED, which takes its
  -- count and its claim back with it.
  PERFORM private.consume_rate_limit(v_uid, 'contact_phone',
    coalesce(private.remote_config_int('limits.contact_phone_per_day'), 10), interval '1 day');

  SELECT c.phone_blind_index INTO v_previous
  FROM private.contact_phones c
  WHERE c.user_id = v_uid
  FOR UPDATE;

  INSERT INTO private.contact_phones AS c
    (user_id, phone_ciphertext, phone_blind_index, phone_masked)
  VALUES (v_uid, private.seal('contact_phone', v_phone, 'contact_phone:' || v_uid), v_index,
          private.mask_phone(v_phone))
  ON CONFLICT (user_id) DO UPDATE
  SET phone_ciphertext  = excluded.phone_ciphertext,
      phone_blind_index = excluded.phone_blind_index,
      phone_masked      = excluded.phone_masked,
      verified_at       = CASE WHEN c.phone_blind_index = excluded.phone_blind_index
                               THEN c.verified_at END,
      updated_at        = now()
  RETURNING c.verified_at INTO v_verified;

  UPDATE public.profiles p
  SET contact_phone_set_at = now(), version = p.version + 1
  WHERE p.user_id = v_uid;

  -- Without the number, masked or not: more staff read the audit log than may ring the person.
  PERFORM private.audit_write('profile.contact_phone_set', 'private.contact_phones', v_uid::text,
    NULL,
    jsonb_build_object('replaced', v_previous IS NOT NULL,
                       'changed', v_previous IS DISTINCT FROM v_index,
                       'verified', v_verified IS NOT NULL),
    NULL);

  v_out := jsonb_build_object('masked', private.mask_phone(v_phone),
                              'verified', v_verified IS NOT NULL,
                              'set_at', now());
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_out);
  RETURN v_out;
END $$;

-- The caller's own, masked: the full number never goes back to a client. NULL while there is none.
CREATE FUNCTION public.my_contact_phone()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
  v_out jsonb;
BEGIN
  SELECT jsonb_build_object('masked', c.phone_masked,
                            'verified', c.verified_at IS NOT NULL,
                            'set_at', p.contact_phone_set_at)
  INTO v_out
  FROM private.contact_phones c
  LEFT JOIN public.profiles p ON p.user_id = c.user_id
  WHERE c.user_id = v_uid;
  RETURN v_out;
END $$;

REVOKE ALL ON FUNCTION public.set_contact_phone(text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.my_contact_phone() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.set_contact_phone(text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.my_contact_phone() TO authenticated;

-- ---------------------------------------------------------------------------
-- 4. get_bootstrap. Restated whole from 20261103120000, its newest definition; only
--    `has_contact_phone` is new.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_bootstrap(
  p_country_code char(2) DEFAULT NULL,
  p_platform public.device_platform DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := auth.uid();
  v_profile  public.profiles%ROWTYPE;
  v_country  public.countries%ROWTYPE;
  v_code     char(2);
  v_flags    jsonb;
  v_config   jsonb;
  v_min_ver  text;
BEGIN
  IF v_uid IS NOT NULL THEN
    SELECT * INTO v_profile FROM public.profiles p WHERE p.user_id = v_uid;
  END IF;

  v_code := coalesce(v_profile.country_code, upper(p_country_code));
  SELECT * INTO v_country FROM public.countries c
  WHERE c.code = v_code AND c.status IN ('beta', 'live');

  -- Country rows override global rows for the same key.
  SELECT coalesce(jsonb_object_agg(f.key, private.flag_on_for(f.key, f.rollout_pct, v_uid) AND f.enabled), '{}'::jsonb)
  INTO v_flags
  FROM (
    SELECT DISTINCT ON (ff.key) ff.key, ff.enabled, ff.rollout_pct
    FROM public.feature_flags ff
    WHERE ff.client_visible
      AND (ff.country_code IS NULL OR ff.country_code = v_country.code)
    ORDER BY ff.key, ff.country_code NULLS LAST
  ) f;

  SELECT coalesce(jsonb_object_agg(r.key, r.value), '{}'::jsonb)
  INTO v_config
  FROM (
    SELECT DISTINCT ON (rc.key) rc.key, rc.value
    FROM public.remote_config rc
    WHERE rc.client_visible
      AND (rc.country_code IS NULL OR rc.country_code = v_country.code)
    ORDER BY rc.key, rc.country_code NULLS LAST
  ) r;

  v_min_ver := coalesce(v_config -> 'min_supported_app_version' ->> p_platform::text, '0.0.0');

  RETURN jsonb_build_object(
    'server_time', to_jsonb(now()),
    'min_supported_app_version', v_min_ver,
    'countries', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'code', c.code, 'name', c.name, 'status', c.status,
               'currency', c.currency_code, 'calling_code', c.calling_code,
               'default_language', c.default_language,
               'supported_languages', to_jsonb(c.supported_languages)
             ) ORDER BY c.name), '[]'::jsonb)
      FROM public.countries c WHERE c.status IN ('beta', 'live')
    ),
    'country_pack', CASE WHEN v_country.code IS NULL THEN NULL ELSE jsonb_build_object(
      'code', v_country.code,
      'status', v_country.status,
      'currency', jsonb_build_object('code', v_country.currency_code,
                                     'exponent', private.currency_exponent(v_country.currency_code)),
      'calling_code', v_country.calling_code,
      'default_language', v_country.default_language,
      'supported_languages', to_jsonb(v_country.supported_languages),
      'commission_rate_bps', v_country.commission_rate_bps,
      'version', v_country.version,
      'client', v_country.config -> 'client'
    ) END,
    'feature_flags', v_flags,
    'remote_config', v_config - 'min_supported_app_version',
    'user', CASE WHEN v_profile.user_id IS NULL THEN NULL ELSE jsonb_build_object(
      'id', v_profile.user_id,
      'display_name', v_profile.display_name,
      'country_code', v_profile.country_code,
      'language', v_profile.language,
      'active_mode', v_profile.active_mode,
      'customer_verification', v_profile.customer_verification,
      'provider_verification', v_profile.provider_verification,
      'trust_level', v_profile.trust_level,
      -- Assurance level of this session. Whether the user has *enrolled* a factor
      -- (review 2.16, `mfa_enrolled`) reads auth.mfa_factors and is added with contracts v1.
      'session_aal', coalesce(auth.jwt() ->> 'aal', 'aal1'),
      'deletion_scheduled_for', (SELECT d.scheduled_for FROM public.account_deletion_requests d
                                 WHERE d.user_id = v_uid AND d.status = 'scheduled'),
      -- New below (20261103120000): whether the first-run role screen is still owed, what was
      -- chosen on it, and the provider side as one of the six statuses the app shows.
      'role_selected', v_profile.role_selected_at IS NOT NULL,
      'signup_role', v_profile.signup_role,
      'provider_status', private.provider_status(v_uid),
      -- New (20261221120000, OD-79): whether the account has given the number Suskii's
      -- safety desk and support reach it on. The apps ask for one while this is false.
      'has_contact_phone', v_profile.contact_phone_set_at IS NOT NULL
    ) END
  );
END $$;

-- ---------------------------------------------------------------------------
-- 5. sos_contact_phone. Restated whole from 20261220170000; only where the number comes from is
--    new. It still writes the audit row first, and is still NULL for an account with no number
--    of either kind.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.sos_contact_phone(p_incident_id uuid)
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

  -- The number the person gave for this (OD-79). An account that has never given one may
  -- still have the number it signed in with before phone sign-in was removed.
  SELECT private.open('contact_phone', c.phone_ciphertext, 'contact_phone:' || c.user_id)
  INTO v_phone
  FROM private.contact_phones c
  WHERE c.user_id = v_raiser;
  IF v_phone IS NULL THEN
    SELECT private.normalise_phone('+' || ltrim(u.phone, '+')) INTO v_phone
    FROM auth.users u
    WHERE u.id = v_raiser AND coalesce(u.phone, '') <> '';
  END IF;
  RETURN v_phone;
END $$;

-- ---------------------------------------------------------------------------
-- 6. The owner's data export and account erasure. Restated whole from 20261126120700; the export
--    gains the contact number in `account`, and erasure deletes it.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.collect_personal_data(p_user uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'generated_at', now(),
    'account', (SELECT jsonb_build_object('id', u.id, 'phone', u.phone, 'email', u.email,
                                          'created_at', u.created_at,
                                          -- OD-79: the number given for Suskii's safety
                                          -- and support staff, opened for its owner.
                                          'contact_phone', private.open('contact_phone',
                                             cph.phone_ciphertext,
                                             'contact_phone:' || cph.user_id),
                                          'contact_phone_verified_at', cph.verified_at,
                                          'contact_phone_set_at', pr.contact_phone_set_at)
                FROM auth.users u
                LEFT JOIN private.contact_phones cph ON cph.user_id = u.id
                LEFT JOIN public.profiles pr ON pr.user_id = u.id
                WHERE u.id = p_user),
    'profile', (SELECT to_jsonb(p) - 'version' FROM public.profiles p WHERE p.user_id = p_user),
    'consents', (SELECT coalesce(jsonb_agg(jsonb_build_object('kind', c.kind, 'granted', c.granted,
                                                              'recorded_at', c.recorded_at)
                                           ORDER BY c.id), '[]'::jsonb)
                 FROM public.consents c WHERE c.user_id = p_user),
    'devices', (SELECT coalesce(jsonb_agg(jsonb_build_object('platform', d.platform,
                                                             'app_version', d.app_version,
                                                             'created_at', d.created_at,
                                                             'last_seen_at', d.last_seen_at)
                                          ORDER BY d.created_at), '[]'::jsonb)
                FROM public.user_devices d WHERE d.user_id = p_user),
    'saved_places', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                       'label', sp.label,
                                       'lat', extensions.ST_Y(sp.point::extensions.geometry),
                                       'lng', extensions.ST_X(sp.point::extensions.geometry),
                                       'landmark_note', sp.landmark_note,
                                       'access_note', private.open('access_note',
                                          sp.access_note_ciphertext, 'saved_place:' || sp.id),
                                       'created_at', sp.created_at)
                                     ORDER BY sp.created_at), '[]'::jsonb)
                     FROM public.saved_places sp WHERE sp.user_id = p_user),
    'trusted_contacts', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                           'name', tc.name,
                                           -- Rows written before this migration carried bytes
                                           -- nothing can open; they export masked or empty.
                                           'phone', CASE WHEN tc.phone_masked IS NOT NULL THEN
                                             private.open('trusted_contact_phone',
                                               tc.phone_ciphertext, 'trusted_contact:' || tc.id)
                                           END,
                                           'relationship_key', tc.relationship_key,
                                           'created_at', tc.created_at)
                                         ORDER BY tc.created_at), '[]'::jsonb)
                         FROM public.trusted_contacts tc WHERE tc.user_id = p_user),
    'requests', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'status', r.status,
                                                              'created_at', r.created_at)
                                           ORDER BY r.created_at), '[]'::jsonb)
                 FROM public.requests r WHERE r.customer_id = p_user),
    'jobs_as_provider', (SELECT coalesce(jsonb_agg(jsonb_build_object('request_id', j.request_id,
                                                                      'assigned_at', j.assigned_at)
                                                   ORDER BY j.assigned_at), '[]'::jsonb)
                         FROM public.jobs j WHERE j.provider_id = p_user OR j.worker_id = p_user),
    'payments', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', pm.id, 'status', pm.status,
                                                              'amount_minor', pm.amount_minor,
                                                              'currency', pm.currency,
                                                              'created_at', pm.created_at)
                                           ORDER BY pm.created_at), '[]'::jsonb)
                 FROM public.payments pm WHERE pm.payer_id = p_user),
    'ratings_given', (SELECT coalesce(jsonb_agg(jsonb_build_object('request_id', rt.request_id,
                                                                   'stars', rt.stars,
                                                                   'comment', rt.comment)), '[]'::jsonb)
                      FROM public.ratings rt WHERE rt.rater_id = p_user),
    'support_tickets', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'category', t.category,
                                                                     'status', t.status,
                                                                     'created_at', t.created_at)
                                                  ORDER BY t.created_at), '[]'::jsonb)
                        FROM public.support_tickets t WHERE t.user_id = p_user),
    'meetups_hosted', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'title', m.title,
                                                                    'description', m.description,
                                                                    'venue_name', m.venue_name,
                                                                    'starts_at', m.starts_at,
                                                                    'status', m.status)
                                                 ORDER BY m.starts_at), '[]'::jsonb)
                       FROM public.meetups m WHERE m.host_id = p_user),
    'meetups_joined', (SELECT coalesce(jsonb_agg(jsonb_build_object('meetup_id', a.meetup_id,
                                                                    'joined_at', a.joined_at)
                                                 ORDER BY a.joined_at), '[]'::jsonb)
                       FROM public.meetup_attendees a WHERE a.user_id = p_user),
    -- Meet v5 M1-PR2: whether the account is a Meet tester, and since when. The note is the
    -- staff's working note and stays out.
    'meet_tester', (SELECT jsonb_build_object('tester', true, 'added_at', mt.added_at)
                    FROM private.meet_testers mt WHERE mt.user_id = p_user),
    -- Meet v5 M1-PR8: the person's own Meet data (above).
    'meet', private.meet_collect_personal_data(p_user)
  );
$$;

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

-- ---------------------------------------------------------------------------
-- 7. Staff search. Restated whole from 20261218150400; a whole number now finds its account.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_user_search(p_query text, p_limit integer DEFAULT 20)
RETURNS TABLE (user_id uuid, display_name text, country_code char(2),
               customer_verification public.verification_status,
               provider_verification public.verification_status,
               created_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_term  text := btrim(coalesce(p_query, ''));
  v_typed text := regexp_replace(v_term, '[[:space:]()-]', '', 'g');
  v_index bytea;
BEGIN
  -- Read-only, so nothing here needs the caller's id; it still needs there to be a caller.
  PERFORM private.require_user();
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'support_agent', 'verification_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF length(v_term) < 4 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'give at least four characters; a shorter search is a browse';
  END IF;

  -- OD-79: a whole number, typed with its + or as 10 to 15 digits, finds the account whose
  -- contact number it is, through the blind index. Only a whole number: a sealed number
  -- has no last digits to match.
  IF starts_with(v_typed, '+') OR v_typed ~ '^[0-9]{10,15}$' THEN
    v_index := private.blind_index('contact_phone',
                 private.normalise_phone('+' || ltrim(v_typed, '+')));
  END IF;

  PERFORM private.audit_write('admin.user_search', 'public.profiles', NULL, NULL,
    jsonb_build_object('term_length', length(v_term)), NULL);

  RETURN QUERY
  SELECT p.user_id, p.display_name, p.country_code,
         p.customer_verification, p.provider_verification, p.created_at
  FROM public.profiles p
  JOIN auth.users u ON u.id = p.user_id
  WHERE private.admin_may_read_country(p.country_code, ARRAY['support_agent',
          'verification_officer']::public.admin_role[])
    AND (p.user_id = private.try_uuid(v_term)
     -- The last digits only: a staff member who already has the number confirms an account with
     -- it; nobody discovers a number they did not have.
     OR (v_term ~ '^[0-9]{4,}$' AND u.phone LIKE '%' || v_term)
     OR EXISTS (SELECT 1 FROM private.contact_phones c
                WHERE c.user_id = p.user_id AND c.phone_blind_index = v_index)
     OR (v_term !~ '^[0-9]+$' AND starts_with(lower(p.display_name), lower(v_term))))
  ORDER BY p.created_at DESC
  LIMIT least(greatest(coalesce(p_limit, 20), 1), 50);
END $$;

-- ---------------------------------------------------------------------------
-- 8. The onboarding list. Restated whole from 20261210170100; the phone column is masked.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_onboardings_list(p_limit integer DEFAULT 50)
RETURNS TABLE (id uuid, user_id uuid, display_name text, email text, phone text,
               account_kind text, purpose text, organization_id uuid, legal_name text,
               country_code char(2), onboarded_by_name text, created_at timestamptz)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'country_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  -- The phone is masked (OD-79): the contact number's mask, or for an account that has never
  -- given one, the mask of the number it signed in with. A list opens nobody's number.
  RETURN QUERY
  SELECT a.id, a.user_id, p.display_name, u.email::text,
         coalesce(cph.phone_masked,
                  private.mask_phone(private.normalise_phone('+' || ltrim(u.phone, '+')))),
         a.account_kind, a.purpose, a.organization_id, o.legal_name, a.country_code,
         ap.display_name, a.created_at
  FROM public.admin_onboardings a
  JOIN auth.users u ON u.id = a.user_id
  LEFT JOIN private.contact_phones cph ON cph.user_id = a.user_id
  LEFT JOIN public.profiles p ON p.user_id = a.user_id
  LEFT JOIN public.profiles ap ON ap.user_id = a.onboarded_by
  LEFT JOIN public.organizations o ON o.id = a.organization_id
  WHERE private.admin_may_read_country(a.country_code,
          ARRAY['country_admin']::public.admin_role[])
  ORDER BY a.created_at DESC
  LIMIT least(greatest(coalesce(p_limit, 50), 1), 200);
END $$;

-- ---------------------------------------------------------------------------
-- 9. The numbers accounts already have, unconfirmed (point 5 at the top says why). A function
--    rather than a bare statement so that the same step can be run again by hand, for instance
--    after a restore brings back accounts from before this migration; a number already on file is
--    left alone. Owner only.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.backfill_contact_phones()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_sealed integer;
BEGIN
  INSERT INTO private.contact_phones
    (user_id, phone_ciphertext, phone_blind_index, phone_masked)
  SELECT u.id, private.seal('contact_phone', n.phone, 'contact_phone:' || u.id),
         private.blind_index('contact_phone', n.phone), private.mask_phone(n.phone)
  FROM auth.users u
  CROSS JOIN LATERAL (SELECT private.normalise_phone('+' || ltrim(u.phone, '+')) AS phone) n
  WHERE coalesce(u.phone, '') <> '' AND u.deleted_at IS NULL AND n.phone IS NOT NULL
  ON CONFLICT (user_id) DO NOTHING;
  GET DIAGNOSTICS v_sealed = ROW_COUNT;

  UPDATE public.profiles p
  SET contact_phone_set_at = now()
  WHERE p.contact_phone_set_at IS NULL
    AND EXISTS (SELECT 1 FROM private.contact_phones c WHERE c.user_id = p.user_id);

  RETURN v_sealed;
END $$;
REVOKE ALL ON FUNCTION private.backfill_contact_phones()
  FROM PUBLIC, anon, authenticated, service_role;

SELECT private.backfill_contact_phones();
