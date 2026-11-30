-- Meet v5 M1, part 7 (`docs/plan/meet-v5-design.md` §1.3 D8, D13, D14; §3.2.6, §4.2 Statuses and
-- Games, §8.2, §8.3, §8.9; §9 M1-PR7; OD-48): 24-hour statuses, icebreaker games inside a match
-- conversation, and the daily question. **No money**: nothing here takes, shows or records a
-- Cowrie; `cost_cowries` is CHECKed to 0 until M2 widens it, and `p_expected_cost` must be 0.
--
--   Statuses    `meet_statuses` and `meet_status_views`. **Never a feed** (D13): a status is seen
--               only by the poster's live matches (`matches`), or also by the people who liked the
--               poster and whom the poster has not passed (`matches_and_admirers`; the spec's
--               "followers", with no follow graph), and both ways reachable at read time
--               (`private.meet_reachable`: blocks either way, holds, an unmatch, suspensions, both
--               people's Meet access). It lives `meet.status.ttl_hours` (24) and is then expired by
--               `meet-sweeps`, which queues `storage.erase_object` for any file it has.
--               **Text only in M1** (OD-48): a photo status needs a photo-verified profile (D13, so
--               `meet.status.photo_requires_verified` can only add to it, never take it away) and a
--               person's review, and photo verification is M1-PR9. Until then `kind 'photo'` answers
--               `ERR_MEET_VERIFICATION_REQUIRED` and, for a verified profile, `ERR_FEATURE_UNAVAILABLE`:
--               the table already carries the media columns and every erasure path handles them,
--               but nothing ingests one, and `meet_media_visible_to` still refuses every `s/` path.
--               Text is screened like a bio (§8.2): a block raises and writes nothing, a hold puts
--               the status in `pending_review` behind a `meet_status` case, which its poster sees.
--   Views       one row per viewer per status. The poster sees a **count** on each of their own
--               statuses, and by name only the viewers they already know: a live match, or somebody
--               who sent them a super interest (already revealed on the Likes tab). An admirer who
--               viewed is counted and never named, because naming them would reveal a like that M1
--               keeps hidden (D14's principle; M2's reveal is a paid perk).
--   Games       `meet_games`, `meet_game_prompts` (curated only: no user-written prompt or dare,
--               nothing sexual, nothing about money; every prompt is `[A]` until a person who
--               speaks the language signs it, OD-50), `meet_game_rounds` and `meet_game_answers`.
--               A round is started inside an open match conversation and appears there as a
--               `game` message; each member answers once, and **neither sees the other's answer
--               until both have answered** (the round is then `revealed`). Free-text answers are
--               screened as `game_answer`; a held one is delivered as answered with its text
--               withheld, opens a `meet_game_answer` case and is never announced to its author.
--               `meet.games.free_rounds_per_day` (5) a person, then `ERR_MEET_DAILY_LIMIT`. A round
--               is not a message: it does not engage a match (transition 3 is a delivered message).
--               Each prompt exists in `en` and `pcm` under one `prompt_key`, and each person reads
--               it in their own language (`profiles.language`), so one round can be played in two.
--   Daily       `meet_daily_questions` (one curated multiple-choice question per country per day,
--   question    chosen deterministically and not repeated within 30 days) and
--               `meet_daily_question_answers`. Answered once. A match's answer is shown only after
--               the caller has answered too, in `meet_daily_question()` and as `daily_answer` on the
--               full card (`private.meet_card`, which M1-PR5 left NULL). Choice only: no free text
--               reaches a stranger's card.
--   Moderation  `meet_status` and `meet_game_answer` join `private.meet_report_subject`,
--               `private.meet_case_content`, `private.meet_case_decided` and `meet_report` (M1-PR4's
--               hand-over). `private.meet_after_block` also drops the pair's status views, and
--               `private.meet_close_conversation_row` expires a closing conversation's waiting rounds.
--
-- Restated whole from their latest definitions, each said again where it is restated:
-- `private.meet_card`, `private.meet_sweeps` (20261126120400); `private.meet_close_conversation_row`,
-- `private.meet_after_block`, `private.meet_report_subject`, `private.meet_case_content`,
-- `private.meet_case_decided`, `public.meet_report`, `private.meet_daily_maintenance` and
-- `private.meet_erase_profile` (20261126120500). The eleven status and game stubs of
-- 20261126120100 get their bodies with the same signatures and grants.
--
-- **1.4.0 calls nothing here**, and no shared object outside Meet changes.

-- ---------------------------------------------------------------------------
-- Tables (§3.2.6). Functions are the only door: no client role, and not the service role, holds a
-- privilege on any of them.
-- ---------------------------------------------------------------------------
CREATE TABLE public.meet_statuses (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  profile_id       uuid NOT NULL REFERENCES public.meet_profiles (id) ON DELETE CASCADE,
  kind             text NOT NULL CHECK (kind IN ('text', 'photo')),
  -- The text of a text status, or a photo's caption.
  body             text CHECK (length(body) BETWEEN 1 AND 200),
  background_key   text CHECK (background_key ~ '^g[1-8]$'),
  -- A photo status's files (M1-PR9): the uploader's inbox copies until ingested, then the
  -- stored copies under the profile's opaque folder, `<profile_id>/s/`.
  inbox_path       text,
  thumb_inbox_path text,
  media_path       text,
  thumb_path       text,
  audience         text NOT NULL DEFAULT 'matches'
                   CHECK (audience IN ('matches', 'matches_and_admirers')),
  state            text NOT NULL
                   CHECK (state IN ('processing', 'pending_review', 'live', 'removed', 'expired')),
  created_at       timestamptz NOT NULL DEFAULT now(),
  expires_at       timestamptz NOT NULL,
  removed_at       timestamptz,
  -- M2 boosts.
  boosted_until    timestamptz,
  CONSTRAINT meet_statuses_text
    CHECK (kind <> 'text' OR (body IS NOT NULL AND background_key IS NOT NULL
                              AND inbox_path IS NULL AND thumb_inbox_path IS NULL
                              AND media_path IS NULL AND thumb_path IS NULL)),
  CONSTRAINT meet_statuses_media
    CHECK ((media_path IS NULL OR media_path ~ ('^' || profile_id::text || '/s/[0-9a-f-]{36}\.(jpg|png|webp)$'))
           AND (thumb_path IS NULL OR thumb_path ~ ('^' || profile_id::text || '/s/[0-9a-f-]{36}\.(jpg|png|webp)$'))),
  CONSTRAINT meet_statuses_removed CHECK ((state = 'removed') = (removed_at IS NOT NULL)),
  CONSTRAINT meet_statuses_expiry CHECK (expires_at > created_at)
);
CREATE INDEX meet_statuses_profile ON public.meet_statuses (profile_id, created_at DESC);
CREATE INDEX meet_statuses_due ON public.meet_statuses (expires_at)
  WHERE state IN ('processing', 'pending_review', 'live');

-- Who saw a status. Never shown whole to anybody: the poster gets a count, and names only for the
-- viewers they already know (`private.meet_status_viewer_known`).
CREATE TABLE public.meet_status_views (
  status_id         uuid NOT NULL REFERENCES public.meet_statuses (id) ON DELETE CASCADE,
  viewer_profile_id uuid NOT NULL REFERENCES public.meet_profiles (id) ON DELETE CASCADE,
  viewed_at         timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (status_id, viewer_profile_id)
);
CREATE INDEX meet_status_views_viewer ON public.meet_status_views (viewer_profile_id);

-- The four games. `min_card` and `min_level` are M2's ladder; in M1 everybody is a member at level
-- 0 (`private.meet_has_card`), so a game seeded above that would be locked for everybody.
CREATE TABLE public.meet_games (
  key       text PRIMARY KEY
            CHECK (key IN ('compatibility_quiz', 'this_or_that', 'daily_question',
                           'light_truth_or_dare')),
  active    boolean NOT NULL DEFAULT true,
  min_card  text NOT NULL DEFAULT 'member'
            CHECK (min_card IN ('member', 'silver', 'gold', 'platinum', 'captain')),
  min_level integer NOT NULL DEFAULT 0 CHECK (min_level >= 0),
  sort      smallint NOT NULL DEFAULT 0
);

-- Curated prompts. One `prompt_key` per question, one row per language: the two members of a round
-- each read it in their own, and the options line up by position. `options` is 2 to 4 labels for
-- a choice, or NULL for a free-text answer (truths and dares only). Never written by a user.
CREATE TABLE public.meet_game_prompts (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  game_key    text NOT NULL REFERENCES public.meet_games (key),
  prompt_key  text NOT NULL CHECK (prompt_key ~ '^[a-z0-9_]{3,60}$'),
  locale      text NOT NULL CHECK (locale IN ('en', 'pcm')),
  prompt      text NOT NULL CHECK (length(prompt) BETWEEN 1 AND 200),
  options     jsonb CHECK (options IS NULL
                           OR (jsonb_typeof(options) = 'array'
                               AND jsonb_array_length(options) BETWEEN 2 AND 4)),
  active      boolean NOT NULL DEFAULT true,
  reviewed_at timestamptz NOT NULL,
  CONSTRAINT meet_game_prompts_locale UNIQUE (prompt_key, locale),
  CONSTRAINT meet_game_prompts_choice
    CHECK ((game_key IN ('compatibility_quiz', 'this_or_that', 'daily_question'))
           = (options IS NOT NULL)),
  CONSTRAINT meet_game_prompts_pair CHECK (game_key <> 'this_or_that' OR jsonb_array_length(options) = 2)
);
CREATE INDEX meet_game_prompts_game ON public.meet_game_prompts (game_key, locale) WHERE active;

-- A round inside one conversation. `started_by_profile` and the answers' `profile_id` are not
-- foreign keys to `meet_profiles`, as a conversation's members are not (20261126120500): deleting
-- a profile must not delete what the other member was sent. The round goes with its conversation.
CREATE TABLE public.meet_game_rounds (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  conversation_id    uuid NOT NULL REFERENCES public.meet_conversations (id) ON DELETE CASCADE,
  game_key           text NOT NULL REFERENCES public.meet_games (key),
  prompt_key         text NOT NULL,
  started_by_profile uuid NOT NULL,
  state              text NOT NULL DEFAULT 'waiting' CHECK (state IN ('waiting', 'revealed', 'expired')),
  -- No money in M1 (decision 2, §8.9): M2 widens this when a round can cost Cowries.
  cost_cowries       integer NOT NULL DEFAULT 0 CHECK (cost_cowries = 0),
  entry_id           bigint,
  -- The `game` message the round appears as.
  message_id         bigint,
  created_at         timestamptz NOT NULL DEFAULT now(),
  expires_at         timestamptz NOT NULL,
  revealed_at        timestamptz,
  CONSTRAINT meet_game_rounds_revealed CHECK ((state = 'revealed') = (revealed_at IS NOT NULL))
);
CREATE INDEX meet_game_rounds_conversation ON public.meet_game_rounds (conversation_id, created_at DESC);
CREATE INDEX meet_game_rounds_due ON public.meet_game_rounds (expires_at) WHERE state = 'waiting';

-- One answer per member per round. `answer` is `{"choice": n}` for a choice and `{}` for free
-- text, which is `answer_text`. `id` is what a report or a case names.
CREATE TABLE public.meet_game_answers (
  id          uuid NOT NULL DEFAULT gen_random_uuid() UNIQUE,
  round_id    uuid NOT NULL REFERENCES public.meet_game_rounds (id) ON DELETE CASCADE,
  profile_id  uuid NOT NULL,
  answer      jsonb NOT NULL CHECK (jsonb_typeof(answer) = 'object'),
  answer_text text CHECK (length(answer_text) BETWEEN 1 AND 150),
  moderation  text NOT NULL DEFAULT 'clean' CHECK (moderation IN ('clean', 'held', 'removed')),
  answered_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (round_id, profile_id),
  CONSTRAINT meet_game_answers_shape CHECK ((answer ? 'choice') <> (answer_text IS NOT NULL))
);
CREATE INDEX meet_game_answers_profile ON public.meet_game_answers (profile_id);

CREATE TABLE public.meet_daily_questions (
  country_code char(2) NOT NULL CHECK (country_code ~ '^[A-Z]{2}$'),
  day          date NOT NULL,
  prompt_key   text NOT NULL,
  PRIMARY KEY (country_code, day)
);

-- Keyed by account, as the daily counters are: deleting and re-creating a Meet profile does not
-- give a second answer today. Erased with the profile (`meet_erase_profile`).
CREATE TABLE public.meet_daily_question_answers (
  user_id     uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  day         date NOT NULL,
  prompt_key  text NOT NULL,
  answer      jsonb NOT NULL CHECK (jsonb_typeof(answer -> 'choice') = 'number'),
  answered_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, day)
);
CREATE INDEX meet_daily_question_answers_day ON public.meet_daily_question_answers (day, prompt_key);

ALTER TABLE public.meet_statuses ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_statuses FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_status_views ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_status_views FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_games ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_games FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_game_prompts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_game_prompts FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_game_rounds ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_game_rounds FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_game_answers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_game_answers FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_daily_questions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_daily_questions FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_daily_question_answers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_daily_question_answers FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.meet_statuses, public.meet_status_views, public.meet_games,
  public.meet_game_prompts, public.meet_game_rounds, public.meet_game_answers,
  public.meet_daily_questions, public.meet_daily_question_answers
  FROM PUBLIC, anon, authenticated, service_role;

-- The day's allowances, kept where every other one is (`meet_daily_counters`, locked FOR UPDATE),
-- so two posts at once cannot both take the last one, and deleting a profile resets nothing.
ALTER TABLE public.meet_daily_counters
  ADD COLUMN statuses_posted integer NOT NULL DEFAULT 0 CHECK (statuses_posted >= 0),
  ADD COLUMN game_rounds     integer NOT NULL DEFAULT 0 CHECK (game_rounds >= 0);

