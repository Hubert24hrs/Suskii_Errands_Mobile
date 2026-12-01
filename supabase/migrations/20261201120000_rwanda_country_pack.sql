-- Rwanda's country pack (owner, 2026-12-01: "make it available for the people of Rwanda"). Rwanda
-- opens on the same terms as Nigeria at launch: direct payment (ADR-0025), email and Google
-- sign-in (there is no SMS vendor in Rwanda), English only, prices in Rwandan francs.
--
-- Reference data only, in the shape of 20261024150000, 20261121120000 and 20261121120100:
--   * RWF, exponent 0 [V: ISO 4217 list one, 2026-09-17]. countries.currency_code references
--     public.currencies, and private.currency_exponent raises for a code it does not know, so the
--     currency has to come first.
--   * RW arrives `disabled`. Going `beta` and then `live` is the admins' four-eyes approval
--     (`propose_config_change`, RB-08), not a migration's. What this migration guarantees is that
--     `private.country_pack_gaps('RW')` comes out empty, so that approval is all that is left.
--   * Service areas are Rwanda's 30 districts, as Nigeria's are its states. Centres are the district
--     seats [S: OpenStreetMap / Wikipedia, approximate]; four seats are disputed between sources
--     (Gasabo, Kicukiro, Rulindo, Karongi) and docs/research/country-packs/RW.yaml says which was
--     used. All in Africa/Kigali [V: tz zone.tab].
--   * The emergency numbers the SOS sheet shows [V: gov.rw/emergency, rib.gov.rw].
--   * Terms and privacy point at the same published pages as Nigeria's (owner, 2026-12-01). Those
--     pages are global drafts still written for Nigeria; OD-54 tracks the Rwandan text, and NCSA
--     registration under Law 058/2021 is the owner's, in parallel (OD-55).
--   * Meet v5 stays off in Rwanda whatever the global rollout does: a country row overrides the
--     global one in `private.meet_flag_on`. Lifting it is a config change once counsel clears Meet
--     there. Today's group meet-ups have no country gate and are not affected (OD-58).
--
-- Price guardrails stay out, as Nigeria's do (OD-23): the dev seed carries placeholders scaled from
-- Nigeria's, and the pack file has them for the client to calibrate.
--
-- Everything is ON CONFLICT DO NOTHING (or touches only placeholder rows), so an environment that
-- already holds any of this keeps its own values and a replay never undoes an approved change.

INSERT INTO public.currencies (code, exponent, name) VALUES
  ('RWF', 0, 'Rwandan franc')
ON CONFLICT (code) DO NOTHING;

INSERT INTO public.countries
  (code, name, status, currency_code, calling_code, default_language, supported_languages, config)
VALUES
  ('RW', 'Rwanda', 'disabled', 'RWF', '250', 'en', ARRAY['en'],
   '{"client": {
       "accepted_id_types": ["national_id", "passport"],
       "payment_mode": "direct",
       "sign_in_methods": ["email", "google"],
       "emergency_numbers": [
         {"label_key": "emergencyGeneral",       "number": "112"},
         {"label_key": "emergencyAmbulance",     "number": "912"},
         {"label_key": "emergencyFire",          "number": "111"},
         {"label_key": "emergencyGbv",           "number": "3512"},
         {"label_key": "emergencyChildHelpline", "number": "116"}
       ]},
     "server": {}}')
ON CONFLICT (code) DO NOTHING;

