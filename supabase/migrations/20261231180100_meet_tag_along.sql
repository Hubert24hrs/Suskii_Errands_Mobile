-- Tag along (ADR-0071). Somebody says where they are going and when, and one other member goes along.
-- It has its own tables and its own functions: Events, matches, chats and message requests stay as
-- they are, and nothing here is open before the switch `meet.tag_along` is on.
--
--   Who     The same questions are asked of both people at every step, and again whenever something is
--           read: Meet itself, a finished profile that is not paused, the photo tick, then the plan.
--   Where   The exact place and the exact times belong to the author and, once somebody is accepted,
--           to that person. Everybody else reads the city, whole kilometres to the area, the day and
--           the part of the day, and no answer to them carries more.
--   Money   There is no field for it, and a text that offers or asks for money for company is refused.
--   Quiet   Nobody is told about a decline, a report or a hold: "no longer open" is one answer for all,
--           and whoever is reported or held reads about their own posts and requests what they read before.
--
-- What ends a Tag along from outside (a block, a suspension, another country, a deleted account) is
-- 20261231180300; reports and what staff see are 20261231180200.

-- ---------------------------------------------------------------------------
-- The switch, the limits and the perk.
-- ---------------------------------------------------------------------------
INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible, payload)
VALUES ('meet.tag_along', NULL, false, 100, true, '{}')
ON CONFLICT (key, country_code) DO NOTHING;

INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('meet.tag_along', NULL,
        '{"per_day": 3, "max_open": 2, "asks_per_day": 10, "texts_per_day": 30,
          "min_lead_minutes": 60, "max_ahead_days": 30, "max_stay_hours": 72,
          "note_max_chars": 300}', true)
ON CONFLICT (key, country_code) DO NOTHING;

-- Every plan on sale opens it. Gold has it through Premium, which it includes; a country with its own
-- price list gets the same. The app says nothing about it on the page with the plans while
-- `meet_get_state()` does not list the feature.
UPDATE public.remote_config rc
SET value = (
  SELECT coalesce(jsonb_object_agg(t.tier, CASE
           WHEN jsonb_typeof(t.def) = 'object' AND t.tier IN ('premium', 'gold', 'vip')
                AND NOT coalesce(t.def -> 'perks' ? 'tag_along', false)
                AND NOT (t.tier = 'gold' AND coalesce(t.def -> 'includes' ? 'premium', false))
           THEN jsonb_set(t.def, '{perks}', coalesce(t.def -> 'perks', '[]'::jsonb) || '["tag_along"]'::jsonb)
           ELSE t.def END), '{}'::jsonb)
  FROM jsonb_each(rc.value) t (tier, def))
WHERE rc.key = 'meet.tiers' AND jsonb_typeof(rc.value) = 'object';

-- ---------------------------------------------------------------------------
-- Tables. None is readable by a client: every read and write goes through a function below.
-- ---------------------------------------------------------------------------
CREATE TABLE public.meet_tag_alongs (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  profile_id   uuid NOT NULL REFERENCES public.meet_profiles (id) ON DELETE CASCADE,
  country_code char(2) NOT NULL REFERENCES public.countries (code),
  -- The kind of outing, a closed list: what somebody writes themselves goes into the note.
  title        text NOT NULL CHECK (title IN ('food', 'cinema', 'party', 'shopping', 'sport',
                                              'sightseeing', 'other')),
  place_name   text NOT NULL CHECK (char_length(place_name) BETWEEN 2 AND 200),
  place_point  extensions.geography(Point, 4326) NOT NULL,
  city_code    text NOT NULL,
  starts_at    timestamptz NOT NULL,
  ends_at      timestamptz NOT NULL,
  note         text CHECK (char_length(note) BETWEEN 1 AND 1000),
  status       text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'filled', 'cancelled', 'ended')),
  moderation   text NOT NULL DEFAULT 'clean' CHECK (moderation IN ('clean', 'held', 'removed')),
  -- The person who was coming has left, and the author has not seen it yet.
  unseen       boolean NOT NULL DEFAULT false,
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now(),
  cancelled_at timestamptz,
  FOREIGN KEY (country_code, city_code) REFERENCES public.cities (country_code, code),
  CONSTRAINT meet_tag_alongs_times CHECK (ends_at > starts_at),
  CONSTRAINT meet_tag_alongs_cancelled CHECK ((status = 'cancelled') = (cancelled_at IS NOT NULL))
);
CREATE INDEX meet_tag_alongs_open ON public.meet_tag_alongs (country_code, starts_at)
  WHERE status = 'open';
CREATE INDEX meet_tag_alongs_begun ON public.meet_tag_alongs (starts_at)
  WHERE status IN ('open', 'filled');
CREATE INDEX meet_tag_alongs_by_profile ON public.meet_tag_alongs (profile_id, created_at DESC);
CREATE TRIGGER meet_tag_alongs_touch BEFORE UPDATE ON public.meet_tag_alongs
  FOR EACH ROW EXECUTE FUNCTION private.touch_updated_at();

-- `expired` is a request nobody answered; `called_off` one the outing itself took away: its author
-- cancelled it, or ended it with the person who was coming.
CREATE TABLE public.meet_tag_along_requests (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tag_along_id    uuid NOT NULL REFERENCES public.meet_tag_alongs (id) ON DELETE CASCADE,
  from_profile_id uuid NOT NULL REFERENCES public.meet_profiles (id) ON DELETE CASCADE,
  note            text CHECK (char_length(note) BETWEEN 1 AND 1000),
  status          text NOT NULL DEFAULT 'pending'
                  CHECK (status IN ('pending', 'accepted', 'declined', 'withdrawn', 'expired',
                                    'called_off')),
  conversation_id uuid REFERENCES public.meet_conversations (id) ON DELETE SET NULL,
  -- Accepted, or called off, and the person who asked has not seen it yet.
  unseen          boolean NOT NULL DEFAULT false,
  created_at      timestamptz NOT NULL DEFAULT now(),
  responded_at    timestamptz,
  CONSTRAINT meet_tag_along_requests_answered CHECK ((status = 'pending') = (responded_at IS NULL))
);
-- One live request for each person and post, and one companion for each post: the last word when two
-- people tap at the same moment.
CREATE UNIQUE INDEX meet_tag_along_requests_live
  ON public.meet_tag_along_requests (tag_along_id, from_profile_id)
  WHERE status IN ('pending', 'accepted');
CREATE UNIQUE INDEX meet_tag_along_requests_companion
  ON public.meet_tag_along_requests (tag_along_id) WHERE status = 'accepted';
CREATE INDEX meet_tag_along_requests_by_person
  ON public.meet_tag_along_requests (from_profile_id, created_at DESC);
CREATE INDEX meet_tag_along_requests_by_conversation
  ON public.meet_tag_along_requests (conversation_id) WHERE conversation_id IS NOT NULL;

ALTER TABLE public.meet_tag_alongs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_tag_alongs FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_tag_along_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_tag_along_requests FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.meet_tag_alongs, public.meet_tag_along_requests
FROM PUBLIC, anon, authenticated, service_role;

-- Restated with one more kind each. A match can begin with a Tag along; a case and a report can be
-- about one, or about what somebody wrote when they asked to come.
ALTER TABLE public.meet_matches DROP CONSTRAINT meet_matches_origin_check;
ALTER TABLE public.meet_matches ADD CONSTRAINT meet_matches_origin_check
  CHECK (origin IN ('mutual_like', 'reach_accepted', 'tag_along_accepted'));
ALTER TABLE public.moderation_cases DROP CONSTRAINT moderation_cases_subject_kind_check;
ALTER TABLE public.moderation_cases ADD CONSTRAINT moderation_cases_subject_kind_check
  CHECK (subject_kind IN ('request', 'message', 'rating', 'profile', 'meetup', 'meet_profile',
                          'meet_prompt', 'meet_photo', 'meet_status', 'meet_message',
                          'meet_game_answer', 'meet_tag_along'));
ALTER TABLE public.meet_reports DROP CONSTRAINT meet_reports_subject_kind_check;
ALTER TABLE public.meet_reports ADD CONSTRAINT meet_reports_subject_kind_check
  CHECK (subject_kind IN ('meet_profile', 'meet_photo', 'meet_prompt', 'meet_message',
                          'meet_status', 'meet_game_answer', 'meet_reach', 'meetup',
                          'meet_tag_along', 'none'));

-- ---------------------------------------------------------------------------
-- What somebody may write.
-- ---------------------------------------------------------------------------
-- A note that says its writer is under 18, by the same rules as a profile. "I'm 15 mins from there" is
-- what people write about an outing, and no age. It is taken out while the marks between the words are
-- still there: "I'm 17. Street food" is one.
CREATE FUNCTION private.meet_says_under_18(p_text text, p_country char(2))
RETURNS text[]
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce(array_agg(r.key ORDER BY r.key), '{}')
  FROM (SELECT ' ' || btrim(regexp_replace(
                 regexp_replace(private.meet_normalise_text(p_text),
                   '\mim [0-9]+( ?(-|\u2013|to|or) ?[0-9]+)? ?(mins?|minutes?|hrs?|hours?|kms?|metres?|meters?|miles?|streets|stops)\M',
                   ' ', 'g'),
                 '[^a-z0-9]+', ' ', 'g')) || ' ' AS words) t
  JOIN public.meet_text_rules r
    ON r.active AND r.category = 'underage' AND r.match_kind = 'term'
   AND (r.country_code IS NULL OR r.country_code = p_country)
  WHERE t.words ~ (' (' || (SELECT string_agg(btrim(regexp_replace(m, '[^a-z0-9]+', ' ', 'g')), '|')
                            FROM unnest(r.match_terms) m) || ') ');
$$;

-- What a text says when somebody reads it aloud: small letters and no signs, one clause to a line, and
-- the words that were hidden put together again. Sums of money, whoever may come and one person without
-- a name are one word each, because there are too many ways to write them: `amt` is surely money (a
-- currency, a k, a thousand, a comma for the thousands), `num` any other number of three to nine
-- digits, and `far` a number of something else.
CREATE FUNCTION private.meet_plain_words(p_text text)
RETURNS text
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  c_unit  constant text := '(k|kay|thou|thousand|grand|hundred|million|naira|ngn|rwf|frw|francs?|cfa|dollars?|usd|bucks|pounds|gbp|quid|euros?|eur|cedis?|ghs|shillings?|kes|ksh|kobo)(?![a-z0-9])';
  c_sign  constant text := '[\u20A6$\u00A3\u20AC\u20B5]';
  c_sum   constant text := '[0-9]+([., ][0-9]{3})*([.,][0-9]{1,2})?';
  c_ten   constant text := '(one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|few|couple of)';
  c_kind  constant text := '(pretty|fine|beautiful|nice|good|right|sweet|cute|single|hot|sexy|young|classy|lovely|decent|correct|lucky|serious|mature|chubby|slim|tall|neat|clean|willing|interested)';
  -- The words of this subject, and what stands for a letter in them.
  c_words constant text[] := '{sponsoring,sponsored,sponsors,sponsor,payment,paying,pays,paid,pay,money,cash,dash,tips,tip,rates,rate,price,charge,gifts,gift,spoil,settle,naira}'::text[];
  c_looks constant jsonb := '{"a": "[a4@*#]", "e": "[e3*#]", "i": "[i1!*#]", "o": "[o0*#]", "s": "[s5$]"}'::jsonb;
  v       text;
  v_word  text;
  v_again text;
BEGIN
  -- As Meet reads every text, without accents, and with the letters of other alphabets that look like
  -- ours: small capitals, letters with a stroke, letters in a box or a circle, and flags.
  v := regexp_replace(normalize(private.meet_normalise_text(p_text), NFD), '[\u0300-\u036F]', '', 'g');
  v := translate(v, U&'\1D00\0299\1D04\1D05\1D07\A730\0262\029C\026A\1D0A\1D0B\029F\1D0D\0274\1D0F\1D18\01EB\0280\A731\1D1B\1D1C\1D20\1D21\028F\1D22\024F\00F8\0111\0127\0268\0142\0167\0247\024D\0180\03B3\03B7\03C9',
                    'abcdefghijklmnopqrstuvwyzyodhilterbynw');
  v := translate(v, (SELECT string_agg(chr(b.first + i), '' ORDER BY b.first, i)
                     FROM unnest(ARRAY[127312, 127344, 127462]) b (first), generate_series(0, 25) i),
                 repeat('abcdefghijklmnopqrstuvwxyz', 3));
  v := regexp_replace(v, '[\U0001F4B0\U0001F4B3-\U0001F4B8\U0001F911]', ' money ', 'g');

  -- A distance or a screen is no money, and neither is a thousand of something one can count.
  v := regexp_replace(v, '(?<=[0-9])o(?=o*k\M)', '0', 'g');
  v := regexp_replace(v, '(?<![a-z0-9])(a [0-9]+ ?k\M(?! (naira|fee|cash|for|gift|tip|token|reward|per|each|and i)\M)|[0-9]+([.][0-9])? ?k(?= (run|race|walk|jog|steps|hike|ride|marathon|parkrun|loop|trail|swim|screen|tv|video|projector)\M))', ' far ', 'g');
  v := regexp_replace(v, '\m(run|ran|running|walk|walked|walking|jog|jogged|jogging|hike|cycle|race|marathon|nba)( (the|my|about|around|up to|over|almost|at least|like|first|full|city|lagos))* [0-9]+ ?k\M', '\1 far ', 'g');
  v := regexp_replace(v, '(' || c_sign || '|=n=|#(?=[0-9][0-9.,]{2}|[0-9]+ ?k)|(?<![a-z0-9])(n ?(?=[0-9][0-9.,]{2}|[0-9]+ ?k)|(ngn|rwf|frw|ghs|ghc|kes|ksh|usd|eur|gbp)[.]?)) ?' || c_sum || '( ?' || c_unit || '|' || c_sign || ')*'
                      || '|(?<![a-z0-9])' || c_sum || '( ?' || c_unit || '|' || c_sign || ')+'
                      || '|(?<![a-z0-9])[0-9]{1,3}(,[0-9]{3})+(?![0-9])', ' amt ', 'g');
  v := regexp_replace(v, '\m(a )?' || c_ten || '([ -](and )?' || c_ten || ')*[ -](figures|' || c_unit || ')( ' || c_unit || ')*|\m(a )?(thousand|million) (naira|dollars?|francs?|bucks|cedis|shillings)\M|(?<![a-z0-9])[0-9] figures\M|(?<![a-z0-9])[0-9]+ ?m(?= (naira|cash|for (you|u|ur|your|whoever|any))\M)|(?<![a-z0-9])[0-9]+ bands(?= (if|for|when|to) (you|u|ur|your|any)\M)', ' amt ', 'g');

  -- A digit or a sign for a letter, letters drawn out, and the words of this subject with something in
  -- between their letters, or with nothing between them and the next. Any other word spelled letter by
  -- letter is read a second time, in one.
  v := regexp_replace(v, '\$(?=[a-z])|(?<=[a-z])5(?=[a-z])', 's', 'g');
  v := regexp_replace(v, '(?<=[a-z])[@4](?=[a-z])', 'a', 'g');
  v := regexp_replace(v, '(?<=[a-z])0(?=[a-z])', 'o', 'g');
  v := regexp_replace(v, '(?<=[a-z])[1!](?=[a-z])', 'i', 'g');
  v := regexp_replace(v, '(?<=[a-z])3(?=[a-z])|(?<=\mm)3\M', 'e', 'g');
  v := regexp_replace(v, '([a-z])\1{2,}', '\1', 'g');
  FOREACH v_word IN ARRAY c_words LOOP
    v := regexp_replace(v, '\m' || (SELECT string_agg(coalesce(c_looks ->> l.letter, l.letter) || '+',
                                                      '[^a-z0-9]{0,3}' ORDER BY l.n)
                                    FROM regexp_split_to_table(v_word, '') WITH ORDINALITY l (letter, n))
                        || '\M', v_word, 'g');
  END LOOP;
  v := regexp_replace(v, '\m(will|go|can|to)?(pay|tip|dash|sponsor|spoil|settle|give|send|buy)(you|u|me)(money|cash|gifts?)?\M', '\1 \2 \3 \4', 'g');
  v := regexp_replace(v, '\m(paid|pay|cash|money|gifts?)(for|company|companion)\M', '\1 \2', 'g');
  v_again := regexp_replace(v, '(?<=(^|[^a-z0-9])[a-z])[^a-z0-9]+(?=[a-z]([^a-z0-9]|$))', '', 'g');
  IF v_again <> v THEN
    v := v || E'\n' || v_again;
  END IF;

  -- 5.000 is one number, 15k/night is a price, and a sentence ends at its mark.
  v := regexp_replace(v, '(?<=[0-9])[.,](?=[0-9])', '', 'g');
  v := regexp_replace(v, '(?<=[0-9]|amt) */ *(?=[a-z])', ' per ', 'g');
  v := regexp_replace(v, '(?<=[0-9])(?=(hrs?|hours?|mins?)\M)', ' ', 'g');
  v := regexp_replace(v, '[.!?;\n\r\u0085\u2028\u2029]+', E' \n ', 'g');
  v := regexp_replace(v, ' *, *', ' , ', 'g');
  v := regexp_replace(v, '[^a-z0-9\n,]+', ' ', 'g');
  -- The short ways to write a word.
  v := regexp_replace(v, '\m(u|una|yu)\M', 'you', 'g');
  v := regexp_replace(v, '\m(ur|ure|ya)\M', 'your', 'g');
  v := regexp_replace(v, '\m4 (?=(you|me|us|your|my|the|a)\M)', 'for ', 'g');
  v := regexp_replace(v, '\mill\M', 'i will', 'g');
  v := regexp_replace(v, '\m(it|that)s\M', '\1 is', 'g');
  v := regexp_replace(v, '\mim\M', 'i am', 'g');
  v := regexp_replace(v, '\myoull\M', 'you will', 'g');
  v := regexp_replace(v, '\m(nite|nyt)\M', 'night', 'g');
  v := regexp_replace(v, '\m(pa+y+)(me)?\M', 'pay \2', 'g');
  v := regexp_replace(v, '\m(t ?p|t ?f|t fare)\M', 'tfare', 'g');
  v := regexp_replace(v, '\m(((a|one|two|three|four|five|six|seven|eight|nine|ten) )?(thousand|hundred)|[0-9]{3,9})\M', 'num', 'g');
  v := regexp_replace(v, '\m(amt|num|[0-9]+)(?= ((more|other|different|happy|new) )*(people|persons|guests|seats|steps|km|kms|metres?|meters?|miles|calories|hours?|hrs|minutes|mins|years|yrs|followers|students|runners|members|fans|friends|songs|photos|pictures|words|pages|percent|times|stairs|shops|stalls|animals)\M)', 'far', 'g');
  v := regexp_replace(v, '\m(anybody|anyone|any (' || c_kind || ' )*(lady|guy|girl|babe|person|man|woman|chick)|the (' || c_kind || ' )*(lady|guy|girl|babe|person|one) (who|that|wey|to)|person (who|that|wey)|((the|all|any|every|some|' || c_kind || ') )*(ladies|girls|babes|chicks|women))\M', 'whoever', 'g');
  v := regexp_replace(v, '\m(someone|sm1|sme1|(a|one|1) (' || c_kind || ' )*(lady|guy|girl|babe|man|woman|companion|chick)|a (' || c_kind || ' )*person|the (right|lucky|one) (' || c_kind || ' )*(lady|guy|girl|babe|man|woman|person|one))\M', 'somebody', 'g');
  v := regexp_replace(v, '\mspen(d|ds|ding|t) ((the|a|an|some|my|our|all|most|one|two|three|few|whole|good|quality|this|that|of|about|far|couple|just|more|your) )*(time|day|evening|night|hours?|weekend|afternoon|morning|holidays?|christmas|easter|[a-z]+day)\M', ' ', 'g');
  v := ' ' || btrim(regexp_replace(v, ' +', ' ', 'g')) || ' ';
  -- What is said not to happen is no offer: "nobody pays anybody for their company".
  v := regexp_replace(v, ' (i|we) (sponsor|pay|offer|give|offering|giving|paying) nothing(?= )', ' ', 'g');
  RETURN regexp_replace(v, '(?<! you)(?<! you (will|go|do|would|are)) (not|no|never|dont|wont|cant|cannot|nobody|noone|no one|none|without|isnt|arent|aint)( (?!(i|we|he|she|they|my|let|need|bring|carry|worry|bother|mind|stress|wahala|lie|shaking|doubt|vex|fear|story|matter|think|small|plenty|much|too|free|only|just|problem|but|and|so|if) )[^ \n,]+){0,4} (pay|pays|paying|paid|payment|charge|charges|charging|dash|sponsor|sponsors|money|fee|fees|cash|gifts?|tips?)(?= )(?! (you )?(plenty|much|too much|a lot) )', ' ', 'g');
