-- DEV AND STAGING ONLY. Never applied to production (spec: seed data for dev/staging only).
-- Country statuses follow the OD-14 proposed default (NG live, others beta) so every flow can
-- be exercised; production statuses are set through the four-eyes country-pack approval.
-- Legal document URLs use the reserved .invalid TLD so nothing here looks like a real policy.

INSERT INTO public.countries
  (code, name, status, currency_code, calling_code, default_language, supported_languages, config)
VALUES
  -- Every country takes payment in the app through Flutterwave (owner, 2026-12-15;
  -- 20261215130000). Nigeria takes three kinds of ID (20261230210500).
  ('NG', 'Nigeria',      'live', 'NGN', '234', 'en', ARRAY['en'],
   '{"client": {"accepted_id_types": ["nin", "passport", "drivers_licence"],
                "payment_mode": "in_app", "payment_methods": ["bank_transfer", "card", "ussd"],
                "emergency_numbers": [{"label_key": "emergencyGeneral", "number": "112"}]},
     "server": {"sms_providers": ["console"], "payment_providers": ["flutterwave"],
                "payout_providers": ["flutterwave"], "payment_options": "card,banktransfer,ussd"}}'),
  -- Ghana, Kenya, South Africa, Uganda and Côte d'Ivoire carry their production packs
  -- (20261210130000: in-app through Flutterwave, email and Google), with the console SMS provider.
  ('KE', 'Kenya',        'beta', 'KES', '254', 'en', ARRAY['en'],
   '{"client": {"accepted_id_types": ["national_id", "passport"], "payment_mode": "in_app",
                "sign_in_methods": ["email", "google"],
                "payment_methods": ["mobile_money", "card"], "mobile_money_networks": ["M-Pesa"],
                "emergency_numbers": [{"label_key": "emergencyGeneral", "number": "999"},
                                      {"label_key": "emergencyGeneral", "number": "112"},
                                      {"label_key": "emergencyAmbulance", "number": "1199"},
                                      {"label_key": "emergencyGbv", "number": "1195"},
                                      {"label_key": "emergencyChildHelpline", "number": "116"}]},
     "server": {"sms_providers": ["console"], "payment_providers": ["flutterwave"],
                "payout_providers": ["flutterwave"], "payment_options": "mpesa,card",
                "mobile_money_operators": [{"id": "mpesa", "name": "M-Pesa", "code": "MPS"}]}}'),
  ('GH', 'Ghana',        'beta', 'GHS', '233', 'en', ARRAY['en'],
   '{"client": {"accepted_id_types": ["ghana_card", "passport"], "payment_mode": "in_app",
                "sign_in_methods": ["email", "google"], "payment_methods": ["card"],
                "emergency_numbers": [{"label_key": "emergencyGeneral", "number": "112"},
                                      {"label_key": "emergencyPolice", "number": "191"},
                                      {"label_key": "emergencyFire", "number": "192"},
                                      {"label_key": "emergencyGbv", "number": "0551000900"}]},
     "server": {"sms_providers": ["console"], "payment_providers": ["flutterwave"],
                "payout_providers": ["flutterwave"], "payment_options": "card"}}'),
  ('ZA', 'South Africa', 'beta', 'ZAR', '27',  'en', ARRAY['en'],
   '{"client": {"accepted_id_types": ["sa_id", "passport"], "payment_mode": "in_app",
                "sign_in_methods": ["email", "google"], "payment_methods": ["card"],
                "emergency_numbers": [{"label_key": "emergencyGeneral", "number": "112"},
                                      {"label_key": "emergencyPolice", "number": "10111"},
                                      {"label_key": "emergencyAmbulance", "number": "10177"},
                                      {"label_key": "emergencyGbv", "number": "0800428428"},
                                      {"label_key": "emergencyChildHelpline", "number": "116"}]},
     "server": {"sms_providers": ["console"], "payment_providers": ["flutterwave"],
                "payout_providers": ["flutterwave"], "payment_options": "card"}}'),
  ('UG', 'Uganda',       'beta', 'UGX', '256', 'en', ARRAY['en'],
   '{"client": {"accepted_id_types": ["national_id", "passport"], "payment_mode": "in_app",
                "sign_in_methods": ["email", "google"],
                "payment_methods": ["mobile_money", "card"],
                "mobile_money_networks": ["MTN MoMo", "Airtel Money"],
                "emergency_numbers": [{"label_key": "emergencyGeneral", "number": "999"},
                                      {"label_key": "emergencyGeneral", "number": "112"},
                                      {"label_key": "emergencyChildHelpline", "number": "116"}]},
     "server": {"sms_providers": ["console"], "payment_providers": ["flutterwave"],
                "payout_providers": ["flutterwave"], "payment_options": "mobilemoneyuganda,card"}}'),
  ('CI', 'Côte d''Ivoire', 'beta', 'XOF', '225', 'en', ARRAY['en'],
   '{"client": {"accepted_id_types": ["national_id", "passport"], "payment_mode": "in_app",
                "sign_in_methods": ["email", "google"], "payment_methods": ["card"],
                "emergency_numbers": [{"label_key": "emergencyPolice", "number": "170"},
                                      {"label_key": "emergencyFire", "number": "180"},
                                      {"label_key": "emergencyAmbulance", "number": "185"},
                                      {"label_key": "emergencyChildHelpline", "number": "116"}]},
     "server": {"sms_providers": ["console"], "payment_providers": ["flutterwave"],
                "payout_providers": ["flutterwave"], "payment_options": "card"}}'),
  -- Rwanda carries its production pack (20261201120000, in the app since 20261215130000: email
  -- and Google, Flutterwave; five kinds of ID since 20261230210600), with the console SMS
  -- provider.
  ('RW', 'Rwanda',       'beta', 'RWF', '250', 'en', ARRAY['en'],
   '{"client": {"accepted_id_types": ["national_id", "passport", "drivers_licence",
                                      "resident_id", "refugee_id"],
                "payment_mode": "in_app",
                "sign_in_methods": ["email", "google"],
                "emergency_numbers": [{"label_key": "emergencyGeneral", "number": "112"},
                                      {"label_key": "emergencyAmbulance", "number": "912"},
                                      {"label_key": "emergencyFire", "number": "111"},
                                      {"label_key": "emergencyGbv", "number": "3512"},
                                      {"label_key": "emergencyChildHelpline", "number": "116"}],
                "payment_methods": ["mobile_money", "card"],
                "mobile_money_networks": ["MTN MoMo", "Airtel Money"]},
     "server": {"sms_providers": ["console"], "payment_providers": ["flutterwave"],
                "payout_providers": ["flutterwave"], "payment_options": "mobilemoneyrwanda,card",
                "mobile_money_operators": [{"id": "mtn", "name": "MTN MoMo", "code": "MTN"},
                                           {"id": "airtel", "name": "Airtel Money", "code": "MPS"}]}}')
