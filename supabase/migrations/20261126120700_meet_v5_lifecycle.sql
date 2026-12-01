-- Meet v5 M1, part 8 (`docs/plan/meet-v5-design.md` §3 conventions, §3.2, §3.3 `meet.retention`,
-- §8.7; §9 M1-PR8): what a person can take away, what an erasure leaves, and how long the rest is
-- kept. No table and no client function is added; nothing an app calls changes.
--
--   Export     `private.collect_personal_data` gains `meet`, built by the new
--              `private.meet_collect_personal_data`: the person's own Meet data from every table
--              M1-PR2 to M1-PR7 built. **Own only**: their messages and game answers, never the
--              other member's; the likes, winks and reports they made, never ones made about them
--              (an admirer is hidden in M1, D14, and a report is never announced to its subject,
--              D25). **"Show me" is not exported, the owner's included** (§8.7, D5): what somebody
--              is looking for is the one Meet field that reads as orientation, it is shown to its
--              owner in the app (`meet_get_my_profile().prefs`), and a file on a phone is easier
--              to find than a screen behind a sign-in. Also left out, because each would tell the
--              person something Meet deliberately does not: a discovery hold and its reason, a
--              held message's or answer's `hold`, a report's outcome, the filter's rule keys, the
--              silent `platform_mention` signal, and the daily sets (their admirer slots are people
--              who liked the person). Staff working notes stay out, as M1-PR2's tester note did.
--   Erasure    `private.erase_account` calls the new `private.meet_erase_account` in place of the
--              three Meet lines M1-PR2 and M1-PR3 gave it: the tester row, the profile through
--              `meet_erase_profile` (which closes each open conversation as `erased` for both
--              members and lets `meet-daily` purge it after `closed_conversation_days`), an adult's
--              eligibility row, and now every counter, restriction and strike. **What stays**: an
--              under-18 refusal (no date; it is what bars the phones), suspensions and their device
--              bars (otherwise an erased account's phone is the way back), and Meet blocks (they
--              protect the other person).
--   Evidence   a report is never deleted by an erasure (§1.7, D25: erasure cannot remove what a
--              moderator must review). It is **pseudonymised**: an erased reporter's ids go (an
--              open report with no subject keeps the uid, the only thing that puts it in a
--              moderator's country scope) and, once the report is closed, their words; an erased
--              subject's first name leaves every evidence snapshot, and once a report about them is
--              closed their uid leaves it too. While a report is open its subject uid stays: it is
--              what lets a moderator still bar the phones of somebody who deleted their account
--              before review, which matters most for a child-safety report. Evidence is then kept
--              until `retain_until` (closure + `evidence_after_close_days`, 90), set by
--              `admin_meet_resolve_report` since M1-PR4, and purged by `meet-daily`. A report
--              still open at the erasure is pseudonymised by `meet-daily` once it closes, so "once
--              closed" holds whenever the closing happens.
--   Retention  `private.meet_daily_maintenance` restated whole from 20261126120600 with four
--              purges and the closed-report step above: report evidence past `retain_until` (the row, the report's `details`, and
--              the copied files through `storage-worker`'s new `storage.erase_evidence`); the text a
--              decided Meet case carries in its labels (`snapshot`, M1-PR6 and M1-PR7) after the
--              same 90 days; under-18 refusal devices and ended device bars past their
--              `expires_at` (both already ignored by `meet_device_refused`); and restrictions that
--              ended more than `safety_event_months` ago, the same window as the strikes behind
--              them `[A]`.
--
-- Restated whole from their latest definitions, each said again where it is restated:
-- `private.collect_personal_data` (20261126120100), `private.erase_account` (20261126120200) and
-- `private.meet_daily_maintenance` (20261126120600).
--
-- **1.4.0 calls nothing here**, and no table, grant or client function changes.

-- ---------------------------------------------------------------------------
-- Export (§3 conventions: every personal table is in both). One object, keyed by table, each a
-- list of the person's own rows in a stable order, so two exports diff cleanly. Messages and game
-- answers are found through `meet_conversation_members.user_id`, not the current profile, so a
-- conversation from a profile the person deleted and re-created is still theirs to take.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_collect_personal_data(p_user uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  WITH me AS (
    SELECT mp.* FROM public.meet_profiles mp WHERE mp.user_id = p_user
  ), mine AS (
    SELECT cm.conversation_id, cm.profile_id, cm.muted, cm.messages_sent
    FROM public.meet_conversation_members cm WHERE cm.user_id = p_user
  )
  SELECT jsonb_build_object(
    'eligibility', (SELECT jsonb_build_object('status', e.status, 'birth_date', e.birth_date,
                                              'method', e.method,
                                              'guidelines_version', e.guidelines_version,
                                              'guidelines_accepted_at', e.guidelines_accepted_at,
                                              'attested_at', e.attested_at)
                    FROM public.meet_eligibility e WHERE e.user_id = p_user),
    'profile', (SELECT jsonb_build_object(
                         'id', m.id, 'country_code', m.country_code, 'first_name', m.first_name,
                         'bio', m.bio, 'intent', m.intent, 'gender', m.gender,
                         'show_gender', m.show_gender, 'interests', to_jsonb(m.interests),
                         'area_geohash', m.area_geohash, 'area_city_code', m.area_city_code,
                         'area_set_at', m.area_set_at, 'status', m.status,
                         'text_moderation', m.text_moderation, 'discoverable', m.discoverable,
                         'paused_at', m.paused_at,
                         'hide_from_errand_contacts', m.hide_from_errand_contacts,
                         'read_receipts', m.read_receipts, 'photo_verified_at', m.photo_verified_at,
                         'last_active_on', m.last_active_on, 'created_at', m.created_at,
                         'updated_at', m.updated_at)
                FROM me m),
    -- Everything the person set except "show me" (§8.7; see the header).
    'discovery_prefs', (SELECT jsonb_build_object('age_min', dp.age_min, 'age_max', dp.age_max,
                                                  'max_band_km', dp.max_band_km,
                                                  'intents', to_jsonb(dp.intents),
                                                  'updated_at', dp.updated_at)
                        FROM public.meet_discovery_prefs dp WHERE dp.user_id = p_user),
    'photos', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                 'id', ph.id, 'position', ph.position, 'status', ph.status,
                                 'media_path', ph.media_path, 'mime', ph.mime, 'width', ph.width,
                                 'height', ph.height, 'created_at', ph.created_at)
                               ORDER BY ph.created_at, ph.id), '[]'::jsonb)
               FROM public.meet_photos ph JOIN me m ON m.id = ph.profile_id),
    'prompts', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                  'prompt_key', pr.prompt_key, 'answer', pr.answer,
                                  'position', pr.position, 'moderation', pr.moderation,
                                  'created_at', pr.created_at)
                                ORDER BY pr.position), '[]'::jsonb)
                FROM public.meet_prompts pr JOIN me m ON m.id = pr.profile_id),
    'swipes_made', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                      'to_profile_id', s.to_profile_id, 'action', s.action,
                                      'like_kind', s.like_kind, 'source', s.source,
                                      'created_at', s.created_at)
                                    ORDER BY s.created_at, s.to_profile_id), '[]'::jsonb)
                    FROM public.meet_swipes s JOIN me m ON m.id = s.from_profile_id),
    'signals_sent', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                       'to_profile_id', g.to_profile_id, 'kind', g.kind,
                                       'created_at', g.created_at)
                                     ORDER BY g.id), '[]'::jsonb)
                     FROM public.meet_signals g JOIN me m ON m.id = g.from_profile_id),
    -- A match the other member closed is just `closed`: `closed_block` would tell the person they
    -- were blocked (§8.8, never shown to the blocked person), `closed_moderation` that the other
    -- member was suspended, `unmatched` that the other member walked away. Their own closing keeps
    -- its status; their own suspension sets no `closed_by_profile` and so reads `closed` too.
    'matches', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                  'id', x.id,
                                  'partner_profile_id', CASE WHEN x.profile_low = m.id
                                                             THEN x.profile_high
                                                             ELSE x.profile_low END,
                                  'origin', x.origin,
                                  'status', CASE WHEN x.status IN ('pending', 'active', 'expired')
                                                   THEN x.status
                                                 WHEN x.closed_by_profile = m.id THEN x.status
                                                 ELSE 'closed' END,
                                  'matched_at', x.matched_at, 'expires_at', x.expires_at,
                                  'engaged_at', x.engaged_at, 'closed_at', x.closed_at,
                                  'closed_by_me', coalesce(x.closed_by_profile = m.id, false))
                                ORDER BY x.matched_at, x.id), '[]'::jsonb)
                FROM public.meet_matches x JOIN me m ON m.id IN (x.profile_low, x.profile_high)),
    -- The conversation's state, never why it closed (the reason may be the other member's
    -- erasure, block or moderation), and only the person's own messages: the other member's
    -- words are theirs (§8.7's partner-copy rule).
    'conversations', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                        'id', c.id, 'my_profile_id', mn.profile_id,
                                        'peer_profile_id', CASE WHEN c.profile_low = mn.profile_id
                                                                THEN c.profile_high
                                                                ELSE c.profile_low END,
                                        'status', c.status, 'opened_at', c.opened_at,
                                        'closed_at', c.closed_at, 'muted', mn.muted,
                                        'messages_sent', mn.messages_sent,
                                        'my_messages', (
                                          SELECT coalesce(jsonb_agg(jsonb_build_object(
                                                   'id', msg.id, 'kind', msg.kind,
                                                   'body', msg.body,
                                                   'removed', msg.removed_at IS NOT NULL,
                                                   'sent_at', msg.created_at)
                                                 ORDER BY msg.id), '[]'::jsonb)
                                          FROM public.meet_messages msg
                                          WHERE msg.conversation_id = c.id
                                            AND msg.sender_profile_id = mn.profile_id))
                                      ORDER BY c.opened_at, c.id), '[]'::jsonb)
                      FROM mine mn JOIN public.meet_conversations c ON c.id = mn.conversation_id),
    'reactions', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                    'conversation_id', rx.conversation_id,
                                    'message_id', rx.message_id, 'emoji', rx.emoji,
                                    'created_at', rx.created_at)
                                  ORDER BY rx.created_at, rx.message_id), '[]'::jsonb)
                  FROM public.meet_message_reactions rx
                  JOIN mine mn ON mn.conversation_id = rx.conversation_id
                              AND mn.profile_id = rx.profile_id),
    'statuses', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                   'id', st.id, 'kind', st.kind, 'body', st.body,
                                   'background_key', st.background_key,
                                   'media_path', st.media_path, 'audience', st.audience,
                                   'state', st.state, 'created_at', st.created_at,
                                   'expires_at', st.expires_at, 'removed_at', st.removed_at,
                                   'view_count', (SELECT count(*) FROM public.meet_status_views v
                                                  WHERE v.status_id = st.id))
                                 ORDER BY st.created_at, st.id), '[]'::jsonb)
                 FROM public.meet_statuses st JOIN me m ON m.id = st.profile_id),
    'statuses_viewed', (SELECT coalesce(jsonb_agg(jsonb_build_object('status_id', v.status_id,
                                                                     'viewed_at', v.viewed_at)
                                                  ORDER BY v.viewed_at, v.status_id), '[]'::jsonb)
                        FROM public.meet_status_views v JOIN me m ON m.id = v.viewer_profile_id),
    'game_rounds_started', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                              'id', r.id, 'conversation_id', r.conversation_id,
                                              'game_key', r.game_key, 'prompt_key', r.prompt_key,
                                              'state', r.state, 'created_at', r.created_at)
                                            ORDER BY r.created_at, r.id), '[]'::jsonb)
                            FROM public.meet_game_rounds r
                            JOIN mine mn ON mn.conversation_id = r.conversation_id
                                        AND mn.profile_id = r.started_by_profile),
    'game_answers', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                       'round_id', a.round_id, 'answer', a.answer,
                                       'text', a.answer_text, 'answered_at', a.answered_at)
                                     ORDER BY a.answered_at, a.round_id), '[]'::jsonb)
                     FROM public.meet_game_answers a
                     JOIN public.meet_game_rounds r ON r.id = a.round_id
                     JOIN mine mn ON mn.conversation_id = r.conversation_id
                                 AND mn.profile_id = a.profile_id),
    'daily_question_answers', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                                 'day', q.day, 'prompt_key', q.prompt_key,
                                                 'answer', q.answer, 'answered_at', q.answered_at)
                                               ORDER BY q.day), '[]'::jsonb)
                               FROM public.meet_daily_question_answers q WHERE q.user_id = p_user),
    'daily_counters', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                         'day', dc.day, 'likes', dc.likes,
                                         'super_interests', dc.super_interests,
                                         'winks', dc.winks, 'pokes', dc.pokes,
                                         'new_conversations', dc.new_conversations,
                                         'reports', dc.reports, 'nearby_seen', dc.nearby_seen,
                                         'statuses_posted', dc.statuses_posted,
                                         'game_rounds', dc.game_rounds)
                                       ORDER BY dc.day), '[]'::jsonb)
                       FROM public.meet_daily_counters dc WHERE dc.user_id = p_user),
    'profile_views', (SELECT coalesce(jsonb_agg(jsonb_build_object('day', pv.day,
                                                                   'views', pv.views)
                                                ORDER BY pv.day), '[]'::jsonb)
                      FROM public.meet_profile_view_counts pv JOIN me m ON m.id = pv.profile_id),
    -- A Meet block names the other person by their Meet profile, never the auth uid behind it
    -- (D15), and only while they still have one.
    'blocks', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                 'profile_id', (SELECT bp.id FROM public.meet_profiles bp
                                                WHERE bp.user_id = b.blocked_id),
                                 'created_at', b.created_at)
                               ORDER BY b.created_at), '[]'::jsonb)
               FROM public.blocks b WHERE b.blocker_id = p_user AND b.source = 'meet'),
    -- What the person reported and why, in their own words; never what came of it (D25).
    'reports_filed', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                        'id', rp.id, 'subject_kind', rp.subject_kind,
                                        'subject_id', rp.subject_id,
                                        'reason_code', rp.reason_code, 'details', rp.details,
                                        'created_at', rp.created_at)
                                      ORDER BY rp.created_at, rp.id), '[]'::jsonb)
                      FROM public.meet_reports rp
                      WHERE rp.reporter_user_id = p_user AND rp.origin = 'member'),
    -- A restriction and a suspension as the app shows them (`meet_state_safety`): never the
    -- restriction's `source`, which says whether a report was actioned (D25), and never a
    -- suspension reason that names a child-safety or under-18 review (OD-49: naming it would tell
    -- the person what was noticed); those read `other`.
    'restrictions', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                       'scope', rs.scope,
                                       'starts_at', rs.starts_at, 'ends_at', rs.ends_at,
                                       'lifted_at', rs.lifted_at)
                                     ORDER BY rs.starts_at, rs.id), '[]'::jsonb)
                     FROM public.meet_restrictions rs WHERE rs.user_id = p_user),
    'suspensions', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                      'reason_code', CASE WHEN su.reason_code IN ('underage',
                                                                                  'child_safety')
                                                          THEN 'other'
                                                          ELSE su.reason_code END,
                                      'starts_at', su.starts_at,
                                      'ends_at', su.ends_at, 'lifted_at', su.lifted_at)
                                    ORDER BY su.starts_at, su.id), '[]'::jsonb)
                    FROM public.meet_suspensions su WHERE su.user_id = p_user),
    -- Refusals the person was answered with at the time, by kind and surface. Rule keys stay out
    -- (they would map the filter), and so does the silent platform-mention signal.
    'safety_events', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                        'kind', se.kind, 'surface', se.surface,
                                        'created_at', se.created_at)
                                      ORDER BY se.created_at, se.id), '[]'::jsonb)
                      FROM public.meet_safety_events se
                      WHERE se.user_id = p_user AND se.kind <> 'platform_mention')
  );