END $$;

-- Money or gifts for company: which kinds of sentence a text holds, and none for one that may stand.
-- Everybody pays for themselves here, so what a ticket costs may be said and who pays whom may not.
-- Meet's own rules already refuse the plainest of these on every surface; these are only asked of
-- Tag along, where the whole question is why somebody goes along. English and Pidgin, some French and
-- Kinyarwanda for Rwanda, and a few words of Yoruba, Igbo and Hausa.
-- 'about_money' is the wide net under the rest: a turn of phrase that need not mean it, and any talk
-- of money that is about neither the door nor everybody paying for themselves.
-- What only this rule refuses never counts against its writer: "I will pay for your ticket" can be
-- meant kindly. Anybody can report what they read, and a person of the team then decides.
CREATE FUNCTION private.meet_paid_company(p_text text)
RETURNS text[]
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  -- "Tickets cost 5,000", "each pays their own": words that make an amount a price at the door.
  c_door constant text := ' (tickets?|gate|entry|entrance|admission|table|menu|buffet|hall|room|lane|court|pitch|pool|bikes?|boat|guest ?house|hotel|popcorn|cinema|parking|pos|quiz|own|each|everybody|everyone|split|share|half) ';
  c_own  constant text := ' (own|each|everybody|everyone|yourself|themselves|split|share|half) ';
  -- With one of these words a clause is about the door, or about everybody paying for themselves.
  c_fair constant text := ' (tickets?|gate|entry|enters?|entrance|admission|registration|door'
    || '|own|each|everybody|everyone|split|shared?|sharing|halves|yourself|yourselves|themselves|ourselves|myself'
    || '|yours|mine|we all pay|pay the same|they|cards?|pos|atm|get in|secret santa|exchange gifts'
    || '|chacune?|entree|billets?|buri|itike) ';
  -- With one of these a part of it, up to the next comma, is about some other price.
  c_else constant text := ' ('
    -- What has a price, and who takes the money for it.
    || 'tables?|menu|buffet|halls?|rooms?|lanes?|courts?|pitch(es)?|pools?|bikes?|boats?|ferry|guest ?house|hotels?'
    || '|popcorn|cinema|film|movie|show|concert|event|match|games?|quiz|winner|museum|parks?|parking'
    || '|class(es)?|workshops?|lessons?|tours?|course|gym|session|instructor|coach|guide|organi[sz]ers?'
    || '|bank|counter|shops?|stores?|superstore|supermarket|market|mall|plaza|pavilion|vendor|waiter|seller'
    || '|food|eat|drinks?|meals?|suya|aso ?ebi|charity|church'
    || '|bus|fare|taxi|cab|uber|bolt|okada|keke|train|flight|toll|fuel|driver|conductor|gateman'
    -- How a price for everybody is said.
    || '|per (person|head|couple|group|team)|(two|three|four|five|six|far) (people|persons)|price of'
    || '|for (you|me) and~ for (me|you)|settle~ together|pay~ together'
    || '|(pay|paid) ((when|once) (you|we) (get|arrive|reach)|as (you|we) (go|enter|eat|play))'
    || '|(pay|paid|paying) (you|me|us|them|him|her|everybody) back|free of charge'
    || '|(i|am|to|have|had|finished|just|already|after) (pay|paying|paid|clear|clearing) (for )?my'
    -- What to bring, and what somebody has.
    || '|enough (money|cash)|(bring|carry) ((some|enough|small|your|a little) )*cash'
    || '|you ((will|go|would|may|might|should) )?(need|spend|budget) ((about|around|like|maybe|only|up to|at least) )*(amt|num)'
    || '|money is (tight|short|low)|(budget|money)~ (small|low|tight|limited)|small money (is|fit|go|dey)'
    || '|(change|changing|exchange|withdraw|withdrawing)~ (money|cash)|(save|saving|saved|lost|lose|stole|stolen)~ money'
    -- Other things these words are for.
    || '|(pay|pays|paying|paid)~ attention|get paid (on|every|at the end)|paid leave'
    || '|(raise|raises|raising|raised|collect|collecting|donate|donating)~ (money|funds|cash)~ for~ (orphans?|orphanage|children|kids|babies|school|mosque|hospital|patients?|victims|home|community|foundation|ngo|poor|needy|homeless|widows|library|cause)'
    || '|charg(e|es|ed|ing)~ (phones?|laptop|power ?bank|batter(y|ies))) ';
  -- What else has a price, for a sum that stands alone.
  c_thing constant text := ' (lunch|dinner|breakfast|brunch|coffee|tea|pizza|ice ?cream|plates?|jollof|rice|fish|chicken|shawarma|grill|buka|amala|bbq|barbecue|beers?|wine|juice|snacks?|cakes?|bowling|karaoke|paintball|go ?karts?|karting|skating|arcade|gaming|vr|spa|massage|swim|swimming|cruise|jet ?ski|horses?|zoo|gallery|exhibition|expo|theatre|theater|viewing|cent(re|er)|stadium|arena|venue|play|comedy|festival|fair|carnival|conference|seminar|summit|training|picnic|hike|hiking|marathon|resort|beach|club|lounge|bar|studio|photo ?shoot|photos|rental|helmet|rackets?|costumes?|fabric|cloth|clothes|shoes|books?|membership|booking|deposit|donations?|raffle|bingo|lottery|trivia|competition|contest|tournament|prizes?|won|transport|trip|petrol|hair ?cut|barber|tailor|garden|farm|island|waterfall|castle|ride|rides) ';
  -- How somebody says what it costs without saying what.
  c_said constant text := '(?<! (last|my|our|your|final)) (it|that|this|all|everything|which|prices?|total|the (fee|cost|rest)) ((is|are|na|was|costs?|go be|will be|will cost|comes? to|about|around|like|only|just|now|from|starts?|at|maybe|roughly|up to) )*amt '
    || '| (we|you|everybody|everyone|each) ((will|go|would|may|might|should|can|could|all|just|only|both|each) )*(need|spend|budget|plan|bring|carry|contribute|put|chip in|have) ((about|around|like|maybe|only|up to|at least|roughly|some|with|in|a|your|our) )*amt '
    || '| i ((will|go|would|may|might|can|just|only|usually|normally) )*(spend|spent|budgeted|saved|plan) ((about|around|like|maybe|only|up to|at least|roughly|to|spend|my) )*amt '
    || '|^ ((so|and|just|please|but|or|then|also) )*(plan|bring|carry|keep|have|max|maximum|under|below|about|around) ((at least|about|around|like|some|up to|only|just|maybe|roughly|for|with|a|your|own|cash) )*amt '
    || '| budget ((of|is|about|around|like|at least|maybe|roughly) )+amt | amt ((is|na|go|will|be|should|would|dey) )*(enough|fine|okay|plenty|too much) '
    || '| (more|cheaper|costs? less) than amt ';
  -- A sum for a person, for their time, or as somebody's rate.
  c_person constant text := ' (amt|num) ((is|are|na|dey|go|be|cash|ready|sure|waiting|there|just|only|flat|extra|gift|tip|token|guaranteed|straight|clean|cool|sharp|on ground|plus [a-z]+|and [a-z]+) )*for ((the|a|one|my|this|that|our) )*(you(?! and (i|me|us) )|whoever|somebody|me|her|him|lady|girl|babe|guy|woman|man|person|companions?|companionship|company|date|partner|hostess|chick|presence'
    || '|your (time|company|presence|services?|trouble|stress|efforts?|attention|companionship|body|night|evening|weekend|day|pocket|account|purse|hair|nails|transport|tfare|upkeep|self|beauty|love)) '
    || '| amt ((is|cash|sure|ready) )*(to|if|when|once) (you|whoever|somebody) ';
  c_time constant text := ' amt ((is|na|cash|flat|only|just|sure) )*((for|per|a|an|each|every|one|by|the|far) )+((whole|full|entire|this|that|next|all|good|long|friday|saturday|sunday) )*(night|evening|hours?|hrs?|weekend|day|date|outing|round|afternoon|morning) '
    || '| amt ((is|na|just|only|till|until|from|for) )*(hourly|nightly|daily|weekly|overnight|all night|tonight|till|until|tdb|st|hrs?|hours?|morning|day ?break) '
    || '| (hours?|hrs?|night|overnight|weekend|evening|short time|tdb|st|day ?break|morning|hourly|nightly|date|round|outing) ((is|na|at|for|just|only|go be|will be|from|costs?) )*amt ';
  c_rate constant text := ' (rates?|fees?|charges?|pay|payment|salary|wages?|stipend|offer|offering|reward|bonus|compensation|appreciation|last price|cash) ((is|are|na|from|starts?|at|about|around|like|only|just|of|go be|will be|worth|up to|between) )*(amt|num) ';
  -- The same words where they are only the price at the door, or one for each of several.
  c_gate constant text := ' ((the|gate|entry|entrance|registration|court|hall|ticket|booking) (fee|price)|tickets?|entry|gate|entrance|admission|tables?|registration|door|seats?|pass|passes|fare|rides?|boat|room|court|lane|pitch|bus|uber|bolt|taxi|costs?) ((is|are|was|na|costs?|from|at|only|just|about|around|now|go be|will be|like|dey|goes) )*(amt|num) (for|to|if|when|once) (you|me|whoever|somebody|her|him) '
    || '| (it|that|this) ((is|na|costs?|was|will be|go be|will cost|about|like|only) )*amt (if|when|once) you ';
  c_several constant text := ' for (you|me|yours|mine) (and|but|,) .*(amt|num|free) for (you|me|yours|mine) | (amt|num|free) for (whoever|guys|men|boys|gents|couples) .*(amt|num|free) for (whoever|guys|men|boys|gents|couples) ';
  -- Somebody is looked for, so a sum after the comma is theirs.
  c_wanted constant text := ' (need|want|looking for|seeking|find|hire)( [^ ,]+){0,3} (company|companions?|somebody|whoever|lady|girl|babe|date|hostess|partner|person) | (job|gig|vacancy|hostess|wanted|needed) ';
  c_talk   constant text := ' (pay|pays|payer|paying|paid|payments?|prepaid|money|cash|cashout|salary|wages?|allowances?|allowee|stipend|bonus|earns?|earning|earnings|upfront|reimburse[a-z]*|refund[a-z]*|compensat[a-z]*|remunerat[a-z]*|incentives?|giveaway|sponsor[a-z]*|funds?|funded|funding|financ[a-z]*|benefactors?|tfare|envelopes?|argent|paie|paies|paye|payes|paiement|rembours[a-z]*|amafaranga|[a-z]*ishyu[a-z]*) ';
  c_cost   constant text := ' (costs?|costing|price|rates?|fees?|charges?|charging|amt|num|bills?|budget|expenses?|token|appreciation|afford|account|spend|spending) ';
  v       text := private.meet_plain_words(p_text);
  v_other text := replace(c_else, '~', '( [^ ,]+){0,3}');
  v_found text[] := '{}'::text[];
  v_hit   text;
  v_rule  record;