-- ---------------------------------------------------------------------------
-- Reference data (§3 conventions: in the migration, not the seed). Every prompt below is `[A]`:
-- written for this build, checked against §3.2.6's rules (curated, light, nothing sexual, nothing
-- about money or gifts, nothing asking where somebody lives or how to reach them), and **not yet
-- signed by a native Nigerian Pidgin speaker or by the owner** (OD-50). `reviewed_at` records the
-- author's review, not that sign-off. pgTAP 79 runs every prompt and option through the Meet
-- contact filter.
-- ---------------------------------------------------------------------------
INSERT INTO public.meet_games (key, active, min_card, min_level, sort) VALUES
  ('this_or_that', true, 'member', 0, 1),
  ('compatibility_quiz', true, 'member', 0, 2),
  ('light_truth_or_dare', true, 'member', 0, 3),
  ('daily_question', true, 'member', 0, 4);

INSERT INTO public.meet_game_prompts (game_key, prompt_key, locale, prompt, options, reviewed_at)
SELECT p.game_key, p.prompt_key, p.locale, p.prompt, p.options::jsonb, '2026-11-30 00:00:00+00'
FROM (VALUES
  -- This or that: two options.
  ('this_or_that', 'tot_jollof_fried_rice', 'en', 'Jollof rice or fried rice?', '["Jollof rice", "Fried rice"]'),
  ('this_or_that', 'tot_jollof_fried_rice', 'pcm', 'Jollof rice abi fried rice?', '["Jollof rice", "Fried rice"]'),
  ('this_or_that', 'tot_beach_hills', 'en', 'A day at the beach or a walk in the hills?', '["Beach", "Hills"]'),
  ('this_or_that', 'tot_beach_hills', 'pcm', 'Beach day abi make we waka for hill?', '["Beach", "Hill"]'),
  ('this_or_that', 'tot_night_morning', 'en', 'Night owl or early bird?', '["Night owl", "Early bird"]'),
  ('this_or_that', 'tot_night_morning', 'pcm', 'You be night person abi early morning person?', '["Night person", "Morning person"]'),
  ('this_or_that', 'tot_movie_music', 'en', 'Movie night or live music?', '["Movie night", "Live music"]'),
  ('this_or_that', 'tot_movie_music', 'pcm', 'Film night abi live music?', '["Film night", "Live music"]'),
  ('this_or_that', 'tot_plan_flow', 'en', 'Plan everything or go with the flow?', '["Plan it all", "Go with the flow"]'),
  ('this_or_that', 'tot_plan_flow', 'pcm', 'You dey plan everything abi you just dey flow?', '["Plan everything", "Just flow"]'),
  ('this_or_that', 'tot_suya_shawarma', 'en', 'Suya or shawarma?', '["Suya", "Shawarma"]'),
  ('this_or_that', 'tot_suya_shawarma', 'pcm', 'Suya abi shawarma?', '["Suya", "Shawarma"]'),
  ('this_or_that', 'tot_city_quiet', 'en', 'Busy city or quiet town?', '["Busy city", "Quiet town"]'),
  ('this_or_that', 'tot_city_quiet', 'pcm', 'Busy city abi quiet town?', '["Busy city", "Quiet town"]'),
  ('this_or_that', 'tot_cook_eat_out', 'en', 'Cook at home or eat out?', '["Cook at home", "Eat out"]'),
  ('this_or_that', 'tot_cook_eat_out', 'pcm', 'Cook for house abi chop outside?', '["Cook for house", "Chop outside"]'),
  ('this_or_that', 'tot_afrobeats_highlife', 'en', 'Afrobeats or highlife?', '["Afrobeats", "Highlife"]'),
  ('this_or_that', 'tot_afrobeats_highlife', 'pcm', 'Afrobeats abi highlife?', '["Afrobeats", "Highlife"]'),
  ('this_or_that', 'tot_tea_coffee', 'en', 'Tea or coffee?', '["Tea", "Coffee"]'),
  ('this_or_that', 'tot_tea_coffee', 'pcm', 'Tea abi coffee?', '["Tea", "Coffee"]'),
  -- Compatibility quiz: three or four options.
  ('compatibility_quiz', 'cq_weekend', 'en', 'Your ideal weekend?', '["Out with friends", "Resting at home", "Trying something new", "Family time"]'),
  ('compatibility_quiz', 'cq_weekend', 'pcm', 'Which kain weekend you like pass?', '["Hang out with friends", "Rest for house", "Try new thing", "Family time"]'),
  ('compatibility_quiz', 'cq_appreciated', 'en', 'What makes you feel appreciated?', '["Kind words", "Quality time", "A helping hand", "Being listened to"]'),
  ('compatibility_quiz', 'cq_appreciated', 'pcm', 'Wetin dey make you feel say person value you?', '["Sweet words", "Quality time", "Person wey dey help", "Person wey dey listen"]'),
  ('compatibility_quiz', 'cq_disagree', 'en', 'After a disagreement, you prefer to', '["Talk it out straight away", "Cool off, then talk", "Laugh it off"]'),
  ('compatibility_quiz', 'cq_disagree', 'pcm', 'After una quarrel, wetin you like do?', '["Talk am sharp sharp", "Cool down first", "Laugh am off"]'),
  ('compatibility_quiz', 'cq_trip', 'en', 'Dream trip?', '["Somewhere with a beach", "A big new city", "Nature and quiet", "Home to family"]'),
  ('compatibility_quiz', 'cq_trip', 'pcm', 'Which kain trip you dey dream of?', '["Place wey get beach", "Big new city", "Nature and quiet place", "Go home meet family"]'),
  ('compatibility_quiz', 'cq_friday', 'en', 'Friday night plan?', '["Dinner out", "Games night", "Early night"]'),
  ('compatibility_quiz', 'cq_friday', 'pcm', 'Friday night, wetin be the plan?', '["Go chop outside", "Games night", "Sleep early"]'),
  ('compatibility_quiz', 'cq_replies', 'en', 'How fast do you reply to messages?', '["Straight away", "Within the hour", "When I remember"]'),
  ('compatibility_quiz', 'cq_replies', 'pcm', 'How fast you dey reply message?', '["Sharp sharp", "Within one hour", "When I remember"]'),
  -- Light truth or dare: free text, nothing that asks for a photo, a place or a meeting.
  ('light_truth_or_dare', 'ltd_last_cooked', 'en', 'Truth: what is the last thing you cooked?', NULL),
  ('light_truth_or_dare', 'ltd_last_cooked', 'pcm', 'Truth: wetin be the last food wey you cook?', NULL),
  ('light_truth_or_dare', 'ltd_song', 'en', 'Truth: which song is on repeat for you right now?', NULL),
  ('light_truth_or_dare', 'ltd_song', 'pcm', 'Truth: which song you dey play again and again now?', NULL),
  ('light_truth_or_dare', 'ltd_skill', 'en', 'Truth: what is one skill you want to learn this year?', NULL),
  ('light_truth_or_dare', 'ltd_skill', 'pcm', 'Truth: which skill you wan learn this year?', NULL),
  ('light_truth_or_dare', 'ltd_three_emoji', 'en', 'Dare: describe your day in three emoji.', NULL),
  ('light_truth_or_dare', 'ltd_three_emoji', 'pcm', 'Dare: use only three emoji talk how your day be.', NULL),
  ('light_truth_or_dare', 'ltd_cartoon', 'en', 'Truth: what was your favourite cartoon growing up?', NULL),
  ('light_truth_or_dare', 'ltd_cartoon', 'pcm', 'Truth: which cartoon you like pass when you dey grow?', NULL),
  ('light_truth_or_dare', 'ltd_film', 'en', 'Dare: recommend one film to watch this week.', NULL),
  ('light_truth_or_dare', 'ltd_film', 'pcm', 'Dare: recommend one film wey person suppose watch this week.', NULL),
  -- The daily question: choice only, so no free text ever reaches a stranger's card.
  ('daily_question', 'dq_beach_mountains', 'en', 'Beach or mountains?', '["Beach", "Mountains"]'),
  ('daily_question', 'dq_beach_mountains', 'pcm', 'Beach abi mountain?', '["Beach", "Mountain"]'),
  ('daily_question', 'dq_breakfast', 'en', 'Best breakfast?', '["Akara and pap", "Bread and egg", "Yam and egg", "Tea and bread"]'),
  ('daily_question', 'dq_breakfast', 'pcm', 'Which breakfast sweet pass?', '["Akara and pap", "Bread and egg", "Yam and egg", "Tea and bread"]'),
  ('daily_question', 'dq_superpower', 'en', 'Pick a superpower', '["Fly", "Be invisible", "Read minds", "Stop time"]'),
  ('daily_question', 'dq_superpower', 'pcm', 'Pick one power', '["Fly", "Disappear", "Know wetin person dey think", "Stop time"]'),
  ('daily_question', 'dq_rainy_day', 'en', 'Rainy day plan?', '["Sleep", "Films", "Cook something nice"]'),
  ('daily_question', 'dq_rainy_day', 'pcm', 'Rain dey fall, wetin you go do?', '["Sleep", "Watch film", "Cook better food"]'),
  ('daily_question', 'dq_dog_cat', 'en', 'Dog or cat?', '["Dog", "Cat", "Neither"]'),
  ('daily_question', 'dq_dog_cat', 'pcm', 'Dog abi cat?', '["Dog", "Cat", "None"]'),
  ('daily_question', 'dq_season', 'en', 'Best time of year?', '["Dry season", "Rainy season", "Harmattan", "December"]'),
  ('daily_question', 'dq_season', 'pcm', 'Which time for year you like pass?', '["Dry season", "Rainy season", "Harmattan", "December"]'),
  ('daily_question', 'dq_car_music', 'en', 'Music on a road trip?', '["Loud", "Soft", "Silence, please"]'),
  ('daily_question', 'dq_car_music', 'pcm', 'Music for road trip?', '["Loud", "Small small", "No music abeg"]'),
  ('daily_question', 'dq_pepper', 'en', 'How spicy?', '["Very spicy", "A little", "No pepper"]'),
  ('daily_question', 'dq_pepper', 'pcm', 'How much pepper?', '["Plenty pepper", "Small pepper", "No pepper"]'),
  ('daily_question', 'dq_good_morning', 'en', 'Good morning messages: yes or no?', '["Yes, always", "Sometimes", "Not my thing"]'),
  ('daily_question', 'dq_good_morning', 'pcm', 'Good morning message: yes abi no?', '["Yes, every day", "Sometimes", "No be my thing"]'),
  ('daily_question', 'dq_football', 'en', 'Football at the weekend?', '["Watch it", "Play it", "Not for me"]'),
  ('daily_question', 'dq_football', 'pcm', 'Football for weekend?', '["I go watch", "I go play", "No be my thing"]')
) p (game_key, prompt_key, locale, prompt, options);

-- The 18+ gate's fourth layer (§8.1 L4) holds a bio or prompt that reads as written by a child
-- ("jss2", "my mum won't let me", a written age under 18). A status and a free-text game answer are
-- the same person's words in the same place, so the same underage rules hold them too, with the
-- child-safety priority their case gets (`meet_case_priority`). `[A]`: §8.2 lists these terms for
-- bios; extending them is this PR's judgement, reversible by an UPDATE (OD-50).
UPDATE public.meet_text_rules r
SET surfaces = r.surfaces || ARRAY['status', 'game_answer']
WHERE r.category = 'underage' AND r.action = 'hold' AND NOT ('status' = ANY (r.surfaces));

-- ---------------------------------------------------------------------------
-- Small shared pieces.
-- ---------------------------------------------------------------------------

-- The card ladder (§5.7) as a rank, NULL for a name it does not know.
CREATE FUNCTION private.meet_card_rank(p_card text)
RETURNS integer
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT CASE p_card WHEN 'member' THEN 0 WHEN 'silver' THEN 1 WHEN 'gold' THEN 2
                     WHEN 'platinum' THEN 3 WHEN 'captain' THEN 4 END;
$$;

