-- Meet v5 M1, part 6 (`docs/plan/meet-v5-design.md` §2.6, §3.2.5, §4.2 Chat, §8.2, §8.3, D4,
-- D24; §9 M1-PR6; `contracts/v1/state-machines/meet_match.json` transition 3;
-- `contracts/v1/fixtures/meet/blocked-message.json`): private 1:1 chat.
--
--   Tables      `meet_conversations` (one per pair, opened by a match and reopened by a later
--               one), `meet_conversation_members`, `meet_messages` (monthly partitions, made with
--               every privilege revoked, cron `meet-messages-partitions`; `partition_health` reads
--               every partitioned table in `public`, so it covers them) and
--               `meet_message_reactions`. Meet's own identity: the errands `conversations` and
--               `messages` are not touched. Functions only: no client role, and not the service
--               role, holds a privilege on any of them.
--   No media    (D4) a message is text or a lone emoji. There is no attachment column and no
--               storage path; images, voice notes and links are M4 at the earliest, behind their
--               own flag and pre-moderation.
--   Sending     `meet_send_message` checks everything that can refuse without a record first
--               (membership, a closed or expired conversation, the restriction, the per-minute
--               rate, the new-conversation allowance), then `private.meet_screen_outgoing`
--               (M1-PR4): a block is **not stored** and answered as `{status: 'blocked'}`, and the
--               strike it wrote survives because nothing raises after it (D24). Fail closed
--               (OD-40): the screen has no exception handler and neither has this, so an error
--               aborts the send and nothing is delivered unchecked. Then `moderate_text`; then the
--               insert, the first message engaging the match (transition 3), the `meet.message`
--               broadcast and a `meet_message` notification coalesced per conversation for ten
--               minutes, subject to the recipient's switch and quiet hours like every Meet kind.
--   Tail        the digit tail stays in `private.meet_digit_tails` behind M1-PR4's two helpers,
--               rather than on `meet_conversation_members` as §3.2.5 draws it: it is the filter's
--               state, it is already swept, and moving it would restate the filter for nothing.
--               A conversation that closes or reopens drops its tails.
--   Reading     `meet_conversations` (open ones, with the other person's small card, the last
--               message and an unread count), `meet_messages` (newest first, the peer's read
--               marker only while the peer has read receipts on), `meet_mark_read` (only ever
--               forward, `meet.read` broadcast only while the reader shares receipts) and
--               `meet_react_to_message` (six free emoji; a NULL removes). Every read re-checks
--               `meet_reachable`, so a block, hold, suspension or lost access hides the other
--               person on the next call; every write and the topic check it both ways, so a
--               held sender cannot write either. `meet_get_state().unread.chats` counts conversations with
--               unread messages.
--   Realtime    `private.may_join_topic` restated whole from 20260918120600 with a `meet:{id}`
--               branch: the conversation's members, while it is open and they pass the Meet chat
--               access check. Every existing branch is unchanged. Broadcasts carry ids only:
--               `meet.message`, `meet.read`, `meet.reaction`, `meet.closed`; clients send
--               `meet.typing` (contracts/v1/realtime-events/client-events.json).
--   Moderation  `meet_message` joins `private.meet_report_subject` (a member reports the other
--               member's message; the snapshot carries it and up to ten messages before it),
--               `private.meet_case_content`, `private.meet_case_decided` (upheld removes it: the
--               body is kept for the evidence purge and never served again) and `meet_report`,
--               which opens or joins a case for a reported message as it does for photos and
--               prompts, so `admin_meet_resolve_report(..., 'content_removed')` has one to uphold.
--               A held message is delivered and opens a case only for the `sexual` and
--               `underage` categories (§8.2), labelled `review: hold`, which tells its author
--               nothing either way.
--   Closing     the three seams M1-PR5 left (`meet_open_conversation`, `meet_match_conversation`,
--               `meet_close_conversation`) get bodies, and `private.meet_after_block` also closes
--               a pair's open conversation that no live match holds. A closed conversation keeps
--               its messages for `meet.retention.closed_conversation_days`, after which
--               `meet_daily_maintenance` deletes them; a later match between the same pair reopens
--               the row with nothing in it. A chat hold's case keeps its own copy of the text.
--   Erasure     deleting a Meet profile closes its conversations as `erased` instead of taking
--               them with it (no foreign key to `meet_profiles`): the other member can still read
--               and report what they were sent until the purge, which then deletes the row.
--
-- Restated whole from their latest definitions, each said again where it is restated:
-- `private.may_join_topic` (20260918120600), `private.meet_open_conversation`,
-- `private.meet_match_conversation`, `private.meet_close_conversation`,
-- `private.meet_after_block`, `private.meet_state_unread`, `private.meet_daily_maintenance` and
-- `private.meet_erase_profile` (20261126120400), `private.meet_report_subject`,
-- `private.meet_case_content`, `private.meet_case_decided` and `public.meet_report` (20261126120300). The five chat stubs of
-- 20261126120100 get their bodies with the same signatures and grants.
--
-- **1.4.0 calls nothing here.** The one shared object is `may_join_topic`, whose answer for every
-- topic that existed before is unchanged (pgTAP 17 and 78).

-- ---------------------------------------------------------------------------
-- Tables (§3.2.5).
-- ---------------------------------------------------------------------------
-- The two profile ids, and a member's, are deliberately not foreign keys. Deleting a Meet profile
-- must not delete what the other member was sent: it closes the conversation as `erased`
-- (`meet_erase_profile`), the remaining member can still read and report it until the purge,
-- and the daily job deletes the row, members and all, once its messages are gone. A cascade
-- would let somebody send threats and then delete their profile before they could be reported.
CREATE TABLE public.meet_conversations (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  profile_low     uuid NOT NULL,
  profile_high    uuid NOT NULL,
  match_id        uuid REFERENCES public.meet_matches (id) ON DELETE SET NULL,
  origin          text NOT NULL DEFAULT 'match' CHECK (origin IN ('match', 'reach')),
  status          text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed')),
  closed_reason   text CHECK (closed_reason IN ('unmatched', 'blocked', 'expired', 'declined',
                                                'moderation', 'erased')),
  opened_at       timestamptz NOT NULL DEFAULT now(),
  closed_at       timestamptz,
  -- When a closed conversation's messages go (closed + closed_conversation_days); NULL once gone.
  purge_after     timestamptz,
  last_message_id bigint,
  last_message_at timestamptz,
  CONSTRAINT meet_conversations_ordered CHECK (profile_low < profile_high),
  CONSTRAINT meet_conversations_pair UNIQUE (profile_low, profile_high),
  CONSTRAINT meet_conversations_closed
    CHECK ((status = 'open') = (closed_at IS NULL) AND (status = 'open') = (closed_reason IS NULL))
);
CREATE INDEX meet_conversations_match ON public.meet_conversations (match_id);
CREATE INDEX meet_conversations_high ON public.meet_conversations (profile_high);
CREATE INDEX meet_conversations_purge ON public.meet_conversations (purge_after)
  WHERE status = 'closed' AND purge_after IS NOT NULL;

CREATE TABLE public.meet_conversation_members (
  conversation_id      uuid NOT NULL REFERENCES public.meet_conversations (id) ON DELETE CASCADE,
  profile_id           uuid NOT NULL,
  user_id              uuid NOT NULL REFERENCES auth.users (id) ON DELETE CASCADE,
  -- 0 is "nothing read": message ids start at 1.
  last_read_message_id bigint NOT NULL DEFAULT 0 CHECK (last_read_message_id >= 0),
  muted                boolean NOT NULL DEFAULT false,
  messages_sent        integer NOT NULL DEFAULT 0 CHECK (messages_sent >= 0),
  PRIMARY KEY (conversation_id, profile_id)
);
CREATE INDEX meet_conversation_members_user ON public.meet_conversation_members (user_id);
CREATE INDEX meet_conversation_members_profile ON public.meet_conversation_members (profile_id);

-- The partition key is in the primary key, as every UNIQUE on a partitioned table must carry it.
-- A message id is unique in practice (one identity), but only (id, created_at) is enforced.
CREATE TABLE public.meet_messages (
  id                bigint GENERATED ALWAYS AS IDENTITY,
  conversation_id   uuid NOT NULL REFERENCES public.meet_conversations (id) ON DELETE CASCADE,
  -- NULL for a system message only.
  sender_profile_id uuid,
  kind              text NOT NULL CHECK (kind IN ('text', 'emoji', 'game', 'system', 'flirt', 'call')),
  body              text CHECK (length(body) <= 1000),
  -- Ids only: {round_id} (M1-PR7), {flirt_key} (M2), {call_id} (M3). Never a media path (D4).
  payload           jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(payload) = 'object'),
  hold              boolean NOT NULL DEFAULT false,
  removed_at        timestamptz,
  created_at        timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (id, created_at),
  CONSTRAINT meet_messages_sender CHECK ((kind = 'system') = (sender_profile_id IS NULL))
) PARTITION BY RANGE (created_at);
CREATE INDEX meet_messages_conversation ON public.meet_messages (conversation_id, id DESC);
-- A report and a case name a message by its id alone.
CREATE INDEX meet_messages_id ON public.meet_messages (id);