BEGIN
  -- `~` is up to three words in a row, `amt` any number that can be money and `AMT` only a sum that
  -- surely is. A rule with a second pattern is off in a clause in which that one is found too. Every
  -- pattern is asked of the whole text first, because a short text can be a hundred clauses.
  FOR v_rule IN SELECT * FROM (VALUES
      -- Money or gifts asked for.
      ('asks_money', ' (pay|paying|settle|tip|dash|sponsor|sponsoring|spoil|pamper|gift|credit|compensate|reward|fund) (for )?(me|us) (?!back )', NULL),
      ('asks_money', ' (who|whoever|somebody|person|lady|guy|you)~ (pay|sponsor|fund|settle|cover|buy|handle|finance) (for )?(my|our) ', NULL),
      ('asks_money', ' (are|will|can|would) you (pay|paying) (,|$)', NULL),
      ('about_money', ' (epp|help|assist|support|bless) (me|us) (with )?((an|a|some|urgent|small|any|little) )*(amt|money|cash|something small|small something) ', c_door),
      ('about_money', ' (pay|settle|sort|cover|clear|handle|carry|foot|fund) (my|our) ([^ ,]+ )?(rent|fees?|bills?|debts?|tuition|loan|transport|trip) ', ' (i|we|am|to|have|had|finished|just|already|after) (pay|paying|paid|settle|sort|clear|clearing|cover|handle|carry) (my|our) '),
      ('about_money', ' (send|give|drop)~ transport (first|before|back|and|,|$)| my (transport|tfare|fare|uber|bolt) (is|na|go be|costs?) amt ', c_door),
      ('about_money', ' (sorts?|pays?|covers?|buys?|settles?) (for )?my (tickets?|transport|fare|food|drinks?|dinner|lunch|hotel) ', ' (i|we|am|to|have|had|finished|just|already|after|will|go) (pay|sort|settle|cover|buy) (for )?my '),
      ('about_money', ' (help|assist|support)~ with ((my|the|some) )*(house |school |hospital )?(rent|fees|bills|tuition|debts?) ', NULL),
      ('about_money', ' (bring|get|keep|hold|carry|find) ((a|some|small|little|nice) )*(something|gifts?|money|cash) for (me|us) ', NULL),
      ('about_money', ' feed me | broke( [^ ]+){0,4} (help|feed|assist|support|sort|bless) (me )?(,|$)| (cant|cannot) afford( [^ ]+){0,5} (help|support|assist|sort) (me )?(,|$)', NULL),
      ('asks_money', ' (i need|i want|urgent|(help|assist|support) me with) ((an|a|some|urgent|small) )*(amt|money|cash) ', c_door),
      ('asks_money', ' (money|cash|payment) (first|before (you|we|i|anything|service|company)) ', ' (change|changing|exchange|withdraw|withdrawing) '),
      ('asks_money', ' (take|takes|taking) care of (me|my (needs|bills?)) ', NULL),
      ('asks_money', ' (what|wetin)~ i~ (gain|benefit|collect) ', NULL),
      ('asks_money', ' (send|give|drop|pay|sort|need|want|cover)~ (tfare|(transport|cab|uber|bolt|taxi) (money|fare|fee)) ', NULL),
      ('asks_money', ' (drop|send) something (small )?(first )?(and|then|before|,|$)', NULL),
      ('asks_money', ' (drop|send|share|your|my) ((the|your|my) )?aza ', NULL),
      ('asks_gift', ' (give|send|sending|buy|get|drop|load|lend|borrow|loan) (for )?me~ (money|cash|amt|airtime|data|gifts?|phone|iphone|hair|wig|shoes?|bag|dress|clothes|perfume|jewell?e?ry|watch|laptop|something|tfare|drinks?|food|lunch|dinner) ', NULL),
      ('asks_gift', ' buy me | (want|wan|need|like|love|deserve|hope|expect) to be (spoiled|spoilt|pampered|taken care of) ', ' (spa|salon|own|each|everybody) '),
      -- A price for somebody's company.
      ('my_price', ' (my|our) (price|rate|charge|fee)s? (is|are|na|be|starts?|from|per|depends|negotiable|amt|,|$)', ' (pay|paying|paid) (my|our) '),
      ('my_price', ' (my|our) (price|rate|charge)s? for ', NULL),
      ('my_price', ' (my|our) (time|company|presence|services?) ((is|are|na|be|costs?|go|for) )*amt ', NULL),
      ('my_price', ' (i|we) ((dey|go|will|do|only|usually|normally|just|always|can|no|not|dont|wont) )*charge ((only|small|just|like|about|from|between) )*(amt|per|hourly|by|for|you|people|money) ', NULL),
      ('my_price', ' (price|rate|fee|amount|charge|pay|payment|money|offer)s?~ (negotiable|discussed|agreed|flexible) ', NULL),
      ('my_price', ' AMT (, )?((is|but|it is|slightly|very|still|non|not|no) )*(negotiable|negotiation|last price|last|fixed|flat|net) ', c_fair || '|' || c_else || '|' || c_thing),
      ('about_money', ' (my|our) (time|company|presence|attention|services?) ((is|are|be|na|dey|comes?|aint|isnt) )*((not|no|never) free|isnt free|aint free|cheap|expensive|costly|costs?|at a (price|cost)) ', NULL),
      ('about_money', ' i am ((very|too|so) )*expensive |(fee|price|charge|rate|cost) for the (evening|night|day|outing|date) ', c_door || '|' || c_else),
      ('about_money', ' (i|we) (no|dont|never|not) ((dey|go|ever) )*(do|come|work|follow) ((for|am) )*(free|cheap) ', NULL),
      ('about_money', ' (dm|inbox|ask|message|text|chat|call|contact)( me)? (for|about) ((my|the|our) )?(rates?|prices?|charges?|fees?) ', c_door),
      ('your_price', ' (whats|what is|what are|wetin be|wetin na|how much is|how much na|how much be|send|drop|tell me|name|state|say) your (price|rate|charge|fee)s? ', NULL),
      ('your_price', ' (how much|what|wetin)~ you~ (pay|paying|offer|offering|give|giving|charge|charging|collect|collecting|take|taking|cost|drop|bill) ', c_door || '| did you '),
      ('about_money', ' how much (do|will|would|you|to|for) ((you|dey|go|fit|to) )*(want|collect|charge|follow|hire|date) ', c_door || '| did you '),
      ('about_money', ' how much~ (for|to) (you|your [^ ,]+|(the|one|a|an|this|all|whole) (night|evening|day|hour|weekend)) ', c_door),
      ('about_money', ' how much and i (will|go|can|fit) (send|pay|transfer|drop|give|credit) ', NULL),
      ('about_money', ' (damage|cost|price|rate|fee|charge)~ for~ (night|evening|day|date|outing|hour)~ with you ', NULL),
      ('your_price', ' (whats|what is|wetin dey|wetin be) ((in it|inside|there) )?for (me|us) ', NULL),
      ('for_hire', ' (hire|rent|book) (me|us) (?!a |an |the |one |two |some |in |on )', NULL),
      ('for_hire', ' (available|open|ready) for (hire|rent|bookings?|money|cash|pay) ', NULL),
      ('for_hire', ' (company|companions?|person|date|partner|friend|girlfriend|boyfriend|babe|lady|guy|somebody) for (hire|rent|sale|money|cash|pay|a fee|a token) ', NULL),
      ('for_hire', ' (paid|paying) (company|companions?|companionship|dates?|partners?|friends?|girlfriend|boyfriend|hangouts?|outings?|gig|job|work|services?|opportunity) ', NULL),
      ('for_hire', ' (company|companion|companionship|dating|massage|vip|full|special|adult|night) services? ', ' (church|chapel|mosque|mass|vigil|cross ?over|prayers?|worship|carols?|choir|pastor|parish|cathedral|thanksgiving|sunday|bus|train|ferry|room|hotel) '),
      ('about_money', ' (hire|rent|hiring|renting) ((a|an|some|my|the) )*(you|somebody|whoever|dates?|companions?|company|partners?|friends?|girlfriend|boyfriend|hostess(es)?|models?) ', NULL),
      ('about_money', ' (short time|overnight|full night|all night)~ amt |amt~ (short time|overnight|full night|all night) ', c_door),
      ('about_money', ' (i am|i will be) ((all|only|totally) )*yours |if the (price|money|pay|offer) is (right|good)|wallet~ open|open~ wallet', NULL),
      ('for_hire', ' (incall|outcall|body to body|with benefits|no strings|benefits? (attached|included|available|guaranteed|inside)) ', NULL),
      ('for_hire', ' happy ending ', ' (film|movie|story|stories|book|novel|play|show|series|drama|comedy|tale|nollywood|musical|song)( [^ ,]+){0,4} happy ending '),
      ('for_hire', ' ((do|does|doing|did) ((the|some|clean|quick|small|correct) )*runs|runs (girls?|babes?|lady|guys?|boys?|chicks?|whoever|somebody|available|dey|tonight|only|needed|wanted)|(clean|quick|correct|night|paid) runs|(dey|available|ready|free|open|here|looking) for runs) ', ' (morning|jog|jogging|running|park|stadium|track|beach|trail|marathon|race|km|fitness|training|exercise|shoes) '),
      ('for_hire', ' (hookups?|hook ups?|hooking up) (available|tonight|now|only|needed|wanted|dey|ready|this|with (me|you|whoever|somebody)|and|,|$)| (for|a|quick|any|need|want|into) (hookups?|hook ups?) ', NULL),
      ('for_hire', ' (ashawo|ashewo|olosho|oloso|akwuna|karuwa|call ?girls?|side ?chicks?|gigolos?|hookers?|(you|whoever|somebody|lady|hostess(es)?) to entertain (me|us|my|our|guests?|clients?|visitors|some|the)) ', NULL),
      ('for_money', ' (company|companion|companionship|come|coming|follow|following|join|joining|accompany|hang ?out|outing|date|time|presence|with (me|you|us))~ for ((a|an|some|small|little|good|the|right) )*(fee|money|cash|pay|payment|price|change|token|amt) ', c_door),
      ('for_money', ' (money|cash|fee|payment|amt) ((is|dey|go|waiting|ready) )*(for|to) (company|coming|following|companionship|you(?! and)|whoever|somebody) ', c_door),
      ('for_money', ' (pay|paying|pays|paid|payment|money|cash|charge|fee)~ for ((my|your|the|their|his|her) )?(time|company|presence|companionship|attention|coming) ', NULL),
      ('for_money', ' (amt|money|cash|something|token|appreciation|pay|payment|rewards?|gifts?)( [^ ,]+){0,3} for ([^ ,]+ ){0,3}(your|my) (time|company|presence|trouble|efforts?|attention|companionship|services?|stress) ', NULL),
      ('about_money', ' (amt|money|cash)~ (make i|and i (will|go|can|am)|then i|i (will|go|fit))~ (follow|come|join|accompany|there|yours|available) ', c_door),
      ('about_money', ' amt each for ((any|the|two|three|four|five) )*(you|whoever) |(company|companions?|companionship|my time)~ at amt |amt (flat|fixed|net) ', NULL),
      ('about_money', ' i~ (get|got|collect|collected|take|took|make|made|receive|received) amt ', c_door),
      ('about_money', ' (amt|money|cash) per (hour|hr|night|day|evening|outing|date|round|week|month) ', c_door || '|' || c_else),
      ('for_money', ' (need|want|wanted|looking for|find|seeking|offer|offering|available|company|companion)( [^ ]+){0,8} amt (per|for|a|an|each) (hour|hr|night|day|outing|date|round|evening) ', c_door),
      ('for_money', ' (need|want|wanted|looking for|find|seeking)( [^ ]+){0,3} (company|companion|somebody|whoever|person)( [^ ]+){0,6} (money|cash) ', c_door),
      ('for_money', ' (company|companion|somebody|whoever|person|lady|guy) (needed|wanted) (, )?(amt|money|cash) ', c_door),
      ('for_money', ' (who|whoever|somebody) (need|needs|want|wants) (some |small )?(money|cash) ', NULL),
      ('for_money', '^ amt (each|every) (time|outing|date) (we|you) ', c_else || '|' || c_thing || '| (tickets?|entry|gate|entrance|admission|door) '),
      -- Money or gifts offered.
      ('offers_money', ' (i|we|he|she|they|my [^ ,]+)~ (pay|paying|dash|dashing|settle|tip|tipping|reward|compensate|spoil|spoiling|sponsor|sponsoring|gift|gifting|credit|sort|bless|pamper) (you|whoever|somebody) (?!back )', NULL),
      ('about_money', ' (let me|lemme|make i|let us|i|we)~ (spoil|pamper|treat|bless|settle|sort|dash|take care of) (you|whoever|somebody) (?!with respect|well |right|nicely|fairly|like )', NULL),
      ('about_money', ' (i|we)~ (cover|covering|covered|got|have) you (covered|,|$|just|come|all|well)', ' (seat|place|list) '),
      ('about_money', ' (leave|expect|receive|collect)~ ((a|an|nice|small|your|big|cute|the) )*gifts? ', ' for (my|his|her|the|a) |' || c_door),
      ('about_money', ' (support|assist|help) (you|whoever|somebody) (with )?((an|a|some|small|any|little) )*(amt|money|cash|something|financially) ', NULL),
      ('about_money', ' (give|send|drop|dash|run) (you|whoever|somebody) ((a|an|some|small|little|nice) )*(something|change|token|gifts?|money|cash|amt|allowance) ', ' they |' || c_door),
      ('offers_money', ' (i|we) ((go|will|fit|can) )+do you (well|good|fine) | i ((go|will|do|always|dey|can) )*reward (loyalty|good|nice|you|whoever|somebody) ', NULL),
      ('offers_money', ' (big|good|nice|fat|huge|small|sweet|heavy) (tips?|gifts?|rewards?|token|pay|money|cash|change) (for|to) ((good|nice|fine|sweet|great|right|your|my|any|some|a|the|real|pleasant) )*(company|companions?|companionship|person|partner|date|lady|girl|babe|guy|whoever|somebody|you) ', NULL),
      ('offers_money', ' (you|whoever|somebody)~ (get|collect|earn|make|receive|chop|take) ((a|sure|like|up to|about|cool|clean|correct|another|extra|your|my|well|good) )*AMT (?!(tickets?|entry|off|discount|back|change|seats?|table) )', NULL),
      ('offers_money', ' AMT ((is|na|cash|dey|go|be) )*(sure|guaranteed|ready|waiting|on ground|ground|assured) ', NULL),
      ('about_money', ' (i|we|he|she|they|let me|somebody|my [^ ,]+)~ (pay|paying|cover|covering|foot|footing|settle|settling|clear|carry|handle|handling|sort|sorting) ((for|the|all|every|any|our|of|whole|entire|both) )*(everything|bills?|tab|costs?|expenses?|logistics|dinner|lunch|meals?|feeding|transport|transportation|trip|outing|evening) ', c_own || '| (together|ourselves|myself) '),
      ('about_money', ' (i|we|let me)~ (spend|spending|spent|burn|blow|shop|shopping)~ (on|for) (you|whoever|somebody) |(ready|willing|here) to spend ', NULL),
      ('about_money', ' (you|whoever)~ (spend|pay) (nothing|zero|shishi|no kobo) |(zero|no|without|free of) (cost|charge|expense)s? (for|to|on) (you|whoever) ', c_door),
      ('about_money', ' (your (bank )?account|account (number|details|no)|bank details) ', NULL),
      ('about_money', ' ((show|with) ((a|my|our|some|small|little) )*appreciation|(gifts?|something|surprise) from (me|us)|empty handed|bag secured|secure (the|your) bag|your (own )?cut|in it for you|home with (something|money|cash|gifts?|amt)) ', NULL),
      ('about_money', ' i am ((a|an|very|so|such|real|really|big|true|always) )*(giver |(generous|loaded|wealthy|rich) (,|and|with|enough|$))|^ ((very|so|rich|kind|caring|loaded|and|,) )*generous (, )?((and|kind|caring|rich|loaded|here|only) )*($|looking |seeking |searching )', ' with (my|his|her|their) (time|heart|love|advice|laugh|smile) '),
      ('offers_money', ' (i|we)~ pay (, )?((just|only|if|when|as|for|who|whoever|person|so|then|and|wey|go|will) )*(you )?(follow|come|coming|join|accompany) (along )?(with )?(me|us) ', c_own),
      ('offers_money', ' (i|we)~ (pay|paying|paid|cover|covering|refund|reimburse|foot|settle|clear|sponsor|handle)~ (your|for (you|your|whoever|somebody|both|us both|two|everybody|everyone)) ', NULL),
      ('offers_money', ' (i|we)~ (pay|paying|cover|covering|settle|handle)~ for (everything|it all|all) (?!my |our )', c_own || '| ourselves | myself '),
      ('offers_money', ' (na me (go|dey|will)~ (pay|settle|cover|handle)|(i|we)~ (offer|offering) (amt|money|cash)|(pay|payment|money) (is|na|dey) (good|sure|big|great|sweet)) ', NULL),
      ('offers_money', ' (i|we)~ (take|taking) care of (you|your|everything|all|bills?|the bills?|costs?|the costs?) ', NULL),
      ('offers_money', ' (you|whoever)~ (get|be|collect|earn|make|receive|chop) ((well|fully|good|some|small|your|the|like|a) )*(paid|money|cash|gifts?|settled|compensated|rewarded|credited|amt) ', c_door),
      ('offers_money', ' (somebody|whoever|person|you) (to|i can|i fit|i will|we can) (spoil|pamper|sponsor|pay) ', c_own),
      ('offers_money', ' amt (is|are|na|dey|go be|will be) (yours|your own) ', NULL),
      ('offers_money', ' (get paid (to|for|if|when)|(well|highly|handsomely|good|big|sweet) (paid|pay|paying|payment)|make it worth|worth your while|compensat[a-z]*|remunerat[a-z]*|stipend|honorarium|appreciation fee|token of appreciation) ', NULL),
      ('offers_money', ' (money|cash|budget|price|cost|amount|bills?|payment|fees?|expenses?|transport|tfare) ((is|are|na|dey) )?(no|not|no be|never be|aint|isnt|no go be) ((a|an|my|the|any) )*(problem|issue|wahala|object|matter) ', NULL),
      ('offers_gift', ' (i|we)~ (buy|buying|get|give|giving|send|sending|transfer|drop|provide)~ (you|whoever)~ (gifts?|money|cash|amt|something|phone|iphone|dress|clothes|shoes?|bag|perfume|hair|wig|jewell?e?ry|watch|laptop|airtime|data|tfare|transport|(bus |taxi |transport )?fare|drinks?|food|lunch|dinner|tickets?|anything|whatever) ', NULL),
      ('offers_gift', ' (i|we)~ (buy|buying|get|give|giving|send|sending|transfer|drop|provide)~ somebody~ (money|cash|amt|phone|iphone|airtime|data|tfare|transport|drinks?|food|lunch|dinner) ', NULL),
      ('offers_gift', ' (i|we)~ (buy|buying|get|give|send|provide|handle|sort|arrange|book)~ your~ (transport|transportation|logistics|tfare|fare|uber|bolt|taxi|cab|tickets?|food|drinks?|hair|nails|outfit|clothes|data|airtime|hotel|expenses|bills|rent|fees|phone) ', NULL),
      ('offers_gift', ' (i|we) ((will|go|can|fit) )+(do|fix|make|sort) ((for|all) )?your (hair|nails|make ?up|outfit|dress|lashes|braids) | your( [^ ]+){0,3} (hair|nails|make ?up|outfit|dress|lashes)( [^ ]+){0,4} (sorted|covered|paid|handled|on (me|us)) ', NULL),
      ('offers_gift', ' (uber|bolt|taxi|cab) ((dey|is|on|ground|ready|waiting|there|will be|go be) )*for (you|whoever|somebody) | (send|book|order|get|call|arrange)~ (uber|bolt|taxi|cab|driver|car) (to|for|and|wey) (pick|carry|bring|fetch|you|whoever) ', c_own),
      ('offers_gift', ' (something|gifts?|rewards?|package|envelope|token|goodies|phone|iphone|wig|hair|shoes?|dress|perfume|jewell?e?ry) ((small|nice|special|dey|is|there|waiting|waits|in|it|ready|wait) )*for (you|whoever) ', NULL),
      ('offers_gift', ' free (food|drinks?|tickets?|lunch|dinner|hotel|trip|transport|ride)~ (for|if|to) (you|whoever|somebody) ', NULL),
      ('on_me', ' (everything|all|expenses?|logistics|bills?|costs?|tab|food|drinks?|tickets?|transport|transportation|fare|tfare|hotel|dinner|lunch|shopping|evening|night|it|its|outing|fun|flex|enjoyment) ((is|are|na|will be|go be|dey|and [^ ,]+) )*(on|by) (me|us) ', NULL),
      ('on_me', ' ((my|our) treat(?! is )|(i|we)~ (treat|treating) (you|whoever|somebody)) ', NULL),
      ('on_me', ' (?<!my )(?<!our )(everything|expenses?|logistics|bills?|costs?|transport|transportation|feeding|accommodation|fare|tfare|hotel) ((is|are|na|will be|go be|dey|fully|already) )*(covered|sorted|paid|handled|refunded|reimbursed|taken care of) ', c_own),
      ('on_me', ' (bills?|tabs?) (is|are|na) mine | i ((will|go|have) )*(got|get|take|carry|hold|pick up) the (bills?|tab) ', c_own || '| (together|ourselves|later) '),
      ('on_me', ' (bring|come with|carry) (only )?(yourself|your ((fine|sweet|sexy|beautiful|pretty) )*(self|body))( [^ ]+){0,8} (the rest|everything) | the rest (is|na|go be|will be) (sorted|covered|handled|mine|paid) |(leave|forget) your (wallet|purse|money) ((at|for) (home|house)|behind) ', NULL),
      ('about_money', ' your (tickets?|food|drinks?|uber|bolt|taxi|cab|transport|fare|hair|meals?)( [^ ,]+){0,6} (covered|sorted|paid|handled|refunded|reimbursed|taken care of|my (responsibility|problem|headache)) ', ' (sure|check|is|are|has|have|get|before|after|once|if|when|until) your '),
      ('on_me', ' tfare ((is|are|na|go|will|be|dey) )*(sent|provided|ready|sure|sorted|covered|available|guaranteed|refunded|paid) ', NULL),
      ('on_me', ' (dont|do not|no|not) (worry|think) (yourself )?(about|for) ((the|your) )?(money|bills?|costs?|payment|expenses?|transport|transportation) ', NULL),
      ('on_me', ' you ((will|go|would|do) )?(no|not|dont|wont|never) ((go|need|have|to|dey|even) )*(spend ((a|any|one|your) )*(dime|kobo|money|naira|anything|cash)|(spend|drop|pay|bring) ((a|any|one|single) )*(dime|kobo|shishi)) ', NULL),
      ('on_me', ' (fully (funded|sponsored|catered)|(fully paid|sponsored|paid) (trip|outing|vacation|date|evening|weekend|night|dinner|lunch|package)) ', NULL),
      -- Sponsors.
      ('sponsor', ' (need|want|find|looking for|look for|searching for|seeking|get|be|am|become|offer|offering|as)~ sponsor(s|ship|ing)? ', NULL),
      ('sponsor', ' sponsor(ed|ing)? ((your|my|our|any|one|two|three|a) )*(you|whoever|somebody|person|people|ladies|girls?|babes?|lady|guests?) ', NULL),
      ('sponsor', ' (financial|financially) ([^ ,]+ )?(support|assist|assistance|help|benefits?|needs?|favou?r|stable|capable|buoyant) ', NULL),
      ('sponsor', ' (mutual|mutually) benefi(t|ts|cial) ', NULL),
      ('sponsor', ' (rich|wealthy|loaded) (man|men|guy|guys|woman|women|lady|ladies|whoever|person|people|boys?|girls?|daddy|mummy|madam|oga|alhaji) ', NULL),
      ('sponsor', ' (generous (man|men|guy|guys|woman|women|lady|whoever|person|people|somebody|giver|spender|heart)|(be|very|is|are) generous|big spenders?) ', ' portions? | with (my|his|her|their) (time|heart|love|advice|laugh|smile) '),
      -- Names of their own for somebody who pays. "Aristo" is one of them and no everyday word; a place
      -- may be called so.
      ('about_money', ' (aristos?|blessers?|sugar (mamas?|moms?|mummy|mummies|mommy|mami|momma|dad|daddy|daddies|papa|boys?|bab(y|e|ies)|girls?|guardian)|glucose (guardian|daddy|mummy|mommy|mama)|((big )?(daddy|daddies)|alhajis?|big boys?) (wanted|needed|only|welcome)|(need|want|looking for) (a |an )?(alhaji|big daddy|big boy)) ', NULL),
      -- French and Kinyarwanda.
      ('other_language', ' (je|on) ((vais|va|peux|peut|veux) )?(te|vous) (paie|paye|paierai|payerai|payer|rembourse|rembourser|sponsorise|sponsoriser) ', NULL),
      ('other_language', ' (je|on) ((vais|va|peux|peut|veux) )?(te|vous) (donne|donner|offre|offrir)~ (argent|francs?|frw|rwf|cadeaux?|amt) ', NULL),
      ('other_language', ' ((paie|paye|payez|sponsorise|sponsorisez) moi|(contre|moyennant)~ (paiement|argent|remuneration|cadeaux?)) ', NULL),
      ('other_language', ' AMT (pour|par|la|l|a la) ((la|une|un|le|ta|ton|votre|cette|toute) )*(nuit|soiree|heure|compagnie|toi|vous|fille|femme|dame|temps) ', c_fair || '|' || c_else),
      ('other_language', ' combien~ (tu|vous) (prends|prenez|demandes|demandez|veux|voulez|coutes) ', NULL),
      ('about_money', ' ((zan|za a|ka|ki|ta|ya|sai) biya|(fun|san|gba|ni) owo|owo (wa|ni|mi)|ugwo|kudi) ', NULL),
      ('other_language', ' (ndakwishyura|nzakwishyura|unyishyura|unyishyure|uzanyishyura|munyishyure|(nguhe|nzaguha|ndaguha|mpa|umpe|uzampa|ampe)~ (amafaranga|frw|rwf|impano|amt)) ', NULL)
    ) r (key, hit, unless)
  LOOP
    CONTINUE WHEN v_rule.key = ANY (v_found);
    v_hit := '(?n)' || replace(replace(replace(v_rule.hit, '~', '( [^ ,]+){0,3}'), 'amt', '(amt|num)'), 'AMT', 'amt');
    IF v ~ v_hit AND (v_rule.unless IS NULL OR EXISTS (
         SELECT 1 FROM regexp_split_to_table(v, '\n') l
         WHERE l ~ v_hit AND l !~ replace(v_rule.unless, '~', '( [^ ,]+){0,3}'))) THEN
      v_found := v_found || v_rule.key;
    END IF;
  END LOOP;

  -- Then every clause, and every part of it between two commas: a sum for somebody or for their time,
  -- a rate, a sum that stands alone, and any other talk of money that is about neither the door nor a
  -- price somewhere.
  RETURN ARRAY(
    SELECT k FROM unnest(v_found) k
    UNION
    SELECT x.key
    FROM regexp_split_to_table(v, '\n') l
    CROSS JOIN LATERAL regexp_split_to_table(l, ',') p
    CROSS JOIN LATERAL (SELECT l ~ c_fair, p ~ v_other) f (fair, other)
    CROSS JOIN LATERAL (VALUES
      ('for_money', p ~ c_person AND p !~ c_gate AND l !~ c_several),
      ('for_money', NOT f.fair AND NOT f.other AND p ~ c_time),
      ('my_price', NOT f.fair AND NOT f.other AND p ~ c_rate AND p !~ ' the (fee|charge|cost) '),
      ('about_money', NOT f.fair AND NOT f.other AND p ~ ' amt ' AND p !~ c_thing AND p !~ c_said
                      AND (l ~ c_wanted OR NOT (l ~ v_other OR l ~ c_thing))),
      ('about_money', NOT f.fair AND NOT f.other
                      AND (p ~ c_talk OR (p ~ c_cost AND p ~ ' (you|your|whoever|somebody|me|her|him) ')))
    ) x (key, hit)
    WHERE x.hit
    ORDER BY 1);