-- Whether a person holds at least a card and a level. M1 has no ladder: everybody eligible is a
-- `member` at level 0 (the seam M2's progression restates). An unknown card name fails closed.
CREATE FUNCTION private.meet_has_card(p_user uuid, p_min_card text, p_min_level integer)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT p_user IS NOT NULL
     AND coalesce(private.meet_card_rank('member')
                    >= private.meet_card_rank(coalesce(p_min_card, 'member')), false)
     AND 0 >= coalesce(p_min_level, 0);
$$;

-- The language a person reads a game in: Nigerian Pidgin when their profile says so, else English.
CREATE FUNCTION private.meet_game_locale(p_user uuid)
RETURNS text
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT CASE WHEN (SELECT p.language FROM public.profiles p WHERE p.user_id = p_user) = 'pcm'
              THEN 'pcm' ELSE 'en' END;
$$;

-- One prompt as `{prompt, options}` in a language, English when that language has none. A retired
-- prompt still answers, so a round started before it was retired still reads.
CREATE FUNCTION private.meet_game_prompt(p_prompt_key text, p_locale text)
RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT jsonb_build_object('prompt', gp.prompt, 'options', gp.options)
  FROM public.meet_game_prompts gp
  WHERE gp.prompt_key = p_prompt_key
  ORDER BY (gp.locale = p_locale) DESC, (gp.locale = 'en') DESC
  LIMIT 1;
$$;

-- Whether two profiles are connected for statuses: a live match (active, or pending and not yet
-- past its time even before the sweep reaches it), or an open conversation no match holds (M2's
-- reach). Symmetric.
CREATE FUNCTION private.meet_status_connected(p_a uuid, p_b uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.meet_matches m
                 WHERE m.profile_low = least(p_a, p_b) AND m.profile_high = greatest(p_a, p_b)
                   AND (m.status = 'active' OR (m.status = 'pending' AND m.expires_at > now())))
      OR EXISTS (SELECT 1 FROM public.meet_conversations c
                 WHERE c.profile_low = least(p_a, p_b) AND c.profile_high = greatest(p_a, p_b)
                   AND c.status = 'open' AND c.match_id IS NULL);
$$;

-- Whether `p_viewer` is in a status's audience (D13): never the poster, both ways reachable now,
-- and connected, or, for `matches_and_admirers`, somebody who likes the poster and whom the poster
-- has not passed. Never anybody else: there is no feed and no follow graph.
CREATE FUNCTION private.meet_status_audience(p_viewer uuid, p_poster uuid, p_audience text)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT p_viewer IS NOT NULL AND p_poster IS NOT NULL AND p_viewer <> p_poster
     AND p_audience IN ('matches', 'matches_and_admirers')
     AND private.meet_reachable(p_viewer, p_poster, false)
     AND private.meet_reachable(p_poster, p_viewer, false)
     AND (private.meet_status_connected(p_viewer, p_poster)
          OR (p_audience = 'matches_and_admirers'
              AND EXISTS (SELECT 1 FROM public.meet_swipes s
                          WHERE s.from_profile_id = p_viewer AND s.to_profile_id = p_poster
                            AND s.action = 'like')
              AND NOT EXISTS (SELECT 1 FROM public.meet_swipes s
                              WHERE s.from_profile_id = p_poster AND s.to_profile_id = p_viewer
                                AND s.action = 'pass')));
$$;

-- Whether a poster may see a viewer's name in their viewer list: somebody they already know, a
-- live match or a super-interest sender, and still reachable both ways. An admirer who viewed is
-- only counted: naming them would reveal a like M1 keeps hidden.
CREATE FUNCTION private.meet_status_viewer_known(p_poster uuid, p_viewer uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT private.meet_reachable(p_poster, p_viewer, false)
     AND private.meet_reachable(p_viewer, p_poster, false)
     AND (private.meet_status_connected(p_poster, p_viewer)
          OR EXISTS (SELECT 1 FROM public.meet_swipes s
                     WHERE s.from_profile_id = p_viewer AND s.to_profile_id = p_poster
                       AND s.action = 'like' AND s.like_kind = 'super_interest'));
$$;

-- A status's files, queued for the storage worker one by one (§2.7), keeping a copy of whatever a
-- report's evidence still needs (as `meet_erase_photo_files` does). A text status has none.
CREATE FUNCTION private.meet_erase_status_files(p_status_id uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_status   public.meet_statuses%ROWTYPE;
  v_owner    uuid;
  v_path     text;
  v_preserve jsonb;
BEGIN
  SELECT s.* INTO v_status FROM public.meet_statuses s WHERE s.id = p_status_id;
  IF v_status.id IS NULL THEN
    RETURN;
  END IF;
  SELECT mp.user_id INTO v_owner FROM public.meet_profiles mp WHERE mp.id = v_status.profile_id;
  FOREACH v_path IN ARRAY array_remove(ARRAY[v_status.media_path, v_status.thumb_path], NULL) LOOP
    SELECT coalesce(jsonb_agg(jsonb_build_object('from', s.src, 'to', s.dst) ORDER BY s.dst),
                    '[]'::jsonb)
    INTO v_preserve
    FROM public.meet_report_evidence ev,
         unnest(ev.media_sources, ev.media_copies) s (src, dst)
    WHERE ev.media_sources @> ARRAY[v_path] AND s.src = v_path;
    PERFORM private.emit_event('storage', v_status.profile_id::text, 'storage.erase_object',
      jsonb_build_object('bucket', 'meet-media', 'path', v_path)
      || CASE WHEN jsonb_array_length(v_preserve) > 0
              THEN jsonb_build_object('preserve', v_preserve) ELSE '{}'::jsonb END);
  END LOOP;
  IF v_owner IS NOT NULL THEN
    FOREACH v_path IN ARRAY array_remove(ARRAY[v_status.inbox_path, v_status.thumb_inbox_path], NULL) LOOP
      PERFORM private.emit_event('storage', v_owner::text, 'storage.erase_object',
        jsonb_build_object('bucket', 'meet-inbox', 'path', v_path));
    END LOOP;
  END IF;
END $$;

-- What a revealed round's answers look like to one member, in their language: who answered, the
-- choice and its label, or the text. Somebody else's held or removed text is withheld (`text`
-- NULL, `withheld` true); a member always reads their own.
CREATE FUNCTION private.meet_round_answers(p_round_id uuid, p_me uuid, p_locale text)
RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'from_me', a.profile_id = p_me,
           'choice', a.answer -> 'choice',
           'label', CASE WHEN a.answer ? 'choice'
                         THEN private.meet_game_prompt(r.prompt_key, p_locale) -> 'options'
                              ->> (a.answer ->> 'choice')::integer END,
           'text', CASE WHEN a.profile_id = p_me OR a.moderation = 'clean' THEN a.answer_text END,
           'withheld', a.profile_id <> p_me AND a.answer_text IS NOT NULL AND a.moderation <> 'clean')
         ORDER BY (a.profile_id = p_me) DESC), '[]'::jsonb)
  FROM public.meet_game_answers a
  JOIN public.meet_game_rounds r ON r.id = a.round_id
  WHERE a.round_id = p_round_id;
$$;

-- Today's question for a country, chosen once (the first call of the day makes it): a curated
-- question not asked there in the last 30 days, else the one asked longest ago, in an order fixed
-- by the country and the day, so two calls at once agree. NULL when there is none to ask.
CREATE FUNCTION private.meet_ensure_daily_question(p_country char(2), p_day date)
RETURNS text
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_key text;
BEGIN
  IF p_country IS NULL OR p_day IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT q.prompt_key INTO v_key FROM public.meet_daily_questions q
  WHERE q.country_code = p_country AND q.day = p_day;
  IF v_key IS NOT NULL THEN
    RETURN v_key;
  END IF;
  SELECT gp.prompt_key INTO v_key
  FROM public.meet_game_prompts gp
  LEFT JOIN LATERAL (SELECT max(q.day) AS last_day FROM public.meet_daily_questions q
                     WHERE q.country_code = p_country AND q.prompt_key = gp.prompt_key) used ON true
  WHERE gp.game_key = 'daily_question' AND gp.active AND gp.locale = 'en'
  ORDER BY (used.last_day IS NOT NULL AND used.last_day > p_day - 30),
           used.last_day NULLS FIRST,
           md5(p_country || p_day::text || gp.prompt_key)
  LIMIT 1;
  IF v_key IS NULL THEN
    RETURN NULL;
  END IF;
  INSERT INTO public.meet_daily_questions (country_code, day, prompt_key)
  VALUES (p_country, p_day, v_key)
  ON CONFLICT (country_code, day) DO NOTHING;
  SELECT q.prompt_key INTO v_key FROM public.meet_daily_questions q
  WHERE q.country_code = p_country AND q.day = p_day;
  RETURN v_key;
END $$;

-- A target's answer to the viewer's question of the day, for the full card: `{prompt, answer}` in
-- the viewer's language, only once the viewer has answered the same question themselves (§4.2:
-- answers are hidden until both have answered). NULL otherwise. Read-only: a card never makes the
-- day's question.
CREATE FUNCTION private.meet_daily_answer_for(p_viewer uuid, p_target uuid)
RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  WITH v AS (
    SELECT mp.user_id, mp.country_code, private.meet_local_today(mp.user_id) AS today,
           private.meet_game_locale(mp.user_id) AS locale
    FROM public.meet_profiles mp WHERE mp.id = p_viewer)
  SELECT jsonb_build_object(
           'prompt', x.pr ->> 'prompt',
           'answer', x.pr -> 'options' ->> (ta.answer ->> 'choice')::integer)
  FROM v
  JOIN public.meet_daily_questions q ON q.country_code = v.country_code AND q.day = v.today
  JOIN public.meet_daily_question_answers mine
    ON mine.user_id = v.user_id AND mine.day = v.today AND mine.prompt_key = q.prompt_key
  JOIN public.meet_profiles t ON t.id = p_target AND t.id <> p_viewer
  JOIN public.meet_daily_question_answers ta
    ON ta.user_id = t.user_id AND ta.day = v.today AND ta.prompt_key = q.prompt_key
  CROSS JOIN LATERAL (SELECT private.meet_game_prompt(q.prompt_key, v.locale) AS pr) x;
$$;

-- ---------------------------------------------------------------------------
-- The card (§4.2 meet_daily_set), restated whole from 20261126120400, its latest definition, with
-- one change: the full card's `daily_answer`, NULL until now, is the target's answer to the
-- viewer's question of the day once the viewer has answered it too
-- (`private.meet_daily_answer_for`). Everything else is as it was:
--   full    the discovery card and `meet_get_profile`
--   lite    a match, a liker, a winker: {profile_id, first_name, age, verified, photo}
--   nearby  lite plus the band, the area label and the activity word
-- Never a distance, a point, a cell, a city code or a presence signal (D20, D21); `active` is
-- 'today', 'this_week' or null, in the target's own day. Gender only when its owner shows it (D5).
-- Approved photos only, and only prompts nobody holds or removed.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_card(p_viewer uuid, p_target uuid, p_shape text)
RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  WITH t AS (
    SELECT mp.*, e.birth_date,
           (now() AT TIME ZONE private.user_timezone(mp.user_id))::date AS local_today,
           c.name AS area_label
    FROM public.meet_profiles mp
    JOIN public.meet_eligibility e ON e.user_id = mp.user_id AND e.status = 'eligible'
    LEFT JOIN public.cities c ON c.country_code = mp.country_code AND c.code = mp.area_city_code
    WHERE mp.id = p_target),
  v AS (SELECT mp.id, mp.interests, mp.area_point FROM public.meet_profiles mp WHERE mp.id = p_viewer),
  photos AS (
    SELECT coalesce(jsonb_agg(jsonb_build_object('photo_id', ph.id, 'path', ph.media_path,
                                                 'thumb_path', ph.thumb_path, 'w', ph.width,
                                                 'h', ph.height) ORDER BY ph.position),
                    '[]'::jsonb) AS all_photos,
           (array_agg(jsonb_build_object('photo_id', ph.id, 'thumb_path', ph.thumb_path)
                      ORDER BY ph.position))[1] AS first_photo
    FROM public.meet_photos ph
    WHERE ph.profile_id = p_target AND ph.status = 'approved'
      AND ph.media_path IS NOT NULL AND ph.thumb_path IS NOT NULL),
  lite AS (
    SELECT t.*, jsonb_build_object(
             'profile_id', t.id,
             'first_name', t.first_name,
             'age', private.meet_age_on(t.birth_date, t.local_today),
             'verified', t.photo_verified_at IS NOT NULL,
             'photo', photos.first_photo) AS j,
           CASE WHEN t.last_active_on >= t.local_today THEN 'today'
                WHEN t.last_active_on >= t.local_today - 6 THEN 'this_week' END AS active,
           private.meet_band_label(extensions.ST_Distance(v.area_point, t.area_point) / 1000.0,
                                   private.meet_distance_bands()) AS band,
           photos.all_photos, v.interests AS viewer_interests
    FROM t CROSS JOIN v CROSS JOIN photos)
  SELECT CASE p_shape
    WHEN 'lite' THEN l.j
    WHEN 'nearby' THEN l.j || jsonb_build_object('distance_band', l.band,
                                                 'area_label', l.area_label, 'active', l.active)
    WHEN 'full' THEN jsonb_build_object(
      'profile_id', l.id,
      'first_name', l.first_name,
      'age', l.j -> 'age',
      'gender', CASE WHEN l.show_gender THEN l.gender END,
      'intent', l.intent,
      'bio', CASE WHEN l.text_moderation = 'clean' THEN l.bio END,
      'interests', to_jsonb(l.interests),
      'shared_interests', to_jsonb(ARRAY(SELECT unnest(l.interests)
                                         INTERSECT SELECT unnest(l.viewer_interests) ORDER BY 1)),
      'distance_band', l.band,
      'area_label', l.area_label,
      'active', l.active,
      'photos', l.all_photos,
      'prompts', (SELECT coalesce(jsonb_agg(jsonb_build_object('key', pr.prompt_key,
                                                               'answer', pr.answer)
                                            ORDER BY pr.position), '[]'::jsonb)
                  FROM public.meet_prompts pr
                  WHERE pr.profile_id = l.id AND pr.moderation = 'clean'),
      'daily_answer', private.meet_daily_answer_for(p_viewer, l.id),
      'verified', l.photo_verified_at IS NOT NULL,
      'tags', to_jsonb(array_remove(ARRAY[
                CASE WHEN l.photo_verified_at IS NOT NULL THEN 'verified' END,
                CASE WHEN l.newcomer_until > now() THEN 'new_here' END], NULL)),
      'super_interest_from_them', EXISTS (
        SELECT 1 FROM public.meet_swipes s
        WHERE s.from_profile_id = l.id AND s.to_profile_id = p_viewer
          AND s.action = 'like' AND s.like_kind = 'super_interest'))
    END
  FROM lite l;
$$;

-- ---------------------------------------------------------------------------
-- Statuses (§4.2 Statuses), replacing the 20261126120100 stubs with the same signatures and
-- grants. A stranger's status is `ERR_MEET_STATUS_NOT_FOUND`, whatever the reason.
-- ---------------------------------------------------------------------------