-- Free reactions (§4.2, D8: never a gift in a chat). One per person per message. The six emoji are
-- written as escapes so the file loads under any client encoding; U+2764 U+FE0F is the red heart.
CREATE TABLE public.meet_message_reactions (
  conversation_id    uuid NOT NULL REFERENCES public.meet_conversations (id) ON DELETE CASCADE,
  message_id         bigint NOT NULL,
  message_created_at timestamptz NOT NULL,
  profile_id         uuid NOT NULL REFERENCES public.meet_profiles (id) ON DELETE CASCADE,
  emoji              text NOT NULL
                     CHECK (emoji IN (U&'\2764\FE0F', U&'\+01F602', U&'\+01F525', U&'\+01F62E',
                                      U&'\+01F622', U&'\+01F44D')),
  created_at         timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (message_id, profile_id),
  CONSTRAINT meet_message_reactions_message FOREIGN KEY (message_id, message_created_at)
    REFERENCES public.meet_messages (id, created_at) ON DELETE CASCADE
);
CREATE INDEX meet_message_reactions_message
  ON public.meet_message_reactions (message_id, message_created_at);
CREATE INDEX meet_message_reactions_conversation ON public.meet_message_reactions (conversation_id);
CREATE INDEX meet_message_reactions_profile ON public.meet_message_reactions (profile_id);

ALTER TABLE public.meet_conversations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_conversations FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_conversation_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_conversation_members FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_messages FORCE ROW LEVEL SECURITY;
ALTER TABLE public.meet_message_reactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meet_message_reactions FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.meet_conversations, public.meet_conversation_members, public.meet_messages,
  public.meet_message_reactions
  FROM PUBLIC, anon, authenticated, service_role;