END $$;

-- Whether the numbers in the name of a place could be somebody's phone. An address is full of numbers,
-- each with a word of its own ("Plot 1412, Block 7, 23 Road"), and Meet's rule for phone numbers adds
-- them up. Here they count when they stand together, or when the row begins as a phone number does.
CREATE FUNCTION private.meet_place_has_phone(p_text text)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM regexp_matches(t.digits, '[0-9][0-9 .()+/_-]*', 'g') g (m)
                 WHERE length(regexp_replace(g.m[1], '[^0-9]', '', 'g')) >= 9)
      OR (SELECT r.longest_digits ~ '^0[0-9]{8}' FROM private.meet_digit_runs(t.digits) r)
  FROM (SELECT regexp_replace(regexp_replace(private.meet_normalise_text(p_text),
                 '(?<=[0-9])o|o(?=[0-9])', '0', 'g'),
                 '(?<=[0-9])[il|]|[il|](?=[0-9])', '1', 'g') AS digits) t;
$$;

-- What Meet's own rules are asked about. They would add the numbers of an address up to a phone number,
-- so the name of a place ('place') is read without them when they are nobody's phone.
CREATE FUNCTION private.meet_tag_along_as_read(p_text text, p_country char(2), p_surface text)
RETURNS text
LANGUAGE sql
SET search_path = ''
AS $$
  SELECT CASE WHEN p_surface = 'place'
                   AND private.meet_screen_text(p_text, p_country, 'reach_note') -> 'rule_keys'
                       = '["digit_run"]'::jsonb
                   AND NOT private.meet_place_has_phone(p_text)
              THEN regexp_replace(p_text, '[0-9]', ' ', 'g') ELSE p_text END;
$$;

-- Why a post or a request may not say this, in the words in which every chat of Meet says it
-- ('contact', 'solicitation', 'scam', 'sexual', 'not_allowed'), or NULL when it may. p_surface is
-- 'bio' for what somebody writes and 'place' for the name of a place.
-- What makes a bio wait for a person is refused here instead, because a post is about one evening. Two
-- things of a bio's list are not: "sponsor", "generous" and "runs" are everyday words about an outing,
-- and the rule above, which also knows "aristo", says when they are not; and words about somebody's
-- age, which the caller has asked about first.
CREATE FUNCTION private.meet_tag_along_text_refusal(p_text text, p_country char(2), p_surface text)
RETURNS text
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_screen jsonb;
  v_reason text;
  v_keys   text[];
BEGIN
  IF p_text IS NULL THEN
    RETURN NULL;
  END IF;
  v_screen := private.meet_screen_text(private.meet_tag_along_as_read(p_text, p_country, p_surface),
    p_country, CASE p_surface WHEN 'place' THEN 'reach_note' ELSE p_surface END);
  IF v_screen ->> 'action' = 'block' THEN
    RETURN coalesce(v_screen ->> 'category', 'not_allowed');
  ELSIF v_screen ->> 'action' = 'hold' THEN
    SELECT min(r.category) INTO v_reason FROM public.meet_text_rules r
    WHERE v_screen -> 'rule_keys' ? r.key AND r.key <> 'sponsorship' AND r.category <> 'underage';
    IF v_reason IS NOT NULL THEN
      RETURN v_reason;
    END IF;
  END IF;
  v_keys := private.meet_paid_company(p_text);
  IF p_surface = 'place' THEN
    -- A name and not a sentence: "The Money Museum".
    v_keys := array_remove(v_keys, 'about_money');
  END IF;
  RETURN CASE WHEN cardinality(v_keys) > 0 THEN 'solicitation'
              WHEN private.moderate_text(p_text, p_country) ->> 'action' <> 'allow'
                THEN 'not_allowed' END;
END $$;

-- The same when somebody sends it: NULL when it may be said, or the `reason`, and `restricted_until`
-- when it was one too many. What Meet refuses in every chat counts against its writer as it does there,
-- which `meet_screen_outgoing` keeps a record of; what only Tag along refuses never does. Nothing may
-- raise after this, or the record is lost with the rest.
CREATE FUNCTION private.meet_tag_along_screen(
  p_profile uuid, p_country char(2), p_text text, p_surface text)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_reason text := private.meet_tag_along_text_refusal(p_text, p_country, p_surface);
  v_screen jsonb;
BEGIN
  IF p_text IS NULL THEN
    RETURN NULL;
  END IF;
  v_screen := private.meet_screen_outgoing(p_profile, NULL,
    private.meet_tag_along_as_read(p_text, p_country, p_surface), 'reach_note');
  IF v_screen ->> 'action' <> 'allow' THEN
    v_reason := coalesce(v_screen ->> 'category', 'not_allowed');
  END IF;
  RETURN CASE WHEN v_reason IS NOT NULL THEN
           jsonb_build_object('reason', v_reason, 'restricted_until', v_screen -> 'restricted_until') END;
END $$;

-- Somebody writes that they are under 18. They wait for a person, as when it stands in their profile,
-- and with them everything of theirs; the answer they get is the one everybody gets.
CREATE FUNCTION private.meet_tag_along_says_young(
  p_user uuid, p_subject uuid, p_rules text[], p_words jsonb, p_also_refused text)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  PERFORM private.open_moderation_case('meet_tag_along', p_subject::text, p_user,
    jsonb_build_object('action', 'hold', 'labels',
      jsonb_build_array(
        jsonb_build_object('review', 'text', 'surface', 'tag_along', 'category', 'underage',
                           'rule_keys', to_jsonb(p_rules)),
        jsonb_build_object('snapshot', p_words))
      || CASE WHEN p_also_refused IS NULL THEN '[]'::jsonb
              ELSE jsonb_build_array(jsonb_build_object('also_refused', p_also_refused)) END));
  UPDATE public.meet_profiles mp
  SET hold_reason = coalesce(mp.hold_reason, 'underage_report'),
      hold_at = coalesce(mp.hold_at, now())
  WHERE mp.user_id = p_user;
END $$;

-- ---------------------------------------------------------------------------
-- The gate. One list of questions, in the order in which somebody can answer them: the tick before
-- the plan, so nobody is asked to pay before they know they can take part.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_tag_along_refusal(p_user uuid)
RETURNS text
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_refusal text := private.meet_access_refusal(p_user, 'meet.tag_along', true);
  v_country char(2);
  v_ticked  boolean;
BEGIN
  IF v_refusal IS NOT NULL THEN
    RETURN v_refusal;
  END IF;
  SELECT mp.country_code, mp.photo_verified_at IS NOT NULL INTO v_country, v_ticked
  FROM public.meet_profiles mp WHERE mp.user_id = p_user;
  -- Whoever is accepted is given a chat, so there is no Tag along without chats.
  IF NOT private.meet_flag_on('meet.chat', p_user, v_country) THEN
    RETURN 'ERR_FEATURE_UNAVAILABLE';
  END IF;
  IF NOT v_ticked THEN
    RETURN 'ERR_MEET_VERIFICATION_REQUIRED';
  END IF;
  IF NOT private.meet_has_perk(p_user, 'tag_along') THEN
    RETURN 'ERR_MEET_PERK_REQUIRED';
  END IF;
  RETURN NULL;
END $$;