-- The migration creates every country `disabled` (production goes live through the four-eyes
-- approval); local work needs them open, with the console SMS provider.
ON CONFLICT (code) DO UPDATE SET status = EXCLUDED.status, config = EXCLUDED.config;

-- The cities and Nigeria's 37 states are reference data: migration 20261024150000; Rwanda's 30
-- districts and its legal pages: migration 20261201120000; Côte d'Ivoire's ten cities and the
-- wave-1 legal pages: migration 20261210130000.

INSERT INTO public.legal_documents (country_code, type, version, locale, url, published_at) VALUES
  ('NG', 'terms',                   1, 'en', 'https://suskii.invalid/ng/terms/v1',             now()),
  ('NG', 'privacy',                 1, 'en', 'https://suskii.invalid/ng/privacy/v1',           now()),
  ('NG', 'biometric_consent',       1, 'en', 'https://suskii.invalid/ng/biometric-consent/v1', now()),
  ('NG', 'criminal_record_consent', 1, 'en', 'https://suskii.invalid/ng/criminal-record-consent/v1', now())
ON CONFLICT DO NOTHING;

INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible) VALUES
  ('concierge.text',  NULL, true,  100, true),
  ('concierge.voice', NULL, true,  100, true),
  ('concierge.voice', 'NG', true,  100, true),
  ('calls.pstn_fallback', NULL, false, 0, true)
-- The launch-switch migration creates these rows switched off; development turns the concierge on.
ON CONFLICT (key, country_code) DO UPDATE SET enabled = EXCLUDED.enabled, rollout_pct = EXCLUDED.rollout_pct;

INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('min_supported_app_version', NULL, '{"android": "0.1.0", "ios": "0.1.0", "web": "0.1.0"}', true),
  -- English only (ADR-0032, 2026-12-01), and no voice service exists, so it is off
  -- (20261220140000).
  ('voice_languages', NULL, '{"en": false}', true)
ON CONFLICT DO NOTHING;

-- Matching weights and the heartbeat gate, as remote config so ops can tune them without a
-- release (ai-design §9; ADR-0009 and S-06 for the gate). These are the same values the
-- functions fall back to, written out so the shape is visible in the admin console.
INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('matching_weights', NULL,
   '{"distance": 40, "rating": 20, "completion": 15, "response": 10, "cancellation": 15, "workload": 10}',
   false),
  ('location_min_move_m', NULL, '25', true),
  ('location_max_interval_s', NULL, '60', true)
ON CONFLICT DO NOTHING;

-- Ratings and reputation. The window is an assumption until the client sets one: SH-30 requires
-- a window but the timeline does not name a length. The prior is the Bayesian smoothing SH-31
-- calls for — a new provider starts at 4.5 stars with the weight of ten jobs behind it, so one
-- rating moves them a little and fifty move them a lot.
INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('ratings_window_hours', NULL, '168', true),
  ('reputation_prior_weight', NULL, '10', false),
  ('reputation_prior_milli', NULL, '4500', false),
  ('job_auto_confirm_hours', NULL, '24', true),
  ('job_pin_max_attempts', NULL, '5', true),
  ('job_arrival_geofence_m', NULL, '150', true)
ON CONFLICT DO NOTHING;

-- Chat stays open for a day after the job is confirmed, so a question about work that has just
-- finished still has somewhere to go.
INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('chat_window_hours_after_confirm', NULL, '24', true)
ON CONFLICT DO NOTHING;

-- Safety (Phase 4). The escalation window is deliberately short: an SOS nobody has acknowledged
-- in three minutes is an SOS that needs someone else's attention (AD-21).
INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('trusted_contacts_max', NULL, '5', true),
  ('sos_escalate_after_minutes', NULL, '3', false),
  ('trip_share_ttl_minutes', NULL, '60', true)
ON CONFLICT DO NOTHING;

-- KYC. The required step sets are config so a country that asks for more does not need a
-- migration. The provider list is the one `private.required_kyc_steps` falls back to: no face
-- step until an identity vendor can answer one (20261220160000, ADR-0062), and no police clearance
-- (the owner, 2026-12-21; 20261221110000, ADR-0063). `police_clearance_max_age_months` is OD-09's
-- proposed default, for a country that asks for one again, and belongs to counsel, not to us.
INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('kyc_steps_customer', NULL, '["customer_facial"]', true),
  ('kyc_steps_provider', NULL, '["government_id", "id_document_capture"]', true),
  ('police_clearance_max_age_months', NULL, '6', false)
ON CONFLICT DO NOTHING;

-- Meet store purchases. Development and CI buy with store test purchases (RevenueCat's Test Store,
-- Play license testers, Apple sandbox), so they count here. The migrations ship this off
-- (20261215120300, audit M.3): a database built from them must not unlock anything for a test
-- purchase.
INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('meet.vip.accept_sandbox', NULL, 'true', false)
ON CONFLICT (key, country_code) DO UPDATE SET value = EXCLUDED.value;

-- Moderation (Phase 4). The global baseline lives in the migration, because a production
-- database that moderates nothing is worse than no moderation at all. These three are the
-- country-specific rules from the packs, which belong with the country rows they depend on.
-- All `[A]`: every pack tags `restricted: assumption`, awaiting counsel.
INSERT INTO public.prohibited_items (country_code, key, kind, match_terms, action) VALUES
  ('NG', 'sim_cards_preregistered', 'item',
   ARRAY['pre-registered sim', 'preregistered sim', 'registered sim card',
         'already registered sim'], 'block'),
  ('KE', 'single_use_plastic_carrier_bags', 'item',
   ARRAY['plastic carrier bag', 'plastic carrier bags', 'polythene bag'], 'hold'),
  ('ZA', 'alcohol_outside_licensed_hours', 'item',
   ARRAY['alcohol after hours', 'after hours alcohol'], 'hold')
ON CONFLICT DO NOTHING;
