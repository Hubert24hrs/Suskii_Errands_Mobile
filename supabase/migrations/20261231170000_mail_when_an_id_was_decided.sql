-- Somebody who sent their ID on the website and has no phone that takes our alerts learned what was
-- decided only when they opened the website again. They get an email now, one for each decision
-- (OD-109, ADR-0079).
--
--   * `private.notify` names the text on the event (`mail`) and adds the channel `email`. No other notice
--     carries `mail`, so the worker sends nothing else by email, also not to people whose older settings
--     have that channel on. It sends the email only when no alert went out to a phone, which only it knows.
--   * An ID is decided in steps, its number and its photo. "Approved" goes out with the step that
--     completes the standing. "Refused" goes out with the first refusal of what was sent, and again when
--     something was sent after that and refused, be it the number or the photo alone.
--   * The text names no ID, no reason and no person. It says where to look.

INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('mail.id_decisions', NULL, 'true', false),
  ('mail.max_per_day', NULL, '30', false)
ON CONFLICT (key, country_code) DO NOTHING;

-- `dispatch_mail_address` counts the day's emails before each one.
CREATE INDEX notification_deliveries_mailed ON public.notification_deliveries (attempted_at)
  WHERE channel = 'email' AND status = 'sent';

-- The name of the text for this notice, or nothing.
CREATE FUNCTION private.id_decision_mail(p_user uuid, p_title_key text, p_params jsonb)
RETURNS text
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_kind     text := p_params ->> 'kind';
  v_steps    public.kyc_step_kind[];
  v_standing public.verification_status;
BEGIN
  IF p_title_key IS NULL OR p_title_key NOT IN ('notifKycApprovedTitle', 'notifKycRejectedTitle')
     OR NOT coalesce(private.remote_config_json('mail.id_decisions') = 'true'::jsonb, false) THEN
    RETURN NULL;
  END IF;

  SELECT private.required_kyc_steps(p.country_code, 'provider'), p.provider_verification
  INTO v_steps, v_standing
  FROM public.profiles p WHERE p.user_id = p_user;
  IF NOT coalesce(v_kind = ANY (v_steps::text[]), false) THEN
    RETURN NULL;
  END IF;

  IF p_title_key = 'notifKycApprovedTitle' THEN
    RETURN CASE WHEN v_standing = 'verified' THEN 'id_approved' END;
  END IF;
  -- The same news when another step was refused after this one was sent: that refusal had the email.
  -- One that was refused before this one was sent is an older story.
  RETURN CASE WHEN NOT EXISTS (
    SELECT 1
    FROM kyc.kyc_steps sent
    JOIN kyc.kyc_steps other ON other.user_id = sent.user_id AND other.kind <> sent.kind
    WHERE sent.user_id = p_user AND sent.kind::text = v_kind
      AND other.status = 'rejected' AND other.kind = ANY (v_steps)
      AND other.reviewed_at >= sent.submitted_at) THEN 'id_refused' END;
END $$;
REVOKE ALL ON FUNCTION private.id_decision_mail(uuid, text, jsonb) FROM PUBLIC, anon, authenticated;

-- Replaced whole for `mail`. Otherwise the 20261219160000 definition.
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
  v_mail     text;
BEGIN
  IF p_user IS NULL THEN
    RETURN NULL;
  END IF;

  INSERT INTO public.notifications (user_id, kind, title_key, body_key, params, deep_link)
  VALUES (p_user, p_kind, p_title_key, p_body_key, coalesce(p_params, '{}'::jsonb), p_deep_link)
  RETURNING id INTO v_id;

  v_channels := private.notification_channels(p_user, p_kind);
  v_mail := private.id_decision_mail(p_user, p_title_key, p_params);
  IF v_mail IS NOT NULL AND NOT 'email' = ANY (v_channels) THEN
    v_channels := v_channels || 'email'::text;
  END IF;

  v_payload := jsonb_build_object('notification_id', v_id, 'kind', p_kind, 'title_key', p_title_key,
                                  'body_key', p_body_key, 'params', coalesce(p_params, '{}'::jsonb),
                                  'deep_link', p_deep_link,
                                  'channels', to_jsonb(v_channels),
                                  'urgent', private.notification_is_urgent(p_kind));
  IF v_mail IS NOT NULL THEN
    v_payload := v_payload || jsonb_build_object('mail', v_mail);
  END IF;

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

-- Where an email goes, or why none goes. For the worker alone: the address is read at the moment of
-- sending and written down nowhere.
CREATE FUNCTION public.dispatch_mail_address(p_user_id uuid)
RETURNS TABLE (address text, reason text)
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_address text;
BEGIN
  -- The codes for signing up leave through the same account and matter more, so these stop first.
  IF (SELECT count(*) FROM public.notification_deliveries d
      WHERE d.channel = 'email' AND d.status = 'sent' AND d.provider = 'resend'
        AND d.attempted_at >= date_trunc('day', now(), 'UTC'))
     >= coalesce(private.remote_config_int('mail.max_per_day'), 0) THEN
    RETURN QUERY SELECT NULL::text, 'mail_day_full'::text;
    RETURN;
  END IF;

  SELECT nullif(btrim(u.email), '') INTO v_address
  FROM auth.users u
  WHERE u.id = p_user_id AND u.email_confirmed_at IS NOT NULL AND u.deleted_at IS NULL;
  RETURN QUERY SELECT v_address, CASE WHEN v_address IS NULL THEN 'mail_no_address' END;
END $$;
REVOKE ALL ON FUNCTION public.dispatch_mail_address(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.dispatch_mail_address(uuid) TO service_role;