-- A partition is a table of its own and takes the schema's default privileges, not the parent's
-- (M1-PR4's lesson for `meet_safety_events`), so every one is revoked as it is made and the daily
-- job makes them only through here.
CREATE FUNCTION private.meet_ensure_message_partitions(p_months_ahead integer DEFAULT 3)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_created integer;
  v_part    text;
BEGIN
  v_created := private.ensure_monthly_partitions('public.meet_messages'::regclass, p_months_ahead);
  FOR v_part IN
    SELECT c.relname FROM pg_catalog.pg_inherits i JOIN pg_catalog.pg_class c ON c.oid = i.inhrelid
    WHERE i.inhparent = 'public.meet_messages'::regclass
  LOOP
    EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC, anon, authenticated, service_role', v_part);
  END LOOP;
  RETURN v_created;
END $$;

SELECT private.meet_ensure_message_partitions(3);

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('meet-messages-partitions', '33 3 * * *',
      $cron$SELECT private.meet_ensure_message_partitions(3)$cron$);
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Opening and closing (the seams of 20261126120400).
-- ---------------------------------------------------------------------------

-- Closes one open conversation: its members can read it until the purge and write nothing; both
-- are told on the channel with an empty `meet.closed` (the reason is nobody's business, least of
-- all the other member's). The digit tails go: a closed conversation carries no number forward.
CREATE FUNCTION private.meet_close_conversation_row(p_conversation_id uuid, p_reason text)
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
    PERFORM private.broadcast('meet:' || p_conversation_id::text, 'meet.closed', '{}'::jsonb);
  END IF;
END $$;

-- Whether a member may still read a conversation with `p_peer`: the other member is reachable
-- (`meet_reachable`: no block either way, no hold on them, no suspension, both still have access),
-- or the conversation was closed because the other member deleted their Meet profile, which leaves
-- what they sent readable, and reportable, to the one who received it until the purge. The caller
-- must still have a profile of their own: a deleted-and-recreated profile is a different member.
CREATE FUNCTION private.meet_chat_peer_visible(p_me uuid, p_peer uuid, p_closed_reason text)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT private.meet_reachable(p_me, p_peer, false)
      OR (p_closed_reason = 'erased'
          AND EXISTS (SELECT 1 FROM public.meet_profiles v
                      WHERE v.id = p_me AND v.status <> 'removed')
          AND NOT EXISTS (SELECT 1 FROM public.meet_profiles t WHERE t.id = p_peer));
$$;

-- Restated whole from 20261126120400, which answered NULL. A live match opens the pair's
-- conversation (one per pair): new, or the old row reopened for a new match. A reopened row
-- starts empty, because what two people said under a match that ended belongs to that match;
-- anything reported from it was copied into the report's evidence when it was reported. Called
-- under the pair's advisory lock from `meet_swipe`, so two openings of one pair do not race.
CREATE OR REPLACE FUNCTION private.meet_open_conversation(p_match_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_match  public.meet_matches%ROWTYPE;
  v_conv   public.meet_conversations%ROWTYPE;
  v_reopen boolean := false;
BEGIN
  SELECT * INTO v_match FROM public.meet_matches m
  WHERE m.id = p_match_id AND m.status IN ('pending', 'active');
  IF v_match.id IS NULL THEN
    RETURN NULL;
  END IF;
  SELECT * INTO v_conv FROM public.meet_conversations c
  WHERE c.profile_low = v_match.profile_low AND c.profile_high = v_match.profile_high
  FOR UPDATE;

  IF v_conv.id IS NULL THEN
    INSERT INTO public.meet_conversations (profile_low, profile_high, match_id, origin)
    VALUES (v_match.profile_low, v_match.profile_high, v_match.id,
            CASE WHEN v_match.origin = 'reach_accepted' THEN 'reach' ELSE 'match' END)
    RETURNING * INTO v_conv;
  ELSE
    v_reopen := v_conv.status = 'closed';
    IF v_reopen THEN
      DELETE FROM public.meet_messages m WHERE m.conversation_id = v_conv.id;
      DELETE FROM private.meet_digit_tails t WHERE t.conversation_id = v_conv.id;
    END IF;
    UPDATE public.meet_conversations c
    SET match_id = v_match.id,
        origin = CASE WHEN v_match.origin = 'reach_accepted' THEN 'reach' ELSE 'match' END,
        status = 'open', closed_reason = NULL, closed_at = NULL, purge_after = NULL,
        opened_at = CASE WHEN v_reopen THEN now() ELSE c.opened_at END,
        last_message_id = CASE WHEN v_reopen THEN NULL ELSE c.last_message_id END,
        last_message_at = CASE WHEN v_reopen THEN NULL ELSE c.last_message_at END
    WHERE c.id = v_conv.id;
  END IF;

  INSERT INTO public.meet_conversation_members AS cm (conversation_id, profile_id, user_id)
  SELECT v_conv.id, mp.id, mp.user_id
  FROM public.meet_profiles mp
  WHERE mp.id IN (v_match.profile_low, v_match.profile_high)
  ON CONFLICT (conversation_id, profile_id) DO UPDATE
  SET user_id = EXCLUDED.user_id,
      last_read_message_id = CASE WHEN v_reopen THEN 0 ELSE cm.last_read_message_id END,
      messages_sent = CASE WHEN v_reopen THEN 0 ELSE cm.messages_sent END,
      muted = CASE WHEN v_reopen THEN false ELSE cm.muted END;
  RETURN v_conv.id;
END $$;

-- Restated whole from 20261126120400, which answered NULL: the conversation a match opened.
CREATE OR REPLACE FUNCTION private.meet_match_conversation(p_match_id uuid)
RETURNS uuid
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT c.id FROM public.meet_conversations c WHERE c.match_id = p_match_id;
$$;

-- Restated whole from 20261126120400, which did nothing: closes the conversation a match opened,
-- with the match's ending as its reason (unmatched, blocked, expired, moderation).
CREATE OR REPLACE FUNCTION private.meet_close_conversation(p_match_id uuid, p_reason text)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF p_match_id IS NULL OR p_reason IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  PERFORM private.meet_close_conversation_row(c.id, p_reason)
  FROM public.meet_conversations c
  WHERE c.match_id = p_match_id AND c.status = 'open';
END $$;

-- Restated whole from 20261126120400. A block closes the pair's live match (transition 6) and its
-- conversation, and now also any open conversation of the pair that no live match holds (an M2
-- reach conversation, or one whose match has already ended); M1-PR7 restates this again for games
-- and statuses. The blocked person is never told, and an unblock restores nothing.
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
END $$;

-- ---------------------------------------------------------------------------
-- `meet_get_state.unread`, restated whole from 20261126120400 with `chats`: open conversations
-- holding a message from the other member that the caller has not read, counted through
-- `meet_reachable` as the list is, so a badge never counts a conversation the list hides.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_state_unread(p_profile_id uuid)
RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'chats', (SELECT count(*)::integer
              FROM public.meet_conversation_members mine
              JOIN public.meet_conversations c ON c.id = mine.conversation_id
              WHERE mine.profile_id = me.id AND c.status = 'open'
                AND EXISTS (SELECT 1 FROM public.meet_messages m
                            WHERE m.conversation_id = c.id
                              AND m.id > mine.last_read_message_id
                              AND m.sender_profile_id IS DISTINCT FROM me.id
                              AND m.removed_at IS NULL)
                AND private.meet_reachable(me.id, CASE WHEN c.profile_low = me.id
                                                       THEN c.profile_high ELSE c.profile_low END,
                                           false)),
    'likes', (SELECT count(*)::integer
              FROM public.meet_swipes s
              JOIN public.meet_profiles f ON f.id = s.from_profile_id
              WHERE s.to_profile_id = me.id AND s.action = 'like' AND s.seen_by_target_at IS NULL
                AND f.status = 'active'
                AND private.meet_reachable(me.id, f.id, false)
                AND NOT EXISTS (SELECT 1 FROM public.meet_swipes r
                                WHERE r.from_profile_id = me.id
                                  AND r.to_profile_id = s.from_profile_id)),
    'matches', (SELECT count(*)::integer
                FROM public.meet_matches m
                JOIN public.meet_profiles o
                  ON o.id = CASE WHEN m.profile_low = me.id THEN m.profile_high ELSE m.profile_low END
                WHERE (m.profile_low = me.id OR m.profile_high = me.id)
                  AND m.status = 'pending' AND m.expires_at > now()
                  AND private.meet_reachable(me.id, o.id, false)),
    'requests', 0)
  FROM public.meet_profiles me
  WHERE me.id = p_profile_id;
$$;

-- ---------------------------------------------------------------------------
-- The chat RPCs (§4.2 Chat), replacing the 20261126120100 stubs with the same signatures and
-- grants. All need `meet.chat`. Strangers are profile ids; a conversation the caller is not in is
-- `ERR_MEET_CONVERSATION_NOT_FOUND`, whatever the reason.
-- ---------------------------------------------------------------------------

-- The Chats tab: the caller's open conversations whose other member they can still reach, most
-- recent first, with the other member's small card, the last message (a preview of at most 80
-- characters, none for a removed message), the unread count and, while the match waits for a
-- first message, when it ends. A conversation whose waiting match has run out is left out even
-- before the sweep closes it. Paged by `p_before`, the last row's activity time.
CREATE OR REPLACE FUNCTION public.meet_conversations(
  p_before timestamptz DEFAULT NULL, p_limit integer DEFAULT 30)
RETURNS TABLE (conversation_id uuid, profile jsonb, status text, origin text,
               last_message jsonb, unread integer, match_expires_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
  v_me  uuid;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.chat', false);
  IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 OR p_before = 'infinity'::timestamptz
     OR p_before = '-infinity'::timestamptz THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  IF v_me IS NULL THEN
    RETURN;
  END IF;
  RETURN QUERY
  SELECT c.id,
         private.meet_card(v_me, x.peer, 'lite'),
         c.status,
         c.origin,
         (SELECT jsonb_build_object(
                   'id', lm.id,
                   'from_me', lm.sender_profile_id IS NOT DISTINCT FROM v_me,
                   'kind', lm.kind,
                   'preview', CASE WHEN lm.removed_at IS NULL AND lm.kind IN ('text', 'emoji')
                                   THEN left(lm.body, 80) END,
                   'at', lm.created_at)
          FROM public.meet_messages lm
          WHERE lm.conversation_id = c.id AND lm.id = c.last_message_id),
         (SELECT count(*)::integer FROM public.meet_messages um
          WHERE um.conversation_id = c.id AND um.id > mine.last_read_message_id
            AND um.sender_profile_id IS DISTINCT FROM v_me AND um.removed_at IS NULL),
         CASE WHEN mt.status = 'pending' THEN mt.expires_at END
  FROM public.meet_conversation_members mine
  JOIN public.meet_conversations c ON c.id = mine.conversation_id
  CROSS JOIN LATERAL (SELECT CASE WHEN c.profile_low = v_me THEN c.profile_high
                                  ELSE c.profile_low END AS peer) x
  LEFT JOIN public.meet_matches mt ON mt.id = c.match_id
  WHERE mine.profile_id = v_me
    AND c.status = 'open'
    AND (mt.id IS NULL OR mt.status = 'active' OR (mt.status = 'pending' AND mt.expires_at > now()))
    AND (p_before IS NULL OR coalesce(c.last_message_at, c.opened_at) < p_before)
    AND private.meet_reachable(v_me, x.peer, false)
  ORDER BY coalesce(c.last_message_at, c.opened_at) DESC, c.id
  LIMIT p_limit;
END $$;

-- One conversation's messages, newest first, `p_limit` at a time before `p_before_id`. A closed
-- conversation stays readable to its members until its purge while they can still reach each
-- other; an unmatch or a block makes it not found. A removed message keeps its place with no body,
-- payload or reactions. `peer_last_read_id` repeats on every row and is NULL unless the other
-- member has read receipts on (D6: the switch is free and theirs).
CREATE OR REPLACE FUNCTION public.meet_messages(
  p_conversation_id uuid, p_before_id bigint DEFAULT NULL, p_limit integer DEFAULT 50)
RETURNS TABLE (id bigint, from_me boolean, kind text, body text, payload jsonb,
               reactions jsonb, created_at timestamptz, removed boolean,
               peer_last_read_id bigint)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid       uuid := private.require_user();
  v_me        uuid;
  v_peer      uuid;
  v_peer_read bigint;
  v_reason    text;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.chat', false);
  IF p_conversation_id IS NULL OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100
     OR p_before_id < 1 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- The other member's profile may be gone (`erased`), so their read marker is a LEFT JOIN away.
  SELECT mine.profile_id, peer.profile_id,
         CASE WHEN pp.read_receipts THEN nullif(peer.last_read_message_id, 0) END,
         c.closed_reason
  INTO v_me, v_peer, v_peer_read, v_reason
  FROM public.meet_conversation_members mine
  JOIN public.meet_conversations c ON c.id = mine.conversation_id
  JOIN public.meet_conversation_members peer
    ON peer.conversation_id = mine.conversation_id AND peer.profile_id <> mine.profile_id
  LEFT JOIN public.meet_profiles pp ON pp.id = peer.profile_id
  WHERE mine.conversation_id = p_conversation_id AND mine.user_id = v_uid;
  IF v_me IS NULL OR NOT private.meet_chat_peer_visible(v_me, v_peer, v_reason) THEN
    RAISE EXCEPTION 'ERR_MEET_CONVERSATION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  RETURN QUERY
  SELECT m.id,
         m.sender_profile_id IS NOT DISTINCT FROM v_me,
         m.kind,
         CASE WHEN m.removed_at IS NULL THEN m.body END,
         CASE WHEN m.removed_at IS NULL THEN m.payload ELSE '{}'::jsonb END,
         CASE WHEN m.removed_at IS NULL THEN
           (SELECT coalesce(jsonb_agg(jsonb_build_object('emoji', r.emoji,
                                                         'from_me', r.profile_id = v_me)
                                      ORDER BY r.created_at, r.profile_id), '[]'::jsonb)
            FROM public.meet_message_reactions r
            WHERE r.message_id = m.id AND r.message_created_at = m.created_at)
           ELSE '[]'::jsonb END,
         m.created_at,
         m.removed_at IS NOT NULL,
         v_peer_read
  FROM public.meet_messages m
  WHERE m.conversation_id = p_conversation_id
    AND (p_before_id IS NULL OR m.id < p_before_id)
  ORDER BY m.id DESC
  LIMIT p_limit;
END $$;

-- Sends one message (§4.2, §8.2; `fixtures/meet/blocked-message.json`). Returns
-- `{status: 'sent'|'blocked', message_id, reason, restricted_until}`.
--
-- Order matters (D24): everything that can refuse without leaving a record raises first, so a
-- raise never rolls back a strike. Then the screen, which records a strike on a block and may
-- restrict (the third strike's answer carries `restricted_until`); a block is answered, never
-- raised, and nothing of the message is kept. `reason` is the screen's category: `contact`,
-- `solicitation` and the rest on a block, `platform` on a delivered message that only named a
-- platform (the app shows a tip), NULL otherwise. A held message is delivered with a NULL reason:
-- the sender is never told it was held. `moderate_text` (the errands rules) can still refuse
-- with `not_allowed`, which records nothing.
CREATE OR REPLACE FUNCTION public.meet_send_message(
  p_idempotency_key text, p_conversation_id uuid, p_body text, p_kind text DEFAULT 'text')
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid       uuid := private.require_user();
  v_body      text := btrim(p_body);
  v_claim     jsonb;
  v_me        public.meet_profiles%ROWTYPE;
  v_mine      public.meet_conversation_members%ROWTYPE;
  v_peer      public.meet_conversation_members%ROWTYPE;
  v_conv      public.meet_conversations%ROWTYPE;
  v_match     public.meet_matches%ROWTYPE;
  v_day       date;
  v_counter   public.meet_daily_counters%ROWTYPE;
  v_minute    timestamptz := date_trunc('minute', now());
  v_first     boolean;
  v_screen    jsonb;
  v_moderated jsonb;
  v_hold      boolean;
  v_message   bigint;
  v_at        timestamptz;
  v_result    jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.chat', false);
  IF p_conversation_id IS NULL OR p_kind IS NULL OR p_kind NOT IN ('text', 'emoji')
     OR v_body IS NULL OR length(v_body) NOT BETWEEN 1 AND 1000
     OR (p_kind = 'emoji' AND (length(v_body) > 16 OR v_body ~ '[[:alnum:]]')) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- Only a hash of the arguments is kept with the key (`idempotency_claim`), never the text.
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_send_message',
    jsonb_build_object('conversation_id', p_conversation_id, 'body', v_body, 'kind', p_kind));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;

  SELECT * INTO v_mine FROM public.meet_conversation_members cm
  WHERE cm.conversation_id = p_conversation_id AND cm.user_id = v_uid;
  IF v_mine.conversation_id IS NULL THEN
    RAISE EXCEPTION 'ERR_MEET_CONVERSATION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_me FROM public.meet_profiles mp WHERE mp.id = v_mine.profile_id;

  -- Locks in the order every other path takes them: the match, then the conversation (the expiry
  -- sweep, an unmatch and a block update the match first and close the conversation after).
  SELECT * INTO v_conv FROM public.meet_conversations c WHERE c.id = p_conversation_id;
  IF v_conv.match_id IS NOT NULL THEN
    SELECT * INTO v_match FROM public.meet_matches m WHERE m.id = v_conv.match_id FOR UPDATE;
  END IF;
  SELECT * INTO v_conv FROM public.meet_conversations c WHERE c.id = p_conversation_id FOR UPDATE;
  SELECT * INTO v_peer FROM public.meet_conversation_members cm
  WHERE cm.conversation_id = p_conversation_id AND cm.profile_id <> v_mine.profile_id;
  -- Closed, a match that has run out but not yet been swept, or a pair that can no longer reach
  -- each other **in either direction**: `meet_reachable` tests the hold on its target only, so a
  -- sender on a discovery hold (a suspected minor, OD-49) is checked as the peer's target too, or
  -- they could go on writing to somebody whose list already hides them. The same answer for every
  -- one of these, with no reason (§4.2).
  IF v_conv.status <> 'open'
     OR (v_match.id IS NOT NULL
         AND NOT (v_match.status = 'active'
                  OR (v_match.status = 'pending' AND v_match.expires_at > now())))
     OR v_peer.profile_id IS NULL
     OR NOT private.meet_reachable(v_mine.profile_id, v_peer.profile_id, false)
     OR NOT private.meet_reachable(v_peer.profile_id, v_mine.profile_id, false) THEN
    RAISE EXCEPTION 'ERR_MEET_CONVERSATION_CLOSED' USING ERRCODE = 'P0001';
  END IF;

  v_first := v_mine.messages_sent = 0;
  IF private.meet_restricted_until(v_uid, 'messages') IS NOT NULL
     OR (v_first AND private.meet_restricted_until(v_uid, 'new_conversations') IS NOT NULL) THEN
    RAISE EXCEPTION 'ERR_MEET_RESTRICTED' USING ERRCODE = 'P0001';
  END IF;
  v_day := private.meet_local_today(v_uid);
  v_counter := private.meet_lock_counters(v_uid, v_day);
  IF v_counter.msg_minute_bucket IS NOT DISTINCT FROM v_minute
     AND v_counter.msg_minute_count >= greatest(coalesce(
           private.remote_config_int('meet.limits.messages_per_minute'), 20), 1) THEN
    RAISE EXCEPTION 'ERR_MEET_RATE_LIMITED' USING ERRCODE = 'P0001';
  END IF;
  IF v_first AND v_counter.new_conversations >= greatest(coalesce(
       private.remote_config_int('meet.limits.new_conversations_per_day'), 20), 0) THEN
    RAISE EXCEPTION 'ERR_MEET_DAILY_LIMIT' USING ERRCODE = 'P0001';
  END IF;
  -- A refused message counts towards the rate too, so the filter cannot be probed at speed.
  UPDATE public.meet_daily_counters c
  SET msg_minute_count = CASE WHEN c.msg_minute_bucket IS NOT DISTINCT FROM v_minute
                              THEN c.msg_minute_count + 1 ELSE 1 END,
      msg_minute_bucket = v_minute
  WHERE c.user_id = v_uid AND c.day = v_day;

  -- From here nothing raises on purpose: the screen may have recorded a strike.
  v_screen := private.meet_screen_outgoing(v_mine.profile_id, p_conversation_id, v_body, 'message');
  IF v_screen ->> 'action' = 'block' THEN
    v_result := jsonb_build_object('status', 'blocked', 'message_id', NULL,
                                   'reason', v_screen ->> 'category',
                                   'restricted_until', v_screen -> 'restricted_until');
    PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
    RETURN v_result;
  END IF;
  v_moderated := private.moderate_text(v_body, v_me.country_code);
  IF v_moderated ->> 'action' = 'block' THEN
    -- Not delivered, so its digits were never seen and do not join the next message.
    PERFORM private.meet_set_digit_tail(p_conversation_id, v_mine.profile_id, NULL);
    v_result := jsonb_build_object('status', 'blocked', 'message_id', NULL,
                                   'reason', 'not_allowed', 'restricted_until', NULL);
    PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
    RETURN v_result;
  END IF;
  v_hold := v_screen ->> 'action' = 'hold' OR v_moderated ->> 'action' = 'hold';

  INSERT INTO public.meet_messages (conversation_id, sender_profile_id, kind, body, hold)
  VALUES (p_conversation_id, v_mine.profile_id, p_kind, v_body, v_hold)
  RETURNING meet_messages.id, meet_messages.created_at INTO v_message, v_at;
  UPDATE public.meet_conversations c
  SET last_message_id = v_message, last_message_at = v_at
  WHERE c.id = p_conversation_id;
  -- Sending is reading: the sender has seen everything up to their own message.
  UPDATE public.meet_conversation_members cm
  SET messages_sent = cm.messages_sent + 1,
      last_read_message_id = greatest(cm.last_read_message_id, v_message)
  WHERE cm.conversation_id = p_conversation_id AND cm.profile_id = v_mine.profile_id;
  IF v_first THEN
    UPDATE public.meet_daily_counters c SET new_conversations = c.new_conversations + 1
    WHERE c.user_id = v_uid AND c.day = v_day;
  END IF;
  -- Transition 3: the first delivered message engages the match and stops its timer.
  IF v_match.id IS NOT NULL AND v_match.status = 'pending' THEN
    UPDATE public.meet_matches m SET status = 'active', engaged_at = now()
    WHERE m.id = v_match.id AND m.status = 'pending';
  END IF;
  -- §8.2: in chat a hold opens a case only for the sexual and underage categories.
  IF v_screen ->> 'action' = 'hold' AND v_screen ->> 'category' IN ('sexual', 'underage') THEN
    PERFORM private.open_moderation_case('meet_message', v_message::text, v_uid,
      jsonb_build_object('action', 'hold', 'labels', jsonb_build_array(
        jsonb_build_object('review', 'hold', 'surface', 'message',
                           'category', v_screen ->> 'category',
                           'rule_keys', v_screen -> 'rule_keys',
                           -- The case keeps its own copy: a rematch empties the conversation and
                           -- the retention purge empties a closed one, and neither waits for a
                           -- moderator. A report keeps its copy in `meet_report_evidence`.
                           'snapshot', jsonb_build_object('text', v_body, 'kind', p_kind,
                                                          'conversation_id', p_conversation_id,
                                                          'sent_at', v_at)))));
  END IF;

  PERFORM private.broadcast('meet:' || p_conversation_id::text, 'meet.message',
    jsonb_build_object('conversation_id', p_conversation_id, 'message_id', v_message));
  IF NOT v_peer.muted THEN
    PERFORM private.meet_notify(v_peer.user_id, 'meet_message', 'notification.meet.message.title',
      'notification.meet.message.body', jsonb_build_object('conversation_id', p_conversation_id),
      '/meet/chats/' || p_conversation_id::text, 'message:' || p_conversation_id::text,
      interval '10 minutes');
  END IF;

  v_result := jsonb_build_object('status', 'sent', 'message_id', v_message,
                                 'reason', CASE WHEN v_screen ->> 'action' = 'allow'
                                                THEN v_screen ->> 'category' END,
                                 'restricted_until', NULL);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- Marks the conversation read up to a message: only ever forward (`greatest`), and never past the
-- conversation's last message, so a made-up id cannot mark the future read. Monotonic, so it
-- takes no key. The other member hears of it (`meet.read`) only while the reader has read
-- receipts on; the marker moves either way, because the reader's own badge depends on it.
CREATE OR REPLACE FUNCTION public.meet_mark_read(p_conversation_id uuid, p_last_message_id bigint)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_mine   public.meet_conversation_members%ROWTYPE;
  v_peer   uuid;
  v_last   bigint;
  v_status text;
  v_reason text;
  v_to     bigint;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.chat', false);
  IF p_conversation_id IS NULL OR p_last_message_id IS NULL OR p_last_message_id < 1 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_mine FROM public.meet_conversation_members cm
  WHERE cm.conversation_id = p_conversation_id AND cm.user_id = v_uid;
  SELECT c.last_message_id, c.status, c.closed_reason INTO v_last, v_status, v_reason
  FROM public.meet_conversations c WHERE c.id = p_conversation_id;
  SELECT cm.profile_id INTO v_peer FROM public.meet_conversation_members cm
  WHERE cm.conversation_id = p_conversation_id AND cm.profile_id <> v_mine.profile_id;
  -- Readable is markable: the same test as `meet_messages`, so a closed conversation the caller
  -- can still read takes a marker and one they cannot is not found.
  IF v_mine.conversation_id IS NULL OR v_peer IS NULL
     OR NOT private.meet_chat_peer_visible(v_mine.profile_id, v_peer, v_reason) THEN
    RAISE EXCEPTION 'ERR_MEET_CONVERSATION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  v_to := least(p_last_message_id, coalesce(v_last, 0));
  IF v_to <= v_mine.last_read_message_id THEN
    RETURN;
  END IF;
  UPDATE public.meet_conversation_members cm
  SET last_read_message_id = v_to
  WHERE cm.conversation_id = p_conversation_id AND cm.profile_id = v_mine.profile_id
    AND cm.last_read_message_id < v_to;
  IF FOUND AND v_status = 'open' AND EXISTS (SELECT 1 FROM public.meet_profiles mp
                                             WHERE mp.id = v_mine.profile_id AND mp.read_receipts) THEN
    PERFORM private.broadcast('meet:' || p_conversation_id::text, 'meet.read',
      jsonb_build_object('profile_id', v_mine.profile_id, 'message_id', v_to));
  END IF;
END $$;

-- A free reaction to a message in an open conversation (§4.2; D8: chat gets emoji, never gifts).
-- One per person per message: a new emoji replaces the old, NULL removes it. Not on a removed or
-- a system message.
CREATE OR REPLACE FUNCTION public.meet_react_to_message(
  p_idempotency_key text, p_conversation_id uuid, p_message_id bigint, p_emoji text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid   uuid := private.require_user();
  -- A heart sent without its variation selector is the same heart.
  v_emoji text := CASE WHEN p_emoji = U&'\2764' THEN U&'\2764\FE0F' ELSE p_emoji END;
  v_claim jsonb;
  v_mine  public.meet_conversation_members%ROWTYPE;
  v_peer  uuid;
  v_conv  text;
  v_at    timestamptz;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.chat', false);
  IF p_conversation_id IS NULL OR p_message_id IS NULL OR p_message_id < 1
     OR (v_emoji IS NOT NULL
         AND v_emoji NOT IN (U&'\2764\FE0F', U&'\+01F602', U&'\+01F525', U&'\+01F62E',
                             U&'\+01F622', U&'\+01F44D')) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_react_to_message',
    jsonb_build_object('conversation_id', p_conversation_id, 'message_id', p_message_id,
                       'emoji', v_emoji));
  IF v_claim IS NOT NULL THEN
    RETURN;
  END IF;
  SELECT * INTO v_mine FROM public.meet_conversation_members cm
  WHERE cm.conversation_id = p_conversation_id AND cm.user_id = v_uid;
  IF v_mine.conversation_id IS NULL THEN
    RAISE EXCEPTION 'ERR_MEET_CONVERSATION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT cm.profile_id INTO v_peer FROM public.meet_conversation_members cm
  WHERE cm.conversation_id = p_conversation_id AND cm.profile_id <> v_mine.profile_id;
  SELECT c.status INTO v_conv FROM public.meet_conversations c WHERE c.id = p_conversation_id;
  -- Both directions, as `meet_send_message` checks them.
  IF v_conv <> 'open' OR v_peer IS NULL
     OR NOT private.meet_reachable(v_mine.profile_id, v_peer, false)
     OR NOT private.meet_reachable(v_peer, v_mine.profile_id, false) THEN
    RAISE EXCEPTION 'ERR_MEET_CONVERSATION_CLOSED' USING ERRCODE = 'P0001';
  END IF;
  SELECT m.created_at INTO v_at FROM public.meet_messages m
  WHERE m.conversation_id = p_conversation_id AND m.id = p_message_id
    AND m.removed_at IS NULL AND m.kind <> 'system';
  IF v_at IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023', DETAIL = 'message';
  END IF;

  IF v_emoji IS NULL THEN
    DELETE FROM public.meet_message_reactions r
    WHERE r.message_id = p_message_id AND r.profile_id = v_mine.profile_id;
  ELSE
    INSERT INTO public.meet_message_reactions AS r (conversation_id, message_id, message_created_at,
                                                    profile_id, emoji)
    VALUES (p_conversation_id, p_message_id, v_at, v_mine.profile_id, v_emoji)
    ON CONFLICT (message_id, profile_id) DO UPDATE
    SET emoji = EXCLUDED.emoji, created_at = now();
  END IF;
  PERFORM private.broadcast('meet:' || p_conversation_id::text, 'meet.reaction',
    jsonb_build_object('message_id', p_message_id));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, NULL);
END $$;

-- ---------------------------------------------------------------------------
-- Realtime (§2.6). Restated whole from 20260918120600, its only definition, with one branch
-- added: `meet:{conversation_id}` is joined by the conversation's two members while it is open
-- and they pass the Meet chat access check (the flag, eligibility, a barred phone, guidelines,
-- suspension), so the kill switch reaches the channel too. Nothing else changes: `user`,
-- `request:*:customer`, `request:*:provider:*`, `job:*` and `ops:sos` answer exactly as before
-- (pgTAP 17 and 78). Broadcasts carry ids only and every read re-checks membership through the
-- RPCs, so privacy holds even where realtime authorisation is unverified (S-02).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.may_join_topic(p_topic text)
RETURNS boolean
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := auth.uid();
  v_parts   text[];
  v_request uuid;
BEGIN
  IF v_uid IS NULL OR p_topic IS NULL THEN
    RETURN false;
  END IF;
  v_parts := string_to_array(p_topic, ':');
  v_request := private.try_uuid(v_parts[2]);

  -- user:{user_id}
  IF v_parts[1] = 'user' THEN
    RETURN v_parts[2] = v_uid::text;
  END IF;

  -- request:{request_id}:customer  and  request:{request_id}:provider:{provider_id}
  IF v_parts[1] = 'request' AND v_request IS NOT NULL THEN
    IF v_parts[3] = 'customer' THEN
      RETURN EXISTS (SELECT 1 FROM public.requests r
                     WHERE r.id = v_request AND r.customer_id = v_uid);
    END IF;
    IF v_parts[3] = 'provider' THEN
      -- The provider named in the topic, and only on a request they have a thread on.
      RETURN v_parts[4] = v_uid::text
             AND EXISTS (SELECT 1 FROM public.offer_threads t
                         WHERE t.request_id = v_request AND t.provider_id = v_uid);
    END IF;
    RETURN false;
  END IF;

  -- job:{request_id} — participants, once there is a job
  IF v_parts[1] = 'job' AND v_request IS NOT NULL THEN
    RETURN private.is_job_participant(v_request);
  END IF;

  -- meet:{conversation_id} — its two members, while it is open, Meet chat is open to them and
  -- the two can reach each other both ways (as `meet_send_message` asks). Exactly two parts, so
  -- no suffix rides on a member's right to the conversation.
  IF v_parts[1] = 'meet' THEN
    RETURN v_request IS NOT NULL AND cardinality(v_parts) = 2
           AND EXISTS (SELECT 1 FROM public.meet_conversation_members cm
                       JOIN public.meet_conversations c ON c.id = cm.conversation_id
                       JOIN public.meet_conversation_members peer
                         ON peer.conversation_id = cm.conversation_id
                        AND peer.profile_id <> cm.profile_id
                       WHERE cm.conversation_id = v_request AND cm.user_id = v_uid
                         AND c.status = 'open'
                         AND private.meet_reachable(cm.profile_id, peer.profile_id, false)
                         AND private.meet_reachable(peer.profile_id, cm.profile_id, false))
           AND private.meet_access_refusal(v_uid, 'meet.chat', false) IS NULL;
  END IF;

  -- ops:sos
  IF p_topic = 'ops:sos' THEN
    RETURN private.has_admin_role(ARRAY['super_admin']::public.admin_role[]);
  END IF;

  RETURN false;
END $$;

-- ---------------------------------------------------------------------------
-- Moderation (§8.3) and reports (§4.2 meet_report): `meet_message`.
-- ---------------------------------------------------------------------------

-- A message id named in text, as a bigint, or NULL: a subject id is free text and a cast that
-- raises inside a lookup takes the whole call with it.
CREATE FUNCTION private.meet_message_ref(p_id text)
RETURNS bigint
LANGUAGE sql IMMUTABLE
SET search_path = ''
AS $$
  SELECT CASE WHEN p_id ~ '^[1-9][0-9]{0,17}$' THEN p_id::bigint END;
$$;

-- Restated whole from 20261126120300 with `meet_message`. Only a member can report a message,
-- and only the other member's: a message is content only the two of them have seen, so anybody
-- else naming its id is answered as if it did not exist (the caller is `auth.uid()`, with a
-- profile of their own still; the report verb refuses one's own content). The author is found
-- through their membership row, not their profile, so a message stays reportable after its
-- author deletes their Meet profile. The snapshot carries the message and up to ten messages before
-- it from either side, which is what a moderator needs to read it in context and what the
-- reporter has already seen. Statuses and game answers (M1-PR7) and reach requests (M2) are
-- added by the PRs that create them.
CREATE OR REPLACE FUNCTION private.meet_report_subject(p_kind text, p_id text)
RETURNS TABLE (user_id uuid, profile_id uuid, snapshot jsonb, media text[])
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_message bigint;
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
  END IF;
END $$;

-- Restated whole from 20261126120300 with `meet_message`: the text, where it was said, and
-- whether it was held or has been removed. Once the message itself is gone (a rematch emptied the
-- conversation, or the retention purge did) the case answers from the copy it was opened with:
-- a hold's own snapshot, else the first report's evidence, marked `purged`.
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
  END;
$$;

-- Restated whole from 20261126120300 with `meet_message`: upheld takes the message down (the body
-- stays, unserved, until the evidence purge: §8.3) and both members' apps are told to refetch;
-- overturned lifts its hold. Status and game-answer cases arrive with M1-PR7, which restates this
-- again. Everything else is as it was:
--   photo    upheld rejects or takes down the photo with the reason in `meet.case_reason`;
--            overturned approves a waiting photo
--   profile  a held text: upheld clears the bio; overturned marks the text clean. Strike and risk
--            reviews act on nothing: a person suspends, or not
--   prompt   upheld removes the answer; overturned marks it clean
-- A case closed as superseded is passed by. The author hears of a decision by key only, and only
-- where it tells them nothing they did not know: both outcomes of a review of their own pending
-- photo or held profile text, and an upheld report. A chat hold (`review: hold`) is never
-- announced: the sender was never told the message was held.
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

-- Restated whole from 20261126120300 with one change: a reported message gets a case, or joins the
-- one already open on it (a held message), as a photo or a prompt does, so a moderator decides it
-- once and `admin_meet_resolve_report(..., 'content_removed')` has a case to uphold. Everything
-- else is as it was: the subject resolved on the server, the evidence snapshot, the immediate
-- discovery hold for `underage` and `child_safety`, "also block" on by default, nothing told to
-- the subject.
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
  -- answer, a held message), so a moderator decides it once.
  IF p_subject_kind IN ('meet_photo', 'meet_prompt', 'meet_message') THEN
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
-- Retention. `meet_daily_maintenance` restated whole from 20261126120400 with one purge: a closed
-- conversation's messages (and their reactions, by cascade) go once its `purge_after` has passed
-- (`meet.retention.closed_conversation_days`, 30). The row stays, empty, so a later match between
-- the pair reopens it; anything reported was copied into the report's evidence when reported, and
-- a held message into its case. A conversation closed because a member deleted their Meet profile
-- can never reopen, so once purged its row goes too, and with it the members' rows that were the
-- last thing tying the deleted member to it.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.meet_daily_maintenance()
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_sets     integer;
  v_views    integer;
  v_counters integer;
  v_signals  integer;
  v_messages integer;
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
  RETURN jsonb_build_object('daily_sets', v_sets, 'view_counts', v_views,
                            'counters', v_counters, 'signals', v_signals, 'messages', v_messages);
END $$;

-- ---------------------------------------------------------------------------
-- What deleting a Meet profile removes, restated whole from 20261126120400 (its latest
-- definition) with one addition: every open conversation of the profile is closed as `erased`
-- first, for both members, rather than going with the profile row. The other member keeps what
-- they were sent, readable and reportable, until `closed_conversation_days` passes, and the daily
-- job then deletes it, row and all. Everything else is as it was.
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
  IF v_profile IS NOT NULL THEN
    PERFORM private.emit_event('storage', v_profile::text, 'storage.erase_prefix',
      jsonb_build_object('bucket', 'meet-media', 'prefix', v_profile::text || '/',
                         'preserve', v_preserve));
  END IF;
  PERFORM private.emit_event('storage', p_user::text, 'storage.erase_prefix',
    jsonb_build_object('bucket', 'meet-inbox', 'prefix', p_user::text || '/'));
END $$;

-- ---------------------------------------------------------------------------
-- Grants. The client functions and `may_join_topic` keep the grants they had (CREATE OR REPLACE
-- leaves them). Every new helper is revoked from the client roles.
-- ---------------------------------------------------------------------------
REVOKE ALL ON FUNCTION
  private.meet_ensure_message_partitions(integer),
  private.meet_close_conversation_row(uuid, text),
  private.meet_chat_peer_visible(uuid, uuid, text),
  private.meet_message_ref(text)
FROM PUBLIC, anon, authenticated;
