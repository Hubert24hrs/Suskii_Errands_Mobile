-- Meet v5 M1, part 4 (`docs/plan/meet-v5-design.md` §3.2.3, §4.2 Safety, §4.3, §8.2, §8.3, §8.4,
-- §8.8, §9 M1-PR4): the contact filter, reports, blocks, and the moderation console's backend.
--
--   Filter       `meet_text_rules` and `meet_number_words` (reference data, every row `[A]` until
--                counsel and native speakers sign them, OD-24, OD-50) and the whole
--                `private.meet_screen_text`, replacing M1-PR3's interim body under the same
--                signature: normalisation, the digit stream with number words in five languages,
--                emails, links, handles next to a platform word or contact phrase, the restricted
--                terms by surface, and a digit tail carried between one sender's messages. It
--                **fails closed** (OD-40): there is no exception handler anywhere in it, so an
--                error aborts whatever called it and nothing is delivered unchecked.
--   Strikes      `meet_safety_events` (partitioned monthly, no content) and `meet_restrictions`.
--                `private.meet_screen_outgoing` is the send pipeline's first step for M1-PR6's
--                chat and M2's reach notes: a refusal records a strike and is **returned**, never
--                raised (D24), so the strike survives; three in a day restrict sending for a day,
--                five in a week open a case for a person.
--   Sanctions    `meet_suspensions` (bounded by role; a permanent ban only for child safety,
--                underage or ban evasion, and only once a second person has signed it through
--                `approvals`, which a trigger enforces), `meet_banned_devices`, and the suspension
--                in `meet_access_refusal`, so discovery, media and every Meet function follow it.
--   Reports      `meet_reports` with `meet_report_evidence`, a content snapshot copied when the
--                report is made so an erasure cannot remove what a moderator must review; photos
--                are copied into the profile's `e/` folder, which no folder sweep touches.
--                An `underage` or `child_safety` report puts the subject on an immediate discovery
--                hold (OD-49): a visibility hold, not a sanction.
--   Blocks       `blocks.source` ('errands' or 'meet'). `is_blocked_pair` is unchanged, so a Meet
--                block hides two people from each other everywhere, errands included (OD-52); the
--                table's read policy no longer shows a blocker the auth uid behind a Meet block.
--   Moderation   the subject-kind CHECK gains the six Meet kinds; `moderation_cases_read`,
--                `moderation_queue` and `decide_moderation_case` are restated so a Meet case is
--                seen and decided only by a meet moderator or a super admin in country scope,
--                never by support, and never by its own author (no report oracle, D25).
--   Console      every M1 admin verb of §4.3 but the verification ones (M1-PR9), and the Meet
--                risk rules added to the hourly sweep (flags for a person, never a sanction).
--
-- **1.4.0 calls nothing here**, and the shared objects keep their behaviour for everything that is
-- not Meet: the restated errands functions differ only by excluding `meet_*` cases, the `blocks`
-- column defaults to 'errands', and the approvals policy gains one branch for `meet_ban`.

-- ---------------------------------------------------------------------------
-- The rules, as data (§3.2.3). Meet-only: `prohibited_items` and `moderate_text` are untouched.
--
-- `match_kind` is not in the design's column list. The design lists which terms there are; how a
-- term is matched differs, and keeping that in the row rather than in a CASE is what lets an
-- operator add a platform (or retire a term) without a release:
--   term            the words appear in the text
--   term_money      a bank or fintech name, which counts only beside a digit or "send" (§8.2)
--   platform        a platform word: beside a handle-shaped token it is a contact share (blocked);
--                   on its own it is a mention (allowed, recorded, no strike)
--   contact_phrase  "dm me", "add me on": blocked when a handle-shaped token follows it
--   mail_provider   "gmail", "yahoo": blocked beside a handle-shaped token (an email in all but @)
-- ---------------------------------------------------------------------------
CREATE TABLE public.meet_text_rules (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  country_code char(2) REFERENCES public.countries (code),
  key          text NOT NULL CHECK (key ~ '^[a-z0-9_]{2,60}$'),
  category     text NOT NULL CHECK (category IN ('contact', 'solicitation', 'sexual', 'underage',
                                                 'scam', 'harassment', 'platform')),
  match_kind   text NOT NULL DEFAULT 'term'
               CHECK (match_kind IN ('term', 'term_money', 'platform', 'contact_phrase',
                                     'mail_provider')),
  -- Lower-case words, as in `prohibited_items`: never a regular expression, so an operator cannot
  -- turn one rule into a rule that matches everything.
  match_terms  text[] NOT NULL
               CHECK (cardinality(match_terms) > 0
                      AND array_to_string(match_terms, ' ') ~ '^[a-z0-9 -]+$'
                      AND NOT ('' = ANY (match_terms))),
  action       text NOT NULL CHECK (action IN ('block', 'hold')),
  surfaces     text[] NOT NULL
               CHECK (cardinality(surfaces) > 0
                      AND surfaces <@ ARRAY['message', 'bio', 'first_name', 'prompt', 'status',
                                            'game_answer', 'reach_note']),
  active       boolean NOT NULL DEFAULT true,
  created_at   timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT meet_text_rules_kind_category
    CHECK (CASE match_kind
             WHEN 'platform' THEN category = 'platform' AND action = 'block'
             WHEN 'contact_phrase' THEN category = 'contact' AND action = 'block'
             WHEN 'mail_provider' THEN category = 'contact' AND action = 'block'
             ELSE category NOT IN ('contact', 'platform') END)
);
CREATE UNIQUE INDEX meet_text_rules_scope ON public.meet_text_rules (coalesce(country_code, '**'), key);

-- Number words for the digit stream (§8.2 step 2). `ambiguous` words count as a digit only beside
-- two unambiguous digit tokens. English and Pidgin are `en`/`pcm`; Yoruba, Igbo and Hausa await
-- native-speaker review (OD-50), so every row is `[A]` and an operator can retire one.
CREATE TABLE public.meet_number_words (
  word      text PRIMARY KEY CHECK (word ~ '^[a-z]{1,20}$'),
  digit     char(1) NOT NULL CHECK (digit ~ '^[0-9]$'),
  language  text NOT NULL CHECK (language IN ('en', 'pcm', 'yo', 'ig', 'ha')),
  ambiguous boolean NOT NULL DEFAULT false,
  active    boolean NOT NULL DEFAULT true
);

-- One sender's trailing digits in one conversation (§8.2 step 4): at most twelve digits, whether
-- they were a lone time or price (which keeps its exemption across the next message's first
-- word), and when they were sent; nothing else. The design puts these on
-- `meet_conversation_members`, which is M1-PR6's; this table keeps the filter whole now and needs
-- no foreign key, so M1-PR6 can keep it or move it without restating the filter. Rows are read
-- only inside the tail window and swept daily.
CREATE TABLE private.meet_digit_tails (
  conversation_id   uuid NOT NULL,
  sender_profile_id uuid NOT NULL,
  digits            text NOT NULL CHECK (digits ~ '^[0-9]{1,12}$'),
  shaped            boolean NOT NULL DEFAULT false,
  updated_at        timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (conversation_id, sender_profile_id)
);
CREATE INDEX meet_digit_tails_age ON private.meet_digit_tails (updated_at);

ALTER TABLE public.meet_text_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_text_rules FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_number_words ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_number_words FORCE ROW LEVEL SECURITY;
ALTER TABLE private.meet_digit_tails ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.meet_digit_tails FORCE ROW LEVEL SECURITY;
-- Unlike `prohibited_items`, the list is not shown to anybody: a filter whose terms can be read is
-- a filter that teaches evasion (§8.2 "What the sender sees").
REVOKE ALL ON public.meet_text_rules, public.meet_number_words, private.meet_digit_tails
  FROM PUBLIC, anon, authenticated, service_role;

-- The terms, `[A]` until counsel signs them (OD-24, OD-50). The categories are the ones
-- `contracts/v1/fixtures/meet/contact_filter_cases.json` assigns, which is where the design left
-- that choice. Blocked terms apply on every surface; the held lists on bios and prompts, which is
-- the design's "held in bios" plus the prompt answers that sit beside a bio on the same card.
-- A term matches whole words, so a spelling written as one word is a term of its own.
INSERT INTO public.meet_text_rules (country_code, key, category, match_kind, match_terms, action, surfaces)
VALUES
  (NULL, 'sugar_dating', 'solicitation', 'term',
   ARRAY['sugar daddy', 'sugar mummy', 'sugar mommy', 'sugar baby', 'sugardaddy', 'sugarmummy',
         'sugarmommy', 'sugarbaby'], 'block',
   ARRAY['message', 'reach_note', 'bio', 'first_name', 'prompt', 'status', 'game_answer']),
  (NULL, 'asking_for_money', 'solicitation', 'term',
   ARRAY['pay me', 'send me money', 'send money first', 'transport fare', 'tf first', 'allowance',
         'send gift first'], 'block',
   ARRAY['message', 'reach_note', 'bio', 'first_name', 'prompt', 'status', 'game_answer']),
  (NULL, 'gift_card_scam', 'scam', 'term',
   ARRAY['gift card', 'itunes card', 'steam card'], 'block',
   ARRAY['message', 'reach_note', 'bio', 'first_name', 'prompt', 'status', 'game_answer']),
  (NULL, 'bank_details', 'scam', 'term',
   ARRAY['bank details', 'account number'], 'block',
   ARRAY['message', 'reach_note', 'bio', 'first_name', 'prompt', 'status', 'game_answer']),
  (NULL, 'transactional_sex', 'sexual', 'term',
   ARRAY['sex for money', 'escort', 'price list'], 'block',
   ARRAY['message', 'reach_note', 'bio', 'first_name', 'prompt', 'status', 'game_answer']),
  (NULL, 'money_app_request', 'scam', 'term_money',
   ARRAY['opay', 'palmpay', 'moniepoint', 'kuda'], 'block',
   ARRAY['message', 'reach_note', 'bio', 'first_name', 'prompt', 'status', 'game_answer']),
  (NULL, 'sponsorship', 'solicitation', 'term',
   ARRAY['sponsor', 'runs', 'aristo', 'generous', 'spoil me'], 'hold', ARRAY['bio', 'prompt']),
  (NULL, 'hookup', 'sexual', 'term', ARRAY['hookup'], 'hold', ARRAY['bio', 'prompt']),
  (NULL, 'investment_pitch', 'scam', 'term',
   ARRAY['investment', 'forex', 'crypto', 'usdt', 'bitcoin'], 'hold', ARRAY['bio', 'prompt']),
  -- §8.1 L4. "JSS1" is written without a space, so each class is its own term; a written age is
  -- 10 to 17 in the shapes people write it.
  (NULL, 'school_class', 'underage', 'term',
   ARRAY['jss', 'jss1', 'jss2', 'jss3', 'jss 1', 'jss 2', 'jss 3', 'ss1', 'ss2', 'ss3', 'ss 1',
         'ss 2', 'ss 3', 'sss1', 'sss2', 'sss3', 'waec', 'neco', 'secondary school'], 'hold',
   ARRAY['bio', 'prompt']),
  (NULL, 'parental_curfew', 'underage', 'term',
   ARRAY['my mum wont let me', 'my mom wont let me', 'my parents wont let me'], 'hold',
   ARRAY['bio', 'prompt']),
  (NULL, 'written_minor_age', 'underage', 'term',
   (SELECT array_agg(t ORDER BY t) FROM generate_series(10, 17) a,
      LATERAL unnest(ARRAY['im ' || a, a || ' years old', a || ' year old', a || 'yrs',
                           a || ' yrs', a || 'yo', 'age ' || a, 'aged ' || a]) t), 'hold',
   ARRAY['bio', 'prompt']),
  -- §8.2 step 7. A platform word next to a handle is a contact share; alone it is a mention.
  (NULL, 'platform_words', 'platform', 'platform',
   ARRAY['whatsapp', 'whats app', 'watsapp', 'wassap', 'wa', 'telegram', 'tg', 'instagram',
         'insta', 'ig', 'snapchat', 'snap', 'sc', 'facebook', 'fb', 'messenger', 'tiktok',
         'twitter', 'signal', 'imo', 'wechat', 'viber'], 'block',
   ARRAY['message', 'reach_note', 'bio', 'first_name', 'prompt', 'status', 'game_answer']),
  (NULL, 'contact_phrases', 'contact', 'contact_phrase',
   ARRAY['my number', 'call me on', 'text me on', 'dm me', 'add me on', 'hit me up on',
         'reach me on', 'chat me on', 'find me on'], 'block',
   ARRAY['message', 'reach_note', 'bio', 'first_name', 'prompt', 'status', 'game_answer']),
  (NULL, 'mail_providers', 'contact', 'mail_provider',
   ARRAY['gmail', 'yahoo', 'ymail', 'outlook', 'hotmail', 'icloud', 'proton'], 'block',
   ARRAY['message', 'reach_note', 'bio', 'first_name', 'prompt', 'status', 'game_answer'])
ON CONFLICT DO NOTHING;

INSERT INTO public.meet_number_words (word, digit, language, ambiguous) VALUES
  ('zero', '0', 'en', false), ('oh', '0', 'en', false), ('one', '1', 'en', false),
  ('two', '2', 'en', false), ('three', '3', 'en', false), ('four', '4', 'en', false),
  ('five', '5', 'en', false), ('six', '6', 'en', false), ('seven', '7', 'en', false),
  ('eight', '8', 'en', false), ('nine', '9', 'en', false),
  ('o', '0', 'en', true), ('won', '1', 'en', true), ('to', '2', 'en', true),
  ('too', '2', 'en', true), ('for', '4', 'en', true), ('ate', '8', 'en', true),
  ('tree', '3', 'pcm', false),
  ('odo', '0', 'yo', false), ('ookan', '1', 'yo', false), ('okan', '1', 'yo', false),
  ('eeji', '2', 'yo', false), ('eeta', '3', 'yo', false), ('eerin', '4', 'yo', false),
  ('aarun', '5', 'yo', false), ('eefa', '6', 'yo', false), ('eeje', '7', 'yo', false),
  ('eejo', '8', 'yo', false), ('eesan', '9', 'yo', false),
  ('efu', '0', 'ig', false), ('otu', '1', 'ig', false), ('abuo', '2', 'ig', false),
  ('ato', '3', 'ig', false), ('ano', '4', 'ig', false), ('ise', '5', 'ig', false),
  ('isii', '6', 'ig', false), ('asaa', '7', 'ig', false), ('asato', '8', 'ig', false),
  ('itoolu', '9', 'ig', false),
  ('sifili', '0', 'ha', false), ('daya', '1', 'ha', false), ('biyu', '2', 'ha', false),
  ('uku', '3', 'ha', false), ('hudu', '4', 'ha', false), ('biyar', '5', 'ha', false),
  ('shida', '6', 'ha', false), ('bakwai', '7', 'ha', false), ('takwas', '8', 'ha', false),
  ('tara', '9', 'ha', false)
ON CONFLICT (word) DO NOTHING;

