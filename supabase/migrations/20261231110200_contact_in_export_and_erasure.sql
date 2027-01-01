-- The person at the place goes where the errand goes: into its customer's copy of their data, and
-- away with the customer's account (20261231110100, ADR-0074).
--
-- The errand itself stays when an account is erased, because the payment and the ledger hang on
-- it. The name and the phone number of somebody else have no such reason to stay.

-- Replaced whole. Otherwise the 20261221120000 definition.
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
                                                              'created_at', r.created_at,
                                                              -- Who the customer said would meet
                                                              -- the provider, if anybody.
                                                              'onsite_contact',
                                             CASE WHEN bd.onsite_contact_name IS NOT NULL
                                                    OR bd.onsite_contact_phone IS NOT NULL
                                                  THEN jsonb_build_object(
                                                    'name', bd.onsite_contact_name,
                                                    'phone', bd.onsite_contact_phone) END)
                                           ORDER BY r.created_at), '[]'::jsonb)
                 FROM public.requests r
                 LEFT JOIN public.request_business_details bd ON bd.request_id = r.id
                 WHERE r.customer_id = p_user),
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

-- Replaced whole. Otherwise the 20261222130500 definition.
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
  -- The people named to meet a provider on site. A personal errand's row holds nothing else; a
  -- business errand's is the business's record as well and loses the two fields.
  DELETE FROM public.request_business_details d
  USING public.requests r
  WHERE r.id = d.request_id AND r.customer_id = p_user AND d.organization_id IS NULL;
  UPDATE public.request_business_details d
  SET onsite_contact_name = NULL, onsite_contact_phone = NULL
  FROM public.requests r
  WHERE r.id = d.request_id AND r.customer_id = p_user
    AND (d.onsite_contact_name IS NOT NULL OR d.onsite_contact_phone IS NOT NULL);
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
