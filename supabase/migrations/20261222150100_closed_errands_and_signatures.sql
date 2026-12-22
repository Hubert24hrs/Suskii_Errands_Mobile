-- Three small rules (fix round 2026-12-22).
--
--   closed errands   An errand nobody was chosen for closes after a day, or at its own time when that
--                    is later, and its customer was never told. Now they are, with a link to the
--                    errand, where they can post it again.
--   two signatures   The same two faults a withdrawal had (20261222120300). Whoever had signed a
--                    settings change first could no longer refuse it, and an answer that is neither
--                    yes nor no applied it.
--   Meet in Rwanda   Asking a member for money through an app is stopped, but the list named only
--                    Nigerian ones. In Rwanda money moves by MoMo and Airtel Money.

CREATE OR REPLACE FUNCTION private.expire_requests(p_limit integer DEFAULT 500)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_count integer := 0;
  v_row   record;
BEGIN
  FOR v_row IN
    WITH due AS (
      SELECT r.id FROM public.requests r
      WHERE r.status IN ('published', 'offers_received', 'negotiating')
        AND r.expires_at IS NOT NULL AND r.expires_at <= now()
      ORDER BY r.expires_at
      LIMIT p_limit
      FOR UPDATE SKIP LOCKED
    )
    UPDATE public.requests r
    SET status = 'expired', expires_at = NULL, version = r.version + 1
    FROM due WHERE r.id = due.id
    RETURNING r.id, r.customer_id
  LOOP
    v_count := v_count + 1;
    PERFORM private.notify(v_row.customer_id, 'system',
      'notification.request.expired.title', 'notification.request.expired.body',
      jsonb_build_object('request_id', v_row.id), '/requests/' || v_row.id::text);
  END LOOP;
  RETURN v_count;
END $$;

-- Restated whole from 20261013120000. Two edits, each with its comment.
CREATE OR REPLACE FUNCTION public.review_config_change(
  p_idempotency_key text, p_change_id uuid, p_approve boolean,
  p_reason_key text DEFAULT NULL)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_change  public.config_changes%ROWTYPE;
  v_pending uuid;
  v_left    integer;
  v_status  text;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  -- Step-up (Z.11): private.require_recent_mfa is defined in 20261013120200.
  PERFORM private.require_recent_mfa();
  -- Neither yes nor no decides nothing. It applied the change.
  IF p_approve IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'review_config_change',
    jsonb_build_object('change_id', p_change_id, 'approve', p_approve));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim ->> 'status';
  END IF;

  SELECT * INTO v_change FROM public.config_changes c WHERE c.id = p_change_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_CONFIG_CHANGE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_change.status <> 'pending' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  IF v_change.requested_by = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'you proposed this one';
  END IF;
  IF v_change.target = 'admin_user' AND private.try_uuid(v_change.target_key) = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'this change is to your own access';
  END IF;
  -- About approving: whoever signed first may still refuse, or one person could neither finish a
  -- change nor let it go.
  IF p_approve AND EXISTS (SELECT 1 FROM public.approvals a
             WHERE a.subject_kind = 'config_change' AND a.subject_id = p_change_id::text
               AND a.approved_by = v_uid) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'you have already signed this one';
  END IF;

  SELECT a.id INTO v_pending FROM public.approvals a
  WHERE a.subject_kind = 'config_change' AND a.subject_id = p_change_id::text
    AND a.status = 'pending'
  ORDER BY a.level LIMIT 1;
  IF v_pending IS NULL THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.approvals a
  SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
      approved_by = v_uid, decided_at = now()
  WHERE a.id = v_pending;

  IF NOT p_approve THEN
    v_status := 'rejected';
    UPDATE public.approvals a SET status = 'cancelled', decided_at = now()
    WHERE a.subject_kind = 'config_change' AND a.subject_id = p_change_id::text
      AND a.status = 'pending';
    UPDATE public.config_changes c
    SET status = 'rejected', decided_at = now(), reason_key = p_reason_key
    WHERE c.id = p_change_id;
  ELSE
    SELECT count(*)::integer INTO v_left FROM public.approvals a
    WHERE a.subject_kind = 'config_change' AND a.subject_id = p_change_id::text
      AND a.status = 'pending';
    IF v_left > 0 THEN
      v_status := 'pending';
    ELSE
      v_status := 'applied';
      PERFORM private.apply_config_change(v_change);
      UPDATE public.config_changes c
      SET status = 'applied', decided_at = now(), applied_at = now(), reason_key = p_reason_key
      WHERE c.id = p_change_id;
    END IF;
  END IF;

  PERFORM private.audit_write('config.review', 'public.config_changes', p_change_id::text,
    jsonb_build_object('status', 'pending'),
    jsonb_build_object('status', v_status, 'approve', p_approve), p_reason_key);
  PERFORM private.emit_event('config', p_change_id::text, 'config.change_' || v_status,
    jsonb_build_object('change_id', p_change_id, 'target', v_change.target,
                       'target_key', v_change.target_key, 'status', v_status));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', v_status));
  RETURN v_status;
END $$;

-- `[A]` until counsel signs the lists (OD-24, OD-50). Matched like the Nigerian ones: only beside a
-- number or the word "send". Momo is also a name, and "Hi Momo, see you at 5" has a number, so the
-- bare word is not on the list: only what people say of the money.
INSERT INTO public.meet_text_rules (country_code, key, category, match_kind, match_terms, action, surfaces)
VALUES
  ('RW', 'mobile_money_request', 'scam', 'term_money',
   ARRAY['momopay', 'momo pay', 'pay momo', 'send momo', 'momo me', 'my momo', 'your momo',
         'on momo', 'by momo', 'via momo', 'through momo', 'kuri momo', 'sur momo', 'par momo',
         'momo number', 'momo code', 'momo account', 'mobile money', 'airtel money', 'mtn money'],
   'block',
   ARRAY['message', 'reach_note', 'bio', 'first_name', 'prompt', 'status', 'game_answer'])
ON CONFLICT DO NOTHING;