-- Posts a status (OD-48: text for members in M1). Every refusal raises before anything is
-- written, the screen's included (§8.2: a status is profile text, so a contact or solicitation hit
-- raises and records no strike). A held text goes to `pending_review` behind a `meet_status` case
-- and is shown to nobody until a person clears it; the poster sees the state.
CREATE OR REPLACE FUNCTION public.meet_post_status(
  p_idempotency_key text, p_kind text, p_body text, p_background_key text, p_inbox_path text,
  p_thumb_inbox_path text, p_audience text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_body     text := nullif(btrim(p_body), '');
  v_audience text := coalesce(p_audience, 'matches');
  v_claim    jsonb;
  v_me       public.meet_profiles%ROWTYPE;
  v_day      date;
  v_counter  public.meet_daily_counters%ROWTYPE;
  v_ttl      integer;
  v_verdict  jsonb;
  v_state    text;
  v_status   uuid;
  v_result   jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.statuses', true);
  IF p_kind IS NULL OR p_kind NOT IN ('text', 'photo')
     OR v_audience NOT IN ('matches', 'matches_and_admirers')
     OR length(v_body) > 200
     OR (p_kind = 'text'
         AND (v_body IS NULL OR p_background_key IS NULL OR p_background_key !~ '^g[1-8]$'
              OR p_inbox_path IS NOT NULL OR p_thumb_inbox_path IS NOT NULL))
     OR (p_kind = 'photo'
         AND (p_inbox_path IS NULL OR p_thumb_inbox_path IS NULL OR p_background_key IS NOT NULL)) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- Only a hash of the arguments is kept with the key, never the text.
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_post_status',
    jsonb_build_object('kind', p_kind, 'body', v_body, 'background_key', p_background_key,
                       'inbox_path', p_inbox_path, 'thumb_inbox_path', p_thumb_inbox_path,
                       'audience', v_audience));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;
  SELECT * INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;

  IF NOT private.meet_has_card(v_uid,
       coalesce(private.remote_config_json('meet.status.post_min_card') #>> '{}', 'member'), 0) THEN
    RAISE EXCEPTION 'ERR_MEET_CARD_REQUIRED' USING ERRCODE = 'P0001';
  END IF;
  IF private.meet_restricted_until(v_uid, 'statuses') IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_MEET_RESTRICTED' USING ERRCODE = 'P0001';
  END IF;
  IF p_kind = 'photo' THEN
    -- D13 is binding: the config can add the requirement and never remove it.
    IF v_me.photo_verified_at IS NULL THEN
      RAISE EXCEPTION 'ERR_MEET_VERIFICATION_REQUIRED' USING ERRCODE = 'P0001';
    END IF;
    RAISE EXCEPTION 'ERR_FEATURE_UNAVAILABLE' USING ERRCODE = 'P0001',
      DETAIL = 'photo statuses are built with photo verification (M1-PR9)';
  END IF;

  v_day := private.meet_local_today(v_uid);
  v_counter := private.meet_lock_counters(v_uid, v_day);
  IF v_counter.statuses_posted >= greatest(coalesce(
       private.remote_config_int('meet.status.max_per_day'), 3), 0) THEN
    RAISE EXCEPTION 'ERR_MEET_STATUS_LIMIT' USING ERRCODE = 'P0001';
  END IF;
  -- Raises on a block, before anything is written.
  v_verdict := private.meet_screen_field_verdict(v_body, v_me.country_code, 'status');
  v_state := CASE WHEN v_verdict ->> 'state' = 'held' THEN 'pending_review' ELSE 'live' END;
  v_ttl := least(greatest(coalesce(private.remote_config_int('meet.status.ttl_hours'), 24), 1), 48);

  INSERT INTO public.meet_statuses (profile_id, kind, body, background_key, audience, state,
                                    expires_at)
  VALUES (v_me.id, 'text', v_body, p_background_key, v_audience, v_state,
          now() + make_interval(hours => v_ttl))
  RETURNING id INTO v_status;
  UPDATE public.meet_daily_counters c SET statuses_posted = c.statuses_posted + 1
  WHERE c.user_id = v_uid AND c.day = v_day;
  IF v_state = 'pending_review' THEN
    PERFORM private.open_moderation_case('meet_status', v_status::text, v_uid,
      jsonb_build_object('action', 'hold', 'labels', v_verdict -> 'labels'));
  END IF;

  v_result := jsonb_build_object('status_id', v_status, 'state', v_state);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- Takes one's own status down at once, whatever its state; its files are erased. A way out
-- (`meet_require_exit`), so a suspended person or one with outdated guidelines can still remove
-- what they posted. A case on its held text closes as superseded; a report's case stays for the
-- moderator, who reads the report's evidence.
CREATE OR REPLACE FUNCTION public.meet_delete_status(p_idempotency_key text, p_status_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_status public.meet_statuses%ROWTYPE;
BEGIN
  PERFORM private.meet_require_exit(v_uid);
  IF p_status_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_delete_status',
    jsonb_build_object('status_id', p_status_id));
  IF v_claim IS NOT NULL THEN
    RETURN;
  END IF;
  SELECT s.* INTO v_status
  FROM public.meet_statuses s
  JOIN public.meet_profiles mp ON mp.id = s.profile_id
  WHERE s.id = p_status_id AND mp.user_id = v_uid
  FOR UPDATE OF s;
  IF v_status.id IS NULL THEN
    RAISE EXCEPTION 'ERR_MEET_STATUS_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_status.state <> 'removed' THEN
    UPDATE public.meet_statuses s SET state = 'removed', removed_at = now()
    WHERE s.id = p_status_id;
    PERFORM private.meet_supersede_cases('meet_status', p_status_id::text, true);
    PERFORM private.meet_erase_status_files(p_status_id);
  END IF;
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, NULL);
END $$;

-- The ring at the top of Chats: the caller's own statuses first (with their state, audience and a
-- view count), then everybody whose live status the caller is in the audience of, unseen before
-- seen, most recent first. Candidates are only the caller's live matches and the people the caller
-- likes, so it is one indexed query rather than a scan of every status.
CREATE OR REPLACE FUNCTION public.meet_status_ring()
RETURNS TABLE (profile jsonb, is_me boolean, statuses jsonb)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
  v_me  uuid;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.statuses', false);
  SELECT mp.id INTO v_me FROM public.meet_profiles mp
  WHERE mp.user_id = v_uid AND mp.status <> 'removed';
  IF v_me IS NULL THEN
    RETURN;
  END IF;

  RETURN QUERY
  SELECT private.meet_card(v_me, v_me, 'lite'), true,
         jsonb_agg(jsonb_build_object(
           'id', s.id, 'kind', s.kind, 'body', s.body, 'background_key', s.background_key,
           'media_path', s.media_path, 'thumb_path', s.thumb_path, 'expires_at', s.expires_at,
           'seen', true, 'state', s.state, 'audience', s.audience,
           'view_count', (SELECT count(*)::integer FROM public.meet_status_views w
                          WHERE w.status_id = s.id))
           ORDER BY s.created_at)
  FROM public.meet_statuses s
  WHERE s.profile_id = v_me AND s.state IN ('processing', 'pending_review', 'live')
    AND s.expires_at > now()
  HAVING count(*) > 0;

  RETURN QUERY
  SELECT x.card, false, x.items
  FROM (
    SELECT s.profile_id,
           private.meet_card(v_me, s.profile_id, 'lite') AS card,
           jsonb_agg(jsonb_build_object(
             'id', s.id, 'kind', s.kind, 'body', s.body, 'background_key', s.background_key,
             'media_path', s.media_path, 'thumb_path', s.thumb_path, 'expires_at', s.expires_at,
             'seen', w.status_id IS NOT NULL)
             ORDER BY s.created_at) AS items,
           bool_and(w.status_id IS NOT NULL) AS all_seen,
           max(s.created_at) AS latest
    FROM (SELECT CASE WHEN m.profile_low = v_me THEN m.profile_high ELSE m.profile_low END AS poster
          FROM public.meet_matches m
          WHERE (m.profile_low = v_me OR m.profile_high = v_me) AND m.status IN ('pending', 'active')
          UNION
          SELECT sw.to_profile_id FROM public.meet_swipes sw
          WHERE sw.from_profile_id = v_me AND sw.action = 'like') cand
    JOIN public.meet_statuses s
      ON s.profile_id = cand.poster AND s.state = 'live' AND s.expires_at > now()
    LEFT JOIN public.meet_status_views w ON w.status_id = s.id AND w.viewer_profile_id = v_me
    WHERE private.meet_status_audience(v_me, s.profile_id, s.audience)
    GROUP BY s.profile_id) x
  WHERE x.card IS NOT NULL
  ORDER BY x.all_seen, x.latest DESC, x.profile_id
  LIMIT 100;
END $$;

-- Records that the caller saw a status. Idempotent on the primary key, so it takes no key. One's
-- own status records nothing. Anything the caller is not in the audience of, or that is no longer
-- live, is not found.
CREATE OR REPLACE FUNCTION public.meet_view_status(p_status_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_me     uuid;
  v_status public.meet_statuses%ROWTYPE;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.statuses', false);
  IF p_status_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT mp.id INTO v_me FROM public.meet_profiles mp
  WHERE mp.user_id = v_uid AND mp.status <> 'removed';
  SELECT s.* INTO v_status FROM public.meet_statuses s WHERE s.id = p_status_id;
  IF v_me IS NOT NULL AND v_status.profile_id = v_me THEN
    RETURN;
  END IF;
  IF v_me IS NULL OR v_status.id IS NULL OR v_status.state <> 'live'
     OR v_status.expires_at <= now()
     OR NOT private.meet_status_audience(v_me, v_status.profile_id, v_status.audience) THEN
    RAISE EXCEPTION 'ERR_MEET_STATUS_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  INSERT INTO public.meet_status_views (status_id, viewer_profile_id)
  VALUES (p_status_id, v_me)
  ON CONFLICT (status_id, viewer_profile_id) DO NOTHING;
END $$;

-- Who saw one of the caller's statuses, by name: only the viewers the poster already knows (a live
-- match or a super-interest sender, still reachable both ways), most recent first, each as a small
-- card plus `viewed_at`. Everybody else who viewed is in the ring's `view_count` and nowhere else.
CREATE OR REPLACE FUNCTION public.meet_status_viewers(p_status_id uuid)
RETURNS SETOF jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
  v_me  uuid;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.statuses', false);
  IF p_status_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT s.profile_id INTO v_me
  FROM public.meet_statuses s
  JOIN public.meet_profiles mp ON mp.id = s.profile_id
  WHERE s.id = p_status_id AND mp.user_id = v_uid;
  IF v_me IS NULL THEN
    RAISE EXCEPTION 'ERR_MEET_STATUS_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  RETURN QUERY
  SELECT x.card || jsonb_build_object('viewed_at', x.viewed_at)
  FROM (SELECT private.meet_card(v_me, w.viewer_profile_id, 'lite') AS card, w.viewed_at,
               w.viewer_profile_id
        FROM public.meet_status_views w
        WHERE w.status_id = p_status_id
          AND private.meet_status_viewer_known(v_me, w.viewer_profile_id)) x
  WHERE x.card IS NOT NULL
  ORDER BY x.viewed_at DESC, x.viewer_profile_id;
END $$;

-- ---------------------------------------------------------------------------
-- Games (§4.2 Games), replacing the 20261126120100 stubs with the same signatures and grants.
-- ---------------------------------------------------------------------------