$$;

-- Restated whole from its latest definition, 20261126120100_meet_v5_contract (M1-PR2), with one
-- line added: `meet`. `meet_tester` stays where M1-PR2 put it.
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
                                          'created_at', u.created_at)
                FROM auth.users u WHERE u.id = p_user),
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

-- ---------------------------------------------------------------------------
-- Erasure. Everything Meet does when an account is erased, in one place, so the next PR to add a
-- table (M1-PR9's verifications, M2's wallet) restates this and not `erase_account`.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_erase_account(p_user uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF p_user IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  -- M1-PR2: the tester row and its staff note. `auth.users` is updated, never deleted, so the
  -- row's ON DELETE CASCADE would not fire.
  DELETE FROM private.meet_testers t WHERE t.user_id = p_user;

  -- Reports are pseudonymised, never deleted (see the header). The evidence first, while the
  -- subject's uid still finds it: their first name leaves every snapshot that carries one.
  UPDATE public.meet_report_evidence ev
  SET snapshot = (ev.snapshot - 'first_name') || jsonb_build_object('pseudonymised', true)
  FROM public.meet_reports r
  WHERE r.id = ev.report_id AND r.subject_user_id = p_user AND ev.snapshot ? 'first_name';
  UPDATE public.meet_reports r
  SET subject_user_id = NULL
  WHERE r.subject_user_id = p_user AND r.resolved_at IS NOT NULL;
  UPDATE public.meet_reports r
  SET reporter_profile_id = NULL,
      reporter_user_id = CASE WHEN r.subject_user_id IS NULL AND r.resolved_at IS NULL
                              THEN r.reporter_user_id END,
      details = CASE WHEN r.resolved_at IS NULL THEN r.details END
  WHERE r.reporter_user_id = p_user;

  -- M1-PR3 to M1-PR7: the profile, its photos, prompts, swipes, signals, matches, statuses and
  -- files, "show me", the daily sets and answers; each open conversation closed as `erased` for
  -- both members and purged by `meet-daily` after `closed_conversation_days`.
  PERFORM private.meet_erase_profile(p_user);
  -- An adult's eligibility row with its birth date. A refusal (no date) stays: it bars the phones
  -- the refused account registered after it (`meet_device_refused`).
  DELETE FROM public.meet_eligibility e WHERE e.user_id = p_user AND e.status = 'eligible';
  -- `meet_erase_profile` keeps today's counters so a re-created profile gets no fresh allowance;
  -- an erased account never comes back, so they all go.
  DELETE FROM public.meet_daily_counters c WHERE c.user_id = p_user;
  DELETE FROM public.meet_restrictions r WHERE r.user_id = p_user;
  DELETE FROM public.meet_safety_events se WHERE se.user_id = p_user;
END $$;

-- Restated whole from its latest definition, 20261126120200_meet_v5_identity (M1-PR3), with the
-- three Meet lines (the tester row, `meet_erase_profile`, the eligibility row) replaced by one call
-- to `private.meet_erase_account`, which does all three and the rest.
CREATE OR REPLACE FUNCTION private.erase_account(p_user uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  UPDATE public.profiles
  SET display_name = '', avatar_path = NULL, timezone = NULL
  WHERE user_id = p_user;

  DELETE FROM public.trusted_contacts WHERE user_id = p_user;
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
-- Evidence past its retention (§3.2.3 `retain_until`). One report at a time, at most 500 a run
-- (`meet-daily` runs daily; a backlog drains over days rather than in one long transaction). The
-- copied photos sit under the subject profile's `e/<report_id>/`, which no folder sweep touches
-- and `storage.erase_object` refuses, so `storage-worker` takes them by `storage.erase_evidence`,
-- which only this function emits. The report row stays, without the reporter's words: the risk
-- rules and the repeat check count reports, and a count carries nobody's text.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_purge_evidence()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_due    record;
  v_folder text;
  v_count  integer := 0;
BEGIN
  FOR v_due IN
    SELECT ev.report_id, ev.media_copies
    FROM public.meet_report_evidence ev
    WHERE ev.retain_until <= now()
    ORDER BY ev.retain_until
    LIMIT 500
    FOR UPDATE SKIP LOCKED
  LOOP
    FOR v_folder IN
      SELECT DISTINCT split_part(cp.path, '/', 1)
      FROM unnest(v_due.media_copies) cp (path)
      WHERE cp.path ~ ('^[0-9a-f-]{36}/e/' || v_due.report_id::text || '/')
    LOOP
      PERFORM private.emit_event('storage', v_folder, 'storage.erase_evidence',
        jsonb_build_object('bucket', 'meet-media', 'report_id', v_due.report_id));
    END LOOP;
    DELETE FROM public.meet_report_evidence ev WHERE ev.report_id = v_due.report_id;
    UPDATE public.meet_reports r SET details = NULL WHERE r.id = v_due.report_id;
    v_count := v_count + 1;
  END LOOP;
  RETURN v_count;
END $$;

-- ---------------------------------------------------------------------------
-- Retention. `meet_daily_maintenance` restated whole from 20261126120600 (its latest definition)
-- with five steps at the end:
--   evidence       report evidence past `retain_until` (`meet_purge_evidence`, above);
--   case text      the `snapshot` a decided Meet case carries in its labels (a held message's or
--                  game answer's text, M1-PR6 and M1-PR7), once `evidence_after_close_days` (90)
--                  have passed since the decision: the same clock as a report's evidence. An open
--                  case keeps it, whoever has since been erased;
--   devices        under-18 refusal devices and ended device bars past `expires_at`; both are
--                  already ignored by `meet_device_refused`, so this only stops keeping them;
--   restrictions   ended or lifted more than `safety_event_months` (3) ago, the window the strikes
--                  that caused them are kept for `[A]`;
--   reports        closed since an erasure that left them open: pseudonymised as the erasure would
--                  have done had they been closed then (header, Evidence).
-- Everything else is as it was.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_daily_maintenance()
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_sets         integer;
  v_views        integer;
  v_counters     integer;
  v_signals      integer;
  v_messages     integer;
  v_statuses     integer;
  v_rounds       integer;
  v_answers      integer;
  v_questions    integer;
  v_evidence     integer;
  v_case_text    integer;
  v_devices      integer;
  v_bars         integer;
  v_restrictions integer;
  v_reports      integer;
  v_reporters    integer;
BEGIN
  DELETE FROM public.meet_daily_sets s
  WHERE s.set_date < current_date - private.meet_retention_days('daily_set_days', 7);
  GET DIAGNOSTICS v_sets = ROW_COUNT;
  DELETE FROM public.meet_profile_view_counts vc
  WHERE vc.day < current_date - private.meet_retention_days('view_counter_days', 30);
  GET DIAGNOSTICS v_views = ROW_COUNT;
  DELETE FROM public.meet_daily_counters c WHERE c.day < current_date - 2;
  GET DIAGNOSTICS v_counters = ROW_COUNT;
  DELETE FROM public.meet_signals g WHERE g.created_on < current_date - 30;
  GET DIAGNOSTICS v_signals = ROW_COUNT;
  DELETE FROM public.meet_game_rounds r
  USING public.meet_conversations c
  WHERE r.conversation_id = c.id
    AND ((c.status = 'closed' AND c.purge_after <= now()) OR r.created_at < c.opened_at);
  GET DIAGNOSTICS v_rounds = ROW_COUNT;
  DELETE FROM public.meet_messages m
  USING public.meet_conversations c
  WHERE m.conversation_id = c.id AND c.status = 'closed' AND c.purge_after <= now();
  GET DIAGNOSTICS v_messages = ROW_COUNT;
  UPDATE public.meet_conversations c
  SET purge_after = NULL, last_message_id = NULL, last_message_at = NULL
  WHERE c.status = 'closed' AND c.purge_after <= now();
  DELETE FROM public.meet_conversations c
  WHERE c.status = 'closed' AND c.purge_after IS NULL
    AND (NOT EXISTS (SELECT 1 FROM public.meet_profiles mp WHERE mp.id = c.profile_low)
         OR NOT EXISTS (SELECT 1 FROM public.meet_profiles mp WHERE mp.id = c.profile_high));
  DELETE FROM public.meet_statuses s
  WHERE s.state IN ('expired', 'removed')
    AND least(s.expires_at, coalesce(s.removed_at, s.expires_at)) < now() - interval '1 day'
    AND NOT EXISTS (SELECT 1 FROM public.moderation_cases mc
                    WHERE mc.subject_kind = 'meet_status' AND mc.subject_id = s.id::text
                      AND mc.status = 'open');
  GET DIAGNOSTICS v_statuses = ROW_COUNT;
  DELETE FROM public.meet_daily_question_answers a WHERE a.day < current_date - 7;
  GET DIAGNOSTICS v_answers = ROW_COUNT;
  DELETE FROM public.meet_daily_questions q WHERE q.day < current_date - 30;
  GET DIAGNOSTICS v_questions = ROW_COUNT;

  -- M1-PR8.
  v_evidence := private.meet_purge_evidence();
  UPDATE public.moderation_cases mc
  SET labels = (SELECT coalesce(jsonb_agg(x.l - 'snapshot' ORDER BY x.o), '[]'::jsonb)
                FROM jsonb_array_elements(mc.labels) WITH ORDINALITY x (l, o))
  WHERE mc.subject_kind IN ('meet_message', 'meet_game_answer', 'meet_status', 'meet_profile',
                            'meet_photo', 'meet_prompt')
    AND mc.status <> 'open'
    AND jsonb_typeof(mc.labels) = 'array'
    AND coalesce(mc.reviewed_at, mc.created_at) < now() - make_interval(
          days => private.meet_retention_days('evidence_after_close_days', 90))
    AND EXISTS (SELECT 1 FROM jsonb_array_elements(mc.labels) y (l) WHERE y.l ? 'snapshot');
  GET DIAGNOSTICS v_case_text = ROW_COUNT;
  DELETE FROM public.meet_age_refusal_devices d WHERE d.expires_at <= now();
  GET DIAGNOSTICS v_devices = ROW_COUNT;
  DELETE FROM public.meet_banned_devices b WHERE b.expires_at IS NOT NULL AND b.expires_at <= now();
  GET DIAGNOSTICS v_bars = ROW_COUNT;
  DELETE FROM public.meet_restrictions r
  WHERE least(r.ends_at, coalesce(r.lifted_at, r.ends_at)) < now() - make_interval(
          months => greatest(coalesce(
            (private.remote_config_json('meet.retention') ->> 'safety_event_months')::integer, 3), 1));
  GET DIAGNOSTICS v_restrictions = ROW_COUNT;
  -- Reports still open when somebody was erased, closed since: what `meet_erase_account` would
  -- have done had they been closed then. An erased subject's uid; an erased reporter's uid, profile
  -- id and words. A member report with no reporter uid is one whose reporter was erased (every
  -- member report is filed with one, and `auth.users` rows are never deleted).
  UPDATE public.meet_reports r
  SET subject_user_id = NULL
  WHERE r.resolved_at IS NOT NULL AND r.subject_user_id IS NOT NULL
    AND EXISTS (SELECT 1 FROM auth.users u
                WHERE u.id = r.subject_user_id AND u.deleted_at IS NOT NULL);
  GET DIAGNOSTICS v_reports = ROW_COUNT;
  UPDATE public.meet_reports r
  SET reporter_user_id = NULL, reporter_profile_id = NULL, details = NULL
  WHERE r.resolved_at IS NOT NULL AND r.origin = 'member'
    AND ((r.reporter_user_id IS NULL AND (r.details IS NOT NULL OR r.reporter_profile_id IS NOT NULL))
         OR EXISTS (SELECT 1 FROM auth.users u
                    WHERE u.id = r.reporter_user_id AND u.deleted_at IS NOT NULL));
  GET DIAGNOSTICS v_reporters = ROW_COUNT;

  RETURN jsonb_build_object('daily_sets', v_sets, 'view_counts', v_views,
                            'counters', v_counters, 'signals', v_signals, 'messages', v_messages,
                            'statuses', v_statuses, 'rounds', v_rounds,
                            'daily_answers', v_answers, 'daily_questions', v_questions,
                            'evidence', v_evidence, 'case_text', v_case_text,
                            'refusal_devices', v_devices, 'device_bars', v_bars,
                            'restrictions', v_restrictions,
                            'reports_pseudonymised', v_reports + v_reporters);
END $$;

-- ---------------------------------------------------------------------------
-- Grants. The restated functions keep theirs (CREATE OR REPLACE leaves them). The three new
-- helpers are revoked from every client role, as every private helper is.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION
  private.meet_collect_personal_data(uuid),
  private.meet_erase_account(uuid),
  private.meet_purge_evidence()
FROM PUBLIC, anon, authenticated;
