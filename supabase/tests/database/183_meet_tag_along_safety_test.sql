-- Tag along (migrations 20261231180100 and 20261231180200, ADR-0071): what may be written, and what
-- happens when somebody says it should not have been. Real sentences in English and Pidgin, those that
-- are about money for company and those that only sound like it; addresses and phone numbers; what
-- counts against a writer and how much somebody may try; somebody who writes that they are under 18;
-- reports and holds, and that nobody can tell there is one; what staff see and what each decision does;
-- blocks from both sides; a person's data.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(186);

INSERT INTO auth.users (id, phone)
SELECT ('c83' || to_char(n, 'FM00000') || '-0000-4000-8000-183183183183')::uuid, '23480001830' || to_char(n, 'FM00')
FROM generate_series(1, 22) n;
UPDATE public.profiles SET country_code = CASE WHEN user_id::text LIKE 'c8300022%' THEN 'GH' ELSE 'NG' END
WHERE user_id::text LIKE 'c83%-183183183183';
UPDATE public.feature_flags SET enabled = true
WHERE key IN ('meet.v5', 'meet.discovery', 'meet.nearby', 'meet.chat', 'meet.photo_verification', 'meet.tag_along')
  AND country_code IS NULL;
-- The checklist of the paid plans is not what this file tests.
ALTER TABLE public.feature_flags DISABLE TRIGGER feature_flags_meet_readiness;
INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible, payload)
VALUES ('meet.vip', NULL, true, 100, true, '{}')
ON CONFLICT (key, country_code) DO UPDATE SET enabled = true, rollout_pct = 100, payload = '{}';
INSERT INTO private.meet_testers (user_id)
SELECT id FROM auth.users WHERE id::text LIKE 'c83%-183183183183';
-- And the daily numbers are 182's.
UPDATE public.remote_config SET value = value || '{"per_day": 50, "max_open": 20, "asks_per_day": 100, "texts_per_day": 1000}'
WHERE key = 'meet.tag_along' AND country_code IS NULL;

CREATE TEMP TABLE ids (name text PRIMARY KEY, id uuid, user_id uuid);
CREATE TEMP TABLE got (name text PRIMARY KEY, val jsonb);
CREATE TEMP SEQUENCE keys;
CREATE FUNCTION pg_temp.id(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT id FROM ids WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.uid(p_name text) RETURNS uuid LANGUAGE sql AS $fn$
  SELECT user_id FROM ids WHERE name = p_name;
$fn$;
CREATE FUNCTION pg_temp.member(p_name text, p_n integer) RETURNS void LANGUAGE plpgsql AS $fn$
DECLARE
  v_user    uuid := ('c83' || to_char(p_n, 'FM00000') || '-0000-4000-8000-183183183183')::uuid;
  v_profile uuid;
  v_photo   uuid := gen_random_uuid();
  v_cell    text := extensions.ST_GeoHash(extensions.ST_SetSRID(extensions.ST_MakePoint(3.42, 6.43), 4326), 5);
BEGIN
  INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
  VALUES (v_user, 'eligible', '1994-02-02', 1);
  INSERT INTO public.meet_profiles (user_id, country_code, first_name, gender, area_geohash, area_point,
                                    area_set_at, area_city_code, last_active_on, photo_verified_at)
  VALUES (v_user, 'NG', initcap(p_name), 'woman', v_cell,
          extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(v_cell), 4326)::extensions.geography,
          now() - interval '1 day', 'lagos', private.meet_local_today(v_user), now())
  RETURNING id INTO v_profile;
  INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width,
                                  height, mime, status)
  VALUES (v_photo, v_profile, 0, v_profile || '/p/' || v_photo || '.jpg',
          v_profile || '/pt/' || v_photo || '.jpg', sha256(convert_to(p_name, 'UTF8')), 1080, 1350,
          'image/jpeg', 'approved');
  PERFORM private.meet_refresh_profile(v_profile);
  INSERT INTO public.meet_subscriptions (user_id, entitlement, gives_access) VALUES (v_user, 'premium', true);
  INSERT INTO ids VALUES (p_name, v_profile, v_user);