-- The games one can start in a chat (the daily question is played on its own screen), with what
-- holds one back: `card_required` (M2's ladder; nobody in M1), then `daily_limit`. Free in M1:
-- `cost` is 0.
CREATE OR REPLACE FUNCTION public.meet_game_catalogue()
RETURNS TABLE (key text, available boolean, locked_reason text, free_rounds_left integer,
               cost integer)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid  uuid := private.require_user();
  v_used integer;
  v_left integer;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.games', false);
  SELECT c.game_rounds INTO v_used FROM public.meet_daily_counters c
  WHERE c.user_id = v_uid AND c.day = private.meet_local_today(v_uid);
  v_left := greatest(greatest(coalesce(private.remote_config_int('meet.games.free_rounds_per_day'),
                                       5), 0) - coalesce(v_used, 0), 0);
  RETURN QUERY
  SELECT g.key,
         private.meet_has_card(v_uid, g.min_card, g.min_level) AND v_left > 0,
         CASE WHEN NOT private.meet_has_card(v_uid, g.min_card, g.min_level) THEN 'card_required'
              WHEN v_left = 0 THEN 'daily_limit' END,
         v_left,
         0
  FROM public.meet_games g
  WHERE g.active AND g.key <> 'daily_question'
  ORDER BY g.sort, g.key;
END $$;

-- Starts a round in an open conversation: a curated prompt the pair has played least (never one
-- they have played while another is left), shown as a `game` message from the caller. Refusals all
-- raise before anything is written. The other member is notified as for a message.
CREATE OR REPLACE FUNCTION public.meet_start_game(
  p_idempotency_key text, p_conversation_id uuid, p_game_key text,
  p_expected_cost integer DEFAULT 0)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_game    public.meet_games%ROWTYPE;
  v_claim   jsonb;
  v_mine    public.meet_conversation_members%ROWTYPE;
  v_peer    public.meet_conversation_members%ROWTYPE;
  v_conv    public.meet_conversations%ROWTYPE;
  v_match   public.meet_matches%ROWTYPE;
  v_day     date;
  v_counter public.meet_daily_counters%ROWTYPE;
  v_prompt  text;
  v_ttl     integer;
  v_round   uuid;
  v_message bigint;
  v_at      timestamptz;
  v_text    jsonb;
  v_result  jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.games', false);
  IF p_conversation_id IS NULL OR p_game_key IS NULL OR p_expected_cost IS DISTINCT FROM 0 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT g.* INTO v_game FROM public.meet_games g WHERE g.key = p_game_key;
  IF v_game.key IS NULL OR NOT v_game.active OR v_game.key = 'daily_question' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'game';
  END IF;
  -- A round lives in a chat: with Meet chat closed to the caller there is nowhere to play it.
  IF private.meet_access_refusal(v_uid, 'meet.chat', false) IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_FEATURE_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_start_game',
    jsonb_build_object('conversation_id', p_conversation_id, 'game_key', p_game_key,
                       'expected_cost', p_expected_cost));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT * INTO v_mine FROM public.meet_conversation_members cm
  WHERE cm.conversation_id = p_conversation_id AND cm.user_id = v_uid;
  IF v_mine.conversation_id IS NULL THEN
    RAISE EXCEPTION 'ERR_MEET_CONVERSATION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  -- Locks in the order every other path takes them: the match, then the conversation.
  SELECT * INTO v_conv FROM public.meet_conversations c WHERE c.id = p_conversation_id;
  IF v_conv.match_id IS NOT NULL THEN
    SELECT * INTO v_match FROM public.meet_matches m WHERE m.id = v_conv.match_id FOR UPDATE;
  END IF;
  SELECT * INTO v_conv FROM public.meet_conversations c WHERE c.id = p_conversation_id FOR UPDATE;
  SELECT * INTO v_peer FROM public.meet_conversation_members cm
  WHERE cm.conversation_id = p_conversation_id AND cm.profile_id <> v_mine.profile_id;
  -- The same test, and the same answer, as `meet_send_message`.
  IF v_conv.status <> 'open'
     OR (v_match.id IS NOT NULL
         AND NOT (v_match.status = 'active'
                  OR (v_match.status = 'pending' AND v_match.expires_at > now())))
     OR v_peer.profile_id IS NULL
     OR NOT private.meet_reachable(v_mine.profile_id, v_peer.profile_id, false)
     OR NOT private.meet_reachable(v_peer.profile_id, v_mine.profile_id, false) THEN
    RAISE EXCEPTION 'ERR_MEET_CONVERSATION_CLOSED' USING ERRCODE = 'P0001';
  END IF;
  IF private.meet_restricted_until(v_uid, 'messages') IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_MEET_RESTRICTED' USING ERRCODE = 'P0001';
  END IF;
  IF NOT private.meet_has_card(v_uid, v_game.min_card, v_game.min_level) THEN
    RAISE EXCEPTION 'ERR_MEET_CARD_REQUIRED' USING ERRCODE = 'P0001';
  END IF;
  v_day := private.meet_local_today(v_uid);
  v_counter := private.meet_lock_counters(v_uid, v_day);
  IF v_counter.game_rounds >= greatest(coalesce(
       private.remote_config_int('meet.games.free_rounds_per_day'), 5), 0) THEN
    RAISE EXCEPTION 'ERR_MEET_DAILY_LIMIT' USING ERRCODE = 'P0001';
  END IF;
  SELECT gp.prompt_key INTO v_prompt
  FROM public.meet_game_prompts gp
  WHERE gp.game_key = p_game_key AND gp.active AND gp.locale = 'en'
  ORDER BY (SELECT count(*) FROM public.meet_game_rounds r
            WHERE r.conversation_id = p_conversation_id AND r.prompt_key = gp.prompt_key),
           random()
  LIMIT 1;
  IF v_prompt IS NULL THEN
    RAISE EXCEPTION 'ERR_FEATURE_UNAVAILABLE' USING ERRCODE = 'P0001', DETAIL = 'no prompts';
  END IF;
  v_ttl := least(greatest(coalesce(private.remote_config_int('meet.games.round_ttl_hours'), 24), 1), 72);

  INSERT INTO public.meet_game_rounds (conversation_id, game_key, prompt_key, started_by_profile,
                                       expires_at)
  VALUES (p_conversation_id, p_game_key, v_prompt, v_mine.profile_id,
          now() + make_interval(hours => v_ttl))
  RETURNING id INTO v_round;
  INSERT INTO public.meet_messages (conversation_id, sender_profile_id, kind, body, payload)
  VALUES (p_conversation_id, v_mine.profile_id, 'game', NULL, jsonb_build_object('round_id', v_round))
  RETURNING meet_messages.id, meet_messages.created_at INTO v_message, v_at;
  UPDATE public.meet_game_rounds r SET message_id = v_message WHERE r.id = v_round;
  UPDATE public.meet_conversations c SET last_message_id = v_message, last_message_at = v_at
  WHERE c.id = p_conversation_id;
  UPDATE public.meet_conversation_members cm
  SET last_read_message_id = greatest(cm.last_read_message_id, v_message)
  WHERE cm.conversation_id = p_conversation_id AND cm.profile_id = v_mine.profile_id;
  UPDATE public.meet_daily_counters c SET game_rounds = c.game_rounds + 1
  WHERE c.user_id = v_uid AND c.day = v_day;

  PERFORM private.broadcast('meet:' || p_conversation_id::text, 'meet.message',
    jsonb_build_object('conversation_id', p_conversation_id, 'message_id', v_message));
  IF NOT v_peer.muted THEN
    PERFORM private.meet_notify(v_peer.user_id, 'meet_message', 'notification.meet.message.title',
      'notification.meet.message.body', jsonb_build_object('conversation_id', p_conversation_id),
      '/meet/chats/' || p_conversation_id::text, 'message:' || p_conversation_id::text,
      interval '10 minutes');
  END IF;

  v_text := private.meet_game_prompt(v_prompt, private.meet_game_locale(v_uid));
  v_result := jsonb_build_object('round_id', v_round, 'game_key', p_game_key,
                                 'prompt', v_text ->> 'prompt', 'options', v_text -> 'options',
                                 'message_id', v_message);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- Answers a round once. A choice is `{"choice": n}`, a free-text answer `{"text": "..."}`, which
-- is screened like profile text (§8.2: a block raises, nothing is written, no strike). Neither
-- member sees the other's answer until both have answered; then the round is `revealed` and both
-- apps are told on the channel. A held text is still an answer: the round can reveal, its text is
-- withheld from the other member, and a `meet_game_answer` case opens that its author is never
-- told about (`review: hold`, as a held chat message). An answer reaches the other member, so it
-- passes the gates a message does: Meet chat open to the caller, a live match (a pending one before
-- its `expires_at`), and, for free text, no `messages` restriction. A choice is a curated label and
-- carries nothing a restriction exists to stop.
CREATE OR REPLACE FUNCTION public.meet_answer_game(p_idempotency_key text, p_round_id uuid, p_answer jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_claim    jsonb;
  v_round    public.meet_game_rounds%ROWTYPE;
  v_conv     public.meet_conversations%ROWTYPE;
  v_match    public.meet_matches%ROWTYPE;
  v_mine     public.meet_conversation_members%ROWTYPE;
  v_peer     uuid;
  v_country  char(2);
  v_options  jsonb;
  v_text     text;
  v_choice   integer;
  v_verdict  jsonb;
  v_answer   uuid;
  v_held     boolean := false;
  v_answered integer;
  v_state    text;
  v_result   jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.games', false);
  IF p_round_id IS NULL OR p_answer IS NULL OR jsonb_typeof(p_answer) <> 'object' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- As `meet_start_game`: with Meet chat closed to the caller the round's chat is too.
  IF private.meet_access_refusal(v_uid, 'meet.chat', false) IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_FEATURE_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_answer_game',
    jsonb_build_object('round_id', p_round_id, 'answer', p_answer));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT r.* INTO v_round FROM public.meet_game_rounds r WHERE r.id = p_round_id;
  SELECT * INTO v_mine FROM public.meet_conversation_members cm
  WHERE cm.conversation_id = v_round.conversation_id AND cm.user_id = v_uid;
  -- Locks in the order every other path takes them: the match, then the conversation, then the
  -- round.
  SELECT c.* INTO v_conv FROM public.meet_conversations c WHERE c.id = v_round.conversation_id;
  IF v_conv.match_id IS NOT NULL THEN
    SELECT m.* INTO v_match FROM public.meet_matches m WHERE m.id = v_conv.match_id FOR SHARE;
  END IF;
  SELECT c.* INTO v_conv FROM public.meet_conversations c
  WHERE c.id = v_round.conversation_id FOR SHARE;
  -- A round from before the conversation was last reopened belongs to the match that ended.
  IF v_round.id IS NULL OR v_mine.conversation_id IS NULL OR v_round.created_at < v_conv.opened_at THEN
    RAISE EXCEPTION 'ERR_MEET_ROUND_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT r.* INTO v_round FROM public.meet_game_rounds r WHERE r.id = p_round_id FOR UPDATE;
  SELECT cm.profile_id INTO v_peer FROM public.meet_conversation_members cm
  WHERE cm.conversation_id = v_round.conversation_id AND cm.profile_id <> v_mine.profile_id;
  IF v_conv.status <> 'open' OR v_peer IS NULL
     OR (v_match.id IS NOT NULL
         AND NOT (v_match.status = 'active'
                  OR (v_match.status = 'pending' AND v_match.expires_at > now())))
     OR NOT private.meet_reachable(v_mine.profile_id, v_peer, false)
     OR NOT private.meet_reachable(v_peer, v_mine.profile_id, false)
     OR v_round.state <> 'waiting' OR v_round.expires_at <= now()
     OR EXISTS (SELECT 1 FROM public.meet_game_answers a
                WHERE a.round_id = p_round_id AND a.profile_id = v_mine.profile_id) THEN
    RAISE EXCEPTION 'ERR_MEET_ROUND_CLOSED' USING ERRCODE = 'P0001';
  END IF;

  v_options := private.meet_game_prompt(v_round.prompt_key, 'en') -> 'options';
  IF jsonb_typeof(v_options) = 'array' THEN
    IF NOT (p_answer ? 'choice') OR (SELECT count(*) FROM jsonb_object_keys(p_answer)) <> 1
       OR jsonb_typeof(p_answer -> 'choice') <> 'number'
       OR (p_answer ->> 'choice') !~ '^[0-9]$'
       OR (p_answer ->> 'choice')::integer >= jsonb_array_length(v_options) THEN
      RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'answer';
    END IF;
    v_choice := (p_answer ->> 'choice')::integer;
  ELSE
    v_text := btrim(p_answer ->> 'text');
    IF NOT (p_answer ? 'text') OR (SELECT count(*) FROM jsonb_object_keys(p_answer)) <> 1
       OR jsonb_typeof(p_answer -> 'text') <> 'string'
       OR v_text IS NULL OR length(v_text) NOT BETWEEN 1 AND 150 THEN
      RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'answer';
    END IF;
    -- Before the screen, so a refusal records nothing (as `meet_send_message`).
    IF private.meet_restricted_until(v_uid, 'messages') IS NOT NULL THEN
      RAISE EXCEPTION 'ERR_MEET_RESTRICTED' USING ERRCODE = 'P0001';
    END IF;
    SELECT mp.country_code INTO v_country FROM public.meet_profiles mp
    WHERE mp.id = v_mine.profile_id;
    -- Raises on a block, before anything is written.
    v_verdict := private.meet_screen_field_verdict(v_text, v_country, 'game_answer');
    v_held := v_verdict ->> 'state' = 'held';
  END IF;

  INSERT INTO public.meet_game_answers (round_id, profile_id, answer, answer_text, moderation)
  VALUES (p_round_id, v_mine.profile_id,
          CASE WHEN v_choice IS NOT NULL THEN jsonb_build_object('choice', v_choice)
               ELSE '{}'::jsonb END,
          v_text, CASE WHEN v_held THEN 'held' ELSE 'clean' END)
  RETURNING id INTO v_answer;
  IF v_held THEN
    PERFORM private.open_moderation_case('meet_game_answer', v_answer::text, v_uid,
      jsonb_build_object('action', 'hold', 'labels',
        (SELECT coalesce(jsonb_agg(l || jsonb_build_object('review', 'hold')), '[]'::jsonb)
         FROM jsonb_array_elements(v_verdict -> 'labels') l)
        || jsonb_build_array(jsonb_build_object(
             'review', 'hold', 'surface', 'game_answer',
             -- The case keeps its own copy: the round goes with its conversation's purge, and
             -- that does not wait for a moderator.
             'snapshot', jsonb_build_object('text', v_text, 'round_id', p_round_id,
                                            'prompt_key', v_round.prompt_key,
                                            'answered_at', now())))));
  END IF;

  SELECT count(*) INTO v_answered FROM public.meet_game_answers a WHERE a.round_id = p_round_id;
  v_state := 'waiting';
  IF v_answered >= 2 THEN
    UPDATE public.meet_game_rounds r SET state = 'revealed', revealed_at = now()
    WHERE r.id = p_round_id;
    v_state := 'revealed';
  END IF;
  PERFORM private.broadcast('meet:' || v_round.conversation_id::text, 'meet.game',
    jsonb_build_object('round_id', p_round_id));

  v_result := jsonb_build_object(
    'state', v_state,
    'answers', CASE WHEN v_state = 'revealed'
                    THEN private.meet_round_answers(p_round_id, v_mine.profile_id,
                                                    private.meet_game_locale(v_uid)) END);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- One round as the caller sees it, in their language: the prompt and options, its state (a
-- waiting round past its time reads `expired` before the sweep reaches it), the caller's own
-- answer, whether the other member has answered (never what), and both answers once revealed.
-- Readable while the conversation is (`meet_chat_peer_visible`, as `meet_messages`).
CREATE OR REPLACE FUNCTION public.meet_get_round(p_round_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_round  public.meet_game_rounds%ROWTYPE;
  v_conv   public.meet_conversations%ROWTYPE;
  v_mine   uuid;
  v_peer   uuid;
  v_locale text;
  v_text   jsonb;
  v_state  text;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.games', false);
  IF p_round_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT r.* INTO v_round FROM public.meet_game_rounds r WHERE r.id = p_round_id;
  SELECT c.* INTO v_conv FROM public.meet_conversations c WHERE c.id = v_round.conversation_id;
  SELECT cm.profile_id INTO v_mine FROM public.meet_conversation_members cm
  WHERE cm.conversation_id = v_round.conversation_id AND cm.user_id = v_uid;
  SELECT cm.profile_id INTO v_peer FROM public.meet_conversation_members cm
  WHERE cm.conversation_id = v_round.conversation_id AND cm.profile_id <> v_mine;
  IF v_round.id IS NULL OR v_mine IS NULL OR v_peer IS NULL
     OR v_round.created_at < v_conv.opened_at
     OR NOT private.meet_chat_peer_visible(v_mine, v_peer, v_conv.closed_reason) THEN
    RAISE EXCEPTION 'ERR_MEET_ROUND_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  v_locale := private.meet_game_locale(v_uid);
  v_text := private.meet_game_prompt(v_round.prompt_key, v_locale);
  v_state := CASE WHEN v_round.state = 'waiting' AND v_round.expires_at <= now() THEN 'expired'
                  ELSE v_round.state END;
  RETURN jsonb_build_object(
    'round_id', v_round.id,
    'conversation_id', v_round.conversation_id,
    'game_key', v_round.game_key,
    'prompt', v_text ->> 'prompt',
    'options', v_text -> 'options',
    'state', v_state,
    'expires_at', v_round.expires_at,
    'started_by_me', v_round.started_by_profile = v_mine,
    'my_answer', (SELECT jsonb_build_object(
                           'choice', a.answer -> 'choice',
                           'label', CASE WHEN a.answer ? 'choice'
                                         THEN v_text -> 'options' ->> (a.answer ->> 'choice')::integer END,
                           'text', a.answer_text)
                  FROM public.meet_game_answers a
                  WHERE a.round_id = v_round.id AND a.profile_id = v_mine),
    'peer_answered', EXISTS (SELECT 1 FROM public.meet_game_answers a
                             WHERE a.round_id = v_round.id AND a.profile_id = v_peer),
    'answers', CASE WHEN v_round.state = 'revealed'
                    THEN private.meet_round_answers(v_round.id, v_mine, v_locale) END);
END $$;

-- Today's question in the caller's country and language, the caller's answer, and the answers of
-- their live matches, which are shown only once the caller has answered (a match who has not
-- answered is simply absent). Needs no active profile: it is what the app shows while the first
-- photo waits for review. NULL when there is no question to ask.
CREATE OR REPLACE FUNCTION public.meet_daily_question()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_country char(2);
  v_day     date;
  v_key     text;
  v_locale  text;
  v_text    jsonb;
  v_mine    jsonb;
  v_me      uuid;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.games', false);
  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = v_uid;
  v_day := private.meet_local_today(v_uid);
  v_key := private.meet_ensure_daily_question(v_country, v_day);
  IF v_key IS NULL THEN
    RETURN NULL;
  END IF;
  v_locale := private.meet_game_locale(v_uid);
  v_text := private.meet_game_prompt(v_key, v_locale);
  SELECT a.answer INTO v_mine FROM public.meet_daily_question_answers a
  WHERE a.user_id = v_uid AND a.day = v_day AND a.prompt_key = v_key;
  SELECT mp.id INTO v_me FROM public.meet_profiles mp
  WHERE mp.user_id = v_uid AND mp.status <> 'removed';
  RETURN jsonb_build_object(
    'day', v_day,
    'prompt', v_text ->> 'prompt',
    'options', v_text -> 'options',
    'my_answer', CASE WHEN v_mine IS NOT NULL THEN jsonb_build_object(
                   'choice', v_mine -> 'choice',
                   'label', v_text -> 'options' ->> (v_mine ->> 'choice')::integer) END,
    'match_answers', CASE WHEN v_mine IS NULL OR v_me IS NULL THEN '[]'::jsonb ELSE (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'profile', x.card,
               'choice', x.answer -> 'choice',
               'label', v_text -> 'options' ->> (x.answer ->> 'choice')::integer)
               ORDER BY x.answered_at), '[]'::jsonb)
      FROM (SELECT private.meet_card(v_me, op.id, 'lite') AS card, a.answer, a.answered_at
            FROM public.meet_matches m
            JOIN public.meet_profiles op
              ON op.id = CASE WHEN m.profile_low = v_me THEN m.profile_high ELSE m.profile_low END
            JOIN public.meet_daily_question_answers a
              ON a.user_id = op.user_id AND a.day = v_day AND a.prompt_key = v_key
            WHERE (m.profile_low = v_me OR m.profile_high = v_me)
              AND (m.status = 'active' OR (m.status = 'pending' AND m.expires_at > now()))
              AND private.meet_reachable(v_me, op.id, false)
              AND private.meet_reachable(op.id, v_me, false)) x
      WHERE x.card IS NOT NULL) END);