-- ---------------------------------------------------------------------------
-- Normalisation (§8.2 step 1). NFKC folds full-width, circled, superscript and mathematical
-- digits to ASCII and the full-width @ to @. Then the whole Unicode Default_Ignorable_Code_Point
-- set goes (M1-PR3's class, kept as escapes so the file loads under any client encoding), with
-- the combining enclosing marks a keycap digit is built from; look-alike Cyrillic and Greek
-- letters become the Latin ones they imitate, in both cases because `lower()` on a C locale
-- leaves non-ASCII letters alone; and apostrophes go, so "won't" is one word and never "won".
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_normalise_text(p_text text)
RETURNS text
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT regexp_replace(
    translate(
      lower(regexp_replace(normalize(coalesce(p_text, ''), NFKC),
        '[\u00AD\u034F\u061C\u115F\u1160\u17B4\u17B5\u180B-\u180F\u200B-\u200F\u202A-\u202E\u2060-\u206F\u3164\uFE00-\uFE0F\uFEFF\uFFA0\uFFF0-\uFFF8\U0001BCA0-\U0001BCA3\U0001D173-\U0001D17A\U000E0000-\U000E0FFF\u20DD-\u20E4]',
        '', 'g')),
      U&'\0410\0412\0415\041A\041C\041D\041E\0420\0421\0422\0425\0405\0406\0408\0430\0435\043E\0440\0441\0443\0445\04BB\0456\0458\0455\0501\051B\051D\043A\043C\0442\0432\043D\04AF\0391\0392\0395\0396\0397\0399\039A\039C\039D\039F\03A1\03A4\03A5\03A7\03B1\03B5\03B9\03BA\03BD\03BF\03C1\03C4\03C5\03C7\0131\0261',
      'abekmhopctxsijaeopcyxhijsdqwkmtbhyabezhikmnoptyxaeikvoptuxig'),
    U&'[\0027\0060\00B4\2018\2019\02BC]', '', 'g');
$$;

-- ---------------------------------------------------------------------------
-- The digit stream (§8.2 steps 2 to 4). The text arrives normalised, with a letter mapped to the
-- digit it imitates wherever a digit stands directly beside it (o for 0; i, l and | for 1).
-- Tokens: one digit, a number word, a time ("7:30", hours to 23 and minutes to 59; anything else
-- is digits), a price ("N5,000" with the naira, dollar, pound or euro sign), a range mark (-, en
-- dash, em dash, ~) or any other word; everything that is none of these (spaces, punctuation,
-- emoji, letters of other scripts) separates digits without ending a run, and so does a range mark
-- everywhere but between two times or two prices.
--
--   * One or two letters glued between digits with no space ("080a312b345c67") separate the
--     digits rather than count as a word, unless they are a number word.
--   * "double" and "triple" before a digit repeat it.
--   * An ambiguous word (to, too, for, ate, won, o) counts only beside two unambiguous digits:
--     one on each side, or two on the same side.
--   * A run is digits joined across single filler words ("0803 and 123 and 4567"): it goes on
--     across as many groups as are each one word apart, and two words in a row end it (M1-PR4's
--     review widened §8.2 step 2's "at most one filler word", which let "080 and 312 and 345 and
--     67" through as four short runs).
--   * **A lone time or a lone price does not join across a word** (M1-PR4's answer to the
--     question the fixture left open). "10:30 or 11:00" and "N20,000 or N30,000" are eight and ten
--     digits by the bare rule, and are what people write when they arrange to meet. The exemption
--     concedes nothing the rule did not already: two words already end a run, so "08031 and then
--     234567" passes either way. It belongs to a group that is one time or one price and nothing
--     else: "N080 312 and 34567" is a price with a number glued to it, and joins. Two times or two
--     prices joined only by a range mark ("10:30-11:30", "N5,000 - N10,000") are two lone shapes;
--     a third keeps them joined ("N0803-N123-N4567"). A time or price does not make an ambiguous
--     word count either, or "8:30 to 10:30" would read as one number. **Dates get no such
--     exemption**: "12/05/1999" is eight digits joined by punctuation, the shape an eleven-digit
--     number can wear, so it blocks, and "12 May 1999" is the way to write it.
--   * The tail (the same sender's last run, kept a few minutes) is the group before this message's
--     first: with no word between, they are one group; with one word, they join as above, and a
--     tail that was a lone time or price keeps its exemption.
--
-- Returns the longest run's length and digits, and the trailing run (the next tail) with whether
-- it is a lone time or price.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_digit_runs(p_text text, p_tail text DEFAULT NULL,
                                        p_tail_shaped boolean DEFAULT false)
RETURNS TABLE (longest integer, longest_digits text, trailing_digits text, trailing_shaped boolean)
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_words    jsonb;
  v_tok      text;
  v_word     jsonb;
  v_ch       text;
  -- Tokens: kind (d digit, a ambiguous word, w word, m double/triple, t time, p price, q a tail
  -- that was a lone time or price), digits, and whether a range mark stands just before.
  v_kind     text[] := ARRAY[]::text[];
  v_val      text[] := ARRAY[]::text[];
  v_rng      boolean[] := ARRAY[]::boolean[];
  v_range    boolean := false;
  v_k2       text[] := ARRAY[]::text[];
  v_v2       text[] := ARRAY[]::text[];
  v_r2       boolean[] := ARRAY[]::boolean[];
  v_k3       text[];
  v_n        integer;
  i          integer;
  v_left     boolean;
  v_right    boolean;
  -- The groups (tokens with no word between), the words before each, and whether each is a lone
  -- time or price; the tokens of the group being built.
  v_gdig     text[] := ARRAY[]::text[];
  v_gwords   integer[] := ARRAY[]::integer[];
  v_gshaped  boolean[] := ARRAY[]::boolean[];
  v_tk       text[] := ARRAY[]::text[];
  v_tv       text[] := ARRAY[]::text[];
  v_tr       boolean[] := ARRAY[]::boolean[];
  v_gstart   integer := 0;
  v_words_since integer := 0;
  v_ends_in_digit boolean;
  v_chain    text;
BEGIN
  SELECT coalesce(jsonb_object_agg(w.word, jsonb_build_object('d', w.digit, 'a', w.ambiguous)),
                  '{}'::jsonb)
  INTO v_words
  FROM public.meet_number_words w WHERE w.active;

  IF coalesce(p_tail, '') ~ '^[0-9]{1,12}$' THEN
    v_kind := ARRAY[CASE WHEN p_tail_shaped THEN 'q' ELSE 'd' END];
    v_val := ARRAY[p_tail];
    v_rng := ARRAY[false];
  END IF;

  -- The glued-letters branch takes the digit after the letters with it: a longer match than the
  -- letters alone, so the regex engine (leftmost-longest) prefers it without a lookahead.
  FOR v_tok IN
    SELECT t.m[1]
    FROM regexp_matches(coalesce(p_text, ''),
      '((?<![0-9])[0-9]{1,2}:[0-9]{2}(?![0-9])|[₦$£€] ?[0-9]{1,3}(?:,[0-9]{3})+(?![0-9])|[₦$£€] ?[0-9]+|(?<=[0-9])[a-z]{1,2}[0-9]|[a-z]+|[0-9]|[-–—~])',
      'g') WITH ORDINALITY t (m, n)
    ORDER BY t.n
  LOOP
    IF v_tok ~ '^[0-9]$' THEN
      v_kind := v_kind || 'd'::text; v_val := v_val || v_tok;
      v_rng := v_rng || v_range; v_range := false;
    ELSIF v_tok ~ '^[-–—~]$' THEN
      v_range := true;
    ELSIF v_tok ~ '^[0-9]{1,2}:[0-9]{2}$' THEN
      IF split_part(v_tok, ':', 1)::integer <= 23 AND split_part(v_tok, ':', 2)::integer <= 59 THEN
        v_kind := v_kind || 't'::text; v_val := v_val || replace(v_tok, ':', '');
        v_rng := v_rng || v_range; v_range := false;
      ELSE
        FOREACH v_ch IN ARRAY regexp_split_to_array(replace(v_tok, ':', ''), '') LOOP
          v_kind := v_kind || 'd'::text; v_val := v_val || v_ch;
          v_rng := v_rng || v_range; v_range := false;
        END LOOP;
      END IF;
    ELSIF v_tok ~ '^[a-z]{1,2}[0-9]$' THEN
      v_word := v_words -> left(v_tok, -1);
      IF v_word IS NOT NULL THEN
        v_kind := v_kind || CASE WHEN (v_word ->> 'a')::boolean THEN 'a' ELSE 'd' END;
        v_val := v_val || (v_word ->> 'd');
        v_rng := v_rng || v_range; v_range := false;
      END IF;
      v_kind := v_kind || 'd'::text; v_val := v_val || right(v_tok, 1);
      v_rng := v_rng || v_range; v_range := false;
    ELSIF v_tok ~ '^[a-z]+$' THEN
      v_word := v_words -> v_tok;
      IF v_tok IN ('double', 'triple') THEN
        v_kind := v_kind || 'm'::text;
        v_val := v_val || CASE v_tok WHEN 'double' THEN '2' ELSE '3' END;
      ELSIF v_word IS NULL THEN
        v_kind := v_kind || 'w'::text; v_val := v_val || ''::text;
      ELSE
        v_kind := v_kind || CASE WHEN (v_word ->> 'a')::boolean THEN 'a' ELSE 'd' END;
        v_val := v_val || (v_word ->> 'd');
      END IF;
      v_rng := v_rng || v_range; v_range := false;
    ELSE
      v_kind := v_kind || 'p'::text; v_val := v_val || regexp_replace(v_tok, '[^0-9]', '', 'g');
      v_rng := v_rng || v_range; v_range := false;
    END IF;
  END LOOP;

  -- "double"/"triple" before a digit repeat it and vanish; anywhere else they are words.
  v_n := cardinality(v_kind);
  i := 1;
  WHILE i <= v_n LOOP
    IF v_kind[i] = 'm' THEN
      IF i < v_n AND v_kind[i + 1] = 'd' THEN
        v_k2 := v_k2 || 'd'::text;
        v_v2 := v_v2 || repeat(v_val[i + 1], v_val[i]::integer);
        v_r2 := v_r2 || v_rng[i];
        i := i + 2;
        CONTINUE;
      END IF;
      v_k2 := v_k2 || 'w'::text; v_v2 := v_v2 || ''::text;
    ELSE
      v_k2 := v_k2 || v_kind[i]; v_v2 := v_v2 || v_val[i];
    END IF;
    v_r2 := v_r2 || v_rng[i];
    i := i + 1;
  END LOOP;

  -- Ambiguous words, judged against the unambiguous digits around them as they were, so one
  -- counted word never makes its neighbour count.
  v_n := cardinality(v_k2);
  v_k3 := v_k2;
  FOR j IN 1..v_n LOOP
    IF v_k2[j] = 'a' THEN
      v_left := j > 1 AND v_k2[j - 1] = 'd';
      v_right := j < v_n AND v_k2[j + 1] = 'd';
      v_k3[j] := CASE WHEN (v_left AND v_right)
                        OR (v_left AND j > 2 AND v_k2[j - 2] = 'd')
                        OR (v_right AND j < v_n - 1 AND v_k2[j + 2] = 'd')
                      THEN 'd' ELSE 'w' END;
    END IF;
  END LOOP;
  v_ends_in_digit := v_n > 0 AND v_k3[v_n] <> 'w';

  -- Groups. A closing word (the last element is one added to close the final group) ends a group;
  -- a group that is two times or two prices joined only by a range mark becomes two lone shapes.
  v_k3 := v_k3 || 'w'::text; v_v2 := v_v2 || ''::text; v_r2 := v_r2 || false;
  FOR j IN 1..v_n + 1 LOOP
    IF v_k3[j] <> 'w' THEN
      IF cardinality(v_tk) = 0 THEN
        v_gstart := v_words_since;
      END IF;
      v_tk := v_tk || v_k3[j]; v_tv := v_tv || v_v2[j]; v_tr := v_tr || v_r2[j];
    ELSE
      IF cardinality(v_tk) = 2 AND v_tk[1] IN ('t', 'p') AND v_tk[2] = v_tk[1] AND v_tr[2] THEN
        v_gdig := v_gdig || v_tv[1] || v_tv[2];
        v_gwords := v_gwords || v_gstart || 1;
        v_gshaped := v_gshaped || true || true;
        v_words_since := 0;
      ELSIF cardinality(v_tk) > 0 THEN
        v_gdig := v_gdig || array_to_string(v_tv, '');
        v_gwords := v_gwords || v_gstart;
        v_gshaped := v_gshaped || (cardinality(v_tk) = 1 AND v_tk[1] IN ('t', 'p', 'q'));
        v_words_since := 0;
      END IF;
      v_tk := ARRAY[]::text[]; v_tv := ARRAY[]::text[]; v_tr := ARRAY[]::boolean[];
      v_words_since := v_words_since + 1;
    END IF;
  END LOOP;

  -- Runs: a group joins the one before when one word stands between them and neither is a lone
  -- time or price.
  longest := 0; longest_digits := ''; trailing_digits := NULL; trailing_shaped := false;
  v_n := cardinality(v_gdig);
  FOR j IN 1..v_n LOOP
    IF j > 1 AND v_gwords[j] = 1 AND NOT v_gshaped[j - 1] AND NOT v_gshaped[j] THEN
      v_chain := v_chain || v_gdig[j];
    ELSE
      v_chain := v_gdig[j];
    END IF;
    IF length(v_chain) > longest THEN
      longest := length(v_chain); longest_digits := v_chain;
    END IF;
  END LOOP;
  IF v_ends_in_digit AND v_n > 0 THEN
    trailing_digits := right(v_chain, 12);
    trailing_shaped := v_gshaped[v_n];
  END IF;
  RETURN NEXT;
END $$;

-- The tail store, behind two helpers so M1-PR6 can move it onto `meet_conversation_members`
-- without touching the filter.
CREATE FUNCTION private.meet_digit_tail(p_conversation_id uuid, p_sender uuid)
RETURNS TABLE (digits text, shaped boolean)
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT t.digits, t.shaped FROM private.meet_digit_tails t
  WHERE t.conversation_id = p_conversation_id AND t.sender_profile_id = p_sender
    AND t.updated_at > now() - make_interval(mins => greatest(coalesce(
          (private.remote_config_json('meet.contact_filter') ->> 'tail_window_minutes')::integer,
          10), 1));
$$;

CREATE FUNCTION private.meet_set_digit_tail(p_conversation_id uuid, p_sender uuid, p_digits text,
                                            p_shaped boolean DEFAULT false)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF coalesce(p_digits, '') = '' THEN
    DELETE FROM private.meet_digit_tails t
    WHERE t.conversation_id = p_conversation_id AND t.sender_profile_id = p_sender;
  ELSE
    INSERT INTO private.meet_digit_tails (conversation_id, sender_profile_id, digits, shaped,
                                          updated_at)
    VALUES (p_conversation_id, p_sender, right(p_digits, 12), coalesce(p_shaped, false), now())
    ON CONFLICT (conversation_id, sender_profile_id)
      DO UPDATE SET digits = EXCLUDED.digits, shaped = EXCLUDED.shaped,
                    updated_at = EXCLUDED.updated_at;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- The filter (§8.2), replacing M1-PR3's interim body under the same signature. It returns
-- `{action: allow|hold|block, category, rule_keys[]}`; the category is the one the sender is
-- shown and the rule keys are what the strike and the monthly false-positive review count, never
-- the matched words.
--
-- Precedence: any contact share blocks as `contact`; then a blocked term on this surface, in the
-- order solicitation, scam, sexual, underage, harassment; then a held term in the same order;
-- then a platform word on its own, which is allowed with the category `platform` so the app can
-- show a tip. Contact rules hold on every surface.
--
-- With a conversation and a sender (a message), the sender's tail is the group before this
-- message's first, and the new tail is stored: the trailing run when the message is delivered
-- (allow or hold), nothing when it is blocked, because the other person never saw those digits.
--
-- **Fail closed** (D2, OD-40): nothing here catches an exception. A rule table it cannot read, a
-- config value it cannot parse or a text too long to screen raises, and whatever called it
-- aborts; no path returns `allow` without having run every rule.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_screen_text(
  p_text text, p_country char(2), p_surface text, p_conversation_id uuid DEFAULT NULL,
  p_sender uuid DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_conf      jsonb := coalesce(private.remote_config_json('meet.contact_filter'), '{}'::jsonb);
  v_min       integer;
  v_norm      text;
  v_digits    text;
  v_terms     text;
  v_marked    text;
  v_runs      record;
  v_tail      text;
  v_tail_shaped boolean;
  v_contact   text[] := ARRAY[]::text[];
  v_block     text[] := ARRAY[]::text[];
  v_hold      text[] := ARRAY[]::text[];
  v_block_cat text[] := ARRAY[]::text[];
  v_hold_cat  text[] := ARRAY[]::text[];
  v_platform  boolean := false;
  v_rule      record;
  v_hit       boolean;
  v_order     text[] := ARRAY['solicitation', 'scam', 'sexual', 'underage', 'harassment'];
  v_result    jsonb;
BEGIN
  IF p_surface IS NULL OR p_surface NOT IN ('message', 'bio', 'first_name', 'prompt', 'status',
                                            'game_answer', 'reach_note')
     OR (p_conversation_id IS NOT NULL AND p_sender IS NULL)
     OR (p_country IS NOT NULL AND p_country !~ '^[A-Z]{2}$')
     OR length(p_text) > 4000 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- [A] Never looser than six digits or stricter than nine, whatever the config says.
  v_min := least(greatest(coalesce((v_conf ->> 'min_digits')::integer, 7), 6), 9);

  v_norm := private.meet_normalise_text(p_text);
  -- A letter standing directly beside a digit is read as the digit it imitates (§8.2 step 1).
  v_digits := regexp_replace(regexp_replace(v_norm, '(?<=[0-9])o|o(?=[0-9])', '0', 'g'),
                             '(?<=[0-9])[il|]|[il|](?=[0-9])', '1', 'g');
  -- Words only, single-spaced and padded, so a term is found as whole words with `position`.
  v_terms := ' ' || btrim(regexp_replace(v_norm, '[^a-z0-9]+', ' ', 'g')) || ' ';
  -- Tokens that keep @, dot and underscore, with every handle-shaped one written as #h#: "an
  -- optional @ and 3 to 30 of [a-z0-9._] containing _ or . or both letters and digits", or an @
  -- and 3 to 30 of them whatever they are ("@adaobi": nobody writes @ before a plain word), with
  -- sentence dots trimmed so "lol." is a word and not a handle, and a number with a unit or an
  -- ordinal ("9pm", "@9pm", "16yrs", "3rd") not counted as one, or "meet at 9pm on ig" would
  -- block. A handle-shaped token blocks only beside a platform word, a contact phrase or a mail
  -- provider; on its own it is allowed.
  SELECT ' ' || coalesce(string_agg(CASE
           WHEN length(c.core) BETWEEN 3 AND 30
                AND (c.core ~ '[._]' OR (c.core ~ '[a-z]' AND c.core ~ '[0-9]') OR c.at)
                AND c.core !~ '^[0-9]+(am|pm|st|nd|rd|th|s|k|m|cm|km|kg|yrs?|yo|hrs?|mins?)$'
           THEN '#h#'
           ELSE c.core END, ' ' ORDER BY c.n), '') || ' '
  INTO v_marked
  FROM (SELECT ltrim(btrim(t.m[1], '.'), '@') AS core, t.m[1] ~ '^@' AS at, t.n
        FROM regexp_matches(v_norm, '(@?[a-z0-9._]+)', 'g') WITH ORDINALITY t (m, n)) c
  WHERE c.core <> '';

  -- Phone and account numbers (§8.2 steps 2-4).
  IF p_conversation_id IS NOT NULL THEN
    SELECT t.digits, t.shaped INTO v_tail, v_tail_shaped
    FROM private.meet_digit_tail(p_conversation_id, p_sender) t;
  END IF;
  SELECT * INTO v_runs FROM private.meet_digit_runs(v_digits, v_tail, coalesce(v_tail_shaped, false));
  IF v_runs.longest >= v_min THEN
    v_contact := v_contact || 'digit_run'::text;
  END IF;
  IF v_runs.longest_digits ~ '0[789][01][0-9]{8}' THEN
    v_contact := v_contact || 'ng_mobile'::text;
  END IF;
  IF v_runs.longest_digits ~ '234[789][01][0-9]{8}' THEN
    v_contact := v_contact || 'ng_mobile_234'::text;
  END IF;
  IF length(v_runs.longest_digits) = 10 AND v_terms ~ ' (account|acct) ' THEN
    v_contact := v_contact || 'nuban'::text;
  END IF;

  -- Emails (§8.2 step 5): written out, or spelled with at and dot before a known ending.
  IF v_norm ~ '[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}'
     OR v_norm ~ '[a-z0-9._%+-]+( *@ *| *\( *at *\) *| *\[ *at *\] *| +at +)[a-z0-9-]+(\.| *\( *dot *\) *| *\[ *dot *\] *| +dot +)(com|net|org|ng|me|io|co|uk|us|info|biz|edu|xyz|app|live)\M' THEN
    v_contact := v_contact || 'email'::text;
  END IF;
  -- Links (§8.2 step 6).
  IF v_norm ~ '(https?://|www\.)'
     OR v_norm ~ '\m[a-z0-9-]+(\.| dot )(com|net|org|ng|me|io|co|app|ly|link|ee|gg|tv)\M' THEN
    v_contact := v_contact || 'link'::text;
  END IF;

  -- The rules table (§8.2 steps 7-8): this surface's rules, the global ones and the country's.
  -- One alternation per rule rather than one pattern per term, so the handful of patterns a call
  -- uses stay in the backend's compiled-regex cache.
  FOR v_rule IN
    SELECT r.key, r.category, r.match_kind, r.action,
           (SELECT string_agg(btrim(regexp_replace(t, '[^a-z0-9]+', ' ', 'g')), '|')
            FROM unnest(r.match_terms) t) AS alt
    FROM public.meet_text_rules r
    WHERE r.active AND p_surface = ANY (r.surfaces)
      AND (r.country_code IS NULL OR r.country_code = p_country)
    ORDER BY r.key
  LOOP
    v_hit := false;
    IF v_rule.match_kind IN ('term', 'term_money') THEN
      v_hit := v_terms ~ (' (' || v_rule.alt || ') ')
               AND (v_rule.match_kind = 'term' OR v_digits ~ '[0-9]' OR v_terms ~ ' send ');
    ELSIF v_rule.match_kind = 'platform' THEN
      IF v_marked ~ (' (' || v_rule.alt || ') ([^ ]+ ){0,2}#h# ')
         OR v_marked ~ (' #h# ([^ ]+ ){0,2}(' || v_rule.alt || ') ') THEN
        v_contact := v_contact || 'handle'::text;
      ELSIF v_terms ~ (' (' || v_rule.alt || ') ') THEN
        v_platform := true;
      END IF;
    ELSIF v_rule.match_kind = 'contact_phrase' THEN
      IF v_marked ~ (' (' || v_rule.alt || ') ([^ ]+ ){0,2}#h# ') THEN
        v_contact := v_contact || 'handle'::text;
      END IF;
    ELSIF v_rule.match_kind = 'mail_provider' THEN
      IF v_marked ~ (' (' || v_rule.alt || ') ([^ ]+ ){0,2}#h# ')
         OR v_marked ~ (' #h# ([^ ]+ ){0,2}(' || v_rule.alt || ') ') THEN
        v_contact := v_contact || 'email'::text;
      END IF;
    END IF;
    IF v_hit AND v_rule.action = 'block' THEN
      v_block := v_block || v_rule.key; v_block_cat := v_block_cat || v_rule.category;
    ELSIF v_hit THEN
      v_hold := v_hold || v_rule.key; v_hold_cat := v_hold_cat || v_rule.category;
    END IF;
  END LOOP;

  IF cardinality(v_contact) > 0 THEN
    v_result := jsonb_build_object('action', 'block', 'category', 'contact',
      'rule_keys', (SELECT to_jsonb(array_agg(DISTINCT k ORDER BY k)) FROM unnest(v_contact) k));
  ELSIF cardinality(v_block) > 0 THEN
    v_result := jsonb_build_object('action', 'block',
      'category', (SELECT c FROM unnest(v_order) WITH ORDINALITY o (c, n)
                   WHERE c = ANY (v_block_cat) ORDER BY n LIMIT 1),
      'rule_keys', to_jsonb(v_block));
  ELSIF cardinality(v_hold) > 0 THEN
    v_result := jsonb_build_object('action', 'hold',
      'category', (SELECT c FROM unnest(v_order) WITH ORDINALITY o (c, n)
                   WHERE c = ANY (v_hold_cat) ORDER BY n LIMIT 1),
      'rule_keys', to_jsonb(v_hold));
  ELSIF v_platform THEN
    v_result := jsonb_build_object('action', 'allow', 'category', 'platform',
                                   'rule_keys', '["platform_mention"]'::jsonb);
  ELSE
    v_result := jsonb_build_object('action', 'allow', 'category', NULL, 'rule_keys', '[]'::jsonb);
  END IF;

  IF p_conversation_id IS NOT NULL THEN
    PERFORM private.meet_set_digit_tail(p_conversation_id, p_sender,
      CASE WHEN v_result ->> 'action' = 'block' THEN NULL ELSE v_runs.trailing_digits END,
      v_runs.trailing_shaped);
  END IF;
  RETURN v_result;
END $$;

-- ---------------------------------------------------------------------------
-- Safety events (§3.2.3): what the filter and the gate refused, by kind and rule key. **No
-- content**, ever: the false-positive review (RB-17) counts rule keys, and a person reviewing a
-- strike reads the report or the case, not this. Monthly partitions, dropped after
-- `meet.retention.safety_event_months`.
-- ---------------------------------------------------------------------------
CREATE TABLE public.meet_safety_events (
  id         bigint GENERATED ALWAYS AS IDENTITY,
  user_id    uuid NOT NULL,
  kind       text NOT NULL CHECK (kind IN ('contact_blocked', 'solicitation_blocked',
                                           'platform_mention', 'rate_limited', 'age_refused',
                                           'device_refused', 'restricted')),
  surface    text NOT NULL CHECK (surface ~ '^[a-z_]{2,30}$'),
  rule_keys  text[] NOT NULL DEFAULT '{}'::text[],
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (id, created_at)
) PARTITION BY RANGE (created_at);
CREATE INDEX meet_safety_events_user ON public.meet_safety_events (user_id, created_at DESC);

ALTER TABLE public.meet_safety_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_safety_events FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.meet_safety_events FROM PUBLIC, anon, authenticated, service_role;

-- A partition is a table of its own: it takes the schema's default privileges, not the parent's
-- grants, and the service role bypasses RLS [S]. So every partition, the ones the daily job makes
-- included, has every privilege revoked as it is made; partitions are created only through here.
CREATE FUNCTION private.meet_ensure_safety_partitions(p_months_ahead integer DEFAULT 3)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_created integer;
  v_part    text;
BEGIN
  v_created := private.ensure_monthly_partitions('public.meet_safety_events'::regclass,
                                                 p_months_ahead);
  FOR v_part IN
    SELECT c.relname FROM pg_catalog.pg_inherits i JOIN pg_catalog.pg_class c ON c.oid = i.inhrelid
    WHERE i.inhparent = 'public.meet_safety_events'::regclass
  LOOP
    EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC, anon, authenticated, service_role', v_part);
  END LOOP;
  RETURN v_created;
END $$;

SELECT private.meet_ensure_safety_partitions(3);

-- Retention by partition, as for `location_samples`: a month goes only when all of it is older
-- than the cutoff, so the promise is "at least", never less. The digit tails go here too: they
-- matter for minutes, and a day is generous.
CREATE FUNCTION private.meet_drop_expired_safety_partitions()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_months integer := greatest(coalesce(
    (private.remote_config_json('meet.retention') ->> 'safety_event_months')::integer, 3), 1);
  v_cutoff date := date_trunc('month', now() - make_interval(months => v_months))::date;
  v_part   record;
  v_count  integer := 0;
BEGIN
  FOR v_part IN
    SELECT c.relname
    FROM pg_catalog.pg_inherits i
    JOIN pg_catalog.pg_class c ON c.oid = i.inhrelid
    WHERE i.inhparent = 'public.meet_safety_events'::regclass
      AND c.relname < format('meet_safety_events_y%sm%s', to_char(v_cutoff, 'YYYY'),
                             to_char(v_cutoff, 'MM'))
  LOOP
    EXECUTE format('DROP TABLE public.%I', v_part.relname);
    v_count := v_count + 1;
  END LOOP;
  DELETE FROM private.meet_digit_tails t WHERE t.updated_at < now() - interval '1 day';
  RETURN v_count;
END $$;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('meet-safety-partitions', '33 3 * * *',
      $cron$SELECT private.meet_ensure_safety_partitions(3),
                   private.meet_drop_expired_safety_partitions()$cron$);
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Restrictions (§3.2.3): a rate limit with an end, not a ban. The filter writes them after three
-- strikes in a day (`auto_contact`); a moderator resolving a report can too.
-- ---------------------------------------------------------------------------
CREATE TABLE public.meet_restrictions (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  scope       text NOT NULL CHECK (scope IN ('messages', 'new_conversations', 'likes', 'statuses',
                                             'reach', 'all')),
  source      text NOT NULL CHECK (source IN ('auto_contact', 'auto_rate', 'moderator')),
  reason_code text CHECK (reason_code ~ '^[a-z0-9_]{2,60}$'),
  starts_at   timestamptz NOT NULL DEFAULT now(),
  ends_at     timestamptz NOT NULL,
  lifted_at   timestamptz,
  created_by  uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  CONSTRAINT meet_restrictions_window CHECK (ends_at > starts_at)
);
CREATE INDEX meet_restrictions_active ON public.meet_restrictions (user_id, ends_at)
  WHERE lifted_at IS NULL;

-- ---------------------------------------------------------------------------
-- Suspensions (§3.2.3, §4.3). A meet moderator may suspend for up to 30 days and a super admin
-- for up to 365. A permanent ban is for child safety, underage and ban evasion only, and needs a
-- second person: whoever asks for it gets an interim suspension at their own maximum and an
-- `approvals` row; only when a different super admin signs that row does `ends_at` become NULL.
-- The trigger below makes that structural: no write path can produce a permanent row without an
-- approved, four-eyed `meet_ban` approval for that very suspension.
-- ---------------------------------------------------------------------------
CREATE TABLE public.meet_suspensions (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  reason_code text NOT NULL CHECK (reason_code IN ('harassment', 'scam', 'solicitation',
                                                   'sexual_content', 'underage', 'child_safety',
                                                   'fake_profile', 'ban_evasion', 'other')),
  starts_at   timestamptz NOT NULL DEFAULT now(),
  ends_at     timestamptz,
  approval_id uuid REFERENCES public.approvals (id),
  decided_by  uuid NOT NULL REFERENCES auth.users (id),
  note        text CHECK (length(note) <= 500),
  lifted_at   timestamptz,
  lifted_by   uuid REFERENCES auth.users (id),
  lift_note   text CHECK (length(lift_note) <= 500),
  created_at  timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT meet_suspensions_permanent_reason
    CHECK (ends_at IS NOT NULL OR reason_code IN ('child_safety', 'underage', 'ban_evasion')),
  CONSTRAINT meet_suspensions_permanent_signed CHECK (ends_at IS NOT NULL OR approval_id IS NOT NULL),
  CONSTRAINT meet_suspensions_window CHECK (ends_at IS NULL OR ends_at > starts_at),
  CONSTRAINT meet_suspensions_lift_whole CHECK ((lifted_at IS NULL) = (lifted_by IS NULL))
);
CREATE INDEX meet_suspensions_user ON public.meet_suspensions (user_id) WHERE lifted_at IS NULL;

CREATE FUNCTION private.meet_suspensions_check_signed()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF NEW.ends_at IS NULL AND NOT EXISTS (
       SELECT 1 FROM public.approvals a
       WHERE a.id = NEW.approval_id AND a.subject_kind = 'meet_ban'
         AND a.subject_id = NEW.id::text AND a.status = 'approved'
         AND a.approved_by IS NOT NULL AND a.approved_by <> a.requested_by) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'a permanent ban needs a second approver';
  END IF;
  RETURN NEW;
END $$;

CREATE TRIGGER meet_suspensions_check_signed
  BEFORE INSERT OR UPDATE OF ends_at, approval_id ON public.meet_suspensions
  FOR EACH ROW EXECUTE FUNCTION private.meet_suspensions_check_signed();

-- The phones of a suspended account, barred for as long as the suspension runs (a permanent ban
-- for ever), so a second account on the same handset is not the way back. The account's own
-- suspension already refuses it; these refuse everybody else on those phones.
CREATE TABLE public.meet_banned_devices (
  device_fingerprint_hash bytea PRIMARY KEY CHECK (length(device_fingerprint_hash) > 0),
  suspension_id           uuid NOT NULL REFERENCES public.meet_suspensions (id) ON DELETE CASCADE,
  expires_at              timestamptz,
  created_at              timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX meet_banned_devices_suspension ON public.meet_banned_devices (suspension_id);

-- ---------------------------------------------------------------------------
-- Reports (§3.2.3, §4.2, §8.4) and the evidence copied with them. Separate from the errands
-- `reports` table, which support reads (D25).
--
-- Two columns are not in the design's list. `origin`: a report is a member's, or one the system
-- opens for the child-safety review a moderator's decision calls for (a photo rejected as
-- appearing under 18). `held_subject`: whether this report put the subject on a discovery hold,
-- so dismissing it releases exactly that.
-- ---------------------------------------------------------------------------
CREATE TABLE public.meet_reports (
  id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  origin              text NOT NULL DEFAULT 'member' CHECK (origin IN ('member', 'system')),
  reporter_user_id    uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  reporter_profile_id uuid,
  subject_user_id     uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  subject_profile_id  uuid,
  subject_kind        text NOT NULL CHECK (subject_kind IN ('meet_profile', 'meet_photo',
                                                            'meet_prompt', 'meet_message',
                                                            'meet_status', 'meet_game_answer',
                                                            'meet_reach', 'none')),
  subject_id          text CHECK (length(subject_id) <= 100),
  reason_code         text NOT NULL CHECK (reason_code IN ('underage', 'child_safety',
                                                           'fake_or_impersonation',
                                                           'scam_or_money_request',
                                                           'asking_for_gifts', 'sexual_content',
                                                           'harassment', 'hate',
                                                           'threat_or_violence', 'contact_sharing',
                                                           'spam', 'offline_safety', 'other')),
  details             text CHECK (length(details) <= 2000),
  priority            smallint NOT NULL CHECK (priority BETWEEN 1 AND 5),
  status              text NOT NULL DEFAULT 'open'
                      CHECK (status IN ('open', 'reviewing', 'actioned', 'dismissed', 'escalated')),
  outcome             text CHECK (outcome IN ('dismissed', 'content_removed', 'warned', 'restricted',
                                              'suspended', 'escalated')),
  case_id             uuid REFERENCES public.moderation_cases (id) ON DELETE SET NULL,
  held_subject        boolean NOT NULL DEFAULT false,
  sla_due_at          timestamptz NOT NULL,
  resolved_by         uuid REFERENCES auth.users (id),
  resolved_at         timestamptz,
  resolution_note     text CHECK (length(resolution_note) <= 1000),
  created_at          timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT meet_reports_subject CHECK ((subject_kind = 'none') = (subject_id IS NULL)),
  CONSTRAINT meet_reports_none_is_child_safety
    CHECK (subject_kind <> 'none' OR reason_code = 'child_safety'),
  CONSTRAINT meet_reports_resolved
    CHECK ((resolved_at IS NULL) = (status IN ('open', 'reviewing', 'escalated')))
);
CREATE INDEX meet_reports_queue ON public.meet_reports (status, priority, sla_due_at);
CREATE INDEX meet_reports_reporter ON public.meet_reports (reporter_user_id, created_at DESC);
CREATE INDEX meet_reports_subject ON public.meet_reports (subject_user_id, created_at DESC);
CREATE INDEX meet_reports_case ON public.meet_reports (case_id) WHERE case_id IS NOT NULL;

-- A snapshot of what was reported, taken when it was reported: an erasure or an edit afterwards
-- cannot remove what a moderator has to see (§1.7, D25). Photos are copied by the storage worker
-- to `meet-media/<subject_profile_id>/e/<report_id>/<photo_id>.<ext>` (`media_copies`, from
-- `media_sources`); no folder sweep touches `e/`. `retain_until` is set when the report closes
-- (closure + `meet.retention.evidence_after_close_days`); M1-PR8's daily job purges after it.
CREATE TABLE public.meet_report_evidence (
  report_id     uuid PRIMARY KEY REFERENCES public.meet_reports (id) ON DELETE CASCADE,
  snapshot      jsonb NOT NULL,
  media_sources text[] NOT NULL DEFAULT '{}'::text[],
  media_copies  text[] NOT NULL DEFAULT '{}'::text[],
  captured_at   timestamptz NOT NULL DEFAULT now(),
  retain_until  timestamptz,
  CONSTRAINT meet_report_evidence_pairs
    CHECK (cardinality(media_sources) = cardinality(media_copies))
);
-- Erasing one photo's file asks which evidence was copied from it (`meet_erase_photo_files`).
CREATE INDEX meet_report_evidence_sources ON public.meet_report_evidence USING gin (media_sources);

ALTER TABLE public.meet_restrictions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_restrictions FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_suspensions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_suspensions FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_banned_devices ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_banned_devices FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_reports ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_reports FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_report_evidence ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_report_evidence FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.meet_restrictions, public.meet_suspensions, public.meet_banned_devices,
  public.meet_reports, public.meet_report_evidence
  FROM PUBLIC, anon, authenticated, service_role;

-- Server-only configuration this PR reads. `[A]` all: product numbers, not facts.
INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('meet.moderation.restrict_hours', NULL, '72', false),
  ('meet.risk', NULL,
   '{"solicitation_strikes_7d": 3, "money_reports_30d": 2, "dismissed_child_reports_30d": 3}',
   false)
ON CONFLICT (key, country_code) DO NOTHING;

-- ---------------------------------------------------------------------------
-- Blocks learn where they were made (§2.9, OD-52). `is_blocked_pair` is not touched, so a Meet
-- block is a block everywhere. The read policy is restated from 20260922120700: a blocker reads
-- the errands blocks they made, as before, but never a Meet one, whose `blocked_id` is the auth
-- uid behind an opaque Meet profile (D15); `meet_blocked_profiles` lists those by profile id.
-- Staff read errands blocks in scope as before, and Meet blocks only as a meet moderator in scope
-- or a super admin, never one that blocks them.
-- ---------------------------------------------------------------------------
ALTER TABLE public.blocks
  ADD COLUMN source text NOT NULL DEFAULT 'errands' CHECK (source IN ('errands', 'meet'));

DROP POLICY blocks_read_own ON public.blocks;
CREATE POLICY blocks_read_own ON public.blocks FOR SELECT TO authenticated
  USING ((source = 'errands'
          AND (blocker_id = (SELECT auth.uid())
               OR (SELECT private.admin_may_read_user(blocks.blocker_id,
                     ARRAY['support_agent']::public.admin_role[]))))
         OR (source = 'meet'
             AND blocked_id IS DISTINCT FROM (SELECT auth.uid())
             AND (SELECT private.admin_may_read_user(blocks.blocker_id,
                    ARRAY['meet_moderator']::public.admin_role[]))));

-- ---------------------------------------------------------------------------
-- Moderation (§2.9, §8.3, D25). The subject-kind CHECK, restated from 20261024120100 with the six
-- Meet kinds (`meet_reach_note` comes with M2).
-- ---------------------------------------------------------------------------
ALTER TABLE public.moderation_cases DROP CONSTRAINT moderation_cases_subject_kind_check;
ALTER TABLE public.moderation_cases ADD CONSTRAINT moderation_cases_subject_kind_check
  CHECK (subject_kind IN ('request', 'message', 'rating', 'profile', 'meetup', 'meet_profile',
                          'meet_prompt', 'meet_photo', 'meet_status', 'meet_message',
                          'meet_game_answer'));
CREATE INDEX moderation_cases_meet_open ON public.moderation_cases (subject_kind, subject_id)
  WHERE status = 'open' AND subject_kind LIKE 'meet\_%';

-- Restated from 20260922121000. Errands cases read exactly as before. A Meet case is read by a
-- meet moderator in the subject's country or a super admin, and by nobody else: not support, and
-- **not its author**, because an author who can see that a case was opened on them can see that
-- they were reported (the report oracle). The author learns of a decision by a notice. That holds
-- for an author who is also staff: a moderator with a Meet profile does not see cases about it.
DROP POLICY moderation_cases_read ON public.moderation_cases;
CREATE POLICY moderation_cases_read ON public.moderation_cases FOR SELECT TO authenticated
  USING ((subject_kind NOT LIKE 'meet\_%'
          AND (author_id = (SELECT auth.uid())
               OR (SELECT private.admin_may_read_countries(
                     private.moderation_subject_countries(moderation_cases.subject_kind,
                                                          moderation_cases.subject_id,
                                                          moderation_cases.author_id),
                     ARRAY['support_agent']::public.admin_role[]))))
         OR (subject_kind LIKE 'meet\_%'
             AND author_id IS DISTINCT FROM (SELECT auth.uid())
             AND (SELECT private.admin_may_read_countries(
                    private.moderation_subject_countries(moderation_cases.subject_kind,
                                                         moderation_cases.subject_id,
                                                         moderation_cases.author_id),
                    ARRAY['meet_moderator']::public.admin_role[]))));

-- Restated from 20260922121000 with Meet cases left out: they have their own queue.
CREATE OR REPLACE FUNCTION public.moderation_queue(p_limit integer DEFAULT 50)
RETURNS SETOF public.moderation_cases
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT * FROM public.moderation_cases c
  WHERE c.status = 'open'
    AND c.subject_kind NOT LIKE 'meet\_%'
    AND private.admin_may_read_countries(
          private.moderation_subject_countries(c.subject_kind, c.subject_id, c.author_id),
          ARRAY['support_agent']::public.admin_role[])
  ORDER BY c.created_at
  LIMIT least(greatest(coalesce(p_limit, 50), 1), 200);
END $$;

-- Restated from 20260921120200, its only definition, with one check added: a Meet case is not
-- this function's to decide, for anybody, and answers as if it did not exist
-- (`admin_meet_decide_case` decides it). Everything else is unchanged.
CREATE OR REPLACE FUNCTION public.decide_moderation_case(
  p_idempotency_key text, p_case_id uuid, p_uphold boolean)
RETURNS public.moderation_case_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_case   public.moderation_cases%ROWTYPE;
  v_status public.moderation_case_status;
  v_new    public.moderation_status;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'decide_moderation_case',
    jsonb_build_object('case_id', p_case_id, 'uphold', p_uphold));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.moderation_case_status;
  END IF;

  SELECT * INTO v_case FROM public.moderation_cases c WHERE c.id = p_case_id FOR UPDATE;
  -- Meet v5 M1-PR4: a Meet case is decided only through admin_meet_decide_case.
  IF NOT FOUND OR v_case.subject_kind LIKE 'meet\_%' THEN
    RAISE EXCEPTION 'ERR_MODERATION_CASE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_case.status <> 'open' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  v_status := CASE WHEN p_uphold THEN 'upheld' ELSE 'overturned' END::public.moderation_case_status;
  v_new := CASE WHEN p_uphold THEN 'rejected' ELSE 'approved' END::public.moderation_status;

  UPDATE public.moderation_cases c
  SET status = v_status, reviewer_id = v_uid, reviewed_at = now()
  WHERE c.id = p_case_id;

  IF v_case.subject_kind = 'message' THEN
    UPDATE public.messages m SET moderation_status = v_new
    WHERE m.id = v_case.subject_id::bigint;
  ELSIF v_case.subject_kind = 'rating' THEN
    UPDATE public.ratings r SET moderation_status = v_new WHERE r.id = v_case.subject_id::uuid;
  ELSIF v_case.subject_kind = 'request' THEN
    UPDATE public.requests r SET moderation_status = v_new WHERE r.id = v_case.subject_id::uuid;
    -- A rejected request has to leave the market, not merely carry a flag: the feed and the
    -- matcher read `status`, and a reviewer who takes content down expects it gone. Only while
    -- nobody has agreed to it — once there is a job and money behind it, taking it down is a
    -- dispute (Phase 5), not a moderation decision.
    IF p_uphold THEN
      UPDATE public.requests r
      SET status = 'cancelled', cancelled_at = now(),
          cancellation_reason_code = 'moderation_upheld', version = r.version + 1
      WHERE r.id = v_case.subject_id::uuid
        AND r.status IN ('draft', 'published', 'offers_received', 'negotiating');
    END IF;
  END IF;

  -- The author is told either way. A hold that is overturned is worth knowing about too: it is
  -- the difference between "the app is broken" and "somebody looked at it".
  IF v_case.author_id IS NOT NULL THEN
    PERFORM private.notify(v_case.author_id, 'system',
      'notification.moderation.title',
      CASE WHEN p_uphold THEN 'notification.moderation.upheld'
           ELSE 'notification.moderation.overturned' END,
      jsonb_build_object('case_id', p_case_id, 'subject_kind', v_case.subject_kind,
                         'rule_keys', ARRAY(SELECT l ->> 'rule_key'
                                            FROM jsonb_array_elements(v_case.labels) AS l)));
  END IF;

  PERFORM private.audit_write('moderation.decide', 'public.moderation_cases', p_case_id::text,
    jsonb_build_object('status', v_case.status), jsonb_build_object('status', v_status), NULL);
  PERFORM private.emit_event('moderation', p_case_id::text, 'moderation.decided',
    jsonb_build_object('case_id', p_case_id, 'status', v_status, 'by', v_uid));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', v_status));
  RETURN v_status;
END $$;

-- ---------------------------------------------------------------------------
-- Approvals (§2.9). `approval_subject_country` restated from 20260922121400 with a `meet_ban`
-- branch: the subject is the interim suspension, the country its account's. The read policy is
-- restated from the same migration so a `meet_ban` row is read by a meet moderator in scope (who
-- may have asked for it) and a super admin, never by a finance officer, who reads the errands
-- kinds as before (D25: a ban request names a person and a child-safety reason), and never by the
-- person it names, staff included. The policy cannot read `meet_suspensions` as the invoker, so
-- it reads the person from the payload `admin_meet_suspend` writes.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.approval_subject_country(p_kind text, p_id text)
RETURNS char(2)
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  -- `w.id::text = p_id` and not `p_id::uuid`: a subject id that is not a uuid must resolve to
  -- nothing, not raise inside a policy. Same lesson as moderation_subject_countries.
  SELECT CASE p_kind
    WHEN 'withdrawal' THEN (
      SELECT p.country_code FROM public.withdrawals w
      JOIN public.profiles p ON p.user_id = w.user_id
      WHERE w.id::text = p_id)
    WHEN 'config_change' THEN (
      SELECT c.country_code FROM public.config_changes c WHERE c.id::text = p_id)
    WHEN 'meet_ban' THEN (
      SELECT p.country_code FROM public.meet_suspensions s
      JOIN public.profiles p ON p.user_id = s.user_id
      WHERE s.id::text = p_id)
    ELSE NULL
  END;
$$;

DROP POLICY approvals_read_own_or_admin ON public.approvals;
CREATE POLICY approvals_read_own_or_admin ON public.approvals FOR SELECT TO authenticated
  USING (requested_by = (SELECT auth.uid())
         OR (subject_kind <> 'meet_ban'
             AND (SELECT private.admin_may_read_country(
                   private.approval_subject_country(approvals.subject_kind, approvals.subject_id),
                   ARRAY['finance_officer']::public.admin_role[])))
         OR (subject_kind = 'meet_ban'
             AND (approvals.payload ->> 'user_id') IS DISTINCT FROM (SELECT auth.uid())::text
             AND (SELECT private.admin_may_read_country(
                   private.approval_subject_country(approvals.subject_kind, approvals.subject_id),
                   ARRAY['meet_moderator']::public.admin_role[]))));

-- ---------------------------------------------------------------------------
-- The access check gains the suspension (§2.3 step 5), so discovery, media and every Meet
-- function follow it: `meet_discoverable_to` and `meet_media_visible_to` already ask
-- `meet_access_refusal` for both people (M1-PR3's review).
-- ---------------------------------------------------------------------------

-- When the person's current suspension ends: NULL when there is none, 'infinity' for a permanent
-- ban. Several can overlap (a moderator's 30 days, then a super admin's year); the latest wins.
CREATE FUNCTION private.meet_suspended_until(p_user uuid)
RETURNS timestamptz
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT max(coalesce(s.ends_at, 'infinity'::timestamptz))
  FROM public.meet_suspensions s
  WHERE s.user_id = p_user AND s.lifted_at IS NULL AND s.starts_at <= now()
    AND (s.ends_at IS NULL OR s.ends_at > now());
$$;

-- When the person's restriction on a scope ends, NULL when there is none. An `all` restriction
-- covers every scope. For M1-PR5 (likes) and M1-PR6 (messages, new conversations).
CREATE FUNCTION private.meet_restricted_until(p_user uuid, p_scope text)
RETURNS timestamptz
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT max(r.ends_at)
  FROM public.meet_restrictions r
  WHERE r.user_id = p_user AND r.lifted_at IS NULL AND r.starts_at <= now() AND r.ends_at > now()
    AND (r.scope = p_scope OR r.scope = 'all');
$$;

-- Restated whole from 20261126120200: a phone barred by a suspension of somebody else is barred
-- for this account too. The account's own suspension answers `ERR_MEET_SUSPENDED` through the
-- suspension check rather than through its own phone, so the person is told what happened.
CREATE OR REPLACE FUNCTION private.meet_device_refused(p_user uuid)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.user_devices d
    JOIN public.meet_age_refusal_devices r ON r.device_fingerprint_hash = d.device_fingerprint_hash
    WHERE d.user_id = p_user AND r.expires_at > now())
  OR EXISTS (
    SELECT 1 FROM public.user_devices d
    JOIN public.user_devices other ON other.device_fingerprint_hash = d.device_fingerprint_hash
                                  AND other.user_id <> d.user_id
    JOIN public.meet_eligibility e ON e.user_id = other.user_id AND e.status = 'refused_minor'
    WHERE d.user_id = p_user
      AND e.updated_at > now() - make_interval(
            days => private.meet_retention_days('age_refusal_device_days', 365)))
  OR EXISTS (
    SELECT 1 FROM public.user_devices d
    JOIN public.meet_banned_devices b ON b.device_fingerprint_hash = d.device_fingerprint_hash
    JOIN public.meet_suspensions s ON s.id = b.suspension_id
    WHERE d.user_id = p_user AND s.user_id <> p_user AND s.lifted_at IS NULL
      AND (b.expires_at IS NULL OR b.expires_at > now()));
$$;

-- Restated whole from 20261126120200 with step 5, the suspension, between the guidelines and
-- the profile, as §2.3 orders them.
CREATE OR REPLACE FUNCTION private.meet_access_refusal(p_user uuid, p_feature text, p_need_profile boolean)
RETURNS text
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_country char(2);
  v_status  text;
  v_version integer;
BEGIN
  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = p_user;
  IF NOT private.meet_flag_on(p_feature, p_user, v_country) THEN
    RETURN 'ERR_FEATURE_UNAVAILABLE';
  END IF;
  IF v_country IS NULL THEN
    RETURN 'ERR_COUNTRY_NOT_SET';
  END IF;
  SELECT e.status, e.guidelines_version INTO v_status, v_version
  FROM public.meet_eligibility e WHERE e.user_id = p_user;
  IF private.meet_device_refused(p_user) OR v_status IN ('refused_minor', 'revoked') THEN
    RETURN 'ERR_MEET_UNAVAILABLE';
  END IF;
  IF v_status IS NULL THEN
    RETURN 'ERR_MEET_ELIGIBILITY_REQUIRED';
  END IF;
  IF v_version < private.meet_guidelines_version() THEN
    RETURN 'ERR_MEET_GUIDELINES_OUTDATED';
  END IF;
  IF private.meet_suspended_until(p_user) IS NOT NULL THEN
    RETURN 'ERR_MEET_SUSPENDED';
  END IF;
  IF p_need_profile AND NOT EXISTS (SELECT 1 FROM public.meet_profiles mp
                                    WHERE mp.user_id = p_user AND mp.status = 'active') THEN
    RETURN 'ERR_MEET_PROFILE_INCOMPLETE';
  END IF;
  RETURN NULL;
END $$;

-- Restated whole from 20261126120200. M1-PR3 left open whether somebody suspended may leave the
-- way somebody shut out can: they may. Pausing, hiding and deleting take a person out of view,
-- which is what a suspension wants anyway, and deleting the profile leaves the suspension, the
-- reports and the evidence where they are.
CREATE OR REPLACE FUNCTION private.meet_require_exit(p_user uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_refusal text;
BEGIN
  IF p_user IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_refusal := private.meet_access_refusal(p_user, 'meet.v5', false);
  IF v_refusal NOT IN ('ERR_MEET_UNAVAILABLE', 'ERR_MEET_GUIDELINES_OUTDATED',
                       'ERR_MEET_SUSPENDED') THEN
    RAISE EXCEPTION '%', v_refusal USING ERRCODE = 'P0001';
  END IF;
END $$;

-- The check for the safety verbs (§4.2 Safety): report, block, unblock, the blocked list. They
-- work whenever Meet is on for the person and they passed the 18+ gate, **suspended or with
-- outdated guidelines included**: a person must never be unable to report or block. Somebody the
-- gate refused (a minor, a barred phone) is not a Meet member and gets the same answer as
-- everywhere else.
CREATE FUNCTION private.meet_require_safety(p_user uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_refusal text;
BEGIN
  IF p_user IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_refusal := private.meet_access_refusal(p_user, 'meet.v5', false);
  IF v_refusal NOT IN ('ERR_MEET_GUIDELINES_OUTDATED', 'ERR_MEET_SUSPENDED') THEN
    RAISE EXCEPTION '%', v_refusal USING ERRCODE = 'P0001';
  END IF;
END $$;

-- Restated whole from 20261126120200, which checked its arguments and recorded nothing until this
-- table existed. Kind, surface and rule keys: never the text.
CREATE OR REPLACE FUNCTION private.meet_note_safety_event(
  p_user uuid, p_kind text, p_surface text, p_rule_keys text[])
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF p_user IS NULL OR p_surface IS NULL OR p_rule_keys IS NULL
     OR p_kind IS NULL OR p_kind NOT IN ('contact_blocked', 'solicitation_blocked',
                                         'platform_mention', 'rate_limited', 'age_refused',
                                         'device_refused', 'restricted') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.meet_safety_events (user_id, kind, surface, rule_keys)
  VALUES (p_user, p_kind, p_surface, p_rule_keys);
END $$;

-- Restated whole from 20261126120200, which answered "none" until the tables existed. What
-- `meet_get_state` shows: the restrictions running now, and the suspension with its end (NULL for
-- a permanent ban). The reason is not shown here; the notice that told the person says it.
CREATE OR REPLACE FUNCTION private.meet_state_safety(p_user uuid)
RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'restrictions', coalesce((
      SELECT jsonb_agg(jsonb_build_object('scope', r.scope, 'ends_at', r.ends_at)
                       ORDER BY r.ends_at, r.scope)
      FROM public.meet_restrictions r
      WHERE r.user_id = p_user AND r.lifted_at IS NULL AND r.starts_at <= now()
        AND r.ends_at > now()), '[]'::jsonb),
    'suspension', (SELECT CASE WHEN u.until IS NULL THEN NULL
                               ELSE jsonb_build_object('ends_at',
                                      CASE WHEN u.until = 'infinity' THEN NULL ELSE u.until END)
                          END
                   FROM (SELECT private.meet_suspended_until(p_user) AS until) u))
  WHERE p_user IS NOT NULL;
$$;

-- ---------------------------------------------------------------------------
-- What the owner is shown of a hold (D25, M1-PR4's review). The discovery hold an `underage` or
-- `child_safety` report puts on its subject (OD-49) is the one thing a report changes that its
-- subject could see: `held` flipping from false to true on a profile with clean text and approved
-- photos tells them they were reported for child safety, and often by whom. So the owner's `held`
-- is a moderation hold or held text, never a report's hold; the profile is out of discovery all
-- the same. `meet_own_profile_json` (behind `meet_get_my_profile`) and `meet_get_state` are
-- restated whole from 20261126120200 with that one expression changed.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_own_profile_json(p_profile_id uuid)
RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'id', mp.id,
    'first_name', mp.first_name,
    'bio', mp.bio,
    'intent', mp.intent,
    'gender', mp.gender,
    'show_gender', mp.show_gender,
    'interests', to_jsonb(mp.interests),
    'area', CASE WHEN mp.area_geohash IS NULL THEN NULL
                 ELSE jsonb_build_object('label', c.name, 'city_code', mp.area_city_code,
                                         'set_at', mp.area_set_at) END,
    'status', mp.status,
    'discoverable', mp.discoverable,
    'paused', mp.paused_at IS NOT NULL,
    'verified', mp.photo_verified_at IS NOT NULL,
    'held', mp.text_moderation = 'held'
            OR (mp.hold_reason IS NOT NULL
                AND mp.hold_reason NOT IN ('child_safety_report', 'underage_report')),
    'text_moderation', mp.text_moderation,
    'completeness', private.meet_profile_completeness(mp.id),
    'version', mp.version)
  FROM public.meet_profiles mp
  LEFT JOIN public.cities c ON c.country_code = mp.country_code AND c.code = mp.area_city_code
  WHERE mp.id = p_profile_id;
$$;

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
  SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  v_safety := private.meet_state_safety(v_uid);
  RETURN jsonb_build_object(
    'v5', true,
    'features', (SELECT coalesce(jsonb_agg(f.name ORDER BY f.n), '[]'::jsonb)
                 FROM unnest(ARRAY['discovery', 'nearby', 'chat', 'statuses', 'games',
                                   'photo_verification']) WITH ORDINALITY f (name, n)
                 WHERE private.meet_flag_on('meet.' || f.name, v_uid, v_country)),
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
      'status', v_profile.status,
      'discoverable', v_profile.discoverable,
      'paused', v_profile.paused_at IS NOT NULL,
      'verified', v_profile.photo_verified_at IS NOT NULL,
      'held', v_profile.text_moderation = 'held'
              OR (v_profile.hold_reason IS NOT NULL
                  AND v_profile.hold_reason NOT IN ('child_safety_report', 'underage_report')),
      'completeness', private.meet_profile_completeness(v_profile.id)) END,
    'restrictions', coalesce(v_safety -> 'restrictions', '[]'::jsonb),
    'suspension', v_safety -> 'suspension',
    'unread', private.meet_state_unread(v_profile.id));
END $$;

-- ---------------------------------------------------------------------------
-- The send pipeline's first step (§4.2 meet_send_message step 1, §8.2 "Strikes"), for M1-PR6's
-- chat and M2's reach notes. Screens the text with the sender's digit tail and records what a
-- refusal costs: one strike (a safety event, rule keys only); three in `strike_window_hours`
-- restrict sending messages and starting conversations for `restrict_hours` (two rows, since a
-- restriction has one scope); five in seven days open a case for a person, who alone may
-- suspend. A platform word on its own is recorded as a mention and costs nothing.
--
-- **Returns, never raises, once it has recorded** (D24): the caller answers `{status: 'blocked'}`
-- and the strike survives. A caller that raised afterwards would roll the strike back, which is
-- the S.2 raise-after-record class; pgTAP 76 holds this to it.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_screen_outgoing(
  p_sender_profile uuid, p_conversation_id uuid, p_text text, p_surface text)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_conf    jsonb := coalesce(private.remote_config_json('meet.contact_filter'), '{}'::jsonb);
  v_user    uuid;
  v_country char(2);
  v_screen  jsonb;
  v_strikes integer;
  v_week    integer;
  v_until   timestamptz;
BEGIN
  IF p_sender_profile IS NULL OR p_surface IS NULL OR p_surface NOT IN ('message', 'reach_note') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT mp.user_id, mp.country_code INTO v_user, v_country
  FROM public.meet_profiles mp WHERE mp.id = p_sender_profile;
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'sender';
  END IF;

  v_screen := private.meet_screen_text(p_text, v_country, p_surface, p_conversation_id,
                                       CASE WHEN p_conversation_id IS NULL THEN NULL
                                            ELSE p_sender_profile END);
  IF v_screen ->> 'action' = 'block' THEN
    PERFORM private.meet_note_safety_event(v_user,
      CASE WHEN v_screen ->> 'category' = 'contact' THEN 'contact_blocked'
           ELSE 'solicitation_blocked' END,
      p_surface, ARRAY(SELECT jsonb_array_elements_text(v_screen -> 'rule_keys')));

    SELECT count(*) FILTER (WHERE e.created_at > now() - make_interval(hours => greatest(coalesce(
             (v_conf ->> 'strike_window_hours')::integer, 24), 1)))::integer,
           count(*)::integer
    INTO v_strikes, v_week
    FROM public.meet_safety_events e
    WHERE e.user_id = v_user AND e.kind IN ('contact_blocked', 'solicitation_blocked')
      AND e.created_at > now() - interval '7 days';

    IF v_strikes >= greatest(coalesce((v_conf ->> 'restrict_after')::integer, 3), 1)
       AND private.meet_restricted_until(v_user, 'messages') IS NULL THEN
      INSERT INTO public.meet_restrictions (user_id, scope, source, reason_code, ends_at)
      SELECT v_user, s.scope, 'auto_contact', 'filter_strikes',
             now() + make_interval(hours => greatest(coalesce(
               (v_conf ->> 'restrict_hours')::integer, 24), 1))
      FROM unnest(ARRAY['messages', 'new_conversations']) s (scope);
      PERFORM private.meet_note_safety_event(v_user, 'restricted', p_surface,
        ARRAY['filter_strikes']);
    END IF;

    IF v_week >= greatest(coalesce((v_conf ->> 'review_after_7d')::integer, 5), 1)
       AND NOT EXISTS (SELECT 1 FROM public.moderation_cases c
                       WHERE c.subject_kind = 'meet_profile' AND c.subject_id = p_sender_profile::text
                         AND c.status = 'open' AND c.labels @> '[{"review": "strikes"}]') THEN
      PERFORM private.open_moderation_case('meet_profile', p_sender_profile::text, v_user,
        jsonb_build_object('action', 'hold', 'labels', jsonb_build_array(
          jsonb_build_object('review', 'strikes', 'category', v_screen ->> 'category',
                             'strikes_7d', v_week))));
    END IF;
    v_until := private.meet_restricted_until(v_user, 'messages');
  ELSIF v_screen ->> 'category' = 'platform' THEN
    PERFORM private.meet_note_safety_event(v_user, 'platform_mention', p_surface,
      ARRAY['platform_mention']);
  END IF;
  RETURN v_screen || jsonb_build_object('restricted_until', v_until);
END $$;

-- ---------------------------------------------------------------------------
-- Profile text through both screens (§8.2 "Outcome by surface"), now with the labels a held
-- field's case needs. A block still raises before anything is written and records no strike.
-- `meet_screen_field` is restated from 20261126120200 to answer from this, unchanged otherwise;
-- it is volatile now because the full screen is.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_screen_field_verdict(p_text text, p_country char(2), p_surface text)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_screen     jsonb;
  v_moderation jsonb;
  v_labels     jsonb := '[]'::jsonb;
BEGIN
  IF p_text IS NULL THEN
    RETURN jsonb_build_object('state', 'clean', 'labels', v_labels);
  END IF;
  v_screen := private.meet_screen_text(p_text, p_country, p_surface);
  IF v_screen ->> 'action' = 'block' THEN
    IF v_screen ->> 'category' = 'contact' THEN
      RAISE EXCEPTION 'ERR_MEET_CONTACT_NOT_ALLOWED' USING ERRCODE = 'P0001',
        DETAIL = p_surface;
    ELSIF v_screen ->> 'category' IN ('solicitation', 'scam', 'sexual') THEN
      RAISE EXCEPTION 'ERR_MEET_SOLICITATION_NOT_ALLOWED' USING ERRCODE = 'P0001',
        DETAIL = p_surface;
    END IF;
    RAISE EXCEPTION 'ERR_CONTENT_NOT_ALLOWED' USING ERRCODE = 'P0001', DETAIL = p_surface;
  END IF;
  -- Blocked text never reaches the errands screen; what passed goes through it (§8.2).
  v_moderation := private.moderate_text(p_text, p_country);
  IF v_moderation ->> 'action' = 'block' THEN
    RAISE EXCEPTION 'ERR_CONTENT_NOT_ALLOWED' USING ERRCODE = 'P0001',
      DETAIL = coalesce(v_moderation -> 'labels' -> 0 ->> 'rule_key', 'restricted');
  END IF;
  IF v_screen ->> 'action' = 'hold' THEN
    v_labels := v_labels || jsonb_build_object('review', 'text', 'surface', p_surface,
      'category', v_screen ->> 'category', 'rule_keys', v_screen -> 'rule_keys');
  END IF;
  IF v_moderation ->> 'action' = 'hold' THEN
    v_labels := v_labels || (SELECT coalesce(jsonb_agg(l || jsonb_build_object('review', 'text',
                                                                               'surface', p_surface)),
                                             '[]'::jsonb)
                             FROM jsonb_array_elements(v_moderation -> 'labels') l);
  END IF;
  RETURN jsonb_build_object('state', CASE WHEN jsonb_array_length(v_labels) > 0 THEN 'held'
                                          ELSE 'clean' END,
                            'labels', v_labels);
END $$;

CREATE OR REPLACE FUNCTION private.meet_screen_field(p_text text, p_country char(2), p_surface text)
RETURNS text
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  RETURN private.meet_screen_field_verdict(p_text, p_country, p_surface) ->> 'state';
END $$;

-- Closes the open cases about content its owner has since replaced (M1-PR4's review): a moderator
-- would otherwise decide text that is no longer there, and the decision would act on what replaced
-- it (an upheld case clearing a bio that is clean now). Overturned with no reviewer and a
-- `superseded` label; nobody is told, and `meet_case_decided` passes such a case by, so the content
-- is not touched. With `p_text_only`, only a text hold's case goes.
CREATE FUNCTION private.meet_supersede_cases(p_subject_kind text, p_subject_id text,
                                             p_text_only boolean)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_count integer;
BEGIN
  UPDATE public.moderation_cases c
  SET status = 'overturned', reviewer_id = NULL, reviewed_at = now(),
      labels = c.labels || '[{"superseded": true}]'::jsonb
  WHERE c.subject_kind = p_subject_kind AND c.subject_id = p_subject_id AND c.status = 'open'
    AND (NOT p_text_only OR c.labels @> '[{"review": "text"}]');
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END $$;

-- Restated whole from 20261126120200: a held first name or bio now opens a `meet_profile` case
-- (one open text case per profile), which the subject-kind CHECK did not allow before. Only changed
-- fields are screened, a block raises before anything is written, and a held profile whose changed
-- fields are clean is re-screened in full and cleared only if nothing holds any more; clearing it
-- closes its text case as superseded. A held edit while the case is open adds its labels to it, so
-- the queue shows what the text is now and ranks it by the worst of it.
CREATE OR REPLACE FUNCTION private.meet_profiles_screen()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_first  boolean := TG_OP = 'INSERT' OR NEW.first_name IS DISTINCT FROM OLD.first_name;
  v_bio    boolean := TG_OP = 'INSERT' OR NEW.bio IS DISTINCT FROM OLD.bio;
  v_labels jsonb := '[]'::jsonb;
BEGIN
  IF v_first THEN
    v_labels := v_labels || (private.meet_screen_field_verdict(NEW.first_name, NEW.country_code,
                                                               'first_name') -> 'labels');
  END IF;
  IF v_bio THEN
    v_labels := v_labels || (private.meet_screen_field_verdict(NEW.bio, NEW.country_code, 'bio')
                             -> 'labels');
  END IF;
  IF jsonb_array_length(v_labels) > 0 THEN
    NEW.text_moderation := 'held';
    UPDATE public.moderation_cases c SET labels = c.labels || v_labels
    WHERE c.subject_kind = 'meet_profile' AND c.subject_id = NEW.id::text
      AND c.status = 'open' AND c.labels @> '[{"review": "text"}]';
    IF NOT FOUND THEN
      PERFORM private.open_moderation_case('meet_profile', NEW.id::text, NEW.user_id,
        jsonb_build_object('action', 'hold', 'labels', v_labels));
    END IF;
  ELSIF TG_OP = 'UPDATE' AND OLD.text_moderation = 'held' AND (v_first OR v_bio) THEN
    IF NOT v_first AND private.meet_screen_field(NEW.first_name, NEW.country_code, 'first_name') = 'held' THEN
      RETURN NEW;
    END IF;
    IF NOT v_bio AND private.meet_screen_field(NEW.bio, NEW.country_code, 'bio') = 'held' THEN
      RETURN NEW;
    END IF;
    NEW.text_moderation := 'clean';
    PERFORM private.meet_supersede_cases('meet_profile', NEW.id::text, true);
  END IF;
  RETURN NEW;
END $$;

-- Restated whole from 20261126120200: a held answer opens a `meet_prompt` case. An answer that did
-- not change keeps the moderation it has, so re-saving the same words does not undo a decision. A
-- changed answer closes every open case on the old one as superseded (a held answer's, or one a
-- report opened: the reported words are in the report's evidence, and the report stays open), and
-- a held new answer opens its own.
CREATE OR REPLACE FUNCTION private.meet_prompts_screen()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_owner   uuid;
  v_country char(2);
  v_verdict jsonb;
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.answer IS NOT DISTINCT FROM OLD.answer THEN
    NEW.moderation := OLD.moderation;
    RETURN NEW;
  END IF;
  SELECT mp.user_id, mp.country_code INTO v_owner, v_country
  FROM public.meet_profiles mp WHERE mp.id = NEW.profile_id;
  v_verdict := private.meet_screen_field_verdict(NEW.answer, v_country, 'prompt');
  NEW.moderation := v_verdict ->> 'state';
  IF TG_OP = 'UPDATE' THEN
    PERFORM private.meet_supersede_cases('meet_prompt', NEW.id::text, false);
  END IF;
  IF NEW.moderation = 'held'
     AND NOT EXISTS (SELECT 1 FROM public.moderation_cases c
                     WHERE c.subject_kind = 'meet_prompt' AND c.subject_id = NEW.id::text
                       AND c.status = 'open') THEN
    PERFORM private.open_moderation_case('meet_prompt', NEW.id::text, v_owner,
      jsonb_build_object('action', 'hold', 'labels', v_verdict -> 'labels'));
  END IF;
  RETURN NEW;
END $$;

-- A profile created while its owner is under a child-safety review starts on the same hold:
-- deleting a Meet profile and making a new one must not be the way out of an open `underage` or
-- `child_safety` report (OD-49).
CREATE FUNCTION private.meet_profiles_inherit_hold()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_reason text;
BEGIN
  IF NEW.hold_reason IS NULL THEN
    SELECT CASE WHEN r.reason_code = 'child_safety' THEN 'child_safety_report'
                ELSE 'underage_report' END
    INTO v_reason
    FROM public.meet_reports r
    WHERE r.subject_user_id = NEW.user_id AND r.held_subject
      AND r.status IN ('open', 'reviewing', 'escalated')
    ORDER BY (r.reason_code = 'child_safety') DESC
    LIMIT 1;
    IF v_reason IS NOT NULL THEN
      NEW.hold_reason := v_reason;
      NEW.hold_at := now();
    END IF;
  END IF;
  RETURN NEW;
END $$;

CREATE TRIGGER meet_profiles_inherit_hold
  BEFORE INSERT ON public.meet_profiles
  FOR EACH ROW EXECUTE FUNCTION private.meet_profiles_inherit_hold();

-- ---------------------------------------------------------------------------
-- Queue order and SLA (§8.3): 1 child safety or underage (a report, a held text in that category,
-- or a photo rejected as appearing under 18); 2 reports; 3 a first photo, which blocks onboarding;
-- 4 other photos and statuses; 5 text holds. The SLA hours are `meet.moderation.sla_hours`.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_case_priority(p_subject_kind text, p_labels jsonb)
RETURNS smallint
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT (CASE
    WHEN p_labels @> '[{"category": "underage"}]' OR p_labels @> '[{"category": "child_safety"}]'
      OR p_labels @> '[{"reason_code": "underage"}]' OR p_labels @> '[{"reason_code": "child_safety"}]'
      THEN 1
    WHEN p_labels @> '[{"review": "report"}]' THEN 2
    WHEN p_labels @> '[{"review": "photo", "first_photo": true}]' THEN 3
    WHEN p_subject_kind IN ('meet_photo', 'meet_status') THEN 4
    ELSE 5 END)::smallint;
$$;

CREATE FUNCTION private.meet_sla_due(p_priority smallint, p_from timestamptz)
RETURNS timestamptz
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT p_from + make_interval(hours => greatest(coalesce(
    (private.remote_config_json('meet.moderation.sla_hours')
       ->> (CASE p_priority WHEN 1 THEN 'child_safety' WHEN 2 THEN 'report'
                            WHEN 3 THEN 'photo' WHEN 4 THEN 'photo' ELSE 'text' END))::integer,
    CASE p_priority WHEN 1 THEN 2 WHEN 2 THEN 24 WHEN 3 THEN 12 WHEN 4 THEN 12 ELSE 48 END), 1));
$$;

-- ---------------------------------------------------------------------------
-- Evidence and holds.
-- ---------------------------------------------------------------------------

-- Queues a copy of one stored photo into the profile's evidence folder and answers its path:
-- `<profile>/e/<report>/<file>`. The storage worker copies it; `e/` is outside every folder
-- sweep. Deleting the profile also asks for every pending copy before it empties the folder
-- (`meet_erase_profile`), so the order the worker meets the two events in cannot lose one.
CREATE FUNCTION private.meet_copy_evidence(p_profile_id uuid, p_source text, p_report_id uuid)
RETURNS text
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_dest text;
BEGIN
  IF p_profile_id IS NULL OR p_report_id IS NULL
     OR p_source !~ ('^' || p_profile_id::text || '/(p|pt|s)/[0-9a-f-]{36}\.(jpg|png|webp)$') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_dest := p_profile_id::text || '/e/' || p_report_id::text || '/' || split_part(p_source, '/', 3);
  PERFORM private.emit_event('storage', p_profile_id::text, 'storage.copy_object',
    jsonb_build_object('bucket', 'meet-media', 'from', p_source, 'to', v_dest));
  RETURN v_dest;
END $$;

-- The discovery hold (OD-49) comes off a person's profile once no open report holds it. A
-- moderation hold is a moderator's and is not touched.
CREATE FUNCTION private.meet_release_hold(p_user uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.meet_reports r
                 WHERE r.subject_user_id = p_user AND r.held_subject
                   AND r.status IN ('open', 'reviewing', 'escalated')) THEN
    UPDATE public.meet_profiles mp SET hold_reason = NULL, hold_at = NULL
    WHERE mp.user_id = p_user AND mp.hold_reason IN ('child_safety_report', 'underage_report');
  END IF;
END $$;

-- A photo a person rejected as appearing under 18 (§8.3): the profile goes on a discovery hold,
-- and a priority-1 child-safety review opens as a system report carrying the photo as evidence,
-- copied out of the folder a profile deletion empties (M1-PR3's review, finding 7).
CREATE FUNCTION private.meet_underage_photo_review(p_photo_id uuid, p_actor uuid)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_photo   public.meet_photos%ROWTYPE;
  v_owner   uuid;
  v_report  uuid;
  v_copies  text[] := ARRAY[]::text[];
  v_sources text[] := ARRAY[]::text[];
BEGIN
  SELECT * INTO v_photo FROM public.meet_photos ph WHERE ph.id = p_photo_id;
  SELECT mp.user_id INTO v_owner FROM public.meet_profiles mp WHERE mp.id = v_photo.profile_id;
  UPDATE public.meet_profiles mp
  SET hold_reason = coalesce(mp.hold_reason, 'underage_report'),
      hold_at = coalesce(mp.hold_at, now())
  WHERE mp.id = v_photo.profile_id;

  INSERT INTO public.meet_reports (origin, subject_user_id, subject_profile_id, subject_kind,
                                   subject_id, reason_code, priority, held_subject, sla_due_at)
  VALUES ('system', v_owner, v_photo.profile_id, 'meet_photo', p_photo_id::text, 'underage', 1,
          true, private.meet_sla_due(1::smallint, now()))
  RETURNING id INTO v_report;
  IF v_photo.media_path IS NOT NULL THEN
    v_sources := ARRAY[v_photo.media_path];
    v_copies := ARRAY[private.meet_copy_evidence(v_photo.profile_id, v_photo.media_path, v_report)];
  END IF;
  INSERT INTO public.meet_report_evidence (report_id, snapshot, media_sources, media_copies)
  VALUES (v_report,
          jsonb_build_object('kind', 'photo', 'photo_id', p_photo_id, 'position', v_photo.position,
                             'decision', 'underage_appearance', 'decided_by', p_actor),
          v_sources, v_copies);
  RETURN v_report;
END $$;

-- A person's decision on a photo, wherever it is made (`admin_meet_decide_photo`, or a photo case
-- through `admin_meet_decide_case`). Approving needs a photo waiting for review. Rejecting one that
-- waits makes it `rejected`; rejecting one already approved takes it down (`removed`, files
-- erased). Answers the new status, or NULL when the photo is not in a state the decision applies
-- to, which is what makes the two paths safe to meet each other.
CREATE FUNCTION private.meet_apply_photo_decision(
  p_photo_id uuid, p_approve boolean, p_reason text, p_actor uuid)
RETURNS text
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_photo  public.meet_photos%ROWTYPE;
  v_owner  uuid;
  v_status text;
BEGIN
  SELECT * INTO v_photo FROM public.meet_photos ph WHERE ph.id = p_photo_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  IF p_approve THEN
    IF v_photo.status <> 'pending_review' THEN
      RETURN NULL;
    END IF;
    v_status := 'approved';
  ELSIF v_photo.status = 'pending_review' THEN
    v_status := 'rejected';
  ELSIF v_photo.status = 'approved' THEN
    v_status := 'removed';
  ELSE
    RETURN NULL;
  END IF;

  UPDATE public.meet_photos ph
  SET status = v_status,
      reason_code = CASE WHEN p_approve THEN NULL ELSE coalesce(p_reason, 'other') END,
      reviewed_by = p_actor, reviewed_at = now()
  WHERE ph.id = p_photo_id;

  IF NOT p_approve AND p_reason = 'underage_appearance' THEN
    PERFORM private.meet_underage_photo_review(p_photo_id, p_actor);
  ELSIF v_status = 'removed' THEN
    PERFORM private.meet_erase_photo_files(p_photo_id);
  END IF;
  IF NOT p_approve AND p_reason = 'reused' THEN
    SELECT mp.user_id INTO v_owner FROM public.meet_profiles mp WHERE mp.id = v_photo.profile_id;
    -- Opaque ids only: the fraud queue is read by errands staff (D25).
    PERFORM private.raise_fraud_flag('user', v_owner::text, 'meet_photo_reused', 70::smallint,
      jsonb_build_object('source', 'meet', 'photo_id', p_photo_id));
  END IF;
  PERFORM private.meet_refresh_profile(v_photo.profile_id);
  RETURN v_status;
END $$;

-- ---------------------------------------------------------------------------
-- The media worker's report, restated whole from 20261126120200 with the one thing that could not
-- happen there: the photo's pre-moderation case (OD-41), the first photo marked so it outranks
-- the rest in the queue. Everything else is unchanged.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_media_ingested(
  p_kind text, p_id uuid, p_media_path text, p_thumb_path text, p_sha256 text, p_width integer,
  p_height integer, p_mime text)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_photo   public.meet_photos%ROWTYPE;
  v_owner   uuid;
  v_ext     text := CASE p_mime WHEN 'image/jpeg' THEN 'jpg' WHEN 'image/png' THEN 'png'
                                WHEN 'image/webp' THEN 'webp' END;
BEGIN
  IF p_kind IS DISTINCT FROM 'photo' OR p_id IS NULL OR v_ext IS NULL
     OR p_sha256 IS NULL OR p_sha256 !~ '^[0-9a-f]{64}$'
     OR p_width IS NULL OR p_height IS NULL OR p_width NOT BETWEEN 1 AND 4096
     OR p_height NOT BETWEEN 1 AND 4096 OR p_media_path IS NULL OR p_thumb_path IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  SELECT ph.* INTO v_photo FROM public.meet_photos ph WHERE ph.id = p_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('accepted', false);
  END IF;
  IF p_media_path <> v_photo.profile_id::text || '/p/' || p_id::text || '.' || v_ext
     OR p_thumb_path !~ ('^' || v_photo.profile_id::text || '/pt/' || p_id::text || '\.(jpg|png|webp)$') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'path';
  END IF;
  IF v_photo.status IN ('pending_review', 'approved', 'rejected')
     AND v_photo.media_path = p_media_path AND v_photo.thumb_path = p_thumb_path THEN
    RETURN jsonb_build_object('accepted', true);
  END IF;
  IF v_photo.status <> 'processing' THEN
    RETURN jsonb_build_object('accepted', false);
  END IF;

  UPDATE public.meet_photos ph
  SET status = 'pending_review', media_path = p_media_path, thumb_path = p_thumb_path,
      sha256 = decode(p_sha256, 'hex'), width = p_width, height = p_height, mime = p_mime,
      inbox_path = NULL, thumb_inbox_path = NULL, failure_reason = NULL
  WHERE ph.id = p_id;

  SELECT mp.user_id INTO v_owner FROM public.meet_profiles mp WHERE mp.id = v_photo.profile_id;
  IF EXISTS (SELECT 1 FROM public.meet_photos other
             JOIN public.meet_profiles op ON op.id = other.profile_id
             WHERE other.sha256 = decode(p_sha256, 'hex') AND op.user_id <> v_owner) THEN
    -- Opaque ids only: the fraud queue is read by errands staff (D25).
    PERFORM private.raise_fraud_flag('user', v_owner::text, 'meet_photo_reuse', 60::smallint,
      jsonb_build_object('source', 'meet', 'photo_id', p_id));
  END IF;

  -- Meet v5 M1-PR4: the person who decides (OD-41).
  IF NOT EXISTS (SELECT 1 FROM public.moderation_cases c
                 WHERE c.subject_kind = 'meet_photo' AND c.subject_id = p_id::text
                   AND c.status = 'open') THEN
    PERFORM private.open_moderation_case('meet_photo', p_id::text, v_owner,
      jsonb_build_object('action', 'hold', 'labels', jsonb_build_array(jsonb_build_object(
        'review', 'photo',
        'first_photo', NOT EXISTS (SELECT 1 FROM public.meet_photos ph
                                   WHERE ph.profile_id = v_photo.profile_id
                                     AND ph.status = 'approved')))));
  END IF;

  PERFORM private.meet_refresh_profile(v_photo.profile_id);
  RETURN jsonb_build_object('accepted', true);
END $$;

-- ---------------------------------------------------------------------------
-- The `meet-media` read policy, restated whole from 20261126120200 with the evidence folder: an
-- `e/<report>/<file>` copy is readable by a meet moderator in the subject's country or a super
-- admin, and only while a report's evidence names it; never by the owner (staff included) or a
-- viewer. The rest is
-- unchanged (the owner, a viewer `meet_may_view` admits while Meet would let them in, staff in
-- scope; only staff may sign).
-- ---------------------------------------------------------------------------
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
     AND private.meet_may_view(v_viewer.id, v_profile.id);
END $$;

-- ---------------------------------------------------------------------------
-- What deleting a Meet profile removes, restated whole from 20261126120200. The folder sweep now
-- carries `preserve`: every evidence copy a report on this profile is waiting on, which the
-- storage worker makes before it erases anything, and the sweep itself leaves `e/` alone. So a
-- profile deleted the minute after a report, or after a photo was rejected as underage, keeps
-- what the moderator has to see. Suspensions, reports and evidence stay, as before.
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
  END IF;
  DELETE FROM public.meet_profiles mp WHERE mp.user_id = p_user;
  DELETE FROM public.meet_discovery_prefs dp WHERE dp.user_id = p_user;
  IF v_profile IS NOT NULL THEN
    PERFORM private.emit_event('storage', v_profile::text, 'storage.erase_prefix',
      jsonb_build_object('bucket', 'meet-media', 'prefix', v_profile::text || '/',
                         'preserve', v_preserve));
  END IF;
  PERFORM private.emit_event('storage', p_user::text, 'storage.erase_prefix',
    jsonb_build_object('bucket', 'meet-inbox', 'prefix', p_user::text || '/'));
END $$;

-- What a photo's files are, restated whole from 20261126120200 with one addition: an erasure of a
-- stored file a report's evidence was copied from carries those copies as `preserve`, which the
-- storage worker makes before it erases (M1-PR4's review). The outbox promises no order between
-- the report's own copy event and this erasure, and two workers may run at once, so without it an
-- owner removing a reported photo, or a moderator taking it down, could erase the source first and
-- leave the report without its photo. A photo rejected as appearing under 18 keeps its files, as
-- before.
CREATE OR REPLACE FUNCTION private.meet_erase_photo_files(p_photo_id uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_photo    public.meet_photos%ROWTYPE;
  v_owner    uuid;
  v_path     text;
  v_preserve jsonb;
BEGIN
  SELECT ph.* INTO v_photo FROM public.meet_photos ph WHERE ph.id = p_photo_id;
  IF v_photo.reason_code = 'underage_appearance' THEN
    RETURN;
  END IF;
  SELECT mp.user_id INTO v_owner FROM public.meet_profiles mp WHERE mp.id = v_photo.profile_id;
  FOREACH v_path IN ARRAY array_remove(ARRAY[v_photo.media_path, v_photo.thumb_path], NULL) LOOP
    SELECT coalesce(jsonb_agg(jsonb_build_object('from', s.src, 'to', s.dst) ORDER BY s.dst),
                    '[]'::jsonb)
    INTO v_preserve
    FROM public.meet_report_evidence ev,
         unnest(ev.media_sources, ev.media_copies) s (src, dst)
    WHERE ev.media_sources @> ARRAY[v_path] AND s.src = v_path;
    PERFORM private.emit_event('storage', v_photo.profile_id::text, 'storage.erase_object',
      jsonb_build_object('bucket', 'meet-media', 'path', v_path)
      || CASE WHEN jsonb_array_length(v_preserve) > 0
              THEN jsonb_build_object('preserve', v_preserve) ELSE '{}'::jsonb END);
  END LOOP;
  FOREACH v_path IN ARRAY array_remove(ARRAY[v_photo.inbox_path, v_photo.thumb_inbox_path], NULL) LOOP
    PERFORM private.emit_event('storage', v_owner::text, 'storage.erase_object',
      jsonb_build_object('bucket', 'meet-inbox', 'path', v_path));
  END LOOP;
END $$;

-- What a block closes between two people (§4.2 meet_block): matches, conversations, games,
-- statuses and, in M2, pending requests. None of those exists yet; M1-PR5, M1-PR6 and M1-PR7
-- restate this whole to close their own, so `meet_block` and `meet_report` are not restated.
CREATE FUNCTION private.meet_after_block(p_blocker uuid, p_blocked uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF p_blocker IS NULL OR p_blocked IS NULL OR p_blocker = p_blocked THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- A decided Meet case acts on its content (§8.3). AFTER UPDATE OF status, as `meetup_case_decided`
-- does for meet-ups, so every path that decides a case is covered. A definer, because the content
-- tables are reachable by functions alone.
--
--   photo    upheld: a photo waiting for review is rejected, an approved one taken down and its
--            files erased (an underage-appearance rejection keeps them as evidence); overturned:
--            a waiting photo is approved
--   profile  a held text: upheld clears the bio (a held first name cannot be cleared, so the
--            profile stays held, out of discovery, until its owner changes it); overturned marks
--            the text clean. Strike and risk reviews act on nothing: a person suspends, or not
--   prompt   upheld removes the answer; overturned marks it clean
--
-- A case closed as superseded (its owner replaced the content) is passed by. Status, message and
-- game-answer cases arrive with M1-PR6 and M1-PR7, which restate this whole.
-- The reason a photo is rejected for comes from `admin_meet_decide_case` or
-- `admin_meet_decide_photo` through the transaction-local setting `meet.case_reason`.
--
-- The author hears of a decision by key only, and only where the decision tells them nothing
-- they did not know: both outcomes of a review of their own pending photo or held text; only an
-- upheld report (their content came down). An overturned report, or a strike or risk review, is
-- not announced, because announcing it would tell them somebody reported them.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_case_decided()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uphold  boolean := NEW.status = 'upheld';
  v_reason  text := nullif(current_setting('meet.case_reason', true), '');
  v_profile uuid;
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

CREATE TRIGGER moderation_cases_meet_decided
  AFTER UPDATE OF status ON public.moderation_cases
  FOR EACH ROW
  WHEN (NEW.subject_kind LIKE 'meet\_%' AND OLD.status = 'open' AND NEW.status <> 'open')
  EXECUTE FUNCTION private.meet_case_decided();

-- ---------------------------------------------------------------------------
-- What a report is about, resolved on the server (§4.2 meet_report): whose it is, and a snapshot
-- of it with the stored photos to copy. Photos, prompts and profiles exist now; messages,
-- statuses, game answers (M1-PR6, M1-PR7) and reach requests (M2) are added by the PRs that
-- create them, which restate this whole. Only content somebody else could have seen is reportable:
-- an approved photo, a prompt not removed, a profile not removed.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_report_subject(p_kind text, p_id text)
RETURNS TABLE (user_id uuid, profile_id uuid, snapshot jsonb, media text[])
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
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
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Safety verbs (§4.2 Safety, §8.4), replacing the 20261126120100 stubs with the same signatures
-- and grants. Open to a suspended member and to one with outdated guidelines
-- (`meet_require_safety`): nobody is ever unable to report or block.
-- ---------------------------------------------------------------------------

-- A report. The subject is resolved here, its content copied into the evidence, a case opened
-- for content (a photo, a prompt), and an `underage` or `child_safety` report puts the subject on
-- an immediate discovery hold at priority 1 with the child-safety SLA (OD-49): a visibility hold
-- a person releases, not a sanction. "Also block" is on by default. Nothing tells the subject.
-- An unknown, removed or own subject is ERR_MEET_PROFILE_NOT_FOUND or ERR_INVALID_ARGUMENT, with
-- nothing written; `none` is the child-safety concern with no subject.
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
  -- answer), so a moderator decides it once.
  IF p_subject_kind IN ('meet_photo', 'meet_prompt') THEN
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

-- A block by profile id: immediate, symmetric through `is_blocked_pair`, never shown to the other
-- person, and it hides both of them from each other everywhere, errands included (OD-52). A pair
-- already blocked either way stays as it is.
CREATE OR REPLACE FUNCTION public.meet_block(p_idempotency_key text, p_profile_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_target uuid;
  v_claim  jsonb;
BEGIN
  PERFORM private.meet_require_safety(v_uid);
  IF p_profile_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_block',
    jsonb_build_object('profile_id', p_profile_id));
  IF v_claim IS NOT NULL THEN
    RETURN;
  END IF;
  SELECT mp.user_id INTO v_target FROM public.meet_profiles mp WHERE mp.id = p_profile_id;
  IF v_target IS NULL THEN
    RAISE EXCEPTION 'ERR_MEET_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_target = v_uid THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.blocks (blocker_id, blocked_id, source)
  VALUES (v_uid, v_target, 'meet')
  ON CONFLICT (blocker_id, blocked_id) DO NOTHING;
  PERFORM private.meet_after_block(v_uid, v_target);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, NULL);
END $$;

-- Lifts a block made in Meet. An errands block between the same two people is the errands app's
-- to lift. Nothing a block closed comes back: a match is never restored (§4.2).
CREATE OR REPLACE FUNCTION public.meet_unblock(p_idempotency_key text, p_profile_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_target uuid;
  v_claim  jsonb;
BEGIN
  PERFORM private.meet_require_safety(v_uid);
  IF p_profile_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_unblock',
    jsonb_build_object('profile_id', p_profile_id));
  IF v_claim IS NOT NULL THEN
    RETURN;
  END IF;
  SELECT mp.user_id INTO v_target FROM public.meet_profiles mp WHERE mp.id = p_profile_id;
  IF v_target IS NULL THEN
    RAISE EXCEPTION 'ERR_MEET_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  DELETE FROM public.blocks b
  WHERE b.blocker_id = v_uid AND b.blocked_id = v_target AND b.source = 'meet';
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, NULL);
END $$;

-- The Meet blocks the caller made, by Meet profile, newest first. A blocked person with no Meet
-- profile now is not listed; their block still stands, and reappears here if they make one.
CREATE OR REPLACE FUNCTION public.meet_blocked_profiles()
RETURNS TABLE (profile_id uuid, first_name text, blocked_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  PERFORM private.meet_require_safety(v_uid);
  RETURN QUERY
  SELECT mp.id, mp.first_name, b.created_at
  FROM public.blocks b
  JOIN public.meet_profiles mp ON mp.user_id = b.blocked_id
  WHERE b.blocker_id = v_uid AND b.source = 'meet'
  ORDER BY b.created_at DESC, mp.id;
END $$;

-- ---------------------------------------------------------------------------
-- The console (§4.3), replacing the 20261126120100 stubs with the same signatures and grants.
-- Every function: the role (through `has_admin_role`, which requires aal2), a TOTP code in the
-- last five minutes for a change, the subject's country restated (a meet moderator scoped to
-- Nigeria sees Nigeria; a super admin is never scoped), and an audit row written before anything
-- is returned. Support agents see none of it, except the three-field summary. Nobody reads or
-- decides a case or report whose subject they are: staff may have Meet profiles too, and the
-- report oracle is no different for them.
-- ---------------------------------------------------------------------------

-- What a case is about, for the queue. M1-PR6 and M1-PR7 restate this with their kinds.
CREATE FUNCTION private.meet_case_content(p_subject_kind text, p_subject_id text)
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
  END;
$$;

CREATE OR REPLACE FUNCTION public.admin_meet_moderation_queue(
  p_kind text DEFAULT NULL, p_limit integer DEFAULT 50)
RETURNS TABLE (case_id uuid, subject_kind text, subject_id text, priority smallint,
               labels text[], sla_due_at timestamptz, author_profile_id uuid, content jsonb,
               context jsonb)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  IF NOT private.has_admin_role(ARRAY['meet_moderator', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF p_kind IS NOT NULL AND p_kind NOT IN ('meet_profile', 'meet_prompt', 'meet_photo',
                                           'meet_status', 'meet_message', 'meet_game_answer') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  PERFORM private.audit_write('meet.moderation_queue.read', 'public.moderation_cases', NULL, NULL,
    jsonb_build_object('kind', p_kind), NULL);
  RETURN QUERY
  SELECT q.id, q.subject_kind, q.subject_id, q.priority, q.labels,
         private.meet_sla_due(q.priority, q.created_at), q.author_profile_id, q.content, q.context
  FROM (
    SELECT c.id, c.subject_kind, c.subject_id, c.created_at,
           private.meet_case_priority(c.subject_kind, c.labels) AS priority,
           ARRAY(SELECT DISTINCT v.x
                 FROM jsonb_array_elements(c.labels) l,
                      LATERAL (VALUES (l ->> 'review'), (l ->> 'category'), (l ->> 'reason_code'),
                                      (l ->> 'rule_key')) v (x)
                 WHERE v.x IS NOT NULL ORDER BY v.x) AS labels,
           mp.id AS author_profile_id,
           private.meet_case_content(c.subject_kind, c.subject_id) AS content,
           jsonb_build_object(
             'profile_status', mp.status, 'hold_reason', mp.hold_reason,
             'source', c.source,
             'reports', (SELECT count(*) FROM public.meet_reports r
                         WHERE r.case_id = c.id AND r.status IN ('open', 'reviewing', 'escalated')),
             'first_photo', c.labels @> '[{"first_photo": true}]',
             'opened_at', c.created_at) AS context
    FROM public.moderation_cases c
    LEFT JOIN public.meet_profiles mp ON mp.user_id = c.author_id
    WHERE c.status = 'open' AND c.subject_kind LIKE 'meet\_%'
      AND (p_kind IS NULL OR c.subject_kind = p_kind)
      AND c.author_id IS DISTINCT FROM v_uid
      AND private.admin_may_read_countries(
            private.moderation_subject_countries(c.subject_kind, c.subject_id, c.author_id),
            ARRAY['meet_moderator']::public.admin_role[])
  ) q
  ORDER BY q.priority, private.meet_sla_due(q.priority, q.created_at), q.id
  LIMIT least(greatest(coalesce(p_limit, 50), 1), 200);
END $$;

-- Decides a Meet case; `meet_case_decided` acts on the content. A photo upheld for a reason takes
-- that reason (`not_a_person` ... `other`), and `underage_appearance` sets off the child-safety
-- review. Nobody decides a case about themselves, or one a report of theirs opened or joined.
CREATE OR REPLACE FUNCTION public.admin_meet_decide_case(
  p_idempotency_key text, p_case_id uuid, p_uphold boolean, p_reason_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_case   public.moderation_cases%ROWTYPE;
  v_status public.moderation_case_status;
  v_result jsonb;
BEGIN
  IF NOT private.has_admin_role(ARRAY['meet_moderator', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  IF p_case_id IS NULL OR p_uphold IS NULL
     OR (p_reason_code IS NOT NULL AND p_reason_code !~ '^[a-z0-9_]{2,60}$') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'admin_meet_decide_case',
    jsonb_build_object('case_id', p_case_id, 'uphold', p_uphold, 'reason_code', p_reason_code));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT * INTO v_case FROM public.moderation_cases c WHERE c.id = p_case_id FOR UPDATE;
  IF NOT FOUND OR v_case.subject_kind NOT LIKE 'meet\_%'
     OR NOT private.admin_may_read_countries(
              private.moderation_subject_countries(v_case.subject_kind, v_case.subject_id,
                                                   v_case.author_id),
              ARRAY['meet_moderator']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_MODERATION_CASE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_case.status <> 'open' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  IF v_case.author_id = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501', DETAIL = 'your own content';
  END IF;
  IF EXISTS (SELECT 1 FROM public.meet_reports r
             WHERE r.case_id = p_case_id AND r.reporter_user_id = v_uid) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501', DETAIL = 'your own report';
  END IF;
  IF v_case.subject_kind = 'meet_photo' AND p_uphold AND p_reason_code IS NOT NULL
     AND p_reason_code NOT IN ('not_a_person', 'not_you', 'explicit', 'underage_appearance',
                               'contact_details', 'violence', 'low_quality', 'reused', 'other') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'reason_code';
  END IF;

  v_status := CASE WHEN p_uphold THEN 'upheld' ELSE 'overturned' END::public.moderation_case_status;
  PERFORM private.audit_write('meet.case.decide', 'public.moderation_cases', p_case_id::text,
    jsonb_build_object('status', v_case.status),
    jsonb_build_object('status', v_status, 'reason_code', p_reason_code), NULL);
  PERFORM set_config('meet.case_reason', coalesce(p_reason_code, ''), true);
  UPDATE public.moderation_cases c
  SET status = v_status, reviewer_id = v_uid, reviewed_at = now()
  WHERE c.id = p_case_id;
  PERFORM set_config('meet.case_reason', '', true);

  v_result := jsonb_build_object('case_id', p_case_id, 'status', v_status);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- The photo review (OD-41): approve a photo waiting for review, reject it with a reason, or take
-- down one already approved. Closes the photo's open case with the same decision. Not a photo of
-- the caller's own, and not one the caller reported.
CREATE OR REPLACE FUNCTION public.admin_meet_decide_photo(
  p_idempotency_key text, p_photo_id uuid, p_approve boolean, p_reason_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_photo   public.meet_photos%ROWTYPE;
  v_profile public.meet_profiles%ROWTYPE;
  v_status  text;
  v_cases   integer;
  v_result  jsonb;
BEGIN
  IF NOT private.has_admin_role(ARRAY['meet_moderator', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  IF p_photo_id IS NULL OR p_approve IS NULL
     OR (p_approve AND p_reason_code IS NOT NULL)
     OR (NOT p_approve AND (p_reason_code IS NULL OR p_reason_code NOT IN (
           'not_a_person', 'not_you', 'explicit', 'underage_appearance', 'contact_details',
           'violence', 'low_quality', 'reused', 'other'))) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'admin_meet_decide_photo',
    jsonb_build_object('photo_id', p_photo_id, 'approve', p_approve, 'reason_code', p_reason_code));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT * INTO v_photo FROM public.meet_photos ph WHERE ph.id = p_photo_id FOR UPDATE;
  SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.id = v_photo.profile_id;
  IF v_photo.id IS NULL OR v_profile.id IS NULL
     OR NOT private.admin_may_read_country(v_profile.country_code,
                                           ARRAY['meet_moderator']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_MEET_PHOTO_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_profile.user_id = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501', DETAIL = 'your own photo';
  END IF;
  IF EXISTS (SELECT 1 FROM public.meet_reports r
             WHERE r.subject_kind = 'meet_photo' AND r.subject_id = p_photo_id::text
               AND r.reporter_user_id = v_uid) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501', DETAIL = 'your own report';
  END IF;
  IF (p_approve AND v_photo.status <> 'pending_review')
     OR (NOT p_approve AND v_photo.status NOT IN ('pending_review', 'approved')) THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  PERFORM private.audit_write('meet.photo.decide', 'public.meet_photos', p_photo_id::text,
    jsonb_build_object('status', v_photo.status),
    jsonb_build_object('approve', p_approve, 'reason_code', p_reason_code), NULL);
  v_status := private.meet_apply_photo_decision(p_photo_id, p_approve, p_reason_code, v_uid);

  PERFORM set_config('meet.case_reason', coalesce(p_reason_code, ''), true);
  UPDATE public.moderation_cases c
  SET status = CASE WHEN p_approve THEN 'overturned' ELSE 'upheld' END::public.moderation_case_status,
      reviewer_id = v_uid, reviewed_at = now()
  WHERE c.subject_kind = 'meet_photo' AND c.subject_id = p_photo_id::text AND c.status = 'open';
  GET DIAGNOSTICS v_cases = ROW_COUNT;
  PERFORM set_config('meet.case_reason', '', true);
  IF v_cases = 0 THEN
    PERFORM private.notify(v_profile.user_id, 'meet_account', 'notification.meet.review.title',
      CASE WHEN p_approve THEN 'notification.meet.review.overturned'
           ELSE 'notification.meet.review.upheld' END, '{}'::jsonb, '/meet/me');
  END IF;

  v_result := jsonb_build_object('photo_id', p_photo_id, 'status', v_status);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- The report queue, most urgent first. Scoped by the subject's country, or the reporter's for a
-- child-safety concern with no subject.
CREATE OR REPLACE FUNCTION public.admin_meet_report_queue(
  p_status text DEFAULT 'open', p_limit integer DEFAULT 50)
RETURNS SETOF jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  IF NOT private.has_admin_role(ARRAY['meet_moderator', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF p_status IS NULL OR p_status NOT IN ('open', 'reviewing', 'actioned', 'dismissed',
                                          'escalated') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  PERFORM private.audit_write('meet.report_queue.read', 'public.meet_reports', NULL, NULL,
    jsonb_build_object('status', p_status), NULL);
  RETURN QUERY
  SELECT jsonb_build_object(
           'report_id', r.id, 'origin', r.origin, 'subject_kind', r.subject_kind,
           'subject_profile_id', r.subject_profile_id, 'reason_code', r.reason_code,
           'priority', r.priority, 'status', r.status, 'outcome', r.outcome,
           'sla_due_at', r.sla_due_at, 'overdue', r.sla_due_at < now(), 'case_id', r.case_id,
           'held', r.held_subject, 'created_at', r.created_at, 'resolved_at', r.resolved_at)
  FROM public.meet_reports r
  WHERE r.status = p_status
    AND r.subject_user_id IS DISTINCT FROM v_uid
    AND private.admin_may_read_user(coalesce(r.subject_user_id, r.reporter_user_id),
                                    ARRAY['meet_moderator']::public.admin_role[])
  ORDER BY r.priority, r.sla_due_at, r.id
  LIMIT least(greatest(coalesce(p_limit, 50), 1), 200);
END $$;

-- One report with its evidence. The media are `meet-media` paths the console signs for at most
-- 300 seconds (§2.7); the policy lets staff in scope read `e/` copies and nobody else.
CREATE OR REPLACE FUNCTION public.admin_meet_report_detail(p_report_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_report   public.meet_reports%ROWTYPE;
  v_evidence public.meet_report_evidence%ROWTYPE;
  v_profile  public.meet_profiles%ROWTYPE;
BEGIN
  IF NOT private.has_admin_role(ARRAY['meet_moderator', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF p_report_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_report FROM public.meet_reports r WHERE r.id = p_report_id;
  IF NOT FOUND OR v_report.subject_user_id = v_uid OR NOT private.admin_may_read_user(
                        coalesce(v_report.subject_user_id, v_report.reporter_user_id),
                        ARRAY['meet_moderator']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_MEET_REPORT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_evidence FROM public.meet_report_evidence ev WHERE ev.report_id = p_report_id;
  SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = v_report.subject_user_id;
  PERFORM private.audit_write('meet.report.read', 'public.meet_reports', p_report_id::text, NULL,
    NULL, NULL);
  RETURN jsonb_build_object(
    'report_id', v_report.id, 'origin', v_report.origin,
    'reporter_user_id', v_report.reporter_user_id,
    'reporter_profile_id', v_report.reporter_profile_id,
    'subject_user_id', v_report.subject_user_id,
    'subject_profile_id', v_report.subject_profile_id,
    'subject_kind', v_report.subject_kind, 'subject_id', v_report.subject_id,
    'reason_code', v_report.reason_code, 'details', v_report.details,
    'priority', v_report.priority, 'status', v_report.status, 'outcome', v_report.outcome,
    'sla_due_at', v_report.sla_due_at, 'created_at', v_report.created_at,
    'resolved_at', v_report.resolved_at, 'resolution_note', v_report.resolution_note,
    'case_id', v_report.case_id,
    'evidence', jsonb_build_object('snapshot', v_evidence.snapshot,
                                   'media', to_jsonb(coalesce(v_evidence.media_copies,
                                                             ARRAY[]::text[])),
                                   'captured_at', v_evidence.captured_at,
                                   'retain_until', v_evidence.retain_until),
    'subject_now', jsonb_build_object(
      'profile_status', v_profile.status, 'hold_reason', v_profile.hold_reason,
      'suspended_until', private.meet_suspended_until(v_report.subject_user_id)));
END $$;

-- Closes or escalates a report (§4.3, §8.8):
--   dismissed        nothing was wrong; a discovery hold it set comes off
--   content_removed  its content case is upheld (the content comes down)
--   warned           the subject gets a notice
--   restricted       messages and new conversations, for `meet.moderation.restrict_hours`
--   suspended        recorded against a suspension already made (`admin_meet_suspend`)
--   escalated        stays open for a super admin, and only a super admin resolves it
-- Asking for money or gifts, or a scam, is not something to warn about: upheld means a suspension
-- of at least 30 days (§8.8), and a second upheld one for the same person is a super admin's to
-- decide, so a meet moderator escalates it. `[A]` OD-24: the policy is the owner's to change.
CREATE OR REPLACE FUNCTION public.admin_meet_resolve_report(
  p_idempotency_key text, p_report_id uuid, p_outcome text, p_note text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_note   text := nullif(btrim(coalesce(p_note, '')), '');
  v_claim  jsonb;
  v_report public.meet_reports%ROWTYPE;
  v_money  boolean;
  v_until  timestamptz;
  v_status text;
  v_result jsonb;
BEGIN
  IF NOT private.has_admin_role(ARRAY['meet_moderator', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  IF p_report_id IS NULL OR p_outcome IS NULL
     OR p_outcome NOT IN ('dismissed', 'content_removed', 'warned', 'restricted', 'suspended',
                          'escalated')
     OR length(v_note) > 1000 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'admin_meet_resolve_report',
    jsonb_build_object('report_id', p_report_id, 'outcome', p_outcome, 'note', v_note));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT * INTO v_report FROM public.meet_reports r WHERE r.id = p_report_id FOR UPDATE;
  IF NOT FOUND OR NOT private.admin_may_read_user(
                        coalesce(v_report.subject_user_id, v_report.reporter_user_id),
                        ARRAY['meet_moderator']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_MEET_REPORT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_report.status NOT IN ('open', 'reviewing', 'escalated') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  IF v_report.subject_user_id = v_uid OR v_report.reporter_user_id = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501', DETAIL = 'your own report';
  END IF;
  -- An escalated report is a super admin's: the moderator who sent it up cannot bring it back.
  IF v_report.status = 'escalated'
     AND NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501', DETAIL = 'escalated';
  END IF;
  IF (p_outcome = 'content_removed' AND v_report.case_id IS NULL)
     OR (p_outcome IN ('warned', 'restricted', 'suspended') AND v_report.subject_user_id IS NULL) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'outcome';
  END IF;

  v_money := v_report.reason_code IN ('scam_or_money_request', 'asking_for_gifts');
  v_until := private.meet_suspended_until(v_report.subject_user_id);
  IF v_money AND p_outcome IN ('content_removed', 'warned', 'restricted') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'asking for money: suspend for at least 30 days, dismiss or escalate';
  END IF;
  IF p_outcome = 'suspended'
     AND (v_until IS NULL OR (v_money AND v_until < now() + interval '30 days')) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'suspend first (admin_meet_suspend)';
  END IF;
  IF v_money AND p_outcome = 'suspended'
     AND NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[])
     AND EXISTS (SELECT 1 FROM public.meet_reports r
                 WHERE r.subject_user_id = v_report.subject_user_id AND r.id <> v_report.id
                   AND r.reason_code IN ('scam_or_money_request', 'asking_for_gifts')
                   AND r.outcome = 'suspended') THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'a repeat goes to a super admin: escalate it';
  END IF;

  v_status := CASE p_outcome WHEN 'dismissed' THEN 'dismissed' WHEN 'escalated' THEN 'escalated'
                             ELSE 'actioned' END;
  PERFORM private.audit_write('meet.report.resolve', 'public.meet_reports', p_report_id::text,
    jsonb_build_object('status', v_report.status),
    jsonb_build_object('status', v_status, 'outcome', p_outcome), NULL);

  UPDATE public.meet_reports r
  SET status = v_status,
      outcome = p_outcome,
      resolved_by = CASE WHEN v_status = 'escalated' THEN NULL ELSE v_uid END,
      resolved_at = CASE WHEN v_status = 'escalated' THEN NULL ELSE now() END,
      resolution_note = v_note
  WHERE r.id = p_report_id;

  IF p_outcome = 'content_removed' THEN
    PERFORM set_config('meet.case_reason', 'other', true);
    UPDATE public.moderation_cases c SET status = 'upheld', reviewer_id = v_uid, reviewed_at = now()
    WHERE c.id = v_report.case_id AND c.status = 'open';
    PERFORM set_config('meet.case_reason', '', true);
  ELSIF p_outcome = 'dismissed' THEN
    -- A case this report opened, and nothing else is waiting on, is closed with it.
    UPDATE public.moderation_cases c SET status = 'overturned', reviewer_id = v_uid, reviewed_at = now()
    WHERE c.id = v_report.case_id AND c.status = 'open'
      AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(c.labels) l
                      WHERE l ->> 'review' <> 'report')
      AND NOT EXISTS (SELECT 1 FROM public.meet_reports r
                      WHERE r.case_id = c.id AND r.id <> v_report.id
                        AND r.status IN ('open', 'reviewing', 'escalated'));
  ELSIF p_outcome = 'warned' THEN
    PERFORM private.notify(v_report.subject_user_id, 'meet_account',
      'notification.meet.warning.title', 'notification.meet.warning.body', '{}'::jsonb,
      '/meet/me');
  ELSIF p_outcome = 'restricted' THEN
    INSERT INTO public.meet_restrictions (user_id, scope, source, reason_code, ends_at, created_by)
    SELECT v_report.subject_user_id, s.scope, 'moderator', v_report.reason_code,
           now() + make_interval(hours => greatest(coalesce(
             private.remote_config_int('meet.moderation.restrict_hours'), 72), 1)), v_uid
    FROM unnest(ARRAY['messages', 'new_conversations']) s (scope);
  END IF;

  IF v_status <> 'escalated' THEN
    UPDATE public.meet_report_evidence ev
    SET retain_until = now() + make_interval(
          days => private.meet_retention_days('evidence_after_close_days', 90))
    WHERE ev.report_id = p_report_id;
    IF v_report.held_subject THEN
      PERFORM private.meet_release_hold(v_report.subject_user_id);
    END IF;
  END IF;

  v_result := jsonb_build_object('report_id', p_report_id, 'status', v_status,
                                 'outcome', p_outcome);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- A suspension (§4.3). A meet moderator up to 30 days, a super admin up to 365. `p_until` NULL asks
-- for a permanent ban, allowed only for child safety, underage and ban evasion: the suspension
-- starts now at the caller's own maximum, and an `approvals` row (`meet_ban`) waits for a second
-- super admin's `admin_meet_approve_ban`, which makes it permanent. Every phone the account has
-- registered is barred for as long. The person is told by key; never by whom.
CREATE OR REPLACE FUNCTION public.admin_meet_suspend(
  p_idempotency_key text, p_user_id uuid, p_until timestamptz, p_reason_code text,
  p_note text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid        uuid := private.require_user();
  v_note       text := nullif(btrim(coalesce(p_note, '')), '');
  v_max        interval;
  v_ends       timestamptz;
  v_claim      jsonb;
  v_suspension uuid;
  v_approval   uuid;
  v_result     jsonb;
BEGIN
  IF NOT private.has_admin_role(ARRAY['meet_moderator', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  v_max := CASE WHEN private.has_admin_role(ARRAY['super_admin']::public.admin_role[])
                THEN interval '365 days' ELSE interval '30 days' END;
  IF p_user_id IS NULL OR p_reason_code IS NULL
     OR p_reason_code NOT IN ('harassment', 'scam', 'solicitation', 'sexual_content', 'underage',
                              'child_safety', 'fake_profile', 'ban_evasion', 'other')
     OR length(v_note) > 500
     OR (p_until IS NULL AND p_reason_code NOT IN ('child_safety', 'underage', 'ban_evasion'))
     OR (p_until IS NOT NULL AND (NOT isfinite(p_until) OR p_until <= now()
                                  OR p_until > now() + v_max)) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  IF p_user_id = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.user_id = p_user_id)
     OR NOT private.admin_may_read_user(p_user_id, ARRAY['meet_moderator']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'admin_meet_suspend',
    jsonb_build_object('user_id', p_user_id, 'until', p_until, 'reason_code', p_reason_code,
                       'note', v_note));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  v_ends := coalesce(p_until, now() + v_max);
  INSERT INTO public.meet_suspensions (user_id, reason_code, ends_at, decided_by, note)
  VALUES (p_user_id, p_reason_code, v_ends, v_uid, v_note)
  RETURNING id INTO v_suspension;
  IF p_until IS NULL THEN
    INSERT INTO public.approvals (subject_kind, subject_id, action, payload, requested_by, level)
    VALUES ('meet_ban', v_suspension::text, 'meet_ban.approve',
            jsonb_build_object('user_id', p_user_id, 'reason_code', p_reason_code), v_uid, 1)
    RETURNING id INTO v_approval;
    UPDATE public.meet_suspensions s SET approval_id = v_approval WHERE s.id = v_suspension;
  END IF;

  INSERT INTO public.meet_banned_devices (device_fingerprint_hash, suspension_id, expires_at)
  SELECT DISTINCT d.device_fingerprint_hash, v_suspension, v_ends
  FROM public.user_devices d WHERE d.user_id = p_user_id
  ON CONFLICT (device_fingerprint_hash) DO UPDATE
    SET suspension_id = EXCLUDED.suspension_id, expires_at = EXCLUDED.expires_at
    WHERE public.meet_banned_devices.expires_at IS NOT NULL
      AND public.meet_banned_devices.expires_at < EXCLUDED.expires_at;

  PERFORM private.audit_write('meet.suspend', 'public.meet_suspensions', v_suspension::text, NULL,
    jsonb_build_object('user_id', p_user_id, 'reason_code', p_reason_code, 'ends_at', v_ends,
                       'permanent_requested', p_until IS NULL, 'approval_id', v_approval), NULL);
  PERFORM private.notify(p_user_id, 'meet_account', 'notification.meet.suspended.title',
    'notification.meet.suspended.body', '{}'::jsonb, '/meet');

  v_result := jsonb_build_object('suspension_id', v_suspension, 'approval_id', v_approval);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- The second signature on a permanent ban: a super admin who did not ask for it. The suspension
-- becomes permanent and so does its device bar; `meet_suspensions_check_signed` refuses the change
-- unless the approval reads as approved by a second person. Every phone the person has registered
-- is barred under the ban itself, wherever its row stood: a longer suspension made meanwhile may
-- have taken it, and lifting that one must not unbar a phone of somebody banned for good (M1-PR4's
-- review). A phone already barred for good by another ban stays with that one.
CREATE OR REPLACE FUNCTION public.admin_meet_approve_ban(p_idempotency_key text, p_approval_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid        uuid := private.require_user();
  v_claim      jsonb;
  v_approval   public.approvals%ROWTYPE;
  v_suspension public.meet_suspensions%ROWTYPE;
  v_result     jsonb;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  IF p_approval_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'admin_meet_approve_ban',
    jsonb_build_object('approval_id', p_approval_id));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT * INTO v_approval FROM public.approvals a
  WHERE a.id = p_approval_id AND a.subject_kind = 'meet_ban' FOR UPDATE;
  SELECT * INTO v_suspension FROM public.meet_suspensions s
  WHERE s.id = private.try_uuid(v_approval.subject_id) AND s.approval_id = p_approval_id
  FOR UPDATE;
  IF v_approval.id IS NULL OR v_suspension.id IS NULL OR v_suspension.lifted_at IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_MEET_SUSPENSION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_approval.status <> 'pending' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  IF v_approval.requested_by = v_uid OR v_suspension.user_id = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'a second person signs a permanent ban';
  END IF;

  PERFORM private.audit_write('meet.ban.approve', 'public.meet_suspensions',
    v_suspension.id::text, jsonb_build_object('ends_at', v_suspension.ends_at),
    jsonb_build_object('ends_at', NULL, 'approval_id', p_approval_id), NULL);
  UPDATE public.approvals a SET status = 'approved', approved_by = v_uid, decided_at = now()
  WHERE a.id = p_approval_id;
  UPDATE public.meet_suspensions s SET ends_at = NULL WHERE s.id = v_suspension.id;
  UPDATE public.meet_banned_devices b SET expires_at = NULL WHERE b.suspension_id = v_suspension.id;
  INSERT INTO public.meet_banned_devices (device_fingerprint_hash, suspension_id, expires_at)
  SELECT DISTINCT d.device_fingerprint_hash, v_suspension.id, NULL::timestamptz
  FROM public.user_devices d WHERE d.user_id = v_suspension.user_id
  ON CONFLICT (device_fingerprint_hash) DO UPDATE
    SET suspension_id = EXCLUDED.suspension_id, expires_at = NULL
    WHERE public.meet_banned_devices.expires_at IS NOT NULL;

  v_result := jsonb_build_object('suspension_id', v_suspension.id, 'approval_id', p_approval_id,
                                 'permanent', true);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- Lifting a suspension: a super admin any in their sight; a meet moderator only one they made
-- themselves, of 30 days or less, with no permanent ban requested on it. A permanent ban still
-- waiting for a signature is cancelled. Its device bar goes, except where another suspension still
-- running belongs to somebody who registered the same phone: the bar passes to whichever of those
-- ends last (a permanent ban first), so lifting one suspension never unbars a phone another still
-- bars (M1-PR4's review).
CREATE OR REPLACE FUNCTION public.admin_meet_lift_suspension(
  p_idempotency_key text, p_suspension_id uuid, p_note text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid        uuid := private.require_user();
  v_note       text := nullif(btrim(coalesce(p_note, '')), '');
  v_claim      jsonb;
  v_suspension public.meet_suspensions%ROWTYPE;
  v_result     jsonb;
BEGIN
  IF NOT private.has_admin_role(ARRAY['meet_moderator', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  IF p_suspension_id IS NULL OR length(v_note) > 500 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'admin_meet_lift_suspension',
    jsonb_build_object('suspension_id', p_suspension_id, 'note', v_note));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT * INTO v_suspension FROM public.meet_suspensions s WHERE s.id = p_suspension_id FOR UPDATE;
  IF NOT FOUND OR v_suspension.lifted_at IS NOT NULL
     OR NOT private.admin_may_read_user(v_suspension.user_id,
                                        ARRAY['meet_moderator']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_MEET_SUSPENSION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[])
     AND (v_suspension.decided_by <> v_uid OR v_suspension.ends_at IS NULL
          OR v_suspension.approval_id IS NOT NULL
          OR v_suspension.ends_at > v_suspension.starts_at + interval '30 days') THEN
    RAISE EXCEPTION 'ERR_MEET_SUSPENSION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  PERFORM private.audit_write('meet.suspension.lift', 'public.meet_suspensions',
    p_suspension_id::text, jsonb_build_object('ends_at', v_suspension.ends_at),
    jsonb_build_object('lifted', true), NULL);
  UPDATE public.meet_suspensions s
  SET lifted_at = now(), lifted_by = v_uid, lift_note = v_note
  WHERE s.id = p_suspension_id;
  UPDATE public.meet_banned_devices b
  SET suspension_id = n.id, expires_at = n.ends_at
  FROM (SELECT DISTINCT ON (held.device_fingerprint_hash) held.device_fingerprint_hash, s.id,
               s.ends_at
        FROM public.meet_banned_devices held
        JOIN public.user_devices d ON d.device_fingerprint_hash = held.device_fingerprint_hash
        JOIN public.meet_suspensions s ON s.user_id = d.user_id
        WHERE held.suspension_id = p_suspension_id AND s.id <> p_suspension_id
          AND s.lifted_at IS NULL AND s.starts_at <= now()
          AND (s.ends_at IS NULL OR s.ends_at > now())
        ORDER BY held.device_fingerprint_hash, s.ends_at DESC NULLS FIRST, s.id) n
  WHERE b.device_fingerprint_hash = n.device_fingerprint_hash;
  DELETE FROM public.meet_banned_devices b WHERE b.suspension_id = p_suspension_id;
  UPDATE public.approvals a SET status = 'cancelled', decided_at = now()
  WHERE a.id = v_suspension.approval_id AND a.status = 'pending';
  PERFORM private.notify(v_suspension.user_id, 'meet_account', 'notification.meet.lifted.title',
    'notification.meet.lifted.body', '{}'::jsonb, '/meet');

  v_result := jsonb_build_object('suspension_id', p_suspension_id, 'lifted', true);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- A birth-date correction on evidence (§8.1 L2): the appeal of an under-18 refusal, or a
-- mistyped date. Only on an account that has checked in. An adult's date is stored with
-- `support_corrected`, and a refusal lifted this way also lifts the bar on the person's own phones;
-- a date under 18 makes the account a refusal (no date stored) and bars its phones, as check-in
-- does. The date itself is never written anywhere else: not in the audit row and not in the
-- idempotency hash, which takes "adult or not" (M1-PR3's rule).
CREATE OR REPLACE FUNCTION public.admin_meet_correct_birth_date(
  p_idempotency_key text, p_user_id uuid, p_birth_date date, p_evidence_note text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_note   text := nullif(btrim(coalesce(p_evidence_note, '')), '');
  v_today  date;
  v_age    integer;
  v_adult  boolean;
  v_claim  jsonb;
  v_before public.meet_eligibility%ROWTYPE;
  v_result jsonb;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  IF p_user_id IS NULL OR p_birth_date IS NULL OR NOT isfinite(p_birth_date)
     OR v_note IS NULL OR length(v_note) > 500 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  IF p_user_id = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  v_today := private.meet_local_today(p_user_id);
  v_age := private.meet_age_on(p_birth_date, v_today);
  IF p_birth_date > v_today OR v_age > 99 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_adult := v_age >= private.meet_min_age();
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'admin_meet_correct_birth_date',
    jsonb_build_object('user_id', p_user_id, 'adult', v_adult, 'evidence_note', v_note));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT * INTO v_before FROM public.meet_eligibility e WHERE e.user_id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'nothing to correct';
  END IF;

  PERFORM private.audit_write('meet.birth_date.correct', 'public.meet_eligibility',
    p_user_id::text, jsonb_build_object('status', v_before.status, 'method', v_before.method),
    jsonb_build_object('adult', v_adult, 'method', 'support_corrected',
                       'evidence_note', v_note), NULL);
  IF v_adult THEN
    UPDATE public.meet_eligibility e
    SET status = 'eligible', birth_date = p_birth_date, method = 'support_corrected',
        revoked_reason = NULL
    WHERE e.user_id = p_user_id;
    IF v_before.status = 'refused_minor' THEN
      DELETE FROM public.meet_age_refusal_devices r
      USING public.user_devices d
      WHERE d.user_id = p_user_id AND r.device_fingerprint_hash = d.device_fingerprint_hash;
    END IF;
  ELSE
    UPDATE public.meet_eligibility e
    SET status = 'refused_minor', birth_date = NULL, method = 'support_corrected'
    WHERE e.user_id = p_user_id;
    INSERT INTO public.meet_age_refusal_devices (device_fingerprint_hash, expires_at)
    SELECT DISTINCT d.device_fingerprint_hash,
           now() + make_interval(days => private.meet_retention_days('age_refusal_device_days', 365))
    FROM public.user_devices d WHERE d.user_id = p_user_id
    ON CONFLICT (device_fingerprint_hash) DO UPDATE
      SET refused_at = EXCLUDED.refused_at,
          expires_at = greatest(public.meet_age_refusal_devices.expires_at, EXCLUDED.expires_at);
    PERFORM private.meet_note_safety_event(p_user_id, 'age_refused', 'correction', '{}'::text[]);
  END IF;

  v_result := jsonb_build_object('user_id', p_user_id,
                                 'status', CASE WHEN v_adult THEN 'eligible' ELSE 'refused_minor' END,
                                 'age', CASE WHEN v_adult THEN v_age END,
                                 'method', 'support_corrected');
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- A person's Meet standing (§4.3). A meet moderator in scope or a super admin: eligibility (age
-- and method, never the birth date), the profile's state, photos by status, reports received by
-- reason, safety events in the last 30 days by kind, restrictions and suspensions. Never "show
-- me", never the profile's text, never a message (§8.7). A support agent in scope gets three
-- fields, enough to answer "why can't I use Meet?": whether there is a profile, its status, and
-- when a suspension ends (`infinity` for a permanent ban). Nobody gets the full view of
-- themselves: it counts the reports they received.
CREATE OR REPLACE FUNCTION public.admin_meet_user_summary(p_user_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_full    boolean;
  v_support boolean;
  v_elig    public.meet_eligibility%ROWTYPE;
  v_profile public.meet_profiles%ROWTYPE;
BEGIN
  IF NOT private.has_admin_role(
       ARRAY['meet_moderator', 'super_admin', 'support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_full := p_user_id <> v_uid
            AND private.has_admin_role(ARRAY['meet_moderator', 'super_admin']::public.admin_role[])
            AND private.admin_may_read_user(p_user_id, ARRAY['meet_moderator']::public.admin_role[]);
  v_support := NOT v_full
               AND private.has_admin_role(ARRAY['support_agent']::public.admin_role[])
               AND private.admin_may_read_user(p_user_id,
                                               ARRAY['support_agent']::public.admin_role[]);
  IF NOT (v_full OR v_support)
     OR NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.user_id = p_user_id) THEN
    RAISE EXCEPTION 'ERR_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  PERFORM private.audit_write('meet.user_summary.read', 'auth.users', p_user_id::text, NULL,
    jsonb_build_object('full', v_full), NULL);

  SELECT * INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = p_user_id;
  IF NOT v_full THEN
    RETURN jsonb_build_object('has_profile', v_profile.id IS NOT NULL,
                              'status', v_profile.status,
                              'suspended_until', private.meet_suspended_until(p_user_id));
  END IF;
  SELECT * INTO v_elig FROM public.meet_eligibility e WHERE e.user_id = p_user_id;
  RETURN jsonb_build_object(
    'user_id', p_user_id,
    'eligibility', CASE WHEN v_elig.user_id IS NULL THEN NULL ELSE jsonb_build_object(
      'status', v_elig.status, 'method', v_elig.method,
      'age', CASE WHEN v_elig.birth_date IS NOT NULL
                  THEN private.meet_age_on(v_elig.birth_date, private.meet_local_today(p_user_id)) END,
      'guidelines_version', v_elig.guidelines_version) END,
    'profile', CASE WHEN v_profile.id IS NULL THEN NULL ELSE jsonb_build_object(
      'id', v_profile.id, 'status', v_profile.status, 'discoverable', v_profile.discoverable,
      'paused', v_profile.paused_at IS NOT NULL, 'hold_reason', v_profile.hold_reason,
      'text_moderation', v_profile.text_moderation,
      'verified', v_profile.photo_verified_at IS NOT NULL,
      'created_at', v_profile.created_at) END,
    'photos', (SELECT coalesce(jsonb_object_agg(x.status, x.n), '{}'::jsonb)
               FROM (SELECT ph.status, count(*) AS n FROM public.meet_photos ph
                     WHERE ph.profile_id = v_profile.id GROUP BY ph.status) x),
    'reports_received', (SELECT coalesce(jsonb_object_agg(x.reason_code, x.n), '{}'::jsonb)
                         FROM (SELECT r.reason_code, count(*) AS n FROM public.meet_reports r
                               WHERE r.subject_user_id = p_user_id GROUP BY r.reason_code) x),
    'safety_events_30d', (SELECT coalesce(jsonb_object_agg(x.kind, x.n), '{}'::jsonb)
                          FROM (SELECT e.kind, count(*) AS n FROM public.meet_safety_events e
                                WHERE e.user_id = p_user_id
                                  AND e.created_at > now() - interval '30 days'
                                GROUP BY e.kind) x),
    'restrictions', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                        'scope', r.scope, 'source', r.source, 'reason_code', r.reason_code,
                        'starts_at', r.starts_at, 'ends_at', r.ends_at, 'lifted_at', r.lifted_at)
                        ORDER BY r.starts_at DESC), '[]'::jsonb)
                     FROM public.meet_restrictions r WHERE r.user_id = p_user_id),
    'suspensions', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                       'id', s.id, 'reason_code', s.reason_code, 'starts_at', s.starts_at,
                       'ends_at', s.ends_at, 'approval_id', s.approval_id,
                       'lifted_at', s.lifted_at, 'decided_by', s.decided_by)
                       ORDER BY s.starts_at DESC), '[]'::jsonb)
                    FROM public.meet_suspensions s WHERE s.user_id = p_user_id));
END $$;

-- ---------------------------------------------------------------------------
-- Meet risk rules (§8.8, §2.9): arithmetic over rows that exist, thresholds in `meet.risk`, each
-- one a `meet_profile` case for a meet moderator (review `risk`), never a sanction and never an
-- errands fraud flag, which support reads (D25). One open case per person per rule.
--   solicitation_strikes  asking for money or a scam blocked this many times in seven days
--   money_reports         reported for asking for money or a scam by this many people in 30 days
--   report_abuse          this many of a person's child-safety reports dismissed in 30 days: the
--                         discovery hold (OD-49) is automatic, so it is the one report somebody
--                         could use as a weapon
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.meet_risk_case(p_user uuid, p_rule text, p_detail jsonb)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_profile uuid;
BEGIN
  SELECT mp.id INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = p_user;
  IF v_profile IS NULL OR EXISTS (
       SELECT 1 FROM public.moderation_cases c
       WHERE c.subject_kind = 'meet_profile' AND c.subject_id = v_profile::text
         AND c.status = 'open' AND c.labels @> jsonb_build_array(
               jsonb_build_object('review', 'risk', 'rule_key', p_rule))) THEN
    RETURN 0;
  END IF;
  PERFORM private.open_moderation_case('meet_profile', v_profile::text, p_user,
    jsonb_build_object('action', 'hold', 'labels', jsonb_build_array(
      jsonb_build_object('review', 'risk', 'rule_key', p_rule) || coalesce(p_detail, '{}'::jsonb))));
  RETURN 1;
END $$;

CREATE FUNCTION private.meet_risk_rules()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_conf  jsonb := coalesce(private.remote_config_json('meet.risk'), '{}'::jsonb);
  v_count integer := 0;
  v_row   record;
BEGIN
  FOR v_row IN
    SELECT e.user_id, count(*)::integer AS n FROM public.meet_safety_events e
    WHERE e.kind = 'solicitation_blocked' AND e.created_at > now() - interval '7 days'
    GROUP BY e.user_id
    HAVING count(*) >= greatest(coalesce((v_conf ->> 'solicitation_strikes_7d')::integer, 3), 1)
  LOOP
    v_count := v_count + private.meet_risk_case(v_row.user_id, 'solicitation_strikes',
      jsonb_build_object('category', 'solicitation', 'blocked_7d', v_row.n));
  END LOOP;

  FOR v_row IN
    SELECT r.subject_user_id AS user_id, count(DISTINCT r.reporter_user_id)::integer AS n
    FROM public.meet_reports r
    WHERE r.reason_code IN ('scam_or_money_request', 'asking_for_gifts')
      AND r.origin = 'member' AND r.status <> 'dismissed' AND r.subject_user_id IS NOT NULL
      AND r.created_at > now() - interval '30 days'
    GROUP BY r.subject_user_id
    HAVING count(DISTINCT r.reporter_user_id)
           >= greatest(coalesce((v_conf ->> 'money_reports_30d')::integer, 2), 1)
  LOOP
    v_count := v_count + private.meet_risk_case(v_row.user_id, 'money_reports',
      jsonb_build_object('category', 'solicitation', 'reporters_30d', v_row.n));
  END LOOP;

  FOR v_row IN
    SELECT r.reporter_user_id AS user_id, count(*)::integer AS n
    FROM public.meet_reports r
    WHERE r.reason_code IN ('underage', 'child_safety') AND r.status = 'dismissed'
      AND r.reporter_user_id IS NOT NULL AND r.resolved_at > now() - interval '30 days'
    GROUP BY r.reporter_user_id
    HAVING count(*) >= greatest(coalesce((v_conf ->> 'dismissed_child_reports_30d')::integer, 3), 1)
  LOOP
    v_count := v_count + private.meet_risk_case(v_row.user_id, 'report_abuse',
      jsonb_build_object('dismissed_30d', v_row.n));
  END LOOP;
  RETURN v_count;
END $$;

-- Restated whole from 20260921120300, its only definition, with the Meet rules added to the
-- hourly sweep the `risk-rules` cron already runs.
CREATE OR REPLACE FUNCTION private.run_risk_rules()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  RETURN private.risk_device_reuse()
       + private.risk_collusive_pairs()
       + private.risk_velocity()
       + private.risk_cancellations()
       + private.meet_risk_rules();
END $$;

-- ---------------------------------------------------------------------------
-- The moderation SLA (§8.3, §2.5 `meet-health`): `fail` when a priority-1 (child-safety) item is
-- past its SLA, `warn` when anything else is, counted over open Meet cases and open reports.
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.record_meet_moderation_sla()
RETURNS text
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_cases_late  integer;
  v_cases_p1    integer;
  v_reports_late integer;
  v_reports_p1  integer;
  v_status      text;
BEGIN
  SELECT count(*) FILTER (WHERE x.due < now()),
         count(*) FILTER (WHERE x.due < now() AND x.priority = 1)
  INTO v_cases_late, v_cases_p1
  FROM (SELECT p.priority, private.meet_sla_due(p.priority, c.created_at) AS due
        FROM public.moderation_cases c,
             LATERAL (SELECT private.meet_case_priority(c.subject_kind, c.labels) AS priority) p
        WHERE c.status = 'open' AND c.subject_kind LIKE 'meet\_%') x;
  SELECT count(*) FILTER (WHERE r.sla_due_at < now()),
         count(*) FILTER (WHERE r.sla_due_at < now() AND r.priority = 1)
  INTO v_reports_late, v_reports_p1
  FROM public.meet_reports r WHERE r.status IN ('open', 'reviewing', 'escalated');
  v_status := CASE WHEN v_cases_p1 + v_reports_p1 > 0 THEN 'fail'
                   WHEN v_cases_late + v_reports_late > 0 THEN 'warn'
                   ELSE 'ok' END;
  PERFORM private.record_health_check('meet_moderation_sla', v_status,
    jsonb_build_object('cases_late', v_cases_late, 'cases_child_safety_late', v_cases_p1,
                       'reports_late', v_reports_late,
                       'reports_child_safety_late', v_reports_p1));
  RETURN v_status;
END $$;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('meet-health', '*/15 * * * *',
      $cron$SELECT private.record_meet_moderation_sla()$cron$);
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Grants. The client and admin functions keep the grants 20261126120100 gave them (CREATE OR
-- REPLACE leaves them), and no function here is new to a client role: every helper is revoked
-- from them. `meet_media_visible_to` keeps its grant to `authenticated` from 20261126120200.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION
  private.meet_normalise_text(text),
  private.meet_digit_runs(text, text, boolean),
  private.meet_digit_tail(uuid, uuid),
  private.meet_set_digit_tail(uuid, uuid, text, boolean),
  private.meet_ensure_safety_partitions(integer),
  private.meet_drop_expired_safety_partitions(),
  private.meet_suspensions_check_signed(),
  private.meet_suspended_until(uuid),
  private.meet_restricted_until(uuid, text),
  private.meet_require_safety(uuid),
  private.meet_screen_outgoing(uuid, uuid, text, text),
  private.meet_screen_field_verdict(text, char, text),
  private.meet_supersede_cases(text, text, boolean),
  private.meet_profiles_inherit_hold(),
  private.meet_case_priority(text, jsonb),
  private.meet_sla_due(smallint, timestamptz),
  private.meet_copy_evidence(uuid, text, uuid),
  private.meet_release_hold(uuid),
  private.meet_underage_photo_review(uuid, uuid),
  private.meet_apply_photo_decision(uuid, boolean, text, uuid),
  private.meet_after_block(uuid, uuid),
  private.meet_case_decided(),
  private.meet_report_subject(text, text),
  private.meet_case_content(text, text),
  private.meet_risk_case(uuid, text, jsonb),
  private.meet_risk_rules(),
  private.record_meet_moderation_sla()
FROM PUBLIC, anon, authenticated;
