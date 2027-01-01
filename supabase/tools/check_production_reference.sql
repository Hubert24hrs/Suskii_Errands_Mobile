-- A database built the way production is built: migrations only, no seed
-- (`supabase db reset --local --no-seed`). It must already hold what the apps cannot work
-- without, and nothing that only belongs in dev. Run with `psql -v ON_ERROR_STOP=1`; any failure
-- raises. Migration 20261024150000 is what this guards.
DO $$
DECLARE
  v_gaps text[];
BEGIN
  IF (SELECT count(*) FROM public.countries) <> 7 THEN
    RAISE EXCEPTION 'expected the seven pack countries, found %', (SELECT count(*) FROM public.countries);
  END IF;
  IF EXISTS (SELECT 1 FROM public.countries WHERE status <> 'disabled') THEN
    RAISE EXCEPTION 'a country is open without the four-eyes approval: %',
      (SELECT string_agg(code || '=' || status, ', ') FROM public.countries WHERE status <> 'disabled');
  END IF;
  IF (SELECT count(*) FROM public.cities WHERE country_code = 'NG') <> 37 THEN
    RAISE EXCEPTION 'Nigeria needs its 36 states and the FCT, found %',
      (SELECT count(*) FROM public.cities WHERE country_code = 'NG');
  END IF;
  IF EXISTS (SELECT 1 FROM public.countries c
             WHERE NOT EXISTS (SELECT 1 FROM public.cities ci WHERE ci.country_code = c.code)) THEN
    RAISE EXCEPTION 'a country has no service area';
  END IF;
  IF (SELECT count(*) FROM public.service_categories WHERE active) <> 21
     OR NOT EXISTS (SELECT 1 FROM public.service_categories WHERE key = 'custom' AND allows_custom) THEN
    RAISE EXCEPTION 'the service catalogue is incomplete';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.service_categories WHERE key = 'shopping'
                 AND proof_requirements = '{"photo": 1, "receipt": 1}'::jsonb) THEN
    RAISE EXCEPTION 'proof requirements are missing';
  END IF;

  -- Nigeria takes payment in the app through Flutterwave and signs in by email and Google, so it
  -- needs no SMS provider; the direct payment it launched on is gone (owner, 2026-12-15;
  -- 20261215130000). Its legal pages are published (20261121120100). Nothing is left but the
  -- four-eyes approval itself (RB-08).
  IF coalesce((SELECT config -> 'client' ->> 'payment_mode' FROM public.countries WHERE code = 'NG'),
              'in_app') <> 'in_app'
     OR (SELECT config -> 'client' -> 'sign_in_methods' FROM public.countries WHERE code = 'NG')
       IS DISTINCT FROM '["email", "google"]'::jsonb
     OR (SELECT config -> 'server' -> 'payment_providers' FROM public.countries WHERE code = 'NG')
       IS DISTINCT FROM '["flutterwave"]'::jsonb
     OR (SELECT config -> 'server' -> 'payout_providers' FROM public.countries WHERE code = 'NG')
       IS DISTINCT FROM '["flutterwave"]'::jsonb THEN
    RAISE EXCEPTION 'Nigeria is not set to in-app payment through Flutterwave with email and Google sign-in';
  END IF;
  v_gaps := private.country_pack_gaps('NG');
  IF v_gaps IS DISTINCT FROM '{}'::text[] THEN
    RAISE EXCEPTION 'unexpected go-live gaps for NG: %', v_gaps;
  END IF;
  -- Every version of Nigeria's terms and privacy policy is a page on the website, and each type
  -- has a published one. Version 2 (20261221140000) is published beside version 1, whose rows
  -- point at the archived pages, so this counts types rather than rows.
  IF (SELECT count(DISTINCT type) FROM public.legal_documents
      WHERE country_code = 'NG' AND type IN ('terms', 'privacy')
        AND url LIKE 'https://suskiierrand.com/en/legal/%'
        AND published_at <= now()) <> 2
     OR EXISTS (SELECT 1 FROM public.legal_documents
                WHERE country_code = 'NG' AND type IN ('terms', 'privacy')
                  AND url NOT LIKE 'https://suskiierrand.com/en/legal/%') THEN
    RAISE EXCEPTION 'Nigeria''s terms and privacy policy are not the published pages';
  END IF;
  -- Rwanda (20261201120000) opens on Nigeria's terms: RWF with no minor unit, the 30 districts,
  -- payment in the app through Flutterwave (20261215130000), email and Google, the same published
  -- pages, and Meet following the global rollout. Nothing left but the four-eyes approval.
  IF private.currency_exponent('RWF') IS DISTINCT FROM 0 THEN
    RAISE EXCEPTION 'RWF must have exponent 0';
  END IF;
  IF (SELECT count(*) FROM public.cities WHERE country_code = 'RW' AND timezone = 'Africa/Kigali') <> 30 THEN
    RAISE EXCEPTION 'Rwanda needs its 30 districts in Africa/Kigali, found %',
      (SELECT count(*) FROM public.cities WHERE country_code = 'RW');
  END IF;
  IF coalesce((SELECT config -> 'client' ->> 'payment_mode' FROM public.countries WHERE code = 'RW'),
              'in_app') <> 'in_app'
     OR (SELECT config -> 'client' -> 'sign_in_methods' FROM public.countries WHERE code = 'RW')
       IS DISTINCT FROM '["email", "google"]'::jsonb
     OR (SELECT config -> 'server' -> 'payment_providers' FROM public.countries WHERE code = 'RW')
       IS DISTINCT FROM '["flutterwave"]'::jsonb
     OR (SELECT config -> 'server' -> 'payout_providers' FROM public.countries WHERE code = 'RW')
       IS DISTINCT FROM '["flutterwave"]'::jsonb THEN
    RAISE EXCEPTION 'Rwanda is not set to in-app payment through Flutterwave with email and Google sign-in';
  END IF;
  IF private.country_pack_gaps('RW') IS DISTINCT FROM '{}'::text[] THEN
    RAISE EXCEPTION 'unexpected go-live gaps for RW: %', private.country_pack_gaps('RW');
  END IF;
  -- Rwanda follows the global Meet rollout like Nigeria (owner 2026-12-01, ADR-0030).
  IF EXISTS (SELECT 1 FROM public.feature_flags WHERE key = 'meet.v5' AND country_code = 'RW') THEN
    RAISE EXCEPTION 'Rwanda has a Meet override; it should follow the global rollout (ADR-0030)';
  END IF;
  -- Nigeria takes the NIN, the passport and the driver's licence, in the order the apps show them
  -- (the owner, 2026-12-30; 20261230210500, ADR-0070).
  IF (SELECT config #> '{client,accepted_id_types}' FROM public.countries WHERE code = 'NG')
       IS DISTINCT FROM '["nin", "passport", "drivers_licence"]'::jsonb THEN
    RAISE EXCEPTION 'Nigeria does not accept a NIN, a passport and a driver''s licence: %',
      (SELECT config #> '{client,accepted_id_types}' FROM public.countries WHERE code = 'NG');
  END IF;
  -- Any valid identification card (the owner, 2026-12-21; 20261221110000, ADR-0063): Rwanda takes
  -- a driver's licence as Nigeria does, and since 20261230210600 the cards of foreign residents and
  -- of refugees too. The dev seed sets the pack whole, so only a database built from the migrations
  -- shows that they added them.
  IF (SELECT config #> '{client,accepted_id_types}' FROM public.countries WHERE code = 'RW')
       IS DISTINCT FROM '["national_id", "passport", "drivers_licence", "resident_id",
                          "refugee_id"]'::jsonb THEN
    RAISE EXCEPTION 'Rwanda does not accept its five kinds of ID: %',
      (SELECT config #> '{client,accepted_id_types}' FROM public.countries WHERE code = 'RW');
  END IF;

  -- Wave 1 (20261210130000, ADR-0048): Ghana, Kenya, Uganda, South Africa and Côte d'Ivoire
  -- open taking payment in the app through Flutterwave, email and Google sign-in, the same
  -- published pages, and nothing left but the four-eyes approval. XOF has no minor unit.
  IF private.currency_exponent('XOF') IS DISTINCT FROM 0 THEN
    RAISE EXCEPTION 'XOF must have exponent 0';
  END IF;
  IF (SELECT count(*) FROM public.cities WHERE country_code = 'CI' AND timezone = 'Africa/Abidjan') <> 10 THEN
    RAISE EXCEPTION 'Côte d''Ivoire needs its ten cities in Africa/Abidjan, found %',
      (SELECT count(*) FROM public.cities WHERE country_code = 'CI');
  END IF;
  IF EXISTS (SELECT 1 FROM public.countries c
             WHERE c.code IN ('GH', 'KE', 'UG', 'ZA', 'CI')
               AND (c.config -> 'client' ->> 'payment_mode' IS DISTINCT FROM 'in_app'
                    OR c.config -> 'client' -> 'sign_in_methods' IS DISTINCT FROM '["email", "google"]'::jsonb
                    OR c.config -> 'server' -> 'payment_providers' IS DISTINCT FROM '["flutterwave"]'::jsonb
                    OR c.config -> 'server' -> 'payout_providers' IS DISTINCT FROM '["flutterwave"]'::jsonb
                    OR cardinality(private.country_pack_gaps(c.code)) > 0
                    OR c.commission_rate_bps <> 1000)) THEN
    RAISE EXCEPTION 'a wave-1 pack is incomplete: %',
      (SELECT string_agg(c.code || '=' || private.country_pack_gaps(c.code)::text, ', ')
       FROM public.countries c WHERE c.code IN ('GH', 'KE', 'UG', 'ZA', 'CI'));
  END IF;
  IF EXISTS (SELECT 1 FROM public.feature_flags
             WHERE key = 'meet.v5' AND country_code IN ('GH', 'KE', 'UG', 'ZA', 'CI')) THEN
    RAISE EXCEPTION 'a wave-1 country has a Meet override; it should follow the global rollout';
  END IF;

  -- Meet v5 arrives dark (20261126120100): every Meet flag off, meet.v5 testers-only, nobody a
  -- tester, and the checklist open, so the only way on is the release steps of RB-17.
  IF EXISTS (SELECT 1 FROM public.feature_flags WHERE key LIKE 'meet.%' AND enabled)
     OR (SELECT payload ->> 'testers_only' FROM public.feature_flags
         WHERE key = 'meet.v5' AND country_code IS NULL) IS DISTINCT FROM 'true'
     OR EXISTS (SELECT 1 FROM private.meet_testers)
     OR cardinality(private.meet_readiness_missing('m1')) = 0 THEN
    RAISE EXCEPTION 'Meet v5 is not dark on a fresh database';
  END IF;

  -- Meet v5 M1-PR3 (20261126120200): the interest and prompt keys ship as reference data, the three
  -- Meet buckets exist and are private, and nobody is in Meet: no eligibility record, no barred
  -- device, no profile and no photo on a database built from migrations alone.
  IF (SELECT count(*) FROM public.meet_interest_keys WHERE active) <> 30
     OR (SELECT count(*) FROM public.meet_prompt_keys WHERE active) <> 20 THEN
    RAISE EXCEPTION 'the Meet interest or prompt keys are missing';
  END IF;
  IF (SELECT count(*) FROM storage.buckets
      WHERE id IN ('meet-inbox', 'meet-media', 'meet-verify') AND NOT public) <> 3 THEN
    RAISE EXCEPTION 'a Meet bucket is missing or public';
  END IF;
  IF EXISTS (SELECT 1 FROM public.meet_profiles) OR EXISTS (SELECT 1 FROM public.meet_eligibility)
     OR EXISTS (SELECT 1 FROM public.meet_age_refusal_devices)
     OR EXISTS (SELECT 1 FROM public.meet_photos) THEN
    RAISE EXCEPTION 'the migrations create Meet people';
  END IF;
  -- An under-18 refusal may be tried again after 30 days (20261222130000).
  IF (SELECT value -> 'age_refusal_retry_days' FROM public.remote_config
      WHERE key = 'meet.retention' AND country_code IS NULL) IS DISTINCT FROM '30'::jsonb THEN
    RAISE EXCEPTION 'the wait before an under-18 refusal may be tried again is not 30 days';
  END IF;
  -- A selfie nobody answers is closed and erased after 30 days (20261230230100).
  IF (SELECT value -> 'verification_undecided_days' FROM public.remote_config
      WHERE key = 'meet.retention' AND country_code IS NULL) IS DISTINCT FROM '30'::jsonb THEN
    RAISE EXCEPTION 'the wait before an unanswered Meet selfie is closed is not 30 days';
  END IF;
  -- The Meet guidelines and the CSAE standards page are published for Nigeria and Rwanda
  -- (20261202120100, M1-PR13) and the wave-1 countries (20261210130000); the Cowrie terms and the daily reward rules are M2's and must not
  -- appear before their pages do.
  IF EXISTS (SELECT 1 FROM public.legal_documents WHERE type IN ('meet_terms', 'meet_reward_rules')) THEN
    RAISE EXCEPTION 'a Meet legal page is in the migrations before it is live';
  END IF;
  IF (SELECT count(*) FROM public.legal_documents
      WHERE type IN ('meet_guidelines', 'child_safety') AND version = 1 AND locale = 'en'
        AND country_code IN ('NG', 'RW', 'GH', 'KE', 'UG', 'ZA', 'CI') AND published_at IS NOT NULL
        AND url = 'https://suskiierrand.com/en/legal/'
                  || CASE type WHEN 'child_safety' THEN 'child-safety' ELSE 'meet-guidelines' END) <> 14
     OR EXISTS (SELECT 1 FROM public.legal_documents
                WHERE type IN ('meet_guidelines', 'child_safety')
                  AND country_code NOT IN ('NG', 'RW', 'GH', 'KE', 'UG', 'ZA', 'CI')) THEN
    RAISE EXCEPTION 'the Meet guidelines and child-safety pages are not published for every pack country';
  END IF;
  -- Meet v5 M1-PR4 (20261126120300): the contact filter's rules and number words ship as
  -- reference data (an empty rule table would still block numbers, emails and links, but not a
  -- handle or a solicitation), and no report, sanction or strike comes with the migrations.
  IF (SELECT count(*) FROM public.meet_text_rules WHERE active AND country_code IS NULL) <> 15
     OR (SELECT count(*) FROM public.meet_number_words WHERE active) <> 49 THEN
    RAISE EXCEPTION 'the Meet contact-filter rules or number words are missing';
  END IF;
  IF EXISTS (SELECT 1 FROM public.meet_reports) OR EXISTS (SELECT 1 FROM public.meet_suspensions)
     OR EXISTS (SELECT 1 FROM public.meet_restrictions)
     OR EXISTS (SELECT 1 FROM public.meet_safety_events)
     OR EXISTS (SELECT 1 FROM public.blocks WHERE source = 'meet') THEN
    RAISE EXCEPTION 'the migrations create Meet reports, sanctions or strikes';
  END IF;

  -- The safety screens and the 1.6.0 switches (20261220140000, 20261220170000, 20261222130600).
  -- The dev seed sets each country's pack whole, so only a database built from the migrations
  -- proves these: both launch countries list an emergency number and Nigeria's is the national
  -- 112; the switches the app reads ship present, promos and trip_share off and referrals on, in
  -- every country, since a country's row overrides the global one in the bootstrap; a referral
  -- earns nothing; no language has voice Ask Suskii.
  IF NOT coalesce((SELECT config #> '{client,emergency_numbers}'
                          @> '[{"label_key": "emergencyGeneral", "number": "112"}]'::jsonb
                   FROM public.countries WHERE code = 'NG'), false) THEN
    RAISE EXCEPTION 'Nigeria''s pack does not list 112: its SOS screen would show no emergency number';
  END IF;
  IF EXISTS (SELECT 1 FROM public.countries
             WHERE code IN ('NG', 'RW')
               AND coalesce(jsonb_array_length(config #> '{client,emergency_numbers}'), 0) = 0) THEN
    RAISE EXCEPTION 'a launch country lists no emergency number';
  END IF;
  IF (SELECT count(*) FROM public.feature_flags
      WHERE key IN ('promos', 'trip_share') AND country_code IS NULL
        AND NOT enabled AND client_visible) <> 2
     OR EXISTS (SELECT 1 FROM public.feature_flags
                WHERE key IN ('promos', 'trip_share') AND enabled) THEN
    RAISE EXCEPTION 'the promos and trip_share switches must ship present, off and client-visible, in every country';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.feature_flags
                 WHERE key = 'referrals' AND country_code IS NULL)
     OR EXISTS (SELECT 1 FROM public.feature_flags
                WHERE key = 'referrals'
                  AND NOT (enabled AND client_visible AND rollout_pct = 100)) THEN
    RAISE EXCEPTION 'the referrals switch must ship present, on and client-visible, in every country';
  END IF;
  IF EXISTS (SELECT 1 FROM public.countries WHERE referral_rate_bps <> 0)
     OR EXISTS (SELECT 1 FROM public.referral_campaigns) THEN
    RAISE EXCEPTION 'the migrations ship a referral reward; the page says there is none';
  END IF;
  IF EXISTS (SELECT 1 FROM public.remote_config
             WHERE key = 'voice_languages' AND value::text LIKE '%true%') THEN
    RAISE EXCEPTION 'a language has voice Ask Suskii switched on, and there is no voice service';
  END IF;

  -- A provider is asked for the ID number and a photo of it, nothing more (ADR-0062, ADR-0063).
  -- The migrations ship no `kyc_steps_provider` row, so the function's default is the list in
  -- production; one naming a step nobody can complete stops every provider being verified
  -- (audit 2026-12-20, R.15). The dev seed writes a row, so only this database shows none ships.
  IF EXISTS (SELECT 1 FROM public.remote_config WHERE key = 'kyc_steps_provider') THEN
    RAISE EXCEPTION 'the migrations ship a kyc_steps_provider row: %',
      (SELECT string_agg(coalesce(country_code, 'global') || '=' || value::text, ', ')
       FROM public.remote_config WHERE key = 'kyc_steps_provider');
  END IF;
  IF private.required_kyc_steps('NG', 'provider')
       IS DISTINCT FROM ARRAY['government_id', 'id_document_capture']::public.kyc_step_kind[]
     OR private.required_kyc_steps('RW', 'provider')
       IS DISTINCT FROM ARRAY['government_id', 'id_document_capture']::public.kyc_step_kind[] THEN
    RAISE EXCEPTION 'a provider is not asked for exactly the ID number and its photo: NG %, RW %',
      private.required_kyc_steps('NG', 'provider'), private.required_kyc_steps('RW', 'provider');
  END IF;

  -- An errand's places lie in its country (20261231110000, ADR-0074): the measured distances ship
  -- with the migrations. A card is ticked first for nobody until the owner says so
  -- (20261231110400).
  IF (SELECT jsonb_object_agg(coalesce(country_code, 'all'), value) FROM public.remote_config
      WHERE key = 'requests.place_max_km')
       IS DISTINCT FROM '{"all": 2500, "NG": 350, "RW": 100}'::jsonb THEN
    RAISE EXCEPTION 'the distances for an errand''s places are not the measured ones: %',
      (SELECT jsonb_object_agg(coalesce(country_code, 'all'), value) FROM public.remote_config
       WHERE key = 'requests.place_max_km');
  END IF;
  IF (SELECT jsonb_object_agg(coalesce(country_code, 'all'), value) FROM public.remote_config
      WHERE key = 'payments.card_first_abroad')
       IS DISTINCT FROM '{"all": false}'::jsonb THEN
    RAISE EXCEPTION 'payments.card_first_abroad must ship false, for every country';
  END IF;

  -- Dev-only rows must not reach production.
  IF EXISTS (SELECT 1 FROM public.legal_documents WHERE url LIKE '%.invalid%') THEN
    RAISE EXCEPTION 'a placeholder legal document is in the migrations';
  END IF;
  IF EXISTS (SELECT 1 FROM public.countries WHERE config -> 'server' -> 'sms_providers' ? 'console') THEN
    RAISE EXCEPTION 'the console SMS provider is in the migrations';
  END IF;
  IF EXISTS (SELECT 1 FROM auth.users) THEN
    RAISE EXCEPTION 'the migrations create user accounts';
  END IF;
  -- Store test purchases unlock nothing on a database built from the migrations (20261215120300,
  -- audit M.3). The dev seed turns them on; staging opts in by hand.
  IF (SELECT value FROM public.remote_config
      WHERE key = 'meet.vip.accept_sandbox' AND country_code IS NULL) IS DISTINCT FROM 'false'::jsonb THEN
    RAISE EXCEPTION 'meet.vip.accept_sandbox must ship false: store test purchases would unlock Meet perks';
  END IF;
  RAISE NOTICE 'production reference data: ok (NG, RW and wave-1 go-live gaps: %)', v_gaps;
END $$;