END $$;

-- Answers today's question, once: `{"choice": n}`. A second answer is refused, so nobody can read
-- their matches' answers and then change theirs to agree.
CREATE OR REPLACE FUNCTION public.meet_answer_daily_question(p_idempotency_key text, p_answer jsonb)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_country char(2);
  v_day     date;
  v_key     text;
  v_options jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.games', false);
  IF p_answer IS NULL OR jsonb_typeof(p_answer) <> 'object' OR NOT (p_answer ? 'choice')
     OR (SELECT count(*) FROM jsonb_object_keys(p_answer)) <> 1
     OR jsonb_typeof(p_answer -> 'choice') <> 'number' OR (p_answer ->> 'choice') !~ '^[0-9]$' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_answer_daily_question',
    jsonb_build_object('answer', p_answer));
  IF v_claim IS NOT NULL THEN
    RETURN;
  END IF;
  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = v_uid;
  v_day := private.meet_local_today(v_uid);
  v_key := private.meet_ensure_daily_question(v_country, v_day);
  v_options := private.meet_game_prompt(v_key, 'en') -> 'options';
  IF v_key IS NULL OR jsonb_typeof(v_options) <> 'array'
     OR (p_answer ->> 'choice')::integer >= jsonb_array_length(v_options) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'answer';
  END IF;
  -- The insert decides it, so two calls at once (a double tap, two devices) get the documented
  -- answer rather than a raw unique violation; nothing has been recorded before it.
  INSERT INTO public.meet_daily_question_answers (user_id, day, prompt_key, answer)
  VALUES (v_uid, v_day, v_key, jsonb_build_object('choice', (p_answer ->> 'choice')::integer))
  ON CONFLICT (user_id, day) DO NOTHING;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'already answered';
  END IF;
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, NULL);
END $$;

-- ---------------------------------------------------------------------------
-- Closing. `meet_close_conversation_row` restated whole from 20261126120500 with one addition: the
-- conversation's waiting rounds expire with it (`meet_match.json` transition 6, "the conversation
-- and its open game rounds close"). Everything else is as it was.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_close_conversation_row(p_conversation_id uuid, p_reason text)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF p_conversation_id IS NULL OR p_reason IS NULL
     OR p_reason NOT IN ('unmatched', 'blocked', 'expired', 'declined', 'moderation', 'erased') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  UPDATE public.meet_conversations c
  SET status = 'closed', closed_reason = p_reason, closed_at = now(),
      purge_after = now() + make_interval(
        days => private.meet_retention_days('closed_conversation_days', 30))
  WHERE c.id = p_conversation_id AND c.status = 'open';
  IF FOUND THEN
    DELETE FROM private.meet_digit_tails t WHERE t.conversation_id = p_conversation_id;
    UPDATE public.meet_game_rounds r SET state = 'expired'
    WHERE r.conversation_id = p_conversation_id AND r.state = 'waiting';
    PERFORM private.broadcast('meet:' || p_conversation_id::text, 'meet.closed', '{}'::jsonb);
  END IF;
END $$;

-- Restated whole from 20261126120500. A block closes the pair's live match and its conversation,
-- and any open conversation of the pair no live match holds (rounds close with it, above), and now
-- also forgets the pair's status views both ways, so neither appears in the other's viewer list or
-- count. Each already stops seeing the other's statuses, because the audience is re-checked
-- through `meet_reachable` on every read. The blocked person is never told, and an unblock
-- restores nothing.
CREATE OR REPLACE FUNCTION private.meet_after_block(p_blocker uuid, p_blocked uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_blocker_profile uuid;
  v_blocked_profile uuid;
  v_match           uuid;
BEGIN
  IF p_blocker IS NULL OR p_blocked IS NULL OR p_blocker = p_blocked THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT mp.id INTO v_blocker_profile FROM public.meet_profiles mp WHERE mp.user_id = p_blocker;
  SELECT mp.id INTO v_blocked_profile FROM public.meet_profiles mp WHERE mp.user_id = p_blocked;
  IF v_blocker_profile IS NULL OR v_blocked_profile IS NULL THEN
    RETURN;
  END IF;
  FOR v_match IN
    UPDATE public.meet_matches m
    SET status = 'closed_block', closed_at = now(), closed_by_profile = v_blocker_profile
    WHERE m.profile_low = least(v_blocker_profile, v_blocked_profile)
      AND m.profile_high = greatest(v_blocker_profile, v_blocked_profile)
      AND m.status IN ('pending', 'active')
    RETURNING m.id
  LOOP
    PERFORM private.meet_close_conversation(v_match, 'blocked');
  END LOOP;
  PERFORM private.meet_close_conversation_row(c.id, 'blocked')
  FROM public.meet_conversations c
  WHERE c.profile_low = least(v_blocker_profile, v_blocked_profile)
    AND c.profile_high = greatest(v_blocker_profile, v_blocked_profile)
    AND c.status = 'open';
  DELETE FROM public.meet_status_views w
  USING public.meet_statuses s
  WHERE w.status_id = s.id
    AND ((s.profile_id = v_blocker_profile AND w.viewer_profile_id = v_blocked_profile)
         OR (s.profile_id = v_blocked_profile AND w.viewer_profile_id = v_blocker_profile));
END $$;

-- ---------------------------------------------------------------------------
-- Moderation (§8.3) and reports: `meet_status` and `meet_game_answer`.
-- ---------------------------------------------------------------------------

-- Restated whole from 20261126120500 with `meet_status` and `meet_game_answer`. A status is
-- reportable by somebody in its audience while it is live (the caller is `auth.uid()`, as for a
-- message), so a status id alone reveals nothing to anybody else. A game answer is reportable by
-- the other member of its conversation once the round is revealed, and only a free-text one: a
-- choice is a curated label nobody wrote. Everything else is as it was: profiles, photos and
-- prompts as M1-PR4 built them, messages as M1-PR6 did. Reach requests (M2) are added by the PR
-- that creates them.
CREATE OR REPLACE FUNCTION private.meet_report_subject(p_kind text, p_id text)
RETURNS TABLE (user_id uuid, profile_id uuid, snapshot jsonb, media text[])
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_message bigint;
  v_caller  uuid;
BEGIN
  IF p_kind = 'meet_profile' THEN
    RETURN QUERY
    SELECT mp.user_id, mp.id,
           jsonb_build_object(
             'kind', 'profile', 'first_name', mp.first_name, 'bio', mp.bio, 'intent', mp.intent,
             'prompts', (SELECT coalesce(jsonb_agg(jsonb_build_object('prompt_key', pr.prompt_key,
                                                                      'answer', pr.answer)
                                                   ORDER BY pr.position), '[]'::jsonb)
                         FROM public.meet_prompts pr
                         WHERE pr.profile_id = mp.id AND pr.moderation <> 'removed'),
             'photos', (SELECT coalesce(jsonb_agg(jsonb_build_object('photo_id', ph.id,
                                                                     'position', ph.position,
                                                                     'status', ph.status)
                                                  ORDER BY ph.position), '[]'::jsonb)
                        FROM public.meet_photos ph
                        WHERE ph.profile_id = mp.id AND ph.status IN ('pending_review', 'approved'))),
           ARRAY(SELECT ph.media_path FROM public.meet_photos ph
                 WHERE ph.profile_id = mp.id AND ph.status IN ('pending_review', 'approved')
                   AND ph.media_path IS NOT NULL
                 ORDER BY ph.position)
    FROM public.meet_profiles mp
    WHERE mp.id = private.try_uuid(p_id) AND mp.status <> 'removed';
  ELSIF p_kind = 'meet_photo' THEN
    RETURN QUERY
    SELECT mp.user_id, mp.id,
           jsonb_build_object('kind', 'photo', 'photo_id', ph.id, 'position', ph.position,
                              'status', ph.status),
           ARRAY[ph.media_path]
    FROM public.meet_photos ph
    JOIN public.meet_profiles mp ON mp.id = ph.profile_id
    WHERE ph.id = private.try_uuid(p_id) AND ph.status = 'approved' AND ph.media_path IS NOT NULL;
  ELSIF p_kind = 'meet_prompt' THEN
    RETURN QUERY
    SELECT mp.user_id, mp.id,
           jsonb_build_object('kind', 'prompt', 'prompt_id', pr.id, 'prompt_key', pr.prompt_key,
                              'answer', pr.answer),
           ARRAY[]::text[]
    FROM public.meet_prompts pr
    JOIN public.meet_profiles mp ON mp.id = pr.profile_id
    WHERE pr.id = private.try_uuid(p_id) AND pr.moderation <> 'removed';
  ELSIF p_kind = 'meet_message' THEN
    v_message := private.meet_message_ref(p_id);
    RETURN QUERY
    SELECT sm.user_id, sm.profile_id,
           jsonb_build_object(
             'kind', 'message', 'message_id', m.id, 'conversation_id', m.conversation_id,
             'message_kind', m.kind, 'body', m.body, 'sent_at', m.created_at,
             'context', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                           'from', CASE WHEN x.sender_profile_id = sm.profile_id
                                                        THEN 'subject' ELSE 'other' END,
                                           'kind', x.kind, 'body', x.body, 'at', x.created_at)
                                         ORDER BY x.id), '[]'::jsonb)
                         FROM (SELECT p.id, p.sender_profile_id, p.kind, p.body, p.created_at
                               FROM public.meet_messages p
                               WHERE p.conversation_id = m.conversation_id AND p.id < m.id
                                 AND p.removed_at IS NULL
                               ORDER BY p.id DESC
                               LIMIT 10) x)),
           ARRAY[]::text[]
    FROM public.meet_messages m
    JOIN public.meet_conversation_members sm
      ON sm.conversation_id = m.conversation_id AND sm.profile_id = m.sender_profile_id
    WHERE m.id = v_message AND m.removed_at IS NULL AND m.kind <> 'system'
      AND EXISTS (SELECT 1 FROM public.meet_conversation_members cm
                  JOIN public.meet_profiles me ON me.id = cm.profile_id AND me.user_id = cm.user_id
                  WHERE cm.conversation_id = m.conversation_id AND cm.user_id = auth.uid());
  ELSIF p_kind = 'meet_status' THEN
    SELECT me.id INTO v_caller FROM public.meet_profiles me
    WHERE me.user_id = auth.uid() AND me.status <> 'removed';
    RETURN QUERY
    SELECT mp.user_id, mp.id,
           jsonb_build_object('kind', 'status', 'status_id', s.id, 'status_kind', s.kind,
                              'body', s.body, 'background_key', s.background_key,
                              'audience', s.audience, 'posted_at', s.created_at),
           array_remove(ARRAY[s.media_path], NULL)
    FROM public.meet_statuses s
    JOIN public.meet_profiles mp ON mp.id = s.profile_id
    WHERE s.id = private.try_uuid(p_id) AND s.state = 'live' AND s.expires_at > now()
      AND private.meet_status_audience(v_caller, mp.id, s.audience);
  ELSIF p_kind = 'meet_game_answer' THEN
    RETURN QUERY
    SELECT sm.user_id, sm.profile_id,
           jsonb_build_object('kind', 'game_answer', 'answer_id', a.id, 'round_id', r.id,
                              'conversation_id', r.conversation_id, 'game_key', r.game_key,
                              'prompt_key', r.prompt_key,
                              'prompt', private.meet_game_prompt(r.prompt_key, 'en') ->> 'prompt',
                              'text', a.answer_text, 'answered_at', a.answered_at),
           ARRAY[]::text[]
    FROM public.meet_game_answers a
    JOIN public.meet_game_rounds r ON r.id = a.round_id
    JOIN public.meet_conversation_members sm
      ON sm.conversation_id = r.conversation_id AND sm.profile_id = a.profile_id
    WHERE a.id = private.try_uuid(p_id) AND r.state = 'revealed'
      AND a.answer_text IS NOT NULL AND a.moderation <> 'removed'
      AND EXISTS (SELECT 1 FROM public.meet_conversation_members cm
                  JOIN public.meet_profiles me ON me.id = cm.profile_id AND me.user_id = cm.user_id
                  WHERE cm.conversation_id = r.conversation_id AND cm.user_id = auth.uid());
  END IF;
