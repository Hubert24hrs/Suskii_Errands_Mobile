-- Somebody can be reported from a Suskii Meet chat that has ended.
--
-- The guidelines and the terms say that every message can be reported. That held only while the chat
-- was open: once the other member unmatches, blocks or deletes their profile, the chat leaves every
-- list and `meet_messages` does not answer for it, so writing something abusive and leaving at once was
-- a way out of a report. `meet_report` asks only that the reporter was in the chat, and the messages
-- are kept until the purge (30 days). What was missing was the way to name one, and this is all it is:
-- the chat stays closed, it says nothing about how or by whom it was ended, and the report's evidence
-- is copied by the server as before.

-- The chats the caller was in and can no longer open, newest first, each with the other member's last
-- message. That message is what a report names (`meet_report('meet_message', message_id)`). A chat the
-- other member never wrote in is left out: there is nothing of theirs in it to report. The name is NULL
-- once their profile is gone. As for a report, somebody suspended, or not yet on the changed
-- guidelines, is served too, and a member who deleted their own profile has left their chats.
CREATE FUNCTION public.meet_ended_chats()
RETURNS TABLE (conversation_id uuid, profile_id uuid, first_name text, ended_at timestamptz,
               message_id bigint, preview text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  PERFORM private.meet_require_safety(v_uid);
  RETURN QUERY
  SELECT c.id, x.peer,
         (SELECT mp.first_name FROM public.meet_profiles mp
          WHERE mp.id = x.peer AND mp.status <> 'removed'),
         coalesce(c.closed_at, m.created_at),
         m.id,
         CASE WHEN m.kind IN ('text', 'emoji') THEN left(m.body, 80) END
  FROM public.meet_conversation_members mine
  JOIN public.meet_profiles me ON me.id = mine.profile_id AND me.user_id = mine.user_id
  JOIN public.meet_conversations c ON c.id = mine.conversation_id
  CROSS JOIN LATERAL (SELECT CASE WHEN c.profile_low = mine.profile_id THEN c.profile_high
                                  ELSE c.profile_low END AS peer) x
  CROSS JOIN LATERAL (SELECT lm.id, lm.kind, lm.body, lm.created_at
                      FROM public.meet_messages lm
                      WHERE lm.conversation_id = c.id AND lm.sender_profile_id = x.peer
                        AND lm.removed_at IS NULL AND lm.kind <> 'system'
                      ORDER BY lm.id DESC LIMIT 1) m
  WHERE mine.user_id = v_uid
    -- An open one leaves the lists as well when either of the two is held, suspended or blocked.
    AND (c.status = 'closed' OR NOT private.meet_reachable(mine.profile_id, x.peer, false))
  ORDER BY 4 DESC, c.id
  LIMIT 100;
END $$;

REVOKE ALL ON FUNCTION public.meet_ended_chats() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.meet_ended_chats() TO authenticated;