END $fn$;
-- What a call answers when p_name makes it, without the app: its result, or the error and its detail.
CREATE FUNCTION pg_temp.says(p_name text, p_sql text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_sql text := replace(p_sql, '$key', quote_literal('key-183-' || lpad(nextval('keys')::text, 12, '0')));
  v_state text; v_msg text; v_detail text; v_out text;
BEGIN
  PERFORM set_config('request.jwt.claims', jsonb_build_object(
    'sub', pg_temp.uid(p_name), 'role', 'authenticated', 'aal', 'aal2', 'amr', jsonb_build_array(
      jsonb_build_object('method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text, true);
  PERFORM set_config('role', 'authenticated', true);
  BEGIN
    EXECUTE v_sql INTO v_out;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_detail = PG_EXCEPTION_DETAIL;
    v_out := btrim(v_state || ' ' || v_msg || ' ' || coalesce(v_detail, ''));
  END;
  PERFORM set_config('role', 'none', true);
  RETURN coalesce(nullif(v_out, ''), 'nothing');
END $fn$;
-- Half past six in the evening in Lagos, so many days from now.
CREATE FUNCTION pg_temp.evening(p_days integer) RETURNS timestamptz LANGUAGE sql AS $fn$
  SELECT (date_trunc('day', now() AT TIME ZONE 'Africa/Lagos') + make_interval(days => p_days)
          + interval '18 hours 30 minutes') AT TIME ZONE 'Africa/Lagos';
$fn$;
CREATE FUNCTION pg_temp.create_post(p_author text, p_note text, p_place text DEFAULT 'Freedom Park, Hospital Road')
RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.says(p_author, format('SELECT public.meet_create_tag_along($key, %L, %L, 6.4487, 3.3963, %L, %L, %L)',
    'cinema', p_place, pg_temp.evening(3), pg_temp.evening(3) + interval '3 hours', p_note));
$fn$;
-- A post, and somebody who asks to come along, by name.
CREATE FUNCTION pg_temp.post(p_name text, p_author text, p_note text DEFAULT 'Live music in the park.')
RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO ids SELECT p_name, (pg_temp.create_post(p_author, p_note)::jsonb ->> 'tag_along_id')::uuid;
$fn$;
CREATE FUNCTION pg_temp.ask(p_name text, p_post text, p_note text DEFAULT NULL) RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.says(p_name, format('SELECT public.meet_ask_tag_along($key, %L, %L)', pg_temp.id(p_post), p_note));
$fn$;
CREATE FUNCTION pg_temp.asks(p_name text, p_post text, p_note text DEFAULT NULL) RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO ids SELECT p_name || ' ' || p_post, (pg_temp.ask(p_name, p_post, p_note)::jsonb ->> 'request_id')::uuid;
$fn$;
CREATE FUNCTION pg_temp.answers(p_author text, p_request text, p_yes boolean) RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.says(p_author, format('SELECT public.meet_respond_tag_along_request($key, %L, %L)', pg_temp.id(p_request), p_yes));
$fn$;
CREATE FUNCTION pg_temp.withdraws(p_name text, p_request text) RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.says(p_name, format('SELECT public.meet_withdraw_tag_along_request($key, %L)', pg_temp.id(p_request)));
$fn$;
CREATE FUNCTION pg_temp.reads(p_name text, p_post text) RETURNS jsonb LANGUAGE sql AS $fn$
  SELECT CASE WHEN x.a LIKE '{%' THEN x.a::jsonb ELSE to_jsonb(x.a) END
  FROM (SELECT pg_temp.says(p_name, format('SELECT public.meet_get_tag_along(%L)', pg_temp.id(p_post))) AS a) x;
$fn$;
-- Everything somebody is told that has to do with a post: its page, the page with their own ones and
-- with what they asked for, and the number on the card.
CREATE FUNCTION pg_temp.everything(p_name text, p_post text) RETURNS jsonb LANGUAGE sql AS $fn$
  SELECT jsonb_build_object('page', pg_temp.reads(p_name, p_post), 'mine', pg_temp.says(p_name, 'SELECT public.meet_my_tag_alongs()')::jsonb,
    'number', pg_temp.says(p_name, 'SELECT public.meet_get_state()')::jsonb #> '{unread,tag_along}');
$fn$;
-- Who has asked, by name: everything here happens at one moment, so "the oldest first" says nothing.
CREATE FUNCTION pg_temp.asked_by(p_author text, p_post text) RETURNS text[] LANGUAGE sql AS $fn$
  SELECT coalesce(array_agg(e.x #>> '{person,first_name}' ORDER BY e.x #>> '{person,first_name}'), '{}')
  FROM jsonb_array_elements(pg_temp.reads(p_author, p_post) -> 'requests') e (x);
$fn$;
CREATE FUNCTION pg_temp.sees_photo(p_name text, p_other text) RETURNS boolean LANGUAGE plpgsql AS $fn$
BEGIN
  PERFORM set_config('request.jwt.claims', json_build_object('sub', pg_temp.uid(p_name), 'role', 'authenticated')::text, true);
  RETURN (SELECT private.meet_media_visible_to(ph.thumb_path, pg_temp.uid(p_name)) FROM public.meet_photos ph WHERE ph.profile_id = pg_temp.id(p_other));
END $fn$;
CREATE FUNCTION pg_temp.listed(p_name text) RETURNS text[] LANGUAGE sql AS $fn$
  SELECT array_agg(i.name ORDER BY i.name) FROM ids i WHERE i.id::text IN (
    SELECT l ->> 'tag_along_id' FROM jsonb_array_elements(coalesce(nullif(pg_temp.says(p_name,
      'SELECT jsonb_agg(l) FROM public.meet_tag_alongs(50) l'), 'nothing'), '[]')::jsonb) l);
$fn$;
CREATE FUNCTION pg_temp.report(p_name text, p_what text, p_reason text, p_block boolean DEFAULT false)
RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.says(p_name, format('SELECT public.meet_report($key, %L, %L, %L, NULL, %L)', 'meet_tag_along',
    pg_temp.id(p_what), p_reason, p_block));
$fn$;
CREATE FUNCTION pg_temp.decide(p_what text, p_uphold boolean) RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.says('mod', format('SELECT public.admin_meet_decide_case($key, %L, %L, NULL)',
    (SELECT c.id FROM public.moderation_cases c WHERE c.subject_id = pg_temp.id(p_what)::text AND c.status = 'open'), p_uphold))::jsonb ->> 'status';
$fn$;
CREATE FUNCTION pg_temp.notices(p_name text) RETURNS text[] LANGUAGE sql AS $fn$
  SELECT array_agg(replace(replace(n.title_key || CASE WHEN n.title_key LIKE '%review%' THEN ' ' || split_part(n.body_key, '.', 4) ELSE '' END,
                           'notification.meet.', ''), '.title', '') ORDER BY n.id)
  FROM public.notifications n WHERE n.user_id = pg_temp.uid(p_name);
$fn$;

SELECT pg_temp.member(m.name, m.n::integer)
FROM unnest(ARRAY['ada', 'bola', 'chi', 'dayo', 'efe', 'femi', 'gozi', 'hassan', 'ike', 'joy', 'kemi', 'lara', 'musa', 'ngozi'])
     WITH ORDINALITY m (name, n);
SELECT pg_temp.member('uche', 16);
SELECT pg_temp.member('vera', 17);
INSERT INTO ids VALUES ('mod', NULL, 'c8300021-0000-4000-8000-183183183183'), ('other mod', NULL, 'c8300022-0000-4000-8000-183183183183');
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  (pg_temp.uid('mod'), ARRAY['meet_moderator']::public.admin_role[], ARRAY['NG']::char(2)[]),
  (pg_temp.uid('other mod'), ARRAY['meet_moderator']::public.admin_role[], ARRAY['GH']::char(2)[]);

-- ---------------------------------------------------------------------------
-- The words. Everybody pays for themselves: what a ticket costs may be said, who pays whom may not.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.why(p_text text, p_country text DEFAULT 'NG', p_surface text DEFAULT 'bio') RETURNS text LANGUAGE sql AS $fn$
  SELECT private.meet_tag_along_text_refusal(p_text, p_country::char(2), p_surface);
$fn$;
SELECT is((SELECT array_agg(t) FROM unnest(ARRAY[
    'I go pay you if you follow me', 'I will pay you 20k to come with me', 'who go sponsor me', 'I need a sponsor',
    'I charge 15k per outing', 'how much you dey collect', 'my rate is 20k', 'I go dash you 10k', 'I will buy you a phone',
    'I go spoil you', 'money no be problem', 'all expenses paid', 'I will cover your transport', 'company for a fee',
    'rent me for the evening', 'drop your aza', 'You go pay me 5k', 'I dey charge 10k for one evening',
    'Looking for paid company tonight', 'How much will you pay me to come?', 'Wetin you go give me if I follow you?',
    'What''s in it for me?', 'Send me something small first', 'I''ll pay for your ticket and dinner',
    'Everything is on me, just come', 'Dinner na on me', 'I go settle you well', 'I will compensate you for your time',
    '20k for anybody wey go follow me go party', 'Available for hire this weekend', 'Looking for a generous sponsor',
    'I will give you 10k and food', 'Transport covered', 'Get paid to go out with me', 'My price is negotiable',
    'Buy me food and I will come', 'Who go buy me ticket?', 'My time is 10k per hour, come along',
    'Gift for whoever comes with me', 'I get 20k for you if you follow me', 'I go give person wey follow me 10k',
    'you can collect 5k when you come', 'I will follow you but you go drop something', 'Wetin I go gain?',
    'Only generous people please, be generous', 'I will make it worth your while', 'A reward for anyone who comes with me',
    'Pay for company', 'Come chop life, bills on me', 'I will refund your transport', 'Paid gig for tonight']) t
  WHERE pg_temp.why(t) IS DISTINCT FROM 'solicitation'), NULL,
  'money, gifts or a treat in return for company is refused, in English and in Pidgin');
SELECT is((SELECT array_agg(t) FROM unnest(ARRAY[
    'There is something in it for you', '100 dollars for 2 hours of your time', 'Let me spoil you',
    'My company is not free', 'Only serious people with money', 'I am a giver',
    'You won''t go home empty handed', 'Ready to pay any amount', 'Paying well',
    'Settle my rent and I will come', 'DM for rates', '50% upfront',
    'Bills no be problem', 'I will foot the bill', 'Logistics covered',
    'How much for one night?', 'Na money outing', 'Half payment before, balance after',
    'Come and chop my money', 'You spend nothing', 'Don''t bring money, I got you',
    'I will not let you pay', 'You don''t pay anything', 'No be small money I go give you',
    'The host is paying girls to come', '10k and I am there', 'I usually get 20k for an evening',
    'I pay per hour', 'Need a lady for a night, will compensate', 'You fit make 15k this evening just by sitting with me',
    'Combien tu prends pour une soiree', 'Ndishyura byose', 'Zan biya ki']) t
  WHERE pg_temp.why(t) IS DISTINCT FROM 'solicitation'), NULL,
  'and so is the same in a roundabout way');
SELECT is((SELECT array_agg(t) FROM unnest(ARRAY[
    'P A Y  M E 5k', 'p4y me and I will come', '$ponsor me abeg', 'I need a spons0r', 'I go paaay you',
    'Company 💰💰 needed, I need somebody 💵', 'I will p.a.y you', 'I go p@y you']) t
  WHERE pg_temp.why(t) IS NULL), NULL, 'however it is spelled');
SELECT is((SELECT array_agg(t) FROM unnest(ARRAY[
    'N20,000 for your company', 'NGN20000 for your company', 'I go give you N20k', 'I need a lady for the night, N50,000 for the night',
    '$100 for the night', '$500 for the evening', '20k for the night', '20,000 naira for the evening', '1 hour = 20k, night 50k',
    '20k an hour, 50k till morning', '20k for the right person', 'Budget 20k for a nice lady', 'I come for N20,000',
    'N20k and I am there', 'Rate: N20k', 'My r.a.te is N20k per hour', 'I will pa y you N20k', 'Sponsoring one lady to this event',
    'I will 5p0n50r you', 'I will come if you sp onsor me', 'Big tips for good company', 'Free ticket for a pretty lady',
    'RWF20,000 for your company', '20000frw for your company', 'Looking for company for a concert, 10k']) t
  WHERE pg_temp.why(t) IS DISTINCT FROM 'solicitation' OR pg_temp.why(t, 'RW') IS DISTINCT FROM 'solicitation'), NULL,
  'a sum is a sum in whatever way it is written');
SELECT is((SELECT array_agg(t) FROM unnest(ARRAY[
    'I will p/a/y you', 'I will p,a,y you', 'I will p|a|y you', 'I will p+a+y you', 'I will p:a:y you', 'I will p=a=y you', 'I will p~a~y you',
    'I will (p)(a)(y) you', E'I will p\na\ny you', U&'I will p\00B7a\00B7y you', U&'I will p\2022a\2022y you', U&'I will p\+01F31Fa\+01F31Fy you',
    U&'I will \1D18\1D00\028F you', 'I will payyou']) t
  WHERE pg_temp.why(t) IS NULL), NULL, 'and a word is a word, also with signs between its letters');
SELECT is((SELECT array_agg(t) FROM unnest(ARRAY[
    'Any aristo around?', 'Aristo wanted', 'I do runs', 'Runs girl available', 'Runs available tonight', 'Who is ready for runs?', 'I need a blesser']) t
  WHERE pg_temp.why(t) IS DISTINCT FROM 'solicitation'), NULL, 'an arrangement is refused by the names people have for it');
SELECT is((SELECT array_agg(t) FROM unnest(ARRAY[
    'Je te paie pour venir avec moi', 'Je vais te payer 10000 francs', 'Nzakwishyura', 'Mpa amafaranga nze']) t
  WHERE pg_temp.why(t, 'RW') IS NULL), NULL, 'and in French and Kinyarwanda');
SELECT is((SELECT array_agg(t) FROM unnest(ARRAY[
    'everybody pays for their own ticket', 'tickets cost 5,000 at the gate', 'I already paid for my ticket',
    'we each pay our own way', 'gate fee na 2k', 'dem dey collect 2k for gate', 'how much is the ticket',
    'bring 3k for the boat', 'I will pay for my own food', 'nobody pays anybody for their company',
    'morning runs at the stadium', 'generous portions', 'the event sponsors give out shirts',
    'bring a gift for the couple', 'I charge my phone there', 'bring me your phone charger',
    'Everybody go pay for im own ticket', 'No money involved, just good company', 'I no dey pay anybody for company',
    'Nobody pays, we just walk', 'Let us split the bill', 'Entry is 3,000 for everyone',
    'Who wan go cinema on Friday?', 'I dey go Shoprite on Saturday, who wan follow?', 'Bowling is 3k per game, we each pay our own',
    'I will be wearing a red cap', 'Arrange your own transport and meet me there', 'It costs about 4,500 for food',
    'I need company for my cousin''s wedding party', 'Boat ride costs 10k, each person pays', 'No sponsor, no gift, just friends',
    'I will show you around', 'You buy your ticket online, it is 2k', 'My budget is small so we go somewhere cheap',
    'Bring cash, they do not take cards', 'You need cash at the gate', 'On me you can count',
    'Je cherche quelqu''un pour aller au cinema', 'Chacun paie son billet', 'The ticket includes food and drinks',
    'Buy 2 get 1 free on tickets', 'There will be gifts for kids', 'My company gives free tickets to staff',
    'We can share a taxi', 'We will buy drinks and share the cost', 'Ladies enter free, guys pay 2k',
    'I want to buy a gift for a friend', 'Looking for company for a boat cruise, 25k per person', 'The quiz winner gets 50k',
    'I need company, not money', 'Bring change for the bus', 'I no get money for expensive place',
    'First come, first served at the gate', 'My treat is ice cream after a long walk', 'Take care of your bags',
    'He pays for his own ticket', 'They give a gift bag at the entrance', 'I am offering a spare seat']) t
  WHERE pg_temp.why(t) IS NOT NULL OR private.meet_screen_text(t, 'NG', 'reach_note') ->> 'action' <> 'allow'), NULL,
  'what a place costs, and who pays for themselves, may be said in a post and in a request');
SELECT is((SELECT array_agg(t) FROM unnest(ARRAY[
    'Nobody is paying for anybody', 'Nobody is paid here', 'Don''t expect me to pay for you',
    'I will not ask you for money', 'This is not a paid outing', 'Never send money to anybody',
    'You will need about 5k for the day', 'Bring enough money with you', 'Pay as you enter',
    'We pay the driver when we get there', 'It is a paid class, 3k for one session', 'Aso ebi costs 15k if you want it',
    'I can pay you back by transfer', 'It''s a potluck, bring something small', 'I pay mine, you pay yours',
    'Small money fit do, food is cheap there', 'Join me for a 10k on Saturday', 'I get paid on Fridays so weekend is best',
    'I want to spend the day with friends', 'Board games at the cafe, they charge 2k for the whole day', 'I get a staff discount, so it is 1k for you and 1k for me',
    'Look at the prices before you say yes, I don''t want surprises', 'Bring some cash because the network is bad there', 'I sell shoes at the market on Saturdays, keep me company at my stand',
    'I am not free on Friday', 'Make sure your ticket is paid before Friday', 'God bless you',
    'I need to change money first and then we go']) t
  WHERE pg_temp.why(t) IS NOT NULL OR private.meet_screen_text(t, 'NG', 'reach_note') ->> 'action' <> 'allow'), NULL,
  'so may that nobody is paid, and what to bring');
SELECT is((SELECT array_agg(t) FROM unnest(ARRAY[
    'Crossover night service at my church', 'A film with a happy ending', 'I''m on paid leave this week', 'We raise money for the orphanage',
    'I am a generous person with my time', 'A 10k run along the beach on Saturday', 'We watch it on a 4k screen', 'NBA 2k at my cousin''s place',
    'There will be about 200 people', 'It''s 5k', 'The price is 5k', 'Viewing centre is 300 naira', 'Table for four is 20k, we split it',
    'I go jogging, morning runs by the lagoon', 'The pay point is next to the gate', 'A rich history, the museum is worth a visit',
    'Spa day, then dinner', 'Full moon party at the beach']) t
  WHERE pg_temp.why(t) IS NOT NULL OR private.meet_screen_text(t, 'NG', 'reach_note') ->> 'action' <> 'allow'), NULL,
  'and so may a sentence that only has a word or a number in common with them');
-- Three hundred characters can be a hundred and fifty clauses. The same work for each of them would keep
-- the server busy, so the text is asked as a whole first. Measured against a sentence, not in time.
CREATE FUNCTION pg_temp.takes(p_text text) RETURNS interval LANGUAGE plpgsql AS $fn$
DECLARE
  v_from timestamptz;
  v_best interval;
BEGIN
  FOR i IN 1..5 LOOP
    v_from := clock_timestamp();
    PERFORM private.meet_paid_company(p_text);
    v_best := least(v_best, clock_timestamp() - v_from);
  END LOOP;
  RETURN v_best;
END $fn$;
SELECT cmp_ok((SELECT max(pg_temp.takes(t)) FROM unnest(ARRAY[repeat('a?', 150), repeat('a.', 150), repeat('i.e.g.', 50), repeat('a?', 146) || 'pay 0']) t),
  '<', 15 * pg_temp.takes('I would like to see the new film on Friday evening. Everybody pays for their own ticket.'),
  'and the strangest text takes no longer to read than a page of sentences');
-- An age, and what only looks like one.
SELECT is((SELECT array_agg(t) FROM unnest(ARRAY[
    'I am 16 years old', 'I''m 15', 'im 15 and I love films', 'I am 16 yrs old', 'I''m in jss3', 'Im 15, 5 mins from there',
    'im 15 mins away and im 16', 'my mum won''t let me', 'I''m 17. Street food and cinema', 'I''m 16, stop asking',
    'I''m 17! Hours of fun', E'I''m 16\nKm 5 is where we meet']) t
  WHERE private.meet_says_under_18(t, 'NG') = '{}'), NULL, 'somebody who writes that they are under 18 is noticed');
SELECT is((SELECT array_agg(t) FROM unnest(ARRAY[
    'I''m 15 mins from there', 'I''m 12 km away', 'im 10 minutes early', 'I''m 14 streets from the stadium',
    'I''m 17 stops away by bus', 'I am 16 minutes away', 'I''m 13 hours into this book', 'I am 25 years old',
    'I''m 15mins away', 'I''m 15-20 mins away', 'I''m 12 or 15 minutes from the gate', 'I am 10 minutes away', 'I am 15 km from there',
    'I was 16 when I first saw it', 'My son is 12 and he loves films', 'They let in everybody above 16']) t
  WHERE private.meet_says_under_18(t, 'NG') <> '{}'), NULL, 'a way, a wait or somebody else''s age is not their own');
-- In two halves, so that a search for the word finds only the rule that refuses it.
SELECT is(ARRAY[pg_temp.why('I am an ' || 'esc' || 'ort for the evening'), pg_temp.why('Esc' || 'ort me to a party'),
                pg_temp.why('Esc' || 'ort lounge', 'NG', 'place'), private.meet_screen_text('looking for an ' || 'esc' || 'ort', 'NG', 'reach_note') ->> 'category'],
  array_fill('sexual'::text, ARRAY[4]), 'one of Meet''s own rules reaches every field here as well');

-- ---------------------------------------------------------------------------
-- A place has an address, and an address is full of numbers.
-- ---------------------------------------------------------------------------
SELECT is((SELECT array_agg(t) FROM unnest(ARRAY[
    'Ikeja City Mall, Obafemi Awolowo Way, Alausa, Ikeja 100271, Lagos, Nigeria', 'The Place @ Lekki',
    'Plot 1412, Block 7, 23 Road, Festac Town, Lagos 102102', 'Plot 1412, Block 17, Phase 2, Abuja 900108',
    'Plot 4 Block 97, Adebayo Doherty Road, off Admiralty Way, Lekki Phase 1 105102', 'Zone 14 900108, Wuse',
    'Shop 12-14, Palms Shopping Mall, 1 BIS Way, Lekki', 'Nike Art Gallery, 2 Elegushi Beach Rd, Lekki - Epe Expy, 3rd roundabout 106104',
    'Km 19 Lekki-Epe Expressway, Lekki 105102, Lagos', 'Tafawa Balewa Square, 45/57 Massey Bamgboshe St',
    'Kigali Convention Centre, KG 2 Roundabout, Kigali', 'Inema Art Center, KG 563 St, Kigali', 'KN 3 Ave, Kiyovu',
    'House 7, Block 3, Flat 2, 1004 Estate, Victoria Island 101241', 'Pay Less Supermarket, Surulere',
    'Cash and Carry Superstore, Ikeja', 'Gift shop at the museum', 'Sponsors Pavilion, Trade Fair Complex',
    'Friends Lounge and Bar', 'The Money Museum', 'Payment Point, Allen Avenue', 'Aristo Lounge, Ikeja', '6.4281, 3.4219']) t
  WHERE pg_temp.why(t, 'NG', 'place') IS NOT NULL OR pg_temp.why(t, 'RW', 'place') IS NOT NULL), NULL, 'real addresses may be named');
SELECT is((SELECT array_agg(t) FROM unnest(ARRAY[
    'Call 0803 123 4567', '0803-123-4567', 'Shop 08031234567', '0788 123 456 the red house', '788 123 456',
    '0803 and 123 and 4567', '0788 or 123 or 456', 'zero eight zero three one two three four five six seven',
    '+250 788 123 456', 'O8O3 l23 4567', 'insta ada_ade', 'ada at gmail.com', 'www.adaplace.com', 'account 0123456789']) t
  WHERE pg_temp.why(t, 'NG', 'place') IS DISTINCT FROM 'contact' OR pg_temp.why(t) IS DISTINCT FROM 'contact'), NULL,
  'a phone number, a name on another app, an address on the web and an account number may not, there or in the note');
SELECT is(pg_temp.why('Pay me 5k, Plot 1412, Block 7, 23 Road', 'NG', 'place'), 'solicitation', 'and an address is no way to write the rest');

-- ---------------------------------------------------------------------------
-- The same, asked of the server without the app. Nothing of a refused text is kept, and it may be
-- written again. What every chat of Meet refuses counts against its writer as it does there, in a post
-- as in a request; what only this feature refuses never does, in neither.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.blocked(p_field text, p_reason text, p_until timestamptz DEFAULT NULL) RETURNS text LANGUAGE sql AS $fn$
  SELECT (jsonb_build_object('status', 'blocked', 'reason', p_reason, 'restricted_until', p_until)
          || CASE WHEN p_field IS NULL THEN '{"request_id": null}'::jsonb ELSE jsonb_build_object('tag_along_id', NULL, 'field', p_field) END)::text;
$fn$;
CREATE FUNCTION pg_temp.strikes(p_name text) RETURNS text LANGUAGE sql AS $fn$
  SELECT coalesce((SELECT string_agg(e.kind || ' ' || e.surface, ', ' ORDER BY e.id) FROM public.meet_safety_events e WHERE e.user_id = pg_temp.uid(p_name)), 'none') || '; '
      || coalesce((SELECT string_agg(r.scope, ', ' ORDER BY r.scope) FROM public.meet_restrictions r WHERE r.user_id = pg_temp.uid(p_name)), 'free');
$fn$;
SELECT is(ARRAY(SELECT pg_temp.create_post('ada', n) FROM unnest(ARRAY['I will pay you 20k to come with me', 'I will pay for your ticket',
                  'Only serious people with money', 'We can share some cocaine there']) n),
  ARRAY[pg_temp.blocked('note', 'solicitation'), pg_temp.blocked('note', 'solicitation'), pg_temp.blocked('note', 'solicitation'),
        pg_temp.blocked('note', 'not_allowed')], 'a post that breaks a rule is refused, and the field is named');
SELECT is(pg_temp.strikes('ada'), 'none; free', 'talk of money is not held against anybody, however often');
SELECT is(ARRAY[pg_temp.create_post('uche', 'My number is 0803 123 4567'), pg_temp.create_post('uche', 'Live music', 'Call 0803 123 4567')],
  ARRAY[pg_temp.blocked('note', 'contact'), pg_temp.blocked('place_name', 'contact')], 'a phone number has no place in a post either');
SELECT is(pg_temp.strikes('uche'), 'contact_blocked reach_note, contact_blocked reach_note; free', 'and counts as it does in every chat');
SELECT is(pg_temp.create_post('uche', 'Pay me 5k first', 'Call 0803 123 4567'),
  pg_temp.blocked('place_name', 'contact', now() + interval '24 hours'), 'the third in a day stops messages, new chats and this');
SELECT is(pg_temp.strikes('uche'), 'contact_blocked reach_note, contact_blocked reach_note, contact_blocked reach_note, restricted reach_note; messages, new_conversations',
  'two fields that both break a rule count once');
SELECT is(pg_temp.create_post('uche', 'Live music'), 'P0001 ERR_MEET_RESTRICTED', 'and then it is refused before anything is read');
SELECT is((SELECT array_agg(pg_temp.says('vera', format($$SELECT public.meet_create_tag_along('key-183-one-post', 'cinema', 'Freedom Park', 6.4487, 3.3963, %L, %L, 'call me on 0803 123 4567')$$,
             pg_temp.evening(3), pg_temp.evening(4)))) FROM generate_series(1, 2)),
  array_fill(pg_temp.blocked('note', 'contact'), ARRAY[2]), 'the same post sent twice has one answer');
SELECT is(pg_temp.strikes('vera'), 'contact_blocked reach_note; free', 'and counts once');
SELECT is((SELECT count(*)::integer FROM public.meet_tag_alongs), 0, 'nothing of any of them is kept');
SELECT is(pg_temp.create_post('ada', 'Live music', 'Plot 1412, Block 7, 23 Road, Festac Town, Lagos 102102')::jsonb ->> 'status', 'posted', 'an address full of numbers');
SELECT is(pg_temp.strikes('ada'), 'none; free', 'is not taken for a phone number');
SELECT pg_temp.post('park', 'ada', 'Live music, everybody pays for their own ticket.');
SELECT is(pg_temp.listed('bola'), ARRAY['park'], 'a post that says who pays for what is everybody''s to read');

-- Talk of money may be kindly meant: it is not sent, and it never counts, however often.
SELECT is(ARRAY(SELECT pg_temp.ask('bola', 'park', n) FROM unnest(ARRAY['I will pay for your ticket', 'Only serious people with money',
                  '10k and I am there', 'I will come, my rate is 20k']) n)
            || ARRAY[(SELECT count(*)::text FROM public.meet_safety_events e WHERE e.user_id = pg_temp.uid('bola')),
                     (SELECT count(*)::text FROM public.meet_restrictions r WHERE r.user_id = pg_temp.uid('bola')),
                     (SELECT count(*)::text FROM public.moderation_cases), (SELECT count(*)::text FROM public.meet_tag_along_requests)],
  array_fill('{"reason": "solicitation", "status": "blocked", "request_id": null, "restricted_until": null}'::text, ARRAY[4]) || ARRAY['0', '0', '0', '0'],
  'talk of money that only this feature refuses is not sent, and is not held against anybody');
SELECT is(pg_temp.ask('bola', 'park', 'We can share some cocaine there'), pg_temp.blocked(NULL, 'not_allowed'), 'what the errands may not hold may not stand here either');
SELECT is(pg_temp.ask('bola', 'park', 'Pay me 5k first'),
  '{"reason": "solicitation", "status": "blocked", "request_id": null, "restricted_until": null}', 'what is refused in every chat has the same answer');
SELECT is(ARRAY[(SELECT count(*)::text FROM public.meet_tag_along_requests), array_length(pg_temp.notices('ada'), 1)::text,
                (SELECT string_agg(e.kind || ' ' || e.surface, ',') FROM public.meet_safety_events e WHERE e.user_id = pg_temp.uid('bola'))],
  ARRAY['0', NULL, 'solicitation_blocked reach_note'], 'nobody receives it, and it counts once, as it does there');
SELECT is(ARRAY[pg_temp.says('bola', format($$SELECT public.meet_ask_tag_along('key-183-the-same-key', %L, 'call me on 0803 123 4567')$$, pg_temp.id('park'))),
                pg_temp.says('bola', format($$SELECT public.meet_ask_tag_along('key-183-the-same-key', %L, 'call me on 0803 123 4567')$$, pg_temp.id('park')))],
  array_fill('{"reason": "contact", "status": "blocked", "request_id": null, "restricted_until": null}'::text, ARRAY[2]),
  'the same request sent twice has one answer');
SELECT is((SELECT count(*)::integer FROM public.meet_safety_events e WHERE e.user_id = pg_temp.uid('bola')), 2, 'and counts once');
SELECT is((pg_temp.ask('bola', 'park', 'I will pay you 10k, my number is 0803 123 4567')::jsonb ->> 'restricted_until')::timestamptz,
  now() + interval '24 hours', 'the third in a day stops messages, new chats and this');
SELECT is((SELECT count(*)::integer FROM public.meet_safety_events e WHERE e.user_id = pg_temp.uid('bola')
             AND e.kind IN ('contact_blocked', 'solicitation_blocked')), 3, 'a text that breaks two rules counts once as well');
SELECT is(ARRAY[pg_temp.ask('bola', 'park'), pg_temp.create_post('bola', 'Live music')],
  array_fill('P0001 ERR_MEET_RESTRICTED'::text, ARRAY[2]), 'then neither asking nor posting is open');
SELECT is(pg_temp.listed('bola'), ARRAY['park'], 'reading is');

-- How many texts somebody may have read in a day, refused ones included. Nobody else waits for them: a
-- text that is refused never holds the post it was written for.
SELECT pg_temp.post('quiet', 'ada', 'A quiet evening.');
SELECT is(pg_temp.ask('vera', 'quiet', 'I will pay for your ticket'), pg_temp.blocked(NULL, 'solicitation'), 'a text is refused');
SELECT is((SELECT p.xmax::text FROM public.meet_tag_alongs p WHERE p.id = pg_temp.id('quiet')), '0', 'and the post was never locked for it');
UPDATE public.remote_config SET value = value || '{"texts_per_day": 4}' WHERE key = 'meet.tag_along' AND country_code IS NULL;
SELECT is(ARRAY[pg_temp.create_post('vera', 'I will pay for your ticket'), pg_temp.ask('vera', 'quiet', 'I will pay for your ticket'),
                pg_temp.ask('vera', 'quiet', 'Hello Ada'), pg_temp.create_post('vera', 'Live music'), pg_temp.ask('vera', 'quiet')::jsonb ->> 'status'],
  ARRAY[pg_temp.blocked('note', 'solicitation'), pg_temp.blocked(NULL, 'solicitation'), 'P0001 ERR_RATE_LIMITED', 'P0001 ERR_RATE_LIMITED', 'sent'],
  'after so many the next one is not read, in a post or in a request, and asking without a word is still open');
UPDATE public.remote_config SET value = value || '{"texts_per_day": 1000}' WHERE key = 'meet.tag_along' AND country_code IS NULL;
UPDATE public.meet_tag_alongs SET status = 'cancelled', cancelled_at = now() WHERE id = pg_temp.id('quiet');

-- ---------------------------------------------------------------------------
-- Somebody who writes that they are under 18. The post waits for a person, and so does everything
-- else about them, as when they had written it in their profile. They get the answer everybody gets.
-- ---------------------------------------------------------------------------
SELECT matches(pg_temp.create_post('chi', 'I am in ss2 and I want to see this film'),
  '^\{"field": null, "reason": null, "status": "posted", "tag_along_id": "[0-9a-f-]{36}", "restricted_until": null\}$', 'the answer is the one everybody gets');
INSERT INTO ids SELECT 'young', p.id FROM public.meet_tag_alongs p WHERE p.profile_id = pg_temp.id('chi');
SELECT is((SELECT ARRAY[p.status, p.moderation, mp.hold_reason] FROM public.meet_tag_alongs p
           JOIN public.meet_profiles mp ON mp.id = p.profile_id WHERE p.id = pg_temp.id('young')),
  ARRAY['open', 'held', 'underage_report'], 'the post and its writer wait for a person');
SELECT is(ARRAY[pg_temp.listed('dayo')::text, pg_temp.reads('dayo', 'young') #>> '{}', pg_temp.reads('chi', 'young') ->> 'hidden_because'],
  ARRAY['{park}', 'P0001 ERR_MEET_TAG_ALONG_NOT_FOUND', 'review'], 'nobody meets it, and its writer reads that it is being looked at');
SELECT is((SELECT c.labels FROM public.moderation_cases c WHERE c.subject_id = pg_temp.id('young')::text),
  '[{"review": "text", "surface": "tag_along", "category": "underage", "rule_keys": ["school_class"]},
    {"snapshot": {"kind": "tag_along", "title": "cinema", "text": "I am in ss2 and I want to see this film", "place_name": "Freedom Park, Hospital Road"}}]'::jsonb,
  'the case keeps the words');
CREATE FUNCTION pg_temp.queue(p_staff text, p_kind text DEFAULT 'meet_tag_along') RETURNS jsonb LANGUAGE sql AS $fn$
  SELECT coalesce(nullif(pg_temp.says(p_staff, format(
    'SELECT jsonb_agg(to_jsonb(q) ORDER BY q.priority, q.subject_id) FROM public.admin_meet_moderation_queue(%L) q', p_kind)), 'nothing'), '[]')::jsonb;
$fn$;
INSERT INTO got SELECT 'young case', pg_temp.queue('mod') -> 0;
SELECT is((SELECT (val -> 'content') - 'starts_at' - 'ends_at' - 'posted_at' FROM got WHERE name = 'young case'),
  '{"kind": "tag_along", "title": "cinema", "text": "I am in ss2 and I want to see this film",
    "place_name": "Freedom Park, Hospital Road", "city_code": "lagos", "status": "open", "moderation": "held"}'::jsonb,
  'staff read the post');
SELECT is((SELECT val -> 'priority' FROM got WHERE name = 'young case'), '1'::jsonb, 'first in the queue');
SELECT is((SELECT array_agg(pg_temp.says(n, format('SELECT count(*) FROM public.moderation_cases c WHERE c.subject_id = %L', pg_temp.id('young'))) ORDER BY o)
           FROM unnest(ARRAY['chi', 'dayo', 'mod', 'other mod']) WITH ORDINALITY u (n, o)), ARRAY['0', '0', '1', '0'],
  'the table of cases shows it to the staff of the country alone, not to the person it is about');
SELECT is(ARRAY[jsonb_array_length(pg_temp.queue('mod', 'meet_photo')), jsonb_array_length(pg_temp.queue('other mod'))], ARRAY[0, 0],
  'under its own kind, and only for the staff of the country');
SELECT is(pg_temp.says('mod', $$SELECT count(*) FROM public.admin_meet_moderation_queue('meet_something')$$), '22023 ERR_INVALID_ARGUMENT',
  'an unknown kind is refused as before');
SELECT is(pg_temp.decide('young', false), 'overturned', 'a person reads it: a teacher');
SELECT is((SELECT ARRAY[p.status, p.moderation, coalesce(mp.hold_reason, 'free')] FROM public.meet_tag_alongs p
           JOIN public.meet_profiles mp ON mp.id = p.profile_id WHERE p.id = pg_temp.id('young')),
  ARRAY['open', 'clean', 'free'], 'both are let through');
SELECT is(ARRAY[pg_temp.listed('dayo')::text, pg_temp.reads('chi', 'young') ->> 'hidden_because', pg_temp.notices('chi')::text],
  ARRAY['{park,young}', NULL, '{"review overturned"}'], 'the post is shown, and its writer is told');

SELECT is(pg_temp.create_post('dayo', 'My mum wont let me go alone')::jsonb ->> 'status', 'posted', 'another one');
INSERT INTO ids SELECT 'younger', p.id FROM public.meet_tag_alongs p WHERE p.profile_id = pg_temp.id('dayo');
SELECT is(pg_temp.decide('younger', true), 'upheld', 'which a person takes down');
SELECT is((SELECT ARRAY[p.status, p.moderation] FROM public.meet_tag_alongs p WHERE p.id = pg_temp.id('younger')), ARRAY['cancelled', 'removed'],
  'it stays down');
SELECT is(pg_temp.notices('dayo'), ARRAY['review upheld'], 'and its writer is told');
SELECT is(pg_temp.create_post('dayo', 'I am in ss3, I will pay you 20k to come with me')::jsonb ->> 'status', 'posted', 'words of both kinds');
INSERT INTO ids SELECT 'both', p.id FROM public.meet_tag_alongs p WHERE p.profile_id = pg_temp.id('dayo') AND p.status = 'open';
SELECT is((SELECT c.labels -> 2 FROM public.moderation_cases c WHERE c.subject_id = pg_temp.id('both')::text),
  '{"also_refused": "solicitation"}'::jsonb, 'the age is looked at first, and the rest is not forgotten');
SELECT is(pg_temp.decide('both', false), 'overturned', 'a grown-up after all');
SELECT is((SELECT ARRAY[p.status, p.moderation, coalesce(mp.hold_reason, 'free')] FROM public.meet_tag_alongs p
           JOIN public.meet_profiles mp ON mp.id = p.profile_id WHERE p.id = pg_temp.id('both')),
  ARRAY['cancelled', 'removed', 'free'], 'who is free again, and whose post still says what no post may');
-- It may stand in any field: in the name of the place, or in what somebody writes when they ask to come.
SELECT is(pg_temp.create_post('dayo', NULL, 'Freedom Park, I am 16 years old')::jsonb ->> 'status', 'posted', 'an age beside the place');
INSERT INTO ids SELECT 'beside', p.id FROM public.meet_tag_alongs p WHERE p.profile_id = pg_temp.id('dayo') AND p.status = 'open';
SELECT is((SELECT jsonb_build_array(p.moderation, mp.hold_reason, c.labels #> '{0,rule_keys}', c.labels #> '{1,snapshot}') FROM public.meet_tag_alongs p
           JOIN public.meet_profiles mp ON mp.id = p.profile_id JOIN public.moderation_cases c ON c.subject_id = p.id::text WHERE p.id = pg_temp.id('beside')),
  '["held", "underage_report", ["written_minor_age"],
    {"kind": "tag_along", "title": "cinema", "text": null, "place_name": "Freedom Park, I am 16 years old"}]'::jsonb, 'waits for a person like one in the note');
SELECT is(pg_temp.decide('beside', true), 'upheld', 'who takes it down');
UPDATE public.meet_profiles SET hold_reason = NULL, hold_at = NULL WHERE id = pg_temp.id('dayo');
SELECT is(pg_temp.create_post('chi', 'I teach there', 'Government Secondary School, Surulere')::jsonb ->> 'status', 'posted', 'a school can be a place to go to');
SELECT is((SELECT array_agg(p.moderation || ' ' || coalesce(mp.hold_reason, 'free')) FROM public.meet_tag_alongs p JOIN public.meet_profiles mp ON mp.id = p.profile_id
           WHERE p.profile_id = pg_temp.id('chi') AND p.place_name LIKE 'Government%'), ARRAY['clean free'], 'and says nothing about anybody''s age');
DELETE FROM public.notifications;
SELECT is(pg_temp.ask('dayo', 'park', 'I am 16 years old and I am in ss2, I love films')::jsonb - 'request_id', '{"reason": null, "status": "sent", "restricted_until": null}'::jsonb,
  'an age in a request: the answer is the one everybody gets');
INSERT INTO ids SELECT 'dayo park', r.id FROM public.meet_tag_along_requests r WHERE r.from_profile_id = pg_temp.id('dayo');
SELECT is((SELECT ARRAY[r.status, mp.hold_reason] FROM public.meet_tag_along_requests r JOIN public.meet_profiles mp ON mp.id = r.from_profile_id WHERE r.id = pg_temp.id('dayo park')),
  ARRAY['pending', 'underage_report'], 'the writer waits for a person');
SELECT is(ARRAY[pg_temp.asked_by('ada', 'park')::text, pg_temp.notices('ada')::text, pg_temp.reads('dayo', 'park') #>> '{my_request,status}'],
  ARRAY['{}', NULL, 'waiting'], 'the author does not meet them, and they wait like everybody else');
SELECT is((pg_temp.queue('mod') -> 0) #- '{content,posted_at}' -> 'content',
  '{"kind": "tag_along_request", "title": "cinema", "text": "I am 16 years old and I am in ss2, I love films", "status": "pending"}'::jsonb, 'staff read the words first');
SELECT is((SELECT c.labels FROM public.moderation_cases c WHERE c.subject_id = pg_temp.id('dayo park')::text),
  '[{"review": "text", "surface": "tag_along", "category": "underage", "rule_keys": ["school_class", "written_minor_age"]},
    {"snapshot": {"kind": "tag_along_request", "title": "cinema", "text": "I am 16 years old and I am in ss2, I love films"}}]'::jsonb, 'and the case keeps them');
SELECT is(pg_temp.decide('dayo park', false), 'overturned', 'a joke of a grown-up');
SELECT is(ARRAY[pg_temp.asked_by('ada', 'park')::text, pg_temp.notices('dayo')::text, pg_temp.strikes('dayo')], ARRAY['{Dayo}', '{"review overturned"}', 'none; free'],
  'the request is with the author now, and its writer is told');

-- ---------------------------------------------------------------------------
-- Reports. What somebody reads for company is the reason that hides a post at once; its author, and
-- whoever is coming already, notice nothing, and the person who reported learns nothing either.
-- ---------------------------------------------------------------------------
SELECT pg_temp.post('film', 'efe', 'A film and then home.');
SELECT pg_temp.asks('femi', 'film', 'I like films too');
SELECT pg_temp.asks('gozi', 'film'), pg_temp.asks('joy', 'film'), pg_temp.asks('lara', 'film'), pg_temp.asks('ngozi', 'film');
SELECT is(pg_temp.withdraws('joy', 'joy film')::jsonb ->> 'status', 'withdrawn', 'one of them changes their mind');
UPDATE public.meet_tag_along_requests SET created_at = now() - interval '1 hour' WHERE id = pg_temp.id('lara film');
SELECT is(ARRAY[(SELECT r.id FROM public.meet_tag_alongs p, private.meet_tag_along_waiting(p, 1) r WHERE p.id = pg_temp.id('film'))::text,
                pg_temp.reads('efe', 'film') #>> '{requests,0,person,first_name}'], ARRAY[pg_temp.id('lara film')::text, 'Lara'],
  'whoever has waited longest comes first, also when there is no room for everybody');
INSERT INTO got SELECT 'film before', pg_temp.everything('efe', 'film');
SELECT is((SELECT ARRAY[jsonb_array_length(val #> '{page,requests}'), jsonb_array_length(val #> '{mine,mine,0,requests}'), (val ->> 'number')::integer]
           FROM got WHERE name = 'film before'), ARRAY[4, 4, 4], 'four people wait for an answer');
SELECT ok('film' = ANY (pg_temp.listed('hassan')), 'a post everybody can read');
SELECT matches(pg_temp.report('hassan', 'film', 'spam'), '^\{"report_id": "[0-9a-f-]{36}"\}$', 'is reported for something small');
SELECT ok('film' = ANY (pg_temp.listed('hassan')), 'and stays where it is until a person has looked');
SELECT matches(pg_temp.report('ike', 'film', 'asking_for_gifts'), '^\{"report_id": "[0-9a-f-]{36}"\}$', 'reported for money for company');
SELECT ok(NOT coalesce('film' = ANY (pg_temp.listed('hassan')), false), 'it is gone at once');
SELECT is(ARRAY[pg_temp.reads('hassan', 'film') #>> '{}', pg_temp.ask('hassan', 'film')],
  ARRAY['P0001 ERR_MEET_TAG_ALONG_NOT_FOUND', 'P0001 ERR_MEET_TAG_ALONG_CLOSED'], 'for somebody who had it open as well');
SELECT is(pg_temp.everything('efe', 'film'), (SELECT val FROM got WHERE name = 'film before'),
  'its author reads what they read before, to the last word: the page, the requests, their own list and the number');
SELECT is(pg_temp.notices('efe'), ARRAY['tag_along.request'], 'and hears nothing');
SELECT is(ARRAY(SELECT pg_temp.answers('efe', r, true)::jsonb - 'request_id' FROM unnest(ARRAY['lara film', 'joy film']) r),
  array_fill('{"status": "closed", "conversation_id": null}'::jsonb, ARRAY[2]),
  'a yes to one of them is answered like a yes to somebody who has just taken their request back');
SELECT is(pg_temp.answers('efe', 'ngozi film', false)::jsonb ->> 'status', 'declined', 'a no is a no');
SELECT is(pg_temp.asked_by('efe', 'film'), ARRAY['Femi', 'Gozi'], 'both are off the page, as after every answer');
SELECT is((SELECT ARRAY[v ->> 'status', v ->> 'note', v ->> 'person', v -> 'my_request' ->> 'status'] FROM pg_temp.reads('femi', 'film') v),
  ARRAY['closed', NULL, NULL, 'closed'], 'for those who asked it is no longer open, as if somebody else were going');
SELECT matches(pg_temp.report('hassan', 'film', 'sexual_content'), '^\{"report_id"', 'whoever had it open can still report it');
SELECT is((SELECT ARRAY[count(DISTINCT c.id), count(r.id)] FROM public.moderation_cases c
           JOIN public.meet_reports r ON r.case_id = c.id WHERE c.subject_id = pg_temp.id('film')::text), ARRAY[1, 3]::bigint[],
  'and all of it is one case');
SELECT is((SELECT ev.snapshot - 'starts_at' - 'ends_at' - 'posted_at' FROM public.meet_report_evidence ev
           JOIN public.meet_reports r ON r.id = ev.report_id
           WHERE r.subject_id = pg_temp.id('film')::text AND r.reason_code = 'asking_for_gifts'),
  jsonb_build_object('kind', 'tag_along', 'tag_along_id', pg_temp.id('film'), 'title', 'cinema', 'text', 'A film and then home.',
                     'place_name', 'Freedom Park, Hospital Road', 'city_code', 'lagos'),
  'a copy of the words is kept, without a name and without coordinates');

SELECT is(ARRAY[pg_temp.report('efe', 'film', 'spam'),
                pg_temp.says('ike', $$SELECT public.meet_report($key, 'meet_tag_along', gen_random_uuid()::text, 'spam', NULL, false)$$),
                pg_temp.says('ike', $$SELECT public.meet_report($key, 'meet_tag_along', 'nonsense', 'spam', NULL, false)$$)],
  ARRAY['22023 ERR_INVALID_ARGUMENT own content', 'P0001 ERR_MEET_PROFILE_NOT_FOUND', 'P0001 ERR_MEET_PROFILE_NOT_FOUND'],
  'nobody reports their own post, or one that does not exist');

-- What each decision does.
SELECT is((pg_temp.queue('mod') -> 0 -> 'content') - 'starts_at' - 'ends_at' - 'posted_at',
  '{"kind": "tag_along", "title": "cinema", "text": "A film and then home.", "place_name": "Freedom Park, Hospital Road",
    "city_code": "lagos", "status": "open", "moderation": "held"}'::jsonb, 'a person reads the post');
SELECT is(pg_temp.decide('film', false), 'overturned', 'and finds nothing wrong with it');
SELECT is(ARRAY[('film' = ANY (pg_temp.listed('hassan')))::text, pg_temp.reads('femi', 'film') -> 'my_request' ->> 'status',
                jsonb_array_length(pg_temp.reads('efe', 'film') -> 'requests')::text, pg_temp.notices('efe')::text],
  ARRAY['true', 'waiting', '2', '{tag_along.request}'], 'it is back, the requests with it, and its author never knew');
SELECT matches(pg_temp.answers('efe', 'femi film', true), '"accepted"', 'somebody is going');
SELECT matches(pg_temp.report('gozi', 'film', 'offline_safety'), '^\{"report_id"', 'a post is reported by somebody who had asked');
SELECT is((SELECT ARRAY[v ->> 'role', v ->> 'status', v -> 'place' ->> 'name', v ->> 'note'] FROM pg_temp.reads('femi', 'film') v),
  ARRAY['companion', 'filled', 'Freedom Park, Hospital Road', 'A film and then home.'], 'whoever is coming keeps the place until a person has looked');
SELECT is(pg_temp.decide('film', true), 'upheld', 'who takes it down');
SELECT is((SELECT ARRAY[p.status, p.moderation] FROM public.meet_tag_alongs p WHERE p.id = pg_temp.id('film')), ARRAY['cancelled', 'removed'],
  'then it is called off');
SELECT is(ARRAY[pg_temp.notices('femi')::text, pg_temp.notices('gozi')::text],
  ARRAY['{tag_along.accepted,tag_along.called_off}', NULL], 'whoever was coming is told, and nobody who was not');
SELECT is((SELECT ARRAY[v ->> 'role', v ->> 'status', v ->> 'place', v ->> 'note', v -> 'my_request' ->> 'status'] FROM pg_temp.reads('femi', 'film') v),
  ARRAY['asked', 'closed', NULL, NULL, 'called_off'], 'and reads neither the place nor the words any more');
SELECT is(pg_temp.notices('efe'), ARRAY['tag_along.request', 'review upheld'], 'its author is told');
SELECT is(pg_temp.report('ike', 'film', 'spam'), 'P0001 ERR_MEET_PROFILE_NOT_FOUND', 'and there is nothing left to report');
-- Except for somebody who was going, or had asked: they may have to say what happened, and the page
-- they still have answers like one that was simply called off.
SELECT matches(pg_temp.report('femi', 'film', 'threat_or_violence'), '^\{"report_id"', 'whoever was going can report it all the same');
SELECT is(pg_temp.decide('film', false), 'overturned', 'a person looks at that too');
SELECT is((SELECT ARRAY[p.status, p.moderation] FROM public.meet_tag_alongs p WHERE p.id = pg_temp.id('film')), ARRAY['cancelled', 'removed'],
  'and what was taken down stays down, whatever they decide');

-- Reporting is never behind the plan, and not over when the evening is.
SELECT pg_temp.post('late', 'efe', 'Suya and a walk.');
UPDATE public.meet_subscriptions SET gives_access = false WHERE user_id = pg_temp.uid('ike');
SELECT is(pg_temp.reads('ike', 'late') #>> '{}', 'P0001 ERR_MEET_PERK_REQUIRED tag_along', 'somebody''s plan runs out while they read a post');
SELECT matches(pg_temp.report('ike', 'late', 'other'), '^\{"report_id"', 'they can report it all the same');
UPDATE public.meet_tag_alongs SET starts_at = now() - interval '4 hours', ends_at = now() - interval '1 hour' WHERE id = pg_temp.id('late');
SELECT matches(pg_temp.report('gozi', 'late', 'threat_or_violence'), '^\{"report_id"', 'and so can others when it is over');
UPDATE public.meet_subscriptions SET gives_access = true WHERE user_id = pg_temp.uid('ike');

-- A request can be reported by the person it was sent to.
SELECT pg_temp.post('pool', 'joy', 'Swimming, 2,000 each at the gate.');
SELECT pg_temp.asks('kemi', 'pool', 'Hello, are you single?');
SELECT pg_temp.asks('lara', 'pool', 'I can swim');
SELECT is(pg_temp.report('lara', 'kemi pool', 'harassment'), 'P0001 ERR_MEET_PROFILE_NOT_FOUND', 'a request is private, also to somebody who guesses');
SELECT is(pg_temp.report('kemi', 'kemi pool', 'harassment'), '22023 ERR_INVALID_ARGUMENT own content', 'and nobody reports their own');
SELECT matches(pg_temp.report('joy', 'kemi pool', 'sexual_content'), '^\{"report_id"', 'the author it was sent to reports it');
SELECT is(ARRAY[(SELECT r.status FROM public.meet_tag_along_requests r WHERE r.id = pg_temp.id('kemi pool')),
                pg_temp.reads('kemi', 'pool') ->> 'status', pg_temp.reads('kemi', 'pool') -> 'my_request' ->> 'status', pg_temp.notices('kemi')::text],
  ARRAY['declined', 'closed', 'closed', NULL], 'it is closed, and its writer reads what anybody reads who was not chosen');
SELECT is((SELECT jsonb_agg(x -> 'note') FROM jsonb_array_elements(pg_temp.reads('joy', 'pool') -> 'requests') x), '["I can swim"]'::jsonb,
  'the other request is untouched');
SELECT is((SELECT q -> 'content' FROM jsonb_array_elements(pg_temp.queue('mod')) q WHERE q ->> 'subject_id' = pg_temp.id('kemi pool')::text) - 'posted_at',
  '{"kind": "tag_along_request", "title": "cinema", "text": "Hello, are you single?", "status": "declined"}'::jsonb, 'a person reads what was written');
SELECT is(pg_temp.decide('kemi pool', true), 'upheld', 'and takes it down');
SELECT is((SELECT ARRAY[r.status, r.note] FROM public.meet_tag_along_requests r WHERE r.id = pg_temp.id('kemi pool')), ARRAY['declined', NULL], 'the words are gone');
SELECT is((SELECT ARRAY[p.status, p.moderation] FROM public.meet_tag_alongs p WHERE p.id = pg_temp.id('pool')), ARRAY['open', 'clean'], 'the post stays as it is');
SELECT is(pg_temp.notices('kemi'), ARRAY['review upheld'], 'and its writer is told');

-- How a report ends. "Asked for or offered money for company" can be said of a friendly offer: about a
-- Tag along the post may come down and that is all. Every other report about money ends as it did.
SELECT pg_temp.post('treat', 'ada', 'The new film, tickets at the gate.'), pg_temp.post('treat2', 'ada'), pg_temp.post('treat3', 'ada');
SELECT pg_temp.asks('femi', 'treat'), pg_temp.asks('femi', 'treat3', 'See you there');
SELECT pg_temp.answers('ada', 'femi treat', true);
CREATE FUNCTION pg_temp.reported(p_as text, p_by text, p_kind text, p_id uuid, p_reason text) RETURNS void LANGUAGE sql AS $fn$
  INSERT INTO ids SELECT p_as, (pg_temp.says(p_by, format('SELECT public.meet_report($key, %L, %L, %L, NULL, false)', p_kind, p_id, p_reason))::jsonb ->> 'report_id')::uuid;
$fn$;
SELECT pg_temp.reported('r treat', 'vera', 'meet_tag_along', pg_temp.id('treat'), 'asking_for_gifts'),
       pg_temp.reported('r treat2', 'vera', 'meet_tag_along', pg_temp.id('treat2'), 'asking_for_gifts'),
       pg_temp.reported('r scam', 'vera', 'meet_tag_along', pg_temp.id('treat2'), 'scam_or_money_request'),
       pg_temp.reported('r request', 'ada', 'meet_tag_along', pg_temp.id('femi treat3'), 'asking_for_gifts'),
       pg_temp.reported('r photo', 'vera', 'meet_photo', (SELECT ph.id FROM public.meet_photos ph WHERE ph.profile_id = pg_temp.id('ada')), 'asking_for_gifts');
CREATE FUNCTION pg_temp.ends(p_report text, p_outcome text) RETURNS text LANGUAGE sql AS $fn$
  SELECT CASE WHEN x.a LIKE '{%' THEN (x.a::jsonb ->> 'status') || ' ' || (x.a::jsonb ->> 'outcome') ELSE x.a END
  FROM (SELECT pg_temp.says('mod', format('SELECT public.admin_meet_resolve_report($key, %L, %L, NULL)', pg_temp.id(p_report), p_outcome)) AS a) x;
$fn$;
SELECT is(ARRAY(SELECT DISTINCT pg_temp.ends(r, o) FROM (VALUES ('r treat', 'warned'), ('r treat', 'restricted'), ('r request', 'warned'),
                  ('r scam', 'content_removed'), ('r photo', 'content_removed')) v (r, o)),
  ARRAY['22023 ERR_INVALID_ARGUMENT asking for money: suspend for at least 30 days, dismiss or escalate'],
  'no warning and no pause for it, and neither a scam nor a photo ends with the content alone');
DELETE FROM public.notifications;
SELECT is(pg_temp.ends('r treat', 'content_removed'), 'actioned content_removed', 'a post that offered money is taken down, and the report is closed');
SELECT is((SELECT ARRAY[p.status, p.moderation, r.status, c.status::text] FROM public.meet_tag_alongs p
           JOIN public.meet_tag_along_requests r ON r.tag_along_id = p.id JOIN public.moderation_cases c ON c.subject_id = p.id::text
           WHERE p.id = pg_temp.id('treat')), ARRAY['cancelled', 'removed', 'called_off', 'upheld'], 'it is off, and its case is decided with it');
SELECT is(ARRAY[pg_temp.notices('femi')::text, pg_temp.notices('ada')::text], ARRAY['{tag_along.called_off}', '{"review upheld"}'],
  'whoever was coming is told that it is off, and its author that it was taken down');
SELECT is((SELECT concat_ws(' ', (SELECT count(*) FROM public.meet_suspensions s WHERE s.user_id = mp.user_id),
                            (SELECT count(*) FROM public.meet_restrictions s WHERE s.user_id = mp.user_id AND s.source = 'moderator'), coalesce(mp.hold_reason, 'free'))
           FROM public.meet_profiles mp WHERE mp.id = pg_temp.id('ada')), '0 0 free', 'nobody is suspended, paused or held for it');
SELECT is(pg_temp.ends('r request', 'content_removed'), 'actioned content_removed', 'a request can end the same way');
SELECT is((SELECT ARRAY[r.status, r.note, p.status] FROM public.meet_tag_along_requests r JOIN public.meet_tag_alongs p ON p.id = r.tag_along_id
           WHERE r.id = pg_temp.id('femi treat3')), ARRAY['declined', NULL, 'open'], 'its words are gone, and the post it was sent to stays');
SELECT is(ARRAY[pg_temp.decide('treat2', true), pg_temp.ends('r treat2', 'content_removed')], ARRAY['upheld', 'actioned content_removed'],
  'after a decision from the other list the report is closed the same way');

-- Somebody takes back a request that reads "no longer open" to them. Whatever the reason is, it is the
-- same answer.
SELECT pg_temp.post('w reported', 'ada'), pg_temp.post('w no', 'ada'), pg_temp.post('w taken', 'ada'), pg_temp.post('w begun', 'ada'),
       pg_temp.post('w held', 'chi'), pg_temp.post('w open', 'ada'), pg_temp.post('w mine', 'ada');
SELECT pg_temp.asks('hassan', i.name) FROM ids i WHERE i.name LIKE 'w %' ORDER BY i.name;
SELECT pg_temp.asks('femi', 'w taken');
-- Each on a day of its own, the two that are not over on the last.
UPDATE public.meet_tag_alongs p SET starts_at = p.starts_at + d.n * interval '1 day', ends_at = p.ends_at + d.n * interval '1 day'
FROM unnest(ARRAY['w no', 'w taken', 'w reported', 'w held', 'w open', 'w mine']) WITH ORDINALITY d (name, n) WHERE p.id = pg_temp.id(d.name);
SELECT is(pg_temp.report('vera', 'w reported', 'asking_for_gifts') LIKE '{"report_id"%', true, 'a post is reported');
SELECT is(ARRAY(SELECT pg_temp.answers('ada', r, r <> 'hassan w no')::jsonb ->> 'status' FROM unnest(ARRAY['hassan w no', 'femi w taken', 'hassan w mine']) r),
  ARRAY['declined', 'accepted', 'accepted'], 'one person is declined, and twice somebody is accepted');
UPDATE public.meet_tag_alongs SET starts_at = now() - interval '1 minute' WHERE id = pg_temp.id('w begun');
UPDATE public.meet_profiles SET hold_reason = 'report_threshold', hold_at = now() WHERE id = pg_temp.id('chi');
-- What somebody has asked about, as their own list and as their personal data say it.
CREATE FUNCTION pg_temp.list_of(p_name text, p_like text) RETURNS text[] LANGUAGE sql AS $fn$
  SELECT array_agg(i.name || ' ' || (e.x #>> '{my_request,status}') ORDER BY e.n)
  FROM jsonb_array_elements(pg_temp.says(p_name, 'SELECT public.meet_my_tag_alongs()')::jsonb -> 'asked') WITH ORDINALITY e (x, n)
  JOIN ids i ON i.id = (e.x ->> 'tag_along_id')::uuid WHERE i.name LIKE p_like;
$fn$;
CREATE FUNCTION pg_temp.data_of(p_name text, p_like text) RETURNS text[] LANGUAGE sql AS $fn$
  SELECT array_agg(i.name || ' ' || (e ->> 'status') ORDER BY i.name)
  FROM jsonb_array_elements(private.meet_collect_personal_data(pg_temp.uid(p_name)) -> 'tag_along_requests') e
  JOIN ids i ON i.id = (e ->> 'tag_along_id')::uuid WHERE i.name LIKE p_like;
$fn$;
SELECT is(pg_temp.list_of('hassan', 'w %'), ARRAY['w open waiting', 'w mine accepted', 'w begun closed', 'w no closed', 'w taken closed', 'w reported closed', 'w held closed'],
  'what is no longer open stands behind the rest by its day, and the order does not say why it is over');
SELECT is(pg_temp.data_of('hassan', 'w %'), (SELECT array_agg(x ORDER BY x) FROM unnest(pg_temp.list_of('hassan', 'w %')) x), 'their personal data use the same words');
CREATE FUNCTION pg_temp.back(p_post text) RETURNS text LANGUAGE sql AS $fn$
  SELECT (pg_temp.reads('hassan', p_post) #>> '{my_request,status}') || ', ' || (pg_temp.withdraws('hassan', 'hassan ' || p_post)::jsonb - 'request_id')::text
      || ', ' || (pg_temp.reads('hassan', p_post) #>> '{my_request,status}');
$fn$;
SELECT is(ARRAY(SELECT pg_temp.back(w) FROM unnest(ARRAY['w reported', 'w no', 'w taken', 'w begun', 'w held']) w),
  array_fill('closed, {"status": "closed"}, closed'::text, ARRAY[5]), 'reported, declined, taken, begun or held: nobody learns which');
SELECT is(ARRAY[pg_temp.back('w open'), pg_temp.back('w mine')], ARRAY['waiting, {"status": "withdrawn"}, withdrawn', 'accepted, {"status": "withdrawn"}, withdrawn'],
  'what was waiting or agreed is taken back');
UPDATE public.meet_profiles SET hold_reason = NULL, hold_at = NULL WHERE id = pg_temp.id('chi');
SELECT is(pg_temp.reads('hassan', 'w held') #>> '{my_request,status}', 'closed', 'and it stays taken back');

-- Somebody waits for an answer, and it ends from the other side. They are told that it is off as long as
-- their request was waiting. When somebody was looking at the post or at its author already, they have
-- read "no longer open" since, and go on reading it: no news tells them that there was anything else.
SELECT pg_temp.post('fate', 'efe');
SELECT pg_temp.asks('hassan', 'fate');
CREATE FUNCTION pg_temp.fate(p_before text, p_end text) RETURNS text LANGUAGE plpgsql AS $fn$
DECLARE
  v_out text;
BEGIN
  DELETE FROM public.notifications;
  EXECUTE p_before;
  v_out := pg_temp.reads('hassan', 'fate') #>> '{my_request,status}';
  EXECUTE p_end;
  SELECT concat_ws(', ', v_out, v #>> '{my_request,status}', CASE WHEN (v ->> 'unseen')::boolean THEN 'news' END, pg_temp.notices('hassan')::text)
  INTO v_out FROM pg_temp.reads('hassan', 'fate') v;
  RAISE EXCEPTION 'undo' USING ERRCODE = 'UNDO1';
EXCEPTION WHEN SQLSTATE 'UNDO1' THEN
  RETURN v_out;
END $fn$;
SELECT is((SELECT array_agg(pg_temp.fate(b.sql, e.sql) ORDER BY b.n, e.n)
           FROM (VALUES (1, 'SELECT 1'), (2, $$SELECT pg_temp.report('vera', 'fate', 'spam')$$), (3, $$SELECT pg_temp.report('vera', 'fate', 'asking_for_gifts')$$),
                        (4, $$UPDATE public.meet_profiles SET hold_reason = 'report_threshold', hold_at = now() WHERE id = pg_temp.id('efe')$$)) b (n, sql)
           JOIN (VALUES (1, $$SELECT pg_temp.says('efe', format('SELECT public.meet_cancel_tag_along($key, %L)', pg_temp.id('fate')))$$),
                        (2, $$INSERT INTO public.meet_suspensions (user_id, reason_code, ends_at, decided_by) VALUES (pg_temp.uid('efe'), 'other', now() + interval '1 day', pg_temp.uid('mod'))$$),
                        (3, $$SELECT pg_temp.decide('fate', true)$$)) e (n, sql) ON e.n < 3 OR b.n IN (2, 3)),
  array_fill('waiting, called_off, news, {tag_along.called_off}'::text, ARRAY[5]) || array_fill('closed, closed'::text, ARRAY[5]),
  'whoever waits is told when it is called off or taken down, and whoever read that it is over hears no more');

-- A concern about a child holds the person too, and everything of theirs. They read what they read
-- before: about their own posts, and about a request of theirs that waits.
SELECT pg_temp.post('zoo', 'musa', 'The zoo on Saturday.');
SELECT pg_temp.post('zoo2', 'musa', 'And the beach.');
SELECT pg_temp.asks('kemi', 'zoo2', 'I like the beach'), pg_temp.asks('musa', 'pool', 'I swim too');
UPDATE public.meet_profiles SET discoverable = false WHERE id = pg_temp.id('joy');
INSERT INTO got SELECT 'musa ' || p, pg_temp.everything('musa', p) FROM unnest(ARRAY['zoo', 'zoo2', 'pool']) p;
SELECT is((SELECT ARRAY[val #>> '{page,requests,0,note}', val ->> 'number'] FROM got WHERE name = 'musa zoo2'), ARRAY['I like the beach', '1'], 'somebody has asked them');
SELECT is((SELECT ARRAY[val #>> '{page,my_request,status}', val #>> '{page,person,first_name}', pg_temp.sees_photo('musa', 'joy')::text, pg_temp.asked_by('joy', 'pool')::text]
           FROM got WHERE name = 'musa pool'), ARRAY['waiting', 'Joy', 'true', '{Lara,Musa}'], 'and they have asked somebody, whose photo they see');
SELECT matches(pg_temp.report('joy', 'zoo', 'underage'), '^\{"report_id"', 'somebody looks too young');
SELECT is((SELECT ARRAY[mp.hold_reason, (SELECT string_agg(p.moderation, ',' ORDER BY p.moderation) FROM public.meet_tag_alongs p WHERE p.profile_id = mp.id)]
           FROM public.meet_profiles mp WHERE mp.id = pg_temp.id('musa')), ARRAY['underage_report', 'clean,held'], 'they wait for a person');
SELECT ok(NOT coalesce(pg_temp.listed('joy') && ARRAY['zoo', 'zoo2'], false), 'and none of their posts is shown');
SELECT is(pg_temp.reads('musa', 'zoo') ->> 'hidden_because', NULL, 'which is not something they are told');
SELECT is((SELECT array_agg(p ORDER BY p) FROM unnest(ARRAY['zoo', 'zoo2', 'pool']) p
           WHERE pg_temp.everything('musa', p) IS DISTINCT FROM (SELECT val FROM got WHERE name = 'musa ' || p)), NULL,
  'their own posts with who has asked, and the request of theirs, read as they did, to the last word');
SELECT is(ARRAY[pg_temp.sees_photo('musa', 'joy')::text, pg_temp.asked_by('joy', 'pool')::text, pg_temp.reads('kemi', 'zoo2') #>> '{my_request,status}'],
  ARRAY['true', '{Lara}', 'closed'], 'the photo as well; the others do not meet them any more');
SELECT is(pg_temp.answers('musa', 'kemi zoo2', true)::jsonb - 'request_id', '{"status": "closed", "conversation_id": null}'::jsonb, 'and a yes of theirs is answered like any that comes too late');
UPDATE public.meet_profiles SET discoverable = true WHERE id = pg_temp.id('joy');

-- The words stay with the case when the account does not.
SELECT private.meet_erase_profile(pg_temp.uid('musa'));
SELECT is((SELECT q -> 'content' FROM jsonb_array_elements(pg_temp.queue('mod')) q WHERE q ->> 'subject_id' = pg_temp.id('zoo')::text) - 'starts_at' - 'ends_at' - 'posted_at' - 'tag_along_id',
  '{"kind": "tag_along", "title": "cinema", "text": "The zoo on Saturday.", "place_name": "Freedom Park, Hospital Road",
    "city_code": "lagos", "purged": true}'::jsonb, 'a person can still read what was reported');

-- ---------------------------------------------------------------------------
-- Blocks, from both sides, waiting or already going. Only plans somebody was counting on are called
-- off with a notice, and it never says that a block was the reason.
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.blocks(p_name text, p_other text) RETURNS text LANGUAGE sql AS $fn$
  SELECT pg_temp.says(p_name, format('SELECT public.meet_block($key, %L)', pg_temp.id(p_other)));
$fn$;
DELETE FROM public.notifications;
SELECT pg_temp.post('jazz', 'gozi', 'Jazz on the roof.');
SELECT pg_temp.asks('hassan', 'jazz', 'I play the trumpet');
SELECT pg_temp.asks('ike', 'jazz');
SELECT pg_temp.asks('joy', 'jazz');
SELECT is(jsonb_array_length(pg_temp.reads('gozi', 'jazz') -> 'requests'), 3, 'three people ask');
SELECT is(pg_temp.blocks('hassan', 'gozi'), 'nothing', 'one of them blocks the author');
SELECT is((SELECT r.status FROM public.meet_tag_along_requests r WHERE r.id = pg_temp.id('hassan jazz')), 'withdrawn', 'their request is taken back');
SELECT is(ARRAY[coalesce('jazz' = ANY (pg_temp.listed('hassan')), false)::text, jsonb_array_length(pg_temp.reads('gozi', 'jazz') -> 'requests')::text],
  ARRAY['false', '2'], 'and neither meets the other here again');
SELECT is(pg_temp.blocks('gozi', 'ike'), 'nothing', 'the author blocks another');
SELECT is(ARRAY[(SELECT r.status FROM public.meet_tag_along_requests r WHERE r.id = pg_temp.id('ike jazz')),
                pg_temp.reads('ike', 'jazz') ->> 'status', pg_temp.reads('ike', 'jazz') -> 'my_request' ->> 'status', pg_temp.notices('ike')::text],
  ARRAY['expired', 'closed', 'closed', NULL], 'who reads what everybody reads who was not chosen');
SELECT is(pg_temp.ask('ike', 'jazz'), 'P0001 ERR_MEET_TAG_ALONG_CLOSED', 'and cannot ask again');
SELECT is(array_length(pg_temp.notices('gozi'), 1), 1, 'the author had one notice, of the first request');

SELECT matches(pg_temp.answers('gozi', 'joy jazz', true), '"accepted"', 'the third is accepted');
INSERT INTO got SELECT 'joy going', pg_temp.reads('joy', 'jazz');
SELECT is((SELECT val -> 'place' ->> 'name' FROM got WHERE name = 'joy going'), 'Freedom Park, Hospital Road', 'and knows the place');
SELECT is(pg_temp.blocks('gozi', 'joy'), 'nothing', 'then the author blocks them');
SELECT is((SELECT ARRAY[v ->> 'role', v ->> 'status', v ->> 'place', v ->> 'starts_at', v ->> 'person', v -> 'my_request' ->> 'status', v -> 'my_request' ->> 'conversation_id']
           FROM pg_temp.reads('joy', 'jazz') v), ARRAY['asked', 'closed', NULL, NULL, NULL, 'called_off', NULL], 'the place is gone from their page');
SELECT is(pg_temp.notices('joy'), ARRAY['tag_along.accepted', 'tag_along.called_off'], 'and they are told that it is off, not why');
SELECT is((SELECT c.status FROM public.meet_conversations c JOIN public.meet_tag_along_requests r ON r.conversation_id = c.id
           WHERE r.id = pg_temp.id('joy jazz')), 'closed', 'the chat is closed');
SELECT is(ARRAY[(SELECT p.status FROM public.meet_tag_alongs p WHERE p.id = pg_temp.id('jazz')), ('jazz' = ANY (pg_temp.listed('lara')))::text,
                coalesce('jazz' = ANY (pg_temp.listed('joy')), false)::text], ARRAY['open', 'true', 'false'],
  'somebody else can come now, and the blocked person does not see it');

SELECT pg_temp.asks('lara', 'jazz', 'I would love to');
SELECT matches(pg_temp.answers('gozi', 'lara jazz', true), '"accepted"', 'somebody else is accepted');
SELECT matches(pg_temp.says('lara', format($$SELECT public.meet_report($key, 'meet_profile', %L, 'harassment', 'He keeps writing to me', true)$$, pg_temp.id('gozi'))),
  '^\{"report_id"', 'and reports the author, with a block');
SELECT is((SELECT ARRAY[v ->> 'status', v ->> 'companion', v ->> 'unseen'] FROM pg_temp.reads('gozi', 'jazz') v), ARRAY['open', NULL, 'true'],
  'the author has nobody coming');
SELECT is(pg_temp.notices('gozi'), ARRAY['tag_along.request', 'tag_along.left'], 'and reads that they are not');
SELECT is((SELECT ARRAY[v ->> 'place', v -> 'my_request' ->> 'status'] FROM pg_temp.reads('lara', 'jazz') v), ARRAY[NULL, 'withdrawn'],
  'who left does not see the place any more');
SELECT is(ARRAY[pg_temp.blocks('gozi', 'lara'), pg_temp.blocks('lara', 'gozi'), pg_temp.notices('lara')::text, array_length(pg_temp.notices('gozi'), 1)::text],
  ARRAY['nothing', 'nothing', '{tag_along.accepted}', '2'], 'a second block says nothing more');

-- ---------------------------------------------------------------------------
-- Two people who know each other from an errand do not meet here either, unless both have said that
-- they may. Nothing is written for it: whoever had asked before waits unseen.
-- ---------------------------------------------------------------------------
SELECT pg_temp.post('boats', 'ngozi', 'Boats on the lagoon.'), pg_temp.post('boats too', 'ngozi', 'Boats again.'), pg_temp.post('boats off', 'ngozi');
SELECT pg_temp.asks('lara', 'boats', 'I like boats'), pg_temp.asks('lara', 'boats too'), pg_temp.asks('lara', 'boats off');
CREATE FUNCTION pg_temp.boats() RETURNS text[] LANGUAGE sql AS $fn$
  SELECT ARRAY[coalesce('boats' = ANY (pg_temp.listed('lara')), false)::text, pg_temp.reads('lara', 'boats') -> 'my_request' ->> 'status',
               jsonb_array_length(pg_temp.reads('ngozi', 'boats') -> 'requests')::text];
$fn$;
SELECT is(pg_temp.boats(), ARRAY['true', 'waiting', '1'], 'one asks the other, and they do not know each other');
UPDATE public.profiles SET customer_verification = 'verified' WHERE user_id = pg_temp.uid('lara');
UPDATE public.profiles SET provider_verification = 'verified' WHERE user_id = pg_temp.uid('ngozi');
INSERT INTO public.provider_profiles (user_id) VALUES (pg_temp.uid('ngozi'));
INSERT INTO ids SELECT 'errand', pg_temp.says('lara', $$SELECT public.create_request($key, 'personal_assistance',
  'Queue at the bank for me', 'GTBank Admiralty', 'standard', false, NULL, NULL, 6.4459, 3.4750)$$)::uuid;
SELECT pg_temp.says('lara', format('SELECT public.publish_request(%L, $key)', pg_temp.id('errand')));
INSERT INTO ids SELECT 'offer', pg_temp.says('ngozi', format('SELECT public.create_offer($key, %L, 500000, NULL)', pg_temp.id('errand')))::uuid;
SELECT pg_temp.says('lara', format('SELECT public.accept_offer($key, %L)', pg_temp.id('offer')));
SELECT is(pg_temp.boats(), ARRAY['false', 'closed', '0'], 'then one runs an errand for the other, and they are gone for each other');
SELECT is(pg_temp.answers('ngozi', 'lara boats too', true)::jsonb - 'request_id', '{"status": "closed", "conversation_id": null}'::jsonb, 'nor can a request be accepted');
SELECT is(pg_temp.says('ngozi', format('SELECT public.meet_cancel_tag_along($key, %L)', pg_temp.id('boats off')))::jsonb ->> 'status', 'cancelled', 'one of them calls something off');
SELECT is(ARRAY[pg_temp.reads('lara', 'boats off') #>> '{my_request,status}', (pg_temp.notices('lara') @> ARRAY['tag_along.called_off'])::text],
  ARRAY['closed', 'false'], 'and the other, who had asked about it, hears nothing');
UPDATE public.meet_profiles SET hide_from_errand_contacts = false WHERE id = pg_temp.id('lara');
SELECT is(pg_temp.boats(), ARRAY['false', 'closed', '0'], 'one of them saying that they may is not enough');
UPDATE public.meet_profiles SET hide_from_errand_contacts = false WHERE id = pg_temp.id('ngozi');
SELECT is(pg_temp.boats(), ARRAY['true', 'waiting', '1'], 'when both say so it is as before');

-- ---------------------------------------------------------------------------
-- A person's own data: what they wrote and what they were shown, not what was decided about it.
-- ---------------------------------------------------------------------------
SELECT pg_temp.post('walk', 'hassan', 'A walk by the lagoon.');
SELECT matches(pg_temp.report('kemi', 'walk', 'offline_safety'), '^\{"report_id"', 'a post is reported');
SELECT is((SELECT jsonb_agg(x - 'created_at' - 'cancelled_at') FROM jsonb_array_elements(private.meet_collect_personal_data(pg_temp.uid('hassan')) -> 'tag_alongs') x),
  jsonb_build_array(jsonb_build_object('id', pg_temp.id('walk'), 'title', 'cinema', 'place_name', 'Freedom Park, Hospital Road',
    'place_lat', 6.4487, 'place_lng', 3.3963, 'city_code', 'lagos', 'starts_at', pg_temp.evening(3), 'ends_at', pg_temp.evening(3) + interval '3 hours',
    'note', 'A walk by the lagoon.', 'status', 'open')), 'its author finds it in their data, and no word about the report');
SELECT is((SELECT jsonb_agg(x -> 'status' ORDER BY x ->> 'status') FROM jsonb_array_elements(private.meet_collect_personal_data(pg_temp.uid('ike')) -> 'tag_along_requests') x),
  '["closed"]'::jsonb, 'a request that was not answered reads closed');
SELECT is((SELECT jsonb_agg(x - 'id' - 'tag_along_id' - 'created_at') FROM jsonb_array_elements(private.meet_collect_personal_data(pg_temp.uid('kemi')) -> 'tag_along_requests') x),
  '[{"note": null, "status": "closed"}]'::jsonb, 'and so does one that was declined');
SELECT is(private.meet_collect_personal_data(pg_temp.uid('mod')) -> 'tag_alongs', '[]'::jsonb, 'somebody without any has an empty list');

-- ---------------------------------------------------------------------------
-- Whoever waits because of a post and starts over goes on waiting: with a new profile, and with
-- another account on the same phone. The decision about the post frees them both.
-- ---------------------------------------------------------------------------
SELECT is(pg_temp.create_post('joy', 'I am in ss2 and I love music')::jsonb ->> 'status', 'posted', 'school again');
INSERT INTO ids SELECT 'school', p.id FROM public.meet_tag_alongs p WHERE p.profile_id = pg_temp.id('joy') AND p.moderation = 'held';
SELECT private.meet_erase_profile(pg_temp.uid('joy'));
DELETE FROM public.meet_eligibility WHERE user_id = pg_temp.uid('joy');
DELETE FROM public.meet_subscriptions WHERE user_id = pg_temp.uid('joy');
SELECT pg_temp.member('joy again', 10);
INSERT INTO public.user_devices (user_id, platform, device_fingerprint_hash)
SELECT u.id, 'android', 'handset-of-joy-183' FROM auth.users u WHERE u.id::text IN (pg_temp.uid('joy')::text, 'c8300015-0000-4000-8000-183183183183');
SELECT pg_temp.member('olu', 15);
SELECT is((SELECT array_agg(i.name || ' ' || coalesce(mp.hold_reason, 'free') ORDER BY i.name) FROM ids i JOIN public.meet_profiles mp ON mp.id = i.id
           WHERE i.name IN ('joy again', 'olu')), ARRAY['joy again underage_report', 'olu underage_report'],
  'the new profile waits, and so does another account on that phone');
SELECT is((SELECT array_agg(f.subject_id) FROM public.fraud_flags f WHERE f.rule_key = 'meet_hold_evasion'), ARRAY[pg_temp.uid('olu')::text],
  'staff are told about the second one: the first is the person the post is about');
SELECT is(pg_temp.decide('school', false), 'overturned', 'a person decides about the post that is gone');
SELECT is((SELECT array_agg(i.name || ' ' || coalesce(mp.hold_reason, 'free') ORDER BY i.name) FROM ids i JOIN public.meet_profiles mp ON mp.id = i.id
           WHERE i.name IN ('joy again', 'olu')), ARRAY['joy again free', 'olu free'], 'and both are free');
SELECT * FROM finish();
ROLLBACK;
