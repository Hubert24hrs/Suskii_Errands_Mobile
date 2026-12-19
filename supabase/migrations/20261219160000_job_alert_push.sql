-- Job alerts (ADR-0059): a new job reaching a provider rings loud and vibrates.
--
-- The owner, 2026-12-19: "a beep/alarm that vibrates on service providers phone or gadget once
-- theres a job alert". A `request_matched` push today looks like every other push: the phone's
-- default sound, normal priority, and nothing at all when the app is open. A provider who misses
-- it misses the job, because other providers bid on the same request (20261210190000_pick_and_negotiate).
--
-- What changes is only how loud the push is, never who gets it or when:
--   * who: every provider `private.fan_out_request` and the reopen paths already notify. The owner
--     chose all of them, online or offline (2026-12-19; online-only was offered and declined), which
--     matches their 2026-12-10 rule that a new request reaches every verified provider in range;
--   * when: unchanged. `request_matched` is not job-critical, so quiet hours and a provider's own
--     "push off" still take the push away, and with no push there is nothing to make loud;
--   * what: still the brand and a generic line (SH-17). A lock screen learns that a job arrived,
--     not what or where. The sound and the vibration are the signal.
--
-- The decision is made here and carried on the outbox event as `alert: "job"`, as every other
-- delivery decision is (`channels`, `urgent`): the worker and the FCM sender re-decide nothing.
-- Narrowing it later (online providers only, say) is a change to `private.notification_alert`
-- alone. Every other kind's event is byte-identical to before: the key is added, never set to null.

CREATE FUNCTION private.notification_alert(p_user uuid, p_kind public.notification_kind)
RETURNS text
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  -- `p_user` is unused today on purpose: the owner's rule is every recipient, and the argument is
  -- where a per-person rule (online only, a mute switch) would read from without touching callers.
  SELECT CASE WHEN p_kind = 'request_matched' THEN 'job' END;
$$;

REVOKE ALL ON FUNCTION private.notification_alert(uuid, public.notification_kind)
  FROM PUBLIC, anon, authenticated;

-- `private.notify` exactly as 20260921120600 left it, plus the alert key.
CREATE OR REPLACE FUNCTION private.notify(
  p_user uuid,
  p_kind public.notification_kind,
  p_title_key text,
  p_body_key text,
  p_params jsonb DEFAULT '{}'::jsonb,
  p_deep_link text DEFAULT NULL
)
RETURNS bigint
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_id       bigint;
  v_channels text[];
  v_payload  jsonb;
  v_alert    text;
BEGIN
  IF p_user IS NULL THEN
    RETURN NULL;
  END IF;

  INSERT INTO public.notifications (user_id, kind, title_key, body_key, params, deep_link)
  VALUES (p_user, p_kind, p_title_key, p_body_key, coalesce(p_params, '{}'::jsonb), p_deep_link)
  RETURNING id INTO v_id;

  v_channels := private.notification_channels(p_user, p_kind);

  v_payload := jsonb_build_object('notification_id', v_id, 'kind', p_kind, 'title_key', p_title_key,
                                  'body_key', p_body_key, 'params', coalesce(p_params, '{}'::jsonb),
                                  'deep_link', p_deep_link,
                                  'channels', to_jsonb(v_channels),
                                  'urgent', private.notification_is_urgent(p_kind));

  -- Only a push can ring. When quiet hours or the person's own setting took push away there is
  -- nothing to make loud, so the key stays off.
  IF 'push' = ANY (v_channels) THEN
    v_alert := private.notification_alert(p_user, p_kind);
    IF v_alert IS NOT NULL THEN
      v_payload := v_payload || jsonb_build_object('alert', v_alert);
    END IF;
  END IF;

  PERFORM private.emit_event('user', p_user::text, 'notification.created', v_payload);
  RETURN v_id;
END $$;