END $$;

-- Restated whole from 20261126120500 with `meet_status` (its text, kind, state and any file) and
-- `meet_game_answer` (its text and the prompt it answered). Once the row is gone (a status purged
-- after it ended, a round with its conversation) the case answers from the copy it was opened
-- with: a hold's own snapshot, else the first report's evidence, marked `purged`. Everything else
-- is as it was.
CREATE OR REPLACE FUNCTION private.meet_case_content(p_subject_kind text, p_subject_id text)
RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT CASE p_subject_kind
    WHEN 'meet_profile' THEN (
      SELECT jsonb_build_object('first_name', mp.first_name, 'bio', mp.bio,
                                'text_moderation', mp.text_moderation)
      FROM public.meet_profiles mp WHERE mp.id = private.try_uuid(p_subject_id))
    WHEN 'meet_prompt' THEN (
      SELECT jsonb_build_object('prompt_key', pr.prompt_key, 'text', pr.answer,
                                'moderation', pr.moderation)
      FROM public.meet_prompts pr WHERE pr.id = private.try_uuid(p_subject_id))
    WHEN 'meet_photo' THEN (
      SELECT jsonb_build_object('media_path', ph.media_path, 'thumb_path', ph.thumb_path,
                                'status', ph.status, 'position', ph.position)
      FROM public.meet_photos ph WHERE ph.id = private.try_uuid(p_subject_id))
    WHEN 'meet_message' THEN coalesce(
      (SELECT jsonb_build_object('text', m.body, 'kind', m.kind,
                                 'conversation_id', m.conversation_id, 'sent_at', m.created_at,
                                 'hold', m.hold, 'removed', m.removed_at IS NOT NULL)
       FROM public.meet_messages m WHERE m.id = private.meet_message_ref(p_subject_id)),
      (SELECT jsonb_build_object('text', l -> 'snapshot' ->> 'text',
                                 'kind', l -> 'snapshot' ->> 'kind',
                                 'conversation_id', l -> 'snapshot' -> 'conversation_id',
                                 'sent_at', l -> 'snapshot' -> 'sent_at',
                                 'hold', true, 'removed', false, 'purged', true)
       FROM public.moderation_cases mc, jsonb_array_elements(mc.labels) l
       WHERE mc.subject_kind = 'meet_message' AND mc.subject_id = p_subject_id
         AND l ? 'snapshot'
       ORDER BY mc.created_at
       LIMIT 1),
      (SELECT jsonb_build_object('text', ev.snapshot ->> 'body',
                                 'kind', ev.snapshot ->> 'message_kind',
                                 'conversation_id', ev.snapshot -> 'conversation_id',
                                 'sent_at', ev.snapshot -> 'sent_at',
                                 'hold', false, 'removed', false, 'purged', true)
       FROM public.meet_reports r
       JOIN public.meet_report_evidence ev ON ev.report_id = r.id
       WHERE r.subject_kind = 'meet_message' AND r.subject_id = p_subject_id
       ORDER BY r.created_at
       LIMIT 1))
    WHEN 'meet_status' THEN coalesce(
      (SELECT jsonb_build_object('text', s.body, 'kind', s.kind, 'state', s.state,
                                 'background_key', s.background_key, 'media_path', s.media_path,
                                 'posted_at', s.created_at)
       FROM public.meet_statuses s WHERE s.id = private.try_uuid(p_subject_id)),
      (SELECT jsonb_build_object('text', ev.snapshot ->> 'body',
                                 'kind', ev.snapshot ->> 'status_kind',
                                 'background_key', ev.snapshot ->> 'background_key',
                                 'posted_at', ev.snapshot -> 'posted_at', 'purged', true)
       FROM public.meet_reports r
       JOIN public.meet_report_evidence ev ON ev.report_id = r.id
       WHERE r.subject_kind = 'meet_status' AND r.subject_id = p_subject_id
       ORDER BY r.created_at
       LIMIT 1))
    WHEN 'meet_game_answer' THEN coalesce(
      (SELECT jsonb_build_object('text', a.answer_text, 'choice', a.answer -> 'choice',
                                 'moderation', a.moderation, 'prompt_key', r.prompt_key,
                                 'prompt', private.meet_game_prompt(r.prompt_key, 'en') ->> 'prompt',
                                 'answered_at', a.answered_at)
       FROM public.meet_game_answers a
       JOIN public.meet_game_rounds r ON r.id = a.round_id
       WHERE a.id = private.try_uuid(p_subject_id)),
      (SELECT jsonb_build_object('text', l -> 'snapshot' ->> 'text',
                                 'prompt_key', l -> 'snapshot' ->> 'prompt_key',
                                 'answered_at', l -> 'snapshot' -> 'answered_at',
                                 'moderation', 'held', 'purged', true)
       FROM public.moderation_cases mc, jsonb_array_elements(mc.labels) l
       WHERE mc.subject_kind = 'meet_game_answer' AND mc.subject_id = p_subject_id
         AND l ? 'snapshot'
       ORDER BY mc.created_at
       LIMIT 1),
      (SELECT jsonb_build_object('text', ev.snapshot ->> 'text',
                                 'prompt_key', ev.snapshot ->> 'prompt_key',
                                 'answered_at', ev.snapshot -> 'answered_at', 'purged', true)
       FROM public.meet_reports r
       JOIN public.meet_report_evidence ev ON ev.report_id = r.id
       WHERE r.subject_kind = 'meet_game_answer' AND r.subject_id = p_subject_id
       ORDER BY r.created_at
       LIMIT 1))
  END;
$$;

-- Restated whole from 20261126120500 with `meet_status` and `meet_game_answer`:
--   status       upheld takes it down (`removed`) and erases its files; overturned puts a held
--                status live, unless it has ended meanwhile
--   game answer  upheld removes the text from both members' view and tells their apps to refetch;
--                overturned clears its hold
-- Everything else is as it was:
--   message  upheld takes it down (the body stays, unserved, until the evidence purge); overturned
--            lifts its hold
--   photo    upheld rejects or takes down the photo with the reason in `meet.case_reason`;
--            overturned approves a waiting photo
--   profile  a held text: upheld clears the bio; overturned marks the text clean. Strike and risk
--            reviews act on nothing: a person suspends, or not
--   prompt   upheld removes the answer; overturned marks it clean
-- A case closed as superseded is passed by. The author hears of a decision by key only, and only
-- where it tells them nothing they did not know: both outcomes of a review of their own pending
-- photo or held profile or status text (the poster saw the status wait), and an upheld report. A
-- chat or game-answer hold (`review: hold`) is never announced: its author was never told.
CREATE OR REPLACE FUNCTION private.meet_case_decided()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uphold  boolean := NEW.status = 'upheld';
  v_reason  text := nullif(current_setting('meet.case_reason', true), '');
  v_profile uuid;
  v_message bigint;
  v_conv    uuid;
  v_status  uuid;
  v_tell    boolean;