INSERT INTO public.cities (country_code, code, name, timezone, center) VALUES
  -- City of Kigali
  ('RW', 'gasabo',     'Gasabo (Kigali)',     'Africa/Kigali', extensions.ST_GeogFromText('POINT(30.1221 -1.9563)')),
  ('RW', 'kicukiro',   'Kicukiro (Kigali)',   'Africa/Kigali', extensions.ST_GeogFromText('POINT(30.1036 -1.9854)')),
  ('RW', 'nyarugenge', 'Nyarugenge (Kigali)', 'Africa/Kigali', extensions.ST_GeogFromText('POINT(30.0589 -1.9509)')),
  -- Northern Province
  ('RW', 'burera',     'Burera',     'Africa/Kigali', extensions.ST_GeogFromText('POINT(29.8327 -1.4609)')),
  ('RW', 'gakenke',    'Gakenke',    'Africa/Kigali', extensions.ST_GeogFromText('POINT(29.7859 -1.6718)')),
  ('RW', 'gicumbi',    'Gicumbi',    'Africa/Kigali', extensions.ST_GeogFromText('POINT(30.0555 -1.5759)')),
  ('RW', 'musanze',    'Musanze',    'Africa/Kigali', extensions.ST_GeogFromText('POINT(29.6333 -1.5000)')),
  ('RW', 'rulindo',    'Rulindo',    'Africa/Kigali', extensions.ST_GeogFromText('POINT(29.9178 -1.7155)')),
  -- Southern Province
  ('RW', 'gisagara',   'Gisagara',   'Africa/Kigali', extensions.ST_GeogFromText('POINT(29.8220 -2.5978)')),
  ('RW', 'huye',       'Huye',       'Africa/Kigali', extensions.ST_GeogFromText('POINT(29.7402 -2.6053)')),
  ('RW', 'kamonyi',    'Kamonyi',    'Africa/Kigali', extensions.ST_GeogFromText('POINT(29.9047 -2.0025)')),
  ('RW', 'muhanga',    'Muhanga',    'Africa/Kigali', extensions.ST_GeogFromText('POINT(29.7529 -2.0845)')),
  ('RW', 'nyamagabe',  'Nyamagabe',  'Africa/Kigali', extensions.ST_GeogFromText('POINT(29.5828 -2.4721)')),
  ('RW', 'nyanza',     'Nyanza',     'Africa/Kigali', extensions.ST_GeogFromText('POINT(29.7505 -2.3525)')),
  ('RW', 'nyaruguru',  'Nyaruguru',  'Africa/Kigali', extensions.ST_GeogFromText('POINT(29.5531 -2.6464)')),
  ('RW', 'ruhango',    'Ruhango',    'Africa/Kigali', extensions.ST_GeogFromText('POINT(29.7875 -2.2309)')),
  -- Eastern Province
  ('RW', 'bugesera',   'Bugesera',   'Africa/Kigali', extensions.ST_GeogFromText('POINT(30.1226 -2.1493)')),
  ('RW', 'gatsibo',    'Gatsibo',    'Africa/Kigali', extensions.ST_GeogFromText('POINT(30.3426 -1.5734)')),
  ('RW', 'kayonza',    'Kayonza',    'Africa/Kigali', extensions.ST_GeogFromText('POINT(30.5102 -1.9050)')),
  ('RW', 'kirehe',     'Kirehe',     'Africa/Kigali', extensions.ST_GeogFromText('POINT(30.6756 -2.2740)')),
  ('RW', 'ngoma',      'Ngoma',      'Africa/Kigali', extensions.ST_GeogFromText('POINT(30.5549 -2.1401)')),
  ('RW', 'nyagatare',  'Nyagatare',  'Africa/Kigali', extensions.ST_GeogFromText('POINT(30.3295 -1.2986)')),
  ('RW', 'rwamagana',  'Rwamagana',  'Africa/Kigali', extensions.ST_GeogFromText('POINT(30.4349 -1.9512)')),
  -- Western Province
  ('RW', 'karongi',    'Karongi',    'Africa/Kigali', extensions.ST_GeogFromText('POINT(29.3486 -2.0604)')),
  ('RW', 'ngororero',  'Ngororero',  'Africa/Kigali', extensions.ST_GeogFromText('POINT(29.6325 -1.8547)')),
  ('RW', 'nyabihu',    'Nyabihu',    'Africa/Kigali', extensions.ST_GeogFromText('POINT(29.5011 -1.6150)')),
  ('RW', 'nyamasheke', 'Nyamasheke', 'Africa/Kigali', extensions.ST_GeogFromText('POINT(29.1113 -2.3461)')),
  ('RW', 'rubavu',     'Rubavu',     'Africa/Kigali', extensions.ST_GeogFromText('POINT(29.2599 -1.6935)')),
  ('RW', 'rusizi',     'Rusizi',     'Africa/Kigali', extensions.ST_GeogFromText('POINT(28.8958 -2.4888)')),
  ('RW', 'rutsiro',    'Rutsiro',    'Africa/Kigali', extensions.ST_GeogFromText('POINT(29.3798 -1.9599)'))
ON CONFLICT (country_code, code) DO NOTHING;

-- The same published pages as Nigeria's. A seeded database never had RW rows, so the upsert only
-- matters if somebody added placeholders by hand; a row with a real URL is never touched.
INSERT INTO public.legal_documents (country_code, type, version, locale, url, published_at) VALUES
  ('RW', 'terms',   1, 'en', 'https://suskiierrand.com/en/legal/terms',   now()),
  ('RW', 'privacy', 1, 'en', 'https://suskiierrand.com/en/legal/privacy', now())
ON CONFLICT (country_code, type, version, locale) DO UPDATE
  SET url = EXCLUDED.url,
      published_at = coalesce(public.legal_documents.published_at, EXCLUDED.published_at)
  WHERE public.legal_documents.url LIKE '%.invalid%';

INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible, payload)
VALUES ('meet.v5', 'RW', false, 0, true, '{"testers_only": true}')
ON CONFLICT (key, country_code) DO NOTHING;