-- The person who calls. A hold after a report is not said here: they go on, seen by nobody.
CREATE FUNCTION private.meet_require_tag_along(p_user uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_refusal text;
BEGIN
  PERFORM private.meet_require_access(p_user, 'meet.tag_along', true);
  v_refusal := private.meet_tag_along_refusal(p_user);
  IF v_refusal = 'ERR_MEET_PERK_REQUIRED' THEN
    PERFORM private.meet_require_perk(p_user, 'tag_along');
  END IF;
  IF v_refusal IS NOT NULL THEN
    RAISE EXCEPTION '%', v_refusal USING ERRCODE = 'P0001';
  END IF;
  IF EXISTS (SELECT 1 FROM public.meet_profiles mp
             WHERE mp.user_id = p_user AND mp.paused_at IS NOT NULL) THEN
    RAISE EXCEPTION 'ERR_MEET_PROFILE_INCOMPLETE' USING ERRCODE = 'P0001', DETAIL = 'paused';
  END IF;
END $$;

-- Whether somebody takes part right now. A pause, a lapsed plan or a withdrawn tick hides them until
-- it is over; nothing has to be written for that. `p_own` is for what somebody reads about their own
-- posts and requests: Meet does not tell them of a hold, so there it makes no difference.
CREATE FUNCTION private.meet_tag_along_standing(p_profile uuid, p_own boolean DEFAULT false)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce((SELECT mp.paused_at IS NULL AND (p_own OR mp.hold_reason IS NULL)
                      AND private.meet_tag_along_refusal(mp.user_id) IS NULL
                   FROM public.meet_profiles mp WHERE mp.id = p_profile), false);
$$;

-- Two people who know each other from an errand, one of whom asked not to meet such people.
CREATE FUNCTION private.meet_tag_along_apart(p_a uuid, p_b uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.meet_profiles a, public.meet_profiles b
                 WHERE a.id = p_a AND b.id = p_b
                   AND (a.hide_from_errand_contacts OR b.hide_from_errand_contacts)
                   AND private.meet_errand_contacts(a.user_id, b.user_id));
$$;

-- Whether p_viewer may know of p_other here: the rules of the rest of Meet (blocks, holds, a finished
-- profile, the same country), and not somebody they are kept apart from. Age and "show me" are for
-- finding a match and are not asked.
CREATE FUNCTION private.meet_tag_along_sees(p_viewer uuid, p_other uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT private.meet_reachable(p_viewer, p_other, true)
     AND NOT private.meet_tag_along_apart(p_viewer, p_other);
$$;

-- Whether p_viewer can count on p_other, once one has asked the other. No to everything that keeps two
-- people of Meet apart for good, or that only Meet can lift: a block, an end of their match, a hold, a
-- suspension, a refusal. Yes to what somebody can put right themselves: a pause, a lapsed plan, a tick
-- to be renewed, new guidelines to accept. Nothing between the two is over because of those.
CREATE FUNCTION private.meet_tag_along_counts_on(p_viewer uuid, p_other uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.meet_profiles v
    JOIN public.meet_profiles o ON o.id = p_other AND o.country_code = v.country_code
    WHERE v.id = p_viewer AND v.status <> 'removed' AND o.status <> 'removed'
      AND o.hold_reason IS NULL
      AND NOT private.is_blocked_pair(v.user_id, o.user_id)
      AND NOT EXISTS (SELECT 1 FROM public.meet_swipes s
                      WHERE ((s.from_profile_id = v.id AND s.to_profile_id = o.id)
                             OR (s.from_profile_id = o.id AND s.to_profile_id = v.id))
                        AND s.pass_until = 'infinity')
      AND NOT private.meet_account_refused(o.user_id)
      AND NOT private.meet_device_refused(o.user_id)
      AND private.meet_suspended_until(o.user_id) IS NULL);
$$;

-- A post that can be asked about: not begun, not taken, with nothing against it.
CREATE FUNCTION private.meet_tag_along_live(p_post public.meet_tag_alongs)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT p_post.status = 'open' AND p_post.moderation = 'clean' AND p_post.starts_at > now();
$$;

-- The one rule for the list, for the detail and for asking. The caller has answered for p_viewer.
-- Somebody who was declined does not meet the post again; asking again would tell them.
CREATE FUNCTION private.meet_tag_along_shown(p_viewer uuid, p_post public.meet_tag_alongs)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT private.meet_tag_along_live(p_post)
     AND p_post.profile_id <> p_viewer
     AND NOT EXISTS (SELECT 1 FROM public.meet_tag_along_requests r
                     WHERE r.tag_along_id = p_post.id AND r.from_profile_id = p_viewer
                       AND r.status = 'declined')
     AND private.meet_tag_along_sees(p_viewer, p_post.profile_id)
     AND private.meet_tag_along_sees(p_post.profile_id, p_viewer)
     AND private.meet_tag_along_standing(p_post.profile_id);
$$;

-- The two people of an accepted request. They go together as long as each can count on the other, and
-- both read the same about it: nobody waits where nobody will come. When it is over, whoever was there
-- keeps their own page, whatever has happened to them since.
CREATE FUNCTION private.meet_tag_along_agreed(
  p_post public.meet_tag_alongs, p_viewer uuid, p_other uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT p_post.status IN ('filled', 'ended')
     AND private.meet_tag_along_counts_on(p_viewer, p_other)
     AND (p_post.status = 'ended' OR p_post.ends_at <= now()
          OR private.meet_tag_along_counts_on(p_other, p_viewer));
$$;

-- What somebody reads about their own request: waiting, accepted, called_off, withdrawn, or closed for
-- every other way in which it came to nothing. NULL where there is none.
CREATE FUNCTION private.meet_tag_along_word(
  p_post public.meet_tag_alongs, p_request public.meet_tag_along_requests)
RETURNS text
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT CASE p_request.status
    WHEN 'pending' THEN
      CASE WHEN private.meet_tag_along_live(p_post)
                AND private.meet_tag_along_counts_on(p_request.from_profile_id, p_post.profile_id)
                AND NOT private.meet_tag_along_apart(p_request.from_profile_id, p_post.profile_id)
           THEN 'waiting' ELSE 'closed' END
    WHEN 'accepted' THEN
      CASE WHEN private.meet_tag_along_agreed(p_post, p_request.from_profile_id, p_post.profile_id)
           THEN 'accepted'
           WHEN p_post.status = 'ended' OR p_post.ends_at <= now() THEN 'closed'
           ELSE 'called_off' END
    WHEN 'called_off' THEN 'called_off'
    WHEN 'withdrawn' THEN 'withdrawn'
    WHEN 'declined' THEN 'closed'
    WHEN 'expired' THEN 'closed' END;
$$;

-- The requests an author is shown: from people who take part right now. The others wait unseen, and
-- come back by themselves. That the post was reported, or its author is held, is not asked: they
-- would read it here. A loop, because each person is a handful of questions and only the first p_limit
-- are wanted.
CREATE FUNCTION private.meet_tag_along_waiting(p_post public.meet_tag_alongs, p_limit integer)
RETURNS SETOF public.meet_tag_along_requests
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_req   public.meet_tag_along_requests%ROWTYPE;
  v_count integer := 0;
BEGIN
  IF p_post.status <> 'open' OR p_post.starts_at <= now() THEN
    RETURN;
  END IF;
  FOR v_req IN
    SELECT r.* FROM public.meet_tag_along_requests r
    WHERE r.tag_along_id = p_post.id AND r.status = 'pending'
    ORDER BY r.created_at, r.id
  LOOP
    IF private.meet_tag_along_sees(p_post.profile_id, v_req.from_profile_id)
       AND private.meet_tag_along_standing(v_req.from_profile_id) THEN
      RETURN NEXT v_req;
      v_count := v_count + 1;
      EXIT WHEN v_count >= p_limit;
    END IF;
  END LOOP;
END $$;

-- Whether a Tag along lets p_viewer open the profile and the photos of p_other. The two people of an
-- accepted request, as long as it holds. And while both take part: the author of a post that is shown
-- to them, or that they have asked about, and somebody whose request waits with them.
CREATE FUNCTION private.meet_tag_along_tied(p_viewer uuid, p_other uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.meet_tag_along_requests r
                 JOIN public.meet_tag_alongs p ON p.id = r.tag_along_id
                 WHERE r.status = 'accepted' AND r.from_profile_id IN (p_viewer, p_other)
                   AND p.profile_id IN (p_viewer, p_other)
                   AND private.meet_tag_along_agreed(p, p_viewer, p_other))
      OR (private.meet_tag_along_standing(p_viewer, true)
          AND private.meet_tag_along_standing(p_other)
          AND (EXISTS (SELECT 1 FROM public.meet_tag_alongs p
                       WHERE p.profile_id = p_other AND p.status = 'open' AND p.starts_at > now()
                         AND (private.meet_tag_along_shown(p_viewer, p)
                              OR EXISTS (SELECT 1 FROM public.meet_tag_along_requests r
                                         WHERE r.tag_along_id = p.id AND r.status = 'pending'
                                           AND r.from_profile_id = p_viewer
                                           AND private.meet_tag_along_word(p, r) = 'waiting')))
               OR (EXISTS (SELECT 1 FROM public.meet_tag_alongs p
                           JOIN public.meet_tag_along_requests r ON r.tag_along_id = p.id
                           WHERE p.profile_id = p_viewer AND p.status = 'open'
                             AND p.starts_at > now()
                             AND r.from_profile_id = p_other AND r.status = 'pending')
                   AND private.meet_tag_along_sees(p_viewer, p_other))));
$$;

-- ---------------------------------------------------------------------------
-- What is said about a post.
-- ---------------------------------------------------------------------------
-- Whole kilometres to the area of the place, about five kilometres across, never to the place itself:
-- whoever moves their own area about learns the area and no more.
CREATE FUNCTION private.meet_tag_along_km(p_viewer uuid, p_place extensions.geography)
RETURNS integer
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT greatest(1, round(extensions.ST_Distance(
           coalesce(v.distance_point, v.area_point),
           extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(
             extensions.ST_GeoHash(p_place::extensions.geometry, 5)), 4326)::extensions.geography)
         / 1000.0)::integer)
  FROM public.meet_profiles v
  WHERE v.id = p_viewer AND coalesce(v.distance_point, v.area_point) IS NOT NULL;
$$;

-- The day people would name, and its part. One in the morning belongs to the night before.
CREATE FUNCTION private.meet_tag_along_day(p_local timestamp)
RETURNS date
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$ SELECT (p_local - interval '5 hours')::date; $$;

CREATE FUNCTION private.meet_tag_along_part(p_local timestamp)
RETURNS text
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT CASE WHEN extract(hour FROM p_local) BETWEEN 5 AND 11 THEN 'morning'
              WHEN extract(hour FROM p_local) BETWEEN 12 AND 16 THEN 'afternoon'
              WHEN extract(hour FROM p_local) BETWEEN 17 AND 21 THEN 'evening'
              ELSE 'night' END;
$$;

-- Who somebody is, as far as a Tag along says it: never their age, whether they are online, how far
-- away they live, or their login.
CREATE FUNCTION private.meet_tag_along_person(p_viewer uuid, p_other uuid)
RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT jsonb_build_object('profile_id', c.card -> 'profile_id', 'first_name', c.card -> 'first_name',
                            'verified', c.card -> 'verified', 'photo', c.card -> 'photo')
  FROM private.meet_card(p_viewer, p_other, 'lite') AS c(card)
  WHERE c.card IS NOT NULL;
$$;

-- One shape for every reader; what is not theirs to know is NULL. `p_stands` is whether the reader
-- takes part right now, a hold of theirs aside. The rows that matter:
--   role      author, companion (accepted, and the two still go together), asked, other
--   status    open, filled, cancelled, ended for the author and the companion; open or closed for others
--   request   `meet_tag_along_word`. A decline, a filled post, a post that somebody looks at after a
--             report and a block all read `closed`, with the same fields empty, and go on reading it
--             when the post is taken down or called off
-- When an agreed outing is off because of something Meet decided, both read so from that moment; the
-- next sweep writes it down and tells them (`meet_end_parted_tag_alongs`).
CREATE FUNCTION private.meet_tag_along_view(
  p_viewer uuid, p_post public.meet_tag_alongs, p_stands boolean)
RETURNS jsonb
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_role      text;
  v_status    text := p_post.status;
  v_over      boolean;
  v_shown     boolean := false;
  v_exact     boolean := false;
  v_mine      public.meet_tag_along_requests%ROWTYPE;
  v_with      public.meet_tag_along_requests%ROWTYPE;
  v_word      text;
  v_person    jsonb;
  v_waiting   jsonb;
  v_companion jsonb;
  v_hidden    text;
  v_city      text;
  v_zone      text;
  v_local     timestamp;
BEGIN
  SELECT c.name, c.timezone INTO v_city, v_zone FROM public.cities c
  WHERE c.country_code = p_post.country_code AND c.code = p_post.city_code;
  v_local := p_post.starts_at AT TIME ZONE v_zone;

  IF p_post.profile_id = p_viewer THEN
    v_role := 'author';
    v_exact := true;
    IF p_post.status IN ('filled', 'ended') THEN
      SELECT * INTO v_with FROM public.meet_tag_along_requests r
      WHERE r.tag_along_id = p_post.id AND r.status = 'accepted';
      IF v_with.id IS NOT NULL THEN
        IF private.meet_tag_along_agreed(p_post, p_viewer, v_with.from_profile_id) THEN
          v_companion := jsonb_build_object(
            'request_id', v_with.id, 'conversation_id', v_with.conversation_id,
            'person', private.meet_tag_along_person(p_viewer, v_with.from_profile_id));
        ELSIF p_post.status = 'filled' THEN
          v_status := 'open';
        END IF;
      END IF;
    END IF;
    IF p_stands THEN
      SELECT jsonb_agg(jsonb_build_object('request_id', w.id, 'note', w.note,
                                          'created_at', w.created_at, 'person', w.person)
                       ORDER BY w.created_at, w.id)
      INTO v_waiting
      FROM (SELECT r.id, r.note, r.created_at,
                   private.meet_tag_along_person(p_viewer, r.from_profile_id) AS person
            FROM private.meet_tag_along_waiting(p_post, 30) r) w
      WHERE w.person IS NOT NULL;
    END IF;
    -- Why nobody sees an open post, as far as its author may know. A report is never the answer.
    IF v_status = 'open' AND p_post.starts_at > now() THEN
      SELECT CASE WHEN EXISTS (SELECT 1 FROM public.moderation_cases c
                               WHERE c.subject_kind = 'meet_tag_along'
                                 AND c.subject_id = p_post.id::text AND c.status = 'open'
                                 AND c.labels @> '[{"review": "text"}]') THEN 'review'
                  WHEN mp.status <> 'active' THEN 'profile'
                  WHEN mp.paused_at IS NOT NULL THEN 'paused'
                  WHEN mp.photo_verified_at IS NULL THEN 'verification'
                  WHEN NOT private.meet_has_perk(mp.user_id, 'tag_along') THEN 'plan' END
      INTO v_hidden
      FROM public.meet_profiles mp WHERE mp.id = p_viewer;
    END IF;
  ELSE
    SELECT * INTO v_mine FROM public.meet_tag_along_requests r
    WHERE r.tag_along_id = p_post.id AND r.from_profile_id = p_viewer
    ORDER BY r.status IN ('pending', 'accepted') DESC, r.created_at DESC, r.id
    LIMIT 1;
    v_shown := p_stands AND private.meet_tag_along_shown(p_viewer, p_post);
    v_word := private.meet_tag_along_word(p_post, v_mine);
    v_role := CASE WHEN v_word = 'accepted' THEN 'companion'
                   WHEN v_mine.id IS NOT NULL AND (v_word = 'waiting' OR NOT v_shown) THEN 'asked'
                   ELSE 'other' END;
    v_exact := v_role = 'companion';
    v_person := CASE WHEN v_exact OR v_shown
                          OR (v_word = 'waiting' AND p_stands
                              AND private.meet_tag_along_standing(p_post.profile_id))
                     THEN private.meet_tag_along_person(p_viewer, p_post.profile_id) END;
  END IF;
  v_over := v_status = 'ended' OR p_post.ends_at <= now()
            OR (v_status = 'open' AND p_post.starts_at <= now());

  RETURN jsonb_build_object(
    'tag_along_id', p_post.id,
    'role', v_role,
    'status', CASE WHEN NOT v_exact THEN CASE WHEN v_shown OR v_word = 'waiting' THEN 'open'
                                              ELSE 'closed' END
                   WHEN v_status = 'cancelled' THEN 'cancelled'
                   WHEN v_over THEN 'ended'
                   ELSE v_status END,
    'title', p_post.title,
    'note', CASE WHEN v_role = 'author' OR v_shown OR v_word = 'waiting'
                      OR (v_exact AND p_post.moderation <> 'removed') THEN p_post.note END,
    'city_code', p_post.city_code,
    'area_label', v_city,
    'km', CASE WHEN v_role <> 'author' AND (v_exact OR v_shown OR v_word = 'waiting')
               THEN private.meet_tag_along_km(p_viewer, p_post.place_point) END,
    'day', private.meet_tag_along_day(v_local),
    'part_of_day', private.meet_tag_along_part(v_local),
    'hours', ceil(extract(epoch FROM p_post.ends_at - p_post.starts_at) / 3600)::integer,
    'place', CASE WHEN v_exact THEN jsonb_build_object(
                    'name', p_post.place_name,
                    'lat', extensions.ST_Y(p_post.place_point::extensions.geometry),
                    'lng', extensions.ST_X(p_post.place_point::extensions.geometry)) END,
    'starts_at', CASE WHEN v_exact THEN p_post.starts_at END,
    'ends_at', CASE WHEN v_exact THEN p_post.ends_at END,
    'person', v_person,
    'my_request', CASE WHEN v_mine.id IS NOT NULL THEN jsonb_build_object(
                         'request_id', v_mine.id, 'status', v_word, 'note', v_mine.note,
                         'created_at', v_mine.created_at,
                         'conversation_id', CASE WHEN v_exact THEN v_mine.conversation_id END) END,
    'can_ask', v_shown AND v_word IS DISTINCT FROM 'waiting',
    'requests', CASE WHEN v_role = 'author' THEN coalesce(v_waiting, '[]'::jsonb) END,
    'companion', v_companion,
    'hidden_because', v_hidden,
    'unseen', CASE WHEN v_role = 'author' THEN p_post.unseen ELSE coalesce(v_mine.unseen, false) END,
    'created_at', CASE WHEN v_role = 'author' THEN p_post.created_at END);
END $$;

-- ---------------------------------------------------------------------------
-- How a request and a post end. Each step expects the post to be locked by its caller; the post is
-- always locked before its requests, and both before a match or a chat.
-- ---------------------------------------------------------------------------
-- A notice says what happened and links to it: never where, when or who. `request` counts with likes
-- and winks and comes at most once an hour for each post; the rest is about plans somebody has made.
-- `p_agreed` says that the two had agreed to go together. When that is off less than twelve hours
-- before the start, or during the outing, somebody may be on their way, so the notice also comes in
-- quiet hours, like news of an errand; a push that is switched off stays off. `meet_notify` asks only
-- the kind, and no other notice of this kind has to come at night: so this one is written here.
CREATE FUNCTION private.meet_tag_along_tell(
  p_profile uuid, p_event text, p_tag_along uuid, p_agreed boolean DEFAULT false)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_kind   public.notification_kind := (CASE p_event WHEN 'request' THEN 'meet_request'
                                                    ELSE 'meet_account' END)::public.notification_kind;
  v_words  text := 'notification.meet.tag_along.' || p_event;
  v_link   text := '/meet/tag-along/' || p_tag_along::text;
  v_key    text := 'tag_along_' || p_event || ':' || p_tag_along::text;
  v_params jsonb := jsonb_build_object('tag_along_id', p_tag_along);
  v_user   uuid;
  v_id     bigint;
BEGIN
  SELECT mp.user_id INTO v_user FROM public.meet_profiles mp WHERE mp.id = p_profile;
  IF v_user IS NULL THEN
    RETURN;
  END IF;
  IF NOT (p_agreed AND EXISTS (SELECT 1 FROM public.meet_tag_alongs p
                               WHERE p.id = p_tag_along
                                 AND p.starts_at <= now() + interval '12 hours')) THEN
    PERFORM private.meet_notify(v_user, v_kind, v_words || '.title', v_words || '.body', v_params,
      v_link, v_key, CASE p_event WHEN 'request' THEN interval '1 hour' END);
    RETURN;
  END IF;
  v_params := v_params || jsonb_build_object('coalesce', v_key);
  INSERT INTO public.notifications (user_id, kind, title_key, body_key, params, deep_link)
  VALUES (v_user, v_kind, v_words || '.title', v_words || '.body', v_params, v_link)
  RETURNING id INTO v_id;
  PERFORM private.emit_event('user', v_user::text, 'notification.created',
    jsonb_build_object('notification_id', v_id, 'kind', v_kind, 'title_key', v_words || '.title',
                       'body_key', v_words || '.body', 'params', v_params, 'deep_link', v_link,
                       'channels', to_jsonb(private.notification_channels(v_user, 'job_status')),
                       'urgent', true));
END $$;

-- One request ends. By the author's side: a waiting one is closed without a word, and the person who
-- was accepted reads that it was called off. By the side of the person who asked: a waiting one is
-- taken back without a word, and the author reads that they are not coming. NULL is neither side: Meet
-- keeps the two apart, and each of them reads what they would read if the other had said so. The post
-- is open again when it has not begun. Nothing changes once the outing is over.
CREATE FUNCTION private.meet_end_tag_along_request(p_request uuid, p_by_author boolean)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_req  public.meet_tag_along_requests%ROWTYPE;
  v_post public.meet_tag_alongs%ROWTYPE;
BEGIN
  SELECT * INTO v_req FROM public.meet_tag_along_requests r WHERE r.id = p_request FOR UPDATE;
  SELECT * INTO v_post FROM public.meet_tag_alongs p WHERE p.id = v_req.tag_along_id;
  IF v_req.status = 'pending' THEN
    UPDATE public.meet_tag_along_requests r
    SET status = CASE WHEN p_by_author IS FALSE AND v_post.starts_at > now() THEN 'withdrawn'
                      ELSE 'expired' END,
        responded_at = now(), unseen = false
    WHERE r.id = v_req.id;
  ELSIF v_req.status = 'accepted' AND v_post.status = 'filled' AND v_post.ends_at > now() THEN
    UPDATE public.meet_tag_along_requests r
    SET status = CASE WHEN p_by_author IS FALSE THEN 'withdrawn' ELSE 'called_off' END,
        responded_at = now(), unseen = p_by_author IS NOT FALSE
    WHERE r.id = v_req.id;
    UPDATE public.meet_tag_alongs p
    SET status = CASE WHEN p.starts_at > now() THEN 'open' ELSE 'ended' END,
        unseen = p_by_author IS NOT TRUE
    WHERE p.id = v_post.id;
    IF p_by_author IS NOT FALSE THEN
      PERFORM private.meet_tag_along_tell(v_req.from_profile_id, 'called_off', v_post.id, true);
    END IF;
    IF p_by_author IS NOT TRUE THEN
      PERFORM private.meet_tag_along_tell(v_post.profile_id, 'left', v_post.id, true);
    END IF;
  END IF;
END $$;

-- A post whose time has passed: its waiting requests were never answered, and that is all.
CREATE FUNCTION private.meet_close_tag_along(p_tag_along uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  UPDATE public.meet_tag_along_requests r SET status = 'expired', responded_at = now()
  WHERE r.tag_along_id = p_tag_along AND r.status = 'pending';
  UPDATE public.meet_tag_alongs p SET status = 'ended'
  WHERE p.id = p_tag_along AND p.status IN ('open', 'filled');
END $$;

-- A post is called off, and everybody who waits for an answer or was accepted is told. Whoever reads
-- "no longer open" already goes on reading that and hears nothing, or the news would tell them that it
-- was no answer of the author: somebody looks at the post or at its author, or the two are kept apart.
-- That is asked here and not of `meet_tag_along_word`, because a suspension or another country is
-- written down before this runs. One whose time has passed has ended instead: there is nothing left to
-- call off. A filled one has one request left, the accepted one.
CREATE FUNCTION private.meet_call_off_tag_along(p_tag_along uuid)
RETURNS text
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_post  public.meet_tag_alongs%ROWTYPE;
  v_from  uuid;
BEGIN
  SELECT * INTO v_post FROM public.meet_tag_alongs p WHERE p.id = p_tag_along;
  IF v_post.status IN ('cancelled', 'ended') THEN
    RETURN v_post.status;
  END IF;
  IF v_post.ends_at <= now() OR (v_post.status = 'open' AND v_post.starts_at <= now()) THEN
    PERFORM private.meet_close_tag_along(v_post.id);
    RETURN 'ended';
  END IF;
  UPDATE public.meet_tag_alongs p SET status = 'cancelled', cancelled_at = now(), unseen = false
  WHERE p.id = v_post.id;
  UPDATE public.meet_tag_along_requests r SET status = 'expired', responded_at = now()
  WHERE r.tag_along_id = v_post.id AND r.status = 'pending'
    AND (v_post.moderation <> 'clean'
         OR EXISTS (SELECT 1 FROM public.meet_profiles a
                    WHERE a.id = v_post.profile_id AND a.hold_reason IS NOT NULL)
         OR private.meet_tag_along_apart(r.from_profile_id, v_post.profile_id));
  FOR v_from IN
    UPDATE public.meet_tag_along_requests r
    SET status = 'called_off', responded_at = now(), unseen = true
    WHERE r.tag_along_id = v_post.id AND r.status IN ('pending', 'accepted')
    RETURNING r.from_profile_id
  LOOP
    PERFORM private.meet_tag_along_tell(v_from, 'called_off', v_post.id, v_post.status = 'filled');
  END LOOP;
  RETURN 'cancelled';
END $$;

-- ---------------------------------------------------------------------------
-- What the app calls. Reading is for everybody with Meet v5, as far as something is theirs: their
-- own posts and the ones they have asked about stay readable when the plan has run out. Everything
-- about somebody else's post asks the gate first, so nothing says whether a post exists.
-- ---------------------------------------------------------------------------
-- A post is written, or it is answered which field may not say what it says: `status` is 'posted' or
-- 'blocked', and nothing of a refused one is kept.
CREATE FUNCTION public.meet_create_tag_along(
  p_idempotency_key text, p_title text, p_place_name text, p_place_lat double precision,
  p_place_lng double precision, p_starts_at timestamptz, p_ends_at timestamptz, p_note text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_place   text := btrim(regexp_replace(p_place_name, '\s+', ' ', 'g'));
  v_note    text := nullif(btrim(p_note, E' \t\r\n'), '');
  v_me      public.meet_profiles%ROWTYPE;
  v_point   extensions.geography;
  v_city    public.cities%ROWTYPE;
  v_problem text;
  v_young   text[];
  v_also    text;
  v_refused jsonb;
  v_claim   jsonb;
  v_id      uuid;
  v_result  jsonb;
BEGIN
  -- One at a time for each person, and before anything is asked. Two at the same moment would both pass
  -- the limits; and a suspension or a change of country (`meet_end_tag_alongs_of`) either waits here
  -- for what is being written, and ends it, or is seen by the gate.
  PERFORM pg_advisory_xact_lock(hashtextextended('meet_tag_along:' || v_uid::text, 0));
  PERFORM private.meet_require_tag_along(v_uid);
  v_problem := CASE
    WHEN p_title IS NULL OR p_title NOT IN ('food', 'cinema', 'party', 'shopping', 'sport',
                                            'sightseeing', 'other') THEN 'title'
    WHEN v_place IS NULL OR char_length(v_place) NOT BETWEEN 2 AND 200 THEN 'place_name'
    WHEN p_place_lat IS NULL OR p_place_lng IS NULL OR p_place_lat NOT BETWEEN -90 AND 90
         OR p_place_lng NOT BETWEEN -180 AND 180 THEN 'place'
    WHEN p_starts_at IS NULL OR NOT isfinite(p_starts_at) THEN 'starts_at'
    WHEN p_ends_at IS NULL OR NOT isfinite(p_ends_at) THEN 'ends_at'
    WHEN char_length(v_note) > private.meet_cfg_int('meet.tag_along', 'note_max_chars', 300, 20, 1000)
      THEN 'note' END;
  IF v_problem IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = v_problem;
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_create_tag_along',
    jsonb_build_object('title', p_title, 'place_name', v_place, 'lat', p_place_lat,
                       'lng', p_place_lng, 'starts_at', p_starts_at, 'ends_at', p_ends_at,
                       'note', v_note));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  v_problem := CASE
    WHEN p_starts_at < now() + make_interval(
           mins => private.meet_cfg_int('meet.tag_along', 'min_lead_minutes', 60, 0, 10080))
      THEN 'starts_too_soon'
    WHEN p_starts_at > now() + make_interval(
           days => private.meet_cfg_int('meet.tag_along', 'max_ahead_days', 30, 1, 90))
      THEN 'starts_too_late'
    WHEN p_ends_at < p_starts_at + interval '30 minutes' THEN 'stay_too_short'
    WHEN p_ends_at > p_starts_at + make_interval(
           hours => private.meet_cfg_int('meet.tag_along', 'max_stay_hours', 72, 1, 168))
      THEN 'stay_too_long' END;
  IF v_problem IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_MEET_TAG_ALONG_TIME_INVALID' USING ERRCODE = 'P0001', DETAIL = v_problem;
  END IF;
  IF private.meet_restricted_until(v_uid, 'reach') IS NOT NULL
     OR private.meet_restricted_until(v_uid, 'new_conversations') IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_MEET_RESTRICTED' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  IF (SELECT count(*) FROM public.meet_tag_alongs p
      WHERE p.profile_id = v_me.id AND p.status = 'open' AND p.starts_at > now())
     >= private.meet_cfg_int('meet.tag_along', 'max_open', 2, 1, 20) THEN
    RAISE EXCEPTION 'ERR_MEET_TAG_ALONG_LIMIT' USING ERRCODE = 'P0001';
  END IF;
  IF (SELECT count(*) FROM public.meet_tag_alongs p
      WHERE p.profile_id = v_me.id AND p.created_at > now() - interval '24 hours')
     >= private.meet_cfg_int('meet.tag_along', 'per_day', 3, 1, 50) THEN
    RAISE EXCEPTION 'ERR_MEET_DAILY_LIMIT' USING ERRCODE = 'P0001';
  END IF;

  -- The nearest city names the area, and has to be in the member's own country.
  v_point := extensions.ST_SetSRID(extensions.ST_MakePoint(p_place_lng, p_place_lat), 4326)::extensions.geography;
  SELECT c.* INTO v_city FROM public.cities c
  WHERE c.center IS NOT NULL
  ORDER BY extensions.ST_Distance(c.center, v_point), c.code
  LIMIT 1;
  IF v_city.country_code IS DISTINCT FROM v_me.country_code
     OR extensions.ST_Distance(v_city.center, v_point) > 1000000 THEN
    RAISE EXCEPTION 'ERR_LOCATION_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;

  PERFORM private.consume_rate_limit(v_uid, 'meet_tag_along_text',
    private.meet_cfg_int('meet.tag_along', 'texts_per_day', 30, 1, 1000), interval '1 day');
  -- From here nothing raises on purpose: what counts against the writer would be lost with it. An age
  -- is looked for first, in both fields; a school is a place to go to like any other.
  v_young := ARRAY(
    SELECT DISTINCT k.rule_key
    FROM unnest(private.meet_says_under_18(v_note, v_me.country_code)
                || array_remove(private.meet_says_under_18(v_place, v_me.country_code),
                                'school_class')) k (rule_key)
    ORDER BY k.rule_key);
  v_problem := 'place_name';
  IF cardinality(v_young) > 0 THEN
    v_also := coalesce(private.meet_tag_along_text_refusal(v_place, v_me.country_code, 'place'),
                       private.meet_tag_along_text_refusal(v_note, v_me.country_code, 'bio'));
  ELSE
    v_refused := private.meet_tag_along_screen(v_me.id, v_me.country_code, v_place, 'place');
    IF v_refused IS NULL THEN
      v_problem := 'note';
      v_refused := private.meet_tag_along_screen(v_me.id, v_me.country_code, v_note, 'bio');
    END IF;
  END IF;

  IF v_refused IS NULL THEN
    INSERT INTO public.meet_tag_alongs (profile_id, country_code, title, place_name, place_point,
                                        city_code, starts_at, ends_at, note, moderation)
    VALUES (v_me.id, v_me.country_code, p_title, v_place, v_point, v_city.code, p_starts_at,
            p_ends_at, v_note, CASE WHEN cardinality(v_young) > 0 THEN 'held' ELSE 'clean' END)
    RETURNING id INTO v_id;
    IF cardinality(v_young) > 0 THEN
      PERFORM private.meet_tag_along_says_young(v_uid, v_id, v_young, jsonb_build_object(
        'kind', 'tag_along', 'title', p_title, 'text', v_note, 'place_name', v_place), v_also);
    END IF;
  END IF;

  v_result := jsonb_build_object(
    'status', CASE WHEN v_refused IS NULL THEN 'posted' ELSE 'blocked' END, 'tag_along_id', v_id,
    'field', CASE WHEN v_refused IS NOT NULL THEN v_problem END, 'reason', v_refused -> 'reason',
    'restricted_until', v_refused -> 'restricted_until');
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- Other people's open posts, soonest day first. The order is by what a reader may know (day, part of
-- the day, distance), so it says nothing about the exact hour either. `p_after` goes on after the last
-- row of the page before: that row as it came, or only its `day`, `part_of_day`, `km` and
-- `tag_along_id`. They are its place in the order, so nothing is skipped or comes twice when the post
-- itself is gone by then. Fewer rows than asked for: that was the end.
CREATE FUNCTION public.meet_tag_alongs(p_limit integer DEFAULT 30, p_after jsonb DEFAULT NULL)
RETURNS SETOF jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  c_parts constant text[] := ARRAY['morning', 'afternoon', 'evening', 'night'];
  c_last  constant integer := 2147483647;  -- where a post without a distance stands
  v_uid   uuid := private.require_user();
  v_me    public.meet_profiles%ROWTYPE;
  v_day   date;
  v_part  integer;
  v_km    integer;
  v_id    uuid;
  v_post  public.meet_tag_alongs%ROWTYPE;
  v_view  jsonb;
  v_count integer := 0;
BEGIN
  PERFORM private.meet_require_tag_along(v_uid);
  IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 50 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'limit';
  END IF;
  IF p_after <> 'null'::jsonb THEN
    v_day := CASE WHEN p_after ->> 'day' ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
                       AND pg_input_is_valid(p_after ->> 'day', 'date')
                  THEN (p_after ->> 'day')::date END;
    v_part := array_position(c_parts, p_after ->> 'part_of_day');
    v_km := CASE WHEN p_after ->> 'km' IS NULL THEN c_last
                 WHEN p_after ->> 'km' ~ '^[0-9]{1,6}$' THEN (p_after ->> 'km')::integer END;
    v_id := private.try_uuid(p_after ->> 'tag_along_id');
    IF v_day IS NULL OR v_part IS NULL OR v_km IS NULL OR v_id IS NULL THEN
      RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'after';
    END IF;
  END IF;
  SELECT * INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  IF NOT private.meet_tag_along_standing(v_me.id) THEN
    RETURN;
  END IF;
  FOR v_post IN
    SELECT p.*
    FROM public.meet_tag_alongs p
    JOIN public.meet_profiles a ON a.id = p.profile_id
    JOIN public.cities c ON c.country_code = p.country_code AND c.code = p.city_code
    CROSS JOIN LATERAL (
      SELECT private.meet_tag_along_day(p.starts_at AT TIME ZONE c.timezone) AS day,
             array_position(c_parts,
               private.meet_tag_along_part(p.starts_at AT TIME ZONE c.timezone)) AS part,
             coalesce(private.meet_tag_along_km(v_me.id, p.place_point), c_last) AS km) o
    WHERE p.country_code = v_me.country_code AND p.status = 'open' AND p.moderation = 'clean'
      AND p.starts_at > now() AND p.profile_id <> v_me.id
      AND a.status = 'active' AND a.paused_at IS NULL AND a.hold_reason IS NULL
      AND a.photo_verified_at IS NOT NULL
      AND (v_id IS NULL OR (o.day, o.part, o.km, p.id) > (v_day, v_part, v_km, v_id))
    ORDER BY o.day, o.part, o.km, p.id
  LOOP
    v_view := private.meet_tag_along_view(v_me.id, v_post, true);
    IF jsonb_typeof(v_view -> 'person') = 'object' AND v_view ->> 'status' = 'open' THEN
      RETURN NEXT v_view;
      v_count := v_count + 1;
      EXIT WHEN v_count >= p_limit;
    END IF;
  END LOOP;
END $$;

-- The one thing that is said to somebody who does not take part yet: how many people here are looking
-- for company right now. People and not posts, each of them somebody whom the list would show to a
-- member. Blocks are not looked at, or the number would tell who has made one; and whoever has the
-- tick and a plan gets none, because next to their list it would say how many people keep out of it.
-- It stops at 100, which then means "at least 100", because each of them is asked everything that lets
-- somebody take part; MATERIALIZED, or the planner asks it of every profile before it counts. It has a
-- function of its own, because `meet_get_state()` is asked at every start of the app.
CREATE FUNCTION public.meet_tag_along_count()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_country char(2);
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.tag_along', false);
  SELECT coalesce(mp.country_code, p.country_code) INTO v_country
  FROM public.profiles p LEFT JOIN public.meet_profiles mp ON mp.user_id = p.user_id
  WHERE p.user_id = v_uid;
  IF NOT private.meet_tag_along_listed(v_uid, v_country) THEN
    RAISE EXCEPTION 'ERR_FEATURE_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;
  IF private.meet_has_perk(v_uid, 'tag_along')
     AND EXISTS (SELECT 1 FROM public.meet_profiles mp
                 WHERE mp.user_id = v_uid AND mp.photo_verified_at IS NOT NULL) THEN
    RETURN NULL;
  END IF;
  RETURN (
    WITH authors AS MATERIALIZED (
      SELECT DISTINCT a.id
      FROM public.meet_tag_alongs p
      JOIN public.meet_profiles a ON a.id = p.profile_id
      WHERE p.country_code = v_country AND p.status = 'open' AND p.moderation = 'clean'
        AND p.starts_at > now()
        AND a.status = 'active' AND a.paused_at IS NULL AND a.hold_reason IS NULL
        AND a.photo_verified_at IS NOT NULL)
    SELECT count(*)::integer
    FROM (SELECT 1 FROM authors a WHERE private.meet_tag_along_standing(a.id) LIMIT 100) counted);
END $$;

-- One post. Opening it marks its news as seen.
CREATE FUNCTION public.meet_get_tag_along(p_tag_along_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid  uuid := private.require_user();
  v_me   uuid;
  v_post public.meet_tag_alongs%ROWTYPE;
  v_view jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.tag_along', false);
  IF p_tag_along_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  SELECT * INTO v_post FROM public.meet_tag_alongs p WHERE p.id = p_tag_along_id;
  IF v_me IS NULL OR v_post.id IS NULL
     OR (v_post.profile_id <> v_me
         AND NOT EXISTS (SELECT 1 FROM public.meet_tag_along_requests r
                         WHERE r.tag_along_id = v_post.id AND r.from_profile_id = v_me)) THEN
    PERFORM private.meet_require_tag_along(v_uid);
    IF v_post.id IS NULL OR NOT private.meet_tag_along_standing(v_me)
       OR NOT private.meet_tag_along_shown(v_me, v_post) THEN
      RAISE EXCEPTION 'ERR_MEET_TAG_ALONG_NOT_FOUND' USING ERRCODE = 'P0001';
    END IF;
  END IF;
  v_view := private.meet_tag_along_view(v_me, v_post, private.meet_tag_along_standing(v_me, true));
  IF (v_view ->> 'unseen')::boolean THEN
    UPDATE public.meet_tag_alongs p SET unseen = false
    WHERE p.id = v_post.id AND p.profile_id = v_me AND p.unseen;
    UPDATE public.meet_tag_along_requests r SET unseen = false
    WHERE r.tag_along_id = v_post.id AND r.from_profile_id = v_me AND r.unseen;
  END IF;
  RETURN v_view;
END $$;

-- My posts, and the posts I have asked about: what is still to come first, and of that the nearest
-- day. The order goes by what the page says of a request, as the page does: one that reads "no longer
-- open" stands behind, whatever the reason. Opening the page marks the news as seen, but waits for
-- nobody: what somebody is changing at this moment stays news until the next time.
CREATE FUNCTION public.meet_my_tag_alongs()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_me     uuid;
  v_stands boolean;
  v_post   public.meet_tag_alongs%ROWTYPE;
  v_mine   jsonb := '[]'::jsonb;
  v_asked  jsonb := '[]'::jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.tag_along', false);
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  IF v_me IS NOT NULL THEN
    v_stands := private.meet_tag_along_standing(v_me, true);
    FOR v_post IN
      SELECT p.* FROM public.meet_tag_alongs p
      WHERE p.profile_id = v_me
      ORDER BY p.status IN ('open', 'filled') AND p.ends_at > now() DESC,
               abs(extract(epoch FROM p.starts_at - now())), p.id
      LIMIT 50
    LOOP
      v_mine := v_mine || private.meet_tag_along_view(v_me, v_post, v_stands);
    END LOOP;
    FOR v_post IN
      SELECT p.* FROM public.meet_tag_alongs p
      JOIN public.cities c ON c.country_code = p.country_code AND c.code = p.city_code
      WHERE p.id IN (SELECT r.tag_along_id FROM public.meet_tag_along_requests r
                     WHERE r.from_profile_id = v_me)
      ORDER BY EXISTS (SELECT 1 FROM public.meet_tag_along_requests r
                       WHERE r.tag_along_id = p.id AND r.from_profile_id = v_me
                         AND r.status IN ('pending', 'accepted')
                         AND private.meet_tag_along_word(p, r) IN ('waiting', 'accepted'))
               AND p.ends_at > now() DESC,
               abs(private.meet_tag_along_day(p.starts_at AT TIME ZONE c.timezone)
                   - private.meet_tag_along_day(now() AT TIME ZONE c.timezone)), p.id
      LIMIT 50
    LOOP
      v_asked := v_asked || private.meet_tag_along_view(v_me, v_post, v_stands);
    END LOOP;
    UPDATE public.meet_tag_alongs u SET unseen = false
    WHERE u.id IN (
      SELECT p.id FROM public.meet_tag_alongs p
      WHERE p.profile_id = v_me AND p.unseen
        AND p.id IN (SELECT (e ->> 'tag_along_id')::uuid FROM jsonb_array_elements(v_mine) e)
      FOR UPDATE SKIP LOCKED);
    UPDATE public.meet_tag_along_requests u SET unseen = false
    WHERE u.id IN (
      SELECT r.id FROM public.meet_tag_along_requests r
      WHERE r.from_profile_id = v_me AND r.unseen
        AND r.tag_along_id IN (SELECT (e ->> 'tag_along_id')::uuid FROM jsonb_array_elements(v_asked) e)
      FOR UPDATE SKIP LOCKED);
  END IF;
  RETURN jsonb_build_object('mine', v_mine, 'asked', v_asked);
END $$;

-- One tap asks to come. A post that is gone, taken, begun, hidden or never was gives one answer, and
-- so does the post of somebody who has said no.
CREATE FUNCTION public.meet_ask_tag_along(p_idempotency_key text, p_tag_along_id uuid, p_note text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_note    text := nullif(btrim(p_note, E' \t\r\n'), '');
  v_claim   jsonb;
  v_me      public.meet_profiles%ROWTYPE;
  v_post    public.meet_tag_alongs%ROWTYPE;
  v_request uuid;
  v_young   text[] := '{}'::text[];
  v_refused jsonb;
  v_result  jsonb;
BEGIN
  -- As for a new post: one at a time for each person.
  PERFORM pg_advisory_xact_lock(hashtextextended('meet_tag_along:' || v_uid::text, 0));
  PERFORM private.meet_require_tag_along(v_uid);
  IF p_tag_along_id IS NULL
     OR char_length(v_note) > private.meet_cfg_int('meet.tag_along', 'note_max_chars', 300, 20, 1000) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = CASE WHEN p_tag_along_id IS NULL THEN 'tag_along_id' ELSE 'note' END;
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_ask_tag_along',
    jsonb_build_object('tag_along_id', p_tag_along_id, 'note', v_note));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;
  IF private.meet_restricted_until(v_uid, 'reach') IS NOT NULL
     OR private.meet_restricted_until(v_uid, 'new_conversations') IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_MEET_RESTRICTED' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_post FROM public.meet_tag_alongs p WHERE p.id = p_tag_along_id;
  SELECT * INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  IF v_post.id IS NULL OR NOT private.meet_tag_along_standing(v_me.id)
     OR NOT private.meet_tag_along_shown(v_me.id, v_post) THEN
    RAISE EXCEPTION 'ERR_MEET_TAG_ALONG_CLOSED' USING ERRCODE = 'P0001';
  END IF;
  SELECT r.id INTO v_request FROM public.meet_tag_along_requests r
  WHERE r.tag_along_id = v_post.id AND r.from_profile_id = v_me.id AND r.status = 'pending';
  IF v_request IS NULL AND (SELECT count(*) FROM public.meet_tag_along_requests r
                            WHERE r.from_profile_id = v_me.id
                              AND r.created_at > now() - interval '24 hours')
                           >= private.meet_cfg_int('meet.tag_along', 'asks_per_day', 10, 1, 100) THEN
    RAISE EXCEPTION 'ERR_MEET_DAILY_LIMIT' USING ERRCODE = 'P0001';
  END IF;

  IF v_request IS NULL THEN
    -- The words are read before the post is locked: others are asking about it, and its author answers.
    IF v_note IS NOT NULL THEN
      PERFORM private.consume_rate_limit(v_uid, 'meet_tag_along_text',
        private.meet_cfg_int('meet.tag_along', 'texts_per_day', 30, 1, 1000), interval '1 day');
      v_young := private.meet_says_under_18(v_note, v_me.country_code);
      IF cardinality(v_young) = 0 THEN
        v_refused := private.meet_tag_along_screen(v_me.id, v_me.country_code, v_note, 'bio');
      END IF;
    END IF;
    IF v_refused IS NULL THEN
      SELECT * INTO v_post FROM public.meet_tag_alongs p WHERE p.id = p_tag_along_id FOR UPDATE;
      IF v_post.id IS NULL OR NOT private.meet_tag_along_shown(v_me.id, v_post) THEN
        RAISE EXCEPTION 'ERR_MEET_TAG_ALONG_CLOSED' USING ERRCODE = 'P0001';
      END IF;
      INSERT INTO public.meet_tag_along_requests (tag_along_id, from_profile_id, note)
      VALUES (v_post.id, v_me.id, v_note)
      RETURNING id INTO v_request;
      -- Whoever writes that they are under 18 waits for a person, and the author does not meet them.
      IF cardinality(v_young) > 0 THEN
        PERFORM private.meet_tag_along_says_young(v_uid, v_request, v_young, jsonb_build_object(
          'kind', 'tag_along_request', 'title', v_post.title, 'text', v_note),
          private.meet_tag_along_text_refusal(v_note, v_me.country_code, 'bio'));
      ELSE
        PERFORM private.meet_tag_along_tell(v_post.profile_id, 'request', v_post.id);
      END IF;
    END IF;
  END IF;

  v_result := jsonb_build_object(
    'status', CASE WHEN v_refused IS NULL THEN 'sent' ELSE 'blocked' END, 'request_id', v_request,
    'reason', v_refused -> 'reason', 'restricted_until', v_refused -> 'restricted_until');
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- Taking a request back, or not coming after all. Leaving is never locked: it asks neither for the
-- plan nor for the switch, and a request that is already over is answered, not refused. One that
-- reads "no longer open" ends as such, whatever the reason: taking it back says no more than the page.
CREATE FUNCTION public.meet_withdraw_tag_along_request(p_idempotency_key text, p_request_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_req    public.meet_tag_along_requests%ROWTYPE;
  v_post   public.meet_tag_alongs%ROWTYPE;
  v_result jsonb;
BEGIN
  PERFORM private.meet_require_exit(v_uid);
  IF p_request_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_withdraw_tag_along_request',
    jsonb_build_object('request_id', p_request_id));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;
  SELECT r.* INTO v_req
  FROM public.meet_tag_along_requests r
  JOIN public.meet_profiles mp ON mp.id = r.from_profile_id AND mp.user_id = v_uid
  WHERE r.id = p_request_id;
  IF v_req.id IS NULL THEN
    RAISE EXCEPTION 'ERR_MEET_TAG_ALONG_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_post FROM public.meet_tag_alongs p WHERE p.id = v_req.tag_along_id FOR UPDATE;
  SELECT * INTO v_req FROM public.meet_tag_along_requests r WHERE r.id = v_req.id;
  PERFORM private.meet_end_tag_along_request(v_req.id,
    CASE private.meet_tag_along_word(v_post, v_req) WHEN 'closed' THEN true WHEN 'called_off' THEN NULL
                                                    ELSE false END);
  v_result := jsonb_build_object('request_id', v_req.id, 'status',
    (SELECT CASE WHEN r.status IN ('withdrawn', 'called_off') THEN r.status ELSE 'closed' END
     FROM public.meet_tag_along_requests r WHERE r.id = v_req.id));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- Yes or no to somebody who asked. Yes gives the place and the time and opens a chat, and closes the
-- other requests without a word; no is told to nobody. A second yes gives the answer of the first. A
-- yes that cannot be done is answered 'closed' and ends the request, and the answer is the same whether
-- the person took it back or Meet keeps the two apart: an author does not learn of a report that way.
CREATE FUNCTION public.meet_respond_tag_along_request(
  p_idempotency_key text, p_request_id uuid, p_accept boolean)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_me      uuid;
  v_req     public.meet_tag_along_requests%ROWTYPE;
  v_post    public.meet_tag_alongs%ROWTYPE;
  v_asker   uuid;
  v_match   uuid;
  v_conv    uuid;
  v_message bigint;
  v_at      timestamptz;
  v_result  jsonb;
BEGIN
  IF coalesce(p_accept, true) THEN
    PERFORM private.meet_require_tag_along(v_uid);
  ELSE
    PERFORM private.meet_require_exit(v_uid);
  END IF;
  IF p_request_id IS NULL OR p_accept IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_respond_tag_along_request',
    jsonb_build_object('request_id', p_request_id, 'accept', p_accept));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  SELECT p.* INTO v_post FROM public.meet_tag_alongs p
  WHERE p.profile_id = v_me
    AND p.id = (SELECT r.tag_along_id FROM public.meet_tag_along_requests r WHERE r.id = p_request_id)
  FOR UPDATE;
  IF v_post.id IS NULL THEN
    RAISE EXCEPTION 'ERR_MEET_TAG_ALONG_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_req FROM public.meet_tag_along_requests r WHERE r.id = p_request_id FOR UPDATE;

  IF v_req.status = 'accepted' THEN
    v_result := jsonb_build_object('request_id', v_req.id, 'status', 'accepted',
                                   'conversation_id', v_req.conversation_id);
  ELSIF NOT p_accept THEN
    IF v_req.status = 'pending' THEN
      UPDATE public.meet_tag_along_requests r SET status = 'declined', responded_at = now()
      WHERE r.id = v_req.id
      RETURNING * INTO v_req;
    END IF;
    v_result := jsonb_build_object('request_id', v_req.id, 'conversation_id', NULL, 'status',
      CASE WHEN v_req.status = 'declined' THEN 'declined' ELSE 'closed' END);
  END IF;
  IF v_result IS NOT NULL THEN
    PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
    RETURN v_result;
  END IF;

  -- The pair, as for a like: a block that commits before this is seen here, one that comes after it
  -- finds the accepted request and ends it.
  PERFORM pg_advisory_xact_lock(hashtextextended(
    least(v_me, v_req.from_profile_id)::text || greatest(v_me, v_req.from_profile_id)::text, 0));
  IF v_req.status <> 'pending' OR NOT private.meet_tag_along_live(v_post)
     OR NOT private.meet_tag_along_sees(v_me, v_req.from_profile_id)
     OR NOT private.meet_tag_along_sees(v_req.from_profile_id, v_me)
     OR NOT private.meet_tag_along_standing(v_me)
     OR NOT private.meet_tag_along_standing(v_req.from_profile_id) THEN
    UPDATE public.meet_tag_along_requests r SET status = 'expired', responded_at = now()
    WHERE r.id = v_req.id AND r.status = 'pending';
    v_result := jsonb_build_object('request_id', v_req.id, 'status', 'closed',
                                   'conversation_id', NULL);
    PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
    RETURN v_result;
  END IF;

  -- Their live match, or a new one that has begun already: the person who asked wrote first.
  UPDATE public.meet_matches m
  SET status = 'active', engaged_at = coalesce(m.engaged_at, now())
  WHERE m.profile_low = least(v_me, v_req.from_profile_id)
    AND m.profile_high = greatest(v_me, v_req.from_profile_id) AND m.status IN ('pending', 'active')
  RETURNING m.id INTO v_match;
  IF v_match IS NULL THEN
    INSERT INTO public.meet_matches (profile_low, profile_high, origin, expires_at, status, engaged_at)
    VALUES (least(v_me, v_req.from_profile_id), greatest(v_me, v_req.from_profile_id),
            'tag_along_accepted', now(), 'active', now())
    RETURNING id INTO v_match;
  END IF;
  v_conv := private.meet_open_conversation(v_match);
  IF v_req.note IS NOT NULL THEN
    INSERT INTO public.meet_messages (conversation_id, sender_profile_id, kind, body)
    VALUES (v_conv, v_req.from_profile_id, 'text', v_req.note)
    RETURNING meet_messages.id, meet_messages.created_at INTO v_message, v_at;
    UPDATE public.meet_conversations c SET last_message_id = v_message, last_message_at = v_at
    WHERE c.id = v_conv;
    UPDATE public.meet_conversation_members cm
    SET messages_sent = cm.messages_sent + 1,
        last_read_message_id = greatest(cm.last_read_message_id, v_message)
    WHERE cm.conversation_id = v_conv AND cm.profile_id = v_req.from_profile_id;
    PERFORM private.broadcast('meet:' || v_conv::text, 'meet.message',
      jsonb_build_object('conversation_id', v_conv, 'message_id', v_message));
  END IF;

  UPDATE public.meet_tag_along_requests r SET status = 'expired', responded_at = now()
  WHERE r.tag_along_id = v_post.id AND r.status = 'pending' AND r.id <> v_req.id;
  UPDATE public.meet_tag_along_requests r
  SET status = 'accepted', responded_at = now(), unseen = true, conversation_id = v_conv
  WHERE r.id = v_req.id;
  UPDATE public.meet_tag_alongs p SET status = 'filled', unseen = false WHERE p.id = v_post.id;

  SELECT mp.user_id INTO v_asker FROM public.meet_profiles mp WHERE mp.id = v_req.from_profile_id;
  PERFORM private.meet_notify(v_asker, 'meet_match', 'notification.meet.tag_along.accepted.title',
    'notification.meet.tag_along.accepted.body', jsonb_build_object('conversation_id', v_conv),
    '/meet/chats/' || v_conv::text, 'tag_along_accepted:' || v_conv::text, NULL);
  v_result := jsonb_build_object('request_id', v_req.id, 'status', 'accepted',
                                 'conversation_id', v_conv);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- The author calls it off. Everybody who asked or was accepted is told; asking twice is answered.
CREATE FUNCTION public.meet_cancel_tag_along(p_idempotency_key text, p_tag_along_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_id     uuid;
  v_result jsonb;
BEGIN
  PERFORM private.meet_require_exit(v_uid);
  IF p_tag_along_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_cancel_tag_along',
    jsonb_build_object('tag_along_id', p_tag_along_id));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;
  SELECT p.id INTO v_id FROM public.meet_tag_alongs p
  WHERE p.id = p_tag_along_id
    AND p.profile_id = (SELECT mp.id FROM public.meet_profiles mp WHERE mp.user_id = v_uid)
  FOR UPDATE;
  IF v_id IS NULL THEN
    RAISE EXCEPTION 'ERR_MEET_TAG_ALONG_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  v_result := jsonb_build_object('tag_along_id', v_id, 'status', private.meet_call_off_tag_along(v_id));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- ---------------------------------------------------------------------------
-- What the rest of Meet says about it.
-- ---------------------------------------------------------------------------
-- Whether the app shows the feature: the switch and chats are on, Meet has neither turned the person
-- away nor suspended them (the answers `refused`, `unavailable` and `suspension` below), and the steps
-- on the way in can be taken, or have been. Whoever passes the gate is always shown it. The app sells
-- nothing for it before this says so.
CREATE FUNCTION private.meet_tag_along_listed(p_user uuid, p_country char(2))
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT private.meet_flag_on('meet.tag_along', p_user, p_country)
     AND private.meet_flag_on('meet.chat', p_user, p_country)
     AND private.meet_suspended_until(p_user) IS NULL
     AND NOT private.meet_device_refused(p_user)
     AND NOT EXISTS (SELECT 1 FROM public.meet_eligibility e
                     WHERE e.user_id = p_user AND e.status IN ('refused_minor', 'revoked')
                       AND NOT private.meet_age_refusal_lapsed(e))
     AND (private.meet_flag_on('meet.photo_verification', p_user, p_country)
          OR EXISTS (SELECT 1 FROM public.meet_profiles mp
                     WHERE mp.user_id = p_user AND mp.photo_verified_at IS NOT NULL))
     AND (private.meet_flag_on('meet.vip', p_user, p_country)
          OR private.meet_has_perk(p_user, 'tag_along'));
$$;

-- The number on the Tag along card: people waiting for an answer, and news not seen yet.
CREATE FUNCTION private.meet_tag_along_unread(p_profile uuid)
RETURNS integer
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT (coalesce((SELECT sum((SELECT count(*) FROM private.meet_tag_along_waiting(p, 20)))
                    FROM public.meet_tag_alongs p
                    WHERE p.profile_id = p_profile AND p.status = 'open' AND p.starts_at > now()
                      AND private.meet_tag_along_standing(p_profile, true)), 0)
          + (SELECT count(*) FROM public.meet_tag_alongs p
             WHERE p.profile_id = p_profile AND p.unseen)
          + (SELECT count(*) FROM public.meet_tag_along_requests r
             WHERE r.from_profile_id = p_profile AND r.unseen))::integer;
$$;

-- Restated from 20261230120000: the feature at the end of the list, and its number in `unread` where
-- it is listed. With the switch off the answer is what it was.
CREATE OR REPLACE FUNCTION public.meet_get_state()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_country  char(2);
  v_elig     public.meet_eligibility%ROWTYPE;
  v_profile  public.meet_profiles%ROWTYPE;
  v_required integer := private.meet_guidelines_version();
  v_safety   jsonb;
  v_tag_along boolean := false;
BEGIN
  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = v_uid;
  IF NOT private.meet_flag_on('meet.v5', v_uid, v_country) THEN
    RETURN jsonb_build_object('v5', false, 'features', '[]'::jsonb, 'eligibility', NULL,
      'guidelines', NULL, 'profile', NULL, 'restrictions', '[]'::jsonb, 'suspension', NULL,
      'unread', NULL);
  END IF;
  IF v_country IS NULL THEN
    RAISE EXCEPTION 'ERR_COUNTRY_NOT_SET' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_elig FROM public.meet_eligibility e WHERE e.user_id = v_uid;
  IF private.meet_age_refusal_lapsed(v_elig) THEN
    v_elig := NULL;
  END IF;
  SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  v_safety := private.meet_state_safety(v_uid);
  v_tag_along := private.meet_tag_along_listed(v_uid, v_country);
  RETURN jsonb_build_object(
    'v5', true,
    'features', (SELECT coalesce(jsonb_agg(f.name ORDER BY f.n), '[]'::jsonb)
                 FROM unnest(ARRAY['discovery', 'nearby', 'chat', 'statuses', 'games',
                                   'photo_verification', 'vip', 'tag_along'])
                      WITH ORDINALITY f (name, n)
                 WHERE CASE WHEN f.name = 'tag_along' THEN v_tag_along
                            ELSE private.meet_flag_on('meet.' || f.name, v_uid, v_country) END),
    'eligibility', CASE
      WHEN v_elig.status = 'refused_minor' THEN 'refused'
      WHEN v_elig.status = 'revoked' OR private.meet_device_refused(v_uid) THEN 'unavailable'
      WHEN v_elig.status = 'eligible' THEN 'eligible'
      ELSE 'none' END,
    'guidelines', jsonb_build_object(
      'required_version', v_required,
      'accepted_version', v_elig.guidelines_version,
      'url', (private.meet_guidelines_document(v_uid, v_country, v_required)).url),
    'profile', CASE WHEN v_profile.id IS NULL THEN NULL ELSE jsonb_build_object(
      'id', v_profile.id,
      'status', CASE WHEN private.meet_signup_left(v_profile) THEN 'draft'
                     ELSE v_profile.status END,
      'discoverable', v_profile.discoverable,
      'paused', v_profile.paused_at IS NOT NULL,
      'verified', v_profile.photo_verified_at IS NOT NULL,
      'held', v_profile.text_moderation = 'held'
              OR (v_profile.hold_reason IS NOT NULL
                  AND v_profile.hold_reason NOT IN ('child_safety_report', 'underage_report',
                                                    'report_threshold')),
      'completeness', private.meet_profile_completeness(v_profile.id)) END,
    'restrictions', coalesce(v_safety -> 'restrictions', '[]'::jsonb),
    'suspension', v_safety -> 'suspension',
    'unread', private.meet_state_unread(v_profile.id)
              || CASE WHEN v_tag_along THEN jsonb_build_object(
                        'tag_along', private.meet_tag_along_unread(v_profile.id))
                      ELSE '{}'::jsonb END);
END $$;

-- Restated from 20261126120800: a member's approved photos also to somebody a Tag along brings to
-- them, while it does (`meet_tag_along_tied`).
CREATE OR REPLACE FUNCTION private.meet_media_visible_to(p_name text, p_viewer uuid)
RETURNS boolean
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_parts   text[];
  v_profile public.meet_profiles%ROWTYPE;
  v_status  text;
  v_viewer  public.meet_profiles%ROWTYPE;
  v_st      public.meet_statuses%ROWTYPE;
  v_signing boolean := coalesce(current_setting('storage.operation', true), '')
                         IN ('storage.object.sign', 'storage.object.sign_many', 'object.sign',
                             'object.sign_many');
BEGIN
  IF p_viewer IS NULL OR p_viewer IS DISTINCT FROM auth.uid() OR p_name IS NULL THEN
    RETURN false;
  END IF;
  -- Meet v5 M1-PR4: report evidence, staff only.
  IF p_name ~ '^[0-9a-f-]{36}/e/[0-9a-f-]{36}/[0-9a-f-]{36}\.(jpg|png|webp)$' THEN
    v_parts := string_to_array(p_name, '/');
    RETURN EXISTS (
      SELECT 1 FROM public.meet_report_evidence ev
      JOIN public.meet_reports r ON r.id = ev.report_id
      WHERE ev.report_id = private.try_uuid(v_parts[3]) AND p_name = ANY (ev.media_copies)
        AND r.subject_user_id IS DISTINCT FROM p_viewer
        AND private.admin_may_read_user(r.subject_user_id,
                                        ARRAY['meet_moderator']::public.admin_role[]));
  END IF;
  -- Meet v5 M1-PR9: a photo status's files. Staff in scope while it waits or is live; its poster
  -- the same; anybody else only while it is live, unexpired and they are in its audience
  -- (`meet_status_audience`: both ways reachable, a live match or, for `matches_and_admirers`, an
  -- unanswered like), and only with Meet statuses open to them. Signing is staff's alone.
  IF p_name ~ '^[0-9a-f-]{36}/s/[0-9a-f-]{36}\.(jpg|png|webp)$' THEN
    v_parts := string_to_array(p_name, '/');
    SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.id = private.try_uuid(v_parts[1]);
    IF NOT FOUND OR v_profile.status = 'removed' THEN
      RETURN false;
    END IF;
    SELECT s.* INTO v_st FROM public.meet_statuses s
    WHERE s.profile_id = v_profile.id AND s.kind = 'photo'
      AND (s.media_path = p_name OR s.thumb_path = p_name)
    LIMIT 1;
    IF v_st.id IS NULL OR v_st.state NOT IN ('pending_review', 'live') THEN
      RETURN false;
    END IF;
    IF private.admin_may_read_country(v_profile.country_code,
                                      ARRAY['meet_moderator']::public.admin_role[]) THEN
      RETURN true;
    END IF;
    IF v_signing THEN
      RETURN false;
    END IF;
    IF v_profile.user_id = p_viewer THEN
      RETURN true;
    END IF;
    IF v_st.state <> 'live' OR v_st.expires_at <= now() THEN
      RETURN false;
    END IF;
    SELECT * INTO v_viewer FROM public.meet_profiles mp WHERE mp.user_id = p_viewer;
    RETURN FOUND
       AND private.meet_access_refusal(p_viewer, 'meet.statuses', false) IS NULL
       AND private.meet_status_audience(v_viewer.id, v_profile.id, v_st.audience);
  END IF;
  IF p_name !~ '^[0-9a-f-]{36}/(p|pt)/[0-9a-f-]{36}\.(jpg|png|webp)$' THEN
    RETURN false;
  END IF;
  v_parts := string_to_array(p_name, '/');
  SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.id = private.try_uuid(v_parts[1]);
  IF NOT FOUND OR v_profile.status = 'removed' THEN
    RETURN false;
  END IF;
  SELECT ph.status INTO v_status FROM public.meet_photos ph
  WHERE ph.id = private.try_uuid(split_part(v_parts[3], '.', 1))
    AND ph.profile_id = v_profile.id
    AND (ph.media_path = p_name OR ph.thumb_path = p_name);
  IF v_status IS NULL THEN
    RETURN false;
  END IF;
  IF private.admin_may_read_country(v_profile.country_code,
                                    ARRAY['meet_moderator']::public.admin_role[]) THEN
    RETURN v_status IN ('pending_review', 'approved', 'rejected');
  END IF;
  -- Meet v5 M1-PR9: a verification officer in scope compares a waiting selfie with the profile's
  -- photos, and may read them while that profile's attempt waits, not their own; nothing else.
  IF v_status IN ('pending_review', 'approved') AND v_profile.user_id <> p_viewer
     AND private.admin_may_read_country(v_profile.country_code,
                                        ARRAY['verification_officer']::public.admin_role[])
     AND EXISTS (SELECT 1 FROM public.meet_verifications v
                 WHERE v.user_id = v_profile.user_id AND v.status = 'submitted') THEN
    RETURN true;
  END IF;
  IF v_signing THEN
    RETURN false;
  END IF;
  IF v_profile.user_id = p_viewer THEN
    RETURN v_status IN ('pending_review', 'approved', 'rejected');
  END IF;
  IF v_status <> 'approved' THEN
    RETURN false;
  END IF;
  SELECT * INTO v_viewer FROM public.meet_profiles mp WHERE mp.user_id = p_viewer;
  RETURN FOUND
     AND private.meet_access_refusal(p_viewer, 'meet.v5', false) IS NULL
     AND (private.meet_may_view(v_viewer.id, v_profile.id)
          OR private.meet_tag_along_tied(v_viewer.id, v_profile.id));
END $$;

-- Restated from 20261206170000: the profile as well.
CREATE OR REPLACE FUNCTION public.meet_get_profile(p_profile_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_me     uuid;
  v_target uuid;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.v5', false);
  IF p_profile_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  IF p_profile_id = v_me AND EXISTS (SELECT 1 FROM public.meet_profiles mp
                                     WHERE mp.id = v_me AND mp.status <> 'removed') THEN
    RETURN private.meet_card(v_me, v_me, 'full');
  END IF;
  IF v_me IS NULL OR NOT (private.meet_may_view(v_me, p_profile_id)
                          OR private.meet_tag_along_tied(v_me, p_profile_id)) THEN
    RAISE EXCEPTION 'ERR_MEET_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT mp.user_id INTO v_target FROM public.meet_profiles mp WHERE mp.id = p_profile_id;
  INSERT INTO public.meet_profile_view_counts AS vc (profile_id, day, views)
  VALUES (p_profile_id, private.meet_local_today(v_target), 1)
  ON CONFLICT (profile_id, day) DO UPDATE SET views = vc.views + 1;
  IF NOT coalesce((SELECT p.browse_privately FROM public.meet_member_prefs p
                   WHERE p.user_id = v_uid), false) THEN
    INSERT INTO public.meet_profile_visits AS pv (viewed_profile_id, viewer_profile_id)
    VALUES (p_profile_id, v_me)
    ON CONFLICT (viewed_profile_id, viewer_profile_id) DO UPDATE SET visited_at = now();
  END IF;
  RETURN private.meet_card(v_me, p_profile_id, 'full') || jsonb_build_object(
    'conversation_id', (SELECT c.id FROM public.meet_conversations c
                        WHERE c.profile_low = least(v_me, p_profile_id)
                          AND c.profile_high = greatest(v_me, p_profile_id) AND c.status = 'open'),
    'reach', (SELECT CASE WHEN r.status = 'declined' THEN 'not_accepted'
                          WHEN r.from_profile_id = v_me THEN 'sent' ELSE 'received' END
              FROM public.meet_reach_requests r
              WHERE (r.from_profile_id = v_me AND r.to_profile_id = p_profile_id
                     AND ((r.status = 'pending' AND r.expires_at > now())
                          OR (r.status = 'declined' AND r.responded_at > now() - make_interval(
                                days => private.meet_cfg_int('meet.reach', 'decline_cooldown_days', 30, 1, 365)))))
                 OR (r.from_profile_id = p_profile_id AND r.to_profile_id = v_me
                     AND r.status = 'pending' AND r.expires_at > now())
              ORDER BY r.created_at DESC LIMIT 1));
END $$;

-- ---------------------------------------------------------------------------
-- Nobody calls the helpers from outside, and only somebody signed in the functions.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION
  private.meet_says_under_18(text, char),
  private.meet_plain_words(text),
  private.meet_paid_company(text),
  private.meet_place_has_phone(text),
  private.meet_tag_along_as_read(text, char, text),
  private.meet_tag_along_text_refusal(text, char, text),
  private.meet_tag_along_screen(uuid, char, text, text),
  private.meet_tag_along_says_young(uuid, uuid, text[], jsonb, text),
  private.meet_tag_along_refusal(uuid),
  private.meet_require_tag_along(uuid),
  private.meet_tag_along_standing(uuid, boolean),
  private.meet_tag_along_apart(uuid, uuid),
  private.meet_tag_along_sees(uuid, uuid),
  private.meet_tag_along_counts_on(uuid, uuid),
  private.meet_tag_along_live(public.meet_tag_alongs),
  private.meet_tag_along_shown(uuid, public.meet_tag_alongs),
  private.meet_tag_along_agreed(public.meet_tag_alongs, uuid, uuid),
  private.meet_tag_along_word(public.meet_tag_alongs, public.meet_tag_along_requests),
  private.meet_tag_along_waiting(public.meet_tag_alongs, integer),
  private.meet_tag_along_tied(uuid, uuid),
  private.meet_tag_along_km(uuid, extensions.geography),
  private.meet_tag_along_day(timestamp),
  private.meet_tag_along_part(timestamp),
  private.meet_tag_along_person(uuid, uuid),
  private.meet_tag_along_view(uuid, public.meet_tag_alongs, boolean),
  private.meet_tag_along_tell(uuid, text, uuid, boolean),
  private.meet_end_tag_along_request(uuid, boolean),
  private.meet_close_tag_along(uuid),
  private.meet_call_off_tag_along(uuid),
  private.meet_tag_along_listed(uuid, char),
  private.meet_tag_along_unread(uuid)
FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION
  public.meet_create_tag_along(text, text, text, double precision, double precision, timestamptz,
                               timestamptz, text),
  public.meet_tag_alongs(integer, jsonb),
  public.meet_tag_along_count(),
  public.meet_get_tag_along(uuid),
  public.meet_my_tag_alongs(),
  public.meet_ask_tag_along(text, uuid, text),
  public.meet_withdraw_tag_along_request(text, uuid),
  public.meet_respond_tag_along_request(text, uuid, boolean),
  public.meet_cancel_tag_along(text, uuid)
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.meet_create_tag_along(text, text, text, double precision, double precision, timestamptz,
                               timestamptz, text),
  public.meet_tag_alongs(integer, jsonb),
  public.meet_tag_along_count(),
  public.meet_get_tag_along(uuid),
  public.meet_my_tag_alongs(),
  public.meet_ask_tag_along(text, uuid, text),
  public.meet_withdraw_tag_along_request(text, uuid),
  public.meet_respond_tag_along_request(text, uuid, boolean),
  public.meet_cancel_tag_along(text, uuid)
TO authenticated;
