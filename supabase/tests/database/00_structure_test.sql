-- Structural guarantees that must hold for every migration, present and future.
-- When a new client-callable function or client-writable column is added deliberately,
-- extend the allowlists below in the same change, with the RLS matrix cell it implements.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(19);

-- Internal schemas are unreachable for client roles.
SELECT is(
  (SELECT count(*)::int FROM unnest(ARRAY['ledger', 'kyc', 'audit', 'analytics']) s,
          unnest(ARRAY['anon', 'authenticated']) r
   WHERE has_schema_privilege(r, s, 'USAGE')),
  0, 'anon and authenticated have no USAGE on ledger, kyc, audit or analytics');

-- RLS enabled and forced on every table in public (S-13 finding 5).
SELECT is(
  (SELECT coalesce(array_agg(c.relname::text ORDER BY c.relname), '{}')
   FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p') AND NOT c.relrowsecurity),
  '{}'::text[], 'every public table has row level security enabled');

SELECT is(
  (SELECT coalesce(array_agg(c.relname::text ORDER BY c.relname), '{}')
   FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p') AND NOT c.relforcerowsecurity),
  '{}'::text[], 'every public table forces row level security');

-- SECURITY DEFINER functions pin an empty search_path (CLAUDE.md non-negotiable).
SELECT is(
  (SELECT coalesce(array_agg(n.nspname || '.' || p.proname ORDER BY 1), '{}')
   FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname IN ('public', 'private', 'ledger', 'kyc', 'audit', 'analytics')
     AND p.prosecdef
     AND NOT coalesce('search_path=""' = ANY (p.proconfig), false)),
  '{}'::text[], 'every SECURITY DEFINER function sets search_path to empty');

-- Nothing is callable by client roles unless it is on these allowlists.
SELECT is(
  (SELECT coalesce(array_agg(DISTINCT n.nspname || '.' || p.proname), '{}')
   FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname IN ('public', 'private', 'ledger', 'kyc', 'audit', 'analytics')
     AND has_function_privilege('anon', p.oid, 'EXECUTE')
     AND n.nspname || '.' || p.proname NOT IN
       ('public.get_bootstrap', 'public.get_shared_trip')),
  '{}'::text[], 'anon can execute only allowlisted functions');

SELECT is(
  (SELECT coalesce(array_agg(DISTINCT n.nspname || '.' || p.proname), '{}')
   FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname IN ('public', 'private', 'ledger', 'kyc', 'audit', 'analytics')
     AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
     AND n.nspname || '.' || p.proname NOT IN (
       'public.get_bootstrap', 'public.set_active_mode', 'public.register_device',
       -- First-run role selection and the catalogue as data (20261103120000, -120100).
       'public.select_initial_role', 'public.admin_save_service', 'public.admin_set_service_active',
       'public.admin_service_catalogue',
       -- The country follows the person when they travel (20261203140000).
       'public.change_my_country', 'public.country_at_point',
       -- The first country, counted with the one the phone is in (20261231110300, ADR-0074).
       'public.set_first_country',
       -- Ask Suskii usage and cost control (20261103120200).
       -- Settling a turn is the service role's alone (20261218120000).
       'public.my_ai_usage', 'public.admin_ai_usage_summary',
       'public.admin_ai_users', 'public.admin_set_ai_quota', 'public.admin_grant_ai_credits',
       'public.admin_set_ai_suspension', 'public.admin_set_ai_budget', 'public.admin_set_ai_tier',
       'public.admin_set_ai_enabled',
       'public.record_consent', 'public.request_integrity_nonce',
       'public.list_sessions', 'public.revoke_session', 'public.revoke_other_sessions',
       -- Account lifecycle (20260927120000): deletion with a grace period, and export.
       'public.request_account_deletion', 'public.cancel_account_deletion',
       'public.request_data_export',
       'public.create_request', 'public.publish_request', 'public.cancel_request',
       'public.create_offer', 'public.counter_offer', 'public.accept_offer',
       'public.decline_offer', 'public.withdraw_offer',
       'public.set_online', 'public.update_provider_services',
       'public.update_provider_service_areas', 'public.heartbeat',
       'public.provider_feed',
       -- What a provider's own offers are about, and where the provider of a running job was last
       -- seen, for the people on it (20261222150000).
       'public.my_offer_requests', 'public.job_live_position',
       'public.set_job_status', 'public.verify_pin', 'public.reveal_job_pin',
       'public.confirm_completion',
       'public.submit_proof', 'public.rate_job',
       'public.send_message', 'public.mark_read',
       'public.block_user', 'public.unblock_user', 'public.favorite_provider',
       'public.report_user',
       -- A report about a meet-up, and the staff side of every errand and meet-up report
       -- (20261222130100, M2).
       'public.report_meetup', 'public.user_report_queue', 'public.resolve_user_report',
       'public.moderation_case_detail',
       'public.register_organization', 'public.invite_member',
       'public.accept_organization_invite', 'public.remove_member',
       'public.set_member_options', 'public.register_vehicle',
       'public.dispatch_job', 'public.claim_job',
       'private.is_org_member', 'private.org_role',
       'public.mark_notifications_read',
       'public.add_trusted_contact', 'public.remove_trusted_contact',
       -- Saved places and access notes (20260929120100; matrix §2 `saved_places`: I:own,
       -- delete own, "access note via F only", and `reveal_access_note` for the provider).
       'public.add_saved_place', 'public.set_saved_place_access_note',
       'public.get_saved_place_access_note', 'public.remove_saved_place',
       -- The home place (20261202130000).
       'public.set_home_place', 'public.my_home_place',
       -- Ask Suskii's "where is my request" tool (20261202140000).
       'public.concierge_recent_requests',
       'public.set_request_access_note', 'public.reveal_access_note',
       'public.raise_sos', 'public.update_sos_incident',
       -- The SOS desk's call-back number (20261220170000), checking for staff inside.
       'public.sos_contact_phone',
       -- The number every account gives for that desk, and its own masked read-back
       -- (20261221120000, OD-79).
       'public.set_contact_phone', 'public.my_contact_phone',
       'public.create_trip_share', 'public.revoke_trip_share',
       'public.get_shared_trip',
       'public.start_verification_session', 'public.submit_kyc_step',
       'public.submit_identity_document', 'public.submit_police_clearance',
       -- The number and the photo of an ID in one call (20261230210100, ADR-0070).
       'public.submit_identity',
       -- An approval taken back, and what was decided (20261230210300), checking for staff inside.
       'public.reopen_kyc_step', 'public.kyc_decided_steps',
       'public.get_my_kyc_profile', 'public.kyc_review_queue',
       'public.decide_kyc_step', 'public.request_document_access',
       'public.verification_summary',
       'public.moderation_queue', 'public.decide_moderation_case',
       'public.fraud_queue', 'public.review_fraud_flag',
       'public.start_call', 'public.answer_call', 'public.end_call',
       'public.request_pstn_fallback',
       'public.open_ticket', 'public.reply_to_ticket', 'public.ticket_queue',
       'public.update_ticket', 'public.suspend_provider', 'public.reinstate_provider',
       'private.support_ticket_scope',
       'public.my_balances', 'public.start_payment', 'public.cancel_job',
       'public.preview_promo', 'public.add_tip',
       'public.submit_float_receipt', 'public.approve_float_receipt',
       -- OD-04 float top-up (20261012120000): the provider asks, the customer answers.
       'public.request_float_top_up', 'public.respond_float_top_up',
       -- Kimi's change requests (20261012130100, -130200): KYC completeness and the three reads.
       'public.get_kyc_step_payload', 'public.submit_kyc_for_review',
       'public.my_wallet_transactions', 'public.my_pending_balance',
       'public.provider_home_summary',
       -- The admin console (20261013120000, audit Z.8).
       'public.admin_overview', 'public.audit_search', 'public.admin_staff_list',
       'public.admin_staff_lookup', 'public.dispute_resolution_quote', 'public.admin_promo_codes',
       -- The business console and provider tools (20261013120100, audit Z.9/Z.15).
       'public.my_organization', 'public.my_organization_members',
       'public.my_organization_invitations', 'public.invite_member_by_phone', 'public.assign_vehicle', 'public.org_assignable_jobs',
       'public.invite_member_by_email',
       'public.set_availability', 'public.set_earnings_goal', 'public.my_earnings_goal',
       'public.my_provider_insights', 'public.provider_demand_heatmap', 'public.nearby_providers',
       -- Social sign-up country and Suskii Meet (20261024120000, 20261024120100).
       'public.set_initial_country', 'public.create_meetup', 'public.list_meetups',
       'public.get_meetup', 'public.my_meetups', 'public.join_meetup', 'public.leave_meetup',
       'public.cancel_meetup', 'public.meetup_attendees',
       -- Ask Suskii, the concierge (20261026190000).
       'public.concierge_start', 'public.concierge_begin_turn',
       -- Meet v5 M1 (20261126120100; matrix §11): every client and admin RPC of design §4.2 and
       -- §4.3. The skeleton built the last four and M1-PR3 (20261126120200) the first sixteen;
       -- the rest are stubs until their own PR lands.
       'public.meet_billing_customer_ref', 'public.my_meet_subscription',
       'public.meet_get_state', 'public.meet_check_in', 'public.meet_accept_guidelines',
       'public.meet_save_profile', 'public.meet_set_area', 'public.meet_set_discovery_prefs',
       'public.meet_get_my_profile', 'public.meet_submit_photo', 'public.meet_remove_photo',
       'public.meet_reorder_photos', 'public.meet_save_prompt', 'public.meet_remove_prompt',
       'public.meet_set_discoverable', 'public.meet_pause', 'public.meet_set_privacy',
       'public.meet_delete_profile', 'public.meet_daily_set', 'public.meet_get_profile',
       'public.meet_nearby', 'public.meet_swipe', 'public.meet_send_signal',
       'public.meet_likes_summary', 'public.meet_matches', 'public.meet_unmatch',
       'public.meet_conversations', 'public.meet_messages', 'public.meet_send_message',
       'public.meet_mark_read', 'public.meet_react_to_message', 'public.meet_post_status',
       'public.meet_delete_status', 'public.meet_status_ring', 'public.meet_view_status',
       'public.meet_status_viewers', 'public.meet_game_catalogue', 'public.meet_start_game',
       'public.meet_answer_game', 'public.meet_get_round', 'public.meet_daily_question',
       'public.meet_answer_daily_question', 'public.meet_report', 'public.meet_block',
       'public.meet_unblock', 'public.meet_blocked_profiles', 'public.meet_verification_pose',
       'public.meet_submit_verification',
       -- Reporting from a chat that has ended (20261222150700).
       'public.meet_ended_chats',
       -- Tier perks (20261206160000, ADR-0037); each checks the caller's perk inside.
       'public.meet_member_prefs', 'public.meet_set_member_prefs', 'public.meet_rewind',
       'public.meet_likes_received', 'public.meet_boost', 'public.meet_boost_status',
       'public.meet_profile_visitors', 'public.meet_discover_tab', 'public.meet_area_map',
       'public.meet_send_reach_request', 'public.meet_reach_requests',
       'public.meet_respond_reach_request', 'public.my_meet_entitlements',
       -- Explore (20261206170000, ADR-0038).
       'public.meet_set_basics', 'public.meet_set_mood', 'public.meet_explore', 'public.meet_featured', 'public.meet_activity_counts',
       -- Tag along (20261230220100, ADR-0071); each asks the gate, or answers only about the caller's own.
       'public.meet_create_tag_along', 'public.meet_tag_alongs', 'public.meet_get_tag_along',
       'public.meet_my_tag_alongs', 'public.meet_ask_tag_along',
       'public.meet_withdraw_tag_along_request', 'public.meet_respond_tag_along_request',
       'public.meet_cancel_tag_along', 'public.meet_tag_along_count',
       'public.admin_meet_moderation_queue', 'public.admin_meet_decide_case',
       'public.admin_meet_decide_photo', 'public.admin_meet_report_queue',
       'public.admin_meet_report_detail', 'public.admin_meet_resolve_report',
       'public.admin_meet_take_report',
       'public.admin_meet_suspend', 'public.admin_meet_approve_ban',
       'public.admin_meet_lift_suspension', 'public.admin_meet_correct_birth_date',
       'public.admin_meet_user_summary', 'public.admin_meet_verification_queue',
       'public.admin_meet_decide_verification', 'public.admin_meet_verification_access',
       'public.admin_meet_readiness', 'public.admin_meet_set_readiness',
       'public.admin_meet_testers', 'public.admin_meet_set_tester',
       -- The meet-media read and Meet upload storage policies (20261126120200); each is a definer
       -- that answers only for auth.uid().
       'private.meet_media_visible_to', 'private.meet_upload_allowed',
       'public.open_dispute', 'public.submit_dispute_evidence', 'public.dispute_queue',
       'public.assign_dispute', 'public.resolve_dispute', 'public.withdraw_dispute',
       'private.dispute_scope',
       -- Stalled paid jobs (ADR-0056, 20261219120000): support's list, its check and its review,
       -- each checking for a staff session and the caller's countries inside.
       'public.staff_stalled_jobs', 'public.staff_check_stalled_job', 'public.staff_open_dispute',
       -- The number to call for one of those, or for a chargeback review (20261222150200).
       'public.staff_job_contact',
       -- Stuck payouts (ADR-0057, 20261219130000): finance's list and its check, each checking for
       -- a staff session and the caller's countries inside.
       'public.staff_stuck_payouts', 'public.staff_check_stuck_payout',
       -- Payouts held for staff (20261222120430): ends one, with the same checks and a fresh code.
       'public.staff_release_payout',
       -- Paying providers by hand (ADR-0066, 20261222120460 and 20261222120470): finance officers and
       -- super admins, their own countries, never one's own; a fresh code for the four that act.
       'public.staff_manual_payouts', 'public.staff_manual_payout_totals',
       'public.staff_take_manual_payout', 'public.staff_record_manual_payout',
       'public.staff_unchecked_payout_accounts', 'public.staff_open_payout_account',
       'public.staff_confirm_payout_account',
       'public.add_payout_account', 'public.available_balance',
       -- Flutterwave (ADR-0034, 20261205120000): payout accounts managed by their owner, and the
       -- finance console's exceptions and summary, each checking the caller inside.
       'public.archive_payout_account', 'public.set_default_payout_account',
       'public.resolve_payment_exception', 'public.admin_finance_summary',
       -- The customer service charge (ADR-0040, 20261208120100): the customer's own quote, and
       -- the payer check the refunds policy calls, which answers only for auth.uid(), and the
       -- provider's earnings on a job, which a customer is never given.
       'public.get_payment_quote', 'private.is_payment_payer', 'public.get_job_earnings',
       'public.request_withdrawal', 'public.approve_withdrawal',
       'public.my_referral_code', 'public.claim_referral_code',
       'public.my_referral_summary', 'public.my_referrals',
       'public.propose_config_change', 'public.review_config_change',
       'public.config_change_queue', 'public.country_pack_readiness',
       'public.analytics_report', 'public.job_trail', 'public.get_provider_card',
       'public.get_price_band', 'public.get_availability_summary', 'public.rank_offers',
       'public.get_job_summary', 'public.get_category_requirements',
       'public.kpi_jobs_by_state', 'public.kpi_gmv', 'public.kpi_funnel',
       'public.kpi_verification_queue', 'public.kpi_disputes', 'public.kpi_payout_failures',
       'public.kpi_referral_campaign', 'public.kpi_supply_demand',
       'private.admin_scope_allows', 'private.admin_may_read_country',
       'private.admin_may_read_request', 'private.admin_may_read_user',
       'private.admin_scope_allows_any', 'private.admin_may_read_countries',
       'private.fraud_subject_countries', 'private.moderation_subject_countries',
       'private.is_assigned_job_provider', 'private.is_matched_provider',
       'private.approval_subject_country', 'public.get_payment_checkout',
       'public.business_verification_queue', 'public.decide_business_verification',
       'public.suspend_organization', 'public.reinstate_organization',
       'public.admin_organization_summary', 'public.admin_user_search',
       'public.admin_user_summary', 'public.admin_revoke_user_sessions',
       'private.staff_may_read_request_media',
       -- Matrix `receipts`: "assigned provider, item-float jobs" may upload; the insert policy
       -- asks it as the uploader, and it answers only for auth.uid() (20261215130000).
       'private.may_upload_float_receipt',
       -- Daily upload counts in the avatars, kyc-docs and request-media insert policies
       -- (20261218160300); it answers only for auth.uid().
       'private.upload_quota_ok',
       'private.chat_is_open', 'private.try_uuid', 'private.may_join_topic',
       'private.may_read_request_media', 'private.is_job_participant',
       'private.path_request_id',
       'private.has_admin_role', 'private.is_any_admin',
       -- Business accounts and country admins (20261210170100).
       'public.register_business', 'public.my_business_accounts',
       'public.set_request_business_details', 'public.admin_me',
       'public.admin_business_profile', 'public.admin_onboarding_authorise',
       'public.admin_onboardings_list',
       -- Pick, then negotiate (20261210190000).
       'public.release_pick', 'public.set_related_categories',
       -- Ratings read through functions; storage policies ask two questions (20261218150200,
       -- 20261218150700).
       'public.my_rating', 'public.provider_reviews',
       'private.request_media_in_use', 'private.may_upload_job_proof',
       -- Dispute evidence (20261219150000, 20261219150200, ADR-0058): the parties' two reads, the
       -- officer's four verbs, and the four questions the bucket and table policies ask.
       'public.my_disputes', 'public.get_my_dispute', 'public.request_dispute_info',
       'public.dispute_case_facts', 'public.dispute_evidence_list',
       'public.dispute_party_history',
       'private.my_dispute_party', 'private.dispute_officer_may_read',
       'private.may_upload_dispute_evidence', 'private.may_read_dispute_evidence')),
  '{}'::text[], 'authenticated can execute only allowlisted functions');

-- A gate written with `is_any_admin()` or `enum_range(NULL::public.admin_role)` admits every
-- role the enum will ever have. meet_moderator (20261126120000) was the first role that must not
-- pass most of them, so those were restated with their roles named. A new one is added here in
-- the same change, with the reason the next role should pass it too. Every schema but the
-- system ones, so a gate in a schema added later (`meet_econ`, M2) is caught without a list here.
SELECT is(
  (SELECT coalesce(array_agg(n.nspname || '.' || p.proname ORDER BY n.nspname, p.proname), '{}')
   FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'
     AND p.prosrc ~* 'is_any_admin|enum_range\s*\(\s*NULL::(public\.)?admin_role'),
  ARRAY[
    -- Checks role names in a staff change; it is how meet_moderator is granted at all.
    'private.config_proposal_problem',
    'private.is_any_admin'],
  'only the role-name check and is_any_admin itself admit every admin role');

SELECT is(
  (SELECT coalesce(array_agg(schemaname || '.' || tablename || '.' || policyname
                             ORDER BY schemaname, tablename, policyname), '{}')
   FROM pg_policies
   WHERE coalesce(qual, '') || coalesce(with_check, '')
         ~* 'is_any_admin|enum_range\s*\(\s*NULL::(public\.)?admin_role'),
  '{}'::text[], 'no policy admits every admin role');

-- Money is integer minor units (spec money_rules; S-14).
SELECT is(
  (SELECT coalesce(array_agg(table_schema || '.' || table_name || '.' || column_name), '{}')
   FROM information_schema.columns
   WHERE table_schema IN ('public', 'ledger', 'private')
     AND column_name LIKE '%\_minor' AND data_type <> 'bigint'),
  '{}'::text[], 'every *_minor column is bigint');

SELECT is(
  (SELECT coalesce(array_agg(table_schema || '.' || table_name || '.' || column_name), '{}')
   FROM information_schema.columns
   WHERE table_schema IN ('public', 'ledger')
     AND data_type IN ('real', 'double precision', 'numeric', 'money')),
  '{}'::text[], 'no floating point, numeric or money columns in public or ledger');

-- Table-level write privileges: clients get column grants only (S-13 finding 1).
SELECT is(
  (SELECT coalesce(array_agg(c.relname::text || ':' || priv), '{}')
   FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace,
        unnest(ARRAY['INSERT', 'UPDATE', 'DELETE', 'TRUNCATE']) priv
   WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
     AND has_table_privilege('anon', c.oid, priv)),
  '{}'::text[], 'anon has no table-level write privilege on any public table');

SELECT is(
  (SELECT coalesce(array_agg(c.relname::text || ':' || priv), '{}')
   FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace,
        unnest(ARRAY['INSERT', 'UPDATE', 'DELETE', 'TRUNCATE']) priv
   WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
     AND has_table_privilege('authenticated', c.oid, priv)
     AND c.relname::text || ':' || priv NOT IN ('notification_preferences:INSERT')),
  '{}'::text[], 'authenticated has table-level writes only where allowlisted');

-- Client-writable columns match the RLS matrix exactly.
SELECT set_eq(
  $$SELECT attname::text FROM pg_attribute
    WHERE attrelid = 'public.profiles'::regclass AND attnum > 0 AND NOT attisdropped
      AND has_column_privilege('authenticated', 'public.profiles'::regclass, attnum, 'UPDATE')$$,
  ARRAY['display_name', 'language', 'avatar_path', 'timezone'],
  'profiles: authenticated may update only display_name, language, avatar_path, timezone');

-- Every other table with a column-level write grant, for the same reason: the assertion claimed
-- to cover "client-writable columns" and covered two of the five tables that have any (U.4).
SELECT set_eq(
  $$SELECT attname::text FROM pg_attribute
    WHERE attrelid = 'public.requests'::regclass AND attnum > 0 AND NOT attisdropped
      AND has_column_privilege('authenticated', 'public.requests'::regclass, attnum, 'UPDATE')$$,
  ARRAY['description', 'urgency', 'pickup_label', 'pickup_landmark_note', 'destination_label',
        'destination_landmark_note', 'scheduled_at', 'preferred_price_minor', 'item_float_minor',
        'declared_value_minor'],
  'requests: a draft is edited in place, and status and the money snapshot stay server-owned');
SELECT set_eq(
  $$SELECT attname::text FROM pg_attribute
    WHERE attrelid = 'public.provider_profiles'::regclass AND attnum > 0 AND NOT attisdropped
      AND has_column_privilege('authenticated', 'public.provider_profiles'::regclass, attnum,
                               'UPDATE')$$,
  ARRAY['bio', 'vehicle_type', 'business_name'],
  'provider_profiles: never online, never suspended_until, never a reputation aggregate, never kind');
SELECT set_eq(
  $$SELECT attname::text FROM pg_attribute
    WHERE attrelid = 'public.organizations'::regclass AND attnum > 0 AND NOT attisdropped
      AND has_column_privilege('authenticated', 'public.organizations'::regclass, attnum,
                               'UPDATE')$$,
  ARRAY['legal_name'],
  'organizations: the owner renames it and nothing else — never its verification status');

SELECT set_eq(
  $$SELECT attname::text FROM pg_attribute
    WHERE attrelid = 'public.notification_preferences'::regclass AND attnum > 0 AND NOT attisdropped
      AND has_column_privilege('authenticated', 'public.notification_preferences'::regclass, attnum, 'UPDATE')$$,
  ARRAY['user_id', 'channel', 'category', 'enabled', 'quiet_start', 'quiet_end'],
  'notification_preferences: the whole row, which is what an upsert writes; the policies keep it one''s own');

-- The audit log cannot be rewritten through any API role (RLS matrix §10).
SELECT is(
  (SELECT count(*)::int FROM unnest(ARRAY['anon', 'authenticated', 'service_role']) r,
          unnest(ARRAY['UPDATE', 'DELETE', 'TRUNCATE']) priv
   WHERE has_table_privilege(r, 'audit.log', priv)),
  0, 'no API role may update, delete or truncate audit.log');

-- What Google found in a Meet photo (ADR-0065). Its owner is told "In review" and no more, so no
-- API role may read the answer, the service role included: only the database's own functions do.
SELECT is(
  (SELECT count(*)::int FROM unnest(ARRAY['anon', 'authenticated', 'service_role']) r,
          unnest(ARRAY['public.meet_photos', 'public.meet_statuses']) t
   WHERE has_column_privilege(r, t, 'scan', 'SELECT')),
  0, 'no API role may read what the photo check answered');

SELECT * FROM finish();
ROLLBACK;