BEGIN
  -- Closed because its owner replaced the content (`meet_supersede_cases`, from inside the content
  -- row's own trigger): nothing to act on, nobody to tell.
  IF NEW.labels @> '[{"superseded": true}]' THEN
    RETURN NULL;
  END IF;
  IF NEW.subject_kind = 'meet_photo' THEN
    PERFORM private.meet_apply_photo_decision(private.try_uuid(NEW.subject_id), NOT v_uphold,
      CASE WHEN v_uphold THEN coalesce(v_reason, 'other') END, NEW.reviewer_id);
  ELSIF NEW.subject_kind = 'meet_prompt' THEN
    UPDATE public.meet_prompts pr
    SET moderation = CASE WHEN v_uphold THEN 'removed' ELSE 'clean' END
    WHERE pr.id = private.try_uuid(NEW.subject_id) AND pr.moderation <> 'removed';
  ELSIF NEW.subject_kind = 'meet_profile' AND NEW.labels @> '[{"review": "text"}]' THEN
    v_profile := private.try_uuid(NEW.subject_id);
    IF v_uphold AND NEW.labels @> '[{"surface": "bio"}]' THEN
      UPDATE public.meet_profiles mp SET bio = NULL, version = mp.version + 1
      WHERE mp.id = v_profile;
    ELSIF NOT v_uphold THEN
      UPDATE public.meet_profiles mp SET text_moderation = 'clean'
      WHERE mp.id = v_profile AND mp.text_moderation = 'held';
    END IF;
    PERFORM private.meet_refresh_profile(v_profile);
  ELSIF NEW.subject_kind = 'meet_message' THEN
    v_message := private.meet_message_ref(NEW.subject_id);
    IF v_uphold THEN
      UPDATE public.meet_messages m SET removed_at = now()
      WHERE m.id = v_message AND m.removed_at IS NULL
      RETURNING m.conversation_id INTO v_conv;
      IF v_conv IS NOT NULL THEN
        PERFORM private.broadcast('meet:' || v_conv::text, 'meet.message',
          jsonb_build_object('conversation_id', v_conv, 'message_id', v_message));
      END IF;
    ELSE
      UPDATE public.meet_messages m SET hold = false WHERE m.id = v_message AND m.hold;
    END IF;
  ELSIF NEW.subject_kind = 'meet_status' THEN
    v_status := private.try_uuid(NEW.subject_id);
    IF v_uphold THEN
      UPDATE public.meet_statuses s SET state = 'removed', removed_at = now()
      WHERE s.id = v_status AND s.state <> 'removed';
      IF FOUND THEN
        PERFORM private.meet_erase_status_files(v_status);
      END IF;
    ELSE
      UPDATE public.meet_statuses s SET state = 'live'
      WHERE s.id = v_status AND s.state = 'pending_review' AND s.expires_at > now();
    END IF;
  ELSIF NEW.subject_kind = 'meet_game_answer' THEN
    IF v_uphold THEN
      UPDATE public.meet_game_answers a SET moderation = 'removed'
      FROM public.meet_game_rounds r
      WHERE a.id = private.try_uuid(NEW.subject_id) AND a.moderation <> 'removed'
        AND r.id = a.round_id
      RETURNING r.conversation_id, r.id INTO v_conv, v_status;
      IF v_conv IS NOT NULL THEN
        PERFORM private.broadcast('meet:' || v_conv::text, 'meet.game',
          jsonb_build_object('round_id', v_status));
      END IF;
    ELSE
      UPDATE public.meet_game_answers a SET moderation = 'clean'
      WHERE a.id = private.try_uuid(NEW.subject_id) AND a.moderation = 'held';
    END IF;
  END IF;

  v_tell := NEW.labels @> '[{"review": "photo"}]' OR NEW.labels @> '[{"review": "text"}]'
            OR (v_uphold AND NEW.labels @> '[{"review": "report"}]');
  IF v_tell AND NEW.author_id IS NOT NULL THEN
    PERFORM private.notify(NEW.author_id, 'meet_account', 'notification.meet.review.title',
      CASE WHEN v_uphold THEN 'notification.meet.review.upheld'
           ELSE 'notification.meet.review.overturned' END,
      '{}'::jsonb, '/meet/me');
  END IF;
  RETURN NULL;
END $$;

-- Restated whole from 20261126120500 with one change: a reported status or game answer gets a
-- case, or joins the one already open on it (a held status or answer), as a photo, a prompt or a
-- message does, so a moderator decides it once and `admin_meet_resolve_report(..., 'content_removed')`
-- has a case to uphold. Everything else is as it was: the subject resolved on the server, the
-- evidence snapshot, the immediate discovery hold for `underage` and `child_safety`, "also block"
-- on by default, nothing told to the subject.
CREATE OR REPLACE FUNCTION public.meet_report(
  p_idempotency_key text, p_subject_kind text, p_subject_id text, p_reason_code text,
  p_details text DEFAULT NULL, p_block boolean DEFAULT true)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_details  text := nullif(btrim(p_details), '');
  v_child    boolean := p_reason_code IN ('underage', 'child_safety');
  v_su_user  uuid;
  v_su_prof  uuid;
  v_snapshot jsonb;
  v_media    text[];
  v_claim    jsonb;
  v_priority smallint;
  v_report   uuid;
  v_case     uuid;
  v_label    jsonb;
  v_src      text;
  v_copies   text[] := ARRAY[]::text[];
  v_result   jsonb;
BEGIN
  PERFORM private.meet_require_safety(v_uid);
  IF p_subject_kind IS NULL
     OR p_subject_kind NOT IN ('meet_profile', 'meet_photo', 'meet_prompt', 'meet_message',
                               'meet_status', 'meet_game_answer', 'meet_reach', 'none')
     OR p_reason_code IS NULL
     OR p_reason_code NOT IN ('underage', 'child_safety', 'fake_or_impersonation',
                              'scam_or_money_request', 'asking_for_gifts', 'sexual_content',
                              'harassment', 'hate', 'threat_or_violence', 'contact_sharing', 'spam',
                              'offline_safety', 'other')
     OR p_block IS NULL OR length(v_details) > 2000 OR length(p_subject_id) > 100
     OR (p_subject_kind = 'none') <> (p_subject_id IS NULL)
     OR (p_subject_kind = 'none' AND p_reason_code <> 'child_safety') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- Claimed before the cap and the subject are checked, so a replay returns the report it made
  -- even once the cap is reached or the subject has gone; a refusal below rolls the claim back.
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_report',
    jsonb_build_object('subject_kind', p_subject_kind, 'subject_id', p_subject_id,
                       'reason_code', p_reason_code, 'details', v_details, 'block', p_block));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;
  IF (SELECT count(*) FROM public.meet_reports r
      WHERE r.reporter_user_id = v_uid AND r.created_at > now() - interval '24 hours')
     >= greatest(coalesce(private.remote_config_int('meet.limits.reports_per_day'), 20), 1) THEN
    RAISE EXCEPTION 'ERR_MEET_RATE_LIMITED' USING ERRCODE = 'P0001';
  END IF;
  IF p_subject_kind <> 'none' THEN
    SELECT s.user_id, s.profile_id, s.snapshot, s.media
    INTO v_su_user, v_su_prof, v_snapshot, v_media
    FROM private.meet_report_subject(p_subject_kind, p_subject_id) s;
    IF v_su_user IS NULL THEN
      RAISE EXCEPTION 'ERR_MEET_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
    END IF;
    IF v_su_user = v_uid THEN
      RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'own content';
    END IF;
  END IF;

  v_priority := CASE WHEN v_child THEN 1 ELSE 2 END;
  INSERT INTO public.meet_reports (reporter_user_id, reporter_profile_id, subject_user_id,
                                   subject_profile_id, subject_kind, subject_id, reason_code,
                                   details, priority, held_subject, sla_due_at)
  VALUES (v_uid, (SELECT mp.id FROM public.meet_profiles mp WHERE mp.user_id = v_uid),
          v_su_user, v_su_prof, p_subject_kind, p_subject_id, p_reason_code,
          v_details, v_priority, v_child AND v_su_user IS NOT NULL,
          private.meet_sla_due(v_priority, now()))
  RETURNING id INTO v_report;

  FOREACH v_src IN ARRAY coalesce(v_media, ARRAY[]::text[]) LOOP
    v_copies := v_copies || private.meet_copy_evidence(v_su_prof, v_src, v_report);
  END LOOP;
  INSERT INTO public.meet_report_evidence (report_id, snapshot, media_sources, media_copies)
  VALUES (v_report, coalesce(v_snapshot, jsonb_build_object('kind', 'none')),
          coalesce(v_media, ARRAY[]::text[]), v_copies);

  -- Content gets a case, or joins the one already open on it (a photo still in review, a held
  -- answer, a held message, a held status or game answer), so a moderator decides it once.
  IF p_subject_kind IN ('meet_photo', 'meet_prompt', 'meet_message', 'meet_status',
                        'meet_game_answer') THEN
    v_label := jsonb_build_object('review', 'report', 'reason_code', p_reason_code,
                                  'report_id', v_report);
    SELECT c.id INTO v_case FROM public.moderation_cases c
    WHERE c.subject_kind = p_subject_kind AND c.subject_id = p_subject_id AND c.status = 'open'
    ORDER BY c.created_at LIMIT 1
    FOR UPDATE;
    IF v_case IS NULL THEN
      v_case := private.open_moderation_case(p_subject_kind, p_subject_id, v_su_user,
        jsonb_build_object('action', 'hold', 'labels', jsonb_build_array(v_label)), 'report');
    ELSE
      UPDATE public.moderation_cases c SET labels = c.labels || v_label WHERE c.id = v_case;
    END IF;
    UPDATE public.meet_reports r SET case_id = v_case WHERE r.id = v_report;
  END IF;

  IF v_child AND v_su_prof IS NOT NULL THEN
    UPDATE public.meet_profiles mp
    SET hold_reason = coalesce(mp.hold_reason,
                               CASE WHEN p_reason_code = 'child_safety' THEN 'child_safety_report'
                                    ELSE 'underage_report' END),
        hold_at = coalesce(mp.hold_at, now())
    WHERE mp.id = v_su_prof;
  END IF;

  IF p_block AND v_su_user IS NOT NULL THEN
    INSERT INTO public.blocks (blocker_id, blocked_id, reason_code, source)
    VALUES (v_uid, v_su_user, 'meet_report', 'meet')
    ON CONFLICT (blocker_id, blocked_id) DO NOTHING;
    PERFORM private.meet_after_block(v_uid, v_su_user);
  END IF;

  v_result := jsonb_build_object('report_id', v_report);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- ---------------------------------------------------------------------------
-- Sweeps (§2.5). `meet_expire_statuses`: a status past its time ends and its files are queued for
-- erasure. `meet_expire_rounds`: a waiting round past its time expires. `meet_sweeps` restated
-- whole from 20261126120400, its latest definition, to run both after the two it ran.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_expire_statuses()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_status uuid;
  v_n      integer := 0;
BEGIN
  FOR v_status IN
    UPDATE public.meet_statuses s
    SET state = 'expired'
    WHERE s.id IN (SELECT x.id FROM public.meet_statuses x
                   WHERE x.state IN ('processing', 'pending_review', 'live')
                     AND x.expires_at <= now()
                   ORDER BY x.expires_at
                   LIMIT 1000
                   FOR UPDATE SKIP LOCKED)
    RETURNING s.id
  LOOP
    PERFORM private.meet_erase_status_files(v_status);
    v_n := v_n + 1;
  END LOOP;
  RETURN v_n;
END $$;

CREATE FUNCTION private.meet_expire_rounds()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_n integer;
BEGIN
  UPDATE public.meet_game_rounds r
  SET state = 'expired'
  WHERE r.id IN (SELECT x.id FROM public.meet_game_rounds x
                 WHERE x.state = 'waiting' AND x.expires_at <= now()
                 ORDER BY x.expires_at
                 LIMIT 1000
                 FOR UPDATE SKIP LOCKED);
  GET DIAGNOSTICS v_n = ROW_COUNT;
  RETURN v_n;
END $$;

CREATE OR REPLACE FUNCTION private.meet_sweeps()
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  RETURN jsonb_build_object('expired_matches', private.meet_expire_matches(),
                            'match_reminders', private.meet_match_reminders(),
                            'expired_statuses', private.meet_expire_statuses(),
                            'expired_rounds', private.meet_expire_rounds());
END $$;

-- ---------------------------------------------------------------------------
-- Retention. `meet_daily_maintenance` restated whole from 20261126120500 with three purges:
--   statuses       a status that ended (expired or taken down) goes a day later, its views with
--                  it, unless a case on it is still open: the moderator reads the row. A report
--                  kept its own copy when it was made.
--   rounds         a closed conversation's rounds (and their answers) go with its messages, once
--                  its `purge_after` has passed, and so do the rounds of an ended match whose
--                  conversation a later match reopened (they belong to the match that ended, as
--                  its messages did). A held answer's case kept its own copy.
--   daily question answers after 7 days `[A]`, and the questions after 30, which is how far back
--                  `meet_ensure_daily_question` looks to avoid repeating one.
-- Everything else is as it was.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_daily_maintenance()
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_sets      integer;
  v_views     integer;
  v_counters  integer;
  v_signals   integer;
  v_messages  integer;
  v_statuses  integer;
  v_rounds    integer;
  v_answers   integer;
  v_questions integer;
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
  RETURN jsonb_build_object('daily_sets', v_sets, 'view_counts', v_views,
                            'counters', v_counters, 'signals', v_signals, 'messages', v_messages,
                            'statuses', v_statuses, 'rounds', v_rounds,
                            'daily_answers', v_answers, 'daily_questions', v_questions);
END $$;

-- ---------------------------------------------------------------------------
-- What deleting a Meet profile removes, restated whole from 20261126120500 (its latest
-- definition) with one addition: the person's daily-question answers (keyed by account, so they
-- do not go with the profile row). Statuses and their views go with the profile (ON DELETE
-- CASCADE) and their files with the folder; game answers stay with their conversation, which is
-- closed as `erased` and purged for both members as M1-PR6 built it. Everything else is as it was.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_erase_profile(p_user uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_profile  uuid;
  v_preserve jsonb;
BEGIN
  IF p_user IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT mp.id INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = p_user;
  IF v_profile IS NOT NULL THEN
    SELECT coalesce(jsonb_agg(jsonb_build_object('from', s.src, 'to', s.dst)), '[]'::jsonb)
    INTO v_preserve
    FROM public.meet_report_evidence ev
    JOIN public.meet_reports r ON r.id = ev.report_id,
         unnest(ev.media_sources, ev.media_copies) s (src, dst)
    WHERE r.subject_profile_id = v_profile;
    PERFORM private.meet_close_conversation_row(c.id, 'erased')
    FROM public.meet_conversations c
    WHERE (c.profile_low = v_profile OR c.profile_high = v_profile) AND c.status = 'open';
  END IF;
  DELETE FROM public.meet_profiles mp WHERE mp.user_id = p_user;
  DELETE FROM public.meet_discovery_prefs dp WHERE dp.user_id = p_user;
  DELETE FROM public.meet_daily_sets s WHERE s.user_id = p_user;
  DELETE FROM public.meet_daily_counters c
  WHERE c.user_id = p_user AND c.day < private.meet_local_today(p_user);
  DELETE FROM public.meet_daily_question_answers a WHERE a.user_id = p_user;
  IF v_profile IS NOT NULL THEN
    PERFORM private.emit_event('storage', v_profile::text, 'storage.erase_prefix',
      jsonb_build_object('bucket', 'meet-media', 'prefix', v_profile::text || '/',
                         'preserve', v_preserve));
  END IF;
  PERFORM private.emit_event('storage', p_user::text, 'storage.erase_prefix',
    jsonb_build_object('bucket', 'meet-inbox', 'prefix', p_user::text || '/'));
END $$;

-- ---------------------------------------------------------------------------
-- Grants. The client functions keep the grants they had (CREATE OR REPLACE leaves them). Every new
-- helper is revoked from the client roles.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION
  private.meet_card_rank(text),
  private.meet_has_card(uuid, text, integer),
  private.meet_game_locale(uuid),
  private.meet_game_prompt(text, text),
  private.meet_status_connected(uuid, uuid),
  private.meet_status_audience(uuid, uuid, text),
  private.meet_status_viewer_known(uuid, uuid),
  private.meet_erase_status_files(uuid),
  private.meet_round_answers(uuid, uuid, text),
  private.meet_ensure_daily_question(char, date),
  private.meet_daily_answer_for(uuid, uuid),
  private.meet_expire_statuses(),
  private.meet_expire_rounds()
FROM PUBLIC, anon, authenticated;
